// pipeline_0668_test.mbt -- THE KEYWORD TABLE IS READ AT FOUR SITES, AND THE
// POSITIONS WERE NOT MEASURED.
//
// 0667 removed `or`, `init` and `finally` from `lexer.is_moonbit_keyword`,
// after measuring the table in FOUR POSITIONS: `let <w>`, `fn f(<w> : Int)`,
// `Some(<w>)` in a match, and `\{<w>}` in an interpolation.
//
// BUT THE TABLE IS NOT READ IN THOSE PLACES.  It is read in FOUR OTHERS:
//
//   S1  lexer.flush_interp_name      -- "is this a name to RESOLVE?"
//   S2  parser.pattern_binding_at   -- "does this name BIND in a pattern?"
//   S3  parser.rest_binding_at      -- "does this name BIND as `.. rest`?"
//   S4  parser.is_binding_head_name -- "does this `is` head BIND?"
//
// `let <w>` and `fn f(<w> : Int)` map onto NO SITE -- the `let` and the
// parameter paths never consult the table -- and 0667's own finding says so:
// "the `let` binding collection does not consult this table at all".  So the
// census covered S1 and S2, and left S3 and S4 UNMEASURED, while the edit
// changed the table those two sites read.
//
// MEASURED, toolchain as the oracle, one shape per file
// (`_verify/settle_0668_keyword_positions.ps1`, 18 rows, GATE OK):
//
//     match o { Some(or) => or }              ACCEPTED
//     match a { [x, .. or] => { .. } }        ACCEPTED
//     if o is or { let _ = or; 1 }            ACCEPTED
//     if o is Some(or) { or }                 ACCEPTED
//     and `as` is REJECTED (3002) in all four.
//
// SO THE THREE WORDS BIND AT EVERY POSITION, and a table that still carried
// them would refuse to bind them -- and the refusal shows up as "no visible
// binding for 'or'" on code the toolchain accepts.  That is the defect these
// rows guard.
//
// EVERY ROW HAS ITS CONTROL.  Row E is the one that makes rows A-D claims
// about the RULE and not about the fixture: it is the same four shapes with an
// UNBOUND name in each, and the analyzer must report all four.  A shape the
// analyzer cannot read would report nothing there, and rows A-D would pass
// vacuously.

///|
fn count_undefined_0668(src : String) -> Int32 {
  let r = @pipeline.run(src, "t.mbt", @core.IfaceSymTab::empty())
  count_family(r, "UndefinedName")
}

///|
/// The four positions in ONE file, with `w` standing for the word under test
/// and `rd` for the name that is read where `w` would be read.
///
/// ONE LITERAL, not a concatenation: MoonBit ends an expression at a newline,
/// so a `+` at the start of the next line is a name, not an operator.
fn positions_0668(w : String, rd : String) -> String {
  "fn f_match(o : Option[Int]) -> Int {\n  match o {\n    Some(\{w}) => \{rd}\n    _ => 0\n  }\n}\n\nfn f_rest(a : Array[Int]) -> Int {\n  match a {\n    [x, .. \{w}] => {\n      let _ = \{rd}\n      x\n    }\n    _ => 0\n  }\n}\n\nfn f_is(o : Option[Int]) -> Int {\n  if o is \{w} {\n    let _ = \{rd}\n    1\n  } else {\n    0\n  }\n}\n\nfn f_is_ctor(o : Option[Int]) -> Int {\n  if o is Some(\{w}) {\n    \{rd}\n  } else {\n    0\n  }\n}\n"
}

///|
/// A. `or` BINDS AT EVERY POSITION THE TABLE IS READ.  Before 0667 the table
/// carried `or`, so the pattern predicates refused to bind it -- and the
/// analyzer reported "no visible binding for 'or'" on code the toolchain
/// accepts.
test "0668: or binds in a pattern, in a rest, and in an is head" {
  assert_eq(count_undefined_0668(positions_0668("or", "or")), 0)
}

///|
/// B. THE SAME FOR `init`.
test "0668: init binds in a pattern, in a rest, and in an is head" {
  assert_eq(count_undefined_0668(positions_0668("init", "init")), 0)
}

///|
/// C. THE SAME FOR `finally`.
test "0668: finally binds in a pattern, in a rest, and in an is head" {
  assert_eq(count_undefined_0668(positions_0668("finally", "finally")), 0)
}

///|
/// D. THE CONTROL FOR A-C.  AN ORDINARY NAME BEHAVES THE SAME WAY, so the three
/// rows above are about the WORD and not about the shape.
test "0668: an ordinary name binds the same way (control)" {
  assert_eq(count_undefined_0668(positions_0668("vv", "vv")), 0)
}

///|
/// E. THE NEGATIVE CONTROL, AND THE ROW THAT MAKES A-D NON-VACUOUS.  The same
/// four shapes, with a name that binds NOWHERE, and the analyzer must report
/// all four.  If it reported none, the shapes would not be read at all and
/// rows A-D would pass for the wrong reason.
test "0668: an unbound name in the same four shapes is reported" {
  assert_eq(count_undefined_0668(positions_0668("or", "missing")), 4)
}

// The two TABLE-LEVEL rows live in `src/lexer/lexer_0668_test.mbt`: the
// pipeline package does not import the lexer, and adding that import to a
// package that does not need it would change the package graph for a
// question that the lexer package answers better.
