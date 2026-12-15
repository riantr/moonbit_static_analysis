// test: the findings behind the `unreliable` count are reachable -- 0677.
//
// 0677. causalnex's QA could see `unreliable=9` on one file and could not read
// the nine findings: the post-boundary reports were counted and left out of
// `findings`, and no output mode listed them, so the QA patched the source to
// read past the boundary. `unreliable_lines` is the rendering that makes the
// count checkable, and `--show-unreliable` is the switch that calls it.
//
// What is pinned HERE is the pure shape: no line for an empty list, a header
// whose count is the list's own length and whose warning cannot be dropped,
// every finding rendered below it, and the per-file cap with the overflow
// sentence. The CLI plumbing is pinned by the release-gate settle script
// (`_verify/settle_0677_*`), the way 0506's is.

///|
/// A post-boundary finding: the family the parser reports its own failure in.
fn mk0677_parse_error(line : Int32) -> @report.Report {
  @report.Report::{
    family: @core.FParse,
    lenses: [@core.LStructural],
    message: "expected ')'",
    span: { start: @core.pos(line, 3), end: @core.pos(line, 4), },
    vst: [],
  }
}

///|
/// A post-boundary finding that is not the parse error itself -- the ones the
/// QA wanted to read: what the walker said about the code after the boundary.
fn mk0677_defect(line : Int32) -> @report.Report {
  @report.Report::{
    family: @core.FArgType,
    lenses: [@core.LStructural],
    message: "argument 1 to 'f' has incompatible type 'Int'",
    span: { start: @core.pos(line, 1), end: @core.pos(line, 2), },
    vst: [],
  }
}

///|
test "0677: an empty post-boundary list prints no UNRELIABLE line" {
  let lines = @sa.unreliable_lines(".mbt", 76, "./a.mbt", [], 40)
  assert_eq(lines.length(), 0)
}

///|
test "0677: the header carries the list's own count and the warning" {
  let rs : Array[@report.Report] = [
    mk0677_parse_error(76),
    mk0677_defect(80),
    mk0677_defect(91),
  ]
  let lines = @sa.unreliable_lines(".mbt", 76, "./src/a.mbt", rs, 40)
  assert_eq(lines.length(), 4)
  assert_true(lines[0].has_prefix("UNRELIABLE\t.mbt\tcount=3\tafter line 76:"))
  assert_true(
    lines[0].contains(
      "from a tree that had already failed to parse -- evidence about the reader, not about the code",
    ),
  )
  assert_true(lines[0].has_suffix("./src/a.mbt"))
  // The findings below the header are the reports' OWN renderings, in order.
  assert_true(lines[1].has_prefix("76:3 - error: expected ')'"))
  assert_true(lines[2].has_prefix("80:1 - error: argument 1 to 'f'"))
  assert_true(lines[3].has_prefix("91:1 - error: argument 1 to 'f'"))
}

///|
test "0677: the cap is the same one every other finding line uses" {
  let rs : Array[@report.Report] = [
    mk0677_parse_error(76),
    mk0677_defect(80),
    mk0677_defect(91),
  ]
  let lines = @sa.unreliable_lines(".mbt", 76, "./src/a.mbt", rs, 1)
  assert_eq(lines.length(), 3)
  assert_true(lines[0].has_prefix("UNRELIABLE\t.mbt\tcount=3\tafter line 76:"))
  assert_true(lines[1].has_prefix("76:3 - error: expected ')'"))
  assert_eq(lines[2], "...  2 more unreliable after the boundary in this file")
}

///|
test "0677: a cap of zero still names what it hid" {
  let rs : Array[@report.Report] = [mk0677_defect(80), mk0677_defect(91)]
  let lines = @sa.unreliable_lines(".mbt", 76, "./a.mbt", rs, 0)
  assert_eq(lines.length(), 2)
  assert_eq(lines[1], "...  2 more unreliable after the boundary in this file")
}
