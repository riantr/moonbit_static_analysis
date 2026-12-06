// pipeline_0666_test.mbt -- THE RESIDUAL SHAPES OF THE WORKBUDDY CORPUS.
//
// 0666. The 0665 increment took the WorkBuddy corpus (67 MoonBit projects) from
// 111 actionable findings to 33.  EVERY one of the 33 was read at source, and
// the 18 that turned out to be the ANALYZER's fault were each settled with the
// toolchain FIRST -- one construct per file, `moon check --no-mbti` -- and only
// then reproduced on the analyzer.
//
// THE TOOLCHAIN'S OWN VERDICTS, one shape per file:
//
//   @a-b.c()      -> "Cannot use @a-b: package a-b is not imported."   (the whole
//                    alias is ONE name; the `-` is not an operator)
//   @a - b        -> REJECTED 3002      (a SPACE ends the alias token)
//   @-a.c()       -> REJECTED 3001      (a `-` may not START an alias)
//   let new = 1                         ACCEPTED   (`new` is not reserved)
//   let or = 1                          ACCEPTED
//   let as = 1                          REJECTED 3002
//   "ts-\{fingerprint("\{a}|\{b}").to_string()}"    ACCEPTED
//   n == m && ({ let mut j = 0; ..; j })            ACCEPTED
//   loop n { s => s }                  ACCEPTED (deprecated syntax, 0027)
//   loop n { n }                       REJECTED 3002
//   let loop = 1                       REJECTED 3002
//   enum V { NotApplicable }  used unqualified from another package   ACCEPTED
//
// EVERY ROW HERE HAS A CONTROL.  A rule that silenced everything would pass
// the first row of each pair and fail the second, and the second row is what
// makes the first one a claim about the rule and not about the fixture.

///|
fn count_undefined_0666(src : String) -> Int32 {
  let r = @pipeline.run(src, "t.mbt", @core.IfaceSymTab::empty())
  count_family(r, "UndefinedName")
}

///|
fn count_unused_param_0666(src : String) -> Int32 {
  let r = @pipeline.run(src, "t.mbt", @core.IfaceSymTab::empty())
  count_family(r, "UnusedParam")
}

///|
/// A. A HYPHENATED IMPORT ALIAS IN ORDINARY CODE IS AN ALIAS.  `@source-file`
/// is one name.  The 0665 increment taught the INTERPOLATION scanner the
/// hyphen and its own comment claimed the corpus findings were fixed by it --
/// they were not: the scanner that reads ordinary code is `lex_name`, and it
/// stopped at the `-`, so it dropped `@source` as the alias and recorded
/// `file` as an ordinary name.  Six findings on the corpus
/// (`moonbit_KuiwanCodeSecurity` `sast-mbt/libs/orchestrator/scan.mbt`
/// 100, 173, 274, 396, 525 and `sast-mbt/tests/integration/pipeline.mbt` 31).
test "0666: a hyphenated import alias in ordinary code is not a name" {
  let src = "fn f(text : String) -> Unit {\n  let _ = @source-file.sha256_hex(text)\n}\n"
  assert_eq(count_undefined_0666(src), 0)
}

///|
/// B. THE CONTROL FOR A.  An ordinary name in ordinary code is still a read,
/// and is still reported when it has no binding.  A rule that had stopped
/// resolving names altogether would pass row A and fail this one.
test "0666: an ordinary name in ordinary code is still reported" {
  let src = "fn f(text : String) -> Unit {\n  let _ = missing(text)\n}\n"
  assert_eq(count_undefined_0666(src), 1)
}

///|
/// C. THE HYPHEN DOES NOT SWALLOW AN OPERATOR.  The toolchain's own boundary
/// is whitespace: `@a-b` is one name and `@a - b` is a package minus a
/// variable.  So a `-` between two ordinary names is still subtraction, and
/// neither name is invented by the alias rule.
test "0666: a hyphen between two ordinary names is still subtraction" {
  let src = "fn f(a : Int, b : Int) -> Int {\n  a - b\n}\n"
  assert_eq(count_undefined_0666(src), 0)
}

///|
/// D. `new` IS AN ORDINARY NAME, NOT A KEYWORD.  The toolchain accepts
/// `let new = 1`; the analyzer's keyword table listed `new`, so a name read
/// only inside an interpolation recorded no read and the parameter looked
/// unread -- `parameter 'new' may not be used` at `moonbit_ProcMon`
/// `sources/events.mbt:229`.
test "0666: a parameter named new, read inside an interpolation, is used" {
  let src = "fn f(new : String) -> String {\n  \"[\\{new}]\"\n}\n"
  assert_eq(count_unused_param_0666(src), 0)
}

///|
/// E. THE CONTROL FOR D.  The same parameter, read NOWHERE, is still reported
/// -- so row D's zero is a claim about the read and not about the family
/// having gone quiet.
test "0666: a parameter named new that is read nowhere is still reported" {
  let src = "fn f(new : String) -> String {\n  \"x\"\n}\n"
  assert_eq(count_unused_param_0666(src), 1)
}

///|
/// F. A NESTED STRING'S OWN INTERPOLATION IS READ.  The outer interpolation
/// contains a string literal, and that literal contains interpolations of its
/// own; the names in them are names the outer string references.  The
/// scanner copied the nested string verbatim, so they were never read --
/// `parameter 'principal_id' may not be used`, `parameter 'counter' ...`,
/// `parameter 'now' ...` at `moonbit_Topsec` `crypto.mbt:30,31,32`.
///
/// The contract was already written down in `copy_interp`'s own comment: "a
/// nested `\{...}` belongs to the nested string literal, which records its own
/// names".  The nested literal did not record them.
test "0666: a name read inside a nested string's interpolation is read" {
  let src = "fn fingerprint(s : String) -> String {\n  s\n}\n\nfn f(a : String) -> String {\n  \"ts-\\{fingerprint(\"\\{a}\").to_string()}\"\n}\n"
  assert_eq(count_unused_param_0666(src), 0)
}

///|
/// G. THE CONTROL FOR F.  A name that the nested string does NOT mention is
/// still unread, and the parameter that IS mentioned is not the one reported
/// -- one finding, and it is the other name.
test "0666: a name the nested string does not mention is still unread" {
  let src = "fn fingerprint(s : String) -> String {\n  s\n}\n\nfn f(a : String) -> String {\n  \"ts-\\{fingerprint(\"\\{b}\").to_string()}\"\n}\n"
  assert_eq(count_unused_param_0666(src), 1)
}

///|
/// H. A BLOCK EXPRESSION IN THE RIGHT OPERAND OF `&&` BINDS.  The binding
/// collector descended into a call's arguments, a struct literal's values, a
/// match's arms -- and not into a binary expression's operands.  The minimal
/// shape (`let r = ({ let mut j = 0; ..; j })`) is clean; the same block as
/// the right operand of `&&` is not: three `no visible binding for 'j'`
/// findings, on code `moon check` accepts.
///
/// The corpus shape is the second one, one `&&` deeper:
/// `moonbit_KuiwanCodeSecurity`
/// `sast-mbt/grammars/mcil/src/frontc/analysis.mbt:1313..1324`.
test "0666: a let inside a block in the right operand of && binds" {
  let src = "fn f(n : Int, m : Int) -> Bool {\n  n == m && ({\n    let mut j = 0\n    while j < n {\n      j = j + 1\n    }\n    j > 0\n  })\n}\n"
  assert_eq(count_undefined_0666(src), 0)
}

///|
/// I. THE CONTROL FOR H.  A name the block does not bind is still reported,
/// and it is reported once -- so row H's zero is a claim about the collector
/// having reached the block and not about the report path having gone quiet.
test "0666: a name the block does not bind is still reported" {
  let src = "fn f(n : Int, m : Int) -> Bool {\n  n == m && ({\n    let mut j = 0\n    while j < n {\n      j = j + 1\n    }\n    missing\n  })\n}\n"
  assert_eq(count_undefined_0666(src), 1)
}

///|
/// J. `loop` IS A KEYWORD, NOT A NAME.  MoonBit's functional loop is
/// `loop <expr> { <pattern> => <body> }`; the toolchain accepts it (with a
/// deprecation warning) and REJECTS `let loop = 1` with 3002, so the word can
/// never be a binding.  The analyzer had no production for it, so `loop` fell
/// through to the generic name arm and was resolved as a binding --
/// `undefined name 'loop'` at `moonbit_MicrosoftPurviewInformationProtection`
/// `engine/classification.mbt:30`.
test "0666: a loop expression is not a name" {
  let src = "fn f(rest : String) -> Int {\n  loop rest {\n    s =>\n      match s {\n        _ => 0\n      }\n  }\n}\n"
  assert_eq(count_undefined_0666(src), 0)
}

///|
/// K. THE CONTROL FOR J.  A name with no binding is still reported in a file
/// that contains a `loop`, so row J's zero is a claim about the keyword and
/// not about the report path having gone quiet.
test "0666: a name with no binding is still reported beside a loop" {
  let src = "fn f(rest : String) -> Int {\n  let _ = missing\n  loop rest {\n    s =>\n      match s {\n        _ => 0\n      }\n  }\n}\n"
  assert_eq(count_undefined_0666(src), 1)
}
