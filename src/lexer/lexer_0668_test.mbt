// lexer_0668_test.mbt -- THE KEYWORD TABLE, TWO ROWS AT THE TABLE LEVEL.
//
// 0667 removed `or`, `init` and `finally` from this table, after measuring it
// in four POSITIONS.  0668 found that the four positions it measured are not
// the four places the table is READ -- the `let` and the parameter paths never
// consult it at all -- and that the two positions it did not measure (the
// `.. rest` pattern and the `is` head) are read by the parser's binding
// predicates.  The behaviour rows are in `src/pipeline/pipeline_0668_test.mbt`;
// these two are the table-level claim they rest on.
//
// THE CONTROL CARRIES THE WEIGHT.  Without the second row, a table that
// returned `false` for every word would satisfy the first one.

///|
/// F. THE THREE WORDS ARE NOT IN THE TABLE.  They are ordinary names: the
/// toolchain accepts `let or = 1`, `let init = 1` and `let finally = 1`, and
/// it accepts them in a pattern, in a `.. rest` and in an `is` head too
/// (`_verify/settle_0668_keyword_positions.ps1`, 18 rows).
test "0668: the three removed words are not keywords" {
  assert_false(@lexer.is_moonbit_keyword("or"))
  assert_false(@lexer.is_moonbit_keyword("init"))
  assert_false(@lexer.is_moonbit_keyword("finally"))
}

///|
/// G. THE CONTROL FOR F.  A RESERVED WORD IS STILL IN THE TABLE -- `as` and
/// `mut` are REJECTED with 3002 by the toolchain in every position, and a
/// table that forgot them would bind a name the language does not allow.
test "0668: a reserved word is still a keyword (control)" {
  assert_true(@lexer.is_moonbit_keyword("as"))
  assert_true(@lexer.is_moonbit_keyword("mut"))
  assert_true(@lexer.is_moonbit_keyword("loop"))
}
