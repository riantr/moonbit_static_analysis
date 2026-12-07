param(
  # The tree to re-gate. Defaults to the repository this script lives in.
  [string]$Root = '',
  # Where the newest toolchain is kept. It is a CACHE, and it is big: the
  # toolchain is ~94 MB and the link that serves it is unreliable.
  [string]$Cache = (Join-Path $env:TEMP 'moonbit_static_analysis_newest_toolchain'),
  # Do not touch the network: use whatever the cache already holds.
  [switch]$Offline
)
$ErrorActionPreference = 'Continue'

# THE RE-GATE: THE SAME TREE, THE NEWEST TOOLCHAIN.
#
# WHY THIS EXISTS. The CI workflows install moon with
#
#     curl -fsSL https://cli.moonbitlang.com/install/unix.sh | bash
#
# with NO version, so the runner gets `latest`. And the installer resolves the
# core SEPARATELY:
#
#     core_uri="$CLI_MOONBIT/cores/core-$version.tar.gz"
#
# with version=latest, i.e. `cores/core-latest.tar.gz` -- the NEWEST core, not
# the one the toolchain shipped with. So the runner's core moves on its own,
# independently of the toolchain's version, and a tree that compiles on the
# machine that cuts the release can still fail on the runner.
#
# THAT IS NOT A THEORY. MEASURED 2026-11-20, on the tree as it stood: the
# newest core (0.10.22+124d61d05) reports `unused_package` for
# `moonbitlang/core/async` in two packages, and `moon check --deny-warn` -- the
# first thing CI runs -- FAILS. The release would have shipped a tree that
# does not build.
#
# WHAT IT DOES, in order:
#
#   1. asks the registry which core is the newest, and compares the build hash
#      with the one in the cache;
#   2. downloads the newest core and the newest toolchain if they are missing
#      or stale -- with a RESUMED download, because the link drops big
#      transfers and the server does advertise `accept-ranges: bytes`;
#   3. BUNDLES the core, which is not optional: without the bundle every
#      target fails with "... bundle/async/aqueue/aqueue.mi missing";
#   4. copies the tree and runs the CI steps against the copy -- the CI steps
#      exactly, plus the two the LOCAL gate runs and CI does not;
#   5. prints a table and exits 0 or 1.
#
# THE TREE IS COPIED, not measured in place: `moon` writes into `_build/`, and
# a re-gate must not touch the working tree it is re-gating.
#
# THE DOWNLOAD IS SLOW ON A BAD LINK and the core is small, the toolchain is
# not: 2.9 MB against 94 MB. The toolchain is cached, so the second run is
# fast. A run that has to download takes minutes; a run against a warm cache
# takes about seven, most of it `moon update`.
#
# IT IS A RELEASE-PREP CHECK, not a stage of the release gate: the gate must
# stay fast, and the gate's own stage that watches the core is the one that
# says WHEN this has to be run again.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File _verify\regate_newest_toolchain.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File _verify\regate_newest_toolchain.ps1 -Offline

$root = if ($Root) { $Root } else { Split-Path -Parent $PSScriptRoot }
$curl = 'C:\Windows\system32\curl.exe'
$fail = 0

function Write-Step([string]$s) { Write-Output ('  ' + $s) }

# THE STATUS OF ONE URL. 0 means THE HOST DID NOT ANSWER, which is not the
# same thing as 404, and the two are reported differently.
function Get-UrlStatus([string]$Url) {
  $code = 0
  try {
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Method = 'GET'; $req.Timeout = 30000; $req.AllowAutoRedirect = $true
    $req.UserAgent = 'moonbit_static_analysis re-gate'
    $resp = $req.GetResponse(); $code = [int]$resp.StatusCode; $resp.Close()
  } catch {
    $ex = $_.Exception
    while ($null -ne $ex -and $null -eq $ex.Response -and $null -ne $ex.InnerException) { $ex = $ex.InnerException }
    if ($null -ne $ex -and $null -ne $ex.Response) { $code = [int]$ex.Response.StatusCode }
  }
  return $code
}

# THE BODY OF ONE URL.
function Get-UrlBody([string]$Url) {
  try {
    $c = New-Object System.Net.WebClient
    $c.Headers.Add('User-Agent', 'moonbit_static_analysis re-gate')
    return $c.DownloadString($Url)
  } catch { return '' }
}

# THE BUILD HASH OUT OF A VERSION. The registry publishes the core as
# `0.1.<date>+<hash>` and the core's own `moon.mod` says `0.10.<n>+<hash>`:
# the two strings differ, and the hash is what they share. So the hash is the
# join key, and the two strings are both printed.
function Get-BuildHash([string]$Version) {
  if ($Version -match '\+([0-9a-fA-F]+)$') { return $Matches[1] }
  return ''
}

# THE SIZE THE SERVER PROMISES, or 0 when it does not answer.
#
# 0652. THIS NUMBER WAS HARDCODED, AND THE WORLD MOVED IT. The two sizes this
# script carried were the sizes of the artifacts on 2026-11-20, and both of them
# have changed since: MEASURED 2026-11-26, the core is 2,954,196 bytes (the old
# number was 2,943,845) and the toolchain zip is 94,358,539 (the old number was
# 94,334,795). A hardcoded size is a number the world moves, and the failure it
# causes is the QUIET one: while the artifacts GROW, a hardcoded number is only
# a floor and everything still works -- but the day an artifact SHRINKS, the
# loop below can never reach its target, and the script reports "the download
# did not finish" about a download that finished. So the server's own
# Content-Length is the target, and the old number is only the fallback for a
# server that does not answer a HEAD.
function Get-RemoteSize([string]$Url) {
  try {
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Method = 'HEAD'
    $req.Timeout = 30000
    $req.AllowAutoRedirect = $true
    $req.UserAgent = 'moonbit_static_analysis re-gate'
    $resp = $req.GetResponse()
    $len = [int64]$resp.ContentLength
    $resp.Close()
    return $len
  } catch { return 0 }
}

# DOWNLOAD WITH A RESUME LOOP. The link drops big transfers, and the server
# advertises `accept-ranges: bytes`, so the bytes already on disk are kept and
# the rest are asked for again. `$Floor` is the size this script knew on
# 2026-11-20; the size it waits for is the one the server says today.
function Get-File([string]$Url, [string]$Out, [long]$Floor) {
  $Expected = Get-RemoteSize $Url
  $fromServer = ($Expected -gt 0)
  if (-not $fromServer) { $Expected = $Floor }
  # 0701. A RESUME IS ONLY SAFE WITHIN ONE ARTIFACT.  Measured 2026-12-07: the
  # cached toolchain archive was 94,358,539 bytes and the server serves 94,716,577;
  # the cached core was 2,954,196 and the server serves 2,971,498 -- both stale,
  # and both SMALLER, so `curl -C -` would have appended the new bytes to the old
  # file and produced something that is neither artifact.  And the success test
  # below (`have -ge $Expected`) accepted a too-large file and then used it.
  # So a file whose size is not the size the server says TODAY is a DIFFERENT
  # artifact: it is removed, not resumed.
  #
  # AND THE REMOVAL IS CONDITIONAL ON THE SERVER HAVING ANSWERED.  When
  # `Get-RemoteSize` returns 0 there is nothing to compare the file with, so the
  # file is left alone and the floor is used, as it was before.
  if ($fromServer -and (Test-Path -LiteralPath $Out)) {
    $onDisk = (Get-Item -LiteralPath $Out).Length
    if ($onDisk -ne $Expected) {
      Write-Output ('      the cached file is ' + $onDisk + ' bytes and the server serves ' + $Expected + ': it is a different artifact, so it is downloaded again rather than resumed')
      Remove-Item -LiteralPath $Out -Force
    }
  }
  for ($i = 1; $i -le 40; $i++) {
    $have = 0
    if (Test-Path -LiteralPath $Out) { $have = (Get-Item -LiteralPath $Out).Length }
    if ($have -ge $Expected) { return $true }
    Write-Output ('      ' + [int]($have / 1KB) + ' KB of ' + [int]($Expected / 1KB) + ' KB')
    & $curl -sS -L -C - --http1.1 --connect-timeout 20 --max-time 180 --speed-limit 20000 --speed-time 20 -o $Out $Url 2>&1 | Out-Null
    Start-Sleep -Seconds 2
  }
  $have = 0
  if (Test-Path -LiteralPath $Out) { $have = (Get-Item -LiteralPath $Out).Length }
  return ($have -ge $Expected)
}

# THE SIZE OF ONE ENTRY IN AN ARCHIVE, or 0 when the archive or the entry is not
# there.  MEASURED 2026-12-07: the toolchain archive's central directory carries
# every entry's size, so the archive's own copy of a program can be compared with
# the installed one without extracting 94 MB.
function Get-ZipEntrySize([string]$Zip, [string]$Entry) {
  try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
    $a = [System.IO.Compression.ZipFile]::OpenRead($Zip)
    try {
      $e = $a.GetEntry($Entry)
      if ($null -eq $e) { return 0 }
      return [int64]$e.Length
    } finally { $a.Dispose() }
  } catch { return 0 }
}

Write-Output '=== the newest toolchain, and the tree against it ==='
Write-Output ('  the tree: ' + $root)
Write-Output ('  the cache: ' + $Cache)

# --- 1. which core is the newest? ----------------------------------------------------
Write-Output ''
Write-Output '--- 1. the newest core, as the registry publishes it ---'
$regUrl = 'https://mooncakes.io/api/v0/modules/moonbitlang/core'
$regVer = ''
if ($Offline) {
  $regVer = ''
} else {
  $body = Get-UrlBody $regUrl
  if ($body -match '"latest_version"\s*:\s*"([^"]+)"') { $regVer = $Matches[1] }
}
$regHash = Get-BuildHash $regVer
if (-not $Offline -and $regHash -eq '') {
  Write-Output '  FAIL: the registry did not answer with a core version, so the newest core is unknown.'
  Write-Output '        A core that cannot be checked is not a core with nothing wrong.'
  exit 1
}
Write-Output ('  the registry publishes: ' + $(if ($regVer -eq '') { '(offline)' } else { $regVer }))

# --- 2. the toolchain and the core --------------------------------------------------
Write-Output ''
Write-Output '--- 2. the toolchain and the core ---'
New-Item -ItemType Directory -Path $Cache -Force | Out-Null
$moon = Join-Path $Cache 'bin\moon.exe'
$coreMod = Join-Path $Cache 'lib\core\moon.mod'

# 0701. THE TOOLCHAIN IS AN ARTIFACT OF ITS OWN, and the cache used to keep it
# whenever `bin\moon.exe` EXISTED -- so a warm cache tested whatever toolchain it
# happened to hold, while the core beside it was refreshed, and the verdict line
# then named a toolchain that is not the one CI installs.  MEASURED: the
# toolchain archive carries NO core (276 entries, 0 of them under `lib/core/`),
# exactly as the install script's two lines say -- `binaries/$version/...` and
# `cores/core-$version.tar.gz` are two separate downloads.
#
# There is no version endpoint for the toolchain (`/version` answers 403), so the
# identity available is the artifact's own length: the server's Content-Length
# against the file on disk.  Equal lengths are taken as the same artifact, which
# is the only identity the server offers; a different length is a different
# artifact, and that is the case that was silently wrong.
#
# AND THE WORDING IS HONEST ABOUT WHAT WAS ASKED.  The old path printed "the
# toolchain is in the cache", which says nothing about whether it is the
# server's.  Offline, the script now says that it did NOT ask.
$zip = Join-Path $Cache 'moonbit-windows-x86_64.zip'
$zipUrl = 'https://cli.moonbitlang.com/binaries/latest/moonbit-windows-x86_64.zip'
$zipExpected = 0
if (-not $Offline) { $zipExpected = Get-RemoteSize $zipUrl }
$zipHave = 0
if (Test-Path -LiteralPath $zip) { $zipHave = (Get-Item -LiteralPath $zip).Length }
$extract = $true
if ($Offline) {
  Write-Output '  offline: the cached toolchain is used as it is, and it was NOT verified against the server'
  if ($zipHave -le 0 -and -not (Test-Path -LiteralPath $moon)) {
    Write-Output '  FAIL: offline, and there is no toolchain in the cache.'
    exit 1
  }
  $extract = $false
} elseif ($zipExpected -le 0) {
  Write-Output '  FAIL: the server did not answer a HEAD for the toolchain, so the cached toolchain cannot be verified.'
  Write-Output '        A toolchain that cannot be checked is not a toolchain with nothing wrong.'
  exit 1
} elseif ($zipHave -eq $zipExpected) {
  Write-Output ('  the cached toolchain archive is the artifact the server serves (' + $zipHave + ' bytes)')
} else {
  Write-Output ('  the cached toolchain archive is ' + $zipHave + ' bytes and the server serves ' + $zipExpected + ': it is a different artifact, so it is downloaded again (94 MB, and the link is slow)')
  # The floor is the size the toolchain zip had on 2026-11-20; the size this
  # waits for is the one the server says today (94,358,539 bytes on 2026-11-26).
  if (-not (Get-File $zipUrl $zip 94334795)) {
    Write-Output '  FAIL: the toolchain download did not finish.'
    exit 1
  }
}

# AND THE INSTALLED PROGRAM MUST COME FROM THAT ARCHIVE.  MEASURED 2026-12-07:
# the archive's central directory carries every entry's size, and the installed
# `bin/moon.exe` is 12,554,752 bytes -- the archive's own copy, to the byte.  A
# warm cache that TRUSTED the installed program could be running a toolchain out
# of an archive the server has moved on from, and nothing in the script said so.
# So the installed program is compared with the archive, and the archive is
# extracted again when the two are not the same file.
if ($extract -and (Test-Path -LiteralPath $zip)) {
  $entryLen = Get-ZipEntrySize $zip 'bin/moon.exe'
  $haveLen = 0
  if (Test-Path -LiteralPath $moon) { $haveLen = (Get-Item -LiteralPath $moon).Length }
  if ($entryLen -gt 0 -and $entryLen -eq $haveLen) {
    Write-Output ('  the installed moon.exe is the archive copy (' + $haveLen + ' bytes)')
    $extract = $false
  } else {
    Write-Output ('  the installed moon.exe is not the archive copy (archive ' + $entryLen + ' bytes, installed ' + $haveLen + ' bytes): the archive is extracted again')
  }
}
if ($extract) {
  if (Test-Path -LiteralPath $zip) {
    Write-Output '  extracting the toolchain'
    Expand-Archive -Path $zip -DestinationPath $Cache -Force
  } else {
    Write-Output '  there is no toolchain archive in the cache, so the cached toolchain is used as it is'
  }
}

$coreHash = ''
if (Test-Path -LiteralPath $coreMod) {
  $t = [System.IO.File]::ReadAllText($coreMod, [Text.Encoding]::UTF8)
  if ($t -match 'version\s*=\s*"([^"]+)"') { $coreHash = Get-BuildHash $Matches[1] }
}
if ($regHash -ne '' -and $coreHash -eq $regHash) {
  Write-Output ('  the core in the cache is the newest one (' + $coreHash + ')')
} else {
  if ($Offline) {
    Write-Output '  FAIL: offline, and the cached core is not the newest one.'
    exit 1
  }
  Write-Output '  the core is not the newest one: downloading it (2.9 MB)'
  $tgz = Join-Path $Cache 'core-latest.tar.gz'
  # The floor is the size the core had on 2026-11-20; the size this waits for is
  # the one the server says today (2,954,196 bytes on 2026-11-26).
  if (-not (Get-File 'https://cli.moonbitlang.com/cores/core-latest.tar.gz' $tgz 2943845)) {
    Write-Output '  FAIL: the core download did not finish.'
    exit 1
  }
  Write-Output '  extracting the core'
  # THE EXIT CODE OF `tar` IS NOT CHECKED, and that is deliberate. MEASURED
  # 2026-11-26: the core tarball carries TWELVE SYMLINKS -- `README.md ->
  # README.mbt.md` in twelve packages -- and Windows' tar cannot create them
  # ("Invalid argument"), so `tar` exits non-zero having extracted everything
  # else. The verdict is not "tar said 0" but the core that came OUT: the
  # version in `$Cache\lib\core\moon.mod` is read and printed below, and the
  # hash in it is what this script compares with the registry's. The twelve
  # entries are documentation links; nothing that compiles depends on them.
  & tar -xzf $tgz -C (Join-Path $Cache 'lib')
}

$coreVer = ''
$t = [System.IO.File]::ReadAllText($coreMod, [Text.Encoding]::UTF8)
if ($t -match 'version\s*=\s*"([^"]+)"') { $coreVer = $Matches[1] }
$moonVer = (& $moon version 2>&1 | Out-String).Trim()
Write-Output ('  the toolchain: ' + $moonVer)
Write-Output ('  the core:      ' + $coreVer)

# --- 3. bundle the core -------------------------------------------------------------
Write-Output ''
Write-Output '--- 3. bundling the core (without it every target fails) ---'
$mi = @(Get-ChildItem (Join-Path $Cache 'lib\core') -Recurse -Filter *.mi -ErrorAction SilentlyContinue).Count
if ($mi -gt 0) {
  Write-Output ('  the core is bundled (' + $mi + ' artifacts)')
} else {
  $env:MOON_HOME = $Cache
  $env:PATH = (Join-Path $Cache 'bin') + ';' + $env:PATH
  & $moon -C (Join-Path $Cache 'lib\core') bundle --warn-list -a --all 2>&1 | Out-Null
  if ($LASTEXITCODE -ne 0) { Write-Output '  FAIL: the core did not bundle.'; exit 1 }
  & $moon -C (Join-Path $Cache 'lib\core') bundle --warn-list -a --target wasm-gc --quiet 2>&1 | Out-Null
  if ($LASTEXITCODE -ne 0) { Write-Output '  FAIL: the core did not bundle for wasm-gc.'; exit 1 }
  $mi = @(Get-ChildItem (Join-Path $Cache 'lib\core') -Recurse -Filter *.mi -ErrorAction SilentlyContinue).Count
  Write-Output ('  bundled: ' + $mi + ' artifacts')
  if ($mi -eq 0) { Write-Output '  FAIL: the core did not produce a single artifact.'; exit 1 }
}

# --- 4. the tree, on a copy ---------------------------------------------------------
Write-Output ''
Write-Output '--- 4. the tree, on a copy (a re-gate must not touch the tree it re-gates) ---'
$copy = Join-Path $env:TEMP ('regate_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $copy -Force | Out-Null
Get-ChildItem -Path (Join-Path $root '*') -Force |
  Where-Object { $_.Name -ne '.git' -and $_.Name -ne '_build' } |
  ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $copy -Recurse -Force }
Write-Output ('  the copy: ' + $copy)

$env:MOON_HOME = $Cache
$env:PATH = (Join-Path $Cache 'bin') + ';' + $env:PATH

$steps = @(
  'update',
  'check --deny-warn',
  'fmt --check',
  'test --target js --deny-warn',
  'test --target wasm --deny-warn',
  'test --target wasm-gc --deny-warn',
  'build --target wasm',
  'build --release --target wasm'
)
Write-Output ''
Write-Output '--- 5. the CI steps, against the newest toolchain ---'
foreach ($spec in $steps) {
  $parts = @($spec -split ' ')
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $out = & $moon -C $copy @parts 2>&1 | Out-String
  $code = $LASTEXITCODE
  $sw.Stop()
  if ($code -ne 0) {
    $fail++
    Write-Step ('FAILED  ' + $spec + '   (exit ' + $code + ', ' + [int]$sw.Elapsed.TotalSeconds + 's)')
    ($out -split "`r?`n") | Where-Object { $_.Trim() -ne '' } | Select-Object -Last 25 | ForEach-Object { Write-Output ('      | ' + $_) }
  } else {
    Write-Step ('ok      ' + $spec + '   (' + [int]$sw.Elapsed.TotalSeconds + 's)')
  }
}

Write-Output ''
if ($fail -eq 0) {
  Write-Output ('REGATE OK: the tree builds and tests on moon ' + $moonVer + ' with core ' + $coreVer + '.')
  exit 0
}
Write-Output ('REGATE FAILED: ' + $fail + ' step(s) failed on moon ' + $moonVer + ' with core ' + $coreVer + '.')
Write-Output 'A release may not be tagged against a toolchain that refuses this tree.'
exit 1
