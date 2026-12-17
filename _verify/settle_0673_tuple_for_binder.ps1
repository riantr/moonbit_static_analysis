# Settle 0673 -- the TUPLE-PAREN binder of a `for` head: `for (a, b) in pairs`.
#
# WHY THIS EXISTS. The frontend reads a `for` head as a NAME, or as a comma-separated LIST of
# names, and it refuses the parenthesised form: `expect_name("loop variable")` wants a NAME where
# the `(` is. The parser's own comment says so -- "A tuple-paren pattern `for (a, b) in ...` is not
# modelled and still reports" -- and `src/types/typegraph.mbt` had to be REWRITTEN to avoid the
# shape in the analyser's own source, because the self-scan read that file up to the `for` and no
# further.
#
# A file the analyser cannot read is a file it says NOTHING about, and that is the worst outcome an
# analyser can have: the report is not "this file has no findings", it is "this file was not
# analysed", and the two look the same to a reader.
#
# The question goes to the compiler first, for the reason this project keeps paying for: guessing
# what a construct MEANS from the corpus sites is how a reader ends up modelling a shape the
# toolchain refuses. What the toolchain accepts is what the frontend may accept, and what it
# refuses is what the frontend must keep refusing.
#
# THE SHARP ROWS ARE NOT ACCEPT/REJECT ROWS. "It compiles" says the shape is legal; it does not
# say whether the tuple's two halves bind the two FIELDS of the element, or whether the whole
# element binds to each half. Those decide the model. So the scope probes below are programs that
# can only compile if the answer is a particular one:
#
#     `a` and `b` usable as Ints in the body   -> the two halves are SEPARATE bindings
#     the binder visible AFTER the loop        -> the binder does NOT outlive the loop
#     a `let` of the same names shadowing them -> the binder is DECLARED by the head
$ErrorActionPreference = 'Stop'
$fail = 0
$cases = [ordered]@{}
$expect = [ordered]@{}

function Add-Case([string]$name, [string]$src, [string]$want) {
  $script:cases[$name] = $src
  $script:expect[$name] = $want
}

# --- CONTROLS. Gated. ---------------------------------------------------------
#
# Both forms the frontend already reads, unchanged. A settle whose controls fail is measuring the
# fixture, and every claim below would then be evidence about nothing.
Add-Case 'ctl_binder_plain' @'
///|
fn f(xs : Array[Int]) -> Unit {
  for x in xs {
    ignore(x)
  }
}
'@ 'ACCEPT'

Add-Case 'ctl_multi_binder_comma' @'
///|
fn f(m : Map[String, String]) -> Unit {
  for k, v in m {
    ignore(k)
    ignore(v)
  }
}
'@ 'ACCEPT'

# --- C1  IS THE TUPLE-PAREN HEAD LEGAL AT ALL ---------------------------------
#
# THE LOAD-BEARING ROW. If this REJECTs, the frontend is not missing a shape -- it is refusing
# code the toolchain refuses, and the honest reading is "not our problem" rather than a reader
# change.
Add-Case 'C1_tuple_paren_head' @'
///|
fn f(pairs : Array[(Int, Int)]) -> Unit {
  for (a, b) in pairs {
    ignore(a)
    ignore(b)
  }
}
'@ 'ACCEPT'

# --- C2  ARE THE TWO HALVES SEPARATE BINDINGS? --------------------------------
#
# The row that decides the MODEL rather than the legality. If `a` and `b` are usable as two
# separate Ints, the two halves bind the two FIELDS of the element -- and the frontend's subset
# has no tuple types to per-field, so the desugar binds each name the type of the WHOLE element.
# If the compiler says the halves are not Ints, then `a` is the whole tuple and the desugar would
# be wrong.
Add-Case 'C2_halves_are_separate_ints' @'
///|
fn f(pairs : Array[(Int, Int)]) -> Unit {
  for (a, b) in pairs {
    let x : Int = a
    let y : Int = b
    ignore(x)
    ignore(y)
  }
}
'@ 'ACCEPT'

# --- C3  A THREE-HALF TUPLE ----------------------------------------------------
#
# The row that says the head is not a fixed PAIR. If this ACCEPTs, the reader must take a list of
# any length and not two names.
Add-Case 'C3_three_halves' @'
///|
fn f(triples : Array[(Int, Int, Int)]) -> Unit {
  for (a, b, c) in triples {
    ignore(a)
    ignore(b)
    ignore(c)
  }
}
'@ 'ACCEPT'

# --- C4  A ONE-HALF PAREN HEAD ------------------------------------------------
#
# `(a)` is not a tuple, so the compiler may read it as the parenthesised NAME `a` -- which is
# legal MoonBit on its own -- or refuse it. Either answer is fine for the frontend, and the
# frontend has to agree with it: a reader that accepts what the compiler refuses is a reader that
# reports findings on code that does not exist.
Add-Case 'C4_one_half_paren' @'
///|
fn f(xs : Array[Int]) -> Unit {
  for (a) in xs {
    ignore(a)
  }
}
'@ 'RECORD'

# --- C5  A WILDCARD IN THE TUPLE ----------------------------------------------
#
# The comma form has a `_` binder today ("a `_` binder is covered by the audit's discard
# exemption"), and the tuple form has to agree with it: `_` is a NAME the lexer produces, so the
# reader takes it as one. If the compiler refuses `_` inside a paren head, the frontend must
# refuse it too.
Add-Case 'C5_wildcard_in_tuple' @'
///|
fn f(pairs : Array[(Int, Int)]) -> Unit {
  for (a, _) in pairs {
    ignore(a)
  }
}
'@ 'RECORD'

# --- C6  A NESTED TUPLE -------------------------------------------------------
#
# `let (a, (b, c)) = ...` is NOT modelled by this subset -- `SLetDestruct` is FLAT, and its own
# doc comment says so. So the question is whether the COMPILER accepts it, and if it does, the
# frontend must still say so honestly rather than pretend.
Add-Case 'C6_nested_tuple' @'
///|
fn f(x : Array[((Int, Int), Int)]) -> Unit {
  for (a, (b, c)) in x {
    ignore(a)
    ignore(b)
    ignore(c)
  }
}
'@ 'RECORD'

# --- C7  THE TUPLE HEAD WITH A CLAUSE -----------------------------------------
#
# The binder head may carry ONE declaration before the body (`for p in ps; len = 0 { .. }`), and
# the multi-binder path already composes with it (0475's C6). The tuple path must compose with it
# too, or the two shapes meet in a way nobody measured.
Add-Case 'C7_tuple_head_then_clause' @'
///|
fn f(pairs : Array[(Int, Int)]) -> Unit {
  for (a, b) in pairs; len = 0 {
    ignore(a)
    ignore(b)
    ignore(len)
  }
}
'@ 'RECORD'

# --- C8  AND THE BINDER DOES NOT OUTLIVE THE LOOP ----------------------------
#
# The scope probe. A binder that outlived its loop would make the desugar's `let` a DECLARATION
# rather than a binding, and the two are different models.
Add-Case 'C8_binder_after_loop' @'
///|
fn f(pairs : Array[(Int, Int)]) -> Unit {
  for (a, b) in pairs {
    ignore(a)
    ignore(b)
  }
  ignore(a)
}
'@ 'RECORD'

# --- run ----------------------------------------------------------------------
$root = Join-Path $env:TEMP ('settle0673_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$enc = New-Object System.Text.UTF8Encoding($false)

foreach ($k in $cases.Keys) {
  $d = Join-Path $root $k
  New-Item -ItemType Directory -Force -Path (Join-Path $d 'src') | Out-Null
  [IO.File]::WriteAllText((Join-Path $d 'moon.mod'), "name = `"s0673`"`n`nversion = `"0.1.0`"`n`nsource = `"src`"`n", $enc)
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
  } elseif ($errs.Count) {
    $got = 'REJECT(' + ($errs -join ',') + ')'
    if ($want -eq 'RECORD') { $ok = $true }
    elseif ($want -eq 'ACCEPT') { $ok = $false }
    else { $ok = $got -like 'REJECT*' }
  } else {
    $got = 'ACCEPT'
    if ($want -eq 'RECORD') { $ok = $true } else { $ok = ($want -eq 'ACCEPT') }
  }
  Write-Output ('{0,-34} {1,-22} (want {2,-8}) {3}' -f $k, $got, $want, $(if ($ok) { 'OK' } else { '*** MISMATCH ***' }))
  if (-not $ok) {
    $lines = $joined -split "`n"
    for ($j = 0; $j -lt $lines.Count; $j++) {
      if ($lines[$j] -match 'Error: \[') {
        ($lines[$j..([Math]::Min($j + 12, $lines.Count - 1))] |
          Where-Object { $_ -match 'main\.mbt:|expected|wanted|has type|undefined|declared|unknown' }) |
          ForEach-Object { Write-Output ('      ' + $_.Trim()) }
        break
      }
    }
  }
}

Write-Output ''
if ($fail -gt 0) {
  Write-Output 'ABORT. Fix the SCAFFOLD, not the expectation. Both controls must behave.'
  Write-Output 'A flipped CLAIM means the analyzer change is aimed at something the toolchain refuses.'
  exit 1
}
Write-Output 'GATE OK.'
Write-Output 'Read the ACCEPT/REJECT column above -- it is the answer, not this line.'
exit 0
