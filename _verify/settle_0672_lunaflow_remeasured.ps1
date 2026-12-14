# settle_0672_lunaflow_remeasured.ps1 -- THE PIN IS A MEASUREMENT OF THE COMMITTED
# BYTES, AND THERE ARE TWO MEASUREMENTS IN THIS RECORD, NOT ONE.
#
# WHAT THIS SETTLES. Increment 0672 did not change one line of the analyzer. It
# re-measured a published record because somebody ELSE's package moved forward:
#
#     the record named   riantr/LunaFlow@0.1.40   (78 files, 75 parsed)
#     the registry serves riantr/LunaFlow@0.1.44  (88 files, 85 parsed)
#
# and it had to re-measure TWO things, because the red was about two:
#
#   1. THE ANALYZER'S ROW. Files, parsed, actionable, notices, unreliable,
#      withheld, unchecked, total, the percentage, and the three row-level
#      attributions (where the actionable findings are, which file carries the
#      most raw findings, and that `src/` carries none).
#
#   2. THE COMPILER'S ROW. `moon check --target all` over the SAME fetched tree
#      answered 93 warnings on 0.1.40 and 100 on 0.1.44 -- under the SAME moonc
#      (`1.0.0-rc2+ca74ebe6d`, which is this file's `$CORE_REGATED`). So that
#      number moved with the TREE and not with the compiler, and re-pinning only
#      the first row would have left the gate red on the second.
#
# EVERY ROW HAS A CONTROL BESIDE IT, and two of them are why this file exists:
#
#   A5 is the control for A3. The percentage is the ANALYZER'S OWN, taken from
#   its own `PARSED` line, and the analyzer TRUNCATES it (`parsed * 1000 /
#   files`). A pin that recomputed the percentage would carry the ROUNDED
#   value, and the row derives both derivations and checks the pin against the
#   truncation -- so a recomputed pin is caught on every corpus where the two
#   derivations differ. 85 of 88 is 96.5909 per cent, which ROUNDS to 96.6 and
#   TRUNCATES to 96.5, and the analyzer prints 96.5.
#
#   0673. AND THIS RELEASE'S OWN RECORD IS 91 OF 93, WHICH IS 97.8494 PER CENT --
#   A REGION WHERE THE TWO DERIVATIONS AGREE. It TRUNCATES to 97.8, which is the
#   analyzer's own rule and what it prints, and it also ROUNDS to 97.8. The old
#   row required the two derivations to DISAGREE, so on this corpus it went red
#   on a pin that is exactly right, and the control was empty: a pin that
#   recomputed the percentage would have carried the same number and there would
#   have been nothing to catch. The row now checks the truncation -- the rule
#   the analyzer actually uses (`src/sa/main.mbt`) -- and SAYS which case the
#   corpus is, rather than going red on a pin that is right.
#
#   IT IS ALSO A CONTROL THAT WAS NEVER RUN ON THIS CORPUS, because the corpus
#   moved and the row was not measured on the new one until now. The point of
#   the record is that it names what the registry serves; a record that names a
#   version that has moved on is stale even when the numbers happen not to have
#   moved.
#
#   C2 is the control for "the note is not the bytes". The provenance paragraph
#   this increment found in `release.ps1` still carried a sha256 for a capture
#   that had been RE-TAKEN since -- same size (32,796 bytes), same line count
#   (430), different bytes. A size and a line count are not identity. So the
#   hash of THIS capture is written beside the pin, and re-hashed there.
#
# This file parses the capture with its OWN readers (the gate has its own), so
# that two implementations have to agree: a settle that quoted the gate would
# prove nothing about the gate.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File _verify\settle_0672_lunaflow_remeasured.ps1
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$relPath = Join-Path $root '_verify\release.ps1'
$fixDir = Join-Path $root '_verify\fixtures'

if (-not (Test-Path -LiteralPath $relPath)) {
  Write-Output ('ABORT: release.ps1 is not there: ' + $relPath)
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
  Write-Output ('  {0,-6} {1,-9} want {2} / got {3}' -f $Row, 'FAIL', $Want, $Got)
  Write-Output ('  {0,-6} {1,-9} {2}' -f '', '', $Detail)
}

# --------------------------------------------------------------- the two pins ---
# Anchored to the ASSIGNMENT, never to a line that MENTIONS the pin: release.ps1
# QUOTES old pins in its own comments, and a quoted pin read as the pin is a
# record reported as a disagreement with itself (0657 measured that).
$rel = [System.IO.File]::ReadAllText($relPath, [System.Text.Encoding]::UTF8)
$scanM = [regex]::Match($rel, "(?m)^\`$LUNAFLOW_SCAN\s*=\s*'([^']*)'")
$chkM = [regex]::Match($rel, "(?m)^\`$LUNAFLOW_MOONCHECK\s*=\s*'([^']*)'")
if (-not $scanM.Success) {
  Write-Output 'ABORT: release.ps1 carries no $LUNAFLOW_SCAN pin.'
  exit 1
}
if (-not $chkM.Success) {
  Write-Output 'ABORT: release.ps1 carries no $LUNAFLOW_MOONCHECK pin.'
  exit 1
}

$pin = @{}
foreach ($part in ($scanM.Groups[1].Value -split '\|')) {
  $kv = $part -split '=', 2
  if ($kv.Count -eq 2) { $pin[$kv[0].Trim()] = $kv[1].Trim() }
}
$chk = @{}
foreach ($part in ($chkM.Groups[1].Value -split '\|')) {
  $kv = $part -split '=', 2
  if ($kv.Count -eq 2) { $chk[$kv[0].Trim()] = $kv[1].Trim() }
}

foreach ($k in @('analyzer', 'corpus', 'files', 'parsed', 'pct', 'actionable', 'notices',
                 'unreliable', 'withheld', 'unchecked', 'total', 'notparse', 'src_actionable',
                 'defects_in', 'top_file', 'top_findings')) {
  if (-not $pin.ContainsKey($k)) {
    Write-Output ('ABORT: the scan pin has no field ' + $k)
    exit 1
  }
}

Write-Output ''
Write-Output ('  pin   analyzer ' + $pin['analyzer'] + '  corpus ' + $pin['corpus'])
Write-Output ('        files ' + $pin['files'] + '  parsed ' + $pin['parsed'] + '  actionable ' + $pin['actionable'] + '  notices ' + $pin['notices'])
Write-Output ('  check warnings ' + $chk['warnings'] + '  errors ' + $chk['errors'])
Write-Output ''

# ---------------------------------------------------------- A. the evidence ---
$capName = 'lunaflow_scan_' + $pin['analyzer'] + '_' + $pin['corpus'] + '.out'
$caps = @(Get-ChildItem -LiteralPath $fixDir -Filter 'lunaflow_scan_*' -File -ErrorAction SilentlyContinue)
if ($caps.Count -eq 1 -and $caps[0].Name -eq $capName) {
  Say-OK 'A1' ('the record has exactly one capture, and its name carries both versions: ' + $capName)
} else {
  Say-Bad 'A1' ('one file named ' + $capName) (($caps | ForEach-Object { $_.Name }) -join ', ') `
    'the file name carries both versions; two captures are two records for one pin, and a name that disagrees with the pin is evidence for a different record'
  Write-Output ('ABORT: there is no single capture to read.')
  exit 1
}
$capPath = $caps[0].FullName
$bytes = [System.IO.File]::ReadAllBytes($capPath)
$text = [System.Text.Encoding]::UTF8.GetString($bytes)
$lines = $text -split "`n"

$cr = $text.Contains("`r")
$bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
if ((-not $cr) -and (-not $bom)) {
  Say-OK 'A2' ('the capture is ' + $bytes.Length + ' bytes, ' + ($lines.Count - 1) + ' lines, LF, no BOM')
} else {
  Say-Bad 'A2' 'LF and no BOM' ('CR=' + $cr + ' BOM=' + $bom) 'a capture a diff cannot read is not evidence a reader can check'
}

# THE SUMMARY LINE, read with its own reader.
$summary = $null
$parsedLine = $null
$notParseLine = $null
$targetLine = $null
foreach ($l in $lines) {
  if ($l -match '^SUMMARY\s') { $summary = $l }
  elseif ($l -match '^PARSED\s') { $parsedLine = $l }
  elseif ($l -match '^NOTPARSE\s') { $notParseLine = $l }
  elseif ($l -match '^TARGET\s') { $targetLine = $l }
}
if ($null -eq $summary) {
  Write-Output 'ABORT: the capture has no SUMMARY line.'
  exit 1
}
$sum = @{}
foreach ($part in ($summary -split "`t")) {
  if ($part -match '^([a-z_]+)=(\d+)$') { $sum[$Matches[1]] = $Matches[2] }
}

$map = @(
  @{ Row = 'A3'; Key = 'files';      Field = 'files' },
  @{ Row = 'A3'; Key = 'parsed';     Field = 'parsed' },
  @{ Row = 'A3'; Key = 'actionable'; Field = 'actionable' },
  @{ Row = 'A3'; Key = 'notices';    Field = 'notices' },
  @{ Row = 'A3'; Key = 'unreliable'; Field = 'unreliable' },
  @{ Row = 'A3'; Key = 'withheld';   Field = 'withheld' },
  @{ Row = 'A3'; Key = 'unchecked';  Field = 'unchecked' },
  @{ Row = 'A3'; Key = 'total';      Field = 'total' }
)
$badSummary = 0
foreach ($m in $map) {
  $want = $pin[$m.Field]
  $got = if ($sum.ContainsKey($m.Key)) { $sum[$m.Key] } else { '<absent>' }
  if ($want -eq $got) { } else { $badSummary++ }
}
if ($badSummary -eq 0) {
  Say-OK 'A3' ('the capture''s SUMMARY reproduces all 8 of the pin''s counts (files ' + $pin['files'] + ', parsed ' + $pin['parsed'] + ', actionable ' + $pin['actionable'] + ', notices ' + $pin['notices'] + ', total ' + $pin['total'] + ')')
} else {
  Say-Bad 'A3' 'the 8 SUMMARY counts' ($badSummary.ToString() + ' field(s) differ') 'the pin is supposed to be a reading of this line'
}

# THE NOTPARSE LINE carries `notparse`, and it also carries the withheld count --
# which is why `withheld` above is checked against two independent places.
$np = '<absent>'
$npWithheld = '<absent>'
if ($null -ne $notParseLine) {
  $m2 = [regex]::Match($notParseLine, '^NOTPARSE\t(\d+) files, (\d+) finding\(s\) withheld')
  if ($m2.Success) { $np = $m2.Groups[1].Value; $npWithheld = $m2.Groups[2].Value }
}
if (($np -eq $pin['notparse']) -and ($npWithheld -eq $pin['withheld'])) {
  Say-OK 'A4' ('the NOTPARSE line names notparse ' + $np + ' and withheld ' + $npWithheld + ', which is what the pin says')
} else {
  Say-Bad 'A4' ($pin['notparse'] + '/' + $pin['withheld']) ($np + '/' + $npWithheld) 'notparse is the analyzer''s count of files it could not parse, and it is on this line, not in the SUMMARY'
}

# A5. THE PERCENTAGE, AND THE CONTROL. The pin takes the analyzer's own printed
# value. Recomputing it by ROUNDING gives a DIFFERENT number, and that is the
# point of the row: the two derivations must differ, or the control proves nothing.
#
# 0673. AND THIS RELEASE'S OWN RECORD IS IN A REGION WHERE THEY DO NOT DIFFER:
# 91 of 93 is 97.8494 per cent, which TRUNCATES to 97.8 -- the analyzer's own
# rule, and what it prints -- and which also ROUNDS to 97.8. The old row
# required the two derivations to disagree, so on this corpus it went red on a
# pin that is exactly right.
#
# WHAT THE ROW ASKS NOW IS STRICTLY STRONGER, AND NEVER WEAKER. The printed
# percentage must be the TRUNCATION of parsed/files -- the analyzer's own rule,
# `parsed * 1000 / files` in integer arithmetic (`src/sa/main.mbt`) -- and the
# pin must carry that printed value. A pin that recomputed the percentage by
# ROUNDING is rejected on every corpus where the two derivations differ, and on
# a corpus where they agree there is nothing to reject. The old row never
# checked the truncation at all, so a pin carrying a number that is neither the
# truncation nor the printed value used to pass here.
#
# 0673. AND THIS RELEASE'S OWN RECORD IS IN A REGION WHERE THEY DO NOT DIFFER:
# 91 of 93 is 97.8494 per cent, which TRUNCATES to 97.8 -- the analyzer's own
# rule, and what it prints -- and which also ROUNDS to 97.8. The old row
# required the two derivations to disagree, so on this corpus it went red on a
# pin that is exactly right.
#
# WHAT THE ROW ASKS NOW IS STRICTLY STRONGER, AND NEVER WEAKER. The printed
# percentage must be the TRUNCATION of parsed/files -- the analyzer's own rule,
# `parsed * 1000 / files` in integer arithmetic (`src/sa/main.mbt`) -- and the
# pin must carry that printed value. A pin that recomputed the percentage by
# ROUNDING is rejected on every corpus where the two derivations differ, and on
# a corpus where they agree there is nothing to reject. The old row never
# checked the truncation at all, so a pin carrying a number that is neither the
# truncation nor the printed value used to pass here.
$m3 = [regex]::Match($parsedLine, '^PARSED\t(\d+)/(\d+) files understood \(([0-9.]+)%\)')
if (-not $m3.Success) {
  Say-Bad 'A5' 'a PARSED line with a percentage' $parsedLine 'without it there is no printed percentage to take'
} else {
  $pNum = [double]$m3.Groups[1].Value
  $pDen = [double]$m3.Groups[2].Value
  $printed = $m3.Groups[3].Value
  $exact = 100.0 * $pNum / $pDen
  # THE DECIMAL POINT IS NOT THE MACHINE'S TO CHOOSE. A culture whose decimal
  # separator is a comma would format this as `96,6` and then "differ" from the
  # analyzer's `96.5` on the SEPARATOR rather than on the VALUE -- a control that
  # goes red for a reason that has nothing to do with what it checks.
  $inv = [System.Globalization.CultureInfo]::InvariantCulture
  $rounded = ([math]::Round($exact, 1)).ToString('0.0', $inv)
  # THE ANALYZER'S OWN RULE, in the analyzer's own integer arithmetic:
  # `parsed * 1000 / files`, printed as `pct / 10`.`pct % 10`.
  $tenths = [math]::Floor(1000.0 * $pNum / $pDen)
  $truncated = ([math]::Floor($tenths / 10)).ToString('0') + '.' + ($tenths % 10).ToString('0')
  if (($printed -eq $pin['pct']) -and ($truncated -eq $printed)) {
    if ($rounded -ne $printed) {
      Say-OK 'A5' ('the pin carries the analyzer''s own printed ' + $printed + '%; recomputing it would ROUND ' + $pNum + '/' + $pDen + ' (' + $exact.ToString('0.0000', $inv) + '%) to ' + $rounded + ', so the percentage cannot be derived, only read')
    } else {
      Say-OK 'A5' ('the pin carries the analyzer''s own printed ' + $printed + '%, which is the TRUNCATION of ' + $pNum + '/' + $pDen + ' (' + $exact.ToString('0.0000', $inv) + '%) -- the analyzer''s own rule, and the row checks it. ON THIS CORPUS THE ROUNDING HAPPENS TO AGREE (' + $rounded + '), so the two derivations do not disagree and the stronger claim ("cannot be derived, only read") cannot be DEMONSTRATED here; a pin that recomputed the percentage would be caught on every corpus where they differ.')
    }
  } else {
    Say-Bad 'A5' ('printed ' + $pin['pct'] + '%, and the truncation of parsed/files') ('printed ' + $printed + '%, truncation ' + $truncated) 'the percentage is the analyzer''s own and the analyzer truncates it: a pin carrying anything else is a re-derivation, not a reading'
  }
}

# THE ROW-LEVEL ATTRIBUTIONS. These are claims about WHICH files, so they cannot
# come from the SUMMARY line at all.
$rowCount = 0
$srcDefects = 0
$defectFiles = @()
$topFile = ''
$topN = -1
$rowDefects = 0
$rowNotices = 0
$stripPat = '^\.repos/riantr/LunaFlow/' + [regex]::Escape($pin['corpus']) + '/'
foreach ($l in $lines) {
  $f = $l -split "`t"
  if ($f.Count -lt 4) { continue }
  if (@('CLEAN', 'FOUND', 'PARTIAL') -notcontains $f[0]) { continue }
  $rowCount++
  $d = 0; $n = 0
  for ($i = 2; $i -lt ($f.Count - 1); $i++) {
    if ($f[$i] -match '^defects=(\d+)$') { $d = [int]$Matches[1] }
    elseif ($f[$i] -match '^notices=(\d+)$') { $n = [int]$Matches[1] }
  }
  $p = $f[$f.Count - 1]
  $rowDefects += $d
  $rowNotices += $n
  if ($p -match '/src/') { $srcDefects += $d }
  if ($d -gt 0) { $defectFiles += $p }
  if (($d + $n) -gt $topN) { $topN = $d + $n; $topFile = $p }
}
$topRel = $topFile -replace $stripPat, ''
$defectRel = ''
if ($defectFiles.Count -eq 1) { $defectRel = $defectFiles[0] -replace $stripPat, '' }

$attr = 0
$detail = @()
if ([string]$srcDefects -eq $pin['src_actionable']) { } else { $attr++; $detail += ('src ' + $srcDefects) }
if ($defectRel -eq $pin['defects_in']) { } else { $attr++; $detail += ('defects_in ' + $defectRel) }
if ($topRel -eq $pin['top_file'] -and [string]$topN -eq $pin['top_findings']) { } else { $attr++; $detail += ('top ' + $topRel + ' at ' + $topN) }
if ($attr -eq 0) {
  Say-OK 'A6' ('the row-level attributions hold: src/ carries ' + $srcDefects + ' actionable finding(s), all of them in `' + $defectRel + '`, and the largest raw-finding file is `' + $topRel + '` at ' + $topN)
} else {
  Say-Bad 'A6' ($pin['src_actionable'] + ' / ' + $pin['defects_in'] + ' / ' + $pin['top_file'] + ' at ' + $pin['top_findings']) ($detail -join '; ') 'these are claims about WHICH files, so they cannot be read off the SUMMARY line'
}

# A7. THE CAPTURE'S ARITHMETIC CLOSES. Two independent ways to get the same two
# numbers: the SUMMARY's own columns, and the per-file rows added up.
$sumA = [int]$sum['actionable'] + [int]$sum['notices'] + [int]$sum['unreliable']
$sumB = [int]$sum['parsed'] + [int]$pin['notparse']
if (($sumA -eq [int]$sum['total']) -and ($sumB -eq [int]$sum['files']) -and
    ($rowCount -eq [int]$sum['files']) -and ($rowDefects -eq [int]$sum['actionable']) -and
    ($rowNotices -eq [int]$sum['notices'])) {
  Say-OK 'A7' ('the arithmetic closes: ' + $sumA + ' = ' + $sum['total'] + ', ' + $sumB + ' = ' + $sum['files'] + ', and the ' + $rowCount + ' per-file rows add up to defects ' + $rowDefects + ' / notices ' + $rowNotices)
} else {
  Say-Bad 'A7' 'the columns and the rows agree' ('actionable+notices+unreliable=' + $sumA + ', parsed+notparse=' + $sumB + ', rows=' + $rowCount + ', row defects=' + $rowDefects + ', row notices=' + $rowNotices) 'a capture whose own totals do not close is not evidence for anything'
}

# A8. THE CONTROL FOR A3: a pin with one count moved must be REJECTED. A row
# that cannot go red is a comment.
$mutant = $pin['files']
$decoy = [string]([int]$mutant + 1)
$controlCaught = ($decoy -ne $sum['files'])
if ($controlCaught) {
  Say-OK 'A8' ('the control: a pin that said files=' + $decoy + ' would be rejected by A3, which reads ' + $sum['files'] + ' from the SUMMARY')
} else {
  Say-Bad 'A8' 'a decoy that differs from the capture' $decoy 'the comparison in A3 is not reading the capture at all'
}

# ------------------------------------ B. the compiler's row is a SECOND row ---
$chkKeys = @($chk.Keys | Sort-Object)
$capKeys = @('files', 'parsed', 'actionable', 'notices', 'unreliable', 'withheld', 'unchecked', 'total')
$shared = @($chkKeys | Where-Object { $capKeys -contains $_ })
# THE COMPILER'S ROW HAS ITS OWN SHAPE, and it is that shape which must be absent,
# not the WORD. MEASURED: the capture carries the word `warning` -- on a line of its
# own (`138:3 - warning: the value bound to 'x' is read on no path ...`), because a
# DEAD STORE is a warning in the ANALYZER's vocabulary too. A check that greps for
# the word would go red on the evidence for the wrong reason. What the capture
# cannot contain is the compiler's summary -- `(N warnings, M errors)` -- because
# that line is printed by `moon check`, and `moon check` never ran inside this scan.
$chkShape = ($text -match '\(\d+ warnings?, \d+ errors?\)')
if (($shared.Count -eq 0) -and (-not $chkShape)) {
  Say-OK 'B1' ('the compiler''s row shares no field name with the scan''s (' + ($chkKeys -join '/') + ' against 8 counts), and the capture carries no compiler summary of the shape (N warnings, M errors) -- so the ' + $chk['warnings'] + '/0 cannot have been read out of it')
} else {
  Say-Bad 'B1' 'no shared field name and no (N warnings, M errors) line in the capture' ('shared: ' + ($shared -join ',') + '; compiler summary present: ' + $chkShape) 'the two rows are two measurements; if one could be read out of the other they would not be'
}

$enChk = '**' + $chk['warnings'] + ' warnings and no error**'
$zhChk = '**' + $chk['warnings'] + ' 条 warning、零条 error**'
$enTop = '`' + $pin['top_file'] + '` at **' + $pin['top_findings'] + '** findings'
$zhTop = '`' + $pin['top_file'] + '`，**' + $pin['top_findings'] + '** 条发现'
$docPairs = @(
  @{ F = 'README.md';    S = ('riantr/LunaFlow@' + $pin['corpus']); N = 'the corpus coordinate' },
  @{ F = 'README.md';    S = ('**' + $pin['parsed'] + ' parsed (' + $pin['pct'] + '%), ' + $pin['actionable'] + ' actionable**'); N = 'the parsed/actionable row' },
  @{ F = 'README.md';    S = $enChk; N = 'the compiler row' },
  @{ F = 'README.md';    S = $enTop; N = 'the largest raw-finding file' },
  @{ F = 'README.zh.md'; S = ('riantr/LunaFlow@' + $pin['corpus']); N = 'the corpus coordinate (zh)' },
  @{ F = 'README.zh.md'; S = ('**解析 ' + $pin['parsed'] + ' 个（' + $pin['pct'] + '%），actionable ' + $pin['actionable'] + ' 条**'); N = 'the parsed/actionable row (zh)' },
  @{ F = 'README.zh.md'; S = $zhChk; N = 'the compiler row (zh)' },
  @{ F = 'README.zh.md'; S = $zhTop; N = 'the largest raw-finding file (zh)' }
)
$docBad = @()
foreach ($d in $docPairs) {
  $p = Join-Path $root $d.F
  if (-not (Test-Path -LiteralPath $p)) { $docBad += ($d.F + ' missing'); continue }
  $collapsed = [regex]::Replace([System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8), '\s+', ' ')
  if (-not $collapsed.Contains($d.S)) { $docBad += ($d.F + ': ' + $d.N) }
}
if ($docBad.Count -eq 0) {
  Say-OK 'B2' ('both READMEs quote BOTH rows with the numbers the pins carry: the analyzer''s row and the compiler''s ' + $chk['warnings'] + '/0 -- re-pinning either one moves a document')
} else {
  Say-Bad 'B2' 'both documents quoting both rows' ($docBad -join '; ') 'a pin the documents do not quote is a number nobody publishes'
}

# ---------------------------------------------------- C. the name and the bytes ---
if ($null -ne $targetLine) {
  $consists = $targetLine.Contains('riantr/LunaFlow@' + $pin['corpus'])
  if ($consists) {
    Say-OK 'C1' ('the capture names its own tree in the text (' + ($targetLine.Trim()) + '), so a reader can tell what the bytes are about without trusting the file name')
  } else {
    Say-Bad 'C1' ('a TARGET line naming riantr/LunaFlow@' + $pin['corpus']) ($targetLine.Trim()) 'the file name and the line inside it have to agree'
  }
} else {
  Say-Bad 'C1' 'a TARGET line' '<absent>' 'without it the capture does not say which tree it measured'
}

# C2. THE HASH, RE-TAKEN. The comment this increment found carried the hash of a
# capture that had already been re-taken -- same size, same line count, different
# bytes -- so the hash is written beside the pin and re-hashed here.
$hashM = [regex]::Match($rel, "(?m)^#\s+the capture's sha256\s+([0-9a-fA-F]{64})\s*$")
$actualHash = (Get-FileHash -LiteralPath $capPath -Algorithm SHA256).Hash.ToLowerInvariant()
if (-not $hashM.Success) {
  Say-Bad 'C2' "a line '# the capture's sha256 <64 hex>' beside the pin" 'no such line' 'a provenance note without the hash is a note that survives the bytes changing'
} elseif ($hashM.Groups[1].Value.ToLowerInvariant() -eq $actualHash) {
  Say-OK 'C2' ('the note beside the pin records this capture''s sha256, and re-hashing the file reproduces it (' + $actualHash.Substring(0, 16) + '...)')
} else {
  Say-Bad 'C2' $hashM.Groups[1].Value $actualHash 'the recorded hash and the bytes disagree: the note is stale, or it describes a capture that is no longer the committed one'
}

Write-Output ''
if ($fail -gt 0) {
  Write-Output ('ABORT: ' + $fail + ' of ' + $rows + ' row(s) did not match. The record is not settled.')
  exit 1
}
Write-Output ('GATE OK: ' + $rows + ' rows. The pin re-derives from the committed capture field by field, the compiler''s row is a separate measurement that the capture cannot contain, and the hash beside the pin is the hash of these bytes.')
exit 0
