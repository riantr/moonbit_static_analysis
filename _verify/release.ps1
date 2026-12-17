# ONE local release entry point.
#
# WHY THIS FILE EXISTS. `.github/workflows/gate.yml` runs four commands -- fmt,
# check, one test target, one build. That is the floor CI enforces, and it is not
# wrong; it is just much smaller than what this project actually relies on. The
# mutation gates, the self-scan and the corpus comparison all run locally or not
# at all, so a regression in any of them reaches a tag behind a green CI badge.
# Every stage below is something this repository has been changed by before.
#
# The order is not arbitrary:
#
#   1. The suite is proven green BEFORE any mutation gate runs. A mutation count
#      against a red suite means nothing, and mutate_lib.ps1 aborts on a red
#      baseline for exactly that reason. Proving it here too means the failure is
#      reported as "the tests are red" rather than as fourteen confusing gates.
#   2. `moon fmt --check` runs first because a formatter that wants to rewrite a
#      file makes every later measurement a moving target.
#   3. The corpus comparison is last because it is the only stage needing a build,
#      and the slowest per unit of information.
#   4. The published-package self-scan sits after the mutation gates because it is
#      the one stage that depends on something outside this repository, so it should
#      not be reached until everything local is already known good.
#
# The mutation gates pin their own targets. 0412/0413 need wasm; 0423-0429 run js;
# 0418-0422 run wasm. That is not a detail to standardise away -- `src/sa` needs
# the async runtime, so on js those packages degrade and their tests do not run,
# and a js run of 0412 manufactures two false survivors. Each gate knows its own;
# this file does not second-guess it.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File _verify\release.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File _verify\release.ps1 -SkipMutations
#   powershell -NoProfile -ExecutionPolicy Bypass -File _verify\release.ps1 -SelfTest
param([switch]$SkipMutations, [switch]$AllowCorpusDrift, [switch]$SelfTest)

$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$moon = 'C:\Users\31379\.moon\bin\moon.exe'
$moonrun = 'C:\Users\31379\.moon\bin\moonrun.exe'
$repos = Join-Path $root '.repos'

# 0655. THE PRE-FLIGHT: A TREE WITH UNCOMMITTED SOURCE CHANGES IS NOT GATED.
#
# LOOP.md rule 19 says it: change `src/`, COMMIT, and only then run the full
# gate. The rule exists because this gate's mutating stages deliberately patch
# the real tree and then RESTORE it from the HEAD blob -- byte for byte,
# verified. That restore cannot tell "the file this stage mutated" from "a
# file you were working on": it restores EVERY file under `src/` that differs
# from HEAD.
#
# MEASURED 2026-11-28, the hard way. A measurement run of this increment was
# started on an UNCOMMITTED tree, and the harness self-test's restore put the
# four source files of the increment back to HEAD -- the whole `--out`
# implementation, 141 lines of it, gone -- while the gate printed
#
#     the tree is back at HEAD (restored 4 file(s), byte for byte)
#
# as if that were good news. It was not: the 0654 incident was REPORTED by
# the gate ("FAIL: the tree is not back at HEAD after the harness self-test:
# src/cli/SKILL.md"), and this one was DISCOVERED by the restore and announced
# as the restore's success. A gate that reports a loss as a success is worse
# than one that reports it as a failure, because the failure at least stops
# the run.
#
# So the gate asks BEFORE it starts. One question to git -- does `src/` differ
# from HEAD? -- and if it does, the run REFUSES to start and names the files.
# A gate that can only report a loss after the loss cannot prevent it.
#
# AND IT ONLY ABORTS ON A DEFINITE ANSWER. If git cannot read the tree -- no
# git, or a tree that is not a repository -- the pre-flight says so and lets
# the run continue: the stages that NEED git (the tree-restored checks and the
# release-freshness check) already fail loudly when it is missing, and a gate
# that refuses to start for a reason it cannot name is not a guard either.
$preFlight = @()
$preFlightRead = $true
try {
  $preFlight = @(& git -C $root diff --name-only HEAD -- src/ 2>&1)
  if ($LASTEXITCODE -ne 0) { $preFlightRead = $false }
} catch {
  $preFlightRead = $false
}
$preFlightFiles = @()
foreach ($pl in $preFlight) {
  $ps = ([string]$pl).Trim()
  if ($ps -eq '' -or $ps -match '^(warning|fatal|error):') { continue }
  $preFlightFiles += $ps
}
if ($preFlightFiles.Count -gt 0) {
  Write-Output ''
  Write-Output 'RELEASE GATE REFUSED TO START: the source tree has uncommitted changes.'
  foreach ($pf in ($preFlightFiles | Select-Object -First 8)) { Write-Output ('  ' + $pf) }
  Write-Output '  This gate restores `src/` from the HEAD blob after every mutating stage, so an'
  Write-Output '  uncommitted change under `src/` is DISCARDED, not measured. Commit first.'
  Write-Output '  (LOOP.md rule 19: change `src/`, commit, THEN run the full gate.)'
  exit 1
}
if (-not $preFlightRead) {
  Write-Output ''
  Write-Output 'NOTE: the pre-flight could not read `src/` against HEAD, so it could not prove the'
  Write-Output '  tree is committed. The stages that need git will say so if they need it.'
}

$script:results = @()
$script:stageOk = $true
$script:lastOk = $true

# WHY Stage RETURNS NOTHING AND ANSWERS IN $script:lastOk.
#
# The first version of this file read `if (-not (Stage 'name' { ... })) { $failed += 'name' }`.
# That never fails. In PowerShell a function's return value is EVERYTHING it wrote
# to the output stream, so a Stage that prints twelve lines returns an array of
# twelve things; that array is truthy whatever the stage did, `-not` makes it false,
# and `$failed` stays empty. Every stage below would have reported ok while failing,
# and the run would have printed RELEASE GATE PASSED with a red suite.
#
# This is the same trap that made `mutate_0429.ps1` exit 0 after aborting, and the
# same one `Write-MutationGateVerdict` carries a comment about: a function that both
# speaks and answers has to choose, and in PowerShell the speaking wins. So Stage
# only PRINTS, and the answer lives in a script-scope variable.
#
# -SelfTest exercises exactly that, below. A guard that has never been shown to go
# red is not a guard.
function Stage {
  param([string]$Name, [scriptblock]$Body)
  Write-Output ''
  Write-Output ('=== ' + $Name + ' ===')
  $t0 = Get-Date
  $script:stageOk = $true
  # 0609. A STAGE WHOSE CHILD WAS TERMINATED IS NOT A STAGE THAT FAILED, and
  # the row has to say which one it was.
  $script:stageKilled = $false
  $msg = ''
  try { $msg = (& $Body | Out-String) } catch { $msg = $_.Exception.Message; $script:stageOk = $false }
  $dt = [int]((Get-Date) - $t0).TotalSeconds
  if ($msg) { Write-Output $msg.TrimEnd() }
  $script:results += [pscustomobject]@{ Stage = $Name; Ok = $script:stageOk; Seconds = $dt }
  $verdictWord = 'ok'
  if (-not $script:stageOk) { $verdictWord = $(if ($script:stageKilled) { 'KILLED' } else { 'FAILED' }) }
  Write-Output ('  -> ' + $verdictWord + ", ${dt}s")
  $script:lastOk = $script:stageOk
}

# 0653. THE SCAN-RECORD FILTER, AS A FUNCTION, because a rule that lives inside
# a stage is a rule that cannot be shown to go red.
#
# WHAT IT DOES. The scan-record gate's child prints a lot: the evidence, the
# documents, the live scan, the staleness probe, and -- when the record has gone
# stale -- THE CANDIDATE, which is the block that carries the remedy: the
# header, the pin line to paste, and the instruction. This function takes the
# child's text and returns the lines this stage should print, and it ANSWERS
# whether the candidate block came through WHOLE.
#
# WHY IT IS NOT AN ALLOW-LIST. Until 0653 the stage filtered the child through
# an allow-list of line SHAPES, and the candidate block matched NONE of them:
# the block RAN -- the gate measured it, and the measurement was correct -- and
# was then DISCARDED by the parent. MEASURED: the child's raw output was 69
# lines, the allow-list kept 17, and the gate log held exactly those 17, and
# the 3 candidate lines were among the 46 dropped. The reader was told "the
# record is stale and must be re-measured" and shown NOTHING to paste. The
# gate's own header promises "WHEN IT HAS MOVED, THE STAGE PRINTS THE
# CANDIDATE", so the promise and the implementation disagreed -- and only a
# stale registry could ever tell.
#
# SO THE BLOCK IS PASSED THROUGH WHOLE, and the rule that it is passed through
# whole is an ASSERTION ABOUT ITS SHAPE: header, pin line, instruction. A wider
# allow-list would have fixed this one omission and left the next one silent.
function Select-ScanRecordLines {
  param([string]$Text)
  $lines = @()
  $candIn = 0
  $candOut = 0
  $candLines = @()
  $inCandidate = $false
  foreach ($ln in ($Text -split "`r?`n")) {
    $t = $ln.Trim()
    # THE SHAPE OF A CANDIDATE LINE, counted BEFORE any filtering happens.
    $isCand = $false
    if ($t -match '^=== the candidate:') { $isCand = $true }
    elseif ($t -match '^\$LUNAFLOW_SCAN\s*=') { $isCand = $true }
    elseif ($t -match '^Re-measure with it') { $isCand = $true }
    if ($isCand) { $candIn++ }
    if ($t -match '^=== the candidate:') {
      $inCandidate = $true
      $lines += $t
      $candOut++
      $candLines += $t
      continue
    }
    if ($inCandidate) {
      # The block is the header, the pin line and the instruction. Anything
      # else ends it.
      if ($t -match '^\$LUNAFLOW_SCAN\s*=' -or $t -match '^Re-measure with it') {
        $lines += $t
        $candOut++
        $candLines += $t
        continue
      }
      $inCandidate = $false
    }
    if ($ln -match '(live |latest of|compiler.s row|repos/ is untouched|LUNAFLOW SCAN|UNKNOWN|FAIL)') {
      $lines += $ln.Trim()
    }
  }
  $ok = $true
  $reason = ''
  if ($candIn -gt 0) {
    $hasHeader = ($candLines | Where-Object { $_ -match '^=== the candidate:' }).Count -gt 0
    $hasPin = ($candLines | Where-Object { $_ -match '^\$LUNAFLOW_SCAN\s*=' }).Count -gt 0
    $hasHow = ($candLines | Where-Object { $_ -match '^Re-measure with it' }).Count -gt 0
    if (-not ($hasHeader -and $hasPin -and $hasHow)) {
      $ok = $false
      $reason = ('the child printed ' + $candIn + ' candidate line(s) and this stage printed ' + $candOut + ' of them (header=' + $hasHeader + ', the pin line=' + $hasPin + ', the instruction=' + $hasHow + '). The remedy was measured and then hidden.')
    } elseif ($candIn -ne $candOut) {
      $ok = $false
      $reason = ('the child printed ' + $candIn + ' candidate line(s) and this stage printed ' + $candOut + '. The remedy was measured and then hidden.')
    }
  }
  return [pscustomobject]@{ Lines = $lines; CandIn = $candIn; CandOut = $candOut; Ok = $ok; Reason = $reason }
}

# THE 0652 SHAPE, KEPT AS THE CONTROL. This is the allow-list that dropped the
# candidate block. It is not called by the gate any more -- it is here so the
# self-test can prove, on the SAME input, that the old filter loses the remedy
# and the new one keeps it. A fix that is not shown to fix anything is a fix
# that is only believed.
function Select-ScanRecordLinesLegacy {
  param([string]$Text)
  $lines = @()
  foreach ($ln in ($Text -split "`r?`n")) {
    if ($ln -match '(live |latest of|compiler.s row|repos/ is untouched|LUNAFLOW SCAN|UNKNOWN|FAIL)') { $lines += $ln.Trim() }
  }
  return $lines
}

function Run-Moon {
  param([string[]]$MoonArgs)
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  $o = & $moon @MoonArgs 2>&1 | Out-String
  $code = $LASTEXITCODE
  $ErrorActionPreference = $prev
  # A `moon` stage is the LAST LINE OF DEFENCE, not the only one: if the command
  # did not run at all, `$LASTEXITCODE` is whatever the previous native call left
  # behind, and a stale 0 reads as a pass.
  if ($null -eq $code) { $code = 1 }
  Write-Output $o
  if ($code -ne 0) { $script:stageOk = $false; Write-Output ('moon exited ' + $code) }
}

function Run-Gate {
  param([string]$Path)
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $Path 2>&1 | Out-String
  $code = $LASTEXITCODE
  $ErrorActionPreference = $prev
  # KEEP THE WHOLE TRANSCRIPT. The filter below is for READING, not for evidence.
  #
  # Measured: a release run reported four gates FAILED (0433, 0434, 0441, 0442), and
  # every one of them passes standalone on the same tree with the same 626/626
  # baseline. Six gates have now flaked this way across two runs. The detail that
  # would have said WHY was thrown away twice: first by this filter, which kept the
  # verdict lines and dropped the per-mutation table behind them, and then by
  # `Select-Object -Last 70` over the run's own output. A failure that cannot be
  # diagnosed after the fact is not a measurement, so every gate's full text now
  # lands in _verify\_gatelogs\ and the run's transcript names the file on failure.
  $logDir = Join-Path $root '_verify\_gatelogs'
  if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir | Out-Null }
  $logName = [System.IO.Path]::GetFileNameWithoutExtension($Path)
  [System.IO.File]::WriteAllText((Join-Path $logDir ($logName + '.log')), $o, (New-Object System.Text.UTF8Encoding($false)))
  # The verdict lines, PLUS the per-mutation outcome. A gate that fails on a
  # COMPILE-ERR or on a survivor has to say WHICH mutation and what it got -- the
  # old filter printed the failure list naming mutations whose outcome it hid.
  foreach ($ln in ($o -split "`r?`n")) {
    if ($ln -match '^(GATE OK|GATE FAILED|ABORT|RELEASE GATE|  Baseline:|Pre-flight|=== mutation gate)' -or
        $ln -match '^\s+- ' -or
        $ln -match '^\s+(KILLED|SURVIVED|NO-OP|COMPILE-ERR|NO-RUN)\s') {
      Write-Output $ln
    }
  }
  if ($code -ne 0) {
    $script:stageOk = $false
    # 0609. A GATE THAT WAS TERMINATED PRODUCED NO VERDICT, AND NO VERDICT IS
    # NOT A FAILED GATE.
    #
    # MEASURED 2026-11-17: a release run's mutation gate died with exit
    # 0x40010004 (terminated) and every later stage's child died instantly
    # with 0xC0000409 -- the whole process tree was killed underneath the run.
    # The transcripts held no verdict, and the run reported TWELVE stages as
    # FAILED, which reads as a verdict about the code. It was not one: the
    # machine was killed, and a reader of that log would have gone looking for
    # a defect that does not exist.
    #
    # The exit code ALONE cannot carry this fact -- MEASURED: a child killed
    # with `taskkill /F` reports 1, the same as a gate that failed on purpose.
    # The TRANSCRIPT can: a gate that ran to its verdict prints "GATE OK" or
    # "GATE FAILED", and a gate that was terminated before it could speak
    # prints neither.
    $verdict = ''
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '^\s*GATE (OK|FAILED)\b') { $verdict = $Matches[1]; break }
    }
    # A gate whose OWN SCRIPT died is a different thing again: it ran, it
    # crashed, and it left a PowerShell error behind. That is the gate's own
    # fault and it is not the machine's.
    $crashed = ($o -match 'CategoryInfo|FullyQualifiedErrorId|Unhandled exception|At line:')
    if ($verdict -eq '') {
      if ($crashed) {
        Write-Output ('  [the gate produced NO verdict and CRASHED (exit ' + $code + '); full transcript: _verify\_gatelogs\' + $logName + '.log]')
      } else {
        $script:stageKilled = $true
        Write-Output ('  [the child was TERMINATED (exit ' + $code + ') and produced NO verdict -- this is NOT a verdict about the code; full transcript: _verify\_gatelogs\' + $logName + '.log]')
      }
    } elseif ($verdict -eq 'OK') {
      Write-Output ('  [the gate said GATE OK and exited ' + $code + ' -- the gate and its exit code disagree; full transcript: _verify\_gatelogs\' + $logName + '.log]')
    } else {
      Write-Output ('  [child exit ' + $code + '; full transcript: _verify\_gatelogs\' + $logName + '.log]')
    }
  }
}

# 0607. THE TREE MUST BE BACK WHERE IT WAS.
#
# MEASURED 2026-11-17: a release run reported 44 CONSECUTIVE mutation gates
# as FAILED, every one with "ABORT: the suite is RED on unmutated code", and
# every one with the SAME six failures -- the analyzer's region tests. The
# release gate's own `moon test --target js` in the SAME run was 1609/1609,
# the same gate standalone was 1609/1609 with all seven mutations KILLED, and
# the tree afterwards was byte-identical to HEAD.
#
# So the baseline was measuring a tree nobody intended to measure, and the
# harness's own comment names the mechanism: a RESTORE that throws leaves the
# target file MUTATED, and "it cannot see a SECOND process".
#
# The check is `git diff --name-only HEAD -- src/`, and git is the right
# reader for it: it normalises the line endings, so it reports a CONTENT
# change and nothing else, and it names the FILE. An untracked file under
# `src/` is not reported, which is right: an untracked scratch file is not a
# mutation.
#
# 0608. BUT A CHECK THAT CANNOT READ IS NOT A CLEAN TREE.
#
# MEASURED 2026-11-17, with this function's own body:
#
#     git works, the tree is clean         -> 0 files  -> the check passes
#     git works, the tree carries a mutant -> 1 file   -> the check fails and
#                                                              names it
#     git RUNS and EXITS NON-ZERO          -> 0 files  -> the check PASSES
#     git is NOT ON THE PATH               -> 0 files  -> the check PASSES
#
# The last two rows are the defect: the 0607 body ended with
# `if ($code -ne 0) { return @() }`, so a reader that could not read said
# nothing, and the caller could not tell "the tree is clean" from "the tree
# could not be read". "GIT FAILED IS NOT A VERDICT" was right and was applied
# in the one way that makes a broken reader look like a clean tree.
#
# AND IT WAS NOT HYPOTHETICAL. A release run on 2026-11-17 had its whole
# process tree killed underneath it: the mutation gate's child died with
# 0x40010004 (terminated), every later stage's child died instantly with
# 0xC0000409, and the `git` INSIDE this check was one of them. The check
# reported a tree that was still PATCHED as clean, the run carried on, and it
# ended with twelve failing stages and `src/sa/main.mbt` left MUTATED --
# `if show_notices || total <= 0` -> `if total <= 0` -- which a human found by
# hand afterwards.
#
# So the check now returns a VERDICT and not a list: Ok, Files, Reason. A
# reader that could not read says so, and the caller treats that as a FAILED
# MEASUREMENT. "The machine misbehaved" is not a verdict -- and a silent pass
# is not a verdict either.
function Get-SourceTreeDrift {
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  $files = @()
  $notes = @()
  $out = @()
  $code = $null
  $why = ''
  # GIT MUST BE THERE. A missing git is not a clean tree either, and the
  # command-not-found error does not set `$LASTEXITCODE`, so the exit code
  # alone cannot carry this fact.
  $gitCmd = Get-Command git -ErrorAction SilentlyContinue
  if ($null -eq $gitCmd) {
    $ErrorActionPreference = $prev
    return [pscustomobject]@{ Ok = $false; Files = @(); Reason = 'git is not on the PATH -- the tree could not be read' }
  }
  try {
    $out = @(& git -C $root diff --name-only HEAD -- src/ 2>&1)
    $code = $LASTEXITCODE
  } catch {
    $code = -1
    $why = $_.Exception.Message
  }
  $ErrorActionPreference = $prev
  foreach ($l in $out) {
    $s = ([string]$l).Trim()
    if ($s -eq '') { continue }
    # git writes its warnings and its errors to stderr, and they arrive here
    # merged in. A path under `src/` never begins with one of these words.
    if ($s -match '^(warning|fatal|error):') { $notes += $s; continue }
    $files += $s
  }
  if ($null -eq $code) { $code = 1; $why = 'git did not run at all' }
  if ($code -ne 0) {
    if ($why -eq '') { $why = 'git exited ' + $code }
    if ($notes.Count -gt 0) { $why = $why + ' -- ' + ($notes -join '; ') }
    return [pscustomobject]@{ Ok = $false; Files = @(); Reason = $why }
  }
  return [pscustomobject]@{ Ok = $true; Files = $files; Reason = '' }
}

# 0608. THE RESTORE MUST BE BYTE-FOR-BYTE, AND THE OLD ONE WAS NOT.
#
# MEASURED 2026-11-17: `git checkout HEAD -- src/` writes the file it restores
# with the CHECKOUT filter applied -- on this machine, CRLF -- while every
# other file under `src/` is LF and byte-identical to its blob. Measured on
# `src/core/core.mbt`: the blob is 61,242 bytes with 1,178 LF; after
# `git checkout HEAD -- src/` the file is 62,420 bytes with 1,178 CRLF and no
# LF at all -- and `git diff --name-only HEAD -- src/` says the tree is
# CLEAN. So the old restore rewrote 1,178 line endings, left the tree MIXED,
# and the check could not see it, because git reads the normalised tree.
#
# The blob is the truth, and it is read as BYTES.
function Get-HeadBlobBytes {
  param([string]$Rel)
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = 'git'
  $psi.Arguments = '-C "' + $root + '" cat-file blob "HEAD:' + $Rel + '"'
  $psi.UseShellExecute = $false
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $proc = New-Object System.Diagnostics.Process
  $proc.StartInfo = $psi
  [void]$proc.Start()
  $ms = New-Object System.IO.MemoryStream
  $proc.StandardOutput.BaseStream.CopyTo($ms)
  $err = $proc.StandardError.ReadToEnd()
  $proc.WaitForExit()
  if ($proc.ExitCode -ne 0) {
    throw ('git cat-file failed for ' + $Rel + ' (exit ' + $proc.ExitCode + '): ' + $err)
  }
  # The comma keeps the byte array an array. PowerShell unrolls a returned
  # array into the pipeline, and a byte[] that arrives one byte at a time is
  # an object[] of numbers, which WriteAllBytes cannot take.
  return ,$ms.ToArray()
}

function Get-Sha256OfBytes {
  param([byte[]]$Bytes)
  $h = [System.Security.Cryptography.SHA256]::Create()
  try { return [System.BitConverter]::ToString($h.ComputeHash($Bytes)).Replace('-', '') } finally { $h.Dispose() }
}

# Restore each named file from its HEAD blob, byte for byte, and VERIFY it.
# A restore that is not verified is a restore that might not have happened.
#
# 0608. IT PRINTS AND IT ANSWERS, SO IT DOES NOT DO BOTH. A function that
# speaks and answers has to choose, and in PowerShell the speaking wins: the
# answer would arrive as the last element of an array of messages. So the
# answer lives in a script-scope variable, exactly like `Stage`'s.
$script:restoreOk = $false
function Restore-SourceFiles {
  param([string[]]$Files)
  $script:restoreOk = $false
  foreach ($rel in $Files) {
    $path = Join-Path $root ($rel -replace '/', '\')
    $bytes = Get-HeadBlobBytes $rel
    [System.IO.File]::WriteAllBytes($path, $bytes)
    $want = Get-Sha256OfBytes $bytes
    $got = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
    if ($want -ne $got) {
      Write-Output ('      FAIL: the restore of ' + $rel + ' is not byte-for-byte (sha ' + $got + ' != ' + $want + ')')
      return
    }
  }
  $script:restoreOk = $true
}

# THE ONE CALL THE MUTATION LOOP AND THE HARNESS SELF-TEST MAKE. It prints its
# reading every time -- a green row that measured nothing is worth less than a
# red row that names its cause -- and it fails the gate it is about when the
# tree is not back where it was, or when the tree could not be read at all.
#
# 0608. The answer is `$script:treeRestoredOk`, for the reason above.
#
# 0646. AND THE READING IS ALSO KEPT WHERE NO ASSIGNMENT CAN SWALLOW IT.
#
# MEASURED on the third full run of this gate (2026-11-24): the run reported
# `RELEASE GATE FAILED: mutate-restore:0432, exit-code-aggregation`, and the
# log did not say WHICH FILE was still patched, or why the check could not read
# the tree -- it said only that a stage named `mutate-restore:0432` was red.
#
# The reason is one token. The mutation loop called
# `$treeOk = Assert-SourceTreeRestored (...)`, and in PowerShell an assignment
# CAPTURES what a function prints: the reading went into `$treeOk`, and
# `$treeOk` was never used again. The same function, called WITHOUT the
# assignment at the harness self-test, printed fine -- and the run's log
# carried exactly ONE "the tree is back at HEAD" line for EIGHTY-NINE gates,
# which is the one the uncaptured call had printed. Two call sites, one
# function, one of them swallowed.
#
# So the reading is now kept in `$script:treeRestoredDetail` as well, and the
# callers print it. The script-scope variable is not reachable by an
# assignment at the call site, so the culprit is named EVEN IF someone puts
# the capture back. A fix that has to be remembered is not a fix; a fix that
# cannot be undone by accident is a guard.
$script:treeRestoredDetail = ''
$script:treeRestoredOk = $false
function Assert-SourceTreeRestored {
  param([string]$Label)
  $script:treeRestoredOk = $false
  $script:treeRestoredDetail = ''
  $d = Get-SourceTreeDrift
  if (-not $d.Ok) {
    $script:treeRestoredDetail = 'the tree-restored check could not read the tree after ' + $Label + ': ' + $d.Reason
    Write-Output ('  FAIL: ' + $script:treeRestoredDetail)
    Write-Output '      A check that could not read is NOT a clean tree. This measurement is INVALID, not passed.'
    $script:stageOk = $false
    if ($script:results.Count -gt 0) { $script:results[$script:results.Count - 1].Ok = $false }
    return
  }
  if ($d.Files.Count -eq 0) {
    Write-Output ('  the tree is back at HEAD after ' + $Label + ' (0 file(s) differ)')
    $script:treeRestoredOk = $true
    return
  }
  $script:treeRestoredDetail = 'the tree is not back at HEAD after ' + $Label + ': ' + (($d.Files | Select-Object -First 8) -join ', ')
  Write-Output ('  FAIL: ' + $script:treeRestoredDetail)
  $d.Files | Select-Object -First 8 | ForEach-Object { Write-Output ('      ' + $_) }
  Write-Output '      A restore that throws leaves the file MUTATED, and the next gate then measures a'
  Write-Output '      tree nobody intended to measure. THIS gate is named; the file is restored from'
  Write-Output '      the HEAD blob, byte for byte, and the restore is verified.'
  $script:stageOk = $false
  if ($script:results.Count -gt 0) { $script:results[$script:results.Count - 1].Ok = $false }
  Restore-SourceFiles -Files $d.Files
  if (-not $script:restoreOk) {
    $script:treeRestoredDetail = 'the tree could not be restored byte-for-byte after ' + $Label
    Write-Output ('  FAIL: ' + $script:treeRestoredDetail)
    return
  }
  # AND THE RESTORE IS CHECKED, not assumed: the tree is read again.
  $after = Get-SourceTreeDrift
  if (-not $after.Ok) {
    $script:treeRestoredDetail = 'the tree could not be re-read after the restore of ' + $Label + ': ' + $after.Reason
    Write-Output ('  FAIL: ' + $script:treeRestoredDetail)
    return
  }
  if ($after.Files.Count -gt 0) {
    $script:treeRestoredDetail = 'the tree is STILL patched after the restore of ' + $Label + ': ' + ($after.Files -join ', ')
    Write-Output ('  FAIL: ' + $script:treeRestoredDetail)
    return
  }
  Write-Output ('      the tree is back at HEAD (restored ' + $d.Files.Count + ' file(s), byte for byte)')
}

function Read-TextWhenFree {
  # `Start-Process -Wait` waits for the PROCESS. It does not promise the
  # redirected output file's handle is already closed, and on this machine it is
  # not: the corpus stage died with
  #
  #   Exception calling "ReadAllText" with "1" argument(s): The process cannot
  #   access the file '...\rel_eebe873b\o.txt' because it is being used by another
  #   process.
  #
  # which reads as a corpus mismatch and is not one -- the comparison never ran.
  # A gate that reports a lock as a verdict is worse than a gate that fails loudly,
  # so this retries, and if it still cannot read the file it SAYS SO and names the
  # file instead of surfacing a bare .NET exception that says nothing about which
  # stage failed.
  param([string]$Path, [int]$Tries = 20)
  for ($i = 1; $i -le $Tries; $i++) {
    try {
      return [System.IO.File]::ReadAllText($Path)
    } catch [System.IO.IOException] {
      if ($i -eq $Tries) {
        throw ("could not read the redirected output after " + $Tries +
               " attempts: " + $Path + " -- the scanner's stdout was still locked." +
               " This is a harness failure, not a corpus result.")
      }
      Start-Sleep -Milliseconds (100 * $i)
    }
  }
}

function Scan-Tree {
  param([string]$Wasm, [string]$Path, [string]$Exclude = '', [string[]]$Extra = @())
  $dir = Join-Path $env:TEMP ('rel_' + [guid]::NewGuid().ToString('N').Substring(0,8))
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $out = Join-Path $dir 'o.txt'; $err = Join-Path $dir 'o.err'
  # THE PER-FILE PRINTING CAP IS LIFTED HERE, and it is lifted HERE rather than
  # in each caller because the cap is a property of the PRINTED output and not
  # of the measurement: the SUMMARY line is the same either way (MEASURED: the
  # seven corpus SUMMARYs and the self-scan SUMMARY are byte-identical with the
  # cap at 40 and at 1,000,000), while a count of RENDERED lines is only a fact
  # about the corpus if the cap is out of the way.
  #
  # `--no-auto-fetch-deps` is added for the same reason the measurement scripts
  # pass it: a release gate that can reach the network is a release gate whose
  # result depends on the network.
  #
  # 0542. `--exclude` is a THIRD argument and it exists for the SELF-SCAN only.
  # The own-source count is PUBLISHED ("Measured on this project's own source
  # (N files)"), and the working tree carries untracked scratch copies under
  # `_verify/` -- `_work_*.mbt`, this session's and earlier sessions' -- that
  # are not the project's source at all. Counting them made the published
  # number a property of the maintainer's scratch pile: MEASURED, the tree
  # scanned 212 files with 17 such copies present and 195 without them, while
  # `_verify/` holds ZERO tracked `.mbt` files (`git ls-files '_verify/*'`), so
  # excluding it removes nothing of the project.
  #
  # The pin was 211 at a time when the tree carried 16 copies, and the tree
  # carried 17 the next day -- so the number moved without a line of source
  # changing, which is the failure mode this pin exists to prevent. A published
  # number has to be reproducible from a CLEAN checkout, and this one now is.
  $args = @($Wasm, $Path, '--extern-iface-dir', $repos, '--no-auto-fetch-deps', '--findings-shown-per-file', '1000000')
  if ($Exclude -ne '') { $args += @('--exclude', $Exclude) }
  # 0553. THE EXTRA ARGUMENTS, for the modes that are not scans. The
  # `--ssa-cost` mode prints one line and stops, and it needs the same walk
  # over the same tree -- so it is the SAME function with one more flag, and
  # not a second walk that could disagree about which files are in the tree.
  if ($Extra.Count -gt 0) { $args += $Extra }
  Start-Process -FilePath $moonrun `
    -ArgumentList $args `
    -RedirectStandardOutput $out -RedirectStandardError $err -NoNewWindow -Wait | Out-Null
  return Read-TextWhenFree -Path $out
}

# THE ANALYZER'S NOTICE TABLE, and the numbers in it.
#
# 0506 changed the SHAPE of a scan's output. A notice is printed one per line
# only when it can HIDE a finding -- when its region lies inside some
# function's extent -- and every other notice is counted by shape in one
# `NOTICES` table at the end of the scan. So the RENDERED `ParseError` lines
# are no longer the notice count: they are the printed half of it, and a gate
# that kept counting them as the whole would come to disagree with the
# SUMMARY and blame the corpus.
#
# The TOTAL line carries the tree's whole notice count, and it is what the
# gate reads. Three numbers, from three different computations, and they must
# reconcile:
#
#     notices == printed + aggregated == the SUMMARY's `notices`
#     the rendered `notice:` lines == printed
#
# THE LAST ONE IS THE PROOF THAT NOTHING WAS DROPPED ON THE WAY. Every notice
# the analyzer counted as printed is on a line of the reader's screen, and
# every `notice:` line on the screen is one of them.
#
# 0508 CHANGED THE SPELLING, NOT THE CLAIM. Before the demotion the printed
# notices were the scope limits alone, so the gate counted the rendered
# `ParseError` lines and got the same set. The demotion put the low-confidence
# findings on a line of their own too -- a demotion that HID them would take
# the name and the place away -- so the count is of the RENDERED NOTICE lines
# now, and the ParseError family has its own check beside it: a defect of that
# family renders `error:`, and the count of those must be zero.
function Get-NoticeTable {
  param([string]$Text)
  $rows = @()
  foreach ($x in [regex]::Matches($Text, '(?m)^NOTICES\tcount=(\d+)\t(.+)$')) {
    $rows += [pscustomobject]@{ N = [int]$x.Groups[1].Value; Message = $x.Groups[2].Value }
  }
  $m = [regex]::Match($Text, '(?m)^NOTICES\tTOTAL\tnotices=(\d+)\tprinted=(\d+)\taggregated=(\d+)')
  if (-not $m.Success) {
    # No table at all: the tree has no notices to count.
    return [pscustomobject]@{ Present = $false; Notices = 0; Printed = 0; Aggregated = 0; Rows = $rows }
  }
  return [pscustomobject]@{
    Present = $true
    Notices = [int]$m.Groups[1].Value
    Printed = [int]$m.Groups[2].Value
    Aggregated = [int]$m.Groups[3].Value
    Rows = $rows
  }
}

# THE RENDERED NOTICE LINES, and the ParseError-FAMILY DEFECTS.
#
# 0508. THE DEMOTION CHANGED WHAT A NOTICE LINE IS, and this is where the gate
# learned it. Before 0508 the declared scope limit was the ONLY kind of notice,
# so "the rendered `ParseError` lines" and "the rendered notice lines" were the
# same set, and the gate could count one and compare it with the table's
# `printed`. After 0508 there are TWO kinds of notice on the reader's screen:
# the scope limit, which renders `(ParseError)`, and the low-confidence finding
# the analyzer does not stand behind, which renders its OWN family. So the
# count is of the NOTICE lines, and the ParseError family keeps a SEPARATE
# check.
#
# THE CHECK IS THE SAME CLAIM AS BEFORE, SPELLED DIFFERENTLY:
#
#     every ParseError-family finding in the tree renders `notice:`
#
# A genuine defect of that family renders `error:` -- the label the analyzer
# gives a finding it stands behind -- so a defect is counted here, and the
# count must be zero. The family is read from the line's PARENTHESES and never
# from its message: a message may carry parentheses of its own ("no method
# matching +(Struct)"), and a matcher that read the family out of the message
# would silently stop seeing the defects it is looking for.
function Get-NoticeLineCount {
  param([string]$Text)
  return @([regex]::Matches($Text, '(?m)^\d+:\d+ - notice: ')).Count
}

# 0603. THE DECK'S p.40 PAIR, as the analyzer prints it: the unchecked calls
# whose callee the `.mbti` declares a signature for, and how many of those
# signatures' arities agree with the call's own argument count.
#
# IT IS READ FROM THE ANALYZER'S OWN LINE, and not recomputed here, for the
# reason every other number in this file is not recomputed: a second
# implementation of the measurement is a second number that can disagree with
# the first.
function Get-IfaceSig {
  param([string]$Text)
  $m = [regex]::Match($Text, '(?m)^METRICS\tiface-sig\tavailable=(\d+)\tagrees=(\d+)')
  if (-not $m.Success) { return $null }
  return [pscustomobject]@{
    Available = [int]$m.Groups[1].Value
    Agrees = [int]$m.Groups[2].Value
  }
}

# 0616. THE SPLIT OF THE UNVERIFIED CALL SITES, as the analyzer prints it: five
# counters, one per reason the remainder can have.
#
# MEASURED 0616-11-20, one construct per file against a baseline of one
# checkable call, `n_calls - n_checked` has FIVE reasons -- and the sentence
# beside it named TWO of them for eight releases. The two it named are the only
# two that REPORT; the other three are SILENT, and they are the majority.
#
# IT IS READ FROM THE ANALYZER'S OWN LINE, for the reason every other number in
# this file is not recomputed: a second implementation of the measurement is a
# second number that can disagree with the first.
function Get-UnverifiedSplit {
  param([string]$Text)
  $m = [regex]::Match($Text, '(?m)^METRICS\tunverified-split\tsig-unknown=(\d+)\tnot-callable=(\d+)\tunresolved=(\d+)\tmethod=(\d+)\tdotdot=(\d+)\tsum=(\d+)\tnot-verified=(\d+)')
  if (-not $m.Success) { return $null }
  return [pscustomobject]@{
    SigUnknown = [int]$m.Groups[1].Value
    NotCallable = [int]$m.Groups[2].Value
    Unresolved = [int]$m.Groups[3].Value
    Method = [int]$m.Groups[4].Value
    DotDot = [int]$m.Groups[5].Value
    Sum = [int]$m.Groups[6].Value
    NotVerified = [int]$m.Groups[7].Value
  }
}

# 0616. THE SPLIT, AS THE PINS SPELL IT. One string, five fields and the
# remainder, in the order the analyzer prints them -- so a pin and a measurement
# are read the same way round.
function Get-SplitString {
  param($Split)
  return ('sig-unknown=' + $Split.SigUnknown +
          '|not-callable=' + $Split.NotCallable +
          '|unresolved=' + $Split.Unresolved +
          '|method=' + $Split.Method +
          '|dotdot=' + $Split.DotDot +
          '|not-verified=' + $Split.NotVerified)
}

# 0618. THE CALL METRICS ROW, as the analyzer prints it: the call sites the lens
# REACHED, how many of them it checked, the remainder, and the share it checked.
#
# IT IS READ FROM THE ANALYZER'S OWN LINE, for the reason every other number in
# this file is not recomputed: a second implementation of the measurement is a
# second number that can disagree with the first.
#
# AND THE SHARE IS QUOTED AS THE ANALYZER PRINTS IT. It is TRUNCATED, not rounded --
# 1122 of 5611 is 19.996 %, and the analyzer prints 19.9 % -- so a gate that re-derived
# it and rounded would disagree with the tool about a number the tool publishes.
function Get-CallsMetrics {
  param([string]$Text)
  $m = [regex]::Match($Text, '(?m)^METRICS\tcalls\tsites=(\d+)\tchecked=(\d+)\tnot-verified=(\d+)\tchecked-share=([\d.]+)%')
  if (-not $m.Success) { return $null }
  return [pscustomobject]@{
    Sites = [int]$m.Groups[1].Value
    Checked = [int]$m.Groups[2].Value
    NotVerified = [int]$m.Groups[3].Value
    Share = $m.Groups[4].Value
  }
}

# 0618. THE CALL METRICS, AS THE PIN SPELLS IT. One string, four fields, in the order
# the analyzer prints them -- so a pin and a measurement are read the same way round.
function Get-CallsString {
  param($Calls)
  return ('sites=' + $Calls.Sites +
          '|checked=' + $Calls.Checked +
          '|not-verified=' + $Calls.NotVerified +
          '|checked-share=' + $Calls.Share + '%')
}

# 0619. THE EMBEDDED SAMPLE SET, counted from the array the demo returns.
#
# THE COUNT IS TAKEN FROM THE SOURCE, not from a list written somewhere else: a second
# list is a second number, and two numbers about one set is a pair that can disagree.
# Each entry of the array is a ("<file>", <fn>) pair, one per line, and the count is
# the number of those lines.
function Get-EmbeddedSamples {
  param([string]$Text)
  $n = ([regex]::Matches($Text, '(?m)^\s*\("[^"]+",\s*\w+\),?\s*$')).Count
  return $n
}

# 0604. THE DECK'S p.57 QUESTION, as the analyzer prints it: the hand-modelled
# native surface measured against the DECLARED one.
#
# FIVE NUMBERS, and they are FIVE QUESTIONS rather than one ratio -- so they
# are read as five fields and compared as a tuple, in the order the analyzer
# prints them.
#
# IT IS READ FROM THE ANALYZER'S OWN LINE, for the reason every other number in
# this file is not recomputed: a second implementation of the measurement is a
# second number that can disagree with the first.
function Get-NativeSurface {
  param([string]$Text)
  $m = [regex]::Match($Text, '(?m)^METRICS\tnative-surface\t(.+)$')
  if (-not $m.Success) { return $null }
  $kv = @{}
  $order = @()
  foreach ($p in ($m.Groups[1].Value -split "`t")) {
    if ($p -match '^(modelled|declared|covered|missing|modelled-only)=(\d+)$') {
      $kv[$Matches[1]] = $Matches[2]
      $order += ($Matches[1] + '=' + $Matches[2])
    }
  }
  # The raw tuple, in the analyzer's own order, is what the pin carries: a pin
  # that re-ordered the fields would compare a different string to the same
  # numbers, and a reader would not be able to see which field moved.
  return [pscustomobject]@{
    Raw          = ($order -join '|')
    Modelled     = [int]$kv['modelled']
    Declared     = [int]$kv['declared']
    Covered      = [int]$kv['covered']
    Missing      = [int]$kv['missing']
    ModelledOnly = [int]$kv['modelled-only']
  }
}

# The ParseError-family findings that are NOT notices: a genuine defect of
# that family. Zero is the only acceptable answer, and it is measured on every
# tree the gate scans.
function Get-ParseErrorDefectCount {
  param([string]$Text)
  $n = 0
  foreach ($l in ($Text -split "`r?`n")) {
    if ($l.Contains('(ParseError)') -and -not $l.Contains(' - notice: ')) { $n++ }
  }
  return $n
}

# THE KIND of a notice: the construct its message names.
#
# ONE rule, here, and the gate FAILS on a message it cannot map. A new
# construct form that the README's table could not name has to be loud: a
# breakdown that quietly dropped it would leave the published table short a
# row without saying so.
function Get-NoticeKind {
  param([string]$Message)
  $i = $Message.IndexOf(' is outside the analyzed subset')
  if ($i -ge 0) { return $Message.Substring(0, $i) }
  # 0508. A notice that is NOT a scope limit is a DEMOTED FINDING -- the
  # low-confidence finding the analyzer does not stand behind. It is named as
  # such and not by its message: the message names a SYMBOL, and a table of
  # symbols is not a table of kinds.
  return 'demoted finding'
}

function Get-Summary {
  param([string]$Text)
  $s = ([regex]::Match($Text, '(?m)^SUMMARY.*$').Value) -replace "`t", ' '
  $s = $s -replace '^SUMMARY\s*', ''
  $s = $s -replace '\s*\(actionable.*$', ''
  return ((($s -split '\s+') | Where-Object { $_ -ne '' }) -join ' ')
}

Write-Output 'release gate'
Write-Output ('  repo    : ' + $root)
Write-Output ('  commit  : ' + (git rev-parse --short HEAD).Trim())
Write-Output ('  version : ' + (((Select-String -Path (Join-Path $root 'moon.mod') -Pattern '^version').Line) -replace '.*=\s*"|"'))

# --- the pins the early stages read --------------------------------------------
#
# WHY THIS BLOCK SITS HERE, ABOVE EVERY STAGE, AND NOT AT THE BOTTOM OF THIS
# FILE BESIDE $PINNED AND $PERFN. Because these four pins are read by stages
# that run EARLY, and PowerShell runs a script top to bottom.
#
# 0.4.34 shipped them at the bottom, next to the other pin tables, and the
# self-scan stage read every one of them as the EMPTY STRING: the own-source
# notice table was compared against "" and the corpus stage would have compared
# the ParseError total against "". The stage reported
#
#     FAIL: the own-source notice table drifted from the pin.
#         pinned :
#         actual : =0
#
# and the blank after "pinned :" is the whole diagnosis. The MEASURED values
# were right -- expression-level 123, declaration-level 1461, both exactly the
# pins -- and the gate was still red, because it was comparing against
# nothing. A gate that prints the pinned value NEXT TO the measured one turns
# "the number is wrong" into "the number was never read".
#
# => 判据: A PIN MUST BE DEFINED BEFORE THE STAGE THAT READS IT, AND A GATE
# THAT COMPARES AGAINST A MISSING PIN MUST SAY SO OUT LOUD. Two things made
# this findable in one reading of the log: the stage printed the pin beside
# the measurement, and the empty-pin guard below refuses to run at all.
#
# The corpus pins further down ($PINNED, $PERFN, $CONTROL_N) are read by LATER
# stages and are pinned at the point of use. These four are read by earlier
# ones, so they are pinned here.
#

# THE README'S OTHER PUBLISHED NUMBERS, pinned here for the same reason the
# corpus numbers are: they are MEASURED on every release gate, and the README
# gate DERIVES its expectations from this table.
#
# 0502 found the cost of not doing this. The README published a rendered
# `ParseError` count and a "what the suppression hides" pair, and BOTH were
# quoted from an OLDER mechanism: the first was measured before the `match`
# arms were read, the second before the suppression was narrowed per binding.
# Nothing noticed, because nothing re-measured them -- a published number that
# is not re-measured is a number that is wrong, and it is wrong silently.
#
#   $NOTICE_TOTAL    the notices over the seven pinned corpora AND this
#                    repository's own source, with the per-file printing cap
#                    lifted. Without the cap lifted this number is a property
#                    of the CAP and not of the corpus.
#
#                    IT WAS THE RENDERED `ParseError` LINES BEFORE 0506, and
#                    it is the tree's NOTICE COUNT now, because 0506 stopped
#                    rendering every notice: a notice is printed one per line
#                    only when it can hide a finding, and the rest are counted
#                    by shape. The number the README publishes did not move --
#                    the number of notices is the same -- but the MEASUREMENT
#                    that produces it did, and a measurement that reads a
#                    rendering the tool no longer produces measures nothing.
#   $SELF_NOTICES    the own-source notices by kind, the same cap-lifted
#                    measurement. The README's table IS this string, and the
#                    order is the order the README prints.
#   $SELF_PRINTED    the own-source notices that lie INSIDE some function's
#   $SELF_AGGREGATED extent -- the ones that can hide a finding, and are
#                    printed one per line -- and the ones that lie outside
#                    every function's extent, which hide nothing and are
#                    counted by shape.
#
#                    THE SPLIT IS THE ANALYZER'S OWN GEOMETRY, and it is not
#                    the shape-of-the-message proxy that used to stand in for
#                    it. The proxy put 1,023 of the core corpus's notices in
#                    the expression-level class and 9,073 in the other; the
#                    geometry puts 1,144 and 8,952. The geometry is right in
#                    BOTH directions: it counts 132 expression notices the
#                    proxy's list did not name, and it excludes 11 top-level
#                    expressions the proxy called expression-level.
# 0570. THE PIN MOVED, and the corpus moved with it: 19,697 -> 23,123. The
# re-pin to `moonbitlang/core 0.1.20261105+65efd5b93` brought a corpus that is
# 650 files larger (1,029 -> 1,679) and that carries 13,520 notices against the
# old one's 10,114. The seven corpora now carry 21,345 notices and this
# repository's own source carries 1,778, and the two add up to the eight trees.
# 0571. THE PIN MOVED AGAIN, 23,123 -> 23,151, and THIS TIME THE MOVEMENT IS
# THIS INCREMENT'S OWN SOURCE and not the corpus: the seven corpora carry
# 21,345 notices, exactly what they carried before, and this repository's own
# source carries 1,806 (it carried 1,778). The twenty-eight notices are the
# sign analysis's two source files and two test files, and the own-source table
# below says which kinds they are.
# 0572. THE PIN MOVED AGAIN, 23,151 -> 23,162, and THE MOVEMENT IS AGAIN THIS
# INCREMENT'S OWN SOURCE: the seven corpora carry 21,345 notices, exactly what
# they carried before, and this repository's own source carries 1,817 (it
# carried 1,806). The eleven notices are the reaching-definitions analysis's
# two files, and the own-source table below says which kinds they are: six
# `test` declarations, four anonymous function literals and one `type`
# declaration.
# 0576. THE PIN MOVED AGAIN, 23,213 -> 23,226, and THE MOVEMENT IS AGAIN THIS
# INCREMENT'S OWN SOURCE: the seven corpora carry 21,345 notices, exactly what
# they carried before -- each one still MATCHes its pinned baseline -- and this
# repository's own source carries 1,881 (it carried 1,868). The thirteen notices
# are the storeless model's two files, and the own-source table below says which
# kinds they are: ten `test` declarations, two `struct` declarations and one
# `type` declaration.
# 0582. THE PIN MOVED, 23,252 -> 23,259, and THE MOVEMENT IS THIS INCREMENT'S
# OWN SOURCE: the seven corpora carry 21,345 notices, exactly what they
# carried before -- each one still MATCHes its pinned baseline, MEASURED --
# and this repository's own source carries 1,914 (it carried 1,907). The
# 7 notices are the type-sensitivity variant and its test file, and the own-source table
# below says which kinds they are: one `struct` declaration and six `test` declarations.
# 0586. THE PIN MOVED, 23,259 -> 23,277, and THE MOVEMENT IS THIS INCREMENT'S
# OWN SOURCE: the seven corpora carry 21,345 notices, exactly what they
# carried before -- each one still MATCHes its pinned baseline, MEASURED --
# and this repository's own source carries 1,932 (it carried 1,914). The
# eighteen notices are the taint analysis and its test file, and the own-source
# table below says which kinds they are: fourteen `test` declarations and four
# `struct` declarations.
# 0587. THE PIN MOVED, 23,277 -> 23,287, and THE MOVEMENT IS AGAIN THIS
# INCREMENT'S OWN SOURCE and nothing else: the seven corpora carry 21,345
# notices, exactly what they carried before -- each one still MATCHes its
# pinned baseline, MEASURED -- and this repository's own source carries 1,942
# (it carried 1,932). The ten notices are the ten new `test` declarations in
# `src/pipeline/taintcheck_test.mbt`, and they are AGGREGATED, not printed:
# a test declaration sits outside every function's extent.
# 0588. THE PIN MOVED, 23,287 -> 23,290, and THE MOVEMENT IS THIS INCREMENT'S
# OWN SOURCE and nothing else: the seven corpora carry 21,345 notices, exactly
# what they carried before -- each one still MATCHes its pinned baseline,
# MEASURED -- and this repository's own source carries 1,945 (it carried 1,942).
# The three notices are the three new `test` declarations in
# `src/pipeline/taintdeck_test.mbt`, and they are AGGREGATED, not printed: a
# test declaration sits outside every function's extent.
# 0592. THE PIN MOVED, 23,290 -> 23,322, and THE MOVEMENT IS THIS INCREMENT'S
# OWN SOURCE and nothing else: the seven corpora carry 21,345 notices, exactly
# what they carried before -- each one still MATCHes its pinned baseline,
# MEASURED -- and this repository's own source carries 1,977 (it carried 1,945).
# The thirty-two notices are the Datalog engine, its reader and its test file,
# and they are ALL AGGREGATED: a declaration sits outside every function's
# extent, and the PRINTED half of the split did not move at all.
# 0593. THE PIN MOVED, 23,322 -> 23,332, and THE MOVEMENT IS THIS INCREMENT'S
# OWN SOURCE and nothing else: the seven corpora carry 21,345 notices, exactly
# what they carried before -- each one still MATCHes its pinned baseline,
# MEASURED -- and this repository's own source carries 1,987 (it carried 1,977).
# The ten notices are the pointer-analysis reading and its test file, and they
# are ALL AGGREGATED: a declaration sits outside every function's extent, and
# the PRINTED half of the split did not move at all.
# 0594. THE PIN MOVED, 23,332 -> 23,342, and THE MOVEMENT IS THIS INCREMENT'S
# OWN SOURCE and nothing else: the seven corpora carry 21,345 notices, exactly
# what they carried before -- each one still MATCHes its pinned baseline,
# MEASURED -- and this repository's own source carries 1,997 (it carried 1,987).
# The ten notices are the taint reading and its test file, and they are ALL
# AGGREGATED: a declaration sits outside every function's extent, and the
# PRINTED half of the split did not move at all.
# 0595. THE PIN MOVED, 23,342 -> 23,358, and THE MOVEMENT IS THIS INCREMENT'S OWN
# SOURCE and nothing else: the seven corpora carry 21,345 notices, exactly what
# they carried before -- each one still MATCHes its pinned baseline, MEASURED --
# and this repository's own source carries 2,013 (it carried 1,997).
# 0597. AND THE PIN MOVED AGAIN, 23,358 -> 23,373, and THE MOVEMENT IS THIS
# INCREMENT'S OWN SOURCE and nothing else: the seven corpora carry 21,345 notices,
# exactly what they carried before -- each one still MATCHes its pinned baseline,
# MEASURED -- and this repository's own source carries 2,028 (it carried 2,013).
# The fifteen notices are the exploded supergraph and its test file, and they are
# ALL AGGREGATED: a declaration sits outside every function's extent, so the PRINTED
# half of the split did not move at all.
# 0598. AND THE PIN MOVED AGAIN, 23,373 -> 23,379, and THE MOVEMENT IS THIS INCREMENT'S
# OWN SOURCE and nothing else: the seven corpora carry 21,345 notices, exactly what
# they carried before -- each one still MATCHes its pinned baseline, MEASURED -- and
# this repository's own source carries 2,034 (it carried 2,028). The six notices are
# the tabulation and its test file, and they are ALL AGGREGATED: a declaration sits
# outside every function's extent, so the PRINTED half of the split did not move.
# 0599. AND THE PIN MOVED AGAIN, 23,379 -> 23,387, and THE MOVEMENT IS THIS
# INCREMENT'S OWN SOURCE and nothing else: the seven corpora carry 21,345 notices,
# exactly what they carried before -- each one still MATCHes its pinned baseline,
# MEASURED -- and this repository's own source carries 2,042 (it carried 2,034).
# The eight notices are the distributivity test and its test file, and they are
# ALL AGGREGATED: a declaration sits outside every function's extent, so the
# PRINTED half of the split did not move.
# 0600. AND THE PIN MOVED AGAIN, 23387 -> 23397, and THE MOVEMENT IS THIS
# INCREMENT'S OWN SOURCE and nothing else: the seven corpora carry 21,345 notices,
# exactly what they carried before -- each one still MATCHes its pinned baseline,
# MEASURED -- and this repository's own source carries 2052 (it carried 2042).
# The TEN notices are the CFL-reachability layer and its test file, and they are
# ALL AGGREGATED: a declaration sits outside every function's extent, so the
# PRINTED half of the split did not move.
#
# AND THE COUNT OF TEN IS TEN, and the draft of this comment said "eight" when
# the increment was measured with seven test rows, which was already wrong --
# nine then, because the layer adds one enum and one struct as well. The
# arithmetic is the arithmetic: 2,042 + 8 test rows + 1 enum + 1 struct = 2,052.
# A comment that cannot be derived from the pins is a comment that rots, so it
# is derived here, and the correction is recorded in place.
# 0602. AND THE PIN MOVED AGAIN, 23397 -> 23406, and THE MOVEMENT IS THIS
# INCREMENT'S OWN SOURCE and nothing else: the seven corpora carry 21,345 notices,
# exactly what they carried before -- each one still MATCHes its pinned baseline,
# MEASURED -- and this repository's own source carries 2061 (it carried 2052).
# The nine notices are the soundiness layer and its test file, and they are ALL
# AGGREGATED: a declaration sits outside every function's extent, so the PRINTED
# half of the split did not move.
#
# AND THE COUNT OF NINE IS NINE, and the arithmetic is the arithmetic: 2,052 + 6
# test rows + 2 enums + 1 struct = 2,061. The layer adds the two enums of the
# deck's three-way verdict -- Soundiness and ExclusionCause -- and the one
# struct of an exclusion.
# 0604. AND THE PIN MOVED AGAIN, 23418 -> 23424, and THE MOVEMENT IS THIS
# INCREMENT'S OWN SOURCE and nothing else: the seven corpora carry 21,345
# notices, exactly what they carried before -- each one still MATCHes its
# pinned baseline, MEASURED -- and this repository's own source carries 2079
# (it carried 2073). The six notices are the native-surface layer and its test
# file, and they are ALL AGGREGATED: a declaration sits outside every
# function's extent, so the PRINTED half of the split did not move.
#
# AND THE COUNT OF SIX IS SIX: 5 test rows + 1 struct (NativeSurface) = 6.
# 0611. AND THE PIN MOVED AGAIN, 23424 -> 23436, and THE MOVEMENT IS THIS
# INCREMENT'S OWN SOURCE and nothing else: the seven corpora carry 21,345
# notices, exactly what they carried before -- each one still MATCHes its
# pinned baseline, MEASURED -- and this repository's own source carries 2091
# (it carried 2079). The twelve notices are the twelve new test declarations,
# and they are ALL AGGREGATED: a test declaration sits outside every
# function's extent, so the PRINTED half of the split did not move.
# 0613. AND THE PIN MOVED AGAIN, 23436 -> 23445, and THE MOVEMENT IS THIS
# INCREMENT'S OWN SOURCE and nothing else: the seven corpora carry 21,345
# notices, exactly what they carried before -- each one still MATCHes its
# pinned baseline, MEASURED -- and this repository's own source carries 2100
# (it carried 2091). The nine notices are the nine new test declarations,
# and they are ALL AGGREGATED: a test declaration sits outside every
# function's extent, so the PRINTED half of the split did not move.
# 0640. AND THE PIN MOVED AGAIN, 24110 -> 24130, and THE MOVEMENT IS TWO
# THINGS AND NOT ONE. The seven corpora carry 21,995 notices (they carried
# 21,982), and this repository's own source carries 2,135 (it carried 2,128).
#
# THE CORPUS HALF MOVED BY 13, AND THE MOVEMENT IS THE ANALYZER READING MORE
# CODE. `riantr/moonbit_labeler` 0.2.13 writes
#
#     let (annotations, bindings) : (Array[Annotation], Array[Binding]) =
#       parse_label_text(text, model.classes)
#
# at `app_moui/app.mbt:1851`, and until 0640 the analyzer stopped there --
# so everything below that line, and the 13 notices in it, were invisible. The
# other six corpora and `moonbit_core` carry byte-identical summaries.
#
# THE OWN-SOURCE HALF MOVED BY 7, and those 7 ARE THIS INCREMENT'S OWN SEVEN
# TEST DECLARATIONS: a test declaration sits outside every function's extent,
# so the PRINTED half of the split did not move because of them.
#
# AND THE SAME THING HAPPENED TO THE UNUSED-PARAMETER COUNT, IN THE OTHER
# DIRECTION. `measure_suppression_off.ps1` measures 701 UnusedLocal and 1,338
# UnusedParam, and the pin said 1,339. MEASURED BOTH WAYS: with this
# increment's parser change REVERTED, the measurement reads 701 / 1,339 -- the
# pin exactly -- and with it in place it reads 701 / 1,338. The ONE finding
# that disappeared is in `moonbit_labeler`, and it disappeared because the file
# it lives in is now READ PAST the line the parser used to stop at. So the fix
# REMOVED a false positive rather than adding one: reading more code is what
# let the analyzer see the read.
# 0648. AND AGAIN, AND THE MOVED HALF IS THE OWN-SOURCE ONE: 24149 -> 24176.
# The seven corpora did not move -- this increment changed no corpus -- and the
# own-source half moved by 27. THE RECONCILIATION IS EXACT, and it is worth
# writing down because every term of it is a fact about this increment:
#   +22  the new test declarations (outside every function's extent, so they
#        are counted by shape)
#   + 6  the type lens's notices on this tree's own SIX recursive types
#   - 3  the enum scope-limit notices the type lens REPLACED (EKind, SKind, Ty)
#   - 3  the struct scope-limit notices it replaced (Expr, ElseIf, Stmt)
#   + 1  `TypeKind`, the enum this increment added to src/ast/ast.mbt
#   + 1  `TypeDecl`, the struct it added there
#   + 2  the two structs in the new src/types/typegraph.mbt
#   + 1  the `if expression` in that file, which sits inside a function's
#        extent and is therefore PRINTED rather than aggregated
# The corpus stage re-measures the sum on every run, so this derivation is
# checked rather than trusted.
# 0700. AND THE TOTAL MOVED BY 54: 24106 -> 24160. The corpora did not change --
# their notices are the same seven numbers -- so the whole delta is this
# repository's own source, which grew by 54 aggregated notices (the new test
# files under src/lexer, src/parser and src/pipeline carry `test` declarations
# that sit outside every function's extent and are therefore COUNTED). The
# corpus stage re-measures the sum on every run, so this is checked, not trusted.
# 0671. AND THE EIGHT-TREE NOTICE TOTAL MOVED WITH INCREMENT 0670: 24160 -> 24170.
# The ten are the ten `test` declarations of `src/lexer/lexer_0670_test.mbt`,
# which 0670 added and whose pin was never carried along. Nothing said so, and
# LOOP rule 71 names the reason: this stage sits AFTER the pointer stage, and the
# pointer stage was red -- so "the gate did not say" was not "the gate checked".
# 0671 moved it, on the corpus stage's own measurement (24170 measured, not
# derived from the ten).
# 0677. AND THIS PIN WAS STALE BY 13 BEFORE 0677 TOUCHED IT. 0673 moved this
# repository's own notices 2251 -> 2264 (+13: eight `test` declarations, four
# type declarations and one `anonymous function literal`), and the eight-tree
# total was not re-measured afterwards: 0675 shipped as 0.7.2 without a full
# gate run, and 0676's gate run stopped at mutate:0502 before the corpus
# stage. MEASURED 2026-12-15 on the 0677 tree: own source 2276 (+12: 0677's
# two new test files, 7 + 4 tests, plus one `if expression` in src/sa/main.mbt)
# and the seven corpora 21946 (+27: ONLY moonbit_core moved, 14081 -> 14108,
# because the `..=` lexer and the tuple-paren `for` reader let 4 more core
# files parse -- 1696 -> 1700). The eight-tree sum: 2276 + 21946 = 24222. The
# corpus stage re-measures both halves on every run, so this is checked, not
# trusted.
$NOTICE_TOTAL = '24230'
# 0550. THE EIGHT-TREE SPLIT, and the gap it closes. 0547 recorded the gap in
# these words: "the EIGHT-TREE split is not -- `check_readme_links.ps1` checks
# the total and the own-source pair, and the '3,402 + 16,214' sentence is prose
# no gate reads. It was measured here by a script that mirrors the corpus
# stage, and that script is in `%TEMP%`, not in the repository. The next
# increment that moves it will have to measure it again."
#
# THIS INCREMENT IS THAT NEXT INCREMENT: two new files moved the own-source half
# of the split, so the number 0547 could not gate became a number that needed a
# gate. It is measured in the corpus stage -- which already reads each tree's
# `NOTICES` table -- and it is checked against the TOTAL as well, because a
# split that does not add up to the total is two numbers that happen to be
# printed next to each other.
#
# 0551. AND THE EIGHT TREES ARE SEVEN CORPORA PLUS THIS REPOSITORY'S OWN SOURCE.
# That is not a detail of the arithmetic, it is WHY the total moves with the
# own-source notices: 17,937 notices over the seven corpora + 1,704 over this
# repository's own source = 19,641. The seven corpora have not moved by a single
# notice -- each one MATCHes its pinned baseline -- and the total still moved by
# exactly the own-source delta, because the eighth tree IS this repository.
#
# AND THE PIN BELOW IS WHAT THE GATE READS, so a wrong one is a red row that
# names the drift rather than a number that is quietly wrong. It was red once,
# for exactly this reason, and the drift it reported (+11, all aggregated) was
# the ten new test declarations and the new `Bb` struct.
# 0552. AND THE SPLIT MOVED IN ONE HALF ONLY, and the reason is the geometry
# rather than a coincidence. The eight trees carry 19,657 notices now:
# 17,937 over the seven corpora (UNCHANGED -- each one still MATCHes its
# pinned baseline) + 1,720 over this repository's own source. The own-source
# half moved by exactly +16, and every one of those sixteen is AGGREGATED:
# they are the twelve new test declarations and the new struct and enum
# declarations of the 3AC layer, and a declaration sits OUTSIDE every
# function's extent, so it hides nothing and is counted by shape. The
# PRINTED half is 3,406 and it did NOT move, and that is the check that the
# two numbers are still the same fact: printed + aggregated must equal the
# total, and a printed notice is one that can hide a finding.
#
# AND THE `if expression` ROW DID NOT MOVE EITHER, which took a fix to
# achieve. The 3AC layer's first draft read `ir.insts.length()` inside an
# `if` USED AS A VALUE, and an `if` used as a value is outside the analysed
# subset -- so the analyzer never saw the read and reported `parameter 'ir'
# may not be used` for a parameter that is read on the next line. The fix was
# to make the `if` a STATEMENT, which put the read in a region the audit does
# read: the false positive is gone rather than re-pinned, and the own-source
# tree is one `if expression` notice lighter than the draft had it.
# 0570. THE SPLIT MOVED WITH THE CORPUS: 3,407 + 16,290 -> 3,956 + 19,167.
# The printed half grew by 549 and the aggregated half by 2,877, and the whole
# of the aggregated growth is the larger corpus -- a notice that hides nothing
# is still a notice, and the new corpus carries 3,406 more of them than the old
# one did. The printed half grew by less, because a printed notice is one that
# can hide a finding, and the new corpus's extra files are mostly declarations
# and test blocks.
# 0571. THE SPLIT MOVED WITH THE OWN SOURCE: 3,956 + 19,167 -> 3,963 + 19,188.
# The printed half grew by 7 and the aggregated half by 21, and the two are the
# own-source table's two movements: the seven CLOSURES the sign lattice and the
# sign transfer build sit INSIDE a function's extent, so they are printed one
# per line, while the nineteen new `test` declarations, the new `Sign` enum and
# the new `SignState` type sit outside every function's extent and are counted
# by shape. The corpora did not move.
# 0572. THE SPLIT MOVED WITH THE OWN SOURCE AGAIN: 3,963 + 19,188 ->
# 3,967 + 19,195. The printed half grew by 4 and the aggregated half by 7, and
# the two are the own-source table's two movements: the four CLOSURES the
# reaching-definitions lattice and transfer build sit INSIDE a function's
# extent, so they are printed one per line, while the six new `test`
# declarations and the new `DefSet` alias sit outside every function's extent
# and are counted by shape. The corpora did not move.
# 0576. THE SPLIT MOVED WITH THE OWN SOURCE AGAIN: 3,971 + 19,242 ->
# 3,971 + 19,255. The PRINTED half did not move AT ALL, and the aggregated half
# grew by thirteen, and the thirteen are the own-source table's three movements:
# the ten new `test` declarations, the two new `struct` declarations and the
# one new `type` declaration all sit OUTSIDE every function's extent, so they
# are counted by shape. The corpora did not move.
# 0582. THE SPLIT MOVED WITH THE OWN SOURCE: 3,971 + 19,281 ->
# 3,971 + 19,288. The PRINTED half did not move AT ALL, and the aggregated half grew by 7, and
# the one `struct` declaration and six `test` declarations are the own-source table's
# movements: the new declarations all sit OUTSIDE every function's
# extent, so they are counted by shape. The corpora did not move.
# 0586. THE SPLIT MOVED WITH THE OWN SOURCE: 3,971 + 19,288 ->
# 3,971 + 19,306. The PRINTED half did not move AT ALL, and the aggregated half
# grew by eighteen, and the eighteen are the own-source table's two movements:
# the fourteen new `test` declarations and the four new `struct` declarations
# all sit OUTSIDE every function's extent, so they are counted by shape. The
# corpora did not move.
# 0587. THE SPLIT MOVED WITH THE OWN SOURCE AGAIN: 3,971 + 19,306 ->
# 3,971 + 19,316. The PRINTED half did not move AT ALL -- and the reason is the
# FIX recorded at the own-source pins below, which took the own-source printed
# count back to 157 -- and the aggregated half grew by ten, and the ten are the
# ten new `test` declarations, which sit outside every function's extent. The
# corpora did not move.
# 0588. THE SPLIT MOVED WITH THE OWN SOURCE AGAIN: 3,971 + 19,316 ->
# 3,971 + 19,319. The PRINTED half did not move AT ALL, and the aggregated half
# grew by three -- the three new `test` declarations, which sit outside every
# function's extent and are therefore counted by shape. The corpora did not
# move.
# 0592. THE SPLIT MOVED WITH THE OWN SOURCE AGAIN: 3,971 + 19,319 ->
# 3,971 + 19,351. The PRINTED half did not move AT ALL -- and that is worth
# saying out loud, because it is the check that the movement is the new
# files' DECLARATIONS and not a new finding that hides one: all thirty-two are
# AGGREGATED, because a declaration sits outside every function's extent. The
# corpora did not move.
# 0593. AND IT MOVED AGAIN: 3,971 + 19,351 -> 3,971 + 19,361. The PRINTED half
# did not move AT ALL, for the same reason -- the ten new notices are the new
# file's declarations, and a declaration sits outside every function's extent.
# The corpora did not move.
# 0594. AND AGAIN: 3,971 + 19,361 -> 3,971 + 19,371. The PRINTED half did not
# move AT ALL, for the same reason. The corpora did not move.
# 0595. AND AGAIN: 3,971 + 19,371 -> 3,971 + 19,387. The PRINTED half did not move AT
# ALL, for the same reason -- a declaration sits outside every function's extent.
# The corpora did not move.
# 0597. AND AGAIN: 3,971 + 19,387 -> 3,971 + 19,402. The PRINTED half did not move AT
# ALL, for the same reason -- a declaration sits outside every function's extent.
# The corpora did not move.
# 0598. AND AGAIN: 3,971 + 19,402 -> 3,971 + 19,408. The PRINTED half did not move AT ALL, for
# the same reason. The corpora did not move.
# 0599. AND AGAIN: 3,971 + 19,408 -> 3,971 + 19,416. The PRINTED half did not move AT
# ALL, for the same reason. The corpora did not move.
# 0600. AND AGAIN: 3971 + 19416 -> 3971 + 19426. The PRINTED half did not move AT
# ALL, for the same reason. The corpora did not move.
# 0602. AND AGAIN: 3971 + 19426 -> 3971 + 19435. The PRINTED half did not move AT
# ALL, for the same reason. The corpora did not move.
# 0603. AND AGAIN: 3972 + 19435 -> 3972 + 19446. The PRINTED half moved by ONE --
# the 0603 layer's own call to the new lens is inside a function's extent -- and
# the AGGREGATED half by ELEVEN.
# 0604. AND AGAIN: 3972 + 19446 -> 3972 + 19452. The PRINTED half did not move AT
# ALL, for the same reason -- a declaration sits outside every function's extent.
# The corpora did not move.
# 0611. AND AGAIN: 3972 + 19452 -> 3972 + 19464. The PRINTED half did not move
# AT ALL, for the same reason -- the twelve new test declarations sit outside
# every function's extent, so they are counted by shape and not printed. The
# corpora did not move.
# 0613. AND AGAIN: 3972 + 19464 -> 3972 + 19473. The PRINTED half did not move
# AT ALL, for the same reason -- the nine new test declarations sit outside
# every function's extent, so they are counted by shape and not printed. The
# corpora did not move.
# 0640. AND AGAIN, AND THIS TIME THE PRINTED HALF DID MOVE: 4021 + 20089 ->
# 4034 + 20096. The AGGREGATED half moved by 7 -- this increment's own seven
# test declarations, which sit outside every function's extent, exactly as
# 0611 and 0613 recorded. The PRINTED half moved by 13, and THAT is the corpus
# half: `riantr/moonbit_labeler` 0.2.13's `app_moui/app.mbt` is now read PAST
# the annotated `let` at line 1851, so the notices below that line -- which
# sit inside function extents, and are therefore printed -- are visible for
# the first time. The other six corpora and `moonbit_core` did not move.
# 0648. AND AGAIN, AND THIS TIME THE ARITHMETIC WAS WRONG. The eight trees are
# the seven corpora PLUS this repository's own source, and the own-source half
# moved by +1 printed and +26 aggregated: the 26 are the 22 new test declarations
# and the type lens's six notices, less the six scope-limit notices the type
# lens REPLACED (all aggregated), and the 1 printed notice is the `if expression`
# in the new src/types/typegraph.mbt, which sits inside a function's extent. The
# seven corpora did not move. MEASURED 2026-11-26 over the eight trees:
# 4035 printed + 20141 aggregated = 24176, which is the eight-tree total.
#
# THE FIRST VERSION OF THIS PIN WAS WRONG, and it is written down here because
# the WAY it was wrong is the point. It said 4193 + 22137: the old eight-tree
# total plus THE NEW ABSOLUTE VALUE of the own-source half (159 and 2022),
# where it had to be the old eight-tree total plus the DELTA. A pin that is the
# sum of two halves moves by the CHANGE in the half that moved -- adding that
# half's new value instead double-counts the whole half.
#
# AND THE SUM DID NOT CLOSE: 4193 + 22137 = 26330, against a pinned eight-tree
# total of 24176. Nothing was looking at THAT, because the corpus stage checks
# the MEASURED split against the MEASURED total (both fine) and the pinned
# split against the MEASURED split (a mismatch -- but found seventy minutes
# later, in the corpus stage, and reported as "corpus drift": the verdict was
# right and the accusation was wrong). The pin-reconciliation guard below now
# checks the PINS against each other, before any stage runs.
# 0677. AND AGAIN: 4055 -> 4074 (+19). The stale 0673 half is +1 (a printed
# notice 0673 put inside a function's extent); 0677's own half is +18: own
# source 160 -> 161 (the one new `if expression` in src/sa/main.mbt) and
# moonbit_core 1774 -> 1791 (the four files that now parse). The other six
# corpora did not move: they were already parsed 100 %. 4074 + 20148 = 24222
# = $NOTICE_TOTAL.
$NOTICE_SPLIT_PRINTED = '4074'
# 0700. AND THE AGGREGATED HALF MOVED WITH IT: 20051 -> 20105. The PRINTED half
# did not move (4055): a notice is printed only when it sits inside a function's
# extent, and the notices this increment added are all outside one.
# 0671. The ten new notices are AGGREGATED, not printed: 20105 -> 20115, and the
# printed half stays at 4055. That is the geometry 0506 pinned -- a `test`
# declaration at module level is outside every function's extent, so it hides
# nothing and is counted by shape instead of printed.
# 0677. AND WITH IT: 20115 -> 20148 (+33). The stale 0673 half is +12 (the
# aggregated `test` and type declarations); 0677's own half is +21: own source
# 2104 -> 2115 (the 11 new `test declaration` notices: 7 in
# parser_0677_test.mbt, 4 in sa_0677_test.mbt) and moonbit_core 12307 -> 12317
# (+10). 4074 + 20148 = 24222 = $NOTICE_TOTAL.
# 0679. AND WITH IT: 20148 -> 20156 (+8), all of it own source and all of it
# aggregated: the merged 0.7.3 line brought src/parser/parser_0673_test.mbt
# (+6 `test declaration`) and this release's provenance.mbt adds two `const`
# declarations (ANALYZER_NAME, ANALYZER_VERSION) (+2). Printed stays 4074.
# 4074 + 20156 = 24230 = $NOTICE_TOTAL.
$NOTICE_SPLIT_AGGREGATED = '20156'
# 0542. THE OWN-SOURCE PINS, and the CONVENTION they were measured under.
#
# The count is the number of files the self-scan READS, and the self-scan now
# excludes `_verify/` -- the directory that holds this gate, the NARRATIVE and
# the untracked scratch copies of earlier sessions' source. MEASURED: with the
# copies present the tree scanned 212 files and without them 195, while
# `_verify/` holds ZERO tracked `.mbt` files, so the exclusion removes nothing
# of the project.
#
# IT WAS NOT A COSMETIC CHANGE. The pinned 211 was the project's 195 plus 16
# scratch copies, and the next session's tree carried 17 -- so the published
# "Measured on this project's own source (N files)" moved with the
# maintainer's scratch pile and with nothing else. A published number has to
# be reproducible from a clean checkout, and this one now is.
#
# The count still includes `src/lexer/lexer_0488_test.mbt`, which is untracked
# on purpose: its own header says it is a stub kept so that a file which cannot
# compile does not sit in the tree, and that it must never be committed.
# 0570. THE OWN-SOURCE PINS MOVED, and the movement is this increment's own
# source: 218 -> 220 files (the two new test files), 138 -> 142 printed, 1,622
# -> 1,636 aggregated, and 1,760 -> 1,778 notices. The `if expression` row moved
# 95 -> 99, and every one of the four is an `if` USED AS A VALUE that this
# increment added to the analyzer's own source -- three in `lexer.mbt` (the
# hex-float reader picks its reader with one, the mantissa split with another)
# and one in `parser.mbt` (the catch arm's guard). An `if` used as a value is
# outside the analysed subset, so the analyzer says so about its own code.
# 0571. THE OWN-SOURCE PINS MOVED, and the movement is this increment's own
# source again: 220 -> 224 files (the sign domain, its test file, the emitter
# and its test file), 142 -> 149 printed, 1,636 -> 1,657 aggregated, and 1,760
# -> 1,806 notices. The `test declaration` row is 1534 -> 1553 (the nineteen new
# rows), `anonymous function literal` is 34 -> 41 (the seven closures the sign
# lattice and the sign transfer build), `enum declaration` is 22 -> 23 (the
# `Sign` enum) and `type declaration` is 3 -> 4 (the `SignState` alias). Every
# other row is where it was.
# 0572. THE OWN-SOURCE PINS MOVED, and the movement is this increment's own
# source again: 224 -> 226 files (the reaching-definitions analysis and its
# test file), 149 -> 153 printed, 1,657 -> 1,664 aggregated, and 1,806 -> 1,817
# notices. The `test declaration` row is 1553 -> 1559 (the six new rows),
# `anonymous function literal` is 41 -> 45 (the four closures the set lattice
# and the transfer build), and `type declaration` is 4 -> 5 (the `DefSet`
# alias). Every other row is where it was.
# 0576. THE OWN-SOURCE PINS MOVED, and the movement is this increment's own
# source again: 234 -> 236 files (the storeless model and its test file),
# 1,711 -> 1,724 aggregated, and 1,868 -> 1,881 notices. The `test declaration`
# row is 1590 -> 1600 (the ten new rows), `struct declaration` is 83 -> 85 (the
# `SsResult` and `SsState` structs) and `type declaration` is 6 -> 7 (the
# `SsPts` alias). The PRINTED half did not move, at 157, because every one of
# the thirteen new declarations sits OUTSIDE every function's extent. Every
# other row is where it was.
# 0582. THE OWN-SOURCE PINS MOVED, and the movement is this increment's own
# source again: 242 -> 244 files (the type-sensitivity variant and its test file),
# 1,750 -> 1,757 aggregated, and 1,907 -> 1,914 notices. The notice table's
# moving rows are one `struct` declaration and six `test` declarations.
# The PRINTED half did not move, at 157.
# 0586. THE OWN-SOURCE PINS MOVED, and the movement is this increment's own
# source again: 244 -> 246 files (the taint analysis and its test file),
# 1,757 -> 1,775 aggregated, and 1,914 -> 1,932 notices. The notice table's
# moving rows are the `test declaration` row (1625 -> 1639, the fourteen new
# rows) and the `struct declaration` row (92 -> 96, the `TaintSpec`, the
# `TaintFlow`, the `TaintResult` and the `SourceSite`). The PRINTED half did
# not move, at 157, because every one of the eighteen new declarations sits
# OUTSIDE every function's extent.
# 0587. THE OWN-SOURCE PINS MOVED, and the movement is this increment's own
# source again: 246 -> 248 files (the taint producer and its test file),
# 1,775 -> 1,785 aggregated, and 1,932 -> 1,942 notices. The notice table's
# ONLY moving row is the `test declaration` row (1639 -> 1649, the ten new
# rows).
#
# AND THE `if expression` ROW WENT 100 -> 101 -> 100, which is the FIX this
# increment made and not a pin that moved twice. The new `taint` parameter of
# `analyze` read only inside an `if` USED AS A VALUE -- a region the frontend
# discards, and therefore a region the analyzer's OWN audit cannot see -- so
# the region suppression hid it and the suppression-off measurement counted it
# (UnusedParam 1,343 -> 1,344). 0552 named this shape and 0586 refused to
# write it; the fix is 0552's, the branches became STATEMENTS (`run_pipeline`
# returns early), and the check that the fix landed is that the PRINTED half
# is back at 157 and the suppression-off pair went DOWN to 694 / 1,341.
# 0592. THE OWN-SOURCE PINS MOVED, and the movement is this increment's own
# source: 249 -> 252 files (the Datalog engine, its reader and its test file),
# 1,788 -> 1,820 aggregated, and 1,945 -> 1,977 notices. The PRINTED half did
# NOT move, and that is the interesting part: the notice table's `if expression`
# row went 100 -> 102 and then BACK to 100, because the two `if`s it went up for
# were the two `if`s used as VALUES in this increment's own source -- and the
# 0552 precedent says an `if` used as a value is outside the analysed subset,
# so the analyzer reported the two variables those `if`s read as UNUSED. Those
# are FALSE POSITIVES, and a false positive is FIXED and never pinned: both `if`s
# became `match`es, the two variables are read again, and the printed half is
# back where it was.
# 0593. THE OWN-SOURCE PINS MOVED AGAIN, and the movement is this increment's own
# source: 252 -> 254 files (the pointer-analysis reading and its test file),
# 1,820 -> 1,830 aggregated, and 1,977 -> 1,987 notices. The PRINTED half did
# NOT move again, and the notice table's ONLY moving rows are the `test`
# declaration row (1,672 -> 1,680, the eight new rows) and the `struct`
# declaration row (105 -> 107, the two new structs) -- and a declaration sits
# OUTSIDE every function's extent, so it hides nothing.
# 0594. AND THEY MOVED AGAIN: 254 -> 256 files (the taint reading and its test
# file), 1,830 -> 1,840 aggregated, and 1,987 -> 1,997 notices. The PRINTED half
# did NOT move AGAIN, and the notice table's ONLY moving rows are the `test`
# declaration row (1,680 -> 1,688, the eight new rows) and the `struct`
# declaration row (107 -> 109, the two new structs).
# 0595. AND THEY MOVED AGAIN: 256 -> 258 files (the deck's first chapter, counted),
# 1,840 -> 1,856 aggregated, and 1,997 -> 2,013 notices. The PRINTED half did NOT move AGAIN, and the
# notice table's moving rows are the `test` declaration row (1,688 -> 1,699, the new
# rows), the `struct` declaration row (109 -> 111, the two new structs) and the
# `enum` declaration row (29 -> 32, the three new enums).
# 0597. AND THEY MOVED AGAIN: 258 -> 260 files (the exploded supergraph and its test
# file), 1,856 -> 1,871 aggregated, and 2,013 -> 2,028 notices. The PRINTED half did
# NOT move AGAIN, and the notice table's moving rows are the `test` declaration row
# (1,699 -> 1,710, the eleven new rows) and the `struct` declaration row (111 -> 115,
# the four new structs).
# 0598. AND THEY MOVED AGAIN: 260 -> 262 files (the tabulation and its test file),
# 1,871 -> 1,877 aggregated, and 2,028 -> 2,034 notices. The PRINTED half did NOT move
# AGAIN, and the notice table's moving rows are the `test` declaration row
# (1,710 -> 1,715, the five new rows) and the `struct` declaration row (115 -> 116,
# the one new struct).
# 0599. AND THEY MOVED AGAIN: 262 -> 264 files (the distributivity test and its
# test file), 1,877 -> 1,885 aggregated, and 2,034 -> 2,042 notices. The PRINTED
# half did NOT move AGAIN, and the notice table's moving row is the `test`
# declaration row (1,715 -> 1,723, the eight new rows).
# 0600. AND THEY MOVED AGAIN: 264 -> 266 files (the CFL-reachability layer and its
# test file), 1885 -> 1895 aggregated, and 2042 -> 2052 notices. The PRINTED half did NOT
# move AGAIN, and the notice table's moving rows are the `test` declaration row
# (1723 -> 1731, the eight new rows), the `enum` declaration row (32 -> 33, the
# one new enum) and the `struct` declaration row (116 -> 117, the one new struct).
# 0602. AND THEY MOVED AGAIN: 266 -> 268 files (the soundiness layer and its test
# file), 1895 -> 1904 aggregated, and 2052 -> 2061 notices. The PRINTED half did NOT
# move AGAIN, and the notice table's moving rows are the `test` declaration row
# (1731 -> 1737, the six new rows), the `enum` declaration row (33 -> 35, the two
# new enums) and the `struct` declaration row (117 -> 118, the one new struct).
# 0603. AND THEY MOVED AGAIN: 268 -> 271 files (the signature layer and its two
# test files), 1904 -> 1915 aggregated, and 2061 -> 2073 notices. The PRINTED half
# moved by ONE, and the notice table's moving rows are the `test` declaration row
# (1737 -> 1746, the nine new rows), the `if expression` row (100 -> 101, the new
# lens's own `if` used as a value) and the `struct` declaration row (118 -> 120,
# the two new structs).
# 0604. AND THEY MOVED AGAIN: 271 -> 273 files (the native-surface layer and its
# test file), 1915 -> 1921 aggregated, and 2073 -> 2079 notices. The PRINTED half
# did NOT move AT ALL, and the notice table's moving rows are the `test`
# declaration row (1746 -> 1751, the five new rows) and the `struct` declaration
# row (120 -> 121, the one new struct).
# 0611. AND THEY MOVED AGAIN: 273 -> 275 files (the advice table's test file
# and the renderer's test file), 1921 -> 1933 aggregated, and 2079 -> 2091
# notices. The PRINTED half did NOT move AT ALL, and the notice table's moving
# row is the `test` declaration row (1751 -> 1763, the twelve new rows) and
# NOTHING ELSE -- the other eight rows are byte-identical.
# 0613. AND THEY MOVED AGAIN: 275 -> 276 files (this increment's own test
# file), 1933 -> 1942 aggregated, and 2091 -> 2100 notices. The PRINTED half
# did NOT move AT ALL, and the notice table's moving row is the `test`
# declaration row (1763 -> 1772, the nine new rows) and NOTHING ELSE -- the
# other eight rows are byte-identical.
# 0614. AND THEY MOVED DOWN, 276 -> 275, and THE MOVEMENT IS NOT A SOURCE
# CHANGE AT ALL: no file was added and none was removed from the COMMITTED
# tree. The scan was reading `src/lexer/lexer_0488_test.mbt` -- an UNTRACKED,
# comment-only stub that `.moonignore` names as "must never ship" -- so the
# count described the LOCAL tree and not the package. MEASURED before the fix:
# the package held 275 source files, a clean checkout of HEAD held 275, and
# the scan read 276. The stub is deleted and the count is 275, and the new
# gate row compares the files the scan READ with the files the committed
# tree HOLDS, so an untracked file under `src/` can never move this number
# again without the gate naming it.
#
# 0640. AND THEY MOVED, AND THE MOVEMENT IS THIS INCREMENT'S OWN FILE AND
# ITS OWN SEVEN TESTS: 280 -> 281 files, the `test` declaration row
# 1800 -> 1807, and the aggregated half 1970 -> 1977. The PRINTED half did
# NOT move at all (158 is 158), because a `test` declaration sits outside
# every function's extent -- and that is the same shape 0613 and 0614
# recorded, for the same reason.
#
# AND THE OTHER THREE ROWS ARE BYTE-IDENTICAL: `anonymous function literal`
# 48, `if expression` 101, `short lambda` 8, `try expression` 1,
# `struct declaration` 121, `enum declaration` 35, `type declaration` 7 and
# `const declaration` 7. The parser change adds NO notice to this tree --
# this repository's own source writes no `let <pattern> : <type> = ...` --
# so the analyzer's own reading of itself did not move.
# 0648. AND AGAIN: 284 -> 288. Four new files under src/ -- the type graph and
# its test, the parser's test and the pipeline's test.
# 0670. AND AGAIN: 295 -> 296. One new file under `src/`: the ten tests of
# this increment's own guard, `src/lexer/lexer_0670_test.mbt`.
# MEASURED with the gate's own command against the tree's own build.
# 0673. AND AGAIN: 296 -> 297. The new file is NOT 0673's: it is 0675's,
# `src/pipeline/pipeline_0675_test.mbt`. 0675 was released as 0.7.2 WITHOUT a
# full gate run, so nothing re-measured this pin then; 0673 then edited only
# files that already existed (`src/flow/*`, `src/sa/*`). MEASURED on a
# `git archive HEAD` copy, so the number does not depend on the working tree.
# 0677. AND AGAIN: 297 -> 299. The two new files are 0677's own guard tests,
# `src/parser/parser_0677_test.mbt` and `src/sa/sa_0677_test.mbt`.
# 0679. AND AGAIN: 299 -> 300. The new file is NOT this release's: it is
# `src/parser/parser_0673_test.mbt`, brought in by the 0.7.3 merge (bd0e46a).
# The analyzer-name change left provenance.mbt the same file count it was.
$SELF_FILES = '300'
# 0648. AND THE TABLE GREW A KIND. The type lens's own notice is a scope limit
# with its own wording, so it is counted under its own kind: `recursive type
# declaration`, SIX of them -- the recursive types in this tree's own source
# (EKind, Expr, ElseIf, SKind, Stmt in src/ast/ast.mbt and Ty in
# src/types/types.mbt). The six scope-limit notices the type lens REPLACED are
# gone from their old kinds, which is why `enum declaration` reads 33 and not
# 35 and `struct declaration` reads 121 and not 121+2.
# 0670. AND THE TABLE'S ONE MOVING ROW. `test declaration` 1908 -> 1918:
# the TEN tests this increment added, each one a `test` declaration the
# frontend reads and does not analyse -- so each one is a scope-limit
# notice, and the notice table counts them by kind.
# THE OTHER NINE ROWS ARE BYTE-IDENTICAL, and the kind SET did not change
# either (`anonymous function literal` 48, `if expression` 102, `short
# lambda` 8, `try expression` 1, `struct declaration` 121, `enum
# declaration` 33, `type declaration` 7, `const declaration` 7,
# `recursive type declaration` 6) -- so the fix changed no notice in this
# tree but the one the new tests are.
# 0673. AND FOUR ROWS MOVED, ALL OF THEM BY DECLARATIONS THIS PROJECT ADDED:
# `test declaration` 1918 -> 1926 (+8: 0675's new file holds FIVE `test`
# declarations, 0673 took `src/flow/ir_test.mbt` from 12 to 15), `struct
# declaration` 121 -> 123 (+2: `pub(all) struct DeclineCount` in
# `src/flow/ir.mbt` by 0673, `priv struct PendingBind` in `src/walk/walk.mbt`
# by 0675), `enum declaration` 33 -> 35 (+2: `pub(all) enum Decline` by 0673,
# `priv enum BindOrigin` by 0675), and `anonymous function literal` 48 -> 49.
# THE OTHER SIX ROWS ARE BYTE-IDENTICAL (`const declaration` 7, `if
# expression` 102, `recursive type declaration` 6, `short lambda` 8, `try
# expression` 1, `type declaration` 7).
# THE ARITHMETIC THAT MAKES THIS A COUNT AND NOT A COINCIDENCE: the total went
# 2251 -> 2264, and 8 + 2 + 2 + 1 = 13. It also splits the way the printer
# says it must: `printed` +1 (the anonymous function literal, which sits inside
# a function's extent) and `aggregated` +12 (the eight tests and the four type
# declarations, none of which can hide a finding).
# AND THE `.mbti` MIRROR DOES NOT DOUBLE-COUNT: `Decline` and `DeclineCount`
# each appear TWICE in the diff -- once in `src/flow/ir.mbt` and once in
# `src/flow/pkg.generated.mbti` -- and the table moved by ONE each, so a
# declaration repeated in an interface file does not add a notice. Counting
# the diff lines instead of the declarations would have predicted +3 and +3.
# 0677. AND THE TABLE MOVED IN TWO CELLS: `test declaration` 1926 -> 1937
# (+11: seven tests in src/parser/parser_0677_test.mbt, four in
# src/sa/sa_0677_test.mbt) and `if expression` 102 -> 103 (the
# `let after = if ..` in src/sa/main.mbt). The other eight cells did not move,
# and the cells add up to 2276 = the SUMMARY's `notices=` (49 + 7 + 35 + 103 +
# 6 + 8 + 123 + 1937 + 1 + 7 = 2276).
# 0679. AND THE TABLE MOVED IN TWO CELLS: `test declaration` 1937 -> 1943
# (+6: src/parser/parser_0673_test.mbt, from the 0.7.3 merge) and
# `const declaration` 7 -> 9 (+2: src/sa/provenance.mbt's new private
# ANALYZER_NAME and ANALYZER_VERSION). The cells add up to 2284 = the
# SUMMARY's `notices=` (49 + 9 + 35 + 103 + 6 + 8 + 123 + 1943 + 1 + 7 = 2284).
$SELF_NOTICES = 'anonymous function literal=49|const declaration=9|enum declaration=35|if expression=103|recursive type declaration=6|short lambda=8|struct declaration=123|test declaration=1943|try expression=1|type declaration=7'
# 0648. AND AGAIN: 158 -> 159 printed, 1996 -> 2022 aggregated. The printed one
# is the `if expression` in the new src/types/typegraph.mbt, which sits inside
# a function's extent and can therefore hide a finding.
# 0673. AND IT MOVED BY ONE: 159 -> 160. The notice that can hide a finding is
# the `anonymous function literal` 0675 added in `src/walk/walk.mbt` -- it sits
# inside a function's extent, so it is printed per line rather than aggregated.
# Every other notice either side added is a declaration or a test body, which
# lie outside every function's extent.
# 0677. AND IT MOVED BY ONE: 160 -> 161. The new printed notice is the
# `if expression` in src/sa/main.mbt (`let after = if show_unreliable && ..`),
# which sits inside a function's extent and is therefore printed per line.
$SELF_PRINTED = '161'
# 0670. AND WITH IT: 2082 -> 2092 aggregated. The ten `test declaration`
# notices are aggregated ones -- a test body lies outside every function's
# extent, so they hide nothing and are counted by shape rather than
# printed. The PRINTED half did not move (159): a notice is printed only
# when it sits inside a function's extent, and the ten new ones are not.
# 0673. AND WITH IT: 2092 -> 2104. The twelve aggregated ones are the eight
# `test declaration` notices (five in 0675's new test file, three in 0673's
# `ir_test.mbt`) and the four type declarations (`Decline`, `DeclineCount`,
# `BindOrigin`, `PendingBind`). MEASURED, and it closes the pair: 160 + 2104 =
# 2264, which is the `notices=` the same scan prints, and the pin cannot be
# moved on one half alone without breaking that sum.
# 0677. AND WITH IT: 2104 -> 2115. The eleven aggregated ones are the new
# `test declaration` notices (7 + 4 in 0677's two test files). The pair closes:
# 161 + 2115 = 2276 = the scan's own `notices=`.
# 0679. AND WITH IT: 2115 -> 2123 (+8: six `test declaration` from the merged
# parser_0673_test.mbt, two `const declaration` from provenance.mbt). Printed
# stays 161. The pair closes: 161 + 2123 = 2284 = the scan's own `notices=`.
$SELF_AGGREGATED = '2123'
#   $SELF_SAMPLES  the embedded sample set the CLI demo runs over: the entries of
#                  `src/samples/samples.mbt`'s `all()` array.
#
# 0619. AND IT IS PINNED BECAUSE A SHIPPED DOCUMENT QUOTES IT. `EXTENSIONS.md` ships,
# and it presents itself as this project's file-kind CONTRACT, and one of its sections
# is a table of HOW STRONG EACH CHECK'S EVIDENCE IS -- the table a reader consults to
# decide how far to trust the analyzer. Its `.mbt` row said the evidence was "6 embedded
# samples + 75 unit tests".
#
# MEASURED: the 75 was exact at `919819f` (2026-10-06, release 0.3.3) -- that commit
# carried exactly 75 `test` declarations -- and the tree now carries 1,800 of them. So
# the table understated this project's own test evidence for the `.mbt` check by a
# factor of 24, and NOTHING READ IT: the READMEs' numbers are derived from this file's
# pins, and `EXTENSIONS.md` was read by exactly ONE gate, which reads only its PATHS.
#
# THE COUNT IS TAKEN FROM THE ARRAY, not from a list written somewhere else -- so
# adding a sample moves the number, and the pin, and the document with it.
$SELF_SAMPLES = '6'
#   $SELF_CALLS    the `METRICS calls` row over this repository's own source: the
#                  sites the lens reached, the ones it checked, the remainder, and
#                  the share it checked.
#
# 0618. AND THIS ROW IS PINNED BECAUSE A SHIPPED DOCUMENT QUOTES IT. `SKILL.md` --
# which ships, and which a reader is sent to -- shows the `--metrics` block as the
# example of what it looks like, and it showed this tree as 194 files, 5048 sites,
# 415 checked and an 8.2 % adequacy. MEASURED 0618-11-20, the tree is 280 files,
# 5611 sites, 1122 checked and 19.9 %. The block in that document had drifted, and
# NOTHING CHECKED IT: the README's numbers are derived from this file's pins, and
# `SKILL.md` was checked for exactly one thing -- the `moonx ... @version` install
# command. So the row had no pin, and a number with no pin is a number that rots.
#
# THE SHARE IS THE ANALYZER'S OWN, TRUNCATED: 1122 of 5611 is 19.996 %, and the
# analyzer prints 19.9 %. It is pinned as printed, because the analyzer publishes it.
#
# 0640. AND THE ROW MOVED, AND IT MOVED BECAUSE THIS INCREMENT ADDED A FILE:
# 5611 -> 5619 sites and 4489 -> 4497 not-verified, with `checked` UNCHANGED at
# 1122 and the share UNCHANGED at 19.9 %. The eight new sites are this
# increment's own test file's calls, and every one of them is a method call
# the lens cannot type -- so the `method` row of the eight-tree split moved
# with it and nothing else did.
# 0648. AND AGAIN: sites 5625 -> 5677, checked 1122 -> 1131, not-verified
# 4503 -> 4546. The new call sites are the type graph's own calls plus the
# parser's new readers; the checked share is unchanged at 19.9%.
# 0670. AND AGAIN: 5797 -> 5798 sites, 4552 -> 4553 not verified. ONE new
# call site, in the new test file, and it is one the lens could not type.
# The checked share did not move (21.4%), and the row still adds up.
# 0673. AND AGAIN, BY THE CALLS THE TWO INCREMENTS' NEW TESTS MAKE: 5798 ->
# 5829 sites, 1245 -> 1250 checked, 4553 -> 4579 not verified. THE ROW'S OWN
# ARITHMETIC HOLDS: checked + not-verified = 1250 + 4579 = 5829 = sites. And
# the share did NOT move: 1245/5798 = 21.47 %, 1250/5829 = 21.44 %, and both
# round to the pinned 21.4 % -- so this is 31 more call sites whose 5 checked
# and 26 unchecked split in the same proportion as before, which is what
# "the tests call things" looks like and is NOT what "the lens learned to
# check" would look like.
# 0677. AND AGAIN: 5829 -> 5858 sites, 1250 -> 1253 checked, 4579 -> 4605 not
# verified. THE ROW'S OWN ARITHMETIC HOLDS: 1253 + 4605 = 5858 = sites. The
# share moved by one tenth: 1250/5829 = 21.44 %, 1253/5858 = 21.39 %, which
# the analyzer's integer division prints as 21.3 % (it was 21.4 %). The delta
# is 0677's two new test files (29 sites: 3 checked, 26 not verified);
# --show-unreliable itself adds no call site.
# 0679. AND THE CHECKED HALF MOVED WITH THE MERGE: 1253 -> 1255 checked,
# 4605 -> 4603 not verified, sites 5858 unchanged (5858 - 1255 = 4603). Two
# sites moved from not-verified to checked; the share moved one tenth back,
# 1255/5858 = 21.42 %, printed 21.4 % (it was 21.3 %). The analyzer-name
# change adds no call site.
$SELF_CALLS = 'sites=5858|checked=1255|not-verified=4603|checked-share=21.4%'
#   $SELF_UNCHECKED  the `unchecked=` on this tree's own SUMMARY: the number of call
#                   VISITS the lens could not type, counted before de-duplication.
#
# 0618. AND IT IS PINNED FOR THE SAME REASON AS THE ROW ABOVE. `SKILL.md` uses it to
# show that the SUMMARY's `unchecked=` and the metrics row's `not-verified=` are two
# DIFFERENT UNITS -- the naive subtraction of one from the other is negative, and the
# negative number is the tell. That subtraction was quoted as -16 in `SKILL.md`, and it
# is -100 today: 5611 sites, 1122 checked, and 4589 unchecked VISITS.
#
# THE TWO NUMBERS ARE DELIBERATELY NOT RELATED. `sites` counts a call ONCE; `unchecked`
# counts a VISIT, and a call in a block's tail position is typed twice. So the
# subtraction is not an arithmetic identity and never was, and pinning it as if it were
# would be pinning a nonsense number.
#
# 0640. AND IT MOVED, 4589 -> 4597, with the same eight new visits the `sites` row
# records: this increment's own test file is a test file, and a test body is
# visited by the lens even though its body is outside the analyzed subset.
# 0648. AND AGAIN: 4605 -> 4649. The visits the type lens could not type grew
# with the four new files.
# 0670. AND AGAIN: 4748 -> 4749. One more VISIT the lens could not type --
# the same one call site, counted in the other unit.
# 0673. AND AGAIN: 4749 -> 4781, by the same two increments' new tests. This
# is `SUMMARY`'s `unchecked=`, which counts VISITS undeduplicated, so it is NOT
# the `not-verified=4579` of the row above and the 32 is not the 26: the
# analyzer's own METRICS line says the two are not arithmetically related, and
# moving this pin by the other row's delta would be a coincidence dressed as a
# derivation.
# 0677. AND AGAIN: 4781 -> 4810 (+29). This is the VISITS count, so it is
# NOT the 26 that the `not-verified` row above moved by -- the analyzer's own
# METRICS line says the two are not arithmetically related.
# 0679. AND AGAIN: 4810 -> 4808 (-2). The SUMMARY's `unchecked=` moved the
# other way from the `sites` row (which stayed 5858): two VISITS the type lens
# could not type became typed. The SKILL.md subtraction (sites - checked -
# unchecked) is 5858 - 1255 - 4808 = -205, the same negative tell as before.
$SELF_UNCHECKED = '4808'
#   $SELF_SURFACE   the deck's p.57 question over this repository's own source:
#                   the hand-modelled native surface measured against the
#                   DECLARED one.
#
# 0604. AND THIS ROW IS ZERO IN THREE OF ITS FIVE FIELDS, and that is the
# MEASUREMENT rather than a failure: this repository declares NO method of the
# forty built-in types, so there is nothing for its own interfaces to carry and
# the whole of the hand-modelled table is outside what the target declares.
# The corpus table below is where the surface is actually declared -- and it is
# declared by exactly ONE of the eight trees, because the built-in surface is
# the STANDARD LIBRARY's, and only the standard library declares it.
$SELF_SURFACE = 'modelled=1344|declared=0|covered=0|missing=0|modelled-only=1344'
#   $SURFACE_DECLARED   the deck's p.57 question, over the EIGHT trees: how many
#   $SURFACE_COVERED     methods they declare for the forty built-in types, how
#   $SURFACE_MISSING     many of those the hand-written table holds, and how
#                        many it does not.
#
# 0604. AND THE EIGHT-TREE AGGREGATE, over the seven corpora AND this
# repository's own source -- the three numbers that VARY, because `modelled` is
# the analyzer's constant and `modelled-only` is the table's size less what
# each tree declares.
#
# 1,133 declared, of which 1,076 the hand-written table holds and 57 it does
# not. THE 57 ARE A FALLBACK GAP AND NOT A LIVE FALSE POSITIVE, and that is
# MEASURED rather than assumed: none of the 57 appears in an `undefined
# function` finding, because the interfaces carry them.
#
# THE PER-CORPUS TABLE that this aggregate is made of is `$PINNED_SURFACE`,
# further down beside `$TARGETS`.
$SURFACE_DECLARED = '1163'
$SURFACE_COVERED = '1072'
$SURFACE_MISSING = '91'
#   $IFACE_SIG_AVAILABLE   the deck's p.40 pair, over the eight trees: how many
#   $IFACE_SIG_AGREES      of the cross-file calls the type lens could NOT check
#                          have a callee whose `.mbti` declares a signature, and
#                          how many of those signatures' arities AGREE with the
#                          call's own argument count.
#
# 0603. MEASURED over the eight trees, and the FIRST number is the point of the
# increment: the reflective target WAS resolvable -- the `.mbti` declares the
# parameter list -- and the reader used to throw that list away. So every one
# of these calls had a target whose shape was known and the analyzer never
# read it.
#
# AND THE SECOND NUMBER IS THE DECK'S PRECISION FIGURE: "Infer 50 reflective
# target methods and 48 methods are true!" An inference with no precision is
# a guess, so the two are counted together.
#
# AND THE 679 THAT DISAGREE ARE NOT AN ARITHMETIC BUG. The interface table is
# FLAT: every `.mbti` under `.repos` is merged into ONE table and a `.mbti`
# declares its names unqualified, so a name declared in one package can match
# a call in another. MEASURED: moonbit_image declares NO `.mbti` of its own and
# 73 of its 74 targets disagree, while the corpora that declare their own
# interfaces agree at 77-80%. So the disagreement rate is a property of the
# TABLE, and it is precisely the deck's p.39 warning -- an inferred target has
# to be constrained by its TYPE, not by its name alone. That is why 0603 COUNTS
# the inference and does not ENFORCE it.
#
# 0604. AND THE PAIR MOVED BY THREE: 2958 -> 2961 and 2279 -> 2282. The three
# are this repository's own source, which is the only tree whose SOURCE changed:
# the 0604 layer calls the new lens three times inside a function's extent, and
# all three of those calls have a callee the `.mbti` declares a signature for
# whose arity agrees. The corpora did not move, and the corpora are the ones the
# pair is about.
# 0700. AND THE PAIR MOVED AGAIN: 2930 -> 2943 and 2269 -> 2281. The eight trees'
# source did not change; what changed is the ANALYZER, which now indexes the
# TOOLCHAIN'S OWN CORE INTERFACES as well (the `IFACE indexed the toolchain's own
# core interfaces` row the scan prints). So a cross-file callee that the lens
# could not resolve before now has a `.mbti` to declare it, and thirteen more of
# them have a signature whose arity agrees with the call.
# 0677. AND THE PAIR MOVED DOWN: 2943 -> 2941 and 2281 -> 2280. The four core
# files that now parse (1696 -> 1700) took `moonbit_core` from 383 to 381
# available and from 314 to 313 agreeing; the other six corpora and this
# repository's own source (available 229, agrees 229) did not move. MEASURED
# by the corpus stage's own GET-IFACE-SIG over the seven corpora:
# 1936+133+74+132+56+0+381 = 2712, + 229 = 2941; 1504+104+1+84+45+0+313 = 2051,
# + 229 = 2280.
$IFACE_SIG_AVAILABLE = '2941'
$IFACE_SIG_AGREES = '2280'
# 0616. THE SPLIT OF THE UNVERIFIED CALL SITES, pinned over the SEVEN CORPORA
# and over the EIGHT TREES (the corpora and this repository's own source).
#
# TWO PINS AND NOT ONE, because the README publishes TWO numbers: the seven
# corpora on their own, and this repository's own source on its own. One pin
# would leave one of them un-measured, and a published number with nothing that
# re-measures it is a number that drifts.
#
# MEASURED 0616-11-20 with the 0616 analyzer over the seven pinned corpora:
# 31,058 not-verified call sites, of which 21,350 are a METHOD call -- the
# class the old sentence never named, and 68.7 % of the whole.
# 0700. AND AGAIN, AND BOTH HALVES MOVED: the seven corpora did not change --
# their half moved because the ANALYZER changed, and what it changed is the
# toolchain's own core interfaces being indexed too. The corpora half:
# not-callable 7670 -> 5491, method 21288 -> 21743, sig-unknown 1929 -> 1938,
# not-verified 31013 -> 29298; unresolved 19 and dotdot 107 are unchanged.
# 0677. AND AGAIN, BY THE FOUR CORE FILES THAT NOW PARSE (1696 -> 1700): the
# seven-corpora half reads sig-unknown 1938 -> 1936, not-callable 5491 ->
# 5503, unresolved 19 -> 18, method 21743 -> 21699, dotdot 107 (unchanged),
# not-verified 29298 -> 29263. The six other corpora are byte-identical; the
# whole delta comes from `moonbit_core` (414 / 3107 / 18 / 11539 / 49 /
# 15127). THE IDENTITY HOLDS: 1936 + 5503 + 18 + 21699 + 107 = 29263.
$UNVERIFIED_SPLIT_CORPORA = 'sig-unknown=1936|not-callable=5503|unresolved=18|method=21699|dotdot=107|not-verified=29263'
# 0648. AND AGAIN, AND THE OWN-SOURCE HALF IS THE WHOLE STORY: the seven
# corpora did not move. sig-unknown 2132 and unresolved 16 and dotdot 104 are
# unchanged; not-callable 8145 -> 8147 and method 25164 -> 25205 are the
# own-source half (500 not callable and 3855 a method call there, against 498
# and 3814 before); not-verified 35561 -> 35604.
# 0700. AND THE OWN-SOURCE HALF MOVED WITH IT: not-callable 477 -> 413,
# method 3868 -> 3937, sig-unknown 193 -> 202, not-verified 4538 -> 4552; the
# eight trees together: sig-unknown 2140, not-callable 5904, unresolved 19,
# method 25680, dotdot 107, not-verified 33850.
# 0671. And one unverified METHOD call came with that test file: method
# 25680 -> 25681, not-verified 33850 -> 33851, measured by the corpus stage.
# 0673. AND WITH THE SELF-TREE CALLS ROW: method 25681 -> 25707, not-verified
# 33851 -> 33877 (+26 each; the other four reasons did not move). The SEVEN
# CORPORA pin did not move either, so the whole delta is this repository's own
# tree -- and that is what makes this row re-derivable: the tree's own split
# row in `METRICS` reads sig-unknown=202 not-callable=413 unresolved=0
# method=3964 dotdot=0 sum=4579, and 25707 - 21743 = 3964, 33877 - 29298 = 4579.
# THE IDENTITY HOLDS: 2140 + 5904 + 19 + 25707 + 107 = 33877 = not-verified.
# 0677. AND WITH IT: the own-source half moved with the self-scan row
# (sig-unknown=202 not-callable=414 unresolved=0 method=3989 dotdot=0
# sum=4605) and the seven-corpora half with the row above. Eight trees:
# sig-unknown 2140 -> 2138, not-callable 5904 -> 5917, unresolved 19 -> 18,
# method 25707 -> 25688, dotdot 107, not-verified 33877 -> 33868. THE IDENTITY
# HOLDS: 2138 + 5917 + 18 + 25688 + 107 = 33868 = not-verified, and
# 29263 + 4605 = 33868.
# 0679. AND WITH IT: the seven-corpora half did NOT move; the own-source half
# moved with the self-scan row above (method 3989 -> 3987, sum 4605 -> 4603).
# Eight trees: method 25688 -> 25686, not-verified 33868 -> 33866, the other
# four cells unchanged. THE IDENTITY HOLDS: 2138 + 5917 + 18 + 25686 + 107 =
# 33866 = not-verified, and 29263 + 4603 = 33866.
$UNVERIFIED_SPLIT_EIGHT = 'sig-unknown=2138|not-callable=5917|unresolved=18|method=25686|dotdot=107|not-verified=33866'
#   $SUPPOFF_LOCAL   what the region suppression hides, measured by
#   $SUPPOFF_PARAM   `_verify/measure_suppression_off.ps1` with the
#                    suppression switched OFF.
#
# 0543. BOTH PINS WERE RE-MEASURED, and the old ones were STALE rather than
# wrong. They were last set at 0.4.34 (2026-10-24), and EVERY increment since
# then moved them: the interval domain (0529) added a file with 1 UnusedLocal
# and 6 UnusedParam of its own, and 0541 added a `track` parameter to two
# functions whose only read sits inside an `if` used as a value -- a region the
# frontend discards, so with the suppression off the parameter looks unread.
# MEASURED, the pins said 597 / 1,139 and the measurement said 598 / 1,147.
#
# The stage now EXCLUDES `_verify/` from the self scan, for the reason 0542
# gives for the self-scan pins: the working tree carries untracked scratch
# copies of earlier sessions' source under `_verify/`, and they are not this
# repository's source -- `git ls-files '_verify/*'` returns ZERO tracked `.mbt`
# files. MEASURED, the seventeen copies present contribute 15 UnusedLocal and
# 1 UnusedParam, so a pin taken without the exclusion is a property of the
# maintainer's scratch pile. With the exclusion the self scan reads 195 files
# -- the same number as $SELF_FILES -- and the pair is reproducible from a
# clean checkout.
#
# 0544 MOVED IT AGAIN, 583 -> 586, and the three are worth naming because they are
# the mechanism's own shape rather than a defect: src/flow/avail.mbt keeps its
# universe and its entry node in lets that are read ONLY INSIDE the closures that
# build the lattice and the transfer function. With the suppression off, the lint
# cannot see a read inside an anonymous function literal, so all three read as
# assigned-and-never-read. That is the blindness this stage measures, and the pin
# follows the measurement.
#
# 0545 MOVED IT AGAIN, 586/1146 -> 584/1151, and BOTH MOVEMENTS ARE THE REFACTOR.
# The two 'universe' locals that 0544's pin was raised for are GONE: the dual
# lattice is now built once, by avail_lattice, so there is no second copy of the
# closure that read it (-2 UnusedLocal). And the extraction added parameters that
# are read only INSIDE the closures they build -- defs/uses in live_transfer,
# cfg in avail_transfer, universe in avail_lattice, and both arguments of the
# test-side recorder -- which the lint cannot see with the suppression off
# (+5 UnusedParam). Same mechanism, opposite sign, and the pin follows the
# measurement rather than the other way round.
# 0546 MOVED IT AGAIN, 584/1151 -> 586/1152, and AGAIN THE MECHANISM IS THE ONE
# ABOVE rather than a defect: the new factories take the thing they are built from
# as a PARAMETER -- cprop_node_transfer(kinds) and cprop_edge_transfer's label
# argument -- and read it only inside the closure they return, which is invisible
# with the region suppression off (+2 UnusedLocal: the self scan's own count went
# 27 -> 29). One UnusedParam came the same way (self 24 -> 25). The corpora did
# not move at all: every one of the seven reads exactly what it read before 0546,
# which is what says the movement is this package's own source and not the lint
# changing its mind about other people's code.
# 0570. THE PINS MOVED AGAIN, and THIS TIME MOST OF THE MOVEMENT IS THE
# CORPUS: 587 / 1,152 -> 694 / 1,338. The core corpus is now 650 files larger
# than the one these pins were measured on, and it contributes 351 UnusedLocal
# and 571 UnusedParam of its own -- the other six corpora and this repository's
# source account for the rest. The mechanism is unchanged: with the region
# suppression off, a read the lint cannot see is a read that did not happen.
# 0571 MOVED IT AGAIN, 694/1,338 -> 694/1,340, and THE MECHANISM IS THE ONE
# ABOVE rather than a defect: `sign_transfer(g, unknown)` takes the thing it is
# built from as a PARAMETER and reads it only inside the closure it returns,
# which the lint cannot see with the region suppression off (+2 UnusedParam,
# both of them in `src/flow/sign.mbt`). It is the shape 0545 measured for
# `live_transfer` and 0546 for `cprop_node_transfer`, and it is what a
# transfer function that a solver takes as a closure has to look like.
# The corpora did not move at all: every one of the seven reads exactly what it
# read before 0571, which is what says the movement is this package's own
# source and not the lint changing its mind about other people's code.
# 0572 MOVED IT AGAIN, 694/1,340 -> 694/1,342, and THE MECHANISM IS THE ONE
# ABOVE rather than a defect: `reaching_transfer(gen, kill)` takes the two
# arrays it is built from as PARAMETERS and reads them only inside the closure
# it returns, which the lint cannot see with the region suppression off (+2
# UnusedParam, both of them in `src/flow/reaching.mbt`). It is the shape 0545
# measured for `live_transfer`, 0546 for `cprop_node_transfer` and 0571 for
# `sign_transfer`, and it is what a transfer function that a solver takes as a
# closure has to look like. The corpora did not move at all: every one of the
# seven reads exactly what it read before 0572, which is what says the movement
# is this package's own source and not the lint changing its mind about other
# people's code.
# 0582. THE SUPPRESSION-OFF PINS DID NOT MOVE, and that is the
# interesting part: 694 / 1343 is exactly what they were, and this
# increment's own source grew. The measurement was re-run on this
# tree and it reads the same pair, because this increment's code has
# no parameter that is read only inside a closure the lint cannot see.
#
# 0640. AND THE PARAMETER HALF MOVED DOWN BY ONE, 1339 -> 1338, AND THAT
# IS THE MOST INTERESTING NUMBER IN THIS INCREMENT -- so it is measured
# BOTH WAYS rather than argued. With this increment's parser change
# REVERTED, `_verify/measure_suppression_off.ps1` reads 701 / 1,339, which
# is the pin exactly. With the change in place it reads 701 / 1,338.
#
# THE ONE FINDING THAT DISAPPEARED IS IN `riantr/moonbit_labeler` 0.2.13,
# and it disappeared because that file is now READ PAST the line the
# parser used to stop at:
#
#     let (annotations, bindings) : (Array[Annotation], Array[Binding]) =
#       parse_label_text(text, model.classes)
#
# `app_moui/app.mbt:1851`. Before 0640 the analyzer stopped there, so the
# rest of that function was never read and a parameter in it looked
# unread. Reading more code is what let the analyzer SEE THE READ. So the
# fix REMOVED a false positive rather than adding one -- and the `other
# six corpora and this analyzer's own source` rows are byte-identical, so
# the whole of the movement is that one file.
# 0677. AND THE LOCAL HALF MOVED UP BY SIX: 707 -> 713; the parameter half did
# not move (1350). The six are all in the `moonbit_core` row (363 -> 369); the
# other six corpora and the own-source row (33 / 28) are byte-identical. It is
# the same four files that now parse -- the boundary used to hide six unused
# locals, and reading past it exposes them.
$SUPPOFF_LOCAL = '713'
$SUPPOFF_PARAM = '1350'

#   $SSA_COST     what STATIC SINGLE ASSIGNMENT would COST on this project's
#                 own source, measured by the scanner's own `--ssa-cost` mode
#                 (0553). THE LECTURE'S CLAIM (p.37) IS "SSA may introduce too
#                 many variables and phi-functions" -- a claim with no number in
#                 it -- and this is the number, WITH THE COVERAGE BESIDE IT: the
#                 files read, the functions measured, and the statements the
#                 lowering declined. A number without its coverage is half a
#                 number, and the coverage moves with every increment.
#
# 0557 MOVED IT, and the movement is the ANALYZER'S OWN SOURCE growing: the
# fix for the third mechanism added three functions to `src/interp/interp.mbt`
# (`arm_writes`, `expr_writes`, `widen_arm_writes`), so the measurement over
# this project's own source sees three more functions (903 -> 906), three more
# of them partial (900 -> 903) and five more statements the lowering declined
# (4884 -> 4889). NOTHING ELSE MOVED: the instructions, the variables, the
# versions, the phis, the copies, the dead blocks and the undefined uses are
# identical, digit for digit -- which is what says the movement is three new
# functions and not the lowering changing its mind about the old ones.
# 0570. THE PIN MOVED, and it moved because this increment's own source grew:
# 200 -> 202 files, 909 -> 915 functions, 906 -> 912 partial, 4,894 -> 4,979
# statements the lowering declined, 7,080 -> 7,294 instructions. The hex-float
# reader and the mantissa split are two new functions, and the corpus is not
# part of this measurement at all -- it is over THIS repository's own source.
# 0571. THE PIN MOVED AGAIN, and the movement is the SAME KIND: this
# increment's own source grew. 202 -> 206 files, 915 -> 947 functions, 912 ->
# 942 partial, 4,979 -> 5,039 statements the lowering declined, 7,294 -> 7,445
# instructions, 817 -> 827 variables, 2,051 -> 2,063 versions, 747 -> 748
# phis, 1,842 -> 1,844 copies, 362 -> 383 dead blocks and 904 -> 986 undefined
# uses. The sign domain and its emitter are the new source, and the corpus is
# not part of this measurement at all -- it is over THIS repository's own
# source, so the whole movement is this tree's own code getting bigger.
# 0572. THE PIN MOVED AGAIN, and the movement is the SAME KIND: this
# increment's own source grew. 206 -> 208 files, 947 -> 961 functions, 942 ->
# 956 partial, 5,039 -> 5,080 statements the lowering declined, 7,445 -> 7,487
# instructions, 827 -> 837 variables, 2,063 -> 2,087 versions, 748 -> 756
# phis, 1,844 -> 1,860 copies and 151 -> 153 undefined operands. The
# reaching-definitions analysis and its test file are the new source, and the
# corpus is not part of this measurement at all -- it is over THIS repository's
# own source, so the whole movement is this tree's own code getting bigger.
# 0576. THE PIN MOVED AGAIN, and the movement is the SAME KIND: this
# increment's own source grew. 216 -> 218 files, 1,058 -> 1,085 functions,
# 1,053 -> 1,080 partial, 5,370 -> 5,430 statements the lowering declined,
# 7,917 -> 8,017 instructions, 916 -> 934 variables, 2,301 -> 2,346 versions,
# 843 -> 862 phis, 2,043 -> 2,081 copies, 173 -> 177 undefined operands,
# 387 -> 392 dead blocks and 1,035 -> 1,055 undefined uses. The storeless
# model and its test file are the new source, and the corpus is not part of
# this measurement at all -- it is over THIS repository's own source, so the
# whole movement is this tree's own code getting bigger.
#
# AND ONE OF THESE NUMBERS WAS MEASURED TWICE, because a killed gate had left
# a MUTANT in `src/walk/walk.mbt` -- `Walker::holes_in` returned nothing -- and
# the mutant had to be ruled out before it could be pinned. MEASURED, with the
# mutant applied and the tree rebuilt, EVERY SSA field was IDENTICAL, digit for
# digit, including `undef_uses`; the mutant moves none of them. So the pin is
# the clean tree's number, and the mutant moved nothing here.
# 0582. THE PIN MOVED AGAIN, and the movement is the SAME KIND: this
# increment's own source grew.
# files 224 -> 226,
# functions 1,160 -> 1,174,
# partial 1,155 -> 1,169,
# declined 5,627 -> 5,650,
# instructions 8,196 -> 8,200,
# variables 976 -> 980,
# versions 2,431 -> 2,432,
# phis 886 -> 885,
# copies 2,133 -> 2,131,
# undef_uses 1,111 -> 1,117,
# 0586. THE PIN MOVED AGAIN, and the movement is the SAME KIND: this
# increment's own source grew.
# files 226 -> 228,
# functions 1,174 -> 1,200,
# partial 1,169 -> 1,195,
# declined 5,650 -> 5,701,
# instructions 8,200 -> 8,226,
# variables 980 -> 989,
# versions 2,432 -> 2,448,
# phis 885 -> 890,
# copies 2,131 -> 2,141,
# undef_operands 181 -> 184,
# dead_blocks 397 -> 397,
# undef_uses 1,117 -> 1,124,
# 0592. THE SSA COST MOVED WITH THE THREE NEW FILES: files 231 -> 234,
# functions 1,225 -> 1,293, partial 1,220 -> 1,288, declined 5,798 -> 6,060,
# instructions 8,324 -> 8,749, variables 997 -> 1,051, versions 2,473 -> 2,593,
# phis 898 -> 927, copies 2,181 -> 2,306, undef_operands 186 -> 193,
# dead_blocks 404 -> 449, undef_uses 1,135 -> 1,215.
# 0593. AND IT MOVED AGAIN WITH THE TWO NEW FILES: files 234 -> 236,
# functions 1,293 -> 1,308, partial 1,288 -> 1,303, declined 6,060 -> 6,109,
# instructions 8,749 -> 8,778, variables 1,051 -> 1,062, versions 2,593 -> 2,608,
# phis 927 -> 928, copies 2,306 -> 2,308, dead_blocks 449 -> 451,
# undef_uses 1,215 -> 1,225.
# 0594. AND AGAIN WITH THE NEXT TWO: files 236 -> 238, functions 1,308 -> 1,323,
# partial 1,303 -> 1,318, declined 6,109 -> 6,163, instructions 8,778 -> 8,827,
# variables 1,062 -> 1,074, versions 2,608 -> 2,623, phis 928 -> 929,
# copies 2,308 -> 2,310, dead_blocks 451 -> 455, undef_uses 1,225 -> 1,244.
# 0597. AND IT MOVED AGAIN WITH THE TWO NEW FILES: files 240 -> 242,
# functions 1,333 -> 1,350, partial 1,328 -> 1,345, declined 6,179 -> 6,225,
# instructions 8,827 -> 8,867, variables 1,074 -> 1,084, versions 2,623 -> 2,645,
# phis 929 -> 936, copies 2,310 -> 2,324, undef_operands 193 -> 195,
# dead_blocks 455 (unchanged), undef_uses 1,244 -> 1,249.
# 0598. AND IT MOVED AGAIN WITH THE TWO NEW FILES: files 242 -> 244,
# functions 1,350 -> 1,356, partial 1,345 -> 1,351, declined 6,225 -> 6,254,
# instructions 8,867 -> 8,896, variables 1,084 -> 1,092, versions 2,645 -> 2,659,
# phis 936 -> 939, copies 2,324 -> 2,330, undef_operands 195 (unchanged),
# dead_blocks 455 -> 456, undef_uses 1,249 -> 1,251.
#
# AND THE READMEs QUOTE THIS COST -- in prose and in a sample output line -- so
# `_verify/check_readme_links.ps1` now DERIVES what they must say from this pin.
# MEASURED, the two copies had both been written once, at 0572, and had drifted: the
# READMEs still said 208 files and 961 functions, and their prose and their sample
# line did not even agree with EACH OTHER.
# 0599. AND IT MOVED AGAIN WITH THE TWO NEW FILES: files 244 -> 246,
# functions 1,356 -> 1,378, partial 1,351 -> 1,373, declined 6,254 -> 6,328,
# instructions 8,896 -> 8,948, variables 1,092 -> 1,114, versions 2,659 -> 2,688,
# phis 939 (unchanged), copies 2,330 (unchanged), undef_operands 195 (unchanged),
# dead_blocks 456 -> 457, undef_uses 1,251 -> 1,273.
# 0600. AND IT MOVED AGAIN WITH THE TWO NEW FILES: files 246 -> 248,
# functions 1378 -> 1402, partial 1373 -> 1397, declined 6328 -> 6435,
# instructions 8948 -> 9141, variables 1114 -> 1149, versions 2688 -> 2780,
# phis 939 -> 975, copies 2330 -> 2408, undef_operands 195 -> 202,
# dead_blocks 457 -> 464, undef_uses 1273 -> 1287.
# 0602. AND IT MOVED AGAIN WITH THE TWO NEW FILES: files 248 -> 250,
# functions 1402 -> 1412, partial 1397 -> 1407, declined 6435 -> 6469,
# instructions 9141 -> 9158, variables 1149 -> 1154, versions 2780 -> 2790,
# phis 975 (unchanged), copies 2408 (unchanged), undef_operands 202 (unchanged),
# dead_blocks 464 -> 465, undef_uses 1287 -> 1288.
# 0603. AND IT MOVED AGAIN WITH THE THREE NEW FILES: files 250 -> 253,
# functions 1412 -> 1418, partial 1407 -> 1413, declined 6469 -> 6485,
# instructions 9158 -> 9169, variables 1154 -> 1158, versions 2790 -> 2795,
# phis 975 (unchanged), copies 2408 (unchanged), undef_operands 202
# (unchanged), dead_blocks 465 (unchanged), undef_uses 1288 -> 1291.
#
# AND THEN IT MOVED AGAIN, AND THE ORDER IS THE POINT: that measurement was
# taken with the signature merge INLINED, and mutation gate 0447's M4 aborted
# on its anchor. The merge became its own function, called BEFORE the alias
# merge -- and `declined` WENT DOWN, because the inlined merge was code the
# converter DECLINED to translate and the call is code it TRANSLATES.
# functions 1418 -> 1419, partial 1413 -> 1414, declined 6485 -> 6483,
# instructions 9169 -> 9172, variables 1158 (unchanged), versions 2795
# (unchanged), phis 975 (unchanged), copies 2408 (unchanged), undef_operands
# 202 (unchanged), dead_blocks 465 (unchanged), undef_uses 1291 -> 1295.
# 0604. AND IT MOVED AGAIN WITH THE TWO NEW FILES AND THE NEW LENS: files
# 253 -> 255, functions 1419 -> 1422, partial 1414 -> 1417, declined 6483 ->
# 6496, instructions 9172 -> 9179, variables 1158 -> 1164, versions 2795 ->
# 2801, phis 975 (unchanged), copies 2408 (unchanged), undef_operands 202
# (unchanged), dead_blocks 465 (unchanged), undef_uses 1295 (unchanged).
# 0611. AND IT MOVED AGAIN WITH THE TWO NEW FILES: files 255 -> 257,
# functions 1422 -> 1428, partial 1417 -> 1423, declined 6496 -> 6510,
# instructions 9179 -> 9181, variables 1164 -> 1165, versions 2801 ->
# 2802, phis 975 (unchanged), copies 2408 (unchanged), undef_operands 202
# (unchanged), dead_blocks 465 (unchanged), undef_uses 1295 (unchanged).
# 0613. AND IT MOVED AGAIN WITH THE ONE NEW FILE: files 257 -> 258,
# functions 1428 -> 1430, partial 1423 -> 1425, declined 6510 -> 6518,
# instructions 9181 -> 9210, variables 1165 (unchanged), versions 2802
# (unchanged), phis 975 (unchanged), copies 2408 (unchanged),
# undef_operands 202 (unchanged), dead_blocks 465 -> 470, undef_uses 1295
# (unchanged).
# 0614. AND THE FILE COUNT MOVED DOWN, 258 -> 257, and IT IS THE SAME
# DEFECT as the own-source count above: the untracked stub was one of the
# files this measurement walks, and it contributed NOTHING else -- it is
# comment-only, so it has no function, no instruction and no declaration.
# MEASURED: functions 1430 (unchanged), partial 1425 (unchanged), declined
# 6518 (unchanged), instructions 9210 (unchanged), variables 1165
# (unchanged), versions 2802 (unchanged), phis 975 (unchanged), copies 2408
# (unchanged), undef_operands 202 (unchanged), dead_blocks 470 (unchanged),
# undef_uses 1295 (unchanged). ONE field moved, and it is the one that
# counts files.
# 0640. AND IT MOVED AGAIN WITH THE ONE NEW FILE: files 262 -> 263, functions
# 1436 -> 1437, partial 1431 -> 1432, declined 6533 -> 6541, instructions
# 9219 -> 9222, variables 1171 (unchanged), versions 2808 (unchanged), phis
# 975 (unchanged), copies 2408 (unchanged), undef_operands 202 (unchanged),
# dead_blocks 470 (unchanged), undef_uses 1295 (unchanged). The one new file
# is this increment's own test file, and the eight new instructions and the
# eight new declined statements are its calls -- a test body is outside the
# analyzed subset, so the lowering declines it.
# 0648. AND AGAIN: files 266 -> 270, functions 1439 -> 1457, partial 1434 ->
# 1452, declined 6549 -> 6637, instructions 9222 -> 9315, variables 1171 ->
# 1186, versions 2808 -> 2825, phis 975 -> 976, copies 2408 -> 2410,
# dead_blocks 470 -> 475, undef_uses 1295 -> 1313. undef_operands is unchanged
# at 202, and converted is unchanged at 5.
# 0670. AND THE SSA COST MOVED WITH THE FILE: 277 -> 278 files, 1478 ->
# 1479 functions, 1473 -> 1474 partial, 6792 -> 6798 declined, 9569 ->
# 9570 instructions, 1204 -> 1205 variables, 2879 -> 2880 versions.
# MEASURED with the gate's own `--ssa-cost` walk over the tree's own build,
# after this increment's guard file was added -- one new file and what it
# carries. The row's units are the row's own; the rest of it did not move:
# phis 993, copies 2489, undef_operands 204, dead_blocks 486,
# undef_uses 1361.
#
# 0673. AND THE PIN ABOVE WAS STALE FOR ONE RELEASE, WHICH IS HOW THIS
# INCREMENT FOUND IT. MEASURED, with the SAME analyzer binary on two trees:
# `0.7.1`'s tree reproduces the 0670 row EXACTLY (278 / 1479 / 1474 / 6798 /
# 9570 / 1205 / 2880 / 993 / 2489 / 204 / 486 / 1361, fourteen of fourteen),
# while 0675's tree reads 6807 -- so 0675 moved this row (+1 file, +4
# functions, +4 partial, +9 declined, 0 instructions: its new test file, and
# three functions in `walk.mbt` whose bodies lower to nothing at all) and the
# 0.7.2 release did not re-pin it, because the full release script was not run
# that time. A gate nobody runs is a pin nobody re-measures.
#
# THE ROW MOVED AGAIN WITH 0673 ITSELF, and for the ordinary reason: this
# increment added source to the tree it measures (+11 functions, +76
# instructions of 3AC). What proves the MEASUREMENT did not change is the
# other instrument: on the FIXED `0.7.1` tree, 0673's binary prints the same
# fourteen numbers 0673's baseline printed, byte for byte, with the reason
# table's own total equal to `declined`. That check is in
# `settle_0673_declined_reasons.ps1`.
# 0677. AND THE SSA COST MOVED WITH THE TWO NEW TEST FILES (files 279 -> 281,
# functions 1490 -> 1494, partial 1485 -> 1489, declined 6845 -> 6879,
# instructions 9646 -> 9685, variables 1215 -> 1217, versions 2911 -> 2916,
# phis 1005 -> 1007, copies 2513 -> 2546, dead_blocks 490 -> 493, undef_uses
# 1368 -> 1375). undef_operands (205) and converted (5) did not move.
# 0679. AND THE SSA COST MOVED WITH THE MERGE + THIS RELEASE'S provenance.mbt
# (files 281 -> 282, functions 1494 -> 1496, partial 1489 -> 1491, declined
# 6879 -> 6881, instructions 9685 -> 9682). variables/versions/phis/copies,
# undef_operands and dead_blocks did not move.
# MEASURED with the gate's own `--ssa-cost` walk over the tree's own build.
$SSA_COST = 'files=282|unreadable=0|functions=1496|converted=5|partial=1491|declined=6881|instructions=9682|variables=1217|versions=2916|phis=1007|copies=2546|undef_operands=205|dead_blocks=493|undef_uses=1375'

#   $SSA_DECLINE  the SECOND line `--ssa-cost` prints, since 0673: the same
#                 measurement, cell by cell, split by WHY the lowering declined
#                 a unit. `declined` is the total over the cells, so the two
#                 lines carry the same total twice ON PURPOSE -- a gate that
#                 compares them is a gate on the arithmetic rather than on a
#                 copied number.
#
#                 THE FAMILIES ARE THE POINT. `gap` is a capability this
#                 lowering does not have; `refuse` is a jump it correctly does
#                 not make. MEASURED on this tree and on 0.7.1's: `refuse` is
#                 ZERO in both. That is a fact about real code rather than
#                 about the axis -- a dangling `break` does not compile, so it
#                 appears only in fixtures -- and it is the answer to the
#                 question the increment was built to ask: on the corpora this
#                 project measures, ALL of the declined units are missing
#                 capability and NONE of them is honesty.
# 0677. AND THE REASON TABLE MOVED WITH IT: declined 6845 -> 6879 (+34), all
# of it still `gap` (`refuse` stays 0). The cells that moved: expr-char
# 284 -> 287, expr-field 362 -> 363, expr-index 389 -> 390, expr-list
# 505 -> 506, expr-method-call 2213 -> 2228, expr-str 454 -> 455,
# stmt-assign-place 262 -> 264, stmt-for-loop 535 -> 537, stmt-let-destruct
# 89 -> 93, stmt-tail-expr 1359 -> 1363 (+34 in all). The other nine cells did
# not move.
# 0679. AND THE REASON TABLE MOVED WITH IT: declined 6879 -> 6881 (+2), all of
# it still `gap` (`refuse` stays 0). The cells that moved: expr-list 506 -> 507,
# expr-method-call 2228 -> 2225, expr-tuple 32 -> 33, stmt-let-destruct
# 93 -> 94, stmt-tail-expr 1363 -> 1365. The other cells did not move.
$SSA_DECLINE = 'declined=6881|gap=6881|refuse=0|gap/expr-bigint=60|gap/expr-catch=13|gap/expr-char=287|gap/expr-field=363|gap/expr-float=16|gap/expr-index=390|gap/expr-is=14|gap/expr-list=507|gap/expr-match=169|gap/expr-method-call=2225|gap/expr-str=455|gap/expr-struct=80|gap/expr-tuple=33|gap/expr-tuple-field=4|gap/stmt-assign-place=264|gap/stmt-for-loop=537|gap/stmt-let-destruct=94|gap/stmt-local-func=5|gap/stmt-tail-expr=1365'

#   $NARRATIVE_CHAPTERS  the number of chapter headings in `_verify/NARRATIVE.md`,
#                   counted by section 9 of `_verify/check_readme_links.ps1`. It is
#                   pinned because the DOCUMENT's structure is a thing that can rot
#                   the same way the source can: 0589 found two chapters (0587 and
#                   0588) installed WITHOUT their `## ` prefix, so they rendered as
#                   body text and the record silently lost two of its chapters. The
#                   pin is the COUNT, and the gate also checks that every one of
#                   them is a heading and that no chapter number is used twice.
# 0589. THE PIN IS NEW, and the number is 107 at 0.4.50: the file carries 107
# chapter headings, every one of them a `## ` heading, and no chapter number
# twice. It was 100 through 0589, moved to 101 with chapter 0590 and to 102 with
# chapter 0591, to 106 with chapter 0595, and to 107 with chapter 0596, to 108 with
# chapter 0597, to 109 with chapter 0598, to 110 with chapter 0599, and to 111
# with chapter 0600, to 112 with chapter 0601, to 113 with chapter 0602, to 114
# with chapter 0603, to 115 with chapter 0604, and to 116 with chapter 0605.
# 0606. THE PIN MOVED TO 117 with chapter 0606, which is the host-contract fix:
# the contract became a FLOOR and the check became a SUBSET check. 0606's
# source did not move the SOURCE pins either: it changed a contract file, a
# gate and two READMEs, and a contract symbol is not a notice, a declaration or
# an instruction.
# 0607. THE PIN MOVED TO 118 with chapter 0607, which is the tree-restored
# check: after every mutation gate the tree must be back at HEAD, so a gate
# that leaves it patched is NAMED instead of poisoning the gates after it.
# 0607's source did not move the SOURCE pins either: it changed this file and
# the NARRATIVE, and a check is not a notice, a declaration or an instruction.
# 0589's own source did not move the SOURCE pins: it changed one string
# literal's TEXT and two lines of markdown, and a string literal's length is
# not a notice, a declaration or an instruction.
# 0611. THE PIN MOVED TO 122 with chapter 0611, which is the coverage
# measurement: it added two test files and two source edits, and it moved the
# SOURCE pins because a test declaration IS a notice -- twelve of them.
# 0612. THE PIN MOVED TO 123 with chapter 0612, which is the deck citations:
# it added the three deck rows the 0572 map was missing, and it moved NO SOURCE
# pin at all -- it changed the NARRATIVE, both READMEs and two gates, and a line
# of markdown is not a notice, a declaration or an instruction.
# 0613. THE PIN MOVED TO 124 with chapter 0613, which is the nosec
# false-positive fix: it added one test file and two source rules, and it
# moved the SOURCE pins because a test declaration IS a notice -- nine of
# them.
# 0614. THE PIN MOVED TO 125 with chapter 0614, which is the file-count
# correction: it changed NO source file, so it moved NO notice -- and the
# file count it corrects is the one this increment's own gate row now
# checks against the committed tree.
# 0615. THE PIN MOVED TO 126 with chapter 0615, which is the guard cycle: the
# family sweep, the false-positive pin, and the roster that now accounts for
# every `check_*` gate. It changed NO source file either -- the fixtures live
# under `_verify`, which the self-scan excludes -- so it moved NO notice, and
# `$SELF_FILES` and `$SSA_COST` are untouched.
# 0619. THE PIN MOVED TO 130 with chapter 0619, which changed NO source file
# either: the increment corrects a document that SHIPS (`EXTENSIONS.md`, whose
# evidence table said the `.mbt` check's evidence was "75 个单元测试" -- MEASURED
# exact at 0.3.3 and 1,800 today), pins one fact that was published and
# unpinned (`$SELF_SAMPLES`), and makes three more published numbers DERIVED.
# 0620. THE PIN MOVED TO 131 with chapter 0620, which changed NO source file: the
# increment corrects a document that SHIPS (`src/cli/SKILL.md`, which showed a
# DEMOTED low-confidence finding as an `error` and omitted the `, MSA-002, low`
# that says so), adds ONE `check_*` gate that RUNS the CLI and compares the
# document against the tool's own output, and makes the tool and its own
# documentation the same thing.
# 0621. THE PIN MOVED TO 132 with chapter 0621, which changed NO source file: the
# increment corrects a document the harness LOADS (`.dsh/skills/.../SKILL.md`,
# which quoted a test count 22x too small and called the release site a mirror)
# and adds the checks for it to a gate that already has a stage.
# 0622. THE PIN MOVED TO 133 with chapter 0622, which changed NO source file
# either: the increment corrects the SCOPE of a SHIPPED claim (`SKILL.md`'s
# `.mbti` audit, whose "0 findings" was true and whose 1029/80 scope was not),
# PINS the corpus's size, and makes the corpus stage MEASURE it every release.
# 0623. THE PIN MOVED TO 134 with chapter 0623, which changed NO source file: the
# increment corrects the OTHER skill document's `.mbti` evidence (the one the
# workspace harness loads, whose corpus is another repository's dependency set
# and whose size had rotted 71 -> 59), re-bases its live claim onto the corpus
# this repository pins and measures, dates the control that cannot be
# re-measured, and stops a SHIPPED gate from being red the moment it is
# unpacked.
# 0624. THE PIN MOVED TO 135 with chapter 0624, which changed NO source file: the
# increment corrects TWO SHIPPED DOCUMENTS that told the reader a command the
# toolchain no longer has "still works", adds ONE `check_*` gate that ASKS the
# toolchain, and leaves the DATED copy in `EXTENSIONS.md` alone -- a section
# stamped 2026-10-06 is a record, and a record is not rewritten.
# 0627. THE PIN MOVED TO 138 with chapter 0627, which changed NO source file: the
# increment corrects the cause the repository PUBLISHED for the proof failure --
# it was refuted by a Why3 experiment, and it was in four places at once, one of
# them the gate that measures the failure -- adds ONE `check_*` gate that RUNS the
# prover and holds the documents to what it reports, and leaves the dated
# 2026-10-03 measurement of the 21 goals alone: a dated number is a record.
# 0628. THE PIN MOVED TO 139 with chapter 0628, which changed NO source file: the
# increment guards the documents the OBJECTIVE is written against -- `_verify/QA_TODO.md`
# and `LOOP.md` -- and corrects TWO pointers in that checklist which still resolved
# but no longer resolved to the RIGHT thing. It adds ONE `check_*` gate, and it moves
# the `$LOOP_RULES` pin with the rule it adds.
# 0629. THE PIN MOVED TO 140 with chapter 0629, which changed NO source file: the
# increment fixes a URL in the workspace skill that answers 404, corrects a second
# claim in the same sentence that measurement refuted, and adds ONE `check_*`
# gate that PROBES the URLs the documents name. It moves the `$LOOP_RULES` pin
# with the rule it adds.
# 0632. THE PIN MOVED TO 143 with chapter 0632, which changed NO source file: the
# increment changes what the PACKAGE carries -- the 24 deliberately defective
# fixtures stop shipping, because the published 0.5.1 failed its own self-scan
# with all fifteen of its findings inside them -- and it moves the
# `$LOOP_RULES` pin with the rule it adds. The published-artifact sentence the
# 0.5.1 publish moved is corrected in the same increment: the READMEs now name
# the 0.5.1 artifact, and the number they quote did not move.
# 0633. THE PIN MOVED TO 144 with chapter 0633, which changed NO source file: the
# increment corrects two numbers in `_verify/QA_TODO.md` that had MOVED -- the
# file count of the tree itself, moved by increment 0616, and the number of
# `check_*` gates, moved by eight increments that each added one -- and it HOLDS
# the rule that file states about those numbers, which nothing held until now.
# It moves the `$LOOP_RULES` pin with the rule it adds. The published-artifact
# sentence the 0.5.2 publish moved is corrected in the same increment: the READMEs
# now name the 0.5.2 artifact, and the number they quote did not move.
# 0634. THE PIN MOVED TO 145 with chapter 0634, which changed NO source file: the
# increment fixes two defects an independent verification found in the objective's
# OWN artifact -- a DONE record that still claimed the twenty-four fixtures ship
# (they stopped shipping in 0632), and two of the thirteen tasks that stated no
# criterion at all, so the goal gate could not cover their evidence. It HOLDS both
# classes now, and it moves the `$LOOP_RULES` pin with the rule it adds.
# 0635. THE PIN MOVED TO 146 with chapter 0635, which changed NO source file: the
# increment fixes a defect 0634 introduced -- the checklist gate printed two
# numbers that it did not compute, one of them asking a question it had never
# loaded the data for -- and it moves the `$LOOP_RULES` pin with the rule it adds.
# 0636. THE PIN MOVED TO 178 with chapter 0636, which changed NO source file: the
# increment fixes two defects an INDEPENDENT verification found in the
# objective's OWN artifact -- a criterion that named a file which did not
# exist at the increment the task rides, and a CHAPTER COUNT that held 146 of
# the 177 chapters the NARRATIVE actually carries. The count MOVED BY 32, and
# only ONE of those is the new chapter: the other 31 are the chapters the
# rule could not SEE, because it knew one of the five forms a chapter takes.
# The chapter rule, the lost-heading rule and the duplicate rule now widen
# TOGETHER, off ONE definition, so the pin holds a number the rule can
# actually verify.
# 0637. THE PIN MOVED TO 179 with chapter 0637, which changed NO source file: the
# increment records the PUBLISHED BYTES of the two releases the record was
# missing rows for -- v0.5.1 and v0.5.2, both tagged, both published, both
# without a row -- and it adds ONE check to `check_transfer_scope.ps1` that
# asks about EVERY tagged release from the first recorded row onwards, not
# only the version this tree declares. The count moved by ONE, and the ONE is
# the new chapter.
# 0638. THE PIN MOVED TO 180 with chapter 0638, which changed NO source file: the
# increment runs the FOUR check-gate self-tests the release gate was not running,
# fixes the TWO that had rotted into faults that could not land, and adds ONE
# check to `check_gate_roster.ps1` that holds the CLASS -- every check gate that
# carries a live -SelfTest must have that self-test RUN by the release gate.
# 0639. THE PIN MOVED TO 181 with chapter 0639, which changed NO source file: the
# increment writes the published-bytes row of the release that was just
# published (v0.5.3), moves the READMEs' published-artifact sentence onto the
# artifact the reader of this release actually gets, and adds ONE check to
# `check_host_requirements.ps1` that holds that sentence -- the version it names
# and the numbers it quotes -- against the MEASURED artifact. The count moved by
# ONE, and the ONE is the new chapter.
#
# 0640. AND IT MOVED AGAIN, 181 -> 182, and the new chapter is 0640's. The
# chapter's own lesson is in the title, and it is the one the increment
# measured: a rule that is not reached from every entry point is not a rule,
# and an unreadable file is a silence rather than a finding.
#
# 0642. 182 -> 183, and then 0643. 184 -> 185, and the new chapter is 0643's.
# The chapter's own lesson is in the title: a file that does work must not look
# like scratch, and a name that promises a file is a promise. The increment
# measured SEVENTY-SIX untracked files in `_verify/`, found that SIX of them were
# named by TRACKED files -- so the shipped documents pointed at files that no
# clean checkout carried -- and promoted them: renamed to drop the underscore,
# tracked, and every reference updated. It changed NO analyzer behaviour and no
# public interface, and it moved NO other pin.
#
# 0644. 185 -> 186, and the new chapter is 0644's. The chapter's own lesson is
# in the title: a FLOOR IS A FLOOR, AND A GATE THAT COMPARES IT AS A MIRROR WAS
# WRONG. The increment measured a RED release gate whose three failing stages
# all came from ONE comparison -- the toolchain's bundled core against the
# CONTRACTED floor -- and that comparison was an EQUALITY, so the tree was
# red on the very core (0.10.22+124d61d05) that 0631 re-gated it on. The fix
# changes the version rule to a LOWER BOUND and adds three self-test cases
# around it. It changed NO analyzer behaviour and no public interface, and it
# moved NO other pin.
#
# 0645. 186 -> 187, and the new chapter is 0645's. The chapter's own lesson is
# in the title: THE PRE-FLIGHT AND THE MUTATION MUST READ THE SAME TEXT. The
# increment ran the FULL gate with the mutations in -- the first run in this
# repository's history that did so at this size -- and 64 of the 89 mutation
# gates went RED because the pre-flight matched an LF anchor against a CRLF
# file while the mutation phase normalised the file first. The fix is one
# normalisation in the pre-flight, plus a self-test case that runs one CRLF
# fixture through BOTH readers. It changed NO analyzer behaviour and no public
# interface, and it moved NO other pin.
# 0646. 187 -> 188, and the new chapter is 0646's. The chapter's own lesson is
# in the title: AN ANCHOR THAT MATCHES TWO PLACES PINS BOTH OF THEM, AND A GATE
# THAT NOBODY RUNS IS A COMMENT. The increment ran the FULL gate with the
# mutations in for the second time; after 0645's fix exactly ONE of the 89
# mutation gates was still red, and its transcript blamed the ANCHORS, not the
# code: one anchor had stopped matching at all when 0640 inserted a call into
# it, and another matched TWO places after 0494 copied the block. Both anchors
# now point at the branch head, which is unique and names the branch the
# mutations are about.
#
# AND THE CHAPTER'S FIRST DRAFT WAS WRONG ABOUT THE MECHANISM, AND THE WRONGNESS
# WAS IN THE HARNESS'S OWN COMMENT: it said the harness "removes the FIRST
# literal match", and it has never done that -- the write is
# `$norm.Replace($findN, $replN)`, and .NET replaces EVERY occurrence. Measured on
# one fixture with the anchor twice: the expression replaced two, a first-only
# splice replaced one. So a duplicated anchor does not mutate "the wrong site",
# it mutates SEVERAL sites and its red belongs to none of them -- and the
# harness now PRINTS how many sites it applied the replacement at, beside the
# pre-flight's own count, and the self-test pins that number. It changed NO
# analyzer behaviour and no public interface, and it moved NO other pin.
# 0648. AND AGAIN: 189 -> 190, with chapter 0648, which is the NARRATIVE's account
# of the type lens -- the recursion the analyzer could not see, the reader that
# had to learn to read, and the two shapes the frontend cannot read (one of
# them this increment's own new source).
# 0649. AND AGAIN: 190 -> 191, with chapter 0649, which is the NARRATIVE's account
# of the release that FOLLOWS the publish: the published 0.6.0 bytes, the proof
# that the published source IS the tagged commit (measured by blob ids, not by
# the working tree), the two published artifacts disagreeing over one input, and
# the gate that named a culprit it had not measured. It moved no analyzer
# behaviour and no public interface, and it moved no other pin.
# 0660. AND AGAIN: 200 -> 201, with chapter 0660, which is the NARRATIVE's account of the
# sentence the publish moved: the published-artifact sentence in the two READMEs, the
# measurement that re-wrote it, the three stages that read it at once, and the fact that a
# release commit stops at the previous release ON PURPOSE. It moved no analyzer behaviour and
# no public interface, and it moved no other pin.
# 0661. AND AGAIN: 201 -> 202, with chapter 0661, which is the NARRATIVE's account of the
# scope of the ANALYSIS against the scope of the REPORT: the bridge that cannot see the tree and
# the eight undefined names it reports on a file the tree scan calls clean, the one scope knob this
# scanner has and the symbol table it moves underneath the findings, and the cost measurement
# that says a resident worker is the wrong next step. It moved no analyzer behaviour and no
# public interface, and it moved no other pin.
# 0662. AND AGAIN: 202 -> 203, with chapter 0662, which is the NARRATIVE's account of the
# DOCUMENTS audit: the corpus sum the READMEs published BY HAND, the claim this repository
# had already refuted and the READMEs still asserted, the CI list that described a gate
# this tree does not use, the historical measurement published without a scope, and the
# three habits of the two reference pages that were taken. It moved no analyzer behaviour
# and no public interface, and it moved no other pin.
# 0663. AND AGAIN: 203 -> 204, with chapter 0663, which is the NARRATIVE's account of the
# SHIPPED SCANNER OUTPUT: THREE documents that show what the scanner prints, all three
# of them drifted, two of them showed TWO SCANS side by side while the prose between
# them said they were one, and the gate that now re-scans the pinned corpus and holds
# every one of those lines to the scanner's own output. It moved no analyzer behaviour
# and no public interface, and it moved no other pin.
# 0670. AND AGAIN: 205 -> 206, with chapter 0670, which is the NARRATIVE's
# account of THIS round: the lookahead that walked past the end of the
# interpolation and lost a READ, the count that counted a directory that
# was not there, the compiler as the oracle for both, the blast radius
# measured by a rule written down, and the increment number itself --
# 0664-0669 were ALREADY USED by 0.7.0, so this round is 0670 and not
# 0664. It moved no analyzer behaviour and no public interface, and it
# moved no other pin.
# 0671. AND AGAIN: 206 -> 207, with chapter 0671, which is the NARRATIVE's
# account of THIS round: the contract that named 93 of the 95 symbols the
# artifact asks for, the floor that did not move (measured in the core's own
# history), the tagged 0.7.0 release that had no published-bytes row, and the
# two drifts that belonged to the world rather than to the release. It moved no
# analyzer behaviour and no public interface, and it moved no other pin.
# 0676. AND AGAIN: 210 -> 211, with chapter 0676, which is the NARRATIVE's
# account of the repair of the gate's four reds: the self-scan pins that were
# last measured at 0.7.1, the 0.7.2 row the release left out of the
# transfer-scope ledger, and the suppression-off ruler that counted SENTENCES
# (0675 split the FUnusedLocal sentence into three, and 74 findings dropped out
# of the count). It moved no analyzer behaviour and no public interface, and it
# moved no other pin.
# 0677. AND AGAIN: 211 -> 212, with chapter 0677, the NARRATIVE's account of
# the two grammar spellings the toolchain accepts and the count the flag would
# not list.
# 0678. AND AGAIN: 212 -> 213, with chapter 0678, the NARRATIVE's account of
# the registry moving two slots and the A5 control expiring on 99/101.
# 0679. AND AGAIN: 213 -> 215, with chapter 0679, the 0.7.4 release: the
# artifact name now carries the analyzer's own name and version, and every pin
# in the release was measured again over the merged tree. It is +2 because
# the 0.7.3 merge brought a chapter (0673, tuple for-binder) too.
$NARRATIVE_CHAPTERS = '215'

# 0628. THE PIN THAT HOLDS THE LOOP'S OWN RULE LIST. The goal this repository
# is written against is "compile the LOOP, and complete every task in
# `_verify/QA_TODO.md`", and until now neither of those two documents was held
# by anything: the rule list was a list of paragraphs, and the task list was a
# column of checkboxes. The COUNT is pinned here because a DELETED rule would
# leave a shorter run that is still perfectly contiguous -- so the number is
# what has to be asked about. It moves only when a rule is added.
# The pin moved 28 -> 29 with rule 29, and the rule is the lesson this increment
# measured: a pointer that RESOLVES is not a pointer that resolves to the RIGHT
# thing, and the goal's own checklist was a comment until this increment.
# The pin moved 31 -> 32 with rule 32, and the rule is the lesson this increment
# measured: a release is gated on the CORE, not on the toolchain this machine
# happens to carry -- and CI installs the toolchain with no version at all.
# The pin moved 32 -> 33 with rule 33, and the rule is the lesson the 0632
# increment measured: a gate that certifies an ARTIFACT must READ the artifact,
# and a package that carries deliberately defective test inputs cannot be
# certified by the tool that flags them -- so the fixtures do not ship, and the
# exception is asserted in the other direction.
# The pin moved 33 -> 34 with rule 34, and the rule is the lesson the 0633
# increment measured: a rule a document states about its OWN numbers is not a
# rule until a gate holds it -- the plan file wrote that rule itself, and two of
# its numbers sat stale for eight increments while the gate that holds the file
# stayed green.
# The pin moved 34 -> 35 with rule 35, and the rule is the lesson the 0634
# increment measured: a document that describes the PACKAGE is in the package,
# and a task with no criterion is a task no gate can see.
# The pin moved 35 -> 36 with rule 36, and the rule is the lesson the 0635
# increment measured: a number a gate PRINTS is a claim, and it must be asked
# for -- not defaulted, and not computed a second time beside the check.
# The pin moved 36 -> 37 with rule 37, and the rule is the lesson this increment
# measured: the question a gate asks must be the question it claims to ask --
# a path that resolves TODAY is not a path that resolved when the task
# landed, and a count that cannot see the things it counts is not a count.
# The pin moved 37 -> 38 with rule 38, and the rule is the lesson this
# increment measured: the row a release OWES travels with the release, not
# with the version number -- so a release that is superseded before its row
# is written loses the row in silence, and the gate asked only about whoever
# happened to be current.
# The pin moved 38 -> 39 with rule 39, and the rule is the lesson this increment
# measured: a proof that nobody runs is a comment, and a comment rots without
# saying so -- eleven check gates' self-tests ran in the release gate and four
# did not, and two of the four had rotted into faults that could not land.
# The pin moved 39 -> 40 with rule 40, and the rule is the lesson this increment
# measured: a document that publishes a number about an artifact has to say WHICH
# artifact, and a gate has to measure it -- because a number that was RIGHT the
# whole time, about the wrong artifact, is invisible to a gate that only asks
# whether the number is true.
# The pin moved 43 -> 44 with rule 44, and the rule is the lesson 0643 measured:
# a file that does work must not look like scratch, and a name that promises a
# file is a promise -- SEVENTY-SIX untracked files sat in `_verify/` and SIX of
# them were named by tracked files, so the shipped documents were pointing at
# files that no clean checkout carried.
# The pin moved 44 -> 45 with rule 45, and the rule is the lesson 0644 measured:
# a FLOOR is a floor -- the gate that compared the toolchain's bundled core to
# the contracted floor for EQUALITY went red on the very core (0.10.22) that
# 0631 had re-gated this tree on, while the coverage check underneath it said
# the contract was still satisfiable; and the tree BEFORE the fix reports the
# same failure on the same machine, so the red was never this tree's fault.
# The pin moved 45 -> 46 with rule 46, and the rule is the lesson 0645 measured:
# the PRE-FLIGHT and the MUTATION must READ THE SAME TEXT -- the pre-flight
# matched an LF anchor against a CRLF file while the mutation phase normalised
# the file first, so 64 of the 89 mutation gates went red on a tree whose
# `git status` was CLEAN, because git normalises before it compares and a
# line-ending change is invisible to it.
# The pin moved 46 -> 47 with rule 47, and the rule is the lesson 0646 measured:
# an ANCHOR that matches TWO places pins BOTH of them, and a gate that nobody
# runs is a comment -- the second full run with the mutations in left ONE red
# gate, and its anchor had matched two places since 0494 copied the block (so
# the row perturbed two branches and its red belonged to neither of them) while
# its second anchor had matched NOTHING since 0640 inserted a call into it;
# that gate had been red for six increments and nothing said so, because the
# mutation suite had not been RUN since 2026-11-22. And the harness's own
# comment about which site it mutates was FALSE from the day the harness was
# written -- it said "the FIRST literal match" and the code replaced EVERY
# occurrence -- so the sentence this increment quoted was an inference nobody
# measured, and the harness now prints how many sites it touched.
# 0648. AND AGAIN: 48 -> 49, with the rule this increment adds: a check that
# cannot read what it checks is an EMPTY check and not a passing one, and a
# measurement whose boundary is wrong is wrong in every name it reports. The
# three places it bit are the reader's two boundary defects, the two shapes the
# frontend cannot read -- one of them this increment's own new source -- and the
# gate's own marker check, which was green because it could not read the
# message it was checking.
# 0648. AND AGAIN, THE SAME INCREMENT, THE SECOND RULE: 49 -> 50. The first rule
# this increment added was about a check that cannot READ what it checks. The
# second is about a check that CAN read and still names the wrong thing: the
# eight-tree split pin did not close (4193 + 22137 = 26330 against a pinned
# total of 24176), and the gate went red SEVENTY MINUTES in, on a tree that had
# not drifted, reporting "corpus drift" -- the verdict was right and the
# accusation was wrong. Two pins that are supposed to sum to a third are now
# checked against EACH OTHER, before any stage runs.
# 0649. AND AGAIN: 50 -> 51, with the rule this increment adds: a gate may report
# a verdict it measured and it may not name a culprit it did not. The published
# self-scan read the inner gate's EXIT CODE and reported the published BYTES as
# the culprit; the bytes were fine (92 symbols asked for, 93 contracted) and the
# inner gate had named the real cause two lines above -- the READMEs still naming
# the previous release. Same shape as the pin failure: the verdict was right and
# the accusation was wrong, and the reader was sent to measure a place where the
# evidence was fine.
# 0653. AND AGAIN: 54 -> 55, with the rule this increment adds: a gate may
# MEASURE a remedy and it may not THROW IT AWAY. The live scan-record stage
# filtered its child's output through an allow-list of line shapes, and the
# candidate block -- the pin the reader is supposed to paste -- matched none of
# them: the block was computed correctly and then dropped, silently. MEASURED:
# 69 lines out of the child, 17 kept, 46 dropped, the 3 candidate lines among
# them, and the gate log holding exactly the 17. The fix is structural -- the
# block is passed through whole, and "whole" is asserted by its SHAPE -- and
# the assertion is shown to go red by the release gate's own self-test, on the
# same input, with the old filter as the control.
# 0660. AND AGAIN: 60 -> 61, with the rule this increment adds: a document sentence that
# names the PUBLISHED artifact is a live claim about the registry, and the publish invalidates
# it the moment it happens -- so the repair is a MEASUREMENT (read the published bytes and
# this tree's own build, and rewrite the sentence from those numbers), and never a relaxation
# of the check.
# 0661. AND AGAIN: 61 -> 62, with the rule this increment adds: "no visible binding" is a
# statement about the SYMBOL TABLE the caller gave, so shrinking the ANALYSIS shrinks that table
# and turns a defect into an UNDECIDABLE -- which is neither a defect nor an absence -- while
# shrinking the REPORT only costs noise. MEASURED: the bridge, given an empty table, reports
# eight undefined names on a file the tree scan reports as clean; and the one scope knob this
# scanner has moves the private-name table while leaving the interface table alone. So the scope
# that may be turned is the report's, and this tree has no report scope yet.
# 0662. AND AGAIN: 62 -> 63, with the rule this increment adds: a number that is the SUM
# of other numbers is a DERIVED quantity and must be derived where it is derived, and a
# statement this repository has already refuted may only appear as a REFUTED RECORD.
# MEASURED: the seven corpus pins summed to exactly the 30,340 the READMEs published at
# 0615 and to 30,288 today, with nothing watching the documents; and the claim that an
# interface file never carries a parameter list is still asserted in one section of a
# README that calls it WRONG in another section.
# 0663. AND AGAIN: 63 -> 64, with the rule this increment adds: a document that shows
# what the tool PRINTS is a second implementation of what the tool prints, and the
# scope of that rule is EVERY shipped document and not the one that happened to be
# noticed. MEASURED: three shipped documents showed the scanner's output; all three
# had drifted; and the gate that held one of them was never pointed at the other two.
# 0702. AND THE PIN MOVED TO 71 with the rule this increment adds: a pin that
# only a LATE stage checks is only checked when every stage before it is green,
# so "the gate did not say" and "the gate checked it and it was green" are two
# different claims. MEASURED: the last full run of this gate stopped at the
# mutation stages (mutate:0413, mutate:0461), and the per-function census stage
# sits AFTER them -- so the stale census pin was never looked at, and it stayed
# stale through the release that moved the module view's own pin (30 -> 22)
# without moving this one.
# 0670. AND AGAIN: 71 -> 72, with the rule this increment adds: a criterion's
# INPUT must sit in the same construct as the thing it serves -- a lookahead
# that reads past the end of an interpolation reads another piece of code, and
# a count of the NAMED interface roots is not a count of the roots that were
# read -- and "was the boundary crossed or not" is adjudicated by the OTHER
# grammar at that boundary, never by the analyzer's own intuition.
# MEASURED: the lookahead dropped a READ, so a used local was reported as
# unused -- the compiler takes that file with exit 0 and zero warnings, beside
# a positive control where a genuinely unused local IS warned about; and the
# IFACE line counted a root that was never found, which the analyzer's own
# rule forbids -- after the fix 66 projects print (dirs=2) and the 4 with a
# real .mooncakes print (dirs=3), with types and values unchanged.
# 0671. AND AGAIN: 72 -> 73, with the rule this increment adds: a floor must
# name every symbol the artifact actually asks for -- the two it omitted were
# the direction that DROPS USERS -- and "this round changed no code" is not a
# reason the books need no audit, because books age on their own and the stale
# one does not ring.
# MEASURED: the artifact asked for 95 symbols and the contract named 93; the
# PUBLISHED 0.7.0 asks for the SAME 95 (both set differences empty); the
# contract is 96 now, one wider than the build (`thread_pool/make_fsync_job`
# stays, as a floor should), and the floor did NOT move -- both new symbols are
# declared by the core the floor names, in the core's own history (9bc14cb,
# 0153c9d0, both before 2026-11-17). And a TAGGED release (0.7.0) had no
# published-bytes row; the gate named it by release, and the row was written
# from a re-hash of the published bytes, not from memory.
# 0677. AND AGAIN: 76 -> 77, with the rule this increment adds: a count with no
# way to list its members sends the reader to patch the source; and a comment
# that says the toolchain rejects a spelling ages exactly as fast as the
# toolchain does.
# 0679. AND AGAIN: 78 -> 79, with the rule this release adds: the per-function
# census reproduces 18 or 16 on the SAME wasm and the SAME corpus depending on
# whether `--extern-iface-dir` actually pointed at `.repos` -- a worktree A/B
# that omits it is a measurement of a different environment, not of a different
# tree.
$LOOP_RULES = '79'

# 0631. THE PIN THAT SAYS WHICH CORE THIS TREE WAS RE-GATED AGAINST. The CI
# workflows install the toolchain with NO version, so the runner gets the
# NEWEST toolchain and -- because the installer resolves the core separately --
# the NEWEST core. On 2026-11-20 that newest core REFUSED this tree:
# `moon check --deny-warn` failed with `unused_package`, and that check is the
# first thing CI runs. A release is therefore gated on the core, and this pin
# is the core the tree was re-gated on.
#
# The pin is compared as a BUILD HASH: the registry publishes the core as
# `0.1.<date>+<hash>` and the core's own `moon.mod` says `0.10.<n>+<hash>`, so
# the two strings differ and the hash is what they share.
#
# 0652. The pin MOVED, because the registry published a newer core on
# 2026-11-26 -- `0.1.20261126+3c0520448`, whose own `moon.mod` says
# `1.0.0-rc1+3c0520448` -- and the newest toolchain's `moonc` carries the same
# build hash. MEASURED, by `_verify/regate_newest_toolchain.ps1` against the
# tree on a COPY: moon 0.1.20261126 (ccd306a 2026-11-26) with core
# 1.0.0-rc1+3c0520448 runs `update`, `check --deny-warn`, `fmt --check`, the js
# and wasm and wasm-gc test runs and both wasm builds -- all eight green. The
# tree did NOT have to be fixed for this core: the 0631 suppression is still
# what it is, and the compiler says the same thing about it.
#
# AND THE COMPILER'S ROW DID NOT MOVE EITHER: `moon check --target all` over
# the published `riantr/LunaFlow@0.1.37` reports 93 warnings and 0 errors under
# moonc 1.0.0-rc1+3c0520448, the same 93 and 0 the README publishes for
# moonc 0.10.22+124d61d05. So the READMEs' row did not have to be revised, and
# the record in `_verify/fixtures/lunaflow_scan_0.6.0_0.1.37.out` did not have
# to be re-captured: the scan is the ANALYZER's measurement and the analyzer did
# not move. Only the compiler moved, and only the compiler's row was at risk.
#
# 0653. THE LAST TWO SENTENCES ABOVE ARE NOW HISTORICAL. The capture WAS
# re-taken, and the corpus did move -- but not the analyzer. The record was
# re-measured against `riantr/LunaFlow@0.1.38`, which is a different tree, and
# the scan of THAT tree is a different measurement. The reason the capture moved
# is the corpus, not the analyzer, and the two reasons must not be confused:
# "the analyzer moved" would have invalidated the row, "the corpus moved" only
# invalidates the row if the row claims to be about that corpus. This row does.
#
# 0701. AND THE PIN MOVED AGAIN, because the registry published a newer core on
# 2026-12-07 -- `0.1.20261207+ca74ebe6d`, whose own `moon.mod` says
# `1.0.0-rc2+ca74ebe6d` -- and the gate's own stage said so out loud:
#
#     the registry publishes: 0.1.20261207+ca74ebe6d
#     the tree was re-gated on: 1.0.0-rc1+3c0520448
#     FAIL: the registry publishes a newer core (ca74ebe6d), and this tree was re-gated on 3c0520448.
#
# THE FIX IS THE RE-GATE, and the re-gate is what that stage names. MEASURED on a
# COPY of this tree -- a re-gate must not touch the tree it re-gates -- with
# `moon 0.1.20261207 (454d7df 2026-12-07)` and core `1.0.0-rc2+ca74ebe6d`:
# `update`, `check --deny-warn`, `fmt --check`, the js and wasm and wasm-gc test
# runs and both wasm builds -- ALL EIGHT GREEN:
#
#     REGATE OK: the tree builds and tests on moon moon 0.1.20261207 (454d7df 2026-12-07)
#                with core 1.0.0-rc2+ca74ebe6d.
#
# The tree did NOT have to be fixed for this core: the 0631 suppression is still
# what it is, and the compiler says the same thing about it. NOT ONE LINE OF
# `src/` CHANGED.
#
# AND THE COMPILER'S ROW DID NOT MOVE EITHER -- and this time it was measured on
# BOTH cores, over the SAME fetched tree (`riantr/LunaFlow@0.1.40`):
#
#     the old core (1.0.0-rc1+3c0520448)   93 warnings, 0 errors
#     the new core (1.0.0-rc2+ca74ebe6d)   93 warnings, 0 errors
#
# So the READMEs' row did not have to be revised and the capture did not have to
# be re-taken: the compiler's row is the compiler's measurement, and the compiler
# says the same thing about the same tree under both cores. ON THIS HOST the
# running compiler is the OLD core, so the live check reports that row as
# UNKNOWN -- which is exactly what 0650 says it does when the running compiler is
# not the pinned one, and an unknown is not a failure.
#
# AND THE RE-GATE SCRIPT ITSELF HAD THREE DEFECTS, all MEASURED on 2026-12-07 and
# all fixed in `_verify/regate_newest_toolchain.ps1`:
#
#   1. A WARM CACHE KEPT A STALE TOOLCHAIN. The toolchain was downloaded only
#      when `bin\moon.exe` was MISSING, so the second run of the day tested
#      whatever the cache happened to hold while the core beside it was
#      refreshed -- and the verdict line then named a toolchain that is not the
#      one CI installs. MEASURED: the toolchain archive carries NO core (276
#      entries, 0 of them under `lib/core/`), so the toolchain and the core are
#      two separate artifacts; the cached archive was 94,358,539 bytes against
#      the server's 94,716,577.
#   2. THE RESUME SPLICED TWO DIFFERENT ARTIFACTS. `curl -C -` appended the new
#      bytes to the smaller cached file. SHOWN, not argued: against a server
#      that speaks RANGE, resuming a 400-byte file of ANOTHER artifact produced a
#      1000-byte file with the right LENGTH and the wrong CONTENT -- neither
#      artifact -- and the fixed `Get-File` produces the served artifact byte for
#      byte instead.
#   3. THE INSTALLED PROGRAM WAS NEVER TIED TO THE ARCHIVE, so a warm cache
#      could run a toolchain out of an archive the server had moved on from.
#      MEASURED: the archive's central directory carries every entry's size
#      (`bin/moon.exe` is 12,554,752 bytes in the archive and on disk), so the
#      two are compared for free.
#
# The fixed script says WHICH artifact it has, and -- when it could not ask the
# server -- says THAT IT DID NOT ASK. The stale-archive branch was exercised in
# the POSITIVE direction (the cached archive IS the server's, 94,716,577 bytes,
# and the installed `moon.exe` IS the archive's copy, 12,554,752 bytes); its
# NEGATIVE direction was not exercised end to end, because the download link
# currently serves about 4 KB/s (MEASURED: 81,920 bytes in 20 s), so a full
# re-download would take hours.
$CORE_REGATED = '1.0.0-rc2+ca74ebe6d'

# 0650. THE PIN FOR THE PUBLISHED SCAN RECORD -- the one measurement in this
# repository that is taken on SOMEBODY ELSE'S code and published in the READMEs.
#
# MEASURED, and the reason it is a pin and not prose: the READMEs published a row
# about `moonbitlang/core` -- 1766 files, 1705 parsed, 30 actionable -- that no
# gate could check, because `check_readme_links.ps1` derives the corpus numbers
# from the pin table and that row was NOT in the pin table. A published number
# that is not pinned is a number that rots silently, and this one had been true
# for a release and a half.
#
# The row now names the two PUBLISHED packages it was measured on, and it is
# measured by `_verify/check_lunaflow_scan.ps1`, which checks the EVIDENCE (the
# captured output of the scan, committed at
# `_verify/fixtures/lunaflow_scan_<analyzer>_<corpus>.out`), this PIN, and both
# READMEs against each other -- and, with -Live, re-measures the whole thing
# against the registry.
#
# THE ANALYZER'S VERSION IS PART OF THE PIN because `moonx` does not say which
# version of the analyzer it ran (MEASURED: its output names the TARGET and the
# corpus, and nothing else), so a capture that does not carry the analyzer's
# version in its FILE NAME is not evidence of anything.
#
# `pct` is the ANALYZER's own percentage, not a re-computation: 75 of 78 is
# 96.1538 per cent, which ROUNDS to 96.2 and TRUNCATES to 96.1, and the analyzer
# prints 96.1. A second rule for the same number is a second place to be wrong.
#
# 0653. THE CORPUS MOVED, so the record was RE-MEASURED and RE-PINNED. The
# registry published `riantr/LunaFlow@0.1.38` at 2026-11-27T14:35:16Z, in the
# middle of the 0652 gate run, and a record that names versions which have moved
# on is stale even when the numbers happen not to have moved. The new capture is
# `_verify/fixtures/lunaflow_scan_0.6.0_0.1.38.out` (32,354 bytes, 425 lines,
# LF, no BOM) and it was taken at the BYTE LEVEL -- `cmd`'s redirection copies
# what the program WROTE, and a capture whose line endings were normalised is a
# capture of something slightly different from what was observed.
#
# WHAT MOVED AND WHAT DID NOT. The corpus grew: 76 files -> 78, 73 parsed ->
# 75, notices 665 -> 684, unchecked 2877 -> 2883, total 707 -> 726, and the
# percentage 96.0 -> 96.1. WHAT DID NOT MOVE: the analyzer (still 0.6.0), the
# actionable count (still 3, all three in the corpus's own `fixtures/eva_demo/
# lib.mbt`), the unreliable count (39), the withheld count (0), the notparse
# count (3), the product source's own actionable count (0), the largest
# raw-finding file (`src/app/model.mbt`) and its count (47). So the row the
# READMEs publish about somebody ELSE'S code grew, and the row about THIS
# repository's own source did not.
#
# 0657. THE CORPUS MOVED AGAIN, so the record was RE-MEASURED and RE-PINNED again. The
# registry published `riantr/LunaFlow@0.1.40`, and the record named `0.1.38` -- so the
# record was STALE, and a record that names versions which have moved on is stale EVEN IF
# the numbers did not move. The gate said so BY ITSELF and printed the remedy:
#   the latest of riantr/LunaFlow   0.1.38  FAIL (the registry now serves 0.1.40)
#   === the candidate: the same scan against @latest ===
#   $LUNAFLOW_SCAN = 'analyzer=0.6.0|corpus=0.1.40|files=78|parsed=75|pct=96.1|...'
#
# THE CAPTURE WAS RE-TAKEN WITH THE PINNED PAIR, because the evidence has to be evidence
# of what a READER gets: the published analyzer over the published corpus. It was taken
# at the BYTE LEVEL -- `cmd`'s redirection copies what the program WROTE -- and it is
# `_verify/fixtures/lunaflow_scan_0.6.0_0.1.40.out` (32,781 bytes, 431 lines, LF, no
# BOM, sha256 96bd6f0476c3003ec042139c23b25ae134c0815b39c75f2965a8a131f9b643b4). The old
# capture was RENAMED, not kept beside it: the file name carries both versions, and two
# captures are two records for one pin.
#
# WHAT MOVED: notices 684 -> 689, unchecked 2883 -> 2899, total 726 -> 731. WHAT DID NOT
# MOVE: files (78), parsed (75), the percentage (96.1), the actionable count (3, all
# three still in the corpus's own `fixtures/eva_demo/lib.mbt`), the unreliable count
# (39), the withheld count (0), the notparse count (3), the product source's own
# actionable count (0), the largest raw-finding file (`src/app/model.mbt`) and its count
# (47). And the COMPILER'S ROW did not move either -- see $LUNAFLOW_MOONCHECK below.
#
# 0659. THE PUBLISH HAPPENED, so the capture was RE-TAKEN WITH THE PUBLISHED 0.6.1 and the two
# were COMPARED. The registry now serves 0.6.1, and the published artifact's report body over
# the published corpus is byte-for-byte the 427 lines this tree's own build gave before the
# publish -- so the local capture is RATIFIED by the published one, and the fixture now carries
# the PUBLISHED capture, because the evidence has to be evidence of what a READER gets (0657's
# rule). The pin's FIELDS did not move: same analyzer, same corpus, same numbers.
#
# 0700. AND THE CAPTURE WAS RE-TAKEN FOR THIS VERSION, and the OLD ONE WAS RENAMED AWAY
# rather than kept beside it -- the file name carries both versions, and TWO captures are
# TWO records for one pin. MEASURED, not assumed: the package-contents gate counts the
# SCAN-RECORD captures -- the files under `_verify/fixtures/` whose name starts with
# `lunaflow_scan_` -- and it wants EXACTLY ONE. THE RULE IS A PATTERN AND NOT THE
# DIRECTORY, because that directory also holds the published self-scan's own two `.out`
# fixtures, which are not scan records, so a sentence that says "the captures under
# `_verify/fixtures/`" is a sentence a reader can check and find false. It went RED on
# this release with "the scan-record capture  2  FAIL (want 1)": the commit that added
# the 0.7.0 capture (`940b60c`) carried it BESIDE the 0.6.1 one -- TWO files matching the
# rule, and the rule wants ONE -- and the 0.6.1 one was deleted (`50689ed`) rather than
# kept.
#
# THE CAPTURE IS `_verify/fixtures/lunaflow_scan_0.7.0_0.1.40.out` (32796 bytes, 430 lines, LF, no BOM, sha256 6d2733b602cad25c4aaec3185963bda453a5807d3ae5954d36772d77724f271d).
#
# AND THE ORDER WAS THE REPOSITORY'S, written down in this file's own header long before this
# release: the local gate before the version is bumped, then bump/commit/tag/push, and THEN the
# stage that scans the version that was just published. Running the whole gate BEFORE the
# publish does not make a release safer -- it makes the gate report a fact about WHEN. Measured:
# the full gate on the release commit ABORTED at `published package self-scan` with "the scan
# produced no output. That is not a clean scan.", and the stage that reads the registry was
# SKIPPED rather than green; the remedy the header names (`-SkipMutations`) then ran the corpus
# comparison that the abort had left UNMEASURED, and it agreed with the pins.

# 0670. AND THE PIN MOVED THE ANALYZER'S VERSION, AND NOT ONE NUMBER ELSE. The
# capture was re-taken with THIS TREE'S OWN BUILD over the pinned corpus, at the
# BYTE LEVEL, and it was CALIBRATED against the PUBLISHED 0.7.0 artifact -- which
# exists now, so it did not exist last time. MEASURED: the report body of three
# runs -- this tree's own build, the published 0.7.0 artifact, and the committed
# 0.7.0 capture -- is BYTE-IDENTICAL (0 differing lines), the capture's own
# invariants hold, and the two builds of this tree (release and debug) give the
# same body too. So NEITHER of the two shapes this increment fixed is in this
# corpus, and the `(dirs=2)` it prints is the same number -- which is what the
# fix predicts when every root it names is really there. The capture is
# `_verify/fixtures/lunaflow_scan_0.7.1_0.1.40.out` (32,796 bytes, 430 lines, LF,
# no BOM) and the old one was RENAMED, not kept beside it: the file name carries
# both versions, and two captures are two records for one pin.
# 0672. AND THE RECORD WENT STALE AGAIN, THIS TIME BECAUSE SOMEBODY ELSE'S PACKAGE
# MOVED FORWARD. The registry serves `riantr/LunaFlow@0.1.44` (88 files) while the
# record named `0.1.40` (78). The analyzer did NOT move: the pin names the version
# this repository published, `0.7.1`. So the record was re-taken with the PUBLISHED
# artifact over the NEW corpus, in a scratch directory OUTSIDE this tree -- `moonx`
# creates `.repos/` under the current directory, and this repository's corpus A/B
# reads `.repos/`, so a scan run here would write the fetched package into the very
# tree the measurements are taken against.
#
# BOTH ROWS MOVED, AND THEY MOVED FOR DIFFERENT REASONS:
#
#     the analyzer's row   78 files / 75 parsed / 689 notices   ->   88 / 85 / 777
#     the compiler's row   93 warnings / 0 errors               ->   100 / 0
#
# The compiler's row moved under the SAME moonc -- `1.0.0-rc2+ca74ebe6d`, which is
# the core `$CORE_REGATED` names and the core the live stage measures with. So the
# TREE moved that row, not the compiler. Re-pinning only the scan row would have
# left the live stage red on the OTHER row: a stale record is not one number, and
# this one held TWO measurements that both had to be taken again.
#
# THE CAPTURE IS `_verify/fixtures/lunaflow_scan_0.7.1_0.1.44.out` (34162 bytes, 447
# lines, LF, no BOM), and the `0.1.40` capture was RENAMED AWAY rather than kept
# beside it: the name carries both versions, and two captures are two records for
# one pin.
#
# 0675. AND THE ANALYZER'S VERSION MOVED AGAIN, AND NOT ONE NUMBER ELSE. 0675
# reworded `FUnusedLocal` for two binding origins, so the record has to SAY that
# neither shape reaches this corpus's output, rather than assume it.
#
# MEASURED, AND THE EVIDENCE IS THE PUBLISHED ARTIFACT'S OWN RUN. The capture at
# `_verify/fixtures/lunaflow_scan_0.7.2_0.1.46.out` (35,647 bytes, 465 lines, LF,
# no BOM) is `moonx riantr/moonbit_static_analysis@0.7.2 riantr/LunaFlow@0.1.46`,
# run in a scratch directory OUTSIDE this tree -- so the analyzer the pin names and
# the analyzer that produced the bytes are the SAME PUBLISHED ARTIFACT, which is
# the strongest form this record takes. It was captured twice on the way here: the
# first run used the published 0.7.1 artifact, because 0.7.2's prebuilt wasm asset
# did not exist yet (`Error: Prebuilt wasm asset does not exist` -- the same
# UNKNOWN the release gate's live stage reported), and that body was LINE-FOR-LINE
# IDENTICAL to the one committed here: 464 lines each, 0 differing, once the one
# line that describes the INVOCATION rather than the measurement is set aside (the
# `TARGET` line's first field, which is the coordinate `moonx` resolved against the
# path `moonrun` was given). So the interim pin was a calibration and not a guess,
# and the 0.7.2 run then reproduced all 18 fields.
#
# AND THE CORPUS MOVED WITH IT, BECAUSE THE REGISTRY LEFT THE OLD ONE BEHIND. The
# gate says so in its own words -- `the latest of riantr/LunaFlow  0.1.44  FAIL
# (the registry now serves 0.1.46) -- the record is stale and must be re-measured`
# -- and it said so on the release commit, after this increment's first attempt
# re-pinned only the analyzer. Leaving the corpus at `0.1.44` would have shipped a
# record the repository's own gate calls stale, so BOTH ROWS WERE TAKEN AGAIN over
# the tree the registry now serves, and they moved for the reason 0672 warned
# about (somebody else's package moved, not this tree):
#
#     the analyzer's row   88 files / 85 parsed / 777 notices / top 47
#                      ->  93 / 90 / 830 / top 49   (3 actionable, src/ 0)
#     the compiler's row   100 warnings / 0 errors
#                      ->  116 / 0                  (same core, `$CORE_REGATED`)
#
# The compiler's row had to be taken again rather than carried over: it is a
# measurement OF A TREE, the tree moved, and re-pinning only the scan row would
# have left the live stage red on the other one.
#
# THE `0.1.44` CAPTURE WAS RENAMED AWAY rather than kept beside it: the name
# carries both versions, and two captures are two records for one pin.
#
# THE HASH IS WRITTEN BELOW AND RE-HASHED THERE, by `_verify/settle_0672_...ps1`
# row C2. The provenance paragraph this increment found still carried the sha256 of
# a capture that had been RE-TAKEN since -- same size (32,796 bytes), same line
# count (430), DIFFERENT bytes (recorded `6d2733b6...`, on disk `7A830AF2...`). A
# size and a line count are not identity; a hash inherited from the previous record
# is a claim about bytes that nobody re-read.
#
# 0678. AND THE RECORD WENT STALE ON BOTH VERSIONS AT ONCE, AND THIS WAS THE
# ONLY RED OF THE PREVIOUS FULL GATE RUN. The live stage said so in its own
# words:
#
#     the latest of riantr/moonbit_static_analysis   0.7.2  FAIL (the registry now serves 0.7.3) -- the record is stale and must be re-measured
#     the latest of riantr/LunaFlow                 0.1.46  FAIL (the registry now serves 0.1.48) -- the record is stale and must be re-measured
#
# and the live re-measurement of the OLD pair reproduced all nine SUMMARY
# fields -- so what moved was the VERSION, not a count. The candidate the gate
# printed from `@latest` agreed with the capture taken here, field for field.
#
# BOTH ROWS WERE TAKEN AGAIN over the tree the registry now serves, in a scratch
# directory OUTSIDE this tree:
#
#     the analyzer's row   93 files / 90 parsed (96.7%) / 830 notices / 39 unreliable / 3 notparse / top 49
#                      -> 101 / 99 (98.0%) / 912 / 24 / 2 / top 50   (3 actionable, src/ 0, withheld 0)
#     the compiler's row   116 warnings / 0 errors
#                      -> 117 / 0                    (same core, `$CORE_REGATED`)
#
# THE CAPTURE IS `_verify/fixtures/lunaflow_scan_0.7.3_0.1.48.out` (36,885 bytes,
# 478 lines, LF, no BOM), the output of
# `moonx riantr/moonbit_static_analysis@0.7.3 riantr/LunaFlow@0.1.48`, and the
# `0.7.2_0.1.46` capture was RENAMED AWAY rather than kept beside it: the name
# carries both versions, and two captures are two records for one pin. NOTPARSE
# is 2 files: `expected ')'` in `src/command/command.mbt` and `unexpected token
# ','` in `src/app/ffi.mbt`. The `expected loop variable` row is gone because the
# tuple-paren `for` head is read by 0.7.3.
#
# THE ANALYZER'S VERSION ROW MOVED TOO, AND WITH IT `moon.mod`. The pin names
# `analyzer=0.7.3`, and `_verify/check_lunaflow_scan.ps1` requires the READMEs to
# name the coordinate the capture was taken with -- while
# `_verify/check_readme_links.ps1` requires every `moonbit_static_analysis@X` in
# the READMEs and SKILL.md to be the version `moon.mod` declares. The two gates
# only agree after `moon.mod` says `0.7.3` (the version the registry already
# serves) and the documents say `0.7.3` wherever they name this package. This is
# a version ALIGNMENT, not a publish: nothing is tagged or pushed by this
# increment.
#
# AND `_verify/check_release_freshness.ps1` FOLLOWS FROM THAT: its anchor is the
# commit that set the version, so under `0.7.3` the source has not moved after the
# anchor, and the documents must NOT carry the "one increment ahead" sentence.
# It was removed from both READMEs (0673 had added it while `moon.mod` still said
# `0.7.2`).
#
# THE HASH BELOW IS THE HASH OF THESE BYTES, re-hashed by
# `_verify/settle_0672_lunaflow_remeasured.ps1` row C2.
#
# 0679. RE-MEASURED OVER 0.1.50 WITH THIS RELEASE'S OWN BUILD (see the 0680 note
# right below: after the publish the corpus moved on to 0.1.51).
# `riantr/LunaFlow@0.1.50` was what the registry served:
# 101 -> 106 files, 99 -> 104 parsed (98.1 %), notices 912 -> 977, unreliable
# 24 -> 26, total 939 -> 1006, unchecked 3703 -> 4073, actionable stays 3,
# notparse stays 2 (`expected ')'` src/command/command.mbt, `unexpected token
# ','` src/app/ffi.mbt), top_file stays src/app/model.mbt at 50. `moon check
# --target all` over 0.1.50: 117 -> 118 warnings, 0 errors (same
# `$CORE_REGATED`).
#
# THE CAPTURE AT 0679 WAS `_verify/fixtures/lunaflow_scan_0.7.4_0.1.50.out` (40,158
# bytes, 523 lines, LF, no BOM), taken in a scratch directory OUTSIDE this tree
# (`%TEMP%\lf074_b6803b05`) with this tree's local 0.7.4 debug wasm through
# `moonrun ... riantr/LunaFlow@0.1.50 --extern-iface-dir .repos
# --no-auto-fetch-deps --findings-shown-per-file 1000000` -- NOT with
# `moonx @0.7.4`, because 0.7.4 was not on the registry yet when it was taken.
# After the tag published, the published artifact re-measured the record over the
# tree the registry now serves (0.1.51) and its bytes are the capture now -- see
# the 0680 note below. `0.7.3_0.1.48` and `0.7.4_0.1.50` are removed, not kept
# beside it.
#
# 0680. AFTER THE PUBLISH THE CORPUS MOVED AGAIN (0.1.50 -> 0.1.51), AND IT
# MOVED FOR SOMEBODY ELSE'S REASON -- the same shape as 0672 and 0673. The full
# gate said, in its own words:
#
#     the latest of riantr/LunaFlow  0.1.50  FAIL (the registry now serves 0.1.51)
#     -- the record is stale and must be re-measured
#
# Against the PINNED 0.1.50 the published 0.7.4 reproduced every field. LunaFlow
# 0.1.51 added one file of its own (`src/app/qa_round12_wbtest.mbt`, 106 -> 107
# files) and changed six files the analyzer already reads (`abs.mbt`,
# `funnel.mbt`, `interp.mbt`, `minimize.mbt`, `report.mbt`, `scope.mbt`) and the
# PARTIAL boundary of `command.mbt` (read up to line 180 -> 185). The record was
# re-measured with the PUBLISHED 0.7.4 artifact (`moonx
# riantr/moonbit_static_analysis@0.7.4 riantr/LunaFlow@0.1.51`, scratch dir
# outside this tree):
#
#     the analyzer's row   106 / 104 / 977 / 26 / 4073 / 1006      (3 actionable, top 50)
#                      ->  107 / 105 (98.1%) / 987 / 28 / 4094 / 1018   (3 actionable, top 50)
#     the compiler's row   118 warnings / 0 errors  ->  118 / 0   (re-measured, unmoved)
#
# pct is still 98.1 (105*1000/107 = 981), notparse is still 2, withheld 0,
# actionable 3 (all in fixtures/eva_demo/lib.mbt), top_file src/app/model.mbt at 50.
#
# THE CAPTURE IS `_verify/fixtures/lunaflow_scan_0.7.4_0.1.51.out` (40,851 bytes,
# 532 lines, LF, no BOM), the published artifact's own output over 0.1.51.
#
# the capture's sha256 f480a25b77e89230ca49d72ebc360be2aaca6e1fc65308b9d49961e9d832ea5b
$LUNAFLOW_SCAN = 'analyzer=0.7.4|corpus=0.1.51|files=107|parsed=105|pct=98.1|actionable=3|notices=987|unreliable=28|withheld=0|unchecked=4094|total=1018|notparse=2|src_actionable=0|defects_in=fixtures/eva_demo/lib.mbt|top_file=src/app/model.mbt|top_findings=50'

# 0650. AND THE COMPILER'S ROW, which is a DIFFERENT tool's measurement and is
# pinned separately so that the two are never confused for each other: `moon
# check --target all` over the same fetched tree reports "93 warnings, 0
# errors". It was measured with the core this tree is gated against
# ($CORE_REGATED), because the compiler's diagnostics move with the compiler --
# so the live check compares this row ONLY when the running compiler IS that
# core, and says UNKNOWN otherwise.
#
# 0653. RE-MEASURED OVER 0.1.38, AND THE NUMBER DID NOT MOVE: `moon check
# --target all` over `riantr/LunaFlow@0.1.38` reports the same 93 warnings and
# 0 errors under moonc 1.0.0-rc1+3c0520448. That is a MEASUREMENT, not an
# assumption -- the compiler's row is about a TREE, and the tree moved, so the
# row was taken again over the tree the pin now names. It happens to be the
# same number, which is worth knowing and worth not assuming: the two trees
# differ (76 files against 78, 665 notices against 684), so the compiler
# agreeing on both is a fact about the compiler, not a coincidence of the row.#
# 0657. RE-MEASURED OVER 0.1.40, AND THE NUMBER DID NOT MOVE: `moon check --target all`
# over `riantr/LunaFlow@0.1.40` reports the same 93 warnings and 0 errors under moonc
# 1.0.0-rc1+3c0520448. The compiler's row is about a TREE, and the tree moved AGAIN, so
# the row was taken again over the tree the pin now names.

# 0672. RE-MEASURED OVER 0.1.44, AND THIS TIME THE NUMBER DID MOVE. `moon check
# --target all` over `riantr/LunaFlow@0.1.44` reports 100 warnings and 0 errors
# under moonc `1.0.0-rc2+ca74ebe6d` -- the core `$CORE_REGATED` names, so the live
# stage COMPARES this row instead of calling it UNKNOWN. The same core over the
# 0.1.40 tree reported 93, measured twice: 0657's run, and this release's full-gate
# run on 2026-12-12 printed `the compiler's row  93/0  OK`. So the seven warnings
# that arrived belong to the new tree, not to the compiler: the compiler did not
# change, the corpus did -- which is why this row had to be taken again rather than
# carried over from 0657.
# 0675. RE-MEASURED OVER 0.1.46, AND IT MOVED AGAIN FOR THE SAME REASON. `moon
# check --target all` over `riantr/LunaFlow@0.1.46` reports 116 warnings and 0
# errors under moonc `1.0.0-rc2+ca74ebe6d`, which IS `$CORE_REGATED`, so the live
# stage compares this row instead of calling it UNKNOWN. 100 became 116 because
# sixteen warnings arrived with the corpus -- 93 files against 88 -- and not
# because the compiler moved: the core string is the one the previous row was
# measured with, and the analyzer's row on that same tree was re-taken in the same
# run.
# 0678. RE-MEASURED OVER 0.1.48, AND IT MOVED AGAIN FOR THE SAME REASON. `moon
# check --target all` over `riantr/LunaFlow@0.1.48` reports 117 warnings and 0
# errors under moonc `1.0.0-rc2+ca74ebe6d`, which IS `$CORE_REGATED`. 116 became
# 117 because one more warning arrived with the corpus -- 101 files against 93 --
# and not because the compiler moved: the analyzer's row on that same tree was
# re-taken in the same run.
# 0679. RE-MEASURED OVER 0.1.50, AND IT MOVED AGAIN FOR THE SAME REASON. `moon
# check --target all` over `riantr/LunaFlow@0.1.50` reports 118 warnings and 0
# errors under moonc `1.0.0-rc2+ca74ebe6d`, which IS `$CORE_REGATED`. 117 -> 118
# because one more warning arrived with the corpus -- 106 files against 101 --
# and not because the compiler moved.
# 0680. RE-MEASURED OVER 0.1.51, AND IT DID NOT MOVE: `moon check --target all`
# over `riantr/LunaFlow@0.1.51` reports 118 warnings and 0 errors under moonc
# `1.0.0-rc2+ca74ebe6d`, which IS `$CORE_REGATED`.
$LUNAFLOW_MOONCHECK = 'warnings=118|errors=0'

#   $SOUNDINESS_SOUND    the deck's three-way verdict, DERIVED per family by
#   $SOUNDINESS_SOUNDY   `_verify/check_family_roster.ps1` from the SOURCE, and
#   $SOUNDINESS_UNSOUND  pinned here so the derivation has something to be
#   $SOUNDINESS_UNSOUND_IDS  checked against. The deck is `Soundiness` (Yue Li
#                        and Tian Tan, Nanjing University, 2021 Fall), p.14:
#                        "A soundy analysis aims to capture all dynamic
#                        behaviors with certain hard language features unsoundly
#                        handled within reason"; "A sound analysis requires to
#                        capture all dynamic behaviors"; "An unsound analysis
#                        deliberately ignores certain behaviors in its design
#                        for better efficiency, precision or accessibility".
#                        The three differ by the CAUSE of the gap, so the gate
#                        derives the verdict from the declared causes and a
#                        hand-written verdict could not drift from them.
# 0602. THE COUNTS ARE 0 / 15 / 3, and the third number is the one the deck's
# p.10 is about: every family has at least one exclusion, three of them have a
# DELIBERATE one, and the three are named. The pin is on the IDS, not only on
# the count, because a count that moves without the ids moving is a count
# whose reason changed.
$SOUNDINESS_SOUND = '0'
$SOUNDINESS_SOUNDY = '15'
$SOUNDINESS_UNSOUND = '3'
$SOUNDINESS_UNSOUND_IDS = 'X-ARG-TYPE-NAMED-ARITY|X-OP-PIPE-EXEMPT|X-NOSEC-REALITY'

#   $RAISEQ_REACH   the reach of the `raise?` construct 0503 fixed, measured by
#                   `_verify/measure_0503_reach.ps1`: the return-position sites
#                   and the files carrying them, in the pinned core corpus.
#   $RAISEQ_OTHERS  the same measurement over the other six corpora and this
#                   analyzer's own source. It is ZERO, and it is pinned because
#                   "the reach is confined to core" is a claim, not a remark.
# 0570. THE PIN MOVED, and the corpus moved with it: 188 sites in 33 files ->
# 221 sites in 36 files. The `raise?` construct did not spread -- the other six
# corpora and this repository's own source are still at zero, which is what
# $RAISEQ_OTHERS pins -- the corpus that carries it is simply a larger one.
$RAISEQ_REACH = '225|37'
$RAISEQ_OTHERS = '0'

# THE EMPTY-PIN GUARD. A pin that is empty is not a pin -- it is a comparison
# against nothing, and it fails in the most confusing way there is: the pinned
# value printed next to the measured one comes out BLANK, and a reader has to
# notice the blank before they can believe the number. The self-scan stage
# printed "pinned : " with nothing after it, and that blank is the only reason
# the bug was one reading away from being "the measurement drifted". A stage
# that had compared silently would have passed.
$emptyPins = @()
if ([string]::IsNullOrWhiteSpace($NOTICE_TOTAL)) { $emptyPins += 'NOTICE_TOTAL' }
if ([string]::IsNullOrWhiteSpace($SELF_FILES))    { $emptyPins += 'SELF_FILES' }
if ([string]::IsNullOrWhiteSpace($SELF_NOTICES))  { $emptyPins += 'SELF_NOTICES' }
if ([string]::IsNullOrWhiteSpace($SELF_PRINTED))  { $emptyPins += 'SELF_PRINTED' }
if ([string]::IsNullOrWhiteSpace($SELF_AGGREGATED)) { $emptyPins += 'SELF_AGGREGATED' }
if ([string]::IsNullOrWhiteSpace($SELF_CALLS))    { $emptyPins += 'SELF_CALLS' }
if ([string]::IsNullOrWhiteSpace($SELF_UNCHECKED)) { $emptyPins += 'SELF_UNCHECKED' }
if ([string]::IsNullOrWhiteSpace($SUPPOFF_LOCAL)) { $emptyPins += 'SUPPOFF_LOCAL' }
if ([string]::IsNullOrWhiteSpace($SUPPOFF_PARAM)) { $emptyPins += 'SUPPOFF_PARAM' }
if ([string]::IsNullOrWhiteSpace($SSA_COST))      { $emptyPins += 'SSA_COST' }
if ([string]::IsNullOrWhiteSpace($SSA_DECLINE))   { $emptyPins += 'SSA_DECLINE' }
if ([string]::IsNullOrWhiteSpace($NARRATIVE_CHAPTERS)) { $emptyPins += 'NARRATIVE_CHAPTERS' }
if ([string]::IsNullOrWhiteSpace($NOTICE_SPLIT_PRINTED)) { $emptyPins += 'NOTICE_SPLIT_PRINTED' }
if ([string]::IsNullOrWhiteSpace($NOTICE_SPLIT_AGGREGATED)) { $emptyPins += 'NOTICE_SPLIT_AGGREGATED' }
if ([string]::IsNullOrWhiteSpace($IFACE_SIG_AVAILABLE)) { $emptyPins += 'IFACE_SIG_AVAILABLE' }
if ([string]::IsNullOrWhiteSpace($IFACE_SIG_AGREES)) { $emptyPins += 'IFACE_SIG_AGREES' }
if ([string]::IsNullOrWhiteSpace($SELF_SURFACE)) { $emptyPins += 'SELF_SURFACE' }
if ([string]::IsNullOrWhiteSpace($SELF_SAMPLES)) { $emptyPins += 'SELF_SAMPLES' }
if ([string]::IsNullOrWhiteSpace($SURFACE_DECLARED)) { $emptyPins += 'SURFACE_DECLARED' }
if ([string]::IsNullOrWhiteSpace($SURFACE_COVERED)) { $emptyPins += 'SURFACE_COVERED' }
if ([string]::IsNullOrWhiteSpace($SURFACE_MISSING)) { $emptyPins += 'SURFACE_MISSING' }
if ($emptyPins.Count -gt 0) {
  Write-Output ('FATAL: the pins ' + ($emptyPins -join ', ') + ' are empty.')
  Write-Output '  A gate that compares against an empty pin compares against nothing.'
  Write-Output '  A pin must be DEFINED ABOVE the stage that reads it.'
  if (-not $SelfTest) { exit 1 }
}

# 0648. THE PIN-RECONCILIATION GUARD, and the check that did not exist.
#
# Two pins that are supposed to add up to a third are checked against EACH
# OTHER, before any stage runs. The corpus stage already checks the MEASURED
# split against the MEASURED total ("the eight-tree split adds up to the
# eight-tree total"), and its own comment says why a split pin alone is not
# enough -- "A pin on the split alone could be satisfied by two numbers that do
# not add up to the total". MEASURED 2026-11-26: the PINNED split was
# 4193 + 22137 = 26330 and the PINNED total was 24176, so the corpus stage
# went red -- seventy minutes in, on a tree that had NOT drifted, and with the
# drift NAMED as the corpus's fault. The verdict was right and the accusation
# was wrong, and nothing in the gate could tell the two apart.
#
# So the pins are checked against each other HERE: a pin set that does not
# close is a PIN defect, and it is found in a second instead of after an hour
# of looking for it in the corpus.
function Get-PinReconciliation {
  $sp = 0; $sa = 0; $tot = 0
  try {
    $sp = [int]$NOTICE_SPLIT_PRINTED
    $sa = [int]$NOTICE_SPLIT_AGGREGATED
    $tot = [int]$NOTICE_TOTAL
  } catch {
    return [pscustomobject]@{ Ok = $false; Reason = ('a pin is not a number: ' + $_.Exception.Message) }
  }
  if (($sp + $sa) -ne $tot) {
    return [pscustomobject]@{ Ok = $false; Reason = ('the pinned split ' + $sp + ' + ' + $sa + ' = ' + ($sp + $sa) + ' is not the pinned total ' + $tot) }
  }
  return [pscustomobject]@{ Ok = $true; Reason = '' }
}
$pinRecon = Get-PinReconciliation
if (-not $pinRecon.Ok) {
  Write-Output ('FATAL: ' + $pinRecon.Reason + '.')
  Write-Output '  Two pins that are supposed to add up to a third are checked against EACH OTHER.'
  Write-Output '  A pin set that does not close is not a corpus that drifted -- it is a PIN defect,'
  Write-Output '  and a gate that finds it an hour later, in the wrong place, has still got the hour.'
  if (-not $SelfTest) { exit 1 }
}

# --- the self-test ------------------------------------------------------------
# Shown to go red, because this gate's whole job is to go red. Three assertions,
# each of which the previous shape would have passed by accident.
if ($SelfTest) {
  Write-Output 'release gate -- SELF TEST'
  Write-Output ''
  Write-Output 'A. a stage whose body FAILS must report FAILED'
  Stage 'selftest: failing body' {
    Write-Output 'this body prints several lines on purpose'
    Write-Output 'and they must not turn a failure into a pass'
    $script:stageOk = $false
  }
  $a = (-not $script:lastOk)
  Write-Output ("   lastOk = {0}  -> {1}" -f $script:lastOk, $(if ($a) { 'PASS' } else { 'FAIL' }))

  Write-Output ''
  Write-Output 'B. a stage whose body throws must report FAILED'
  Stage 'selftest: throwing body' { throw 'deliberate' }
  $b = (-not $script:lastOk)
  Write-Output ("   lastOk = {0}  -> {1}" -f $script:lastOk, $(if ($b) { 'PASS' } else { 'FAIL' }))

  Write-Output ''
  Write-Output 'C. a stage whose body succeeds must report ok'
  Stage 'selftest: passing body' { Write-Output 'fine' }
  $c = $script:lastOk
  Write-Output ("   lastOk = {0}  -> {1}" -f $script:lastOk, $(if ($c) { 'PASS' } else { 'FAIL' }))

  Write-Output ''
  Write-Output 'D. a PATCHED source file must be REPORTED by the tree-restored check'
  # 0607. The check is a gate, and a gate that has never been shown to go red is
  # a comment. So the check is shown to go red: a source file is perturbed on
  # purpose, the check must report it, and the file is restored in a `finally`
  # so the self-test cannot leave the tree patched -- which is the very failure
  # the check exists to catch.
  $probe = 'src\core\core.mbt'
  $probePath = Join-Path $root $probe
  $probeBytes = $null
  $d = $false
  if (-not (Test-Path -LiteralPath $probePath)) {
    Write-Output '   FAIL: the probe file is missing, so the check was not exercised.'
  } else {
    $probeBytes = [System.IO.File]::ReadAllBytes($probePath)
    try {
      $perturbed = New-Object byte[] ($probeBytes.Length + 1)
      [Array]::Copy($probeBytes, $perturbed, $probeBytes.Length)
      $perturbed[$probeBytes.Length] = 0x0A
      [System.IO.File]::WriteAllBytes($probePath, $perturbed)
      $drift = Get-SourceTreeDrift
      $d = ($drift.Ok -and $drift.Files.Count -gt 0)
      Write-Output ('   the check reported {0} file(s) -> {1}' -f $drift.Files.Count, $(if ($d) { 'PASS' } else { 'FAIL' }))
    } finally {
      if ($null -ne $probeBytes) { [System.IO.File]::WriteAllBytes($probePath, $probeBytes) }
    }
    $after = Get-SourceTreeDrift
    if (-not $after.Ok -or $after.Files.Count -gt 0) {
      Write-Output ('   FAIL: the self-test left the tree patched: ' + ($after.Files -join ', '))
      $d = $false
    }
  }

  Write-Output ''
  Write-Output 'E. a tree-restored check that CANNOT READ must FAIL LOUDLY, not pass silently'
  # 0608. The 0607 body ended with `if ($code -ne 0) { return @() }`, so a git
  # that could not read the tree left the caller with an empty list -- and an
  # empty list reads as a CLEAN tree. MEASURED: a git that exits non-zero and
  # a git that is not on the PATH both read 0 files and both passed silently.
  #
  # So the check is shown to go red HERE, with a stub `git` that exits 1: the
  # reader must report that it could not read, and the assertion must fail.
  $e = $false
  $stub = Join-Path $env:TEMP ('gitstub_' + [guid]::NewGuid().ToString('N').Substring(0,8))
  New-Item -ItemType Directory -Force -Path $stub | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $stub 'git.cmd'), "@echo off`r`nexit /b 1`r`n")
  $savedPath = $env:PATH
  $savedStageOk = $script:stageOk
  try {
    $env:PATH = $stub + ';' + $savedPath
    $broken = Get-SourceTreeDrift
    $readFailed = (-not $broken.Ok) -and ($broken.Reason -ne '')
    Write-Output ('   the reader said: Ok={0} Reason="{1}" -> {2}' -f $broken.Ok, $broken.Reason, $(if ($readFailed) { 'PASS' } else { 'FAIL' }))
    Assert-SourceTreeRestored 'the self-test (with a git that cannot read)'
    $e = $readFailed -and (-not $script:treeRestoredOk)
    Write-Output ('   the assertion reported a clean tree -> {0}' -f $(if ($e) { 'PASS' } else { 'FAIL' }))
  } finally {
    $env:PATH = $savedPath
    $script:stageOk = $savedStageOk
    if ($script:results.Count -gt 0) { $script:results[$script:results.Count - 1].Ok = $true }
  }

  Write-Output ''
  Write-Output 'F. the restore must be BYTE-FOR-BYTE, not a checkout that rewrites the line endings'
  # 0608. MEASURED: `git checkout HEAD -- src/` restored `src/core/core.mbt` as
  # 62,420 bytes of CRLF while its blob is 61,242 bytes of LF, and `git diff`
  # then called the tree CLEAN. So the restore has to come from the blob, read
  # as bytes, and it has to be VERIFIED -- a restore that is not verified is a
  # restore that might not have happened.
  $f = $false
  if (-not (Test-Path -LiteralPath $probePath)) {
    Write-Output '   FAIL: the probe file is missing, so the restore was not exercised.'
  } else {
    $probeBytes = [System.IO.File]::ReadAllBytes($probePath)
    try {
      $perturbed = New-Object byte[] ($probeBytes.Length + 1)
      [Array]::Copy($probeBytes, $perturbed, $probeBytes.Length)
      $perturbed[$probeBytes.Length] = 0x0A
      [System.IO.File]::WriteAllBytes($probePath, $perturbed)
      Restore-SourceFiles -Files @('src/core/core.mbt')
      $restored = $script:restoreOk
      $now = [System.IO.File]::ReadAllBytes($probePath)
      $blob = Get-HeadBlobBytes 'src/core/core.mbt'
      $same = ($now.Length -eq $blob.Length)
      if ($same) { for ($i = 0; $i -lt $now.Length; $i++) { if ($now[$i] -ne $blob[$i]) { $same = $false; break } } }
      $f = ($restored -and $same)
      Write-Output ('   the restore reported {0}; the file is byte-identical to the blob: {1} -> {2}' -f $restored, $same, $(if ($f) { 'PASS' } else { 'FAIL' }))
    } finally {
      if ($null -ne $probeBytes) { [System.IO.File]::WriteAllBytes($probePath, $probeBytes) }
    }
    $afterF = Get-SourceTreeDrift
    if (-not $afterF.Ok -or $afterF.Files.Count -gt 0) {
      Write-Output ('   FAIL: the self-test left the tree patched: ' + ($afterF.Files -join ', '))
      $f = $false
    }
  }

  Write-Output ''
  Write-Output 'G. a gate that was TERMINATED produced no verdict, and that is not a FAILED gate'
  # 0609. The exit code cannot carry this fact -- a child killed with
  # `taskkill /F` reports 1, the same as a gate that failed on purpose -- so
  # the TRANSCRIPT carries it: a gate that ran to its verdict prints "GATE OK"
  # or "GATE FAILED", and a gate that was terminated prints neither.
  $gOk = $false
  $hOk = $false
  $iOk = $false
  $tmpGate = Join-Path $env:TEMP ('selftest_gate_' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.ps1')
  $savedOk = $script:stageOk
  $savedKilled = $script:stageKilled
  $savedLast = $script:lastOk
  $savedResults = $script:results
  try {
    # G: no output at all, and a non-zero exit -- the shape of a terminated child.
    [System.IO.File]::WriteAllText($tmpGate, "exit 1`r`n")
    $script:results = @()
    Stage 'selftest: a gate that was terminated' { Run-Gate $tmpGate }
    $gOk = ($script:stageKilled -and (-not $script:stageOk))
    Write-Output ("   stageKilled = {0}, stageOk = {1} -> {2}" -f $script:stageKilled, $script:stageOk, $(if ($gOk) { 'PASS' } else { 'FAIL' }))

    # H: the gate RAN and printed its verdict -- a real failure.
    [System.IO.File]::WriteAllText($tmpGate, "Write-Output 'GATE FAILED: selftest'`r`nexit 1`r`n")
    $script:results = @()
    Stage 'selftest: a gate that failed on purpose' { Run-Gate $tmpGate }
    $hOk = ((-not $script:stageKilled) -and (-not $script:stageOk))
    Write-Output ("   stageKilled = {0}, stageOk = {1} -> {2}" -f $script:stageKilled, $script:stageOk, $(if ($hOk) { 'PASS' } else { 'FAIL' }))

    # I: the gate's OWN SCRIPT died -- a crash, not a termination.
    [System.IO.File]::WriteAllText($tmpGate, "throw 'the gate's own fault'`r`n")
    $script:results = @()
    Stage 'selftest: a gate that crashed' { Run-Gate $tmpGate }
    $iOk = ((-not $script:stageKilled) -and (-not $script:stageOk))
    Write-Output ("   stageKilled = {0}, stageOk = {1} -> {2}" -f $script:stageKilled, $script:stageOk, $(if ($iOk) { 'PASS' } else { 'FAIL' }))
  } finally {
    $script:stageOk = $savedOk
    $script:stageKilled = $savedKilled
    $script:lastOk = $savedLast
    $script:results = $savedResults
  }

  Write-Output ''
  Write-Output 'J. two pins that must add up to a third are checked against EACH OTHER'
  # 0648. The guard above is shown to go red: one pin is moved by ONE, and the
  # guard must notice that the set does not close. And the pins must be back
  # when the self-test is over -- a self-test that leaves the gate's own pins
  # broken breaks the next run, which is the very failure the guard exists to
  # catch.
  $jOk = $false
  $savedSplitPrinted = $NOTICE_SPLIT_PRINTED
  $savedSplitAggregated = $NOTICE_SPLIT_AGGREGATED
  try {
    $NOTICE_SPLIT_AGGREGATED = ([int]$NOTICE_SPLIT_AGGREGATED + 1).ToString()
    $broken = Get-PinReconciliation
    Write-Output ('   the guard said: Ok=' + $broken.Ok + ' Reason="' + $broken.Reason + '" -> ' + $(if (-not $broken.Ok) { 'PASS' } else { 'FAIL' }))
    $jOk = (-not $broken.Ok)
  } finally {
    $NOTICE_SPLIT_PRINTED = $savedSplitPrinted
    $NOTICE_SPLIT_AGGREGATED = $savedSplitAggregated
  }
  $afterJ = Get-PinReconciliation
  if (-not $afterJ.Ok) {
    Write-Output ('   FAIL: the self-test left the pins broken: ' + $afterJ.Reason)
    $jOk = $false
  }

  Write-Output ''
  Write-Output 'K. the scan-record filter must print the CANDIDATE block whole'
  # 0653. The defect this asserts against: the stage used to filter the child's
  # output through an allow-list of line shapes, and the candidate block -- the
  # three lines that carry the REMEDY when the record has gone stale -- matched
  # none of them. So the block was measured and then thrown away, and the
  # reader was told to re-measure without being shown what to re-measure TO.
  #
  # So this asserts three things on ONE input: the OLD filter loses the pin
  # line (the defect, shown to be a defect), the NEW filter keeps it (the fix,
  # shown to fix something), and a block that is missing its pin line is
  # REFUSED rather than passed on (the guard, shown to go red).
  $kOk = $false
  $candSample = @(
    '  the live scan exited 0',
    '  live files                                           78  OK',
    '  the latest of riantr/LunaFlow                    0.1.40  FAIL (the registry now serves 0.1.41) -- the record is stale and must be re-measured',
    '  === the candidate: the same scan against @latest ===',
    "  `$LUNAFLOW_SCAN = 'analyzer=0.6.0|corpus=0.1.40|files=78|parsed=75|pct=96.1'",
    '  Re-measure with it, re-commit the capture under the new name, and re-pin the READMEs.',
    "  the repository's .repos/ is untouched          12329 files  OK"
  ) -join "`n"
  $legacy = Select-ScanRecordLinesLegacy $candSample
  $legacyPin = ($legacy | Where-Object { $_ -match '^\$LUNAFLOW_SCAN\s*=' }).Count -gt 0
  $legacyLost = (-not $legacyPin)
  Write-Output ('   the OLD filter kept the pin line: ' + $legacyPin + ' -> ' + $(if ($legacyLost) { 'PASS' } else { 'FAIL' }))
  $now = Select-ScanRecordLines $candSample
  $nowPin = ($now.Lines | Where-Object { $_ -match '^\$LUNAFLOW_SCAN\s*=' }).Count -gt 0
  Write-Output ('   the NEW filter kept the pin line: ' + $nowPin + ' -> ' + $(if ($nowPin) { 'PASS' } else { 'FAIL' }))
  # THE INJECTED DEFECT: the block arrives WITHOUT its pin line.
  $brokenSample = @(
    '  === the candidate: the same scan against @latest ===',
    '  Re-measure with it, re-commit the capture under the new name, and re-pin the READMEs.'
  ) -join "`n"
  $broken = Select-ScanRecordLines $brokenSample
  Write-Output ('   a block without its pin line is refused: ' + (-not $broken.Ok) + ' -> ' + $(if (-not $broken.Ok) { 'PASS' } else { 'FAIL' }))
  # THE CONTROL: a child that printed NO candidate at all is not an error.
  $noCand = Select-ScanRecordLines '  the live scan exited 0'
  Write-Output ('   a child with no candidate is not an error: ' + $noCand.Ok + ' -> ' + $(if ($noCand.Ok) { 'PASS' } else { 'FAIL' }))
  $kOk = $legacyLost -and $nowPin -and (-not $broken.Ok) -and $noCand.Ok

  Write-Output ''
  if ($a -and $b -and $c -and $d -and $e -and $f -and $gOk -and $hOk -and $iOk -and $jOk -and $kOk) {
    Write-Output 'SELF TEST PASSED: a failing stage is distinguishable from a passing one, a patched tree is reported, a tree that cannot be read is refused, the restore is byte-for-byte, a terminated gate is not reported as a failed gate, a pin set that does not close is refused, and the scan-record filter is shown to keep the candidate block that the old allow-list dropped.'
    exit 0
  }
  Write-Output 'SELF TEST FAILED: this gate cannot tell a failure from a pass. Do not trust a run.'
  exit 1
}

$failed = @()

# --- 1..3  formatting, check, all three test targets -------------------------
Stage 'moon fmt --check' { Run-Moon @('fmt','--check') }
if (-not $script:lastOk) { $failed += 'fmt' }

Stage 'moon check --deny-warn' { Run-Moon @('check','--deny-warn') }
if (-not $script:lastOk) { $failed += 'check' }

foreach ($t in @('js','wasm','wasm-gc')) {
  Stage ("moon test --target " + $t) { Run-Moon @('test','--target',$t,'--deny-warn') }
  if (-not $script:lastOk) { $failed += ('test:' + $t) }
}

Stage 'moon build --target wasm' { Run-Moon @('build','--target','wasm') }
if (-not $script:lastOk) { $failed += 'build:wasm' }
$wasm = Join-Path $root '_build\wasm\debug\build\moonbit_static_analysis.wasm'
if (-not (Test-Path $wasm)) {
  Write-Output ''
  Write-Output '  no wasm artifact -- the scan stages cannot run.'
  $failed += 'build:wasm'
}

# --- 3a  THE HOST CONTRACT OF THE ARTIFACT -----------------------------------
# 0.4.38 shipped a wasm that a user could not RUN.
#
# The published wasm is not self-contained: it imports 90 symbols from
# `moonbitlang/async`, and the HOST has to supply every one of them when the
# module is instantiated. `moonx` supplies them from the async package BUNDLED
# WITH THE USER'S TOOLCHAIN -- not from the version this package pins. The
# `moonbitlang/async` 0.22.5 -> 0.22.6 bump added three of them
# (`thread_pool/make_write_console_job`, `thread_pool/make_read_console_job`,
# `thread_pool/get_read_console_result`), and 0.22.6 declares those three as
# externs the host must provide. A user on a toolchain bundling 0.22.5 got:
#
#     LinkError: WebAssembly.Instance(): Import #5 "moonbitlang/async"
#     "thread_pool/make_write_console_job": function import requires a callable
#
# Nothing here saw it, because every gate in this repo runs the analyzer FROM
# SOURCE. The published BYTES were never linked against a host, so the artifact's
# host requirements were a fact no gate could see.
#
# So the RELEASE build is built here and audited against the pinned contract in
# `_verify\host_requirements.txt`. The debug build is audited too: both are
# audited, and the contract covers both.
Stage 'moon build --release --target wasm' { Run-Moon @('build','--release','--target','wasm') }
if (-not $script:lastOk) { $failed += 'build:wasm:release' }

Stage 'the host contract of the artifact (what a user''s toolchain must supply)' {
  Run-Gate (Join-Path $root '_verify\check_host_requirements.ps1')
}
if (-not $script:lastOk) { $failed += 'host-requirements' }

# 0638. THE PROOF THAT A GATE CAN GO RED IS A SELF-TEST, AND A SELF-TEST
# NOBODY RUNS IS A COMMENT. MEASURED on 2026-11-21: the release gate ran
# ELEVEN check gates' self-tests and did NOT run four more -- and two of
# those four had rotted. `check_transfer_scope.ps1`'s carried a fault that
# had stopped applying (it named a `file:line` the map had moved away
# from), and `check_release_freshness.ps1`'s carried four that had. Nothing
# noticed, because a proof that is never run cannot rot in a way anybody
# sees -- and the gate that holds the ROSTER was asking whether a gate's
# `-SelfTest` switch was LIVE, never whether anybody RUNS it.
#
# So the four gates that had no self-test stage of their own GET one, and
# `check_gate_roster.ps1` holds the class: every check gate that carries a
# live -SelfTest must have that self-test run by the release gate.
$HR = Join-Path $root '_verify\check_host_requirements.ps1'
Stage 'the host requirements, shown to go red (its own self-test)' {
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $HR -SelfTest 2>&1 | Out-String
  $code = $LASTEXITCODE
  $ErrorActionPreference = $prev
  foreach ($ln in ($o -split "`r?`n")) {
    if ($ln -match '(SELFTEST|CONTROL|FAIL|the defect|CAUGHT|MISSED|did not apply|did NOT catch)') { Write-Output ('  ' + $ln.Trim()) }
  }
  if ($code -ne 0) { $script:stageOk = $false }
}
if (-not $script:lastOk) { $failed += 'host-requirements-selftest' }

# --- 3b  the grammar probe's own verdicts can go red ---------------------------
# Placed after the wasm build because the control reads the scanner through it,
# and before the mutation gates because a probe that reports "no gaps" when it
# found one would make every parser comment that cites it worthless -- which is
# what 0.4.30 found, twice, in one file: a filtered run that dropped the canary,
# and a `.Count` on a scalar that silently suppressed both tallies.
$GP = Join-Path $root '_verify\grammar_probe_control.ps1'
if (-not (Test-Path $GP)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\grammar_probe_control.ps1'
  $failed += 'grammar-probe-control'
} else {
  Stage 'grammar probe control (its verdicts can go red)' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $GP 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(PASS|FAIL|  - )') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'grammar-probe-control' }
}

# --- 4  self-scan ------------------------------------------------------------
if ($failed.Count -eq 0) {
  Stage 'self-scan (own source)' {
    # 0542. `_verify` is excluded, and the reason is in `Scan-Tree`: the
    # untracked scratch copies under it are not the project's source, and the
    # published file count has to be reproducible from a clean checkout.
    #
    # 0603. `--metrics` is added HERE, and only here and in the corpus stage,
    # because the deck's p.40 pair is printed in the metrics block and the gate
    # has to MEASURE it rather than assert it. The SUMMARY line is the same
    # either way -- the metrics block is opt-in and prints after it -- so
    # adding the flag changes no number this stage already reads.
    #
    # 0613. `--honor-nosec` IS ADDED HERE, and this is the gate that would have
    # caught the false positive 0613 fixed.
    #
    # THE MEASUREMENT: with `--honor-nosec`, a scan of this tree reported TWELVE
    # actionable findings, and every one of them was a FALSE POSITIVE -- the
    # analyzer reading its own documentation of the `// nosec` syntax, and its
    # own test fixtures for that syntax, as live suppressions. The invented
    # family ids were English words.
    #
    # WHY ADD THE FLAG RATHER THAN ADD A STAGE. The `actionable == 0` assertion
    # is the gate that says "this tree has no defect in it", and with the flag
    # it covers the STRICTEST reading of the tree: even with every suppression
    # honoured, the analyzer finds nothing here that is not a defect.
    #
    # 0615. AND THE VERDICT IS NOT TAKEN HERE. It is taken by
    # `_verify\check_own_tree_clean.ps1`, which the release gate runs as its own
    # stage below -- and that gate also PROVES it can go red, by copying the
    # tree, planting a stale suppression in the copy and requiring the count to
    # move. The reason the VERDICT is not taken here as well is the one this
    # repository keeps repeating: two assertions of one claim in two files is a
    # second implementation, and a second implementation of a claim is a
    # defect. So the number is MEASURED here, where the scan already happened,
    # and the VERDICT is taken in one place.
    #
    # AND NO PIN MOVES. This tree carries NO real `// nosec` comment (MEASURED:
    # the whole tree and the pinned corpora hold 24 nosec-shaped comments, and
    # every one of them is prose or a test fixture), so honouring the flag
    # changes no number this stage reads -- the notices, the printed and
    # aggregated halves, the file count and the native surface are all the
    # same with and without it. What it changes is the FALSE POSITIVES, which
    # is the point.
    $text = Scan-Tree $wasm $root '_verify' @('--metrics', '--honor-nosec')
    $sum = Get-Summary $text
    Write-Output ('  ' + $sum)
    $files  = [int]([regex]::Match($sum, 'files=(\d+)').Groups[1].Value)
    $parsed = [int]([regex]::Match($sum, 'parsed=(\d+)').Groups[1].Value)
    $act    = [int]([regex]::Match($sum, 'actionable=(\d+)').Groups[1].Value)
    # 0618. THE SUMMARY's `unchecked=`: the call VISITS the lens could not type.
    $unc    = [int]([regex]::Match($sum, 'unchecked=(\d+)').Groups[1].Value)
    # actionable must be 0 AND every file must parse. The second condition is what
    # stops a scan that crashed half-way from reading as a clean tree.
    #
    # 0613. AND THE SCAN HONOURED `// nosec`, so every finding here would be a
    # finding on this tree that is not a defect. The message says so, because a
    # red row that names its cause beats a green row that measured nothing --
    # and 0613 measured exactly this: TWELVE of them, all of them this
    # analyzer's own documentation and its own test fixtures.
    if ($act -ne 0) {
      Write-Output ('  actionable is ' + $act + '. The VERDICT is the false-positive pin''s, and it is taken in `_verify\check_own_tree_clean.ps1` -- the stage below.')
    }
    elseif ($files -ne $parsed) { Write-Output ("  FAIL: parsed {0} of {1} files." -f $parsed, $files); $script:stageOk = $false }
    else { Write-Output ('  ' + $files + '/' + $files + ' parsed, actionable 0 (with `// nosec` honoured)') }

    # THE OWN-SOURCE FILE COUNT IS PINNED, and it was NOT until 0504.
    #
    # The README publishes it -- "Measured on this project's own source (178
    # files)" -- and NOTHING checked it: the release gate measured `$files` and
    # used it only to compare against `$parsed`, and `check_readme_links.ps1`
    # compared the README against a LITERAL 178 written into the gate itself.
    # A literal inside the gate that checks the README is a number that can
    # only ever agree with itself, and the file count moved twice -- 178 to 179
    # with 0503's test file, and 179 to 181 with 0504's two -- without
    # anything objecting.
    #
    # So the count is a PIN now, it is measured here, and the README gate
    # DERIVES its string from this pin instead of carrying its own.
    if ("$files" -ne $SELF_FILES) {
      Write-Output ('  FAIL: the own-source file count is ' + $files + ', pinned ' + $SELF_FILES + '.')
      $script:stageOk = $false
    } else {
      Write-Output ('  the own-source file count matches the pin (' + $files + ')')
    }

    # THE PUBLISHED FILE COUNT MUST DESCRIBE THE COMMITTED TREE, and until
    # 0614 nothing checked that.
    #
    # THE CLAIM 0542's comment makes is "a published number has to be
    # reproducible from a CLEAN CHECKOUT", and the `_verify` exclusion is the
    # first instance of enforcing it -- but it excluded a DIRECTORY, and a
    # file under `src/` slipped past it.
    #
    # MEASURED 0614, before the fix: the PACKAGE held 275 source files, a
    # CLEAN CHECKOUT of HEAD held 275, and the scan read 276 -- because
    # `src/lexer/lexer_0488_test.mbt` is an UNTRACKED, comment-only stub that
    # `.moonignore` names as "must never ship". So the number the README
    # published described neither the artifact nor a clean checkout, and the
    # pin had been one too high since 0488 created the file.
    #
    # AND THE ROW BELOW IS THE FIX FOR THE CLASS, not for that one file: the
    # files the scan READ are compared, ONE BY ONE, with the source files the
    # COMMITTED tree holds. An untracked file under `src/` now makes the gate
    # RED and NAMES itself, instead of quietly moving a published number.
    #
    # THE COMMITTED TREE is read with `git ls-tree -r HEAD`, and HEAD rather
    # than the INDEX on purpose: a clean checkout is HEAD, so this is the
    # count a reader of the repository would see.
    $scanned = @()
    foreach ($l in ($text -split "`r?`n")) {
      if ($l -match '^(FOUND|CLEAN)\t') {
        $p = (($l -split "`t")[-1]).Trim()
        if ($p.StartsWith($root)) { $rel = $p.Substring($root.Length) } else { $rel = $p }
        $scanned += (($rel.TrimStart('\', '/')) -replace '\\', '/')
      }
    }
    $committed = @()
    $gitCmd = Get-Command git -ErrorAction SilentlyContinue
    $lsOut = @()
    $gitOk = $false
    if ($null -ne $gitCmd) {
      $prevEA = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $lsOut = @(& git -C $root ls-tree -r HEAD --name-only 2>&1)
      $gitOk = ($LASTEXITCODE -eq 0)
      $ErrorActionPreference = $prevEA
    }
    if (-not $gitOk) {
      Write-Output '  FAIL: the committed tree could not be read, so the files the scan read could not be checked against it. A check that could not read is NOT a clean tree.'
      $script:stageOk = $false
    } else {
      foreach ($p in $lsOut) {
        $q = ([string]$p).Trim() -replace '\\', '/'
        if ($q -eq '' -or $q.StartsWith('_verify/')) { continue }
        # THE ANALYZER'S OWN KINDS, read out of `src/sa/main.mbt`: .mbt,
        # .mbti, .mbtp, .mbt.md and .mbtx.
        if ($q -match '\.(mbt|mbtx|mbti|mbtp)$' -or $q -match '\.mbt\.md$') { $committed += $q }
      }
      $onlyScanned = @($scanned | Where-Object { $committed -notcontains $_ })
      $onlyCommitted = @($committed | Where-Object { $scanned -notcontains $_ })
      if ($onlyScanned.Count -gt 0 -or $onlyCommitted.Count -gt 0) {
        Write-Output ('  FAIL: the scan read ' + $scanned.Count + ' file(s) and the committed tree holds ' + $committed.Count + ', and the two are not the same set.')
        foreach ($f in ($onlyScanned | Select-Object -First 8)) { Write-Output ('      read but NOT committed: ' + $f) }
        foreach ($f in ($onlyCommitted | Select-Object -First 8)) { Write-Output ('      committed but NOT read: ' + $f) }
        Write-Output '      A file the scan read but the committed tree does not hold is a LOCAL file: the published count would describe the local tree and not the package.'
        $script:stageOk = $false
      } else {
        Write-Output ('  the ' + $scanned.Count + ' files the scan read are EXACTLY the source files the committed tree holds (a clean checkout reads the same set)')
      }
    }

    # THE OWN-SOURCE NOTICES. 0506 changed what a scan RENDERS: a notice is
    # printed one per line only when it can HIDE a finding -- when its region
    # lies inside some function's extent -- and every other notice is counted
    # by shape in one `NOTICES` table. So the gate reads the analyzer's OWN
    # numbers -- the table's TOTAL line -- instead of counting rendered lines,
    # and it checks that the halves reconcile against the SUMMARY.
    #
    # 0508: the demotion puts the low-confidence findings on a line of their
    # own as well, so "the rendered lines" are the NOTICE lines now -- the
    # scope limits and the demoted findings together -- and the ParseError
    # family has its own check beside the reconciliation.
    $tab = Get-NoticeTable $text
    $sumNotices = [int]([regex]::Match($sum, 'notices=(\d+)').Groups[1].Value)
    $rendered = Get-NoticeLineCount $text
    $peDefect = Get-ParseErrorDefectCount $text
    $rowSum = 0
    foreach ($r in $tab.Rows) { $rowSum += $r.N }
    if ($sumNotices -ne 0 -and -not $tab.Present) {
      Write-Output ('  FAIL: the scan has ' + $sumNotices + ' notices but printed no NOTICES table.')
      $script:stageOk = $false
    } elseif ($tab.Notices -ne $sumNotices) {
      Write-Output ('  FAIL: the NOTICES table says ' + $tab.Notices + ' notices, the SUMMARY says ' + $sumNotices + '.')
      $script:stageOk = $false
    } elseif (($tab.Printed + $tab.Aggregated) -ne $sumNotices) {
      Write-Output ('  FAIL: printed ' + $tab.Printed + ' + aggregated ' + $tab.Aggregated + ' is not the ' + $sumNotices + ' notices.')
      $script:stageOk = $false
    } elseif ($rowSum -ne $tab.Aggregated) {
      Write-Output ('  FAIL: the table''s rows add up to ' + $rowSum + ', its TOTAL line says ' + $tab.Aggregated + '.')
      $script:stageOk = $false
    } elseif ($rendered -ne $tab.Printed) {
      Write-Output ('  FAIL: ' + $rendered + ' rendered notice lines, the table says ' + $tab.Printed + ' were printed.')
      $script:stageOk = $false
    } elseif ($peDefect -ne 0) {
      Write-Output ('  FAIL: ' + $peDefect + ' ParseError-family findings render as something other than a notice.')
      $script:stageOk = $false
    } else {
      Write-Output ('  the notices reconcile: ' + $sumNotices + ' = ' + $tab.Printed + ' printed + ' + $tab.Aggregated + ' aggregated; ' + $rendered + ' rendered notice lines, and no ParseError-family defect')
    }
    $script:selfNotices = $sumNotices
    $script:selfPrinted = $tab.Printed
    $script:selfAggregated = $tab.Aggregated

    # 0603. THE DECK'S p.40 PAIR, over this repository's own source. The
    # corpus stage adds the seven corpora to these two numbers, so the pin is
    # the EIGHT-TREE pair and this is its own-source half.
    $sig = Get-IfaceSig $text
    if ($null -eq $sig) {
      Write-Output '  FAIL: the scan printed no iface-sig metrics line.'
      $script:stageOk = $false
      $script:selfSigAvailable = 0
      $script:selfSigAgrees = 0
    } else {
      $script:selfSigAvailable = $sig.Available
      $script:selfSigAgrees = $sig.Agrees
      Write-Output ('  the cross-file targets this source could have had: ' +
        $sig.Available + ' available, ' + $sig.Agrees + ' agreeing on the arity')
    }

    # 0616. THE SPLIT OF THE REMAINDER, over this repository's own source. The
    # corpus stage adds the seven corpora to these five numbers, so the pin is
    # the EIGHT-TREE split and this is its own-source half.
    #
    # IT IS MEASURED AND NOT ASSERTED, and it is also CHECKED AGAINST ITSELF:
    # the row's own `sum` has to be the remainder the row splits, or the row is
    # printing a number that is not the sum of the numbers beside it.
    $split = Get-UnverifiedSplit $text
    if ($null -eq $split) {
      Write-Output '  FAIL: the scan printed no unverified-split metrics line.'
      $script:stageOk = $false
      $script:selfSplit = ''
    } else {
      $script:selfSplit = Get-SplitString $split
      if ($split.Sum -ne $split.NotVerified) {
        Write-Output ('  FAIL: the split row adds up to ' + $split.Sum + ' and the remainder it splits is ' + $split.NotVerified + '.')
        $script:stageOk = $false
      }
      Write-Output ('  the ' + $split.NotVerified + ' call sites this lens could not verify, by reason: ' +
        $split.SigUnknown + ' a cross-file value, ' + $split.NotCallable + ' not callable, ' +
        $split.Unresolved + ' unresolved, ' + $split.Method + ' a method call, ' +
        $split.DotDot + ' a `..` link')
    }

    # 0618. THE CALL METRICS ROW, over this repository's own source, PINNED. The row
    # is not new -- the analyzer has printed it for a long time -- but until this pin it
    # was not pinned, and a shipped document quotes it: `SKILL.md` shows the `--metrics`
    # block as the example of what it looks like, and the copy in that document had been
    # describing THIS tree as 194 files with an 8.2 % adequacy for eight releases.
    #
    # The tree is 280 files with a 19.9 % adequacy, and the numbers that were stale are in a
    # document that ships. A number that is published but not pinned is a number that rots --
    # so the row is pinned here, and `check_readme_links.ps1` derives `SKILL.md`'s copy of it
    # from THIS pin, the way it already does for the READMEs'.
    #
    # AND THE ROW IS CHECKED AGAINST ITSELF: the sites have to be the checked ones plus the
    # remainder, or the row is printing a number that is not the sum of the numbers beside it.
    $calls = Get-CallsMetrics $text
    if ($null -eq $calls) {
      Write-Output '  FAIL: the scan printed no calls metrics line.'
      $script:stageOk = $false
    } else {
      $measured = Get-CallsString $calls
      if ($measured -ne $SELF_CALLS) {
        Write-Output ('  FAIL: the call metrics are ' + $measured + ' and the pin says ' + $SELF_CALLS + '.')
        $script:stageOk = $false
      } else {
        Write-Output ('  the call metrics: ' + $calls.Sites + ' sites, ' + $calls.Checked + ' checked, ' +
          $calls.NotVerified + ' not verified (' + $calls.Share + ' %)')
      }
      if ($calls.Sites -ne ($calls.Checked + $calls.NotVerified)) {
        Write-Output ('  FAIL: the call metrics do not add up: ' + $calls.Sites + ' sites, ' + $calls.Checked + ' checked, ' + $calls.NotVerified + ' not verified.')
        $script:stageOk = $false
      } elseif ($null -eq $split) {
        # The split row was missing, and the stage above has already said so. A second
        # complaint about a missing row would be a second verdict on one fact, and the
        # reader would be told about a disagreement that was not measured.
        Write-Output '  (the split row is missing, so the two rows are not compared.)'
      } elseif ($calls.NotVerified -ne $split.NotVerified) {
        Write-Output ('  FAIL: the calls row says ' + $calls.NotVerified + ' not verified and the split row splits ' + $split.NotVerified + '.')
        $script:stageOk = $false
      } elseif ($calls.NotVerified -ne $split.Sum) {
        Write-Output ('  FAIL: the split row adds up to ' + $split.Sum + ' and the calls row says the remainder is ' + $calls.NotVerified + '.')
        $script:stageOk = $false
      }
    }

    # 0618. AND THE SUMMARY's `unchecked=`, which is a DIFFERENT UNIT from the row
    # above: the row counts a call ONCE and the SUMMARY counts a VISIT, and a call in
    # a block's tail position is typed twice. `SKILL.md` uses the difference between
    # them to show that they are two units and not one arithmetic identity -- and the
    # number it quoted (-16) was eight releases old.
    if ("$unc" -ne $SELF_UNCHECKED) {
      Write-Output ('  FAIL: the summary says unchecked=' + $unc + ' and the pin says ' + $SELF_UNCHECKED + '.')
      $script:stageOk = $false
    } else {
      Write-Output ('  the unchecked VISITS: ' + $unc + ' (a different unit from the ' + $calls.NotVerified + ' call sites above)')
    }

    # 0619. THE EMBEDDED SAMPLE SET, measured from the array the demo returns and
    # PINNED. The `.mbt` row of `EXTENSIONS.md`'s evidence table publishes this count
    # beside the project's own test count, and the table was read by NO gate -- so the
    # count is measured here, where this tree's own facts are measured, and
    # `check_readme_links.ps1` derives the document's copy from THIS pin.
    $samplesFile = Join-Path $root 'src\samples\samples.mbt'
    if (-not (Test-Path $samplesFile)) {
      Write-Output '  FAIL: src\samples\samples.mbt is missing, so the embedded sample count cannot be measured.'
      $script:stageOk = $false
    } else {
      $samplesTxt = [System.IO.File]::ReadAllText($samplesFile, [Text.Encoding]::UTF8)
      $samples = Get-EmbeddedSamples $samplesTxt
      if ("$samples" -ne $SELF_SAMPLES) {
        Write-Output ('  FAIL: the embedded sample set holds ' + $samples + ' samples and the pin says ' + $SELF_SAMPLES + '.')
        $script:stageOk = $false
      } else {
        Write-Output ('  the embedded samples: ' + $samples + ' (the CLI demo runs over exactly these)')
      }
    }

    # 0604. THE DECK'S p.57 QUESTION, over this repository's own source. The
    # corpus stage adds the seven corpora to these numbers, so the pin is the
    # EIGHT-TREE pair and this is its own-source half.
    $surf = Get-NativeSurface $text
    if ($null -eq $surf) {
      Write-Output '  FAIL: the scan printed no native-surface metrics line.'
      $script:stageOk = $false
      $script:selfSurface = ''
      $script:selfSurfDeclared = 0
      $script:selfSurfCovered = 0
      $script:selfSurfMissing = 0
    } else {
      $script:selfSurface = $surf.Raw
      $script:selfSurfDeclared = $surf.Declared
      $script:selfSurfCovered = $surf.Covered
      $script:selfSurfMissing = $surf.Missing
      if ($surf.Raw -ne $SELF_SURFACE) {
        Write-Output '  FAIL: the native surface drifted from the pin.'
        Write-Output ('      pinned : ' + $SELF_SURFACE)
        Write-Output ('      actual : ' + $surf.Raw)
        $script:stageOk = $false
      } else {
        Write-Output ('  the native surface matches the pin (' + $surf.Raw + ')')
      }
    }

    # THE OWN-SOURCE NOTICES BY KIND. The README publishes this table, so the
    # table is measured here and PINNED.
    #
    # 0506: THE TABLE IS BUILT FROM BOTH HALVES -- the `NOTICES` table's rows
    # carry the notices that hide nothing, and the rendered notice lines carry
    # the ones that are printed -- so the breakdown is COMPLETE. Before 0506 it
    # was built from the rendered lines alone, and after 0506 the rendered
    # lines alone are only half of the notices: a table built from them would
    # have lost every `test` declaration without saying so.
    $byKind = @{}
    foreach ($r in $tab.Rows) {
      $k = Get-NoticeKind $r.Message
      if ($byKind.ContainsKey($k)) { $byKind[$k] = $byKind[$k] + $r.N } else { $byKind[$k] = $r.N }
    }
    foreach ($m in [regex]::Matches($text, '(?m)^\d+:\d+ - notice: (.+?) \([A-Za-z]+\) \[')) {
      $k = Get-NoticeKind $m.Groups[1].Value
      if ($byKind.ContainsKey($k)) { $byKind[$k] = $byKind[$k] + 1 } else { $byKind[$k] = 1 }
    }
    $kindSum = 0
    foreach ($k in $byKind.Keys) { $kindSum += $byKind[$k] }
    if ($kindSum -ne $sumNotices) {
      Write-Output ('  FAIL: the kinds add up to ' + $kindSum + ', the notices are ' + $sumNotices + '.')
      $script:stageOk = $false
    }
    $order = @($SELF_NOTICES -split '\|' | ForEach-Object { ($_ -split '=')[0] })
    $got = (($order | ForEach-Object { $_ + '=' + [int]$byKind[$_] }) -join '|')
    if ($got -ne $SELF_NOTICES) {
      Write-Output '  FAIL: the own-source notice table drifted from the pin.'
      Write-Output ('      pinned : ' + $SELF_NOTICES)
      Write-Output ('      actual : ' + $got)
      $script:stageOk = $false
    } else {
      Write-Output ('  the notice table matches the pin (' + $order.Count + ' kinds)')
    }
    # A KIND THAT IS NOT IN THE PIN is a new scope limit, and the README's
    # table would be missing a row. A pin that only compares the kinds it
    # knows cannot see that, so the set is compared as well as the counts.
    $extra = @($byKind.Keys | Where-Object { $order -notcontains $_ } | Sort-Object)
    if ($extra.Count -gt 0) {
      Write-Output ('  FAIL: notice kinds that the pin does not name: ' + ($extra -join ', '))
      $script:stageOk = $false
    }
    # THE SPLIT, and it is the analyzer's OWN geometry rather than a
    # shape-of-the-message proxy: the notices that lie inside some function's
    # extent are printed one per line, and the ones that lie outside every
    # function's extent hide nothing and are counted by shape.
    if ("$($script:selfPrinted)" -ne $SELF_PRINTED -or "$($script:selfAggregated)" -ne $SELF_AGGREGATED) {
      Write-Output ('  FAIL: printed ' + $script:selfPrinted + ' / aggregated ' + $script:selfAggregated +
                    ', pinned ' + $SELF_PRINTED + ' / ' + $SELF_AGGREGATED + '.')
      $script:stageOk = $false
    } else {
      Write-Output ('  printed ' + $script:selfPrinted + ', aggregated ' + $script:selfAggregated)
    }
  }
  if (-not $script:lastOk) { $failed += 'self-scan' }
}

# --- 4a  what SSA would COST on this project's own source ----------------------
# THE LECTURE'S CLAIM, MEASURED (p.37): "SSA may introduce too many variables
# and phi-functions", and "May introduce inefficiency problem when translating
# to machine code (due to copy operations)". NEITHER CLAIM CARRIES A NUMBER, and
# the numbers are what turn a claim into a fact.
#
# IT IS A SEPARATE SCAN AND NOT A COLUMN OF THE SELF-SCAN, because the two
# measure different things: the self scan measures the analyzer's FINDINGS, and
# this measures the lecture's SSA over the lecture's 3AC -- two questions about
# the same tree.
if ($failed.Count -eq 0) {
  Stage 'ssa cost (own source)' {
    $text = Scan-Tree $wasm $root '_verify' @('--ssa-cost')
    $line = [regex]::Match($text, '(?m)^SSA-COST\t(.+)$')
    if (-not $line.Success) {
      Write-Output '  FAIL: the scan printed no SSA-COST line.'
      $script:stageOk = $false
    } else {
      $got = ($line.Groups[1].Value -replace "`t", '|')
      if ($got -ne $SSA_COST) {
        Write-Output '  FAIL: the SSA cost drifted from the pin.'
        Write-Output ('      pinned : ' + $SSA_COST)
        Write-Output ('      actual : ' + $got)
        $script:stageOk = $false
      } else {
        Write-Output ('  the SSA cost matches the pin (' + ($got -split '\|').Count + ' numbers)')
      }
    }
    # 0673. THE SECOND LINE, AND THE ARITHMETIC BETWEEN THE TWO. Comparing a
    # pinned table is a check on a copied number; comparing the table's own
    # total to the row's `declined`, and `gap + refuse` to the same total, is a
    # check on the MEASUREMENT -- it fails if the two lines are ever produced by
    # different accumulators, which is the failure a pinned table cannot see.
    $dline = [regex]::Match($text, '(?m)^SSA-DECLINE\t(.+)$')
    if (-not $dline.Success) {
      Write-Output '  FAIL: the scan printed no SSA-DECLINE line.'
      $script:stageOk = $false
    } else {
      $dgot = ($dline.Groups[1].Value -replace "`t", '|')
      if ($dgot -ne $SSA_DECLINE) {
        Write-Output '  FAIL: the SSA reason table drifted from the pin.'
        Write-Output ('      pinned : ' + $SSA_DECLINE)
        Write-Output ('      actual : ' + $dgot)
        $script:stageOk = $false
      } else {
        Write-Output ('  the SSA reason table matches the pin (' + ($dgot -split '\|').Count + ' cells)')
      }
      $dmap = @{}
      foreach ($p in ($dgot -split '\|')) {
        $kv = $p -split '='
        $dmap[$kv[0]] = [int]$kv[1]
      }
      $sum = 0
      foreach ($k in $dmap.Keys) {
        if ($k -ne 'declined' -and $k -ne 'gap' -and $k -ne 'refuse') { $sum += $dmap[$k] }
      }
      $rowDeclined = [int]((($got -split '\|') | Where-Object { $_ -like 'declined=*' }) -replace 'declined=', '')
      if ($sum -ne $dmap['declined']) {
        Write-Output ('  FAIL: the reason cells sum to ' + $sum + ' and the table says ' + $dmap['declined'] + '.')
        $script:stageOk = $false
      }
      if (($dmap['gap'] + $dmap['refuse']) -ne $dmap['declined']) {
        Write-Output '  FAIL: gap + refuse does not equal declined.'
        $script:stageOk = $false
      }
      if ($rowDeclined -ne $dmap['declined']) {
        Write-Output ('  FAIL: SSA-COST says declined=' + $rowDeclined + ' and SSA-DECLINE says ' + $dmap['declined'] + '.')
        $script:stageOk = $false
      }
      if ($script:stageOk) {
        Write-Output ('  the cells sum to declined (' + $sum + '), and gap + refuse does too')
      }
    }
  }
  if (-not $script:lastOk) { $failed += 'ssa-cost' }
}

# --- 4b  the README's own links, anchors, versions and counts ------------------
# The registry SERVES README.md, so a broken link there is a broken link on
# mooncakes.io -- and a README that quotes a count nobody re-measures is the same
# failure mode the per-function census had: a published number that can go
# missing silently. This stage checks the four things that actually rot:
# a relative link to a file that moved, a "#anchor" with no heading behind it,
# a version reference that names something other than the released version, and
# a count that no longer matches what the tools measured.
if ($failed.Count -eq 0) {
  $RL = Join-Path $root '_verify\check_readme_links.ps1'
  if (-not (Test-Path $RL)) {
    Write-Output ''
    Write-Output 'MISSING: _verify\check_readme_links.ps1'
    $failed += 'readme-links'
  } else {
    Stage 'README links, anchors, versions and counts' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $RL 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(BROKEN|FAIL|VERIFY|MISSING)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'readme-links' }
  }
}

# --- 4c  the ROSTER of mutation gates, and the gate that checks it --------------
# The mutation gates are run from a list, and the list was kept BY HAND. A gate
# added to `_verify` but not to that list NEVER RUNS -- it is on disk, it is named
# like a gate, and a release run reports every gate green. A gate that does not
# run is indistinguishable from a gate that passes.
#
# This stage sits BEFORE the mutation gates on purpose: a release run costs about
# half an hour, and it should not spend that on a roster that is already known to
# be wrong. The self-test runs first, because a gate that has never been shown to
# go red is a comment -- it injects ten defects into a COPY of `_verify` in TEMP
# and requires the copy to fail with the right message.
if ($failed.Count -eq 0) {
  $GR = Join-Path $root '_verify\check_gate_roster.ps1'
  if (-not (Test-Path $GR)) {
    Write-Output ''
    Write-Output 'MISSING: _verify\check_gate_roster.ps1'
    $failed += 'gate-roster'
  } else {
    Stage 'gate roster: self-test (every injected defect must be caught)' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $GR -SelfTest 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(CAUGHT|MISSED|SELFTEST)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'gate-roster-selftest' }
  }
  if ($failed.Count -eq 0) {
    Stage 'gate roster: one harness, one list, a count that matches, and every check gate accounted for' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $GR 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(ROSTER|NEVER RUN|NOT ON THE SHARED|MISSING|LISTED BUT|DEAD SWITCH|NO SELF-TEST|FAIL)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'gate-roster' }
  }

  # --- 4c  the shared harness's own self-test ----------------------------------
  #
  # 0506. The harness has a FOURTH verdict now -- INCONCLUSIVE, for a run that
  # produced no summary AND no compiler diagnostic -- and a verdict path that
  # has never been shown to go red is a comment. This stage proves it goes red:
  # it takes a COPY of `_verify` in TEMP, breaks the copy's summary-line regex
  # for the MUTATION runs, and requires the copy's one-mutation gate to come out
  # INCONCLUSIVE, to FAIL, and to exit non-zero.
  #
  # It is here, BEFORE the mutation gates, for the same reason the notice-labels
  # stage is: it mutates a source file (in a copy of the tree, and restores it
  # byte-identically), and a mutation gate that had mutated a source file would
  # be read as part of it.
  if ($failed.Count -eq 0) {
    $HS = Join-Path $root '_verify\mutate_lib_selftest.ps1'
    if (-not (Test-Path -LiteralPath $HS)) {
      Write-Output ''
      Write-Output 'MISSING: _verify\mutate_lib_selftest.ps1'
      $failed += 'harness-selftest'
    } else {
      Stage 'the shared harness: the INCONCLUSIVE verdict, shown to go red' {
        $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $HS 2>&1 | Out-String
        $code = $LASTEXITCODE
        $ErrorActionPreference = $prev
        foreach ($ln in ($o -split "`r?`n")) {
          # 0646. `\.ps1:\d+` keeps the lines that NAME a site, for the reason
          # the exit-code stage's filter carries: a verdict without the site it
          # names is a verdict without a culprit.
          if ($ln -match '(SELFTEST OK|FAIL|INCONCLUSIVE|NO RUN|RETRY|\.ps1:\d+)') { Write-Output ('  ' + $ln.Trim()) }
        }
        if ($code -ne 0) { $script:stageOk = $false }
      }
      if (-not $script:lastOk) { $failed += 'harness-selftest' }
      # 0607. THIS STAGE MUTATES THE REAL TREE ON PURPOSE. `_verify/mutate_lib_selftest.ps1`
      # writes a demonstration gate whose `File` is `src\parser\parser.mbt` and whose
      # `-Root` is the REAL repository root, and its own assertion is that the
      # demonstration EXITS NON-ZERO -- which is what a restore that throws ALSO
      # does. So the throw is invisible to it. The tree check is here.
      #
      # 0608. AND THE CHECK MUST NOT BE ABLE TO PASS BY NOT READING. The
      # assertion below fails the run when the tree could not be read at all.
      Assert-SourceTreeRestored 'the harness self-test'
      if (-not $script:treeRestoredOk) {
        $failed += 'harness-selftest-restore'
        if ($script:treeRestoredDetail -ne '') { Write-Output ('  CULPRIT: ' + $script:treeRestoredDetail) }
      }
      $stageName = 'the shared harness: the INCONCLUSIVE verdict, shown to go red'
      $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
      if ($seen -ne 1) {
        Write-Output ''
        Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
        $failed += 'harness-selftest'
      }
    }
  }
}

# --- 4d  the proof contracts in src/core must be HONEST -------------------------
# `moon prove src/core` is a command the README documents, and it had been
# failing since 2026-10-09 with two false `#proof_pure` annotations -- one of
# them enough to stop the whole file from proving -- and nothing noticed,
# because the release gate never ran it. This stage runs it and fails on the
# false-annotation class (error 4207).
#
# It does NOT fail on the toolchain's missing prelude theories. MEASURED
# 0615: the symbol why3 reports FIRST is `array`, not `map` -- `src/core`
# carries `IfaceSig`, whose fields are `Array[Int32]`, and it is declared
# before `IfaceSymTab`, whose fields are `Map[String, Bool]`; why3 stops at
# the first symbol it cannot resolve, so the map was never reached. The
# generated file does not load, the 19 lemmas are NOT being discharged, and
# that is reported, not hidden -- see the script, which now names the symbols
# the toolchain reports TODAY instead of the one it reported before.
#
# AND THE GATE NOW HAS A LIVE SELF-TEST. It declared `param([switch]$SelfTest)`
# and never mentioned `$SelfTest` again: a switch that selected nothing, in
# the one gate whose whole subject is a red that had never been shown. The
# stage below copies the tree into TEMP, injects a false `#proof_pure` in
# front of a function whose body allocates, and requires the prover to report
# 4207 on the copy -- while the unmodified copy has to report none.
if ($failed.Count -eq 0) {
  $PC = Join-Path $root '_verify\check_prove_contracts.ps1'
  if (-not (Test-Path $PC)) {
    Write-Output ''
    Write-Output 'MISSING: _verify\check_prove_contracts.ps1'
    $failed += 'prove-contracts'
  } else {
    Stage 'proof contracts: no false #proof_pure' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $PC 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(4207|contracts:|PROVE CONTRACTS|KNOWN|lemma count|prelude does not define)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'prove-contracts' }
  }
  if ($failed.Count -eq 0) {
    Stage 'proof contracts, shown to go red (its own self-test)' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $PC -SelfTest 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(CONTROL|FAULT|SELFTEST)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'prove-contracts-selftest' }
  }
}

# --- 4d2  THE PROOF LANE'S STORY, AND THE PROVER THAT CHECKS IT ----------------
# 0627. THE CAUSE THE REPOSITORY PUBLISHED FOR THE PROOF FAILURE WAS REFUTED,
# AND IT WAS IN FOUR PLACES AT ONCE -- BOTH READMEs, THE WORKSPACE SKILL, AND
# THE HEADER OF THE GATE THAT MEASURED THE FAILURE.
#
# They said: the toolchain's proof prelude has no `Map` theory, so the
# generated Why3 file cannot be loaded, and the fix is to move `IfaceSymTab`
# out of the proof subject -- a public-API change, and therefore a version-line
# decision rather than a patch.
#
# MEASURED, on the toolchain of 2026-11-20 (core 0.10.21+06da1ed44):
#
#   - `moon prove src/core` fails with `unbound type symbol 'array'` -- not
#     'map'; the README named the SECOND error in the queue;
#   - the failure needs no `.why3.conf`, so the proof lane is measurable
#     OFFLINE, in CI, without the local why3 shim (which is gitignored and
#     never ships);
#   - `why3` reports the same error on the generated file, so it is a Why3
#     typing error and not a `moon` artifact;
#   - the file DECLARES both types itself (`type array 'a1` at line 136,
#     `type map 'a1  'a2` at line 138) and USES them earlier (lines 20 and
#     27), so the cause is the ORDER: Why3 requires a type to be declared
#     before it is used;
#   - hoisting only the `array` declaration moves the error to 'map' at line
#     28, and hoisting both makes `why3` load the file, generate 21 VCs and
#     exit 0 -- of which cvc5 answers `unsat` for 20.
#
# => The cause was the order, not the prelude, and this package's source is not
# what blocks the proof: nobody has to break the public API of `src/core` to
# find that out. The stage below runs the prover, derives the cause from the
# generated file, and holds the four documents to what it reports today.
if ($failed.Count -eq 0) {
  $PVS = Join-Path $root '_verify\check_prove_status.ps1'
  if (-not (Test-Path $PVS)) {
    Write-Output ''
    Write-Output 'MISSING: _verify\check_prove_status.ps1'
    $failed += 'prove-status'
  } else {
    Stage 'the proof status: the documents must say what the prover says' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $PVS 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(FAIL|PROVE STATUS|prover exits|used before it is declared)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'prove-status' }
  }
  if ($failed.Count -eq 0) {
    Stage 'the proof status, shown to go red (its own self-test)' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $PVS -SelfTest 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(CONTROL|FAULT|SELFTEST|the defect)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'prove-status-selftest' }
  }
}

# --- 4d3  THE GOAL'S OWN CHECKLIST, AND THE RULE LIST IT COMPILES ---------------
# 0628. THE OBJECTIVE IS WRITTEN DOWN IN ONE SENTENCE -- "compile the LOOP, and
# complete every task in `_verify/QA_TODO.md`" -- and it is a CLAIM about two
# documents: the task list and the rule list. Until now NOTHING held either of
# them. Every other number in this repository is pinned in this file and checked
# by a gate; the objective's own completion state was a checkbox in a markdown
# file, and a checkbox is a comment.
#
# MEASURED 2026-11-20: the checklist carries THIRTEEN tasks and every one is
# ticked -- and TWO of them named a place the evidence had MOVED FROM. T1 named
# `src/sa/profile.mbt:224` for `parse_nosec`, which is line 285 today (0613
# added 84 lines to that file); T2 named `src/sa/sa_0507_test.mbt` for the rows
# that pin the two rules, and those rows live in `src/sa/sa_0613_test.mbt`.
#
# => BOTH POINTERS RESOLVE -- the file is there -- so every "does this path
# ship?" check was green on them. A pointer that resolves is not a pointer that
# resolves to the RIGHT thing, and that is the class the two defects were made
# of. The checklist itself is corrected IN PLACE, with the increment that moved
# each line.
#
# The stage below asks five things, each of which can be wrong: the tasks are
# unique and all ticked; every task rides an increment this history actually
# holds; every path a "Done when" names resolves AND the line it pins is inside
# that file; the numbers the plan file quotes equal the tree they measure; and
# the LOOP's rule list is contiguous with a COUNT equal to the
# pin -- the count, because a DELETED rule leaves a shorter run that is still
# perfectly contiguous.
if ($failed.Count -eq 0) {
  $GCL = Join-Path $root '_verify\check_goal_checklist.ps1'
  if (-not (Test-Path $GCL)) {
    Write-Output ''
    Write-Output 'MISSING: _verify\check_goal_checklist.ps1'
    $failed += 'goal-checklist'
  } else {
    Stage 'the goal checklist: the tasks are ticked and the rules are numbered' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $GCL 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(FAIL|CHECKLIST|the tasks:|the LOOP''s rules|the plan file quotes)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'goal-checklist' }
  }
  if ($failed.Count -eq 0) {
    Stage 'the goal checklist, shown to go red (its own self-test)' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $GCL -SelfTest 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(CONTROL|SELFTEST|the defect|FAIL)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'goal-checklist-selftest' }
  }
}

# --- 4d4  THE URLS THE DOCUMENTS NAME, AND WHETHER THEY ANSWER ------------------
# 0629. A DOCUMENT IN THIS REPOSITORY NAMED A URL THAT DOES NOT EXIST, and
# nothing noticed, because a URL in prose is a COMMENT until somebody follows
# it. The file was the workspace skill
# `.dsh/skills/moonbit-static-analysis/SKILL.md`, at the line that tells the
# reader how to check the registry manifest before choosing a version number.
# It named the `api-new` family:
#
#     https://mooncakes.io/api-new/v0/manifest/riantr/moonbit_static_analysis
#
# MEASURED 2026-11-20, with GET: that URL answers 404, and the live one --
# `https://mooncakes.io/api/v0/manifest/riantr/moonbit_static_analysis` --
# answers 200 and carries exactly what the sentence around it promises (the
# latest version plus the full version list, 68 versions when it was measured).
# So the PROSE WAS RIGHT AND THE URL WAS WRONG.
#
# AND THE SECOND CLAIM IN THAT SENTENCE WAS WRONG TOO: it said "a version-specific
# URL 404s", and MEASURED, `.../0.5.0` answers 200, and so does `.../9.9.9` --
# with the LATEST manifest, not the one the path names. The version segment is
# IGNORED, so a reader who typed a version into the path has proved nothing.
#
# The stage below PROBES the URLs the current documents name and holds them to
# what they answer. It is the first gate in this repository that touches the
# network, and that is deliberate: the CI runner PUBLISHES to mooncakes.io, so
# it can reach it -- and a URL that could not be checked is not a URL that is
# fine.
if ($failed.Count -eq 0) {
  $CRU = Join-Path $root '_verify\check_registry_urls.ps1'
  if (-not (Test-Path $CRU)) {
    Write-Output ''
    Write-Output 'MISSING: _verify\check_registry_urls.ps1'
    $failed += 'registry-urls'
  } else {
    Stage 'the registry URLs: the documents must point at URLs that answer' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $CRU 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(FAIL|URLS OK|answered 200|a shape, not a URL|quoted, not pointed at)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'registry-urls' }
  }
  if ($failed.Count -eq 0) {
    Stage 'the registry URLs, shown to go red (its own self-test)' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $CRU -SelfTest 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(CONTROL|SELFTEST|the defect|FAIL:|OK:|MISSED)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'registry-urls-selftest' }
  }
}

# --- 4d2 THE NEWEST CORE: THE TREE HAS TO HAVE BEEN RE-GATED AGAINST IT -------
#
# WHY THIS STAGE EXISTS. 0631. The CI workflows install the toolchain with
#
#     curl -fsSL https://cli.moonbitlang.com/install/unix.sh | bash
#
# with NO version, so the runner gets `latest` -- and the installer resolves the
# core SEPARATELY, as `cores/core-$version.tar.gz`, which with version=latest
# is the NEWEST core. So the runner's core moves on its own, and the tree that
# cuts the release is not the tree the runner builds.
#
# MEASURED 2026-11-20: on the tree as it stood, the newest core (0.10.22) made
# `moon check --deny-warn` -- the FIRST thing CI runs -- fail with
# `unused_package`. The release would have shipped a tree that does not build.
#
# SO A RELEASE IS GATED ON THE CORE. This stage asks the registry which core is
# the newest and holds it to the one the tree was re-gated on, which is the
# `$CORE_REGATED` pin. When the registry publishes a newer core, this stage goes
# RED and says what to do: run `_verify\regate_newest_toolchain.ps1`, fix what
# it finds, and move the pin with the fix.
#
# THE PIN IS A HASH, COMPARED AS A HASH. The registry publishes the core as
# `0.1.<date>+<hash>` and the core's own `moon.mod` says `0.10.<n>+<hash>`:
# the two strings differ and the hash is what they share. So the HASH is the
# join key, and both strings are printed.
#
# AND A CORE THAT CANNOT BE CHECKED IS A CORE WITH NOTHING WRONG: an
# unanswered registry is a FAILURE here, with its own message.
if ($failed.Count -eq 0) {
  Stage 'the newest core: the tree must have been re-gated against the one the registry publishes' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $ver = ''
    $why = ''
    try {
      $wc = New-Object System.Net.WebClient
      $wc.Headers.Add('User-Agent', 'moonbit_static_analysis release gate')
      $body = $wc.DownloadString('https://mooncakes.io/api/v0/modules/moonbitlang/core')
      if ($body -match '"latest_version"\s*:\s*"([^"]+)"') { $ver = $Matches[1] }
      else { $why = 'the registry answered, but not with a core version' }
    } catch { $why = 'the registry did not answer' }
    $ErrorActionPreference = $prev
    $regHash = ''
    if ($ver -match '\+([0-9a-fA-F]+)$') { $regHash = $Matches[1] }
    $pinHash = ''
    if ($CORE_REGATED -match '\+([0-9a-fA-F]+)$') { $pinHash = $Matches[1] }
    Write-Output ('  the registry publishes: ' + $(if ($ver -eq '') { '(nothing)' } else { $ver }))
    Write-Output ('  the tree was re-gated on: ' + $CORE_REGATED)
    if ($regHash -eq '') {
      Write-Output ('  FAIL: ' + $why + ', so the newest core is unknown. A core that cannot be checked is not a core with nothing wrong.')
      $script:stageOk = $false
    } elseif ($regHash -ne $pinHash) {
      Write-Output ('  FAIL: the registry publishes a newer core (' + $regHash + '), and this tree was re-gated on ' + $pinHash + '.')
      Write-Output '        Run _verify\regate_newest_toolchain.ps1, fix what it finds, and move the pin with the fix.'
      $script:stageOk = $false
    } else {
      Write-Output ('  ok: the newest core is the one this tree was re-gated on (' + $regHash + ').')
    }
  }
  if (-not $script:lastOk) { $failed += 'newest-core' }
}

# --- 4e  WHAT THE REGISTRY WILL RECEIVE ---------------------------------------
# `.moonignore` decides what gets packaged. A rule that is never exercised is a
# comment, and an ignore file whose rules silently stop matching is a package
# that silently grows.
#
# MEASURED 2026-10-23: four scratch `COMMIT_*.md` files were TRACKED, and a
# tracked file is in the checkout CI publishes from -- so they reached the
# registry in every published version up to and including 0.4.33. The rules
# that exclude them are now in `.moonignore` and in `.gitignore`, and the
# thirteen files that were tracked and should not have been were removed from
# the index.
#
# This stage runs `moon package --list` -- the same command `moon publish`
# packages from -- and asserts BOTH directions: the junk is out, and the
# evidence is in. It is a LOCAL check of what would be published; stage 5b
# below then scans what WAS published.
if ($failed.Count -eq 0) {
  $PK = Join-Path $root '_verify\check_package_contents.ps1'
  if (-not (Test-Path $PK)) {
    Write-Output ''
    Write-Output 'MISSING: _verify\check_package_contents.ps1'
    $failed += 'package-contents'
  } else {
    Stage 'package contents: the junk stays out, the evidence stays in' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $PK 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(PACKAGE OK|PACKAGE FAILED|\sFAIL)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'package-contents' }
  }
}

# --- 4e2  THE PUBLISHED SCAN RECORD, AND THE PIN THAT HOLDS IT --------------------
# THE ONE MEASUREMENT IN THIS REPOSITORY THAT IS TAKEN ON SOMEBODY ELSE'S CODE.
#
# MEASURED 0650, and this stage exists because the READMEs published a row that
# NOTHING could check. `check_readme_links.ps1` derives the corpus numbers from
# the pin table -- and the row about `riantr/LunaFlow` was NOT in the pin table,
# so it was not derived, so it was not checked. A published number that is not
# pinned is a number that rots silently, and the row it replaced had been true
# for a release and a half.
#
# THE THREE THINGS HAVE TO AGREE: the EVIDENCE (the captured output of the
# scan, committed under `_verify\fixtures\`), the PIN (`$LUNAFLOW_SCAN` and
# `$LUNAFLOW_MOONCHECK` above), and the two DOCUMENTS. This stage asks the
# offline question -- does the committed evidence still say what the pin says,
# and do both READMEs still quote it? -- and the stage after 5b asks the live
# one.
#
# THE GATE'S OWN SELF-TEST IS RUN HERE, because a proof that is never run is a
# comment: it copies the pin, the capture and the two READMEs into TEMP and
# requires the copy to go RED twice, once with a changed capture and once with
# a changed document.
$LFS = Join-Path $root '_verify\check_lunaflow_scan.ps1'
if ($failed.Count -eq 0) {
  if (-not (Test-Path $LFS)) {
    Write-Output ''
    Write-Output 'MISSING: _verify\check_lunaflow_scan.ps1'
    $failed += 'lunaflow-scan'
  } else {
    Stage 'the scan record: the evidence, the pin and the two READMEs agree' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $LFS 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(LUNAFLOW SCAN|\sFAIL|UNKNOWN)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'lunaflow-scan' }
  }
  if ($failed.Count -eq 0) {
    Stage 'the scan-record gate, shown to go red (its own self-test)' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $LFS -SelfTest 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(SELFTEST|OK:|FAIL:|MISSED)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'lunaflow-scan-selftest' }
  }
}

# --- 4f  A DECLARED SCOPE LIMIT IS NOT AN ERROR -------------------------------
# Every ParseError the tool rendered carried the label `error:`, including the
# ones that are not errors at all: "match expression is outside the analyzed
# subset; it was read but not analysed" is a DECLARED SCOPE LIMIT of this
# analyzer, and a reader who sees `error:` on it has been told their code is
# wrong when the analyzer is the one that did not read it.
#
# MEASURED 2026-11-01, AND RE-MEASURED ON EVERY RELEASE BY THE STAGE BELOW. It
# scans the seven pinned corpora and this repository's own source, and on every
# tree it counts the `ParseError`-family findings that render as anything other
# than a notice -- a genuine defect of that family renders `error:` -- and the
# count must be ZERO. It is zero on all eight trees: every `ParseError` finding
# there is a deliberate exclusion. So the fix moves no count -- and the corpus
# pins below are unchanged by it, which is the point: a LABEL fix that moved
# the numbers would be a behaviour change wearing a rendering change's clothes.
#
# The gate checks three things: the rendered output's contract, the four
# producer paths against the tool's OWN messages, and the source convention
# that keeps a new exclusion message from silently going back to being an
# `error:`. It is placed BEFORE the mutation gates on purpose -- it reads the
# tree, and a mutation gate that has mutated a source file would be read as
# part of it.
if ($failed.Count -eq 0) {
  $NL = Join-Path $root '_verify\check_notice_labels.ps1'
  if (-not (Test-Path $NL)) {
    Write-Output ''
    Write-Output 'MISSING: _verify\check_notice_labels.ps1'
    $failed += 'notice-labels'
  } else {
    Stage 'notice labels: a scope limit is a notice, a defect is an error' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $NL 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(OK$|FAIL|NOTICE LABELS|FParse construction sites|note_skip call sites|deliberate producers|genuine producers|err\(\) call sites|err\(\) messages|a dynamic message)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'notice-labels' }
  }
}

# --- 4f2  THE FAMILY ROSTER -----------------------------------------------------
# 0507 added the STABLE FAMILY IDS, and the id table is HAND-ALLOCATED on
# purpose: deriving it from the enum's position would renumber every family
# after an insertion, which is the one thing an id must never do.
#
# Two tables are written out by hand -- `Family::id` and `family_by_id` -- and
# the compiler enforces the FIRST one (a new family breaks the build there)
# and NOTHING about the second (a missing arm in a string match simply never
# matches). A family whose id could not be selected in a profile and could not
# be named in a `nosec`, with nothing saying so, is exactly the kind of defect
# a reader cannot see.
#
# So the gate compares the two tables, and the enum, and it checks that the
# ids are CONTIGUOUS from MSA-001: a gap means a number was allocated and never
# used, and a family given a number in the middle of the run means every
# suppression written against that number now names a different family.
#
# It is placed here, before the mutation gates, for the same reason as the
# notice-labels stage: it reads the tree, and a mutation gate that has mutated
# a source file would be read as part of it.
if ($failed.Count -eq 0) {
  $FR = Join-Path $root '_verify\check_family_roster.ps1'
  if (-not (Test-Path $FR)) {
    Write-Output ''
    Write-Output 'MISSING: _verify\check_family_roster.ps1'
    $failed += 'family-roster'
  } else {
    Stage 'the family roster: one id each, contiguous, and reversible' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $FR 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(FAIL|ROSTER OK|ROSTER FAILED|MISSING|ids:|members:|values:|names:)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'family-roster' }
    Stage 'the family roster, shown to go red (its own self-test)' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $FR -SelfTest 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(SELFTEST|CONTROL|FAIL|the defect|CAUGHT|MISSED|did not apply|did NOT catch)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'family-roster-selftest' }
  }
}

# --- 4g  the frame audit, per binding -----------------------------------------
# The gate checks that the frame audit judges each BINDING against the regions
# that can reach it: a binding declared after a region is judged, a binding
# declared before one is not, and a binding read ONLY inside a region is not
# judged at all. It is placed here, before the mutation gates, for the same
# reason as the notice-labels stage: it reads the tree, and a mutation gate
# that has mutated a source file would be read as part of it.
if ($failed.Count -eq 0) {
  $FA = Join-Path $root '_verify\check_frame_audit.ps1'
  if (-not (Test-Path $FA)) {
    Write-Output ''
    Write-Output 'MISSING: _verify\check_frame_audit.ps1'
    $failed += 'frame-audit'
  } else {
    Stage 'frame audit: a region silences the bindings it could have read, and no others' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $FA 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(ok |FAIL|GATE OK|GATE FAILED)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'frame-audit' }
  }
}

# --- 4h  the match's ARMS, read end to end ------------------------------------
# 0502. A `match`'s arms used to be consumed whole by `skip_braces` -- a region
# the frontend deliberately did not analyse -- and a region put a HOLE in the
# frame of the enclosing function, which silenced the unused-local and
# unused-parameter checks for that WHOLE function.
#
# The gate checks that the arms ARE read, that the findings which come back are
# TRUE ones (a binding read only inside an arm body is not dead, and a `with`
# constraint READS its right-hand side), and that a match whose arms the subset
# cannot read falls back to the OLD behaviour EXACTLY -- the notice comes back
# and the frame is NOT judged, rather than half-read.
#
# It is placed here, before the mutation gates, for the same reason as the
# frame-audit stage above: it READS THE TREE, and a mutation gate that has
# mutated a source file would be read as part of it.
#
# IT IS NOT VACUOUS. The gate was shown to go red twice by injecting a defect
# into the analyzer's own source, rebuilding, and running it:
#
#   - the arm body is not walked        -> 12 checks fail, the negative
#     direction included (`live_local`, `live_param`);
#   - the `with` constraint is not recognised -> 2 checks fail, naming
#     `m6_with_constraint`.
#
# Both trees were restored byte-identically (SHA256 checked).
if ($failed.Count -eq 0) {
  $MA = Join-Path $root '_verify\check_match_arms.ps1'
  if (-not (Test-Path $MA)) {
    Write-Output ''
    Write-Output 'MISSING: _verify\check_match_arms.ps1'
    $failed += 'match-arms'
  } else {
    Stage 'match arms: the arms are read, the findings are true ones, and the fallback is exact' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $MA 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '(ok |FAIL|GATE OK|GATE FAILED)') { Write-Output ('  ' + $ln.Trim()) }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'match-arms' }
  }
}

# --- 4i  the family sweep, and the false-positive pin -------------------------
# 0615. TWO NEW GATES, and their own self-tests, because a gate that has never
# been shown to go red is a comment.
#
# `check_family_fires.ps1` asserts that every family in the SOURCE has a
# fixture and that EACH FIXTURE FIRES ITS OWN FAMILY. The census is the
# `METRICS family` TABLE, and the per-file check is what makes the table worth
# having: MEASURED, a copy of the fixture set with two files' shapes SWAPPED
# still holds all eighteen rows -- MSA-007 is in the table because the file
# named MSA-009 now fires it -- and only the per-file check sees it.
#
# `check_own_tree_clean.ps1` holds the false-positive pin: this tree has no
# actionable finding, even with every suppression honoured. Its self-test
# copies the tree, plants a stale suppression in the copy, and requires the
# count to MOVE -- so the pin is shown to be capable of going red.
#
# All four stages are placed here, before the mutation gates, for the same
# reason as the notice-labels stage: they read the tree, and a mutation gate
# that has mutated a source file would be read as part of it.
$FF = Join-Path $root '_verify\check_family_fires.ps1'
if (-not (Test-Path $FF)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\check_family_fires.ps1'
  $failed += 'family-fires'
} else {
  Stage 'the family sweep: every family fires, from its own fixture' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $FF 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|FIRES OK|FIRES FAILED|ABORT)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'family-fires' }
  $stageName = 'the family sweep: every family fires, from its own fixture'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'family-fires'
  }
}
if ($failed.Count -eq 0) {
  Stage 'the family sweep, shown to go red (its own self-test)' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $FF -SelfTest 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|OK:|SELFTEST|ABORT)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'family-fires-selftest' }
  $stageName = 'the family sweep, shown to go red (its own self-test)'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'family-fires-selftest'
  }
}
$OT = Join-Path $root '_verify\check_own_tree_clean.ps1'
if (-not (Test-Path $OT)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\check_own_tree_clean.ps1'
  $failed += 'own-tree-clean'
} else {
  Stage 'the false-positive pin: this tree has no actionable finding' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $OT 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|TREE CLEAN OK|SUMMARY|ABORT)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'own-tree-clean' }
  $stageName = 'the false-positive pin: this tree has no actionable finding'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'own-tree-clean'
  }
}
if ($failed.Count -eq 0) {
  Stage 'the false-positive pin, shown to go red (its own self-test)' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $OT -SelfTest 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|OK:|SELFTEST|ABORT)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'own-tree-clean-selftest' }
  $stageName = 'the false-positive pin, shown to go red (its own self-test)'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'own-tree-clean-selftest'
  }
}

# --- 4b  the blind-spot rate ---------------------------------------------------
# `check_blindspot_rate.ps1` pins the RATE at which a planted defect is
# invisible: the defect sits inside a `test` body, and a `test` body is outside
# the analyzed subset. MEASURED 0616: 0 of 6 -- while the same six defects in a
# `fn` body are 6 of 6.
#
# AND THE PIN IS NOT VACUOUS. Its self-test takes a COPY of the fixture set,
# takes the `test` wrapper OFF the copy, and requires the very same defects to
# be DETECTED -- each of them as its own family. A count of zero can mean "the
# defects are invisible" or "the analyzer is blind", and the self-test is what
# tells the two apart.
#
# It is placed here, with the other tree-reading gates and BEFORE the mutation
# gates, for the same reason as the family sweep: a gate that reads the tree
# must not read a mutated one.
$BR = Join-Path $root '_verify\check_blindspot_rate.ps1'
if (-not (Test-Path $BR)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\check_blindspot_rate.ps1'
  $failed += 'blindspot-rate'
} else {
  Stage 'the blind-spot rate: the defects inside a `test` body' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $BR 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|RATE|OK:|ABORT)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'blindspot-rate' }
  $stageName = 'the blind-spot rate: the defects inside a `test` body'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'blindspot-rate'
  }
}
if ($failed.Count -eq 0) {
  Stage 'the blind-spot rate, shown to go red (its own self-test)' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $BR -SelfTest 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|OK:|SELFTEST|ABORT)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'blindspot-rate-selftest' }
  $stageName = 'the blind-spot rate, shown to go red (its own self-test)'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'blindspot-rate-selftest'
  }
}

# --- 4c  the published pointers -----------------------------------------------
# `check_published_pointers.ps1` holds ONE invariant: a document that SHIPS must not
# point at a file that does not ship. MEASURED 0617: `_verify/QA_TODO.md` was cited by
# three SHIPPED documents -- `LOOP.md`, `_verify/check_family_fires.ps1` and
# `_verify/check_own_tree_clean.ps1` -- and it was never COMMITTED, so the pointer
# resolved on the maintainer's machine and in NO published copy: CI checks out clean.
#
# The gate is scoped NARROWLY on purpose. The wider rule -- "every path a shipped
# document names must be in the published package" -- reports HUNDREDS of hits, and they
# are cross-project references (`SKILL.md` names `riantr/pyroduct`'s `src/paths.mbt`)
# and historical references to files that are SUPPOSED to be gone. The scoped rule -- the
# file is in the package ON THIS MACHINE and is not tracked -- has exactly one hit on this
# tree, and that hit was a defect.
#
# AND THE PIN IS NOT VACUOUS. Its self-test builds a FIXTURE in %TEMP% -- a minimal moon
# module whose document names a file, and a git index that tracks everything EXCEPT that
# file -- and requires the fixture to go RED with the right message, while an unmutated
# control stays GREEN.
#
# It is placed here, with the other tree-reading gates and BEFORE the mutation gates, for
# the same reason as the blind-spot rate: a gate that reads the tree must not read a
# mutated one.
$PP = Join-Path $root '_verify\check_published_pointers.ps1'
if (-not (Test-Path $PP)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\check_published_pointers.ps1'
  $failed += 'published-pointers'
} else {
  Stage 'the published pointers: every pointer in a shipped document resolves' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $PP 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|DEAD POINTER|POINTERS|dead pointers|ABORT)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'published-pointers' }
  $stageName = 'the published pointers: every pointer in a shipped document resolves'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'published-pointers'
  }
}
if ($failed.Count -eq 0) {
  Stage 'the published pointers, shown to go red (its own self-test)' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $PP -SelfTest 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|OK:|SELFTEST|ABORT)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'published-pointers-selftest' }
  $stageName = 'the published pointers, shown to go red (its own self-test)'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'published-pointers-selftest'
  }
}

# --- 4d  the shipped CLI example, against the tool ----------------------------
#
# 0620. `src/cli/SKILL.md` SHIPS -- it lives inside `src/`, so it is in the
# published package -- and the README sends a reader to it. It shows what the CLI
# PRINTS, and MEASURED at 0620, two of the six lines it shows as output were not
# lines the CLI prints: the severity was `error` where the tool says `notice`
# (a LOW-confidence finding is DEMOTED to `notice` rather than hidden), and the
# tag was `[structural+type+behavior]` where the tool says
# `[structural+type+behavior, MSA-002, low]`.
#
# NOTHING READ IT. 0618 fixed the ROOT `SKILL.md`, which is a DIFFERENT file, and
# the gate that derives the published numbers reads `README.md`, `README.zh.md`,
# `SKILL.md`, `CHANGELOG.md` and `CHANGELOG.zh.md` -- never this one. A shipped
# document that shows the tool's output is a SECOND IMPLEMENTATION of what the
# tool prints, and a second implementation is a second thing that can disagree.
#
# THE GATE RUNS THE TOOL and compares the document against the tool's OWN output:
# the demo CLI, from the wasm the release gate already built. It is placed HERE,
# before the mutation gates, because the mutation gates MUTATE `src/` and a stage
# that reads `src/` must not run while a mutation is in flight.
$CO = Join-Path $root '_verify\check_cli_output.ps1'
if (-not (Test-Path $CO)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\check_cli_output.ps1'
  $failed += 'cli-output'
} else {
  Stage 'the shipped CLI example: every line of it is a line the CLI prints' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $CO 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|OK:|ABORT|CLI printed|not what the CLI prints)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'cli-output' }
  $stageName = 'the shipped CLI example: every line of it is a line the CLI prints'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'cli-output'
  }
}
if ($failed.Count -eq 0) {
  Stage 'the shipped CLI example, shown to go red (its own self-test)' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $CO -SelfTest 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|OK:|SELFTEST|ABORT)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'cli-output-selftest' }
  $stageName = 'the shipped CLI example, shown to go red (its own self-test)'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'cli-output-selftest'
  }
}

# --- 4e  the shipped documents' scanner output, against the TOOL -----------------
#
# 0663. TWO of the documents this repository ships show the SCANNER'S OWN OUTPUT
# -- `README.md`, `README.zh.md` and the root `SKILL.md` each carry a block of
# lines the scanner prints -- and NOTHING was reading those blocks. The CLI gate
# above reads the DEMO output; the links gate reads the NUMBERS; and neither
# asked whether the lines around the numbers were lines the tool prints.
#
# MEASURED 2026-12-03, and all three blocks had drifted, in three ways: the
# SHAPE had moved (no `unchecked=` field; a SUMMARY missing its third clause),
# the SEVERITY had moved (`error:` where the tool says `notice:`), and the two
# READMEs showed a scanner block and a `NOTICES` table from TWO DIFFERENT
# SCANS while the prose between them said they were one.
#
# So the three blocks are now ONE scan of the PINNED corpus, with a
# repository-relative path so the lines are portable AND checkable, and this
# gate re-scans that corpus and holds every one of those lines to the scanner's
# own output. It reads the corpus and the pin out of THIS file, so it cannot
# drift away from the corpus stage's own pin.
#
# It is placed HERE, for the same reason the CLI gate is: it reads the shipped
# documents, and a stage that reads the tree must not run while a mutation is
# in flight.
$OE = Join-Path $root '_verify\check_output_examples.ps1'
if (-not (Test-Path $OE)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\check_output_examples.ps1'
  $failed += 'output-examples'
} else {
  Stage 'the shipped scanner output: every line of it is a line the tool prints' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $OE 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|OK:|ABORT|scanner output|scanner prints)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'output-examples' }
  $stageName = 'the shipped scanner output: every line of it is a line the tool prints'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'output-examples'
  }
}
if ($failed.Count -eq 0) {
  Stage 'the shipped scanner output, shown to go red (its own self-test)' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $OE -SelfTest 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|OK:|SELFTEST|ABORT)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'output-examples-selftest' }
  $stageName = 'the shipped scanner output, shown to go red (its own self-test)'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'output-examples-selftest'
  }
}

# --- 4b  the shipped documents against the TOOLCHAIN --------------------------
#
# 0624. Two shipped documents told the reader that `moon runwasm` "still
# works", and MEASURED on `moon 0.1.20261117` the subcommand is GONE ("no such
# subcommand"). The claim carried its own expiry date -- the toolchain said
# "removal after 2026-09-14" -- and it was written on 2026-10-06, when it was
# still true. A present-tense claim about a MOVING thing has to be re-measured,
# so the gate asks the toolchain itself.
#
# It is placed HERE, before the mutation gates, because it reads the shipped
# DOCUMENTS and not `src/`, and the mutation gates MUTATE `src/`.
$TC = Join-Path $root '_verify\check_toolchain_claims.ps1'
if (-not (Test-Path $TC)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\check_toolchain_claims.ps1'
  $failed += 'toolchain-claims'
} else {
  Stage 'the toolchain claims: the shipped documents must agree with the toolchain itself' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $TC 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|OK:|ABORT|toolchain|runwasm)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'toolchain-claims' }
  $stageName = 'the toolchain claims: the shipped documents must agree with the toolchain itself'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'toolchain-claims'
  }
}
if ($failed.Count -eq 0) {
  Stage 'the toolchain claims, shown to go red (its own self-test)' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $TC -SelfTest 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|OK:|SELFTEST|ABORT)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'toolchain-claims-selftest' }
  $stageName = 'the toolchain claims, shown to go red (its own self-test)'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'toolchain-claims-selftest'
  }
}

# --- 5  every mutation gate --------------------------------------------------
$gates = @('0412','0413','0418','0419','0420','0421','0422','0423','0424','0425','0426','0427','0428','0429','0430','0431','0432','0433','0434','0435','0436','0437','0438','0439','0440','0441','0442','0443','0444','0445','0446','0447','0449','0450','0452','0453','0454','0455','0456','0457','0458','0459','0460','0461','0462','0463','0464','0465','0466','0467','0468','0469','0470','0471','0472','0473','0474','0475','0476','0477','0478','0479','0480','0481','0482','0483','0484','0485','0486','0487','0488','0489','0490','0491','0492','0493','0494','0495','0496','0500','0501','0502','0503','0504','0506','0507','0508','0615','0616')
if ($SkipMutations) {
  Write-Output ''
  Write-Output ('=== ' + $gates.Count + ' mutation gates SKIPPED (-SkipMutations) ===')
  $script:results += [pscustomobject]@{ Stage = 'mutation gates'; Ok = $true; Seconds = 0 }
} elseif ($failed.Count -gt 0) {
  Write-Output ''
  Write-Output '=== mutation gates SKIPPED (an earlier stage failed) ==='
  $script:results += [pscustomobject]@{ Stage = 'mutation gates'; Ok = $false; Seconds = 0 }
  $failed += 'mutation-gates'
} else {
  foreach ($g in $gates) {
    $p = Join-Path $root ("_verify\mutate_" + $g + ".ps1")
    if (-not (Test-Path $p)) { Write-Output ("MISSING GATE: " + $p); $failed += ('missing-gate:' + $g); continue }
    Stage ("mutation gate " + $g) { Run-Gate $p }
    if (-not $script:lastOk) {
      # 0609. A GATE THAT WAS TERMINATED IS NAMED AS TERMINATED, so the run's
      # summary says "the machine was killed here" and not "the code is broken
      # here".
      if ($script:stageKilled) { $failed += ('mutate:' + $g + ':KILLED') } else { $failed += ('mutate:' + $g) }
    }
    # 0607. AND THE TREE MUST BE BACK WHERE IT WAS. A restore that throws
    # leaves the file MUTATED, and the NEXT gate then measures a tree nobody
    # intended to measure -- which is how one release run reported 44
    # consecutive gates as failed on a tree that passes every one of them
    # standalone. The row that names the culprit is worth more than the
    # forty-four rows that blame the code.
    #
    # 0608. AND THE CHECK MUST BE ABLE TO SAY IT COULD NOT READ. The assertion
    # below FAILS the gate when the tree is patched, and it FAILS the run when
    # the tree could not be read at all -- a check that could not read is not a
    # clean tree, and a silent pass is not a verdict.
    # 0646. THE CALL MUST NOT CAPTURE THE READING. See the note on the
    # function: the `$treeOk =` that used to stand here SWALLOWED every line it
    # printed, and the run reported a red row with no culprit in it.
    Assert-SourceTreeRestored ("mutation gate " + $g)
    if (-not $script:treeRestoredOk) {
      $failed += ('mutate-restore:' + $g)
      # AND THE CULPRIT IS NAMED, from the script-scope reading that no
      # assignment at this call site can swallow.
      if ($script:treeRestoredDetail -ne '') { Write-Output ('  CULPRIT: ' + $script:treeRestoredDetail) }
    }
  }
}

# --- 5a  the published-self-scan gate's OWN self-test -------------------------
# `selfscan_published.ps1` is a gate, and a gate that has never been shown to go
# red is a comment. This stage runs that gate against TWO REAL CAPTURES committed
# under `_verify\fixtures\`:
#
#   `selfscan_empty_tree_0430.out` -- the 2026-10-20 scan of the published 0.4.30
#     after the registry download timed out. The package directory was created
#     empty, the scanner read ZERO files, printed a well-formed SUMMARY carrying
#     `actionable=0`, and the gate reported GATE OK. It must now FAIL.
#   `selfscan_healthy_0429.out` -- the same day's scan of the published 0.4.29
#     tree: 68 files, parsed 68/68, actionable=0. It must still PASS.
#
# The third check is the one that carries the evidence: the EMPTY capture must
# PASS with the tree-presence guard DISARMED. Without that, a gate that was red
# for some other reason -- a changed version assertion, a reworded message --
# would look exactly like a working guard.
#
# It runs before 5b because 5b uses the gate, and it is FAST and OFFLINE: it
# fetches nothing. The live stage below is the one that depends on the network.
$ST = Join-Path $root '_verify\selftest_selfscan_published.ps1'
if (-not (Test-Path $ST)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\selftest_selfscan_published.ps1'
  $failed += 'selfscan-selftest'
} else {
  Stage 'published self-scan self-test' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $ST 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(^\s+(ok|FAIL|skip)\s)|(SELF-TEST)|(^\s*CHECK )') { Write-Output $ln }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'selfscan-selftest' }
}

# --- 5b  the PUBLISHED package, scanned by the analyzer that shipped ----------
# Placed after the mutation gates because it is the slowest stage that depends on
# something outside this repository. It is also the only one that exercises the real
# delivery path: mooncakes compiles the artifact server-side and `moonx` runs THAT,
# so a green local suite says nothing about whether the shipped wasm works. It runs
# outside the repo on purpose -- `moonx` materialises into `.repos/` relative to the
# current directory, and writing the analyzer into that tree would change every
# corpus baseline measured since.
#
# THIS STAGE IS A POST-PUBLISH CHECK, and the ORDER of the release is what makes that
# true. `selfscan_published.ps1` asks the registry for the version in `moon.mod` and
# asserts the tree it read IS that version -- because a scan of a DIFFERENT package
# would still be able to print `actionable=0`. So once `moon.mod` names a version
# that has not been published yet, this stage CANNOT pass: the registry has nothing
# to serve, `moonx` prints nothing, and the stage aborts with "moonx produced no
# output. That is not a clean scan."
#
# Measured 2026-10-20, cutting 0.4.30: the stage aborted exactly that way. The
# diagnosis was one command -- `selfscan_published.ps1 -Coordinate @0.4.29` scanned
# the PUBLISHED tree clean (68 files, actionable=0) and failed ONLY the version
# assertion, because 0.4.30 was not on the registry yet. A registry that serves
# nothing and a broken scan print the same line, and only the coordinate run tells
# them apart.
#
# So the release order is:
#   1. the local gate -- and `-SkipMutations` runs the corpus pins and the own-source
#      self-scan, which is what has to be green BEFORE the version is bumped;
#   2. bump `moon.mod`, sync the READMEs, commit, tag, push the tag -- CI publishes;
#   3. THIS STAGE, against the version that was just published.
#
# And a run that aborts here before step 2 has NOT found a defect: it has found an
# ordering fact. The corpus comparison after it is gated on `$failed`, so an aborted
# run leaves the pins UNMEASURED -- run them with `-SkipMutations` rather than
# reading the abort as a regression.
#
# AND A GREEN STAGE HERE IS NOT, BY ITSELF, EVIDENCE THAT THE PACKAGE WAS READ.
# Measured 2026-10-20, AFTER 0.4.30 was published: this stage reported
#
#     GATE OK: the published 0.4.30 scans its own shipped source clean.
#
# on a scan that had read NOTHING. The registry download had timed out, `moonx`
# created the package directory EMPTY, and the scanner printed a well-formed
# report of an empty tree -- `SCANNED 0 files`, `PARSED 0/0`, `actionable=0` --
# which is a TRUE statement about nothing, and the sum of true statements about
# nothing is GATE OK. The script's own header warned against this ("EMPTY OUTPUT
# IS A FAILURE, NOT A ZERO"); the missing guard was one level down, for a scan
# that printed a SUMMARY and read no files.
#
# `selfscan_published.ps1` now asserts the tree is really there -- the scanned
# file count must be GREATER THAN ZERO, and the package's own `moon.mod` must not
# be in the SKIP list -- and stage 5a above proves that guard can go red, on a
# committed copy of that very capture. A green stage now means a tree was read.
#
# => 判据: a vacuous pass is worse than a red gate. A gate that reports OK on a
# scan of nothing has told the release that the shipped artifact is clean, and
# the shipped artifact was never read.
$SP = Join-Path $root '_verify\selfscan_published.ps1'
if ($SkipMutations) {
  Write-Output ''
  Write-Output '=== published-package self-scan SKIPPED (-SkipMutations) ==='
} elseif ($failed.Count -gt 0) {
  Write-Output ''
  Write-Output '=== published-package self-scan SKIPPED (an earlier stage failed) ==='
} elseif (-not (Test-Path $SP)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\selfscan_published.ps1'
  $failed += 'selfscan-published'
} else {
  Stage 'published package self-scan' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $SP 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      # The filter is for READING, not for evidence -- but it must not drop the
      # evidence either. It kept 4 of the self-scan's 16 lines and threw away
      # the host-contract verdict, which is the NEW check in that stage: a log
      # that does not say "the published bytes satisfy the host contract" says
      # nothing about the thing the stage exists to say.
      if ($ln -match '(SUMMARY|SCANNED|Latest version|ABORT|FAIL|GATE OK|actionable|contract|parsed \d+/)') { Write-Output $ln }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'selfscan-published' }
}

# --- 5c  THE SCAN RECORD, RE-MEASURED AGAINST THE PUBLISHED PACKAGES -------------
# THE RITUAL, RUN BY MACHINE. The READMEs publish a row about a scan of somebody
# else's package, and the row names the VERSIONS it was measured on -- so the row
# goes stale the moment either package is published again, and nothing notices
# until a reader compares it with the registry.
#
# This stage re-runs the scan against the registry, OUTSIDE this repository, and
# asks two questions that are not the same question:
#
#   1. DO THE PUBLISHED ARTIFACTS STILL MEASURE WHAT THE CAPTURE SAYS? The scan
#      runs the PINNED pair, so the answer is about reproducibility and not about
#      the world moving.
#   2. HAS THE WORLD MOVED? The registry's `latest_version` for both packages is
#      compared with the pin. A record that names versions which have moved on is
#      stale EVEN IF THE NUMBERS DID NOT MOVE -- the READMEs name the versions.
#
# AND WHEN IT HAS MOVED, THE STAGE PRINTS THE CANDIDATE: the same scan run
# against `@latest`, reduced to the pin it would become. The remedy is then a
# measurement and not a guess.
#
# EXIT 2 IS UNKNOWN, NOT A FAILURE. The claim could not be MEASURED -- the
# registry did not answer, `moonx` was not installed, the compiler is not the one
# the record was measured with. That is not a defect in this repository, and a
# release must not be blocked by it; but it is PRINTED, because "not measured" and
# "measured, and fine" are not the same statement.
if ($SkipMutations) {
  Write-Output ''
  Write-Output '=== the published scan record SKIPPED (-SkipMutations) ==='
} elseif ($failed.Count -gt 0) {
  Write-Output ''
  Write-Output '=== the published scan record SKIPPED (an earlier stage failed) ==='
} elseif (-not (Test-Path $LFS)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\check_lunaflow_scan.ps1'
  $failed += 'lunaflow-scan-live'
} else {
  Stage 'the published scan record, re-measured against the registry' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $LFS -Live 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    # 0653. THE CANDIDATE BLOCK IS PASSED THROUGH WHOLE, and the rule that it is
    # passed through whole is enforced by an INVARIANT inside
    # `Select-ScanRecordLines` -- the block this stage prints must have all
    # three parts. A wider allow-list would have fixed the one omission and
    # left the next one silent; an invariant fails LOUDLY the moment the block
    # is not whole, whatever the child prints.
    $sel = Select-ScanRecordLines $o
    foreach ($l in $sel.Lines) { Write-Output ('  ' + $l) }
    if (-not $sel.Ok) {
      Write-Output ('  FAIL: ' + $sel.Reason)
      $script:stageOk = $false
    }
    if ($code -eq 1) { $script:stageOk = $false }
    elseif ($code -eq 2) {
      Write-Output '  UNKNOWN: the record was NOT re-measured. That is not a pass, and it is not a failure.'
    }
  }
  if (-not $script:lastOk) { $failed += 'lunaflow-scan-live' }
}

# --- 6  corpus comparison ----------------------------------------------------
# Measured WITH --extern-iface-dir .repos on this tree. Another set of
# numbers is in circulation that was taken WITHOUT that flag and is not
# comparable: proton reads 2142 that way and 2107 with it.
#
# The 0.4.30 move, and it is worth stating what each change did rather than only
# where it landed:
#   moui   parsed 534 -> 547 -> 571. The `match` subject on the next line, then
#          an arrow lambda in EXPRESSION position -- which turned out to be the
#          largest single cause all along, and which I had ranked wrong for
#          several increments because the scanner's reason strings for it are
#          "unexpected token `:`" and "expected `)`".
#   async  actionable 13 -> 14, proton 54 -> 61. NOT new defects: these are
#          findings that an over-permissive lookahead in `at_lambda_head` was
#          HIDING. Bounding that scan made it precise, and eight latent false
#          positives became visible:
#            4x `undefined name 'noraise'`   proton, `fn f() -> T noraise {`
#            3x `no visible binding for 'InvalidSetting'`  proton, a suberror
#                variant used in a DIFFERENT file from its declaration
#            1x `undefined name 'Waiting'`    async, same cross-file shape
#          Verified by A/B, not assumed: the same two corpora were rescanned
#          with the guard removed (gate 0434's M4) and with the bounds removed
#          (M3). Both hardenings present -> the 8 rows appear. Guard removed
#          alone -> they do NOT, because the bounds stop the scan first. Bounds
#          removed alone -> they do NOT, because the guard stops the scan first.
#          Both removed -> the original failure, `PARSED 0/1`.
#          So `noraise` is a real missing production and the other four are the
#          known per-file `enum_ctors` limitation, both recorded rather than
#          re-hidden: a lookahead wide enough to eat a `=>` sixty lines away is
#          not a reading worth keeping.
#
#   moui   parsed 571 -> 576, and +5 rather than the +4 the blocker list
#          predicted: `..<=` also unblocks one file whose first error was
#          something else entirely and was only reachable afterwards.
#   async  notices 962 -> 964, unreliable 2269 -> 2266, actionable UNCHANGED at
#          14. Two `..<=` uses were already inside files that parsed, and each
#          now emits the inclusive-end subset notice instead of counting as
#          unreadable. Nothing else moved.
#
# The `is Type::Ctor` move, and the ranking it corrects:
#   moui   parsed 576 -> 581, exactly the 5 files the re-rank named, and NOT one
#          more. unreliable 475 -> 406, notices 3955 -> 3999: 69 findings that had
#          been withheld past an unreadable boundary are now read.
#   proton parsed UNCHANGED at 101, actionable UNCHANGED at 61, unreliable
#          950 -> 927. proton has `is` patterns already inside files that parsed,
#          so this removes 23 unreadable findings and adds no defect.
#   The other four corpora are byte-identical to the previous pin. A change that
#          moves one corpus and leaves five alone is the expected shape here, and
#          is why the pin is per-corpus rather than one total.
#
# AND THE RANKING WAS WRONG AGAIN, in a new way. The backlog called this "`is`
# pattern in EXPRESSION position". `parse_is` has existed at the right precedence
# tier for several releases; what was missing is that `parse_is_pattern` never
# consumed the `::` of a QUALIFIED head, because the lexer has no `TColonColon`
# and `::` is two `TColon` tokens. The scanner's reason string therefore read
# "unexpected token `:`" on a line whose only `:` is a path marker -- which is the
# fourth time a reason string has been the wrong thing to rank by, and the fourth
# time `blockers.ps1` (which joins each reason back to its blocking SOURCE LINE)
# gave the opposite answer.
#
# The same re-rank turned up a gap with 48 sites and ONE blocked file.
# `is @pkg.Type::Ctor` does not parse at all -- the head token is `@`, not a name.
# Scanning each of moui's 16 such files ALONE (`_verify/pkg_head_impact.ps1`):
# 15 come back parsed, because their site sits inside a skipped `test` block, and
# exactly one -- `backend/macos/macos_services.mbt` -- is blocked. That file is
# also one of the four that print no `PARTIAL` line, so cross-referencing it
# against `blockers.ps1` gives OVERLAP 0 and the gap reads as free. ⇒ 判据: a
# lower bound that agrees with "no problem" is not evidence of no problem. Pinned
# as a KNOWN LIMIT in `parser_0436_test.mbt`, not fixed here.
#
# The `(expr : Type)` move, and the first UNDER-delivery of the round:
#   moui   parsed 581 -> 583. The blocker list named SIX files behind this
#          construct and only TWO came free. The other four fail EARLIER, on
#          something else, and were never reachable by fixing the ascription --
#          which is what "the blocker list ranks by FIRST error" means, and it
#          is now the third increment in a row where the list's count and the
#          delivered count disagree (the `is` one delivered +5 against +5, the
#          `..<=` one +5 against +4, this one +2 against +6).
#
#          So a row count in `blockers.ps1` is NOT a forecast, and ranking by it
#          is a heuristic rather than a measurement. Delivered so far: `is` +5,
#          `..<=` +5, ascription +2 -- which does not preserve the order the
#          lists gave.
#          unreliable 406 -> 335 and withheld 51 -> 34: 71 findings that were
#          withheld past an unreadable boundary are now read. notices rose
#          3999 -> 4050, which is the expected direction -- a file that parses
#          produces subset-exclusion notices a file that stops early cannot.
#   The other FIVE corpora are byte-identical to the previous pin, proton
#   included. A change that moves one corpus and leaves five alone is the shape
#   to expect from a construct no other corpus uses.
#
# The scope of that fix is narrower than the six lines suggested, and the
# toolchain settled it rather than convenience. Four forms, one package each,
# canary beside every one:
#   `('0' : Int)`                  MOON-OK  <- the only legal form, implemented
#   `let y = 1 : Int`              MOON-BAD (no parentheses: rejected)
#   `(1 : Int, 2)`                 MOON-BAD (ascription on a tuple element)
#   `(s : Int)` where `s : String` MOON-BAD (so: an ASSERTION, not a coercion)
#
# The last one is why there is NO subset-exclusion notice, and it is the mirror
# of gate 0435's `..<=`. That one discards a value too and DOES get a notice,
# because an inclusive end changes n iterations into n+1. An ascription changes
# nothing at runtime -- the compiler has already checked the type -- so
# announcing a subset exclusion there would report a loss that does not happen.
# Gate 0437's M3 invents exactly that notice and is killed by a CONTROL that
# compares the two spellings' report counts, not by a positive test.
#
# The `value[:]` move -- the largest single jump of the round, and the one that
# COST something:
#   moui   parsed 583 -> 590 (+7, the largest of the round). unreliable 335 -> 246
#          and withheld 34 -> 2: 87 findings that were withheld past an unreadable
#          boundary are now read. The blocked set falls 25 -> 18.
#   proton parsed 101 -> 103, unreliable 927 -> 914
#   async  parsed 226 -> 227, unreliable 2266 -> 2199
#   labeler and moonbit_image byte-identical in parsed; labeler's unreliable
#          332 -> 320
#
#   *** moui actionable 0 -> 1, proton actionable 61 -> 63. ***
#   The first time in this release cycle that reading MORE files has raised an
#   actionable anywhere, and it is not a regression -- but it is not free either,
#   so here is the whole accounting, file by file, rather than "no new defects":
#
#     moui   backend/macos/macos_native_ime.mbt:437  parameter 'prefix' may not
#            be used (UnusedParam, structural). `prefix` IS used, at line 442,
#            inside a `catch { }` body. The postfix `catch` arm consumes its
#            block with `skip_braces`, so a read that happens ONLY there is
#            invisible. That limitation is PINNED as a KNOWN LIMIT at
#            `parser_0432_test.mbt:155` and re-pinned for the deferred form at
#            `pipeline_0433_test.mbt:172`, whose note already records "proton
#            facade_bridge.mbt:584 and 17 other lines in the six corpora".
#
#     proton internal/native/app_control.mbt:5  undefined name 'noraise'
#            (structural+type). `parse_raise_effect` handles `!` and `raise E`
#            but not `noraise`, which `moonfiles.mbt`'s own `is_error_modifier`
#            lists as one of four. A recorded missing production.
#
#     proton updater/hex.mbt:22 and :45  no visible binding for
#            'MalformedSignature' (structural, x2). A suberror variant used in a
#            DIFFERENT file from its declaration -- the per-file `enum_ctors`
#            limitation, already recorded, and the same shape as the
#            'InvalidSetting' x3 rows from the 0.4.30 A/B.
#
#   All three are pre-existing limitations of this analyzer on code `moon check`
#   accepts; none is caused by the slice change, which only made the files
#   readable. This is the shape README.md already describes: reading more files
#   raises false positives before lowering them.
#
#   It is still the first time moui's actionable has left 0, and that number is
#   the standing objective's own metric. The pin moves UP with the reason
#   written here rather than quietly, and fixing the `catch`-body limitation is
#   the way to move it back -- it is now the cheapest thing on the board, since
#   the finding is already located and already pinned as a defect.
#
# --- 0.4.30, the catch-body fix: moui back to 0, proton UP by 15 ---------------
#
# FIXED, in 0439: the postfix `catch` arm parses its handler arms instead of
# consuming them with `skip_braces`, so a parameter read ONLY inside a handler is
# seen. The finding named above is gone, and the same fix removed proton's
# `facade_paths.mbt:473` `parameter 'label' may not be used` — the second
# measured instance of the identical defect, recorded since 0432.
#
#   moui     actionable  1 -> 0    parsed 590 UNCHANGED
#   async    actionable 14 -> 12   parsed 227 UNCHANGED
#   proton   actionable 63 -> 78   parsed 103 UNCHANGED
#
# proton's +15 ARE ALL `no visible binding for '<a suberror variant>'`, and every
# one is inside a catch body that used to be skipped. `ipc/protocol.mbt:260` is
# the clearest:
#
#     @json.parse(raw) catch {
#       err => raise MalformedJson(detail=err.to_string())
#     }
#
# That is the per-file `enum_ctors` harvest limitation already recorded in the
# hex.mbt rows above — a suberror variant used in a DIFFERENT file from its
# declaration. Reading the body makes the `raise` visible to the resolver, and
# the resolver does not have the variant. It is the same trade the README
# describes, in the same direction it has gone before, paid in false positives
# rather than in unread files.
#
# `parsed=` IS UNCHANGED ON ALL SIX, and that is the number this gate exists to
# protect. It was NOT unchanged on the first attempt: with the arms parsed and no
# guard, proton `facade_locale.mbt` went from `parsed` to `not-parsed`, because
# its handler carries an `@xlog` `<?` payload that is not in the subset. M7 in
# `mutate_0439.ps1` is that regression, and `catch_group_has_log_payload` is the
# guard that holds `parsed=` at 103.
#
# --- the per-increment narrative now lives in NARRATIVE.md ------------------
#
# Everything between here used to be in this file: one comment block per increment, 1270
# lines of it at 0470, against 262 lines of code in the whole script. It was moved by
# `_verify/_split_release_narrative.ps1` -- verbatim, minus the leading comment marker.
#
# WHAT STAYS HERE, and why: the harness, the stages, the pin table, and the notes that
# explain code ADJACENT to them. A reader verifying a release needs those at the site. The
# moved text is history -- what an increment got wrong, what it was settled against, which
# corpus moved -- and history at the top of the release script is what made the entry
# point unreadable.
#
# EIGHT LIVE CAVEATS that bear on the pin table below stayed here deliberately, because
# they are claims about THESE numbers rather than about a past increment:
#
#   - the SEVEN SUMMARY lines carry only THIN signal about the behavior lens. The six
#     older corpora carried NONE (no finding on any of them was tagged `behavior`, and
#     not one of the six contains a `main()`); `moonbit_core`, added at 0494, carries
#     5 findings tagged `behavior` out of 18594 findings across the seven (measured
#     2026-10-31). A pin that cannot distinguish two states is not a pin, and 5
#     findings is close to that line: see the DIRECTION 2 block in NARRATIVE.md.
#   - `moonbit_labeler` moved 801 -> 800 at 0470 (the last `actionable` on any corpus) and
#     800 -> 793 at 0471. `proton` moved at 0471: 122 -> 131 parsed, `unreliable`
#     544 -> 187. `async` moved at 0472: 390 -> 392 parsed, `unreliable` 285 -> 264;
#     at 0473, 392 -> 394; at 0474, 394 -> 396 with `notices` 1698 -> 1728 and `unreliable`
#     243 -> 203; and at 0475, 396 -> 399 parsed, `notices` 1728 -> 1752, `unreliable`
#     203 -> 161. `actionable` has been 0 on every one of them.
#   - `async` AT 0475, and this one went through `actionable` 0 -> 4 and back, which is the
#     only time in this cycle a corpus number has moved the WRONG way and been fixed rather
#     than pinned. The binder head now accepts ONE declaration before the body, and reading
#     it unblocked `process/unix.mbt` and `process/windows.mbt` -- which is when three
#     `undefined name 'nobreak'` and one `undefined name 'acc'` appeared as ACTIONABLE
#     findings on code `moon check` compiles. Root cause was a PRE-EXISTING defect the
#     increment revealed rather than created: the multi-binder path never called
#     `maybe_nobreak`, so the keyword stayed on the cursor and was re-read as an expression
#     plus a block. `nobreak` is a postfix on a loop and is legal on all three forms
#     (settle_0443). Fixed, re-measured, `actionable` back to 0, and `mutate_0475` M4 is
#     that regression with a corpus number attached: applied, it puts `actionable` back to 4.
#     parsed 396 -> 399, `unreliable` 203 -> 161, `notices` +24. Five of six corpora are
#     byte-identical. The other 0475 sites (`io/reader.mbt`) still did not parse: the header
#     at reader.mbt:176 was read, and the file stopped LATER, at line 186.
#   - `async` AT 0476, and this one CORRECTED A SETTLE. 0475's settle REJECTed a second
#     `;`-clause on the evidence of one row (`n = 1` is REJECT 4106); reader.mbt:186 writes
#     `for prefix in prefix_list; len = 0; len = len + prefix.length() { .. }` and `moon check`
#     COMPILES it. The compiler's sentence says binders in the steps must be declared IN THE
#     INITIALIZATION BLOCK, so 4106 was about WHERE A BINDER IS DECLARED and never about the
#     number of clauses. Reading it -- `parsed` 399 -> 400 and `io/reader.mbt` parsing with zero
#     defects, `unreliable` 161 -> 158, `notices` +2, `total` 1913 -> 1912, `actionable` still 0
#     and the other five corpora byte-identical. The general lesson is in NARRATIVE.md: a settle
#     row that passes BECAUSE the toolchain refused the fixture is evidence about the fixture,
#     and the rows that decide a grammar are the ones the corpus already writes.
#   - `async` AND `proton` AT 0477. `os_error/error.mbt` reported `1x expected '='` and
#     nothing else: there is no `parse_pattern` in the parser, so `let OSError(errno,
#     context~) = self` had `OSError` consumed as the bound VARIABLE and then met `(` where it
#     wanted `=`. 21 such sites in async. Settled in `_verify/settle_0477_let_pattern.ps1`,
#     2 controls + 9 rows, and implemented as a CALL SITE onto the `parse_is_pattern` reader
#     that already exists for `is`, emitting the existing `SLetDestruct` node -- no new node.
#       async    parsed 400 -> 403, unreliable 158 -> 120, notices 1754 -> 1776,
#                total 1912 -> 1896, withheld 31 unchanged, actionable still 0
#       proton   unreliable 187 -> 186, total 2068 -> 2067; parsed 131, notices 1881 and
#                withheld 6 all UNCHANGED
#     `parsed +3` on async is exactly the three files the backlog named, and `unreliable -38`
#     against it is the expected PAIR and not two events: unblocking a file reveals findings
#     whose reach was blocked, it does not create them. ZERO `undefined name` findings anywhere
#     in async is the load-bearing number -- a reader that parsed the pattern and bound NOTHING
#     would have been silent on `first_error` and loud on the next line.
#     proton's -1 is attributed, and the attribution is the hard part of this increment. The
#     whole 2198-line scan output differs on exactly ONE line: `facade_session.mbt ... 91 after
#     it not shown`, where HEAD said 92. `notices` is 128 and the region boundary is 1548 in
#     both, so one finding moved from after the boundary to before it, and the mechanism is
#     `facade_session.mbt:1664` (`let Open(id, completion) = command`, the single
#     constructor-pattern site in that corpus). At HEAD that line was the file's first parse
#     error; 0477 reads past it, so the first failure moves later. The file is still blocked,
#     by the `<?` log payload.
#     TWO WRONG TURNS ARE RECORDED THERE because both would have shipped a confident story.
#     First: `read up to line 1548` was read as the parse cut, which would have "proved" 1664
#     could not matter -- it is the ANALYSIS REGION boundary, and the arithmetic
#     (`total = actionable + notices + unreliable`) is what actually pins the move. Second: the
#     first `git worktree` A/B was CONFOUNDED, because `--extern-iface-dir` is IGNORED and the
#     extern tree is taken from the process CWD's `.repos`; the two runs sat in different
#     directories, so HEAD resolved against a different interface tree. Redone from one CWD
#     with the `Info:` line confirming both runs used the same tree, the same 187-vs-186 stands
#     -- now for the right reason.
#     => an A/B that does not verify its own inputs agrees with a broken one by coincidence, and
#     the coincidence is indistinguishable from the result.
#   - `async` AT 0473, attributed rather than asserted. Every one of async's C1-shaped
#     headers -- `for <name> = .. {` with no `;` before `{` -- was enumerated across the
#     tree and cross-referenced against the scanner's own PARTIAL list, then A/B'd against
#     a `git worktree` build of HEAD so the two blocked-file sets could be diffed:
#       io/buffered_reader.mbt       blocked at 57 -> PARSES           (`for searched = 0 {`)
#       internal/event_loop/io.mbt   blocked at 202 -> blocked at 364   (`for rest = .., produced = 0 {`)
#     Nothing else moved in either corpus. The second `+1` on the parsed count is a file
#     that failed at HEAD with NO findings, so it prints no PARTIAL line and cannot appear
#     in that diff at all; unparsed 27 -> 25 with blocked-with-findings 22 -> 21 accounts
#     for it, and `http/utils.mbt` (`for input = input {`, `for rest = start {`) is the
#     only candidate in that class. That is an inference from the arithmetic, not a
#     measurement, and it is labelled as one.
#   - `async` AT 0474, attributed the same way. A loop in EXPRESSION position was routed to
#     the wrong reader -- `parse_loop_as_expr` re-tested `at_name("while")` against a cursor
#     its own caller had already moved past the keyword, so the re-test was false for EVERY
#     loop expression. A/B'd against a `git worktree` build of HEAD:
#       websocket/conn.mbt              blocked at 486 -> PARSES   (`let kind = for frame = .. {`)
#       internal/event_loop/io.mbt      blocked at 364 -> PARSES   (a `while` expression)
#       http/parser.mbt                 blocked at  80 -> blocked at 440
#     and nothing else moved in either corpus; blocked-with-findings 21 -> 20.
#     `notices` +30 with `unreliable` -40 is the expected pair, not two events: those two
#     files used to be counted rather than reported, so they now report real notices.
#     WHAT IT BUYS IS EXACTLY "the file parses". The loop-expression BODY is still parsed
#     and thrown away (`parse_loop_as_expr` returns an opaque `EBigInt`), so an undefined
#     name inside one is still not reported -- pinned in both directions in
#     `pipeline_0474_test.mbt`. A gain in `parsed` is a gain in coverage, not in analysis.
#   - `moonbit_image`'s `unreliable` fell 23 -> 15 at 0472 and 15 -> 13 at 0473 while its
#     `notices` did NOT move, and that asymmetry is the whole explanation. `unreliable` is
#     the findings at or after a file's FIRST READ FAILURE -- "derived from an already-wrong
#     tree, so reported only as a count, never as results" (`src/sa/main.mbt`). bmp.mbt's
#     failure is a multi-line C-style header at lines 117-119:
#         for i = 0
#             i < num_colors && .. < self.data.length()
#             i = i + 1 {
#
#     *** CORRECTED AT 0482. THE SENTENCE THAT USED TO SIT HERE WAS FALSE. *** It read:
#
#         which `moon check` REJECTS [3002], so the analyzer's refusal is correct.
#
#     `moon check` ACCEPTS that header. `_verify/settle_0482_for_header_no_semicolons.ps1`
#     row `C1_three_clauses_newline_separated` is the measurement, and the analyzer's refusal
#     was a MISSED FILE, not a correct complaint. Two increments reasoned about this header on
#     the strength of the bad sentence -- 0473 kept the boundary where it was because the file
#     "should not parse", and 0472's A/B was used to confirm a move within a region that was
#     never wrong to begin with. The boundary did move, 117 -> 118, and the A/B was honest
#     about the move; what it could not say was that the move was heading anywhere, because
#     the destination was assumed to be a second error.
#
#     The line breaks ARE the clause separators -- settle C1 ACCEPT, and the one-line
#     spelling of the same header is REJECT(3002), so the breaks are load-bearing rather than
#     cosmetic. 0482 made the clause list POSITIONAL and moonbit_image is 18/18:
#         parsed 17 -> 18, unreliable 13 -> 0, withheld 0, notices 207 -> 218,
#         actionable 0 -> 0, total 220 -> 218
#     The A/B against HEAD from 0472 is retained above because it still describes the move it
#     measured; only the conclusion drawn from it was wrong.
#
#     => 判据: AN ARGUMENT IS A CLAIM AND CAN BE FALSIFIED LIKE ANY OTHER. This one was
#     re-measured only because 0482's own settle needed a row about `for` headers and this
#     was the header already sitting in the repository. A claim that has been carried for two
#     increments is not thereby twice-checked, and "the toolchain agrees with us" is the most
#     reassuring sentence available -- which is exactly why it needs a row of its own. Same
#     shape as the falsified `--extern-iface-dir` claim in 0477 and the `no whitespace token`
#     claim in 0470: third time the argument, not the code, was the defect.
#   - `async` at 0482: `unreliable` 120 -> 122 with `parsed` UNCHANGED at 403 and `withheld`
#     unchanged at 31. That is the boundary MOVING, not a new failure -- two files now read
#     farther before their own first failure. `parsed` not moving is the load-bearing half:
#     no file that read cleanly before is now refused. Distinct NOTPARSE reasons across the
#     whole backlog fell 14 -> 9, and only async is still short at 403/419. Its five
#     `expected '{'` files are a DIFFERENT construct from bmp.mbt's -- measured, not assumed,
#     and worth knowing because two increments of ranking would otherwise have pointed the
#     next one at this fix twice.
#   - `parse_block`'s parameter is named `value_block`, not `fn_body`. The old name is
#     what let a real bug read as a decision.
#
# `moonbitlang/core` is the SEVENTH pinned corpus, and the FIRST one with a
# non-zero `actionable`. It was added because the grammar probe control needed a
# corpus this frontend still cannot read, and the six above had all become fully
# readable -- see `_verify/derive_planted_gap.ps1` and the 0494 section of
# NARRATIVE.md.
#
# Its 48 actionable findings were NOT corpus defects. They were NAMED CONSTRUCTS
# THE READER DID NOT READ, and the accounting reconciled exactly: 43 in
# fully-parsed files (the per-file `defects=` headers are not truncated) plus 5
# pre-boundary findings in the two partial files that have any. The inventory,
# by construct, as it stood before 0495:
#
#   10  `undefined name 'rl'` / `'lr'`      the `is` pattern `(Node(..) as rl)` --
#                                            a REST pattern bound to a name
#   10  a type mismatch                    `==` on two array-typed operands (6),
#                                            `+` on 'int' and 'str' (2), `*` on a fn
#                                            whose signature was not read (1), and
#                                            `abs` handed a 'float' (1)
#   9   `undefined name 'p'` / `'p1023'` / a HEX-FLOAT literal: `0x1.0p97`, and
#       `'P'` / `'F6A8885A308CA8A54'`       `0x3.243F6A8885A308CA8A54`
#   7   `undefined name 'N'`               the `N` suffix on an integer literal
#                                            (`10N` is an Int64)
#   4   `undefined name 'lexmatch'`        the `lexmatch` keyword
#   4   `no visible binding for ...`       a package-private or associated name
#                                            (`Arbitrary::arbitrary`, `makei`)
#   2   UnusedLocal                        `i1` / `i2` in diff/diff.mbt
#   1   `undefined variable 'declare'`    the `declare` keyword
#   1   `undefined name 'strconv'`         `@internal/strconv.parse_double(s)` --
#                                            an absolute package path with a `/`
#
# AT 0495 IT IS 37, AND THE PIN MOVES DOWN WITH THE REASON ATTACHED.
#
# MEASURED, as an A/B of the SAME corpus with TWO wasms: the pre-0495 tree
# (`git archive HEAD`, which at the time was 731659c) built on one side and the
# 0495 tree on the other, both scanned over the same `.repos` path:
#
#     actionable  48 -> 37
#     notices     9988 -> 9988   UNCHANGED
#     unreliable  2956 -> 2956   UNCHANGED
#     withheld    552 -> 552     UNCHANGED
#     parsed      935 -> 935     UNCHANGED
#     files       1029 -> 1029   UNCHANGED
#
# AND THE FINDING SETS DIFFER BY EXACTLY 11, WITH ZERO NEW ONES. Not "the count
# went down" -- the SET is a strict subset, and the per-file `defects=` headers
# (which are NOT truncated) show that exactly TWO of the 680 files with findings
# changed at all:
#
#     internal/regex_engine/shared_types/rechar_set/tree.mbt   10 -> 0
#     quickcheck/generator.mbt                                  1 -> 0
#
# The ten are `undefined name 'rl'` / `'lr'` -- the `is` pattern `(Node(..) as
# rl)`, a REST pattern bound to a name, which is 0495's family G. The one is
# `no visible binding for 'Arbitrary::arbitrary'` -- a TRAIT's method read as a
# value, which is 0495's family E. Every other file's count is identical, and
# the shown finding lines diff to GONE 11 / NEW 0. None of the eleven is
# `behavior`-tagged, so the five behaviour-lens findings below are untouched.
#
# The 5 pre-boundary findings are untouched as well, so the accounting still
# reconciles: 32 in fully-parsed files plus 5 pre-boundary is 37.
#
# => 判据: A PIN THAT MOVES DOWN IS A CLAIM THAT WAS TOO STRICT, AND THE PROOF
# IS THE SET, NOT THE NUMBER. "48 -> 37" could have been eleven findings fixed
# and eleven new ones raised, and the count alone cannot tell the two apart.
# The A/B of the two wasms over the same corpus can, and it says GONE 11, NEW 0,
# in two files, with every other file's count identical. A pin moved on a number
# alone would have been a release that traded a corpus defect for a corpus
# defect and called it a release.
#
# AT 0496 IT IS 33, AND THE PIN MOVES DOWN AGAIN -- WITH THE REASON ATTACHED.
#
# MEASURED, as an A/B of the SAME corpus with TWO wasms: the pre-0496 tree
# (`git archive HEAD`, which at the time was be21ecd) built on one side and the
# 0496 tree on the other, both scanned over the same `.repos` path:
#
#     actionable  37 -> 33
#     parsed      935 -> 957
#     notices     9988 -> 10228
#     unreliable  2956 -> 2432
#     withheld    552 -> 464
#     files       1029 -> 1029   UNCHANGED
#
# AND THE FINDING SET IS A STRICT SUBSET: GONE 4, NEW 0. The four are all
# `undefined name 'lexmatch'`, and they are the ONLY per-file `defects=` headers
# that changed at all:
#
#     diff/diff_align_test.mbt            2 -> 0
#     diff/diff_word_test.mbt             1 -> 0
#     internal/strconv/strconv_int.mbt    1 -> 0
#
# THE +22 PARSED FILES RECONCILE FILE BY FILE, and the reconciliation is exact:
#
#     19  PARTIAL -> FOUND
#     3   PARTIAL with NO findings (so no header row at all) -> FOUND
#     2   stayed PARTIAL and read FURTHER
#     0   new findings on any of the twenty-two
#
# The 19 are
#
#     argparse/options_test.mbt                    json/from_json_test.mbt
#     buffer/buffer_test.mbt                       string/quickcheck_test.mbt
#     builtin/autoloc.mbt                          string/view_test.mbt
#     builtin/bytes_test.mbt                       internal/strconv/strconv_number.mbt
#     builtin/char.mbt                             char/char_coverage_test.mbt
#     builtin/char_test.mbt                        char/char_test.mbt
#     builtin/clamped_view_test.mbt                builtin/intrinsics_test.mbt
#     builtin/hasher_test.mbt                      builtin/show_test.mbt
#     builtin/string_char_set_quickcheck_test.mbt  builtin/string_test.mbt
#     builtin/stringview_test.mbt
#
# The 3 are the files that were PARTIAL with nothing to show for it, so the scan
# printed no row for them at all and they are invisible in the row diff:
#
#     char/predicate_reference_test.mbt
#     encoding/utf16/utf16_v128_bench_test.mbt
#     internal/strconv/strconv_bool.mbt
#
# The 2 are the same defect seen from the other side -- still PARTIAL, but they
# read FURTHER:
#
#     builtin/string_methods.mbt                 line 117 -> line 1465
#     string/internal/regex_parser/parser.mbt    51 -> 14 findings after the
#                                                 boundary
#
# THE CAUSE OF THE 22 IS THE CHARACTER COUNT, AND IT COVERS BOTH FORMS OF AN
# ASTRAL CHARACTER LITERAL -- the ESCAPED one and the one written DIRECTLY.
# `string/quickcheck_test.mbt:138` writes the escaped form (`'\u{1F600}'`,
# `'\u{10FFFF}'`); `builtin/string_methods.mbt:117` writes the direct one
# (`c == '😂'`), and that direct one is what stopped the file at line 117.
# Measured with the two wasms on a two-literal probe: the pre-0496 wasm cannot
# even PARSE a file containing either form (`parsed=0`, 2 withheld), and the 0496
# wasm reads it CLEAN.
#
# THE `lexmatch` ARM IS WHAT REMOVES THE FOUR FINDINGS, and it is also what
# collapses the post-boundary findings of `string/internal/regex_parser/parser.mbt`
# from 51 to 14: that file's 61 `lexmatch` arms are now read-and-skipped whole,
# so the findings inside them are gone.
#
# `builtin/autoloc.mbt` was PARTIAL at line 74 -- where the `lexmatch` at line
# 63 stopped the reader -- so its findings were WITHHELD and the inventory could
# not see them. 0496's `lexmatch` fix made the file readable and the withheld
# finding appeared: `no visible binding for 'sb'`, a LAMBDA PARAMETER inside an
# interpolation, on code `moon check` accepts. 0496 FIXED it rather than pinning
# `actionable=1` as though the finding were correct -- the 0488 rule, and the
# same uncovering the 0488 comment records for `radix`.
#
# => 判据: +22 PARSED IS NOT A NUMBER, IT IS A LIST. "935 -> 957" could have
# been twenty-two files that stopped being read, and the summary line cannot
# tell the two apart. Nineteen files moved from PARTIAL to FOUND, three more
# were PARTIAL-with-no-findings before and FOUND after, and every one of the
# twenty-two is a file the character reader could not finish. The two that
# stayed PARTIAL read FURTHER, which is the same defect seen from the other
# side. And NONE of the twenty-two carries a finding: the code that became
# readable produced nothing. So the pin moved down by four and the reader moved
# up by twenty-two at the same time, and a pin that had moved on the summary
# line alone would have said "fewer findings" without saying "more code read".
#
# => 判据: AN UNCOVERING IS NOT A REGRESSION. A false positive that was
# WITHHELD behind a parse boundary is not a finding, and fixing it is not
# "hiding a problem" -- the problem was in the ANALYZER, and the increment
# removed it. Pinning `actionable=1` for `no visible binding for 'sb'` would
# have frozen a defect into the pin and called it a corpus fact.
#
# `notices=9808` is dominated by the `.mbt.md` literate files: a `test` block
# inside a Markdown file is "outside the analyzer's MoonBit subset", which is a
# notice, not a defect. `unreliable=2240` is the post-boundary tail of the 72
# partial files -- 94 at 0495, 72 now, because twenty-two of them are whole.
#
# 0502 MOVED EVERY ONE OF THESE NUMBERS, and the reason is that a `match`'s
# ARMS ARE NOW READ. A `match` used to be a REGION -- a part of the file the
# frontend read but did not analyse -- and every match in the corpora put a
# notice on the count. Reading the arms removed 2,146 of those notices across
# the eight trees, and the notices that remain are the ones that are still
# true: a `lexmatch`'s arms, an `if` expression, a lambda body, and a `match`
# whose arms hold MoonBit this frontend cannot model.
#
# `actionable` MOVED DOWN ON CORE, from 33 to 28, and that is the point of the
# increment: reading the arms brought back findings, and 9 of the ones it
# brought back on `moonbit_core` were FALSE POSITIVES on code `moon check`
# accepts -- three `makei` calls in `immut/vector/invariants_wbtest.mbt` and
# the `i1`/`i2` shadow in `diff/diff.mbt`, plus five `with`-constraint
# parameters. `moonbit_labeler` went UP, from 0 to 1, and that one is TRUE:
# `app_moui/rasterizer.mbt:489`, `local variable 'd_off' assigned but may not
# be used`, computed at 489 and never read.
#
# And the SEVEN corpus pins carry BEHAVIOUR-LENS signal, which the six did
# not: core contributes 5 findings tagged `behavior`, and all five are
# consequences of the reader gaps listed above (`undefined variable 'N'` three
# times, `undefined variable 'declare'`, and `F6A8885A308CA8A54`). Five
# findings is thin, and it is the whole of it: see the DIRECTION 2 block in
# NARRATIVE.md for why the behaviour lens needs `--per-function` to be reached
# at all.
#
# 0507 ADDED `unchecked` TO EVERY ONE OF THESE PINS, and the reason is that a
# number that is not re-measured is a number that is wrong silently.
#
# `unchecked` is NOT a finding count. It is the number of CALLS the type lens
# could not check, because it never read the callee's signature: a name known
# only from another package's `.mbti`, a method call, and a `..` chain link.
# It is printed BESIDE the sum and is deliberately NOT part of it -- an
# unchecked call is not a defect, and adding it to `total` would break the
# identity the SUMMARY prints.
#
# WHAT DID NOT MOVE, and that is the point of the whole increment: `actionable`,
# `notices`, `unreliable`, `withheld` and `total` are UNCHANGED on all seven
# corpora. The three transfers from bandit change what the analyzer SAYS about
# a finding, not which findings it makes. A transfer that had moved a finding
# count would be a transfer that changed the analysis, and that is a different
# increment with a different justification.
#
# 0640. AND ONE OF THESE ROWS MOVED, AND IT IS THE FIRST TIME A PARSER FIX
# MOVED A CORPUS PIN. `moonbit_labeler` 0.2.13: notices 698 -> 711, total
# 699 -> 712, with `files`, `parsed`, `actionable`, `unreliable`, `withheld` and
# `unchecked` ALL UNCHANGED. The cause is `app_moui/app.mbt:1851` --
#
#     let (annotations, bindings) : (Array[Annotation], Array[Binding]) =
#       parse_label_text(text, model.classes)
#
# -- a `let` whose pattern carries a TYPE ANNOTATION, which until 0640 the
# parser could not read: it reported `expected '='` and STOPPED there. So the
# file was readable only up to that line, and the notices below it were never
# counted. 0640 reads it, and the notices below it are counted. The other six
# corpora are byte-identical, and so is `moonbit_core` -- whose own
# `parsed=1705` of `files=1766` did not move either.
#
# AND THE `unchecked` FIELD DID NOT MOVE, which is the interesting half: the
# thirteen new notices are notices, not new CALL SITES. The analyzer did not
# start reaching new code it could not type; it started reaching code it could
# already type and now READS.
$PINNED = [ordered]@{
  'moui'            = 'files=608 parsed=608 actionable=0 notices=3457 unreliable=0 withheld=0 unchecked=7781 total=3457'
  'moonbit_labeler' = 'files=37 parsed=37 actionable=1 notices=711 unreliable=0 withheld=0 unchecked=1351 total=712'
  'moonbit_image'   = 'files=18 parsed=18 actionable=0 notices=186 unreliable=0 withheld=0 unchecked=783 total=186'
  'async'           = 'files=419 parsed=419 actionable=0 notices=1656 unreliable=0 withheld=0 unchecked=2932 total=1656'
  'proton'          = 'files=137 parsed=137 actionable=0 notices=1799 unreliable=0 withheld=0 unchecked=2940 total=1799'
  'proton_contract' = 'files=4 parsed=4 actionable=0 notices=29 unreliable=0 withheld=0 unchecked=12 total=29'
  'moonbit_core'    = 'files=1758 parsed=1700 actionable=22 notices=14108 unreliable=809 withheld=86 unchecked=15010 total=14939'
}
$TARGETS = [ordered]@{
  'moui'            = 'wzzc-dev\moui\0.1.12'
  'moonbit_labeler' = 'riantr\moonbit_labeler\0.2.13'
  'moonbit_image'   = 'riantr\moonbit_image\0.3.7'
  'async'           = 'moonbitlang\async\0.22.4'
  'proton'          = 'moonbit-community\proton\0.3.4'
  'proton_contract' = 'moonbit-community\proton_contract\0.3.4'
  'moonbit_core'    = 'moonbitlang\core\0.1.20261126+3c0520448'
}

#   $CORE_IFACES   the generated interfaces in the pinned `moonbit_core` corpus,
#                  and $CORE_UNKTYPE the `unknown type ... in interface
#                  signature` findings on them.
#
#                  MEASURED 2026-11-20: the corpus holds 133 `pkg.generated.mbti`
#                  files, and the analyzer reports ZERO unknown-type findings on
#                  them. The corpus stage measures both while it has the corpus in
#                  front of it, and `check_readme_links.ps1` DERIVES the shipped
#                  document's copy from these pins.
#
#                  WHY THEY ARE HERE. The shipped `SKILL.md` says the `.mbti` audit
#                  is clean, and it said so WITH A SCOPE: "0 findings, out of 1029
#                  files and 80 generated interfaces". MEASURED: the "0" is true
#                  and the SCOPE was stale by 72 % (files) and 66 % (interfaces)
#                  -- and nothing held either number. The scope of a claim is part
#                  of the claim, so the scope is pinned, measured and derived like
#                  every other published number.
$CORE_IFACES = '133'
$CORE_UNKTYPE = '0'

#
#   $RUNWASM_GONE_IN  the toolchain version in which the `moon runwasm`
#                     subcommand was MEASURED gone: `moon runwasm --help`
#                     answers "no such subcommand" on it. MEASURED
#                     2026-11-20 on `moon 0.1.20261117 (eb64713 2026-11-17)`,
#                     and there is no `moon-runwasm` binary in `~/.moon/bin`.
#                     It is pinned because TWO SHIPPED DOCUMENTS told the
#                     reader that the command "still works", and that claim
#                     carried its own expiry date -- the toolchain said
#                     "removal after 2026-09-14" -- and it was written on
#                     2026-10-06 (`8a31e88`), a MONTH after that date, when it
#                     was still true.
$RUNWASM_GONE_IN = '0.1.20261117'

# 0604. THE DECK'S p.57 QUESTION, per corpus: the HAND-MODELLED native surface
# measured against the DECLARED one.
#
# AND THE TABLE IS MOSTLY ZEROS, and that is the MEASUREMENT rather than a
# failure. The hand-modelled table is the STANDARD LIBRARY's surface -- forty
# types, 1,344 methods -- and a user's own package declares no method of it.
# So only the tree that IS the standard library declares anything, and the
# other seven say nothing about the built-in surface because they have nothing
# to say.
#
# `async` is the interesting second case: it declares TEN methods of a built-in
# type (`Buffer`), and the hand-modelled table holds NONE of them. Those ten
# are the FALSE-POSITIVE direction -- names the toolchain declares and the
# hand-written table does not -- and they are also ten of `moonbit_core`'s 47.
#
# `moonbit_core` is the row that answers the deck's question: of the 1,123
# methods it declares for the forty modelled types, the hand-written table
# holds 1,076 and misses 47. AND THE 268 ARE THE OTHER DIRECTION: names the
# table holds that the target no longer declares, which is the MISSED-REPORT
# direction the table's own header says it accepts on purpose.
$PINNED_SURFACE = [ordered]@{
  'moui'            = 'modelled=1344|declared=0|covered=0|missing=0|modelled-only=1344'
  'moonbit_labeler' = 'modelled=1344|declared=0|covered=0|missing=0|modelled-only=1344'
  'moonbit_image'   = 'modelled=1344|declared=0|covered=0|missing=0|modelled-only=1344'
  'async'           = 'modelled=1344|declared=10|covered=0|missing=10|modelled-only=1344'
  'proton'          = 'modelled=1344|declared=0|covered=0|missing=0|modelled-only=1344'
  'proton_contract' = 'modelled=1344|declared=0|covered=0|missing=0|modelled-only=1344'
  'moonbit_core'    = 'modelled=1344|declared=1153|covered=1072|missing=81|modelled-only=272'
}
# 0604. AND THE EIGHT-TREE AGGREGATE, over the seven corpora AND this
# repository's own source -- the three numbers that VARY, because `modelled` is
# the analyzer's constant and `modelled-only` is the table's size less what
# each tree declares.
#
# THE AGGREGATE PINS ARE `$SURFACE_DECLARED`, `$SURFACE_COVERED` and
# `$SURFACE_MISSING`, further UP beside `$SELF_SURFACE` -- because a pin has to
# be DEFINED ABOVE the stage that reads it, and the empty-pin check says so.
#
# 1,133 declared, of which 1,076 the hand-written table holds and 57 it does
# not. THE 57 ARE A FALLBACK GAP AND NOT A LIVE FALSE POSITIVE, and that is
# MEASURED rather than assumed: none of the 57 appears in an `undefined
# function` finding, because the interfaces carry them.

# --- 6a  THE NOTICE RECONCILIATION CAN GO RED ---------------------------------
# A gate that has never been seen to go red is a comment.
#
# The corpus stage below proves that no ParseError-family DEFECT exists in the
# corpora, by counting the ones that render `error:`. That count must be zero
# -- and a counter that counts nothing would be zero the same way. So this
# stage runs the SAME counter over a REAL defect: a malformed interface file,
# which the literate frontend reports as a genuine ParseError defect and
# renders `error:`.
#
# It is the ANALYZER'S OWN OUTPUT that is measured, not a line of text written
# here: a synthetic line would only prove that the counter counts synthetic
# lines.
if ($failed.Count -eq 0) {
  Stage 'the notice reconciliation can go red (a real defect is seen)' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $fx = Join-Path $env:TEMP ('reldefect_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path $fx | Out-Null
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText((Join-Path $fx 'bad.mbti'), "package demo`n`ntype Shape`n`nthis line is not a signature and not a type declaration`n", $enc)
    $text = Scan-Tree $wasm $fx
    $defects = Get-ParseErrorDefectCount $text
    if ($defects -lt 1) {
      Write-Output ('  FAIL: the defect counter saw ' + $defects + ' defect(s) in a tree that has one. It would pass the corpus stage on nothing.')
      $script:stageOk = $false
    } else {
      Write-Output ('  a real ParseError defect renders error:, and the counter sees it (' + $defects + ')')
    }
    $ErrorActionPreference = $prev
  }
  if (-not $script:lastOk) { $failed += 'notice-reconciliation' }
}

if ($failed.Count -eq 0) {
  Stage 'corpus SUMMARY vs pinned baseline' {
    $drift = 0
    $parseErr = $script:selfNotices
    # 0550. The eight-tree SPLIT, accumulated over the same seven corpora and
    # this repository's own source. The own-source half starts at the self-scan
    # stage's numbers, because that stage measured them already.
    $splitPrinted = $script:selfPrinted
    $splitAggregated = $script:selfAggregated
    # 0603. The deck's p.40 pair, accumulated over the same seven corpora and
    # this repository's own source. The own-source half starts at the
    # self-scan stage's numbers, because that stage measured them already.
    $sigAvailable = $script:selfSigAvailable
    $sigAgrees = $script:selfSigAgrees
    # 0616. THE SPLIT, accumulated over the same seven corpora. The own-source
    # half starts at the self-scan stage's numbers, because that stage measured
    # them already.
    $splitSigUnknown = 0
    $splitNotCallable = 0
    $splitUnresolved = 0
    $splitMethod = 0
    $splitDotDot = 0
    $splitNotVerified = 0
    # 0604. The deck's p.57 pair, accumulated over the same seven corpora and
    # this repository's own source. The own-source half starts at the
    # self-scan stage's numbers, because that stage measured them already.
    $surfDeclared = $script:selfSurfDeclared
    $surfCovered = $script:selfSurfCovered
    $surfMissing = $script:selfSurfMissing
    foreach ($k in $TARGETS.Keys) {
      $p = Join-Path $repos $TARGETS[$k]
      if (-not (Test-Path $p)) { Write-Output ("  [ABSENT] {0,-16}" -f $k); $drift++; continue }
      # 0603. `--metrics` is added here for the same reason it is added to the
      # self-scan: the iface-sig pair is printed in the metrics block.
      $text = Scan-Tree $wasm $p '' @('--metrics')
      $sum = Get-Summary $text
      # THE ANALYZER'S OWN NOTICE NUMBERS, and the reconciliation.
      #
      # 0506: the rendered `ParseError` lines are no longer the notice count
      # -- they are the notices that can hide a finding, and the rest are
      # counted by shape in the `NOTICES` table. So the gate reads the table's
      # TOTAL line, and it checks three things:
      #
      #     the table's notices == the SUMMARY's notices
      #     printed + aggregated == notices
      #     the rendered `notice:` lines == printed
      #
      # 0508: THE THIRD ONE IS COUNTED OVER THE NOTICE LINES, not over the
      # `ParseError` lines. The demotion put the low-confidence findings on a
      # line of their own, and they are notices and not ParseError-family
      # findings, so counting the family would have compared two different sets
      # -- and the corpus stage went red on exactly that, 1144 against 1162.
      # The family keeps its OWN check beside the reconciliation: a defect of
      # that family renders `error:`, and the count of those must be zero.
      $tab = Get-NoticeTable $text
      $nt = [int]([regex]::Match($sum, 'notices=(\d+)').Groups[1].Value)
      $rendered = Get-NoticeLineCount $text
      $peDefect = Get-ParseErrorDefectCount $text
      $rowSum = 0
      foreach ($r in $tab.Rows) { $rowSum += $r.N }
      if ($tab.Notices -ne $nt) {
        Write-Output ("  [DRIFT ] {0,-16} the NOTICES table says {1}, the SUMMARY says {2}" -f $k, $tab.Notices, $nt)
        $drift++
      } elseif (($tab.Printed + $tab.Aggregated) -ne $nt) {
        Write-Output ("  [DRIFT ] {0,-16} printed {1} + aggregated {2} is not the {3} notices" -f $k, $tab.Printed, $tab.Aggregated, $nt)
        $drift++
      } elseif ($rowSum -ne $tab.Aggregated) {
        Write-Output ("  [DRIFT ] {0,-16} the table's rows add up to {1}, the TOTAL line says {2}" -f $k, $rowSum, $tab.Aggregated)
        $drift++
      } elseif ($rendered -ne $tab.Printed) {
        Write-Output ("  [DRIFT ] {0,-16} rendered {1} notice lines, the table says {2} were printed" -f $k, $rendered, $tab.Printed)
        $drift++
      } elseif ($peDefect -ne 0) {
        Write-Output ("  [DRIFT ] {0,-16} {1} ParseError-family findings render as something other than a notice" -f $k, $peDefect)
        $drift++
      }
      $parseErr += $nt
      $splitPrinted += $tab.Printed
      $splitAggregated += $tab.Aggregated
      # 0603. The deck's p.40 pair, per corpus. The line is the ANALYZER's own
      # measurement, read here and not recomputed.
      $sig = Get-IfaceSig $text
      if ($null -eq $sig) {
        Write-Output ("  [DRIFT ] {0,-16} the scan printed no iface-sig metrics line" -f $k)
        $drift++
      } else {
        $sigAvailable += $sig.Available
        $sigAgrees += $sig.Agrees
      }
      # 0616. THE SPLIT, per corpus. The line is the ANALYZER's own measurement,
      # read here and not recomputed.
      $split = Get-UnverifiedSplit $text
      if ($null -eq $split) {
        Write-Output ("  [DRIFT ] {0,-16} the scan printed no unverified-split metrics line" -f $k)
        $drift++
      } else {
        $splitSigUnknown += $split.SigUnknown
        $splitNotCallable += $split.NotCallable
        $splitUnresolved += $split.Unresolved
        $splitMethod += $split.Method
        $splitDotDot += $split.DotDot
        $splitNotVerified += $split.NotVerified
      }
      # 0604. The hand-modelled native surface against the DECLARED one, per
      # corpus. The line is the ANALYZER's own measurement, read here and not
      # recomputed.
      $surf = Get-NativeSurface $text
      if ($null -eq $surf) {
        Write-Output ("  [DRIFT ] {0,-16} the scan printed no native-surface metrics line" -f $k)
        $drift++
      } else {
        $wantSurf = $PINNED_SURFACE[$k]
        if ($surf.Raw -ne $wantSurf) {
          $drift++
          Write-Output ("  [DRIFT ] {0,-16} the native surface drifted" -f $k)
          Write-Output ('      pinned : ' + $wantSurf)
          Write-Output ('      actual : ' + $surf.Raw)
        } else {
          Write-Output ("  [MATCH ] {0,-16} native-surface {1}" -f $k, $surf.Raw)
        }
        $surfDeclared += $surf.Declared
        $surfCovered += $surf.Covered
        $surfMissing += $surf.Missing
      }
      $want = $PINNED[$k]
      if ($sum -eq $want) { Write-Output ("  [MATCH ] {0,-16} {1}" -f $k, $sum) }
      else {
        $drift++
        Write-Output ("  [DRIFT ] {0,-16}" -f $k)
        Write-Output ('      pinned : ' + $want)
        Write-Output ('      actual : ' + $sum)
      }

      # 0622. THE SCOPE OF THE SHIPPED `.mbti` CLAIM, measured here because the
      # corpus is in front of the stage. The generated interfaces are a FILE
      # COUNT; the unknown-type findings are counted out of the scan this stage
      # already ran -- and the message carries the type in single quotes, so the
      # count cannot pick up the analyzer's own prose about the finding.
      if ($k -eq 'moonbit_core') {
        $ifaces = @(Get-ChildItem -LiteralPath $p -Recurse -Filter 'pkg.generated.mbti' -File).Count
        if ($ifaces -ne [int]$CORE_IFACES) {
          $drift++
          Write-Output ("  [DRIFT ] {0,-16} holds {1} generated interfaces, the pin says {2}" -f $k, $ifaces, $CORE_IFACES)
        } else {
          Write-Output ("  [MATCH ] {0,-16} generated interfaces: {1}" -f $k, $ifaces)
        }
        $unk = ([regex]::Matches($text, "unknown type '[^']*' in interface signature")).Count
        if ($unk -ne [int]$CORE_UNKTYPE) {
          $drift++
          Write-Output ("  [DRIFT ] {0,-16} has {1} unknown-type findings, the pin says {2}" -f $k, $unk, $CORE_UNKTYPE)
        } else {
          Write-Output ("  [MATCH ] {0,-16} unknown-type findings: {1}" -f $k, $unk)
        }
      }
    }
    # THE TOTAL over the seven corpora AND this repository's own source. This
    # is the number the README publishes, and it is CHECKED here because a
    # number that is only written down cannot be wrong loudly -- it can only
    # be wrong quietly.
    if ("$parseErr" -ne $NOTICE_TOTAL) {
      Write-Output ('  [DRIFT ] the eight trees carry ' + $parseErr + ' notices, pinned ' + $NOTICE_TOTAL + '.')
      $drift++
    } else {
      Write-Output ('  [MATCH ] the eight trees carry ' + $parseErr + ' notices')
    }
    # 0550. THE EIGHT-TREE SPLIT IS PINNED NOW, and the gap it closes is named
    # in 0547: "the EIGHT-TREE split is not -- `check_readme_links.ps1` checks
    # the total and the own-source pair, and the '3,402 + 16,214' sentence is
    # prose no gate reads. It was measured here by a script that mirrors the
    # corpus stage, and that script is in `%TEMP%`, not in the repository."
    #
    # A script in `%TEMP%` is a measurement that the next increment has to
    # REINVENT, and reinventing it is how a published number ends up quoted
    # from a mechanism nobody can reproduce. The corpus stage ALREADY has every
    # number this needs -- it reads each tree's `NOTICES` table for the
    # reconciliation above -- so the split is summed here, over the same seven
    # corpora AND this repository's own source, and checked against a pin.
    #
    # IT IS A SPLIT AND NOT A SECOND TOTAL, and the two are checked against
    # each other: printed + aggregated must be the eight-tree notice total. A
    # pin on the split alone could be satisfied by two numbers that do not add
    # up to the total, and the total alone says nothing about the split.
    if ("$splitPrinted" -ne $NOTICE_SPLIT_PRINTED -or "$splitAggregated" -ne $NOTICE_SPLIT_AGGREGATED) {
      Write-Output ('  [DRIFT ] the eight trees split into ' + $splitPrinted + ' printed and ' + $splitAggregated +
                    ' aggregated, pinned ' + $NOTICE_SPLIT_PRINTED + ' / ' + $NOTICE_SPLIT_AGGREGATED + '.')
      $drift++
    } else {
      Write-Output ('  [MATCH ] the eight trees split into ' + $splitPrinted + ' printed and ' + $splitAggregated + ' aggregated')
    }
    if (($splitPrinted + $splitAggregated) -ne $parseErr) {
      Write-Output ('  [DRIFT ] the eight-tree split ' + $splitPrinted + ' + ' + $splitAggregated +
                    ' is not the ' + $parseErr + ' notices.')
      $drift++
    } else {
      Write-Output ('  the eight-tree split adds up to the eight-tree total (' + $parseErr + ')')
    }
    # 0603. THE DECK'S p.40 PAIR, over the eight trees.
    #
    # TWO NUMBERS, AND THE SECOND ONE IS THE POINT. `available` is how many of
    # the cross-file calls the type lens could not check have a callee whose
    # `.mbti` declares a signature -- the reflective target WAS resolvable, and
    # the reader used to throw its shape away. `agrees` is how many of those
    # signatures' arities match the call's own argument count, which is the
    # deck's "48 methods are true!".
    #
    # AND THEY ARE PINNED TOGETHER, because the second one is meaningless
    # without the first: a count of agreements with no count of opportunities
    # is a number about nothing.
    if ("$sigAvailable" -ne $IFACE_SIG_AVAILABLE -or "$sigAgrees" -ne $IFACE_SIG_AGREES) {
      Write-Output ('  [DRIFT ] the eight trees resolve ' + $sigAvailable + ' cross-file targets and ' +
                    $sigAgrees + ' of their arities agree, pinned ' + $IFACE_SIG_AVAILABLE + ' / ' + $IFACE_SIG_AGREES + '.')
      $drift++
    } else {
      Write-Output ('  [MATCH ] the eight trees resolve ' + $sigAvailable + ' cross-file targets and ' +
                    $sigAgrees + ' of their arities agree')
    }
    # 0616. THE SPLIT OF THE UNVERIFIED CALL SITES, over the seven corpora and
    # over the eight trees.
    #
    # TWO PINS, because the README publishes two numbers: the seven corpora on
    # their own, and this repository's own source on its own. AND THE FIVE
    # REASONS ARE PINNED TOGETHER, because a count of one reason with no count
    # of the others is a number about nothing -- and because the whole point of
    # this increment is that the remainder is MOSTLY a reason the old sentence
    # never named.
    $splitCorpora = 'sig-unknown=' + $splitSigUnknown +
                    '|not-callable=' + $splitNotCallable +
                    '|unresolved=' + $splitUnresolved +
                    '|method=' + $splitMethod +
                    '|dotdot=' + $splitDotDot +
                    '|not-verified=' + $splitNotVerified
    if ($splitCorpora -ne $UNVERIFIED_SPLIT_CORPORA) {
      Write-Output ('  [DRIFT ] the seven corpora split the remainder as ' + $splitCorpora)
      Write-Output ('      pinned : ' + $UNVERIFIED_SPLIT_CORPORA)
      $drift++
    } else {
      Write-Output ('  [MATCH ] the seven corpora split the remainder as ' + $splitCorpora)
    }
    # AND THE EIGHT-TREE SPLIT, which is the corpora plus this repository's own
    # source -- the half the self-scan stage measured.
    $splitEight = ''
    if ([string]::IsNullOrWhiteSpace($script:selfSplit)) {
      Write-Output '  [DRIFT ] the own-source half of the split was not measured by the self-scan stage.'
      $drift++
    } else {
      $selfParts = @{}
      foreach ($p in ($script:selfSplit -split '\|')) {
        $kv = $p -split '='
        $selfParts[$kv[0]] = [int]$kv[1]
      }
      $splitEight = 'sig-unknown=' + ($splitSigUnknown + $selfParts['sig-unknown']) +
                    '|not-callable=' + ($splitNotCallable + $selfParts['not-callable']) +
                    '|unresolved=' + ($splitUnresolved + $selfParts['unresolved']) +
                    '|method=' + ($splitMethod + $selfParts['method']) +
                    '|dotdot=' + ($splitDotDot + $selfParts['dotdot']) +
                    '|not-verified=' + ($splitNotVerified + $selfParts['not-verified'])
      if ($splitEight -ne $UNVERIFIED_SPLIT_EIGHT) {
        Write-Output ('  [DRIFT ] the eight trees split the remainder as ' + $splitEight)
        Write-Output ('      pinned : ' + $UNVERIFIED_SPLIT_EIGHT)
        $drift++
      } else {
        Write-Output ('  [MATCH ] the eight trees split the remainder as ' + $splitEight)
      }
    }
    # 0604. THE DECK'S p.57 QUESTION, over the eight trees.
    #
    # THREE NUMBERS, AND THE THIRD IS THE POINT. `declared` is how many methods
    # the eight trees declare for the forty built-in types, `covered` is how
    # many of those the hand-written table holds, and `missing` is how many it
    # does not -- the FALSE-POSITIVE direction, and the one that hurts.
    #
    # AND THEY ARE PINNED TOGETHER, because `missing` without `declared` is a
    # number about nothing: a table that covered nothing would report the same
    # 57 missing.
    if ("$surfDeclared" -ne $SURFACE_DECLARED -or "$surfCovered" -ne $SURFACE_COVERED -or "$surfMissing" -ne $SURFACE_MISSING) {
      Write-Output ('  [DRIFT ] the eight trees declare ' + $surfDeclared + ' methods of the modelled types, the table covers ' +
                    $surfCovered + ' and misses ' + $surfMissing + ', pinned ' + $SURFACE_DECLARED + ' / ' +
                    $SURFACE_COVERED + ' / ' + $SURFACE_MISSING + '.')
      $drift++
    } else {
      Write-Output ('  [MATCH ] the eight trees declare ' + $surfDeclared + ' methods of the modelled types, the table covers ' +
                    $surfCovered + ' and misses ' + $surfMissing)
    }
    if ($drift -eq 0) { return }
    if ($AllowCorpusDrift) { Write-Output '  (-AllowCorpusDrift: drift reported, not failed)'; return }
    Write-Output ("  {0} corpus/corpora drifted from the pinned baseline." -f $drift)
    $script:stageOk = $false
  }
  if (-not $script:lastOk) { $failed += 'corpus' }
}

# --- 6b  the per-function census, and the CONTROL for it -----------------------
# The census is pinned because it was NOT pinned once, and the cost of that is
# written in NARRATIVE.md: the 0.4.31 README claimed the per-function view had
# been measured "across the pinned corpora" and that the inventory was empty
# but for two findings, and the census that produced those two covered SIX
# corpora. The seventh carries more findings than all six put together. A
# published number that is not gated is a number that can go missing silently.
# 0702. THE PER-FUNCTION CENSUS PIN MOVED, and it moved because THIS RELEASE'S
# OWN SOURCE moved -- not because the corpus moved and not because the toolchain
# moved.
#
# MEASURED, same corpus (`moonbitlang/core` 0.1.20261126+3c0520448), same
# toolchain (`moon version` on this machine: `moon 0.1.20261126 (ccd306a
# 2026-11-26)` -- the re-gate of the newer core ran on a COPY, so the local
# toolchain did NOT move), analyzer built from this tree:
#
#     the census             47 -> 39
#     family C               6 -> 0     `==` between two arrays
#     family D               4 -> 2     `+` the operator table does not have
#     every other family     unchanged
#     the demoted set        16 -> 16    unchanged
#
# THE EIGHT THAT LEFT ARE THE ONES TWO INCREMENTS MADE READABLE. 0664 taught
# the operator table that TWO LISTS ARE COMPARABLE (`src/types/types.mbt`, the
# `OpEq` arm: `list_eq`), so `==` between two arrays is no longer "unsupported
# operand types" -- family C is empty, and its row is KEPT, so that a `==` the
# table cannot read again is caught rather than reported as something the
# census could not classify. 0665 gave the CHARACTER LITERAL its own node
# (`Tok.TChar` / `EKind.EChar`), and the behavioural lens abstracts it to
# `AAny` (`src/interp/interp.mbt`), so `Int + Char` is no longer "no method
# matching +(int, str)".
#
# THEY WERE FALSE POSITIVES, and that is settled with the COMPILER, not with an
# opinion: on a one-file program that writes `a == b` over two `Array[Int]` and
# `c + 'z'`, `moon check --target all` exits 0 (the compiler accepts both) and
# the analyzer's per-function view reports `actionable=0` -- no `unsupported
# operand types for '=='` and no `no method matching +(`.
#
# WHAT IS LEFT OF FAMILY D IS MEASURED, not guessed: the two remaining sites are
# `no method matching +(Struct, Struct)` and `no method matching +(List, List)`.
$PERFN = [ordered]@{
  'moui'            = '0'
  'moonbit_labeler' = '1'
  'moonbit_image'   = '0'
  'async'           = '0'
  'proton'          = '0'
  'proton_contract' = '0'
  'moonbit_core'    = '38'
}
# 0542. WAS 37, and the nine that left it were the `MSA-015` false positives
# that 0532 named and did not fix. The census's own last line says it: every
# actionable finding and every demoted finding now lands in a NAMED family, and
# the UNCLASSIFIED bucket that held those nine is empty.
# 0570. THE TOTAL MOVED, 51 -> 47, and it is the same kind of move as 0532's:
# findings that were FALSE LEFT THE COUNT. The core corpus carried 50 and now
# carries 46; the four that left are one `parameter 'allow_missing' may not be
# used` (a catch arm's guard whose read the analyzer could not see) and two
# `unreachable code` (both downstream of a hex float the lexer could not read),
# and the corpus itself changed under them -- the re-pin to
# `moonbitlang/core 0.1.20261105+65efd5b93` replaced a corpus the toolchain
# cannot type-check with one it can.
# 0702. AND THE TOTAL MOVED WITH IT, 47 -> 39, because the total is the sum of
# the table above and the table above moved. It is the SAME kind of move as
# 0570's (51 -> 47): findings that were FALSE left the count, and nothing was
# added.
$PERFN_TOTAL = '39'
# 0508. THE DEMOTED SET, pinned beside the actionable one for the same reason.
# A finding the analyzer does not stand behind is rendered `notice:` and leaves
# the actionable count -- and a set of findings that leaves the census is a set
# that can go missing silently. These 22 are the low-confidence ones, and they
# are the population the false-positive families A/B/F/L track.
#
# 0555. THE DEMOTED SET MOVED, and the pin moved with it: 21 -> 22, and
# moonbit_core 19 -> 20. It did not move because this increment ADDED a
# finding. It moved because the increment REMOVED AN OVER-PRUNING: the `if`
# join used to drop the fall-through path, so a value assigned inside a branch
# read as the value on EVERY path, an alternative branch started from the
# then-branch's state, and a condition built on that state could fold to a
# known FALSE and prune a branch that is reachable. The one site that comes
# back is `moonbit_core`'s `math/scalbn.mbt:51` -- a hex-float exponent the
# lexer does not read (family A). NARRATIVE.md, 0555, has the measurement and
# the two controls.
$PERFN_DEMOTED = [ordered]@{
  'moui'            = '0'
  'moonbit_labeler' = '0'
  'moonbit_image'   = '0'
  'async'           = '0'
  'proton'          = '0'
  'proton_contract' = '0'
  'moonbit_core'    = '16'
}
# 0570. THE DEMOTED SET SHRANK, 22 -> 17, and every one of the five that left
# was a false positive that the analyzer no longer stands behind: twelve hex
# floats the lexer could not read (the `p1023` / `p` / `p54` exponent parts),
# two `undefined variable 'p54'`, one `undefined variable 'strconv'` and two
# `undefined variable 'utf8'` -- the last three are a PACKAGE PATH read as a
# division and a name. The two that proton had are gone because the corpus
# under it changed: the re-pin replaced a core the toolchain could not
# type-check with one it can, and the demoted findings came with it.
#
# 0673. THE PIN WAS STALE BEFORE THIS INCREMENT TOUCHED IT, AND THE MEASUREMENT
# THAT SAYS SO IS AN A/B. The stage said:
#
#     [DRIFT ] moonbit_core  actionable pinned 38, actual 38; demoted pinned 16, actual 18
#     FAIL: demoted total 18, pinned 16.
#
# MEASURED ON TWO TREES, not derived: the PUBLISHED 0.7.2's own wasm build
# (444b909, which already carries 0675) returns demoted=18, and this tree
# (0675 + 0673) returns demoted=18 as well. So 0673's share is ZERO and the pin
# had already moved with 0675 -- the published 0.7.2 was red against its own
# tree on this stage too, and nothing said so because that release never ran
# the per-function census.
#
# WHAT THE 18 ARE, by family: B (a BigInt literal's `N` suffix read as a name)
# 8, and L 10 -- eight documented `#doc(hidden)` `io` `new_uninitialized` sites
# plus two `lexbuf` calls naming a `#alias(from_fn)` of the constructor, which
# the interface index does not bind. Every one carries the confidence `low`.
# The actionable half did not move (38 in both trees, total 39), and the
# control's 13 files are the files carrying an ACTIONABLE finding, so
# `$CONTROL_N` is untouched (control re-run: 13 of 13, GATE OK).
#
# 0679. THE PIN MOVED BACK, 18 -> 16, AND THE A/B SAYS WHY IT HAD BEEN 18.
# Measured on the 0.7.4 tree: `moonbit_core` actionable=38, demoted=16, every
# one low-confidence -- family B 8 and family L 8 (the eight documented
# `#doc(hidden)` `io` sites: `@io.Utf8TextView::new_uninitialized` four,
# `@io.Utf8Writer::new_uninitialized` two, `@io.Utf8Reader::new_uninitialized`
# two), and NO lexbuf member. The two `@lexbuf.Lexbuf::from_fn` /
# `@lexbuf.AsyncLexbuf::from_fn` notices that made the L family ten in 0.7.3's
# record DO NOT APPEAR in a scan that is given the interface index.
#
# THE A/B, run over six commits with `--extern-iface-dir` pointing at THIS
# repo's `.repos` (the same index the census uses): 444b909 (published 0.7.2),
# 5d12066 (the 0.7.3-line commit that set 18), fb843db (0676), b425d33 (0677),
# c0cf541 (0678) and fb29ce6 (0.7.4) ALL return actionable=38 demoted=16. So
# the drift is NOT this release's and not any commit's: it is the ENVIRONMENT
# the number was taken in. Run the SAME 0.7.4 wasm over the SAME core corpus
# with `--extern-iface-dir` OMITTED and it returns demoted=18, actionable=37,
# and the two lexbuf notices come back verbatim (`async_read_line_test.mbt:21`
# and `read_line_test.mbt:48`, low-confidence UndefinedName). A worktree A/B
# carries no `.repos` of its own, so a run from a worktree's root is the
# no-index run. That is how 18 was recorded; the interface index the census
# actually passes resolves the two lexbuf aliases and the count is 16.
#
# THE MODULE VIEW DID NOT MOVE AND SETTLES THE MIX-UP: with the index, module
# view on core = demoted 15 (same as it was) and actionable 22 (same), and the
# overlap with this view is 8 sites (same). Module view WITHOUT the index is
# also 15, but its members are different -- so 15 cannot tell the two apart
# while 16/18 can.
$PERFN_DEMOTED_TOTAL = '16'
# THE POSITIVE CONTROL'S FILE COUNT, pinned here for the same reason the census
# total is: it is a corpus number, and the corpus numbers live in ONE place.
# `_verify/check_readme_links.ps1` DERIVES the README's expectation from this
# table rather than writing the number down a second time -- 0502 moved four
# corpus numbers at once and the README kept publishing the old ones, because
# the gate's literals were a second copy of the fact and nothing compared the
# two copies.
# 0508 MOVED THIS PIN: the demotion took four files out of the actionable set --
# they carried a low-confidence finding and nothing the analyzer stands behind --
# so the control's file count is 16 and not 20.
# 0570. THE PIN MOVED AGAIN, 18 -> 17, and the two files that left are the two
# the fixes emptied: `async/fs/file.mbt` (the catch arm's guard) and
# `math/trig.mbt` (two `unreachable code` findings that were downstream of a
# hex float the lexer could not read). The control itself changed shape with
# the corpus: the OLD pin could not be type-checked by this toolchain at all,
# so the control read 0 of 18 files and the stage had been RED since 0.4.43.
# 0702. AND THE CONTROL'S FILE COUNT MOVED, 17 -> 13, because the control counts
# the files that CARRY AN ACTIONABLE FINDING, and eight findings left the corpus
# with four of its files. The control itself did not change: the corpus is still
# CLEAN (`moon check --target all` on a copy of it: exit 0, zero errors), and the
# positive control still reads every file it touches -- 13 of 13 today.
$CONTROL_N = '13'

if ($failed.Count -eq 0) {
  $CS = Join-Path $root '_verify\census_perfunction.ps1'
  if (-not (Test-Path $CS)) {
    Write-Output ''
    Write-Output 'MISSING: _verify\census_perfunction.ps1'
    $failed += 'perfunction-census'
  } else {
    Stage 'per-function census vs pinned baseline' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $CS 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      $total = ''
      $perCorpus = ''
      $demotedTotal = ''
      $demotedCorpus = ''
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '^PER-FUNCTION CENSUS actionable = (\d+)') { $total = $Matches[1] }
        elseif ($ln -match '^PER-FUNCTION CENSUS demoted = (\d+)') { $demotedTotal = $Matches[1] }
        elseif ($ln -match '^\s+per corpus: (.+)$') { $perCorpus = $Matches[1] }
        elseif ($ln -match '^\s+demoted per corpus: (.+)$') { $demotedCorpus = $Matches[1] }
        elseif ($ln -match '^\s+(\S+)\s+actionable=(\d+)\s+demoted=(\d+)\s+files=') {
          $name = $Matches[1]
          $n = [int]$Matches[2]
          $dn = [int]$Matches[3]
          $want = [int]$PERFN[$name]
          $wantD = [int]$PERFN_DEMOTED[$name]
          if ($n -eq $want -and $dn -eq $wantD) {
            Write-Output ("  [MATCH ] {0,-16} actionable {1}  demoted {2}" -f $name, $n, $dn)
          } else {
            Write-Output ("  [DRIFT ] {0,-16} actionable pinned {1}, actual {2}; demoted pinned {3}, actual {4}" -f $name, $want, $n, $wantD, $dn)
            $script:stageOk = $false
          }
        }
      }
      if ($total -eq '') { Write-Output '  FAIL: the census printed no total.'; $script:stageOk = $false }
      elseif ($total -ne $PERFN_TOTAL) { Write-Output ("  FAIL: total {0}, pinned {1}." -f $total, $PERFN_TOTAL); $script:stageOk = $false }
      else { Write-Output ("  TOTAL {0}   ({1})" -f $total, $perCorpus) }
      if ($demotedTotal -eq '') { Write-Output '  FAIL: the census printed no demoted total.'; $script:stageOk = $false }
      elseif ($demotedTotal -ne $PERFN_DEMOTED_TOTAL) { Write-Output ("  FAIL: demoted total {0}, pinned {1}." -f $demotedTotal, $PERFN_DEMOTED_TOTAL); $script:stageOk = $false }
      else { Write-Output ("  DEMOTED {0}   ({1})" -f $demotedTotal, $demotedCorpus) }
      if ($code -ne 0) { Write-Output '  FAIL: the census script exited non-zero (an UNCLASSIFIED finding).'; $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'perfunction-census' }
  }
}

if ($failed.Count -eq 0) {
  $PC = Join-Path $root '_verify\control_perfunction_census.ps1'
  if (-not (Test-Path $PC)) {
    Write-Output ''
    Write-Output 'MISSING: _verify\control_perfunction_census.ps1'
    $failed += 'perfunction-control'
  } else {
    Stage 'per-function census control (the files are READ by moon check)' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $PC 2>&1 | Out-String
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      foreach ($ln in ($o -split "`r?`n")) {
        if ($ln -match '^(GATE OK|GATE FAILED|read by moon check|BASELINE FAILED|RESTORE FAILED|  NOT READ)') { Write-Output ('  ' + $ln.Trim()) }
        if ($ln -match '^read by moon check: (\d+) of (\d+)') {
          # THE PINNED FILE COUNT. The control proves that every file carrying a
          # finding is READ by `moon check`; the COUNT of those files is a
          # corpus number like any other, so it is pinned here and the README
          # gate derives its expectation from this table.
          if ([int]$Matches[1] -ne [int]$Matches[2]) {
            Write-Output ('  FAIL: the control read ' + $Matches[1] + ' of ' + $Matches[2] + ' files.')
            $script:stageOk = $false
          }
          if ([int]$Matches[1] -ne [int]$CONTROL_N) {
            Write-Output ('  [DRIFT ] the control read ' + $Matches[1] + ' files, pinned ' + $CONTROL_N + '.')
            $script:stageOk = $false
          } else {
            Write-Output ('  [MATCH ] the control read ' + $CONTROL_N + ' files, all of them.')
          }
        }
      }
      if ($code -ne 0) { $script:stageOk = $false }
    }
    if (-not $script:lastOk) { $failed += 'perfunction-control' }
  }
}

# --- 7b  the behavior lens, measured against its OWN header --------------------
# The DIRECTION 2 block in NARRATIVE.md publishes a table of how many findings on
# each pinned corpus carry the `behavior` lens, and the table used to be a COMMENT in a
# script that NOTHING ran. A comment rots in the direction that looks like a pass, and
# this one rotted twice: it still carried the Oct-17 numbers while the analyzer that
# produces them had moved on. Nothing caught it because there was no moment at which
# the claim and the measurement could disagree.
#
# Now they can. `_verify/dir2_behavior_reach.ps1` READS ITS OWN HEADER and fails if
# what it measured differs from what the header claims, and this stage is what makes
# that run on every release instead of on the day somebody remembers to run it.
#
# It costs seven corpus scans, so it sits here -- after the mutation gates, where the
# tree is restored, and next to the stages that also read the corpora.
$D2 = Join-Path $root '_verify\dir2_behavior_reach.ps1'
if (-not (Test-Path $D2)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\dir2_behavior_reach.ps1'
  $failed += 'dir2-behavior'
} else {
  Stage 'the behavior lens: measured against its own header' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $D2 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(GATE OK|GATE FAILED|FAIL:|the header agrees|MEASURED:)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'dir2-behavior' }
}

# --- 8  what the region suppression hides -------------------------------------
# The README publishes this number, and the number describes a MECHANISM rather
# than a corpus -- so the stage that measures it is a stage that switches the
# mechanism off, rebuilds the analyzer, scans the eight trees, and puts the
# source back. The restore is proven by SHA256 inside the script, and the
# script REFUSES TO START if it finds the source already patched, so an
# interrupted run cannot be mistaken for a clean tree.
$MSO = Join-Path $root '_verify\measure_suppression_off.ps1'
if (-not (Test-Path $MSO)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\measure_suppression_off.ps1'
  $failed += 'suppression-off'
} else {
  Stage 'the region suppression: what it hides, measured and pinned' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $MSO 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|restored|matches the pin|pinned:|UnusedLocal=|TOTAL)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'suppression-off' }
}

# --- 9  the reach of the `raise?` construct ------------------------------------
# 0.4.35 published "162 return-position sites in 31 files", and that number was
# measured by an ad-hoc grep whose RULE WAS NOT RECORDED, so it could not be
# reproduced: re-measured with a recorded rule it is 188 sites in 33 files, and
# with a type pattern that admits no comma in a generic it is 173 in 31. The
# FILE count matched and the SITE count did not, which is the worst shape a
# published figure can have -- a reader cannot tell which rule produced it.
#
# So the rule now lives in a file, the figure is pinned, and the pin is checked
# on every release gate. The stage also measures the OTHER SIX CORPORA and this
# analyzer's own source, because "the reach is confined to core" is a claim
# too, and a claim that is never measured is a claim that is never checked.
$MRQ = Join-Path $root '_verify\measure_0503_reach.ps1'
if (-not (Test-Path $MRQ)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\measure_0503_reach.ps1'
  $failed += 'raiseq-reach'
} else {
  Stage 'the reach of the `raise?` construct, measured and pinned' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $MRQ 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|control ok|core:|the other six|matches the pin)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'raiseq-reach' }
}
# --- the 0505 stage -------------------------------------------------------------
# 0505 is a PLAN, and a plan whose premises are written down from memory is a plan
# that will be built on a premise that stopped being true while nobody was looking.
# This stage runs the settle that MEASURES every premise: the cross-file call that
# is silently unchecked, the family roster, the CLI surface, and the numbers the
# 0505 section of the narrative quotes.
#
# It is here for the same reason the reach measurement is here: the 0505 section
# ships in the narrative, the narrative ships in the package, and a published number
# that nothing checks can go missing silently. The settle's row D1 reads those
# numbers back out of the narrative and fails if any of them disagrees with the
# measurement, so the narrative and the measurement cannot drift apart.
#
# AND THIS BLOCK IS HERE BECAUSE THE FIRST VERSION OF IT WAS SILENTLY SKIPPED, which
# is worth recording rather than quietly fixing. The block that wrote this file
# expanded the shell variable that names the settle script, so the path was never
# assigned; `Test-Path $MSQ` was then called with a NULL path, and PowerShell treats
# that as a PARAMETER-BINDING error inside the `if` CONDITION. A failed condition
# skips the WHOLE `if` -- neither the branch nor the else -- the script carries on,
# and the gate printed RELEASE GATE PASSED with this stage MISSING from the summary.
#
# That is the worst shape a gate failure can take: not a red stage, but an ABSENT
# one, under a verdict that says everything is fine. So the fix is the one this
# repository already uses everywhere else -- the precondition is checked, the stage
# is NAMED, and the summary is checked for the stage by name. A stage that does not
# appear in the summary IS a failure, and the check below says so.
$MSQ = Join-Path $root '_verify\settle_0505_finding_quality.ps1'
if (-not (Test-Path -LiteralPath $MSQ -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\settle_0505_finding_quality.ps1'
  $failed += 'finding-quality'
} else {
  Stage 'the premises of the 0505 porting plan, measured' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $MSQ 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(MISMATCH|MISSING|GATE OK|ABORT)' -or $ln -match '^\s+(A6|A6b|A6ctl|B1|B2|B4|C1|C3)\s') {
        Write-Output ('  ' + $ln.Trim())
      }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'finding-quality' }
  # THE STAGE MUST APPEAR IN THE SUMMARY. This is the check that would have caught
  # the version above, and it is here because "the gate passed" and "the gate ran
  # what it says it ran" are different claims and only the second one is worth
  # anything.
  $stageName = 'the premises of the 0505 porting plan, measured'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'finding-quality'
  }
}
# --- the 0506 stage -------------------------------------------------------------
# 0506 is the NOTICE FLOOD, and it changed the SHAPE of what a scan renders, so
# the thing to pin is not a number but a RULE: a notice is printed one per line
# only when it can hide a finding, and every other notice is counted by shape in
# one table.
#
# The settle's row N3 is the sharp control for that rule -- the SAME "if
# expression" message, printed inside a function and aggregated at module top
# level -- and row N9 is the corpus measurement the README quotes. Both ship in
# the narrative and in the README, and a published number that nothing checks can
# go missing silently.
#
# The stage carries the same guard the 0505 stage carries, for the same reason:
# the stage must APPEAR in the summary. "The gate passed" and "the gate ran what
# it says it ran" are different claims, and only the second one is worth
# anything.
$MNF = Join-Path $root '_verify\settle_0506_notice_flood.ps1'
if (-not (Test-Path -LiteralPath $MNF -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\settle_0506_notice_flood.ps1'
  $failed += 'notice-flood'
} else {
  Stage 'the notice flood: which notices deserve a line, measured' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $MNF 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(MISMATCH|MISSING|GATE OK|ABORT)' -or $ln -match '^\s+N\d+\s') {
        Write-Output ('  ' + $ln.Trim())
      }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'notice-flood' }
  $stageName = 'the notice flood: which notices deserve a line, measured'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'notice-flood'
  }
}
# --- the 0507 stage -------------------------------------------------------------
# 0507 is the THREE TRANSFERS from bandit: the confidence axis, the stable
# family ids and the checked profile, and the `nosec` with its stale-
# suppression warning. It changed what the analyzer SAYS about a finding, and
# NOT which findings it makes -- so the corpus pins moved in exactly one
# field (`unchecked`) and in nothing else.
#
# The settle's rows are the MEASUREMENTS of the three transfers: the
# confidence each situation produces, the profile's two rules, and the
# `nosec`'s four behaviours. They ship in the narrative and in the README, and
# a published number that nothing checks can go missing silently.
#
# The stage carries the same guard the 0505 and 0506 stages carry, for the same
# reason: the stage must APPEAR in the summary. "The gate passed" and "the
# gate ran what it says it ran" are different claims, and only the second one
# is worth anything.
$MTR = Join-Path $root '_verify\settle_0507_bandit_transfers.ps1'
if (-not (Test-Path -LiteralPath $MTR -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\settle_0507_bandit_transfers.ps1'
  $failed += 'bandit-transfers'
} else {
  Stage 'the three bandit transfers: measured, not asserted' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $MTR 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(MISMATCH|MISSING|GATE OK|ABORT)' -or $ln -match '^\s+T\d+\s') {
        Write-Output ('  ' + $ln.Trim())
      }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'bandit-transfers' }
  $stageName = 'the three bandit transfers: measured, not asserted'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'bandit-transfers'
  }
}
# --- the 0508 stage -------------------------------------------------------------
# 0508 is THE CONFIDENCE DEMOTION: the axis that shipped in 0507 is ACTED on for
# the first time. A finding the analyzer does not stand behind is rendered
# `notice:` and is counted in `notices` rather than in `actionable` -- and it is
# NOT hidden: it keeps its family, its stable id, its confidence and its line on
# the reader's screen.
#
# The settle's rows are the MEASUREMENTS of the demotion, on the real scanner:
# the label, the counts, the two kinds of notice, and the split that PRINTS a
# demoted finding while AGGREGATING a scope limit.
$MDT = Join-Path $root '_verify\settle_0508_confidence_demotion.ps1'
if (-not (Test-Path -LiteralPath $MDT -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\settle_0508_confidence_demotion.ps1'
  $failed += 'confidence-demotion'
} else {
  Stage 'the confidence demotion: measured, not asserted' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $MDT 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(MISMATCH|MISSING|GATE OK|ABORT)' -or $ln -match '^\s+D\d+\s') {
        Write-Output ('  ' + $ln.Trim())
      }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'confidence-demotion' }
  $stageName = 'the confidence demotion: measured, not asserted'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'confidence-demotion'
  }
}

# --- the 0640 stage ------------------------------------------------------------
# 0640 IS THE `let` PATTERN ANNOTATION. The parser read a type annotation on a
# plain binding for a long time, and the three PATTERN paths -- the tuple, the
# struct and the constructor -- went straight from the pattern to `expect(TAssign)`,
# so a `let (a, b) : (Int, Int) = p` ended its file. The cost was not a missing
# finding: it was a file the analyzer could not READ, which is a silence, and a
# silence makes a parameter look unread while the code that reads it sits two
# lines further down.
#
# The settle MEASURES the shapes against the toolchain: two controls, the tuple,
# the constructor, the struct, the corpus's own line, and a refutable pattern that
# is RECORDED rather than predicted, because the parser is type-blind and
# exhaustiveness is `infer`'s question.
#
# 0641 LEFT THIS PROOF UNWIRED -- it was on disk and referenced by nothing but the
# CHANGELOG, which is rule 39's exact defect: a proof nobody runs is a comment.
# So it is wired here, with the house's four parts: the precondition is checked,
# the stage is NAMED, the failure is appended to `$failed`, and the stage must
# APPEAR in the summary by name.
$S0640 = Join-Path $root '_verify\settle_0640_let_pattern_annotation.ps1'
if (-not (Test-Path -LiteralPath $S0640 -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\settle_0640_let_pattern_annotation.ps1'
  $failed += 'let-pattern-annotation'
} else {
  Stage 'the let pattern annotation: the three paths that never asked, measured' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $S0640 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(GATE OK|ABORT|MISMATCH|ACCEPT|REJECT)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'let-pattern-annotation' }
  $stageName = 'the let pattern annotation: the three paths that never asked, measured'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'let-pattern-annotation'
  }
}

# --- the 0642 stage ------------------------------------------------------------
# 0642 IS THE VERDICT OF A CHAINED VERIFICATION. A compound command that prints
# each stage's exit code and lets the PROCESS exit code be the last native
# command's reports the LAST stage's verdict while looking like a verdict about
# all of them -- and it reports SUCCESS when the first stage is red and the last
# one is green.
#
# The settle holds the CLASS in the tree: every child-gate invocation in `_verify`
# has to take its exit code before the next child process overwrites it, an
# exception is allowed only with a mechanism that is FOUND IN THE FILE, and the
# negative control copies a real site, strips its capture, and requires the
# detector to SEE the copy. A check that has never been seen to fail is a
# comment, so the control is not optional.
$S0642 = Join-Path $root '_verify\settle_0642_exit_code_aggregation.ps1'
if (-not (Test-Path -LiteralPath $S0642 -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\settle_0642_exit_code_aggregation.ps1'
  $failed += 'exit-code-aggregation'
} else {
  Stage 'the exit code of a chained check: every stage, not the last one, measured' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $S0642 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    # 0646. KEEP THE WHOLE TRANSCRIPT, the way `Run-Gate` keeps a gate's. The
    # filter below is for READING, not for evidence.
    $logDir = Join-Path $root '_verify\_gatelogs'
    if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir | Out-Null }
    [System.IO.File]::WriteAllText((Join-Path $logDir 'settle_0642_exit_code_aggregation.log'), $o, (New-Object System.Text.UTF8Encoding($false)))
    #
    # 0646. AND THE FILTER MUST KEEP THE LINE THAT NAMES THE SITE.
    #
    # MEASURED on the third full run of this gate: the settle printed
    #
    #     FAIL: 1 site(s) take no exit code and have NO stated mechanism:
    #         mutate_lib_selftest.ps1:305  $o = & powershell ... -File $g
    #
    # and the run's log carried the FIRST of those two lines and NOT the second.
    # The filter kept the verdicts and dropped the naming, so the stage said
    # that a site was at fault and did not say WHICH one -- a red row with no
    # culprit in it, read by whoever has to fix it. The pattern `\.ps1:\d+` is
    # what a naming line looks like, and the filter now keeps it.
    $printed = @()
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(GATE OK|ABORT|FAIL|OK:|RECORDED|invocation site|\.ps1:\d+)') {
        $printed += $ln.Trim()
        Write-Output ('  ' + $ln.Trim())
      }
    }
    # THE CONTROL. A filter that keeps the verdicts and drops the naming turns
    # a red row into a red row with no culprit in it, and that is exactly what
    # it did. The check below is against the REAL output of the settle, so it
    # fails if the filter is ever narrowed again -- and it is not a check that
    # can be satisfied by the filter itself.
    $named = @($printed | Where-Object { $_ -match '\.ps1:\d+' })
    if ($named.Count -eq 0) {
      Write-Output '  FAIL: the exit-code stage printed no line that NAMES a site (file.ps1:NNN).'
      Write-Output '      A verdict without the site it names is a verdict without a culprit.'
      Write-Output '      The whole transcript is in _verify\_gatelogs\settle_0642_exit_code_aggregation.log.'
      $script:stageOk = $false
    } else {
      Write-Output ('  the filter kept ' + $named.Count + ' line(s) that name a site.')
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'exit-code-aggregation' }
  $stageName = 'the exit code of a chained check: every stage, not the last one, measured'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'exit-code-aggregation'
  }
}

# --- the 0670 stage ------------------------------------------------------------
# 0670. THE LOOKAHEAD MUST NOT LEAVE THE INTERPOLATION, AND THE DIRECTORY COUNT
# MUST NOT COUNT A DIRECTORY THAT IS NOT THERE.
#
# The 2026-12-10 WorkBuddy round found a false positive that only a NEW corpus
# project could expose: moonbit_BurpSuiteProfessional `message/url.mbt:128,175`
# binds `encoded_key` and reads it INSIDE a string interpolation, and the
# analyzer reported it as an unused local -- twice, in one file.
#
# The root cause is in the lexer.  The two lookaheads -- "is this a lambda
# head?" and "is this an argument label?" -- ask their questions of the RAW
# CHARACTERS after the name, and at three places the cursor had already left
# the interpolation, so a `=` in string content was read as an argument label
# and the name was dropped.  A name that is really a READ looked unread.
#
# The settle asks the TOOLCHAIN about every shape -- it is the oracle -- and
# then asks the ANALYZER about the same shapes, because "the compiler accepts
# it" and "the analyzer agrees" are different claims.  Every row has a control
# beside it, and the controls are the rows that carry the weight.
#
# The stage carries the same guard the 0505 / 0506 / 0642 stages carry, for the
# same reason: the stage must APPEAR in the summary, and both READMEs must
# name it -- a stage that runs and is not named is a stage a reader cannot
# find.
$S0670 = Join-Path $root '_verify\settle_0670_interp_label_lookahead.ps1'
if (-not (Test-Path -LiteralPath $S0670 -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\settle_0670_interp_label_lookahead.ps1'
  $failed += 'interp-lookahead'
} else {
  Stage 'the interpolation lookahead and the directory count, measured against the toolchain' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $S0670 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(MISMATCH|MISSING|GATE OK|ABORT)' -or $ln -match '^\s+[AB]\d+\s') {
        Write-Output ('  ' + $ln.Trim())
      }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'interp-lookahead' }
  $stageName = 'the interpolation lookahead and the directory count, measured against the toolchain'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'interp-lookahead'
  }
}

# --- the 0671 stage ------------------------------------------------------------
# 0671. THE CONTRACT MUST NAME EVERY SYMBOL THE ARTIFACT ASKS FOR, AND A FLOOR
# THAT MOVES IS NOT A FLOOR.
#
# The 0.7.1 release gate found the artifact asking for two symbols the contract
# did not name -- `c_buffer/blit_from_c` and `c_buffer/length` -- and the
# direction is the one that DROPS USERS: the host has to supply a symbol the
# contract never promised. `check_host_requirements` found it; THIS stage is the
# SETTLE, and a settle has to measure on its own or it proves nothing about the
# gate it sits beside.
#
# The settle reads the wasm import section itself (its own LEB128 reader, not a
# copy of the gate's verdict), reads the contract the way the gate reads it,
# checks the floor against the core's own HISTORY, and re-hashes the published
# 0.7.0 bytes against the row the record now carries. Every row has a control
# beside it: A5 says the contract is ONE wider than the build (a mirror is a
# floor's opposite), and C1 says the row re-hashes (a row has to be TRUE, not
# merely PRESENT).
#
# The stage carries the same guard the 0505 / 0506 / 0642 / 0670 stages carry:
# the stage must APPEAR in the summary, and both READMEs must name it -- a
# stage that runs and is not named is a stage a reader cannot find.
$S0671 = Join-Path $root '_verify\settle_0671_host_contract.ps1'
if (-not (Test-Path -LiteralPath $S0671 -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\settle_0671_host_contract.ps1'
  $failed += 'host-contract'
} else {
  Stage 'the host contract, the symbols the artifact asks for, and a floor that did not move' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $S0671 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(MISMATCH|MISSING|GATE OK|ABORT)' -or $ln -match '^\s+[AB]\d+\s') {
        Write-Output ('  ' + $ln.Trim())
      }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'host-contract' }
  $stageName = 'the host contract, the symbols the artifact asks for, and a floor that did not move'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'host-contract'
  }
}

# --- the 0672 stage ------------------------------------------------------------
# 0672. A RE-MEASURED RECORD HAS TO RE-DERIVE FROM THE BYTES IT SUMMARISES.
#
# The live stage found the record naming a corpus the registry had moved past, and
# the remedy was a re-measurement -- which leaves the question this settle answers:
# is the new pin a READING of the new capture, or a transcription of the candidate
# line the gate printed? This stage reads the capture with its OWN readers -- its
# own SUMMARY parser, its own row walk, its own percentage arithmetic -- and
# requires every field of the pin to come back out of the bytes on disk.
#
# It also holds the two things this increment learned. The compiler's row is a
# SECOND measurement that the capture CANNOT contain -- the shape `(N warnings, M
# errors)` is printed by `moon check`, and `moon check` never ran inside the scan --
# so the settle requires the two pins to share no field name. And the sha256 written
# beside the pin must be the hash of the file that is actually committed, because
# the note this increment inherited was stale in exactly that way.
#
# The stage carries the same guard the 0505 / 0506 / 0642 / 0670 / 0671 stages
# carry: it must APPEAR in the summary exactly once, and both READMEs must name it.
$S0672 = Join-Path $root '_verify\settle_0672_lunaflow_remeasured.ps1'
if (-not (Test-Path -LiteralPath $S0672 -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\settle_0672_lunaflow_remeasured.ps1'
  $failed += 'scan-record-remeasured'
} else {
  Stage 'the published scan record, and the pin that has to re-derive from its own bytes' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $S0672 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(MISMATCH|MISSING|GATE OK|ABORT)' -or $ln -match '^\s+[ABC]\d+\s') {
        Write-Output ('  ' + $ln.Trim())
      }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'scan-record-remeasured' }
  $stageName = 'the published scan record, and the pin that has to re-derive from its own bytes'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'scan-record-remeasured'
  }
}

# --- the 0673 stage ------------------------------------------------------------
# 0673. A FILE THE ANALYSER CANNOT READ IS A FILE IT SAYS NOTHING ABOUT.
#
# The frontend read a `for` head as a NAME, or as a comma-separated LIST of names,
# and refused the parenthesised form `for (a, b) in pairs`.  `src/types/typegraph.mbt`
# had to be REWRITTEN to avoid the shape in the analyser's own source, because the
# self-scan read that file up to the `for` and no further -- and a file the analyser
# cannot read is a file it says NOTHING about: the report is not "this file has no
# findings", it is "this file was not analysed", and the two look the same to a reader.
#
# The settle asks the COMPILER first, because guessing what a construct MEANS from the
# corpus sites is how a reader ends up modelling a shape the toolchain refuses.  Every
# row has a control beside it, and the controls are the rows that carry the weight: a
# settle whose controls fail is measuring the fixture, and every claim below would then
# be evidence about nothing.  The sharp rows are not ACCEPT/REJECT rows -- "it compiles"
# says the shape is legal, not whether the tuple's two halves bind the two FIELDS of the
# element -- so the scope probes are programs that can only compile if the answer is a
# particular one.
#
# The stage carries the same guard the 0505 / 0506 / 0642 / 0670 / 0671 / 0672 stages
# carry: it must APPEAR in the summary exactly once, and both READMEs must name it.
$S0673 = Join-Path $root '_verify\settle_0673_tuple_for_binder.ps1'
if (-not (Test-Path -LiteralPath $S0673 -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\settle_0673_tuple_for_binder.ps1'
  $failed += 'tuple-for-binder'
} else {
  Stage 'the tuple-paren binder of a for head, measured against the toolchain' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $S0673 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(MISMATCH|MISSING|GATE OK|ABORT)' -or $ln -match '^\s*(ctl_|C\d+_)') {
        Write-Output ('  ' + $ln.Trim())
      }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'tuple-for-binder' }
  $stageName = 'the tuple-paren binder of a for head, measured against the toolchain'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'tuple-for-binder'
  }
}

# --- the 0675 stage ------------------------------------------------------------
# 0675. A SENTENCE THAT NAMES A FIX MUST BE CHECKED ON THE SHAPE THAT NEEDS IT.
#
# `FUnusedLocal` used to say one thing to three shapes, and two of them want the
# discard name. This stage reads the REAL scanner's output for each shape and
# requires the sentence to match, the OLD sentence to be gone where it named a
# defect the reader does not have, and the dead-`let` sentence to be BYTE
# IDENTICAL to 0.7.1 -- because five assertions pin it and the version number is
# a PATCH on the strength of it.
#
# It also measures the public surface the way `LOOP.md` rule 58 says a version
# number has to be measured: against the TAG. Every generated interface file must
# be byte-identical to the one v0.7.1 shipped; one that is not means a consumer
# could fail to compile and the increment is not the PATCH its version claims.
#
# The stage carries the same guard the 0505 / 0506 / 0642 / 0670 / 0671 / 0672
# stages carry: it must APPEAR in the summary exactly once, and both READMEs must
# name it.
$S0675 = Join-Path $root '_verify\settle_0675_unused_local_origin.ps1'
if (-not (Test-Path -LiteralPath $S0675 -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\settle_0675_unused_local_origin.ps1'
  $failed += 'unused-local-origin'
} else {
  Stage 'the three unused-local shapes, and the sentence each one gets' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $S0675 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(MISMATCH|MISSING|GATE OK|ABORT)' -or $ln -match '^\s+[A]\d+\s') {
        Write-Output ('  ' + $ln.Trim())
      }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'unused-local-origin' }
  $stageName = 'the three unused-local shapes, and the sentence each one gets'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'unused-local-origin'
  }
}

# --- the 0673 stage ------------------------------------------------------------
# 0673. A COVERAGE NUMBER THAT CANNOT SAY WHY IS HALF A NUMBER.
#
# `declined=` was one integer, and an integer adds a CAPABILITY GAP to a CORRECT
# REFUSAL -- two opposite facts about the analyzer, printed as one digit. This
# stage reads the real scanner's two lines and requires: the table's cells to add
# up to the total it prints, `gap + refuse` to do the same, the SSA-COST row and
# the SSA-DECLINE table to agree on `declined`, the rows to be in the ids' BYTES
# order (this toolchain's String comparison is not lexicographic -- see the 0673
# chapter), and the reason enum and its ids to be the same list (32 and 32, read
# out of `src/flow/ir.mbt` rather than trusted).
#
# AND IT REQUIRES THE PUBLISHED ZERO TO BE REACHABLE. MEASURED: on real code
# every cell is `gap` and `refuse` is 0. A zero that came from an arm nothing can
# reach would be an assertion nobody can check, so this stage makes the family
# FIRE on a fixture whose `break` has no loop around it.
#
# The stage carries the same guard the 0505 / 0506 / 0642 / 0670 / 0671 / 0672 /
# 0675 stages carry: it must APPEAR in the summary exactly once, and both READMEs
# must name it.
$S0673 = Join-Path $root '_verify\settle_0673_declined_reasons.ps1'
if (-not (Test-Path -LiteralPath $S0673 -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\settle_0673_declined_reasons.ps1'
  $failed += 'declined-reasons'
} else {
  Stage 'the reason table under the SSA cost, and the zero that must be reachable' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $S0673 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(MISMATCH|MISSING|GATE OK|ABORT)' -or $ln -match '^\s+[ABC]\d+\s') {
        Write-Output ('  ' + $ln.Trim())
      }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'declined-reasons' }
  $stageName = 'the reason table under the SSA cost, and the zero that must be reachable'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'declined-reasons'
  }
}

# --- the 0677 stage ------------------------------------------------------------
# 0677. THE GRAMMAR WAS STALE, AND THE COUNT COULD NOT BE READ.
#
# `moonbit_causalnex`'s QA ran the analyzer over 143 files and got 138 parsed
# and `unreliable=36`; the five files that stopped did so at two spellings the
# toolchain accepts and the reader did not -- `0..=n` (an inclusive range, like
# `0..<=n`) and `for (a, b) in xs` (a tuple-paren loop pattern). The QA's second
# finding was that the post-boundary findings were COUNTED in `unreliable` and
# listed nowhere, so it patched `..=` in a copy of the source to read past the
# boundary. 0677 fixes both: the two forms parse, and `--show-unreliable` lists
# the findings after the boundary under an `UNRELIABLE` header without moving a
# single count.
#
# The stage carries the same guard the 0505 / 0506 / 0642 / 0670 / 0671 / 0672 /
# 0673 / 0675 stages carry: it must APPEAR in the summary exactly once, and both
# READMEs must name it.
$S0677 = Join-Path $root '_verify\settle_0677_grammar_and_unreliable.ps1'
if (-not (Test-Path -LiteralPath $S0677 -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\settle_0677_grammar_and_unreliable.ps1'
  $failed += 'grammar-and-unreliable'
} else {
  Stage 'the inclusive range, the tuple loop, and the findings the boundary hid' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $S0677 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(MISMATCH|MISSING|GATE OK|ABORT)' -or $ln -match '^\s+(A|B)\d+\s') {
        Write-Output ('  ' + $ln.Trim())
      }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'grammar-and-unreliable' }
  $stageName = 'the inclusive range, the tuple loop, and the findings the boundary hid'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'grammar-and-unreliable'
  }
}

# --- the transfer-scope stage ------------------------------------------------
# 0514. THE OBJECTIVE WAS A DOCUMENT THAT IS NOT IN THIS REPOSITORY. The three
# transfers were built, gated and released, and nothing in the tree pointed at
# the requirements document that asked for them -- so an auditor working from a
# COPY of this repository, with no network and no parent directory, could see
# WHAT was built and not WHAT WAS ASKED FOR.
#
# This stage checks the SCOPE, and it checks it by RESOLVING it: the document is
# named, the three rows are quoted verbatim, and every implementation site the
# record names is checked against THIS tree -- the file exists, and the named
# line still carries the named symbol. A map of where the author THOUGHT the
# code was is not a map.
#
# It is offline, fast, and it costs nothing: no network, no registry, no
# compiler, no corpus.
$TSC = Join-Path $root '_verify\check_transfer_scope.ps1'
if (-not (Test-Path -LiteralPath $TSC -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\check_transfer_scope.ps1'
  $failed += 'transfer-scope'
} else {
  Stage 'the transfer scope: the requirements document, the three rows, and where they landed' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $TSC 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|SCOPE OK|SCOPE FAILED|ABORT)') {
        Write-Output ('  ' + $ln.Trim())
      }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'transfer-scope' }
  $stageName = 'the transfer scope: the requirements document, the three rows, and where they landed'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'transfer-scope'
  }
  Stage 'the transfer scope, shown to go red (its own self-test)' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $TSC -SelfTest 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(SELFTEST|CONTROL|FAIL|the defect|CAUGHT|MISSED|did not apply|did NOT catch)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'transfer-scope-selftest' }
}
# --- the release-freshness stage -----------------------------------------------
# 0626. THE PUBLISHED TOOL AND THE PUBLISHED DOCUMENTS DESCRIBE DIFFERENT
# ANALYZERS, AND NOTHING MEASURED THE GAP.
#
# The released artifact was cut at the tag `v0.5.0` (`e11da29`), and the FIRST
# commit that touched `src/` after that tag is increment 0613 -- the MSA-012 fix.
# `moon.mod` still says `version = "0.5.0"`, so `src/` has moved 25 files and
# 1838 lines under a version that is ALREADY on the registry.
#
# MEASURED, on this tree, the same flags, the two builds:
#
#   the RELEASED 0.5.0   files=280 notices=2128 calls 5611/1122/4489
#                         native-surface 1344     actionable=19
#   THIS TREE'S BUILD   files=280 notices=2128 calls 5611/1122/4489
#                         native-surface 1344     actionable=0
#
# Every number agrees except the one the documentation is proudest of. The
# false-positive pin measures the LOCAL build, so it is right about the tree and
# silent about the release; `publish.yml` checks `moon.mod` against the TAG, so
# it cannot publish a second 0.5.0 -- but nothing compared the published CLAIM
# with the published ARTIFACT. The two could disagree by construction.
#
# So the stage asks one question, OFFLINE: does the version in `moon.mod` still
# describe the source it names? And the answer has to be in the documents.
$RF = Join-Path $root '_verify\check_release_freshness.ps1'
if (-not (Test-Path -LiteralPath $RF -PathType Leaf)) {
  Write-Output ''
  Write-Output 'MISSING: _verify\check_release_freshness.ps1'
  $failed += 'release-freshness'
} else {
  Stage 'the release freshness: the version must still describe the source' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $RF 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(FAIL|FRESHNESS OK|ABORT)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'release-freshness' }
  $stageName = 'the release freshness: the version must still describe the source'
  $seen = @($script:results | Where-Object { $_.Stage -eq $stageName }).Count
  if ($seen -ne 1) {
    Write-Output ''
    Write-Output ('MISSING STAGE: "' + $stageName + '" ran ' + $seen + ' time(s); it must run once.')
    $failed += 'release-freshness'
  }
  Stage 'the release freshness, shown to go red (its own self-test)' {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $RF -SelfTest 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    foreach ($ln in ($o -split "`r?`n")) {
      if ($ln -match '(SELFTEST|CONTROL|FAIL|the defect|CAUGHT|MISSED|did not apply|did NOT catch)') { Write-Output ('  ' + $ln.Trim()) }
    }
    if ($code -ne 0) { $script:stageOk = $false }
  }
  if (-not $script:lastOk) { $failed += 'release-freshness-selftest' }
}
# --- verdict -----------------------------------------------------------------
Write-Output ''
Write-Output '=== stage summary ==='
$script:results | Format-Table -AutoSize | Out-String -Width 200 | Write-Output
Write-Output ''
if ($failed.Count -gt 0) {
  Write-Output ('RELEASE GATE FAILED: ' + ($failed -join ', '))
  Write-Output 'Nothing was published and no tag should be pushed.'
  exit 1
}
Write-Output 'RELEASE GATE PASSED.'
if ($SkipMutations) { Write-Output 'NOTE: the mutation gates were SKIPPED. This is not a release-grade run.' }
exit 0