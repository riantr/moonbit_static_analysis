param([string]$Root = '')
# DIRECTION 2: IS THE BEHAVIOR LENS OBSERVABLE AT ALL?
#
# MEASURED ANSWER, and it is the finding this direction was opened to look for. The answer is
# yes -- and it is observable on ONE pinned corpus, not on none.
#
#   THE SEVEN PINNED CORPORA. TWO NUMBERS EACH, because they are different numbers:
#   `printed` is the findings the analyzer prints one per line, and `total` is the findings
#   behind them -- the analyzer prints a finding only when it can HIDE another finding, and
#   counts the rest BY SHAPE.
#
#     moui                printed 1126  total 3457   behavior 0
#     moonbit_labeler     printed  155  total  712   behavior 0
#     moonbit_image       printed   93  total  186   behavior 0
#     async               printed  252  total 1656   behavior 0
#     proton              printed  497  total 1799   behavior 0
#     proton_contract     printed    0  total   29   behavior 0
#     moonbit_core        printed 1813  total 14939  behavior 8  only 7
#
# CORRECTED 2026-12-15 (increment 0677). The moonbit_core row moved the other
# way: printed 1796 -> 1813, total 15058 -> 14939; behavior 8 and only 7 did
# not move. WHY IT MOVED. The `..=` lexer fix and the tuple-paren `for` reader
# let FOUR more moonbit_core files parse (parsed 1696 -> 1700; unreliable
# 955 -> 809, withheld 100 -> 86, notices 14081 -> 14108). What used to be
# counted as post-boundary (unreliable) findings is now read before the
# boundary and counted normally -- +27 notices, -146 unreliable, -119 total.
# The behavior lens's own eight findings on that corpus did not move, and
# neither did the other six corpora.
#
# and 1796 / 15058 was RIGHT for the published 0.7.2: re-measured with THAT release's
# own wasm build, over the same corpus and the same arguments, this file's counter
# returns exactly 1796 and 15058. The row was not stale; it was about the earlier
# analyser.
#
# 0673 reads `for (a, b) in` heads, so four more files of moonbit_core are parsed
# rather than reported PARTIAL, and the row moves. MEASURED ON THE TWO TREES, not
# derived: the published 0.7.2 -- which already carries 0675 -- returns 1796 / 15058,
# and this tree (0675 + 0673) returns 1813 / 14939. So 0673's share ON TOP OF 0675 is
# +17 printed lines and -119 findings.
#
# THE 1791 THAT WAS WRITTEN THERE WAS A DIFFERENT MEASURE. 1791 is the NOTICE count
# the analyzer prints in its own report (`notices=14108 printed=1791
# aggregated=12317`); THIS table's `printed` is the number of FINDING lines this
# stage's own regex counts, and the two are different numbers by construction. A
# re-pin that carried the report's notice count into this column looked like a
# measurement and was a substitution -- and this table caught it, because this file
# reads its own header back. That is the whole reason the header is a checked claim.
#
# CORRECTED 2026-11-23. THIS ROW MOVED WITH 0640, AND 0642 IS THE INCREMENT THAT
# PAYS THE DEBT. The row said:
#
#     moonbit_labeler WAS   printed  142  total  699   behavior 0
#
# WHY IT MOVED. 0640's parser fix -- a `let` PATTERN may carry a type annotation, and
# three of the four paths never asked -- made the analyzer READ `moonbit_labeler`'s source
# PAST the annotated `let` at `app_moui/app.mbt:1851`, which is the same shape
# `riantr/pyroduct` writes. Before 0640 the reader stopped there, so the rest of that
# function was never read. Thirteen more findings are printed and thirteen more are
# counted: printed 142 -> 155, total 699 -> 712. The other six corpora did not move, and
# their rows say so.
#
# THE MOVE WAS RECORDED AND THE TABLE WAS NOT CORRECTED, and that is the defect: 0640's
# own commit message carries the number ("the `moonbit_labeler` corpus row  notices 698 ->
# 711, total 699 -> 712"), so the MOVEMENT was published -- and the table this file reads
# back as a CHECKED CLAIM was not moved with it. A table that is read back and compared is
# only a checked claim if it is CORRECTED when the measurement moves; otherwise the check
# that exists to catch a stale number becomes the stale number.
#
# WHY THE OLD TABLE WAS WRONG, AND WHY IT WAS WRONG QUIETLY. It said "7493 findings" in
# total and gave per-corpus numbers (moui 4152, async 1677, proton 959, ...) that matched
# nothing this analyzer produces. It was not wrong by a little: it was counting a DIFFERENT
# THING. The analyzer used to print every finding; it now prints one per line only when the
# finding can hide another, and counts the rest by shape. So the printed count FELL while
# the finding count ROSE. A table that called the printed count "findings" could not be
# compared with anything, and nothing compared it with anything -- until this file read its
# own header and failed. The four numbers that moved are the four corpora whose printed
# count is smaller than it was; proton, proton_contract and moonbit_core did not move.
#
# NOT AN ARTEFACT OF PARSING. The positive control is in this file's own body below: a
# fixture the scanner DOES tag `[behavior]` proves the tag is emitted and can be counted.
# A count of zero measured with a broken reader would look exactly like this.
#
# THE MECHANISM, CONFIRMED CAUSALLY AND NOT BY CORRELATION. `interp.mbt` executes
# top-level statements and whatever they reach; a function nothing calls is never executed.
# Appending ONE top-level call to a copy of moonbit-community/proton_contract 0.3.4 --
# changing no other byte -- takes that corpus from 0 findings to 1, and that 1 is
# `[behavior]` ALONE:
#
#     322:18 - error: no method matching application_route() (MethodError) [behavior]
#
# THE FIVE ON CORE ARE NOT THAT MECHANISM. They are `UndefinedName` reader gaps --
# the interpreter read a name the reader could not resolve -- so they are the behavior
# lens firing on a corpus that HAS an entry point, not the lens finding a method call
# that nothing reaches. Three of the five carry `behavior` ALONE.
#
# => 判据: this is a VERIFICATION gap, not a correctness gap, and the distinction matters.
# Roughly a thousand lines of `interp.mbt` are unexercised by every pinned corpus, so the
# SIX SUMMARY lines this release gate pins -- its primary defence -- carry ZERO signal about
# the behavior lens. Any regression there leaves all six pins green. Every interp
# mutation is catchable ONLY by a unit test, which is why `mutate_0426`'s M1/M2, `mutate_0443`
# and `mutate_0469`'s M11 all name interp tests explicitly rather than relying on a drift.
#
# WHAT THIS FILE CHECKS ABOUT ITSELF. The table above is a number written down, and a number
# written down twice will disagree with itself. So this file READS ITS OWN HEADER and
# fails if what it measured differs from what the header claims. The header is therefore a
# CHECKED claim, not a comment -- and it cannot go stale against the analyzer, because the
# analyzer is what the check compares it to.
#
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File _verify/dir2_behavior_reach.ps1
$ErrorActionPreference = 'Continue'
$root = if ($Root) { $Root } else { Split-Path -Parent $PSScriptRoot }
$repos = Join-Path $root '.repos'
$wasm = Join-Path $root '_build\wasm\debug\build\moonbit_static_analysis.wasm'

# THE PRINTED COUNT, NOT THE TOTAL. The analyzer prints a finding one per line when it can
# HIDE another finding -- when its region lies inside some function's extent -- and counts
# the rest BY SHAPE. So "printed lines" and "findings" are two different numbers, and a
# table that says "findings" while counting printed lines is a table with the wrong name.
#
# The cap is raised here for the same reason the release gate raises it: at the default
# cap the count is a property of the CAP, not of the corpus, and a cap that changes makes
# the number move without anything about the analyzer changing. The SUMMARY line is read
# and printed beside it so the reader can see printed-vs-total instead of trusting one.
$rx = '\(([A-Za-z]+)\)\s*\[([a-z+\-]+)(, MSA-\d{3}, (high|low|undecided))?\]\s*$'

function Get-Findings([string]$dir) {
  # `--no-auto-fetch-deps` IS PASSED HERE, and it is not optional. Without it the
  # analyzer runs `moon fetch` for every import in a corpus's `moon.mod`, and
  # `moon fetch` deposits under the process CWD -- which for this stage is the
  # repository root, so the fetch would write into the very `.repos/` tree the
  # numbers below are measured against. A release stage that can reach the
  # network is a release stage whose result depends on the network, and a
  # release stage that can rewrite the corpus it measures is a release stage
  # whose result depends on what it rewrote. `release.ps1` states the rule for
  # its own scan; this stage is a release stage now, so it states it too.
  $out = & 'C:\Users\31379\.moon\bin\moonrun.exe' $wasm $dir --extern-iface-dir $repos --no-auto-fetch-deps --findings-shown-per-file 1000000 2>&1 | Out-String
  # THE SCAN FETCHED NOTHING, and this is the check that says so. The analyzer
  # prints a `FETCH` line when it goes to the network for a dependency, and
  # `moon fetch` deposits under the process CWD -- the repository root here --
  # so a fetch would rewrite the very `.repos/` tree this stage measures.
  # `--no-auto-fetch-deps` is what stops it; this line is what notices if it
  # stops being passed.
  if ($out -match '(?m)^FETCH') {
    Write-Output ('  FAIL: the scan FETCHED -- ' + $dir + ' would be rewritten by the scan itself.')
    exit 1
  }
  $total = 0; $behav = 0; $only = 0
  $summary = 0
  foreach ($ln in ($out -split "`n")) {
    # 0507. The bracket carries the lenses, the family's stable id and the
    # confidence. The LENS TAG is the first comma-separated part; matching the
    # whole bracket would make every finding UNMATCHED and the count zero.
    if ($ln -notmatch $rx) { continue }
    $total++
    $lenses = $Matches[2] -split '\+'
    $hasB = $lenses -contains 'behavior'
    if ($hasB) { $behav++ }
    if ($hasB -and -not ($lenses -contains 'structural') -and -not ($lenses -contains 'type')) { $only++ }
  }
  foreach ($ln in ($out -split "`n")) {
    if ($ln -match '\bSUMMARY\b.*\btotal=(\d+)') { $summary = [int]$Matches[1] }
  }
  return @{ total = $total; behav = $behav; only = $only; summary = $summary; raw = $out }
}

Write-Output '=== POSITIVE CONTROL: the tag IS emitted, and this counter CAN see it ==='
$c = Join-Path $env:TEMP ('dir2ctrl_' + [guid]::NewGuid().ToString('N').Substring(0,8))
New-Item -ItemType Directory -Force -Path $c | Out-Null
[IO.File]::WriteAllText((Join-Path $c 'moon.mod'), "name = `"dir2/ctrl`"`n`nversion = `"0.1.0`"`n")
[IO.File]::WriteAllText((Join-Path $c 'moon.pkg'), "supported_targets = `"+all`"`n")
[IO.File]::WriteAllText((Join-Path $c 'subject.mbt'), "fn build() -> Unit {`n  no_such_helper()`n}`nbuild()`n")
$r = Get-Findings $c
Write-Output ("  control: findings={0} with-behavior={1} behavior-ONLY={2}" -f $r.total, $r.behav, $r.only)
if ($r.behav -eq 0) {
  Write-Output '  *** THE CONTROL FAILED: the behavior tag is not being counted at all. ***'
  Write-Output '      Every number below would be a confident zero. Stop here.'
  exit 1
}
Write-Output '  control OK: the counter sees behavior findings, so a zero elsewhere is real.'
Write-Output ''

Write-Output '=== THE CORPUS QUESTION: does ANY pinned corpus exercise the lens? ==='
$TARGETS = [ordered]@{
  'moui'            = 'wzzc-dev\moui\0.1.12'
  'moonbit_labeler' = 'riantr\moonbit_labeler\0.2.13'
  'moonbit_image'   = 'riantr\moonbit_image\0.3.7'
  'async'           = 'moonbitlang\async\0.22.4'
  'proton'          = 'moonbit-community\proton\0.3.4'
  'proton_contract' = 'moonbit-community\proton_contract\0.3.4'
  'moonbit_core'    = 'moonbitlang\core\0.1.20261126+3c0520448'
}
$gt = 0; $gb = 0; $go = 0; $gs = 0
$measured = [ordered]@{}
foreach ($k in $TARGETS.Keys) {
  $r = Get-Findings (Join-Path $repos $TARGETS[$k])
  Write-Output ("  {0,-16} printed={1,-6} total={2,-6} with-behavior={3,-4} behavior-ONLY={4}" -f $k, $r.total, $r.summary, $r.behav, $r.only)
  $measured[$k] = @{ printed = $r.total; total = $r.summary; behav = $r.behav; only = $r.only }
  $gt += $r.total; $gs += $r.summary; $gb += $r.behav; $go += $r.only
}
Write-Output ("  {0,-16} printed={1,-6} total={2,-6} with-behavior={3,-4} behavior-ONLY={4}" -f 'ALL SEVEN', $gt, $gs, $gb, $go)
Write-Output ''

# --- THE HEADER IS A CHECKED CLAIM ------------------------------------------------
#
# The table at the top of this file is read back and compared with what was just
# measured. A table that is only a comment rots silently -- and this one had already
# rotted: it still carried the Oct-17 numbers (7493 in total) while the analyzer that
# produces them had moved on twice. The check below is what stops it happening again.
$headerPath = $PSCommandPath
$headerTxt = [System.IO.File]::ReadAllText($headerPath, [System.Text.Encoding]::UTF8)
$bad = 0
foreach ($k in $measured.Keys) {
  $m = $measured[$k]
  # The header row names what each number IS, so the row cannot be read as something it is
  # not:   <corpus>  printed <n>  total <n>  behavior <n>  [only <n>]
  $rxRow = '(?m)^#\s+' + [regex]::Escape($k) + '\s+printed\s+(\d+)\s+total\s+(\d+)\s+behavior\s+(\d+)(?:\s+only\s+(\d+))?\s*$'
  $mm = [regex]::Match($headerTxt, $rxRow)
  if (-not $mm.Success) {
    Write-Output ('  FAIL: the header has no row for ' + $k + ' -- the table and the measurement disagree about WHICH corpora exist.')
    $bad++
    continue
  }
  $hPrinted = [int]$mm.Groups[1].Value
  $hTotal   = [int]$mm.Groups[2].Value
  $hBehav   = [int]$mm.Groups[3].Value
  $hOnly    = 0
  if ($mm.Groups[4].Success) { $hOnly = [int]$mm.Groups[4].Value }
  if ($hPrinted -ne $m.printed -or $hTotal -ne $m.total -or $hBehav -ne $m.behav -or $hOnly -ne $m.only) {
    Write-Output ('  FAIL: the header says ' + $k + ' printed=' + $hPrinted + ' total=' + $hTotal + ' behavior=' + $hBehav + ' only=' + $hOnly +
                  '; the measurement says printed=' + $m.printed + ' total=' + $m.total + ' behavior=' + $m.behav + ' only=' + $m.only + '.')
    $bad++
  } else {
    Write-Output ('  {0,-16} the header agrees: printed={1} total={2} behavior={3} only={4}' -f $k, $hPrinted, $hTotal, $hBehav, $hOnly)
  }
}
Write-Output ''
if ($bad -gt 0) {
  Write-Output ('GATE FAILED: ' + $bad + ' header row(s) disagree with the measurement.')
  Write-Output '  The table at the top of this file is a CHECKED claim, and it is wrong.'
  Write-Output '  Correct it to the measured numbers above, and say WHY it moved.'
  exit 1
}
Write-Output 'GATE OK: the header table IS what the analyzer produces today.'

if ($gb -eq 0) {
  Write-Output 'MEASURED: the behavior lens contributes NOTHING on any pinned corpus.'
  Write-Output 'That is the Direction 2 answer, and it is a VERIFICATION gap, not a bug:'
  Write-Output 'the six SUMMARY lines this gate pins carry no signal about interp.mbt.'
  Write-Output 'The next step is a DECISION, not a fix -- see the header.'
  exit 0
}
Write-Output ("MEASURED: {0} findings carry the behavior lens, {1} of them behavior-ONLY." -f $gb, $go)
Write-Output 'The lens IS observable -- on moonbit_core, and only there. The six older corpora'
Write-Output 'still carry none, which is what makes this a VERIFICATION gap on those six.'
exit 0
