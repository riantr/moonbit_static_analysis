///|
/// Parse a non-negative count. `None` when the text is not one.
///
/// The flag is REFUSED rather than silently taken as zero: a scan that printed
/// nothing because the flag was mistyped would look exactly like a clean file,
/// which is the failure mode the cap itself exists to stop.
fn parse_count(s : String) -> Int32? {
  // Seven digits is the ceiling: the cap is a PRINTING limit, and a number
  // that large is a typo rather than a request.
  if s.length() == 0 || s.length() > 7 {
    return None
  }
  let mut n = 0
  for ch in s {
    if !ch.is_ascii_digit() {
      return None
    }
    n = n * 10 + (ch.to_int() - '0'.to_int())
  }
  Some(n)
}

///|
/// Split a comma- or space-separated list of family ids.
///
/// 0507. Both separators are accepted because both are natural to type, and a
/// list that is split wrongly would silently select the wrong families.
fn split_ids(s : String) -> Array[String] {
  let out : Array[String] = []
  for part in s.split(",") {
    let p = part.to_owned()
    for piece in p.split(" ") {
      let t = piece.trim().to_owned()
      if t != "" {
        out.push(t)
      }
    }
  }
  out
}

///|
async fn main {
  let args = @env.args()
  // NOTE: this cannot exit non-zero. MoonBit exposes no process-exit entry point
  // in the packages available here (no `sys` package; moonbitlang/core/async has
  // only `Output::exit_code`, which reads a finished process). So a target that
  // cannot be located prints ERROR and still exits 0 — a caller must read the
  // output, not the exit code. Recorded as a known limitation.
  //
  // Usage:
  //   moonx riantr/moonbit_static_analysis@latest <target> [--exclude <dir>]...
  //                                          [--extern-iface-dir <dir>]...
  //                                          [--no-auto-fetch-deps]
  //                                          [--show-notices]
  //                                          [--show-unreliable]
  //                                          [--findings-shown-per-file N]
  //   <target>                registry coordinate (author/module[@version]) or a path
  //   --exclude               a directory name to skip, repeatable
  //   --extern-iface-dir      a directory to scan for `.mbti` files whose declared
  //                           types/values are treated as valid in every .mbt file
  //                           under analysis. Repeatable. The natural target is
  //                           `.repos/` after `moon fetch` of the dependencies you
  //                           want indexed. The target's own tree is always indexed.
  //   --no-auto-fetch-deps    by default the analyzer reads the target's
  //                           `moon.mod` and `moon fetch`es each direct import.
  //                           Pass this to skip the auto-fetch.
  //   --mmd <path>            ALSO write the scan as a mermaid `stateDiagram-v2`
  //                           to `<path>`, and print `MMD<TAB><path>` on the
  //                           last line. Opt-in on purpose: stdout stays the
  //                           authoritative text report, and a diagram may be a
  //                           deliberate subset (see `mermaid_states`' file cap),
  //                           so it is never the only output.
  //   --out <path>            ALSO write the text report to `<path>`, and
  //                           print `OUT<TAB><path>` on STDERR. The report
  //                           already goes to stdout, and stdout stays the
  //                           authoritative copy: the path is a note about the
  //                           report, so it goes to the channel for notes, and
  //                           stdout is left byte-for-byte what it was.
  //                           The DEFAULT -- with no flag at all -- is
  //                           `_build/qa/<name>.md`, where `<name>` is the
  //                           same stem the mermaid artifact gets (package,
  //                           version, analyzer, toolchain, stamp) with `.md`
  //                           for the
  //                           text report. A path ending in a separator names
  //                           a DIRECTORY and keeps the auto name.
  //   --mmd-auto              Same, but pick the name and write it to the
  //                           working directory -- and the name is the SAME
  //                           one `scan_artifact_name` builds:
  //                           `<package>_<version>_<analyzer>-<ver>_<moonbit>_<stamp>.mmd`,
  //                           with `unknown` for anything it could not determine.
  //                           Never inside the analysed tree: this
  //                           module only ever READS the target's files.
  //   --per-function          Enter the BEHAVIORAL lens at each FUNCTION rather
  //                           than at the module. By default a function body is
  //                           executed only if something calls it from a
  //                           top-level statement, so on a library module the
  //                           behavioral lens never executes a body at all. This
  //                           flag analyzes every function as if it were the
  //                           program's entry point, with its parameters bound
  //                           to fresh abstract values of their declared types.
  //   --show-notices          Print EVERY notice per line, not only the ones
  //                           that can hide a finding. By default a notice is
  //                           printed only when it sits inside a function's
  //                           extent -- that is, when a conclusion may have
  //                           been withheld because of it -- and the rest are
  //                           counted by shape in the `NOTICES` table. This flag
  //                           restores the whole per-line list, which is what
  //                           the tool printed before 0506 and what a reader
  //                           wants when they are looking for a specific
  //                           construct. It changes no count: the SUMMARY's
  //                           numbers are the same either way.
  //   --show-unreliable       List the findings AFTER a file's first parse
  //                           failure, which the SUMMARY counts in `unreliable`
  //                           and the default output does not print. A file that
  //                           stopped at `region_line` produces those findings
  //                           from an already-wrong tree, so each one is listed
  //                           under an `UNRELIABLE` header that says exactly
  //                           that: evidence about the reader, not about the code.
  //                           Before this flag the count was reachable and the
  //                           findings were not -- causalnex's QA had to patch
  //                           `..=` in a copy of the source to read past the
  //                           boundary. It changes no count and is capped by
  //                           `--findings-shown-per-file` like every other line.
  //   --findings-shown-per-file N
  //                           How many findings are PRINTED per file (default 40).
  //                           This is a PRINTING limit: the SUMMARY counts come
  //                           from every finding, so raising it reveals findings
  //                           that were already counted and changes no summary
  //                           number. It exists because the default cap hid the
  //                           defects on one file -- the first forty findings were
  //                           all notices and the thirty-eight defects behind them
  //                           were never printed.
  //   --families MSA-007,MSA-002
  //                           Report ONLY these families, by their STABLE id.
  //                           The ids are listed in the README and are the
  //                           `MSA-NNN` codes that appear in every rendered
  //                           finding and in the JSON record. An id this version
  //                           does not know is a WARNING and the scan still
  //                           runs -- a family added in a later release must not
  //                           make a profile unusable. An id that is BOTH
  //                           included and excluded is an ERROR and the scan
  //                           does not run at all: the two rules contradict each
  //                           other, and which one won would be an accident of
  //                           the order of two `if`s.
  //   --exclude-families MSA-007
  //                           Report everything EXCEPT these families. The
  //                           same id vocabulary, the same rules.
  //   --honor-nosec
  //                           Honour `// nosec` comments in the analysed
  //                           source: `// nosec` silences every finding on that
  //                           line, and `// nosec MSA-007` silences that one
  //                           family on that line. OFF by default, and the
  //                           default is a decision rather than an omission: a
  //                           tool that stops reporting a finding because of a
  //                           comment in the analysed source has an output the
  //                           reader cannot trust without reading that source
  //                           first. A `nosec` that suppresses NOTHING is
  //                           reported as a finding of its own -- a stale
  //                           suppression is a fact about the source, and the
  //                           source is what this tool analyses.
  //   --taint-source <fn>       A SOURCE: a function whose RESULT is tainted
  //                           data. Repeatable. The security analysis has to
  //                           know which functions produce untrusted data, and
  //                           that is a fact about the analysed project, not
  //                           something a toolchain can know.
  //   --taint-sink <fn>:<idx>  A SINK: a function and the index of its
  //                           SENSITIVE argument, counted from zero. Repeatable.
  //                           "log:0" is the deck's own <log(String), 0>.
  //   --ssa-cost
  //                           Measure what STATIC SINGLE ASSIGNMENT would cost
  //                           on the target tree and print one `SSA-COST` line:
  //                           how many variables the programs define, how many
  //                           versions SSA would give them, how many
  //                           phi-functions and how many copies their removal
  //                           would need. It is a QUERY and not a scan: it
  //                           prints the line and stops, and no finding is
  //                           reported. The claim it measures is the one the
  //                           lecture makes without a number (p.37): "SSA may
  //                           introduce too many variables and phi-functions".
  //                           The line also carries the COVERAGE -- the files
  //                           read, the functions measured, and the functions
  //                           whose lowering declined a statement -- because a
  //                           number without its coverage is half a number.
  let mut target = ""
  let excludes : Array[String] = []
  let extern_iface_dirs : Array[String] = []
  let mut auto_fetch_deps = true
  // "" = off; "@" = on with an auto-named file in the working directory;
  // anything else = on, writing exactly here.
  let mut mmd_out = ""
  // 0655. THE REPORT FILE. "@" is the DEFAULT and it means `_build/qa/<name>.md`
  // -- a QA run leaves its report in the project's build directory, not among
  // the project's sources. `--out <path>` sends it somewhere else, and a path
  // ending in a separator names a DIRECTORY and keeps the auto name.
  let mut out_path = "@"
  let mut per_function = false
  let mut show_notices = false
  // 0677. `--show-unreliable` lists the post-boundary findings of a partly-read
  // file -- the ones counted in `unreliable` and left out of `findings`.
  let mut show_unreliable = false
  let mut findings_shown_per_file = @sa.default_findings_shown_per_file
  // 0507. The family PROFILE: which families to report, and whether the
  // `nosec` comments in the analysed source are honoured. Both are off by
  // default, and the profile is validated BEFORE the scan runs.
  let family_include : Array[String] = []
  let family_exclude : Array[String] = []
  // 0587. THE TAINT SPECIFICATION: the sources and the sinks, as TEXT. The
  // text is parsed by the scanner, so the CLI and the JSON bridge spell ONE
  // format and not two.
  let taint_sources : Array[String] = []
  let taint_sinks : Array[String] = []
  let mut honor_nosec = false
  // 0520. `--explain` and `--explain-all` print a family's CONTRACT and then
  // STOP: no scan runs. The value is mandatory for `--explain` for the same
  // reason `--mmd`'s is -- a bare word after it could equally be the value or
  // the target, and there is no way to tell them apart -- so the roster gets
  // its own spelling instead of an optional argument.
  let mut explain_id = ""
  let mut explain_all = false
  // 0521. `--metrics` asks for the ADEQUACY block: how many files were
  // understood, how many call sites were visited and checked, and how many
  // statements the analyzer made split by confidence. It is a MODIFIER on the
  // scan, not a query that replaces one -- the numbers are a function of the
  // scan that was run, so there is nothing to print without one.
  let mut metrics = false
  // 0541. `--contexts` asks the BEHAVIORAL lens to keep a ledger of the abstract
  // execution it performs (§8.3 call strings vs §8.4's functional approach) and
  // prints it as one `CONTEXTS` line after the SUMMARY. Opt-in for the same
  // measured reason `--metrics` is: it builds a string per body execution, and
  // every SUMMARY-pinning stage of the release gate parses the lines above it.
  let mut contexts = false
  // 0553. `--ssa-cost` asks what SSA would COST on the target tree, and it is
  // a QUERY and not a scan: it prints one line and stops, like `--explain`.
  // The claim it measures is the lecture's own (p.37): "SSA may introduce too
  // many variables and phi-functions" -- a claim with no number in it.
  let mut ssa_cost = false
  let mut i = 1
  while i < args.length() {
    let a = args[i]
    if a == "--exclude" {
      if i + 1 >= args.length() {
        println("ERROR\t--exclude needs a directory name")
        return
      }
      i += 1
      excludes.push(args[i])
    } else if a == "--extern-iface-dir" {
      if i + 1 >= args.length() {
        println("ERROR\t--extern-iface-dir needs a directory name")
        return
      }
      i += 1
      extern_iface_dirs.push(args[i])
    } else if a == "--findings-shown-per-file" {
      if i + 1 >= args.length() {
        println("ERROR\t--findings-shown-per-file needs a count")
        return
      }
      i += 1
      // A count that is not a number is refused rather than silently taken as
      // zero: a scan that printed nothing because the flag was mistyped would
      // look exactly like a clean file.
      match parse_count(args[i]) {
        Some(v) => findings_shown_per_file = v
        None => {
          println(
            "ERROR\t--findings-shown-per-file needs a count, got '\{args[i]}'",
          )
          return
        }
      }
    } else if a == "--families" {
      if i + 1 >= args.length() {
        println("ERROR\t--families needs a list of family ids")
        return
      }
      i += 1
      for id in split_ids(args[i]) {
        family_include.push(id)
      }
    } else if a == "--exclude-families" {
      if i + 1 >= args.length() {
        println("ERROR\t--exclude-families needs a list of family ids")
        return
      }
      i += 1
      for id in split_ids(args[i]) {
        family_exclude.push(id)
      }
    } else if a == "--taint-source" {
      if i + 1 >= args.length() {
        println("ERROR\t--taint-source needs a function name")
        return
      }
      i += 1
      taint_sources.push(args[i])
    } else if a == "--taint-sink" {
      if i + 1 >= args.length() {
        println("ERROR\t--taint-sink needs <function>:<argument index>")
        return
      }
      i += 1
      taint_sinks.push(args[i])
    } else if a == "--honor-nosec" {
      honor_nosec = true
    } else if a == "--mmd" {
      // The path is REQUIRED here, and that is a decision rather than an
      // omission. An optional value would be ambiguous: in
      // `<target> --mmd <path>` the bare word after `--mmd` could equally be
      // the path (this reading) or a second, unexpected target (the other).
      // There is no way to tell them apart, and guessing wrong fails with
      // "unexpected extra argument" — so the value is mandatory and
      // `--mmd-auto` is the separate spelling for "pick the name for me".
      if i + 1 >= args.length() {
        println(
          "ERROR\t--mmd needs a path, or use --mmd-auto for the default name",
        )
        return
      }
      i += 1
      mmd_out = args[i]
    } else if a == "--mmd-auto" {
      mmd_out = "@"
    } else if a == "--out" {
      // The path is REQUIRED here, for the same reason `--mmd`'s is: in
      // `<target> --out <path>` the bare word after the flag could equally be
      // the path or a second, unexpected target, and there is no way to tell
      // the two apart. The DEFAULT needs no flag at all -- it is what the
      // scanner already does.
      if i + 1 >= args.length() {
        println("ERROR\t--out needs a path")
        return
      }
      i += 1
      out_path = args[i]
    } else if a == "--per-function" {
      per_function = true
    } else if a == "--show-notices" {
      show_notices = true
    } else if a == "--show-unreliable" {
      show_unreliable = true
    } else if a == "--no-auto-fetch-deps" {
      auto_fetch_deps = false
    } else if a == "--explain" {
      if i + 1 >= args.length() {
        println(
          "ERROR\t--explain needs a family id, e.g. --explain MSA-007; --explain-all lists them",
        )
        return
      }
      i += 1
      explain_id = args[i]
    } else if a == "--explain-all" {
      explain_all = true
    } else if a == "--metrics" {
      metrics = true
    } else if a == "--contexts" {
      contexts = true
    } else if a == "--ssa-cost" {
      ssa_cost = true
    } else if target == "" {
      target = a
    } else {
      println("ERROR\tunexpected extra argument: \{a}")
      return
    }
    i += 1
  }
  // 0520. A CONTRACT REQUEST IS NOT A SCAN. Both spellings answer and return
  // before the profile is validated and before any file is read, so `--explain`
  // needs no target and cannot be broken by the tree it is run in.
  if explain_all {
    println(@sa.explain_roster())
    return
  }
  if explain_id != "" {
    println(@sa.explain_id_value(explain_id))
    return
  }
  if target == "" {
    target = "."
  }
  // 0553. A COST REQUEST IS NOT A SCAN, for the same reason `--explain` is
  // not one: the answer is a property of the target tree, so it needs the
  // tree and nothing else -- no profile, no findings, no report.
  if ssa_cost {
    @sa.print_ssa_cost(target, excludes)
    return
  }
  // 0507. THE PROFILE IS VALIDATED BEFORE THE SCAN RUNS, and the two rules
  // are different on purpose:
  //
  //   * an id this version does not know is a WARNING, and the scan still
  //     runs. A family added in a later release must not make an older
  //     analyzer's profile unusable, and a typo must be loud rather than
  //     fatal.
  //   * an id that is BOTH included and excluded is an ERROR, and the scan
  //     does not run at all. The two rules contradict each other, so there is
  //     no reading of the profile that satisfies both, and which one won
  //     would be decided by the order of two `if`s inside the scanner.
  let (profile_warnings, profile_error) = @sa.validate_profile(
    family_include, family_exclude,
  )
  for w in profile_warnings {
    println("WARNING\t\{w}")
  }
  if profile_error != "" {
    println("ERROR\t\{profile_error}")
    return
  }
  @sa.scan_to(
    target,
    excludes,
    extern_iface_dirs,
    auto_fetch_deps,
    mmd_out,
    per_function,
    findings_shown_per_file,
    show_notices,
    show_unreliable,
    @sa.Profile::{
      include_ids: family_include,
      exclude_ids: family_exclude,
      honor_nosec,
    },
    metrics,
    contexts,
    taint_sources,
    taint_sinks,
    out_path,
  )
}
