// lexer for the MoonBit-subset frontend: newline-sensitive rules —
// suppressed after openers/binary operators/assignment so expressions can
// span lines; otherwise a newline terminates the statement.

///|
#derive(Eq)
pub(all) enum Tok {
  TInt(Int32)
  /// An integer literal this analyzer gives no value to: it did not fit the
  /// fixed `lit_max` bound, or it carried an `L` / `U` / `UL` suffix naming a
  /// wider type. It is a real integer, not an error — the point is that
  /// `const_eval` must not fold a dead branch on a number it could not read,
  /// and the type lens must not claim a mismatch it cannot justify.
  TBigInt
  TFloat(Double)
  /// A string literal. The second field carries the names REFERENCED inside
  /// `\{...}` interpolations, in source order.
  ///
  /// It exists because the interpolation body is copied raw into the payload,
  /// so nothing downstream can see it: a name read ONLY inside a
  /// interpolation looked unread, and a name that does not exist inside one
  /// was never reported. Both directions were wrong, and the false positive
  /// fired on this analyzer's own source — every one of the 8 remaining
  /// findings in the 0.4.7 self-scan was a name read solely via `\{...}`
  /// (`mermaid.mbt` `anchor`, `pipeline.mbt` `i`/`s`/`r`, `parser.mbt` `what`
  /// twice, `interp.mbt` `name`, `cli/main.mbt` `live`).
  ///
  /// This is the lexer's exact answer, not a re-scan of the payload: only
  /// here is it known that a `{` came from an interpolation rather than being
  /// an ordinary brace in the string content.
  TStr(String, Array[String])
  /// A CHARACTER LITERAL, `'x'`. Its own token, and not a `TStr`.
  ///
  /// 0665. `lex_char` used to produce `TStr(payload)` for a character
  /// literal, so `' '` and `" "` were the same token and the same AST node
  /// -- and MoonBit does NOT treat them the same: `Int32 == ' '` is ACCEPTED
  /// and `String == ' '` is REJECTED with 4014 ("has type : Char / wanted :
  /// String"). The type lens typed both `TStr` and reported every
  /// `Int32 == ' '` as "unsupported operand types for '==': 'int' and 'str'".
  TChar(String)
  /// A REGEX LITERAL, `re"..."`. Its own token rather than a `TStr`, because a
  /// Regex is NOT a String: `let r : String = re"^a"` is REJECTed by the
  /// toolchain with 4014 while `let r : Regex = re"^a"` is ACCEPTed
  /// (`_verify/settle_0494_parse_backlog.ps1`, rows `a2` and `a5`).
  ///
  /// The prefix is the WHOLE identifier `re` and the quote must follow it with
  /// nothing between: `re"^a"` is a literal and `re` alone is an ordinary name
  /// (the same settle, row `a7`, REJECTs `re` used as a value).
  TRegex(String)
  TName(String)
  TPlus
  TMinus
  TStar
  TSlash
  TPercent
  TAssign
  /// `+=` `-=` `*=` `/=` `%=` — compound assignment, one token each, so the
  /// statement parser can desugar `lhs op= rhs` into
  /// `SAssign(lhs, EBin(op, lhs, rhs))`. Before this, `i += 1` lexed as
  /// TPlus then TAssign and the statement parser died on the `=`; that one
  /// shape blocked main.mbt, moonfiles.mbt, pipeline.mbt and their tests.
  TPlusEq
  TMinusEq
  TStarEq
  TSlashEq
  TPercentEq
  TEqEq
  /// `=~` — the REGEX MATCH operator. One token, because `=` and `~` are two
  /// tokens otherwise and the statement reader would read the `=` as an
  /// ASSIGNMENT: `host =~ re"^"` became `host =` followed by a stray `~`, and
  /// the `~` died in the expression reader.
  ///
  /// Its result is a Bool -- settled in `_verify/settle_0494_parse_backlog.ps1`,
  /// row `a3`, with the control `a4` REJECTing the same expression against an Int.
  TEqTilde
  TNe
  TLt
  TLe
  TGt
  TGe
  TAndAnd
  TOrOr
  /// The bitwise operators, one token each: `&` / `^` single-character,
  /// `<<` / `>>` two-character (checked in lex_op's two-char chain, before
  /// the single-char table). Before these existed, `h & 1023` reported
  /// "unexpected character '&'" and marked the whole file partial — the
  /// measured Class F blocker at statecheck.mbt:275. Compound bit
  /// assignment (`&=`, `<<=`) is deliberately NOT modelled: it was not
  /// measured in the corpus, and a wrong token for it would be invented
  /// behavior rather than fidelity.
  TAmp
  TCaret
  TShl
  TShr
  /// A lone `|` — TWO roles, and the second one was missed for a long time.
  ///
  /// The first role is the or-pattern separator inside match arms
  /// (`SAssign(_) | SLet(_) => ...`). Match bodies are skipped whole, so no pattern
  /// grammar is needed; the token exists so the CHARACTER stops reaching lex_op's
  /// unknown-char arm, whose FParse report marked whole files partial on an
  /// or-pattern they could otherwise read.
  ///
  /// The second role is the BITWISE-OR OPERATOR, and it is a real one:
  /// `parse_bitor` consumes `TBar` and builds `EBin(OpBitOr, ...)` (parser.mbt:3134).
  /// This comment used to claim "the parser never sees one", which stopped being true
  /// when that tier was added. The cost of the stale claim was concrete: because `|`
  /// was understood as bitwise-or but was MISSING from `newline_suppressed_after`, an
  /// expression could not continue across a line break after it, and
  /// `input_dispatch_result.mbt` died on `(if self.handled { 1 } else { 0 }) |` with
  /// "unexpected end of line" while `+`, `&` and `||` all continued correctly.
  /// Settled in `_verify/settle_0455_paren_if.ps1`, 20/20 with a positive control.
  TBar
  TBang
  /// `?` — real MoonBit (optional types `T?`, optional parameters `x? : T`),
  /// so it must not be reported by the lexer. This frontend consumes it in the
  /// annotation positions above; anywhere else it reaches the parser.
  TQuestion
  /// `~` — the LABEL sigil, and it has two settled sides (0.4.18, both
  /// confirmed by `moon check` on wzzc-dev/moui 0.1.12):
  ///
  ///   - DECLARATION `f~ : T` declares a parameter that must be supplied BY
  ///     LABEL. The compiler rejects a positional pass with "The labels f~ are
  ///     required by this function, but not supplied."
  ///   - CALL `f(x~)` is the shorthand for `f(x=x)`. The compiler rejects a
  ///     wrong label with "This function has no parameter with label x~."
  ///
  /// Before this existed `~` reached lex_op's unknown-char arm: 60 of the 415
  /// files wzzc-dev/moui could not read reported "unexpected character '~'"
  /// as their FIRST error, and the character occurs in 594 of its .mbt files
  /// — 407 in a `~ :` declaration, 341 in a `~,` argument. It is deliberately
  /// NOT in the expression-terminator list above: `~` never ends a line, since
  /// it is written tight against the name it qualifies.
  TTilde
  /// `..<` — the EXCLUSIVE range operator, one token. A bare `..` stays two
  /// TDots, which is what the toolchain wants: `moon check` REJECTS `a..b` with
  /// "Missing `=` after `..` in range expression" and names both real forms in
  /// its hint.
  TRange
  /// `..<=` or `..=` — the INCLUSIVE range operator. `..<=` is four characters;
  /// `..=` is three. Both are accepted by the toolchain (MEASURED 2026-12-15 on
  /// moon 0.1.20261207: `0..=n` 0 errors, `0..<=n` 0 errors, `0..n` rejected
  /// 3801, `0..=<n` rejected 4108/3002); `..=` is the form moonbit_causalnex
  /// writes (`src/datagen/kernel.mbt:76`, `for j in 0..=i`).
  ///
  /// A separate token rather than another `TRange` because the parser turns it
  /// into the same `ERange` node but says out loud that the INCLUSIVE end is
  /// not analysed. Reusing `TRange` would make the two indistinguishable in the
  /// tree, and the difference between iterating `n` and `n+1` times is not
  /// something to lose silently.
  TRangeIncl
  /// `>..` — the DESCENDING range operator, three characters, one token.
  ///
  /// It is its own token rather than a `TGt` followed by two dots, because the
  /// parser reads `TGt` as a COMPARISON and `a>..b` would die in the comparison
  /// reader with "unexpected token `.`" -- which is the error the corpus file
  /// `async 0.22.4 src/fs/watch_windows.mbt:320` reported.
  ///
  /// There is NO inclusive descending spelling: `n>..=0` is REJECTed by the
  /// toolchain (`_verify/settle_0494_parse_backlog.ps1`, row `d5`), so this
  /// three-character form is the whole of it.
  TRangeDesc
  /// `<|` — the PIPE operator. One token, because two tokens is what the corpus
  /// trips over: `f <| x` lexed as `f`, `<`, `|`, `x` and the parser then reported
  /// the `|` -- "unexpected token `|`", 22 sites, a message that names neither the
  /// operator nor the problem.
  ///
  /// DIRECTIONAL, and measured rather than assumed
  /// (`_verify/settle_0464_pipe_operators.ps1`, 14/14): `f <| x` is `f(x)` and
  /// ACCEPTs, while `x <| f` is REJECT(4101). A single token that accepted both
  /// readings would accept code the toolchain refuses, and one that guessed the
  /// other direction would bind every corpus line backwards.
  TPipeLt
  /// `|>` — the MIRROR of `<|`, and deliberately its own token rather than a flag
  /// on `TPipeLt`. Same settle: `x |> f` ACCEPTs, `f |> x` is REJECT(4101).
  ///
  /// Keeping them distinct is what lets the parser say which reading it took, and
  /// therefore report `unexpected token` honestly when neither applies.
  TPipeGt
  /// `<+` — a StringBuilder/Array APPEND, three characters including the `+`.
  ///
  /// It is NOT "pipe or append", which is what this was assumed to be on the first
  /// pass, and it is NOT String concatenation: `"a" <+ "b"` is REJECT(4015) while
  /// `sb <+ "b"` is ACCEPT. Both readings came from the symbol's shape and both
  /// were wrong; the corpus line `logger <+ "\{k}: \{v}\n"` is a string BUILD.
  TAppendPlus
  TLParen
  TRParen
  TLBrace
  TRBrace
  TLBracket
  TRBracket
  TComma
  TColon
  TArrow
  TDot
  TSemi
  TNewline
  TEOF
}

///|
priv struct Lexer {
  chars : Array[Char]
  mut pos : Int32
  mut line : Int32
  mut col : Int32
  toks : Array[Tok]
  spans : Array[@core.Span]
  reports : Array[@report.Report]
  /// Names referenced by `\{...}` interpolations of the string literal being
  /// lexed RIGHT NOW. Reset per string; handed to that string's `TStr`.
  mut interp_names : Array[String]
  /// 0496 -- The names a LAMBDA inside the CURRENT interpolation binds. A lambda
  /// parameter is a BINDING and not a READ, so a name it binds must not be
  /// resolved against the enclosing frame.
  ///
  /// Reset per INTERPOLATION -- not per string -- because two interpolations of
  /// one string are two scopes: a lambda in the first binds nothing in the
  /// second.
  ///
  /// THE LIMIT, STATED RATHER THAN LEFT: the suppression runs to the END of the
  /// interpolation, so a name that is a lambda parameter in one part of an
  /// interpolation and an enclosing read in ANOTHER part of the SAME
  /// interpolation is not reported. It is not lost in the other direction --
  /// a read BEFORE the lambda is still recorded -- and the corpus has exactly
  /// ONE interpolation with a lambda in it (`moonbitlang/core`
  /// `builtin/autoloc.mbt:83`), so nothing else can be affected.
  mut interp_bound : Array[String]
}

///|
pub fn lex(
  src : String,
) -> (Array[Tok], Array[@core.Span], Array[@report.Report]) {
  let lx = Lexer::{
    chars: [],
    pos: 0,
    line: 1,
    col: 1,
    toks: [],
    spans: [],
    reports: [],
    interp_names: [],
    interp_bound: [],
  }
  for c in src {
    lx.chars.push(c)
  }
  lx.run()
  lx.toks.push(TEOF)
  lx.spans.push(@core.span_at(lx.line, lx.col, 0))
  (lx.toks, lx.spans, lx.reports)
}

///|
fn is_digit(c : Char) -> Bool {
  c >= '0' && c <= '9'
}

///|
fn is_letter(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'
}

///|
/// Newline suppression: after openers,
/// binary operators, assignment and arrows an expression continues across
/// lines; after `}` it does not.
///
/// `TBar` belongs in this set because `|` is the BITWISE-OR operator as well as the
/// or-pattern separator, and the operator reading is the one that reaches the parser
/// (`parse_bitor`, parser.mbt:3134). Its absence was not visible as long as every
/// `|` in the corpus sat on one line: `+`, `&` and `||` were all listed here, so
/// `a +\n b` and `a &\n b` parsed and only `a |\n b` failed. Measured in
/// `_verify/settle_0455_paren_if.ps1`, which also pins that the or-pattern role is
/// unaffected -- suppression drops the `TNewline` TOKEN, `TBar` itself still reaches
/// the stream, and match bodies are skipped whole so no pattern parser can be
/// confused by the missing line break.
///
/// `TAppendPlus` joined the set in 0488, and the settle is what says it belongs here AND what
/// says nothing else does. `_verify/settle_0488_append_nextline.ps1`, 16 rows / 4 controls:
///
///     ACCEPT      sb <+ NEWLINE "x"      <- the corpus shape, at TWO sites
///     REJECT 4139 a NEWLINE + b
///     REJECT 4139 a NEWLINE - b
///     REJECT 4139 a NEWLINE * b
///     REJECT 4139 a NEWLINE == b
///
/// => THE BREAK IS LEGAL *AFTER* THE OPERATOR AND NOT BEFORE IT, and this function looks only at
/// the PRECEDING token -- so listing `TAppendPlus` grants `a +\n b` and leaves `a\n + b` refused.
/// That is why the fix is one line rather than a general "continue across line breaks" rule: this
/// reader's `first_error 3` on `a\n + b` was CORRECT, and a general rule would have made it accept
/// four programs the toolchain rejects. The measured corpus reach is what argued against it.
fn newline_suppressed_after(prev : Tok) -> Bool {
  match prev {
    TPlus
    | TMinus
    | TStar
    | TSlash
    | TPercent
    | TAssign
    | TEqEq
    | TNe
    | TLt
    | TLe
    | TGt
    | TGe
    | TAndAnd
    | TOrOr
    | TAmp
    | TCaret
    | TShl
    | TShr
    | TBar
    | TBang
    | TComma
    | TColon
    | TArrow
    | TDot
    | TRange
    | TLParen
    | TLBracket
    | TLBrace
    | TAppendPlus
    | TSemi => true
    _ => false
  }
}

///|
/// A newline directly before a closing `)` or `]` is not a statement
/// separator — it is the tail of a multi-line parenthesised expression or
/// list (`(\n  a == 1 ||\n  a == 2\n)`). The lexer scans past whitespace and
/// line comments from the newline; when the first significant character
/// closes a group, the newline is dropped. Without this the analyzer's own
/// moonfiles.mbt died at the newline before the `)` of its
/// prev_is_cmp group, and every call/list written one-argument-per-line
/// with the closer on its own line would die the same way. A `)`/`]` can
/// only ever close the group the current expression is inside, so no
/// well-formed statement boundary is lost to this suppression.
fn closer_ahead(chars : Array[Char], start : Int32) -> Bool {
  let n = chars.length()
  let mut i = start
  let mut scanning = true
  while scanning {
    while i < n &&
          (
            chars[i] == ' ' ||
            chars[i] == '\t' ||
            chars[i] == '\r' ||
            chars[i] == '\n'
          ) {
      i += 1
    }
    if i + 1 < n && chars[i] == '/' && chars[i + 1] == '/' {
      while i < n && chars[i] != '\n' {
        i += 1
      }
    } else {
      scanning = false
    }
  }
  i < n && (chars[i] == ')' || chars[i] == ']')
}

///|
fn Lexer::emit(
  self : Lexer,
  t : Tok,
  line : Int32,
  col : Int32,
  len : Int32,
) -> Unit {
  self.toks.push(t)
  self.spans.push(@core.span_at(line, col, len))
}

///|
fn Lexer::run(self : Lexer) -> Unit {
  let mut last : Tok = TSemi
  while self.pos < self.chars.length() {
    let c = self.chars[self.pos]
    // 0479 -- U+FEFF, the BYTE-ORDER MARK, is skipped here beside the other characters that
    // separate tokens. It reached `lex_op`'s catch-all before and came back as "unexpected
    // character '<U+FEFF>'", refusing a file the toolchain accepts.
    //
    // This is NOT a "strip a three-byte preamble" change, and the settle row that decided it
    // is S4. `moon check` ACCEPTS a mark at offset 0, before a declaration, before a `///|`,
    // on an empty file, and -- the discriminator -- MIDFILE, where `1 <mark> + 2` is simply
    // `1 + 2`. A preamble-only fix would have passed the corpus file and failed the corpus
    // it was written for. A sweep of every `.mbt` under `.repos` finds exactly one file that
    // starts with one, `riantr/moonbit_labeler/0.2.13/app_moui/labeler_ui_test.mbt`, and a
    // refusal of valid code is never coverage and always wrong -- one file is a reason to fix
    // it rather than to skip it.
    //
    // STRING CONTENTS ARE UNAFFECTED, and not by luck: `run` dispatches to `lex_string` when
    // it sees `"`, and that reader consumes the whole literal, so a mark inside one is never
    // offered to this branch. S5 is satisfied by where the skip lives rather than by a second
    // guard, and a second guard would be a way to change a string's value by accident.
    if c == ' ' || c == '\t' || c == '\r' || c == '\u{FEFF}' {
      self.pos += 1
      self.col += 1
      continue
    }
    if c == '/' &&
      self.pos + 1 < self.chars.length() &&
      self.chars[self.pos + 1] == '/' {
      while self.pos < self.chars.length() && self.chars[self.pos] != '\n' {
        self.pos += 1
        self.col += 1
      }
      continue
    }
    if c == '\n' {
      self.pos += 1
      self.line += 1
      self.col = 1
      if !newline_suppressed_after(last) && !closer_ahead(self.chars, self.pos) {
        self.emit(TNewline, self.line - 1, 1, 1)
        last = TNewline
      }
      continue
    }
    if is_digit(c) {
      last = self.lex_number()
      continue
    }
    if c == '"' {
      last = self.lex_string()
      continue
    }
    if c == '\'' {
      // A character literal, lexed to a TStr. Before this branch existed the
      // quote fell to lex_op's catch-all, which reported "unexpected character"
      // and emitted TBang — so every file containing `'\n'` stopped there.
      last = self.lex_char(false)
      continue
    }
    if c == '#' &&
      self.pos + 1 < self.chars.length() &&
      self.chars[self.pos + 1] == '|' {
      // A `#| ... #|` block string is a STRING LITERAL, not code. Without this
      // branch its contents were lexed as ordinary tokens, so a bare `%` inside
      // prose became a binary operator with no right operand, and the compiler's
      // own divide-by-zero guard in Interp.binop panicked — killing the whole
      // scan. Found by reducing a real crash in moonbitlang/async's test files.
      last = self.lex_block_string()
      continue
    }
    if c == '$' &&
      self.pos + 1 < self.chars.length() &&
      self.chars[self.pos + 1] == '|' {
      // A `$|...` template string is a STRING LITERAL, not code, and it is a
      // GENERAL one -- settled in `_verify/settle_0488_append_nextline.ps1` that `let x = $|<a>`
      // and `a + $|<b>` both ACCEPT, so this is not a slot only `<+` can fill. Without this
      // branch the `$` fell to lex_op's catch-all and reported "unexpected character", which is
      // what made moonbitlang/async `examples/http_file_server/main.mbt` read ZERO lines.
      last = self.lex_template_string()
      continue
    }
    // An attribute (`#cfg(...)`, `#borrow(...)`, `#[derive(...)]`, `#deprecated`).
    // Not a block string: `#` is only a block-string opener when `|` follows it.
    if c == '#' && self.pos + 1 < self.chars.length() {
      let nx = self.chars[self.pos + 1]
      if nx == '[' || is_letter(nx) {
        self.lex_attribute()
        continue
      }
    }
    // A byte literal `b"\x00"` / `b'\x00'`. Real MoonBit, and 878 of the
    // double-quoted form appear in wzzc-dev/moui 0.1.12 across 134 files. Without
    // this branch the `b` lexed as an identifier and the string after it became a
    // second atom, so the pair hit `parse_atom`'s catch-all and ended the file at
    // `views/date_picker_control.mbt:40` (`if bytes == b"\x00"`).
    //
    // 0459 -- the SINGLE-QUOTED form is a different construct, not a spelling of
    // this one: `b"\x00"` is a `Bytes` string while `b'\x00'` is a single `Byte`
    // (settled, `_verify/settle_0459_literal_escapes.ps1`: `b'\x00'` accepts
    // against a `-> Byte` annotation and `b'ab'` is REJECT(3001)). 58 files write
    // the single-quoted form and every one of them stopped at
    // "character literal must hold exactly one character", because `b` lexed as
    // a name and `'\x00'` then became a character literal four characters long.
    //
    // So the two forms take DIFFERENT readers: `lex_string` for the double-quoted
    // Bytes, and `lex_char` for the single-quoted Byte -- which is exactly the
    // reader whose length check rejects `b'ab'` the way the toolchain does.
    //
    // The test is the character AFTER the `b`, so an identifier that merely
    // starts with `b` — `box`, `b2` — still lexes as one name.
    if c == 'b' &&
      self.pos + 1 < self.chars.length() &&
      (self.chars[self.pos + 1] == '"' || self.chars[self.pos + 1] == '\'') {
      let quoted = self.chars[self.pos + 1] == '"'
      self.pos += 1
      self.col += 1
      if quoted {
        last = self.lex_string()
      } else {
        last = self.lex_char(true)
      }
      continue
    }
    if is_letter(c) || c == '@' {
      // '@' starts a package alias token ("@q") so `.mbtx` import blocks lex
      let (t, l, cl, len) = self.lex_name()
      // THE REGEX LITERAL, `re"..."`. The prefix is the WHOLE identifier `re`,
      // so `re` on its own stays an ordinary name -- the toolchain REJECTs it
      // used as a value (`_verify/settle_0494_parse_backlog.ps1`, row `a7`) --
      // and the quote must follow it with nothing between.
      if t == TName("re") &&
        self.pos < self.chars.length() &&
        self.chars[self.pos] == '"' {
        last = self.lex_regex(l, cl)
        continue
      }
      last = t
      self.emit(t, l, cl, len)
      continue
    }
    last = self.lex_op()
  }
}

///|
/// An attribute: `#cfg(target="native")`, `#borrow(a, b)`, `#[derive(Eq)]`, a
/// bare `#deprecated`, or several in a row. Consumed whole, no token emitted.
///
/// Discarded rather than parsed because an attribute decides what the
/// toolchain COMPILES, not what the code inside means, and every declaration
/// form an attribute can precede is one this frontend skips anyway. The one
/// fidelity cost is real and worth stating: `#cfg` can hide a declaration from
/// the build for a given target, and dropping the attribute means that
/// declaration is still analyzed. Recorded here rather than papered over.
fn Lexer::lex_attribute(self : Lexer) -> Unit {
  let n = self.chars.length()
  // `#`
  self.pos += 1
  self.col += 1
  // the attribute name, when it is not `#[...]`
  while self.pos < n &&
        (is_letter(self.chars[self.pos]) || is_digit(self.chars[self.pos])) {
    self.pos += 1
    self.col += 1
  }
  // then any number of `[...]` / `(...)` argument groups, in either order
  while self.pos < n {
    let open = self.chars[self.pos]
    if open != '[' && open != '(' {
      break
    }
    let close = if open == '[' { ']' } else { ')' }
    let mut depth = 0
    while self.pos < n {
      let c = self.chars[self.pos]
      if c == '\n' {
        self.line += 1
        self.col = 1
      } else {
        self.col += 1
      }
      self.pos += 1
      if c == open {
        depth += 1
      } else if c == close {
        depth -= 1
        if depth <= 0 {
          break
        }
      }
    }
  }
}

///|
/// The largest integer literal this analyzer will give a VALUE to.
///
/// Fixed on purpose rather than taken from the target's `Int`: `Int` is 32-bit
/// on wasm and 64-bit on js/native, so a bound derived from it would make the
/// same source analyse differently on different backends, and this tool's
/// findings are consumed by a program that compares them. A literal past this
/// bound still lexes, still parses and still types as an integer — it just
/// carries no value, which is what stops `const_eval` from folding a dead
/// branch on a number it could not read. See `TBigInt`.
let lit_max : Int32 = 2147483647

///|
/// `acc * base + d`, or `ok = false` rather than a wrapped answer.
///
/// The overflow check happens BEFORE the arithmetic, so nothing is ever
/// computed in the first place. That matters because `Int` is 32-bit on wasm:
/// a plain `acc * 16 + 15` on `0xFFFFFFFF` would trap the whole scan instead of
/// degrading to "no value".
fn lit_step(acc : Int32, base : Int32, d : Int32) -> (Int32, Bool) {
  if acc > (lit_max - d) / base {
    (-1, false)
  } else {
    (acc * base + d, true)
  }
}

///|
/// Digit value for a base, or -1 when the character is not a digit of it.
fn digit_value(c : Char, base : Int32) -> Int32 {
  let mut v = -1
  let ci = c.to_int()
  if is_digit(c) {
    v = ci - '0'.to_int()
  } else if c >= 'a' && c <= 'f' {
    v = ci - 'a'.to_int() + 10
  } else if c >= 'A' && c <= 'F' {
    v = ci - 'A'.to_int() + 10
  }
  if v >= base {
    -1
  } else {
    v
  }
}

///|
/// One integer literal: an optional `0x` / `0b` / `0o` base prefix, digits with
/// optional `_` separators, and an optional `L` / `U` / `UL` suffix.
///
/// Which forms exist is measured, not assumed — each was compiled by this
/// toolchain before being written here:
///
///     0xFF   0x8000_0000   0b1010   0o17   1_000_000   0x1000L   1U   0xffffffffUL   all compile
///     1U as UInt64                                                                          does not
///
/// Before this, `0x7FF8...UL` lexed as the number `0` followed by the names
/// `x7FF8`, `000` and `L`, and each of those names was then reported as an
/// unbound binding. That is how 54 of the 55 false positives a scan of
/// moonbitlang/core gained from teaching the parser method calls came to exist:
/// the parse had moved past them and they were suddenly visible.
fn Lexer::lex_number(self : Lexer) -> Tok {
  let l = self.line
  let c0 = self.col
  let start = self.pos
  let n = self.chars.length()
  // Consume a base prefix only when a digit OF THAT BASE follows it. Without
  // that lookahead `0` followed by a variable named `x` would be read as a hex
  // literal and the variable would vanish.
  let mut base = 10
  let mut digits_from = self.pos
  if self.pos + 1 < n && self.chars[self.pos] == '0' {
    let p = self.chars[self.pos + 1]
    let b = if p == 'x' || p == 'X' {
      16
    } else if p == 'b' || p == 'B' {
      2
    } else if p == 'o' || p == 'O' {
      8
    } else {
      0
    }
    if b > 0 &&
      self.pos + 2 < n &&
      digit_value(self.chars[self.pos + 2], b) >= 0 {
      base = b
      digits_from = self.pos + 2
    }
  }
  self.pos = digits_from
  let mut value = 0
  let mut exact = true
  let mut any = false
  while self.pos < n {
    let c = self.chars[self.pos]
    if c == '_' {
      // A separator, not a digit. `0x_FF` is a leading separator and is
      // harmless; what it must never be is a reason to stop consuming.
      self.pos += 1
      self.col += 1
      continue
    }
    let d = digit_value(c, base)
    if d < 0 {
      break
    }
    any = true
    if exact {
      let (v, ok) = lit_step(value, base, d)
      if ok {
        value = v
      } else {
        exact = false
      }
    }
    self.pos += 1
    self.col += 1
  }
  // A fractional part makes this a float, and a float literal has no base.
  // Checked only when digits were actually consumed, so `0.foo` is not read as
  // a float.
  let mut is_float = false
  // A HEX FLOAT: `0x1.0p54`, `0x1.8`, `0x1.0p-1022`. It is read HERE, as ONE
  // literal, and that is the whole fix: without it `0x1.0p54` was read as the
  // integer `0x1`, then a field access, then the identifier `p54` -- and the
  // analyzer reported that identifier as an undefined name.
  //
  // MEASURED against the toolchain (moon 0.1.20261104, 940aa18), one form per
  // package, each value printed by the compiler itself:
  //
  //   0x1.0p54             ACCEPTS   18014398509481984      (= 2^54)
  //   0x1.8p0              ACCEPTS   1.5
  //   0x1.0p-2             ACCEPTS   0.25
  //   0x0.8p1              ACCEPTS   1
  //   0x1.0p+0             ACCEPTS   1
  //   0x1.71547652b82fep+0 ACCEPTS   1.4426950408889634
  //   0x1.0p1023           ACCEPTS   8.98846567431158e+307
  //   0x1.0p-1022          ACCEPTS   2.2250738585072014e-308
  //   0x1.8                ACCEPTS   1.5     <- the `p` exponent is OPTIONAL
  //   0x1p3                REJECTS   "Parse error, unexpected token id
  //                                      (lowercase start)"
  //
  // THE LAST ROW IS THE BOUNDARY, and it is the toolchain that draws it: the
  // FRACTION is what makes a hex literal a float, and the `p` exponent may
  // follow it. `0x1p3` is neither a float nor an integer -- it is a parse
  // error -- so the analyzer reads it as the integer `0x1` and the name `p3`,
  // which is honest: the file does not compile.
  //
  // The fraction is read only when a HEX DIGIT follows the `.`, so `0xFF.` and
  // `0x1.to_string()` keep their field access, and only when the literal
  // really is a hex one -- `base == 16` and digits were consumed.
  let mut is_hex_float = false
  if base == 16 &&
    any &&
    self.pos + 1 < n &&
    self.chars[self.pos] == '.' &&
    digit_value(self.chars[self.pos + 1], 16) >= 0 {
    is_hex_float = true
    is_float = true
    self.pos += 1
    self.col += 1
    while self.pos < n &&
          (
            digit_value(self.chars[self.pos], 16) >= 0 ||
            self.chars[self.pos] == '_'
          ) {
      self.pos += 1
      self.col += 1
    }
    // THE `p` EXPONENT, in DECIMAL digits with an optional sign. It belongs to
    // the literal, so it is consumed with it -- and only when digits actually
    // follow the sign, so a `p` that is not an exponent is left alone.
    if self.pos < n &&
      (self.chars[self.pos] == 'p' || self.chars[self.pos] == 'P') {
      let mut probe = self.pos + 1
      if probe < n && (self.chars[probe] == '+' || self.chars[probe] == '-') {
        probe += 1
      }
      let digits_at = probe
      while probe < n && is_digit(self.chars[probe]) {
        probe += 1
      }
      if probe > digits_at {
        self.col += probe - self.pos
        self.pos = probe
      }
    }
  }
  if any && base == 10 && self.pos < n && self.chars[self.pos] == '.' {
    let mut probe = self.pos + 1
    while probe < n && is_digit(self.chars[probe]) {
      probe += 1
    }
    // `1.to_string()` — a `.` that is NOT followed by a digit is field access,
    // not a decimal point.
    if probe > self.pos + 1 {
      is_float = true
      self.pos += 1
      self.col += 1
      while self.pos < n &&
            (is_digit(self.chars[self.pos]) || self.chars[self.pos] == '_') {
        self.pos += 1
        self.col += 1
      }
    }
  }
  // The exponent, which belongs to the literal for VALUES. It is only claimed
  // when digits actually follow the (optional) sign, because `1.0echo` is the
  // float `1.0` followed by the name `echo` — swallowing the `e` there would
  // invent a number the source does not contain. `1.0e-12` and `2e8` are
  // numbers; `x.e` never reaches here because the `.` was field access.
  if self.pos < n &&
    (self.chars[self.pos] == 'e' || self.chars[self.pos] == 'E') {
    let mut probe = self.pos + 1
    if probe < n && (self.chars[probe] == '+' || self.chars[probe] == '-') {
      probe += 1
    }
    let digits_at = probe
    while probe < n && is_digit(self.chars[probe]) {
      probe += 1
    }
    if probe > digits_at {
      is_float = true
      // Advance the column by exactly what was consumed, so a diagnostic after
      // the literal still points at the right character.
      self.col += probe - self.pos
      self.pos = probe
    }
  }
  // `0.0F` is a float32 literal. Only meaningful once the literal IS a float:
  // `7F` is a parse error in MoonBit (verified), so the suffix must not be
  // accepted on a bare integer, or `7F` would silently read as the number 7.
  if is_float && self.pos < n && self.chars[self.pos] == 'F' {
    self.pos += 1
    self.col += 1
  }
  // The slice bound is `self.pos`, NOT a bound captured before the fraction was
  // consumed. Slicing to the integer part alone made every float literal fold
  // to its truncated whole number (`1.5` -> 1, `0.25` -> 0), which is invisible
  // unless a test reads the VALUE rather than the token kind.
  let text = self.slice(start, self.pos)
  let len = self.pos - start
  if is_float {
    // A HEX FLOAT is valued by its own reader, because its mantissa is a hex
    // integer and its exponent is decimal: `parse_double` would read `0x1.8` as
    // the decimal `0` with an `x1.8` tail.
    let f = if is_hex_float {
      parse_hex_double(text)
    } else {
      parse_double(text)
    }
    self.emit(TFloat(f), l, c0, len)
    TFloat(f)
  } else {
    // The suffix, only when the literal actually had digits. `L` is Int64,
    // `U` is UInt and `UL` is UInt64; the order matters because `UL` starts
    // with `U`.
    let mut suffixed = false
    if any && self.pos < n {
      let c = self.chars[self.pos]
      if c == 'U' {
        suffixed = true
        self.pos += 1
        self.col += 1
        if self.pos < n && self.chars[self.pos] == 'L' {
          self.pos += 1
          self.col += 1
        }
      } else if c == 'L' {
        suffixed = true
        self.pos += 1
        self.col += 1
      }
    }
    let total = self.pos - start
    if !exact || suffixed {
      // No value: either it did not fit, or it is a wider type this analyzer
      // does not model. `const_eval` sees TBigInt and refuses to fold, and the
      // type lens treats it as TUnknown so it never claims a mismatch it
      // cannot justify.
      self.emit(TBigInt, l, c0, total)
      TBigInt
    } else {
      self.emit(TInt(value), l, c0, total)
      TInt(value)
    }
  }
}

///|
fn Lexer::slice(self : Lexer, from : Int32, to : Int32) -> String {
  let buf = StringBuilder()
  let mut i = from
  while i < to {
    buf.write_char(self.chars[i])
    i += 1
  }
  buf.to_string()
}

///|
fn Lexer::lex_string(self : Lexer) -> Tok {
  let l = self.line
  let c0 = self.col
  self.pos += 1
  self.col += 1
  let buf = StringBuilder()
  // Names referenced by this literal's `\{...}` interpolations, collected by
  // copy_interp below. Reset here so a previous string's names cannot leak
  // into this one.
  self.interp_names = []
  while self.pos < self.chars.length() && self.chars[self.pos] != '"' {
    let c = self.chars[self.pos]
    if c == '\\' && self.pos + 1 < self.chars.length() {
      self.pos += 1
      self.col += 1
      let e = self.chars[self.pos]
      if e == '{' {
        // `\{expr}` — string interpolation. The body is consumed whole by
        // copy_interp, which counts brace depth and hands nested string /
        // character literals to their own whole-token copiers. That is what
        // stops a `"` INSIDE the interpolation (a `.join(" ")` argument —
        // the measured Class B deaths at sa/main.mbt:225 and
        // interp/interp.mbt:244) from ending the OUTER string early: the
        // old loop saw that quote as the closer and fed the rest of the
        // line to the token stream as code. The payload shape for the
        // simple form is unchanged: `\{x}` copies through as `{x}`,
        // exactly what the old escape-mapping loop produced.
        self.copy_interp(buf)
        continue
      }
      buf.write_char(
        match e {
          'n' => '\n'
          't' => '\t'
          'r' => '\r'
          other => other
        },
      )
    } else {
      buf.write_char(c)
    }
    self.pos += 1
    self.col += 1
  }
  if self.pos < self.chars.length() {
    self.pos += 1
    self.col += 1
  } else {
    self.reports.push(@report.Report::{
      family: @core.FParse,
      lenses: [@core.LStructural],
      message: "unterminated string literal",
      span: @core.span_at(l, c0, 1),
      vst: [],
    })
  }
  let s = buf.to_string()
  let names = self.interp_names
  self.interp_names = []
  self.emit(TStr(s, names), l, c0, self.col - c0)
  TStr(s, names)
}

///|
/// A REGEX LITERAL, `re"..."`. 0494.
///
/// The body is read RAW -- no escape table and no interpolation -- because a
/// regex body is not a MoonBit string: the escape meanings belong to the
/// string lexer, and a second table here would be claiming VALUES the analyzer
/// does not have. The one thing that IS handled is the escaped quote, so that
/// `\"` cannot end the literal early; the backslash and the character after it
/// are both carried.
///
/// The literal also STOPS at a newline, like a string: a regex that ran to the
/// end of the file would swallow every file after it, and "unterminated" is a
/// report the reader can make honestly.
///
/// The pattern TEXT is carried, not analysed. The lenses treat the literal as a
/// leaf of unknown type, because this model has no Regex type -- and the
/// honest answer for a type it cannot name is "unknown", not "String".
fn Lexer::lex_regex(self : Lexer, start_line : Int32, start_col : Int32) -> Tok {
  self.pos += 1 // the opening quote
  self.col += 1
  let buf = StringBuilder()
  let mut terminated = false
  while self.pos < self.chars.length() {
    let c = self.chars[self.pos]
    if c == '\\' && self.pos + 1 < self.chars.length() {
      buf.write_char(c)
      buf.write_char(self.chars[self.pos + 1])
      self.pos += 2
      self.col += 2
      continue
    }
    if c == '"' {
      self.pos += 1
      self.col += 1
      terminated = true
      break
    }
    if c == '\n' {
      break
    }
    buf.write_char(c)
    self.pos += 1
    self.col += 1
  }
  if !terminated {
    self.reports.push(@report.Report::{
      family: @core.FParse,
      lenses: [@core.LStructural],
      message: "unterminated regex literal",
      span: @core.span_at(start_line, start_col, 1),
      vst: [],
    })
  }
  let s = buf.to_string()
  self.emit(TRegex(s), start_line, start_col, self.col - start_col)
  TRegex(s)
}

///|
/// A TEMPLATE STRING, `$|...`, lexed as `TStr`. 0488.
///
/// Settled in `_verify/settle_0488_append_nextline.ps1` (16 rows / 4 controls, GATE OK) to be a
/// GENERAL EXPRESSION rather than a slot only `<+` can fill:
///
///     ACCEPT      let x = $|<a>             <- bare, so it belongs to the expression grammar
///     ACCEPT      a + $|<b>                 <- and is an operand of an ordinary operator too
///     ACCEPT      sb <+ $|<h1>\{name}</h1>   <- and it is the operand `<+` asks for
///     ACCEPT      sb <+ $|                  <- empty is legal
///     REJECT 3002 let x = $| NEWLINE <a> NEWLINE $|</a>   <- ONE interpolant does NOT span lines
///
/// That last row is why this stops at the newline: the corpus writes SEVERAL one-line `$|` lines
/// joined by a single `<+`, so a multi-line reading would swallow the rest of the file.
///
/// THE BODY IS COPIED RAW, and only `\{` is treated structurally. Every other character --
/// including a backslash that does not open an interpolation -- is content. Nothing here
/// interprets `\n` or any other escape, because that was NOT settled, and inventing an escape
/// table is how a reader starts claiming string VALUES it cannot justify. The one thing that IS
/// claimed is the same thing `lex_string` claims: the names referenced inside `\{...}`, as READS.
fn Lexer::lex_template_string(self : Lexer) -> Tok {
  let l = self.line
  let c0 = self.col
  // Step past the opening `$|`, which is NOT part of the payload.
  self.pos += 2
  self.col += 2
  let buf = StringBuilder()
  self.interp_names = []
  while self.pos < self.chars.length() {
    let c = self.chars[self.pos]
    if c == '\n' {
      // Leave it for run(): it still has to advance the line, and it separates this
      // statement from the next one. An UNTERMINATED `$|` is therefore not a report here --
      // an empty one is legal (settle row C4), so there is no "missing closer" to complain about.
      break
    }
    if c == '\\' &&
      self.pos + 1 < self.chars.length() &&
      self.chars[self.pos + 1] == '{' {
      // Same contract as `lex_string`: step onto the `{` and hand it to copy_interp, which
      // returns just past the matching `}`. The `continue` is load-bearing -- it skips this
      // loop's own `pos += 1`, which would otherwise step one character past the body.
      self.pos += 1
      self.col += 1
      self.copy_interp(buf)
      continue
    }
    buf.write_char(c)
    self.pos += 1
    self.col += 1
  }
  let s = buf.to_string()
  let names = self.interp_names
  self.interp_names = []
  self.emit(TStr(s, names), l, c0, self.col - c0)
  TStr(s, names)
}

///|
/// Consume one `\{ ... }` interpolation body, copying it RAW into the string
/// payload. Called with `pos` ON the opening `{`; returns with `pos` just
/// past the matching `}`, which the caller's own loop consumes from there.
/// Depth counting treats every `{`/`}` at interpolation level as a brace —
/// including the `{` of a nested `\{` — while a `"` or `'` hands off to
/// copy_nested_string / copy_nested_char, so the quotes and braces INSIDE a
/// nested literal are string content, not structure, and never touch the
/// depth counter. EOF falls out of the loop; the OUTER string's own
/// unterminated report covers it.
///
/// Every identifier at interpolation level is recorded in `interp_names` as a
/// READ (see `TStr`). Only the outermost level is scanned: a nested `\{...}`
/// belongs to the nested string literal, which records its own names — and
/// that nested literal is not emitted as a token, so its names would
/// otherwise be lost entirely. Members after a `.` are not bindings and are
/// skipped by the same rule the expression walker uses, so `\{m.length()}`
/// records `m` and not `length`.
///
/// This is a name-level read, not a parse: the body is never modelled as an
/// expression, so `\{a + b}` records both names and makes no claim about the
/// addition.

///|
fn Lexer::copy_interp(self : Lexer, buf : StringBuilder) -> Unit {
  let mut depth = 0
  // 0496 -- THE INTERPOLATION'S OWN LAMBDA BINDINGS. Reset HERE, per
  // interpolation, because two interpolations of one string are two scopes.
  self.interp_bound = []
  // The identifier being read at this level, if any. Names are recorded when
  // the identifier ENDS, which is what keeps `m.length` from being recorded
  // as one name `mlength` — and, separately, keeps `length` from being
  // recorded at all, since a member of a path is not a binding.
  let mut cur = ""
  // True when the identifier currently being read directly follows a `.`.
  let mut cur_is_member = false
  // True when the identifier currently being read IS the import alias -- the
  // name right after an `@`.
  //
  // 0565. THIS IS A PER-IDENTIFIER FLAG, AND IT WAS NOT. The alias flag used to
  // BE the `after_at` flag, and `after_at` was set when an `@` was seen and
  // NEVER CLEARED -- so every identifier after the alias in the same
  // interpolation was flushed with "this is an alias" and DROPPED.
  //
  // MEASURED, moonbitlang/async 0.22.4
  // `examples/udp_ping_pong/main.mbt:65`:
  //
  //     let msg = buf.unsafe_reinterpret_as_bytes()[0:n]
  //     println("client \{id} received: \{@utf8.decode(msg)}")
  //
  // The read of `msg` inside the interpolation was LOST -- `@utf8` is the alias
  // and `msg` is an ordinary argument -- so the name looked unread, and TWO
  // families said so: `UnusedLocal` on the declaration ("assigned but may not
  // be used"), and, once 0565 taught the dead-store family about declarations,
  // `DeadStore` on the same line. The flag is now taken by the identifier it
  // belongs to: the alias is dropped and the argument is not.
  let mut cur_is_alias = false
  // True immediately after a `.`, before the member name starts.
  let mut after_dot = false
  // True immediately after an `@`, before the alias name starts.
  let mut after_at = false
  // 0665 -- A HYPHENATED IMPORT ALIAS: `@source-file`, `@query-engine`.
  // MoonBit's package names are kebab-case, and so are the aliases the corpus
  // imports them under, so a `-` INSIDE an alias is part of the name and not
  // an operator. Before this, the scanner stopped the alias at the `-`,
  // flushed `source` as the alias (dropped, correctly) and then recorded
  // `file` as an ordinary NAME -- `no visible binding for 'file'`, eight
  // times on the WorkBuddy corpus
  // (`moonbit_KuiwanCodeSecurity` `sast-mbt/libs/orchestrator/scan.mbt`
  // 100, 173, 274, 525, 539 and `sast-mbt/tests/integration/pipeline.mbt` 31).
  //
  // The control is the shape next door: `@sourcefile.sha256_hex(..)` -- no
  // hyphen -- produced NO finding before this and produces none now.
  while self.pos < self.chars.length() {
    let c = self.chars[self.pos]
    buf.write_char(c)
    self.pos += 1
    self.col += 1
    if c == '{' {
      depth += 1
    } else if c == '}' {
      depth -= 1
      if depth == 0 {
        // 0670 -- THE LOOKAHEAD MUST NOT LEAVE THE INTERPOLATION.  The flush
        // happens with the cursor ON the closing brace, so the lookaheads see
        // the brace and stop -- the characters after it are string content.
        // See `flush_interp_name_at`.
        self.flush_interp_name_at(
          cur,
          cur_is_member,
          cur_is_alias,
          self.pos - 1,
        )
        return
      }
    } else if c == '"' {
      // 0670 -- THE SAME BOUNDARY, AT A NESTED LITERAL.  The cursor is past
      // the opening quote, and the nested literal's characters are content.
      self.flush_interp_name_at(cur, cur_is_member, cur_is_alias, self.pos - 1)
      cur = ""
      self.copy_nested_string(buf)
    } else if c == '\'' {
      // 0670 -- AND AT A NESTED CHARACTER LITERAL.
      self.flush_interp_name_at(cur, cur_is_member, cur_is_alias, self.pos - 1)
      cur = ""
      self.copy_nested_char(buf)
    } else if c == '@' {
      // An `@`-prefixed name is an IMPORT ALIAS, not a binding in this file —
      // `@core`, `@sm`, `@multi`. The walker already refuses to resolve those
      // (`!name.has_prefix("@")`), but that guard cannot help here: `@` is not
      // an identifier character, so without this branch the scan records the
      // alias WITHOUT its `@` and the guard sees an ordinary bare name.
      // Measured on riantr/pyroduct 0.1.29: 6 `no visible binding for 'sm'` /
      // `'multi'` findings on `\{@sm.all_states()}`, manufactured by the
      // interpolation support itself.
      self.flush_interp_name(cur, cur_is_member, cur_is_alias)
      cur = ""
      after_at = true
    } else if c == ':' &&
      self.pos < self.chars.length() &&
      self.chars[self.pos] == ':' {
      // 0665 -- A QUALIFIED PATH: `String::repeat`, `@pkg::member`. The head
      // is a TYPE or a PACKAGE and the tail is a member of it; NEITHER is a
      // binding in this file, so neither is recorded.
      //
      // Before this, the generic `else` flushed `String` as an ordinary name
      // and then recorded `repeat` as another one -- `no visible binding for
      // 'repeat'` on `moonbit_SymantecDLP` `detectors.mbt:105`
      // (`"\{head}\{String::repeat("*", len - keep * 2)}\{tail}"`), on code
      // `moon check` accepts.
      self.flush_interp_name(cur, true, cur_is_alias)
      cur = ""
      cur_is_member = false
      // The second `:` has not been written yet -- the loop wrote the first.
      buf.write_char(self.chars[self.pos])
      self.pos += 1
      self.col += 1
      after_dot = true
    } else if is_digit(c) && cur == "" {
      // 0665 -- A NUMBER IS A LITERAL, AND A HEX LITERAL'S TAIL IS NOT A NAME.
      // `0x1FFF` was read as the number `0` followed by the identifier
      // `x1FFF`, and the identifier was recorded -- `no visible binding for
      // 'x1FFF'` on `moonbit_WireShark` `src/decode/link.mbt:286,291`
      // (`"offset=\{frag & 0x1FFF}"`), on code `moon check` accepts.
      //
      // The control is the same line with a decimal: `\{n & 8191}` produced NO
      // finding before this and produces none now.
      self.flush_interp_name(cur, cur_is_member, cur_is_alias)
      cur = ""
      if c == '0' &&
        self.pos < self.chars.length() &&
        (self.chars[self.pos] == 'x' || self.chars[self.pos] == 'X') &&
        self.pos + 1 < self.chars.length() &&
        hex_value(self.chars[self.pos + 1]) >= 0 {
        // The `0` is already written; the `x` and the hex digits follow.
        buf.write_char(self.chars[self.pos])
        self.pos += 1
        self.col += 1
        while self.pos < self.chars.length() &&
              hex_value(self.chars[self.pos]) >= 0 {
          buf.write_char(self.chars[self.pos])
          self.pos += 1
          self.col += 1
        }
      }
    } else if is_ident_char(c) && !(is_digit(c) && cur == "") {
      // A number is a literal, never a binding: an identifier may CONTINUE
      // with a digit (`xs0`) but cannot START with one. This was written the
      // other way first, and the next self-scan reported
      // `no visible binding for '1'` and `'no visible binding for '10''` on
      // `\{i + 1}` and `\{pct / 10}` in this repo's own source — a fix for
      // false positives that manufactured two of its own. Only the rescan
      // over real code found them.
      if cur == "" {
        cur_is_member = after_dot
        after_dot = false
        // 0565. THE ALIAS FLAG BELONGS TO THIS IDENTIFIER AND NOT TO THE REST
        // OF THE INTERPOLATION: it is taken here, and `after_at` is cleared, so
        // the name AFTER the alias is an ordinary name again.
        cur_is_alias = after_at
        after_at = false
      }
      cur = cur + Char::to_string(c)
    } else if c == '.' {
      // `a.b.c`: `a` is the binding and every later head is a member, so
      // flush the identifier that just ended with ITS OWN member flag —
      // `a` records, `b` does not — then mark the next one as a member.
      self.flush_interp_name(cur, cur_is_member, cur_is_alias)
      cur = ""
      cur_is_member = false
      after_dot = true
    } else if c == '=' &&
      self.pos < self.chars.length() &&
      self.chars[self.pos] == '>' {
      // 0496 -- A LAMBDA HEAD IS A BINDING, NOT A READ. `sb => ...` inside an
      // interpolation BINDS `sb`; it does not read it, and the name is not a
      // binding of the ENCLOSING frame either -- which is why resolving it
      // against that frame reported `no visible binding for 'sb'` on code
      // `moon check` accepts.
      //
      // MEASURED, moonbitlang/core `builtin/autoloc.mbt:83`:
      //
      //     $|{"filename":\{sb => self.filename.escape_to(sb)},...}
      //
      // `sb` is the lambda's own parameter. The finding was WITHHELD for as long
      // as the file stopped at line 74 -- and line 74 is where the `lexmatch` at
      // line 63 used to stop the reader -- so 0496's `lexmatch` fix uncovered it.
      // The same uncovering the 0488 comment records for `radix`: a real false
      // positive that an inventory of PARTIAL files could not see.
      //
      // THE HEAD IS NOT RECORDED, and the name goes into `interp_bound` so that
      // its USES inside the lambda's body are not recorded either -- a use of a
      // name the lambda itself binds is a read of the lambda's parameter, not
      // of the frame around it.
      if cur != "" && !cur_is_member && !cur_is_alias {
        if !self.interp_bound.contains(cur) {
          self.interp_bound.push(cur)
        }
      }
      cur = ""
    } else if c == '=' &&
      self.pos < self.chars.length() &&
      self.chars[self.pos] != '=' {
      // A LABEL, NOT A READ. 0488. `\{value.to_string(radix=16)}` supplies 16 to the
      // parameter named `radix` -- MoonBit's labelled-argument call syntax, the
      // counterpart of the `protocol~ : Protocol` declaration this same corpus writes
      // at `http/request.mbt:56`. Nothing named `radix` is ever bound there, and the
      // identifier was being flushed by the generic `else` below exactly as if it were.
      //
      // WHAT IT COST: `no visible binding for 'radix'` at moonbitlang/async
      // `src/socket/addr_utils.mbt:291`. That finding sat WITHHELD for as long as the
      // file stopped at line 297 -- findings on a partial file are withheld, not
      // reported -- and became ACTIONABLE the moment 0488 read the file whole. So the
      // inventory hid a real false positive, and shipping the increment without
      // fixing it would have pinned `actionable=1` as though the finding were correct.
      //
      // THE `==` AND `=>` CARVE-OUTS ARE SETTLED, NOT GUESSED --
      // `_verify/settle_0488_append_nextline.ps1` rows F3 and F4: `\{a == b}` must
      // still record both names, and `\{xs.map(x => x + 1).length()}` must still be
      // ACCEPTED by the toolchain. Only a BARE `=` names a label. `self.pos`
      // already points PAST this `=`, so the lookahead sees the character after it.
      //
      // 0496 -- CORRECTION TO THE PHRASE THIS COMMENT USED TO CARRY. It said the
      // F4 shape "must still record `x`". THAT IS NOW WRONG. The sentence was
      // the author's INFERENCE, not the settle's claim: row F4 is an ACCEPT row,
      // so it says the TOOLCHAIN takes the program, and it does not pin the
      // analyzer's name list at all. The settle is unaffected by 0496 and still
      // passes.
      //
      // `x` in `x => x + 1` is a LAMBDA PARAMETER. It is a BINDING, and a use of
      // it is a read of the PARAMETER -- not a read of the frame around the
      // interpolation. 0496 measures the same shape on real corpus code
      // (`moonbitlang/core` `builtin/autoloc.mbt:83`, `$|{"filename":\{sb =>
      // self.filename.escape_to(sb)},...}`), and treating the parameter as a read
      // of the enclosing frame produced `no visible binding for 'sb'` -- a false
      // positive on code `moon check` accepts.
      //
      // SO `x` IS NOT RECORDED, and the `=>` carve-out means "this name is
      // BOUND", not "this name is READ". `\{a == b}` still records both names:
      // `==` is a comparison, and a comparison READS its operands.
      cur = ""
    } else if c == '-' && cur_is_alias && cur != "" {
      // 0665 -- the hyphen of a kebab-case IMPORT ALIAS is part of the name.
      // See the note on `cur_is_alias` above.
      cur = cur + "-"
    } else if cur == "fn" && c == '(' {
      // 0665 -- A LAMBDA WITH EXPLICIT PARAMETERS: `fn(v) { .. }`. The
      // parameters are BINDINGS of the lambda, not reads of the frame around
      // the interpolation, exactly as `sb => ..` is (0496).
      //
      // Before this, `fn` was flushed as a name (dropped, because it is a
      // keyword) and the PARAMETER was recorded as a read -- `no visible
      // binding for 'v'` on `moonbit_StackCanary` `cmd/main/main.mbt:83`
      // (`"last violation: \{g.last_violation().map(fn(v) { v.describe() })"`)
      // and `no visible binding for 'f'` on `moonbit_SymantecDLP`
      // `cmd/degraded/main.mbt:49`
      // (`"detectors fired = \{pdf_findings.map(fn(f) { f.detector_id })"`),
      // on code `moon check` accepts.
      //
      // The control is the other lambda spelling: `xs.map(v => v.to_string())`
      // produced NO finding before this and produces none now.
      self.flush_interp_name(cur, cur_is_member, cur_is_alias)
      cur = ""
      self.collect_lambda_params(buf)
    } else {
      self.flush_interp_name(cur, cur_is_member, cur_is_alias)
      cur = ""
    }
  }
  self.flush_interp_name(cur, cur_is_member, cur_is_alias)
}

///|
/// Is the identifier that was just read the HEAD of a lambda? `sb => ...` BINDS
/// `sb`; it does not read it.
///
/// 0496. The name is flushed at the first character that is not part of it, and
/// in `sb => ...` that character is the SPACE -- so the `=>` has not been seen
/// yet when the name is decided. The test therefore LOOKS AHEAD over the
/// whitespace to the `=>`.
///
/// The two spellings need two different tests, and the collector has both:
/// `sb=>` reaches the `=` with the name still pending, and `sb =>` reaches it
/// with the name already flushed. The first is the `=>` branch of the
/// collector; the second is this one.
fn Lexer::at_lambda_head_after(self : Lexer) -> Bool {
  let mut j = self.pos
  while j < self.chars.length() &&
        (self.chars[j] == ' ' || self.chars[j] == '\t') {
    j += 1
  }
  j + 1 < self.chars.length() &&
  self.chars[j] == '=' &&
  self.chars[j + 1] == '>'
}

///|
/// 0665 -- Is the identifier that was just read the LABEL of a labelled
/// argument -- `f(name = value)`?
///
/// The `=` MAY BE SEPARATED FROM THE NAME BY SPACES, and MoonBit's own
/// corpus writes it that way: `moonbit_TCPDump` `src/decode/decode.mbt:791`
/// (`"unhandled EtherType 0x\{ether_type.to_string(radix = 16)}"`) and
/// `src/pcap/pcap.mbt:93` (`"unrecognised magic 0x\{magic.to_string(radix =
/// 16)}"`). The 0488 carve-out only recognised the SPELLING WITHOUT SPACES
/// (`radix=16`), so the spaced spelling fell through to the generic flush and
/// the label was recorded as a read -- `no visible binding for 'radix'`,
/// three times on the WorkBuddy corpus.
///
/// The two exclusions are settled, not guessed: `==` is a COMPARISON and both
/// of its operands are reads, and `=>` is the lambda head, which 0496 owns.
///
/// The THIRD exclusion is the one this rule walked into. `a==1` -- UNSPACED --
/// flushes the name at the FIRST `=`, and the cursor then sits ON THE SECOND
/// one, so a lookahead that only asks "is the next thing an `=`?" reads the
/// comparison operator as a label and drops the name. The 0488 test row
/// "equality and a lambda still read their names inside an interpolation"
/// failed on exactly that: `\{a==1}` stopped reporting `a`.
///
/// => 判据: THE LOOKAHEAD MUST LOOK AT WHAT IS LEFT, NOT AT WHAT WAS CONSUMED.
/// A lone `=` is a label; a `=` that is part of `==` is an operator, and the
/// two are told apart by the character BEFORE it.
fn Lexer::at_labelled_arg_after(self : Lexer) -> Bool {
  let mut j = self.pos
  while j < self.chars.length() &&
        (self.chars[j] == ' ' || self.chars[j] == '\t') {
    j += 1
  }
  j < self.chars.length() &&
  self.chars[j] == '=' &&
  !(j + 1 < self.chars.length() &&
  (self.chars[j + 1] == '=' || self.chars[j + 1] == '>')) &&
  (j == 0 || self.chars[j - 1] != '=')
}

///|
/// 0665 -- Consume the PARAMETER LIST of a lambda literal -- `fn(v) { .. }`,
/// `fn(a, b : Int) { .. }` -- and BIND its parameter names.
///
/// The cursor is just past the `(`. The names go into `interp_bound`, which is
/// where the 0496 lambda head puts its binding, so a USE of a parameter inside
/// the lambda's body is not a read of the frame around the interpolation.
///
/// Only the FIRST name of each parameter is bound, and no name inside the
/// list is RECORDED: the list also carries the parameter's TYPE
/// (`fn(v : Int)`), and a type name is not a read of anything. That is why
/// the list is split on the commas rather than bound name by name.
fn Lexer::collect_lambda_params(self : Lexer, buf : StringBuilder) -> Unit {
  let mut depth = 1
  let mut name = ""
  let mut bound = false
  while self.pos < self.chars.length() && depth > 0 {
    let c = self.chars[self.pos]
    buf.write_char(c)
    self.pos += 1
    self.col += 1
    if c == '(' {
      depth += 1
      name = ""
      bound = false
    } else if c == ')' {
      if name != "" && !bound {
        if !self.interp_bound.contains(name) {
          self.interp_bound.push(name)
        }
      }
      depth -= 1
      if depth == 0 {
        break
      }
      name = ""
      bound = false
    } else if c == ',' && depth == 1 {
      if name != "" && !bound {
        if !self.interp_bound.contains(name) {
          self.interp_bound.push(name)
        }
      }
      name = ""
      bound = false
    } else if is_ident_char(c) && !(is_digit(c) && name == "") {
      if name == "" {
        name = Char::to_string(c)
      } else {
        name = name + Char::to_string(c)
      }
    } else {
      if name != "" && !bound {
        if !self.interp_bound.contains(name) {
          self.interp_bound.push(name)
        }
        bound = true
      }
      name = ""
    }
  }
}

///|
/// 0670 -- Flush a pending interpolation name with the cursor ON the character
/// that ended it.
///
/// The two lookaheads -- `at_lambda_head_after` and `at_labelled_arg_after` --
/// answer their questions by reading the RAW CHARACTERS that follow the
/// cursor.  Inside an interpolation those characters are CODE; the moment the
/// cursor steps past the interpolation's own `}`, or past a nested literal's
/// opening quote, they are STRING CONTENT again -- and a `=` in string content
/// is a character of a string, not an argument label.
///
/// MEASURED, moonbit_BurpSuiteProfessional `message/url.mbt:128,175` -- a
/// project that entered the corpus on 2026-12-10 and had never been scanned:
///
///     let encoded_key = @percent.encode(key)
///     let new_pair = "\{encoded_key}=\{@percent.encode(value)}"
///
/// `encoded_key` IS read -- inside the interpolation -- and `moon check
/// --no-mbti` takes the file (exit 0, no warning, with a control that proves
/// the compiler warns about an unused local), while the analyzer said
/// `local variable 'encoded_key' assigned but may not be used` (UnusedLocal,
/// MSA-003).  Two false positives in that one file, and 19 occurrences of the
/// shape across the corpus.
///
/// THE FIX IS THE CURSOR, NOT THE RULE.  The flush is done with the cursor on
/// the character that ended the name, so the lookahead sees that character --
/// a brace, a quote -- which is neither `=` nor `=>`, and stops.  The rules
/// themselves, and the names they drop, are untouched: a name followed by a
/// bare `=` INSIDE the interpolation is still a label, and still not a read.
///
/// A name flushed AT the closing brace could never be a label anyway: a label
/// needs a `=` between the name and the brace, and a name followed by `=` was
/// flushed EARLIER, at that `=`.
fn Lexer::flush_interp_name_at(
  self : Lexer,
  name : String,
  is_member : Bool,
  is_alias : Bool,
  at : Int32,
) -> Unit {
  let saved_pos = self.pos
  let saved_col = self.col
  self.pos = at
  self.flush_interp_name(name, is_member, is_alias)
  self.pos = saved_pos
  self.col = saved_col
}

///|
/// Record one interpolation-level identifier, unless it is a member of a path,
/// an import alias, or a keyword.
///

///|
fn Lexer::flush_interp_name(
  self : Lexer,
  name : String,
  is_member : Bool,
  is_alias : Bool,
) -> Unit {
  if name == "" || is_member || is_alias {
    return
  }
  if is_moonbit_keyword(name) {
    return
  }
  // 0496 -- A LAMBDA HEAD IS A BINDING, NOT A READ. `sb => ...` inside an
  // interpolation binds `sb`; the name is not a read of the enclosing frame,
  // and resolving it against that frame reported `no visible binding for 'sb'`
  // on code `moon check` accepts.
  //
  // MEASURED, moonbitlang/core `builtin/autoloc.mbt:83`:
  //
  //     $|{"filename":\{sb => self.filename.escape_to(sb)},...}
  //
  // `sb` is the lambda's own parameter. The finding sat WITHHELD for as long as
  // the file stopped at line 74 -- and line 74 is where the `lexmatch` at line
  // 63 used to stop the reader -- so 0496's `lexmatch` fix uncovered it. The
  // same uncovering the 0488 comment records for `radix`: a real false positive
  // that an inventory of PARTIAL files could not see.
  if self.at_lambda_head_after() {
    if !self.interp_bound.contains(name) {
      self.interp_bound.push(name)
    }
    return
  }
  // 0665 -- A LABELLED ARGUMENT'S NAME IS NOT A READ. `f(name = value)` gives
  // a value to the parameter called `name`; nothing named `name` is bound
  // there, and the name must not be resolved against the frame around the
  // interpolation. 0488 owns the spelling without spaces; this is the same
  // rule for the spelling WITH them.
  if self.at_labelled_arg_after() {
    return
  }
  // A name the interpolation's own lambda BINDS is not a read of the frame
  // either: a use of it is a read of the lambda's parameter.
  if self.interp_bound.contains(name) {
    return
  }
  if !self.interp_names.contains(name) {
    self.interp_names.push(name)
  }
}

///|
fn is_ident_char(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '_'
}

///|
/// The words that are language syntax rather than bindings. A `\{...}` body is
/// expression context, so these can appear in one and none of them is a name
/// to resolve. `true` / `false` matter here: they arrive as ordinary
/// identifiers to the lexer and would otherwise be reported as unbound.

///|
pub fn is_moonbit_keyword(s : String) -> Bool {
  match s {
    "if"
    | "else"
    | "match"
    // 0496 -- `lexmatch` IS SYNTAX, NOT A NAME. It is MoonBit's lexical match --
    // `lexmatch <subject> [with longest] { arms }` -- and reading it as an
    // identifier produced `undefined name 'lexmatch'` at four sites in the PINNED
    // corpus (`moonbitlang/core`: `internal/strconv/strconv_int.mbt:174`,
    // `diff/diff_align_test.mbt:56` and `:94`, `diff/diff_word_test.mbt:33`), on
    // code `moon check` accepts. The parser has a production for it
    // (`parser.mbt`, the `TName("lexmatch")` arm); this entry says the same thing
    // to the places that ask "is this a name to resolve?".
    | "lexmatch"
    // 0615 -- `lexscan` IS SYNTAX, NOT A NAME, for the same reason `lexmatch` is.
    // `lexscan <subject> [with <strategy>] { arms }` is MoonBit's streaming
    // regex-lexer form of a match, and reading it as an identifier produced
    // `undefined variable 'lexscan'` at three sites in the re-pinned corpus
    // (`moonbitlang/core` `0.1.20261117+06da1ed44`): `lexbuf/read_line.mbt:37`,
    // `lexbuf/read_line_test.mbt:53` and `lexbuf/async_read_line_test.mbt:29`
    // -- on code `moon check` accepts. The parser has a production for it
    // (`parser.mbt`, the `TName("lexscan")` arm); this entry says the same
    // thing to the places that ask "is this a name to resolve?".
    | "lexscan"
    | "fn"
    | "let"
    // 0665 -- `letrec` IS SYNTAX, NOT A NAME. It heads MoonBit's mutually
    // recursive local function group (`letrec f = fn(..) {..}` followed by
    // `and g = fn(..) {..}`), and the toolchain rejects `let letrec = 1`
    // with 3002. The parser has a production for it now (`parser.mbt`, the
    // `letrec`/`and` arm of the `let` branch); this entry says the same
    // thing to the places that ask "is this a name to resolve?".
    //
    // `and` is already in this list, and it is a RESERVED WORD in MoonBit
    // (`let and = 1` is REJECTED with 3002, measured), so it can never be a
    // binding name. It is listed here for the same reason `lexmatch` and
    // `lexscan` are: the word is syntax, and reading it as an identifier
    // produced `undefined name 'and'` on code `moon check` accepts.
    | "letrec"
    // 0666 -- `loop` IS RESERVED. Measured against moon 0.1.20261126 (ccd306a):
    // `let loop = 1` is REJECTED with 3002, so the word can never be a binding
    // name. The parser has a production for it now (`parser.mbt`, the
    // `TName("loop")` arm of `parse_atom`); this entry says the same thing to
    // the places that ask "is this a name to resolve?".
    | "loop"
    | "return"
    | "while"
    | "for"
    | "break"
    | "continue"
    | "true"
    | "false"
    | "try"
    | "catch"
    | "struct"
    | "enum"
    | "trait"
    | "impl"
    | "derive"
    | "test"
    | "type"
    | "const"
    | "suberror"
    | "extern"
    | "pub"
    | "priv"
    | "as"
    | "in"
    | "mut"
    | "and" => true
    // NOT `self`. `self` is a CONVENTIONAL PARAMETER NAME in MoonBit, not a
    // keyword: `pub fn Slot::qualified(self : Slot) -> String` binds it like
    // any other name. Listing it here meant `\{self.designation()}` recorded
    // no read, so a parameter read ONLY inside an interpolation was reported
    // as never used — measured on riantr/pyroduct 0.1.29 at `src/slot.mbt`
    // 127:24 (`parameter 'self' may not be used`, on a file `moon check`
    // accepts). The same read outside an interpolation was already silent,
    // so this was the interpolation path alone disagreeing with itself.
    //
    // It entered this list in 0.4.8 alongside interpolation tracking, as a
    // guess that `self` was syntax; nothing had been measured. Removing it
    // cannot invent an undefined-name finding here, because a `self` with no
    // binding is reported as such by the frame lookup — which is the correct
    // outcome, and is what already happens outside an interpolation.
    //
    // NOT `new`. `new` is an ORDINARY NAME in MoonBit -- it is not a reserved
    // word, and a file may bind it: `let new = 1` is ACCEPTED by the toolchain.
    //
    // MEASURED against moon 0.1.20261126 (ccd306a), one file per word, with
    // `let <word> = 1` as the discriminator -- the toolchain rejects a RESERVED
    // word in binding position with 3002 and accepts an ordinary name:
    //
    //     new      exit=0   ordinary
    //     init     exit=0   ordinary
    //     as       exit=1   RESERVED (3002)
    //     in       exit=1   RESERVED (3002)
    //     mut      exit=1   RESERVED (3002)
    //     or       exit=0   ordinary
    //     and      exit=1   RESERVED (3002)
    //     finally  exit=0   ordinary
    //     self     exit=0   ordinary
    //     true     exit=1   a LITERAL, and the type error is 4014, not 3002
    //     false    exit=1   a LITERAL, and the type error is 4014, not 3002
    //
    // WHAT IT COST. Listing `new` here meant `flush_interp_name` dropped it, so
    // a name read ONLY inside an interpolation recorded no read and the
    // parameter looked unread -- `parameter 'new' may not be used` at
    // `moonbit_ProcMon` `sources/events.mbt:229` (`detail="old=[\{old}]
    // new=[\{new}]"`), on code `moon check` accepts.
    //
    // THIS IS THE `self` BUG AGAIN, AND THE `self` ENTRY ABOVE SAYS SO. That
    // entry removed `self` from this list for exactly this reason; `new` was
    // left behind when it was added, and it is the same defect with the same
    // shape and the same cost. => 判据: a word in this table is a CLAIM about
    // the language, and the toolchain is the oracle for it -- a word that the
    // toolchain accepts in binding position must not be here.
    //
    // 0667 -- `or`, `init` and `finally` ARE ALSO ORDINARY NAMES, AND THEY ARE
    // NOT HERE ANY MORE. The entry above says the criterion; this is the
    // measurement that applies it to the three words the table still carried.
    //
    // MEASURED, moon 0.1.20261126 (ccd306a), `_qa_wb_probe_kwtab.py`: EVERY
    // word this table carried was tested in FOUR positions -- `let <w> = 1`,
    // `fn f(<w> : Int)`, a pattern that binds it, and a read inside an
    // interpolation. Of the 37 words, EXACTLY THREE were accepted in all
    // four: `or`, `init`, `finally`. Every other word was REJECTED with 3002
    // in binding position. `as`, `in`, `mut` and `and` are RESERVED (3002);
    // `true` and `false` are LITERALS (4014).
    //
    // `finally` IS NOT A CLAUSE IN THIS TOOLCHAIN AT ALL. Measured
    // (`_qa_wb_probe_tryfin3.py`), with the corpus's own shape --
    //
    //     try { 1 } catch { _ => 2 }                ACCEPTED
    //     try { 1 } catch { _ => 2 } finally { 3 }  REJECTED 3002
    //     try { 1 } finally { 2 }                  REJECTED 3002
    //
    // -- so `parser.mbt`'s `while self.at_name("finally")` loop guards a shape
    // this compiler never produces, and `finally` in this table was guarding
    // the same non-shape. The loop is LEFT ALONE (it is a raw token
    // comparison, it costs nothing, and it is not this entry's business), but
    // the TABLE entry had to go: `finally` is an ordinary name, and a file may
    // bind it.
    //
    // WHAT IT COST, MEASURED (`_qa_wb_probe_kwbase.py`, before the change):
    // each of the three words produced BOTH halves of the `new` bug --
    //
    //   A. a parameter named `or` / `init` / `finally`, read ONLY inside an
    //      interpolation, was reported `parameter 'or' may not be used` --
    //      a FALSE POSITIVE on code `moon check` accepts;
    //   C. an UNBOUND `or` / `init` / `finally` read inside an interpolation
    //      was NOT reported at all -- a MISS, where the toolchain says 4021.
    //
    // And the CORPUS HAS THE WORDS: `let init = ...` appears EIGHT times in
    // the WorkBuddy corpus (`moonbit_EvolvedValueAnalysis` `syntax/parser.mbt`
    // `:370`, `moonbit_KuiwanCodeSecurity` `sast-mbt/grammars/mcil/src/cil/
    // dataflow.mbt` `:120` and `.../frontc/parser.mbt` `:1571`, `:1896`,
    // `:1924`, `:2250`, `moonbit_PlatformIO` `src/cli/args.mbt` `:20`,
    // `moonbit_Themida` `src/crypto/chacha20.mbt` `:63`) -- and every one of
    // them READS the binding afterwards. The earlier note that these three
    // "bind nothing in any corpus file" was WRONG, and the reason it was
    // wrong is the interesting part: `let` binding collection does not consult
    // this table at all, so the corpus was invisible to the defect.
    _ => false
  }
}

///|
/// The inside of an interpolation is expression context, so a `"` there
/// opens a real string literal. The OPENING quote was already written and
/// stepped past by copy_interp's dispatch, so this walks the content and
/// copies it raw, honouring `\` escapes (an escaped quote must not end the
/// literal) and returning just past the closing quote, which it writes.
///
/// 0666 -- AND THE NESTED STRING'S OWN INTERPOLATIONS ARE SCANNED. This
/// function used to copy the nested string's content verbatim, so a `\{...}`
/// INSIDE it was copied without being read: the names it references were
/// never recorded, and a parameter read only there looked unread.
///
/// The contract was already written down, in `copy_interp`'s own comment: "a
/// nested `\{...}` belongs to the nested string literal, which records its own
/// names -- and that nested literal is not emitted as a token, so its names
/// would otherwise be lost entirely." The nested literal did NOT record them.
/// The implementation did not do what the comment said it did.
///
/// MEASURED, moon 0.1.20261126 (ccd306a), `let <word> = 1` and a comparison
/// against a string:
///
///     "ts-\{fingerprint("\{a}|\{b}|\{c}").to_string()}"   ACCEPTED
///
/// so the shape is valid MoonBit. MEASURED on the WorkBuddy corpus, the cost
/// was three findings at `moonbit_Topsec` `crypto.mbt:30,31,32` --
/// `parameter 'principal_id' may not be used`, `parameter 'counter' ...`,
/// `parameter 'now' ...` -- on a function whose body is
/// `"ts-\{fingerprint("\{principal_id}|\{counter}|\{now}").to_string()}"`.
///
/// The fix is one branch: a `\{` inside the nested string is an
/// interpolation, and `copy_interp` is the reader for one.
fn Lexer::copy_nested_string(self : Lexer, buf : StringBuilder) -> Unit {
  while self.pos < self.chars.length() {
    let c = self.chars[self.pos]
    buf.write_char(c)
    self.pos += 1
    self.col += 1
    if c == '\\' {
      if self.pos < self.chars.length() {
        let e = self.chars[self.pos]
        if e == '{' {
          // The cursor is ON the `{` now, which is where `copy_interp` starts.
          // It returns just past the matching `}`, and it records the names
          // the nested interpolation references -- into the OUTER string's
          // name list, because a nested literal is part of the outer string's
          // payload.
          self.copy_interp(buf)
          continue
        }
        buf.write_char(e)
        self.pos += 1
        self.col += 1
      }
    } else if c == '"' {
      return
    }
  }
}

///|
/// Character-literal counterpart of copy_nested_string: the opening `'` was
/// consumed by copy_interp, this copies content plus escapes and returns
/// past the closing `'` — so `c == '\''` inside an interpolation body
/// copies whole instead of stranding the handler on a stray quote.
fn Lexer::copy_nested_char(self : Lexer, buf : StringBuilder) -> Unit {
  while self.pos < self.chars.length() {
    let c = self.chars[self.pos]
    buf.write_char(c)
    self.pos += 1
    self.col += 1
    if c == '\\' {
      if self.pos < self.chars.length() {
        buf.write_char(self.chars[self.pos])
        self.pos += 1
        self.col += 1
      }
    } else if c == '\'' {
      return
    }
  }
}

///|
/// The value of a hex digit, or -1 for anything else. Used by the `\xNN` and
/// `\u{...}` escapes in `lex_char`, where "stop at the first non-digit" is the
/// whole termination condition -- so the sentinel has to be distinguishable from
/// the digit `0`, which is why this returns -1 rather than 0.
///
/// `unsafe_to_char` rather than `to_char`: `b'\x00'` and `'\u{0}'` are NUL, and
/// `to_char` REJECTS a code point outside the printable range. Those are the
/// literals the corpus is full of, so the safe conversion cannot be the one that
/// runs here. The value is bounded by the digits actually consumed, and an escape
/// with no digits writes nothing at all.
fn hex_value(c : Char) -> Int32 {
  if c >= '0' && c <= '9' {
    c.to_int() - '0'.to_int()
  } else if c >= 'a' && c <= 'f' {
    c.to_int() - 'a'.to_int() + 10
  } else if c >= 'A' && c <= 'F' {
    c.to_int() - 'A'.to_int() + 10
  } else {
    -1
  }
}

///|
/// A character literal, `'x'`, lexed as `TChar(payload)`: the analyzer has no
/// character VALUE, but it does need to tell a character literal from a string
/// literal, because the toolchain compares a `Char` with an `Int` and refuses
/// to compare a `String` with a `Char`.
///
/// 0665. It used to be `TStr(payload)`, and the type lens typed it `TStr`, so
/// every `Int32 == ' '` came out as "unsupported operand types for '==':
/// 'int' and 'str'" -- 18 false positives on the WorkBuddy corpus.
///
/// The payload is an escape (`n`/`t`/`r` map, anything else maps to itself,
/// exactly like `lex_string`) or the characters up to the closing quote.
/// Unterminated input (EOF or a newline) is reported and the newline is NOT
/// consumed, so `run()` keeps counting lines correctly. A closed literal
/// whose payload is not exactly one character is also reported, but the
/// payload is still emitted: a report alone would leave the file's remaining
/// code to be swallowed by the next quote.
fn Lexer::lex_char(self : Lexer, byte_form : Bool) -> Tok {
  let l = self.line
  let c0 = self.col
  self.pos += 1
  self.col += 1
  let buf = StringBuilder()
  let mut terminated = false
  // 0496 -- THE CHARACTER COUNT IS A CHARACTER COUNT, and it is NOT `s.length()`.
  // MoonBit's `String::length()` counts UTF-16 CODE UNITS while `String::to_array()`
  // -- and therefore this lexer's `chars`, which is built by `for c in src` -- counts
  // CODE POINTS. The two DISAGREE for every supplementary-plane character, and
  // U+1F600 is two units and one point. Measured, not inferred:
  //
  //     "\u{1F600}".to_string().length()          -> 2
  //     "\u{1F600}".to_string().to_array().length() -> 1
  //
  // So the length check below counted an ASTRAL CHARACTER AS TWO and refused a
  // literal the toolchain accepts. The count is taken HERE, where each character
  // is written, because that is the only place the number of CHARACTERS is known.
  let mut chars = 0
  // 0496 -- TWO REPORTS, NOT ONE. A malformed escape (wrong digit count, a
  // missing `}`, a unicode escape in a BYTE literal) and a code point that is not
  // a Unicode scalar value are different facts, and the toolchain distinguishes
  // them too: 3001 for the syntax and 4064 for the value.
  let mut malformed = false
  let mut bad_point = false
  while self.pos < self.chars.length() {
    let c = self.chars[self.pos]
    if c == '\n' {
      // Leave the newline for run(): it still has to advance the line.
      break
    }
    if c == '\'' {
      self.pos += 1
      self.col += 1
      terminated = true
      break
    }
    if c == '\\' && self.pos + 1 < self.chars.length() {
      self.pos += 1
      self.col += 1
      let e = self.chars[self.pos]
      // 0459 -- `\xNN` and `\u{...}` produce ONE character from several source
      // characters. Every other escape passed through as `other => other`, so
      // `\x00` became the three-character payload `x00` and `'\u{0}'` became
      // `u{0}`; both then failed the "must hold exactly one character" check
      // below. 58 files corpus-wide write `b'\x..'` and 19 write `'\u{..}'`.
      //
      // Settled before implementing (`_verify/settle_0459_literal_escapes.ps1`,
      // 8/8): both are legal MoonBit, `'\u{1F600}'` is as legal as `'\u{0}'` so
      // the brace form is NOT "two hex digits", and `b'ab'` is REJECT(3001) so the
      // one-character rule still has teeth.
      // 0480 -- AND THE UNBRACED SPELLING, `'\uXXXX'`. 0459's guard required `\u` to be
      // followed by `{`, so `'\u007f'` fell through to `other => other`, which wrote the
      // letter `u`, and the four hex digits were then appended by the ordinary character
      // path. The payload became `u007f` -- five characters -- and the length check refused
      // it with "character literal must hold exactly one character". A FALSE refusal: the
      // corpus writes this form and the compiler accepts it.
      //
      // This is not one file. `moonbitlang/core` `builtin/char.mbt` writes it about a
      // hundred and fifty times and `char/predicate_reference_test.mbt` as many again, and
      // two PINNED corpora are blocked by it -- proton `internal/native/configuration.mbt:4`
      // (`'\u007f'`) and moonbit_labeler `extensions/labeler/labeler.mbt:2741` (`'\u000C'`).
      // The standard library's own source uses the spelling, so this is a grammar clause.
      //
      // EXACTLY FOUR DIGITS, and the settle is what says so
      // (`_verify/settle_0480_unbraced_unicode_escape.ps1`, 3 controls + 6 rows):
      //   ACCEPT           `'\u007f'`  the proton shape        ACCEPT  `'\u000C'`  labeler
      //   ACCEPT           `'\u{1F600}'`  the braced form, which has no unbraced spelling
      //   REJECT(3001)     `'\u07f'`     three digits          REJECT(3001)  `'\u01F600'`
      //   REJECT(3001)     `'\u00007f'`   six digits, BMP value
      //   REJECT(3001)     `b'\u000C'`   a BYTE literal takes `b'\xNN'`, not this
      //
      // The fifth-character test is what makes six digits refuse rather than truncate:
      // `'\u00007f'` must not lex as `'\u0000'` followed by the literal text `7f`. Both
      // readings refuse it -- one character or seven -- so the choice is about which
      // refusal, and requiring a NON-HEX follower keeps the digit count honest. The settle
      // carries the same six digits with an ASTRAL value too (`'\u01F600'`); it is in the
      // settle and not in the test because a test on an astral fixture measures how the
      // string builder counts astral characters, which is 0459's trap written down and
      // repeated once. See `lexer_0480_test.mbt`.
      // 0496 -- AND NOT IN A BYTE LITERAL. The toolchain REJECTs `b'\u{41}'`
      // (3001, measured) and `b'\u000C'` (3001, settled at 0480), and the
      // UNBRACED form was already refused by `bare_u`'s `!byte_form` -- but the
      // BRACED form was not, so `b'\u{41}'` was read as a CHARACTER.
      let braced_u = !byte_form &&
        e == 'u' &&
        self.pos + 1 < self.chars.length() &&
        self.chars[self.pos + 1] == '{'
      // 0496 -- `e == 'u'` ALWAYS COMES HERE, whatever follows it. The condition
      // used to be `e == 'x' || braced_u || bare_u`, and both of those mean "this
      // escape is ALREADY KNOWN TO BE WELL FORMED" -- so a MALFORMED unicode
      // escape fell through to `other => other`, wrote the letter `u`, and was
      // then reported as "must hold exactly one character": a refusal for the
      // wrong reason, and one that could not tell a malformed escape from a
      // well-formed one.
      //
      // The digit count is therefore READ HERE and checked against the
      // toolchain's rule below, rather than guessed at by the guard that used to
      // decide whether to come here at all.
      if e == 'x' || e == 'u' {
        // NOT `e == 'u'`: that was true for the unbraced form too, and this branch
        // consumes a `{` when it is set. 0459 got away with it because the `u` arm was
        // only reachable when a brace actually followed.
        let braced = braced_u
        if braced {
          self.pos += 1
          self.col += 1
        }
        // 0496 -- THE TOOLCHAIN'S RULE, ONE FORM PER PROBE:
        //
        //     \xNN        EXACTLY two hex digits    `'\x4'`     REJECT(3001)
        //     \u{...}     ONE to SIX hex digits      `'\u{}'`    REJECT(3001)
        //     \uXXXX      EXACTLY four hex digits    `'\u07f'`   REJECT(3001)
        //
        // The braced form's bound is the CODE POINT's, not the digit count's:
        // `'\u{10FFFF}'` is six digits and ACCEPTed, `'\u{FFFFFF}'` is six
        // digits and REJECTed (4064) because the VALUE is past the last code
        // point.
        let (lo, hi) = if e == 'x' {
          (2, 2)
        } else if braced {
          (1, 6)
        } else {
          (4, 4)
        }
        let mut v = 0
        let mut digits = 0
        // The digits past the limit are CONSUMED and not accumulated: the token
        // stream has to stay in step, and a seventh digit would overflow `v`
        // (an Int32) on the way to a value that is out of range anyway.
        while self.pos + 1 < self.chars.length() {
          let h = hex_value(self.chars[self.pos + 1])
          if h < 0 {
            break
          }
          self.pos += 1
          self.col += 1
          if digits < hi {
            v = v * 16 + h
          }
          digits += 1
        }
        // 0496 -- THE BRACED FORM NEEDS ITS CLOSER. `'\u{7F'` -- no `}` -- is
        // REJECTed by the toolchain (3001, measured) and used to be read as the
        // character U+007F and then the end of the literal.
        let closed = braced &&
          self.pos + 1 < self.chars.length() &&
          self.chars[self.pos + 1] == '}'
        if closed {
          self.pos += 1
          self.col += 1
        }
        // A malformed escape writes nothing rather than the source characters:
        // falling through to `other => other` is what turned one escape into a
        // three-character payload in the first place, and the payload is now
        // checked for length. Digits are still consumed so a bad escape does not
        // leak its characters into the literal as a second payload.
        //
        // 0496 -- AND NOW THE ESCAPE IS CHECKED AGAINST THE TOOLCHAIN'S RULE
        // BEFORE IT IS WRITTEN, so a bad escape is a REPORT and not a character.
        if byte_form && e == 'u' {
          // A BYTE LITERAL TAKES NO UNICODE ESCAPE. `b'\u{41}'` and
          // `b'\u000C'` are both REJECTed (3001, measured).
          malformed = true
        } else if digits < lo || digits > hi || (braced && !closed) {
          malformed = true
        } else if v > 0x10FFFF || (v >= 0xD800 && v <= 0xDFFF) {
          // 0496 -- NOT A UNICODE SCALAR VALUE. Above U+10FFFF there is no code
          // point at all, and U+D800..U+DFFF is the surrogate range, which
          // Unicode excludes from scalar values. The toolchain REJECTs both
          // with 4064.
          //
          // THIS IS ALSO WHERE THE CRASH WAS. `v.unsafe_to_char()` on a value
          // past the last code point is not a conversion, it is a trap, and the
          // trap took the whole SCAN down with it: one `'\u{110000}'` made the
          // scanner print `RuntimeError: unreachable` and stop, so every file
          // after it went unread. A crash is worse than a wrong answer, because
          // a wrong answer is one finding and a crash is the loss of the run.
          bad_point = true
        } else {
          buf.write_char(v.unsafe_to_char())
          chars += 1
        }
      } else {
        buf.write_char(
          match e {
            'n' => '\n'
            't' => '\t'
            'r' => '\r'
            other => other
          },
        )
        chars += 1
      }
    } else {
      buf.write_char(c)
      chars += 1
    }
    self.pos += 1
    self.col += 1
  }
  let s = buf.to_string()
  if !terminated {
    self.reports.push(@report.Report::{
      family: @core.FParse,
      lenses: [@core.LStructural],
      message: "unterminated character literal",
      span: @core.span_at(l, c0, 1),
      vst: [],
    })
  } else if malformed {
    // 0496 -- ONE REPORT PER LITERAL. The escape is the problem and the length
    // is a consequence of it, so the length is not reported as well.
    self.reports.push(@report.Report::{
      family: @core.FParse,
      lenses: [@core.LStructural],
      message: "character literal has a malformed escape",
      span: @core.span_at(l, c0, self.col - c0),
      vst: [],
    })
  } else if bad_point {
    self.reports.push(@report.Report::{
      family: @core.FParse,
      lenses: [@core.LStructural],
      message: "character literal is not a valid Unicode code point",
      span: @core.span_at(l, c0, self.col - c0),
      vst: [],
    })
  } else if chars != 1 {
    // 0496 -- `chars`, NOT `s.length()`. See the note on the counter: MoonBit's
    // `String::length()` counts UTF-16 code units and an astral character is
    // two of them, so the old check refused `'\u{1F600}'` -- a character
    // literal the toolchain accepts, on code the standard library itself
    // writes (`moonbitlang/core` `string/quickcheck_test.mbt:138`).
    self.reports.push(@report.Report::{
      family: @core.FParse,
      lenses: [@core.LStructural],
      message: "character literal must hold exactly one character",
      span: @core.span_at(l, c0, self.col - c0),
      vst: [],
    })
  }
  self.emit(TChar(s), l, c0, self.col - c0)
  TChar(s)
}

///|
/// A block string. `#|` opens it; the string ends at the next LINE-LEADING `#|`
/// **whose rest of line is blank**, and that closer contributes an empty final
/// segment. Measured against the toolchain by VALUE, in
/// `_verify/settle_0446_block_string.ps1`:
///
///   #|abc / #|def            -> "abc def"        `#|def` is CONTENT
///   #|abc / #|def / #|       -> "abc def "       the bare `#|` closes
///   #|AAA / #|BBB trailing   -> "AAA BBB trailing "   also content
///   #|abc / #|   (blanks)    -> "abc "           trailing blanks are blank
///   #|one #|two / #|         -> "one #|two "     a mid-line `#|` is content
///   no closer at all         -> ends at EOF, no trailing space
///
/// So each line-leading `#|` is a SEGMENT: the text after it, trimmed, joined to
/// its neighbours by a single SPACE. Newlines are not in the value.
///
/// THIS HEADER USED TO STATE THE OPPOSITE, and the old claim is recorded here
/// rather than deleted, because "a reason string is not a reason" has cost this
/// repository several rankings in a row. It claimed the closer is "a `#|` with
/// only whitespace BEFORE it on its line", and listed `#|AAA\n#|BBB trailing ->
/// "AAA\nBBB trailing"` among its measurements. Under that rule `#|BBB trailing`
/// is the closer. It is not: the value above shows it contributing a segment,
/// and the string carrying on to the next line. The join is a space, not a
/// newline. That rule paired markers as opener/closer alternately.
///
/// WHAT THAT COST, and why it stayed invisible for so long: an ODD count of
/// `#|` lines ran to EOF and was reported "unterminated block string literal" --
/// a finding the toolchain does not make, on valid MoonBit. Four files across
/// the six corpora carried it. One of them, proton 0.3.4 `facade_types.mbt`,
/// writes its block string with content on every `#|` line, so the file was cut
/// at line 246 while the enum declaring `CookieWaiting` and `CookieCompleted`
/// sat at 589 -- and a file truncated past its declarations contributes nothing
/// to the cross-file symbol table, so the sibling that USES those names was told
/// they were undefined.
///
/// `moon check` accepts every shape of this construct, so "does the toolchain
/// accept the file" cannot settle any of it. Only the value can. That is the
/// whole reason this table exists and why a reader should be suspicious of any
/// future edit here that is justified by acceptance alone.
///
/// End of input also closes the block, as the toolchain's tolerance for an
/// unclosed one shows, and the file is still reported: whatever followed the
/// last `#|` was never lexed, so every span past it would be wrong.
///
/// Newlines inside the body advance the line counter (so every span after it
/// stays correct) but are NOT emitted as `TNewline` -- they are string contents,
/// not statement separators.
fn Lexer::lex_block_string(self : Lexer) -> Tok {
  let l = self.line
  let c0 = self.col
  // SEGMENTS, not one buffer. Each line-leading `#|` opens a segment; the value
  // is those segments trimmed and joined by a single space. Accumulating raw
  // characters cannot produce that, because the newline between two segments is
  // not in the value at all.
  let segs : Array[String] = []
  let mut cur = StringBuilder()
  let n = self.chars.length()
  // step past the opening `#|`, which opens the FIRST segment
  self.pos += 2
  self.col += 2
  let mut closed = false
  let mut ended_at_code = false
  let mut at_line_start = false
  while self.pos < n {
    let c = self.chars[self.pos]
    if c == '#' &&
      at_line_start &&
      self.pos + 1 < n &&
      self.chars[self.pos + 1] == '|' {
      // THE CLOSER, and requiring the REST OF ITS LINE TO BE BLANK is the whole
      // of 0.4.36. A `#|` with anything after it on the line is a CONTENT LINE,
      // not a closer.
      //
      // Settled by VALUE, not by whether `moon check` accepts the file -- every
      // shape of this construct is accepted, so acceptance measures nothing here.
      // `_verify/settle_0446_block_string.ps1` runs each shape and compares what
      // the toolchain actually produced:
      //
      //     #|abc / #|def            -> "abc def"     <- NO trailing space, so
      //                                                       `#|def` is content
      //     #|abc / #|def / #|       -> "abc def "    <- the bare `#|` closes
      //                                                       and contributes an
      //                                                       empty final segment
      //     #|AAA / #|BBB trailing   -> "AAA BBB trailing "  <- content
      //     #|abc / #|   (spaces)    -> "abc "        <- trailing blanks are blank
      //     #|one #|two              -> "one #|two "  <- a mid-line `#|` is content
      //     (no closer at all)       -> ends at EOF, no trailing space
      //
      // THE HEADER OF THIS FUNCTION WAS WRONG AND SAID SO. It claimed the closer
      // is "a `#|` with only whitespace BEFORE it on its line" and listed
      // `#|AAA\n#|BBB trailing -> "AAA\nBBB trailing"` as a measurement. Under
      // that rule `#|BBB trailing` closes the string; it does not. It is the
      // SECOND measurement above that settles it, and the join is a space rather
      // than a newline. The old rule paired markers as opener/closer alternately,
      // so an ODD count of `#|` lines ran to EOF and was reported "unterminated"
      // -- a finding the toolchain does not make, on valid MoonBit.
      //
      // Cost of getting it wrong, measured rather than imagined: proton 0.3.4
      // `facade_types.mbt` writes its block string at lines 236-245 with content
      // on every `#|` line and a bare `#|` at 246. The old rule closed at 236, so
      // 246 opened a second string that ran to EOF, the file was reported
      // unterminated, and the scan stopped at line 246 -- while the enum
      // declaring `CookieWaiting` and `CookieCompleted` sits at 589. A file
      // truncated past its declarations contributes nothing to the cross-file
      // symbol table, so the sibling that USES those names was told they were
      // undefined: three findings, in three files, from one.
      let mut j = self.pos + 2
      while j < n && (self.chars[j] == ' ' || self.chars[j] == '\t') {
        j += 1
      }
      if j >= n || self.chars[j] == '\n' {
        // The closer, and it contributes an EMPTY final segment -- which is why
        // every closed value ends in a space and no EOF-terminated one does.
        // Measured: `#|abc / #|def / #|` gives "abc def " while `#|abc / #|def`
        // gives "abc def". That difference is why the value is built from
        // SEGMENTS rather than accumulated raw.
        segs.push(cur.to_string().trim().to_owned())
        segs.push("")
        closed = true
        while self.pos < j {
          self.pos += 1
          self.col += 1
        }
        break
      }
      // NOT a closer: this line begins a new SEGMENT and its text is content.
      segs.push(cur.to_string().trim().to_owned())
      cur = StringBuilder()
      self.pos += 2
      self.col += 2
      at_line_start = false
      continue
    }
    // A line whose first NON-BLANK character is not `#|` ENDS the block, and the
    // toolchain does not report that as unterminated. Measured: `#|abc` / `plain`
    // / `#|` reports `plain` as an UNBOUND IDENTIFIER (4021) -- so `plain` is
    // CODE, and the trailing `#|` is a second, separate string expression (4139).
    //
    // A BLANK line does NOT end it. `#|abc` / <blank> / `#|def` / `#|` is
    // "abc def ", and so is the same shape with a whitespace-only line.
    //
    // `at_line_start` is still true here precisely when only whitespace has been
    // seen on this line, so this fires on the first real character, not before.
    if at_line_start &&
      c != ' ' &&
      c != '\t' &&
      c != '\n' &&
      !(c == '#' && self.pos + 1 < n && self.chars[self.pos + 1] == '|') {
      segs.push(cur.to_string().trim().to_owned())
      ended_at_code = true
      break
    }
    if c == '\n' {
      self.line += 1
      self.col = 1
      at_line_start = true
    } else {
      if c != ' ' && c != '\t' {
        at_line_start = false
      }
      self.col += 1
    }
    cur.write_char(c)
    self.pos += 1
  }
  if !closed && !ended_at_code {
    segs.push(cur.to_string().trim().to_owned())
    self.reports.push(@report.Report::{
      family: @core.FParse,
      lenses: [@core.LStructural],
      message: "unterminated block string literal (expected a line-leading `#|`)",
      span: @core.span_at(l, c0, 1),
      vst: [],
    })
  }
  // SEGMENTS JOINED BY A SINGLE SPACE. Newlines are not in the value: measured,
  // `#|one` / `  #|two` / `#|` is "one two " and not "one\ntwo". Building the
  // value segment-wise is what makes that fall out, and it is why the closer has
  // to push an empty segment rather than simply stop.
  let s = segs.join(" ")
  self.emit(TStr(s, []), l, c0, 1)
  TStr(s, [])
}

///|
fn Lexer::lex_name(self : Lexer) -> (Tok, Int32, Int32, Int32) {
  let l = self.line
  let c0 = self.col
  let start = self.pos
  let mut is_alias = false
  if self.chars[self.pos] == '@' {
    self.pos += 1
    self.col += 1
    is_alias = true
  }
  // 0666 -- A KEBAB-CASE ALIAS IS ONE NAME. MoonBit's package names are kebab-case
  // (`sast/source-file`, `sast/query-engine`), and the alias a file writes is that
  // name, so the `-` is part of the NAME and not an operator.
  //
  // MEASURED against moon 0.1.20261126 (ccd306a), one form per package, and the
  // toolchain's own error is the oracle because it NAMES the token it read:
  //
  //   @a-b.c()      -> "Cannot use @a-b: package a-b is not imported."
  //   @a_b.c()      -> "Cannot use @a_b: package a_b is not imported."
  //   @a1-b2.c()    -> "Cannot use @a1-b2: package a1-b2 is not imported."
  //   @a-.c()       -> "Cannot use @a-: package a- is not imported."
  //   @my-pkg/sub.c() -> "Cannot use @my-pkg/sub: package my-pkg/sub is not imported."
  //   @a - b        -> "Parse error" (3002) -- the SPACE ends the alias token
  //   @-a.c()       -> "Parse error" (3001) -- a `-` may not START an alias
  //
  // The last two rows are the boundary, and they are what makes the rule a rule
  // rather than a guess: the hyphen binds when it is ADJACENT to the name, and
  // whitespace ends the token. So `@a - b` is a package minus a variable (a parse
  // error in MoonBit, and subtraction is NOT what happens), while `@a-b` is one
  // name.
  //
  // WHAT IT COST. The 0665 fix taught the INTERPOLATION scanner (`copy_interp`)
  // the hyphen, and its own comment claimed the WorkBuddy findings
  // (`no visible binding for 'file'`, eight times) were fixed by it. That claim
  // was WRONG: the hyphen rule lived in the interpolation path, and these
  // findings are in ORDINARY CODE -- `@source-file.sha256_hex(text)` at
  // `moonbit_KuiwanCodeSecurity` `sast-mbt/libs/orchestrator/scan.mbt`
  // 100, 173, 274, 525 and `sast-mbt/tests/integration/pipeline.mbt` 31, plus
  // `@query-engine.run_rules(..)` at `scan.mbt:396` and `pipeline.mbt:31`.
  // The scanner that reads ordinary code is `lex_name`, and it stopped at the
  // `-`: it flushed `@source` as the alias and then recorded `file` as an
  // ordinary NAME. => 判据: a rule claimed for a CORPUS finding has to be
  // checked against the corpus finding, not against the shape that resembles it.
  let mut prev_alnum = false
  while self.pos < self.chars.length() {
    let c = self.chars[self.pos]
    if is_letter(c) || is_digit(c) {
      prev_alnum = true
    } else if is_alias && c == '-' && prev_alnum {
      // The `-` is INSIDE the name: it may follow a letter or a digit, and it
      // may not start one.
      prev_alnum = false
    } else {
      break
    }
    self.pos += 1
    self.col += 1
  }
  // A PACKAGE PATH: `@encoding/utf8`, `@immut/hashmap`, `@scope/name`.
  //
  // The whole path is ONE name token, and that is what the toolchain does.
  // MEASURED against moon 0.1.20261104 (940aa18), one form per package:
  //
  //   @encoding/utf8.encode("x")
  //       -> "Cannot use @encoding/utf8: package encoding/utf8 is not imported."
  //
  // The error names the WHOLE path, so the toolchain read the whole path as the
  // qualifier -- and it read `@encoding` alone as a qualifier in the second
  // probe, where the `/` was followed by a space and a number:
  //
  //   @encoding / 2
  //       -> "Parse error, unexpected token infix 3, you may expect `.` id
  //          (lowercase start)."
  //
  // So a `/` after an `@`-name is a PATH SEPARATOR and never a division: the
  // toolchain refuses to divide by a package, and the analyzer reading it as a
  // division is what produced `undefined variable 'utf8'` on
  // moonbitlang/core `archive/zip/writer.mbt:194` -- the `utf8` was the last
  // segment of a PACKAGE PATH, not a variable.
  //
  // A path segment starts with a letter, so a `/` that is followed by anything
  // else is left where it is.
  if is_alias {
    while self.pos + 1 < self.chars.length() &&
          self.chars[self.pos] == '/' &&
          is_letter(self.chars[self.pos + 1]) {
      self.pos += 2
      self.col += 2
      // 0666 -- the segment after the `/` follows the SAME rule as the first
      // one: a `-` inside it is part of the name. Measured with the toolchain:
      // `@my-pkg/sub.c()` -> "Cannot use @my-pkg/sub: package my-pkg/sub is not
      // imported." -- the whole path, hyphen and all.
      let mut seg_alnum = true
      while self.pos < self.chars.length() {
        let c = self.chars[self.pos]
        if is_letter(c) || is_digit(c) {
          seg_alnum = true
        } else if c == '-' && seg_alnum {
          seg_alnum = false
        } else {
          break
        }
        self.pos += 1
        self.col += 1
      }
    }
  }
  let s = self.slice(start, self.pos)
  (TName(s), l, c0, self.pos - start)
}

///|
fn Lexer::lex_op(self : Lexer) -> Tok {
  let l = self.line
  let c0 = self.col
  let c = self.chars[self.pos]
  let next = if self.pos + 1 < self.chars.length() {
    Some(self.chars[self.pos + 1])
  } else {
    None
  }
  // FOUR-CHAR OPERATOR FIRST, and `..<=` has to be tested before `..<`.
  //
  // The comment that stood here until 0.4.30 said "`..=` is not modelled: it was
  // not measured in the blocked corpus this token was added for". That was true
  // when written and is now stale in a way that cost four files. Settled against
  // the toolchain, one form per package with a broken canary beside each:
  //
  //   `0..n`    REJECTED -- "Missing `=` after `..` in range expression. Hint:
  //              use `a..<=b` for inclusive range or `a..<b` for exclusive"
  //   `0..<n`   accepted -- exclusive, already one TRange token
  //   `0..<=n`  accepted -- INCLUSIVE. This is the form, not `..=`.
  //   `0..=<n`  REJECTED
  //
  // So the inclusive operator is four characters, and `..<` is a PREFIX of it.
  // Testing the three-char rule first would lex `0..<=n` as `0..<` followed by
  // `=n`, which is the bare-`..`-then-`=` shape the toolchain explicitly
  // rejects -- so the order here is load-bearing, not tidiness.
  if c == '.' &&
    next == Some('.') &&
    self.pos + 3 < self.chars.length() &&
    self.chars[self.pos + 2] == '<' &&
    self.chars[self.pos + 3] == '=' {
    self.pos += 4
    self.col += 4
    self.emit(TRangeIncl, l, c0, 4)
    return TRangeIncl
  }
  // `..=` — the INCLUSIVE range spelled with an equals sign, three characters.
  // The 0.4.30 note above said `..=` was rejected, and that was the toolchain
  // at the time; MEASURED 2026-12-15 on moon 0.1.20261207 both `0..=n` and
  // `0..<=n` compile (0 errors) while `0..n` is rejected 3801 and `0..=<n` is
  // rejected 4108/3002. moonbit_causalnex writes this form at
  // `src/datagen/kernel.mbt:76` (`for j in 0..=i`), and before this branch the
  // two dots lexed as TDots, the parser read `..=` as a `..` method chain and
  // reported "expected method name after '..'", so the whole file after line
  // 76 was counted unreliable instead of read.
  if c == '.' &&
    next == Some('.') &&
    self.pos + 2 < self.chars.length() &&
    self.chars[self.pos + 2] == '=' {
    self.pos += 3
    self.col += 3
    self.emit(TRangeIncl, l, c0, 3)
    return TRangeIncl
  }
  // three-char operators: `..<` is ONE token (an exclusive range). Without
  // this, `.` and `<` lex separately and `1..<chars.length()` dies in the
  // parser's postfix chain. A bare `..` stays two TDots, which is correct:
  // the toolchain REJECTS a bare `..` and says so in its own hint.
  if c == '.' &&
    next == Some('.') &&
    self.pos + 2 < self.chars.length() &&
    self.chars[self.pos + 2] == '<' {
    self.pos += 3
    self.col += 3
    self.emit(TRange, l, c0, 3)
    return TRange
  }
  // `>..` — the DESCENDING range, three characters, one token.
  //
  // It belongs with the other range operators and it is tested BEFORE the
  // two-char `>=` below, because the two-char section would otherwise read the
  // `>` as a comparison and leave the two dots behind -- which is exactly the
  // "unexpected token `.`" the corpus reported at
  // `async 0.22.4 src/fs/watch_windows.mbt:320`.
  //
  // The two forms are disjoint by their second character (`=` against `.`), so
  // the order between them is a readability choice rather than a correctness
  // one; what IS load-bearing is that this test comes before the single-char
  // `>` at the bottom of this function.
  if c == '>' &&
    next == Some('.') &&
    self.pos + 2 < self.chars.length() &&
    self.chars[self.pos + 1] == '.' &&
    self.chars[self.pos + 2] == '.' {
    self.pos += 3
    self.col += 3
    self.emit(TRangeDesc, l, c0, 3)
    return TRangeDesc
  }
  // two-char operators first
  if c == '=' && next == Some('=') {
    self.pos += 2
    self.col += 2
    self.emit(TEqEq, l, c0, 2)
    return TEqEq
  }
  // `=~` — the REGEX MATCH. Tested next to `==` because both start with `=`,
  // and disjoint from it by their second character.
  if c == '=' && next == Some('~') {
    self.pos += 2
    self.col += 2
    self.emit(TEqTilde, l, c0, 2)
    return TEqTilde
  }
  if c == '!' && next == Some('=') {
    self.pos += 2
    self.col += 2
    self.emit(TNe, l, c0, 2)
    return TNe
  }
  if c == '<' && next == Some('=') {
    self.pos += 2
    self.col += 2
    self.emit(TLe, l, c0, 2)
    return TLe
  }
  if c == '>' && next == Some('=') {
    self.pos += 2
    self.col += 2
    self.emit(TGe, l, c0, 2)
    return TGe
  }
  if c == '&' && next == Some('&') {
    self.pos += 2
    self.col += 2
    self.emit(TAndAnd, l, c0, 2)
    return TAndAnd
  }
  if c == '|' && next == Some('|') {
    self.pos += 2
    self.col += 2
    self.emit(TOrOr, l, c0, 2)
    return TOrOr
  }
  // the shifts, before the single-char table can split them into a
  // comparison plus a stray `<`/`>`; mutually exclusive with `<=`/`>=` by
  // their second character
  if c == '<' && next == Some('<') {
    self.pos += 2
    self.col += 2
    self.emit(TShl, l, c0, 2)
    return TShl
  }
  if c == '>' && next == Some('>') {
    self.pos += 2
    self.col += 2
    self.emit(TShr, l, c0, 2)
    return TShr
  }
  if c == '-' && next == Some('>') {
    self.pos += 2
    self.col += 2
    self.emit(TArrow, l, c0, 2)
    return TArrow
  }
  // 0464 -- the PIPE family. Placed after the shifts and before compound
  // assignment; mutually exclusive with all of them by their SECOND character
  // (`|`, `>`, `+` against `|`, `>`, `=`), so the order carries no meaning and
  // this is only where they read together.
  if c == '<' && next == Some('|') {
    self.pos += 2
    self.col += 2
    self.emit(TPipeLt, l, c0, 2)
    return TPipeLt
  }
  if c == '|' && next == Some('>') {
    self.pos += 2
    self.col += 2
    self.emit(TPipeGt, l, c0, 2)
    return TPipeGt
  }
  if c == '<' && next == Some('+') {
    self.pos += 2
    self.col += 2
    self.emit(TAppendPlus, l, c0, 2)
    return TAppendPlus
  }
  // compound assignment: two-char checks. Mutually exclusive with `->` by
  // their second character (`=` vs `>`), so the order against TArrow is free.
  if c == '+' && next == Some('=') {
    self.pos += 2
    self.col += 2
    self.emit(TPlusEq, l, c0, 2)
    return TPlusEq
  }
  if c == '-' && next == Some('=') {
    self.pos += 2
    self.col += 2
    self.emit(TMinusEq, l, c0, 2)
    return TMinusEq
  }
  if c == '*' && next == Some('=') {
    self.pos += 2
    self.col += 2
    self.emit(TStarEq, l, c0, 2)
    return TStarEq
  }
  if c == '/' && next == Some('=') {
    self.pos += 2
    self.col += 2
    self.emit(TSlashEq, l, c0, 2)
    return TSlashEq
  }
  if c == '%' && next == Some('=') {
    self.pos += 2
    self.col += 2
    self.emit(TPercentEq, l, c0, 2)
    return TPercentEq
  }
  self.pos += 1
  self.col += 1
  let t = match c {
    '+' => TPlus
    '-' => TMinus
    '*' => TStar
    '/' => TSlash
    '%' => TPercent
    '=' => TAssign
    '<' => TLt
    '>' => TGt
    '!' => TBang
    '(' => TLParen
    ')' => TRParen
    '{' => TLBrace
    '}' => TRBrace
    '[' => TLBracket
    ']' => TRBracket
    ',' => TComma
    ':' => TColon
    '.' => TDot
    ';' => TSemi
    // A lone `|` — the or-pattern separator of match arms. The parser used to
    // never see one (match bodies were skipped whole), so the token only had to
    // EXIST; what matters is that the character stops reporting "unexpected
    // character" and marking the file partial. 0502 reads the match arms, so the
    // parser DOES see this one now -- in an or-pattern -- and the token is load
    // bearing rather than a placeholder.
    '|' => TBar
    // A lone `?` (optional-type suffix, option parameter). Where it is legal
    // the parser consumes it; where it is not, the parser reports it honestly.
    // The lexer only stops flagging the character itself as unexpected.
    '?' => TQuestion
    // A lone `&` or `^` — bitwise and/xor. Same reasoning as TBar: the
    // character must stop reporting "unexpected character" and marking the
    // file partial; the PARSER owns whether the operator is legal here.
    '&' => TAmp
    '^' => TCaret
    // `~` — the label sigil. Real MoonBit, so it must not be reported by the
    // lexer; the PARSER owns the two positions it can appear in.
    '~' => TTilde
    other => {
      self.reports.push(@report.Report::{
        family: @core.FParse,
        lenses: [@core.LStructural],
        message: "unexpected character '\{other}'",
        span: @core.span_at(l, c0, 1),
        vst: [],
      })
      TBang
    }
  }
  self.emit(t, l, c0, 1)
  t
}

///|
/// 10^k by repeated multiplication.
///
/// A bounded loop rather than a library `pow`: the exponents that occur in
/// practice are small, and this way a hostile or accidental literal such as
/// `1.0e999999` cannot run the scan long. Past this cap the result is already 0
/// or infinity as a Double anyway.
fn pow10(k : Int32) -> Double {
  let cap = 400
  let mut r = 1.0
  let mut i = 0
  let lim = if k > cap { cap } else { k }
  while i < lim {
    r = r * 10.0
    i += 1
  }
  r
}

///|
/// Parse a float literal, exponent included.
///
/// The mantissa scan STOPS at `e`/`E` and skips only the digit separator `_`.
/// Skipping every non-digit instead is the subtle version of this bug: it
/// quietly swallows the `e` and the digits after it into the mantissa, so
/// `2e8` came out as 28 and `1.0e-12` as 1.012.
fn parse_double(s : String) -> Double {
  let chars = s.to_array()
  let n = chars.length()
  let mut whole = 0.0
  let mut frac = 0.0
  let mut div = 1.0
  let mut seen_dot = false
  let mut i = 0
  while i < n {
    let c = chars[i]
    if c == '.' {
      seen_dot = true
      i += 1
      continue
    }
    if c == 'e' || c == 'E' {
      break
    }
    if is_digit(c) {
      let d = (c.to_int() - '0'.to_int()).to_double()
      if seen_dot {
        frac = frac * 10.0 + d
        div = div * 10.0
      } else {
        whole = whole * 10.0 + d
      }
      i += 1
      continue
    }
    // The digit separator in `1_000.5`, and anything else the lexer passed on.
    i += 1
  }
  let base = whole + frac / div
  if i >= n {
    return base
  }
  let c = chars[i]
  if c != 'e' && c != 'E' {
    return base
  }
  i += 1
  let mut neg = false
  if i < n && (chars[i] == '+' || chars[i] == '-') {
    neg = chars[i] == '-'
    i += 1
  }
  let mut exp = 0
  let mut any = false
  while i < n && is_digit(chars[i]) {
    if exp < 1000000 {
      exp = exp * 10 + (chars[i].to_int() - '0'.to_int())
    }
    any = true
    i += 1
  }
  if !any {
    return base
  }
  if neg {
    exp = -exp
  }
  if exp > 0 {
    base * pow10(exp)
  } else if exp < 0 {
    base / pow10(-exp)
  } else {
    base
  }
}

///|
/// The value of a HEX FLOAT literal -- `0x1.0p54`, `0x1.8` -- as the toolchain
/// computes it.
///
/// THE VALUE IS `M * 2^E`, where `M` is the mantissa read as a hex INTEGER (the
/// integer part and the fraction part concatenated) and `E` is the `p` exponent
/// minus four times the number of fraction digits. `0x1.0p54` is therefore
/// `0x10 * 2^(54 - 4)` = `2^54`, which is what the toolchain prints.
///
/// THE MANTISSA IS SPLIT IN TWO, and the split is not decoration. A Double holds
/// 53 bits; a hex mantissa of fourteen digits is 56. Accumulating all of them
/// into one Double rounds the last three bits away, and the corpus's own
/// literals are exactly that wide (`0x1.71547652b82fep+0` is the natural log of
/// two). Thirteen digits are 52 bits and a Double holds them exactly, so the
/// mantissa is split into a high half of at most thirteen digits and a low half
/// of at most thirteen, each scaled by its own power of two, and the two are
/// added once. The addition is the ONLY rounding, and it is the right one.
///
/// The exponent is a plain decimal integer, as in C: `p` and `P` both open it,
/// and the sign is optional.
fn parse_hex_double(s : String) -> Double {
  let chars = s.to_array()
  let n = chars.length()
  // past the "0x"
  let mut i = 2
  let digits : Array[Double] = []
  let mut n_frac = 0
  let mut seen_dot = false
  while i < n {
    let c = chars[i]
    if c == '.' {
      seen_dot = true
      i += 1
      continue
    }
    let d = digit_value(c, 16)
    if d < 0 {
      break
    }
    digits.push(d.to_double())
    if seen_dot {
      n_frac += 1
    }
    i += 1
  }
  let mut exp = 0
  if i < n && (chars[i] == 'p' || chars[i] == 'P') {
    i += 1
    let mut neg = false
    if i < n && (chars[i] == '+' || chars[i] == '-') {
      neg = chars[i] == '-'
      i += 1
    }
    let mut any = false
    while i < n && is_digit(chars[i]) {
      if exp < 100000 {
        exp = exp * 10 + (chars[i].to_int() - '0'.to_int())
      }
      any = true
      i += 1
    }
    if !any {
      exp = 0
    }
    if neg {
      exp = -exp
    }
  }
  // THE SPLIT: the first thirteen digits, then the rest.
  let total = digits.length()
  let split = if total <= 13 { total } else { 13 }
  let mut hi = 0.0
  let mut j = 0
  while j < split {
    hi = hi * 16.0 + digits[j]
    j += 1
  }
  let mut lo = 0.0
  while j < total {
    lo = lo * 16.0 + digits[j]
    j += 1
  }
  let n_low = total - split
  // `hi` carries the low digits' worth of places, so it is scaled by 16^n_low.
  let e_hi = 4 * n_low - 4 * n_frac + exp
  let e_lo = -4 * n_frac + exp
  scale_pow2(hi, e_hi) + scale_pow2(lo, e_lo)
}

///|
/// `x * 2^e`, exactly, for as long as the result is in range.
///
/// Multiplication by two and division by two are exact in IEEE arithmetic -- they
/// only move the exponent -- so the value never picks up a rounding error the
/// way `pow(2.0, e.to_double())` would. The loop is bounded at 1200 because a
/// Double's exponent range is exhausted long before that: an `x` of 1 or more
/// overflows to infinity above `2^1024` and underflows to zero below
/// `2^-1074`, so the remaining steps cannot change the answer.
///
/// A zero `x` returns zero rather than infinity, which is the difference between
/// `0 * 2^2000` being `0` and being `NaN` -- and a hex literal can carry a zero
/// high half and a non-zero low one (`0x0.0000000000001p1024`).
fn scale_pow2(x : Double, e : Int32) -> Double {
  if x == 0.0 {
    return 0.0
  }
  let mut r = x
  let mut n = if e > 0 { e } else { -e }
  if n > 1200 {
    n = 1200
  }
  let mut i = 0
  while i < n {
    if e > 0 {
      r = r * 2.0
    } else {
      r = r / 2.0
    }
    i += 1
  }
  r
}
