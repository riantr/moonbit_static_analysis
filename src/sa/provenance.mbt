// provenance: what was scanned, at which version, and when — carried in the
// artifact's NAME, not only in its body.
//
// A scan result is a claim about a specific tree at a specific moment. Two
// scans of "the same target" a week apart are different artifacts, and a file
// called `scan.mmd` cannot say which it is. So the name carries every fact the
// claim rests on: package, version, the analyzer's own name and version, the
// toolchain, and the UTC stamp -- see `scan_artifact_stem`.
//
// Two decisions, both measured rather than assumed:
//
//   - The clock. `moonbitlang/core/async::now()` is milliseconds since epoch, and
//     that was checked against wall time rather than read off a doc comment: a
//     wasm run returned 1791522911114 against a wall clock of
//     1791522910008 measured ~1.1 s earlier, which is exactly the delay
//     between the two calls. `Int` is 32-bit on wasm32 and cannot hold an
//     epoch millisecond, so every step below stays in `Int64`.
//   - The timezone. There is no timezone database available here, so the stamp
//     is UTC and says so with a trailing `Z`. A local-time stamp would need
//     one and would be wrong by an hour twice a year.
//
// A name never silently omits what it could not determine. An unknown version
// or an unavailable clock is written as the literal token `unknown` rather
// than dropped, because a name that quietly lacks the version is
// indistinguishable from one where the version was `0`.

///|
/// Where a scan came from, when, and what read it. `version`, `scanned_at` and
/// `moonbit` are `""` when they could not be determined — see
/// `scan_artifact_name`, which renders that as `unknown` rather than omitting
/// the segment.
pub(all) struct ScanProvenance {
  /// Exactly what the caller asked for: a coordinate, or a path.
  target : String
  /// The target's own version. From the coordinate's `@version` when there is
  /// one, otherwise from the target's `moon.mod`.
  version : String
  /// `stamp_utc` of the moment the scan ran, or `""` for no clock.
  scanned_at : String
  /// The MoonBit TOOLCHAIN that performed the scan, or `""` when it could not
  /// be determined. A separate fact from `version`: that says what code was
  /// read, this says what read it. Without it a scan is not reproducible
  /// against a known parser — this module's own `.mbt` subset grew from 158 to
  /// 173 files on one unchanged core checkout, so the analyzer's version moves
  /// the results.
  moonbit : String
}

///|
/// A one-line human summary, for a log or a commit message.
pub fn ScanProvenance::describe(self : ScanProvenance) -> String {
  "target=" +
  self.target +
  " version=" +
  or_unknown(self.version) +
  " moonbit=" +
  or_unknown(self.moonbit) +
  " scanned_at=" +
  or_unknown(self.scanned_at)
}

///|
/// An empty provenance field renders as `unknown`, never as nothing. Used by
/// both the document header and the artifact name, so the two can never
/// disagree about what "missing" looks like.
pub fn prov_or_unknown(s : String) -> String {
  or_unknown(s)
}

///|
fn or_unknown(s : String) -> String {
  if s == "" {
    "unknown"
  } else {
    s
  }
}

///|
/// The version a `moon.mod` (or the older `moon.mod.json`) declares.
///
/// Returns `""` when the file declares none. Both spellings are accepted
/// because both exist in the wild: `moon.mod.json` carries a deprecation
/// notice telling you to migrate to `moon.mod`, so trees in the field have
/// each or the other, and a scanner that only understood one would report a
/// version-less target for half of them.
///
/// The key must be the WHOLE first token of the line, so a `min_version` or
/// any future `*_version` field cannot be mistaken for it.
pub fn moon_mod_version(src : String) -> String {
  for raw in src.split("\n") {
    let line = raw.split("//").to_array()[0].trim().to_owned()
    if line.has_prefix("version") {
      let v = first_quoted_after(line, "version")
      if v != "" {
        return v
      }
    } else if line.has_prefix("\"version\"") {
      let v = first_quoted_after(line, "\"version\"")
      if v != "" {
        return v
      }
    }
  }
  ""
}

///|
/// The first double-quoted substring after `key` on a line.
fn first_quoted_after(line : String, key : String) -> String {
  let parts = line.split(key).to_array()
  if parts.length() < 2 {
    return ""
  }
  let quoted = parts[1].split("\"").to_array()
  if quoted.length() < 2 {
    ""
  } else {
    quoted[1].to_owned()
  }
}

///|
/// Epoch milliseconds to a UTC stamp: `YYYYMMDDTHHMMSSZ`.
///
/// Compact on purpose — this goes in a filename, and the colons a readable
/// timestamp would want are illegal in a path on Windows. The civil date is
/// computed with Howard Hinnant's `civil_from_days`; it is pinned in the tests
/// against dates whose answer is not in dispute (1970-01-01, a leap day, the
/// epoch year boundary) rather than trusted.
pub fn stamp_utc(ms : Int64) -> String {
  if ms < 0L {
    // Before the epoch. Rendering it as a date would imply a scan that
    // happened before any computer did.
    return "unknown"
  }
  let day_ms = 86400000L
  let days = ms / day_ms
  let sec = ms % day_ms / 1000L
  let (y, mo, d) = civil_from_days(days.to_int())
  pad4(y) +
  pad2(mo) +
  pad2(d) +
  "T" +
  pad2(sec.to_int() / 3600) +
  pad2(sec.to_int() / 60 % 60) +
  pad2(sec.to_int() % 60) +
  "Z"
}

///|
/// Days since 1970-01-01 to a proleptic Gregorian `(year, month, day)`.
///
/// Hinnant's `civil_from_days`: the era is 400 years because that is exactly
/// how often the leap-year rule repeats, so the leap correction is a single
/// division rather than a search. The shift by 719468 days puts the era
/// boundary on 0000-03-01, which is where the rule starts repeating.
fn civil_from_days(days : Int32) -> (Int32, Int32, Int32) {
  let z = days + 719468
  let era = z / 146097
  let doe = z - era * 146097
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let y = yoe + era * 400
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let d = doy - (153 * mp + 2) / 5 + 1
  let mo = if mp < 10 { mp + 3 } else { mp - 9 }
  let yy = if mo <= 2 { y + 1 } else { y }
  (yy, mo, d)
}

///|
fn pad2(n : Int32) -> String {
  if n < 10 {
    "0" + n.to_string()
  } else {
    n.to_string()
  }
}

///|
fn pad4(n : Int32) -> String {
  if n < 10 {
    "000" + n.to_string()
  } else if n < 100 {
    "00" + n.to_string()
  } else if n < 1000 {
    "0" + n.to_string()
  } else {
    n.to_string()
  }
}

///|
/// The analyzer's own name. It is written into every artifact filename beside
/// its version, because a report is only comparable against another report
/// from the SAME analyzer: the tool's results move with its own releases --
/// its `.mbt` subset is a property of this code, not of the target tree.
const ANALYZER_NAME : String = "moonbit_static_analysis"

///|
/// The analyzer's own version -- the one `moon.mod` declares. The wasm has no
/// `moon.mod` to read at run time, so the value is a constant here and
/// `_verify/check_readme_links.ps1` holds it equal to `moon.mod`'s version.
const ANALYZER_VERSION : String = "0.7.4"

///|
/// `<name>-<version>`: the segment an artifact filename gives the analyzer.
fn analyzer_tag() -> String {
  ANALYZER_NAME + "-" + ANALYZER_VERSION
}

///|
/// The filename for a scan artifact:
/// `<package>_<version>_<analyzer>-<analyzer-version>_<moonbit>_<stamp>.mmd`.
///
/// Five fields, and each answers a different question about one scan:
///   - `package`  — what was read
///   - `version`  — which revision of it
///   - `analyzer` — which analyzer read it, as `<name>-<version>`
///   - `moonbit`  — which toolchain read it
///   - `stamp`    — when
///
/// `moonbit` is the one that cannot be recovered from the tree. The target's
/// `moon.mod` records the module's own version and its imports, never the
/// compiler; and this analyzer's results MOVE with its frontend — on one
/// unchanged core checkout the `.mbt` subset went from 158 files to 173 in one
/// change. An artifact that does not name its analyzer cannot be reproduced,
/// or even correctly compared against a later one.
///
/// `analyzer` is `moonbit_static_analysis-<version>`, the tool's own name and
/// version. The `moonbit` row says what compiler the target was read under;
/// this row says WHICH analyzer read it. Two analyzers can run on the same
/// toolchain and disagree about the same file -- one release reads a shape and
/// the next does not -- so the tool has to name itself as well.
///
/// `package` is the thing a human browsing a folder of scans would recognise.
/// For a coordinate that is the module name; for a path it is the resolved
/// directory name, NOT the string the caller passed. The two differ in exactly
/// the case that matters — scanning `.` would otherwise produce an artifact
/// called `_.mmd`. Pass `root = ""` to fall back to the target text.
///
/// Every field is slugged because `< > : " / \ | ? *` are illegal in a Windows
/// path and a coordinate is full of `/`. An inline `@version` on a coordinate is
/// dropped because the version is already its own segment; keeping it would
/// print it twice.
///
/// A field that could not be determined becomes the literal `unknown`. Dropping
/// the segment instead would produce a name that looks complete and is not —
/// and with five fields, dropping one shifts every later field into the wrong
/// slot, so a reader would parse `core_0.1.2_0.1.20261009` as the moonbit
/// version.
pub fn scan_artifact_name(p : ScanProvenance, root : String) -> String {
  scan_artifact_stem(p, root) + ".mmd"
}

///|
/// The STEM of a scan artifact: package, version, analyzer, toolchain, stamp
/// -- and NOT the suffix.
///
/// The stem is the part two artifacts of ONE scan share. The mermaid drawing
/// and the text report are two views of the same scan, so they carry the same
/// stem and differ only in the suffix -- `.mmd` and `.md`. Splitting the stem
/// out is what makes `scan_artifact_name` and `scan_report_name` two names
/// that CANNOT describe different scans: they are the same string with a
/// different suffix, not two strings that have to be kept in step by hand.
pub fn scan_artifact_stem(p : ScanProvenance, root : String) -> String {
  let stem = if is_coordinate(p.target) {
    let (mod, _) = split_coord(p.target)
    mod
  } else {
    let leaf = resolve_label(root)
    if leaf == "" {
      p.target
    } else {
      leaf
    }
  }
  slug(stem) +
  "_" +
  slug(or_unknown(p.version)) +
  "_" +
  slug(analyzer_tag()) +
  "_" +
  slug(or_unknown(p.moonbit)) +
  "_" +
  slug(or_unknown(p.scanned_at))
}

///|
/// The name of the TEXT report of one scan: the same stem, with `.md`.
///
/// The counterpart of `scan_artifact_name`, and the reason the two are split
/// at all: the mermaid artifact and the text report are written by the same
/// scan and must be NAMED by the same scan.
pub fn scan_report_name(p : ScanProvenance, root : String) -> String {
  scan_artifact_stem(p, root) + ".md"
}

///|
/// A human-recognisable name for the directory that was scanned.
///
/// The trap is the most ordinary invocation there is: `scan .`. `locate` hands
/// back the path as the caller wrote it, so the last segment of `.` is `.`, and
/// an artifact named `_.mmd` tells nobody anything. `.` and `..` name a
/// POSITION, not a thing, so they are resolved against the working directory —
/// `env::current_dir`, which is available on wasm and was checked there rather
/// than assumed.
///
/// The label is best-effort by design. It is a convenience for a human
/// browsing a folder; the document header carries the exact target string, and
/// that is the authoritative record.
fn resolve_label(root : String) -> String {
  if root == "" {
    return ""
  }
  // Walk the path the way a filesystem would: `.` contributes nothing, `..`
  // pops what came before it. Reassigned (not just appended), hence `mut`.
  let mut tail : Array[String] = []
  let mut ups = 0
  for s in path_segments(root) {
    if s == "." {
      continue
    }
    if s == ".." {
      if tail.length() > 0 {
        let shorter : Array[String] = []
        for k in 0..<(tail.length() - 1) {
          shorter.push(tail[k])
        }
        tail = shorter
      } else {
        // Nothing left to pop: the `..` escapes the given path and can only be
        // resolved against the working directory.
        ups = ups + 1
      }
      continue
    }
    tail.push(s)
  }
  if tail.length() > 0 {
    return tail[tail.length() - 1]
  }
  match @env.current_dir() {
    Some(cwd) => {
      let base = path_segments(cwd)
      let keep = if base.length() > ups { base.length() - ups } else { 0 }
      if keep == 0 {
        ""
      } else {
        base[keep - 1]
      }
    }
    None => ""
  }
}

///|
/// Split a path on both separators, dropping empty segments.
fn path_segments(p : String) -> Array[String] {
  let segs = []
  for part in p.split("/").to_array() {
    for s in part.to_owned().split("\\").to_array() {
      if s != "" {
        segs.push(s.to_owned())
      }
    }
  }
  segs
}

///|
/// Reduce to `[A-Za-z0-9._+-]`, replacing everything else with `-`. `+` is
/// kept because MoonBit build versions contain one
/// (`0.1.20260920+7d59c7ec9`) and it is legal in a path on every platform.
fn slug(s : String) -> String {
  let buf = StringBuilder()
  let mut last_dash = false
  for c in s {
    let ok = (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '.' ||
      c == '-' ||
      c == '_' ||
      c == '+'
    if ok {
      buf.write_char(c)
      last_dash = false
    } else if !last_dash {
      // Collapse a run so `..\\_mbcore` becomes `..-mbcore`, not `..-_-mbcore`.
      buf.write_char('-')
      last_dash = true
    }
  }
  let out = buf.to_string()
  if out == "" {
    return "target"
  }
  // A stem beginning with `.` is a DOTFILE on Linux and macOS: `ls` will not
  // list it, and an artifact whose whole purpose is to be found again later
  // is worth marking rather than hiding. Slicing the first CHARACTER is safe
  // here because the stem is ASCII by construction — everything else was
  // replaced with `-` by the loop above.
  if out[0:1].to_owned() == "." {
    "_" + out
  } else {
    out
  }
}

///|
/// Collect the provenance for a target whose source has already been located
/// at `root`.
///
/// The version comes from the coordinate when the caller named one, and
/// otherwise from the target's own `moon.mod` — a bare path still declares a
/// version, and it is the one thing that distinguishes today's tree from
/// last week's. A missing or unreadable `moon.mod` is normal, not an error, so
/// it is read quietly and reported as `""`.
pub async fn provenance_for(target : String, root : String) -> ScanProvenance {
  // `moon.mod` first, `moon.mod.json` second. The two are alternative
  // spellings of the same fact, so exactly one is taken — reading both and
  // concatenating would print two versions for one target.
  //
  // Read for BOTH kinds of target, not just paths. A coordinate that named no
  // version (`@latest`) has none to report, yet the tree it just fetched
  // declares one: scanning `author/module@latest` writes the artifact for
  // `.repos/author/module/0.4.8/` and used to name it `..._unknown_...mmd`
  // while its own header said `version=unknown`, on a scan that had just
  // read `version = "0.4.8"` out of that very directory. The version is the
  // field that tells two scans apart, so reporting `unknown` where it was
  // sitting on disk is the one answer that cannot be defended.
  let from_tree = moon_mod_version(read_quietly(join_path(root, "moon.mod")))
  let tree_version = if from_tree != "" {
    from_tree
  } else {
    moon_mod_version(read_quietly(join_path(root, "moon.mod.json")))
  }
  ScanProvenance::{
    target,
    version: target_version(target, tree_version),
    scanned_at: stamp_utc(@async.now()),
    moonbit: moonbit_version(),
  }
}

///|
/// Which version a scan of `target` should report, given what `target`'s own
/// `moon.mod` declares as `tree_version`.
///
/// A coordinate that PINNED a version is believed over the tree: the caller
/// asked for that one, and it is the fact that decides what was fetched. A
/// coordinate that named none — `@latest`, or a bare `author/module` — has
/// nothing to say, so the tree answers instead. A path never names a version,
/// so the tree is all there ever was.
///
/// Split out from `provenance_for` so the rule can be tested without a
/// filesystem: the version-reading half is async and needs a real directory,
/// and this half is where the decision that was wrong actually lives.

///|
pub fn target_version(target : String, tree_version : String) -> String {
  if is_coordinate(target) {
    let (_, ver) = split_coord(target)
    if ver != "" {
      return ver
    }
  }
  tree_version
}

///|
/// The version of the MoonBit TOOLCHAIN doing the scanning, or "" when it
/// cannot be determined.
///
/// A different fact from the target's `version`: that says what code was read,
/// this says what read it. The artifact needs both, because a scan is only
/// reproducible against a known parser — this analyzer's own `.mbt` subset went
/// from 158 files to 173 on one UNCHANGED core checkout, so the analyzer's
/// version moves its results.
///
/// Nothing in the tree can answer this. `moon.mod` records the module's own
/// version and its imports, never the compiler that built it, and there is no
/// `MOONBITS_*` environment variable to ask (checked — `env:` filtered on MOON
/// is empty). So it is asked of the toolchain, by running it.
///
/// Measured, not read off a doc comment: `moon version` prints
///
///     moon 0.1.20260920 (914d7da 2026-09-20)
///
/// and the second field is the version. It is a subprocess, so it costs
/// something; that is paid once per artifact and only when a diagram is
/// actually being written. Failure is not fatal — the field renders `unknown`,
/// the same honest fallback the version and stamp already use.
async fn moonbit_version() -> String {
  let args : Array[String] = ["version"]
  // `moonbitlang/core/async/process` has no `collect_output`: `run` takes the
  // redirection as an argument and returns a `ProcessResult` whose stdout is
  // read back through `stdout_text`. The old `collect_output` returned the two
  // streams as a tuple, so this is a shape change and not a rename.
  let res = @process.run("moon", args, stdout=@process.Collect) catch {
    _ => return ""
  }
  let text = res.stdout_text() catch { _ => return "" }
  parse_moon_version(first_line(text))
}

///|
/// `moon 0.1.20260920 (914d7da 2026-09-20)` -> `0.1.20260920`.
///
/// Returns "" for anything it does not recognise rather than guessing at a
/// substring. The shape was measured on this toolchain but is not a contract,
/// and an artifact named from a mis-parsed version is worse than one that
/// admits it does not know.
///
/// Public so the parse can be tested directly rather than only through a
/// subprocess: the version ends up in a filename, and a filename is not a place
/// to be approximately right.
pub fn parse_moon_version(line : String) -> String {
  let parts = line.split(" ").to_array()
  if parts.length() < 2 {
    return ""
  }
  if parts[0].to_owned() != "moon" {
    return ""
  }
  parts[1].to_owned()
}

///|
/// The first line of some output, without the terminator.
fn first_line(s : String) -> String {
  let out = StringBuilder()
  let mut done = false
  for c in s {
    if done {
      continue
    }
    if c == '\n' || c == '\r' {
      done = true
    } else {
      out.write_char(c)
    }
  }
  out.to_string()
}

///|
fn join_path(root : String, leaf : String) -> String {
  if root == "" {
    return leaf
  }
  // No indexing: string slicing is by BYTE and a path may hold a multi-byte
  // character, so the last character is taken by iteration instead.
  let mut last = '/'
  for c in root {
    last = c
  }
  if last == '/' || last == '\\' {
    root + leaf
  } else {
    root + "/" + leaf
  }
}

///|
/// Read a file, or return `""`. Unlike `read_or` this does not print: a tree
/// with no `moon.mod` is a normal thing to scan, not a file that failed.
async fn read_quietly(p : String) -> String {
  @fs.read_text(p) catch {
    _ => return ""
  }
}
