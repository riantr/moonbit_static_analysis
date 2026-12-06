// infer: the type lens's expression walk. Scopes mirror the structural
// lens's frames (module frame 0, function frames 1..) — but the tables were
// already built by `walk`, so this is annotation + inference only.

///|
priv struct Infer {
  /// per-frame symbol types; frame 0 = module
  frames : Array[Map[String, Ty]]
  annos : Array[Map[String, Bool]]
  builtins : Map[String, Ty]
  /// names declared in `.mbti` files of OTHER modules/packages; a hit
  /// returns TUnknown (types) or TFunc(name, [TUnknown], TUnknown) (values)
  /// so the type lens does not also fire FUndefinedName
  extern_iface : @core.IfaceSymTab
  /// Same rule as the structural lens: on a file the frontend did not finish,
  /// an unresolved name proves nothing. This lens keeps its OWN frame copy, so
  /// without the flag it would report the same unprovable name the structural
  /// lens has already decided to stay silent about.
  partial : Bool
  sigs : Array[Sig]
  findings : Array[@report.Report]
  vst : Array[@core.Frame]
  /// 0507. The calls this lens could NOT check, because it could not read the
  /// callee's signature: a name known only from a `.mbti` of another package,
  /// a method call, and a `..` chain link. Each of them is a real call whose
  /// arguments are unchecked, and today that silence is indistinguishable
  /// from "there was nothing to check". The count is the disclosure that
  /// stops the two from reading the same.
  ///
  /// 0521. THIS ONE COUNTS VISITS, NOT SITES, and it keeps doing so on purpose.
  /// Its printed value (`unchecked=` on the CLEAN/PARTIAL/FOUND and SUMMARY
  /// lines) has been published for eight releases and is pinned by the corpus
  /// stages, so re-basing it belongs to its own re-measure, not to a release
  /// that added a denominator. The two counters beside it ARE site-based, so
  /// `n_calls - n_checked` and `n_unchecked` are NOT arithmetically related --
  /// a tail call makes the visit count larger. `metrics_lines` says so on the
  /// line it prints, rather than leaving a reader to subtract them and conclude
  /// the analyzer counted wrong.
  mut n_unchecked : Int32
  /// THE DENOMINATOR, and the outcomes that are not "unchecked".
  ///
  /// 0521. `n_unchecked` on its own is a number with no scale: "12 calls were
  /// not checked" says nothing without how many calls there were. But its
  /// honest complement is not one more counter either -- a call has FOUR
  /// outcomes in this lens, and collapsing them would invent a ratio:
  ///
  ///   checked       the signature was read and the arguments were matched
  ///                 against it (`Some(TFunc(..))`)
  ///   unchecked     the call is real and the signature was never read
  ///                 (`TUnknownFn`, and every method call)
  ///   not-callable  the callee resolved to something that is not a function,
  ///                 and is reported as such
  ///   unresolved    the name did not resolve at all -- `UndefinedName`
  ///                 already speaks to that, and it is a different claim
  ///
  /// `n_calls` counts every call SITE the lens saw, so
  /// `n_calls - n_checked` is exactly the last two classes. Adequacy is
  /// `n_checked / n_calls`: the share of call sites whose arguments this lens
  /// actually verified.
  ///
  /// SITES, NOT VISITS, and that distinction is measured rather than assumed.
  /// A call in a block's TAIL position is typed twice: once when the walk
  /// types the block's statements (`self.ty_of(s, TUnknown)`), and once again
  /// as the block's tail (`STail(t) => tail_ty = self.ty_of(t, hint)`), which
  /// needs the hint to check the returned value. Probed 2026-11-07 with three
  /// one-file fixtures:
  ///
  ///   `{ f() }`                        sites=1  visits=2
  ///   `{ f(); f() }`                   sites=2  visits=3
  ///   `{ f(); f(); let x = 1; ignore(x) }`  sites=3  visits=4
  ///
  /// Every fixture is exactly one visit above its site count, and the extra is
  /// always the tail. A ratio over visits would therefore charge the tail
  /// twice and report a different adequacy figure for the same source
  /// depending on where its calls happened to sit -- so the counters below are
  /// gated on `mark_site`, which recognises the second visit of one node by
  /// its span. THE TYPING ITSELF IS NOT CHANGED: the tail is still typed twice
  /// (the hint-driven pass is what reports a wrong returned value), only the
  /// COUNTING happens once per site.
  mut n_calls : Int32
  mut n_checked : Int32
  /// 0603. THE CALLS WHOSE TARGET IS RESOLVABLE -- the cross-file calls this
  /// lens could not check, whose callee the `.mbti` DECLARES A SIGNATURE FOR.
  ///
  /// AND THIS IS THE DECK'S p.35 SHAPE: "When string arguments cannot be
  /// resolved statically, infer the reflective targets at their usage points!"
  /// The target was resolvable all along -- the `.mbti` carries the parameter
  /// list -- and what was missing was the reading of it.
  ///
  /// IT COUNTS VISITS, like `n_unchecked` beside it, because it is counted in
  /// the same place. The pair below is the deck's p.40 pair: how many targets
  /// were inferred, and how many of them were RIGHT.
  mut n_sig_available : Int32
  /// 0603. How many of those targets' DECLARED ARITY agrees with the call's own
  /// argument count.
  ///
  /// AND IT IS THE PRECISION FIGURE. "Infer 50 reflective target methods and 48
  /// methods are true!" -- the deck counts the inferences and then counts how
  /// many were right, because an inference with no precision is a guess. So the
  /// two are counted together and printed together: a signature that disagrees
  /// with the call is a signature the analyzer would have MIS-checked.
  ///
  /// IT IS A COUNT, NOT A CHECK. The signature is read here so the analyzer can
  /// say how much of its own silence is removable; turning it into an argument
  /// check is a change to what the analyzer FINDS, and that belongs to a release
  /// that re-measures the corpora rather than to the increment that made the
  /// signature reachable.
  mut n_arity_agrees : Int32
  /// 0616. THE SPLIT OF `n_calls - n_checked`, FIVE counters, one per reason.
  ///
  /// THE NUMBER WAS ONE, AND THE SENTENCE NAMED TWO. `n_calls - n_checked` is
  /// the set of call SITES this lens visited and did not verify, and for eight
  /// releases both the printed line and the doc beside it said it was TWO
  /// classes: "callee not callable, or name unresolved". MEASURED 0616-11-21,
  /// one construct per file against a baseline of one checkable call, the
  /// remainder has FIVE reasons:
  ///
  ///   n_unknown_fn     the callee resolved to a CROSS-FILE VALUE whose
  ///                    signature was never read (a `.mbti` name)
  ///   n_not_callable   the callee resolved to something that is NOT a function
  ///                    -- and this one REPORTS (FOpMismatch)
  ///   n_unresolved     the name did not resolve at all -- and this one reports
  ///                    too (FUndefinedName, demoted to a notice in 0508)
  ///   n_method_call    a METHOD call: this lens has no signature for a method
  ///   n_dotdot_call    a `..` chain link: this lens has no signature for it
  ///
  /// THE TWO THE SENTENCE NAMED ARE THE TWO THAT SPEAK. The other three are
  /// SILENT, and they are the majority. So the published remainder was mostly
  /// the classes nobody could name, and a reader could not tell which.
  ///
  /// SITE-BASED, like `n_calls` and `n_checked`: a call in a block's tail
  /// position is typed twice and is one site. The five sum to the remainder,
  /// and the sum is printed so a reader can check it.
  mut n_unknown_fn : Int32
  mut n_not_callable : Int32
  mut n_unresolved : Int32
  mut n_method_call : Int32
  mut n_dotdot_call : Int32
  /// The call sites already counted, keyed by the node's own start position.
  /// Two distinct call sites cannot share one: a start line and column
  /// identify a node in a file, which is what makes the span a safe key.
  seen_sites : Map[Int64, Bool]
}

///|
/// The structural lens's per-function declaration table is NOT carried here.
/// It was a `Map` keyed by function name, so two `#cfg` variants of one
/// function shared one table and the second overwrote the first — the same
/// defect `walk.WalkResult.fn_bindings` had, in the type lens. It is now
/// indexed by position and passed to `run_fn` by its caller, which is the only
/// place that knows the index.
fn new_infer(extern_iface : @core.IfaceSymTab, partial : Bool) -> Infer {
  // Every ambient name seeds the table as TUnknown. The three that follow are
  // then overwritten with their real signatures so `len(x)` still infers Int
  // and a bad call to `abs` is still caught. Before this, the table held only
  // those three and the type lens re-reported the ambient names the walk
  // already suppressed, from its own private copy of the list.
  let builtins : Map[String, Ty] = Map([])
  for n in @core.ambient_names() {
    if !builtins.contains(n) {
      builtins.set(n, TUnknown)
    }
  }
  // 0664. AN AMBIENT NAME WHOSE SIGNATURE IS READABLE IS A FUNCTION OF THAT
  // ARITY, NOT A VALUE OF UNKNOWN TYPE.
  //
  // THE AMBIENT TABLE EXISTS TO SUPPRESS "no visible binding", and it types
  // every name it holds as `TUnknown`.  A CALL to such a name therefore
  // resolved to "a value whose type we could not determine", which the type
  // lens counts as `not-callable` and can never check: the arguments are
  // matched against no signature, because there is none to match them
  // against.
  //
  // BUT THE SIGNATURE IS OFTEN READABLE, AND IT WAS THERE ALL ALONG.  A
  // `.mbti` declares the PARAMETER LIST -- `pub fn Array::make(Int32, T) ->
  // Self[T]` carries it -- and the reader keeps it (`IfaceSymTab.sigs`).  So
  // the table can say how many arguments the callee takes, and a call to an
  // ambient name with a readable signature CAN BE CHECKED against it.
  //
  // MEASURED on a 41-project corpus (1156 files, 23394 call sites, the
  // analyzer's own `--extern-iface-dir` convention): 1088 of the 3897
  // `not-callable` sites name one of 31 ambient names the toolchain's own
  // core interfaces declare with a signature -- `println` (473 sites),
  // `ignore` (234), `Array::make` (88), `FixedArray::make` (70),
  // `Bytes::from_array` (61), `Map::new` (28), and 25 more.  Those 1088
  // were calls the analyzer COULD have checked and did not, and they are the
  // whole of the `ambient` share of that bucket.
  //
  // WHY THIS IS SAFE, and none of it is a guess:
  //
  //  - The PARAMETER TYPES stay `TUnknown`, so the argument-TYPE check
  //    cannot fire: `ty_assignable(_, TUnknown)` is true.
  //  - The arity check fires only when `args > params`, and a `.mbti`
  //    declares an OPTIONAL parameter as `capacity? : Int32` -- still one
  //    parameter -- so the declared arity is an UPPER BOUND on what a call
  //    may pass.  An inflated bound is the safe direction: it can fail to
  //    check a call, never accuse one.
  //  - A CONSTANT is never callable, so a name the table holds as a const
  //    keeps its `TUnknown` and is not turned into a function.
  //
  // This runs BEFORE the three explicit types below, so `print`, `len` and
  // `abs` keep the signatures this table has always given them: they are
  // compiler special forms, not ordinary functions.
  for n in @core.ambient_names() {
    if !extern_iface.is_const(n) {
      match extern_iface.sig(n) {
        Some(sg) =>
          builtins.set(
            n,
            TFunc(n, [], Array::make(sg.arity(), TUnknown), TUnknown),
          )
        None => ()
      }
    }
  }
  builtins.set("print", TFunc("print", [], [TUnknown], TNone))
  builtins.set("len", TFunc("len", [], [TUnknown], TInt))
  builtins.set("abs", TFunc("abs", [], [TInt], TInt))
  Infer::{
    frames: [Map([])],
    annos: [Map([])],
    builtins,
    extern_iface,
    partial,
    sigs: [],
    findings: [],
    vst: [],
    n_unchecked: 0,
    n_calls: 0,
    n_checked: 0,
    n_sig_available: 0,
    n_arity_agrees: 0,
    n_unknown_fn: 0,
    n_not_callable: 0,
    n_unresolved: 0,
    n_method_call: 0,
    n_dotdot_call: 0,
    seen_sites: Map([]),
  }
}

///|
fn Infer::declare_sym(
  self : Infer,
  b : @walk.Binding,
  ty : Ty,
  annotated : Bool,
) -> Unit {
  let fi = self.frames.length() - 1
  self.frames[fi].set(b.name, ty)
  self.annos[fi].set(b.name, annotated)
}

///|
fn Infer::lookup(self : Infer, name : String) -> Ty? {
  let mut i = self.frames.length() - 1
  while i >= 0 {
    match self.frames[i].get(name) {
      Some(t) => return Some(t)
      None => i -= 1
    }
  }
  match self.builtins.get(name) {
    Some(t) => Some(t)
    None =>
      // Cross-file names from .mbti: a type hit returns TUnknown (the
      // annotation `let x : Foo = ...` parses `Foo` as TUnknown anyway, so
      // this keeps the type lens's treatment of unknown types consistent);
      // a value hit returns TUnknownFn — we know the name IS a value but not
      // what it takes, so the call handler must check neither the argument
      // types nor the arity against it. Names present in BOTH sets are
      // returned as values, because the call shape (`Foo(...)`) is the user's
      // actual intent and the ECall handler is the one that would otherwise
      // fire FOpMismatch on a TUnknown type.
      //
      // Measured on 0.4.4 against moonbitlang/core: this used to return
      // `TFunc(name, [TUnknown], TUnknown)`, and the one-element parameter
      // list was documented as deliberate ("the arity check still fires past
      // 1 arg"). It is not sound, and the reason it was written down was a
      // sentence that was WRONG: "a `.mbti` gives us the NAME, never the
      // parameter list". The `.mbti` GIVES THE PARAMETER LIST --
      // `pub fn action_mask_to_action_vec(UInt) -> Array[Action]` carries it,
      // and the corpus's own interfaces carry it on thousands of method
      // signatures. So every cross-file call with two or more arguments
      // reported "too many arguments to 'f': expected 1, got 2". 12 of those
      // on a clean 882-file stdlib that `moon check` accepts with 0 errors.
      //
      // 0603. THE SENTENCE IS CORRECTED AND THE LIST IS KEPT. The `.mbti`
      // reader now keeps the parameter list, in `IfaceSymTab.sigs`, and the
      // lens counts how many of the calls it could not check have a target
      // whose arity it can read -- the deck's p.35, "infer the reflective
      // targets at their usage points". The lens still returns `TUnknownFn`
      // here, because turning the signature into a CHECK is a change to what
      // the analyzer FINDS, and that belongs to a release that re-measures
      // the corpora.
      if self.extern_iface.has_value(name) {
        // A cross-file CONSTANT is a value we know is not callable. Typing it as
        // `TUnknownFn` made ordinary arithmetic on it an operator mismatch —
        // `3.0F * hz` on a `const hz` from another package, reported as
        // "unsupported operand types for '*': 'float' and 'fn hz (signature not
        // read)'". `TUnknown` still claims no type; it just does not claim
        // callability, and it absorbs instead of firing.
        if self.extern_iface.is_const(name) {
          Some(TUnknown)
        } else {
          Some(TUnknownFn(name))
        }
      } else if self.extern_iface.has_type(name) {
        Some(TUnknown)
      } else {
        // A qualified path whose TAIL is a known name. `Layer::ReLU` is a unit
        // enum variant: the harvest binds the bare `ReLU`, not the whole path,
        // so the full-name lookup above misses it while the payload variant
        // beside it (`Layer::Conv2d(p)`) resolves. Reached only after the whole
        // path failed, so it cannot shadow a name that resolves on its own.
        let tail = @core.path_tail(name)
        if tail == "" || tail == name {
          None
        } else {
          self.lookup(tail)
        }
      }
  }
}

///|
fn Infer::report(
  self : Infer,
  family : @core.Family,
  msg : String,
  sp : @core.Span,
) -> Unit {
  self.findings.push(@report.Report::{
    family,
    lenses: [@core.LType],
    message: msg,
    span: sp,
    vst: @core.snapshot_vst(self.vst),
  })
}

///|
/// Has this call SITE been counted already? Records it on the first visit and
/// answers false afterwards.
///
/// The span is the identity of an AST node, and that is what makes this sound:
/// two distinct call sites cannot start at the same line and column of one
/// file. The key packs both into one `Int64` -- `Int32` would overflow, since a
/// line number and a column can each be five digits.
///
/// Used ONLY to gate the counters, never to gate the typing: the second visit
/// of a tail call passes a different `hint` and is what reports a mismatched
/// returned value, so it must still run. Counting is the only thing that must
/// happen once.
fn Infer::mark_site(self : Infer, sp : @core.Span) -> Bool {
  let key = (sp.start.line.to_int64() << 32) | sp.start.col.to_int64()
  match self.seen_sites.get(key) {
    Some(_) => false
    None => {
      self.seen_sites.set(key, true)
      true
    }
  }
}

///|
/// Expression typing. `hint` is the expected type from an annotation.
fn Infer::ty_of(self : Infer, e : @ast.Expr, hint : Ty) -> Ty {
  match e.kind {
    EInt(_) => TInt
    // TUnknown, not TInt. The literal is a real integer, but it may be an
    // Int64 or UInt64 that this analyzer does not model, and calling
    // `f(0xffffffffUL)` where `f` takes Int64 an Int-shaped argument wrong
    // would be a false positive on correct code. Unknown suppresses the
    // check in both directions, which is the right trade.
    EBigInt => TUnknown
    EFloat(_) => TFloat
    EBool(_) => TBool
    EStr(_, _) => TStr
    // 0665 -- A CHARACTER LITERAL IS `TUnknown`, NOT `TStr`. It used to be a
    // string token and it used to be typed `TStr`, and that is what made every
    // `Int32 == ' '` an "unsupported operand types for '==': 'int' and 'str'".
    //
    // The toolchain's own verdict, one shape per file: `Int32 == ' '` is
    // ACCEPTED and `String == ' '` is REJECTED with 4014 ("has type : Char /
    // wanted : String"). So a `Char` COMPARES WITH AN INTEGER and a `String`
    // does not, and the analyzer has to be able to tell them apart to say
    // either thing.
    //
    // IT IS `TUnknown` AND NOT A NEW `Char` TYPE because this model has no
    // `Char`, and inventing one would make the lens CLAIM a distinction it
    // cannot keep elsewhere (`tyann` reads `Char` from an annotation, and
    // `ty_assignable` has no answer for it). `TUnknown` is the honest answer:
    // an unknown operand stays silent (`types.mbt`, `binop_result`), so the
    // comparison is unverifiable rather than wrong.
    //
    // The cost, stated rather than hidden: `s == ' '` with `s : String` is no
    // longer reported either, because the analyzer cannot say "a Char is not a
    // String" without a Char type. It never reported it before either -- with
    // both sides typed `TStr` there was nothing to report.
    EChar(_) => TUnknown
    EList(elems) => {
      // An empty literal says nothing about its element type, so it must not
      // claim one: `[]` alone is `TList(TUnknown)`.
      //
      // It does NOT adopt the hint here, and that was a deliberate measurement.
      // An earlier version of this arm did `return match hint { TList(_) =>
      // hint; _ => TList(TUnknown) }` to avoid a mismatch against an
      // `Array[String]` annotation — and the branch turned out to be
      // UNOBSERVABLE: muting it changed nothing in the finding stream on either
      // this repository's own source or riantr/pyroduct 0.1.29 (byte-identical
      // output, 496 and 528 findings), and no test could kill it.
      //
      // The reason is `ty_assignable`: it recurses into `TList`, so
      // `TList(TUnknown)` IS assignable to `TList(TStr)` and the mismatch never
      // fires anyway. The two fixes covered the same ground, one of them with a
      // killing mutation and one without. Only the one that can be killed stays:
      // a guard that no test can fail and no corpus can distinguish is not
      // insurance, it is untested code that looks like a decision.
      let mut elem : Ty = TUnknown
      for x in elems {
        elem = ty_join(elem, self.ty_of(x, TUnknown))
      }
      TList(elem)
    }
    EName(n) =>
      // unresolved names surface as FUndefinedName from THIS lens too —
      // they merge with the structural/behavioral echoes at the same span
      match self.lookup(n) {
        Some(t) => t
        None => {
          // An `@`-prefixed name is an import alias, not a binding in this
          // file — the same reason walk's resolve gate skips it. Reporting
          // it here would contradict the structural lens on code `moon
          // check` accepts.
          if !self.partial && !n.has_prefix("@") {
            self.report(@core.FUndefinedName, "undefined name '\{n}'", e.span)
          }
          hint
        }
      }
    EUnary(op, a) =>
      match op {
        UNeg => self.ty_of(a, TUnknown)
        UNot =>
          match self.ty_of(a, TUnknown) {
            TBool => TBool
            // Same guard as SIf / SWhile below: an unknown operand is not
            // evidence of a non-bool operand. This branch was the one bool
            // check in this file without it, and the method-call work exposed
            // it — `Map::contains` is not in the type lens's signature table,
            // so its result is TUnknown and `!m.contains(k)` read as a mismatch
            // on code `moon check` accepts.
            TUnknown => TBool
            other => {
              self.report(
                @core.FOpMismatch,
                "operand of '!' must be bool, got '\{ty_name(other)}'",
                e.span,
              )
              TUnknown
            }
          }
      }
    EBin(op, a, b) => {
      let lt = self.ty_of(a, TUnknown)
      let rt = self.ty_of(b, TUnknown)
      match binop_result(op, lt, rt) {
        Some(t) => t
        None => {
          self.report(
            @core.FOpMismatch,
            "unsupported operand types for '\{op.symbol()}': '\{ty_name(lt)}' and '\{ty_name(rt)}'",
            e.span,
          )
          TUnknown
        }
      }
    }
    ECall(name, args, labels) => {
      // 0521. Counted once per SITE, not once per visit -- a tail call is typed
      // twice and `mark_site` recognises the second visit. See the `n_calls`
      // doc comment for the measured visit/site figures.
      let first = self.mark_site(e.span)
      if first {
        self.n_calls += 1
      }
      match self.lookup(name) {
        Some(TFunc(fn_name, pnames, params, ret)) => {
          if first {
            self.n_checked += 1
          }
          // argument type check (reportCallIssue / reportArgumentType)
          //
          // An argument's INDEX is not its parameter's index as soon as any
          // argument is named: MoonBit accepts `f(label=…, shortcut=…,
          // intent=…)` for `fn f(intent~, label?, shortcut?)`, settled against
          // `moon check`. So each argument is matched by LABEL when it has
          // one, and only falls back to position when it does not or when the
          // label names no parameter (a signature whose names were never
          // read, e.g. a builtin). Comparing `args[3]` to `params[3]` is what
          // produced `argument 4 … has incompatible type 'str'; expected
          // 'bool'` six times on `moui core/gesture.mbt:754` onward, where
          // `description` is passed fourth and `enabled` is declared fourth.
          for i, arg in args {
            let at = self.ty_of(arg, TUnknown)
            let label = match labels.get(i) {
              Some(l) => l
              None => ""
            }
            let pos = match param_index(pnames, label) {
              Some(k) => k
              None => i
            }
            let want = match params.get(pos) {
              Some(p) => p
              None => TUnknown
            }
            if !ty_assignable(at, want) {
              self.report(
                @core.FArgType,
                "argument \{pos + 1} to '\{fn_name}' has incompatible type '\{ty_name(at)}'; expected '\{ty_name(want)}'",
                arg.span,
              )
            }
          }
          // The arity check is POSITIONAL, and it stays that way only for positional
          // calls. Named arguments are label-addressed, so an argument's index is not
          // its parameter's index (the reason the whole change exists) and the COUNT is
          // not a bound on the parameter count either. Measured before this comment was
          // written, not assumed:
          //
          //   - `moon check` REJECTS every shape where a named call exceeds the
          //     parameter count: a duplicate label is error 4084, a label matching no
          //     parameter is 4085. So on code that compiles this check can never fire,
          //     and dropping the gate would not surface any real defect.
          //   - Across the six corpora (12,428 files) the gate changes exactly ONE
          //     finding: `moui backend/web/web_host.mbt`, an arity report at a call past
          //     the file's reliable-region boundary, so it lands in the `unreliable`
          //     bucket and is never shown as a result. That one could not be confirmed
          //     as a true positive, and an argument-COUNT check is precisely where a
          //     misread cross-file signature produces a false positive.
          //
          // The gate is therefore kept as a deliberate leniency on label-addressed
          // calls, not as a fix. The positional path below is unchanged and still
          // tested.
          let all_positional = labels.is_empty() ||
            labels.every(fn(l) { l == "" })
          if all_positional && args.length() > params.length() {
            self.report(
              @core.FArgType,
              "too many arguments to '\{fn_name}': expected \{params.length()}, got \{args.length()}",
              e.span,
            )
          }
          ret
        }
        Some(TUnknownFn(_)) => {
          // 0616. THE SPLIT, SITE-BASED: the "a cross-file value whose
          // signature was never read" class.
          if first {
            self.n_unknown_fn += 1
          }
          // Known to be a value, signature not read: the call is real, the
          // arguments are unchecked, and the result is unknown. Deliberately
          // does NOT fall through to the "not callable" arm below.
          //
          // 0507. The call is counted as UNCHECKED. It is a real call whose
          // arguments this lens did not check, and the count is what the scan
          // discloses instead of rounding "I could not check this" down to
          // "nothing to report".
          self.n_unchecked += 1
          // 0603. THE TARGET IS RESOLVABLE. The callee is a cross-file value
          // whose NAME the interface table knows, and the `.mbti` declares its
          // PARAMETER LIST -- which the reader used to throw away. So the
          // table can now say whether this call has a target with a known
          // arity, and whether that arity AGREES with the call's own argument
          // count.
          //
          // AND IT IS THE DECK'S p.39 QUESTION: "The reflective target method
          // at line 175 must have one parameter and its declared type must be
          // FrameworkCommandInterpreter or its sub/supertypes." The arity is
          // the first half of it, and it is counted, not enforced: enforcing
          // it is a change to what the analyzer FINDS, and that belongs to a
          // release that re-measures the corpora.
          //
          // THE NAME IS RESOLVED THE WAY `has_value` RESOLVES IT -- the bare
          // spelling and the re-exported forms -- because a `.mbti` declares
          // `pub fn Type::method(..)` while a use site writes
          // `@pkg.Type::method(..)`, and the table is flat.
          match self.extern_iface.sig(name) {
            Some(sg) => {
              self.n_sig_available += 1
              if sg.arity() == args.length() {
                self.n_arity_agrees += 1
              }
            }
            None => ()
          }
          for arg in args {
            ignore(self.ty_of(arg, TUnknown))
          }
          TUnknown
        }
        Some(t) => {
          // 0616. THE SPLIT, SITE-BASED: the "the callee is not a function"
          // class. It is one of the two that REPORT.
          if first {
            self.n_not_callable += 1
          }
          // `TUnknown` here means the name resolved to something whose type
          // we could not determine — a cross-file type hit, most often.
          // Calling it is therefore not evidence of anything. Reporting
          // "not callable" about a type we do not know is the one claim this
          // lens cannot make. Measured on 0.4.4: 12 findings of the form
          // "'StringBuilder' has type 'Unknown' and is not callable" on
          // moonbitlang/core, a package `moon check` accepts with 0 errors —
          // every one of them a constructor call on a type the analyzer
          // merely could not resolve.
          if !(t is TUnknown) {
            self.report(
              @core.FOpMismatch,
              "'\{name}' has type '\{ty_name(t)}' and is not callable",
              e.span,
            )
          }
          TUnknown
        }
        None => {
          // 0616. THE SPLIT, SITE-BASED: the "the name did not resolve at all"
          // class. It is the other of the two that REPORT.
          if first {
            self.n_unresolved += 1
          }
          TUnknown
        }
      }
    }
    // A method call. The receiver and every argument are typed, so a wrong
    // receiver or an undefined name inside an argument is still found. The
    // METHOD itself is not checked at all: this lens has no signature for it,
    // so an arity error or a "not callable" claim would be the tool asserting
    // something about a signature it never read. Same reason the TUnknownFn arm
    // above deliberately does not fall through.
    //
    // The result is TUnknown rather than the receiver's type. `x.f()` is not
    // necessarily an `x`.
    EMethodCall(base, _, args, _) => {
      let first = self.mark_site(e.span)
      if first {
        self.n_calls += 1
        // 0616. THE SPLIT, SITE-BASED: a method call is a class of its own,
        // because this lens has no signature for a method at all.
        self.n_method_call += 1
      }
      if !base.is_qualifier() {
        ignore(self.ty_of(base, TUnknown))
      }
      // 0507. A method call is a call whose signature this lens never read, for
      // the same reason the `TUnknownFn` arm above does not fall through: the
      // analyzer has the method's NAME and not its parameter list. It is
      // counted as UNCHECKED, because "I did not check this call" and "there
      // is nothing wrong with this call" have to be different statements.
      self.n_unchecked += 1
      for arg in args {
        ignore(self.ty_of(arg, TUnknown))
      }
      TUnknown
    }
    EField(base, _) => self.ty_of(base, TUnknown)
    // A `..` CHAIN LINK. The receiver and every argument are typed exactly as an
    // `EMethodCall` does, for the same reasons -- an undefined name inside an
    // argument is still found.
    //
    // THE RESULT IS THE RECEIVER'S TYPE, and that is the one place this lens
    // departs from `EMethodCall`'s TUnknown. `recv..name(args)` evaluates to
    // `recv`, which is measured rather than read off the symbol
    // (`_verify/settle_0465_dotdot_chain.ps1`): `S::new()..get().v` is accepted
    // where `S::new().get().v` REJECTs with 4028, and `get` returns Int -- so the
    // `..` link cannot have produced an Int. Typing this by the METHOD's return
    // type, which is what folding it into `EMethodCall` or `EBin` would do, would
    // make every one of the 33 corpus files parse and be wrong about the type of
    // every chain in them.
    //
    // A qualifier receiver (`@pkg..f(..)`) is typed as TUnknown: `@pkg` is a
    // package and not a value, so there is no receiver type to report.
    EDotDot(base, _, args, _) => {
      let first = self.mark_site(e.span)
      if first {
        self.n_calls += 1
        // 0616. THE SPLIT, SITE-BASED: a `..` link is a class of its own, for
        // the same reason a method call is.
        self.n_dotdot_call += 1
      }
      // 0507. The same disclosure as `EMethodCall`: a `..` link's signature is
      // not read either, so the call is counted as UNCHECKED.
      self.n_unchecked += 1
      if base.is_qualifier() {
        for arg in args {
          ignore(self.ty_of(arg, TUnknown))
        }
        TUnknown
      } else {
        let bt = self.ty_of(base, TUnknown)
        for arg in args {
          ignore(self.ty_of(arg, TUnknown))
        }
        bt
      }
    }
    EIndex(base, idx) => {
      let bt = self.ty_of(base, TUnknown)
      let it = self.ty_of(idx, TUnknown)
      // Only a LIST is indexed by int. `Map` is indexed by its key type, and
      // the type model has no `Map` — `Map[String, Int]` reads as TUnknown, so
      // this used to assert "list indices must be int" about a subscript whose
      // base we had not identified as a list at all.
      //
      // Measured on riantr/pyroduct 0.1.29: 2 false positives on `src/paths.mbt`
      // (`color[u] = 1` and `color[u] = 2`, where `color : Map[String, Int]` and
      // `u : String`), reported at `error:` severity on a file `moon check`
      // accepts with zero errors.
      //
      // The claim needs the base: an unknown base is not evidence of a list,
      // and reporting there would be inventing a type error out of a type this
      // analyzer never read.
      if bt is TList(_) && !(it is TInt) && !(it is TUnknown) {
        self.report(
          @core.FOpMismatch,
          "list indices must be int, got '\{ty_name(it)}'",
          idx.span,
        )
      }
      match bt {
        TList(elem) => elem
        _ => TUnknown
      }
    }
    // A comprehension yields a list, but its element type is the body's type
    // under an iterable we may not model, so `TUnknown` is the honest answer.
    // The sources and the body are still TYPED, so the argument-type and
    // index checks inside them still run.
    EComp(vars, sources, cond, body) => {
      self.frames.push(Map([]))
      self.annos.push(Map([]))
      let fi = self.frames.length() - 1
      for v in vars {
        self.frames[fi].set(v, TUnknown)
        self.annos[fi].set(v, false)
      }
      for s in sources {
        let _ = self.ty_of(s, TUnknown)
      }
      // 0504 -- THE GUARD IS TYPED, in the comprehension's own frame and
      // BEFORE the body. Two reasons: a wrong name or a wrong argument type
      // inside the guard is a real defect and must still be found, and the
      // guard's `is` binding must be live for the body -- the `EIs` arm binds
      // into the CURRENT frame, which is this one.
      match cond {
        Some(g) => {
          let _ = self.ty_of(g, TUnknown)
        }
        None => ()
      }
      let _ = self.ty_of(body, TUnknown)
      let _ = self.frames.pop()
      let _ = self.annos.pop()
      TUnknown
    }
    // A struct literal `{ field : value, shorthand, }` or `Type::{ ... }`.
    // The path is NOT resolved as a binding (parse guarantees the shorthand
    // form re-binds existing names instead). Field VALUES are typed, so a
    // wrong argument or an undefined name inside them is still found; the
    // constructor's own field types are not modelled, so the literal's type
    // is unknown — the honest answer, same trade as EComp above.
    EStruct(_, fields) => {
      for f in fields {
        let (_, v) = f
        let _ = self.ty_of(v, TUnknown)
      }
      TUnknown
    }
    // A block used as an EXPRESSION, `let x = { .. }`. The block's type is its
    // TAIL's -- `_verify/settle_0468_let_block_rhs.ps1` settles `{ 1 }` as an
    // Int -- so an `if`-body style join would be wrong here: only the last
    // statement is the value, and the earlier ones are ordinary statements.
    //
    // The tail is typed ONCE, here, rather than through `walk_stmt`, whose
    // `STail` arm types it with a `TUnknown` hint and returns nothing. Routing
    // it through both would type it twice, and a name error inside the tail
    // would then be reported twice.
    EBlock(body) => {
      let mut tail_ty = TUnknown
      for st in body {
        match st.kind {
          @ast.STail(t) => tail_ty = self.ty_of(t, hint)
          _ => self.walk_stmt(st)
        }
      }
      tail_ty
    }
    // 0469. A `match` whose arms were skipped. The value is the JOIN OF THE ARMS and
    // the arms are exactly what this analyzer does not model, so the honest answer is
    // `TUnknown`.
    //
    // The subject is NOT the answer, and answering with it was the bug this ends:
    // moonbit_image 0.3.7 `png.mbt:980` reported `operand of '!' must be bool, got
    // 'int'` because `let vok = match bd { .. }` typed `vok` as `bd`'s type. The
    // subject is still TYPED by the lenses that descend into it -- `walk_expr` does,
    // so an undefined name in it is still reported -- which is why this arm returns
    // Unknown WITHOUT typing the subject as a whole.
    //
    // 0502. THE ARMS ARE CARRIED NOW, and this answer does not change. The match's
    // value is the JOIN of the arms' values, and this analyzer does not compute a
    // join over a set of arms -- so the arms are READ, not JOINED. Reading them
    // says which names they use; it does not say what the match produces.
    EMatch(_, _) => TUnknown
    // A tuple literal; `(e)` grouping is folded away at parse time, so every
    // ETuple is a real tuple. Elements are typed; there is no tuple Ty to
    // name, so the result is unknown.
    //
    // `()` IS NOT TREATED AS UNIT HERE, and that is measured, not forgotten.
    // An earlier version of this branch answered `TNone` for the empty tuple,
    // to match the interpreter. Across wzzc-dev/moui 0.1.12 it cost more than
    // it bought: `TNone` is a CONCRETE type, so an empty tuple compared against
    // anything else became a report -- one new false positive on
    // `backend/macos/macos_backend.mbt:204` (`) => (),`, an arrow function's
    // body read by a path that should never have type-checked it at all).
    // `TUnknown` is silent in exactly those comparisons and costs nothing here,
    // because the declared return type, not this, is what anything downstream
    // reads. The interpreter's arm still answers `None` for `()`, which is where
    // the value the signature line prints actually comes from.
    ETuple(elems) => {
      for x in elems {
        let _ = self.ty_of(x, TUnknown)
      }
      TUnknown
    }
    // A range `a..<b`. Both ends are typed; there is no range Ty, so the
    // result is unknown (SFor's loop variable therefore starts Unknown too).
    ERange(a, b) => {
      let _ = self.ty_of(a, TUnknown)
      let _ = self.ty_of(b, TUnknown)
      TUnknown
    }
    // A REGEX LITERAL, `re"^a"`. This model has NO Regex type, and the honest
    // answer for a type it cannot name is UNKNOWN -- not TStr, because a Regex
    // is not a String: `let r : String = re"^a"` is REJECTed by the toolchain
    // with 4014 (`_verify/settle_0494_parse_backlog.ps1`, row `a5`).
    ERegex(_) => TUnknown
    // A REGEX CAPTURE, `re"..." as name`. The captured text is a String, but
    // this model does not claim it: the base is typed and the RESULT is
    // unknown, which is the same answer the regex literal itself gets.
    // A REGEX CAPTURE, `re"..." as name`. The name is BOUND in the type lens's
    // frame, exactly as an `is` binding is -- without that, the capture's own
    // name was reported `undefined name` at its use, on code `moon check`
    // compiles (`async 0.22.4 src/http/request.mbt:66`).
    //
    // The bound type is TUnknown: the captured text is a String and this model
    // does not claim it.
    EAsBind(base, name) => {
      let _ = self.ty_of(base, TUnknown)
      let fi = self.frames.length() - 1
      self.frames[fi].set(name, TUnknown)
      self.annos[fi].set(name, false)
      TUnknown
    }
    // `pair.0`: there is no tuple Ty to per-element, so the element is
    // unknown; the base is still TYPED, so a wrong name inside it is still
    // found. The int-index check EIndex runs does not apply here — the
    // position is a literal Int by construction.
    ETupleField(base, _) => {
      let _ = self.ty_of(base, TUnknown)
      TUnknown
    }
    // `e is Pattern`: the base is typed, a pattern binding starts Unknown
    // in the current frame for the uses that follow, and the test itself
    // is boolean. TBool is safe even though the pattern is not modelled:
    // an `is` test IS bool in MoonBit, and the operators it feeds
    // (`&&`, `||`, `!`) check bool against bool.
    EIs(base, bindings) => {
      let _ = self.ty_of(base, TUnknown)
      let fi = self.frames.length() - 1
      for b in bindings {
        if b != "" {
          self.frames[fi].set(b, TUnknown)
          self.annos[fi].set(b, false)
        }
      }
      TBool
    }
    // `base as &Trait`: the base is TYPED — a wrong name inside it is still
    // found — and the result is TUnknown.
    //
    // Unknown is not a shrug here, it is the answer the model already gives
    // the same type everywhere else: `ann_to_ty("&Sink")` falls through to
    // `ann_to_list_ty` and returns Unknown, so a function declared `-> &Sink`
    // already has an Unknown declared type. Returning the operand's type
    // instead would be the actively wrong choice — `b as &Sink` is a Box at
    // runtime and an interface at every use, and claiming Box would make
    // `ty_assignable(TBox, TUnknown)` the only thing keeping the surrounding
    // function quiet. Unknown is the failure-safe direction, the same one
    // `EBigInt` takes when it declines to carry a value.
    ECast(base) => {
      let _ = self.ty_of(base, TUnknown)
      TUnknown
    }
    // `expr catch { ... }` has the type of `expr`. The handler arms are
    // alternative control paths, not extra operands, so joining their types
    // in would claim the expression can produce values it cannot — the
    // `SRaise` reason. The base is still walked: the call's arguments are
    // reads and a type mismatch inside them is a real defect.
    ECatch(base, _) => {
      let _ = self.ty_of(base, TUnknown)
      TUnknown
    }
    // `expr catch { .. } noraise { .. }` has the type of the catch expression,
    // for the same reason that one has the type of its base: the arms are
    // alternative control paths, not extra operands, so joining their types in
    // would claim the expression can produce values it cannot. The base is
    // still walked, and the walk covers the `ECatch` node and its arms, so the
    // reads inside a `noraise` body are resolved exactly as a `catch` body's
    // are -- this arm only has to keep the node from becoming a hole in the
    // tree.
    ENoRaise(base, _) => {
      let _ = self.ty_of(base, TUnknown)
      TUnknown
    }
  }
}

///|
fn Infer::assign_check(
  self : Infer,
  target : @ast.Expr,
  rhs : @ast.Expr,
) -> Unit {
  let vt = self.ty_of(rhs, TUnknown)
  match target.kind {
    EName(n) => {
      let fi = self.frames.length() - 1
      match self.frames[fi].get(n) {
        Some(old) =>
          match self.annos[fi].get(n) {
            Some(true) =>
              if !ty_assignable(vt, old) {
                self.report(
                  @core.FAssignType,
                  "cannot assign '\{ty_name(vt)}' to annotated name '\{n}: \{ty_name(old)}'",
                  target.span,
                )
              }
            _ => {
              // re-binding without annotation: widen through
              // gradual binding
              let joined = ty_join(old, vt)
              self.frames[fi].set(n, joined)
            }
          }
        None => self.frames[fi].set(n, vt)
      }
    }
    EField(base, _) => {
      let _ = self.ty_of(base, TUnknown)
    }
    EIndex(base, idx) => {
      let bt = self.ty_of(base, TUnknown)
      let it = self.ty_of(idx, TUnknown)
      // the same base-type gate as the READ arm above, and for the same
      // measured reason: `color[u] = 1` on a `Map[String, Int]` is not a list
      // subscript. Both arms must agree — a check that fires on read and not
      // on write is a claim about syntax, not about types.
      if bt is TList(_) && !(it is TInt) && !(it is TUnknown) {
        self.report(
          @core.FOpMismatch,
          "list indices must be int, got '\{ty_name(it)}'",
          idx.span,
        )
      }
      let vt2 = self.ty_of(rhs, TUnknown)
      match bt {
        TList(elem) =>
          if !ty_assignable(vt2, elem) {
            self.report(
              @core.FAssignType,
              "cannot assign '\{ty_name(vt2)}' into '[\{ty_name(elem)}]'",
              target.span,
            )
          }
        _ => ()
      }
    }
    _ => ()
  }
}

///|
fn Infer::walk_stmt(self : Infer, s : @ast.Stmt) -> Unit {
  match s.kind {
    SExpr(e) => {
      let _ = self.ty_of(e, TUnknown)
    }
    // The tail expression is type-checked exactly like the expression statement
    // it used to be -- and its type is JOINED into the inferred return type by
    // `scan_returns` below, which is the part `SExpr` could never do. The
    // declared annotation still wins wherever one exists; this only makes the
    // inferred answer agree with it instead of contradicting it.
    STail(e) => {
      let _ = self.ty_of(e, TUnknown)
    }
    SLet(n, ann, init) => {
      let hint = ann_to_ty(ann)
      let vt = self.ty_of(init, hint)
      let fi = self.frames.length() - 1
      let resolved = if hint is TUnknown {
        vt
      } else {
        // annotation wins; value must fit it
        if !ty_assignable(vt, hint) {
          self.report(
            @core.FAssignType,
            "cannot assign '\{ty_name(vt)}' to annotated name '\{n}: \{ty_name(hint)}'",
            s.span,
          )
        }
        hint
      }
      self.frames[fi].set(n, resolved)
      self.annos[fi].set(n, !(hint is TUnknown))
    }
    SAssign(target, rhs) => self.assign_check(target, rhs)
    SIf(cond, then, elseifs, els) => {
      let ct = self.ty_of(cond, TUnknown)
      if !(ct is TBool) && !(ct is TUnknown) {
        self.report(
          @core.FCondBool,
          "condition must be bool, got '\{ty_name(ct)}'",
          cond.span,
        )
      }
      for st in then {
        self.walk_stmt(st)
      }
      for ei in elseifs {
        let _ = self.ty_of(ei.cond, TUnknown)
        for st in ei.body {
          self.walk_stmt(st)
        }
      }
      match els {
        Some(e) =>
          for st in e {
            self.walk_stmt(st)
          }
        None => ()
      }
    }
    SWhile(cond, body) => {
      let ct = self.ty_of(cond, TUnknown)
      if !(ct is TBool) && !(ct is TUnknown) {
        self.report(
          @core.FCondBool,
          "condition must be bool, got '\{ty_name(ct)}'",
          cond.span,
        )
      }
      for st in body {
        self.walk_stmt(st)
      }
    }
    SFor(v, _, seq, body) => {
      let st = self.ty_of(seq, TUnknown)
      let elem = match st {
        TList(e) => e
        _ => TUnknown
      }
      let fi = self.frames.length() - 1
      self.frames[fi].set(v, elem)
      self.annos[fi].set(v, false)
      for x in body {
        self.walk_stmt(x)
      }
    }
    // `loop nobreak { .. }` contributes nothing to the types of its own: it wraps
    // a loop, and the loop's own arms already do that work. Both halves are still
    // walked -- the loop so its condition and body are typed, the block because
    // its statements are real code and a type error inside one is a real defect.
    SNoBreak(loop_stmt, block) => {
      self.walk_stmt(loop_stmt)
      for st in block {
        self.walk_stmt(st)
      }
    }
    SReturn(e) =>
      match e {
        Some(x) => {
          let _ = self.ty_of(x, TUnknown)
        }
        None => ()
      }
    // The payload IS type-checked. What it must NOT do is join into the
    // function's return type, which is what the `SReturn(Some(e))` arm below
    // does -- a raise produces no value, so `raise E` would otherwise
    // contribute `E`'s type to what the function returns.
    SRaise(e) =>
      match e {
        Some(x) => {
          let _ = self.ty_of(x, TUnknown)
        }
        None => ()
      }
    // The carried VALUES are typed. `continue m >> 60, i + 1` carries two
    // expressions, and a name inside one is a real name: `continue
    // undefined_name` must still report.
    SBreak(vals) =>
      for v in vals {
        let _ = self.ty_of(v, TUnknown)
      }
    SContinue(vals) =>
      for v in vals {
        let _ = self.ty_of(v, TUnknown)
      }
    SFunc(_, _, _, _, _) => ()
    // `let (a, b) = pair`: tuple element types are not modelled (no tuple
    // Ty), so every destructured name starts Unknown in the current frame
    // and statements refine them — exactly how body bindings from walk's
    // table are seeded. The initializer is typed ONCE: a second ty_of would
    // re-report the same finding from this lens.
    SLetDestruct(names, init) => {
      let _ = self.ty_of(init, TUnknown)
      let fi = self.frames.length() - 1
      for n in names {
        self.frames[fi].set(n, TUnknown)
        self.annos[fi].set(n, false)
      }
    }
    // A named local function gets its own frame: recursive calls inside the
    // body resolve (and are arity-checked) against the local's own signature
    // instead of reporting FUndefinedName. The name is ALSO bound in the
    // enclosing frame by walk's collect_fn_bindings, so run_fn seeds it
    // there and outer calls resolve too. Its returns do not join the
    // enclosing return scan (scan_returns excludes it) and its own return
    // type stays unknown to callers — same policy as EMethodCall above.
    // The "ml" file marker matches run_fn's frames.
    SLocalFunc(name, params, _, body, sp) => {
      self.frames.push(Map([]))
      self.annos.push(Map([]))
      self.vst.push({ func: name, file: "ml", line: sp.start.line, })
      let fi = self.frames.length() - 1
      let ptys : Array[Ty] = []
      let pnames : Array[String] = []
      for p in params {
        ptys.push(ann_to_ty(p.tyann))
        pnames.push(p.name)
      }
      self.frames[fi].set(name, TFunc(name, pnames, ptys, TUnknown))
      for p in params {
        self.frames[fi].set(p.name, ann_to_ty(p.tyann))
        self.annos[fi].set(p.name, !(p.tyann == ""))
      }
      for st in body {
        self.walk_stmt(st)
      }
      let _ = self.vst.pop()
      let _ = self.frames.pop()
      let _ = self.annos.pop()
    }
    // A bare block is a plain statement list in the CURRENT frame — no new
    // scope, same policy as an `if` body.
    SBlock(body) =>
      for st in body {
        self.walk_stmt(st)
      }
    // A C-style `for`'s UPDATE clause. `i = i + 1` READS `i`, so the clause is
    // typed -- it used to be typed as part of the loop body, which is where it
    // still is.
    SForUpdate(updates) =>
      for u in updates {
        self.walk_stmt(u)
      }
  }
}

///|
/// Analyze one function body; returns the joined return type of all
/// `return` expressions (Unknown when none).
///
/// `bs` is passed in rather than looked up, because the table is indexed by
/// position and the position is the caller's: `run_fn` has an `f` and no `i`.
fn Infer::run_fn(
  self : Infer,
  f : @walk.FnInfo,
  bs : Array[@walk.Binding],
) -> Ty {
  self.frames.push(Map([]))
  self.annos.push(Map([]))
  self.vst.push({ func: f.name, file: "ml", line: f.span.start.line, })
  // declarations come from the structural lens's table
  //
  // THE PARAMETER WINS, and the ORDER of these two loops is the whole point.
  //
  // The walk's table lists a function's PARAMETERS first and its BODY BINDINGS
  // after, and a body binding of the same name is not a new declaration -- it
  // is the same variable, re-bound. It carries no type of its own: a body
  // binding starts Unknown and the statements refine it as they are walked. So
  // declaring it AFTER the parameter overwrote the parameter's annotation, and
  // the annotation was then gone for the WHOLE function body.
  //
  // MEASURED 2026-10-20: `fn h(xs : Array[String]) -> Unit { xs["k"] = "v" }`
  // was reported CLEAN, because the walk records an assignment as a re-binding
  // of the base name, so the table carried `xs` twice and the second (Unknown)
  // won. The toolchain REJECTS that program -- `moon check` reports an Expr
  // Type Mismatch -- so the silence was a FALSE NEGATIVE, and a broad one:
  // EVERY check on that name degraded to "unknown" for the rest of the body.
  //
  // Body bindings are declared FIRST here, so the parameter is written LAST and
  // survives. Among the body bindings themselves the LAST still wins, and that
  // ordering is load-bearing: the walk's table is FLAT across nested scopes and
  // lists the INNER binding first, so "last wins" is exactly what keeps the
  // 0468/0469 binding-scope leak fixed -- moonbit_labeler 0.2.13
  // app_moui/rasterizer.mbt:1218 was a false positive while the inner binding
  // won.
  for b in bs {
    if !b.param {
      // body bindings start Unknown; statements refine them
      self.declare_sym(b, TUnknown, false)
    }
  }
  for b in bs {
    if b.param {
      self.declare_sym(b, ann_to_ty(b.tyann), !(b.tyann == ""))
    }
  }
  for st in f.body {
    self.walk_stmt(st)
  }
  // collect returns by re-walking (small subsets: direct scan)
  let ret = self.scan_returns(f.body)
  self.sigs.push({
    name: f.name,
    param_names: fn_param_names(f),
    param_tys: fn_param_tys(f),
    ret,
    declared_ret: ann_to_ty(f.retann),
    line: f.span.start.line,
  })
  let _ = self.vst.pop()
  let _ = self.frames.pop()
  let _ = self.annos.pop()
  ret
}

///|
fn fn_param_tys(f : @walk.FnInfo) -> Array[Ty] {
  let out : Array[Ty] = []
  for p in f.params {
    out.push(ann_to_ty(p.tyann))
  }
  out
}

///|
/// The parameter names, parallel to `fn_param_tys`. Read from the SAME loop
/// over `f.params` for the same reason the two are parallel at all: two
/// readers over one list is how the 0.4.18/0.4.20 "name readers drift" lesson
/// repeats, and a name list that drifts from its type list would mis-index
/// every argument.
fn fn_param_names(f : @walk.FnInfo) -> Array[String] {
  let out : Array[String] = []
  for p in f.params {
    out.push(p.name)
  }
  out
}

///|
/// Which parameter does this argument LABEL name? `None` for a positional
/// argument (`label == ""`), and `None` when the name matches nothing — which
/// covers a builtin, whose `TFunc` carries no parameter names at all. The
/// caller falls back to position in both cases, so this can only ever make the
/// check weaker than before, never stronger on bad evidence.
///
/// A FREE function, not a method: it reads nothing from the inference state,
/// and leaving `self` in the signature would be an unused parameter.
fn param_index(pnames : Array[String], label : String) -> Int32? {
  if label == "" {
    return None
  }
  for i, n in pnames {
    if n == label {
      return Some(i)
    }
  }
  None
}

///|
fn Infer::scan_returns(self : Infer, stmts : Array[@ast.Stmt]) -> Ty {
  let mut acc : Ty = TUnknown
  for s in stmts {
    match s.kind {
      SReturn(Some(e)) => acc = ty_join(acc, self.ty_of(e, TUnknown))
      // The body's trailing expression IS what the function returns, so it
      // joins the return type exactly like an explicit `return` of the same
      // expression would. Without this arm a tail-expression body contributed
      // nothing at all and `Sig.ret` stayed `TUnknown`.
      STail(e) => acc = ty_join(acc, self.ty_of(e, TUnknown))
      SIf(_, then, elseifs, els) => {
        acc = ty_join(acc, self.scan_returns(then))
        for ei in elseifs {
          acc = ty_join(acc, self.scan_returns(ei.body))
        }
        match els {
          Some(e) => acc = ty_join(acc, self.scan_returns(e))
          None => ()
        }
      }
      SWhile(_, body) => acc = ty_join(acc, self.scan_returns(body))
      SFor(_, _, _, body) => acc = ty_join(acc, self.scan_returns(body))
      // A bare block is a plain statement list; its returns belong to the
      // enclosing function's join, same as an `if` body's.
      SBlock(body) => acc = ty_join(acc, self.scan_returns(body))
      _ => ()
    }
  }
  acc
}

///|
/// Run the type lens over a full module (the pipeline entry).
///
/// `extern_iface` is the cross-file symbol table; the type lens consults
/// it after its own builtins so names that live in another file's `.mbti`
/// resolve to `TUnknown` (type) or a single-`TUnknown`-param `TFunc` (value)
/// instead of reporting FUndefinedName. Empty table = single-file behavior.
///
/// `enum_ctors` are constructor names harvested from enum bodies this frontend
/// did not parse. They seed the module frame as `TUnknown` for exactly the
/// same reason a cross-file name does: the name is real and the type is not
/// known, so the lens must neither report it nor infer a shape for it.
pub fn infer_full(
  m : @ast.Module,
  wr : @walk.WalkResult,
  extern_iface : @core.IfaceSymTab,
  enum_ctors : Array[String],
) -> TypeResult {
  let inf = new_infer(extern_iface, wr.partial)
  for c in enum_ctors {
    if !inf.frames[0].contains(c) {
      inf.frames[0].set(c, TUnknown)
    }
  }
  for s in m.body {
    match s.kind {
      SLet(n, ann, init) => {
        let hint = ann_to_ty(ann)
        let vt = inf.ty_of(init, hint)
        let resolved = if hint is TUnknown { vt } else { hint }
        inf.frames[0].set(n, resolved)
        inf.annos[0].set(n, !(hint is TUnknown))
      }
      SAssign(target, rhs) =>
        match target.kind {
          EName(n) =>
            match inf.frames[0].get(n) {
              Some(old) => {
                let vt = inf.ty_of(rhs, TUnknown)
                match inf.annos[0].get(n) {
                  Some(true) =>
                    if !ty_assignable(vt, old) {
                      inf.report(
                        @core.FAssignType,
                        "cannot assign '\{ty_name(vt)}' to annotated name '\{n}: \{ty_name(old)}'",
                        target.span,
                      )
                    }
                  _ => inf.frames[0].set(n, ty_join(old, vt))
                }
              }
              None => {
                let vt = inf.ty_of(rhs, TUnknown)
                inf.frames[0].set(n, vt)
              }
            }
          _ => inf.assign_check(target, rhs)
        }
      SFunc(name, params, retann, body, sp) => {
        let ft = TFunc(
          name,
          fn_param_names({ name, params, retann, body, span: sp, }),
          fn_param_tys({ name, params, retann, body, span: sp, }),
          ann_to_ty(retann),
        )
        inf.frames[0].set(name, ft)
      }
      // every other top-level statement type-checks in the module frame
      // (calls, conditions, returns — module-level code is checked too)
      _ => inf.walk_stmt(s)
    }
  }
  for i, f in wr.fns {
    let bs = if i < wr.fn_bindings.length() { wr.fn_bindings[i] } else { [] }
    let _ = inf.run_fn(f, bs)
  }
  let syms : Array[TypedSym] = []
  for n, t in inf.frames[0] {
    let annotated = match inf.annos[0].get(n) {
      Some(a) => a
      None => false
    }
    syms.push({
      name: n,
      ty: t,
      annotated,
      fn_scope: "",
      decl_span: @core.zero_span(),
    })
  }
  TypeResult::{
    syms,
    sigs: inf.sigs,
    findings: inf.findings,
    n_unchecked: inf.n_unchecked,
    n_calls: inf.n_calls,
    n_checked: inf.n_checked,
    n_sig_available: inf.n_sig_available,
    n_arity_agrees: inf.n_arity_agrees,
    n_unknown_fn: inf.n_unknown_fn,
    n_not_callable: inf.n_not_callable,
    n_unresolved: inf.n_unresolved,
    n_method_call: inf.n_method_call,
    n_dotdot_call: inf.n_dotdot_call,
  }
}
