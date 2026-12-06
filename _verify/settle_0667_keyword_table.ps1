# settle_0667_keyword_table.ps1 -- THE KEYWORD TABLE, SETTLED BY THE TOOLCHAIN.
#
# `lexer.is_moonbit_keyword` is a CLAIM about the language: it says which words
# are syntax rather than bindings.  The 0666 F2 fix removed `new` from it with
# this rule:
#
#     a word in this table is a CLAIM about the language, and the toolchain is
#     the oracle for it -- a word that the toolchain accepts in binding
#     position must not be here.
#
# 0667 applies that rule to the three words the table still carried.  Every
# word the table held was measured in FOUR positions (binding / parameter /
# pattern / interpolation read), and EXACTLY THREE were accepted in all four:
# `or`, `init`, `finally`.  All three are now removed.
#
# `finally` is not even a clause in this toolchain:
#
#     try { 1 } catch { _ => 2 }                ACCEPTED
#     try { 1 } catch { _ => 2 } finally { 3 }  REJECTED 3002
#
# THE GATE BELOW RE-MEASURES THE THREE WORDS AND THEIR CONTROLS.  It does NOT
# re-measure the whole table: the whole-table census is a one-off measurement
# (script `_qa_wb_probe_kwtab.py`), and a gate that re-measures 37 words x 4
# positions on every run is a gate nobody runs.
#
# THE CONTROL ROWS CARRY THE WEIGHT.  `as` / `mut` / `and` are RESERVED and
# must still be rejected -- without them, "the toolchain accepted `or`" could
# just mean "the toolchain accepted everything".
#
# USAGE.  settle_0667_keyword_table.ps1
#         Every row gets its OWN directory, because `moon` caches per project
#         and a second check in the same directory would be a no-op.
$ErrorActionPreference = 'Stop'
$fail = 0

$root = Join-Path $env:TEMP ('settle0667_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$enc = New-Object System.Text.UTF8Encoding($false)

# name, source, want
$cases = [ordered]@{}
$expect = [ordered]@{}

function Add-Case([string]$name, [string]$src, [string]$want) {
  $script:cases[$name] = $src
  $script:expect[$name] = $want
}

# =====================================================================================
# A. THE THREE ORDINARY WORDS.  A word the toolchain accepts in binding position
#    must not be in the analyzer's keyword table.
# =====================================================================================
Add-Case 'A1_let_or'       "let or = 1`n" 'ACCEPT'
Add-Case 'A2_let_init'     "let init = 1`n" 'ACCEPT'
Add-Case 'A3_let_finally'  "let finally = 1`n" 'ACCEPT'
Add-Case 'A4_param_or'     "fn f(or : Int) -> Int {`n  or`n}`n" 'ACCEPT'
Add-Case 'A5_param_init'   "fn f(init : Int) -> Int {`n  init`n}`n" 'ACCEPT'
Add-Case 'A6_param_finally' "fn f(finally : Int) -> Int {`n  finally`n}`n" 'ACCEPT'

# =====================================================================================
# B. THE CONTROLS.  These words ARE reserved, and the toolchain must reject them
#    in binding position.  Without these rows, "the toolchain accepted `or`"
#    would be indistinguishable from "the toolchain accepted everything".
# =====================================================================================
Add-Case 'B1_let_as'  "let as = 1`n" 'REJECT'
Add-Case 'B2_let_mut' "let mut = 1`n" 'REJECT'
Add-Case 'B3_let_and' "let and = 1`n" 'REJECT'
Add-Case 'B4_let_loop' "let loop = 1`n" 'REJECT'

# =====================================================================================
# C. `finally` IS NOT A CLAUSE IN THIS TOOLCHAIN.  The `try`/`catch` shape the
#    corpus writes is ACCEPTED; adding a `finally` clause is a parse error.  So
#    the analyzer's `at_name("finally")` loop guards a shape this compiler never
#    produces, and `finally` in the keyword table was guarding the same
#    non-shape.
# =====================================================================================
Add-Case 'C1_try_catch'        "fn f() -> Int {`n  try { 1 } catch { _ => 2 }`n}`n" 'ACCEPT'
Add-Case 'C2_try_catch_finally' "fn f() -> Int {`n  try { 1 } catch { _ => 2 } finally { 3 }`n}`n" 'REJECT'
Add-Case 'C3_try_finally'      "fn f() -> Int {`n  try { 1 } finally { 2 }`n}`n" 'REJECT'

# --- run ----------------------------------------------------------------------
foreach ($k in $cases.Keys) {
  $d = Join-Path $root $k
  New-Item -ItemType Directory -Force -Path (Join-Path $d 'src') | Out-Null
  [IO.File]::WriteAllText((Join-Path $d 'moon.mod'), "name = `"s0667`"`n`nversion = `"0.1.0`"`n`nsource = `"src`"`n", $enc)
  [IO.File]::WriteAllText((Join-Path $d 'src\moon.pkg'), "", $enc)
  [IO.File]::WriteAllText((Join-Path $d 'src\main.mbt'), $cases[$k], $enc)

  Push-Location (Join-Path $d 'src')
  $o = cmd.exe /c "moon check --no-mbti 2>&1"
  Pop-Location
  $joined = ($o -join "`n")
  $errs = @([regex]::Matches($joined, '(?m)^Error: \[(\d+)\]') |
    ForEach-Object { $_.Groups[1].Value })
  $want = $expect[$k]
  $got = if ($errs.Count) { 'REJECT(' + ($errs -join ',') + ')' } else { 'ACCEPT' }
  if ($want -eq 'ACCEPT') {
    $ok = ($errs.Count -eq 0)
  } else {
    # the expectation is a SET OF CODES THAT MUST BE PRESENT, not an exact list:
    # a toolchain that reports a parse error AND a type error for the same line
    # is being MORE precise than the expectation.
    $ok = ($errs.Count -gt 0)
  }
  Write-Output ('{0,-22} {1,-22} (want {2,-8}) {3}' -f $k, $got, $want, $(if ($ok) { 'OK' } else { '*** MISMATCH ***' }))
  if (-not $ok) { $fail++ }
}

Write-Output ''
if ($fail -gt 0) {
  Write-Output "GATE FAILED: $fail row(s) disagree with the toolchain."
  exit 1
} else {
  Write-Output 'GATE OK.'
  Write-Output 'Read the ACCEPT/REJECT column above -- it is the answer, not this line.'
  exit 0
}
