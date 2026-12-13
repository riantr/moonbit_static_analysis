//| Tests for 0673 -- the TUPLE-PAREN binder of a `for` head: `for (a, b) in pairs`.
//
//| THE FRONTEND REFUSED TO READ A LEGAL MOONBIT LOOP. `expect_name("loop
//| variable")` wants a NAME where the `(` is, so a file written that way was
//| reported PARTIAL with "expected loop variable" -- and a file the analyser
//| cannot read is a file it says NOTHING about, which is the worst outcome an
//| analyser can have: the report is not "this file has no findings", it is
//| "this file was not analysed", and the two look the same to a reader.
//
//| The parser's own comment said so -- "A tuple-paren pattern `for (a, b) in
//| ...` is not modelled and still reports" -- and `src/types/typegraph.mbt` had
//| to be REWRITTEN to avoid the shape in the analyser's own source, because
//| the self-scan read that file up to the `for` and no further. An analyser
//| that cannot read its own source is an analyser that cannot be checked
//| against its own source.
//
//| SETTLED AGAINST THE COMPILER, NOT GUESSED.
//| `_verify/settle_0673_tuple_for_binder.ps1`, 2 controls and 8 rows, GATE OK:
//| the toolchain ACCEPTS `for (a) in xs`, `for (a, b) in pairs`,
//| `for (a, b, c) in triples`, `for (a, _) in pairs` and
//| `for (a, b) in ps; len = 0 { .. }`; it REJECTS a NESTED pattern
//| (`for (a, (b, c)) in x` -- REJECT(4014)) and a binder that outlives the
//| loop (4021).
//
//| THE MODEL IS THE ONE THE COMMA FORM ALREADY HAS, so the lenses keep knowing
//| ONE binder: the tuple head is desugared into the `$pair` loop and the
//| destructuring `let` that `for k, v in entries` already used. The element of
//| the loop IS the tuple, and the settle measured that the two halves are
//| separate bindings (C2: usable as two separate Ints).
//!
//| => 判据: a shape the toolchain compiles must be a shape the analyser reads,
//| and a shape the toolchain refuses must be a shape the analyser refuses --
//| with the refusal NAMED, not silent. The rows below are PAIRS: the legal
//! head is read, and the illegal one is still refused, and the two forms the
//! reader already took are unchanged.

///|
/// THE TUPLE HEAD IS READ, AND THE FILE IS WHOLE.
///
/// `first_error` is 0 when the source was read all the way through, so this
/// asserts the whole file -- not "the head parsed".
test "0673: a tuple-paren for head is read, and the file with it" {
  let r = @parser.parse(
    "///|\nfn f(pairs : Array[(Int, Int)]) -> Unit {\n  for (a, b) in pairs {\n    ignore(a)\n    ignore(b)\n  }\n}\n",
  )
  assert_eq(r.first_error, 0)
}

///|
/// AND IT IS THE SAME DESUGAR THE COMMA FORM USES.
///
/// The assertion is on the NODE KIND, because asserting only that the head
/// parses is satisfied by any shape at all -- `parser_0470_test.mbt` says why
/// in its own header: a green suite and a blue checker were both reporting a
/// function that did nothing, and only a row that asserts the KIND sees it.
///
/// So: the loop's binder is `$pair`, the body's first statement is the
/// destructuring `let` that binds the two halves, and its initialiser is the
/// `$pair` the loop binds.
test "0673: a tuple-paren for head is the pair-loop desugar" {
  let r = @parser.parse(
    "///|\nfn f(pairs : Array[(Int, Int)]) -> Unit {\n  for (a, b) in pairs {\n    ignore(a)\n    ignore(b)\n  }\n}\n",
  )
  assert_eq(r.first_error, 0)
  match r.tree.body[0].kind {
    @ast.SFunc(_, _, _, body, _) =>
      match body[0].kind {
        @ast.SFor(v, _, _, loop_body) => {
          assert_eq(v, "$pair")
          assert_eq(loop_body.length(), 3)
          match loop_body[0].kind {
            @ast.SLetDestruct(names, init) => {
              assert_eq(names.length(), 2)
              assert_eq(names[0], "a")
              assert_eq(names[1], "b")
              match init.kind {
                @ast.EName(n) => assert_eq(n, "$pair")
                _ => assert_true(false)
              }
            }
            _ => assert_true(false)
          }
        }
        _ => assert_true(false)
      }
    _ => assert_true(false)
  }
}

///|
/// THE HEAD IS A LIST OF ANY LENGTH, NOT A FIXED PAIR.
///
/// The settle measured three halves ACCEPTing, so a reader that stopped at
/// two would refuse a shape the compiler takes.
test "0673: a three-half tuple head is read" {
  let r = @parser.parse(
    "///|\nfn f(triples : Array[(Int, Int, Int)]) -> Unit {\n  for (a, b, c) in triples {\n    ignore(a)\n    ignore(b)\n    ignore(c)\n  }\n}\n",
  )
  assert_eq(r.first_error, 0)
  match r.tree.body[0].kind {
    @ast.SFunc(_, _, _, body, _) =>
      match body[0].kind {
        @ast.SFor(v, _, _, loop_body) => {
          assert_eq(v, "$pair")
          match loop_body[0].kind {
            @ast.SLetDestruct(names, _) => assert_eq(names.length(), 3)
            _ => assert_true(false)
          }
        }
        _ => assert_true(false)
      }
    _ => assert_true(false)
  }
}

///|
/// A ONE-HALF PAREN HEAD IS THE PARENTHESISED NAME, NOT A TUPLE.
///
/// The toolchain ACCEPTS `for (a) in xs`, and it accepts it as the name `a`.
/// So the reader takes the same answer and goes down the SINGLE-binder path:
/// no `$pair`, no destructuring `let`, one binder as the plain form has.
test "0673: a one-half paren head is the single binder" {
  let r = @parser.parse(
    "///|\nfn f(xs : Array[Int]) -> Unit {\n  for (a) in xs {\n    ignore(a)\n  }\n}\n",
  )
  assert_eq(r.first_error, 0)
  match r.tree.body[0].kind {
    @ast.SFunc(_, _, _, body, _) =>
      match body[0].kind {
        @ast.SFor(v, _, _, _) => assert_eq(v, "a")
        _ => assert_true(false)
      }
    _ => assert_true(false)
  }
}

///|
/// A NESTED PATTERN IS STILL REFUSED, AND THE REFUSAL IS THE POINT.
///
/// The toolchain REJECTs `for (a, (b, c)) in x` with 4014, and the frontend
/// refuses it too: `SLetDestruct` is FLAT -- its own doc comment says "a
/// nested pattern like `let (a, (b, c)) = ...` is not modelled and still
/// errors" -- and a reader that took the nested form would model a shape the
/// compiler does not have.
///
/// This is the CONTROL for the rows above: a repair that read everything
/// would read this too, and the refusal is what says the repair reads the
/// shapes the toolchain accepts rather than everything.
test "0673: a nested tuple head is still refused" {
  let r = @parser.parse(
    "///|\nfn f(x : Array[((Int, Int), Int)]) -> Unit {\n  for (a, (b, c)) in x {\n    ignore(a)\n    ignore(b)\n    ignore(c)\n  }\n}\n",
  )
  assert_true(r.first_error != 0)
}

///|
/// AND THE TWO FORMS THE READER ALREADY TOOK ARE UNCHANGED.
///
/// A repair that broke the plain or the comma head would leave the tuple rows
/// green, and the two controls are what say it did not.
test "0673: the plain and comma heads are unchanged" {
  let plain = @parser.parse(
    "///|\nfn f(xs : Array[Int]) -> Unit {\n  for x in xs {\n    ignore(x)\n  }\n}\n",
  )
  assert_eq(plain.first_error, 0)
  match plain.tree.body[0].kind {
    @ast.SFunc(_, _, _, body, _) =>
      match body[0].kind {
        @ast.SFor(v, _, _, _) => assert_eq(v, "x")
        _ => assert_true(false)
      }
    _ => assert_true(false)
  }
  let comma = @parser.parse(
    "///|\nfn f(m : Map[String, String]) -> Unit {\n  for k, v in m {\n    ignore(k)\n    ignore(v)\n  }\n}\n",
  )
  assert_eq(comma.first_error, 0)
  match comma.tree.body[0].kind {
    @ast.SFunc(_, _, _, body, _) =>
      match body[0].kind {
        @ast.SFor(v, _, _, loop_body) => {
          assert_eq(v, "$pair")
          match loop_body[0].kind {
            @ast.SLetDestruct(names, _) => {
              assert_eq(names.length(), 2)
              assert_eq(names[0], "k")
              assert_eq(names[1], "v")
            }
            _ => assert_true(false)
          }
        }
        _ => assert_true(false)
      }
    _ => assert_true(false)
  }
}
