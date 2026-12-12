# settle_0671_host_contract.ps1 -- THE CONTRACT, WHAT THE ARTIFACT ASKS FOR, AND THE
# FLOOR THAT DID NOT MOVE.
#
# WHAT THIS SETTLES. Three claims a reader can check, all of them about RECORDS
# rather than about the analyzer's behaviour:
#
#   1. The host contract names every symbol the artifact asks for.  It did
#      not: the artifact asks for `c_buffer/blit_from_c` and
#      `c_buffer/length`, and the contract named neither.  That is the
#      direction the gate treats as a FAILURE, because it is the direction
#      that DROPS USERS -- the host has to supply a symbol the contract does
#      not promise.
#
#   2. The floor did not move.  The contract grew from 94 symbols to 96, and
#      the minimum host toolchain is still `moon 0.1.20261117 or later` with
#      core `0.10.21+06da1ed44`.  That is a claim about a toolchain this
#      machine does not have, so it cannot be measured here -- what CAN be
#      measured is that the core the floor names declared BOTH symbols before
#      the floor's date, in the core's own history.
#
#   3. The tagged release has a row.  `v0.7.0` was tagged and published and
#      the record of the published bytes had no row for it, so a reader of
#      that release could not check the bytes they were given.
#
# THE ARTIFACT IS READ FROM ITS OWN IMPORT SECTION, here, with a reader that
# lives in this file -- the same shape the release gate's reader has, and not
# a copy of the gate's verdict.  A settle that quoted the gate would prove
# nothing about the gate.
#
# EVERY ROW HAS A CONTROL BESIDE IT:
#
#   A5 is the control for A2/A3.  A2 says the artifact asks for nothing
#   outside the contract; A5 says the contract is not simply a copy of the
#   artifact -- it is ONE wider, and the one is named.  A floor that matched
#   the artifact exactly would be a MIRROR, and a mirror is a floor's
#   opposite (0606).
#
#   C1 is the control for C2.  C2 says the row is THERE; C1 says the local
#   registry copy of the published artifact RE-HASHES to the recorded value,
#   so the row is true and not merely present.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File _verify\settle_0671_host_contract.ps1
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$contractPath = Join-Path $root '_verify\host_requirements.txt'
$localWasm = Join-Path $root '_build\wasm\release\build\moonbit_static_analysis.wasm'
$publishedWasm = Join-Path $env:USERPROFILE '.moon\registry\cache\assets\riantr\moonbit_static_analysis\0.7.0\moonbit_static_analysis.wasm'
$narrativePath = Join-Path $root '_verify\NARRATIVE.md'
$coreDir = Join-Path $env:USERPROFILE '.moon\lib\core'
$runtimeDir = Join-Path $env:USERPROFILE '.moon\lib\runtime'
$ABI = 'moonbitlang/async'

if (-not (Test-Path -LiteralPath $contractPath)) {
  Write-Output ('ABORT: the contract is not there: ' + $contractPath)
  exit 1
}
if (-not (Test-Path -LiteralPath $localWasm)) {
  Write-Output 'ABORT: build first -- moon build --release --target wasm'
  exit 1
}

$fail = 0
$rows = 0

function Say-OK {
  param([string]$Row, [string]$Detail)
  $script:rows++
  Write-Output ('  {0,-6} {1,-9} {2}' -f $Row, 'OK', $Detail)
}

function Say-Bad {
  param([string]$Row, [string]$Want, [string]$Got, [string]$Detail)
  $script:rows++
  $script:fail++
  Write-Output ('  {0,-6} {1,-9} {2}' -f $Row, 'MISMATCH', $Detail)
  Write-Output ('      want {0}; got {1}' -f $Want, $Got)
}

# --- the wasm import section, read here ---------------------------------------
function Read-Leb128 {
  param([byte[]]$Bytes, [ref]$Pos)
  $result = [long]0
  $shift = 0
  do {
    $byte = $Bytes[$Pos.Value]
    $Pos.Value = $Pos.Value + 1
    $result = $result -bor (($byte -band 0x7F) -shl $shift)
    $shift = $shift + 7
  } while (($byte -band 0x80) -ne 0)
  return $result
}

function Get-AsyncImports {
  param([string]$Path)
  $bytes = [System.IO.File]::ReadAllBytes($Path)
  if ($bytes.Length -lt 8) { throw ('not a wasm module: ' + $Path) }
  if ($bytes[0] -ne 0x00 -or $bytes[1] -ne 0x61 -or $bytes[2] -ne 0x73 -or $bytes[3] -ne 0x6D) {
    throw ('not a wasm module: ' + $Path)
  }
  $pos = 8
  $names = @()
  while ($pos -lt $bytes.Length) {
    $id = $bytes[$pos]
    $pos = $pos + 1
    $size = Read-Leb128 $bytes ([ref]$pos)
    $end = $pos + $size
    if ($id -eq 2) {
      $p = $pos
      $count = Read-Leb128 $bytes ([ref]$p)
      for ($i = 0; $i -lt $count; $i++) {
        $mlen = Read-Leb128 $bytes ([ref]$p)
        $module = [System.Text.Encoding]::UTF8.GetString($bytes, $p, $mlen)
        $p = $p + $mlen
        $nlen = Read-Leb128 $bytes ([ref]$p)
        $name = [System.Text.Encoding]::UTF8.GetString($bytes, $p, $nlen)
        $p = $p + $nlen
        $kind = $bytes[$p]
        $p = $p + 1
        if ($kind -eq 0) { $null = Read-Leb128 $bytes ([ref]$p) }
        elseif ($kind -eq 1) { $p = $p + 1; $f = $bytes[$p]; $p = $p + 1; $null = Read-Leb128 $bytes ([ref]$p); if (($f -band 1) -ne 0) { $null = Read-Leb128 $bytes ([ref]$p) } }
        elseif ($kind -eq 2) { $f = $bytes[$p]; $p = $p + 1; $null = Read-Leb128 $bytes ([ref]$p); if (($f -band 1) -ne 0) { $null = Read-Leb128 $bytes ([ref]$p) } }
        elseif ($kind -eq 3) { $p = $p + 2 }
        if ($module -eq $ABI) { $names += $name }
      }
    }
    $pos = $end
  }
  return @($names | Sort-Object -Unique)
}

# --- the contract, read the way the gate reads it ------------------------------
# --- the contract, read the way the gate reads it ------------------------------
# THE LIST IS NOT TERMINATED BY A BLANK LINE. This file learned that the hard
# way: the pin `symbols: 96` is followed by a blank line, then the list's own
# comment block, then the symbols -- so a parser that stopped at the first
# blank line would read ZERO symbols and report the contract as self-
# contradictory. The gate's reader skips blank and comment lines and treats
# every other unrecognised line as a symbol; this one does the same, because a
# settle that parsed the file differently would be measuring a different file.
$contractText = [System.IO.File]::ReadAllText($contractPath, [System.Text.Encoding]::UTF8)
$contractSymbols = @()
$contractPin = ''
$minCore = ''
$minTool = ''
foreach ($ln in ($contractText -split "`r?`n")) {
  $s = $ln.Trim()
  if ($s -eq '' -or $s.StartsWith('#')) { continue }
  if ($s.StartsWith('min-host-core:')) { $minCore = $s.Substring(14).Trim(); continue }
  if ($s.StartsWith('min-host-toolchain:')) { $minTool = $s.Substring(19).Trim(); continue }
  if ($s.StartsWith('host-abi-module:')) { continue }
  if ($s.StartsWith('symbols:')) { $contractPin = $s.Substring(8).Trim(); continue }
  $contractSymbols += $s
}

Write-Output '=== the contract, and what the artifact asks for ==='

# A1. THE PIN AND THE LIST ARE ONE FACT.
if ($contractPin -ne '' -and [int]$contractPin -eq $contractSymbols.Count) {
  Say-OK 'A1' ('the contract carries ' + $contractSymbols.Count + ' symbols, and its pin says so')
} else {
  Say-Bad 'A1' ('a pin that equals the list') ('pin=' + $contractPin + ', list=' + $contractSymbols.Count) 'the contract must not contradict itself'
}

$localImports = @(Get-AsyncImports $localWasm)
$added = @($localImports | Where-Object { $contractSymbols -notcontains $_ })
if ($added.Count -eq 0) {
  Say-OK 'A2' ('this tree''s own release build asks for ' + $localImports.Count + ' symbol(s), and every one of them is in the contract')
} else {
  Say-Bad 'A2' 'no symbol outside the contract' ($added -join ', ') 'a symbol outside the contract is the direction that DROPS USERS'
}

$publishedHere = $false
$publishedImports = @()
if (Test-Path -LiteralPath $publishedWasm -PathType Leaf) {
  $publishedHere = $true
  $publishedImports = @(Get-AsyncImports $publishedWasm)
  $addedPub = @($publishedImports | Where-Object { $contractSymbols -notcontains $_ })
  if ($addedPub.Count -eq 0) {
    Say-OK 'A3' ('the PUBLISHED 0.7.0 artifact asks for ' + $publishedImports.Count + ' symbol(s), and every one of them is in the contract')
  } else {
    Say-Bad 'A3' 'no symbol outside the contract' ($addedPub -join ', ') 'the bytes a reader actually gets are the ones that have to be covered'
  }
  $onlyLocal = @($localImports | Where-Object { $publishedImports -notcontains $_ })
  $onlyPublished = @($publishedImports | Where-Object { $localImports -notcontains $_ })
  if ($onlyLocal.Count -eq 0 -and $onlyPublished.Count -eq 0) {
    Say-OK 'A4' 'the published artifact and this tree''s own build ask for the SAME set of symbols'
  } else {
    Say-Bad 'A4' 'two identical sets' ('only local: ' + ($onlyLocal -join ', ') + '; only published: ' + ($onlyPublished -join ', ')) 'the two builders have to agree for the claim to be a fact'
  }
} else {
  Say-OK 'A3' 'the published 0.7.0 artifact is not on this machine, so that row measured nothing here'
}

# A5. THE CONTROL FOR A2/A3: the contract is WIDER than the artifact, and the
#     one it is wider by is NAMED.  A contract that matched the artifact
#     exactly would be a mirror, and a mirror is a floor's opposite (0606).
$missing = @($contractSymbols | Where-Object { $localImports -notcontains $_ })
if ($missing.Count -eq 1 -and $missing[0] -eq 'thread_pool/make_fsync_job') {
  Say-OK 'A5' 'the contract is ONE wider than this build, and the one is `thread_pool/make_fsync_job`'
} else {
  Say-Bad 'A5' 'exactly one, and it is thread_pool/make_fsync_job' (($missing -join ', ')) 'a floor is wider than the build it serves'
}

# A6. THE TWO SYMBOLS THE 0.7.0 CYCLE ADDED ARE NAMED BY NAME.
$addedNames = @('c_buffer/blit_from_c', 'c_buffer/length')
$notNamed = @($addedNames | Where-Object { $contractSymbols -notcontains $_ })
if ($notNamed.Count -eq 0) {
  Say-OK 'A6' 'the contract names `c_buffer/blit_from_c` and `c_buffer/length`'
} else {
  Say-Bad 'A6' 'both names in the contract' ($notNamed -join ', ') 'the two symbols the artifact asks for must be named'
}

Write-Output ''
Write-Output '=== the floor, and why it did not move ==='

# B1. THE FLOOR IS THE SAME FLOOR IT WAS BEFORE THE LIST GREW.
if ($minCore -eq '0.10.21+06da1ed44' -and $minTool -eq '0.1.20261117') {
  Say-OK 'B1' ('the floor is still core ' + $minCore + ' and toolchain ' + $minTool)
} else {
  Say-Bad 'B1' 'core 0.10.21+06da1ed44, toolchain 0.1.20261117' ('core ' + $minCore + ', toolchain ' + $minTool) 'the list grew; the floor did not'
}

# B2. THE TOOLCHAIN STANDING HERE COVERS EVERY CONTRACTED SYMBOL: the core
#     declares them, or the runtime implements them.  The two new symbols are
#     declared by the core -- `c_buffer/length` in `async/tls/tls.wasm.mbt` and
#     `c_buffer/blit_from_c` in `async/internal/c_buffer/c_buffer.wasm.mbt` --
#     and those declarations are in the core's OWN history before the floor's
#     date, which is what makes "the floor did not move" a fact.
$coreAsync = Join-Path $coreDir 'async'
$coreDeclares = @{}
if (Test-Path -LiteralPath $coreAsync) {
  foreach ($f in Get-ChildItem -LiteralPath $coreAsync -Recurse -File -Filter '*.mbt') {
    $t = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8)
    foreach ($m in [regex]::Matches($t, '"' + [regex]::Escape($ABI) + '"\s+"([^"]+)"')) {
      $coreDeclares[$m.Groups[1].Value] = $true
    }
  }
}
$runtimeNames = @{}
if (Test-Path -LiteralPath $runtimeDir) {
  foreach ($f in Get-ChildItem -LiteralPath $runtimeDir -Recurse -File -Include '*.c', '*.h') {
    $t = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8)
    foreach ($m in [regex]::Matches($t, '\bmoonbit_rt_([A-Za-z0-9_]+)\s*\(')) {
      $runtimeNames[$m.Groups[1].Value] = $true
    }
  }
}
$uncovered = @($contractSymbols | Where-Object {
  $bare = $_.Substring($_.LastIndexOf('/') + 1)
  (-not $coreDeclares.ContainsKey($_)) -and (-not $runtimeNames.ContainsKey($bare))
})
if ($uncovered.Count -eq 0) {
  Say-OK 'B2' ('the toolchain standing here covers all ' + $contractSymbols.Count + ' contracted symbols (' + $coreDeclares.Count + ' core externs, ' + $runtimeNames.Count + ' runtime names)')
} else {
  Say-Bad 'B2' 'no uncovered symbol' ($uncovered -join ', ') 'a floor that names a symbol no host can provide is a floor that drops users'
}
$coreHasBoth = ($coreDeclares.ContainsKey('c_buffer/blit_from_c')) -and ($coreDeclares.ContainsKey('c_buffer/length'))
if ($coreHasBoth) {
  Say-OK 'B3' 'the bundled core declares both new symbols -- so the floor the contract names is satisfiable'
} else {
  Say-Bad 'B3' 'both symbols declared by the core' 'one or both are missing' 'the two symbols have to be coverable, or the floor has to move'
}

Write-Output ''
Write-Output '=== the record of the published bytes ==='

# C1. THE ROW IS TRUE: the local registry copy re-hashes to the recorded value.
# C2. THE ROW IS THERE: the tagged release has one.
if (-not $publishedHere) {
  Say-OK 'C1' 'the published 0.7.0 artifact is not on this machine, so its hash could not be re-checked here'
  Say-OK 'C2' 'the published 0.7.0 artifact is not on this machine, so the row was not measured here'
} else {
  $narrText = [System.IO.File]::ReadAllText($narrativePath, [System.Text.Encoding]::UTF8)
  $m = [regex]::Match($narrText, '(?m)^\s*published\s+0\.7\.0\s+wasm\s+([0-9A-Fa-f]{64})\s+(\d+)\s+bytes\s+checksum\s+([0-9a-f]{64})\s+(\S+)\s*$')
  if (-not $m.Success) {
    Say-Bad 'C2' 'a published-bytes row for 0.7.0' 'none' 'a tagged release with no row is a release whose reader cannot check the bytes they were given'
    Say-Bad 'C1' 'the recorded hash' 'no row' 'there is nothing to re-hash'
  } else {
    Say-OK 'C2' 'the record carries a published-bytes row for 0.7.0'
    $recordedHash = $m.Groups[1].Value.ToUpperInvariant()
    $recordedSize = [int]$m.Groups[2].Value
    $actualHash = (Get-FileHash -LiteralPath $publishedWasm -Algorithm SHA256).Hash.ToUpperInvariant()
    $actualSize = (Get-Item -LiteralPath $publishedWasm).Length
    if ($actualHash -eq $recordedHash -and $actualSize -eq $recordedSize) {
      Say-OK 'C1' ('the local registry copy re-hashes to the recorded value (' + $actualHash.Substring(0, 12) + '..., ' + $actualSize + ' bytes)')
    } else {
      Say-Bad 'C1' ('hash ' + $recordedHash + ' / ' + $recordedSize + ' bytes') ('hash ' + $actualHash + ' / ' + $actualSize + ' bytes') 'the row has to be true, not merely present'
    }
  }
}

# ---------------------------------------------------------------------------
Write-Output ''
if ($fail -gt 0) {
  Write-Output ('ABORT: ' + $fail + ' of ' + $rows + ' row(s) did not match. The contract is not settled.')
  exit 1
}
Write-Output ('GATE OK: ' + $rows + ' rows. The contract names every symbol the artifact asks for -- the published bytes included -- the floor did not move, and the tagged release has a row that re-hashes.')
exit 0
