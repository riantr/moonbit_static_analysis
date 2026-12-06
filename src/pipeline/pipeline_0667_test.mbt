// pipeline_0667_test.mbt -- THE KEYWORD TABLE IS A CLAIM ABOUT THE LANGUAGE,
// AND THE TOOLCHAIN IS THE ORACLE FOR IT.
//
// 0667. The 0666 F2 fix removed `new` from `lexer.is_moonbit_keyword` -- the
// table dropped a name that a parameter really had, so a parameter read ONLY
// inside an interpolation was reported as never used.  The entry that
// recorded `new`'s removal says the criterion:
//
//     a word in this table is a CLAIM about the language, and the toolchain is
//     the oracle for it -- a word that the toolchain accepts in binding
//     position must not be here.
//
// THE TABLE STILL CARRIED THREE WORDS THAT FAIL THAT TEST.  Every word the
// table held was measured in FOUR positions (script `_qa_wb_probe_kwtab.py`,
// one file per word, `moon check --no-mbti`):
//
//     let <w> = 1              -- binding position
//     fn f(<w> : Int) -> Int   -- parameter position
//     match o { Some(<w>) => <w> }   -- pattern position
//     "v=\{<w>}"               -- read inside an interpolation
//
// Of the 37 words, EXACTLY THREE were accepted in all four:
//
//     or       exit=0   ordinary
//     init     exit=0   ordinary
//     finally  exit=0   ordinary
//
// Every other word was REJECTED with 3002 in binding position (`as`, `in`,
// `mut`, `and`, ...) or is a LITERAL (`true`, `false` -> 4014).
//
// `finally` IS NOT EVEN A CLAUSE IN THIS TOOLCHAIN.  Measured with the
// corpus's own shape:
//
//     try { 1 } catch { _ => 2 }                ACCEPTED
//     try { 1 } catch { _ => 2 } finally { 3 }  REJECTED 3002
//     try { 1 } finally { 2 }                  REJECTED 3002
//
// -- and `try { 1 } catch { _ => 2 }` is ACCEPTED INSIDE AN INTERPOLATION too,
// so the 3002 is about `finally`, not about the interpolation.
//
// EVERY ROW HERE HAS A CONTROL.  A rule that stopped resolving names inside an
// interpolation altogether would pass the first row of each pair and fail the
// second, and the second row is what makes the first one a claim about the
// rule and not about the fixture.

///|
fn count_undefined_0667(src : String) -> Int32 {
  let r = @pipeline.run(src, "t.mbt", @core.IfaceSymTab::empty())
  count_family(r, "UndefinedName")
}

///|
fn count_unused_param_0667(src : String) -> Int32 {
  let r = @pipeline.run(src, "t.mbt", @core.IfaceSymTab::empty())
  count_family(r, "UnusedParam")
}

///|
/// A. A PARAMETER NAMED `or`, READ ONLY INSIDE AN INTERPOLATION, IS USED.
test "0667: a parameter named or, read inside an interpolation, is used" {
  let src = "fn f(or : Int) -> String {\n  \"v=\\{or}\"\n}\n"
  assert_eq(count_unused_param_0667(src), 0)
}

///|
/// B. THE CONTROL FOR A.  THE SAME PARAMETER, READ NOWHERE, IS UNUSED.
test "0667: a parameter named or that is read nowhere is still reported" {
  let src = "fn f(or : Int) -> String {\n  \"v=static\"\n}\n"
  assert_eq(count_unused_param_0667(src), 1)
}

///|
/// C. THE SAME FOR `init`.
test "0667: a parameter named init, read inside an interpolation, is used" {
  let src = "fn f(init : Int) -> String {\n  \"v=\\{init}\"\n}\n"
  assert_eq(count_unused_param_0667(src), 0)
}

///|
/// D. THE CONTROL FOR C.
test "0667: a parameter named init that is read nowhere is still reported" {
  let src = "fn f(init : Int) -> String {\n  \"v=static\"\n}\n"
  assert_eq(count_unused_param_0667(src), 1)
}

///|
/// E. THE SAME FOR `finally`.
test "0667: a parameter named finally, read inside an interpolation, is used" {
  let src = "fn f(finally : Int) -> String {\n  \"v=\\{finally}\"\n}\n"
  assert_eq(count_unused_param_0667(src), 0)
}

///|
/// F. THE CONTROL FOR E.
test "0667: a parameter named finally that is read nowhere is still reported" {
  let src = "fn f(finally : Int) -> String {\n  \"v=static\"\n}\n"
  assert_eq(count_unused_param_0667(src), 1)
}

///|
/// G. AN UNBOUND `or` INSIDE AN INTERPOLATION IS AN UNBOUND NAME.  The
/// toolchain rejects it with 4021, so the analyzer must say so too.  Before
/// 0667 the table dropped `or`, and the analyzer said NOTHING.
test "0667: an unbound or inside an interpolation is reported" {
  let src = "fn f() -> String {\n  \"v=\\{or}\"\n}\n"
  assert_eq(count_undefined_0667(src), 1)
}

///|
/// H. THE CONTROL FOR G.  AN ORDINARY UNBOUND NAME IS STILL REPORTED -- the
/// rule is about the WORD, not about the interpolation.
test "0667: an ordinary unbound name inside an interpolation is still reported" {
  let src = "fn f() -> String {\n  \"v=\\{missing}\"\n}\n"
  assert_eq(count_undefined_0667(src), 1)
}

///|
/// I. THE SAME FOR `init`.
test "0667: an unbound init inside an interpolation is reported" {
  let src = "fn f() -> String {\n  \"v=\\{init}\"\n}\n"
  assert_eq(count_undefined_0667(src), 1)
}

///|
/// J. THE SAME FOR `finally`.
test "0667: an unbound finally inside an interpolation is reported" {
  let src = "fn f() -> String {\n  \"v=\\{finally}\"\n}\n"
  assert_eq(count_undefined_0667(src), 1)
}

///|
/// K. A NAME BOUND OUTSIDE AND READ INSIDE AN INTERPOLATION IS BOUND.  This
/// is the CONTROL for the whole increment: if `or` / `init` / `finally` were
/// read as names now, then a name that IS bound must resolve -- and the row
/// must stay silent.
test "0667: a bound name read inside an interpolation resolves" {
  let src = "fn f() -> String {\n  let x = 1\n  \"v=\\{x}\"\n}\n"
  assert_eq(count_undefined_0667(src), 0)
}
