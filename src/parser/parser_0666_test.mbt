// parser_0666_test.mbt -- THE PUBLIC ENUM CONSTRUCTORS, AS A RULE.
//
// 0666. The `.mbti` reader already puts the constructors of every `enum` and
// `suberror` body into the SHARED cross-file table, so a public variant
// resolves in any package of the scan.  The `.mbt` reader did not, and the
// gap was not the rule -- it was that MoonBit generates `pkg.generated.mbti`
// into `_build`, which a scan excludes.  A package whose interface file is
// therefore not in the tree contributed nothing, and its public variants were
// invisible to every other package.
//
// MEASURED on the WorkBuddy corpus, five findings, all of them a variant of an
// enum declared in `sast/core-model` and used unqualified in another package
// of the same workspace:
//
//     moonbit_KuiwanCodeSecurity  sast-mbt/libs/scoring/scoring.mbt:207
//         baseline_state: NotCompared,
//     moonbit_KuiwanCodeSecurity  sast-mbt/libs/taint/analyze.mbt:316,340,349
//         verdict: NoSource,  verdict: Sanitized,  verdict: Confirmed,
//     moonbit_KuiwanCodeSecurity  sast-mbt/libs/taint/model.mbt:81
//         { verdict: NotApplicable, source: None, sanitizer: None, detail, }
//
// MEASURED against the toolchain: `moon check` in `sast-mbt/libs/taint` exits 0
// with 0 errors, and the whole `sast-mbt` workspace (22 members) compiles.
//
// The rule these rows pin is the one the `.mbti` reader applies: PUBLIC
// constructors only.  A package-private enum's constructors stay
// package-local, which is what the per-package table is for.

///|
/// The constructors the scanner reports for a source, as a comma-joined
/// string.  The ORDER is the source order, and the rows below state it.
fn ctors_0666(src : String) -> String {
  let (_, ctors) = @parser.collect_declared_names_with_ctors(src)
  ctors.join(",")
}

///|
/// A. A PUBLIC ENUM'S CONSTRUCTORS ARE TREE-WIDE NAMES.  `pub(all)` is the
/// visibility the corpus uses for the enums in question
/// (`sast/core-model/model.mbt`: `pub(all) enum TaintVerdict { Confirmed
/// Sanitized NoSource NotApplicable }`).
test "0666: a public enum's constructors are collected" {
  let src = "pub(all) enum V {\n  NotApplicable\n  Confirmed\n}\n"
  assert_eq(ctors_0666(src), "NotApplicable,Confirmed")
}

///|
/// B. THE CONTROL FOR A.  A PACKAGE-PRIVATE enum's constructors are NOT
/// tree-wide names -- they stay in the package that declares them.  A rule
/// that collected every constructor of every enum would pass row A and fail
/// this one, and would hand one package's private names to every other.
test "0666: a private enum's constructors are not tree-wide names" {
  let src = "enum V {\n  NotApplicable\n  Confirmed\n}\n"
  assert_eq(ctors_0666(src), "")
}

///|
/// C. THE CONTROL FOR B, FROM THE OTHER SIDE.  The same private enum still
/// contributes its constructors to its OWN package's table -- the rule above
/// narrows what is tree-wide, it does not stop the package from seeing its
/// own names.  A rule that dropped them entirely would pass row B and fail
/// this one.
test "0666: a private enum's constructors are still its package's names" {
  let src = "enum V {\n  NotApplicable\n  Confirmed\n}\n"
  let (tab, _) = @parser.collect_declared_names_with_ctors(src)
  assert_true(tab.has_value("NotApplicable"))
  assert_true(tab.has_value("Confirmed"))
}

///|
/// D. A FUNCTION IS NOT A CONSTRUCTOR.  `pub fn` declares a value, and the
/// tree-wide rule is about CONSTRUCTORS -- the ones a file in another package
/// may name without a qualifier.
test "0666: a public function is not a constructor" {
  let src = "pub fn helper() -> Int {\n  1\n}\n"
  assert_eq(ctors_0666(src), "")
}

///|
/// E. THE PUBLICITY MARKER DOES NOT SURVIVE A NEWLINE.  A `pub` on its own
/// line does not make the NEXT declaration public, so the constructors of that
/// declaration are not tree-wide names.
test "0666: a pub marker does not cross a newline" {
  let src = "pub\nenum V {\n  NotApplicable\n}\n"
  assert_eq(ctors_0666(src), "")
}

///|
/// F. A PAYLOAD IS NOT A CONSTRUCTOR.  `Conv2d(Params)` declares `Conv2d`;
/// `Params` is a TYPE the payload mentions, and a type is not a value another
/// package may name unqualified.  This is the rule the variant harvest has
/// always had, and it is pinned here because the new tree-wide list must not
/// widen it.
test "0666: a payload type is not a constructor" {
  let src = "pub(all) enum V {\n  Conv2d(Params)\n}\n"
  assert_eq(ctors_0666(src), "Conv2d")
}
