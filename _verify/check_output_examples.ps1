param([switch]$SelfTest, [string]$Root = '')
$ErrorActionPreference = 'Continue'
# THE SHIPPED SCANNER OUTPUT, AS A GATE.
#
# WHY THIS EXISTS. TWO of the three documents that ship with this repository show
# the SCANNER'S OWN OUTPUT -- `README.md`, `README.zh.md` and the root `SKILL.md`
# each carry a block of lines the scanner prints. And nothing was reading those
# blocks.
#
# MEASURED 0663, and the three blocks had all drifted, in three different ways:
#
#   1. THE SHAPE HAD MOVED. The blocks showed a `CLEAN`/`FOUND`/`PARTIAL` row
#      with no `unchecked=` field, and a `SUMMARY` whose parenthetical had lost
#      its third clause ("unchecked calls are not findings"). The tool prints
#      those fields; the documents had stopped showing them.
#   2. THE SEVERITY HAD MOVED. The root `SKILL.md` showed a finding as
#      `12:3 - error: ... (UndefinedName) [behavior]`, and the tool prints
#      `notice:` with a family id and a confidence in the tag. This is the SAME
#      defect 0620 found in `src/cli/SKILL.md` and 0662 found in the two READMEs
#      -- and this file was never in either scope.
#   3. TWO SCANS WERE ADJACENT. The two READMEs showed a scanner block whose
#      `SUMMARY` said `notices=212` and, a few lines below, a `NOTICES` table
#      whose `TOTAL` said `notices=14081` -- while the prose between them says
#      "the table's `notices` is the SUMMARY's `notices`". Two blocks from two
#      different corpora sat next to each other and the document said they were
#      one scan.
#
# WHY NOBODY NOTICED. The gate that holds the CLI's own example
# (`check_cli_output.ps1`) reads the DEMO output -- the block the CLI marks with
# `=== <file> ===` -- and it does not read these blocks. The gate that derives
# the published NUMBERS (`check_readme_links.ps1`) reads the numbers, and it
# never asked whether the lines around them were lines the tool prints. LOOP
# RULE 18 already said it: "a section of a shipped document that shows the
# tool's output IS a second implementation of the tool's output" -- and 0620
# applied that to one file, 0662 to two more, and to none of these.
#
# WHAT IT CHECKS, in one sentence: every line the shipped documents show as the
# SCANNER'S OUTPUT is a line the scanner prints, and the numbers on two
# different lines of one document come from the SAME scan.
#
# THE SCAN IS THE PINNED CORPUS, AND IT IS SCANNED WITH A REPOSITORY-RELATIVE
# PATH. The tool prints the target the way it was given it, so a relative path
# is what makes the documents portable AND what makes them checkable: the block
# in the document says `.repos\moonbitlang\core\...` and the gate re-scans that
# same relative path and gets the same line. The corpus and its pin are read
# OUT OF `_verify/release.ps1`, so this gate cannot drift away from the corpus
# stage's own pin.
#
# THE SCOPE IS THE BARE FENCES WHOSE FIRST LINE IS A SCANNER ROW. A README
# carries bare fences that are not output at all -- a package layout, a taint
# example, a set of SSA equations -- so the block is picked by the KIND of its
# first line, not by being a fence.
#
# `METRICS` IS DELIBERATELY NOT ONE OF THE KINDS. The `--metrics` block in
# `SKILL.md` is the ANALYZER'S OWN TREE, not this corpus, and its rows are
# abbreviated with a trailing `(...)`; it is pinned from the release gate's own
# pins by `check_readme_links.ps1` (0618), which is the gate that holds it.
#
# A DOCUMENT THAT SHOWS NO SCANNER OUTPUT IS A DOCUMENT THIS GATE CHECKED
# NOTHING IN, and a check that measured nothing is not a green light -- so a
# deleted block is a failure, not a silence.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File _verify\check_output_examples.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File _verify\check_output_examples.ps1 -SelfTest

$root = if ($Root) { $Root } else { Split-Path -Parent $PSScriptRoot }

# THE DOCUMENTS THAT SHOW THE SCANNER'S OUTPUT.
$OUTPUT_DOCS = @(
  @{ Rel = 'README.md';    Label = 'README.md' },
  @{ Rel = 'README.zh.md'; Label = 'README.zh.md' },
  @{ Rel = 'SKILL.md';     Label = 'SKILL.md' }
)

# THE ROW KINDS A SCAN PRINTS, and so the kinds of block this gate reads.
$script:KindRe = '^(TARGET|WALKING|SCANNED|IFACE|PRIVTAB|CLEAN|FOUND|PARTIAL|PARSED|BYKIND|NOTPARSE|NOTICES|SUMMARY|EXCLUDE)\t'

# --- the corpus, read out of the release gate's own pins -------------------------
# THE CORPUS AND ITS PIN ARE NOT WRITTEN HERE. They are read out of
# `_verify/release.ps1`, which is where the corpus stage measures them -- so a
# corpus that moves moves this gate with it, instead of leaving it scanning a
# tree that is no longer the one the gate publishes.
function Get-CorpusSpec {
  param([string]$RootPath)
  $relPath = Join-Path $RootPath '_verify\release.ps1'
  if (-not (Test-Path -LiteralPath $relPath)) { return $null }
  $txt = [System.IO.File]::ReadAllText($relPath, [Text.Encoding]::UTF8)
  $pin = [regex]::Match($txt, "'moonbit_core'\s*=\s*'(files=[^']*)'")
  $tgt = [regex]::Match($txt, "'moonbit_core'\s*=\s*'([^']*\\[^']*)'")
  if (-not $pin.Success -or -not $tgt.Success) { return $null }
  # THE PATH IS RELATIVE TO THE REPOSITORY ROOT, and it is a BACKSLASH path --
  # the corpus stage of the release gate joins `$repos` with one, and the tool
  # prints the target the way it was given it.
  return @{ Pin = $pin.Groups[1].Value; Rel = ('.repos\' + $tgt.Groups[1].Value) }
}

# --- the tool's own output ------------------------------------------------------
# THE SCAN RUNS THE WASM THE RELEASE GATE BUILDS -- `_build\wasm\debug\build\...`,
# the same artifact the corpus stage measures with -- and the OUTPUT GOES TO A
# FILE that is read back as UTF-8, because a detached process with no console
# decodes a native command's output with the ANSI code page.
function Get-ScanOutput {
  param([string]$RootPath, [string]$CorpusRel)
  $wasm = Join-Path $RootPath '_build\wasm\debug\build\moonbit_static_analysis.wasm'
  $moonrun = Join-Path $env:USERPROFILE '.moon\bin\moonrun.exe'
  if (-not (Test-Path -LiteralPath $wasm)) { return $null }
  if (-not (Test-Path -LiteralPath $moonrun)) { return $null }
  $dir = Join-Path $env:TEMP ('scanout_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $out = Join-Path $dir 'scan.txt'
  $err = Join-Path $dir 'scan.err'
  # `--findings-shown-per-file 1000000` lifts the per-file printing cap, so the
  # printed lines are a fact about the corpus and not about the cap; and
  # `--no-auto-fetch-deps` keeps the result off the network.
  $args = @($wasm, $CorpusRel, '--extern-iface-dir', '.repos', '--no-auto-fetch-deps',
            '--findings-shown-per-file', '1000000', '--metrics')
  # A PATH WITH A SPACE HAS TO BE QUOTED, or the argument arrives in two pieces.
  for ($i = 0; $i -lt $args.Count; $i++) {
    if ($args[$i] -match '\s') { $args[$i] = '"' + $args[$i] + '"' }
  }
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  $proc = Start-Process -FilePath $moonrun -ArgumentList $args `
    -WorkingDirectory $RootPath -RedirectStandardOutput $out -RedirectStandardError $err `
    -NoNewWindow -Wait -PassThru
  $ErrorActionPreference = $prev
  if ($proc.ExitCode -ne 0) { return $null }
  # THE READ RETRIES, because `-Wait` waits for the PROCESS and not for the
  # redirected file's handle to be closed.
  $text = $null
  for ($i = 1; $i -le 20; $i++) {
    try {
      $text = [System.IO.File]::ReadAllText($out, [Text.Encoding]::UTF8)
      break
    } catch [System.IO.IOException] {
      if ($i -eq 20) { return $null }
      Start-Sleep -Milliseconds (100 * $i)
    }
  }
  if ($null -eq $text) { return $null }
  return $text
}

# A MESSAGE THAT SURVIVES THE CAPTURE: the release gate captures a DETACHED
# child's stdout through the ANSI code page, so a line that carries Chinese
# arrives mangled and cannot be grepped for.
function Get-SafeText {
  param([string]$Text)
  if ($null -eq $Text) { return '' }
  if ($Text -cmatch '^[\x20-\x7E]*$') { return $Text }
  $sb = New-Object System.Text.StringBuilder
  foreach ($ch in $Text.ToCharArray()) {
    $c = [int][char]$ch
    if ($c -lt 32 -or $c -gt 126) { [void]$sb.Append('\u' + $c.ToString('X4')) }
    else { [void]$sb.Append($ch) }
  }
  return $sb.ToString()
}

# --- the document's output blocks ------------------------------------------------
# THE BARE FENCES. A fence that names a language is a command or a source
# listing; a bare fence may hold the tool's output.
function Get-BareBlocks {
  param([string]$Text)
  $lines = $Text -split "`r?`n"
  $blocks = @()
  $inBlock = $false
  $bare = $false
  $cur = $null
  foreach ($ln in $lines) {
    if (-not $inBlock) {
      if ($ln -match '^```(.*)$') {
        $lang = $Matches[1].Trim()
        $inBlock = $true
        $bare = ($lang -eq '')
        if ($bare) { $cur = New-Object System.Collections.Generic.List[string] }
      }
    } else {
      if ($ln -match '^```\s*$') {
        if ($bare) { $blocks += ,($cur.ToArray()) }
        $inBlock = $false
        $bare = $false
        $cur = $null
      } elseif ($bare) {
        $cur.Add($ln)
      }
    }
  }
  # THE COMMA. `return $blocks` UNROLLS a one-element array: a document with ONE
  # bare block would come back as that block's LINES. `return ,$blocks` hands
  # the array over intact, whether it holds one block or seventeen.
  return ,$blocks
}

# THE BLOCKS THAT SHOW THE SCANNER'S OUTPUT: the bare fences whose FIRST LINE
# is a row the scanner prints.
function Get-OutputBlocks {
  param([string]$Text)
  $sel = @()
  foreach ($b in (Get-BareBlocks $Text)) {
    if ($b.Count -gt 0 -and $b[0] -match $script:KindRe) { $sel += ,$b }
  }
  return ,$sel
}

# THE SAME BLOCKS, REMOVED. This is how the self-test deletes a document's
# output and shows that the gate notices a document it is no longer reading.
function Remove-OutputBlocks {
  param([string]$Text)
  $lines = $Text -split "`r?`n"
  $keep = New-Object System.Collections.Generic.List[string]
  $i = 0
  while ($i -lt $lines.Count) {
    $ln = $lines[$i]
    if ($ln -match '^```(.*)$') {
      $lang = $Matches[1].Trim()
      if ($lang -eq '') {
        $j = $i + 1
        $body = @()
        while ($j -lt $lines.Count -and $lines[$j] -notmatch '^```\s*$') { $body += $lines[$j]; $j++ }
        if ($body.Count -gt 0 -and $body[0] -match $script:KindRe) {
          $i = $j + 1
          continue
        }
        $keep.Add($ln)
        foreach ($b in $body) { $keep.Add($b) }
        $i = $j
        continue
      }
    }
    $keep.Add($ln)
    $i++
  }
  return ($keep -join "`n")
}

# THE COMPARISON. `-cnotcontains` and not `-notcontains`: PowerShell's string
# comparison is CASE-INSENSITIVE, and this is a comparison of the tool's bytes
# against the document's bytes.
function Get-MismatchedLines {
  param([string]$DocText, [string[]]$ToolLines)
  $blocks = Get-OutputBlocks $DocText
  $bad = @()
  $bi = 0
  $checked = 0
  foreach ($b in $blocks) {
    $bi++
    foreach ($ln in $b) {
      $t = $ln.TrimEnd()
      if ($t.Trim() -eq '') { continue }
      $checked++
      if ($ToolLines -cnotcontains $t) {
        $bad += [pscustomobject]@{ Block = $bi; Line = $t }
      }
    }
  }
  return [pscustomobject]@{ Bad = $bad; Checked = $checked; Blocks = $blocks.Count }
}

# THE TWO NUMBERS THAT HAVE TO COME FROM THE SAME SCAN. A document that shows a
# `SUMMARY` and a `NOTICES` table side by side is saying its `notices` is one
# number; if the two rows carry different ones, the document is showing two
# scans and calling them one.
function Get-ScanReconciliation {
  param([string]$DocText)
  $blocks = Get-OutputBlocks $DocText
  $sum = $null
  $tab = $null
  foreach ($b in $blocks) {
    foreach ($ln in $b) {
      $t = $ln.TrimEnd()
      if ($t -match '^SUMMARY\t') { $sum = $t }
      elseif ($t -match '^NOTICES\tTOTAL\t') { $tab = $t }
    }
  }
  if (($null -eq $sum) -or ($null -eq $tab)) { return $null }
  $m1 = [regex]::Match($sum, 'notices=(\d+)')
  $m2 = [regex]::Match($tab, 'notices=(\d+)')
  if ((-not $m1.Success) -or (-not $m2.Success)) { return $null }
  return @{
    Summary = $sum; Table = $tab
    SummaryNotices = [int]$m1.Groups[1].Value
    TableNotices   = [int]$m2.Groups[1].Value
  }
}

# --- the self-test ---------------------------------------------------------------
# THE DEFECT IS IN THE DOCUMENT, so the copy that has to go red is a COPY OF THE
# DOCUMENT. The tool's output is the same in both runs -- it is the tool.
#
# THE CONTROL IS THE DOCUMENT AS IT STANDS, and it must be green: a self-test
# that only proves the gate can fail proves nothing about the gate.
if ($SelfTest) {
  Write-Output 'check the shipped scanner output -- SELF TEST'
  $bad = 0
  $checked = 0
  $expected = 0

  $spec = Get-CorpusSpec $root
  if ($null -eq $spec) {
    Write-Output '  FAIL: the corpus or its pin could not be read out of release.ps1.'
    Write-Output 'SELFTEST FAILED: 1 of 1 checks did not hold.'
    exit 1
  }
  $scanOut = Get-ScanOutput $root $spec.Rel
  if ($null -eq $scanOut) {
    Write-Output '  FAIL: the scanner could not be run, so the self-test measured nothing.'
    Write-Output 'SELFTEST FAILED: 1 of 1 checks did not hold.'
    exit 1
  }
  $toolLines = @(($scanOut -split "`r?`n") | ForEach-Object { $_.TrimEnd() })
  $summary = @($toolLines | Where-Object { $_ -match '^SUMMARY\t' })
  if ($summary.Count -ne 1) {
    Write-Output ('  FAIL: the scan printed ' + $summary.Count + ' SUMMARY rows, expected one.')
    Write-Output 'SELFTEST FAILED: 1 of 1 checks did not hold.'
    exit 1
  }
  if (-not $summary[0].StartsWith('SUMMARY' + "`t" + $spec.Pin.Replace(' ', "`t"))) {
    Write-Output ('  FAIL: the scan does not carry the corpus pin: ' + $spec.Pin)
    Write-Output 'SELFTEST FAILED: 1 of 1 checks did not hold.'
    exit 1
  }

  # EVERY DOCUMENT IS CHECKED FIVE TIMES: as it stands, with a severity moved,
  # with a second scan's number pasted in, with the output removed, and -- for a
  # document that shows a `SUMMARY` AND a `NOTICES` table -- with the two
  # reconciled against each other.
  foreach ($d in $OUTPUT_DOCS) {
    $docPath2 = Join-Path $root $d.Rel
    Write-Output ''
    Write-Output ('--- ' + $d.Label + ' ---')
    if (-not (Test-Path -LiteralPath $docPath2)) {
      Write-Output ('  FAIL: the document ' + $d.Rel + ' does not exist.')
      $bad++
      $checked++
      $expected++
      continue
    }
    $orig = [System.IO.File]::ReadAllText($docPath2, [Text.Encoding]::UTF8)

    # THE NUMBER OF CHECKS THIS DOCUMENT GETS IS COUNTED BEFORE THEY RUN, from
    # the document's own shape -- so a check that silently does not run is a
    # failure and not a smaller bill.
    $ran = 0
    $docExpect = 4
    if ($null -ne (Get-ScanReconciliation $orig)) { $docExpect++ }
    $expected += $docExpect

    # 1. THE CONTROL.
    $ctl = Get-MismatchedLines $orig $toolLines
    $ran++
    if (($ctl.Bad.Count -eq 0) -and ($ctl.Checked -gt 0)) {
      Write-Output ('  OK: the control passes (' + $ctl.Checked + ' line(s) of output checked against the scanner).')
    } else {
      Write-Output ('  FAIL: the control does NOT pass: ' + $ctl.Bad.Count + ' line(s) do not match, ' + $ctl.Checked + ' checked.')
      foreach ($m in $ctl.Bad) { Write-Output ('        block ' + $m.Block + ': ' + (Get-SafeText $m.Line)) }
      $bad++
    }
    $rec = Get-ScanReconciliation $orig
    if ($null -ne $rec) {
      $ran++
      if ($rec.SummaryNotices -eq $rec.TableNotices) {
        Write-Output ('  OK: the SUMMARY and the NOTICES table are one scan (' + $rec.SummaryNotices + ' notices).')
      } else {
        Write-Output ('  FAIL: the control does NOT reconcile: the SUMMARY says ' + $rec.SummaryNotices + ' notices and the NOTICES table says ' + $rec.TableNotices + '.')
        $bad++
      }
    }

    # 2. THE DEFECT: A SEVERITY MOVED. This is the shape of the real defect --
    # the document says `error:` where the tool says `notice:`.
    $common = @()
    foreach ($blk in (Get-OutputBlocks $orig)) {
      foreach ($ln in $blk) {
        $t = $ln.TrimEnd()
        if ($t.Trim() -eq '') { continue }
        if ($toolLines -ccontains $t) { $common += $t }
      }
    }
    $target = ''
    foreach ($t in $common) {
      if ($t -match '(error|notice|warning):') { $target = $t; break }
    }
    if ($target -eq '' -and $common.Count -gt 0) { $target = $common[0] }
    if ($target -eq '') {
      Write-Output '  FAIL: no line of the document is also a line of the scanner, so the defect could not be injected.'
      $bad++
      $ran++
    } else {
      $variant = $target
      if ($variant.Contains('notice:')) { $variant = $variant.Replace('notice:', 'error:') }
      elseif ($variant.Contains('error:')) { $variant = $variant.Replace('error:', 'warning:') }
      elseif ($variant.Contains('warning:')) { $variant = $variant.Replace('warning:', 'notice:') }
      else { $variant = $variant + ' (mutated)' }
      $mutated = $orig.Replace($target, $variant)
      $def = Get-MismatchedLines $mutated $toolLines
      $ran++
      $caught = $false
      try {
        $caught = ($def.Bad.Count -gt 0) -and ($def.Bad[0].Line -ceq $variant)
      } catch {
        Write-Output ('  FAIL: the check itself threw: ' + $_.Exception.Message)
        $caught = $false
      }
      if ($caught) {
        Write-Output ('  OK: the gate caught the moved severity and named the line: ' + (Get-SafeText $variant))
      } else {
        Write-Output ('  FAIL: the gate did NOT catch the moved severity (' + $def.Bad.Count + ' line(s) mismatched).')
        foreach ($m in $def.Bad) { Write-Output ('        block ' + $m.Block + ': ' + (Get-SafeText $m.Line)) }
        $bad++
      }
    }

    # 3. THE DEFECT: A SECOND SCAN'S NUMBER. This is the shape of the defect
    # that sat in the two READMEs: a block from another corpus next to a block
    # from this one. A document that already shows a `NOTICES` table gets that
    # row's number changed; a document that shows none gets one added -- and
    # either way the document ends up showing two scans and calling them one.
    $noticesLine = ''
    $sumLine = ''
    foreach ($blk in (Get-OutputBlocks $orig)) {
      foreach ($ln in $blk) {
        $t = $ln.TrimEnd()
        if (($noticesLine -eq '') -and ($t -match '^NOTICES\tTOTAL\t')) { $noticesLine = $t }
        if (($sumLine -eq '') -and ($t -match '^SUMMARY\t')) { $sumLine = $t }
      }
    }
    $ran++
    if ($noticesLine -ne '') {
      $other = $noticesLine -replace 'notices=\d+', 'notices=212'
      $mutated2 = $orig.Replace($noticesLine, $other)
    } elseif ($sumLine -ne '') {
      $other = 'NOTICES' + "`t" + 'TOTAL' + "`t" + 'notices=212' + "`t" + 'printed=31' + "`t" + 'aggregated=181' + "`t" + '181 of them are printed per line: the ones that can hide a finding, and the low-confidence ones, which name a place. The other 181 are counted by shape below'
      $mutated2 = $orig.Replace($sumLine, $sumLine + "`n" + $other)
    } else {
      Write-Output '  FAIL: the document shows neither a NOTICES table nor a SUMMARY, so the second scan could not be injected.'
      $bad++
      $mutated2 = $null
      $other = ''
    }
    if ($null -ne $mutated2) {
      $def2 = Get-MismatchedLines $mutated2 $toolLines
      $rec2 = Get-ScanReconciliation $mutated2
      $caught2 = ($def2.Bad.Count -gt 0) -and ($def2.Bad[0].Line -ceq $other)
      $recon2 = ($null -ne $rec2) -and ($rec2.SummaryNotices -ne $rec2.TableNotices)
      if ($caught2 -and $recon2) {
        Write-Output '  OK: the gate caught the second scan twice -- as a line the scanner does not print, and as a table that does not reconcile.'
      } else {
        Write-Output ('  FAIL: the gate did NOT catch the second scan (line caught: ' + $caught2 + ', reconciliation caught: ' + $recon2 + ').')
        foreach ($m in $def2.Bad) { Write-Output ('        block ' + $m.Block + ': ' + (Get-SafeText $m.Line)) }
        $bad++
      }
    }

    # 4. THE DEFECT: THE OUTPUT IS GONE. A gate that is no longer reading the
    # document must say so -- otherwise deleting the block is a way to turn the
    # gate off.
    $stripped = Remove-OutputBlocks $orig
    $def3 = Get-MismatchedLines $stripped $toolLines
    $ran++
    if ($def3.Blocks -eq 0) {
      Write-Output '  OK: the gate noticed the document no longer shows any scanner output.'
    } else {
      Write-Output ('  FAIL: removing the output left ' + $def3.Blocks + ' block(s) behind, so the deletion was not seen.')
      $bad++
    }
    $checked += $ran
  }

  # AND EVERY CHECK RAN. A self-test that silently skipped one of its own checks
  # is the same green light that measured nothing.
  if ($checked -ne $expected) {
    Write-Output ('  FAIL: ' + $checked + ' of ' + $expected + ' checks ran.')
    $bad++
  }

  Write-Output ''
  if ($bad -eq 0) {
    Write-Output ('SELFTEST OK: the control passed, and a shipped document whose scanner output is not what the scanner prints was caught, in ' + $OUTPUT_DOCS.Count + ' document(s).')
    exit 0
  }
  Write-Output ('SELFTEST FAILED: ' + $bad + ' of ' + $expected + ' checks did not hold.')
  exit 1
}

# --- the live check --------------------------------------------------------------
Write-Output '=== the shipped scanner output: every line of it is a line the tool prints ==='
$spec = Get-CorpusSpec $root
if ($null -eq $spec) {
  Write-Output '  FAIL: the corpus or its pin could not be read out of _verify\release.ps1.'
  exit 1
}
Write-Output ('  corpus: ' + $spec.Rel)
$scanOut = Get-ScanOutput $root $spec.Rel
if ($null -eq $scanOut) {
  Write-Output '  FAIL: the scanner could not be run, so the shipped output cannot be checked.'
  Write-Output '        Build it with `moon build --target wasm` and run this gate again.'
  exit 1
}
$toolLines = @(($scanOut -split "`r?`n") | ForEach-Object { $_.TrimEnd() })
$summary = @($toolLines | Where-Object { $_ -match '^SUMMARY\t' })
if ($summary.Count -ne 1) {
  Write-Output ('  FAIL: the scan printed ' + $summary.Count + ' SUMMARY rows, expected one.')
  exit 1
}
if (-not $summary[0].StartsWith('SUMMARY' + "`t" + $spec.Pin.Replace(' ', "`t"))) {
  Write-Output ('  FAIL: the scan does not carry the corpus pin: ' + $spec.Pin)
  Write-Output ('        the scan says: ' + (Get-SafeText $summary[0]))
  exit 1
}
Write-Output ('  the scan printed ' + $toolLines.Count + ' line(s), and its SUMMARY carries the corpus pin.')

$bad = 0
$mismatchLines = 0
foreach ($d in $OUTPUT_DOCS) {
  $docPath2 = Join-Path $root $d.Rel
  if (-not (Test-Path -LiteralPath $docPath2)) {
    Write-Output ('  FAIL: the shipped document ' + $d.Rel + ' does not exist.')
    $bad++
    continue
  }
  $docText = [System.IO.File]::ReadAllText($docPath2, [Text.Encoding]::UTF8)
  $res = Get-MismatchedLines $docText $toolLines
  Write-Output ('  ' + $d.Label + ': the document has ' + $res.Blocks + ' scanner-output block(s).')
  if ($res.Blocks -eq 0) {
    # A DOCUMENT THAT SHOWS NO SCANNER OUTPUT IS A DOCUMENT THIS GATE CHECKED
    # NOTHING IN. For a gate whose whole subject is the output, deleting the
    # output has to be a failure and not a silence.
    Write-Output ('  FAIL: ' + $d.Label + ' shows no scanner output, so this gate checked nothing in it.')
    $bad++
    continue
  }
  foreach ($m in $res.Bad) {
    Write-Output ('  FAIL: ' + $d.Label + ' block ' + $m.Block + ' shows a line the scanner does not print: ' + (Get-SafeText $m.Line))
    $bad++
  }
  $mismatchLines += $res.Bad.Count
  if ($res.Bad.Count -eq 0) {
    Write-Output ('  OK: every one of the ' + $res.Checked + ' line(s) ' + $d.Label + ' shows as scanner output is a line the scanner prints.')
  }
  # AND THE TWO NUMBERS COME FROM THE SAME SCAN.
  $rec = Get-ScanReconciliation $docText
  if ($null -ne $rec) {
    if ($rec.SummaryNotices -eq $rec.TableNotices) {
      Write-Output ('  OK: the SUMMARY and the NOTICES table in ' + $d.Label + ' are one scan (' + $rec.SummaryNotices + ' notices).')
    } else {
      Write-Output ('  FAIL: ' + $d.Label + ' shows two scans: its SUMMARY says ' + $rec.SummaryNotices + ' notices and its NOTICES table says ' + $rec.TableNotices + '.')
      $bad++
    }
  }
}
if ($bad -eq 0) {
  Write-Output '  OK: every shipped document that shows the scanner output shows it the way the scanner prints it.'
  exit 0
}
Write-Output ('  ' + $bad + ' problem(s); ' + $mismatchLines + ' of them are line(s) the scanner does not print.')
exit 1
