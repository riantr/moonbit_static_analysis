# The per-function census over the SEVEN pinned corpora.
#
# WHY THIS SCRIPT EXISTS. The 0.4.31 README claimed the per-function view was
# "measured across the pinned corpora" and that the inventory was "empty but for
# two findings". The census that produced those two covered SIX corpora:
# `moonbit_core` was never in it. The seventh corpus carries more findings than
# all six put together, so the claim was true of the corpora that were measured
# and false of the ones that were not. This script is the census over SEVEN,
# and it is a TRACKED script so that the seventh cannot be dropped again.
#
# WHAT IT MEASURES. `--per-function` enters the behavioural lens at each
# FUNCTION instead of at the module. The two views are separate, not additive.
#
# WHAT COUNTS AS "actionable". The scanner prints a finding as
#     <line>:<col> - <error|warning>: <message> (<Category>) [<lens>]
# and a finding whose CATEGORY is `ParseError` is a NOTICE -- it is the
# analyzer saying "this construct is outside the subset I analyse". Everything
# else is a real finding and is counted as actionable, whether its severity is
# `error` or `warning`. A severity of `warning` does not make a finding a
# notice: `unreachable code` and `unused local` are warnings, and they are
# findings.
#
# 0508. AND WHAT COUNTS AS "DEMOTED". The scanner now renders a finding the
# analyzer DOES NOT STAND BEHIND as `notice:` -- a declared scope limit (the
# analyzer could not decide) OR a low-confidence finding (the analyzer decided,
# on less than it would like). Both leave the `actionable` count. The census
# counts them separately, in their own table and their own total, because they
# are the population the false-positive families A/B/F track and a set of
# findings that leaves the census is a set that can go missing silently.
# `ParseError` is excluded from both sets: it is the analyzer talking about its
# own subset, not a finding in the analysed code.
#
# THE FAMILIES. Every actionable finding must land in a named family, and a
# finding that lands in none is printed as UNCLASSIFIED and makes this script
# FAIL. A census that silently buckets what it does not understand is a census
# that cannot be compared with the next one.
#
# Read-TextWhenFree: a file another process holds open makes ReadAllLines
# THROW. The census reads its own output only, so this is about the corpus
# files being read by the scanner, not by this script.
$ErrorActionPreference = 'Continue'

$root    = Split-Path -Parent $PSScriptRoot
$repos   = Join-Path $root '.repos'
$wasm    = Join-Path $root '_build\wasm\debug\build\moonbit_static_analysis.wasm'
$moonrun = 'C:\Users\31379\.moon\bin\moonrun.exe'

if (-not (Test-Path -LiteralPath $wasm)) {
  Write-Output ("MISSING wasm: " + $wasm)
  exit 1
}

$C = [ordered]@{
  'moui'            = 'wzzc-dev\moui\0.1.12'
  'moonbit_labeler' = 'riantr\moonbit_labeler\0.2.13'
  'moonbit_image'   = 'riantr\moonbit_image\0.3.7'
  'async'           = 'moonbitlang\async\0.22.4'
  'proton'          = 'moonbit-community\proton\0.3.4'
  'proton_contract' = 'moonbit-community\proton_contract\0.3.4'
  'moonbit_core'    = 'moonbitlang\core\0.1.20261126+3c0520448'
}

# --- the families, by pattern -------------------------------------------------
# Each entry is: Name, Then (a regex on the MESSAGE), What (the claim).
$FAMILIES = @(
  # 0570. THIS FAMILY MUST NOT FIRE ANY MORE, and the row is KEPT so that it
  # fires again the moment it does. The lexer reads a hex float as ONE literal
  # now (`0x1.0p54` is a float and not an integer followed by the name `p54`),
  # so the exponent part cannot leak a name -- and a census that deleted the row
  # would report a hex float that leaked a name again as UNCLASSIFIED, which
  # reads as "the census found something it could not name" rather than as the
  # regression it is.
  @{ Name = 'A  a hex float literal is not read'
     Then = "^undefined (variable|name) '(p1023|p|P|F6A8885A308CA8A54)'"
     What = 'the lexer reads 0x1.0p1023 as 0x1 followed by an identifier, so the exponent part is reported as an undefined name -- FIXED in 0570, so this row must stay empty' }
  @{ Name = 'B  a BigInt literal''s N suffix is not read'
     Then = "^undefined (variable|name) 'N'"
     What = '0N and -1N are BigInt literals; the suffix N is read as a name' }
  @{ Name = 'C  == between two arrays'
     Then = "^unsupported operand types for '=='"
     What = 'structural equality on an array is a method the operator table does not have' }
  @{ Name = 'D  a + the operator table does not have'
     Then = "^no method matching \+\("
     What = 'Int+Char and List+List are additions the analyzer does not model' }
  @{ Name = 'E  a * on a struct'
     Then = "^no method matching \*\(Struct"
     What = 'the operands are a struct and the operator table has no * for it' }
  # 0570. THE MODULE-QUALIFIER HALF OF THIS FAMILY IS FIXED: `@pkg/path` is one
  # name now, so `undefined variable 'strconv'` -- the last segment of a package
  # path read as a division and a name -- cannot be manufactured any more. The
  # row stays, because the other three halves are still true.
  @{ Name = 'F  a name the analyzer cannot see'
     Then = "^undefined function '(makei|X::arbitrary|T::range|T::direction|Array::unsafe_make_uninit)'|^undefined variable 'strconv'"
     What = 'a helper in another file of the same package, a type parameter''s method, an internal API absent from the .mbti index, or the module qualifier of @pkg.name -- the qualifier half was FIXED in 0570' }
  @{ Name = 'G  unreachable code'
     Then = '^unreachable code'
     What = 'the lens says the statement cannot be reached' }
  @{ Name = 'H  a local that is assigned and never read'
     Then = "^local variable '.*' assigned but may not be used"
     What = 'the lens says the local is dead' }
  @{ Name = 'I  abs on a Double'
     Then = "^argument 1 to 'abs' has incompatible type 'float'"
     What = 'abs is overloaded for Int and Double and the analyzer only knows the Int one' }
  @{ Name = 'J  a * on two function values'
     Then = "^unsupported operand types for '\*'"
     What = 'the operand was inferred as a function, which is a mis-inference, not a defect in the code' }
  @{ Name = 'K  a local call with a named argument'
     Then = '^no method matching array_to_json'
     What = 'array_to_json(f = ...) is read as a method call on array_to_json' }
  # 0673. THE FAMILY HAS TWO POSSIBLE MEMBERS, NOT ONE. The classifier is the
  # message shape (an undefined `@pkg::Type::fn`), so it catches BOTH the eight
  # documented `#doc(hidden)` `new_uninitialized` constructors of `io` and two
  # `lexbuf` calls that name a `#alias(from_fn)` of a constructor. 0679: the
  # lexbuf pair appears ONLY when the run has no interface index (a worktree
  # without `--extern-iface-dir` pointing at `.repos`) -- with the index the
  # census passes, the two aliases resolve and the family has eight members.
  # The family is named for the documented limit that dominates it.
  @{ Name = 'L  the documented #doc(hidden) limit'
     Then = "^undefined function '@.*::"
     What = 'a cross-package #doc(hidden) function cannot be indexed from the dependency''s SOURCE, only from its .mbti; two MORE are a #alias(from_fn) of a lexbuf constructor and appear only when the run has no interface index (0679)' }
  @{ Name = 'M  a dead store -- a value nobody reads'
     Then = "^the value (bound to|stored in) '.*' is read on no path"
     What = 'the value the write put in the name is read on no path: dead weight, and the lens''s own claim about the code -- the same claim the module view makes (0565)' }
  # 0571. THE LECTURE'S TWO APPLICATIONS. The rows are here so that a finding of
  # either family is CLASSIFIED rather than UNCLASSIFIED -- and the census exits 1
  # on an unclassified finding, so a family that starts speaking without a row
  # here would fail the census instead of being counted.
  @{ Name = 'N  a division by zero'
     Then = "^the divisor (?:'.*' )?is definitely zero"
     What = 'the divisor of this division is zero on every path that reaches it, so the division raises a divide-by-zero at run time -- the lecture''s first application (0571)' }
  @{ Name = 'O  a negative index'
     Then = "^the index (?:'.*' )?is definitely negative"
     What = 'the index of this subscript is negative on every path that reaches it, so the subscript is out of bounds at run time -- the lecture''s second application (0571)' }
  # 0587. THE TAINT FINDING. The row is here so that a finding of this shape is
  # CLASSIFIED rather than counted as unclassified -- and the count is expected
  # to be ZERO, because the corpora are scanned with NO taint specification: a
  # source and a sink are FUNCTIONS OF THE ANALYSED PROJECT and no corpus
  # declares which of its functions they are.
  @{ Name = 'P  a tainted datum that reaches a sink'
     Then = "^the sensitive argument"
     What = 'tainted data from a source may reach a sensitive argument of a sink -- the security lecture, chapter 4 (0587)' }
)

function Classify([string]$msg) {
  foreach ($f in $FAMILIES) {
    if ($msg -match $f.Then) { return $f.Name }
  }
  return 'UNCLASSIFIED'
}

$total = 0
$allRows = @()
$demotedTotal = 0
$allDemoted = @()
$unclassified = 0

Write-Output '=== the per-function census, seven pinned corpora ==='
Write-Output ''
foreach ($k in $C.Keys) {
  $dir = Join-Path $repos $C[$k]
  if (-not (Test-Path -LiteralPath $dir)) { Write-Output ("  " + $k + " MISSING " + $dir); continue }
  $out = Join-Path $env:TEMP ('census_' + [guid]::NewGuid().ToString('N').Substring(0,6) + '.txt')
  $err = Join-Path $env:TEMP ('census_' + [guid]::NewGuid().ToString('N').Substring(0,6) + '.err')
  # `--no-auto-fetch-deps` IS PASSED HERE, and it is not optional. Without it the
  # analyzer runs `moon fetch` for every import in a corpus's `moon.mod`, and
  # `moon fetch` deposits under the process CWD -- and this stage runs with the
  # repository root as its working directory, so the fetch would write into the
  # very `.repos/` tree the census below is measured against. A release stage
  # that can reach the network is a release stage whose result depends on the
  # network; one that can rewrite the corpus it measures depends on what it
  # rewrote. `release.ps1` states the rule for its own scan, and this stage
  # measures the same corpora, so it states it too.
  $p = Start-Process -FilePath $moonrun -ArgumentList @(
        $wasm, $dir, '--extern-iface-dir', $repos, '--no-auto-fetch-deps',
        '--per-function', '--findings-shown-per-file', '1000000'
      ) -WorkingDirectory $root -RedirectStandardOutput $out -RedirectStandardError $err -NoNewWindow -Wait -PassThru
  $txt = [System.IO.File]::ReadAllText($out, [System.Text.Encoding]::UTF8)
  # THE SCAN FETCHED NOTHING, and this is the check that says so. The analyzer
  # prints a `FETCH` line when it goes to the network for a dependency, and
  # `moon fetch` deposits under the process CWD -- which is the repository
  # root here, so a fetch would rewrite the very `.repos/` tree this census is
  # measured against. `--no-auto-fetch-deps` is what stops it; this line is
  # what notices if it stops being passed.
  if ($txt -match '(?m)^FETCH') {
    Write-Output ('  FAIL: the scan FETCHED -- ' + $k + ' would be rewritten by the scan itself.')
    exit 1
  }
  $sum = (([regex]::Match($txt, '(?m)^SUMMARY.*$').Value) -replace "`t", ' ') -replace '^SUMMARY\s*', ''
  $sum = $sum -replace '\s*\(actionable.*$', ''
  # The path in the header is absolute; the corpus root is stripped so that the
  # report carries the PACKAGE too. Four corpora have a file called
  # `quickcheck_test.mbt`, so the file name alone does not identify a site.
  $corpusRoot = [regex]::Escape($dir.TrimEnd('\'))
  $lines = $txt -split "`r?`n"
  $cur = ''
  $rows = @()
  $drows = @()
  foreach ($l in $lines) {
    $t = $l -split "`t"
    if ($t.Count -ge 2 -and ($t[0] -in @('FOUND','PARTIAL','CLEAN'))) { $cur = ($t[-1].Trim() -replace ('^' + $corpusRoot + '[\\/]'), ''); continue }
    # 0508. A finding the analyzer DOES NOT STAND BEHIND is rendered `notice:`
    # and is NOT actionable -- so it is not in the count below. It is collected
    # here anyway, because the demotion is a change to what the analyzer CLAIMS
    # and a set of findings that leaves the census is a set that can go missing
    # silently. `ParseError` is excluded from BOTH sets for the reason it was
    # always excluded: it is a notice the analyzer raises about its own subset,
    # not a finding in the analysed code.
    $isActionable = (($l -match ' - error: ' -or $l -match ' - warning: ') -and $l -notmatch '\(ParseError\)')
    $isDemoted = ($l -match ' - notice: ' -and $l -notmatch '\(ParseError\)')
    if ($isActionable -or $isDemoted) {
      # 0507. The rendered finding carries its METADATA in the bracket:
      # the lenses, the family's STABLE id, and the confidence. The pattern
      # REQUIRES all three, so a change to the shape fails this gate loudly
      # instead of turning every finding into an UNCLASSIFIED row that reads
      # as "the census found something it could not name".
      $m = [regex]::Match($l, '^(?<f>\d+):(?<c>\d+) - (?<sev>error|warning|notice): (?<msg>.*) \((?<cat>[A-Za-z]+)\) \[(?<lens>[a-z+\-]+), (?<id>MSA-\d{3}), (?<conf>high|low|undecided)\]$')
      if ($m.Success) {
        $row = [pscustomobject]@{ Corpus = $k; File = $cur; Line = [int]$m.Groups['f'].Value; Sev = $m.Groups['sev'].Value; Msg = $m.Groups['msg'].Value; Fam = (Classify $m.Groups['msg'].Value); Id = $m.Groups['id'].Value; Conf = $m.Groups['conf'].Value }
      } else {
        $row = [pscustomobject]@{ Corpus = $k; File = $cur; Line = -1; Sev = '?'; Msg = $l; Fam = 'UNCLASSIFIED'; Id = ''; Conf = '' }
      }
      if ($isActionable) { $rows += $row } else { $drows += $row }
    }
  }
  $n = $rows.Count
  $dn = $drows.Count
  $total += $n
  $demotedTotal += $dn
  Write-Output ("  {0,-16} actionable={1,-4} demoted={2,-4} {3}" -f $k, $n, $dn, $sum)
  $allRows += $rows
  $allDemoted += $drows
  Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $err -Force -ErrorAction SilentlyContinue
}

Write-Output ''
Write-Output '=== the families ==='
$byFam = $allRows | Group-Object Fam | Sort-Object Name
foreach ($g in $byFam) {
  $what = ''
  foreach ($f in $FAMILIES) { if ($f.Name -eq $g.Name) { $what = $f.What } }
  Write-Output ("  {0,-52} {1,4}" -f $g.Name, $g.Count)
  if ($what) { Write-Output ("      {0}" -f $what) }
}
Write-Output ''
Write-Output '=== the demoted findings (0508: rendered `notice:`, so NOT actionable) ==='
$byDem = $allDemoted | Group-Object Fam | Sort-Object Name
foreach ($g in $byDem) {
  $what = ''
  foreach ($f in $FAMILIES) { if ($f.Name -eq $g.Name) { $what = $f.What } }
  Write-Output ("  {0,-52} {1,4}" -f $g.Name, $g.Count)
  if ($what) { Write-Output ("      {0}" -f $what) }
}
Write-Output ('  the confidence they carry: ' + ((($allDemoted | Group-Object Conf | Sort-Object Name | ForEach-Object { $_.Name + '=' + $_.Count }) -join ' ')))
Write-Output ''
Write-Output ("PER-FUNCTION CENSUS actionable = " + $total)
Write-Output ('  per corpus: ' + (($allRows | Group-Object Corpus | Sort-Object Name | ForEach-Object { $_.Name + '=' + $_.Count }) -join ' '))
Write-Output ("PER-FUNCTION CENSUS demoted = " + $demotedTotal)
Write-Output ('  demoted per corpus: ' + (($allDemoted | Group-Object Corpus | Sort-Object Name | ForEach-Object { $_.Name + '=' + $_.Count }) -join ' '))
$unclassified = @($allRows | Where-Object { $_.Fam -eq 'UNCLASSIFIED' })
$unclassifiedDemoted = @($allDemoted | Where-Object { $_.Fam -eq 'UNCLASSIFIED' })
if (($unclassified.Count + $unclassifiedDemoted.Count) -gt 0) {
  Write-Output ''
  Write-Output ('UNCLASSIFIED findings: ' + ($unclassified.Count + $unclassifiedDemoted.Count))
  foreach ($u in $unclassified) { Write-Output ('  ' + $u.Corpus + ' ' + $u.File + ':' + $u.Line + '  ' + $u.Msg) }
  foreach ($u in $unclassifiedDemoted) { Write-Output ('  ' + $u.Corpus + ' ' + $u.File + ':' + $u.Line + '  ' + $u.Msg) }
  exit 1
}
Write-Output 'every actionable finding and every demoted finding landed in a named family.'
