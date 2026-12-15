// ast: the MoonBit-subset frontend. The target
// language is MoonBit itself — fast-evolving — and this module consumes its
// current working subset: the shape the three inspections need, tracking
// the language as it moves. Statements are brace-blocked,
// `let`/assignment both bind (assignment-as-binding),
// and function parameters carry optional type annotations
// (the type/behavior seam).

///|
#derive(Eq)
pub(all) enum BOp {
  OpAdd
  OpSub
  OpMul
  OpDiv
  OpMod
  OpEq
  OpNe
  OpLt
  OpLe
  OpGt
  OpGe
  OpAnd
  OpOr
  /// The bitwise family, added for the measured Class F deaths
  /// (`h & 1023`, `(h >> 10) & 63` — statecheck.mbt:275): before these
  /// existed, the characters died in the lexer's unknown-char arm and the
  /// whole file went partial. Typed Int-on-Int in `types.binop_result`,
  /// evaluated in `Interp::binop`. `walk.const_eval` deliberately does NOT
  /// fold them: the dead-branch lens gains nothing from folding mask
  /// arithmetic that is never literal-keyed in the corpus, and shift
  /// folding would be a new overflow surface for nothing.
  OpBitAnd
  OpBitOr
  OpBitXor
  OpShl
  OpShr
  /// The PIPE, `f <| x` and its mirror `x |> f`. Both spellings are one operator
  /// in meaning -- each applies a function to a value -- and they are ONE variant
  /// for the same reason `<` and `>` are two: the node records what the ANALYZER
  /// concluded, and both directions conclude "a call whose result is unknown".
  ///
  /// It is a binary operator rather than a call because the corpus's right-hand
  /// side is almost always a LAMBDA -- `@async.with_task_group() <| group => { .. }`,
  /// `Promise::from_async(abort_signal~) <| () => { .. }` -- and every lambda site
  /// in this parser deliberately SKIPS its body into an opaque node. A call needs
  /// a callee NAME and there is none, so building one would be claiming a shape
  /// the parse does not have.
  ///
  /// Precedence is the LOWEST binary level and it is left-associative; both are
  /// settled (`_verify/settle_0464_pipe_operators.ps1`, 14/14) rather than assumed
  /// from the symbol. See `Parser::parse_pipe`.
  OpPipe
  /// The REGEX MATCH, `string =~ regex`. Its result is a Bool -- settled against
  /// the toolchain in `_verify/settle_0494_parse_backlog.ps1`, row `a3`, with the
  /// control `a4` REJECTing the same expression assigned to an Int.
  ///
  /// Its RIGHT operand is a Regex, a type this model does not have, so the
  /// operand types are not checked and the result type alone is the answer. That
  /// is the same trade the PIPE makes one level down, for the same reason: a
  /// claim the model cannot support is worse than an answer it can.
  OpMatch
}

///|
pub fn BOp::symbol(self : BOp) -> String {
  match self {
    OpAdd => "+"
    OpSub => "-"
    OpMul => "*"
    OpDiv => "/"
    OpMod => "%"
    OpEq => "=="
    OpNe => "!="
    OpLt => "<"
    OpLe => "<="
    OpGt => ">"
    OpGe => ">="
    OpAnd => "&&"
    OpOr => "||"
    OpBitAnd => "&"
    OpBitOr => "|"
    OpBitXor => "^"
    OpShl => "<<"
    OpShr => ">>"
    OpPipe => "<|"
    OpMatch => "=~"
  }
}

///|
#derive(Eq)
pub(all) enum UOp {
  UNeg
  UNot
}

///|
#derive(Eq)
pub(all) enum EKind {
  EInt(Int32)
  /// An integer literal with NO value attached: it exceeded the analyzer's
  /// fixed bound, or it carried an `L` / `U` / `UL` suffix for a wider type.
  ///
  /// This is a separate node rather than an `EInt` with a sentinel, because a
  /// sentinel would be a number and would be folded on. `walk.const_eval`
  /// returns nothing for it, so a dead branch keyed on `0xFFFFFFFF` is NOT
  /// pruned; the type lens returns TUnknown, so it does not report a mismatch
  /// it cannot justify. Both are the failure-safe direction.
  EBigInt
  EFloat(Double)
  EBool(Bool)
  /// A string literal, plus the names it REFERENCES inside `\{...}`
  /// interpolations. The payload alone cannot answer that: the interpolation
  /// body is copied raw, so `"\{v}"` and `"no interpolation"` are both just a
  /// string to every lens. The second field is what lets the structural walk
  /// count a read that happens only inside an interpolation, and lets it
  /// report a name that does not exist inside one. See `@lexer`'s `TStr`,
  /// which is where these are collected.
  EStr(String, Array[String])
  /// A CHARACTER LITERAL, `'x'`. Its own node, and NOT a flavour of
  /// `EStr`.
  ///
  /// 0665. The lexer used to produce a character literal as a string token,
  /// so `' '` and `" "` reached every lens as the same thing, and the type
  /// lens typed both `TStr`. That is not a detail the analyzer can afford to
  /// lose: MoonBit's own verdict is that `Int32 == ' '` is ACCEPTED and
  /// `String == ' '` is REJECTED (4014, "has type : Char / wanted : String"),
  /// so a character literal COMPARES WITH AN INTEGER and a string does not.
  /// Typing both as `TStr` reported every `Int32 == ' '` as
  /// "unsupported operand types for '==': 'int' and 'str'" -- 18 false
  /// positives on the WorkBuddy corpus, on code `moon check` accepts.
  ///
  /// A ONE-CHARACTER STRING literal is NOT a character literal, and the
  /// analyzer can no longer confuse the two: the 0424 test row "a type error
  /// inside a raise payload is reported (M4)" settles that `1 + "a"` IS an
  /// `OperatorMismatch`, and a length-based guess cannot tell `"a"` from
  /// `'a'` without breaking that row.
  EChar(String)
  EName(String)
  EList(Array[Expr])
  EUnary(UOp, Expr)
  EBin(BOp, Expr, Expr)
  /// A call `f(args)`. The third field is the ARGUMENT LABELS, one per
  /// argument, parallel to `args`: the parameter name for `f(name=…)` and for
  /// the `x~` shorthand, and `""` for a positional argument.
  ///
  /// This exists because MoonBit lets a call reorder named arguments freely,
  /// settled against `moon check`: given `fn f(intent~, label?, shortcut?,
  /// enabled?)`, the call `f(label=…, shortcut=…, intent=…)` is accepted. So
  /// the argument's INDEX is not the parameter's index whenever any argument
  /// is named. Without the labels the type lens compared `args[3]` against
  /// `params[3]` and reported `argument 4 … has incompatible type 'str';
  /// expected 'bool'` six times on `wzzc-dev/moui core/gesture.mbt:754`
  /// onward, where `description` is passed fourth and `enabled` is declared
  /// fourth.
  ECall(String, Array[Expr], Array[String])
  EField(Expr, String)
  EIndex(Expr, Expr)
  /// A METHOD call: `receiver.name(args)`.
  ///
  /// This node exists because `ECall` cannot hold it. `ECall`'s callee is a
  /// `String`, so it can name `f` but not `receiver.f`; and `EField(Expr,
  /// String)` is a field READ, which has no place to put the arguments. The
  /// receiver is therefore kept as a separate `Expr` rather than flattened
  /// into a name, and that is not cosmetic: the receiver is an evaluated
  /// expression and the whole binding analysis depends on reading it. Writing
  /// `out.write_string(s)` as `ECall("out.write_string", args)` would make the
  /// write to `out` invisible, and a local that exists only to be written to
  /// would then be reported unused.
  ///
  /// Until this existed, `parse_postfix` accepted only `EName` as a callee and
  /// reported `only named functions can be called` on `m.set(k, v)`, which is
  /// how a method call stopped the parse in most real files.
  ///
  /// The labels are `ECall`'s, carried for the same reason.
  EMethodCall(Expr, String, Array[Expr], Array[String])
  /// A `..` CHAIN LINK: `recv..name(args)`.
  ///
  /// THIS IS NOT A SPELLING OF `recv.name(args)`, and treating it as one was the
  /// reading the symbol's shape suggested and the corpus cannot refute. Settled
  /// against the toolchain in `_verify/settle_0465_dotdot_chain.ps1`, 13 rows,
  /// all controls held:
  ///
  ///     S::new()..get().v   ACCEPT      <- `get` returns Int, and this is S.v
  ///     S::new().get().v    REJECT(4028)  <- the `.` spelling of the same thing
  ///
  /// So `recv..name(args)` CALLS `name`, DISCARDS its result, and EVALUATES TO
  /// `recv`. The two rows above are the same expression spelled two ways and they
  /// disagree, which is the only thing that settles it: real code only chains
  /// methods that RETURN the receiver, so all 180 corpus sites are consistent with
  /// both readings and cannot tell them apart. `dd_arity` REJECTs with 4080, so the
  /// arguments are really bound and this is a call and not a projection;
  /// `dd_field` REJECTs `..v` on a field, so the link must be callable.
  ///
  /// IT CANNOT BE `EMethodCall` with the result ignored, and cannot be `EBin`
  /// either. Both would type the node by the METHOD's return type, and the settled
  /// value is the receiver's -- so every lens would be wrong about every one of the
  /// 33 corpus files while parsing all of them, which is worse than not reading
  /// them. The type lens returns the RECEIVER's type and the behavioral lens
  /// returns the RECEIVER's value; that is the claim, and the settle is the reason.
  ///
  /// WHAT IT DOES NOT COVER: the statement-level form
  ///
  ///     w
  ///     ..write(b"GET / HTTP/1.1\r\n")
  ///     ..write(self.headers)
  ///     .send_headers(extra)
  ///
  /// arrives with the receiver already consumed by the previous statement, so the
  /// parser can only offer `EBigInt` there -- the same stated limit the single-dot
  /// form at `parse_postfix_from`'s caller already carries. The receiver is still
  /// READ, because the previous statement walked it, so no name goes unreported; what
  /// is lost is its TYPE. The inline form (`output..write(name).write(":")`, 65
  /// sites across 29 files) goes through the ordinary postfix loop and keeps it.
  ///
  /// A MUTATING method is not modelled -- the value handed on is the receiver as it
  /// was read, and no write is recorded. That is the fail-toward-silence direction
  /// and is shared with `EMethodCall`.
  EDotDot(Expr, String, Array[Expr], Array[String])
  /// A list/set comprehension: `[ for pat in <sources> => body ]` and its
  /// block-bodied sibling `[ for pat in <sources> { body } ]`.
  ///
  /// This node exists because the two halves must BOTH be walked. Modelling a
  /// comprehension as a plain `EList` of the body alone leaves the iterable
  /// unvisited, so the parameter a comprehension most often iterates over
  /// (`[ for x in self => ... ]`) is never read and is reported unused. The
  /// `sources` are kept separate from `body` for the same reason: a
  /// comprehension is not a two-element list, and folding it into one would
  /// hand the type lens and the interpreter a list that never existed.
  ///
  /// 0504 -- THE GUARD IS CARRIED, AND IT IS THE THIRD FIELD. A comprehension
  /// may FILTER:
  ///
  ///     [ for entry in self.entries if entry is Some({ key, .. }) => key ]
  ///
  /// and the `if` is an EXPRESSION: the toolchain resolves it, evaluates it
  /// once per element, and the `is` binding it introduces is in scope for the
  /// body -- and for nothing else. Settled with the toolchain as the oracle in
  /// `_verify/settle_0504_comp_guard.ps1`, 18 rows.
  ///
  /// The parser used to read the guard and THROW IT AWAY, so the binding it
  /// introduced never reached this AST and the body's read of it was reported
  /// as an undefined variable -- on `moonbitlang/core`
  /// `hashset/hashset.mbt:382`, a file the toolchain compiles. The guard is
  /// therefore carried, between the iterable and the body, and it is OPTIONAL
  /// because most comprehensions have none.
  ///
  /// THE ORDER IS THE SCOPE. The guard reads the loop variables, and its own
  /// `is` binding must be live when the body is read -- so every lens walks
  /// the sources, then the guard, then the body.
  EComp(Array[String], Array[Expr], Expr?, Expr)
  /// A struct literal: `path { field: value, shorthand, }` where `path` is
  /// either empty (a plain literal) or a type name accumulated from the `::`
  /// fold — `Infer::{ ... }`, `Lexer::{ ... }`, `@report.Report::{ ... }`.
  ///
  /// The path is a TYPE NAME, not a binding, and walk must not resolve it as
  /// one: `Infer::{` opens the very definition of `ty_of` in this analyzer's
  /// own source, and reporting the type's own name as an undefined binding is
  /// exactly the class of self-report this node exists to stop. Shorthand
  /// fields are stored as `(name, EName(name))` — the value is a real
  /// expression, so a shorthand read still counts as a use of the name.
  EStruct(String, Array[(String, Expr)])
  /// A block used as an EXPRESSION: `let x = { .. }`. The block's value is its
  /// TAIL, so this is not the same node as `SBlock` — that one is a statement
  /// list with no value.
  ///
  /// WHY THE STATEMENTS ARE KEPT RATHER THAN COLLAPSED TO THE TAIL. Reducing
  /// `{ let y = 1; y + 1 }` to `y + 1` would delete the binding of `y`, and the
  /// name-resolution lens would then report `no visible binding for 'y'` on code
  /// `moon check` compiles. That is the 0467b defect arriving from a new
  /// direction: a finding invented by the reader, on a program that is fine.
  ///
  /// Settled in `_verify/settle_0468_let_block_rhs.ps1`: `{ 1 }`,
  /// `{ let y = 1; y + 1 }`, `{ }` and the nested `{ { 1 } }` are all ACCEPTed by
  /// the toolchain, and `{ a }` is a legal one-field struct literal — which is
  /// why the parser distinguishes the two BEFORE building either node.
  EBlock(Array[Stmt])
  /// A tuple expression, or the unit value: `(a, b)` is two elements and `()`
  /// is `ETuple([])`. A parenthesized GROUPING `(e)` is not a tuple and never
  /// becomes one — it yields `e` itself, so precedence and spans stay honest.
  ETuple(Array[Expr])
  /// An exclusive range expression `a..<b`, from the single `TRange` token.
  /// The inclusive spellings `a..<=b` and `a..=b` also become `ERange`, from
  /// `TRangeIncl`, and carry a notice saying the bound was not analysed;
  /// a bare `..` is not modelled and still errors.
  ERange(Expr, Expr)
  /// A REGEX LITERAL, `re"^a"`. The pattern text is carried, not analysed.
  ///
  /// It is its own node rather than a `TStr`-shaped string because a Regex is
  /// NOT a String: `let r : String = re"^a"` is REJECTed by the toolchain with
  /// 4014 (`_verify/settle_0494_parse_backlog.ps1` row `a5`), while
  /// `let r : Regex = re"^a"` is ACCEPTed (row `a2`). A literal spelled as a
  /// string would make the analyzer claim a type the toolchain refuses.
  ///
  /// The text is carried so that a reader can say WHAT was read, and the lenses
  /// treat it as a leaf of unknown type -- this model has no Regex type, and the
  /// honest answer for a type it cannot name is "unknown", not "String".
  ERegex(String)
  /// A REGEX CAPTURE, `re"..." as name`. The name is bound to the text the
  /// capture group matched.
  ///
  /// It is its own node rather than an `ECast` because the two are different
  /// claims: a cast says "this value has that type", and a capture says "this
  /// NAME is bound here". Read as a cast, the name was consumed as a TYPE and
  /// the binding was lost -- so `port_str` was reported `undefined name` at its
  /// use, on code `moon check` compiles
  /// (`async 0.22.4 src/http/request.mbt:59-65`).
  EAsBind(Expr, String)
  /// A tuple field access `pair.0`. The position is an Int literal the
  /// lexer emits as one token — the float probe means `x.0.1` arrives as a
  /// TFloat and reports honestly instead of misparsing. There is no tuple
  /// Ty to per-element, so the lenses type the base and leave the element
  /// unknown.
  ETupleField(Expr, Int32)
  /// An `is` test `base is Pattern`. The pattern is reduced AT PARSE TIME
  /// to the binding name it introduces — `TName(tag)` -> "tag", `TEOF` ->
  /// "" — and no lens ever sees pattern text: MoonBit string indexing is
  /// by byte, so pattern text would have to be re-lexed to be sliced
  /// safely. A pattern without a binding ("") is a pure test; or-patterns
  /// never reach here because match bodies are skipped whole.
  EIs(Expr, Array[String])
  /// A trait-object cast `base as &Trait`.
  ///
  /// Without this node the parser had no production for `as` at all: the
  /// postfix loop broke on it, the tail-expression reader then took `as` as
  /// the next statement, and the binding walk resolved it as an ordinary
  /// identifier and reported `undefined name 'as'` — a name that never
  /// existed, on a program `moon check` accepts with zero errors. Settled
  /// against the compiler in `_verify/settle_0428_cast.ps1`: three forms of
  /// `as &Trait` compile, while a bare `as` and `as <plain type>` do not.
  ///
  /// THE TARGET TYPE IS DELIBERATELY NOT CARRIED. `as` requires a trait
  /// object (`moon check` verbatim: "`Int` is not a trait object type, it
  /// cannot be used on the right hand side of `as`"), which makes the type
  /// look checkable — and it is not, because `IfaceSymTab` cannot tell a
  /// trait from a struct: `using @pkg { type View }`, a `trait` declaration
  /// and a `struct` declaration all land in the same `types` set. A check
  /// built on that table would report every cast to a struct type, and the
  /// only way to avoid that is to keep the type and not read it. Carrying
  /// it would be a field no lens can consult, so the node holds the operand
  /// alone — the same reason `ETupleField` keeps only the base. (`catch` no
  /// longer discards its handler; see `ECatch`.)
  ///
  /// The operand is NOT optional to the lenses: it is the evaluated
  /// expression, and walking it is what keeps `b as &Sink` from reporting
  /// the parameter `b` as never read. This is the `EComp` lesson — both
  /// halves must be walked or the side that is walked is the side that
  /// vanishes.
  ECast(Expr)
  /// `expr catch { pattern => body, ... }` — MoonBit's postfix error handling
  /// on a call, with the handler arms carried instead of discarded.
  ///
  /// THE BASE ALONE WAS NOT ENOUGH, and the measured cost of that is the only
  /// actionable finding wzzc-dev/moui had:
  ///
  ///     backend/macos/macos_native_ime.mbt:437:3
  ///     parameter 'prefix' may not be used (UnusedParam)
  ///
  /// `prefix` is read at line 442, inside `catch { err => { ... } }`. The
  /// postfix arm consumed the handler with `skip_braces`, so the only mention
  /// of `prefix` in the whole function was invisible and the parameter read as
  /// unused. `ECast` had already established the rule this node follows: the
  /// half that is not walked is the half that vanishes.
  ///
  /// THE ARMS ARE PARSED, NOT SKIPPED, and that is forced by the lenses rather
  /// than chosen. A handler body introduces pattern bindings; reading the body
  /// without introducing them manufactures `no visible binding for 'err'` on
  /// correct code, which is why the `try` arm in `parse_atom` skips its
  /// handlers whole. So each arm carries `bindings` and a real statement list,
  /// and the walker binds before it walks.
  ///
  /// WHAT THIS DOES NOT COVER: the STATEMENT-level `try { } catch { }`, which
  /// also skips its try body and is still `EBigInt` + a skip notice. Fixing
  /// that is a separate problem — it needs the try body's error semantics, not
  /// just its syntax — and conflating the two would have meant shipping a fix
  /// measured on the easy half only.
  ///
  /// THE NODE HAS THE BASE'S TYPE, NOT THE ARMS', and the compiler says so in
  /// one line of MoonBit (`_verify/settle_0439_catch.ps1`, case
  /// `NEG_arm_type`): `fallible(n) catch { _ => () }` is an `Int`, so wrapping
  /// it in `ignore(..)` is handed an Int where Unit is wanted and is rejected
  /// with 4014. That is why `types/infer.mbt` types the node as its base
  /// rather than joining the arms' types in — the join would be a claim about
  /// a value the language does not produce.
  ECatch(Expr, Array[CatchArm])
  ///
  /// `try expr catch { .. } noraise { pattern => body, .. }` — a SECOND handler
  /// block attached to a completed `try ... catch`.
  ///
  /// This is not a function, a macro or a decorator, and reading it as a name was
  /// producing `undefined name 'noraise'` on four sites: proton
  /// `facade_identity.mbt:99` and `:136`, `protocol_wbtest.mbt:5`, and async
  /// `network.mbt:68`. The measured corpus shape is
  ///
  ///     try validate_application_identifier(identifier) catch {
  ///       InvalidField(expectation~, ..) =>
  ///         Err(InvalidSetting(name="identifier", message=expectation))
  ///       error => Err(InvalidSetting(name="identifier", message=error.message()))
  ///     } noraise {
  ///       identifier => Ok(identifier)
  ///     }
  ///
  /// The grammar is SETTLED by the compiler rather than assumed --
  /// `_verify/settle_0441_noraise.ps1`, 8/8 as predicted with the positive
  /// control green:
  ///
  ///   - `noraise` REQUIRES a preceding `catch`. `try expr noraise { .. }` is
  ///     REJECTED. So the parser nests this inside its `catch` arm rather than
  ///     matching a bare keyword anywhere, which is both faithful and safe: a
  ///     user function named `noraise` cannot be swallowed by it.
  ///   - the arm list is the SAME grammar as `catch`: several arms, block or
  ///     expression bodies, optional `=>`.
  ///   - an empty `noraise { }` is REJECTED.
  ///   - `noraise`'s pattern binds the BASE'S RESULT VALUE, not the error --
  ///     `fallible(n) catch { _ => 0 } noraise { x => x + 1 }` type-checks, so
  ///     `x` is the `Int` the base produced on the no-raise path.
  ///
  /// The base is the `ECatch` node, not the original try expression, so this
  /// composes with the catch reading rather than re-walking it. It has the
  /// BASE's type for the same reason `ECatch` does -- the arms are alternative
  /// control paths, not extra operands.
  ENoRaise(Expr, Array[CatchArm])
  /// A `match` expression: the SUBJECT and the ARMS.
  ///
  /// 0502. Before this increment the node carried the subject alone, and the arms
  /// were consumed whole by `skip_braces` -- a region the frontend deliberately did
  /// not analyse, which put a HOLE in the frame of the enclosing function. That
  /// hole is what made the unused-local and unused-parameter families
  /// unobservable in every function that contained a `match`: one region anywhere
  /// took every conclusion the frame could support, and the corpora measured
  /// ZERO actionable findings across six of seven pinned trees because of it.
  ///
  /// THE ARMS ARE PARSED NOW, and the reason is the one `ECatch` already
  /// records: an arm body introduces pattern bindings, so reading the body
  /// without introducing them manufactures `no visible binding for 'x'` on
  /// correct code. Each arm carries `bindings` and a real statement list, and the
  /// walker binds before it walks.
  ///
  /// WHAT THE NODE STILL DOES NOT SAY: the match's VALUE. That value is the join
  /// of the arms' values, and this analyzer does not compute a join over a set of
  /// arms -- so `ty_of` answers `Unknown` and `eval` evaluates the subject for
  /// its effects and answers `ABottom`. Carrying the arms does not change that:
  /// the arms are READ, not JOINED.
  ///
  /// THE PRECEDENT IS `ECatch`, and the two differ in exactly the place that
  /// matters. `ECatch` TYPES as its base because `expr catch { .. }` really does
  /// produce the base's value when no arm matches. A `match` does NOT -- its value
  /// comes from the arms, which are the part this analyzer does not model. Same
  /// shape, opposite answer, and the reason they cannot share one variant.
  ///
  /// AN EMPTY ARM LIST MEANS THE ARMS WERE NOT READ, and the constructs that do
  /// that are a `lexmatch` -- whose arm bodies use `next`, which this frontend's
  /// statement grammar does not have -- and a `lexscan` whose arms the subset
  /// could not read (0615). A `match` with no arms is not MoonBit, so the two
  /// readings cannot be confused.
  EMatch(Expr, Array[MatchArm])
}

///|
#derive(Eq)
pub(all) struct Expr {
  span : @core.Span
  kind : EKind
}

///|
#derive(Eq)
pub(all) struct Param {
  name : String
  tyann : String
  /// True when a call may OMIT this parameter.
  ///
  /// TWO SPELLINGS MAKE A PARAMETER OMITTABLE, and both are settled against
  /// the toolchain (`moon check` 0.1.20261012, re-settled on 0.1.20261016 --
  /// see `_verify/settle_0490_resettle.ps1`):
  ///
  ///   - `name? : T` -- the OPTIONAL spelling. Settled ACCEPT: a call that
  ///     omits it compiles.
  ///   - `name~ : T = default` -- a LABELLED parameter with a DEFAULT value.
  ///     Settled ACCEPT: a call that omits it compiles. (The `= default` on a
  ///     POSITIONAL parameter is a different thing: the toolchain REJECTS it
  ///     with 3010, "Only labelled arguments can have default value".)
  ///
  /// The `~` on its own does NOT make a parameter omittable -- it changes HOW
  /// the parameter is passed, not WHETHER it is passed. A `~` parameter is a
  /// LABEL: it must be supplied BY LABEL, and a call that omits it is
  /// REJECTED with 4086, "The labels x~ are required by this function, but
  /// not supplied." A POSITIONAL pass is rejected too, with 4080 as well --
  /// the function "requires 0 positional arguments, but is given 1". Only
  /// `f(x=1)` is accepted.
  ///
  /// The `?` used to be consumed and discarded, and so was the default value,
  /// and the consequence was that the arity check could not tell "the call
  /// passed too few arguments" from "the call omitted the ones it may omit".
  /// Those are different things, and only the second one is legal MoonBit:
  /// `fn wire_string(value : Json?, allow_empty? : Bool = false)` is called
  /// as `wire_string(value)` throughout moui 0.1.12, and the check reported it
  /// as `no method matching wire_string(Any)`.
  omittable : Bool
  span : @core.Span
}

///|
#derive(Eq)
pub(all) struct ElseIf {
  cond : Expr
  body : Array[Stmt]
}

///|
/// One `catch` handler arm: `pattern => body`.
///
/// `bindings` are the names the PATTERN introduces, and they are a SUPERSET on
/// purpose. A constructor head (`Some(x)`), a tuple pattern (`(a, b)`) and an
/// alternate (`A | B`) all yield more names than they bind, and the extra ones
/// cannot produce a finding — `Walker::bind_pattern` puts them in the frame
/// without putting them in the audit list. The direction that matters is which
/// way the error goes: a name that should have bound and did not yields a false
/// `no visible binding`, and a name that bound and should not have yields
/// silence. Only one of those is a defect the user can hit.
///
/// `body` is a statement list even for `e => 0`, because the arm body may be a
/// block (`=> { ... }`) or a single statement (`=> return ""`, `=> 0`), and the
/// census says the single-statement form is the COMMON one — 45 of 54 handler
/// sites in moui, 273 of 323 in proton (`_verify/census_catch.ps1`). A
/// block-only representation would have modelled the rare form.
#derive(Eq)
pub(all) struct CatchArm {
  span : @core.Span
  bindings : Array[String]
  ///
  /// The arm's CONDITION -- `pattern if cond => body` -- and it is None for an
  /// arm without one.
  ///
  /// It is carried for the reason `MatchArm`'s `cond` is: the guard is real
  /// code whose reads are real. `catch { OsError(NotFound, ..) if allow_missing
  /// => () }` READS `allow_missing`, and a reader that took the guard's names
  /// for PATTERN NAMES made the parameter look unread -- which is exactly
  /// `parameter 'allow_missing' may not be used` on
  /// moonbitlang/core `async/fs/file.mbt:465`, on code `moon check` compiles.
  ///
  /// THE DIFFERENCE FROM `MatchArm` IS IN THE READER, and it was the whole
  /// defect: `Parser::parse_match_pattern` stops a pattern at a depth-zero
  /// `if` and the caller parses the guard as an expression, while
  /// `Parser::parse_catch_pattern` swept every name up to the `=>` -- so the
  /// guard's names became bindings, and a binding is not a read.
  cond : Expr?
  body : Array[Stmt]
}

///|
/// A `match` arm: `pattern => body`.
///
/// It is NOT `CatchArm`, and the difference is in the READER rather than in the
/// shape. A catch arm's pattern is read by `Parser::parse_catch_pattern`, which
/// stops at a `{` that opens at depth zero; a match arm's pattern is read by
/// `Parser::parse_match_pattern`, which tracks braces as well, because a match
/// arm's pattern can be a STRUCT pattern -- `Point { x, y }` -- and the catch
/// reader stops at that `{` and loses every name after it. Two arms with the
/// same shape and different patterns behind them get two names, so that a reader
/// of either one knows which rule produced its `bindings`.
///
/// `bindings` are the names the PATTERN introduces, and they are a SUPERSET on
/// purpose, for the reason `CatchArm`'s are: a constructor head (`Some(x)`), a
/// tuple pattern (`(a, b)`), a struct pattern (`Point { x, y }`) and an alternate
/// (`A | B`) all yield more names than they bind, and the extra ones cannot
/// produce a finding -- `Walker::bind_pattern` puts them in the frame WITHOUT
/// putting them in the audit list. The direction that matters is which way the
/// error goes: a name that should have bound and did not yields a false `no
/// visible binding`, and a name that bound and should not have yields silence.
/// Only one of those is a defect the user can hit.
///
/// `body` is a statement list, because the arm body may be a block (`=> { .. }`)
/// or a single statement (`=> return ""`, `=> 0`).
///
/// `cond` is the arm's CONDITION -- `pattern if cond => body` -- and it is
/// None for an arm without one. It is carried because the guard is real code
/// whose reads are real: `Some(v) if v >= 32 => v` reads `v`, and an arm whose
/// guard was not read would report a live binding as dead.
///
/// THE FIELD IS NOT CALLED `guard`, and that is not a style choice: `guard` is
/// a RESERVED WORD in MoonBit, and the compiler rejects it as a field name
/// (`Parse error, unexpected token 'guard', you may expect id`).
///
/// The guard is separate from the body and not a statement because it is not
/// one: it is an EXPRESSION whose value decides whether the arm matches, and
/// it runs before the body. Keeping it in the body would have made it a
/// statement of the enclosing function.
#derive(Eq)
pub(all) struct MatchArm {
  span : @core.Span
  bindings : Array[String]
  cond : Expr?
  ///
  /// The names a `with` CONSTRAINT READS: `pattern with x = EXPR` reads the
  /// names of `EXPR`.
  ///
  /// THE LEFT-HAND SIDE IS A PATTERN BINDING and rides in `bindings` beside
  /// the rest of the pattern's names, because that is what it is: `with t =
  /// default` binds `t` to the matched value and CONSTRAINS it to equal
  /// `default`. The right-hand side READS, and a reader that treated it as a
  /// pattern binding would leave the name it reads -- a parameter, usually --
  /// with no read at all.
  ///
  /// Measured: moonbitlang/core `builtin/option.mbt:50`
  /// (`Some(t) | (None with t = default) => t`), `builtin/result.mbt:92`,
  /// `builtin/arrayview.mbt:282,329` and `builtin/help_render.mbt:320`
  /// (which carries TWO constraints in one `with`).
  reads : Array[String]
  body : Array[Stmt]
}

///|
#derive(Eq)
pub(all) enum SKind {
  SExpr(Expr)
  /// let name (: T)? = init — tyann "" means unannotated
  SLet(String, String, Expr)
  /// assignment; target is EName / EField / EIndex / ETupleField
  SAssign(Expr, Expr)
  SIf(Expr, Array[Stmt], Array[ElseIf], Array[Stmt]?)
  SWhile(Expr, Array[Stmt])
  SFor(String, @core.Span, Expr, Array[Stmt])
  ///
  /// `while cond { .. } nobreak { .. }` -- a block that runs when the loop
  /// finishes WITHOUT taking a `break`.
  ///
  /// Measured false positive: proton `internal/bridge_admission_test/main.mbt:20`
  /// reported `undefined name 'nobreak'`, on code `moon check` accepts.
  ///
  ///     while true {
  ///       while runtime.poll_event() is Some(event) {
  ///         if event.bridge_request() is Some(request) {
  ///           assert_eq(request.op, "app:probe")
  ///           return request
  ///         }
  ///       }
  ///       @async.sleep(5)
  ///     } nobreak {
  ///       fail("unreachable")
  ///     }
  ///
  /// The grammar is SETTLED by the compiler, `_verify/settle_0443_nobreak.ps1`,
  /// 10/10 with the positive control green:
  ///
  ///   - it is a postfix on a LOOP -- `while` and `for` both accept it, and the
  ///     compiler REJECTS `expr nobreak { .. }` with no loop at all.
  ///   - the body is a STATEMENT LIST, not an expression: `nobreak { 1 }` is
  ///     rejected with 4139, a value in statement position cannot be dropped.
  ///     This is a different shape from `noraise`, which takes an arm list.
  ///   - an EMPTY `nobreak { }` is ACCEPTED -- unlike `noraise { }`, which is
  ///     rejected. The two constructs are easy to assume identical and are not.
  ///
  /// The loop is carried as a CHILD rather than flattened, because the block runs
  /// once AFTER the loop completes, not on each iteration. Splicing its
  /// statements into the loop body would model it as per-iteration, which is a
  /// claim about execution the analyzer does not make anywhere else.
  SNoBreak(Stmt, Array[Stmt])
  SReturn(Expr?)
  /// `raise E` / `raise E(payload)` / bare `raise` — a statement that
  /// propagates an error and never produces a value.
  ///
  /// Deliberately NOT `SReturn`: three lenses would read it wrongly. `infer`
  /// joins a returned expression's type into the inferred return type
  /// (`SReturn(Some(e)) => acc = ty_join(acc, self.ty_of(e, TUnknown))`), so
  /// the error CONSTRUCTOR's type would be joined into what the function
  /// returns. `interp` pushes the operand into `ret_vals`, inventing a value
  /// that `raise` never produces. What a raise shares with a bare `return` is
  /// only the divergence, which is exactly what `SRaise` keeps and nothing
  /// else. The operand is still walked and type-checked, so a real defect
  /// inside `raise E(bad_call)` still reports.
  SRaise(Expr?)
  /// `break` / `continue` -- WITH the values they carry, if any.
  ///
  /// MoonBit's `break` and `continue` may CARRY VALUES, and the values are
  /// the loop variables' new values:
  ///
  ///     let i = for m = n, i = 0; m > 0; {
  ///       continue m >> 60, i + 1
  ///     } nobreak {
  ///       i
  ///     }
  ///
  /// The values used to be parsed as a BLOCK -- `SBlock([SContinue, SExpr(a),
  /// SExpr(b)])` -- so the interpreter saw the terminator and then the carried
  /// values as ORDINARY STATEMENTS AFTER IT, and reported `unreachable code`
  /// on the first of them. MEASURED: 25 findings on three corpora, every one
  /// of them a false positive on code `moon check` accepts:
  ///
  ///     moonbit_image  bmp.mbt:373   no -- `unreachable code` on `continue p, r, c, vr`
  ///     async          conn.mbt:389  the same shape
  ///
  /// The values belong to the TERMINATOR and not to the block around it, which
  /// is why they are a payload here rather than sibling statements.
  ///
  /// An EMPTY array is the bare form: `break` and `continue` with no value.
  SBreak(Array[Expr])
  SContinue(Array[Expr])
  /// A C-STYLE `for`'s UPDATE clause -- `for i = 0; i < n; i = i + 1 { .. }`.
  ///
  /// The clause used to be APPENDED to the loop body as ordinary statements,
  /// which made it a sibling of the body -- and a `continue` in the body made
  /// the update clause look like dead code.
  ///
  /// IT IS NOT DEAD CODE, and that is a measurement rather than an opinion.
  /// MoonBit's `continue` in a C-style `for` RUNS the update clause and
  /// repeats the loop; `_verify/settle_0495_perfunction.ps1` settles it by
  /// RUNNING a program that prints `i=0 i=1 i=2 i=3` and finishes, which is
  /// only possible if the update ran on the `continue`.
  ///
  /// MEASURED, moonbitlang/async 0.22.4
  /// `src/socket/addr_utils.mbt:262`:
  ///
  ///     for i = 0, zero_group_start = 0; i < 8; i = i + 1 {
  ///       if addr[i * 2] == 0 && addr[i * 2 + 1] == 0 {
  ///         continue
  ///       } else {
  ///         add_zero_group(zero_group_start, i)
  ///         continue i + 1, i + 1
  ///       }
  ///     } nobreak {
  ///       add_zero_group(zero_group_start, i)
  ///     }
  ///
  /// The `i = i + 1` on the header line was reported `unreachable code`.
  ///
  /// ITS OWN NODE rather than a plain statement, because the interpreter has
  /// to tell the update clause from a statement that FOLLOWS a `continue` --
  /// and the first is reached and the second is not. A flag on `SBlock` would
  /// have to be threaded through every reader anyway, and the moment one of
  /// them forgets to check it, the failure is silent: a dead update clause
  /// and a live one look the same in the tree.
  SForUpdate(Array[Stmt])
  /// The body's OWN trailing expression — MoonBit's tail value.
  /// `fn f() -> Int { 1 }` is a function that RETURNS 1; before this node it
  /// was an `SExpr`, and `SExpr` discards its value (`Interp::exec_stmt`
  /// evaluates it and drops the result into `let _`). So `ret_vals` stayed
  /// empty, `join_vals([])` returned `None`, and the function reported itself
  /// as `f() -> None` — a claim about understanding that was simply false.
  ///
  /// Its own node rather than a flag on `SExpr`, for the `SRaise` reason: the
  /// two statements are read by different lenses in different ways. Walking is
  /// identical, but the type lens must JOIN a tail expression into the
  /// inferred return type and the behaviour lens must RECORD its value, while
  /// neither may do either for a non-final expression statement. A flag would
  /// have to be threaded through all three anyway, and the moment one of them
  /// forgets to check it, the failure is silent: `None` is a perfectly
  /// well-formed return type.
  ///
  /// Only a FUNCTION body has one. `parse_block` takes `fn_body` for exactly
  /// that reason: the same block parser reads loop bodies, `if` arms and bare
  /// blocks, and a trailing expression in any of those is an ordinary
  /// expression statement whose value goes nowhere.
  STail(Expr)
  /// top-level only: fn name(params) -> T { body }
  SFunc(String, Array[Param], String, Array[Stmt], @core.Span)
  /// `let (a, b) = expr` — a tuple destructuring let. FLAT only: a nested
  /// pattern like `let (a, (b, c)) = ...` is not modelled and still errors.
  /// Each name binds the type of the init expression as a whole; the subset
  /// has no tuple types, so per-element types are unknown and no claim is
  /// made that would need one.
  SLetDestruct(Array[String], Expr)
  /// A named function defined INSIDE a block: `fn go(n : Int) -> Int { ... }`.
  /// It owns a scope exactly like SFunc but lives in a statement list, so it
  /// is its own statement kind rather than an SFunc (whose contract says
  /// top-level only) smuggled into a body.
  SLocalFunc(String, Array[Param], String, Array[Stmt], @core.Span)
  /// A bare `{ ... }` block in statement position — an inner block of a
  /// `fn main` body, a test block. It is a plain statement list: the
  /// lenses treat it exactly like an `if` body (no new scope), because
  /// the binding analysis is not flow-scoped anywhere else either.
  SBlock(Array[Stmt])
}

///|
#derive(Eq)
pub(all) struct Stmt {
  span : @core.Span
  kind : SKind
}

///|
/// One `.mbtx` script import entry. The official entry grammar (script-mode
/// docs) is `"path" [@alias] [*]` — a quoted path with two optional TRAILING
/// modifiers, in that order. The docs also state the alias stays available
/// alongside import-all (both `Queue` and `@q.Queue` resolve), so alias+star is
/// its own shape rather than "an alias then a star".
#derive(Eq)
pub(all) enum ImportSpec {
  /// "moonbitlang/core/list"
  IImport(String)
  /// "moonbitlang/core/list" @ls
  IAliased(String, String)
  /// "moonbitlang/core/queue" * — import-all, script-only per the docs
  IStar(String)
  /// "moonbitlang/core/queue" @q *
  IAliasedStar(String, String)
}

///|
/// The quoted package path, whichever modifiers follow it.
pub fn ImportSpec::path(self : ImportSpec) -> String {
  match self {
    IImport(p) | IStar(p) => p
    IAliased(p, _) | IAliasedStar(p, _) => p
  }
}

///|
/// The `@alias`, or "" when the entry carries none (default alias).
/// Named `alias_name` because `alias` is a reserved keyword in MoonBit.
pub fn ImportSpec::alias_name(self : ImportSpec) -> String {
  match self {
    IAliased(_, a) | IAliasedStar(_, a) => a
    IImport(_) | IStar(_) => ""
  }
}

///|
/// Whether the entry is import-all (`*`), which brings every definition of the
/// package into scope.
pub fn ImportSpec::is_star(self : ImportSpec) -> Bool {
  match self {
    IStar(_) | IAliasedStar(_, _) => true
    IImport(_) | IAliased(_, _) => false
  }
}

///|
/// Canonical rendering — the path, then the alias as `@alias`, then ` *`.
/// Deterministic, so it can be compared and re-parsed safely.
pub fn ImportSpec::render(self : ImportSpec) -> String {
  match self {
    IImport(p) => p
    IStar(p) => "\{p} *"
    IAliased(p, a) => "\{p} @\{a}"
    IAliasedStar(p, a) => "\{p} @\{a} *"
  }
}

///|
/// The kind of a TYPE DECLARATION.
///
/// 0648. Four declaration forms, and they differ in what a CYCLE among them
/// means, which is why the kind is kept rather than flattened:
///
///   * `TAlias` -- `type A = B`. A cycle among aliases is a cycle the
///     TOOLCHAIN rejects outright: `moon check` says "Found cycle A -> B -> A
///     in `type alias` declaration" and exits non-zero (MEASURED, 0648).
///   * `TEnum` / `TStruct` / `TSuberror` -- a cycle among these is an ordinary
///     INDUCTIVE type. `enum Tree { Leaf(Int), Node(Tree, Tree) }` is what
///     MoonBit is FOR, and `moon check` accepts it (MEASURED, 0648).
///
/// The distinction is the whole reason the analyzer reads type declarations at
/// all: before 0648 it read none of them, so it could not tell these two apart
/// -- and a recursive type was indistinguishable from a plain one.
#derive(Eq)
pub(all) enum TypeKind {
  TStruct
  TEnum
  TAlias
  TSuberror
}

///|
/// A TYPE DECLARATION, as the frontend READ it.
///
/// 0648. Before this node there was nowhere for a type declaration to live:
/// `Module` had a `body` of statements and an `imports` list, and the frontend
/// SKIPPED `struct` / `enum` / `type` / `suberror` at the token level, keeping
/// only the constructor NAMES (`harvest_ctors`). So the part of the
/// declaration that says "this type is recursive" -- the PAYLOAD, where
/// `Node(Tree, Tree)` names the type being declared -- was thrown away with
/// the rest of it.
///
/// `refs` holds the type NAMES the declaration MENTIONS: a payload's type
/// names, a struct field's type names, an alias's right-hand side. They are
/// NAMES and not parsed types, because the type graph is built over names --
/// and a name that is not a declared type of this module is not a node of it.
/// A name in a non-type position (a field called `Tree`, a constructor called
/// `Tree`) is therefore NOT collected, which is the difference between this
/// and a token scan: a token scan would read the constructor `B` in
/// `enum A { B }` as a reference to a type `B` and could invent a cycle.
#derive(Eq)
pub(all) struct TypeDecl {
  name : String
  kind : TypeKind
  /// The type names this declaration mentions, in source order and without
  /// repeats.
  refs : Array[String]
  span : @core.Span
}

///|
#derive(Eq)
pub(all) struct Module {
  body : Array[Stmt]
  /// `.mbtx` script imports from the leading `import { ... }` block(s),
  /// recorded but NOT resolved — the subset analyzes one self-contained file
  /// at a time. Empty for package sources (`.mbt`).
  imports : Array[ImportSpec]
  /// 0648. The TYPE DECLARATIONS the frontend read: `struct`, `enum`, `type`
  /// (an alias) and `suberror`, in source order.
  ///
  /// Reading them is NOT analysing them. The declaration body is still not
  /// modelled -- a constructor is still a name of unknown type, a field is
  /// still not a binding -- so the scope-limit notice for each declaration
  /// stands. What changed is that the SHAPE of the declaration is now
  /// available, which is what lets the type lens build the type graph and
  /// say whether it has a cycle.
  types : Array[TypeDecl]
}

///|
/// The base symbol of an assignment target:
/// `a.b.c = v` / `a[i] = v` peel to `a`; the field/index positions are not
/// variables.
pub fn Expr::assigned_base(self : Expr) -> String? {
  match self.kind {
    EName(n) => Some(n)
    EField(base, _) => base.assigned_base()
    EIndex(base, _) => base.assigned_base()
    ETupleField(base, _) => base.assigned_base()
    _ => None
  }
}

///|
pub fn Expr::is_valid_target(self : Expr) -> Bool {
  match self.kind {
    EName(_) | EField(_, _) | EIndex(_, _) | ETupleField(_, _) => true
    _ => false
  }
}

///|
/// Whether this expression names a PACKAGE rather than a value.
///
/// `@core` has no binding in the file under analysis: it is an import alias.
/// So `@core.snapshot_vst(self.vst)` is a qualified call, and resolving the
/// receiver would report `no visible binding for '@core'` on correct code.
/// The walk consults this before reading a method-call receiver; the `@`
/// prefix is what distinguishes the two, because a bare name is always a
/// binding and `@`-prefixed is always an import.
pub fn Expr::is_qualifier(self : Expr) -> Bool {
  match self.kind {
    EName(n) => n.has_prefix("@")
    EField(base, _) => base.is_qualifier()
    _ => false
  }
}
