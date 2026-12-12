///|
/// 0670 -- THE LOOKAHEAD MUST NOT LEAVE THE INTERPOLATION.
///
/// WHAT THIS INCREMENT IS. The lexer's interpolation scanner records the names
/// a `\{...}` interpolation READS, and two of its rules ask a question of the
/// RAW CHARACTERS that follow the name: "is this a lambda head?" (`sb => ..`)
/// and "is this an argument label?" (`f(name = value)`).  Both are questions
/// about CODE, and code only exists INSIDE the interpolation.
///
/// Three places flushed a pending name with the cursor ALREADY PAST the end of
/// the interpolation -- the closing brace, a nested string's opening quote, a
/// nested character's opening quote -- and at each of them the lookahead saw
/// STRING CONTENT instead.  A `=` in string content is a character of a
/// string, not an argument label, so the name was dropped: a name that is
/// really a READ looked unread.
///
/// THE WITNESS IS REAL CORPUS CODE, and it is NEW to the corpus.
/// moonbit_BurpSuiteProfessional `message/url.mbt:128,175`:
///
///     let encoded_key = @percent.encode(key)
///     let new_pair = "\{encoded_key}=\{@percent.encode(value)}"
///
/// `encoded_key` IS read -- inside the interpolation -- and `moon check
/// --no-mbti` takes the file (exit 0, no warning; and a control beside it
/// proves the compiler DOES warn about an unused local, so its silence here
/// means something).  The analyzer said `local variable 'encoded_key' assigned
/// but may not be used` (UnusedLocal, MSA-003).  Two false positives in that
/// one file, and 19 occurrences of the shape across the corpus.
///
/// The rows below assert the NAME LIST and not the finding: the finding is
/// the walker's business, and the list is the lexer's.
///

///|
/// THE DEFECT SHAPE. The interpolation is followed by `=` in the SAME string,
/// so the `=` is a character of the string and the name is still a read.
test "0670: a name read in an interpolation is a read even when the string continues with =" {
  let names = interp_names("\"\\{v}=x\"")
  assert_true(names.contains("v"))
}

///|
/// THE SAME BOUNDARY AT A NESTED STRING. The flush happens at the nested
/// literal's opening quote, where the cursor has also left the interpolation,
/// so the `=` inside the nested literal could be read as an argument label.
test "0670: a name read before a nested string is still a read" {
  let names = interp_names("\"\\{v\"=w\"}\"")
  assert_true(names.contains("v"))
}

///|
/// AND AT A NESTED CHARACTER LITERAL. The third of the three sites.
test "0670: a name read before a nested character is still a read" {
  let names = interp_names("\"\\{v'='}\"")
  assert_true(names.contains("v"))
}

///|
/// AND THE `=>` CARVE-OUT HAS THE SAME BLIND SPOT. The arrow is a lambda head
/// when it is INSIDE the interpolation; after the closing brace it is a
/// character of the string.
test "0670: a name read in an interpolation is a read even when the string continues with =>" {
  let names = interp_names("\"\\{v}=>x\"")
  assert_true(names.contains("v"))
}

///|
/// THE CONTROL: the interpolation alone, with nothing after it. This row
/// passed before the increment, and it has to keep passing -- a fix that
/// stopped recording names would satisfy the rows above.
test "0670: a name read in an interpolation is a read (control)" {
  let names = interp_names("\"\\{v}\"")
  assert_true(names.contains("v"))
}

///|
/// AND THE CONTROL FOR THE BOUNDARY ITSELF: something after the interpolation
/// that is not `=` and not `=>`. The characters after the interpolation are
/// content, and content that is not a label must not change the verdict.
test "0670: content after an interpolation that is not a label changes nothing (control)" {
  let names = interp_names("\"\\{v}x\"")
  assert_true(names.contains("v"))
}

///|
/// AND `==` IS A COMPARISON, so both of its operands are reads. The carve-out
/// 0488 settled is unchanged.
test "0670: a name read in an interpolation is a read before a comparison (control)" {
  let names = interp_names("\"\\{v}==x\"")
  assert_true(names.contains("v"))
}

///|
/// AND THE RULE THAT DROPS A LABEL STILL DROPS IT. This is the control for
/// the WHOLE increment: a fix that silenced the false positive by dropping the
/// labelled-argument rule would report `radix` as an undefined name, and that
/// was the false positive 0488 fixed.  The label is inside the interpolation,
/// so it is still a label -- and `value` is still a read.
test "0670: a labelled argument inside an interpolation is still not a read (control)" {
  let names = interp_names("\"\\{value.to_string(radix=16)}\"")
  assert_true(names.contains("value"))
  assert_true(!names.contains("radix"))
}

///|
/// AND THE SPACED SPELLING OF THE SAME LABEL, which the 0665 carve-out owns.
test "0670: a spaced labelled argument is still not a read (control)" {
  let names = interp_names("\"\\{value.to_string(radix = 16)}\"")
  assert_true(names.contains("value"))
  assert_true(!names.contains("radix"))
}

///|
/// AND A LAMBDA HEAD INSIDE THE INTERPOLATION STILL BINDS. The `=>` carve-out
/// is 0496's, and it is the other of the two lookaheads the fix touches.
test "0670: a lambda head inside an interpolation still binds (control)" {
  let names = interp_names("\"\\{sb => sb}\"")
  assert_true(!names.contains("sb"))
}
