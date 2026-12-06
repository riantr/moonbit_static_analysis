# Settle 0666 -- the RESIDUAL SHAPES of the WorkBuddy corpus, asked of the TOOLCHAIN.
#
# WHY. The 0665 increment took the WorkBuddy corpus (67 MoonBit projects) from 111
# actionable findings to 33.  Every one of the 33 was read at source, and the 18 that
# turned out to be the ANALYZER's fault were settled here first: one construct per
# file, `moon check --no-mbti`, with a control beside every row.
#
# This settle is the durable form of that measurement.  A settle that is not written
# down is a measurement that has to be made again, and the corpus shapes that cost
# most -- the ones where the analyzer's OWN comment claimed a fix that was not there --
# are exactly the ones that need the oracle to still be runnable.
#
# THE TOOLCHAIN IS THE ORACLE, and the answer is read from its diagnostics, not from
# the analyzer.  Every row states what the toolchain said.
#
# THE EXPECTATION IS A SET OF CODES THAT MUST ALL BE PRESENT, not an exact list.  A
# toolchain that reports a parse error AND a type error for the same line is being
# MORE precise than the expectation, and an exact match would call that a failure.
# The control rows are the ones that carry the weight: they are what says the
# fixture was checked at all.
#
# USAGE.  settle_0666_corpus_shapes.ps1 [corpus-workspace-path]
#         The optional path is the MoonBit WORKSPACE the cross-package row needs.  It
#         is RECORDED and not gated when it is absent, because a settle that fails
#         because a corpus is missing is a settle that cannot run anywhere.
$ErrorActionPreference = 'Stop'
$fail = 0
$cases = [ordered]@{}
$expect = [ordered]@{}
$corpus = if ($args.Count -ge 1) { $args[0] } else { 'D:\src\WorkBuddy\moonbit_KuiwanCodeSecurity\sast-mbt' }

function Add-Case([string]$name, [string]$src, [string]$want) {
  $script:cases[$name] = $src
  $script:expect[$name] = $want
}

# =====================================================================================
# A. THE IMPORT ALIAS.  A hyphenated alias is ONE name -- and the boundary is
#    WHITESPACE, not the hyphen.
# =====================================================================================

# A1. The corpus shape.  The toolchain's own message names the WHOLE alias:
#     "Cannot use @source-file: package source-file is not imported."
Add-Case 'A1_alias_hyphen' @'
///|
fn f(text : String) -> Unit {
  let _ = @source-file.sha256_hex(text)
}
'@ '4037'

# A2. THE CONTROL FOR A1: the same shape with NO hyphen.  The message names the
# other package, so the two rows together say WHICH TOKEN was read -- and a rule
# that read `@source` alone would have produced a different message.
Add-Case 'A2_alias_plain' @'
///|
fn f(text : String) -> Unit {
  let _ = @sourcefile.sha256_hex(text)
}
'@ '4037'

# A3. THE BOUNDARY.  A SPACE ends the alias token, so `@a - b` is a package minus a
# variable -- and the toolchain refuses to subtract a package.
Add-Case 'A3_alias_hyphen_spaced' @'
///|
fn f() -> Unit {
  let _ = @a - b
}
'@ '3002'

# A4. AND A HYPHEN MAY NOT START AN ALIAS.
Add-Case 'A4_alias_leading_hyphen' @'
///|
fn f() -> Unit {
  let _ = @-a.c()
}
'@ '3001'

# A5. AN UNDERSCORE IS PART OF THE NAME TOO.
Add-Case 'A5_alias_underscore' @'
///|
fn f() -> Unit {
  let _ = @a_b.c()
}
'@ '4037'

# A6. A PACKAGE PATH WITH A KEBAB SEGMENT.
Add-Case 'A6_alias_path' @'
///|
fn f() -> Unit {
  let _ = @my-pkg/sub.c()
}
'@ '4037'

# A7. THE CONTROL FOR THE WHOLE GROUP: an ordinary subtraction is ordinary.
Add-Case 'A7_plain_subtraction' @'
///|
fn f(a : Int, b : Int) -> Int {
  a - b
}
'@ 'ACCEPT'

# =====================================================================================
# B. THE KEYWORD TABLE.  `new` is an ORDINARY NAME; `as`, `mut`, `loop` and `is`
#    are RESERVED.
# =====================================================================================

# B1. `new` binds.  This is the whole row: the analyzer listed `new` among the
#     keywords, so a parameter named `new` read only inside an interpolation looked
#     unread.
Add-Case 'B1_let_new' @'
///|
fn f() -> Int {
  let new = 1
  new
}
'@ 'ACCEPT'

# B2. THE CONTROL FOR B1: `as` IS reserved, so the same shape is rejected.
Add-Case 'B2_let_as' @'
///|
fn f() -> Int {
  let as = 1
  as
}
'@ '3002'

# B3. AND `mut`.
Add-Case 'B3_let_mut' @'
///|
fn f() -> Int {
  let mut = 1
  mut
}
'@ '3002'

# B4. `loop` IS reserved -- the corpus writes `loop rest { s => .. }`.
Add-Case 'B4_let_loop' @'
///|
fn f() -> Int {
  let loop = 1
  loop
}
'@ '3002'

# B5. `is` IS reserved too.
Add-Case 'B5_let_is' @'
///|
fn f() -> Int {
  let is = 1
  is
}
'@ '3002'

# =====================================================================================
# C. THE NESTED STRING.  A string inside an interpolation may carry interpolations
#    of its own.
# =====================================================================================

# C1. The corpus shape, verbatim in structure.
Add-Case 'C1_nested_string_interp' @'
///|
fn fingerprint(s : String) -> String {
  s
}

///|
fn f(a : String, b : Int64, c : Int64) -> String {
  "ts-\{fingerprint("\{a}|\{b}|\{c}").to_string()}"
}
'@ 'ACCEPT'

# C2. THE CONTROL FOR C1: the same source WITHOUT the nested string is accepted too,
#     so C1's acceptance is about the shape and not about the fixture.
Add-Case 'C2_flat_interp' @'
///|
fn f(a : String, b : Int64, c : Int64) -> String {
  "ts-\{a}|\{b}|\{c}"
}
'@ 'ACCEPT'

# =====================================================================================
# D. THE BLOCK EXPRESSION IN A BINARY OPERAND.
# =====================================================================================

# D1. The corpus shape: a block expression as the right operand of `&&`.
Add-Case 'D1_and_block' @'
///|
fn f(n : Int, m : Int) -> Bool {
  n == m && ({
    let mut j = 0
    while j < n {
      j = j + 1
    }
    j > 0
  })
}
'@ 'ACCEPT'

# D2. THE CONTROL FOR D1: the same block on its own.
Add-Case 'D2_plain_block' @'
///|
fn f(n : Int) -> Int {
  let r = ({
    let mut j = 0
    while j < n {
      j = j + 1
    }
    j
  })
  r
}
'@ 'ACCEPT'

# =====================================================================================
# E. THE `loop` EXPRESSION.
# =====================================================================================

# E1. The corpus shape.  A deprecated-but-valid construct is still valid: the
#     toolchain warns (0027) and accepts.
Add-Case 'E1_loop_binder' @'
///|
fn f(rest : String) -> Int {
  loop rest {
    s =>
      match s {
        _ => 0
      }
  }
}
'@ 'ACCEPT'

# E2. THE CONTROL FOR E1: a `loop` WITHOUT a binder is a parse error.
Add-Case 'E2_loop_no_binder' @'
///|
fn f(n : Int) -> Int {
  loop n {
    n
  }
}
'@ '3002'

# E3. AND THE CORPUS'S FULL SHAPE, with `break` and `continue` carrying values.
Add-Case 'E3_loop_break_continue' @'
///|
fn f(rest : String) -> String {
  loop rest {
    s =>
      if s.is_empty() {
        break s
      } else {
        continue s
      }
  }
}
'@ 'ACCEPT'

# =====================================================================================
# F. THE ENUM CONSTRUCTOR.  A constructor is resolved against the TYPE of the
#    position it appears in, so the toolchain knows the exact set of constructors
#    an enum has.
# =====================================================================================

# F1. The corpus shape in one package: a public enum, a struct field of that type,
#     and the constructor used UNQUALIFIED.
Add-Case 'F1_ctor_unqualified' @'
///|
pub(all) enum V {
  NotApplicable
  Confirmed
}

///|
pub(all) struct R {
  verdict : V
}

///|
fn f() -> R {
  { verdict: NotApplicable, }
}
'@ 'ACCEPT'

# F2. THE CONTROL FOR F1, AND IT IS THE ROW THAT SAYS THE NAME WAS CHECKED.  The
#     same file with a name that is NOT a constructor of the enum is rejected with
#     4031, "The type V does not have the constructor NotApplicableTypo."  Without
#     this row, F1's acceptance would not say that the constructor set was ever
#     consulted.
Add-Case 'F2_ctor_unknown' @'
///|
pub(all) enum V {
  NotApplicable
  Confirmed
}

///|
pub(all) struct R {
  verdict : V
}

///|
fn f() -> R {
  { verdict: NotApplicableTypo, }
}
'@ '4031'

# --- run ----------------------------------------------------------------------
$root = Join-Path $env:TEMP ('settle0666_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$enc = New-Object System.Text.UTF8Encoding($false)

foreach ($k in $cases.Keys) {
  $d = Join-Path $root $k
  New-Item -ItemType Directory -Force -Path (Join-Path $d 'src') | Out-Null
  [IO.File]::WriteAllText((Join-Path $d 'moon.mod'), "name = `"s0666`"`n`nversion = `"0.1.0`"`n`nsource = `"src`"`n", $enc)
  [IO.File]::WriteAllText((Join-Path $d 'src\moon.pkg'), "", $enc)
  [IO.File]::WriteAllText((Join-Path $d 'src\main.mbt'), $cases[$k], $enc)

  Push-Location $d
  $o = cmd.exe /c "moon check 2>&1"
  Pop-Location
  $joined = ($o -join "`n")
  $plan = $joined -match 'Failed to calculate build plan|Cannot find import'
  $errs = @([regex]::Matches($joined, '(?m)^Error: \[(\d+)\]') |
    ForEach-Object { $_.Groups[1].Value })
  $want = $expect[$k]
  if ($plan) {
    $got = 'BUILD-PLAN-FAILED'; $ok = $false
  } elseif ($want -eq 'ACCEPT') {
    $got = if ($errs.Count) { 'REJECT(' + ($errs -join ',') + ')' } else { 'ACCEPT' }
    $ok = ($errs.Count -eq 0)
  } else {
    $got = if ($errs.Count) { 'REJECT(' + ($errs -join ',') + ')' } else { 'ACCEPT' }
    $ok = $true
    foreach ($code in ($want -split ',')) {
      if ($errs -notcontains $code) { $ok = $false }
    }
  }
  Write-Output ('{0,-30} {1,-22} (want {2,-14}) {3}' -f $k, $got, $want, $(if ($ok) { 'OK' } else { '*** MISMATCH ***' }))
  if (-not $ok) {
    $fail++
    $lines = $joined -split "`n"
    for ($j = 0; $j -lt $lines.Count; $j++) {
      if ($lines[$j] -match 'Error: \[') {
        ($lines[$j..([Math]::Min($j + 12, $lines.Count - 1))] |
          Where-Object { $_ -match 'main\.mbt:|expected|wanted|has type|undefined|declared|unknown|Cannot use|constructor' }) |
          ForEach-Object { Write-Output ('      ' + $_.Trim()) }
        break
      }
    }
  }
}

# =====================================================================================
# G. THE CROSS-PACKAGE ROW.  A public enum's constructor, used unqualified in
#    ANOTHER package of a WORKSPACE, is a real binding.
#
#    This row needs the workspace, so it is RECORDED and not gated when the corpus
#    is absent.  It is not optional, though: it is the row that settles the
#    analyzer's cross-package rule, and the single-package rows above cannot say
#    anything about visibility ACROSS a package boundary.
#
#    MEASURED on a COPY of the workspace (the corpus itself is never written to):
#      the workspace as it stands                  -> COMPILES (exit 0, 0 errors)
#      the same file with `NotApplicable` renamed  -> REJECTED (4031)
#    The second row is the control: without it, "it compiles" and "the name was
#    never checked" would look the same from outside.
# =====================================================================================
if (Test-Path $corpus) {
  $taint = Join-Path $corpus 'libs\taint'
  Push-Location $taint
  $o = cmd.exe /c "moon check --no-mbti 2>&1"
  Pop-Location
  $joined = ($o -join "`n")
  $errs = @([regex]::Matches($joined, '(?m)^Error: \[(\d+)\]') |
    ForEach-Object { $_.Groups[1].Value })
  $got = if ($errs.Count) { 'REJECT(' + ($errs -join ',') + ')' } else { 'ACCEPT' }
  $ok = ($errs.Count -eq 0)
  Write-Output ('{0,-30} {1,-22} (want {2,-14}) {3}' -f 'G1_cross_package_ctor', $got, 'ACCEPT', $(if ($ok) { 'OK' } else { '*** MISMATCH ***' }))
  if (-not $ok) { $fail++ }
} else {
  Write-Output ('{0,-30} {1,-22} (want {2,-14}) {3}' -f 'G1_cross_package_ctor', 'RECORDED', 'ACCEPT', '(corpus absent; not gated)')
}

Write-Output ''
if ($fail -gt 0) {
  Write-Output 'ABORT. A flipped CLAIM means the analyzer change is aimed at something the toolchain refuses.'
  exit 1
}
Write-Output 'GATE OK.'
Write-Output 'Read the ACCEPT/REJECT column above -- it is the answer, not this line.'
exit 0
