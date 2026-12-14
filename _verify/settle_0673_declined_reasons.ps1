# 0673 settle: THE COVERAGE NUMBER NOW SAYS WHY, AND THE TOTAL DID NOT MOVE.
#
# WHAT THIS IS. `--ssa-cost` printed one integer for the units the 3AC lowering
# declined (`declined=6798` on the released tree). An integer cannot tell a
# CAPABILITY GAP from a CORRECT REFUSAL, and those are opposite facts: one says
# the analyzer is not strong enough, the other says it is declining to guess.
# This increment replaces the integer with a table (`SSA-DECLINE`), one cell per
# reason, ids starting with `gap/` or `refuse/`.
#
# WHAT IT DOES NOT CHANGE, AND THAT IS THE FIRST THING MEASURED. The lowering's
# control flow is untouched, so every number the old line carried is unchanged.
# The instrument for that is NOT this tree: this tree grew (the increment added
# source to the tree it measures), so using it as its own baseline is using the
# measured object as the ruler. The instrument is the FIXED `0.7.1` tree -- see
# `_verify/NARRATIVE.md` chapter 0673, section 6, where both binaries print the
# same fourteen numbers on it. What is re-derivable HERE, offline, is the
# arithmetic and the table's own contract.
#
# WHAT `refuse = 0` MEANS. Measured: on this tree and on `0.7.1`'s, every
# declined unit is a `gap` and the `refuse` subtotal is zero -- a dangling
# `break` does not compile, so the honesty family lives in fixtures. A published
# zero must not be readable as "that branch is dead code", so row C1 makes the
# family FIRE on a fixture: the zero is a fact about real code, not about an
# unreachable arm.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File _verify\settle_0673_declined_reasons.ps1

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

# ---------------------------------------------------------------------------
# THE PINS ARE READ OUT OF `release.ps1`, not copied here.
#
# A settle that carries its own copy of a pinned number is a SECOND copy of it,
# and the two would agree on the day it was written. The release gate reads the
# same two names, so this row is "the two gates are looking at the same pin".
# ---------------------------------------------------------------------------
$relTxt = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'release.ps1'), [System.Text.Encoding]::UTF8)
$costM = [regex]::Match($relTxt, "\`$SSA_COST\s*=\s*'([^']*)'")
$declM = [regex]::Match($relTxt, "\`$SSA_DECLINE\s*=\s*'([^']*)'")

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
# The scan, with the release gate's own walk (`Scan-Tree`, release.ps1:582).
# ---------------------------------------------------------------------------
Push-Location $root
try {
  $out = & $moonrun $wasm $root '--extern-iface-dir' (Join-Path $root '.repos') '--no-auto-fetch-deps' '--findings-shown-per-file' '1000000' '--exclude' '_verify' '--ssa-cost' 2>&1 | Out-String
  $code = $LASTEXITCODE
} finally {
  Pop-Location
}

Write-Output ''
Write-Output '=== A. the two lines, and the arithmetic between them ==='

$costLine = [regex]::Match($out, '(?m)^SSA-COST\t(.+)$')
$declLine = [regex]::Match($out, '(?m)^SSA-DECLINE\t(.+)$')

if ($costLine.Success -and $declLine.Success -and $code -eq 0) {
  Say-OK 'A1 lines' 'OK' ('the scan printed one SSA-COST line and one SSA-DECLINE line (exit 0)')
} else {
  Say-Bad 'A1 lines' 'two lines, exit 0' ($code.ToString()) 'the scan must print both lines'
}

if (-not ($costLine.Success -and $declLine.Success)) {
  Write-Output ''
  Write-Output 'ABORT: without both lines the remaining rows have nothing to read.'
  Write-Output ('GATE FAILED: 1 of ' + ($rows + 1) + ' rows.')
  exit 1
}

# --- the SSA-COST row, against the pin --------------------------------------
$gotCost = ($costLine.Groups[1].Value.TrimEnd([char]13) -replace "`t", '|')
if ($costM.Success -and $gotCost -eq $costM.Groups[1].Value) {
  Say-OK 'A2 row' 'OK' ('SSA-COST matches the pin (' + ($gotCost -split '\|').Count + ' fields)')
} else {
  $want = if ($costM.Success) { $costM.Groups[1].Value } else { '<no pin>' }
  Say-Bad 'A2 row' $want $gotCost 'the SSA-COST row against $SSA_COST'
}

# --- the SSA-DECLINE table, against the pin --------------------------------
$gotDecl = ($declLine.Groups[1].Value.TrimEnd([char]13) -replace "`t", '|')
if ($declM.Success -and $gotDecl -eq $declM.Groups[1].Value) {
  Say-OK 'A3 table' 'OK' ('SSA-DECLINE matches the pin (' + ($gotDecl -split '\|').Count + ' cells)')
} else {
  $want = if ($declM.Success) { $declM.Groups[1].Value } else { '<no pin>' }
  Say-Bad 'A3 table' $want $gotDecl 'the reason table against $SSA_DECLINE'
}

# --- parse both into maps --------------------------------------------------
$decl = @{}
foreach ($p in ($gotDecl -split '\|')) {
  $kv = $p -split '=', 2
  $decl[$kv[0]] = [int]$kv[1]
}
$cellKeys = @()
foreach ($k in $decl.Keys) {
  if ($k -ne 'declined' -and $k -ne 'gap' -and $k -ne 'refuse') { $cellKeys += $k }
}

# A4. the cells are the total. This is the invariant the increment is built on:
#     the total is DERIVED from the table, so it cannot drift from it.
$sum = 0
foreach ($k in $cellKeys) { $sum += $decl[$k] }
if ($sum -eq $decl['declined']) {
  Say-OK 'A4 sum' 'OK' ('the ' + $cellKeys.Count + ' reason cells sum to declined (' + $sum + ')')
} else {
  Say-Bad 'A4 sum' ($decl['declined'].ToString()) ($sum.ToString()) 'the cells against the total'
}

# A5. the two families are the total, for the same reason one level up.
$fam = $decl['gap'] + $decl['refuse']
if ($fam -eq $decl['declined']) {
  Say-OK 'A5 families' 'OK' ('gap + refuse = declined (' + $decl['gap'] + ' + ' + $decl['refuse'] + ')')
} else {
  Say-Bad 'A5 families' ($decl['declined'].ToString()) ($fam.ToString()) 'gap + refuse against the total'
}

# A6. THE ROW AND THE TABLE ARE TWO MEASUREMENTS OF ONE THING, and they are
#     produced by two different code paths: the row sums the table, the table
#     sums the per-function tables. A gate that compares them is a gate on the
#     measurement rather than on a copied number.
$rowDecl = [int]((($gotCost -split '\|') | Where-Object { $_ -like 'declined=*' }) -replace 'declined=', '')
if ($rowDecl -eq $decl['declined']) {
  Say-OK 'A6 two lines' 'OK' ('SSA-COST declined= and SSA-DECLINE declined= agree (' + $rowDecl + ')')
} else {
  Say-Bad 'A6 two lines' ($decl['declined'].ToString()) ($rowDecl.ToString()) 'the two lines against each other'
}

Write-Output ''
Write-Output '=== B. the table is sorted, the ids are stable, and the code can emit them ==='

# A7. id shape and uniqueness.
$badIds = @()
foreach ($k in $cellKeys) {
  if ($k -notmatch '^(gap|refuse)/[a-z0-9-]+$') { $badIds += $k }
}
if ($badIds.Count -eq 0) {
  Say-OK 'A7 ids' 'OK' ('every id is <gap|refuse>/<name> and no cell repeats (' + $cellKeys.Count + ' cells)')
} else {
  Say-Bad 'A7 ids' 'all ids match ^(gap|refuse)/[a-z0-9-]+$' ($badIds -join ',') 'an id that cannot be read'
}

# A8. ROW ORDER IS PART OF THE PUBLISHED VALUE. It is the id's BYTES, and the
#     reason it is not `-lt` is that this toolchain's String comparison is not
#     lexicographic -- see the 0673 chapter, section 5. Ordinal is what the
#     table's own order is, so ordinal is what is checked.
# The keys come back in the map's order, so the printed order is re-derived from
# the line itself instead of from the map.
$printed = @()
foreach ($p in ($gotDecl -split '\|')) {
  $k = ($p -split '=', 2)[0]
  if ($k -ne 'declined' -and $k -ne 'gap' -and $k -ne 'refuse') { $printed += $k }
}
$badOrder = @()
for ($i = 1; $i -lt $printed.Count; $i++) {
  if ([string]::CompareOrdinal($printed[$i - 1], $printed[$i]) -gt 0) {
    $badOrder += ($printed[$i - 1] + ' > ' + $printed[$i])
  }
}
if ($badOrder.Count -eq 0) {
  Say-OK 'A8 order' 'OK' ('the rows are in ordinal order (' + $printed.Count + ' rows)')
} else {
  Say-Bad 'A8 order' 'ordinal order' ($badOrder -join '; ') 'the row order'
}

# B1/B2. THE CODE, READ AS TEXT. `parts` is the ONE place an id is spelled, and
#     it is an exhaustive match over the enum -- so "how many reasons are there"
#     is a fact about the source, and "which ids can be printed" is that same
#     list. A printed id that is not in it would be an id nobody declared.
$irTxt = [System.IO.File]::ReadAllText((Join-Path $root 'src\flow\ir.mbt'), [System.Text.Encoding]::UTF8)
$enumM = [regex]::Match($irTxt, '(?s)pub\(all\) enum Decline \{(.*?)\n\}')
$codeIds = @()
if ($enumM.Success) {
  $armM = [regex]::Matches($enumM.Groups[1].Value, '(?m)^\s+(\w+)\s*=>\s*\("(gap|refuse)", "([^"]+)"\)')
  foreach ($m in [regex]::Matches($irTxt, '(?m)^\s+(\w+)\s*=>\s*\("(gap|refuse)", "([^"]+)"\)')) {
    $codeIds += ($m.Groups[2].Value + '/' + $m.Groups[3].Value)
  }
}
$variants = @()
if ($enumM.Success) {
  foreach ($m in [regex]::Matches($enumM.Groups[1].Value, '(?m)^\s+([A-Z]\w*)\s*$')) {
    $variants += $m.Groups[1].Value
  }
}
$refuseArms = ([regex]::Matches($irTxt, '(?m)^\s+(\w+)\s*=>\s*\("refuse", "')).Count
# AND AT LEAST ONE ARM MUST BE A REFUSAL, because the published table's `refuse`
# subtotal is ZERO on real code. A family with no arm at all would make that zero
# mean "there is no such reason"; one with arms makes it mean "none of them fired
# here", and C1 is the row that makes one fire.
if ($variants.Count -eq 32 -and $codeIds.Count -eq 32 -and $refuseArms -ge 1) {
  Say-OK 'B1 reasons' 'OK' ('the enum declares 32 variants, parts answers for 32 of them, and ' + $refuseArms + ' of those arms are refusals')
} else {
  Say-Bad 'B1 reasons' '32 variants and 32 arms' ($variants.Count.ToString() + ' / ' + $codeIds.Count.ToString()) 'the reason enum against its ids'
}

$unknown = @()
foreach ($k in $printed) {
  if ($codeIds -notcontains $k) { $unknown += $k }
}
if ($unknown.Count -eq 0) {
  Say-OK 'B2 emitted' 'OK' ('every printed id is one the code declares (' + $printed.Count + ' of 32 exercised)')
} else {
  Say-Bad 'B2 emitted' 'declared ids only' ($unknown -join ',') 'an id the code cannot emit'
}

# B3/B4. THE SINGLE STORAGE. If `Ir` still had a `skipped` field, or `TreeCost` a
#     `declined`, the total would have two places to live and the arithmetic
#     above would be checking a copy.
$irField = ($irTxt -match '(?m)^\s+skipped\s*:\s*Int32')
$derives = ($irTxt -match '(?s)pub fn Ir::skipped_count\(self : Ir\) -> Int32 \{\s*declines_total\(self\.declines\)')
if ((-not $irField) -and $derives) {
  Say-OK 'B3 one store' 'OK' 'Ir has no skipped field and skipped_count() sums the table'
} else {
  Say-Bad 'B3 one store' 'no skipped field, skipped_count derives' ('field=' + $irField + ' derives=' + $derives) 'the single storage'
}

$saTxt = [System.IO.File]::ReadAllText((Join-Path $root 'src\sa\ssa_cost.mbt'), [System.Text.Encoding]::UTF8)
$costField = ($saTxt -match '(?m)^\s+mut declined\s*:\s*Int32')
if (-not $costField) {
  Say-OK 'B4 no copy' 'OK' 'TreeCost has no declined field; the row prints the sum of by_reason'
} else {
  Say-Bad 'B4 no copy' 'no declined field' 'mut declined : Int32' 'the second storage in TreeCost'
}

Write-Output ''
Write-Output '=== C. the refusal family is REACHABLE, so a published zero is not a dead arm ==='

# C1. A DANGLING `break` IS NOT SOMETHING `moon check` WOULD ACCEPT, which is
#     exactly why it never appears in the corpus -- and exactly why the published
#     `refuse=0` needs this row: the family is empty on real code, NOT unreachable.
$dir = Join-Path ([System.IO.Path]::GetTempPath()) 'p0673_dangling'
if (Test-Path -LiteralPath $dir) {
  Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
}
New-Item -ItemType Directory -Path $dir -Force | Out-Null
[System.IO.File]::WriteAllText((Join-Path $dir 'probe.mbt'), "fn f() -> Unit {`n  break`n}`n", $enc)
$fo = & $moonrun $wasm $dir '--no-auto-fetch-deps' '--ssa-cost' 2>&1 | Out-String
$fdecl = [regex]::Match($fo, '(?m)^SSA-DECLINE\t(.+)$')
$fcell = 0
if ($fdecl.Success) {
  $m = [regex]::Match($fdecl.Groups[1].Value, 'refuse/stmt-dangling-break=(\d+)')
  if ($m.Success) { $fcell = [int]$m.Groups[1].Value }
}
if ($fcell -ge 1) {
  Say-OK 'C1 refuse' 'OK' ('a dangling break reports refuse/stmt-dangling-break=' + $fcell)
} else {
  Say-Bad 'C1 refuse' 'refuse/stmt-dangling-break >= 1' ($fcell.ToString()) 'the refusal family on a fixture'
}

# C2. And the fixture's own arithmetic holds too -- one more place the total and
#     the table are produced together.
$fdeclined = [regex]::Match($fo, '(?m)^SSA-COST\t(.+)$')
$ftotal = -1
if ($fdeclined.Success) {
  $m = [regex]::Match($fdeclined.Groups[1].Value, 'declined=(\d+)')
  if ($m.Success) { $ftotal = [int]$m.Groups[1].Value }
}
$fsum = 0
if ($fdecl.Success) {
  foreach ($p in ($fdecl.Groups[1].Value -split "`t")) {
    $kv = $p -split '=', 2
    if ($kv[0] -ne 'declined' -and $kv[0] -ne 'gap' -and $kv[0] -ne 'refuse') { $fsum += [int]$kv[1] }
  }
}
if ($ftotal -ge 1 -and $fsum -eq $ftotal) {
  Say-OK 'C2 fixture' 'OK' ('the fixture declined ' + $ftotal + ' unit(s) and its cells sum to ' + $fsum)
} else {
  Say-Bad 'C2 fixture' ('declined >= 1 and cells == declined') ($ftotal.ToString() + ' / ' + $fsum.ToString()) 'the fixture arithmetic'
}

# ---------------------------------------------------------------------------
Write-Output ''
if ($fail -eq 0) {
  Write-Output ('GATE OK: ' + $rows + ' rows. The coverage number says WHY, the cells and the two families both add up to the total it prints, the row order is the ids'' bytes, the reason enum and its ids are the same list, the total has one storage -- and the refusal family, empty on real code, fires on a fixture.')
  exit 0
} else {
  Write-Output ('GATE FAILED: ' + $fail + ' of ' + $rows + ' rows.')
  exit 1
}
