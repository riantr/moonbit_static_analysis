# 0677 settle: THE GRAMMAR WAS STALE, AND THE COUNT COULD NOT BE READ.
#
# WHAT THIS IS. `moonbit_causalnex`'s QA ran the analyzer over 143 files and got
# 138 parsed and `unreliable=36`. The five files that stopped did so at two
# spellings the toolchain accepts and the lexer and parser did not:
#
#   `for j in 0..=i {`             -- `..=` is an inclusive range, like `..<=`
#                                     (moon 0.1.20261207: `0..=n` 0 errors,
#                                     `0..<=n` 0 errors, `0..n` 3801, `0..=<n`
#                                     4108/3002 -- measured in a toolchain probe)
#   `for (name, kind) in iter {`   -- a tuple-paren loop pattern
#
# and the QA's second finding was that the findings AFTER the boundary were
# counted in `unreliable` and listed NOWHERE: `--show-notices` printed notices,
# not them, so the QA patched `..=` in a copy of the source to read past the
# boundary. 0677 fixes both: the two forms parse, and `--show-unreliable` lists
# the post-boundary findings under an `UNRELIABLE` header -- without moving a
# single count.
#
# ROW A -- THE GRAMMAR, on the real scanner. The causalnex shapes parse: one
#   file, `parsed=1`, `unreliable=0`, no PARTIAL and no NOTPARSE line. The
#   inclusive-range notice still fires for `..=` AND for `..<=`, and NOT for
#   `..<` -- two occurrences over the fixture, not three and not one. And the
#   tuple pattern BINDS its names: the fixture's unread `y` is reported as a
#   destructured element, which a silently skipped pattern could not produce.
#
# ROW B -- `--show-unreliable`, on a fixture with a real parse failure. Default
#   mode prints PARTIAL and the boundary's count and NO finding after it; under
#   the flag the PARTIAL line says they are listed below, the `UNRELIABLE`
#   header's count IS the PARTIAL line's number, the finding lines are the
#   post-boundary ones, the SUMMARY line is byte-identical, the per-file cap
#   still applies, and a clean file prints no `UNRELIABLE` line at all.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File _verify\settle_0677_grammar_and_unreliable.ps1

$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$wasm = Join-Path $root '_build\wasm\debug\build\moonbit_static_analysis.wasm'
$moonrun = 'C:\Users\31379\.moon\bin\moonrun.exe'
$enc = New-Object System.Text.UTF8Encoding($false)

if (-not (Test-Path -LiteralPath $wasm)) {
  Write-Output 'ABORT: build first -- moon build --target wasm'
  exit 1
}
if (-not (Test-Path -LiteralPath $moonrun)) {
  Write-Output ('ABORT: moonrun is not there: ' + $moonrun)
  exit 1
}

$fail = 0
$rows = 0

function Say-OK {
  param([string]$Row, [string]$Verdict, [string]$Detail)
  $script:rows++
  Write-Output ('  {0,-10} {1,-9} {2}' -f $Row, $Verdict, $Detail)
}

function Say-Bad {
  param([string]$Row, [string]$Want, [string]$Got, [string]$Detail)
  $script:rows++
  $script:fail++
  Write-Output ('  {0,-10} {1,-9} {2}' -f $Row, 'MISMATCH', $Detail)
  Write-Output ('      want {0}; got {1}' -f $Want, $Got)
}

# ---------------------------------------------------------------------------
# Run the scanner over ONE fixture directory and return its stdout.
#
# The fixture lives outside this tree: the scan reads `.repos/` and `_build/`
# from the current directory, and a fixture left inside the repository would
# become part of the corpus the other pins measure.
# ---------------------------------------------------------------------------
function Invoke-Scan {
  param([string]$Name, [string]$Source, [string[]]$Flags = @())
  $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('p0677_' + $Name)
  if (Test-Path -LiteralPath $dir) {
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
  }
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $dir 'probe.mbt'), $Source, $enc)
  Push-Location $dir
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  $all = @('--no-auto-fetch-deps') + $Flags
  $out = & $moonrun $wasm '.' @all 2>$null | Out-String
  $code = $LASTEXITCODE
  $ErrorActionPreference = $prev
  Pop-Location
  return @{ Text = $out; Code = $code }
}

function Get-FindingLines {
  param([string]$Text)
  $n = 0
  foreach ($ln in ($Text -split "`r?`n")) {
    if ($ln -match '^\d+:\d+ - ') { $n++ }
  }
  return $n
}

# ---------------------------------------------------------------------------
# A1. THE CAUSALNEX SHAPES PARSE. `0..=n` and `0..<=n` and a tuple-paren `for`
#     in one file. Before 0677 this file stopped at the first `for j in 0..=n`:
#     `expected method name after '..'`, PARTIAL read up to line 3, and the rest
#     of the file was counted in `unreliable` and never shown.
# ---------------------------------------------------------------------------
$srcA = @'
pub fn sum_ranges(n : Int) -> Int {
  let mut acc = 0
  for j in 0..=n {
    acc = acc + j
  }
  for k in 0..<=n {
    acc = acc + k
  }
  for m in 0..<n {
    acc = acc + m
  }
  acc
}

pub fn tuple_loop(pairs : Array[(Int, Int)]) -> Int {
  let mut acc = 0
  for (a, b) in pairs {
    acc = acc + a + b
  }
  acc
}

pub fn tuple_unused(pairs : Array[(Int, Int)]) -> Int {
  let mut acc = 0
  for (x, y) in pairs {
    acc = acc + x
  }
  acc
}
'@
$rA = Invoke-Scan -Name 'grammar' -Source ($srcA + "`n") -Flags @('--show-notices')
$sumA = [regex]::Match($rA.Text, '(?m)^SUMMARY\t([^\n]*)$').Groups[1].Value
$parsedA = [regex]::Match($sumA, 'parsed=(\d+)').Groups[1].Value
$filesA = [regex]::Match($sumA, 'files=(\d+)').Groups[1].Value
$unrelA = [regex]::Match($sumA, 'unreliable=(\d+)').Groups[1].Value
if ($filesA -eq '1' -and $parsedA -eq '1' -and $unrelA -eq '0' -and
    $rA.Text -notmatch '(?m)^(PARTIAL|NOTPARSE)\t') {
  Say-OK 'A1 shapes' 'OK' 'the causalnex shapes parse: files=1 parsed=1 unreliable=0, no PARTIAL, no NOTPARSE'
} else {
  Say-Bad 'A1 shapes' 'files=1 parsed=1 unreliable=0, no PARTIAL/NOTPARSE' $sumA 'the causalnex shapes'
}

# ---------------------------------------------------------------------------
# A2. THE INCLUSIVE-RANGE NOTICE: `..=` and `..<=` both get it, `..<` does not.
#     A `..=` that parsed but was silently treated as exclusive would make the
#     Boolean bound wrong; the notice is the thing that says it was read and not
#     analysed. Two lines for two inclusive loops, never three.
# ---------------------------------------------------------------------------
$nInc = ([regex]::Matches($rA.Text, 'inclusive range end is outside the analyzed subset')).Count
if ($nInc -eq 2) {
  Say-OK 'A2 notice' 'OK' 'the inclusive-range notice fires twice: for `..=` and for `..<=`, and not for `..<`'
} else {
  Say-Bad 'A2 notice' '2 inclusive-range notices' $nInc 'inclusive range notices'
}

# ---------------------------------------------------------------------------
# A3. THE TUPLE PATTERN BINDS ITS NAMES. The control for A1: a pattern that was
#     accepted and then DROPPED would bind nothing, and the unread `y` would
#     never be reported. The finding is a destructured element -- the sentence
#     0675 gave that shape -- so the name came through the pattern.
# ---------------------------------------------------------------------------
$actA = [regex]::Match($sumA, 'actionable=(\d+)').Groups[1].Value
if ($actA -eq '1' -and $rA.Text -match "destructured element 'y' is never read") {
  Say-OK 'A3 binds' 'OK' 'the tuple pattern binds: actionable=1 and it is the destructured element ''y'' [one finding, not zero]'
} else {
  Say-Bad 'A3 binds' "actionable=1 and destructured element 'y'" $sumA 'the tuple pattern''s bindings'
}

# ---------------------------------------------------------------------------
# B. `--show-unreliable`. A file that parses a function, then fails on an
#    unbalanced paren, then has another function after it. The boundary is line
#    8; the post-boundary findings are the parse error itself (8:3) and the
#    unread parameter of the function after it (13:13).
# ---------------------------------------------------------------------------
$srcB = @'
pub fn ok(x : Int) -> Int {
  0
}

pub fn bad(a : Int) -> Int {
  let y = a
  let z = (1 + 2
  let unused_local = y
  let w = y + 1
  w
}

pub fn tail(q : Int) -> Int {
  0
}
'@
$rB0 = Invoke-Scan -Name 'partial_default' -Source ($srcB + "`n")
$rB1 = Invoke-Scan -Name 'partial_flag' -Source ($srcB + "`n") -Flags @('--show-unreliable')
$rB2 = Invoke-Scan -Name 'partial_cap' -Source ($srcB + "`n") -Flags @('--show-unreliable', '--findings-shown-per-file', '1')

$sumB0 = [regex]::Match($rB0.Text, '(?m)^SUMMARY\t([^\n]*)$').Groups[1].Value
$sumB1 = [regex]::Match($rB1.Text, '(?m)^SUMMARY\t([^\n]*)$').Groups[1].Value
$sumB2 = [regex]::Match($rB2.Text, '(?m)^SUMMARY\t([^\n]*)$').Groups[1].Value

# B1. DEFAULT: the count is on the PARTIAL line, the phrase is "not shown", and
#     no UNRELIABLE line exists (the default output did not move).
$partialB0 = [regex]::Match($rB0.Text, '(?m)^PARTIAL\t.*$').Value
$unrelLinesB0 = ([regex]::Matches($rB0.Text, '(?m)^UNRELIABLE\t')).Count
if ($partialB0 -match 'read up to line 8, 2 after it not shown' -and
    $unrelLinesB0 -eq 0 -and (Get-FindingLines $rB0.Text) -eq 1) {
  Say-OK 'B1 default' 'OK' 'default: PARTIAL says "2 after it not shown", no UNRELIABLE line, only the pre-boundary finding is printed'
} else {
  Say-Bad 'B1 default' 'not shown / no UNRELIABLE / 1 finding line' (($partialB0 -replace "`t", ' ') + ' | unrel=' + $unrelLinesB0 + ' | findings=' + (Get-FindingLines $rB0.Text)) 'default PARTIAL output'
}

# B2. THE FLAG: the PARTIAL line says the findings are listed below, the header
#     carries the same count, and the finding lines are the post-boundary ones.
$partialB1 = [regex]::Match($rB1.Text, '(?m)^PARTIAL\t.*$').Value
$unrelB1 = [regex]::Match($rB1.Text, '(?m)^UNRELIABLE\t([^\n]*)$').Value
$findB1 = Get-FindingLines $rB1.Text
$hasB1 = ($rB1.Text -match '8:3 - error: expected ''\)''' -and $rB1.Text -match '13:13 - warning: parameter ''q''')
if ($partialB1 -match 'read up to line 8, 2 after it listed below as UNRELIABLE' -and
    $unrelB1 -match '^UNRELIABLE\t\.mbt\tcount=2\tafter line 8:' -and
    $unrelB1.Contains('evidence about the reader, not about the code') -and
    $findB1 -eq 3 -and $hasB1) {
  Say-OK 'B2 flag' 'OK' 'with --show-unreliable: header count=2 after line 8, 2 post-boundary findings printed, 3 finding lines in all'
} else {
  Say-Bad 'B2 flag' 'header count=2 + 2 post-boundary findings' ($unrelB1 + ' | findings=' + $findB1 + ' | has=' + $hasB1) 'the UNRELIABLE listing'
}

# B3. THE FLAG CHANGES NO COUNT: the SUMMARY is byte-identical across default,
#     flag, and flag-with-cap.
if ($sumB0 -ne '' -and $sumB0 -eq $sumB1 -and $sumB1 -eq $sumB2) {
  Say-OK 'B3 counts' 'OK' ('the SUMMARY is byte-identical in all three modes: ' + ($sumB0 -replace '\t\(.*$', ''))
} else {
  Say-Bad 'B3 counts' 'one SUMMARY line in all three modes' ('default=' + $sumB0 + ' | flag=' + $sumB1 + ' | cap=' + $sumB2) 'SUMMARY stability'
}

# B4. THE CAP STILL APPLIES: one shown, one named as hidden.
$findB2 = Get-FindingLines $rB2.Text
if (([regex]::Matches($rB2.Text, '(?m)^UNRELIABLE\t')).Count -eq 1 -and
    $findB2 -eq 2 -and
    $rB2.Text.Contains('...  1 more unreliable after the boundary in this file')) {
  Say-OK 'B4 cap' 'OK' 'cap=1: the header, 1 post-boundary finding, and "...  1 more unreliable after the boundary in this file"'
} else {
  Say-Bad 'B4 cap' 'header + 1 finding + overflow sentence' ('findings=' + $findB2) 'the per-file cap'
}

# B5. THE COVERAGE CONTROL: a clean file prints no UNRELIABLE line under the
#     flag. A flag that fires everywhere says nothing about the boundary.
$srcC = "pub fn clean(x : Int) -> Int {`n  x`n}`n"
$rC = Invoke-Scan -Name 'clean_flag' -Source $srcC -Flags @('--show-unreliable')
$unrelC = ([regex]::Matches($rC.Text, '(?m)^UNRELIABLE\t')).Count
$sumC = [regex]::Match($rC.Text, '(?m)^SUMMARY\t([^\n]*)$').Groups[1].Value
if ($unrelC -eq 0 -and $sumC -match 'unreliable=0' -and ([regex]::Matches($rC.Text, '(?m)^CLEAN\t')).Count -eq 1) {
  Say-OK 'B5 clean' 'OK' 'a clean file under the flag prints CLEAN and no UNRELIABLE line'
} else {
  Say-Bad 'B5 clean' 'CLEAN, unreliable=0, no UNRELIABLE line' ('unrel=' + $unrelC + ' | ' + $sumC) 'the coverage control'
}

Write-Output ''
if ($fail -eq 0) {
  Write-Output ("GATE OK: " + $rows + " rows. `..=` and the tuple-paren loop parse on the real scanner (the causalnex shapes), the inclusive-range notice fires for both inclusive spellings and not for `..<`, the tuple pattern binds its names, and --show-unreliable lists the post-boundary findings under a header whose count is the PARTIAL line's number -- changing no SUMMARY number, still capped, and silent on a clean file.")
  exit 0
}
Write-Output ("GATE FAILED: " + $fail + " of " + $rows + " rows.")
exit 1
