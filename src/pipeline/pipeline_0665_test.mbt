// pipeline_0665_test.mbt -- THE SHAPES A CORPUS FOUND THAT THE TOOLCHAIN
// ACCEPTS AND THE ANALYZER DID NOT.
//
// 0665. The WorkBuddy corpus (67 MoonBit projects, 1077 `.mbt` + 285 `.mbti`)
// produced 111 actionable findings.  EVERY rule below is a SHAPE that was
// measured with the toolchain FIRST -- one construct per file, `moon check
// --no-mbti` -- and only then reproduced on the analyzer.
//
// THE TOOLCHAIN'S OWN VERDICTS, one shape per file:
//
//   letrec f = fn(n : Int) -> Int { 1 }          ACCEPTED
//   and g = fn(n : Int) -> Int { f(n) }           ACCEPTED  (continuation)
//   letrec f(n : Int) -> Int { 1 }                REJECTED  3002
//   and g = fn(n : Int) -> Int { 2 }   ALONE      REJECTED  3002
//   let and = 1                                   REJECTED  3002
//   fn f(c : Int32) -> Bool { c == ' ' }          ACCEPTED
//   fn f(s : String) -> Bool { s == ' ' }          REJECTED  4014
//   fn f(n : Int) -> String { n.to_string(radix = 16) }   ACCEPTED
//   fn f(n : Int) -> Int { n & 0x1FFF }           ACCEPTED
//   fn f() -> String { String::repeat("x", 2) }   ACCEPTED
//   fn f(xs : Array[Int]) -> Array[String] { xs.map(fn(v) { v.to_string() }) }  ACCEPTED
//
// EVERY ROW HERE HAS A CONTROL.  A rule that silenced everything would pass
// the first row of each pair and fail the second, and the second row is what
// makes the first one a claim about the rule and not about the fixture.
//
// HOW THE CORPUS NUMBERS BELOW WERE MEASURED, and what they do and do not
// claim.  The base is the `new` round -- the last round BEFORE this increment
// -- and the count is "findings whose message names the thing the rule is
// about".  The script is `_qa_wb_shape_count.py`; the diff it is checked
// against is `_qa_wb_fixed_by_family.py`.
//
// THIS INCREMENT REMOVED 75 FINDINGS, AND THE SPLIT IS:
//
//     45  the `letrec` group       (19 'letrec' + 8 'and' + 18 group members)
//     18  the character literal    (every `OperatorMismatch` on the corpus)
//     12  the INTERPOLATION scanner, FIVE shapes together
//
// The 12 are NOT separable per shape by the diff, because several scanner
// branches changed in one increment -- a diff says WHICH findings are gone,
// not WHICH branch was responsible.  So the per-shape numbers in the comments
// below are counts of the findings of that SHAPE, and the only claim made
// about the increment is the 45 / 18 / 12 split above.  A per-shape number
// that would contradict the 12 is not written down.

///|
fn count_undefined_0665(src : String) -> Int32 {
  let r = @pipeline.run(src, "t.mbt", @core.IfaceSymTab::empty())
  let mut n = 0
  for rep in r.reports {
    if rep.family.name() == "UndefinedName" {
      n += 1
    }
  }
  n
}

///|
/// A. THE MUTUALLY RECURSIVE LOCAL FUNCTION GROUP.  `letrec` heads the group
/// and `and` continues it; the members are visible to each other, which is
/// what the mutual recursion needs.  Before this the analyzer had no
/// production for either word, so both were read as identifiers and the
/// members were never bindings: 45 actionable false positives on the corpus
/// (19 'letrec' + 8 'and' + 18 group members; `moonbit_KuiwanCodeSecurity`
/// `sast-mbt/grammars/mcil`, whose `moon check` reports 87 tasks, 332 warnings
/// and 0 errors).
test "0665: a letrec group binds its members" {
  let src = "fn f() -> Int {\n  letrec g = fn(n : Int) -> Int { n }\n  and h = fn(n : Int) -> Int { g(n) }\n  h(1)\n}\n"
  assert_eq(count_undefined_0665(src), 0)
}

///|
/// B. THE CONTROL FOR A.  A name the group does NOT bind is still reported,
/// and the group's own members are not: ONE finding, and it is the name that
/// has no binding.  A rule that stopped resolving names inside a `letrec`
/// would pass row A and fail this one.
///
/// The name is read OUTSIDE the group's function literal on purpose: the
/// analyzer does not analyse a function literal's body ("anonymous function
/// literal is outside the analyzed subset"), so a name read inside one is
/// silent for a reason that has nothing to do with the group.
test "0665: a name a letrec group does not bind is still reported" {
  let src = "fn f() -> Int {\n  letrec g = fn(n : Int) -> Int { n }\n  and h = fn(n : Int) -> Int { g(n) }\n  h(missing)\n}\n"
  assert_eq(count_undefined_0665(src), 1)
}

///|
/// C. A CHARACTER LITERAL COMPARED WITH AN INTEGER IS NOT A TYPE ERROR.  The
/// toolchain accepts `Int32 == ' '` and rejects `String == ' '` with 4014, so
/// the analyzer has to tell a `Char` from a `String` -- and it used not to:
/// the lexer produced a character literal as a string token, so both were
/// `TStr` and every `Int32 == ' '` came out as "unsupported operand types for
/// '==': 'int' and 'str'".  18 of those on the corpus.
test "0665: a character literal compared with an integer is not an operator mismatch" {
  let src = "fn f(c : Int32) -> Bool {\n  c == ' '\n}\n"
  let r = @pipeline.run(src, "u.mbt", empty_iface())
  assert_eq(count_family(r, "OperatorMismatch"), 0)
}

///|
/// D. THE CONTROL FOR C, AND IT IS AN EXISTING CONTRACT.  The 0424 row "a type
/// error inside a raise payload is reported (M4)" settles that `1 + "a"` IS
/// an `OperatorMismatch`.  A ONE-CHARACTER STRING is not a character literal,
/// and a rule that could not tell them apart would break that row -- which is
/// exactly what a length-based guess does.
test "0665: a string literal against an integer is still an operator mismatch" {
  let src = "fn f() -> Int {\n  1 + \"a\"\n}\n"
  let r = @pipeline.run(src, "u.mbt", empty_iface())
  assert_eq(count_family(r, "OperatorMismatch"), 1)
}

///|
/// E. A HYPHENATED IMPORT ALIAS IS AN ALIAS.  `@source-file` is one name, and
/// the scanner used to stop at the hyphen: it dropped `source` as the alias
/// (correctly) and then recorded `file` as an ordinary name.  SEVEN findings
/// on the corpus name `file` or `engine` (`moonbit_KuiwanCodeSecurity`
/// `sast-mbt/libs/orchestrator`, `sast-mbt/tests/integration`): ONE of them
/// (`no visible binding for 'file'`) is the INTERPOLATION path this row is
/// about; the other SIX are the ordinary-code path, and they are a separate
/// rule (the 0666 F1 -- the same shape, read by a different scanner).
test "0665: a hyphenated import alias is not a name" {
  let src = "fn f(text : String) -> String {\n  \"\\{@source-file.sha256_hex(text)}\"\n}\n"
  assert_eq(count_undefined_0665(src), 0)
}

///|
/// F. THE CONTROL FOR E.  An ordinary name is still a read, and still
/// reported when it has no binding.
test "0665: an ordinary name is still reported" {
  let src = "fn f() -> String {\n  \"\\{missing}\"\n}\n"
  assert_eq(count_undefined_0665(src), 1)
}

///|
/// G. A LABELLED ARGUMENT'S NAME IS NOT A READ.  `f(name = value)` gives a
/// value to the parameter called `name`; nothing named `name` is bound there.
/// The 0488 carve-out only knew the spelling WITHOUT spaces, so the spaced
/// spelling -- the one a person writes -- fell through and the label was
/// resolved against the frame.  TWO findings of this shape on the corpus
/// (`no visible binding for 'radix'`).
test "0665: a spaced labelled argument is not a name" {
  let src = "fn f(n : Int) -> String {\n  \"\\{n.to_string(radix = 16)}\"\n}\n"
  assert_eq(count_undefined_0665(src), 0)
}

///|
/// H. THE CONTROL FOR G.  `==` IS A COMPARISON, and a comparison READS both of
/// its operands -- so the names are still resolved.  The 0488 row "equality
/// and a lambda still read their names inside an interpolation" settles this,
/// and the lookahead that skips a label has to keep skipping it here.
///
/// THE COUNT IS `> 0` AND NOT `2`, and the reason is measured: the two names
/// share the INTERPOLATION's span, so the analyzer reports the first and the
/// second lands on the same place.  `\{a}` alone reports one, `\{a == b}`
/// reports one, and `\{a + b}` reports one -- the same one.
test "0665: a comparison inside an interpolation still reads its names" {
  let src = "fn f() -> String {\n  \"\\{a == b}\"\n}\n"
  assert_true(count_undefined_0665(src) > 0)
}

///|
/// I. A HEX LITERAL IS A LITERAL.  `0x1FFF` used to be read as the number `0`
/// followed by the identifier `x1FFF`, and the identifier was resolved against
/// the frame.  TWO findings of this shape on the corpus (`x1FFF`).
test "0665: a hex literal inside an interpolation is not a name" {
  let src = "fn f(n : Int) -> String {\n  \"\\{n & 0x1FFF}\"\n}\n"
  assert_eq(count_undefined_0665(src), 0)
}

///|
/// J. A QUALIFIED PATH IS NOT TWO NAMES.  `String::repeat` is a type and a
/// member of it; neither is a binding in this file.  TWO findings of this shape
/// on the corpus (`repeat`, `events`).
test "0665: a qualified path inside an interpolation is not a name" {
  let src = "fn f() -> String {\n  \"\\{String::repeat(\"x\", 2)}\"\n}\n"
  assert_eq(count_undefined_0665(src), 0)
}

///|
/// K. A LAMBDA WITH EXPLICIT PARAMETERS BINDS THEM.  `fn(v) { .. }` binds `v`,
/// exactly as `v => ..` does; the scanner knew the arrow spelling and not this
/// one.  THREE findings of this shape on the corpus (`v`, `d`, `f`).
test "0665: a lambda parameter inside an interpolation is not a name" {
  let src = "fn f(xs : Array[Int]) -> String {\n  \"\\{xs.map(fn(v) { v.to_string() }).join(\",\")}\"\n}\n"
  assert_eq(count_undefined_0665(src), 0)
}

///|
/// L. THE CONTROL FOR K.  A name the lambda does NOT bind is still reported,
/// and the parameter it does bind is not -- so row K's zero is a claim about
/// the parameter and not about the scanner having gone quiet.
///
/// The name is read OUTSIDE the lambda on purpose: the analyzer does not
/// analyse a function literal's body, so a name read inside one is silent for
/// a reason that has nothing to do with the parameter.
test "0665: a name a lambda does not bind is still reported" {
  let src = "fn f(xs : Array[Int]) -> String {\n  \"\\{xs.map(fn(v) { v.to_string() }).join(missing)}\"\n}\n"
  assert_eq(count_undefined_0665(src), 1)
}
