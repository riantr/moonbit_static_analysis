# settle_0670_interp_label_lookahead.ps1 -- THE INTERPOLATION LOOKAHEAD, AND THE
# DIRECTORY COUNT.
#
# WHAT THIS SETTLES. Two things the 2026-12-10 WorkBuddy round found, and both
# are claims a reader can check:
#
#   1. The lexer's interpolation scanner asks two questions of the RAW
#      CHARACTERS that follow the name it just read: "is this a lambda head?"
#      and "is this an argument label?".  Both are questions about CODE, and
#      code only exists INSIDE the interpolation.  Three places flushed a
#      pending name with the cursor already PAST the end of the
#      interpolation, so a `=` in STRING CONTENT was read as an argument
#      label and the name was dropped -- a name that is really a READ looked
#      unread.
#
#   2. The `(dirs=N)` the IFACE line prints was the LENGTH of the list of
#      interface roots, so a root that cannot be found was counted anyway.
#      The analyzer's own rule -- "when the directory cannot be found,
#      nothing is indexed and nothing is said" -- says the count must not
#      mention it.
#
# THE TOOLCHAIN IS THE ORACLE, and Part A asks it about every shape.  Part B
# then asks the ANALYZER about the same shapes, because "the compiler accepts
# it" and "the analyzer agrees" are different claims.
#
# EVERY ROW HAS A CONTROL BESIDE IT, and the controls are the rows that carry
# the weight:
#
#   A2 is the control for A1.  A1 says the compiler does NOT warn about
#   `encoded_key`; A2 says the compiler DOES warn about a variable that is
#   really unused.  Without A2, A1 is a silence that means nothing.
#
#   B2 is the control for B1.  B1 says the analyzer reports no UnusedLocal on
#   the corpus shape; B2 says the analyzer DOES report UnusedLocal on a
#   genuinely unused binding.  Without B2, B1 is a tool that finds nothing.
#
#   A4 and A5 are the rows that say what the toolchain does with the two
#   nested-literal shapes: it REJECTS them (3002).  They cannot occur in
#   valid code, so the analyzer's rows about them are about the analyzer's
#   OWN consistency and not about anybody's tree -- and the settle says so
#   rather than pretending otherwise.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File _verify\settle_0670_interp_label_lookahead.ps1
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$wasm = Join-Path $root '_build\wasm\debug\build\moonbit_static_analysis.wasm'
$moonrun = 'C:\Users\31379\.moon\bin\moonrun.exe'
$moon = 'C:\Users\31379\.moon\bin\moon.exe'
$enc = New-Object System.Text.UTF8Encoding($false)

if (-not (Test-Path -LiteralPath $wasm)) {
  Write-Output 'ABORT: build first -- moon build --target wasm'
  exit 1
}
if (-not (Test-Path -LiteralPath $moonrun)) {
  Write-Output ('ABORT: moonrun is not there: ' + $moonrun)
  exit 1
}
if (-not (Test-Path -LiteralPath $moon)) {
  Write-Output ('ABORT: moon is not there: ' + $moon)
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

$work = Join-Path $env:TEMP ('msa0670_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $work | Out-Null

# ---------------------------------------------------------------- the shapes ---
# The corpus shape, verbatim in structure: moonbit_BurpSuiteProfessional
# `message/url.mbt:128,175`.
$SHAPES = [ordered]@{}
$SHAPES['s1_corpus_shape'] = @'
///|
pub fn s1(key : String, value : String) -> String {
  let encoded_key = key
  let new_pair = "\{encoded_key}=\{value}"
  new_pair
}
'@
$SHAPES['s2_unused_control'] = @'
///|
pub fn s2(key : String) -> String {
  let v = key
  "x"
}
'@
$SHAPES['s3_interp_then_arrow'] = @'
///|
pub fn s3(key : String) -> String {
  let v = key
  let s = "\{v}=>x"
  s
}
'@
$SHAPES['s4_nested_string'] = @'
///|
pub fn s4(key : String) -> String {
  let v = key
  let s = "\{v"=w"}"
  s
}
'@
$SHAPES['s5_nested_char'] = @'
///|
pub fn s5(key : String) -> String {
  let v = key
  let s = "\{v'='}"
  s
}
'@
$SHAPES['s6_labelled_arg'] = @'
///|
pub fn s6(n : Int) -> String {
  let s = "\{n.to_string(radix = 16)}"
  s
}
'@

# One project per shape, because `moon check` reads a whole package and a
# shape that collides with another one would be a shape nobody measured.
foreach ($k in $SHAPES.Keys) {
  $d = Join-Path $work $k
  New-Item -ItemType Directory -Force -Path $d | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $d 'moon.mod'), ("name = `"qa/shape_$k`"`n`nversion = `"0.1.0`"`n"), $enc)
  [System.IO.File]::WriteAllText((Join-Path $d 'moon.pkg'), "warnings = `"-implicit_impl_as_method`"`n", $enc)
  [System.IO.File]::WriteAllText((Join-Path $d ($k + '.mbt')), $SHAPES[$k], $enc)
}

# ---------------------------------------------------------------------------
Write-Output ''
Write-Output '=== 0670 settle, part A: the toolchain on every shape ==='

function Invoke-Check {
  param([string]$Dir)
  $o = Join-Path $env:TEMP ('msa0670_c_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.out')
  $e = Join-Path $env:TEMP ('msa0670_c_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.err')
  # `moon check <dir>` PARSES THE DIRECTORY AS A FILE AND PANICS, so the check
  # has to run with the package as the WORKING DIRECTORY.  That is the
  # 12-06 round's finding, and it is why this uses -WorkingDirectory.
  Start-Process -FilePath $moon -ArgumentList @('check', '--no-mbti') -WorkingDirectory $Dir `
    -RedirectStandardOutput $o -RedirectStandardError $e -NoNewWindow -Wait | Out-Null
  $txt = ([System.IO.File]::ReadAllText($o)) + ([System.IO.File]::ReadAllText($e))
  return $txt
}

# A1 THE CORPUS SHAPE IS ACCEPTED, AND THE COMPILER DOES NOT CALL THE
#    BINDING UNUSED.
$a1 = Invoke-Check (Join-Path $work 's1_corpus_shape')
if (($a1 -notmatch 'Error:') -and ($a1 -notmatch 'unused_value')) {
  Say-OK 'A1' 'the corpus shape: the toolchain takes it and says nothing about the binding'
} else {
  Say-Bad 'A1' 'accepted, with no unused-value warning' ($a1 -replace "`r?`n", ' | ') 'the toolchain must take the corpus shape'
}

# A2 THE CONTROL FOR A1.  The compiler CAN see an unused local, so A1's
#    silence is a verdict and not a gap in the compiler.
$a2 = Invoke-Check (Join-Path $work 's2_unused_control')
if ($a2 -match 'unused_value') {
  Say-OK 'A2' 'the control: the toolchain does warn about a binding that is really unused'
} else {
  Say-Bad 'A2' 'an unused_value warning' ($a2 -replace "`r?`n", ' | ') 'the oracle must be able to see an unused local'
}

# A3 THE ARROW AFTER THE INTERPOLATION IS ALSO ACCEPTED.  It is the second
#    shape the lookahead used to read as a lambda head.
$a3 = Invoke-Check (Join-Path $work 's3_interp_then_arrow')
if (($a3 -notmatch 'Error:') -and ($a3 -notmatch 'unused_value')) {
  Say-OK 'A3' 'the arrow shape: the toolchain takes it and says nothing about the binding'
} else {
  Say-Bad 'A3' 'accepted, with no unused-value warning' ($a3 -replace "`r?`n", ' | ') 'the toolchain must take the arrow shape'
}

# A4 AND A5 THE TWO NESTED-LITERAL SHAPES ARE REFUSED BY THE TOOLCHAIN.  They
#    cannot occur in valid code, so the analyzer's rows about them are about
#    the analyzer's OWN consistency -- and the settle records that instead of
#    pretending they are corpus shapes.
$a4 = Invoke-Check (Join-Path $work 's4_nested_string')
if ($a4 -match '3002') {
  Say-OK 'A4' 'the nested string shape: the toolchain refuses it (3002), so it is not a corpus shape'
} else {
  Say-Bad 'A4' 'a 3002 parse error' ($a4 -replace "`r?`n", ' | ') 'the toolchain must refuse the nested string shape'
}
$a5 = Invoke-Check (Join-Path $work 's5_nested_char')
if ($a5 -match '3002') {
  Say-OK 'A5' 'the nested character shape: the toolchain refuses it (3002), so it is not a corpus shape'
} else {
  Say-Bad 'A5' 'a 3002 parse error' ($a5 -replace "`r?`n", ' | ') 'the toolchain must refuse the nested character shape'
}

# A6 AND THE LABELLED ARGUMENT IS ACCEPTED, because the rule that drops a
#    label has to stay: `radix` names a PARAMETER, not a binding.
$a6 = Invoke-Check (Join-Path $work 's6_labelled_arg')
if (($a6 -notmatch 'Error:') -and ($a6 -notmatch 'no visible binding')) {
  Say-OK 'A6' 'the labelled argument: the toolchain takes it'
} else {
  Say-Bad 'A6' 'accepted' ($a6 -replace "`r?`n", ' | ') 'the toolchain must take the labelled argument'
}

# ---------------------------------------------------------------------------
Write-Output ''
Write-Output '=== 0670 settle, part B: the analyzer on the same shapes ==='

$fixture = Join-Path $work 'fixture'
New-Item -ItemType Directory -Force -Path $fixture | Out-Null
foreach ($k in @('s1_corpus_shape', 's2_unused_control', 's3_interp_then_arrow', 's6_labelled_arg')) {
  [System.IO.File]::WriteAllText((Join-Path $fixture ($k + '.mbt')), $SHAPES[$k], $enc)
}

function Invoke-Scan {
  param([string]$Dir, [string[]]$Extra)
  $o = Join-Path $env:TEMP ('msa0670_s_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.out')
  $e = Join-Path $env:TEMP ('msa0670_s_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.err')
  $argl = @($wasm, $Dir, '--no-auto-fetch-deps', '--findings-shown-per-file', '1000000')
  if ($Extra) { $argl = $argl + $Extra }
  Start-Process -FilePath $moonrun -ArgumentList $argl -RedirectStandardOutput $o `
    -RedirectStandardError $e -NoNewWindow -Wait | Out-Null
  return ([System.IO.File]::ReadAllText($o)) + ([System.IO.File]::ReadAllText($e))
}

function Get-Findings {
  param([string]$Text)
  $out = @()
  $cur = ''
  foreach ($l in ($Text -split "`r?`n")) {
    $f = $l -split "`t"
    if ($f[0] -eq 'FOUND' -or $f[0] -eq 'CLEAN' -or $f[0] -eq 'PARTIAL') { $cur = $f[-1]; continue }
    $m = [regex]::Match($l, '^\d+:\d+ - (error|warning|hint|notice): (.*) \(([A-Za-z]+)\) \[([a-z+\-]+), (MSA-\d{3}), (high|low|undecided)\]$')
    if ($m.Success) {
      $out += [pscustomobject]@{
        File = $cur; Label = $m.Groups[1].Value; Message = $m.Groups[2].Value
        Family = $m.Groups[3].Value; Confidence = $m.Groups[7].Value
      }
    }
  }
  return $out
}

$scan = Invoke-Scan -Dir $fixture
$fs = Get-Findings $scan

# B1 THE CORPUS SHAPE CARRIES NO UnusedLocal.  This is the defect the
#    WorkBuddy round found: moonbit_BurpSuiteProfessional `message/url.mbt`
#    was reported twice for `encoded_key`.
$b1 = @($fs | Where-Object { $_.File -like '*s1_corpus_shape.mbt' -and $_.Family -eq 'UnusedLocal' })
if ($b1.Count -eq 0) {
  Say-OK 'B1' 'the corpus shape: no UnusedLocal on a binding the toolchain says is used'
} else {
  Say-Bad 'B1' 'no UnusedLocal' ($b1.Count.ToString() + ' UnusedLocal finding(s)') 'a name read inside an interpolation is a read'
}

# B2 THE CONTROL FOR B1.  The analyzer DOES report an unused binding, so B1
#    is a verdict and not a tool that finds nothing.
$b2 = @($fs | Where-Object { $_.File -like '*s2_unused_control.mbt' -and $_.Family -eq 'UnusedLocal' })
if ($b2.Count -eq 1) {
  Say-OK 'B2' 'the control: the analyzer does report the binding that is really unused'
} else {
  Say-Bad 'B2' 'exactly one UnusedLocal' ($b2.Count.ToString() + ' UnusedLocal finding(s)') 'the analyzer must still find a really unused binding'
}

# B3 THE ARROW SHAPE, THE SECOND SHAPE THE LOOKAHEAD USED TO READ AS A LAMBDA
#    HEAD.
$b3 = @($fs | Where-Object { $_.File -like '*s3_interp_then_arrow.mbt' -and $_.Family -eq 'UnusedLocal' })
if ($b3.Count -eq 0) {
  Say-OK 'B3' 'the arrow shape: no UnusedLocal'
} else {
  Say-Bad 'B3' 'no UnusedLocal' ($b3.Count.ToString() + ' UnusedLocal finding(s)') 'the arrow after the interpolation is a character of the string'
}

# B4 AND THE RULE THAT DROPS A LABEL STILL DROPS IT.  `radix` names a
#    parameter; if it were resolved against the frame, the analyzer would
#    report an undefined name -- the false positive 0488 fixed.
$b4 = @($fs | Where-Object { $_.File -like '*s6_labelled_arg.mbt' -and $_.Family -eq 'UndefinedName' })
if ($b4.Count -eq 0) {
  Say-OK 'B4' 'the labelled argument: no undefined name (the label rule still holds)'
} else {
  Say-Bad 'B4' 'no UndefinedName' ($b4.Count.ToString() + ' UndefinedName finding(s)') 'a label is not a binding'
}

# B5 THE DIRECTORY COUNT.  A root that cannot be found must not be counted,
#    and the analyzer's own rule says so: "when the directory cannot be
#    found, nothing is indexed and nothing is said".
$missing = Join-Path $work 'no_such_directory'
$scan2 = Invoke-Scan -Dir $fixture -Extra @('--extern-iface-dir', $missing)
$im = [regex]::Match($scan2, '(?m)^IFACE\ttypes=(\d+)\tvalues=(\d+)\s+\(dirs=(\d+)\)')
if ($im.Success) {
  $dirs = [int]$im.Groups[3].Value
  # The target itself and the toolchain's core are the two that are read.
  if ($dirs -eq 2) {
    Say-OK 'B5' ('a directory that does not exist is not counted: dirs=' + $dirs)
  } else {
    Say-Bad 'B5' 'dirs=2' ('dirs=' + $dirs) 'the count must be the roots that were READ'
  }
} else {
  Say-Bad 'B5' 'an IFACE line' 'none' 'the scan printed no IFACE line, so the interface tree is unknown'
}

# B6 AND THE CONTROL FOR B5: with no extra directory at all, the count is
#    the same two.  A reader that thought the count were the length of the
#    command line would see 3 here and 2 there.
$scan3 = Invoke-Scan -Dir $fixture
$im3 = [regex]::Match($scan3, '(?m)^IFACE\ttypes=(\d+)\tvalues=(\d+)\s+\(dirs=(\d+)\)')
if ($im3.Success) {
  $dirs3 = [int]$im3.Groups[3].Value
  if ($dirs3 -eq 2) {
    Say-OK 'B6' ('the same two roots with no extra directory: dirs=' + $dirs3)
  } else {
    Say-Bad 'B6' 'dirs=2' ('dirs=' + $dirs3) 'the count must be the roots that were READ'
  }
} else {
  Say-Bad 'B6' 'an IFACE line' 'none' 'the scan printed no IFACE line, so the interface tree is unknown'
}

# ---------------------------------------------------------------------------
Write-Output ''
if ($fail -gt 0) {
  Write-Output ('ABORT: ' + $fail + ' of ' + $rows + ' row(s) did not match. The lookahead is not settled.')
  exit 1
}
Write-Output ('GATE OK: ' + $rows + ' rows. The lookahead may not leave the interpolation, and the directory count may not count a directory that is not there -- and both are measured against the toolchain, which is the oracle.')
exit 0
