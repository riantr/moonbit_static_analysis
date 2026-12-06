# settle_0668_keyword_positions.ps1 -- THE KEYWORD TABLE IS READ AT FOUR SITES,
# AND 0667 MEASURED TWO OF THEM.
#
# `lexer.is_moonbit_keyword` is consulted in production code in exactly four
# places:
#
#   S1  lexer.flush_interp_name      -- "is this a name to RESOLVE?"
#   S2  parser.pattern_binding_at   -- "does this name BIND in a pattern?"
#   S3  parser.rest_binding_at      -- "does this name BIND as `.. rest`?"
#   S4  parser.is_binding_head_name -- "does this `is` head BIND?"
#
# The 0667 census measured FOUR SHAPES -- `let <w>`, `fn f(<w> : Int)`,
# `Some(<w>)` in a match, and `\{<w>}` in an interpolation -- and two of those
# shapes map onto NO SITE (the `let` and the parameter paths never consult the
# table).  So the census covered S1 and S2, and left S3 and S4 unmeasured --
# while 0667 CHANGED the table those two sites read.
#
# This gate measures the three removed words AT THE POSITIONS, with the
# toolchain as the oracle, one shape per file:
#
#   S2  match o { Some(<w>) => <w> }          -- the pattern binds it
#   S3  match a { [x, .. <w>] => { let _ = <w>; x } }  -- the REST binds it
#   S4  if o is <w> { let _ = <w>; 1 }        -- the `is` head binds it
#   S4  if o is Some(<w>) { <w> }             -- and the same with a constructor
#
# THE CONTROL ROWS CARRY THE WEIGHT.  `vv` is an ordinary name and must be
# accepted in every position; `as` is RESERVED and must be rejected in every
# position.  Without them, "the toolchain accepted `or`" could just mean "the
# toolchain accepted everything".
#
# USAGE.  settle_0668_keyword_positions.ps1
#         Every row gets its OWN directory, because `moon` caches per project
#         and a second check in the same directory would be a no-op.
$ErrorActionPreference = 'Stop'
$fail = 0

$root = Join-Path $env:TEMP ('settle0668_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$enc = New-Object System.Text.UTF8Encoding($false)

# name, source, want
$cases = [ordered]@{}
$expect = [ordered]@{}

function Add-Case([string]$name, [string]$src, [string]$want) {
  $script:cases[$name] = $src
  $script:expect[$name] = $want
}

# =====================================================================================
# S2. THE PATTERN.  `Some(<w>)` binds `<w>`, and the toolchain accepts the three
#    words 0667 removed -- which is why they must not be in the table.
# =====================================================================================
Add-Case 'A1_match_or'      "fn f(o : Option[Int]) -> Int {`n  match o {`n    Some(or) => or`n    _ => 0`n  }`n}`n" 'ACCEPT'
Add-Case 'A2_match_init'    "fn f(o : Option[Int]) -> Int {`n  match o {`n    Some(init) => init`n    _ => 0`n  }`n}`n" 'ACCEPT'
Add-Case 'A3_match_finally' "fn f(o : Option[Int]) -> Int {`n  match o {`n    Some(finally) => finally`n    _ => 0`n  }`n}`n" 'ACCEPT'
Add-Case 'A4_match_vv'      "fn f(o : Option[Int]) -> Int {`n  match o {`n    Some(vv) => vv`n    _ => 0`n  }`n}`n" 'ACCEPT'
Add-Case 'A5_match_as'      "fn f(o : Option[Int]) -> Int {`n  match o {`n    Some(as) => as`n    _ => 0`n  }`n}`n" '3002'

# =====================================================================================
# S3. THE REST.  `.. <w>` binds `<w>`.  The rest is an `ArrayView` -- an abstract
#    type -- so it cannot be indexed; `let _ = <w>` is the use that proves the
#    name bound without asking anything of the type.
# =====================================================================================
Add-Case 'B1_rest_or'      "fn f(a : Array[Int]) -> Int {`n  match a {`n    [x, .. or] => {`n      let _ = or`n      x`n    }`n    _ => 0`n  }`n}`n" 'ACCEPT'
Add-Case 'B2_rest_init'    "fn f(a : Array[Int]) -> Int {`n  match a {`n    [x, .. init] => {`n      let _ = init`n      x`n    }`n    _ => 0`n  }`n}`n" 'ACCEPT'
Add-Case 'B3_rest_finally' "fn f(a : Array[Int]) -> Int {`n  match a {`n    [x, .. finally] => {`n      let _ = finally`n      x`n    }`n    _ => 0`n  }`n}`n" 'ACCEPT'
Add-Case 'B4_rest_vv'      "fn f(a : Array[Int]) -> Int {`n  match a {`n    [x, .. vv] => {`n      let _ = vv`n      x`n    }`n    _ => 0`n  }`n}`n" 'ACCEPT'
Add-Case 'B5_rest_as'      "fn f(a : Array[Int]) -> Int {`n  match a {`n    [x, .. as] => {`n      let _ = as`n      x`n    }`n    _ => 0`n  }`n}`n" '3002'

# =====================================================================================
# S4. THE `is` HEAD.  A lowercase head binds the scrutinee's value; with a
#    constructor, the name inside the constructor binds.
# =====================================================================================
Add-Case 'C1_is_or'      "fn f(o : Option[Int]) -> Int {`n  if o is or {`n    let _ = or`n    1`n  } else {`n    0`n  }`n}`n" 'ACCEPT'
Add-Case 'C2_is_init'    "fn f(o : Option[Int]) -> Int {`n  if o is init {`n    let _ = init`n    1`n  } else {`n    0`n  }`n}`n" 'ACCEPT'
Add-Case 'C3_is_finally' "fn f(o : Option[Int]) -> Int {`n  if o is finally {`n    let _ = finally`n    1`n  } else {`n    0`n  }`n}`n" 'ACCEPT'
Add-Case 'C4_is_vv'      "fn f(o : Option[Int]) -> Int {`n  if o is vv {`n    let _ = vv`n    1`n  } else {`n    0`n  }`n}`n" 'ACCEPT'
Add-Case 'C5_is_as'      "fn f(o : Option[Int]) -> Int {`n  if o is as {`n    let _ = as`n    1`n  } else {`n    0`n  }`n}`n" '3002'
Add-Case 'C6_is_some_or'      "fn f(o : Option[Int]) -> Int {`n  if o is Some(or) {`n    or`n  } else {`n    0`n  }`n}`n" 'ACCEPT'
Add-Case 'C7_is_some_vv'      "fn f(o : Option[Int]) -> Int {`n  if o is Some(vv) {`n    vv`n  } else {`n    0`n  }`n}`n" 'ACCEPT'
Add-Case 'C8_is_some_as'      "fn f(o : Option[Int]) -> Int {`n  if o is Some(as) {`n    as`n  } else {`n    0`n  }`n}`n" '3002'

# --- run ----------------------------------------------------------------------
foreach ($k in $cases.Keys) {
  $d = Join-Path $root $k
  New-Item -ItemType Directory -Force -Path (Join-Path $d 'src') | Out-Null
  [IO.File]::WriteAllText((Join-Path $d 'moon.mod'), "name = `"s0668`"`n`nversion = `"0.1.0`"`n`nsource = `"src`"`n", $enc)
  [IO.File]::WriteAllText((Join-Path $d 'src\moon.pkg'), "", $enc)
  [IO.File]::WriteAllText((Join-Path $d 'src\main.mbt'), $cases[$k], $enc)

  Push-Location (Join-Path $d 'src')
  $o = cmd.exe /c "moon check --no-mbti 2>&1"
  Pop-Location
  $joined = ($o -join "`n")
  $errs = @([regex]::Matches($joined, '(?m)^Error: \[(\d+)\]') |
    ForEach-Object { $_.Groups[1].Value })
  $want = $expect[$k]
  if ($want -eq 'ACCEPT') {
    $got = if ($errs.Count) { 'REJECT(' + ($errs -join ',') + ')' } else { 'ACCEPT' }
    $ok = ($errs.Count -eq 0)
  } else {
    # the expectation is a SET OF CODES THAT MUST BE PRESENT, not an exact list:
    # a toolchain that reports a parse error AND a type error for the same line
    # is being MORE precise than the expectation.
    $got = if ($errs.Count) { 'REJECT(' + ($errs -join ',') + ')' } else { 'ACCEPT' }
    $ok = ($errs -contains $want)
  }
  Write-Output ('{0,-18} {1,-22} (want {2,-8}) {3}' -f $k, $got, $want, $(if ($ok) { 'OK' } else { '*** MISMATCH ***' }))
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
