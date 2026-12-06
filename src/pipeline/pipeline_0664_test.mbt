// pipeline_0664_test.mbt -- AN AMBIENT NAME WITH A READABLE SIGNATURE IS A
// FUNCTION OF THAT ARITY.
//
// 0664. The ambient table types every name it holds as `TUnknown`, so a CALL
// to one resolved to "a value whose type we could not determine" -- the
// `not-callable` class.  That class can never be checked: there is no
// signature to check the arguments against, so the analyzer reports nothing
// about the call and counts it as a site it did not verify.
//
// BUT THE SIGNATURE WAS OFTEN READABLE ALL ALONG.  A `.mbti` declares the
// PARAMETER LIST, the reader keeps it (`IfaceSymTab.sigs`), and the table can
// say how many arguments the callee takes.
//
// MEASURED on a 41-project corpus (1156 files, 23394 call sites): 1088 of the
// 3897 `not-callable` sites name one of 31 ambient names the toolchain's own
// core interfaces declare with a signature -- `println` (473 sites),
// `ignore` (234), `Array::make` (88), `FixedArray::make` (70),
// `Bytes::from_array` (61), `Map::new` (28) and 25 more.  Those 1088 were
// calls the analyzer COULD have checked and did not.
//
// THE CONTROL IS THE POINT.  A lens that turned EVERY ambient call into a
// checked one would pass the first row and fail the second, so the second row
// is not decoration: it is what makes the first row mean something.

///|
/// A. THE AMBIENT NAME WITH A READABLE SIGNATURE IS CHECKED.  `println` is
/// ambient -- it is in the bare list of `src/core/builtins.mbt` -- and the
/// table now carries its parameter list, so the call is a CHECKED site.
test "0664: an ambient name with a readable signature is a checked call" {
  let tab = @core.IfaceSymTab::empty()
  tab.values.set("println", false)
  tab.add_sig("println", @core.IfaceSig::{ params: [["Int"]], ret: ["Unit"], })
  let r = @pipeline.run("fn main() -> Unit {\n  println(1)\n}\n", "u.mbt", tab)
  assert_eq(r.n_calls, 1)
  assert_eq(r.n_checked, 1)
  assert_eq(r.n_not_callable, 0)
  assert_eq(r.n_unknown_fn, 0)
  assert_eq(r.n_unresolved, 0)
}

///|
/// B. THE CONTROL.  The SAME name, the SAME call, and no signature to read:
/// it stays in the class it was in.  This row is what makes row A a claim
/// about the rule and not about the name.
test "0664: an ambient name with no readable signature is still not callable" {
  let tab = @core.IfaceSymTab::empty()
  tab.values.set("println", false)
  let r = @pipeline.run("fn main() -> Unit {\n  println(1)\n}\n", "u.mbt", tab)
  assert_eq(r.n_calls, 1)
  assert_eq(r.n_checked, 0)
  assert_eq(r.n_not_callable, 1)
}

///|
/// C. THE ARITY.  The declared arity is an UPPER BOUND: a `.mbti` spells an
/// optional parameter `capacity? : Int32` -- still one parameter -- so the
/// bound can only fail to check a call, never accuse one.  A call that passes
/// MORE arguments than the declaration is a real defect, and on an ambient
/// name it is now reported.
test "0664: an ambient call with more arguments than the declared arity reports" {
  let tab = @core.IfaceSymTab::empty()
  tab.values.set("println", false)
  tab.add_sig("println", @core.IfaceSig::{ params: [["Int"]], ret: ["Unit"], })
  let r = @pipeline.run(
    "fn main() -> Unit {\n  println(1, 2)\n}\n", "u.mbt", tab,
  )
  assert_eq(r.n_checked, 1)
  assert_eq(count_family(r, "ArgTypeMismatch"), 1)
}

///|
/// D. A CONSTANT IS NOT A FUNCTION.  The table knows a constant from a
/// constant, and a constant turned into a function of arity zero would report
/// every call to it as "too many arguments" -- a false positive manufactured
/// by the rule itself.
test "0664: an ambient name the table holds as a constant is not turned into a function" {
  let tab = @core.IfaceSymTab::empty()
  tab.values.set("println", true) // true = is_const
  tab.add_sig("println", @core.IfaceSig::{ params: [], ret: ["Int"], })
  let r = @pipeline.run("fn main() -> Unit {\n  println(1)\n}\n", "u.mbt", tab)
  assert_eq(r.n_checked, 0)
  assert_eq(r.n_not_callable, 1)
}

///|
/// E. TWO ARRAYS OF UNKNOWN COMPARE WITHOUT AN OPERATOR MISMATCH.  `==`
/// between two lists is legal in MoonBit (`Array[T] == Array[T]` needs
/// `T : Eq`), and the operator table did not say so -- so every `==` between
/// two lists came out as "unsupported operand types", a finding about code
/// `moon check` accepts.  MEASURED on the pinned `moonbitlang/core` corpus:
/// `diff/levenshtein_test.mbt:114` writes `assert_true(rebuilt == new)`, and
/// the old table called it a type error.
test "0664: two arrays of unknown compare without an operator mismatch" {
  let src = "fn f() -> Unit {\n  let a = []\n  let b = []\n  let c = a == b\n}\n"
  let r = @pipeline.run(src, "u.mbt", empty_iface())
  assert_eq(count_family(r, "OperatorMismatch"), 0)
}

///|
/// F. THE CONTROL FOR E: the element types are KNOWN and INCOMPATIBLE, and
/// that is still a type error.  A rule that silenced every list comparison
/// would pass E and fail this one.
test "0664: two arrays with incompatible element types are still an operator mismatch" {
  let src = "fn f(a : Array[Int], b : Array[String]) -> Unit {\n  let c = a == b\n}\n"
  let r = @pipeline.run(src, "u.mbt", empty_iface())
  assert_eq(count_family(r, "OperatorMismatch"), 1)
}

///|
/// AND THE ORDERING OPERATORS ARE NOT EXTENDED WITH IT: MoonBit has no
/// ordering for arrays, and `a < b` on two `Array[Int]` is still an error.
test "0664: ordering two arrays is still an operator mismatch" {
  let src = "fn f(a : Array[Int], b : Array[Int]) -> Unit {\n  let c = a < b\n}\n"
  let r = @pipeline.run(src, "u.mbt", empty_iface())
  assert_eq(count_family(r, "OperatorMismatch"), 1)
}
