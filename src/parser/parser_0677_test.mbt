///|
/// 0677 — from the QA of `moonbit_causalnex`: two shapes the compiler accepts
/// that the frontend did not read.
///
/// MEASURED on the causalnex tree (moon 0.1.20261207): the toolchain accepts
/// both `0..=n` and `for (a, b) in xs`. The frontend stopped on
/// `for j in 0..=i` (`src/datagen/kernel.mbt:76`) with "expected method name
/// after '..'", and on four tuple-paren loop heads with "expected loop
/// variable" (`src/nonlinear_notears/notears.mbt:702`,
/// `src/datagen/core.mbt:353`, `cmd/verify/main.mbt:391`,
/// `qa/memsafety/cmd/main/main.mbt:133`). Every one of those files was PARTIAL
/// and everything after the header was counted `unreliable`.
///
/// The tests below pin the READ side: the token is one `TRangeIncl`, the
/// tuple-paren head lands on the SAME `$pair` desugar the unparenthesised
/// two-binder head uses, and a control shows the single-binder path did not
/// change.

///|
test "0677: a tuple-paren for binder reads both names" {
  let r = @parser.parse(
    "fn f(schema : Map[String, Int]) -> Int {\n  let mut n = 0\n  for (name, kind) in schema {\n    n = n + 1\n  }\n  n\n}\n",
  )
  assert_eq(r.first_error, 0)
  match r.tree.body[0].kind {
    @ast.SFunc(_, _, _, body, _) =>
      match body[1].kind {
        @ast.SFor("$pair", _, _, lbody) =>
          match lbody[0].kind {
            @ast.SLetDestruct(names, _) => {
              assert_eq(names.length(), 2)
              assert_eq(names[0], "name")
              assert_eq(names[1], "kind")
            }
            _ => assert_true(false)
          }
        _ => assert_true(false)
      }
    _ => assert_true(false)
  }
}

///|
test "0677: a discarded tuple-paren member still binds the other one" {
  let r = @parser.parse(
    "fn f(m : Map[String, Array[Int]]) -> Int {\n  let mut n = 0\n  for (_, indices) in m {\n    n = n + indices.length()\n  }\n  n\n}\n",
  )
  assert_eq(r.first_error, 0)
  match r.tree.body[0].kind {
    @ast.SFunc(_, _, _, body, _) =>
      match body[1].kind {
        @ast.SFor("$pair", _, _, lbody) =>
          match lbody[0].kind {
            @ast.SLetDestruct(names, _) => {
              assert_eq(names.length(), 2)
              assert_eq(names[0], "_")
              assert_eq(names[1], "indices")
            }
            _ => assert_true(false)
          }
        _ => assert_true(false)
      }
    _ => assert_true(false)
  }
}

///|
test "0677: a three-member tuple-paren for binder reads all three names" {
  let r = @parser.parse(
    "fn f(xs : Array[(String, Int, Int)]) -> Int {\n  let mut n = 0\n  for (name, x, y) in xs {\n    n = n + x + y\n  }\n  n\n}\n",
  )
  assert_eq(r.first_error, 0)
  match r.tree.body[0].kind {
    @ast.SFunc(_, _, _, body, _) =>
      match body[1].kind {
        @ast.SFor("$pair", _, _, lbody) =>
          match lbody[0].kind {
            @ast.SLetDestruct(names, _) => {
              assert_eq(names.length(), 3)
              assert_eq(names[0], "name")
              assert_eq(names[1], "x")
              assert_eq(names[2], "y")
            }
            _ => assert_true(false)
          }
        _ => assert_true(false)
      }
    _ => assert_true(false)
  }
}

///|
test "0677: an inclusive range written a..=b is read and says the bound is not analysed" {
  let r = @parser.parse(
    "fn f(n : Int) -> Unit {\n  for j in 0..=n {\n    ignore(j)\n  }\n}\n",
  )
  assert_eq(r.first_error, 0)
  assert_eq(r.reports.length(), 1)
  assert_eq(
    r.reports[0].message,
    "inclusive range end is outside the analyzed subset; it was read but the bound was not analysed",
  )
}

///|
test "0677 control: the unparenthesised two-binder head still desugars to $pair" {
  let r = @parser.parse(
    "fn f(m : Map[String, Int]) -> Unit {\n  for k, v in m {\n    ignore(k)\n    ignore(v)\n  }\n}\n",
  )
  assert_eq(r.first_error, 0)
  match r.tree.body[0].kind {
    @ast.SFunc(_, _, _, body, _) =>
      match body[0].kind {
        @ast.SFor("$pair", _, _, lbody) =>
          match lbody[0].kind {
            @ast.SLetDestruct(names, _) => {
              assert_eq(names.length(), 2)
              assert_eq(names[0], "k")
              assert_eq(names[1], "v")
            }
            _ => assert_true(false)
          }
        _ => assert_true(false)
      }
    _ => assert_true(false)
  }
}

///|
test "0677 control: the single-binder head is still a plain SFor" {
  let r = @parser.parse(
    "fn f(xs : Array[Int]) -> Unit {\n  for x in xs {\n    ignore(x)\n  }\n}\n",
  )
  assert_eq(r.first_error, 0)
  match r.tree.body[0].kind {
    @ast.SFunc(_, _, _, body, _) =>
      match body[0].kind {
        @ast.SFor("x", _, _, _) => ()
        _ => assert_true(false)
      }
    _ => assert_true(false)
  }
}

///|
test "0677 control: a malformed tuple-paren head still errors" {
  let r = @parser.parse(
    "fn f(xs : Array[Int]) -> Unit {\n  for (a b) in xs {\n    ignore(a)\n  }\n}\n",
  )
  assert_true(r.first_error != 0)
}
