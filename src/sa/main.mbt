///|
/// Cross-project static analysis.
///
///   moonx riantr/moonbit_static_analysis@latest <target>
///
/// `<target>` is either a registry coordinate (`author/module`, optionally
/// `@version` or `@latest`) or a filesystem path. A coordinate is materialised
/// with `moon fetch` into `.repos/`, then walked. Nothing about the analysed
/// project is required or modified — this module only ever READS its files,
/// and the dependency runs one-way: analyzer -> registry -> target source.
///
/// Three toolchain facts this is written around:
///   - there is no `.await` postfix in MoonBit; an `async fn` body calls other
///     async functions directly. `await` is a reserved word, not an operator.
///   - file IO and subprocesses come from `moonbitlang/core/async` -- the async
///     runtime the toolchain itself bundles -- and both work on the wasm backend
///     that `moonx` uses.
///   - no `t[..n]` slicing: `..` is a parse error. Substrings are built by
///     iterating characters.

///|
/// Public entry point. `target` is a registry coordinate or a path; the
/// module's root package forwards the CLI argument here, which is what makes
/// `moonx riantr/moonbit_static_analysis@latest <target>` work without naming
/// a package (an unpinned `moonx <module>` needs a root executable — otherwise
/// it looks for a prebuilt wasm asset that mooncakes does not have).

///|
/// Ceiling on files per scan, and how often the walk reports progress. Both are
/// stated rather than silent: a scan that quietly stops at an arbitrary point
/// is indistinguishable from a complete one.
let max_files : Int32 = 20000

///|
let progress_every : Int32 = 500

///|
/// Per-file findings shown before the scan stops printing them for that file.
/// A file the frontend understood is a file whose findings are worth reading;
/// a hundred of them is still noise, and the file is named either way.
///
/// This is the DEFAULT, and it is a default rather than a constant because the
/// cap was hiding the findings that matter. MEASURED, riantr/moonbit_labeler
/// 0.2.13, `extensions/labeler/labeler.mbt`: the file carries 212 findings,
/// 174 of them notices, and the first forty printed are ALL notices -- so the
/// thirty-eight defects behind them were never shown. The file's own header
/// said `defects=38` and the reader saw none of them. A cap that hides the
/// defects is not a cap, it is a blindfold.
///
/// `--findings-shown-per-file N` overrides it. The SUMMARY counts are
/// unaffected either way: they come from `aggregate` over EVERY finding, and
/// the cap is a PRINTING limit, never an analysis limit.
pub let default_findings_shown_per_file : Int32 = 40

///|
/// How many of a file's findings are printed, and whether the file had more
/// than that to say. Pure, so the cap's boundary can be pinned by a test
/// without running a scan.
///
/// The cap is clamped at zero: a negative one would ask for a range of
/// negative length, and the reader asked for "everything" or "nothing", never
/// for less than nothing.
pub fn show_plan(n : Int32, cap : Int32) -> (Int32, Bool) {
  let c = if cap < 0 { 0 } else { cap }
  let shown = if n < c { n } else { c }
  (shown, shown < n)
}

///|
/// Is this region one of the ones that can hide a finding?
///
/// 0506. The membership test is EXACT -- the span is compared, not a line
/// number and not a message. A region's identity is where it is, and two
/// exclusions on the same line are two different regions.
///
/// It is `pub` so that this rule is pinned by this package's own tests: it is
/// the one place where a region is decided to be a hiding region, and a rule
/// that quietly loosened would put a notice in the wrong set without changing
/// any count.
pub fn is_hiding(sp : @core.Span, hiding : Array[@core.Span]) -> Bool {
  for h in hiding {
    if h == sp {
      return true
    }
  }
  false
}

///|
/// Split a file's findings into the ones that deserve a line of the reader's
/// screen and the ones that do not.
///
/// 0506. A notice is worth a line only when it can HIDE a finding -- that is,
/// only when its region lies inside some function's extent, which is the
/// geometry `@walk.hiding_spans` computes and `Verdict::hiding` carries. A
/// notice outside every function's extent hides nothing: it is the analyzer
/// saying "I did not read this declaration", and there is nothing the reader
/// can do about it beyond knowing the count.
///
/// MEASURED on the pinned core corpus: 10,096 notices, of which 8,952 hide
/// nothing and 1,144 can hide something. The OLD rendering -- the per-file cap
/// as it ships -- was 9,128 lines of output to say 28 things, and with the cap
/// lifted, so that every one of the 10,096 notices is on a line of its own, it
/// is 11,223. (The renderer puts a blank line after each finding, so `wc -l`
/// counts the same two outputs as 17,128 and 21,348.)
///
/// The rule is a POSITION and not a wording, and that is not a preference: the
/// same "if expression is outside the analyzed subset" notice is printed when
/// it sits inside a function and aggregated when it sits at module top level,
/// because only the first is in a function's hole list.
///
/// It is `pub` so that the split is pinned by this package's own tests, and
/// so that a reader of the output can ask the same question the renderer
/// asked.
pub fn split_findings(
  findings : Array[@report.Report],
  hiding : Array[@core.Span],
) -> (Array[@report.Report], Array[@report.Report]) {
  let printed : Array[@report.Report] = []
  let aggregated : Array[@report.Report] = []
  for r in findings {
    // 0508. THE DEMOTED FINDING IS PRINTED, NOT AGGREGATED, and the reason is
    // that the two kinds of notice are not the same KIND OF THING.
    //
    // A declared scope limit is a SHAPE: the same message repeated across a
    // file, so counting it by shape loses nothing and the 0506 rule -- a
    // notice is printed per line only when its region can hide a finding --
    // is the right rule for it.
    //
    // A LOW-CONFIDENCE finding is SPECIFIC: a name, at a line. Aggregating it
    // into a shape table would take the name and the place away, which is
    // HIDING it, and the demotion was chosen over hiding it for exactly that
    // reason. So it is printed, with its `notice:` label, and it is still not
    // in the actionable count.
    //
    // BEFORE 0508 this test was `!r.is_notice()`, and the demoted finding was
    // therefore aggregated with the scope limits -- and the 0505 and 0507
    // settles, whose rows claim that the analyzer REPORTS an undefined name,
    // went red. Those rows are the house's own record of what the analyzer
    // says, and a demotion that changes what it says is not a demotion.
    if !r.is_declared_scope_limit() {
      printed.push(r)
    } else if is_hiding(r.span, hiding) {
      printed.push(r)
    } else {
      aggregated.push(r)
    }
  }
  (printed, aggregated)
}

///|
/// The findings to PRINT for one file, and the notices to COUNT for it.
///
/// 0506. `--show-notices` is the WHOLE per-line list, which is the default's
/// opposite: the default prints a notice only when it can hide a finding, and
/// the flag prints every notice. The flag exists so that the complete list
/// stays reachable -- every measurement that reads it needs it, and a reader
/// looking for a specific construct wants it -- and so that a tool that
/// printed 19,551 notice lines has a way to print them.
///
/// The flag changes no count: the SUMMARY's numbers are the same either way,
/// and the aggregate table is not printed at all in this mode, because every
/// notice is already on a line of its own and the table would be a second
/// count of the same facts.
///
/// It is `pub` so that the rule is pinned: a flag that quietly started
/// aggregating anyway would take the complete list away from every
/// measurement that reads it.
pub fn partition_findings(
  findings : Array[@report.Report],
  hiding : Array[@core.Span],
  show_notices : Bool,
) -> (Array[@report.Report], Array[@report.Report]) {
  if show_notices {
    (findings, [])
  } else {
    split_findings(findings, hiding)
  }
}

///|
/// How many of these findings are NOTICES -- the findings the analyzer does not
/// stand behind.
///
/// 0508. This is a function and not an inline loop because the demotion makes
/// the COUNT a thing that can be wrong on its own: a low-confidence finding
/// leaves the `actionable` count and enters the `notices` count, and the two
/// counts are computed in two places -- once per file, and once over what was
/// printed. An inline loop in each place is two copies of the question, and a
/// copy that asks a slightly different question is how the SUMMARY and the
/// per-file line end up disagreeing.
///
/// It asks `@report.is_notice` and nothing else: the same predicate the
/// renderer asks, so the label on a line and the number beside it cannot
/// disagree about the same finding.
///
/// It is `pub` so that a test can pin it: a count that no test can call is a
/// count that no test can check.
pub fn count_notices(reports : Array[@report.Report]) -> Int32 {
  let mut n = 0
  for r in reports {
    if r.is_notice() {
      n += 1
    }
  }
  n
}

///|
/// The `NOTICES` table: the TOTAL line and one row per shape -- or NOTHING,
/// when there is nothing to say.
///
/// 0506. The TOTAL line reconciles the two halves -- the notices printed per
/// line and the notices aggregated -- against the tree's notice count, so a
/// reader (and a gate) can check that nothing was dropped on the way: the
/// rows plus the printed notices are the SUMMARY's `notices`.
///
/// The rows are `key=value` so that a gate can parse them without knowing
/// the shape names, and the TOTAL line carries `notices=`, `printed=` and
/// `aggregated=` for the same reason.
///
/// THE TABLE IS NOT SHOWN TWICE. With `--show-notices` every notice is
/// already on a line of its own, and the table would be a second count of
/// the same facts. And a tree with no notices has nothing to say about
/// notices.
///
/// It is `pub` so that the table is pinned by this package's own tests: a
/// table that stopped reconciling would still print, and the reader would
/// have no way to tell.
pub fn notice_lines(
  total : Int32,
  printed : Int32,
  aggregated : Array[@report.Report],
  show_notices : Bool,
) -> Array[String] {
  let out : Array[String] = []
  if show_notices || total <= 0 {
    return out
  }
  out.push(
    "NOTICES\tTOTAL\tnotices=\{total}\tprinted=\{printed}\taggregated=\{aggregated.length()}\t\{printed} of them are printed per line: the ones that can hide a finding, and the low-confidence ones, which name a place. The other \{aggregated.length()} are counted by shape below",
  )
  for pair in count_by_shape(aggregated) {
    let (msg, c) = pair
    out.push("NOTICES\tcount=\{c}\t\{msg}")
  }
  out
}

///|
/// The lines `--show-unreliable` prints for ONE file: an `UNRELIABLE` header and
/// the post-boundary findings that follow it, capped by `cap`.
///
/// 0677. THE FINDINGS BEHIND THE `unreliable` COUNT WERE NOT REACHABLE. A file
/// that stopped at `region_line` had its post-boundary findings counted and left
/// out of `findings`, and no output mode listed them -- causalnex's QA had to
/// patch the source to read past the boundary. The count was honest and
/// uncheckable at the same time. This is the function that makes it checkable
/// without changing any count.
///
/// THE HEADER CARRIES THE WARNING, not only the documentation: a reader who
/// skips the flag's help must still read that these findings come from a tree
/// that had already failed to parse. The header's `count` is the length of the
/// list handed in, so the number and the lines below it cannot disagree; the
/// cap is `show_plan`, the same one every other finding line uses, and the
/// overflow sentence says how many it hid.
///
/// It is `pub` so the shape is pinned by this package's own tests: a header
/// whose count drifted from the lines below it, or a cap that was silently
/// dropped, would otherwise print and nobody could tell.
pub fn unreliable_lines(
  kind : String,
  region_line : Int32,
  path : String,
  reports : Array[@report.Report],
  cap : Int32,
) -> Array[String] {
  let out : Array[String] = []
  let m = reports.length()
  if m <= 0 {
    return out
  }
  out.push(
    "UNRELIABLE\t\{kind}\tcount=\{m}\tafter line \{region_line}: from a tree that had already failed to parse -- evidence about the reader, not about the code\t\{path}",
  )
  let (shown, more) = show_plan(m, cap)
  for i in 0..<shown {
    out.push(reports[i].render())
  }
  if more {
    out.push(
      "...  \{m - shown} more unreliable after the boundary in this file",
    )
  }
  out
}

///|
/// The aggregated notices, counted BY SHAPE, and the number of them.
///
/// The shape is the whole message, because the message is what says which
/// construct was not read -- "test declaration", "if expression" -- and a
/// breakdown that lost that would not tell the reader what the analyzer
/// skipped.
///
/// It is `pub` so that the shape is pinned: a breakdown that silently started
/// counting something else would still add up to the right total.
pub fn count_by_shape(
  notices : Array[@report.Report],
) -> Array[(String, Int32)] {
  let counts : Map[String, Int32] = Map([])
  for r in notices {
    let c = match counts.get(r.message) {
      Some(n) => n + 1
      None => 1
    }
    counts.set(r.message, c)
  }
  let out : Array[(String, Int32)] = []
  for k, c in counts {
    out.push((k, c))
  }
  out.sort_by(fn(a : (String, Int32), b : (String, Int32)) {
    if a.1 != b.1 {
      b.1 - a.1
    } else {
      0
    }
  })
  out
}

///|
/// What the scan can honestly say about one file.
///
/// `parsed` carries the whole weight. On a file the frontend did not understand,
/// every other number here measures the analyzer's blindness rather than the
/// code: an unparsed `struct` body turns its fields into undefined names and its
/// `*` into operator mismatches. Those are silenced by position, since the
/// boundary drops everything from the first failure on. The families whose
/// verdict is about a whole FUNCTION (`UnusedLocal`, `UnusedParam`,
/// `ParamChanged`) cannot be silenced that way -- they are reported at the
/// declaration, which is before the failure -- so the structural walk drops them
/// for the one function the failure could have truncated. Measured on this
/// repository's own source: 11 actionable findings, all 11 false, now 0.
pub(all) struct Verdict {
  path : String
  kind : String
  /// findings worth reading. Always empty when `parsed` is false.
  findings : Array[@report.Report]
  /// did the frontend understand the whole file
  parsed : Bool
  /// why not, when it did not
  reason : String
  /// every finding the file produced: pre-boundary (trustworthy) plus
  /// post-boundary (rejected). `unreliable` is the post-boundary count; the two
  /// are kept separate so the SUMMARY can assert that nothing was dropped
  /// silently and so the size of the "rejected" region is visible.
  total : Int32
  /// How many of `findings` are "this declaration form is not analysed"
  /// notices rather than defects. Zero when the file is not understood.
  notices : Int32
  /// Line of the first genuine read failure, or 0 when the whole file was
  /// understood. `findings` holds only what happens BEFORE it; everything from
  /// that line on is counted in `unreliable` and not shown.
  region_line : Int32
  /// Findings at or after `region_line` — derived from an already-wrong tree, so
  /// reported only as a count, never as results.
  unreliable : Int32
  /// The subset-exclusion regions that lie inside some function's extent: the
  /// notices that CAN hide a finding. See `@walk.hiding_spans`.
  ///
  /// 0506. Carried from the walk, because the walk owns the geometry: a
  /// renderer that decided this on its own would be a second opinion about
  /// which regions are in a function, and the two would drift.
  hiding : Array[@core.Span]
  /// 0507. The calls the type lens could NOT check in this file: a call to a
  /// name known only from another package's `.mbti`, a method call, and a
  /// `..` chain link.
  ///
  /// THIS IS WHAT MAKES `CLEAN` HONEST. A file with no findings and 400
  /// unchecked calls is not a file with nothing wrong in it -- it is a file
  /// this analyzer could not check, and before 0507 the two printed the same
  /// word.
  n_unchecked : Int32
  /// 0521. The DENOMINATOR for `n_unchecked`, and the numerator that makes the
  /// pair an adequacy figure rather than two loose counts.
  ///
  /// `n_unchecked` alone was printed for eight releases with no scale: "340
  /// calls unchecked" reads as reassuring on a tree with 20,000 calls and as
  /// damning on one with 400, and the line could not tell the reader which.
  /// `n_calls` is every distinct call SITE the type lens reached (`f(..)`,
  /// `x.m(..)`,
  /// `recv..m(..)`), and `n_checked` is the ones whose signature it read and
  /// whose arguments it matched against that signature.
  n_calls : Int32
  n_checked : Int32
  /// 0603. The unchecked calls whose target the `.mbti` declares a signature
  /// for, and how many of those signatures' arities AGREE with the call's own
  /// argument count.
  ///
  /// NOT A FINDING COUNT, for the same reason `n_unchecked` is not: they say
  /// how much of the analyzer's own silence is removable, not how much is
  /// wrong. And they are the deck's p.40 pair -- how many targets were
  /// inferred at their usage points, and how many of them were right.
  n_sig_available : Int32
  n_arity_agrees : Int32
  /// 0616. THE SPLIT OF THE REMAINER, five reasons, five counters. The
  /// remainder `n_calls - n_checked` is ONE number and the sentence beside it
  /// named TWO of the five reasons; MEASURED 0616-11-21 it has FIVE, and the
  /// two the sentence named are the only two that REPORT. The other three are
  /// silent, so the remainder was mostly the classes a reader could not name.
  ///
  /// SITE-BASED, like `n_calls` and `n_checked`. The five sum to the
  /// remainder, and the sum is printed so a reader can check it.
  n_unknown_fn : Int32
  n_not_callable : Int32
  n_unresolved : Int32
  n_method_call : Int32
  n_dotdot_call : Int32
}

///|
/// Numbers that go onto the SUMMARY line. Computed in one place so the
/// printed identity has a single source of truth and a unit test can pin it.
pub struct Summary {
  parsed_files : Int32
  partial_files : Int32
  /// Pre-boundary defects: findings in parsed files, plus findings before the
  /// first parse error in partial files. Subtracting `notices` from
  /// `findings.length()` per file is the conversion from "things the analyzer
  /// has to say" to "things you should look at".
  actionable : Int32
  /// Pre-boundary notices: "this declaration form is outside the analysed
  /// subset" findings. Not a defect, but a real signal about coverage.
  notices : Int32
  /// Post-boundary findings across every file. The "noisy tail" the
  /// trusted-region split hides.
  unreliable : Int32
  /// Post-boundary findings in partial files whose pre-boundary finding count
  /// is zero. A subset of `unreliable` (every withheld finding is also
  /// unreliable) reported separately because "this many findings are in files
  /// the analyzer found nothing trustworthy in" is a useful number on its own.
  /// NOT part of the SUMMARY sum.
  withheld : Int32
  /// Pre-boundary + post-boundary. Equals `actionable + notices + unreliable`.
  total : Int32
  /// 0507. The calls the type lens could not check, over every file.
  ///
  /// NOT PART OF THE SUM, and it must not be: an unchecked call is not a
  /// finding, and adding it to `total` would break the identity the SUMMARY
  /// prints. It is printed BESIDE the sum because it is the number that says
  /// how much of the program the type lens did not read -- which is the
  /// difference between "there is nothing wrong here" and "there is nothing
  /// wrong here that I was able to check".
  n_unchecked : Int32
  /// 0521. Every distinct call SITE the type lens reached, and the ones it
  /// checked. NOT part
  /// of the sum, for the same reason `n_unchecked` is not: a call is not a
  /// finding. They are printed beside it because `n_checked / n_calls` is the
  /// only honest answer to "how much of this program did the analyzer verify".
  n_calls : Int32
  n_checked : Int32
  /// 0603. The unchecked calls whose target the `.mbti` declares a signature
  /// for, over every file, and how many of those signatures' arities AGREE
  /// with the call's own argument count.
  ///
  /// NOT PART OF THE SUM, for the same reason `n_unchecked` is not: an
  /// unchecked call is not a finding. They are printed beside it because they
  /// are the deck's p.40 pair -- how many targets were inferred at their usage
  /// points, and how many of those inferences were RIGHT.
  n_sig_available : Int32
  n_arity_agrees : Int32
  /// 0616. THE SPLIT OF THE REMAINER, five reasons, five counters. The
  /// remainder `n_calls - n_checked` is ONE number and the sentence beside it
  /// named TWO of the five reasons; MEASURED 0616-11-21 it has FIVE, and the
  /// two the sentence named are the only two that REPORT. The other three are
  /// silent, so the remainder was mostly the classes a reader could not name.
  ///
  /// SITE-BASED, like `n_calls` and `n_checked`. The five sum to the
  /// remainder, and the sum is printed so a reader can check it.
  n_unknown_fn : Int32
  n_not_callable : Int32
  n_unresolved : Int32
  n_method_call : Int32
  n_dotdot_call : Int32
}

///|
/// Pure aggregation of per-file verdicts into SUMMARY-line numbers. The
/// inline loop in `scan` used to do this, and the 0.4.0 release shipped a
/// category error: `withheld` (a subset of `unreliable`) was added to the
/// printed sum on top of `unreliable`. `aggregate` does the math once, and
/// `sa_test.mbt` pins the identity to actual numbers so this cannot regress
/// without the test going red.
pub fn aggregate(verdicts : Array[Verdict]) -> Summary {
  let mut parsed_files = 0
  let mut partial_files = 0
  let mut actionable = 0
  let mut notices = 0
  let mut unreliable = 0
  let mut withheld = 0
  let mut total = 0
  let mut n_unchecked = 0
  let mut n_calls = 0
  let mut n_checked = 0
  let mut n_sig_available = 0
  let mut n_arity_agrees = 0
  let mut n_unknown_fn = 0
  let mut n_not_callable = 0
  let mut n_unresolved = 0
  let mut n_method_call = 0
  let mut n_dotdot_call = 0
  for v in verdicts {
    let n = v.findings.length()
    total += v.total
    unreliable += v.unreliable
    n_unchecked += v.n_unchecked
    n_calls += v.n_calls
    n_checked += v.n_checked
    n_sig_available += v.n_sig_available
    n_arity_agrees += v.n_arity_agrees
    n_unknown_fn += v.n_unknown_fn
    n_not_callable += v.n_not_callable
    n_unresolved += v.n_unresolved
    n_method_call += v.n_method_call
    n_dotdot_call += v.n_dotdot_call
    // Per-file contribution to the pre-boundary totals. When n == 0 and the
    // file is partial, v.notices is 0 (notices are a count within findings),
    // so the addition below is a no-op and does not skew the totals.
    notices += v.notices
    actionable += n - v.notices
    if v.parsed {
      parsed_files += 1
    } else {
      partial_files += 1
      if n == 0 {
        // The "every finding is post-boundary" subgroup. The same number is
        // already in `unreliable`; we record it here without adding it to
        // `total`. Asserted in the test.
        withheld += v.unreliable
      }
    }
  }
  Summary::{
    parsed_files,
    partial_files,
    actionable,
    notices,
    unreliable,
    withheld,
    total,
    n_unchecked,
    n_calls,
    n_checked,
    n_sig_available,
    n_arity_agrees,
    n_unknown_fn,
    n_not_callable,
    n_unresolved,
    n_method_call,
    n_dotdot_call,
  }
}

///|
/// The severity of a family, spelled for the METRICS table.
///
/// A private spelling rather than a `@core.Severity::name` because this is the
/// only place that needs the word on its own: `Report::severity_label` answers
/// a DIFFERENT question (it folds in the notice demotion, so a low-confidence
/// error prints `notice`), and reusing it here would print every demoted
/// family as `notice` and none of them as its severity.
fn sev_name(s : @core.Severity) -> String {
  match s {
    @core.Error => "error"
    @core.Warning => "warning"
    @core.Hint => "hint"
  }
}

///|
/// 0521. THE ADEQUACY BLOCK: how much of this tree the analyzer actually
/// CHECKED, as numbers rather than as adjectives.
///
/// Three questions, and the block answers each with a number that cannot be
/// produced by a tool that found nothing:
///
///   read      -- how many files the frontend understood. `parsed/files` is the
///                coverage the NOTPARSE line complements.
///   calls     -- how many distinct call SITES the type lens reached, and how
///                many of
///                them it verified against a signature it had read. This is
///                the denominator `unchecked=` was printed without for eight
///                releases: "340 unchecked" meant nothing without it.
///   findings  -- how many statements the analyzer made, split by the axis
///                that says how sure it was. The `undecided` column IS the
///                declared scope limits: the constructs it read and did not
///                analyse.
///
/// EVERY NUMBER HERE IS DERIVED FROM `verdicts` AND `s`. Nothing is
/// re-measured, so the block cannot disagree with the SUMMARY line above it,
/// and the identity `high + low + undecided = actionable + notices` holds by
/// construction (see the test).
///
/// AND THE SHARE IS AN UPPER BOUND, WHICH THE LINE HAS TO SAY. The denominator
/// is the call sites the lens REACHED, not the call sites the source contains,
/// and the two are not the same set: the type lens does not type the arguments
/// of a call whose name did not resolve at all. Measured 2026-11-07 on
/// `fn main() -> Unit { let s = "x"; ignore(s.length()) }`: the JSON reply
/// reports `calls: 2` -- `ignore(..)` and nothing else -- because `ignore` has
/// no binding, its arm returns without typing its argument, and `s.length()` is
/// never seen. So an adequacy figure computed here can only OVERSTATE how much
/// of a program was verified, never understate it, and a reader is entitled to
/// know which direction the error runs.
///
/// That hole is NOT fixed here. Typing those arguments is a change in what the
/// analyzer FINDS (a name visible only through an unresolved callee's argument
/// would become a finding), so it belongs to a release that re-measures the
/// corpora, not to the increment that added the denominator.
///
/// `n_files` is passed rather than taken from `verdicts` so the ratio is
/// against the tree the scan CLAIMED to walk -- the same basis the PARSED line
/// uses, so a file that produced no verdict still counts against coverage
/// instead of silently shrinking the denominator.
pub fn metrics_lines(
  verdicts : Array[Verdict],
  s : Summary,
  n_files : Int32,
) -> Array[String] {
  let out : Array[String] = []
  let pct = if n_files == 0 { 0 } else { s.parsed_files * 1000 / n_files }
  out.push(
    "METRICS\tread\tfiles=\{n_files}\tparsed=\{s.parsed_files}\tpartial=\{s.partial_files}\tunderstood=\{pct / 10}.\{pct % 10}%",
  )
  // THE CLASSES THE RATIO LEAVES OUT, named honestly. `n_calls - n_checked`
  // is the set of sites this lens visited and did not verify.
  //
  // 0616. AND IT IS NOT TWO CLASSES. This comment said so for eight releases
  // -- "a callee that resolved to something NOT CALLABLE (reported as
  // `FOpMismatch`) and a callee that did not resolve at all (reported as
  // `FUndefinedName`)" -- and it was wrong. MEASURED, one construct per file
  // against a baseline of one checkable call, the remainder has FIVE reasons.
  // The two this comment named are the only two that REPORT, and the other
  // three are silent: a cross-file value whose signature was never read, a
  // METHOD call, and a `..` chain link. So the published remainder was mostly
  // the classes a reader could not name, and a reader could not tell which.
  //
  // The two that report are not type-lens blindness -- the analyzer made a
  // statement about both -- so folding them into "unchecked" would charge one
  // defect twice.
  //
  // IT IS NOT `n_calls - n_checked - n_unchecked`, and that is deliberate.
  // `n_unchecked` counts VISITS (it has since 0507, and its printed value is
  // pinned by the corpus stages), these two count SITES: a call in a block's
  // tail is typed twice and is one site. Subtracting a visit count from a site
  // count is how an instrument produces a number that is off by exactly the
  // number of tail calls, with nothing in the output to say so.
  let other = s.n_calls - s.n_checked
  // "0 of 0" is NOT "0.0%": a tree with no call site has no adequacy figure at
  // all, and printing zero would read as "checked nothing" on a file that had
  // nothing to check. `n/a` is the honest spelling, and it is why this is a
  // string and not a basis-point integer.
  let share = if s.n_calls == 0 {
    "n/a (no call site was visited)"
  } else {
    let t = s.n_checked * 1000 / s.n_calls
    "\{t / 10}.\{t % 10}%"
  }
  out.push(
    "METRICS\tcalls\tsites=\{s.n_calls}\tchecked=\{s.n_checked}\tnot-verified=\{other}\tchecked-share=\{share}\t(sites = call sites the lens REACHED, so the share is an UPPER bound; not-verified = the FIVE reasons the `unverified-split` row names -- MEASURED 0616, the two this line used to name are only two of the five; SUMMARY's unchecked= counts VISITS undeduplicated, so the two are not arithmetically related)",
  )
  // 0616. THE SPLIT, and the five counters are the ONLY way to know which part
  // of the remainder is which. The sum is printed so that the row CHECKS
  // itself: it must equal the remainder the `calls` row prints.
  let split_sum = s.n_unknown_fn +
    s.n_not_callable +
    s.n_unresolved +
    s.n_method_call +
    s.n_dotdot_call
  out.push(
    "METRICS\tunverified-split\tsig-unknown=\{s.n_unknown_fn}\tnot-callable=\{s.n_not_callable}\tunresolved=\{s.n_unresolved}\tmethod=\{s.n_method_call}\tdotdot=\{s.n_dotdot_call}\tsum=\{split_sum}\tnot-verified=\{other}\t(the FIVE reasons the remainder can have, MEASURED 0616; sig-unknown = the callee is a cross-file value whose signature was never read, not-callable = the callee resolved to something that is not a function, unresolved = the name did not resolve at all, method = a method call, dotdot = a `..` chain link; not-callable and unresolved REPORT, the other three are SILENT; sum must equal not-verified)",
  )
  // 0603. THE DECK'S p.40 PAIR. How many of the calls the lens could not check
  // have a target the `.mbti` DECLARES A SIGNATURE FOR, and how many of those
  // signatures' arities AGREE with the call's own argument count.
  //
  // IT IS A COUNT, NOT A CHECK, and the line says so. The `.mbti` used to
  // have its parameter list thrown away, so a cross-file call had no arity to
  // check against; the list is kept now, and the two numbers say how much of
  // the analyzer's own silence is removable and how often the removal would
  // have been RIGHT. Enforcing the arity is a change to what the analyzer
  // FINDS, and that belongs to a release that re-measures the corpora.
  let agree = if s.n_sig_available == 0 {
    "n/a (no unchecked call had a declared signature)"
  } else {
    let t = s.n_arity_agrees * 1000 / s.n_sig_available
    "\{t / 10}.\{t % 10}%"
  }
  out.push(
    "METRICS\tiface-sig\tavailable=\{s.n_sig_available}\tagrees=\{s.n_arity_agrees}\tagree-share=\{agree}\t(available = unchecked calls whose callee the .mbti declares a signature for; agrees = those whose declared arity matches the call's argument count; a COUNT, not a check)",
  )
  let hi : Map[String, Int32] = Map([])
  let lo : Map[String, Int32] = Map([])
  let un : Map[String, Int32] = Map([])
  let mut n_hi = 0
  let mut n_lo = 0
  let mut n_un = 0
  for v in verdicts {
    for r in v.findings {
      let id = r.family.id()
      match r.confidence() {
        @core.High => {
          hi.set(id, bump(hi, id))
          n_hi += 1
        }
        @core.Low => {
          lo.set(id, bump(lo, id))
          n_lo += 1
        }
        @core.Undecided => {
          un.set(id, bump(un, id))
          n_un += 1
        }
      }
    }
  }
  out.push(
    "METRICS\tfindings\ttotal=\{n_hi + n_lo + n_un}\thigh=\{n_hi}\tlow=\{n_lo}\tundecided=\{n_un}\t(undecided = declared scope limits: read, and NOT analysed)",
  )
  // One row per family that spoke, in the roster's own order rather than in the
  // order the scan happened to visit them: two runs over the same tree must not
  // differ by a hash iteration, and the roster order is the order `--explain`
  // lists them in.
  for f in @core.all_families() {
    let id = f.id()
    let h = get_or_zero(hi, id)
    let l = get_or_zero(lo, id)
    let u = get_or_zero(un, id)
    if h + l + u > 0 {
      out.push(
        "METRICS\tfamily\t\{id}\t\{f.name()}\tseverity=\{sev_name(f.severity())}\thigh=\{h}\tlow=\{l}\tundecided=\{u}\ttotal=\{h + l + u}",
      )
    }
  }
  out
}

///|
/// 0541. THE CALL-CONTEXT LINE (§8.3/§8.4), as a pure function of the tree-wide
/// ledger. One line, because it is one claim: how the behavioral lens reached
/// the conclusions it reported.
///
/// WHAT IT SAYS, in the book's own terms. A function body in this analyzer is
/// RE-EXECUTED at every call site rather than summarized, so the report pass is
/// an inlining pass; §8.4's functional approach is what the signature cache does
/// at the same time, and §8.3's call strings are the bound this design does not
/// impose. `executions` is the cost, `signatures` is what a summary-based
/// design would have run, and `recursion-cuts` is the ONLY arrival that merges
/// two contexts instead of replaying one.
///
/// THE TWO BOUNDS ARE NAMED IN THE LINE ITSELF. `call-strings` counts distinct
/// FUNCTION chains, which is coarser than §8.3's call-node strings, so it and
/// `shared-signatures` can only under-count distinct call sites. A reader who
/// took them as exact would conclude the analysis separates fewer contexts than
/// it does -- the safe direction, and stated rather than left to be inferred.
pub fn ctx_line(c : @core.CtxLedger) -> String {
  // "0 of 0" is not a ratio: a scan that executed no body has no per-execution
  // figure, and printing `0.0` would read as "the strategy is free" rather than
  // "this tree never entered a function". Written as a STATEMENT for the reason
  // `CtxLedger::plus` gives: an `if` used as a value is outside the analysed
  // subset and would add a notice to this tree's own pinned scan.
  let mut per_sig = "n/a (no signature was executed)"
  if c.sig != 0 {
    let t = c.exec * 100 / c.sig
    per_sig = "\{t / 100}.\{t % 100 / 10}\{t % 10} executions/signature"
  }
  "CONTEXTS\texecutions=\{c.exec}\tsignatures=\{c.sig}\tcall-strings=\{c.context}\tshared-signatures=\{c.shared}\trecursion-cuts=\{c.cuts}\tmax-depth=\{c.depth}\t\{per_sig}\t(report pass only; a signature is a function plus its ABSTRACT arguments, so it is §8.4's context and not the call site's; a call string is the stack of enclosing FUNCTIONS, which under-counts distinct call sites and makes call-strings and shared-signatures LOWER bounds; recursion-cuts are arrivals that merged into a signature already in progress -- the only merge this design performs)"
}

///|
/// The NOTPARSE tallies, as a pure function over the verdicts: every partial
/// file's reason is counted, whatever its pre-boundary findings were, and up
/// to three example paths are kept per reason. Extracted from the scan loop
/// because the loop's 0.4.7 shape tallied a reason ONLY when the file had no
/// pre-boundary findings — a file with findings above its first parse error
/// is exactly as blind after that boundary, but its reason never reached the
/// count. Public for the same reason `aggregate` is: the counting rules are
/// part of what the output claims, and `sa_test.mbt` pins them.
pub fn tally_partial_reasons(
  verdicts : Array[Verdict],
) -> (Map[String, Int32], Map[String, Array[String]]) {
  let reasons : Map[String, Int32] = Map([])
  let examples : Map[String, Array[String]] = Map([])
  for v in verdicts {
    if !v.parsed {
      let r = if v.reason == "" { "unspecified" } else { v.reason }
      let c = match reasons.get(r) {
        Some(x) => x + 1
        None => 1
      }
      reasons.set(r, c)
      let ex = match examples.get(r) {
        Some(a) => a
        None => []
      }
      if ex.length() < 3 {
        ex.push(v.path)
        examples.set(r, ex)
      }
    }
  }
  (reasons, examples)
}

///|
/// Print one line of the report AND keep it, so the same report can be written
/// to a file without scanning the tree twice.
///
/// The buffer is an `Array` and it is passed IN. An `Array` is a reference, so
/// `push` inside this function changes the caller's array -- the same property
/// `scan` already relies on when it collects `files` and `printed`. That is the
/// whole reason this is a FUNCTION and not a closure: a closure would have to
/// capture the buffer, and a capture rule is one more thing to get right.
fn emit(lines : Array[String], s : String) -> Unit {
  println(s)
  lines.push(s)
}

///|
/// WHERE the text report goes, and what the file is called.
///
/// `out_path` is the CLI's `--out` value, and it has FOUR shapes:
///
///   ""      nothing is written -- stdout is the whole report
///   "@"     the DEFAULT: `_build/qa/<name>.md`
///   a path ending in a separator   a DIRECTORY, and the name is appended
///   any other path                 that exact file
///
/// The default is `_build/qa/` and not the working directory, because the
/// working directory is the PROJECT the reader is standing in, and a QA run
/// must not leave its report among the project's sources. `_build/` is where
/// the toolchain already puts what it generates, so a reader looking for "what
/// did the scan just produce" finds it beside the build.
///
/// The name is the one `scan_report_name` builds: the same stem the mermaid
/// artifact carries -- package, version, toolchain, stamp -- with `.md` for
/// the text report. The two files are two views of ONE scan, so their names
/// cannot describe two scans.
fn report_path(out_path : String, name : String) -> String {
  if out_path == "@" {
    return "_build/qa/" + name
  }
  if out_path.has_suffix("/") || out_path.has_suffix("\\") {
    return out_path + name
  }
  out_path
}

///|
/// The DIRECTORY a path lives in, or "" when the path names no directory.
///
/// It is the directory, not the file, that has to be CREATED before the file
/// can be written, and the separator may be either kind: a path typed on
/// Windows carries `\`, one typed on a Unix shell carries `/`, and a path that
/// crossed a machine can carry both.
///
/// The cut is at the LAST separator, and the slice is by BYTE -- the unit
/// `String::length` and `String::rev_find` use -- so a path carrying
/// multi-byte characters is cut in the right place.
fn parent_dir(path : String) -> String {
  let a = path.rev_find("/")
  let b = path.rev_find("\\")
  let cut = match (a, b) {
    (Some(x), Some(y)) => if x > y { x } else { y }
    (Some(x), None) => x
    (None, Some(y)) => y
    (None, None) => -1
  }
  if cut <= 0 {
    return ""
  }
  path[0:cut].to_owned()
}

///|
/// Write the collected report to disk, if a place was asked for.
///
/// THE PATH IS ANNOUNCED ON STDERR, and that is a decision rather than an
/// accident. stdout is the REPORT, and the report is a published artifact:
/// the READMEs quote it, the release gate parses it, and a byte-level capture
/// of it is committed to this repository. A tool that starts writing a file
/// must not change what it PRINTS, or every capture of it becomes a second
/// thing to re-pin. The path is a NOTE about the report, and stderr is where
/// notes go.
///
/// A failure to write is reported on stderr for the same reason: a line on
/// stdout would put something that is not the report into the report.
async fn flush_report(
  lines : Array[String],
  out_path : String,
  prov : ScanProvenance,
  root : String,
) -> Unit {
  if out_path == "" || lines.length() == 0 {
    return
  }
  let name = scan_report_name(prov, root)
  let path = report_path(out_path, name)
  let dir = parent_dir(path)
  if dir != "" {
    let _ = @fs.mkdir(dir, recursive=true, allow_existing=true) catch {
      err => {
        eprintln("ERROR\t--out: cannot create the directory \{dir}: \{err}")
        return
      }
    }
  }
  let text = lines.join("\n") + "\n"
  let _ = @fs.write_text(path, text) catch {
    err => {
      eprintln("ERROR\t--out: cannot write \{path}: \{err}")
      return
    }
  }
  eprintln("OUT\t\{path}")
}

///|
/// Public entry point. `target` is a registry coordinate or a path; the
/// module's root package forwards the CLI arguments here, which is what makes
/// `moonx riantr/moonbit_static_analysis@latest <target>` work without naming
/// a package (an unpinned `moonx <module>` needs a root executable — otherwise
/// it looks for a prebuilt wasm asset that mooncakes does not have).
///
/// `excludes` names directory entries to skip. It exists because a dot-directory
/// rule cannot catch everything: a project may keep vendored registry snapshots
/// under an ordinary name, and on one such tree those snapshots were 1020 files
/// and 126,687 findings — 88% of everything the scan reported, none of it the
/// target's own code.
///
/// `extern_iface_dirs` are additional directories to scan for `.mbti` files
/// whose declared type and value names should be treated as valid bindings
/// even when they live outside the file under analysis. The classic case is
/// a dependency: a `.mbt` file that uses `Command` (defined in `@argparse`)
/// would otherwise be reported as `undefined name 'Command'`. The simplest
/// way to provide argparse's `.mbti` is to `moon fetch moonbitlang/argparse`
/// separately and pass `.repos` here; auto-fetching the target's own
/// `moon.mod` imports is on by default and can be turned off with
/// `auto_fetch_deps = false`.
///
/// `findings_shown_per_file` is how many findings are PRINTED per file. It is
/// a printing limit and nothing else: the counts in the SUMMARY come from
/// every finding, so raising it reveals findings that were already counted
/// and changes no number in the summary. The default is
/// `default_findings_shown_per_file`.
///
/// 0506. `show_notices` is the WHOLE per-line list of notices, which is the
/// default's opposite. By default a notice is printed only when it can hide a
/// finding -- when its region lies inside some function's extent -- and the
/// rest are counted by shape in the `NOTICES` table. `show_notices` prints
/// every notice per line, which is what the tool did before 0506 and what
/// every measurement that reads the rendered list needs.
///
/// 0677. `show_unreliable` is a SECOND flag of the same kind, for the other
/// half of the output: a file that stopped at `region_line` has its post-boundary
/// findings counted in `unreliable` and left out of `findings`, because they
/// come from a tree that had already failed to read the file. The count was
/// reachable and the findings were not -- causalnex's QA had to patch the source
/// to read past the boundary and see them. `show_unreliable` lists them per file
/// under an `UNRELIABLE` header, capped by `findings_shown_per_file` like every
/// other finding line. It changes NO count: the SUMMARY is byte-identical
/// either way, and the PARTIAL line's wording says which mode printed it.

///|
/// The scan, as it was before 0655: the same scan, with no report FILE.
///
/// 0655 added `--out`, and it first added a PARAMETER to this function -- which
/// would have broken every consumer that calls it, and would have forced a
/// MINOR release (this repository's rule: "a `pub` struct gaining a field
/// breaks any consumer that constructs it, so that is a MINOR bump, not a
/// patch") for a CLI flag. So the parameter went to `scan_to` instead, and
/// this function kept the signature it has had since 0.6.0.
///
/// An empty report path is what "no report file" has always meant, so the
/// wrapper is not a special case: it is the same scan with the file turned
/// off.
pub async fn scan(
  target : String,
  excludes : Array[String],
  extern_iface_dirs : Array[String],
  auto_fetch_deps : Bool,
  mmd_out : String,
  per_function : Bool,
  findings_shown_per_file : Int32,
  show_notices : Bool,
  profile : Profile,
  metrics : Bool,
  contexts : Bool,
  taint_sources : Array[String],
  taint_sinks : Array[String],
) -> Unit {
  scan_to(
    target, excludes, extern_iface_dirs, auto_fetch_deps, mmd_out, per_function,
    findings_shown_per_file, show_notices, false, profile, metrics, contexts, taint_sources,
    taint_sinks, "",
  )
}

///|
/// Public entry point, and the one that writes the report FILE as well.
///
/// `out_path` is where the text report goes: "" for no file, "@" for the
/// default `_build/qa/<name>.md`, a path ending in a separator for a
/// DIRECTORY that keeps the auto name, and any other path for that exact file.
/// The path is announced on STDERR, and the report on stdout is unchanged.
///
/// This is `scan` plus one thing, and it is a SEPARATE function rather than a
/// new parameter on `scan`, because `scan` is `pub` and a published artifact's
/// public surface is what a reader's build binds to. See `scan`.
pub async fn scan_to(
  target : String,
  excludes : Array[String],
  extern_iface_dirs : Array[String],
  auto_fetch_deps : Bool,
  mmd_out : String,
  per_function : Bool,
  findings_shown_per_file : Int32,
  show_notices : Bool,
  show_unreliable : Bool,
  profile : Profile,
  metrics : Bool,
  contexts : Bool,
  taint_sources : Array[String],
  taint_sinks : Array[String],
  out_path : String,
) -> Unit {
  // 0587. THE TAINT SPECIFICATION IS READ FIRST, and a malformed sink is
  // REFUSED rather than dropped: a sink whose index was silently ignored
  // would scan the program and report nothing, which looks exactly like a
  // clean program.
  // THE REPORT BUFFER. Every line the scan prints also goes in here, so the
  // same text can be written to a file at the end. It is declared BEFORE the
  // first print, because a line printed before the buffer exists would be in
  // the file and not on stdout -- and the file and stdout must be the SAME
  // text.
  let lines : Array[String] = []
  let taint = @flow.taint_spec_empty()
  for s in taint_sources {
    @flow.taint_spec_source(taint, s)
  }
  for s in taint_sinks {
    if !@flow.taint_spec_sink_text(taint, s) {
      emit(
        lines,
        "ERROR\ttaint sink '\{s}' is not '<function>:<argument index>'",
      )
      return
    }
  }
  let root = locate(target)
  if root == "" {
    emit(lines, "ERROR\tcannot locate source for target: \{target}")
    return
  }
  if excludes.length() > 0 {
    emit(lines, "EXCLUDE\t\{excludes.join(" ")}")
  }
  emit(lines, "TARGET\t\{target}\t\{root}")
  let files : Array[String] = []
  let complete = collect(root, files, excludes)
  if complete {
    emit(lines, "SCANNED\t\{files.length()} files under \{root}")
  }
  // Build the cross-file symbol table BEFORE iterating files: a single
  // walk over the target's tree + the user's extern dirs is cheaper than
  // re-walking per file, and the table is immutable from here on.
  if auto_fetch_deps {
    fetch_moon_mod_imports(root)
  }
  let iface_dirs : Array[String] = [root]
  for d in extern_iface_dirs {
    iface_dirs.push(d)
  }
  // 0664. THE TOOLCHAIN'S OWN CORE IS INDEXED, ALWAYS.
  //
  // `moonbitlang/core` is not a REGISTRY dependency: the toolchain bundles
  // it, so it is in no project's `.mooncakes` and in no `.repos`.  Every
  // MoonBit package gets it for free, so every name it declares is a name
  // the analysed code may use WITHOUT importing anything -- and the
  // analyzer's own ambient table holds only the NAMES of some of them, with
  // no signature at all.
  //
  // MEASURED on the 41-project corpus: indexing the toolchain's core
  // interfaces took `unresolved` from 169 to 11 (-93.5%), `actionable` from
  // 16 to 7, and `iface-sig.available` from 2436 to 2831.  Nine of the
  // sixteen actionable findings it removed were nine `unknown type 'Logger'
  // in interface signature` on nine stale `pkg.generated.mbti` files -- and
  // `Logger` IS declared, by `moonbitlang/core/builtin`:
  // `pub(open) trait Logger { ... }`.  The analyzer did not know it because
  // core is in no dependency tree.
  //
  // IT IS NOT OPTIONAL, because the toolchain is the ORACLE for "does the
  // compiler accept this name", and the oracle's own standard library is
  // part of that answer.  The one thing it is allowed to be is INVISIBLE:
  // when the directory cannot be found, nothing is indexed and nothing is
  // said, because there is nothing to say.
  let core_dir = toolchain_core_dir()
  if core_dir != "" {
    iface_dirs.push(core_dir)
    emit(
      lines,
      "IFACE\tindexed the toolchain's own core interfaces: \{core_dir}",
    )
  }
  let (iface_tab, own_iface_tab, skipped_dot, iface_dirs_read) = collect_iface_symtabs(
    iface_dirs,
  )
  if iface_tab.n_types() + iface_tab.n_values() > 0 {
    emit(
      lines,
      "IFACE\ttypes=\{iface_tab.n_types()}\tvalues=\{iface_tab.n_values()}\t(dirs=\{iface_dirs_read})",
    )
  }
  if skipped_dot > 0 {
    emit(
      lines,
      "IFACE\t\{skipped_dot} dot-directories under the target were NOT read for interface names (they hold a dependency's code); pass --extern-iface-dir <that path> to index them",
    )
  }
  // Per-package tables, built once. `union` returns a fresh table rather than
  // merging in place: merging into `iface_tab` itself would hand every
  // package's private names to every other package.
  let (priv_tabs, tree_enum_ctors) = collect_private_symtabs(files)
  // 0666 -- THE PUBLIC ENUM CONSTRUCTORS OF THE TREE GO INTO THE SHARED
  // TABLE, and this is where the cross-package rule lives.
  //
  // The `.mbti` reader already puts them there: `parse_iface` harvests the
  // constructors of every `enum` and `suberror` body into the shared
  // cross-file table, so a public variant resolves in any package of the
  // scan. What was missing is the case where the interface file is NOT in the
  // tree -- MoonBit generates `pkg.generated.mbti` into `_build`, and a scan
  // excludes `_build` -- so the package contributed nothing at all.
  //
  // THE NAMES ARE PUBLIC ONES ONLY, because that is what the `.mbti` reader
  // sees: a generated interface declares `pub` and `pub(all)` items alone. A
  // package-private enum's constructors stay package-local, which is what the
  // per-package table is for.
  //
  // WHAT THIS COSTS, stated rather than discovered later: a public enum
  // constructor of ANY package in the tree resolves in EVERY package of the
  // tree, whether or not this file imports that package. The toolchain would
  // reject such a use (4021, "The value identifier is unbound"), so this
  // trade loses a true positive. It is the SAME trade the shared `.mbti` table
  // already makes -- a public name of any package of the tree resolves
  // anywhere in it -- and it fails toward silence.
  for c in tree_enum_ctors {
    iface_tab.add_value(c)
  }
  let file_tabs : Map[String, @core.IfaceSymTab] = Map([])
  let mut priv_names = 0
  for d, t in priv_tabs {
    priv_names += t.n_types() + t.n_values()
    file_tabs.set(d, @core.IfaceSymTab::union(iface_tab, t))
  }
  // Stated rather than silent, for the reason the dot-directory count above is:
  // a table missing names it never looked for is indistinguishable from a
  // target that has none.
  if priv_tabs.length() > 0 {
    emit(
      lines,
      "PRIVTAB\tpackages=\{priv_tabs.length()}\tnames=\{priv_names}\t(package-private top-level names, sibling files only)",
    )
  }
  // Verdicts collected in the loop, then handed to `aggregate` at the end so
  // the SUMMARY-line math has a single source of truth and a unit-testable
  // shape. Computing it inline is what produced the `+withheld` double-count
  // in 0.4.0: `withheld` is a subset of `unreliable`, and adding it to the
  // sum on top of `unreliable` is a category error that the printed identity
  // then asserted as a fact.
  let verdicts : Array[Verdict] = []
  // Per-kind totals, so the split this project is built around is visible in the
  // output instead of being a claim in the README. `.mbti` / `.mbtp` / `.mbt.md`
  // are audited properly and show a high parsed ratio; `.mbt` is a subset and
  // shows a low one. A user can now see that in one place instead of having to
  // take the word for it.
  let kind_files : Map[String, Int32] = Map([])
  let kind_parsed : Map[String, Int32] = Map([])
  let kind_defects : Map[String, Int32] = Map([])
  let kind_notices : Map[String, Int32] = Map([])
  let kinds : Array[String] = [".mbt", ".mbti", ".mbtp", ".mbt.md", ".mbtx"]
  // 0506. The notices that hide nothing, collected across the whole tree and
  // printed ONCE, by shape, at the end. They are collected rather than counted
  // here so the table can be a breakdown and not a second total: the per-file
  // `notices=N` is already the file's count, and this is what the tree adds up
  // to.
  let aggregated_notices : Array[@report.Report] = []
  let mut printed_notice_count = 0
  // 0541. The tree-wide call-context ledger. Accumulated here rather than in
  // `Verdict`/`Summary` because it is a fact about the ANALYSIS and not about
  // the program: `Summary`'s numbers go onto the SUMMARY line and are pinned by
  // eight corpus stages, and a diagnostic that rides with them would move every
  // one of those numbers the day it changed.
  let mut ctx_total = @core.CtxLedger::zero()
  for f in files {
    // a directory with no `.mbt` of its own — a lone `.mbti`, a script — falls
    // back to the shared table, which is exactly what every file used before
    // packages were separated
    let tab = match file_tabs.get(dir_of(f)) {
      Some(t) => t
      None => iface_tab
    }
    let (v, file_ctx, unreliable_findings) = analyze(
      f, tab, per_function, profile, contexts, taint,
    )
    ctx_total = ctx_total.plus(file_ctx)
    verdicts.push(v)
    kind_files.set(v.kind, bump(kind_files, v.kind))
    let d = v.findings.length() - v.notices
    kind_defects.set(v.kind, get_or_zero(kind_defects, v.kind) + d)
    kind_notices.set(v.kind, get_or_zero(kind_notices, v.kind) + v.notices)
    if v.parsed {
      kind_parsed.set(v.kind, bump(kind_parsed, v.kind))
      let n = v.findings.length()
      // A subset notice ("this declaration form is not analysed") is not a
      // defect in the reader's code. Counting it as one made the self-scan
      // report `actionable=92` when the true defect count was 0, which is worse
      // than reporting nothing: it reads as "this tool found 92 problems here".
      if n == 0 {
        // 0507. `unchecked` says how many calls the type lens could NOT check
        // in this file. It is printed on the CLEAN line too, because a clean
        // file whose calls went unchecked is the case the word "clean" used
        // to hide: there was nothing to report, and nothing had been checked
        // either. The count is a disclosure, not a finding, and it is NOT part
        // of the SUMMARY's sum.
        emit(lines, "CLEAN\t\{v.kind}\tunchecked=\{v.n_unchecked}\t\{v.path}")
      } else {
        emit(
          lines,
          "FOUND\t\{v.kind}\tdefects=\{n - v.notices}\tnotices=\{v.notices}\tunchecked=\{v.n_unchecked}\t\{v.path}",
        )
        // 0506. The printed set is the defects plus the notices that can HIDE
        // something; the rest are counted. The per-file `notices=N` above is
        // unchanged either way -- it is the file's notice count, and the count
        // is not the problem, the VOLUME of lines about it was.
        let (printed, aggregated) = partition_findings(
          v.findings,
          v.hiding,
          show_notices,
        )
        for r in aggregated {
          aggregated_notices.push(r)
        }
        printed_notice_count += count_notices(printed)
        let (shown, more) = show_plan(printed.length(), findings_shown_per_file)
        for i in 0..<shown {
          emit(lines, printed[i].render())
        }
        if more {
          emit(lines, "...  \{printed.length() - shown} more in this file")
        }
      }
    } else {
      // Partly understood: report what was read up to the first real failure
      // and say plainly how much came after it and is therefore not evidence.
      // The reason tally lives in `tally_partial_reasons`, which counts EVERY
      // partial file — one with pre-boundary findings is as blind after its
      // boundary as one without.
      let n = v.findings.length()
      // 0677. THE FLAG CHANGES THE WORDING OF THIS LINE ONLY WHEN IT IS ON:
      // with `show_unreliable` the findings after the boundary ARE listed
      // below, so "not shown" would be false. The default output is
      // byte-identical to what it was before the flag existed.
      let after = if show_unreliable && v.unreliable > 0 {
        "\{v.unreliable} after it listed below as UNRELIABLE"
      } else {
        "\{v.unreliable} after it not shown"
      }
      if n > 0 {
        emit(
          lines,
          "PARTIAL\t\{v.kind}\tdefects=\{n - v.notices}\tnotices=\{v.notices}\tunchecked=\{v.n_unchecked}\tread up to line \{v.region_line}, \{after}\t\{v.path}",
        )
        let (printed, aggregated) = partition_findings(
          v.findings,
          v.hiding,
          show_notices,
        )
        for r in aggregated {
          aggregated_notices.push(r)
        }
        printed_notice_count += count_notices(printed)
        let (shown, more) = show_plan(printed.length(), findings_shown_per_file)
        for i in 0..<shown {
          emit(lines, printed[i].render())
        }
        if more {
          emit(
            lines,
            "...  \{printed.length() - shown} more before the boundary in this file",
          )
        }
      }
      // 0677. THE UNRELIABLE FINDINGS, WHEN ASKED FOR. They come from a tree
      // that had already failed to read the file, so they are evidence about
      // what the reader did not read, not about the code -- and the header says
      // so on every file, because a reader who skips the flag's documentation
      // must still see it. They are capped by the same per-file printing limit
      // as every other finding line, and they change NO count: the SUMMARY is
      // byte-identical with and without the flag.
      if show_unreliable && unreliable_findings.length() > 0 {
        // The list is BOUND before the loop: `moon fmt` splits a long `for`
        // header across lines (`for` alone, the iterator on the next), and the
        // reader does not read that shape (see the note beside `notice_lines`
        // above). The bound name keeps the header on one line.
        let ul = unreliable_lines(
          v.kind,
          v.region_line,
          v.path,
          unreliable_findings,
          findings_shown_per_file,
        )
        for l in ul {
          emit(lines, l)
        }
      }
    }
  }
  // The SUMMARY numbers come from `aggregate`, a pure function over the
  // collected verdicts, so the math has a single source of truth and a test
  // can pin the printed identity. The identity itself:
  //
  //   total        = sum(v.total) over every file
  //               = (sum of pre-boundary findings over every file)
  //               + (sum of post-boundary findings over every file)
  //               = (actionable + notices) + unreliable
  //
  // `withheld` is a SUBSET of `unreliable`: it is the post-boundary count of
  // the partial files whose pre-boundary finding count is zero. The reason it
  // exists as a separate number is operational ("how many findings are in
  // files the analyzer found nothing trustworthy in"), not arithmetical; it
  // is intentionally not part of the sum, and adding it on top of
  // `unreliable` would double-count. Asserted in the test `sa_test.mbt`.
  let s = aggregate(verdicts)
  // 0506. The notices that hide nothing, printed ONCE for the whole tree, by
  // shape. The TABLE is the aggregate's whole output: the count per shape is
  // what a reader wants ("the analyzer did not read 6,148 test blocks"), and
  // the per-line version of the same fact was 6,148 lines.
  //
  // Whether the table is shown at all, and what its TOTAL line says, are
  // `notice_lines`' decisions -- they are pure, and they are pinned by this
  // package's own tests. The TOTAL line reconciles the two halves -- the
  // notices printed per line and the notices aggregated here -- against the
  // SUMMARY's `notices`, so a reader (and a gate) can check that nothing was
  // dropped on the way.
  let total_notices = s.notices
  // THE TABLE IS BOUND BEFORE THE LOOP, and that is not a style choice.
  //
  // `moon fmt` splits a long `for` header across lines -- `for` alone on one
  // line, the iterator clause on the next -- and the frontend does not READ
  // that shape: the parser bumps `for` and asks for the loop variable at once
  // (`expect_name("loop variable")`), so the newline in between is the wrong
  // token. MEASURED, with the toolchain as the oracle: `moon check` ACCEPTS
  //
  //     for
  //       x in xs {
  //
  // and this analyzer reports the file PARTIAL with "expected loop variable".
  // Writing that shape would have left the analyzer unable to read its own
  // source, and the self-scan stage of the release gate would have failed on
  // `files != parsed`. The bound variable keeps the header on one line.
  //
  // THIS IS NOT 0482's SETTLED REJECTION. 0482 settled the C-STYLE head on
  // the line after the `for` -- `for` / `i = 0;` / ... -- and the toolchain
  // REJECTS that shape, so the analyzer's rejection there is correct. The
  // shape here is the MOONBIT-STYLE binder head, `for` / `x in xs {`, and
  // the toolchain accepts it. The gap is real and it is NOT fixed here: it
  // is a parser increment of its own, and it is written up in NARRATIVE.md
  // with its measurement.
  let table = notice_lines(
    total_notices, printed_notice_count, aggregated_notices, show_notices,
  )
  for line in table {
    emit(lines, line)
  }
  let pct = if files.length() == 0 {
    0
  } else {
    s.parsed_files * 1000 / files.length()
  }
  emit(
    lines,
    "PARSED\t\{s.parsed_files}/\{files.length()} files understood (\{pct / 10}.\{pct % 10}%); \{s.partial_files} more read only up to their first parse error",
  )
  for k in kinds {
    let nf = get_or_zero(kind_files, k)
    if nf > 0 {
      emit(
        lines,
        "BYKIND\t\{k}\tfiles=\{nf}\tparsed=\{get_or_zero(kind_parsed, k)}\tdefects=\{get_or_zero(kind_defects, k)}\tnotices=\{get_or_zero(kind_notices, k)}",
      )
    }
  }
  // Unparsed files are counted by reason rather than listed. One line per file
  // would replace thousands of findings with thousands of lines and teach the
  // reader to scroll past the section that matters. `tally_partial_reasons`
  // counts every partial file, whatever its pre-boundary findings were.
  let (reasons, examples) = tally_partial_reasons(verdicts)
  let unreadable = files.length() - s.parsed_files
  if unreadable > 0 {
    emit(
      lines,
      "NOTPARSE\t\{unreadable} files, \{s.withheld} finding(s) withheld — they measure what this analyzer does not understand, not what your code does",
    )
    for r, c in reasons {
      emit(lines, "  \{c}x  \{r}")
      let ex = match examples.get(r) {
        Some(a) => a
        None => []
      }
      for p in ex {
        emit(lines, "      e.g. \{p}")
      }
    }
  }
  emit(
    lines,
    "SUMMARY\tfiles=\{files.length()}\tparsed=\{s.parsed_files}\tactionable=\{s.actionable}\tnotices=\{s.notices}\tunreliable=\{s.unreliable}\twithheld=\{s.withheld}\tunchecked=\{s.n_unchecked}\ttotal=\{s.total}\t(actionable+notices+unreliable = total; withheld ⊆ unreliable; unchecked calls are not findings)",
  )
  if !complete {
    emit(
      lines,
      "NOTE\tthis tree exceeded the \{max_files}-file cap; the counts above cover only what was walked",
    )
  }
  // 0521. THE ADEQUACY BLOCK, opt-in. It prints AFTER the SUMMARY because the
  // SUMMARY is the "what was found" identity and this is the "how much was
  // checked" statement that gives the first one a scale -- reading it in the
  // other order invites the mistake of taking `actionable=0` as a verdict.
  //
  // Opt-in rather than always-on for a measured reason: every SUMMARY-pinning
  // stage of the release gate parses the lines above it, and eight of them
  // match `^SUMMARY` to the end of the line. A block that always printed would
  // be eight stages' worth of new output to re-derive, and NONE of it would be
  // a change in what the analyzer found. `--metrics` is the spelling a reader
  // uses when they want the number.
  if metrics {
    for line in metrics_lines(verdicts, s, files.length()) {
      emit(lines, line)
    }
    // 0604. THE HAND-MODELLED NATIVE SURFACE, MEASURED AGAINST THE DECLARED
    // ONE -- the deck's p.57 against the toolchain's own interfaces.
    //
    // IT IS ITS OWN LINE and not one of `metrics_lines`, because
    // `metrics_lines` is a PURE function of the verdicts and the Summary, and
    // this is a function of the TARGET'S INTERFACES.
    let declared : Array[String] = []
    for k, _ in own_iface_tab.all_values() {
      declared.push(k)
    }
    let ns = @core.native_surface_coverage(declared)
    emit(
      lines,
      "METRICS\tnative-surface\tmodelled=\{ns.modelled}\tdeclared=\{ns.declared}\tcovered=\{ns.covered}\tmissing=\{ns.missing}\tmodelled-only=\{ns.modelled_only}\t(the hand-modelled builtin table against the methods the target's OWN interfaces declare for those types)",
    )
  }
  // 0541. THE CALL-CONTEXT BLOCK, also opt-in, and its own flag rather than a
  // line in the block above. Two reasons, and the second is the one that
  // decided it:
  //
  //   * `metrics_lines` is a PURE function of `verdicts` and the `Summary`, and
  //     that is stated as a property of the code and pinned by its test file
  //     (`sa_0521_test.mbt`: "every number in `metrics_lines` is derived from
  //     `verdicts` and the `Summary`, and nothing is re-measured"). This ledger
  //     is neither, so it cannot live there without making that sentence false.
  //   * it answers a different question. `--metrics` asks "how much of this
  //     program did the analyzer check"; this asks "how did the analyzer spend
  //     its executions doing it" -- §8.3 versus §8.4 is a design decision, not
  //     an adequacy ratio.
  if contexts {
    emit(lines, ctx_line(ctx_total))
  }
  if mmd_out != "" {
    emit_mmd(mmd_out, verdicts, s, target, root, findings_shown_per_file)
  }
  // THE FILE, LAST. The report is written after everything that produced it
  // has been printed, so a file that exists is a file with the whole report
  // in it -- and the provenance is taken from the SAME call the mermaid
  // artifact uses, so the two names cannot describe different scans.
  let prov = provenance_for(target, root)
  flush_report(lines, out_path, prov, root)
}

///|
/// Write the scan as a mermaid diagram, if the user asked for one.
///
/// Opt-in, and stdout above is untouched either way: the text report is the
/// authoritative output, and the drawing is lossy BY CONSTRUCTION —
/// `mermaid_states` ranks files by actionable count and stops at its own cap,
/// saying so in a `%% THIS DRAWING IS A SUBSET` comment. A tool that made the
/// picture the only output would hide that.
///
/// The default lands in the WORKING DIRECTORY, never inside the analysed tree.
/// This module's stated invariant is that it only ever reads the target's
/// files; dropping an artifact into someone's source repository would break a
/// promise the docs make and would dirty a tree the user may not own.
///
/// The provenance — target, version, TOOLCHAIN, stamp — comes from the same
/// `provenance_for` every other caller uses, so the filename and the document
/// header cannot disagree about what a scan was.
///
/// An earlier version of this function assembled its own provenance and left
/// `scanned_at` empty, on the belief that no clock was reachable because
/// `moonbitlang/async`'s `event_loop` sits under `internal`. That was wrong:
/// `moonbitlang/async` re-exports it publicly as `pub using @event_loop {now}`,
/// and `provenance_for` had been calling it since 0.4.5. The symptom was a file
/// named `..._unknown.mmd` on a scan whose header knew perfectly well when it
/// ran. Both the workaround and its stated reason are gone.
///
/// A failure to write is reported and then swallowed, like every other I/O
/// failure here: there is no non-zero exit available (see the root `main.mbt`),
/// so the best this can do is say what went wrong.
async fn emit_mmd(
  dest : String,
  verdicts : Array[Verdict],
  s : Summary,
  target : String,
  root : String,
  findings_shown_per_file : Int32,
) -> Unit {
  let prov = provenance_for(target, root)
  let text = mermaid_states(
    verdicts, s, prov, findings_shown_per_file, max_files,
  )
  let path = if dest == "@" { scan_artifact_name(prov, root) } else { dest }
  @fs.write_text(path, text) catch {
    _ => {
      println("ERROR\t--mmd: cannot write \{path}")
      return
    }
  }
  println("MMD\t\{path}")
}

///|
/// Resolve a target to a directory holding its source. A coordinate is
/// fetched; a path is used as-is. Returns "" when nothing can be found.
async fn locate(target : String) -> String {
  if is_coordinate(target) {
    let (mod, ver) = split_coord(target)
    if mod == "" {
      return ""
    }
    // `moon fetch` resolves a BARE module to the newest version itself, and
    // rejects an explicit `@latest` ("unexpected character 'l' while parsing
    // major version number"), so only a real version is passed through.
    let spec = if ver == "" { mod } else { mod + "@" + ver }
    let _ = @process.run("moon", ["fetch", spec])
    let base = ".repos/" + mod
    if ver != "" {
      // pinned: that exact directory, not "whatever is newest on disk"
      let pinned = base + "/" + ver
      let _ = @fs.readdir(pinned) catch { _ => return "" }
      return pinned
    }
    let versions = @fs.readdir(base) catch { _ => return "" }
    if versions.length() == 0 {
      return ""
    }
    // 0554. The newest version is chosen BY ITS NUMBERS. The last entry of
    // `readdir` is not the newest version: it is whatever order the filesystem
    // handed the entries over, and on this machine that order put 0.4.7 last
    // -- so the analyzer fetched 0.4.45 and analysed 0.4.7. See `version.mbt`.
    return base + "/" + newest_version(versions)
  }
  let _ = @fs.readdir(target) catch { _ => return "" }
  target
}

///|
/// A coordinate looks like `author/module`. Anything path-shaped (leading `.`
/// or `/`, a drive colon, a backslash) is treated as a path instead.
///
/// **`pub` was a workaround for a gap that 0.4.12 closed, and is kept as a
/// deliberate choice, not as an oversight.** It was added in 0.4.10 because the
/// analyzer resolved a cross-file name ONLY through a `.mbti`, where a
/// package-private `fn` appears in none (`moon info` does not list it), so the
/// 0.4.9 self-scan reported `no visible binding for 'is_coordinate'` and
/// `'split_coord'` on `provenance.mbt` — on code `moon check` accepts. Since
/// 0.4.12 the analyzer reads sibling `.mbt` files too, so the workaround is no
/// longer *needed*; it is left in place because these are genuinely part of this
/// package's surface (the provenance entry points call them) and un-`pub`ing
/// them now would change the published API for no measured gain. If you are
/// about to "tidy" this back to a private `fn`, that is the change to argue
/// about — not a cleanup.
pub fn is_coordinate(t : String) -> Bool {
  if t.has_prefix(".") ||
    t.has_prefix("/") ||
    t.contains(":") ||
    t.contains("\\") {
    false
  } else {
    t.contains("/")
  }
}

///|
/// Split `author/module[@version]` into its two parts. The version comes back
/// as "" when absent OR when it is `latest`, because `moon fetch` resolves a
/// bare module to the newest one itself.
///
/// `pub` for the reason given on `is_coordinate`: `provenance.mbt` names this
/// from another file, and a package-private function is in no `.mbti`, so the
/// analyzer cannot see the binding that is right there.
///
/// This split matters more than it looks. The fetch target and the `.repos`
/// path are built from DIFFERENT strings: fetching `author/module` lands in
/// `.repos/author/module/<version>/`. An earlier version of this file stripped
/// only `@latest` and kept a pinned version in the name, so
/// `...@0.3.1` was looked up at `.repos/author/module@0.3.1`, which never
/// exists — `@latest` worked only because stripping it was the same operation
/// that produced the right path. Any pinned target silently found nothing.
pub fn split_coord(t : String) -> (String, String) {
  let mut mod = ""
  let mut ver = ""
  let mut seen_at = false
  for c in t {
    if c == '@' {
      seen_at = true
      continue
    }
    if seen_at {
      ver = ver + c.to_string()
    } else {
      mod = mod + c.to_string()
    }
  }
  if ver == "latest" {
    ver = ""
  }
  (mod, ver)
}

///|
async fn is_dir(p : String) -> Bool {
  let d = @fs.opendir(p) catch { _ => return false }
  ignore(d)
  true
}

///|
/// The directory the TOOLCHAIN's own `moonbitlang/core` interfaces live in, or
/// `""` when the toolchain cannot be found.
///
/// THE DISCOVERY IS THE GENERATOR'S, VERBATIM.  `tools/gen_builtin_methods.ps1`
/// reads `<toolchain>/lib/core/**/pkg.generated.mbti`, and it finds that root
/// as `$MOON_HOME/lib/core`, falling back to `$USERPROFILE/.moon/lib/core`.
/// The same two candidates are tried here, in the same order, because a second
/// way of finding the same directory is a second way of disagreeing with it.
///
/// `MOON_HOME` is the moon HOME (`~/.moon`), not the user's home, so the
/// `.moon` suffix is added only on the fallback path.
async fn toolchain_core_dir() -> String {
  let moon_home = match @env.get_env_var("MOON_HOME") {
    Some(v) => v
    None =>
      match @env.get_env_var("USERPROFILE") {
        Some(v) => v + "/.moon"
        None =>
          match @env.get_env_var("HOME") {
            Some(v) => v + "/.moon"
            None => ""
          }
      }
  }
  if moon_home == "" {
    return ""
  }
  let dir = moon_home + "/lib/core"
  if is_dir(dir) {
    dir
  } else {
    ""
  }
}

///|
/// Walk `root` iteratively with an explicit stack and collect the analysable
/// files. Returns false when the cap was hit and the walk stopped early.
///
/// This used to recurse, one coroutine frame per directory level. An explicit
/// stack removes the coroutine-frame-per-level cost and makes it affordable to
/// report progress and to stop at a stated ceiling.
///
/// Progress is keyed on directories processed *as well as* on analysable files,
/// and that second key is not decoration. Measured on a 20-project tree (2460
/// analysable files out of 42k files total): with the file count as the only
/// key, the first `WALKING` line took 15 minutes to appear and was the only one
/// printed — the walk was still silent when it was stopped. Keying on files
/// alone cannot work, because the stretches that take the time are exactly the
/// ones containing nothing analysable: `moon_openblas/vendor` holds 19483
/// vendored files and `ML/CI` another 10572, and neither contributes a single
/// `.mbt`. The directory counter moves in every directory, analysable or not.
pub async fn collect(
  root : String,
  out : Array[String],
  excludes : Array[String],
) -> Bool {
  let stack : Array[String] = [root]
  let mut seen_dirs = 0
  let mut last_files = 0
  let mut last_dirs = 0
  while stack.length() > 0 {
    let dir = match stack.pop() {
      Some(d) => d
      None => break
    }
    let entries = @fs.readdir(dir) catch { _ => continue }
    for e in entries {
      // Skip build output, vendored registry sources (.mooncakes, .repos) and
      // every other dot-directory: none of them are the target's own source, and
      // walking them inflates the count with a dependency's code.
      //
      // A dot rule cannot catch everything. `excludes` is the caller's way to
      // name directories that hold a copy of somebody else's code under an
      // ordinary name.
      if e == "_build" || e.has_prefix(".") || excludes.contains(e) {
        continue
      }
      let p = dir + "/" + e
      if is_dir(p) {
        stack.push(p)
      } else if wanted(p) {
        if out.length() >= max_files {
          println(
            "CAP\tstopped at \{max_files} files; some of this tree was NOT analysed",
          )
          return false
        }
        out.push(p)
      }
    }
    seen_dirs = seen_dirs + 1
    if out.length() - last_files >= progress_every ||
      seen_dirs - last_dirs >= progress_every {
      last_files = out.length()
      last_dirs = seen_dirs
      println(
        "WALKING\tdirs=\{seen_dirs}\tfiles=\{out.length()} so far under \{root}",
      )
    }
  }
  true
}

///|
fn wanted(p : String) -> Bool {
  let n = base_of(p)
  let s = suffix_of(p)
  n.has_suffix(".mbt.md") ||
  s == "mbt" ||
  s == "mbti" ||
  s == "mbtp" ||
  s == "mbtx"
}

///|
fn kind_of(p : String) -> String {
  let s = suffix_of(p)
  let n = base_of(p)
  if s == "mbti" {
    ".mbti"
  } else if s == "mbtp" {
    ".mbtp"
  } else if n.has_suffix(".mbt.md") {
    ".mbt.md"
  } else if s == "mbtx" {
    ".mbtx"
  } else {
    ".mbt"
  }
}

///|
/// The findings a file contributes, after the PROFILE and after the `nosec`.
///
/// 0507. THE ORDER IS THE POINT, and it is the order the two features have to
/// be composed in:
///
///   1. the PROFILE, which removes whole families the reader does not want;
///   2. the `nosec`, which removes individual findings on individual lines;
///   3. the STALE-SUPPRESSION findings, which are produced LAST so that a
///      blanket `// nosec` cannot silence the warning about its own
///      staleness.
///
/// The stale findings are produced against the PROFILED list, so a `nosec`
/// that names a family the profile already removed is reported as stale: it
/// is not doing anything for the reader either, and saying so is the truth.
///
/// The result is what the TRUSTED-REGION SPLIT then works on, so `total`,
/// `unreliable` and `notices` all describe the same set of findings.
fn filtered_reports(
  raw : Array[@report.Report],
  src : String,
  profile : Profile,
) -> Array[@report.Report] {
  let filtered = apply_profile(raw, profile)
  let mut nosecs : Array[Nosec] = []
  if profile.honor_nosec {
    nosecs = parse_nosec(src)
  }
  let (kept, stale) = apply_nosec(filtered, nosecs)
  let all : Array[@report.Report] = []
  for r in kept {
    all.push(r)
  }
  for r in stale {
    all.push(r)
  }
  all
}

///|

///|
/// THE ONE PIPELINE RUN FOR A FILE, and the three ways it can be configured.
///
/// 0587. THE BRANCHES ARE STATEMENTS AND NOT AN `if` USED AS A VALUE, and the
/// reason is the one 0552 gave and 0586 followed: an `if` expression is outside
/// the analysed subset -- the frontend reads past it and says so -- and a region
/// the frontend does not read is a region the analyzer's OWN audit does not see
/// either. With the region suppression switched off, `taint`, `per_function` and
/// `track` all read as UNREAD, because their only reads were inside that
/// discarded region. MEASURED: the `taint` parameter this increment added took
/// the self tree's UnusedParam count from 30 to 31, and the finding named the
/// parameter and the line.
///
/// A `let mut r = ...` followed by an `if` would have run the pipeline TWICE,
/// because the default configuration would have been computed and then thrown
/// away. So the three configurations are three EARLY RETURNS: one call, one
/// result, and every read is in a statement the audit reads.
fn run_pipeline(
  src : String,
  n : String,
  extern_iface : @core.IfaceSymTab,
  per_function : Bool,
  track : Bool,
  taint : @flow.TaintSpec,
) -> @pipeline.PipelineResult {
  if track {
    return @pipeline.run_configured(
      src, n, extern_iface, per_function, true, taint,
    )
  }
  if per_function {
    return @pipeline.run_configured(src, n, extern_iface, true, false, taint)
  }
  @pipeline.run_configured(src, n, extern_iface, false, false, taint)
}

///|
/// The per-file verdict, AND the behavioral lens's call-context ledger for that
/// file. The two travel separately on purpose: the ledger belongs to no verdict,
/// no family, and no SUMMARY number, and putting it in `Verdict` would have made
/// a diagnostic field part of the record that every other consumer of `Verdict`
/// reads.
///
/// 0677. A THIRD VALUE, for the same reason the second one is not in `Verdict`:
/// the post-boundary findings (the ones counted in `unreliable` and left out of
/// `findings`) are a DIAGNOSIS of how far the reader got, not a result -- so
/// they travel beside the verdict rather than inside it, and only
/// `--show-unreliable` prints them. `Verdict` itself does not change shape.
async fn analyze(
  p : String,
  extern_iface : @core.IfaceSymTab,
  per_function : Bool,
  profile : Profile,
  track : Bool,
  taint : @flow.TaintSpec,
) -> (Verdict, @core.CtxLedger, Array[@report.Report]) {
  let src = read_or(p)
  let n = base_of(p)
  let k = kind_of(p)
  match k {
    // `.mbti` and `.mbtp` are audited in their own right, and there FParse means
    // "this file has a defect", not "I could not read it" — malformed interface
    // lines, duplicate signatures, unknown type references, string constants in
    // a logic body. Suppressing those would delete the entire product.
    //
    // The `.mbti` audit ends its type chain at the module-wide interface
    // table: a generated interface references the traits and errors OTHER
    // packages declare (`&Show`, `raise SnapshotError`), so `extern_iface`
    // resolves them before anything is reported.
    //
    // Both frontends are line-based and produce no cascade, so the whole file is
    // trusted: region_line 0, nothing withheld.
    ".mbti" => {
      let rs = filtered_reports(
        @moonfiles.iface(src, n, extern_iface),
        src,
        profile,
      )
      (
        Verdict::{
          path: p,
          kind: k,
          findings: rs,
          parsed: true,
          reason: "",
          total: rs.length(),
          notices: 0,
          region_line: 0,
          unreliable: 0,
          hiding: [],
          // 0521. No source-level call sites: this frontend is a script's
          // `import` block or a proof sketch, and neither runs the type lens.
          n_unchecked: 0,
          n_calls: 0,
          n_checked: 0,
          // 0603. No type lens ran for this file kind, so no call was visited
          // and no target was inferred.
          n_sig_available: 0,
          n_arity_agrees: 0,
          n_unknown_fn: 0,
          n_not_callable: 0,
          n_unresolved: 0,
          n_method_call: 0,
          n_dotdot_call: 0,
        },
        @core.CtxLedger::zero(),
        [],
      )
    }
    ".mbtp" => {
      let rs = filtered_reports(@moonfiles.proof(src, n), src, profile)
      (
        Verdict::{
          path: p,
          kind: k,
          findings: rs,
          parsed: true,
          reason: "",
          total: rs.length(),
          notices: 0,
          region_line: 0,
          unreliable: 0,
          hiding: [],
          // 0521. No source-level call sites: this frontend is a script's
          // `import` block or a proof sketch, and neither runs the type lens.
          n_unchecked: 0,
          n_calls: 0,
          n_checked: 0,
          // 0603. No type lens ran for this file kind, so no call was visited
          // and no target was inferred.
          n_sig_available: 0,
          n_arity_agrees: 0,
          n_unknown_fn: 0,
          n_not_callable: 0,
          n_unresolved: 0,
          n_method_call: 0,
          n_dotdot_call: 0,
        },
        @core.CtxLedger::zero(),
        [],
      )
    }
    ".mbt.md" => {
      let r = @moonfiles.literate(src, n)
      let reports = filtered_reports(r.reports, src, profile)
      let total = reports.length()
      // Same trusted-region split as `.mbt`: n_parse already excludes the
      // deliberate fence skips, so a document whose only complaint is "this
      // fence was not analysed" is still a document that was read, and a
      // document that hits a real failure keeps everything before it.
      let cut = r.first_error_line
      let reliable : Array[@report.Report] = []
      // 0677. THE POST-BOUNDARY FINDINGS ARE KEPT, not just counted: the
      // `unreliable` count was reachable and the findings behind it were not,
      // so `--show-unreliable` had nothing to print. Same split, one loop.
      let post : Array[@report.Report] = []
      for rep in reports {
        if cut > 0 && rep.span.start.line >= cut {
          post.push(rep)
          continue
        }
        reliable.push(rep)
      }
      // 0508. THE NOTICE COUNT IS A FUNCTION, so the number and the label on
      // the line are the same question asked in ONE place. A low-confidence
      // finding is a notice, so it leaves `actionable` and enters `notices`.
      let notices = count_notices(reliable)
      (
        Verdict::{
          path: p,
          kind: k,
          findings: reliable,
          parsed: cut == 0,
          reason: if cut == 0 {
            ""
          } else {
            r.parse_reason
          },
          total,
          notices,
          region_line: cut,
          unreliable: total - reliable.length(),
          hiding: r.hiding,
          // 0521. The literate frontend runs no type lens, exactly as the
          // `.mbtx` arm does not: zero calls visited, zero checked.
          n_unchecked: 0,
          n_calls: 0,
          n_checked: 0,
          // 0603. No type lens ran for this file kind, so no call was visited
          // and no target was inferred.
          n_sig_available: 0,
          n_arity_agrees: 0,
          n_unknown_fn: 0,
          n_not_callable: 0,
          n_unresolved: 0,
          n_method_call: 0,
          n_dotdot_call: 0,
        },
        r.ctx,
        post,
      )
    }
    _ => {
      // The behavioral lens's ENTRY POINT. The module entry executes a
      // function body only if something calls it from a top-level statement,
      // so on a library module it never executes one at all. The per-function
      // entry analyzes every function as if it were the program's entry.
      // 0541. `track` rides the SAME call rather than a second analysis: the
      // ledger and the findings must come from one execution of the module, or
      // the figure would describe a run nobody's findings came from.
      let r = run_pipeline(src, n, extern_iface, per_function, track, taint)
      let reports = filtered_reports(r.reports, src, profile)
      let total = reports.length()
      // The trusted region: everything before the first genuine read failure.
      //
      // A genuine read failure cannot survive this cut: a real failure on that
      // line would itself have set first_error_line to it. So the notices
      // counted below are counted by the SHARED predicate
      // (`@report.is_notice`), not by a second opinion about the family --
      // the renderer, this counter and the mermaid drawing must not be able to
      // disagree about what a notice is.
      let cut = r.first_error_line
      let reliable : Array[@report.Report] = []
      // 0677. THE POST-BOUNDARY FINDINGS ARE KEPT, not just counted: the
      // `unreliable` count was reachable and the findings behind it were not,
      // so `--show-unreliable` had nothing to print. Same split, one loop.
      let post : Array[@report.Report] = []
      for rep in reports {
        if cut > 0 && rep.span.start.line >= cut {
          post.push(rep)
          continue
        }
        reliable.push(rep)
      }
      // 0508. THE NOTICE COUNT IS A FUNCTION, so the number and the label on
      // the line are the same question asked in ONE place. A low-confidence
      // finding is a notice, so it leaves `actionable` and enters `notices`.
      let notices = count_notices(reliable)
      (
        Verdict::{
          path: p,
          kind: k,
          findings: reliable,
          parsed: cut == 0,
          reason: if cut == 0 {
            ""
          } else {
            r.parse_reason
          },
          total,
          notices,
          region_line: cut,
          unreliable: total - reliable.length(),
          hiding: r.hiding,
          n_unchecked: r.n_unchecked,
          n_calls: r.n_calls,
          n_checked: r.n_checked,
          n_sig_available: r.n_sig_available,
          n_arity_agrees: r.n_arity_agrees,
          n_unknown_fn: r.n_unknown_fn,
          n_not_callable: r.n_not_callable,
          n_unresolved: r.n_unresolved,
          n_method_call: r.n_method_call,
          n_dotdot_call: r.n_dotdot_call,
        },
        r.ctx,
        post,
      )
    }
  }
}

///|
fn get_or_zero(m : Map[String, Int32], k : String) -> Int32 {
  match m.get(k) {
    Some(x) => x
    None => 0
  }
}

///|
fn bump(m : Map[String, Int32], k : String) -> Int32 {
  let n = match m.get(k) {
    Some(x) => x
    None => 0
  }
  n + 1
}

///|
async fn read_or(p : String) -> String {
  @fs.read_text(p) catch {
    err => {
      println("SKIP\t\{p}\tunreadable: \{err}")
      return ""
    }
  }
}

///|
fn suffix_of(path : String) -> String {
  let mut tail = ""
  let mut after_dot = false
  for c in path {
    if c == '/' || c == '\\' {
      tail = ""
      after_dot = false
    } else if c == '.' {
      after_dot = true
      tail = ""
    } else if after_dot {
      tail = tail + c.to_string()
    }
  }
  tail
}

///|
fn base_of(path : String) -> String {
  let mut out = ""
  for c in path {
    if c == '/' || c == '\\' {
      out = ""
    } else {
      out = out + c.to_string()
    }
  }
  out
}

///|
/// The parent directory of a path, accepting EITHER separator. A target named
/// on the command line arrives with whatever the shell produced, and the file
/// list mixes both: this file builds child paths as `dir + "/" + entry` while a
/// user-typed Windows path keeps its backslashes. A package is a directory, so
/// this is the key the per-package symbol tables are filed under — and getting
/// it wrong is silent, because a wrong key just yields no table.
///
/// `pub` only so `sa_test.mbt` can pin the separator handling: a private `fn`
/// is invisible to another file in the same package, and the `.mbti` this
/// analyzer itself analyses would report it exactly the way it reported
/// `is_coordinate` in 0.4.10. Do not make this private again.
///
/// `"."` for a bare file name, and `"/"` when the separator is the very first
/// character, so a root-level path does not become empty.
pub fn dir_of(path : String) -> String {
  let chars = path.to_array()
  let mut cut = -1
  let mut i = chars.length() - 1
  while i >= 0 {
    if chars[i] == '/' || chars[i] == '\\' {
      cut = i
      break
    }
    i -= 1
  }
  if cut < 0 {
    "."
  } else if cut == 0 {
    "/"
  } else {
    let mut out = ""
    let mut j = 0
    while j < cut {
      out = out + chars[j].to_string()
      j += 1
    }
    out
  }
}

// ============================================================================
// Cross-file type symbol resolution (.mbti as a type source for .mbt analysis)
// ============================================================================
//
// When a `.mbt` file under analysis uses a name that is not declared in the
// file itself, the structural walk would fire FUndefinedName. The fix is to
// consult the `.mbti` files of OTHER packages and modules before reporting:
// if `Command` is a struct in `@argparse` and argparse's `.mbti` is in the
// table, the structural walk stays quiet.
//
// Two ways to populate the table:
//   - the user passes `--extern-iface-dir <dir>` (or several) and we walk
//     them for `.mbti` files; the natural target is `.repos/` after
//     `moon fetch` of the dependencies you want indexed.
//   - by default we also try to auto-fetch the direct imports of the
//     target's own `moon.mod` — `import { "moonbitlang/argparse" }` and
//     friends — and then the second pass picks them up from `.repos/`
//     too. Turn this off with `--no-auto-fetch-deps`.
//
// `collect_iface_symtabs` is a pure directory walk + read + parse; it does
// not shell out. `fetch_moon_mod_imports` is the only subprocess point.

///|
/// Read the target's `moon.mod`, find every `import { "author/pkg" }` line,
/// and `moon fetch` each one. Best-effort: a failure is logged at INFO level
/// and skipped (the rest of the scan continues without that dep's types).
/// Transitive deps are NOT followed — the user can fetch them by hand if a
/// .mbti they wrote is not enough.

///|
/// The exit code of a command, or 0 when the command could not be started.
///
/// `moonbitlang/core/async/process`'s `run` returns a `ProcessResult` and the
/// exit code is a field on it; the standalone `moonbitlang/async` module's `run`
/// returned the exit code directly. So the call site that wants the code now
/// reads it off the result, and a command that could not be STARTED at all is
/// reported as 0 -- the caller only ever asks "did it work", and a process that
/// never ran did not work.
async fn run_exit_code(cmd : String, args : Array[String]) -> Int32 {
  let res = @process.run(cmd, args) catch { _ => return 0 }
  res.exit_code
}

///|
async fn fetch_moon_mod_imports(root : String) -> Unit {
  let mod_path = root + "/moon.mod"
  let text = read_or(mod_path)
  if text == "" {
    return
  }
  let imports = parse_moon_mod_imports(text)
  if imports.length() == 0 {
    return
  }
  println("FETCH\t\{imports.length()} import(s) from moon.mod")
  let mut failed = 0
  for coord in imports {
    // Each failure is named. The 0.4.3 version ran the same loop with the
    // result discarded, so a coordinate that could not be fetched produced
    // no line at all here — only moon's own stderr — and the scan went on
    // as if the dependency's types were present.
    let ok = run_exit_code("moon", ["fetch", coord])
    if ok != 0 {
      failed += 1
      println("FETCH\tcould not fetch \{coord}")
    }
  }
  println(
    "FETCH\tdeposited under .repos/ — pass --extern-iface-dir .repos to index their interface names",
  )
  if failed > 0 {
    println(
      "FETCH\t\{failed} of \{imports.length()} import(s) not fetched; their types are NOT in the table below",
    )
  }
}

///|
/// Find every `"author/pkg"` string inside `import { ... }` blocks.
///
/// This used to scan for the bare 7-char text `import ` anywhere in the file
/// and then read quoted strings until the next `}`. Two bugs came out of that,
/// both measured on this module's own `moon.mod` (self-scan, 0.4.3):
///
///   1. It matched the word `import ` inside a COMMENT. This module's
///      moon.mod says "we never import them." in its header, which opened a
///      phantom import block; the quoted strings after it — the module's own
///      `name = "riantr/moonbit_static_analysis"` and
///      `repository = "https://github.com/..."` — were then read as
///      dependencies. The scan announced "4 import(s) from moon.mod" for a
///      file that declares exactly 1, and tried to fetch the module itself.
///   2. It accepted any quoted string containing a `/`, so the `https://`
///      repository URL became a coordinate and `moon fetch` failed twice with
///      "path contains an invalid component".
///
/// The fix is to scan line by line and skip `//` comments, and to accept
/// only a coordinate that looks like `author/module` — no scheme, no empty
/// segments. A `moon.mod` also allows a trailing `@version`, which is part
/// of the coordinate and is kept.
///
/// 0611. AND THE BLOCK MAY BE ONE LINE, which this reader used to miss.
///
///     import { "moonbitlang/core/error@0.1.2" }
///
/// That is valid `moon.mod` syntax, and it is MEASURED against the
/// toolchain's own parser rather than assumed: handed that line, `moon check`
/// reports "moon.mod only supports versioned registry dependencies in
/// `import`, found `moonbitlang/core/error`" — the same complaint the
/// multi-line form gets, which is to say the SYNTAX was read and the
/// COORDINATE was extracted.
///
/// And this reader SKIPPED it, silently, because the line that OPENS the
/// block used to `continue` before the strings on it were read. So the
/// dependency was never fetched, nothing said so, and the scan went on as if
/// the dependency's types were in the table — which is the 0.4.3 failure
/// mode exactly, the one the rewrite above was written to end.
///
/// The fix is to fall through to the string scan on the line that opens the
/// block instead of skipping it: `import {` carries no string, so the
/// multi-line form reads the same as it always did.
pub fn parse_moon_mod_imports(src : String) -> Array[String] {
  let out : Array[String] = []
  let mut in_import = false
  for raw in src.split("\n") {
    // Strip a `//` comment. moon.mod has no block comments and no string
    // escapes that would hide a `//`, so the first one starts the comment.
    let line = match raw.split_once("//") {
      Some((head, _)) => head
      None => raw
    }
    let t = line.trim()
    if t == "" {
      continue
    }
    // `import {` opens; `import` alone also opens (the `{` is on the next
    // line in some hand-written files); `}` closes.
    if t == "}" || t == "};" || t == "}," {
      in_import = false
      continue
    }
    if !in_import {
      if t == "import" ||
        t == "import{" ||
        t.has_prefix("import {") ||
        t.has_prefix("import{") {
        in_import = true
      } else {
        // NOT an import line: skip it, so the module's own `name = "..."` and
        // `repository = "https://..."` are never read as dependencies. That
        // skip is the 0.4.3 fix, and it is why the line that DOES open a
        // block falls THROUGH to the scan below rather than being skipped
        // with the rest -- a one-line `import { "a/b" }` carries its
        // coordinate on the opening line, and skipping that line is how the
        // dependency went missing. See the note on this function.
        continue
      }
    }
    // inside the block: take each quoted string, and only if it is a
    // coordinate rather than a URL or some other value. `split` yields
    // StringViews, so the candidate is reified before it is compared or
    // stored — the same reason `moonfiles` has `view_str`.
    for part in t.split("\"") {
      let q = reify(part)
      if is_module_coord(q) && !out.contains(q) {
        out.push(q)
      }
    }
    if t.has_suffix("}") {
      in_import = false
    }
  }
  out
}

///|
/// StringView -> String, by iterating characters. `split` returns views and
/// the rest of this file works in `String`.
fn reify(v : StringView) -> String {
  let buf = StringBuilder()
  for c in v {
    buf.write_char(c)
  }
  buf.to_string()
}

///|
/// True for `author/module` with an optional `@version` suffix — the shape
/// `moon fetch` accepts. Deliberately strict: a URL (`https://…`), a bare
/// `README.md`, and an empty or single-segment string are all rejected, so a
/// quoted value that is not a coordinate cannot be mistaken for one.
pub fn is_module_coord(s : String) -> Bool {
  if s == "" || s.contains("://") || s.has_prefix(".") {
    return false
  }
  // split off `@version`
  let base = match s.split_once("@") {
    Some((b, _)) => reify(b)
    None => s
  }
  if base == "" {
    return false
  }
  // Split by hand rather than with `String::split`. Measured on this
  // toolchain (probe, src/sa): `split` DOES keep the empty segments —
  // `"a//b"` yields three parts, the middle one empty — but
  // `split(...).length()` returns 0 for every input, so a segment-count
  // check written against it is a guard that never fires. Walking the
  // characters makes both facts visible in the code instead of in a probe.
  //
  // The registry requires `<author>/<module_name>`, so TWO segments is the
  // floor; a package inside a module adds more (`moonbitlang/core/error`).
  // Measured against `moon fetch`: one segment is rejected outright with
  // "must be in the form of <author>/<module_name>", while two or more
  // reach the registry lookup.
  let chars = base.to_array()
  let n = chars.length()
  let mut segs = 0
  let mut start = 0
  let mut i = 0
  while i < n {
    if chars[i] == '/' {
      if !ok_segment(chars, start, i) {
        return false
      }
      segs += 1
      start = i + 1
    }
    i += 1
  }
  // the segment after the final '/'; `start == n` means a trailing '/'
  if !ok_segment(chars, start, n) {
    return false
  }
  segs += 1
  segs >= 2
}

///|
/// One `/`-separated segment in [from, to): non-empty, and not `.` or `..`.
fn ok_segment(chars : Array[Char], from : Int32, to : Int32) -> Bool {
  if to <= from {
    return false
  }
  if to - from == 1 && chars[from] == '.' {
    return false
  }
  if to - from == 2 && chars[from] == '.' && chars[from + 1] == '.' {
    return false
  }
  true
}

///|
/// Walk a list of directories, read every `.mbti` file found, and merge
/// their declared type and value names into one `IfaceSymTab`.
///
/// The first root is the target itself, where the dot-directory skip is
/// right: `.repos`, `.mooncakes` and `.git` are a dependency's code, not the
/// target's. Every LATER root is a directory the user named on the command
/// line, and naming `.repos` is exactly how one points the analyzer at
/// fetched dependencies — so the dot rule is dropped for them. Measured on
/// 0.4.3: `--extern-iface-dir .repos` found the interfaces (a dot root is
/// read directly, its own name is never tested), but a dot-directory NESTED
/// inside a passed root was silently skipped — the walk found 1 type where
/// the directory held 4, and said nothing about the other 3.
///
/// Skipped dot-directories are now counted and reported, because a symtab
/// missing types it silently looked at is the same failure mode as a parser
/// that silently gives up: the reader cannot tell "nothing there" from
/// "never looked".
async fn collect_iface_symtabs(
  roots : Array[String],
) -> (@core.IfaceSymTab, @core.IfaceSymTab, Int32, Int32) {
  let tab = @core.IfaceSymTab::empty()
  // 0604. THE TARGET'S OWN INTERFACES, accumulated SEPARATELY and in the SAME
  // walk.
  //
  // AND IT IS THE SAME WALK ON PURPOSE. A second walk could disagree about
  // which files are in the tree, and the question 0604 asks -- what does the
  // TARGET declare about the built-in types -- is a question about the
  // target's own tree.
  let own = @core.IfaceSymTab::empty()
  let mut skipped_dot = 0
  // 0670 -- THE ROOTS THAT WERE ACTUALLY READ.  The count the report prints
  // as `(dirs=N)` used to be the LENGTH of the list of roots, and a root that
  // cannot be found was counted anyway -- so a run that named a directory
  // which does not exist reported one more interface tree than it indexed.
  //
  // The analyzer's own rule says what the right answer is, and it is written
  // a few lines above the core directory: "The one thing it is allowed to be
  // is INVISIBLE: when the directory cannot be found, nothing is indexed and
  // nothing is said, because there is nothing to say."  The COUNT said
  // something about a directory that was never found, so the count broke the
  // rule the report is built on.
  //
  // MEASURED, the WorkBuddy corpus, 2026-12-10: a scan that passes
  // `--extern-iface-dir <project>\.mooncakes` for every project -- the shape
  // the documentation shows -- printed `(dirs=3)` for all 70, while only 4
  // projects HAVE a `.mooncakes` and only those 4 were indexed.  The two
  // numbers that the count is there to reconcile -- `types` and `values` --
  // were IDENTICAL either way (ACG: 332 / 3277 both ways), which is the
  // proof that the extra root contributed nothing at all.
  let mut roots_read = 0
  for ri, root in roots {
    // the target is roots[0]; anything else was named by the user
    let user_named = ri > 0
    let stack : Array[String] = [root]
    let mut root_read = false
    while stack.length() > 0 {
      let dir = match stack.pop() {
        Some(d) => d
        None => break
      }
      let entries = @fs.readdir(dir) catch { _ => continue }
      if dir == root {
        root_read = true
      }
      for e in entries {
        if e == "_build" {
          continue
        }
        if !user_named && e.has_prefix(".") {
          continue
        }
        let p = dir + "/" + e
        if is_dir(p) {
          if !user_named && e.has_prefix(".") {
            skipped_dot += 1
            continue
          }
          stack.push(p)
        } else if e.has_suffix(".mbti") {
          let text = @fs.read_text(p) catch { _ => continue }
          let sub = @moonfiles.collect_iface_names(text)
          let _ = tab.merge(sub)
          // 0604. The TARGET's own interfaces, and not the user's extra
          // directories: the built-in surface is measured against what the
          // target declares, and a table that merges every fetched package's
          // interfaces cannot answer that.
          if !user_named {
            let _ = own.merge(sub)
          }
        }
      }
    }
    if root_read {
      roots_read += 1
    }
  }
  (tab, own, skipped_dot, roots_read)
}

///|
/// One symbol table per package DIRECTORY, holding the top-level names the
/// `.mbt` files in it declare — including the private ones a `.mbti` omits.
///
/// `collect_iface_symtabs` above cannot do this job: a generated interface
/// carries `pub` items alone, so every package-private top-level name was
/// invisible and each call to one was reported as `no visible binding`. On
/// riantr/pyroduct 0.1.29 that was 26 of 31 actionable findings, every one a
/// private top-level `fn` in the same directory as its caller.
///
/// Files come from the already-collected `files` list rather than a second
/// directory walk, and the table is filed by `dir_of` so a package sees only
/// its OWN files. Sibling-only visibility is the language rule — a package is
/// a directory — and a global table instead would let one package's private
/// names silence a real finding in another.
///
/// The analyzed file is IN its own table: it is part of its package, so a
/// top-level `const` it declares is a real binding even when the structural
/// walk does not register that declaration form itself.
///
/// 0666. THE PUBLIC ENUM CONSTRUCTORS OF THE TREE COME BACK BESIDE THE MAP.
/// They are the tree-wide half of the cross-package rule, and the reason they
/// are gathered HERE is that this function already reads every `.mbt` file of
/// the scan: a second pass over the tree would be a second walk for the same
/// answer.
async fn collect_private_symtabs(
  files : Array[String],
) -> (Map[String, @core.IfaceSymTab], Array[String]) {
  let out : Map[String, @core.IfaceSymTab] = Map([])
  let tree_ctors : Array[String] = []
  for f in files {
    if !f.has_suffix(".mbt") {
      continue
    }
    let text = @fs.read_text(f) catch { _ => continue }
    if text == "" {
      continue
    }
    let (sub, ctors) = @parser.collect_declared_names_with_ctors(text)
    for c in ctors {
      if !tree_ctors.contains(c) {
        tree_ctors.push(c)
      }
    }
    let d = dir_of(f)
    match out.get(d) {
      Some(t) => {
        let _ = t.merge(sub)
      }
      None => out.set(d, sub)
    }
  }
  // 0502. A TYPE'S METHOD MAY BE CALLED UNQUALIFIED, inside the package that
  // declares the type -- so the METHOD SEGMENT of every `Type::method` this
  // package declares is recorded as a value of this package's table.
  //
  // IT IS PACKAGE-LOCAL ON PURPOSE. This table is filed by DIRECTORY and
  // unioned only into the files of that same directory (see the note above
  // `collect_private_symtabs`), so a method of a type in package A cannot
  // silence a name in package B. Doing it in the SHARED cross-file table
  // would let every method name in the world resolve everywhere, which is not
  // the language's rule and would trade six false positives for an unknown
  // number of false negatives.
  //
  // => 判据: the rule the toolchain applies is "a method of a type you can
  // see", and the table this writes into is exactly the set of names one
  // package can see.
  for _, t in out {
    add_method_segments(t)
  }
  (out, tree_ctors)
}

///|
/// The METHOD SEGMENTS of a symbol table's qualified names: `Vector::makei`
/// contributes `makei`.
///
/// 0502. A TYPE'S METHOD MAY BE CALLED UNQUALIFIED, inside the package that
/// declares the type -- so the METHOD SEGMENT of every `Type::method` a
/// package declares is recorded as a value of that package's table.
///
/// MEASURED: moonbitlang/core `immut/vector/vector.mbt:68` declares
/// `pub fn[A] Vector::makei(..)` and `immut/vector/invariants_wbtest.mbt`
/// calls `makei(..)` at lines 227, 229, 230, 354, 363 and 366. The toolchain
/// accepts every one of them -- the whole `moonbitlang/core` package checks
/// with ONE error and it is not this name -- and the analyzer reported all
/// six as `no visible binding for 'makei'`.
///
/// ONLY THE SEGMENT AFTER THE LAST `::`, and only for a name that actually
/// carries one: a table holds `Type::method` for a method and `name` for
/// anything else, and `path_tail` of a name with no `::` is the empty string.
///
/// THE DUPLICATES ARE DROPPED, because the table is a set of names and two
/// types may declare a method of the same name.
pub fn method_segments(tab : @core.IfaceSymTab) -> Array[String] {
  let segs : Array[String] = []
  for k, _ in tab.all_values() {
    if k.contains("::") {
      let seg = @core.path_tail(k)
      if seg != "" && seg != k && !segs.contains(seg) {
        segs.push(seg)
      }
    }
  }
  segs
}

///|
/// Record every method segment of this table as a VALUE of this table.
///
/// THE SEGMENTS ARE COLLECTED FIRST: adding to the table while iterating it
/// would be iterating a map that the loop is changing.
///
/// A method is a FUNCTION, so the value is recorded with `is_const` false --
/// `src/types/infer.mbt` types a const as `TUnknown` and a function as
/// `TUnknownFn`, and a method is callable.
pub fn add_method_segments(tab : @core.IfaceSymTab) -> Unit {
  for seg in method_segments(tab) {
    tab.add_value(seg)
  }
}

///|
test "the report path has four shapes, and the default is the build directory" {
  // THE DEFAULT: `_build/qa/` and the auto name. The working directory is the
  // PROJECT the reader stands in, and a QA report does not belong among the
  // project's sources.
  assert_eq(report_path("@", "x.md"), "_build/qa/x.md")
  // AN EXACT FILE: the path is taken as it was given.
  assert_eq(report_path("out.md", "x.md"), "out.md")
  // A DIRECTORY: the trailing separator says so, and the auto name is kept.
  assert_eq(report_path("reports/", "x.md"), "reports/x.md")
  assert_eq(report_path("reports\\", "x.md"), "reports\\x.md")
}

///|
test "the directory is cut at the LAST separator, and either separator counts" {
  assert_eq(parent_dir("_build/qa/x.md"), "_build/qa")
  assert_eq(parent_dir("a/b/c/x.md"), "a/b/c")
  assert_eq(parent_dir("a\\b\\x.md"), "a\\b")
  assert_eq(parent_dir("a/b\\c/x.md"), "a/b\\c")
  // A FILE WITH NO DIRECTORY: nothing to create.
  assert_eq(parent_dir("x.md"), "")
}

///|
test "a multi-byte character in the path does not move the cut" {
  // THE CUT IS IN BYTES and the length is in bytes, so a path carrying a
  // multi-byte character is cut at the right place. A cut made in the wrong
  // unit produces a path that is not a path, and the write then fails with a
  // message about a path nobody asked for.
  assert_eq(parent_dir("qa/\u{4f60}\u{597d}/x.md"), "qa/\u{4f60}\u{597d}")
  assert_eq(parent_dir("qa/\u{4f60}\u{597d}\\x.md"), "qa/\u{4f60}\u{597d}")
}

///|
test "the default path's directory is the one the default names" {
  // THE TWO FUNCTIONS AGREE: the path the default builds lives in the
  // directory the default says it does.
  let path = report_path("@", "x.md")
  assert_eq(parent_dir(path), "_build/qa")
  assert_eq(path, "_build/qa/" + "x.md")
}
