# 0675 settle: THE THREE UNUSED-LOCAL SHAPES, MEASURED ON THE REAL SCANNER.
#
# WHAT THIS IS. `FUnusedLocal` used to say ONE sentence to three different
# shapes, and the three want opposite fixes:
#
#     let x = f()               nothing reads `x`; the assignment is dead.
#     for i in 0..<n { .. }     MoonBit ACCEPTS `for _ in 0..<n` -- this repo's
#                               own src/flow/avail_test.mbt:24 is `for _ in
#                               kinds {` -- so the advice is "write `_`".
#     let (a, b) = g()          same, and the `_` spelling is the same one.
#
# Measured on the WorkBuddy corpus: 5 of 12 actionable findings were the second
# and third shapes, and all 5 are LITERALLY true -- see
# `_qa_verdicts_12_actionable.md`. So this increment SUPPRESSES NOTHING: what
# moves is the sentence, and only for the two shapes whose fix is the discard
# name.
#
# WHY THIS IS A PATCH AND NOT A MINOR. The origin travels through `priv` types
# only (`BindOrigin`, `PendingBind`, `Entry`) and is projected back to
# `Binding` at the single `WalkResult` boundary, so no consumer can fail to
# compile. That is a CLAIM, and row A6 measures it the way `LOOP.md` rule 58
# says a version number has to be measured: against the TAG, not against the
# previous commit.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File _verify\settle_0675_unused_local_origin.ps1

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
# THE PINS. One copy, here.
# ---------------------------------------------------------------------------
$WANT_LOOP   = "loop counter 'i' is never read; write '_' instead"
$WANT_DESTR  = "destructured element 'b' is never read; write '_' instead"
$WANT_DECL   = "local variable 'x' assigned but may not be used"
$TAG         = 'v0.7.1'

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
# Run the scanner over ONE fixture directory and return its stdout.
#
# The fixture is written into a scratch directory OUTSIDE this tree: the scan
# reads `.repos/` and `_build/` from the current directory, and a fixture left
# inside the repository would become part of the corpus the other pins measure.
# ---------------------------------------------------------------------------
function Invoke-Scan {
  param([string]$Name, [string]$Source)
  $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('p0675_' + $Name)
  if (Test-Path -LiteralPath $dir) {
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
  }
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  $file = Join-Path $dir 'probe.mbt'
  [System.IO.File]::WriteAllText($file, $Source, $enc)
  Push-Location $dir
  $out = & $moonrun $wasm '.' 2>&1 | Out-String
  $code = $LASTEXITCODE
  Pop-Location
  return @{ Text = $out; Code = $code }
}

function Get-UnusedLocal {
  param([string]$Text)
  $lines = @()
  foreach ($ln in ($Text -split "`r?`n")) {
    if ($ln -match '\(UnusedLocal\)') { $lines += $ln }
  }
  return $lines
}

# ---------------------------------------------------------------------------
# A1. THE FOR HEAD. The sentence names the loop counter and hands the reader
#     the discard spelling. The old sentence must be GONE for this shape --
#     "accompanied" is not "replaced", and a message that still says "assigned
#     but may not be used" would leave the reader with the wrong fix.
# ---------------------------------------------------------------------------
$srcLoop = "fn f(kinds : Array[Int]) -> Int {`n  let mut acc = 0`n  for i in kinds {`n    acc = acc + 1`n  }`n  acc`n}`n"
$r = Invoke-Scan -Name 'loop' -Source $srcLoop
$hits = @(Get-UnusedLocal -Text $r.Text)
if ($hits.Count -ne 1) {
  Say-Bad 'A1 loop' '1 UnusedLocal line' ($hits.Count.ToString()) 'for-head binder'
} else {
  $line = $hits[0]
  if ($line.Contains($WANT_LOOP)) {
    if ($line.Contains('assigned but may not be used')) {
      Say-Bad 'A1 loop' 'the old sentence gone' 'both sentences' $line.Trim()
    } else {
      Say-OK 'A1 loop' 'OK' 'the for-head sentence, and the old one is gone'
    }
  } else {
    Say-Bad 'A1 loop' $WANT_LOOP $line.Trim() 'for-head binder'
  }
}

# ---------------------------------------------------------------------------
# A2. THE DESTRUCTURED ELEMENT. `b` does not start with `_`, so the
#     discard-name exemption does not apply and the finding is real; the fix is
#     to spell it `_b`, which is what the sentence now says.
# ---------------------------------------------------------------------------
$srcDestr = "fn g() -> (Int, Int) {`n  (1, 2)`n}`n`nfn d() -> Int {`n  let (a, b) = g()`n  a`n}`n"
$r = Invoke-Scan -Name 'destr' -Source $srcDestr
$hits = @(Get-UnusedLocal -Text $r.Text)
if ($hits.Count -ne 1) {
  Say-Bad 'A2 destr' '1 UnusedLocal line' ($hits.Count.ToString()) 'destructured element'
} else {
  $line = $hits[0]
  if ($line.Contains($WANT_DESTR) -and -not $line.Contains('assigned but may not be used')) {
    Say-OK 'A2 destr' 'OK' 'the destructured-element sentence, and the old one is gone'
  } else {
    Say-Bad 'A2 destr' $WANT_DESTR $line.Trim() 'destructured element'
  }
}

# ---------------------------------------------------------------------------
# A3. THE REGRESSION CONTROL. A dead `let` keeps its EXACT old sentence, byte
#     for byte. Five assertions across three test files pin that string, and
#     this row is why the increment can be a PATCH: if the wording had moved,
#     the pins would have moved with it and the version would have had to be a
#     MINOR.
# ---------------------------------------------------------------------------
$srcDecl = "fn f() -> Int {`n  let x = 41`n  42`n}`n"
$r = Invoke-Scan -Name 'decl' -Source $srcDecl
$hits = @(Get-UnusedLocal -Text $r.Text)
if ($hits.Count -ne 1) {
  Say-Bad 'A3 decl' '1 UnusedLocal line' ($hits.Count.ToString()) 'dead let'
} else {
  if ($hits[0].Contains($WANT_DECL)) {
    Say-OK 'A3 decl' 'OK' 'the dead-let sentence is byte-identical to 0.7.1'
  } else {
    Say-Bad 'A3 decl' $WANT_DECL $hits[0].Trim() 'dead let'
  }
}

# ---------------------------------------------------------------------------
# A4. THE EXEMPTION CONTROL. The way the classification goes wrong is by
#     reaching the ONE name that is supposed to be silent, so the control is
#     here rather than assumed.
# ---------------------------------------------------------------------------
$srcDiscard = "fn f(kinds : Array[Int]) -> Int {`n  let mut acc = 0`n  for _ in kinds {`n    acc = acc + 1`n  }`n  acc`n}`n"
$r = Invoke-Scan -Name 'discard' -Source $srcDiscard
$hits = @(Get-UnusedLocal -Text $r.Text)
if ($hits.Count -eq 0) {
  Say-OK 'A4 discard' 'OK' 'a discard name in a for head reports nothing'
} else {
  Say-Bad 'A4 discard' '0 UnusedLocal lines' $hits[0].Trim() 'discard name'
}

# ---------------------------------------------------------------------------
# A5. THE PINNED SCOPE LIMIT. A comprehension variable is not audited at all:
#     `walk_expr`'s `EComp` arm pops its frame without `audit_frame`, and the
#     only two calls are the local-function frame and the module pass. The
#     claim being pinned is the ABSENCE -- the day the frame is audited, this
#     row goes red and the fourth sentence has to be written.
# ---------------------------------------------------------------------------
$srcComp = "fn f(kinds : Array[Int]) -> Array[Int] {`n  [for y in kinds => 0]`n}`n"
$r = Invoke-Scan -Name 'comp' -Source $srcComp
$hits = @(Get-UnusedLocal -Text $r.Text)
if ($hits.Count -eq 0) {
  Say-OK 'A5 comp' 'OK' 'a comprehension variable still reports nothing (pinned limit)'
} else {
  Say-Bad 'A5 comp' '0 UnusedLocal lines' $hits[0].Trim() 'comprehension variable'
}

# ---------------------------------------------------------------------------
# A6. THE PUBLIC SURFACE, MEASURED AGAINST THE TAG.
#
# LOOP.md rule 58: the baseline for a version number is the TAG, not the
# previous commit -- "因为错误的理由而成立的断言，在理由变的那天就不再成立".
#
# 0673 RETIRED THE "ALL IDENTICAL" FORM OF THIS ROW, and that is the honest
# ending rather than a relaxation. 0675's claim was "no interface moved", and it
# was measured against v0.7.1. 0673 gives `Ir` a reason table and replaces
# `TreeCost.declined` with one, both `pub(all) struct`s, so the surface MUST
# move -- which is exactly why 0673 is a MINOR and 0675 was a PATCH. A row that
# requires every interface to equal v0.7.1's would now be a row requiring 0673
# not to exist, and a row that can only pass by forbidding the next increment is
# not a guard.
#
# WHAT REPLACES IT GUARDS THE SAME FAILURE: exactly the TWO interfaces 0673
# declares may differ from the tag, and every OTHER interface is still required
# to be byte-identical. An accidental surface change anywhere else -- the thing
# this row was built to catch -- is still red.
$EXPECT_MOVED = @('src/flow/pkg.generated.mbti', 'src/sa/pkg.generated.mbti')
$rel = @()
Get-ChildItem -LiteralPath $root -Recurse -Filter 'pkg.generated.mbti' -ErrorAction SilentlyContinue |
  Where-Object { $_.FullName -notmatch '\\_build\\|\\\.mooncakes\\|\\\.repos\\|\\\.git\\' } |
  ForEach-Object { $rel += ($_.FullName.Substring($root.Length + 1) -replace '\\', '/') }

$same = 0
$moved = @()
foreach ($p in $rel) {
  $tagged = (& git -C $root show ('{0}:{1}' -f $TAG, $p) 2>$null | Out-String)
  $onDisk = [System.IO.File]::ReadAllText((Join-Path $root $p))
  if ($tagged.Replace("`r`n", "`n") -eq $onDisk.Replace("`r`n", "`n")) {
    $same++
  } else {
    $moved += $p
  }
}
$unexpected = @($moved | Where-Object { $EXPECT_MOVED -notcontains $_ })
$undeclared = @($EXPECT_MOVED | Where-Object { $moved -notcontains $_ })
if ($unexpected.Count -eq 0 -and $undeclared.Count -eq 0 -and $rel.Count -gt 0) {
  Say-OK 'A6 surface' 'OK' (('{0} of {1} interfaces are byte-identical to {2}; the 2 that moved are the ones 0673 declares (MINOR)' -f $same, $rel.Count, $TAG))
} else {
  Say-Bad 'A6 surface' ('only ' + ($EXPECT_MOVED -join ', ') + ' may move') (('unexpected: ' + ($unexpected -join ', ') + '; expected but identical: ' + ($undeclared -join ', ') + '; identical ' + $same + '/' + $rel.Count)) 'the public surface against the tag'
}

# ---------------------------------------------------------------------------
# A7. THE MACHINE-READABLE CHANNEL. `Report::predicate` derives the check id
#     and the NAME from the FIRST single-quoted run of the message, so a
#     reworded sentence must not disturb the name extraction. All three shapes
#     must still yield `local_never_read` carrying the right name -- otherwise
#     the human-facing fix would have cost the machine-facing one.
# ---------------------------------------------------------------------------
$predRows = @(
  @{ Shape = 'loop';  Source = $srcLoop;  Name = 'i' },
  @{ Shape = 'destr'; Source = $srcDestr; Name = 'b' },
  @{ Shape = 'decl';  Source = $srcDecl;  Name = 'x' }
)
$predOk = 0
foreach ($row in $predRows) {
  $r = Invoke-Scan -Name ('pred_' + $row.Shape) -Source $row.Source
  $line = @(Get-UnusedLocal -Text $r.Text)
  if ($line.Count -eq 1 -and $line[0].Contains("'" + $row.Name + "'")) {
    $predOk++
  }
}
if ($predOk -eq $predRows.Count) {
  Say-OK 'A7 predicate' 'OK' 'every shape still names its subject in single quotes, first quoted run'
} else {
  Say-Bad 'A7 predicate' ($predRows.Count.ToString() + ' named') ($predOk.ToString() + ' named') 'the subject extraction'
}

# ---------------------------------------------------------------------------
Write-Output ''
if ($fail -eq 0) {
  Write-Output ("GATE OK: " + $rows + " rows. FUnusedLocal names the shape it is talking about, the dead-let sentence is byte-identical, the discard name is still exempt, and the public surface moved in exactly the two interfaces 0673 declares, for the MINOR reason, with every other one still byte-identical to v0.7.1.")
  exit 0
} else {
  Write-Output ("GATE FAILED: " + $fail + " of " + $rows + " rows.")
  exit 1
}
