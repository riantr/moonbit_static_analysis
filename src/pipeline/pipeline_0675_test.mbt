// 0675 -- `FUnusedLocal` now says WHICH SHAPE it is talking about.
//
// The three shapes below are all LITERALLY true (a name is assigned and never
// read), so this increment suppresses nothing: what it fixes is that one
// sentence used to name a defect the reader does not have. Measured on the
// WorkBuddy corpus, 5 of 12 actionable findings were the loop-counter and
// destructured-element shapes, and on both of them "assigned but may not be
// used" points the reader at a value to use when the language offers `_`.
//
// See `BindOrigin` / `unused_local_message` in `src/walk/walk.mbt` for the
// private channel that carries the origin, and for why the public surface did
// not move (the `.mbti` files are byte-identical across this increment).

///|
/// Every `FUnusedLocal` message in the result, in report order.
fn unused_local_messages(r : @pipeline.PipelineResult) -> Array[String] {
  let out : Array[String] = []
  for rep in r.reports {
    if rep.family.name() == "UnusedLocal" {
      out.push(rep.message)
    }
  }
  out
}

///|
/// 0675, SHAPE 1: the loop counter. `i` is bound by the `for` head and never
/// read, and MoonBit accepts `for _ in 0..<n` -- this repository's own
/// `src/flow/avail_test.mbt:24` is `for _ in kinds {` -- so the fix the reader
/// should be handed is the discard name, not "use the value".
test "0675: a for-head binder is reported as a loop counter" {
  let src = "fn f() -> Int {\n  let mut acc = 0\n  for i in 0..<3 {\n    acc = acc + 1\n  }\n  acc\n}\n"
  let r = @pipeline.run(src, "x.mbt", @core.IfaceSymTab::empty())
  let msgs = unused_local_messages(r)
  assert_eq(msgs.length(), 1)
  assert_true(msgs[0].contains("loop counter 'i'"))
  // The old sentence named a defect the reader does not have; it must be GONE
  // for this shape, not merely accompanied.
  assert_false(msgs[0].contains("assigned but may not be used"))
}

///|
/// 0675, SHAPE 2: one element of a destructuring pattern.
///
/// `b` is bound by `let (a, b) = ...` and never read. Note the name does NOT
/// start with `_`, so the discard-name exemption does not apply and the
/// finding is real -- the fix is to spell it `_b`, which is what the sentence
/// now says.
test "0675: a destructured element is reported as such" {
  let src = "fn f() -> Int {\n  let (a, b) = (1, 2)\n  a\n}\n"
  let r = @pipeline.run(src, "x.mbt", @core.IfaceSymTab::empty())
  let msgs = unused_local_messages(r)
  assert_eq(msgs.length(), 1)
  assert_true(msgs[0].contains("destructured element 'b'"))
  assert_false(msgs[0].contains("assigned but may not be used"))
}

///|
/// 0675, THE REGRESSION CONTROL: a plain `let` whose value is never read keeps
/// its EXACT old sentence.
///
/// This is the half that makes the change a PATCH rather than a new family.
/// Five assertions across `src/report/report_0500_test.mbt`,
/// `src/report/report_0523_test.mbt` and `src/sa/mermaid_test.mbt` pin that
/// string, and `Report::predicate` derives the `local_never_read` check from
/// the FIRST single-quoted run of the message -- so the wording of the other
/// two shapes must not disturb the name extraction either. Comparing the
/// whole string here is the point: a substring assertion would pass on a
/// message that had also grown a suffix.
test "0675: a dead `let` keeps its exact sentence" {
  let src = "fn f() -> Int {\n  let x = 41\n  42\n}\n"
  let r = @pipeline.run(src, "x.mbt", @core.IfaceSymTab::empty())
  let msgs = unused_local_messages(r)
  assert_eq(msgs.length(), 1)
  assert_eq(msgs[0], "local variable 'x' assigned but may not be used")
}

///|
/// 0675, THE EXEMPTION CONTROL: a discard name is still exempt.
///
/// `for _ in 0..<3` must produce NO finding. The classification above gives
/// the `for` head a new sentence, and the way that change goes wrong is by
/// reaching the one name that is supposed to be silent -- so the control is
/// here rather than assumed.
test "0675: a discard name in a for head stays exempt" {
  let src = "fn f() -> Int {\n  let mut acc = 0\n  for _ in 0..<3 {\n    acc = acc + 1\n  }\n  acc\n}\n"
  let r = @pipeline.run(src, "x.mbt", @core.IfaceSymTab::empty())
  assert_eq(unused_local_messages(r).length(), 0)
}

///|
/// 0675, A PINNED SCOPE LIMIT: a comprehension variable is not reported at all.
///
/// `walk_expr`'s `EComp` arm pushes its own frame and pops it without calling
/// `audit_frame`, so there is no branch in which a `Comprehension` origin could
/// be observed -- which is why `BindOrigin` has three variants and not four.
///
/// The assertion is written as "no finding", not "no loop-counter finding",
/// because the claim being pinned is the ABSENCE. The day the frame is audited,
/// this test goes red and the fourth sentence has to be written; that is the
/// intended way to find out, and the alternative -- a variant nobody can reach
/// -- is a claim nobody can check.
test "0675: a comprehension variable is not audited today" {
  let src = "fn f() -> Array[Int] {\n  [for y in 0..<3 => 0]\n}\n"
  let r = @pipeline.run(src, "x.mbt", @core.IfaceSymTab::empty())
  assert_eq(unused_local_messages(r).length(), 0)
}
