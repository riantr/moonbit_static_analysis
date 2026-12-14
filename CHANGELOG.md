# Changelog

Release-by-release history of `riantr/moonbit_static_analysis`.

**The README is the user-facing document.** This file is the release history: what each
version changed, the measurement behind each change, and the correction when a claim had
to be withdrawn. Start with the [README](README.md) for what the tool does and how to
use it.

The Chinese release history is in [CHANGELOG.zh.md](CHANGELOG.zh.md).


## What 0.4.7 changes

**The `.mbti` interface audit resolves types across files.** Generated interface
files heavily reference types declared in other files of the same package (or in
extern directories) — `&Show` parameters, `raise SnapshotError` returns, `impl
Debug for BenchError` targets. `@moonfiles.iface` used to see one file alone, so
13 real core `.mbti` files were flagged for "unknown type". This version gives
the interface audit a **module-wide interface symbol table**: declarations and
`pub using` re-exports are collected file by file across the scan target and
merged; resolution order is this-file declarations → builtins → type parameters
→ any scanned interface (types only). Core `.mbti` defects go **13 → 0**,
actionable **49 → 36**.

Fixed along the way: the re-export collector recorded nothing for the `pub using
@pkg {type T}` shape (24 type and 20 trait prelude segments were invisible to
it); they now enter the table.

Measured on `moonbitlang/core` (1029 files, same machine):

| | files | parsed | actionable | undefined names |
|---|---|---|---|---|
| 0.4.6 | 1029 | 320 | 49 | 17\* |
| 0.4.7 | 1029 | **320** | **36** | **17** |

\* Correction: the 0.4.6 row was published with **0** undefined names, which
contradicts that release's own scan — the same 17 findings are present there.
Confirmed this round against the original artifact and corrected to the measured
values; the `.mbti` fix did not touch them.

The remaining 36 (the next layer): 17 undefined names = 11 cross-file function
references (the hex / base64 v128 bench files call `sample_bytes` /
`encode_scalar`, defined in other files of the same package) + 3 references to
names declared outside the subset (`E_MAX` / `b` / `N`) + 3 other shapes (`is` /
`e`); the other 19 are unused bindings and similar defects.

Self-scan (this repository's own source) stays at **0**. Tests 231 → 233.

## 0.4.11 — the first external scan: 4 fixes, all measured on real code

The analyzer was pointed at a package it had never seen:

```
moonx riantr/moonbit_static_analysis@latest riantr/pyroduct@latest
```

119 files, 87 parsed, **actionable 43**. Triaging the 43 instead of counting
them found 30 that were analyzer defects. Four fixes, each one traceable to a
specific finding:

| fix | what it was | findings |
|---|---|---|
| `Repr` added to the ambient list | a constructor of the `Repr` enum in `core/debug`, in implicit scope — and in no `core/builtin` interface, which is where every other ambient name came from | 16 |
| import alias inside `\{...}` | `@` is not an identifier character, so `\{@sm.all_states()}` recorded the alias WITHOUT the `@` and the walk's `!has_prefix("@")` guard could not see it. **A regression 0.4.8 introduced** | 6 |
| `extend` is a declaration | read as a statement, `extend` became a name | 8 |
| C-style three-clause `for` | MoonBit's other `for` form; reading its head as a binder demanded `in` | coverage |

`Repr` was settled with the toolchain, not by inference: one probe file calling
`Repr(1)` and `ZzNoSuchName123(2)` in the same interpolation, where `moon check`
flagged only the second.

**Coverage: 73.1% → 86.5%** (87 → 103 of 119 files). The `for` fix is what
moved it, and only after a second bug in the fix itself: the first lookahead
that tells the two `for` forms apart scanned for a `;` at depth 0 without
stopping at the body's `{`, so any binder-form `for` followed later in the file
by a `;` was misclassified and died on `expected ';'`. It converted a 12-file
recovery into 4 and **moved the error instead of removing it** — 15 ×
`expected 'in'` became 14 × `expected ';'`. The test that now pins it is
written around exactly that failure.

The `for` desugars to `SBlock[SAssign, SWhile]` rather than a new AST node,
because every lens matches `SKind` exhaustively. Its one inexactness — the
update clause runs once after the loop rather than once per iteration — is
deliberate and in the quiet direction: the update is kept, because
`i = i + 1` is where `i` is *read*, and dropping it would make every loop
counter look unused. A test pins that.

After all four: **actionable 43 → 31**, of which 26 are one known limitation —
a call to a package-private helper in a sibling file, invisible to `.mbti`
resolution. That was the single dominant cause of what remained; **0.4.12 closes
it** (next section).

Tests: 215 js / 285 wasm / 215 wasm-gc. Self-scan stays 46/46 with
actionable=0. All five new guards are mutation-verified.

## 0.4.12 — package-private cross-file resolution: the largest class left is gone

26 of the 31 actionable findings 0.4.11 left behind were one thing: a call to a
**package-private top-level name in another file of the same package**. That is
not a limit, it is a gap in the analyzer. A MoonBit **directory is a package**:
a top-level name declared in any `.mbt` of a directory is visible from its
siblings. This analyzer resolved cross-file names only through `.mbti`, and a
generated interface carries `pub` items alone.

Measure first, then build:

- The 11 names behind those 26 findings (`sieve`, `ridge_fit`, `ridge_predict`,
  `ols_core`, `normal_cdf`, `fmt`, `claim_code`, `claim_of`, `phase_code`,
  `contains_state`, `has_state`) are **all** package-private top-level `fn`s in a
  sibling file of the same directory — 26/26, no exceptions.
- The toolchain confirms the language allows it: in a two-file package where one
  file calls the other's private `fn`, `moon check` and `moon test` both pass,
  **including across `_test.mbt`** (`has_state` is exactly that case). So all 26
  were false positives about this analyzer.

The shape is one table per **directory**: harvest the top-level declarations of
every `.mbt` in it, union them with the cross-file table, and hand that table
only to files in that directory. `@parser.collect_declared_names` is a token-only
scan (`fn` / `struct` / `enum` / `trait` / `type` / `const` / `let` / `extern` /
`suberror`), the same technique as `harvest_ctors`, not a parse — the caller
needs names, and lexing is the cheap half of a parse.

Three edges, each pinned deliberately:

1. **Depth 0 only.** A binding inside a function, a `test`, an `extend` or an
   `impl` block sits at least one brace deep and is never collected. Otherwise a
   local `let` could make itself visible package-wide.
2. **The name must be the token IMMEDIATELY after the keyword.** A destructuring
   `let (a, b) = ...` has `(` there, so nothing is collected.
3. **`fn Foo::new` is collected whole, not as `Foo`** — `Foo` may not exist.

The analyzed file is in its own table: it is part of its package. The side
effect is that a same-file top-level `const` is no longer misreported either (the
walk does not register `const` declarations — a long-standing hole). That was
measured, not picked up in passing.

`IfaceSymTab::merge` mutates its receiver, so this uses a new
`IfaceSymTab::union`: merging into the shared table would hand one package's
private names to another, and every name in a symbol table is a **suppression**,
so a cross-package leak only ever silences a genuinely undefined name.

**pyroduct actionable 31 → 5**, and the total finding count went 658 → 632,
exactly −26: nothing new appeared anywhere, and nothing else was swept up. The 5
left are two `OperatorMismatch` on `paths.mbt`, `_classes` in `algebra.mbt`,
`self` in `slot.mbt`, and `_f` in `audit/mbti.mbt`.

Self-scan 46/46, actionable=0. The output gains one line,
`PRIVTAB packages=N names=M`: a table that never looked and a table that found
nothing print the same, so it has to be said.

Tests: 220 js / 292 wasm / 220 wasm-gc. Seven guards mutation-verified, and one
of them was found *by* a mutation: rewriting the types half of `union` to write
into `self` left the whole suite green, because the test only checked the values
half. It went red once the type side was covered too.

## 0.4.46 — the layers under the pointer analysis, and a false positive of our own that another analyzer found

**WHAT THIS RELEASE CARRIES.** Nine increments, and they are one subject. The pointer analysis
0.4.44 introduced was written against the deck's rules, and the deck's rules are written over a
control-flow graph this tree did not have. So this release builds the layers under it — and then
fixes what a cross-check found.

| increment | what it is |
|---|---|
| 0550 | the flow-sensitive reading of the pointer analysis |
| 0551 | basic blocks — the CFG the deck's rules are written over |
| 0552 | three-address code — the layer between the CFG and the solver |
| 0553 | SSA — the arrow the deck prints in the footer |
| 0554 | the version resolver: `@latest` fetched **0.4.45** and analysed **0.4.7** |
| 0555 | the cross-check against another analyzer, which found a false positive of ours |
| 0556 | the same cross-check against a new version of that analyzer |
| 0557 | the fix for the third mechanism |
| 0558 | the deck's own configuration table, cell by cell |

### THE HEADLINE: THE PUBLISHED 0.4.45 REPORTS THREE FALSE POSITIVES ON THIS PROJECT'S OWN SOURCE

The cross-check runs another MoonBit analyzer (`riantr/LunaFlow`) over this repository's own
tree and compares the verdicts. At 0.1.4 it disagreed with this analyzer on ONE class, and the
disagreement was OURS: a `match`'s arms are not evaluated, so a value assigned only inside an
arm read as DEFINITELY unassigned, and a later `if` on it committed to one side.

MEASURED on this repository's own tree, at the same commit, with the same harness and the same
flags:

| artifact | module view | per-function view | the unreachable findings |
|---|---|---|---|
| published **0.4.45** | actionable 0 | **actionable 3** | `src/sa/main.mbt:1733`, `src/sa/version.mbt:95`, `src/parser/parser.mbt:4221` |
| **0.4.46** | actionable 0 | **actionable 0** | none |

All three are `unreachable code (Unreachable) [behavior, MSA-011, high]`, and all three are
**false positives on this project's own source**. 0.4.46 has none of them.

The fix does NOT evaluate a match's arms. It asks a question a syntactic walk can answer: **what
may an arm's body WRITE?** The names are collected without running anything, and only the names
that are ALREADY bound are widened — a name the arms introduce and nothing else binds stays
unbound, because the arms do not run.

### THE FLOW-SENSITIVE READING, AND THE LAYERS UNDER IT

The reference deck (Tian Tan, *Pointer Analysis*, Nanjing University, 2021) prints the SAME
four-statement program twice, and prints the word "false positive" next to the second answer:

    1 c = new C();  2 c.f = "x";  3 s = c.f;  4 c.f = "y";

    p.64  flow-sensitive     c -> {o1}   o1.f -> {"y"}      s -> {"x"}
    p.68  flow-insensitive   c -> {o1}   o1.f -> {"x","y"}   s -> {"x","y"}

0.4.44 built the flow-INSENSITIVE reading — the one the deck marks "Chosen in this course".
0.4.46 builds the flow-SENSITIVE one, over a general solver: **basic blocks** (0551),
**three-address code** (0552) and **SSA** (0553), with a strong-update transfer that is monotone
so it runs on the same solver. Ten rows pin the deck's own tables.

**NONE OF THIS ADDS A FINDING FAMILY.** The layers carry an analysis the deck describes; a tool
that says more about the program it reads does not necessarily say more about the program's
defects. Every corpus number is unchanged.

### THE VERSION RESOLVER, WHICH WAS ANALYSING 38 RELEASES AGO

Running the analyzer the way the README says to run it — against a registry coordinate — printed:

    Latest version of riantr/moonbit_static_analysis is 0.4.45
    Fetching riantr/moonbit_static_analysis@0.4.45
    TARGET   riantr/moonbit_static_analysis@latest   .repos/riantr/moonbit_static_analysis/0.4.7
    SCANNED  46 files under .repos/riantr/moonbit_static_analysis/0.4.7

It fetched 0.4.45 and analysed **0.4.7**. The cause: the resolver took the LAST entry of a
`readdir`, and `readdir` does not sort — so "the last entry" was the LEXICOGRAPHIC maximum, and
"0.4.7" sorts above "0.4.45" while 7 is BELOW 45 as a number. Versions are now compared as
numbers, and a row pins it.

### THE RECORD, AND THE ONE READING THIS TREE DOES NOT BUILD

0558 prints the deck's own configuration table — four factors, eight options — cell by cell
against this tree, with the row that pins each cell, and the four "chosen in this course" marks
MEASURED by word-box coordinates rather than read off the text layer. Five cells are built and
three are not, and the three absences are not alike: `storeless` never gets a slide in the deck,
context-sensitive needs a call graph the attachment does not contain, and demand-driven gets six
slides and still stops one rule short of the rule that would determine it.

### MEASURED

The full release gate on this release's tree: **122 rows, 121 True, 1 False**, and the one red
row is the long-standing `per-function census control` (the toolchain's `moon` cannot type-check
the pinned core). Diffed against the previous release's gate log with the timings stripped, the
two are identical line for line except the commit hash.

The cross-check against `riantr/LunaFlow` **0.1.5**, on this repository's own tree:

    LunaFlow 0.1.5    dead_code 0   unreachable 0   infinite_loop 0
    this analyzer    module view actionable 0, per-function view actionable 0

and 0.1.5's own report now DISCLOSES its CFG coverage ("600 of 2417 — the first 600 in file
order; 1817 functions had no CFG and can carry no CFG finding"), which is the kind of limitation
a cross-check is worth more for.

### PUBLISHED

0.4.46 is tagged at `7d0ba68` on both remotes, CI's `gate` and `publish` are green on that
commit, the GitHub release is published, and the registry serves it with `latest_version =
0.4.46`.

    published 0.4.46  wasm 53A24C3E...  660472 bytes  checksum aa43ce37...  2026-11-11T13:43:21Z

The published bytes were checked against the host contract — 93 symbols, the toolchain's bundled
core at the contracted floor — and the shipped artifact over this project's own source reports
**ZERO** unreachable-code findings where 0.4.45 reported three.

## 0.4.48 — the pointer analysis gets its picture, its call graph, its heap and its three abstractions; and the release gate that had been red at 0.4.47

**WHAT THIS RELEASE CARRIES.** Five increments. Four of them finish the lecture's pointer
analysis — the four cells that were ABSENT when the two decks were re-read against this
tree — and the fifth repairs the release gate itself.

| increment | what it is | reaches a user's report? |
|---|---|---|
| 0579 | the pointer flow graph — the deck's own picture, edge for edge, and its own trace | no — a library-level measurement |
| 0580 | the interprocedural algorithm, with the call graph built on the fly | no |
| 0581 | the context-sensitive heap — both of the deck's columns, row for row | no |
| 0582 | the three abstractions compared, and the type variant | no |
| 0583 | the four mutation gates that had been red since 0570, re-pointed and measured | no — but it is why this release exists |

### THE HEADLINE: FOUR ABSENT CELLS, NOW PRESENT

The two lecture decks were re-read against this tree: `9-10_PTA-FD.pdf` (153 pages) and
`11-12_PTA-CS.pdf` (178 pages). Thirteen cells were checked, and the audit's answer was
**5 present, 4 partial, 4 absent**. The four absent ones are what this release adds:

| the deck's cell | where it lives now | increment |
|---|---|---|
| the pointer flow graph, and the differential propagation over it | `src/flow/pfg.mbt` | 0579 |
| the interprocedural algorithm, with the call graph built on the fly | `src/flow/pta_inter.mbt` | 0580 |
| the context-sensitive heap — both of the deck's p.56 columns | `src/flow/pta_heap_ctx.mbt` | 0581 |
| the type variant, and the relation among the three abstractions | `src/flow/pta_variants.mbt` | 0582 |

None of them reports a finding: they are measurements with public APIs and their own test
rows, and the report pipeline calls none of them. That is the same split 0.4.47 made
plainly — *built* and *visible* are different claims — repeated here on purpose.

### THE DECK'S OWN EXAMPLES ARE REPRODUCED, NOT DESCRIBED

The pointer flow graph prints the deck's own picture: the same edges, the same points-to
sets, and the deck's own trace. The context-sensitive heap reproduces **both** of the
deck's p.56 columns, row for row, and the deck's own measurement of three allocations
collapsing to one context. The type variant reproduces the deck's relationship — a type
context is a coarser abstraction over an object context, and the call-site and object
abstractions are incomparable — and says so where the deck's own ordering is NOT reproduced,
because that ordering is an empirical result on ten Java programs and this tree analyses
MoonBit.

TWO BOUNDARIES ARE STATED RATHER THAN GLOSSED, because a measurement that pretends to be
more than it is is worse than one that says "unknown":

  * the deck's `InType(o_i)` is the type CONTAINING the allocation site, and this tree's
    AST HAS NO METHOD BODIES, so the type context here is the receiver's **declared**
    type — the same kind of abstraction, and the deck's own measurement reproduced;
  * the deck's `ProcessCall(x, o_i)` is receiver-driven, so a call to a top-level function
    is processed ONCE, when its caller becomes reachable.

### THE FIFTH INCREMENT IS THE ONE THAT MAKES THE RELEASE WORTHY OF THE NAME

The release gate was RED, and it had been red at four of its 87 mutation gates. The cause
is not a bad gate: **a mutation gate anchors on the exact text of a source site**, and 0570
and 0571 moved those sites without moving the anchors, so the four gates' pre-flight
aborted with *"N pattern(s) absent. No suite was run."* and the gates did not test
anything at all.

MEASURED over every release tag, per anchor: the four gates are **green at every tag from
v0.4.30 through v0.4.46** and **red at v0.4.47** — so 0.4.47 is the one release that was
cut with the local release gate red. The gate's own last line said *"Nothing was published
and no tag should be pushed."* and something was published anyway. That is recorded here
because the tool did its job and the process did not.

THE FIX IS A RE-ANCHOR AND NOT A RETIREMENT: the code those mutations test is ALIVE, so
each anchor is re-pointed at the current code and every replacement keeps everything except
the one thing its mutation is about. 0507's anchor is made future-proof while it is at it —
it now names the map's DEFAULT, which no new family can displace, instead of the last
family id, which the next family would break.

MEASURED, each gate on its own: 0439 **7 of 7 killed**, 0442 **5 of 5**, 0467 **7 killed
and 1 expected survivor**, 0507 **14 killed and 1 expected survivor** — every restore
verified byte-identical by the harness, and every tracked file under `src/` hashed before
and after each of the four runs by an independent check.

### WHAT THIS RELEASE DOES NOT CHANGE

The analyzer's verdicts on other people's code are unchanged: the four new modules are
library-level and the report pipeline calls none of them, the seven pinned corpora still
MATCH their baselines, and the self-scan is still **0 actionable**.

Tests: 1,607 → **1,625** on wasm, 1,465 → **1,483** on js and wasm-gc. No new finding
family: the roster stays at 17, and no family id was renumbered.


### PUBLISHED

0.4.48 is tagged at `cc17e1c` on both remotes, CI's `gate` and `publish` are green on that
commit, the GitHub release is published, and the registry serves it with `latest_version =
0.4.48`.

    published 0.4.48  wasm 6F38F3D9...  685218 bytes  checksum 2468b30c...  2026-11-14T18:42:21Z

AND THE PUBLISHED BYTES ARE CLEAN. MEASURED with the published coordinates: the artifact the
registry serves scans its own shipped source at **243/243** files parsed, `actionable=0`,
and it requires exactly the 93 contracted host symbols with no `moonbitlang/async` dependency.

AND THE PUBLISHED ARTIFACT DIFFERS FROM 0.4.47'S BY EXACTLY ONE BYTE — the version character
inside the coordinate the artifact embeds. MEASURED, byte for byte: 685218 bytes both, and
the single differing byte is the `7`→`8` of `@0.4.47`→`@0.4.48`.

THE REASON IS THE FOUR INCREMENTS THEMSELVES: the pointer flow graph, the interprocedural
analysis, the context-sensitive heap and the type variant have **no non-test caller**, so the
published wasm — which is built without the test files — does not carry them. The published
SOURCE tree does: eight files that 0.4.47's does not have, 216 → 224 `.mbt` files under
`src/`.

That is the honest claim for this release, and it is the one 0.4.47 made: **built** and
**visible** are different claims. A user who installs 0.4.48 gets the four analyses in the
source; the artifact they run is the same analyzer, with a new version string.

## 0.4.47 — the course's own analyses, and the two findings that reach a user

**WHAT THIS RELEASE CARRIES.** Six increments, and they are one subject: the analyses a
compiler course asks for, built from that course's own slides. Two of them are visible in a
report; four are library-level, and this release says which is which.

| increment | what it is | reaches a user's report? |
|---|---|---|
| 0571 | the sign analysis — the sign of every variable — and the two checks it buys | **yes** — `MSA-016` and `MSA-017` |
| 0572 | reaching definitions (may, forward) | no — a library-level measurement |
| 0573 | intraprocedural constant propagation over the CFG, and the work-list reading of the solver | no |
| 0574 | the call graph: whole-program, resolved over the trait hierarchy | no |
| 0575 | the context-sensitive and the demand-driven readings of the pointer analysis | no |
| 0576 | the storeless heap abstraction, on the survey the lecture itself cites | no |

### THE HEADLINE: TWO NEW FINDINGS, AND THE COMPILER SAYS NEITHER SHAPE

`MSA-016` (`DivisionByZero`) and `MSA-017` (`NegativeIndex`) are new in this release. They are
the course's own two applications of one analysis: determine the **sign** (`+`, `-`, `0`) of
every variable, so that a division by zero and a negative array index can be caught.

MEASURED against the compiler: `moon check` on a probe holding `1 / 0`, `10 / y`, `arr[-1]`,
`arr[0 - 1]` and `arr[0]` exits 0 and says nothing about either shape. So a finding here is
not a duplicate of what the compiler already says — it is the only thing in the toolchain that
says it.

The answer is in the **must** direction, which is the only safe direction for a claim about a
crash: a divisor whose sign is unknown is **not** reported, because the tool says *this
division **does** divide by zero* only when it can prove it. The two are separate families
because they are claims about separate operands — `MSA-016` is about the divisor (`/` and `%`),
`MSA-017` about the index — and one line can carry both.

### THE OTHER FOUR ARE MEASUREMENTS, AND THE REPORT SAYS SO BY SAYING NOTHING

Reaching definitions, intraprocedural constant propagation, the call graph, the
context-sensitive and demand-driven readings of the pointer analysis, and the storeless heap
abstraction are **library-level**: each is a measurement with a public API and its own test
rows, and none of them reports a finding. The report pipeline calls five things from the
data-flow package, and these are not among them.

That split is deliberate, and it is worth stating plainly, because *built* and *visible* are
different claims. A user of this tool sees **two new findings** from these six increments and
nothing else. A reader of the source sees six analyses the course asks for, each with its own
rows and its own boundaries.

MEASURED, by running the published artifact and the current tree over the same file: the
published **0.4.46** reports `actionable=0` where this release reports two findings
(`MSA-016`, `MSA-017`). That gap is why this release exists.

### WHAT IS NOT HERE

The course has four more lectures, and none of them has been read, so nothing in this release
claims to cover them.

### PUBLISHED

0.4.47 is tagged at `bd69624` on both remotes, CI's `gate` and `publish` are green on that
commit, the GitHub release is published, and the registry serves it with `latest_version =
0.4.47`.

    published 0.4.47  wasm 5144FE0F...  685218 bytes  checksum dc340827...  2026-11-14T12:31:08Z

AND THE PUBLISHED BYTES DO WHAT THIS RELEASE PROMISED. MEASURED on the same file, with the
published coordinates: **0.4.46** reported `actionable=0` and **0.4.47** reports two findings
— `MSA-016` (the divisor is definitely zero) and `MSA-017` (the index is definitely negative).
The gap is closed IN THE BYTES A USER GETS, not in a local build.

Scanned over its own shipped source, the artifact the registry serves is clean: **235/235**
files parsed, `actionable=0`, and it requires exactly the 93 contracted host symbols with no
`moonbitlang/async` dependency.

## 0.4.45 — the async runtime moved into the toolchain, and the dependency is gone

This release has one subject and three consequences, and the consequences are the point:
**this package no longer depends on `moonbitlang/async` at all.** The runtime is now
`moonbitlang/core/async`, part of the `moonbitlang/core` module that the user's toolchain
already bundles, so `moon.mod` has no import block and there is no version to keep in step
with the user's toolchain.

**WHY THAT IS NOT A COSMETIC CHANGE.** The disagreement between "the version this package
pins" and "the version the user's toolchain has" is what broke 0.4.38: the pin said
`moonbitlang/async` 0.22.6, whose three console-job externs a toolchain bundling 0.22.5
cannot supply, and the artifact failed to instantiate before the analyzer ran a line. With
the runtime bundled, the build and the host come from the SAME toolchain and the artifact
cannot ask for symbols the host was never going to have.

**THE HOST ABI NAME DID NOT CHANGE, BUT THE SYMBOL SET DID.** A wasm import's module name
comes from the FFI declaration in the source, and `moonbitlang/core/async` still declares
its host externs under the name `moonbitlang/async` — measured in the toolchain's own
source. So the host supplies the same module as before. The set went **90 → 93**:

| | symbols |
|---|---|
| new | `stdio/get_stdio_handle`, `thread_pool/get_read_console_result`, `thread_pool/make_read_console_job`, `thread_pool/make_write_console_job`, `thread_pool/run_job` |
| gone | `io/errno_is_read_EOF/windows`, `thread_pool/errno_is_cancelled` |

**AND THE FLOOR WENT UP WITH IT.** MEASURED: the standalone `moonbitlang/async` 0.22.5
covers only **89** of the 93. The bundled `moonbitlang/core` **0.10.20+65efd5b93**
declares 215 externs and covers all 93. So **0.4.45 needs a toolchain bundling
`moonbitlang/core` 0.10.20+65efd5b93 or later** — moon 0.1.20261104 or later — and a
toolchain still bundling the standalone module cannot instantiate it. That is the trade,
and it is written down in the README and in `moon.mod` rather than discovered by a user.

**The gate was rewritten to match, because the old one checked a pin that no longer
exists.** `check_host_requirements.ps1` now compares the artifact's import surface against
the contract in both directions as before, but the floor is checked against the
**toolchain's bundled core** instead of against a package this repository pinned, and it
**refuses a `moonbitlang/async` dependency coming back** — because a dependency on the
standalone module would make the import surface a function of a version this repository
chooses, which is the failure the swap removed. The contract file now names
`min-host-core` and `host-abi-module` instead of `min-host-async`, and the ABI module name
is read FROM the contract rather than written into the gate as a literal.

**The API is not the same API, and the port is in the release.** The merged runtime renamed
and reshaped four things the code used: `fs.read_file` → `fs.read_text` and
`fs.write_file` → `fs.write_text` (the merged runtime has no `Data`-returning file read),
`process.run` returns a `ProcessResult` whose `exit_code` is a field rather than the
return value, and `process.collect_output` is **gone** — `run` takes the redirection as an
argument (`stdout=Collect`) and the streams come back through `stdout_text()`. One
behaviour changed as a side effect and is worth naming: a file that is not valid UTF-8 used
to be skipped **silently** and is now reported with the same `SKIP … unreadable:` line every
other unreadable file gets.

**`moonbitlang/core/async` IS MARKED EXPERIMENTAL**, so the three packages that use it
(`moon.pkg`, `src/sa/moon.pkg`, `src/jsoncli/moon.pkg`) declare
`options("allow-experimental-packages": …)`. A package that ships with your toolchain and a
package that is not yet stable are two different things, and this one is both.

**The docs that still described the old setup were swept — by measurement, not by
substitution.** Six files named the old runtime, the old symbol count, or the old floor.
The one that mattered most was `SKILL.md`: it said the wasm "imports 90 symbols" and told
the reader that "0.4.39 is built against async 0.22.5 and links on any toolchain bundling
0.22.4 or 0.22.5" — and that paragraph IS the troubleshooting note for the exact error a
user hits when their toolchain is too old. Being wrong in a changelog is a blemish; being
wrong in that paragraph sends the user to upgrade the analyzer instead of the toolchain,
which is the one thing that cannot help them. `src/sa/main.mbt` was sharper still: it
opened with "file IO and subprocesses come from `moonbitlang/async`, NOT FROM CORE", and
the swap makes that sentence **false**. What was left alone matters more than what was
changed — `EXTENSIONS.md` mentions `moonbitlang/async` seven times, and the analyzer's own
source mentions it 34 times across 10 files, and almost every one of those is a
**provenance citation** naming the corpus a measurement was taken against. The dependency
is gone; the corpus is not. A global find-and-replace would have rewritten those 41
citations into claims about a package this repository no longer imports, and the compiler
would not have noticed one of them.

**A pinned line moved, and the gate caught it.** `check_transfer_scope.ps1` resolves every
line number of 0525's TRANSFER MAP against the tree. This release's own documentation sweep
moved one of them: `src/sa/main.mbt` opened with the sentence quoted above, and correcting
it from two lines to three added one line to a file that 1,287 lines below it carries a
pinned site, so `fn filtered_reports` moved from 1,287 to 1,288. The map was re-measured
and corrected, and the check was **not** weakened — the obvious "fix" would have been to
match the token anywhere in the file instead of at the pinned line, and the map's entire
value is that it says *where*, not just *what*. That is the third time this map has
drifted and the third time the gate caught it rather than a reader.

**THE GATE, BEFORE PUBLICATION — AND THE ACCOUNTING, BECAUSE IT IS TWO RUNS.** The full gate
reports **117 stage rows: 116 True, 1 False**, and the one False is `published package
self-scan`, which fetches the version in `moon.mod` from the registry and cannot pass before
that version is published. Every other row is True — all 87 mutation gates, the host
contract, the self-scan, the README gate, the eight structural gates.

**BUT THE ROWS BEHIND THAT RED ONE DID NOT RUN.** `release.ps1` guards the last block with
`if ($failed.Count -eq 0)`, so while the published self-scan is red the corpus comparison and
the per-function census are skipped — 117 rows now, 122 after publication. They were
therefore measured in a second run with `-SkipMutations`, which skips the published
self-scan and lets that block run: the corpus comparison **MATCHes on all seven corpora**
(19,616 notices across the eight trees), the per-function census **MATCHes** (TOTAL 28
actionable, DEMOTED 21), and the per-function census control is the **recorded** red —
`BASELINE FAILED: … abort/pkg.mbti:4`, byte-identical to 0.4.44 and 0.4.43, caused by moon
0.1.20261104 beginning to type-check interface files against a corpus pin that predates it.
Neither the corpus nor the toolchain moved in this release.

**AND THE PUBLISHED BYTES ANSWERED THE QUESTION THE LOCAL BUILD COULD NOT.** 0.4.45 is tagged
at `752624b` on both remotes, CI's `gate` and `publish` are green on that commit, the GitHub
release is published, and the registry serves it from `2026-11-09T16:25:03Z` with
`latest_version = 0.4.45`. The published-package self-scan asks the registry for 0.4.45,
reads the tree the registry actually serves, and scans **that**: 203 files, 203 parsed,
actionable 0, 1,679 notices, and — the number that matters — **exactly the 93 contracted
symbols**, `moon.mod` importing 0 paths, the toolchain bundling the contracted core, and
all 93 covered by its 215 externs. The local gate reads the wasm this repository built; that
one read the wasm the **registry compiled and serves**, which is what a user instantiates.
The package also runs: `moonx riantr/moonbit_static_analysis@0.4.45` on a one-file target
scanned it and found the unused binding. (0.4.38's failure was an artifact that could not
even be **instantiated**; that is now impossible by construction rather than by luck.)

MEASURED: 1,458 tests on wasm and 1,322 on each of js and wasm-gc — unchanged, and the
self-scan reads 204 files, 1,679 notices, 133 printed + 1,546 aggregated, actionable 0, the
same numbers 0.4.44 published. The seven pinned corpora are untouched: nothing about the
analyzer's findings changed.

## 0.4.44 — the flow framework becomes general: a CFG, liveness, a dead-store family, an infinite-height lattice, must analysis, edge transfer, and pointer analysis

Twenty-three increments, each measured and each with its own section in
`_verify/NARRATIVE.md` (§0525–§0547). The through-line is one object arriving and then being
generalised three times: this tree had no control-flow graph, and everything below is what grew
once it had one.

**1. A CFG, a fixed point, and the first analysis built on it (§0526–§0528).** `src/flow/cfg.mbt`
is a graph over ONE function body: `NodeKind` carries the statement, `succ`/`pred` are derived
rather than maintained by hand (`pred_of` computes the inverse, because two structures that can
disagree will), and `worklist.mbt` is a worklist solver over a `Lattice`. Live variables went on
top of that, then `MSA-015 FDeadStore` — a store whose value nobody reads. Shipped against real
code, with the two ways the first version was wrong written down in the narrative.

**2. A return expression is a read (§0531).** Auditing the new family on other people's code found
a CFG defect behind 20 of its 29 corpus findings: `return e` evaluated `e` in a node with no
successor, so a binding read *only* in a `return` looked unread. The family's own false positives
found a defect in the graph every finding sits on.

**3. An infinite-height lattice, and two expectations the book refuted (§0529).** The interval
domain with widening and narrowing, pinned against the book's own printed numbers rather than
against the implementation's — and two of those numbers corrected the tests, not the other way
round.

**4. Six of fifteen families have ever fired (§0530–§0536, §0538–§0542).** Adequacy counted instead
of asserted: across the pinned corpora, six of the fifteen families have ever produced a finding on
someone else's code. `MSA-011`'s over-report was fixed (§0537); an attempted fix was measured and
**reverted** because its hypothesis was wrong (§0535); the tenth family projection was filled from
what the families have actually decided (§0539); and the nine remaining `MSA-015` findings were read
one class at a time (§0542), which corrected §0532's second class.

**5. The framework was may-only, then intra-only, then graph-bound (§0544–§0547).** Three missing
terms, one increment each. A MUST analysis (`available expressions`) proved the solver was may-only
(§0544). The lattice laws the solvers depend on are now checked rather than asserted (§0545). Edge
transfer turned "node transfer" into "node transfer + EDGE transfer" over an ICFG, which is what
interprocedural constant propagation needs and what a `(node, state) -> state` solver cannot even
state (§0546). And pointer analysis arrived as the first analysis here that is **not a graph
problem at all**: flow-insensitivity makes the program an unordered set of statements, so the CFGs
are read for the statements and every edge in them is ignored (§0547).

**The framework increments add no findings, and that is deliberate.** §0544–§0547 wire nothing into
the report stream, so no corpus SUMMARY moves: the seven pinned corpora read exactly what they read
at 0.4.43, and the only movement is this repository's own source. Whether "this pointer can only
point at one object" or "this call has a constant result" should speak is its own increment with its
own audit.

**What the release measures.** 1,458 tests on wasm and 1,322 on each of js and wasm-gc; 15 families,
15 ids, a three-value confidence axis; 87 numbered gates and 504 live mutations (461 expect a kill,
384 name the test); the eight pinned trees carry **19,616** notices, which the `NOTICES` table counts
as **3,402** printed per line and **16,214** aggregated, with the rendered `notice:` line count equal
to `printed` on every tree. Own source: 204 files, 1,679 notices. With the region suppression
switched off: **586** `UnusedLocal` and **1,152** `UnusedParam`, so the shipped suppression hides 585
locals.

**The `moonbitlang/async` pin stays at 0.22.5, re-measured rather than assumed.** The registry's
latest is 0.22.7, and building against it moves the published wasm from 104 imports (90 from
`moonbitlang/async`) to 107 (93), adding three console-job symbols the host must supply. That raises
the MINIMUM HOST TOOLCHAIN — a user whose toolchain bundles 0.22.5 would get "function import
requires a callable" at instantiation — so it is a decision, not a routine bump, and
`check_host_requirements.ps1` now names the three symbols in the failure instead of letting a future
bump land quietly. See the comment in `moon.mod`.

## 0.4.43 — five increments: contracts, adequacy, two constraint families, checkable assertions, and an audit that found a false positive

This release is a series of five, each measured and each with its own section in
`_verify/NARRATIVE.md` (§0520–§0524).

**1. A family is a contract, not an id (§0520).** Every family now declares three things
beside its severity: the property it asserts, the assumption that property is sound under,
and what it does **not** cover. `--explain MSA-011` prints one family's three parts and
stops; `--explain-all` prints the roster. No scan runs either way. `check_family_roster.ps1`
holds the three tables to the enum, one arm per family, so a family added later cannot ship
with an empty contract.

**2. Adequacy as a number (§0521).** `--metrics` appends a block after the `SUMMARY`:
files understood, call sites **visited** and **checked** with their share, findings by
family × severity × confidence, and the declared scope-limit count. `n_unchecked` had been
printed for eight releases with no denominator, so "340 unchecked" read as reassuring on a
tree with 20,000 call sites and as damning on one with 400. Two things were measured while
building it and are the reason the block says what it says:

* the first version counted **visits**, and a call in a block's **tail** is typed twice —
  once as a statement, once as the tail carrying the return hint. Measured as exactly +1 per
  fixture: `{ f() }` gave 2, `{ f(); f() }` gave 3. Counting is now deduplicated by span;
  the typing is unchanged.
* `unchecked=` keeps its 0507 meaning (**visits**) because its printed value is pinned by the
  corpus stages, so on this project's own tree `sites − checked − unchecked` is **−16**. The
  block therefore computes `not-verified = sites − checked` and says on the line that the two
  counters are not arithmetically related.

Measured on its own source: **199 files**, `sites=5048`, `checked=415` (**8.2%**). That share
is an **upper bound** and the line says so: the type lens does not type the arguments of a
call whose name never resolved, so `ignore(s.length())` is 2 sites and not 3.

**3. Two families about VALUES, not flow (§0522).** `Unreachable` reasoned about flow; nothing
reasoned about what the values could be, so a branch no input reaches was invisible — the V&V
deck's **infeasible path**, whose domain is `D[P]` and whose emptiness is the justification.

    MSA-013  InfeasibleBranch   the guards on the way to this branch contradict it: D[P] = { }
    MSA-014  RedundantGuard     the guards before this test already force its outcome

Bounded on purpose: a fact exists only for an **immutable local compared against an integer
literal**. Contradictory, implied, and **undecided** are three outcomes; only the first two are
findings, and the third is named in the family's contract so silence is not read as "reachable".
Two real bugs were caught by its own tests: the loop arms re-entered the same `SWhile` forever
(the pipeline test binary crashed), and a fact proved before a loop survived it, so a reachable
branch was reported contradictory (`1 != 0`).

**4. A finding is a machine-checkable assertion (§0523).** The JSON `Finding` now carries
`predicate: {check, params}` — a stable check id plus named arguments — for the eight families
whose claim is a NAME or a POSITION (`no_visible_binding`, `local_never_read`, `param_never_read`,
`param_reassigned`, `after_flow_exit`, `suppression_matches_no_finding`, `path_domain_empty`,
`guard_already_forced`). Six families deliberately carry **none**: `ParseError` is a statement
about what the analyzer read, and the five type families assert a relation a consumer could check
only by reimplementing the type model. A name-shaped family whose message lost its quotes yields
no predicate rather than `name: ""`.

**5. The `MSA-011` audit, and the false positive it found (§0524).** The deck separates
unreachable code, **dead** code ("executed, but irrelevant") and an infeasible path. `MSA-011`
covers the first; `MSA-013` covers the third; **dead code is covered by no family**, which its
contract now says. And the audit found this, by measuring:

    fn f(c : Bool) -> Int { if c { return 1 } ; return 2 }   +   let x = f(true)
    -> 5:3 - warning: unreachable code                          ← WRONG

`f(false)` returns 2. The behavioral lens executed `f` with `c` bound to the **call site's**
`true`. A guard on "the preceding statement is a source-level terminator" was tried and
**reverted**: it reddened seven deliberate tests, because code after an `if` whose every branch
terminates IS dead, and so is code after an `if` whose condition folds to a literal. Separating
"decided by a literal" from "decided by the argument this execution saw" means binding callee
parameters abstractly — its own increment. The over-report therefore stands, is named in the
family's `excluded` contract, and is **pinned by a test that asserts the wrong answer** with
instructions to delete itself when the fix lands.

**Dependencies are unchanged.** `moonbitlang/async` stays at **0.22.5**, deliberately. The
registry's latest is 0.22.7, which declares 194 externs and **drops 22 of the 90** the artifact
imports — building against it would reproduce 0.4.38's uninstantiable wasm on toolchains that
bundle 0.22.4/0.22.5. `_verify/check_host_requirements.ps1` holds the artifact to that floor.

**Measured on this release:** 14 families, roster contiguous from `MSA-001`; wasm **1367/1367**,
js and wasm-gc **1231/1231**; own-source self-scan 199 files, 1721 notices, `actionable=0`.

## 0.4.42 — the compiler deprecated the syntax this tree is written in, and CI was red on master

**THE ANALYZER'S BEHAVIOUR DID NOT CHANGE.** The findings, the rules and the artifact's import
surface are the ones 0.4.41 shipped. What changed is the SPELLING of every trait derivation in the
source, and the two record corrections that had been sitting on `master` unreleased.

### THE TOOLCHAIN MOVED, AND THE TREE STOPPED COMPILING

MEASURED 2026-11-06: the toolchain is `moon 0.1.20261104 (940aa18)`, four days newer than the
`0.1.20261028` that 0.4.40 and 0.4.41 were verified on. It reports the trailing derivation form as
an error under `--deny-warn`:

    deprecated_syntax: The syntax `derive(...)` is deprecated.
    Use `#derive(...)` before the type declaration instead.

That made `moon check --deny-warn` exit 1 with **seven** errors in `src/core/core.mbt` — the first
package to compile; the rest of the tree was never reached. **And it was not a local problem: CI
was RED on `master`.** `gate` failed on `08815e3` and on `3757077` with the same
`deprecated_syntax` error, while `813c0de` (2026-11-02) was green. Every push since the toolchain
moved has been failing.

**THE MIGRATION IS 34 SITES IN 8 FILES**, not a find-and-replace across the tree: `ast` 12, `core`
7, `jsoncli` 5, `types` 3, `walk` 3, `interp` 2, `lexer` 1, `moonfiles` 1. An earlier count of 71
was wrong — it included the generated `.mbti` files and `derive(...)` occurrences inside strings
and comments, which are not declarations.

**THE MIGRATOR IS `moon fmt`.** Run on a tree that was already `fmt --check` clean, it produced
exactly the eight-file diff and nothing else: `#derive(Eq)` inserted above each declaration, the
trailing `} derive(Eq)` removed, doc comments left where they were. The toolchain's own formatter
knows the new syntax, so no hand-rolled rewriter was needed — and none was written.

MEASURED after the migration:

    moon check --deny-warn                     exit 0  (was exit 1 with 7 errors)
    moon fmt --check                           exit 0
    moon test --target wasm                    1330/1330
    moon test --target js                      1204/1204
    moon test --target wasm-gc                 1204/1204
    moon build --target wasm                   exit 0

The three test counts are exactly the numbers the README already published, so no test needed
changing and no test moved.

**AND THE ANALYZER ALREADY READ THE NEW FORM.** Measured with the published 0.4.41 wasm before
touching anything: `#derive(Eq)` above a declaration parses with **zero** defects and produces
**one** notice (the declaration itself), while the trailing form produces **two** (the declaration
plus a separate `derive declaration` notice). So the parser needed no new production, and the
migration only REMOVES notices.

### THE OWN-SOURCE NUMBERS MOVED, AND THEY ARE RE-MEASURED RATHER THAN REASONED ABOUT

Migrating 34 sites removes 34 `derive declaration` notices from the tree's own scan:

| | before | after |
|---|---|---|
| files scanned / parsed | 189 / 189 | **189 / 189** |
| actionable | 0 | **0** |
| notices | 1699 | **1665** |
| — `derive` declaration | 54 | **20** |
| — printed / aggregated | 125 / 1574 | **125 / 1540** |

The `derive` count does not reach zero, and the reason is worth stating: **twenty of those notices
are in untracked `_verify/_work_*.mbt` scratch copies** of older source files. The scanner walks
the working tree, not the index, so it sees them; on a clean checkout that row would read 0. The
pin describes the tree the gate actually runs on, which is the same convention the file count has
always used.

### THE TWO RECORD CORRECTIONS THAT RIDE ALONG

Both were committed to `master` but never released, so 0.4.42 is where a reader first gets them:

1. **The published record named the wrong artifact.** 0.4.41's narrative gave 0.4.40's artifact
   hash under the heading "the shipped artifact", so a reader who installed 0.4.41 and checked the
   bytes they got would get a mismatch. The record now carries **one row per release**, and the
   rows accumulate — a published artifact is immutable, so a row that names one is true forever.
   `_verify/check_transfer_scope.ps1` re-hashes every row it can resolve.
2. **That gate's row requirement is keyed to the release tag**, not to `moon.mod`. An artifact's
   hash cannot exist before the registry compiles it, so demanding a row for whatever version the
   tree declares would make every release uncuttable. A tag with no row is still a failure. Two
   further bugs were found and fixed while testing it: a failed `git` call was being read as
   evidence that a tag existed (the exit code is the answer, not whether output appeared), and the
   self-test's mutation hardcoded a version, so it stopped applying the moment the version moved.

### THE DEPENDENCY PIN DID NOT MOVE

`moonbitlang/async`'s newest published version is still **0.22.7** — re-checked 2026-11-06 — and it
was already measured on 2026-11-02: 194 externs, and it **drops 22** of the 90 the host contract
requires, so it is a different surface rather than a bigger one. The pin stays at **0.22.5**, the
newest MEASURED to have a host surface a toolchain bundling 0.22.4 or 0.22.5 can satisfy, and
`_verify/check_host_requirements.ps1` holds the artifact to it.

### THE GATE, BEFORE PUBLICATION

    RELEASE GATE FAILED: selfscan-published
    116 stage rows True, one False
    the False is `published package self-scan`

That one stage fetches the version in `moon.mod` from the registry and scans it, so it cannot pass
before the version is published — and while it is red the four rows behind it do not run, which is
why this run reports 116 rows and the post-publish run reports 121. **The corpus comparison is one
of those four, so this run says NOTHING about the corpus**: a stage behind a red one has not
passed, it has not run. The post-publish run measured it — all seven corpora **MATCH**, and the
eight trees carry **19,602** notices with the printed/aggregated split **3,394 / 16,208** — which
is the evidence that this release changed the REPOSITORY's spelling and not the analyzer's
behaviour.

### THE GATE, AFTER PUBLICATION: 121 ROWS, 120 TRUE, ONE FALSE

    RELEASE GATE FAILED: perfunction-control
    [MATCH ] the eight trees carry 19602 notices
    SCOPE OK: the requirements document is named, its three rows are quoted, every mapped site resolves
    120 stage rows True, one False
    the False is `per-function census control`

The row count is 121, as predicted above. The one False is the toolchain's, not this release's:
moon 0.1.20261104 began TYPE-CHECKING interface files, and the corpus's only `.mbti`
(`abort/pkg.mbti`, written 2026-10-08 and untouched since) says `fn[T] abort(String) -> T` where
`String` is not in scope in a self-hosted module — `Error: [4032] The type String is undefined`.
`abort` is foundational, so that single error stops the checker before it reads any other package:
the control's sixteen probes each came back carrying that error alone and it read **0 of 16** files.
It PASSED on that same corpus under the previous toolchain (`rel_0412a.txt`, 2026-11-03, "read by
moon check: 16 of 16").

Two repairs were tried and both reverted — dropping the interface from the copy makes the baseline
right but every probe return `errors=0`, and qualifying the type as `@builtin.String` only moves the
error to line 8. The row is left RED rather than absorbed: a control that cannot run has not passed.
It needs its own increment.

## 0.4.41 — the requirements document is one directory up, and the repository never named it

**THE ANALYZER'S BEHAVIOUR DID NOT CHANGE.** The findings, the artifact's import surface and the
meaning of every rule are the ones 0.4.40 shipped. What changed is **the record**: the
requirements document that asked for the three transfers is now named in the repository, its three
rows are quoted verbatim, each row is mapped to the place in this tree that implements it, and a
new gate keeps that map from rotting.

**THE HOLE WAS IN THE RECORD, NOT IN THE CODE.** The three transfers from PyCQA's `bandit` — a
per-finding **confidence** axis, **stable family ids** with a checked profile, and **`nosec`**
with a warning when a suppression matched nothing — were implemented, gated, released and
independently audited. But the document they came from, `bandit_review.md`, lives **one directory
above this repository**, and nothing in the repository pointed at it. A reader working from a copy
of this repository, with no network and no parent directory, could see **what was built** and not
**what was asked for**: the audit was comparing the work against an objective it could not read.

### THE THREE ROWS, AND WHERE EACH ONE LANDED

| row | what it asks for | where it landed |
|---|---|---|
| 1 | a per-finding **confidence** axis beside severity | `src/core/core.mbt:478`, `src/report/report.mbt:214`, `src/jsoncli/main.mbt:24` |
| 2 | **stable family ids** and a checked profile | `src/core/core.mbt:532`, `:583`, `:617`, `src/sa/profile.mbt:64` |
| 3 | **`nosec`**, including the stale-suppression warning | `src/sa/profile.mbt:224`, `:296`, `:341`, `src/sa/main.mbt:1045` |

Two of the three predictions were **exact, to the line**. The review said row 2 lands in
"P1 `core.mbt:491`", and measured at the tree the review read (`9763dfd^`), `src/core/core.mbt:491`
**was** `pub(all) enum Family {`. The enum sits at line 532 now because the `Confidence` enum was
added above it by that same commit; the `Lens` enum was already there, at line 455.

**Row 3 landed somewhere else**, and the reason is a property of the analyzer rather than a change
of plan. The review put it in "`parser.mbt`'s skip machinery", and the parser is **not involved**:
a suppression that matched nothing is a fact about the **final** finding set — after the lenses
have run and after the profile has removed the families the reader excluded — and a parser-level
skip runs **before** the lenses that produce that set. The per-family half needs the finding's
family, and a family is produced by a lens, not by the parser. So the `nosec` is read from the raw
source line in `src/sa/profile.mbt` and applied where the final set exists.

### THE REVIEW'S OWN PIN FOR ROW 3 WAS INVERTED BY 0507, AND THE SETTLE SAYS SO

The review observed that row 3's state was "pinned by row C3 of
`_verify/settle_0505_finding_quality.ps1`, which asserts that a `// nosec` comment suppresses
**nothing**". Measured at `db08dec`, that row read "THERE IS NO USER-FACING SUPPRESSION". It now
reads "0507 INVERTED THIS ROW'S CLAIM … the DEFAULT is the row", and pins **off by default**
rather than "there is no suppression".

**The review's status column was true when it was written.** It read the tree on **2026-10-27**;
the transfers landed in `9763dfd` on **2026-10-28**. Its "planned, not built" was correct that
day, and its evidence for row 1 — the finding record was still `line, col, severity, message,
family, lenses, vst`, and `src/` contained no `confidence` at all — is exactly what `9763dfd^`
holds. A dated reading is not a stale one.

### THE NEW GATE, AND WHAT IT IS NOT

`_verify/check_transfer_scope.ps1` is a release-gate stage. It names the document, quotes the three
rows verbatim, resolves every mapped `file:line` against this tree — the file exists, and the
named line still carries the named symbol — checks that the row-3 divergence is **explained**
rather than merely noted, checks the inverted pin, checks that the two measuring settles are
release-gate stages, re-hashes the published artifact when the local registry copy is here, and
checks that both READMEs reach the document and the files. Its `-SelfTest` injects a defect for
every way it could stop guarding and requires each one to be caught: **nine injected defects, all
nine caught**, and an unmutated copy still passes.

**The document is not edited.** It is the requirement, and a requirement edited to match the work
is no longer the requirement. `bandit_review.md`'s rows 4–8 — identity excludes the line,
`bandit-baseline`, SARIF, the two-axis histogram as the test oracle, skipped files as reported
facts — are the review's own further ideas, and they are **not built**. They are a list, not a gap.

### THE DEPENDENCY PIN DID NOT MOVE, AND THE REASON IS A MEASUREMENT

`moonbitlang/async`'s newest published version is still **0.22.7**, and it was already measured
on 2026-11-02: it declares 194 externs and **drops 22** of the 90 the host contract requires, so
it is not a bigger surface but a **different** one, and a build against it asks the host for
something a toolchain bundling 0.22.4 or 0.22.5 cannot supply. The pin stays at **0.22.5** — the
newest MEASURED to have a host surface those toolchains can satisfy — and
`_verify/host_requirements.txt` still says `min-host-async: 0.22.5`.
`_verify/check_host_requirements.ps1` holds the artifact to that contract on every release.
"Latest dependency first" is the rule; "the newest dependency that is a **valid host**" is the
rule that survives a user whose toolchain cannot instantiate the artifact at all.

### THE GATE

The full release gate on the tree that carries this version: **121 stage rows, every one True,
zero False**, exit 0, stderr empty. The rows that matter here: the three transfers **19 rows**,
the confidence demotion **12 rows**, the finding quality **17 rows**, and the new
transfer-scope stage. CI is not this gate — `gate.yml` compiles and tests; this gate measures.

## 0.4.40 — the published documents were wrong, and a fix that stays in the repo is not a fix

**THE ANALYZER'S BEHAVIOUR DID NOT CHANGE.** The findings, the artifact's import surface and the
meaning of every rule are the ones 0.4.39 shipped. Two things did change: the **documents that
ship with the package**, and **five calls to a core API that the toolchain deprecated**. Apart
from those, the `src/` difference is a **comment**: the number 23,331 was replaced by a claim that
a gate re-measures on every release.

### TWO CLAIMS IN THE SHIPPED README WERE WRONG, AND BOTH COST A READER SOMETHING

**1. THE README TOLD A READER TO WAIT FOR A VERSION THAT WAS ALREADY PUBLISHED.** The paragraph a
user lands on when the analyzer will not instantiate said: "use 0.4.37, or upgrade your MoonBit
toolchain, and take 0.4.39 when it is published". 0.4.39 was published on 2026-10-30, so a reader
already on 0.4.39 could not follow that sentence — the version they had was the one the sentence was
waiting for. It now says 0.4.39 **is published**.

**2. THE "NEWEST ASYNC" CLAIM WAS ASSERTED, NOT MEASURED, AND IT WAS OVERTAKEN.** Four places said
0.22.5 was the newest `moonbitlang/async` whose extern set covers the 90 symbols in the host
contract: `README.md`, `README.zh.md`, the `moon.mod` comment, and the header of
`_verify/host_requirements.txt`. Measured 2026-11-02, by fetching the package into a scratch
directory **outside** the repository — the repo's `.repos` is what the corpus stage measures, so it
must not move:

| `moonbitlang/async` | externs it declares | against the 90 contracted symbols |
|---|---|---|
| 0.22.5 | 223 | covers all 90 |
| 0.22.6 | the 223 **plus three** console jobs | asks the host for **three more** |
| 0.22.7 | **194** | **drops 22 of the 90** — the `event_bus/*` and `io/*` ones — and adds those same three |

So the two newer versions fail in **different shapes**: 0.22.6 asks the host for three more
symbols, 0.22.7 asks for a different set. Neither is a superset, so an artifact built against
either changes what it requires of the host. The four places now say what was measured and **when**,
and they say that the two newer versions fail and how they differ — a reader on 0.22.6 or 0.22.7
needs to know that upgrading this package alone will not fix their toolchain.

**THE PIN STAYS AT 0.22.5.** `_verify/check_host_requirements.ps1` holds the artifact to the 90
contracted symbols in **both** directions, so a build against 0.22.7 would import 22 symbols the
contract does not name, and the gate would reject it.

### AND THE BUILD WAS GREEN HERE AND RED ON THE RUNNER

The release gate is green on the machine that cuts it — on a toolchain. CI installs the **newest**
MoonBit toolchain on every run, and on 2026-11-02 the newest was **moon 0.1.20261029**, one day
newer than the toolchain the local gate had just passed on. The new core deprecated
`String::view`, and `moon check --deny-warn` turns a deprecation into an error:

```
Error Warning (deprecated): Use `clamped_view(start~, end~)` or `exact_view(start~, end~)` instead
```

so the publish run failed at its Gate step with **5 errors in `src/moonfiles/moonfiles.mbt`** — on
code this release never touched — and **nothing was published**. The fix is those five call sites:
`String::view` → `String::exact_view`.

**WHY `exact_view` AND NOT `clamped_view`.** The old `view` ABORTED on an invalid range — the core
guards `start_offset >= 0 && start_offset <= end_offset && end_offset <= self.length()` and calls
`abort` otherwise — and `exact_view` aborts on the same condition, where `clamped_view` would
silently truncate. Silently truncating is a different behaviour wearing a new name. The two cannot
differ at these five sites anyway: every range is the whole string, and `after_n` slices with the
**clamping** operator, so the result never starts with a split surrogate pair — which is the one
thing `exact_view` checks that `view` did not.

### AND THE GATE THAT PRODUCED THIS RELEASE GOT STRICTER

| change | what it stops |
|---|---|
| `_verify/check_notice_labels.ps1` now counts **all 19** `FParse` construction sites | a gate that counts a smaller set than the claim cannot disagree with it — it answers something else |
| `dir2_behavior_reach.ps1` and `census_perfunction.ps1` now pass `--no-auto-fetch-deps` and **assert the scan fetched nothing** | a stage that measures the corpus must not be able to rewrite it |
| the release gate's own verdict is recorded in `_verify/NARRATIVE.md` §0510, with the commit it belongs to and **which of its numbers an offline reader can re-measure** | a verdict only the tool that produced it can see is a verdict nobody can check |
| the source no longer quotes `23,331`; it states the **gated** claim — the count must be ZERO | a number measured once is a memory, not a number |

**WHAT A USER SHOULD DO.** On 0.4.40: nothing, unless the toolchain bundles an async older than
0.22.4. The findings, the artifact's import surface and the analyzer's behaviour are 0.4.39's.

## 0.4.39 — the published wasm is linked against YOUR toolchain, and a gate now checks it

**0.4.38 SHIPPED AN ARTIFACT THAT A USER COULD NOT RUN.** The report was exact:

```
Error: failed to instantiate `C:\Users\hp\.moon\registry\cache\assets\riantr\moonbit_static_analysis\0.4.38\moonbit_static_analysis.wasm`

Caused by:
    LinkError: WebAssembly.Instance(): Import #5 "moonbitlang/async" "thread_pool/make_write_console_job": function import requires a callable
```

The analyzer never ran. The module could not be **instantiated**.

**WHY.** The published wasm is not self-contained: it imports symbols from `moonbitlang/async`,
and the HOST has to supply every one of them when the module is instantiated. `moonx` supplies
them from the async package bundled with the **user's** toolchain — not from the version this
package pins in its own `moon.mod`. The 0.4.38 increment had bumped `moonbitlang/async`
0.22.5 → 0.22.6, and 0.22.6 declares three more host-provided externs than 0.22.5 does:

| symbol | declared as a host extern by |
|---|---|
| `thread_pool/make_write_console_job` | async 0.22.6 and later |
| `thread_pool/make_read_console_job` | async 0.22.6 and later |
| `thread_pool/get_read_console_result` | async 0.22.6 and later |

0.22.4 and 0.22.5 declare none of the three, and both declare the other 90 the artifact needs.
So the artifact's host requirement went from *a toolchain bundling async ≤ 0.22.5* to *a
toolchain bundling async ≥ 0.22.6* — and the bump that made it so was a routine dependency
bump that no test could see.

**MEASURED, NOT GUESSED.** The import surfaces of the two published artifacts, read straight
out of the wasm binaries:

| artifact | total imports | from `moonbitlang/async` | the three console symbols |
|---|---|---|---|
| 0.4.37 (async 0.22.5) | 104 | 90 | absent |
| 0.4.38 (async 0.22.6) | 107 | 93 | present |

**THE FIX.** `moonbitlang/async` goes back to **0.22.5** — the newest async whose extern set a
toolchain bundling 0.22.4 or 0.22.5 can satisfy — and the rebuilt artifact's import surface is
**identical** to 0.4.37's: 104 imports, 90 from async, zero added, zero removed. It links on the
toolchain 0.4.37 linked on.

**AND NOW A GATE SEES IT.** The host requirements of an artifact are a property of its **BYTES**,
and every gate in this repo runs the analyzer **from source** — the published bytes were never
linked against a host, which is exactly why nothing saw it. So:

- `_verify/host_requirements.txt` — the **contract**: the 90 symbols the artifact may require,
  and the `min-host-async` floor (0.22.5).
- `_verify/check_host_requirements.ps1` — the **gate**: it reads the wasm's import section
  directly (a small wasm reader inside the script, no extra toolchain needed), compares the
  artifact's `moonbitlang/async` imports against the contract **in both directions**, checks
  that `moon.mod`'s pin and the contracted floor are one fact, and checks that the pinned
  dependency really declares every contracted symbol as a host extern. A dependency bump that
  widens the artifact's host requirements now fails this gate instead of quietly dropping users.
- the same check runs against the **published asset** in `_verify/selfscan_published.ps1`,
  because the local build and the published bytes are two files and only one of them is what the
  user downloads.

The gate is shown to go red three ways: its own self-test (a contract that does not allow a
symbol the artifact requires, and a contract that lists one it does not), and — the real one —
against the actual 0.4.38 artifact, which it rejects with the three offending symbols named.

**WHAT A USER SHOULD DO.** On 0.4.38: use **0.4.37**, or upgrade the MoonBit toolchain. On
0.4.39: nothing, unless the toolchain bundles an async older than 0.22.4.

## 0.4.38 — a finding the analyzer does not stand behind is demoted to a notice, and it is NOT hidden

**THE CONFIDENCE AXIS WAS A COLUMN.** 0.4.37 gave every finding a confidence — `high`, `low`
or `undecided` — and rendered it in the bracket and in the JSON record. Nothing acted on it:
the `actionable` count was the number it would have been if the axis had never been built.
The clause of the `bandit` transfer that was still open is the one bandit implements as a
filter over two axes — an issue carries a severity AND a confidence, and the filter needs
BOTH to clear the thresholds. This version is that filter.

**THE RULE, IN ONE LINE.** A finding is a NOTICE iff the analyzer does not stand behind it:

    Report::is_notice()  =  is_declared_scope_limit()  ||  confidence() == Low

and the two questions are told apart **by mechanism**, not by the confidence: a scope limit
is the family AND the marker, and the low-confidence family is the family alone.
`confidence()` asks the scope-limit question and never asks `is_notice` — a pair of mutually
recursive predicates is a pair that can both be wrong in a way nothing notices.

**IT IS A DEMOTION, NOT A HIDE.** The finding keeps its family, its stable id, its confidence
and its own line on the reader's screen. What changes is the LABEL (`notice:`) and the bucket
(it is counted in `notices`, not in `actionable`).

| | before | after |
|---|---|---|
| a low-confidence finding | `error:`, and actionable | `notice:`, and a notice |
| a finding the analyzer stands behind | `error:` / `warning:` | unchanged |
| a declared scope limit | `notice:` | unchanged |

**THE FIRST IMPLEMENTATION HID THE FINDING, AND THREE SETTLES WENT RED.** The split that
decides which notices get a line used `!r.is_notice()`, so the demoted finding was aggregated
with the scope limits — and the 0505 and 0507 settles, whose rows claim that the analyzer
REPORTS an undefined name, went red. Those rows are the house's own record of what the
analyzer says, and a demotion that changes what it says is not a demotion. The split now keys
on the scope-limit question: a scope limit is a SHAPE and aggregates, and a low-confidence
finding is SPECIFIC — a name, at a line — and is printed.

Measured on the seven pinned corpora, in the per-function view:

    actionable    50 -> 29
    demoted        0 -> 21   (moonbit_core 19, proton 2)

and in the per-file view of `moonbit_core`:

    actionable    28 -> 10
    notices    10096 -> 10114   (+18)
    printed     1144 -> 1162    (+18 -- the demoted ones, which are printed)
    aggregated  8952 -> 8952    (unchanged -- a demoted finding is never aggregated)

The per-function census now keeps the demoted set in its own table and its own total, beside
the actionable one: a set of findings that leaves the census is a set that can go missing
silently. All 21 carry the confidence `low`, and all 21 landed in a named family — the four
the false-positive tracker already knew (A, B, F and L).

**AND THE GATE THAT CHECKED IT WENT RED FIRST, AND WAS FIXED.** The corpus stage reconciled
"the rendered `ParseError` lines" against the table's `printed` count, and that equality WAS
the proof that no ParseError-family defect existed — a defect of that family renders `error:`
and is counted by the same matcher. The demotion broke it by construction: the demoted
findings render `notice:` and carry their own family, so the two counts became two different
sets, and the stage went red on `moonbit_core` with `rendered 1144 ParseError lines, the
table says 1162 were printed`. The count is now of the RENDERED NOTICE lines — the scope
limits and the demoted findings together, which is what `printed` means now — and the
ParseError family keeps its OWN check beside the reconciliation: a defect of that family
renders `error:`, and the count of those must be zero. A gate whose expected value is zero
needs a control, because zero is also what a counter that counts nothing produces: a new
stage runs that same counter over a REAL malformed interface file and requires it to see the
defect.

**AND THE RELEASE RUN ITSELF FAILED ON A GATE THAT HAD NOT RUN.** Gate 0470 aborted at
its BASELINE with "the suite does not compile", and its transcript shows `moon test`
printed nothing at all — no summary, no diagnostic, no output on either stream. That is
the shape of a run that never happened, and the suite was fine: 1330/1330 in every other
gate of the same run, and 0470 standalone is 5 of 5 killed on the same tree. The harness
already had the rule for the MUTATION runs — no summary and no compiler diagnostic is a
failed measurement, retried once, and a failed gate if the retry does not happen either —
and the baseline, one step earlier in the same file, did not. It does now: the baseline
is retried once on the same condition, a compiler diagnostic is still a verdict about the
tree and is not retried, and the retry cannot manufacture a pass.

**THE TWO VIEWS COUNT DIFFERENT NAMES, AND THE README SAYS SO WHERE BOTH ARE PUBLISHED.**
The census counts 21 demoted findings and the module view counts 18, and the difference is
not a rounding: in `moonbit_core` the per-function view reports 19 and the module view 18,
and only **15** of those are the same site. They are two analyses — this one takes every
function as an entry point, the module view takes the module — which is the same difference
as the 29 against the 10 the census already publishes.

**AND THE POSITIVE CONTROL MOVED WITH IT.** The control appends a deliberate type error to
every file that carries an actionable finding and requires the error back: **16 of 16**, and
not 20 of 20 — the demotion took four files out of the actionable set.

**AND THE DEPENDENCY MOVED.** `moonbitlang/async` 0.22.5 → 0.22.6, the latest on the
registry. Every corpus number above was measured under the new dependency, and not one of
them moved.

| | files | parsed | actionable | notices | unchecked |
|---|---:|---:|---:|---:|---:|
| 0.4.36 | 1029 | 984 | 28 | 10096 | — |
| 0.4.37 | 1029 | **984** | **28** | **10096** | **7867** |
| 0.4.38 | 1029 | **984** | **10** | **10114** | **7867** |

Suite: 1204 js / 1330 wasm / 1204 wasm-gc. Gates: **87** numbered mutation gates, 504 live
mutations, every restore byte-identical.

## 0.4.37 — a finding now says how much was CHECKED, and the calls that were not checked are counted

**Three things were ported from `bandit`, and the plan for them was written down and
measured one release earlier** (0.4.35's "porting plan" section, NARRATIVE.md §0505).
That plan named three transfers and left one question open: *what does the analyzer do
about a call it cannot check?* This version answers it.

**THE CONFIDENCE AXIS.** The severity says how bad a finding is *if it is real*; the
confidence says how sure the analyzer is that it is real, and the two are independent.
Three values, three situations:

| confidence | the lens… | the family |
|---|---|---|
| `high` | had the declaration, the signature or the type in front of it | everything else |
| `low` | was reasoning from a **name** alone | `UndefinedName` |
| `undecided` | could not decide at all | a declared scope limit |

It is rendered in the bracket that already held the lens tag, and it is in the JSON
record beside `severity`:

```
12:3 - error: no visible binding for 'cmd' (UndefinedName) [structural, MSA-002, low]
```

**THE STABLE FAMILY IDS.** The public family *name* is a second, hand-maintained
vocabulary — five of the original eleven names are not the tag with its `F` removed — so
a consumer that pinned `"family": "ArgTypeMismatch"` got no warning at all when the
name moved. An **id** is allocated once and **never renumbered**: `MSA-001` … `MSA-012`.
They are hand-allocated on purpose, and `_verify/check_family_roster.ps1` checks the
table: one id per family, no id used twice, the ids contiguous from `MSA-001`, and the
inverse table the exact reverse of the forward one.

**THE PROFILE.** `--families <ids>` and `--exclude-families <ids>` select families by
id, and the profile is **checked before the scan runs**: an id this version does not know
is a `WARNING` and the scan still runs (a family added in a later release must not make
an older analyzer's profile unusable), and an id that is both included and excluded is an
`ERROR` and the scan does not run at all.

**THE `nosec`.** `// nosec` silences every finding on its line; `// nosec MSA-007`
silences that one family on that line. It is **off by default** — a tool that stops
reporting a finding because of a comment in the analysed source has an output the reader
cannot trust without reading that source first. A `// nosec` that suppresses **nothing**
is reported as a finding of its own (`StaleNosec`, `MSA-012`), because a stale
suppression is a fact about the source.

**AND THE CALLS THAT WERE NOT CHECKED ARE NOW COUNTED.** The type lens checks a call's
arity and argument types only when it has read the callee's signature: a `.mbti` gives a
name and never a parameter list, a method's signature is not in the source at all, and a
`..` chain link is a method call wearing different syntax. Until now the tool said
nothing about any of them, so *"I could not check this"* and *"there is nothing to
report"* were the same output — and a file with no findings and four hundred unchecked
calls printed exactly like a clean file. The count is on the file's verdict line
(`unchecked=N`) and on the `SUMMARY`, where it is deliberately **not** part of the sum.

Measured on the seven pinned corpora:

| | files | parsed | actionable | notices | unchecked |
|---|---:|---:|---:|---:|---:|
| 0.4.36 | 1029 | 984 | 28 | 10096 | — |
| 0.4.37 | 1029 | **984** | **28** | **10096** | **7867** |

**NOTHING ELSE MOVED, and that is the point.** `actionable`, `notices`, `unreliable`,
`withheld` and `total` are unchanged on all seven corpora. The three transfers change
what the analyzer *says* about a finding, not which findings it makes; a transfer that
had moved a finding count would be a change to the analysis, with a different
justification and a different gate.

The two numbers that DO differ are two different quantities, and the difference is
exactly what it should be. The 0505 plan measured **16,250** package-level calls whose
signature is known by name only. The analyzer's own count is larger because it counts
**method calls** and **`..` chain links** as well — two more kinds of call whose
signature it never reads. The 0505 number is still true; it was always about one kind of
call.

Suite: 1196 js / 1316 wasm / 1196 wasm-gc. Gates: **86** numbered mutation gates, 495
live mutations, every restore byte-identical.

## 0.4.36 — a notice is printed only when it can hide a finding, and which one that is depends on where it sits

**The complaint was about volume, and it was right.** On the pinned core corpus
(`moonbitlang/core` 0.1.20260920+7d59c7ec9, 1029 files), with the default per-file
printing cap and nothing else changed:

| | output lines | rendered notices | findings |
|---|---:|---:|---:|
| before | 9128 | 7971 | 28 |
| after | 2279 | 1133 | 28 |

The output-line counts are the lines that CARRY TEXT. The renderer puts a blank
line after each finding, so `wc -l` counts the same two outputs as 17,128 and
3,441, and with the per-file cap lifted -- every one of the 10,096 notices on a
line of its own -- as 11,223.

The 28 findings are the SAME 28. The flood was 7,971 lines of output to say 28 things, and
66.5% of the corpus's 10,096 notices -- 6,148 `test declaration` and 566 `block starts with
'test'` -- were about the project's own test suite.

**THE NUMBER OF NOTICES DID NOT MOVE.** The SUMMARY still says `notices=10096`; the seven
corpus pins are byte-identical; `actionable=28` is unchanged. What moved is how many
notices earn a line of the reader's screen.

**WHICH NOTICE DESERVES A LINE IS A POSITION AND NOT A WORDING.** A notice is printed only
when it can hide a finding — that is, only when its region lies inside some function's
extent, which is the geometry the analyzer already used to decide which regions are in a
function's hole list. The sharp control is the SAME message in both positions:

```
fn g() -> Int { let d = if true { 1 } else { 2 } d }   -- inside a function
let d = if true { 1 } else { 2 }                        -- module top level
```

Both render "if expression is outside the analyzed subset", and only the first can hide a
finding. So the classification is the analyzer's OWN EXTENTS, carried from the walk to the
renderer, and the region membership test compares the SPAN exactly: two exclusions on the
same line are two different regions.

**THE PROXIES THAT STOOD IN FOR IT WERE WRONG IN BOTH DIRECTIONS.** Two scripts worked the
split out from a list of message shapes; on the core corpus they put 1,023 notices in the
expression-level class and 9,073 in the other, where the geometry puts 1,144 and 8,952.
The geometry counts 132 expression notices the proxies' lists did not name (`loop
expression`, `lexmatch expression`, `descending range direction`, `inclusive range
end`), and it excludes 11 top-level expressions the proxies called expression-level. Both
scripts now READ the analyzer's split instead of guessing at it.

**WHAT THE OUTPUT LOOKS LIKE NOW.** The notices that hide nothing are counted by shape,
once for the whole tree, at the end of the scan:

```
NOTICES	TOTAL	notices=10096	printed=1144	aggregated=8952	1144 of them can hide a finding; the other 8952 cannot, and are counted by shape below
NOTICES	count=6148	test declaration is outside the analyzed subset; its body was not analyzed
```

`--show-notices` restores the whole per-line list — the old rendering, exactly — and it
changes no count.

**THE THREE NUMBERS RECONCILE.** `notices` == `printed` + `aggregated` == the SUMMARY's
`notices`, the rows add up to `aggregated`, and the rendered `ParseError` lines are exactly
`printed` — which is the proof that no `ParseError`-family DEFECT exists in the tree,
because such a defect would render `error:` and break that equality.

**THE `test`-BLOCK EXCLUSION STAYS.** 66.5% of the corpus's notices are about test code,
and this release COUNTS them instead of printing them; it does not analyse them.

Measured on `moonbitlang/core` (1029 files, same machine):

| | files | parsed | actionable | notices |
|---|---|---|---|---|
| 0.4.35 | 1029 | 984 | 28 | 10096 |
| 0.4.36 | 1029 | **984** | **28** | **10096** |

Nothing moved on the corpus, and that is the point: this release changes what the tool
PRINTS, not what it FINDS.

Self-scan 183/183, actionable=0. Tests 1184 js / 1286 wasm / 1184 wasm-gc. The mutation
gates are 85 now: 480 live mutations, 440 of them expecting a kill, and 363 naming the
test that must go red.

A parser gap this increment found, measured and NOT fixed here — `moon fmt` splits a long
`for` header across lines and the frontend does not read that shape, while `moon check`
accepts it — is written up in `_verify/NARRATIVE.md`, section 0506.

## 0.4.35 — a return annotation may say `raise?`, and a comprehension's condition was being thrown away

Two increments, and the second one exists because the first one made more code readable.

**0503 — `-> Int raise?` is legal MoonBit, and the parser refused it.** The parser read the
`?` marker of a raise clause in the FUNCTION-TYPE position and not in the RETURN position, so
`fn f() -> Int raise? { 1 }` — a program the toolchain accepts — died at the `?`. The reach
was 162 return-position sites in 31 files, ALL of them in `moonbitlang/core`
0.1.20260920+7d59c7ec9, and zero in the other six corpora and zero in this analyzer's own
source. Three real core files — `array.mbt`, `option.mbt`, `result.mbt` — scanned ALONE came
back `PARSED 0/3 files understood (0.0%)`.

**The rule is the compiler's, and the first settle had it wrong.** The question is not "does
the analyzer read `?`" but "WHICH `?` is legal", and the answer is narrower than "after any
raise clause":

| | |
|---|---|
| `-> Int raise?` | ACCEPTED — the bare raise, marked optional |
| `-> Int raise MyErr?` | REJECTED 4032 + 3002 — a typed raise has no optional form |
| `-> Int noraise?` | REJECTED — an optional marker on "does not raise" is meaningless |
| `-> Int nocancel?` | REJECTED |
| `-> Int! ?` | REJECTED — the short form has no optional form |

**=> The `?` belongs to a BARE `raise` and to nothing else.** A reader that accepted it after
ANY clause would read programs the toolchain refuses.

**AND THE FUNCTION-TYPE `?` DOES TWO JOBS**, which is why the first draft of the fix broke
fourteen existing tests: `(Int) -> Int raise?` is the optional-raise marker, and
`((Int) -> Int)?` is the NULLABLE marker on a parenthesised group — and the second has no
clause in front of it at all. The rule is therefore asked about the CLAUSE and not about the
`?`.

**0504 — and the extra readability exposed a false positive.** With 27 more core files
readable, `hashset/hashset.mbt:382` reported `undefined variable 'key'`:

```
[ for entry in self.entries if entry is Some({ key, .. }) => key ]
```

The compiler accepts that line — core is a published package that compiles — so the finding
was a FALSE POSITIVE, and the cause was in the PARSER: `parse_comprehension` read the
comprehension's `if` condition and **threw it away** (`ignore(self.parse_or())`), so the `is`
binding the condition introduces never reached the AST, and the body's read of it had nothing
to resolve against.

**The condition is real code, and the compiler says so.** Settled with the toolchain as the
oracle in `_verify/settle_0504_comp_guard.ps1`, 18 rows — 16 with `moon check` and 2 with
`moon test`, because `moon check` cannot say whether a condition is *evaluated*:

- the condition is COMPILED — an undefined name inside it is an error;
- the condition FILTERS — it is evaluated once per element (the two runtime rows);
- the `is` binding it introduces is in scope for the BODY, and for nothing else;
- the condition may read the loop variable.

**=> THE CONDITION IS CARRIED, AND THE ORDER IS THE SCOPE.** `EComp` is now
`EComp(vars, sources, cond, body)` — the condition sits between the iterable and the body
because that is where it sits in the source, and because it reads the loop variables while its
own binding must be live when the body is read. Every lens walks the sources, then the
condition, then the body.

**AND THE HALF THAT WAS STILL LATENT WAS FIXED TOO.** The condition's reads were lost with
it, so a name read ONLY inside a condition would have been reported as never used. That is
the `ECast`/`EComp` lesson in its third form: **the half that is not walked is the half that
vanishes.**

**The gate found two of its own holes.** `mutate_0504.ps1` has 8 mutations and all 8 are
killed, but two of them had to be REWRITTEN after the first run said something the comment
did not:

1. the mutation "the condition is not parsed at all" came out **COMPILE-ERR** rather than
   killed — with the assignment gone, `cond` is never mutated and MoonBit rejects the
   unnecessary `mut` outright. The compiler catches that regression on its own, which is
   worth knowing, but it made the mutation pin NOTHING about the analyzer, so the slot was
   given a rule the compiler cannot catch;
2. the mutation "the condition is evaluated in the outer environment" killed a test one step
   removed from its own name, because two undefined names on one line are merged into a
   single finding and the condition's own `nosuchfn` stopped being the message that survived
   the merge. The test that pins the MECHANISM was written after that, and it pins the loop
   variable's scope instead of the symptom.

Measured on `moonbitlang/core` (1029 files, same machine):

| | files | parsed | actionable |
|---|---|---|---|
| 0.4.34 | 1029 | 957 | 28 |
| 0.4.35 | 1029 | **984** | **28** |

Actionable is unchanged at 28, and that is the point of the second increment: the false
positive that 0503's extra readability exposed is gone, and nothing else moved. The 27 files
that became readable contribute notices, not findings.

Self-scan 181/181, actionable=0. Tests 1176 js / 1262 wasm / 1176 wasm-gc. The mutation
gates are 84 now: 464 live mutations, 425 of them expecting a kill, and 348 naming the test
that must go red.

**One published number that nothing was checking is now pinned.** The README publishes the
own-source file count — "Measured on this project's own source (178 files)" — and the release
gate measured it and compared it with nothing, while the README gate compared the README
against a literal `178` written into the gate itself. A literal inside the gate that checks
the README is a number that can only ever agree with itself, and the count moved twice —
178 → 179 with 0503's test file, and 179 → 181 with 0504's two — without anything objecting.
It is a pin in `release.ps1` now, and the README gate derives its string from that pin.
## 0.4.34 — a `match`'s arms are ordinary code, and reading them found thirteen false positives

Until this release a `match`'s arms were consumed whole by `skip_braces` — a region the
frontend deliberately did not analyse — and that region put a HOLE in the frame of the
enclosing function. 0.4.31 had already established that a hole silenced the unused-local
and unused-parameter checks for that WHOLE function, which is why six of the seven pinned
corpora measured ZERO actionable findings.

0.4.34 reads the arms: the pattern's names are parsed and bound, the guard is walked, the
`with` constraint is read, and the body is walked.

**The measurement, and it is not the number the headline suggests.** A naive probe with the
suppression switched off produces 1,098 findings — the cost of the hole. The number that
survives the arms being read FOR REAL is 14, and reading the arms for real is not a one-line
change: an arm introduces pattern bindings, so reading the body without introducing them
manufactures `no visible binding for 'x'` on correct code. Of those 14, THIRTEEN were false
positives from six distinct mechanisms, and exactly ONE was true.

**The six mechanisms**, each measured against a corpus site, each on code `moon check`
accepts:

1. `as` may start a NEW LINE — the postfix loop broke at the newline, so the `as` was read as
   a name. async `src/fs/watch.mbt:216,222,233`
2. a destructuring `let`'s INITIALISER was discarded by the collector. core
   `rechar_set.mbt:202,214`
3. a same-package type's METHOD called unqualified (`Vector::makei`). core
   `immut/vector/invariants_wbtest.mbt:354,363,366`
4. a struct-literal's FIELD VALUES were not collected. moui
   `views/text/text_input_apply.mbt:166`
5. an ASSIGNMENT created a shadowing binding in a nested local `fn`. async
   `src/process/windows.mbt:105`
6. a `with` CONSTRAINT's right-hand side was read as a pattern binding. core
   `builtin/option.mbt:50`, `builtin/result.mbt:92`, `builtin/arrayview.mbt:282,329`,
   `builtin/help_render.mbt:320`

Not one of them is a 0.4.34 defect: all six are older holes that reading the arms EXPOSED, and
two of them — the `as` at a newline and the destructuring initialiser — are reachable from
ordinary code with no `match` in sight.

**The one true finding.** moonbit_labeler 0.2.13 `app_moui/rasterizer.mbt:489`,
`local variable 'd_off' assigned but may not be used` — computed at 489 and never read. It is
the first actionable finding this tool has published on `moonbit_labeler`, and it was invisible
while the `match` hole stood.

**What it bought.** 1,832 match notices gone across the seven pinned corpora (moui -768,
labeler -93, image -32, async -182, proton -332, contract -5, core -420); 13 `moonbit_core`
files FOUND -> CLEAN; and 5 pre-existing false positives removed — three `makei` calls in
`invariants_wbtest.mbt` and the `i1`/`i2` shadow in `diff.mbt`, the second independent
instance of mechanism 5.

**Four numbers the README published were stale, and are now measured and pinned.** The
rendered `ParseError` count was 23,331 and is now **19,215**. The own-source notice table was
counted with the per-file printing cap at 40, so it counted 1,499 of the 1,584 notices, and it
is now the whole set: 1,318 `test` declarations, 103 `if` expressions, 60 `struct`
declarations, 53 `derive` declarations, 24 `enum` declarations, 17 anonymous function
literals, 6 `const` declarations, 2 short lambdas and 1 `try` expression — 123 expression-level
and 1,461 declaration-level. And the "what the suppression hides" pair was measured before the
suppression was narrowed per binding: with the region suppression switched OFF the tool now
produces **537** `UnusedLocal` and **1,094** `UnusedParam` findings across the seven pinned
corpora and this repository's own source, against the **one** the shipped build produces.

All four are now MEASURED by the release gate and PINNED in one place, and the README gate
DERIVES its expectations from that table — the same discipline 0.4.33 brought to the corpus
numbers, applied to the numbers that describe the analyzer's own conservatism.

**The gates.** `_verify/check_match_arms.ps1` is a new release stage: 17 fixtures plus a
package directory on the real scanner — the output contract, the NEGATIVE direction, the
fallback being exact, the six mechanisms, the same-package method, and that every fixture was
read at all. It was shown to go red TWICE, by injecting a defect into the analyzer's own
source, rebuilding, and running it: the arm body is not walked -> 12 checks fail, the negative
direction included; the `with` constraint is not recognised -> 2 checks fail, naming
`m6_with_constraint`. Both trees were restored byte-identically (SHA256 checked) and the gate
was green again after each restore.

`_verify/mutate_0502.ps1` is a new numbered gate: 12 mutations, 12/12 KILLED, every named test
confirmed, every restore byte-identical, every anchor unique.

`_verify/measure_suppression_off.ps1` is a new stage that measures what the region suppression
hides by switching it OFF — one line in `Walker::holes_in` — rebuilding the analyzer,
scanning the eight trees, and restoring the source, proven by SHA256. It REFUSES TO START if
it finds the source already patched, so an interrupted run cannot be mistaken for a clean
tree.

**Three gates this release broke, and what was done about each.** mutate_0432 and mutate_0469
were re-anchored onto the current text and still kill the tests they name. mutate_0492's M1
now SURVIVES, and that one is not a re-anchor: an A/B — put the old shape back and see what
goes red — shows the shape it pinned was the only one that put a name in the binding table
twice, and this release removed it. The re-binding is pinned by gate 0502's M11 and by two
`pipeline_0502b_test.mbt` rows, and M1 is declared a survivor with that argument rather than
quietly dropped.

**And the release gate caught its own new stage reading an empty pin.** The four pins above
were written at the bottom of `release.ps1`, next to the other pin tables, while the stages
that read them run earlier in the file — PowerShell runs a script top to bottom, so every one
of them was read as the empty string. The first run of the gate failed on exactly that, and
the failure named the cause: `pinned :` with nothing after it, sitting next to a measured
`expression-level 123 / declaration-level 1461` that was exactly right. The pins were MOVED
above their readers rather than copied, and the file now refuses to run at all if any of the
six pins is empty.

## 0.4.33 — the README, checked sentence by sentence, and six claims that were wrong

This release changes **no behaviour of the analyzer**. Its content is a correction:
the README was read sentence by sentence against the current tree, and six of the things
it said were not true.

### The 402-finding file is 1022

The mermaid section said the largest raw-finding file on `moonbitlang/core` is "a
402-finding test file that is 402 notices and zero defects".

MEASURED 2026-10-22, over the pinned corpus and the current wasm, in **both** views:
the largest raw-finding file is `builtin/int64_test.mbt` at **1022** findings — every
one of them a notice, and none of them a defect. The second is `builtin/extends.mbt`
at 394. The *shape* of the sentence was right and the number was wrong.

### "~90 built-in warnings" is a number nobody can measure

The coverage section said `moon check` has "a real parser and ~90 built-in warnings at
100% coverage". The toolchain ships no diagnostic catalogue, so the catalogue size
cannot be measured from here at all, and the claim had been carried unchanged from the
0.4.13-era notes in `LOOP.md`.

It is replaced by what CAN be measured, on the same corpus and the same command:
`moon check --target all` on `moonbitlang/core` reports **one** error and 251 warnings
of **two** kinds. The point of the sentence is unchanged — the compiler reads the whole
language, this tool reads a subset — and it now rests on a number that can be
re-measured.

### The release gate did more than the README said, and less

Two ways, both corrected.

The README listed what `_verify/release.ps1` runs, and the list was missing two stages
that exist: **this README's own links, anchors, versions and counts**, and **the
mutation-gate roster** with its self-test. The roster matters: it is a hand-kept list,
and a gate that exists on disk but is missing from that list **never runs** — and a gate
that does not run is indistinguishable from a gate that passes. The README's claim that
"all 79 are inside the gate list" was true and hand-maintained; it is now **checked**,
in both directions, with a self-test that injects six defects and requires each to be
caught.

And the Contributing section said every mutation gate "requires a named test to go red".
MEASURED over the 426 live mutations: 389 expect a kill, and **312** of them also NAME
the test that must go red. The gate requires a test to go red always; it names one for
312 of the 389.

### The formal verification was not running, and nobody was running it

This is the one that is not about wording.

`moon prove src/core --why3-config .why3.conf` **fails**. The README said "**21/21
goals VALID** (unsat) ... each machine-checked with cvc5", and that measurement dates
from 2026-10-03.

TWO INDEPENDENT BREAKS, both dated:

- **2026-10-09** — two `#proof_pure` annotations were false: on `path_tail` and
  `unqualified`, whose bodies build a `StringBuilder`, which the prover rejects (error
  4207). **One** false annotation stops the whole file from proving, so the package
  produced no goals at all.
- **2026-10-08** — `src/core` grew `IfaceSymTab`, whose fields are `Map[String, Bool]`.
  The toolchain's proof prelude has **no `Map` theory**, so the generated Why3 file
  declares `map int bool` and neither `moon prove` nor `why3` can load it. The 19
  lemmas never touch `IfaceSymTab`; it is the **PACKAGE** that is proved, and the
  package carries the type.

The first break is fixed here: the two annotations are removed, and the six that remain
are exactly the ones the skill records — `pos`, `span_at`, `zero_span`, `Lens::rank`,
`Lens::lower`, `Family::severity`.

The second is **not** fixed, because its fix changes this package's public API
(`@core.IfaceSymTab` is exported), which is a version-line decision and not a patch.
The README now says so, in place, with the reason and the date.

What did NOT notice any of this: **the release gate never ran `moon prove`.** A
documented command that nothing runs is a comment, and this one had been failing for
two releases. `_verify/check_prove_contracts.ps1` now runs it in the gate and fails on
the false-annotation class — the class that is fixable here — while reporting the
`map` limitation rather than hiding it. It has been shown to go red: re-adding one
false annotation produces 25 errors 4207 and a failed gate.

### The README's version is now read, not pinned -- and the matcher had to be built from the package's own name

`_verify/check_readme_links.ps1` used to require the READMEs to name `0.4.32`
literally. A release then had to edit the GATE as well as the README, and a missed edit
either blocked the release for the wrong reason or let a README naming an old version
through. The version is now read from `moon.mod` — the file the registry reads — and the
failure message says which version the README should have named. The same change was
made earlier to the mutation-gate count, for the same reason.

Reading the version out of `moon.mod` fixed the ROT; it did not fix the MATCHER, and the
first release to use it found that out:

    FAIL: README.md must name 0.4.33 and nothing older; also found: 0.4.32

That `0.4.32` is the sentence `> (This note said **116 → 2** until 0.4.32, ...)` — a true
statement about a correction that happened in 0.4.32, and true in every release after
it. The RULE was right (a version the reader is told to install has to be current) and
the MATCHER was wrong: it matched "anything version-shaped" rather than "a reference to
THIS package". So the matcher is built from the package's own name now:

    moonbit_static_analysis@<v>       what the reader installs
    moonbit_static_analysis_<v>_      what the reader receives

A version number in PROSE is not a reference. A version number that FOLLOWS THE PACKAGE
NAME is. `CHANGELOG.md` is deliberately excluded: every release section names its own
version, and those are historical by construction.

### And the check was looking at two of the three documents that ship

`SKILL.md` goes to the registry with the package (MEASURED: the published 0.4.32 tree
carries it at the top level) and it tells the reader to run

    moonx riantr/moonbit_static_analysis@0.4.32 riantr/moonbit_doubleML

That line has been maintained per release — 0.4.30, 0.4.31, 0.4.32 — and the version gate
looked only at the two READMEs. So a release could sync the READMEs, leave `SKILL.md`
behind, and publish an install instruction for the previous version with a green gate.
The gate now reads all three, and each document's install line is checked separately: the
READMEs show `moon add`, `SKILL.md` shows `moonx`.

Both new rules have been shown to go red:

| the defect | what the gate said |
|---|---|
| `SKILL.md`'s install line set to `0.4.31` | `FAIL: SKILL.md tells the reader to install 0.4.31; the released version is 0.4.33.` |
| `README.md`'s artifact name set to `0.4.31` | `FAIL: README.md must name 0.4.33 wherever it names THIS package; also found: 0.4.31` |

and the historical `until 0.4.32` note stayed FOUND and tripped neither.

### The counts, after

```
    the largest raw-finding file in moonbitlang/core   builtin/int64_test.mbt, 1022
    moon check --target all on the same tree            1 error, 251 warnings, 2 kinds
    live mutations                                       426
    ... of those, expecting a kill                       389
    ... of those, naming the test that must go red       312
    #proof_pure contracts in src/core                     6
    ... of those, false                                  0   (was 2)
    the self-scan                                        170 files, actionable 0
    the corpus pins                                      7 of 7 MATCH
    the per-function census                              TOTAL 58 MATCH
    the census control                                  24 of 24
    the release gate                                     96 stages, every one green
```

## 0.4.32 — the escape that was counting UTF-16 units, the lexical match, and the census that was measured over six corpora

### The character literal's escape: the whole grammar, and a CRASH under it

The standing note for this item said the reader "takes at most FOUR hex digits, which is
exactly the BMP". **The observation was right and the explanation was wrong**, and the
explanation was the dangerous part: a fix written from that note would have bounded the
digits and **still refused `'\u{10000}'`**.

The mechanism, measured in MoonBit: `"\u{1F600}".to_string().length()` is **2** — UTF-16
code units — while `.to_array().length()` is **1** — code points. The reader took as many
hex digits as there were and then checked `s.length() != 1`, which is a **UTF-16 count**.
The escape form was never the problem; the *count* was.

So the reader now implements the toolchain's whole escape grammar (29 forms, each settled
against `moon check`) and counts **characters**. `\xNN` takes exactly two digits; `\u{...}`
takes one to six, with the value at most U+10FFFF and no surrogates; `\uXXXX` takes exactly
four; the byte form takes no `\u` at all. Digits past the limit are consumed but not
accumulated, and a seventh digit flags the literal malformed.

**There was a CRASH under all of this.** `'\u{110000}'` reached `v.unsafe_to_char()` and
raised `RuntimeError: unreachable`, which aborted the **whole scan** — every later file
went unread, and the scan still printed a SUMMARY line, so the failure looked like a corpus
that happened to have fewer findings. The bound is not a refinement of the escape rule; it
is the difference between a scanner that answers and a scanner that stops.

**The character count also unblocks the astral literal that is written out.** It was not
only the escaped form: `builtin/string_methods.mbt:117` is `c == '😂'`, and that is what
stopped the file at line 117. A reader that fixed only the escaped form would have left
half the corpus behind.

### `lexmatch` is a construct, not a name

The named item was the labelled capture `(re"..." as t, after=next)`. The scope was
**re-derived** first: `after=` appears on 283 lines across 22 files in the corpus, and
hand-classifying them found **84 real sites in five files of one corpus** and **zero** in
the other six. The standing note said "18 sites in 3 PINNED core files"; 18 is the two
`diff` test files alone, so both the count and the file count were wrong.

`lexmatch` was read as a plain name, so the parser reported `undefined name 'lexmatch'` at
four corpus sites — on code `moon check` accepts. It is now read as a construct: the
subject, an optional `with longest`, and the arms, which are skipped whole. The expression
is noted as outside the analyzed subset, and it reuses `@ast.EMatch` — the shape is
identical, so a new variant would have rippled through walk/types/infer/interp and the
`.mbti` for no new information.

### A lambda parameter inside an interpolation is a BINDING, not a read

Fixing `lexmatch` made `builtin/autoloc.mbt` readable past its old boundary, and the file
then reported `no visible binding for 'sb'` at 83:5 — `sb` is a parameter of a lambda
inside an interpolation:

```
$|{"filename":\{sb => self.filename.escape_to(sb)},...}
```

The collector flushed the name at the first non-identifier character, and in `sb => sb`
that character is the **space**. Both spellings are handled (`sb=>sb` and `sb => sb`), and
an uncovering is not a regression: the finding was withheld behind the old parse boundary,
so it was **fixed** in this increment rather than pinned as `actionable=1`.

### The census was measured over six corpora, and the seventh was never counted

The `--per-function` box above is rewritten, and the reason is worth reading: the census
that produced 0.4.31's "116 → 2" covered **six** corpora, and `moonbit_core` was not in it.
Measured over seven, the number at 0.4.31 was **66**. Two wasms over the same corpus make
the direction unambiguous:

```
                        pre-0496 (be21ecd)        0496
    files                     1029                 1029      UNCHANGED
    parsed                     935                  957      +22
    actionable                  64                   56       -8
```

The finding sets differ by exactly **8**, with **zero new**: all eight are
`undefined variable 'lexmatch'`. So this increment made the census **better**, and the
number that went up is a number that had never been counted.

The 58 are classified into **twelve families** by a **tracked** census script that fails on
a finding it cannot classify, and the release gate **pins** the number per corpus. None of
them is a defect in the analysed code, and that claim is measured rather than asserted:
`moon check --target all` reports exactly one error on `moonbitlang/core`, in
`json/README.mbt.md`, and it is not one of the twenty-four files that carry a finding. A
file with no diagnostic is indistinguishable from a file nobody opened, so a **positive
control** appends a deliberate type error to each of those files, in a **copy**, and
requires the error back — **24 of 24**. Under `--target js` five of them report nothing at
all, because MoonBit's per-file `targets` options do not compile them for that target: a
file no target compiles is a file the checker never saw.

### The counts, after

```
    test suite                 1163 passed, 0 failed   (1136 before 0496; +27)
    per-function census        66 -> 58 over SEVEN corpora   (core 64 -> 56; proton 2 -> 2)
    the 58                     12 families, and not one is a defect in the analysed code
    the files that carry them  24, and moon check READS 24 of 24
    the census                 TRACKED, PINNED, and it fails on an UNCLASSIFIED finding
    module-view corpus pins    moonbit_core 33 (37 before 0496); the other six BYTE-IDENTICAL
    mutation gates             79 in the release gate (78 before 0496)
    0496's own gate            14 mutations: 13 KILLED, 1 declared survivor with its proof
    gates re-anchored          6 (0459 M4, 0480 M1-M3, 0488 M5-M6)
```

## 0.4.31 — the 116 findings were an inventory of the lens, and the inventory is empty

At 0.4.30 the `--per-function` view reported 7 `actionable` on `moui` 0.1.12, in "four
smaller classes" of lens defect. That was the wrong way round: the number was small because
the view had only been pointed at one corpus, and the *classes* were the real content. This
release measures the view across the pinned corpora — **116 actionable findings** — classifies
them into **eight families**, and fixes each one with a control that must still report.

| family | n | what the lens claimed | the fix |
|---|---:|---|---|
| A | 61 | a destructured name is bound to the **whole tuple** | it is bound to an element — the type lens already answered "Unknown" |
| B | 25 | a `continue`/`break` that **carries a value** is unreachable code | the carried values are the terminator's **own payload**, not sibling statements |
| C | 8 | a statement after a loop whose body always terminates is dead | the loop's "may have broken out" is a **separate** signal from the joined flow |
| D | 10 | an `extern`/FFI call, an omittable parameter read as a positional slot, a name declared **twice**, and a function with no body | **four** defects wearing one name, each isolated by its own probe |
| E | 5 | a trait's method is not a value | the `.mbti` reader harvests the trait's methods as `Trait::method` |
| F | 4 | an integer `/` is typed as `float` | `div_type`, and the constant fold beside it |
| G | 2 | a name bound by an `is`-pattern `as`-binding is not bound | the `as` binding is collected at **any** depth |
| H | 1 | a comprehension does not bind its pattern | the names are bound in a copy of the environment |

**NOT ONE OF THE 116 WAS A DEFECT IN THE ANALYSED CODE.** Every one of them sits in a file
`moon check` accepts, in released, published packages. They were an *inventory of the lens*,
and the inventory is now empty but for two findings that are the documented `#doc(hidden)`
limit — a cross-package hidden function cannot be indexed from the dependency's *source*,
only from its `.mbti`, and answering them would mean growing the analyzer into a source
indexer, which is a different project.

### The module view did not move — except on one corpus, and there it moved DOWN

Six of the seven pinned corpora produce byte-identical module-view numbers, which is the whole
point of keeping the two views separate. The seventh, `moonbit_core`, went from **48 actionable
to 37**, and *how* that number moved is the part worth reading: two wasms were built, one from
the pre-0495 tree and one from this one, and the **same** corpus was scanned by both.

```
    actionable  48 -> 37
    notices     9988 -> 9988   UNCHANGED
    unreliable  2956 -> 2956   UNCHANGED
    withheld    552 -> 552     UNCHANGED
    parsed      935 -> 935     UNCHANGED
    files       1029 -> 1029   UNCHANGED
```

The finding **sets** differ by exactly 11, with **zero new ones**: ten `undefined name 'rl'`
/ `'lr'` (the `is` pattern `(Node(..) as rl)`) and one `no visible binding for
'Arbitrary::arbitrary'` (a trait's method read as a value). The per-file `defects=` headers,
which are not truncated, show that exactly **two of the 680** files with findings changed at
all, and every other file's count is identical. A count alone could not have told eleven
findings fixed from eleven findings traded for eleven new ones; the set can, and it says the
first.

### Five mutation gates that this increment's own source changes broke

The full release gate went red on its first run, at five gates, and the cause was this
increment's own work: 0495 moved the text those gates name. A moved anchor is not a typo to
fix — it is re-anchored onto the current text with the **same** mutation, and then measured
to see that it still kills. All 31 anchors across the five gates are present and unique.

**And then three of the five failed for reasons that had nothing to do with the anchor**,
which is the part worth reading, because a re-anchor that ends in a green gate can hide a gate
that has stopped guarding anything.

- **0.4.25's M7 SURVIVED, and the survivor was right.** 0495 replaced a `falls` flag with a
  list of flows and a join, and the missing-else arm went from *assigning* the fall-through to
  *contributing* one — so it became redundant whenever some branch falls through, which is
  exactly where 0.4.25's fixture sat. The line still governs the case no fixture covered: a
  chain with no else where **every** branch terminates. Measured on the pre-0495 tree, that
  mutation killed exactly one test; on this tree it killed none. So the fix was a **fixture**,
  not a re-anchor — and M7 is killed again.
- **0472's M5 is not expressible any more.** The carried values of a `continue` are the
  terminator's own payload now, `Array[Expr]`, and an assignment is a `Stmt` kind — so the
  mutation cannot be written at all, and the compiler says so. The claim it pinned is now
  enforced **by the type**, which is stronger than a line of code; it is retired with that
  reason, and a **new** mutation pins the other half of the claim ("the values are read") at
  the site where it now lives.
- **0493's M3's named test stopped being the right one.** A fix elsewhere — an omittable
  parameter is not a positional slot — made the row it named stop discriminating between the
  two mechanisms. The row that still discriminates (a label the callee does not have) now
  names it, and the reason is written down rather than assumed.

### A flag for the enumeration

`--findings-shown-per-file N` — the per-file print cap was 40, and counting 116 findings across
four corpora needs all of them. The default is unchanged.

### The counts, after

```
    per-function actionable findings   116 -> 2   (the 2 are the documented #doc(hidden) limit)
                                         ^^ CORRECTED IN 0.4.32 -- that census covered SIX corpora.
    module-view corpus pins            UNCHANGED on six corpora; moonbit_core 48 -> 37
    moon test --deny-warn              1136/1136 on wasm; 1056/1056 on js and wasm-gc
    moon check --deny-warn             exit 0
    self-scan (own source)             167/167 parsed, actionable=0
    mutation gates                     78 gates green; one mutation retired with its reason
```

**The "2" was the census of six corpora, and the seventh was never counted.** The census
that produced it covered `moui`, `moonbit_labeler`, `moonbit_image`, `async`, `proton` and
`proton_contract`. `moonbit_core` was not in it — and `moonbit_core` carries more findings
than all six put together. Measured over **seven** corpora, the number at 0.4.31 was
**66**, not 2. The inventory this release declared empty was not empty.

The fix is not a better sentence; it is a census that is **tracked** (so the seventh
cannot be dropped again), that **names** the corpora it covers, that **fails** on a
finding it cannot classify, and that the release gate **pins**. 0.4.32 adds both:
`_verify/census_perfunction.ps1` and `_verify/control_perfunction_census.ps1`.

## 0.4.30 — the last 89 findings went to zero, and the behavioral lens turned out to be WRONG

At 0.4.29 the six pinned corpora carried **89 actionable** findings between them: async 19,
proton 68, proton_contract 2, and 0 on the other three. This release takes that to **0 on all
six** — over **the same 1081 `.mbt` files** (moui 551, labeler 35, image 17, async 362, proton
114, contract 2 — counted again this release, and unchanged). The self-scan reads **161 files**
now against 68 then, `actionable = 0` throughout, and the suite went from **514 wasm tests to
1067**.

### The frontend read nineteen more grammar forms

Most of that cycle's work was the frontend's. A form the reader cannot read leaves a
**provably incomplete** module frame behind, so every name in it looks unbound and every
operator looks mismatched — the 0.4.7 lesson, *"a clean 0 can be partly obtained by not
looking"*, pointed the other way. Each form was settled against the toolchain before it was
written; the history carries a `settle` commit ahead of every increment whose rule the
compiler had a verdict on.

| the form | the increment |
|---|---|
| a C-style `for` init clause is a **declaration** | 0470 |
| an anonymous `fn`'s tail between `)` and `{` | 0471 |
| a `for` header is ONE grammar, not two | 0473 |
| a loop in **expression** position went to the wrong reader | 0474 |
| a binder head carrying ONE declaration | 0475 |
| the step after a binder head's initialisation clause | 0476 |
| a constructor pattern on the left of a `let` | 0477 |
| the `<?` payload, `expr <? { "k": v, .. }` | 0478 |
| the UTF-8 BOM is skipped, not refused | 0479 |
| the unbraced escape, `'\uXXXX'` | 0480 |
| a nested optional type | 0481 |
| a `for` header separated by line breaks | 0482 |
| a package-qualified holder, `@pkg.Type::method` | 0483 |
| a trait method whose receiver is a reference | 0484 |
| a braced struct pattern in `is` position | 0485 |
| a `+`-joined effect clause | 0486–0487 |
| a `<+` with a next-line operand, a `$|` interpolant | 0488 |

0481 closed the last unread file in proton, 0482 the last in moonbit_image, 0483 the async
files that were last at the time. **Four async files are still not read whole**, and they are
the standing backlog: `re"..."` regex literals, `let { .. } = x` rest destructuring, a `for`
header with a non-empty update clause, and `>..` with `break <value>`.

### `--per-function`: the behavioral lens enters at each FUNCTION

0.4.29 measured the behavior lens on real code and the number was brutal: across **1081 `.mbt`
files on six corpora** its entire readable contribution was **3 actionable findings**, 3.4% of
the 89, and its own families — `Unreachable`, `NonBooleanCond`, `MethodError` — counted
**0 / 0 / 0**. The mechanism was not a defect: the lens enters at the **module**, so a function
body is executed only if something *calls* it from a top-level statement, and a library module
calls none of its own functions.

`--per-function` gives it a second entry: every function is analysed as if it were the
program's entry point, with its parameters bound to fresh abstract values of their **declared**
types — the only sound choice for an entry point, because the runtime value is unknown. The
default view is untouched, and the two views are **separate, not additive**.

And the new view showed the lens was **wrong**, not merely quiet. On moui 0.1.12 it reported
**265 actionable** where the module view reports 0 — an inventory of the lens's own defects, on
code `moon check` accepts. 0490 fixed a list value against a list parameter, an arity rule
that had to become a RANGE, a function whose body is an `if`, a string concatenation, a string
comparison, and a parser that never recorded `omittable`; 0491 fixed the last class — the
**read** path never consulted the cross-file symbol table, while the structural lens and the
lens's own **call** path both had since 0.4.3.

| corpus | 0489 | 0490 | 0491 |
|---|---:|---:|---:|
| moui | 265 | 58 | **7** |
| proton | 136 | 92 | **5** |
| moonbit_image | 94 | 68 | **44** |
| moonbit_labeler | 95 | 48 | **40** |

Seven remain on moui, in four named classes: a name bound by an `is`-pattern, a `None`
receiver, a cross-file constructor's arity, and unreachable code.

### The toolchain renamed the two unsuffixed integer types, and the tables had not followed

0.1.20261012 changed the **canonical spelling** of `Int`/`UInt` to `Int32`/`UInt32`. The types
were not renamed — `Int` remains an accepted alias — but `moon fmt` rewrites to the explicit
names, and the analyzer's ambient type list and method table still carried the old spelling:
**37 findings on this repository's own generated interfaces**, in the DEFAULT view, so every
user on the new toolchain got them too.

The repair is a **union**, not a mirror: the builtin-methods table is what the current
interfaces declare, what the intrinsics add, **and** what the previous table held. 102 names
the new interfaces dropped are carried forward; a probe per name settled 33 of them dead and 69
still callable, and dropping those 69 would have turned valid calls into `undefined function`.

### Two corrections, in place

0490 wrote the wrong toolchain version in seven files and the right one in an eighth place in
the same commit, while the repository had it right in three places since 0.4.22. The
correction is a follow-up commit, not a rewrite.

And a `Get-Content -Raw` round trip on this CP936 box rewrote `—` as `鈥?` **and ate the
newline after it**, merging two comment lines in two places. 19 sites across five files, every
repaired line checked against the PARENT of the commit that introduced the corruption. The two
deliberate ones are left alone — the READMEs show the mojibake on purpose, as the record of
the defect.

### The dependency moves

`moonbitlang/async` 0.22.4 → **0.22.5**, and the whole gate was re-run under it before this
release was cut. The claim that wasm-gc wants a `run_async_main` that async does not export
was re-verified against the new version and still holds: `integration.mbt` guards it with
`#cfg(target="native")` and `#cfg(target="js")`, and `integration.wasm.mbt` — the `wasm`
target only, not `wasm-gc` — is the other half.

## 0.4.29 — `expr as &Trait` is an operator, and the parser had no production for it

`as` was already in the lexer's keyword list. Nothing in the **expression** grammar consumed it.
The postfix loop broke on it, the statement reader took the leftover `as` as the start of the next
expression, and the binding walk resolved it as an ordinary identifier:

```
69:38 - error: undefined name 'as' (UndefinedName) [structural+type]
```

**A name that never existed**, reported as actionable, on a program `moon check` accepts with zero
errors. This is the third instance of the same shape — `guard` (0.4.21), `raise` (0.4.23), now `as`:
a keyword the lexer knows and the parser does not.

### Settled against the compiler, not assumed

`_verify/settle_0428_cast.ps1` compiles three forms and requires two negatives to be rejected:

| program | `moon check` |
|---|---|
| `b as &Sink` | **ACCEPTED** |
| `Box::{ n: 2 } as &Sink` | **ACCEPTED** |
| `Box::{ ..o, n: 9 } as &Sink` | **ACCEPTED** |
| `b as` (no target) | REJECTED |
| `b as Box` (not a trait object) | REJECTED |

`moon check` spells the rule out verbatim: *"`Int` is not a trait object type, it cannot be used on
the right hand side of `as`."* So `as` is an operator the parser must accept, and only its
right-hand side is constrained. Two earlier drafts of this settle settled **nothing** — one used
`fn() => 1` as a lambda (MoonBit lambdas use braces; `fn() => 1` is a 3002), and one used `as Int`
as the target, so every case died on the trait-object rule before `as` was ever the question.

### The fix, and what the node deliberately does NOT carry

`ECast(Expr)` — the operand alone — plus an `as` branch in `parse_postfix_from`. The target type is
read by the existing `type_annotation` and **discarded**.

That looks like a missed opportunity: `as` requires a trait object, so the type looks checkable. It
is not. `IfaceSymTab` keeps no trait/struct distinction — `using @pkg { type View }`, a `trait`
declaration and a `struct` declaration all land in the same `types` set. A check built on that table
would report every cast to a struct type. Carrying the type without reading it would be a field no
lens can consult, which is a worse thing to add than not adding it. This is the 0.4.26 `()`→TNone
lesson pointed the other way: a check whose precondition the tables cannot satisfy is a false-positive
generator, and no check at all is the honest answer.

The **span is the `as` token**, not the operand's. Every other extension in that loop keeps the base
span, but those nodes flatten the base into a name and would otherwise lose its position; here the
operand survives as a child, so its position is still reachable through `ECast`, while the position
of `as` itself is recorded nowhere else.

### The three lenses, and the false positive the fix could have introduced

`walk` **must** walk the operand. `fn to_sink(b : Box) -> &Sink { b as &Sink }` reads `b` and nothing
else does — an arm that returned without walking would report the parameter as never read, trading one
false positive for another. That is the `EComp` lesson in its exact form: the half that is not walked
is the half that vanishes. It has a dedicated test, and M2 kills it.

`infer` types the operand (so a wrong name or a wrong argument type inside it is still found) and
yields `TUnknown`. `interp` evaluates the operand and yields `AAny`, keeping the path live rather
than folding it the way `1 as &Trait` would tempt it to.

### Measured

The population was counted **by the tool's own output**, not by a matcher — the analyzer already
emits one finding per occurrence and the finding names the token, so the count cannot inherit a
matcher's blind spot. `undefined name 'as'`, six corpora: **exactly one**, at
`wzzc-dev/moui runtime/view_tree.mbt:69:38`.

One site is small. It was also **moui's entire actionable count**.

| corpus | actionable before | after | |
|---|---:|---:|---|
| moui | 1 | **0** | the `as` false positive |
| moonbit_labeler | 0 | 0 | byte-identical |
| moonbit_image | 0 | 0 | byte-identical |
| async | 19 | 19 | byte-identical |
| proton | 68 | 68 | byte-identical |
| proton_contract | 2 | 2 | byte-identical |

Self-scan 68/68 parsed (100%), **actionable = 0**.

**Read that number with its coverage attached.** Of the 823 notices, **429 are `test declaration is
outside the analyzed subset`** — `test` is routed to the same braced skipper as `impl` and `trait`,
so 429 test bodies are never walked. That is the single largest exclusion in the self-scan.

The full list is measured by `_verify/backlog.ps1` — and **it was previously hand-assembled and
incomplete**:

| # | notice | count |
|---:|---|---:|
| 1 | `test` declaration | **429** |
| 2 | `match` expression | **155** |
| 3 | **`if` expression** | **45** |
| 4 | `struct` declaration | 36 |
| 5 | `derive` declaration | 31 |
| 6 | `enum` declaration | 14 |
| 7 | anonymous function literal | 10 |
| 8 | `const` declaration | 6 |
| 9 | short lambda | 2 |
| 10 | `try` expression | 1 |

That is 729 **printed** notices, with **94** more behind the per-file display cap (823 − 729), so the
table is a lower bound rather than the whole. **Every row is a span the frontend read past and did
not analyse**, which means what lives inside it is invisible to all three lenses: reads are lost and
so are bindings. Removing a row means adding an AST node for that form, so these are **features**, not
notices to be reworded.

`actionable = 0` is a claim about the declaration bodies that *are* analyzed, not about all 823
excluded bodies; the 0 is partly earned by not looking at the largest group of them. This is the
0.4.10 shape — *"a clean 0 can be partly obtained by not looking"* — pointed at the project's own
test suite.

### There is a **second** route by which the 0 is earned, and it is function-granular

The paragraph above is about which **declaration bodies** are never walked. There is another route
it does not mention, and it is quieter.

`Walker::audit_suppressed` (`walk.mbt:354`) treats **any subset-exclusion region overlapping a
function's line range** as "I cannot conclude anything about this function", and then switches that
function's `UnusedLocal` / `UnusedParam` / `ParamChanged` off **entirely** (`walk.mbt:707`,
`walk.mbt:1011`).

Measured by `_verify/match_read_discriminator.ps1`, positive control included:

| case | local never read | result |
|---|---|---|
| function contains **no** unanalysed region | yes | **reported unused** |
| function contains **one** `match` | yes | **not reported** |

Same local, same function; adding a `match` to the function is enough to silence the unused check
for all of it. So *"a local read only inside a match arm is not reported unused"* does **not** mean
"the read inside the arm was recorded" — the first version of that probe asserted exactly that, and
it was wrong. The truth is suppression.

Two consequences, both real:

1. **Expression-level** exclusions that land inside a function body — `match` (155), `if`
   expression (45), anonymous fn (10), short lambda (2), `try` (1) — **213 in total** — switch off
   the unused check for the **whole function**. **Declaration-level** exclusions sit outside every
   function's extent and do **not** trigger this: `test` (429), `struct` (36), `derive` (31),
   `enum` (14), `const` (6) — **516** in total. The source says so at `walk.mbt:349-351`, and
   `backlog.ps1` prints the two classes separately rather than leaving the split to be asserted.
2. Therefore **part of `actionable = 0` is green because it is not looking** — the same shape as
   the test-body exclusion above, on an axis nobody had written down.

There are **two** suppression sites, not one: top-level functions at `walk.mbt:1010`, and **local
functions** (`SLocalFunc`) at `walk.mbt:710`. The reason is in the comment at the latter — *"`sp`
here is the local function's whole extent, so a `match` inside ITS body suppresses its frame audit
the same way."*

**What was NOT measured**: how many functions in this project are switched off this way. 213 is an
**upper bound**; the exact count needs each function's line range and the analyzer does not export
it. A labelled bound beats a precise number from a hand-rolled brace scanner that could be wrong.

Tests: 442 js (12 new) / 514 wasm / 442 wasm-gc. Five mutations, four killed, one expected survivor,
every restore byte-identical by SHA256.

### What the behavior lens actually contributes on real code

`src/interp` is the largest module in the project: an abstract interpreter with a lattice, a call cache
and virtual stacks. Whether it earns its place is not a README's call, so it was measured.

`_verify/lens_audit.ps1` does two things. **Phase 1** counts — every rendered finding carries its lens
tag (`report.mbt:50`), so the share is readable straight out of a scan. **Phase 2** is the differential,
and it is the step that decides: `analyze_module` is made to return nothing, the analyzer is rebuilt,
and every report is diffed **over the same unchanged corpus tree**.

| corpus | `.mbt` | actionable on | off | delta |
|---|---:|---:|---:|---:|
| moui | 551 | 0 | 0 | **0 (byte-identical)** |
| moonbit_labeler | 35 | 0 | 0 | 0 |
| moonbit_image | 17 | 0 | 0 | 0 |
| async | 362 | 19 | 18 | **1** |
| proton | 114 | 68 | 66 | **2** |
| proton_contract | 2 | 2 | 2 | 0 |
| **all six** | **1081** | **89** | **86** | **3** |

**The behavior lens is not dead code — but its entire readable contribution is 3 actionable findings
across six corpora and 1081 `.mbt` files, 3.4% of the 89.** All three are `undefined function`, and all
three sit on **qualified** cross-package constructor calls: `Set::from_array` in async,
`@async.CondVar::Cond` twice in proton. On the largest corpus, moui — 551 files, 3288 printed
findings — silencing it changes the output **not at all**.

The sharper number is about the lens's **own** families. `interp` is the only emitter of `Unreachable`,
`NonBooleanCond` and `MethodError`, and those three count **0 / 0 / 0** of the 89 actionable findings.
Not "few" — zero. A lens built to notice that code after a `return` is unreachable has not once
reported unreachable code in 1081 real files. The README has explained the mechanism since 0.4.16:
the interpreter analyses a body only when a **top-level statement reaches it**, and in real code very
few functions are called from the top level.

**This does not claim those three families are dead.** I built synthetic probes
(`_verify/lens_matrix.ps1`, seven shapes) and **none of them fired** — not even the shape known to
fire, which meant scanning proton's own `facade_notification.mbt` as a single file, because the probes
have no package context and `@async` does not resolve. That is the same probe defect 0.4.16 already
documented: **a probe measures the probe, not the lens.** The zeros support no claim; the differential
is the evidence.

### The survivor, and the gate bug it exposed

**M4** (interp stops evaluating the cast operand) survives, and it took three fixtures and a
measurement script to establish that it survives *legitimately* rather than for want of a test:

1. `MethodError` inside the operand — there is none. `1.nomethod()` reports nothing, and the one
   finding my probe counted was a **warning** (`UnusedParam`) that a grep for `error:` had filtered out.
2. The same idea in a function that is never called. `Interp::run_top` skips `SFunc` outright
   (`interp.mbt:389`).
3. The same idea in `fn main` — which is *also* an `SFunc`, and is skipped the same way.

`_verify/probe_0429_m4.ps1` then applied the mutation, rebuilt, and diffed the analyzer's real output
on five programs. **All five byte-identical**, for two measured reasons: an unbound name inside a
cast operand is reported by *walk* as `undefined name`, and the interpreter's `undefined variable`
shares its family and span so `merge_findings` shows one and hides the other; and `FMethodError`
and `FOpMismatch` share the `"arg-type"` group (`core.mbt:380`), so an operator mismatch inside the
operand collapses too.

**This is recorded as "no fixture I could build observes it", not as "proven equivalent over the whole
input space."** Those are different claims and only the first is supported. The `eval` is kept because
every sibling arm (`EField`, `ETupleField`, `EStruct`, `EComp`, `EMethodCall`) evaluates its operands —
consistency is a reason, not a proof.

**And the gate itself was wrong first.** An earlier run reported *"M4 KILLED, 2 of 442 red"* while the
two tests doing the killing were **failing on clean code** — they asserted a `MethodError` the
analyzer never emits. Every later mutation reported those same two red, so the gate looked healthy
and the one mutation it had not pinned was reported as pinned. `_verify/mutate_0429.ps1` now runs the
suite **unmutated first and aborts if it is not green**, because a mutation count only means something
against a green baseline.

## 0.4.28 — `derive` has no body, and a ParseError notice was saying otherwise

`derive(Debug, Eq, Clone)` is a **parenthesised trait list with no braces**. The top-level
dispatch sent it through `skip_decl_braced` — the skipper for `struct` / `enum` / `trait` /
`impl` / `extend` / `test`. Two things followed, and **only one of them was visible**:

**One, the message was false.** `skip` builds its text from a `braced` flag, so every derive
notice read *"its body was not analyzed"* — and a derive **has no body to analyze**. 570 of
those in production code across the six corpora.

**Two, it could eat its neighbour.** `skip_decl_braced` scans forward for `{`, breaking only
at a `fn`. So in

```moonbit
derive(Debug, Eq)
struct Box { n : Int }
```

the **struct's braces were consumed as the derive's body**, and the struct's own exclusion
notice was never emitted. The file claimed one deliberate exclusion where it had made two, and
the lost one is exactly the fact the notice exists to record.

### The mistake I made, same family as 0.4.27's

I measured how often `derive` is *immediately* followed by a braced declaration in moui 0.1.12:
**zero**. And then I wrote down "a latent bug with no corpus impact."

**The measurement was right and the inference was wrong.** The skipper does not stop at the
next line — it scans until it finds **any** `{`, which may be many lines away. It had been
eating declarations all along; they just were not the adjacent shape I looked for.

| notice | before | after | delta |
|---|---:|---:|---:|
| `derive` (old wording) | 575 | 0 | −575 |
| `derive` (correct wording) | 0 | 547 | +547 |
| **struct** | 572 | **829** | **+257** |
| **enum** | 155 | **246** | **+91** |
| **extend** | 238 | **308** | **+70** |
| **total** | **5,026** | **5,399** | **+373** |

**+418 declaration exclusions that were previously invisible.** The notice count going **up** is
the fix working — those 418 were being swallowed.

**Actionable findings are unchanged in all six corpora** (moui 1 / labeler 0 / image 0 /
async 19 / proton 68 / proton_contract 2). No new false positives.

### What this release does NOT do

The notice **stays**. The analyzer genuinely does not model derived implementations, so a
reader is right to be told; only the false claim about a body is removed. **This is not
looking better by reporting less.**

Tests: 430 js (5 new) / 502 wasm / 430 wasm-gc. Four mutations, four killed, every restore
byte-identical by SHA256. M1 (revert the routing) and M2 (the message claims a body again) are
deliberately separate — with only M1 killed, the tests would pin the *routing* and happily
accept a message claiming a body that does not exist.

## 0.4.27 — a parenthesised function type in return position is no longer read as a tuple

A function type in return position has two spellings, and only one of them was recognised:

```moonbit
-> (Int) -> String     the `->` is AFTER the matching `)`
-> (() -> Int)         the `->` is INSIDE the parens
```

The second fell into the tuple arm of `return_annotation`. That arm consumes to the first `)`
that is not preceded by a comma — and in `(() -> Int)` that is the paren closing the EMPTY
parameter list, so the annotation ended at `()` and `-> Int)` was left in the token stream.
`parse_block` then went looking for `{`, found `->`, and reported `expected '{'`; after that the
file was dead. One annotation took the whole file with it, and the message named a brace that
was never the problem.

The test is now "is there a `->` *associated* with these parens", and there are exactly two
places it can be — inside them, or immediately after the matching `)`. One nesting-tracking scan
answers both; the condition becomes `arrow_inside || is_fn`.

Every affected spelling is settled first, zero errors from `moon check`: the parenthesised form,
the parameterised form, the nested one whose result is a tuple, the optional `-> (() -> Unit)?`,
the `raise`-bearing one, and the multi-line signature with a generic and a qualified name.

### Corpus effect, measured as a two-build A/B on one tree

**First, a number that nearly went down as a win.** proton's actionable count reads **68** on this
tree against a recorded **100**. A gap of 32 looks like a large win and it is not: the corpus
TREE changed. The old baseline was taken against a TEMP sibling tree, and `--extern-iface-dir`
feeds sibling interface tables into the run. **Comparing a number across two trees measures the
trees, not the change.** Only two builds on one tree can attribute anything.

The A/B says: only moui moves, and **three files go from PARTIAL to fully parsed** —
`services/service_task.mbt`, `core/program_subscription.mbt` and
`backend/common/services/service_async_queue.mbt`. `unexpected token` drops from 113 files to
110. The other five corpora are **byte-identical**.

### My measurement script reported a false zero twice

That is the real result of this release, and it is worth more than the fix.

**The first is the A/B above.**

**The second is "how many sites does this shape have".** The measurement script reported "0
across all six corpora" twice. The first matcher, `\([^()]*\)`, cannot match a nested paren at
all — it reported "not found" for a shape that contains one by construction. After switching to a
balanced scan it **still** reported 0. The paren logic was right that time; the prefix was wrong:

```regex
\bfn\s+[A-Za-z_]\w*\s*\([^()]*\)\s*->\s*\(
```

Every clause is wrong for ordinary MoonBit: `fn` immediately followed by `[` (`fn[T]`) never
matches; `[A-Za-z_]\w*` does not match `ServiceTask::start`, because of the `::`; and
`\([^()]*\)` cannot span a multi-line parameter list or one whose parameters are themselves
parenthesised. What it missed is the single most common spelling in the corpus:

```moonbit
pub fn[T] ServiceTask::start(
  self : ServiceTask[T],
  complete : (ServiceTaskResult[T]) -> Unit,
) -> (() -> Unit)? {          ← `-> (`, and an arrow inside
```

**The real count is 24 sites across 9 moui files**, not 0.

**The rule: a matcher that is too narrow does not report "none found", it reports "I did not
look" — and on screen the two are the same shape.** Matching a real signature is a *parsing*
problem; doing it with a regex is a bet. So the current version does not try to recognise a
signature at all. It finds every `->` token and asks whether the group that follows it contains an
arrow, which cannot fail to look at a signature because it never needs to know what one looks like.
And its control is not a synthetic file but the A/B: it **must** find the three files the A/B says
changed, or the gate aborts.

### A settle has to prove it is measuring before anything it says counts

While writing this release's fixtures, the settle script reported **fifteen cases "clean" and
checked nothing**, because the case keys had **no `.mbt` extension**: the cleanup filter
`-Filter '*.mbt'` matched no files, so every case ran on the accumulated pile, and `moon check`
does not compile extensionless files. It printed 44 bytes of
`Finished. moon: ran 2 tasks, now up to date`.

Fifteen green rows. **The only evidence was the negative control, which also read "clean".**

Three guards now each close one half of that failure: G1 asserts exactly one `.mbt` in `src`; G2
asserts `moon check` actually did work (non-empty capture, and not the do-nothing banner); G3
asserts the negative control **goes red**, and voids the whole run otherwise.

Two MoonBit facts came out the same way: **lambdas use braces** (`fn() { 1 }`; `fn() => 1` is
`unexpected token '=>'`), and **an uppercase top-level name is a type** (`fn G() -> Int` is
`unexpected token '(', you may expect '::'`).

### Mutation gate: four killed, one proved equivalent

Five mutations, four killed. **M4 survives, and it is an equivalent mutant — proved, not assumed**:

- the tuple arm returns `""` (`parser.mbt:1272`)
- the function-type arm returns `"(Int)"` (`fn_type_annotation:1016` — no `->` follows, so `out`
  stays the parenthesised group)
- `ann_to_ty("")` == `TUnknown` (`types.mbt:140`)
- `ann_to_ty("(Int)")` is **also** `TUnknown` — no arm of `ann_to_ty` strips the parentheses

The annotation string has exactly one consumer, `declared_ret`, and every input M4 redirects
feeds it `TUnknown`. So over the **whole input space** M4 cannot change an observable.
Fabricating a fixture to kill it would be theatre: the mutant has no behaviour to kill.

My first attempt asserted that `ann_to_ty("(Int)")` was `TInt` — **wrong**, which is why that
fixture changed no verdict. It stays (the declared-return path deserves a fixture), but its
comment now says what it does and does not establish.

Tests: 425 js (13 new). Every fixture is checked by BOTH `moon check` and the analyzer.

## 0.4.26 — a tail expression is the return value, and a fix found by reading code instead of by a corpus delta

**Correcting myself first.** The note this release started from said the declared return
type renders `None` for tail-expression bodies and is "**probably bigger than `raise`
itself**". **Measured, that is wrong.** `raise` accounts for 1,213 sites across the six
corpora; tail-expression functions account for **305** (moui 108 / moonbit_labeler 64 /
async 69 / proton 40 / moonbit_image 24). About a quarter, not more.

**The corpus delta is zero.** Six corpora, 12,428 files, byte-identical to 0.4.25. This
is a **correctness fix** with a reproducer, not a cleanup.

### The defect: the tail expression's value was thrown away

A tail expression parsed as an `SExpr`, and `SExpr` explicitly discards its value:

```moonbit
Interp::exec_stmt   SExpr(e) => { let _ = self.eval(e, env) }
Interp::analyze_fn  let ret = join_vals(self.ret_vals)
join_vals           if vals.length() == 0 { return AType("None") }
```

So `ret_vals` stayed empty, `join_vals` answered `None`, that `None` went into the **call
cache**, and **callers inherited it**:

```moonbit
fn f() -> Int {
  1
}
fn g() -> Int {
  f() + 1        // reported: no method matching +(None, int)
}
```

A confident false positive about code that compiles. The control fixture with `return 1`
is clean, and the wrong value survives two levels of callers — because it is **stored**,
not returned.

Equally important: **the analyzer's own signature line said `f() -> None`.** That line is
its statement about what it understood, so being wrong there is a defect even when no
finding fires.

### The fix: a new `STail` node and a `fn_body` flag

`STail` is produced only in a **function body** — which is exactly what the
`fn_body : Bool` flag is for. The same block parser also reads loop bodies, `if` arms and
bare blocks, and in those a trailing expression is an ordinary **discarded** expression
statement (`fn f() -> Int { while c { 1 } }` returns nothing at all).

The three lenses differ. walk is identical to `SExpr`. The type lens **joins** the tail's
type into the inferred return type (`scan_returns` previously knew nothing about it). The
behaviour lens **records** the value and leaves the **flow alone** — nothing follows a tail
expression anyway. There it **must** be evaluated, which is the exact opposite of a `raise`
operand: everything after a terminator is dead code, so there the value is deliberately
not evaluated.

### The settle: my first version was empty, and empty in two separate ways

The first version reported "0 errors" for twelve shapes, **including one real MoonBit
rejects**. Two independent bugs, both of the kind that do not announce themselves:

1. **`moon check` only type-checks a body REACHED from `fn main`.** With no `main`,
   nothing was type-checked at all.
2. **The script deleted `src/moon.pkg` itself** (`Get-ChildItem src -File | Remove-Item`),
   so from the first case on there was no package to check and `moon check` printed
   nothing. Add PowerShell turning a native command writing to stderr into a
   `NativeCommandError`, and the merged string came back empty — **two independent
   failures stacked, producing a clean bill of health for a program the compiler
   rejects.**

Fixed, there are now **two negative controls**: `fn f() -> Int { "a" }` reports 4014 and
`fn f() { 1 }` reports 4074. **A settle only measures something when its negative control
goes red.**

It also turned up two facts about the **language**:

- `while s == "a" { "b" }` is **4139** — a loop body's trailing expression is discarded,
  and only Unit may be discarded silently. My first loop fixture was written exactly that
  way. **A fixture the compiler rejects is not a fixture.**
- **A tail expression requires a declared return type** (4074). Which is precisely why
  the latent surface is 305: the population this defect can touch is the population the
  compiler already forces you to annotate.

### A regression I caused, caught only by the six-corpus byte diff

I also taught the type lens that `()` is Unit, to match the interpreter. `TNone` is a
**concrete** type, so an empty tuple compared against anything else became a report —
wzzc-dev/moui `backend/macos/macos_backend.mbt:204` gained
`unsupported operand types for '>': 'int' and 'None'`. That file's parse stop point, notice
count and actionable count were all identical a moment earlier; **only the six-corpus diff
saw it.**

The type-lens half is reverted; the interpreter half stays — that is where the value the
signature line prints comes from. **M5 and M6 are now a permanent pair in the gate**: M5
reproduces the mistake I made, M6 is its opposite ("every tuple is Unit").

### Mutation gate: 7 mutations, green on the first run

Seven mutations over four decisions in four files: the parser's `fn_body` (M3), position
(M4), whether the flag reaches a function body at all (M7), whether the behaviour lens
records (M1), what it records (M2), whether `()` is Unit (M5), and whether a real tuple is
still a tuple (M6). **7 killed, 0 survived**, every restore verified byte-identical by
SHA256.

The pre-flight added in 0.4.25 paid for itself immediately: two patterns in this gate's
first version were written against a three-line arm that `moon fmt` collapses to **one
line**, and the pre-flight aborted in milliseconds and printed the line it was looking
for — instead of wasting a whole `moon test` run learning nothing.

Tests js 412 / wasm 484 / wasm-gc 412 (was 398 / 470 / 398). Self-scan 63 files,
**actionable 0**.

## 0.4.25 — the behaviour lens leaked flow between `if` branches, and a check that could not fire

**This release has no corpus delta, and that is measured, not inferred.** Six corpora,
12,428 files: every scan is byte-identical before and after. `Unreachable` was 0 findings
before and is 0 after. So this is **a correctness fix with a reproducer** — not a claim
that it cleaned up anything. Turning a zero into a win is exactly the sentence this
project keeps refusing to write.

### The defect: no join between branches

`Interp` explores an unknown condition's branches ONE AFTER ANOTHER in the same
instance, so the flow state simply carried over between them: a branch that terminated
made the **next** branch's first statement look unreachable, and whatever the **last**
branch left behind was what survived past the whole `if`.

The shortest reproducer contains **no `raise` at all**:

```moonbit
fn f(g : Int?) -> Int {
  guard g is Some(v) else {
    return 0
  }
  return v
}
```

reported `return v` as `unreachable code`. The else terminates, the then does not, and
the else's flow won the race. `guard` is modelled as an `SIf` with an **empty**
then-branch, so the then never terminates — the defect was live at every
`guard ... else { ... }`. That is the shape of proton 0.3.4
`facade_app_metadata.mbt:81-82`, except that the else there holds a `raise`.

### The fix: per-branch reset plus a fall-through join

Each branch resets `self.flow = FNormal` before running and contributes
`falls = self.flow == FNormal` after; a **missing else is always `falls = true`** (no
branch is taken, so control continues); the join at the end is
`self.flow = if falls { FNormal } else { FReturn }`. `exec_alt` changed from `Unit` to
returning `Bool`, and its own `ABool(false)` arm does the same join.

Two MoonBit details are recorded in the source:

- **An enum does not implement `Eq` by default.** `self.flow == FNormal` reports
  `Type Flow does not implement trait Eq`, so `priv enum Flow` gained `derive(Eq)`.
- `for j in (idx + 1)..elseifs.length()` parses as `(idx+1)..elseifs` and then
  `.length()` (reported as `type Int has no method arr`), so walking the remaining
  else-ifs has to be a `while`.

An `ABottom` condition keeps its old meaning (it does not terminate, it falls through).
Whether a bottom condition should suppress everything downstream is a separate question,
and this release does not answer it in either direction.

### Mutation gate: eight mutations, three rounds to green

| Round | Result | Why |
|---|---|---|
| 1st | **1 killed / 3 survived / 3 no-op** | three pattern strings never matched the source at all |
| 2nd | **6 killed / 1 survived (M6)** | patterns fixed; M6 turned out to be a fixture-coverage problem |
| 3rd | **8 killed / 0 survived** | two fixtures added, plus M8 |

Neither kind of survivor was "not enough tests". They were dumber than that, and they
are written down here because they will happen again.

**One: a fixture has to actually reach the code it claims to test.** `f(1)` binds `n` to
`AInt(1)`, `binop` folds `n > 0` to `ABool(true)`, and the then-branch runs alone — the
arm the join lives in is never entered. `f(g())` with `g` undefined returns `ABottom`,
which silences the whole body: "no findings" and "the test passed" look identical. Four
mutations died on this in the first version.

The shape that does reach it is `s == "a"`: `binop`'s `OpEq | OpNe` arm returns
`AType("bool")` unconditionally, and there is no string arm to fold with. Two
alternatives were measured too: `f(@core.nothing)` (`AAny` absorbs into
`AType("bool")`) and `x is Some(v)` (`EIs` returns `AAny` on purpose — so **every
`guard` in real code already reaches the join**).

The control that goes with it matters: **same shape, opposite expectation**. The folded
fixture (`f(1)`, no `else`, then-branch returns) expects **1**; the unfolded fixture
(`f("a")`, same shape) expects **0**. That inversion is the evidence they really take
different arms. The first version used `f(1)` for both, so its "control" was only
re-testing constant folding.

**Two: a NO-OP mutation is only reported after a full suite run.** M5 and M6 were
written with 10 spaces of indentation where the file has 8 and 6, and M7's pattern said
`None => true` where the source reads `None => falls = true` — three wasted
`moon test` runs, each learning nothing. There is now a **pre-flight**: if any pattern
is absent from the pristine text the run aborts in milliseconds and prints the line it
was looking for. On the fourth round it immediately caught one of my own mistakes (M8's
Find string had copied M6's **replaced** text).

**Three: M6's survivor was a coverage problem, not a pattern problem.** `exec_alt`'s
**terminal** `match els` only runs when there are **no else-ifs left**, and every chain
fixture at the time had one. No amount of re-matching could kill it, because no fixture
reached that code. Adding one also turned up **M8** — the terminal version of "a missing
else always falls through", equally unobserved — so M8 was added. M6 and M8 now change
**one line inside the same 8-line block**, and they are the two directions of one
decision: M6 makes the terminal arm unable to say "terminated", M8 makes it unable to
say "falls through". A block that can say neither is useless, and neither mutation is
visible without the other's fixture.

Tests js 398 / wasm 470 / wasm-gc 398. `_verify/scan_0425.ps1` compares BOTH baselines
(0.4.24 and the earlier 0.4.25 scan) and writes a fresh filename rather than
overwriting — the same reason `scan_0423.ps1` says "two scans writing the same filename
is how a baseline silently becomes its own comparison", now used a second time.

## 0.4.24 — `raise` as an expression: the clause's third position

**A measurement redirected this release.** When 0.4.23 finished with actionable
up, I classified every `UndefinedName` and concluded they were `enum`/`suberror`
/`derive` constructors falling outside the analyzed subset — which is what I
had written the previous release. The classification showed the biggest bucket
was not constructors at all: of roughly 70 `UndefinedName` findings, **65 were
the literal name `raise`**. Constructors were a real but small tail, about 7.

`raise E` as a STATEMENT had never been implemented. 0.4.23 handled the same
clause in the two positions it appears on a FUNCTION (the signature annotation
and a function type's return annotation); the statement that actually performs
the raising is the third position. It was read as an ordinary identifier, so
every raise statement reported `undefined name 'raise'` — a confidently false
positive about code that compiles.

From proton 0.3.4 `facade_app_metadata.mbt:82`:

```moonbit
guard config.package_config() is Some(package_config) else {
  raise MissingPackageMetadata
}
```

Scale (vendored `.mooncakes` excluded): **585 sites across 54 files of proton,
427 / 90 of async, 180 / 16 of moonbit_image, 15 / 9 of moonbit_labeler,
6 / 1 of proton_contract.**

Settled first: all five payload-carrying forms give zero errors from `moon check`.
A **bare `raise` with no payload is itself valid MoonBit**, in three positions
(alone in a body, at the end of a body, closing a nested block with no
semicolon) — also zero errors.

### A new `SRaise` node, deliberately not `SReturn`

Three lenses would read a raise wrongly as a return:

- `Infer::scan_returns` has `SReturn(Some(e)) => acc = ty_join(acc, self.ty_of(e, TUnknown))`,
  which would join the error CONSTRUCTOR's type into the function's return type;
- `Interp`'s `SReturn` evaluates the operand and pushes it into `ret_vals`,
  inventing a return value `raise` never produces;
- only the divergence is shared, and that is exactly what `SRaise` keeps.

The payload IS still walked and type-checked (`nosuchfunction` inside
`raise E(nosuchfunction())` still reports), but it is NOT evaluated — everything
after a terminator is dead, so evaluating a discarded expression could only
perturb the abstract value stack. One test per lens pins that.

### The result: strictly fewer, never more

| Corpus | 0.4.23 | 0.4.24 | At finding level |
|---|---|---|---|
| `wzzc-dev/moui` 0.1.12 | parsed 483 / actionable 1 | **parsed 483 / actionable 1** | identical |
| `moonbitlang/async` 0.22.4 | parsed 216 / actionable 22 | **parsed 216 / actionable 19** | −8, **0 new** |
| `moonbit-community/proton` 0.3.4 | parsed 95 / actionable 103 | **parsed 95 / actionable 100** | −6, **0 new** |
| `riantr/moonbit_image` 0.3.7 | parsed 2 / actionable 3 | **parsed 2 / actionable 0** | −3, **0 new** |
| `proton_contract` 0.3.4 | parsed 4 / actionable 3 | **parsed 4 / actionable 3** | identical |
| `riantr/moonbit_labeler` 0.2.13 | parsed 25 / actionable 0 | **parsed 25 / actionable 0** | identical |

All 65 `undefined name 'raise'` findings are **gone**, and **nothing new
appeared in any family** — `Unreachable` included, 0 → 0. That is unusual for a
project where every extra bit of syntax brings extra findings, so it is worth
saying why: before touching anything I **measured whether this would get
noisier**.

### Measuring the noise first

The moment `SRaise` was wired in I went looking for `Unreachable`, because the
behaviour lens explores an `if`'s branches **one after another in the same
`Interp`** and flow state leaks between them: a terminating branch makes
everything after the `if` look dead. If that were real, this release would have
traded 56 false positives for a new batch of them.

Measured: across 12,428 files `Unreachable` went 0 → 0. **But the defect is
real and reproduces independently, with no `raise` involved at all:**

```moonbit
fn f(g : Int?) -> Int {
  guard g is Some(v) else { return 0 }
  return v            // reported unreachable — a false positive
}
```

The else terminates, the then branch (empty, because that is how `guard` is
modelled) does not, and the else's flow won the race. ⇒ **Recorded honestly,
not fixed here:** it fires on 0 of the six corpora's files, and changing it
means changing the behaviour lens's branch-merge semantics, which is a separate
change from `raise`. ⇒ Also recorded: `enum_ctors` harvesting is wired **only**
to `enum`, not `suberror`/`derive`; and constructor names that live in another
package's `.mbti` (proton's `OperationFailed`) never reach `IfaceSymTab` at
all. That is where the remaining 7 come from.

### Mutation gate: 7 mutations, **4 killed / 3 survived on the first version, 7 / 0 at the end**

The three survivors share one cause, and it is worth writing down: **when the
payload is not parsed it does not disappear, it becomes the next statement.**
`raise E(nosuchfunction())` is then read as `SRaise(None)` followed by the
expression statement `E(nosuchfunction())`, and the same two undefined names
still land on the same line and still merge into one — **every count-based
assertion passes either way**.

- **M2**: first tried separating them by the behaviour lens not evaluating the
  payload; that failed too, because an orphaned payload follows a terminating
  `SRaise(None)`, so the behaviour lens does not execute it either — it gets
  reported as unreachable instead. What finally separated them was the **anchor
  line**: with the payload attached the dead statement is `return 1` on line 6;
  orphaned, the dead statement is the payload itself, still on line 5. Same
  count, same family, same lens — a different line, and the line *is* the claim.
- **M4**: a second reason. Every payload before that was a call to an **unknown**
  name (`E`), and a call to an unknown function has no signature to check its
  arguments against, so `ty_of` returns early and the payload was never really
  looked at. Replaced with an expression the type lens checks on its own:
  `raise 1 + "a"` (settled valid; `int + str` is an `OperatorMismatch`) — a
  binary operator cannot be skipped for want of a signature.
- **M7**: the file had **no bare `raise` fixture at all**. The function named
  `bare` writes `raise E`, which has a payload. Adding the genuinely
  payload-less form turned it red.

Tests: 386 js / 458 wasm / 386 wasm-gc (12 new).
## 0.4.23 — the `raise` effect annotation, and a false positive it uncovered

**First, a correction to a number I gave earlier.** When this release started I
said "149 of moui's 608 files (24.5%) carry `-> T raise E`, and every one of
them failed to parse at all". **That grep counted vendored `.mooncakes`, which
the scanner does not scan.** Excluding vendored trees, moui has **2** such
files. The same ruler across all six corpora (`.mooncakes` excluded):

| Corpus | Files | Signature `-> T raise` | Type position `() -> T raise` |
|---|---|---|---|
| `moonbitlang/async` 0.22.4 | 409 | **72** | **10** |
| `moonbit-community/proton` 0.3.4 | 136 | **70** | **33** |
| `riantr/moonbit_image` 0.3.7 | 17 | **14** | 0 |
| `proton_contract` 0.3.4 | 3 | 2 | 0 |
| `riantr/moonbit_labeler` 0.2.13 | 35 | 2 | 1 |
| `wzzc-dev/moui` 0.1.12 | 607 | 2 | 0 |

The fix is real — `moonbit_image/bmp.mbt:26`'s `-> Image raise Failure` now
parses cleanly, where `decode_bmp` previously died on `expected '{'` — but **I
reported the scale an order of magnitude too large**. Readable files went
**787 → 825** in total, not by anything like 149.

### One clause, two positions

`parse_fn_signature` expected `{` straight after `-> T` and did not know
`raise`. Settled first: all four forms (`-> T raise`, `-> T raise E`, `-> T!`,
`-> Unit raise E`) give **zero errors** from `moon check`. The bare form comes
from `moonbitlang/core/error/error_test.mbt`, so it is a corpus shape rather
than one invented here.

**The type position was missed until the signature position was done.** A
function type may carry its own effect annotation — `fn f(g : () -> Int raise)`
also settles to zero errors — but the parser reported `expected ')'` and lost
the rest of the file. Fixing only the signature would have left a half-fix that
knows `raise` in one position and not the other, and proton's 33 files plus
async's 10 are exactly that shape. Both call sites now share
`Parser::parse_raise_effect`.

The "a bare `raise` must stop here" guard asks **"can the next token begin a
type at all"** (`TName` / `TLParen` / `TAmp`), not "which tokens terminate",
because the two directions are not symmetric: **reading one token too many is a
silent misparse** (the body gets swallowed into the type annotation and nothing
reports), while **stopping one token early is a loud `expected '{'`**.

### A false positive the fix uncovered: `guard!`

`parse_guard` bumped the name `guard` and went straight to the condition, so the
`!` in `guard! cond` fell through to the expression reader and became a boolean
NOT applied to the condition. The result is a confidently-worded false positive
about code that compiles:

```moonbit
// moonbitlang/async 0.22.4 src/internal/fd_util/pipe.mbt:31
guard! fds is [r, w]
// reported: operand of '!' must be bool, got '[int]'
```

The defect was always there; "the file did not parse at all" was hiding it.
**The raise fix only stopped covering for it.**

So `TBang` has three owners in one file: the `raise` short form, `guard!`, and
real boolean negation. Three control tests pin one each. Dispatch any of them by
scanning for the token instead of deciding by position and one of the three goes
red.

### The cost: actionable rose, and every new one is `UndefinedName`

More readable files means more findings, and some of them are wrong. Stated
plainly:

| Corpus | 0.4.22 parsed / actionable | 0.4.23 parsed / actionable | At finding level |
|---|---|---|---|
| `wzzc-dev/moui` 0.1.12 | parsed 481 / actionable **1** | **parsed 483 / actionable 1** | 0 new |
| `moonbitlang/async` 0.22.4 | parsed 206 / actionable 17 | **parsed 216 / actionable 22** | +5 `UndefinedName` |
| `moonbit-community/proton` 0.3.4 | parsed 72 / actionable 43 | **parsed 95 / actionable 103** | +60 `UndefinedName` |
| `riantr/moonbit_image` 0.3.7 | parsed 1 / actionable 0 | **parsed 2 / actionable 3** | +3 `UndefinedName` |
| `proton_contract` 0.3.4 | parsed 3 / actionable 1 | **parsed 4 / actionable 3** | +2 `UndefinedName` |
| `riantr/moonbit_labeler` 0.2.13 | parsed 24 / actionable 0 | **parsed 25 / actionable 0** | 0 new |

Counted by family, **every new actionable finding is `UndefinedName`**.
`UnusedParam` is unchanged and `OperatorMismatch` went **down** (2 → 0) once
`guard!` was fixed. Sampling confirms the false positives:

```moonbit
// proton facade_error.mbt:6
OperationFailed(action~, status=..., detail=...)
// reported: no visible binding for 'OperationFailed'
```

`OperationFailed` is a constructor of `WindowSessionError`, used that way in
four places across the corpus. Its declaration (an `enum` / `suberror` /
`derive`) is **outside the analyzed subset**, so its body is never analysed and
the name never enters the symbol table. **The cause is the pre-existing subset
boundary, not this release's parse change** — this release simply made those
files readable for the first time, so the hole became visible. It is now the
largest single source of actionable noise, and worth more than `raise` itself
in the next release.

### Mutation gate: 9 mutations, **9 killed, 0 survived** (`_verify/mutate_0423.ps1`)

Cleaner than 0.4.22's 6 killed / 2 survived. Three worth recording:

- **M7 / M8 are the same guard in opposite directions.** Admit everything and a
  bare `raise` swallows the body's `{` or the closing `)` — a **silent
  misparse** — turning 4 tests red. Admit nothing and every named effect stops
  being consumed, turning 6 red. Testing one direction alone lets "too strict"
  pass for "correct".
- **What M5 killed was not `skip_indexed()`, it was the `raise` keyword itself.**
  The first version of M5 removed `skip_indexed()` and came back **371/371
  green — an equivalent mutation**: `type_annotation` already calls
  `indexed_suffix()` on the name it reads, so `raise E[Int]` is consumed whole
  without that line. The dead call was **deleted**, with the reason recorded at
  the call site: keeping it would make the reader look responsible for a case it
  is not, and the next person to delete it would have no evidence anything
  checked it.
- **M2's first result was COMPILE-ERR, which was a bug in the gate rather than a
  result.** My Find string began with a newline, so after the replacement the
  code merged into the preceding comment line and the mutation **never ran**.
  There is one reliable criterion: a compile error is the **absence of a
  `Total tests:` line**, never a grep.

### Two gaps measured but not fixed here

- **The return type renders as `None` when the body ends in a tail
  expression.** `fn f() -> Int { 1 }` gives `f() -> None`, while
  `fn f() -> Int { return 1 }` gives `f() -> int`. This has **nothing to do
  with `raise`**: all four raise forms behave identically with and without an
  explicit `return`. Real MoonBit leans on tail expressions heavily, so its
  corpus impact is probably larger than `raise`'s. The 0.4.23 tests therefore
  **deliberately use an explicit `return`** — otherwise the assertion would go
  red for a reason that has nothing to do with the effect annotation.
- **A parenthesised function type in return position is read as a tuple.**
  `fn f() -> (() -> Int) {` reports `expected '{'`, **with no `raise` involved**
  (`return_annotation`'s tuple branch stops at the first `)` rather than the
  matching one). A real `-> (Int, String)` is fine. Corpus cost is small: 6
  files in moui, 0 elsewhere. Next release.

Tests: 374 js / 446 wasm / 374 wasm-gc (14 new).

## 0.4.22 — named arguments matched by **name**, and `Int32` read as `Int`

Readable files unchanged (**481**), but moui actionable **8 → 1**. All seven
that disappeared were the same shape
`argument 4 ... has incompatible type 'str'; expected 'bool'`, starting at
`core/gesture.mbt:754`:

```moonbit
// declared order, core/pkg.generated.mbt:92
ActionCommand::new(intent~, label?, shortcut?, enabled?, group?, description?)
// call order, core/gesture.mbt:754
ActionCommand::new(intent=..., label=..., group=..., description=..., shortcut=...)
```

MoonBit allows named arguments in any order (`moon check` confirms), so **an
argument's index is not its parameter's index**. The old code compared `args[3]`
with `params[3]`, which put `description` (String) where `enabled` (Bool) was
expected. Each named argument now finds its parameter **by label**, falling back
to position only when there is no label or no label matches.

The `~` shorthand (`f(x~)`) is also a label, recovered from the token stream
(`Parser::name_at`), so it can be reordered too.

| | Shape | Result |
|---|---|---|
| A | Reordered named arguments (`moui core/gesture.mbt:754`) | actionable 8 → **1** |
| B | `ann_to_ty` missing an `"Int32"` arm | **removed 87 silent points the formatter had created in its own source** |

**The reverse control is the important part of this release.** A's assertion is
zero findings, and "turn the check off entirely" also yields zero — so there has
to be a test asserting **one** finding before it means anything. The nine tests
are written in pairs: wrong type by name, wrong type by position, a label that
matches nothing falling back to position, the `~` shorthand reordered right and
wrong, positional arity, omitted `?` parameters, and `Int32` synonymous versus
not.

**The mutation gate found three things that were invisible at the time**
(`_verify/mutate_0422.ps1`, 8 mutations, 6 killed, 2 survived):

- **One extra `let r = build()` line in the fixture makes three mutations
  survive.** When an argument's type is wrong the behaviour lens reports the
  same call as `MethodError`, which merges with the type lens's
  `ArgTypeMismatch` (`merge_findings` groups by `(merge family, line)`), so
  `count_family("ArgTypeMismatch")` is permanently 0. **Changing
  `param_index` to never match left all 432 tests green.** A zero-count
  assertion can only fail if the finding it counts actually arrives under that
  family.
- **Two on one line collapse into one.** Same reason: `merge_key` is
  `(merge_group, line)`, so two wrong arguments written on one line come back
  as one, and a case expecting 2 must be split across lines.
- **`parse_call_args` has four push points.** The one for "an argument that does
  not start with a name" is not the one for "starts with a name"; missing a
  single push does not error, it leaves `labels` shorter than `args`, and every
  argument after the gap reads **some later argument's label**. The fixture
  added for this is `g(1, b=true)` — which also settles a semantic: a `?`
  optional parameter **cannot be passed positionally at all** (`moon check`
  reports "requires 0 positional arguments"), nor can a required `~` label; only
  a bare `a : Int` can. Which is exactly why named arguments are everywhere in
  real MoonBit and why positional matching produced so many false positives.

**Two surviving mutations, recorded honestly rather than papered over with a
test**:

- **M7, the `all_positional` gate (no arity check on labelled calls).** No test
  can see it, because **no valid MoonBit program** passes more named arguments
  than the function declares — settled: a duplicate label is 4084 and a label
  naming no parameter is 4085, both compile errors `moon check` already
  reports. Its cost was measured rather than assumed: across 12,428 files in
  the six corpora it changes exactly **one** finding, an arity report in `moui
  backend/web/web_host.mbt` past that file's reliable-region boundary, so it
  lands in the `unreliable` bucket and is never shown as a result. That one
  could not be confirmed as a true positive, and an argument-COUNT check is
  exactly where a misread cross-file signature manufactures a false positive.
  Writing a test that pins a behaviour no valid program exhibits would make the
  gate green and the suite weaker.
- **M8, method-call labels.** `EMethodCall` carries labels now, but infer
  discards them (`EMethodCall(base, _, args, _)`), because method arguments are
  **not type-checked at all** in this model — there is no receiver signature to
  check them against. That is a real gap, not a designed leniency: killing it
  needs a method-receiver signature, which is a larger change than this release.

**`Int64` / `UInt` are deliberately NOT folded into `TInt`.** `moon check`
confirms that passing `UInt` to an `Int` parameter is an `Expr Type Mismatch`
and so is the reverse, and `Int64` is against both. Folding them in is not a
harmless widening, it is **precisely silencing the mismatches `moon check` does
report** — the failure mode of 0.4.5 inverted (a check whose precondition can
never hold). They read as Unknown until they have their own `Ty` variants and
assignability rules. For whoever picks this up: across proton + async + moui
there are **122 `: Int64` and 23 `: UInt`**.

Tests: 360 js / 432 wasm / 360 wasm-gc (17 new). Self-scan 59/59,
`actionable=0`, `unreliable=0`, `withheld=0`.

| Corpus | 0.4.21 | 0.4.22 | At finding level |
|---|---|---|---|
| `wzzc-dev/moui` 0.1.12 | parsed 481 / actionable 8 | **parsed 481 / actionable 1** | 7 false positives gone, **0 new** |
| `riantr/moonbit_labeler` 0.2.13 | parsed 24 / actionable 0 | **byte-identical** | — |
| `moonbitlang/async` 0.22.4 | parsed 206 / actionable 17 | **byte-identical** | — |
| `moonbit-community/proton` 0.3.4 | parsed 72 / actionable 43 | **byte-identical** | — |
| `riantr/moonbit_image` 0.3.7 | parsed 1 / actionable 0 | **byte-identical** | — |
| `proton_contract` 0.3.4 | parsed 3 / actionable 1 | **byte-identical** | — |

## 0.4.21 — 436 → 481: `guard`, lambdas as named-argument values, `is` across a newline, and an `is` that bound only its first name

Files understood 436 → **481 (71.7% → 79.1%)**, withheld 1078 → **242**, unreliable
3025 → **1711**, `unexpected token` 163 → **113**, moui actionable 10 → **8**. All
seven findings on `embedded_runtime_backend.mbt` (3× `image_state`, 4× `host_bridge`)
are gone.

Four independent shapes, every one measured before it was written:

| | Shape | Where |
|---|---|---|
| A | `guard COND else { ... }` read as an identifier | 550 sites / 126 files |
| B | a named argument whose value is a lambda ended the argument list | parsed 436 → **481** |
| C | `is` did not continue across a newline — and the file STILL PARSED | `embedded_runtime_backend.mbt:227` |
| D | an `is` pattern bound only its FIRST name, and only at depth 1 | 7 findings, 13 sites corpus-wide |

### C is the hardest kind of bad here: it parses, and the tree is wrong

```moonbit
guard (self.frame, self.image, self.host_bridge)
  is (Some(frame_state), Some(image_state), Some(host_bridge)) &&
  !self.disposed else {
```

The line break ended the expression, `is` was read as an ordinary identifier, and
the file parsed WITHOUT an error — into a tree where every name after that point is
wrong. Fifteen findings, and because nothing had failed, NONE of them was reported
as unreliable. So that gate does not assert `n_parse == 0` (it is green either way);
it asserts that the names AFTER the continuation resolve.

The continuation skips only `TNewline`, never `skip_seps` — that also eats `;`, and
a semicolon is STRUCTURAL in a C-style `for`. Writing `skip_seps` here turned an
existing test red, and it is pinned by
`0421: a C-style for body is still analyzed (control)`.

### D: settle first, and the answer was not the obvious one

I assumed `error` in `Some(Os(error))` was already bound and simply unused. **Ran
`moon check` first**:

```
fn f(x : Int) -> Int {
  guard try_os(x) is Some(Os(error)) else { return 0 }
  error + 1
}
```

`moon check` accepts it — `error` IS a binding. The old reader only looked at depth
1, so `Os` became the binding, `error` fell through, and every use of it reported
`undefined variable`. Depth 3's `Some(DragLeft(Some(event_position)))` is the same.

The rules collapse into ONE predicate, called from BOTH branches (0.4.18 and 0.4.20
each lost a cycle to "a second name reader drifts from the first"; this one takes an
index, so it cannot):

- not `_`, not a keyword
- the next token is not `(` — that is a nested CONSTRUCTOR, not a binding
- neither neighbour is `.` — `@core.Role::Checkbox` is a qualified path, 18 in corpus
- the first `:` ends it — the rest is a type annotation and `Int` is not a binding;
  a qualified path's `::` lands on the same rule

### The differential caught a regression I had INTRODUCED

`proton internal/bridge_admission_test/main.mbt:93`:

```moonbit
runtime.prepare_bridge_request(request, window) is (Gone | PageUnavailable)
```

That `(` is a GROUPING paren, not a constructor payload, so `Gone` and
`PageUnavailable` were bound as locals and two nonexistent unused locals were
reported. **One of the two was new** — the old reader stopped after the first name,
so it had only ever bound `Gone`. The tuple branch therefore collects at `depth >= 2`
(a real tuple's bindings live one level in, inside `Some(`)). This was not reasoned
out; it came out of a finding-level differential across six corpora, and M8 pins it.

### Differential

| Corpus | 0.4.20 | 0.4.21 | Finding-level |
|---|---|---|---|
| `wzzc-dev/moui` 0.1.12 | parsed 436 / actionable 10 | **parsed 481 / actionable 8** | 45 more files readable |
| `riantr/moonbit_labeler` 0.2.13 | parsed 23 / actionable 3 | **parsed 24 / actionable 0** | 3 × `undefined function '@core.X::new'` gone |
| `moonbitlang/async` 0.22.4 | parsed 206 / actionable 29 | **parsed 206 / actionable 17** | 12 × `undefined name 'guard'` gone, **0 new** |
| `moonbit-community/proton` 0.3.4 | parsed 71 / actionable 44 | **parsed 72 / actionable 43** | 2 `guard` gone, 1 new (see below) |
| `riantr/moonbit_image` 0.3.7 | parsed 1 / actionable 0 | **byte-identical** | — |
| `proton_contract` 0.3.4 | parsed 3 / actionable 1 | **byte-identical** | — |

proton's single new finding is `undefined name 'nobreak'` in
`internal/bridge_admission_test/main.mbt` — a **newly readable** file, where
`nobreak` is a loop modifier this frontend does not implement yet. It is not a false
positive this change created; it is a real gap a newly readable file exposed.

### Mutations: 8 of 8 killed, both directions covered

M1 `guard` unparsed, M2 **the guard's `else` block dropped** (only the control test
catches this: the condition's names still resolve without it), M3 named-argument
lambda head off, M4 the newline continuation off, M5 only the first name bound, M6
the qualified-path rule removed, M7 the nested-constructor rule removed, M8 the
or-pattern depth rule removed. 8/8, every restore byte-identical by SHA256.

### Not fixed, written down honestly

moui's remaining 8 actionable all fall in two known items: `navigation_routing.mbt`
×1 and `gesture.mbt` ×6 are **named-argument positional matching** (`TFunc` carries
no parameter names, so it needs the whole signature pipeline), and `view_tree.mbt` ×1
is `expr as Type`, for which the AST has no `ECast`.

Two more limitations were MEASURED but left alone, because they are not in this
cycle's shape family:

- **Calling a function-typed parameter reports `undefined function`.** `let f = inc`
  then `f(1)` does it with no lambda anywhere in the file — a pre-existing false
  positive from 0.4.19's function-type annotations. My first gate fixtures hit it,
  which is why the warning is at the top of the test file.
- **`is Some(x : Int)`, a typed pattern.** Zero sites corpus-wide (all 18 `is X(...)`
  matches containing a colon are qualified paths like `@core.Role::Checked`). The `:`
  rule is in place but is **not corpus-verified**, and is not claimed as covered.

### The toolchain moved on the day of this release, and CI went red

The moment the `v0.4.21` tag was pushed, `gate` went **red at
`moon fmt --check`** while `moon check` was green. Both workflows install moon
from `curl .../install/unix.sh | bash` — **unpinned**, i.e. `latest`.

**Measure first, then decide how to fix it:**

1. `moon fmt --check` is green locally, so it is not my tree.
2. Checking out the already-shipped **v0.4.20 tag** and running the same new
   moon — **also red**. So this is a pre-existing environment problem, unrelated
   to any commit: the moment upstream changes the formatter, an unpinned gate
   turns red on everything, including a revert.
3. The new moon is `0.1.20261012`, released that day; local is `0.1.20260920`.
   The difference is not whitespace: it rewrites `src/core/moon.pkg`'s
   `options("proof-enabled": true,)` to `proof_enabled = true` and reformats
   **19 files tree-wide**, including a `Int` → `Int32` type rewrite.
4. Pinning first, since it is the cheapest fix.
   `MOONBIT_INSTALL_VERSION=0.1.20260920` on CI, and **`Install moon` itself
   fails**: the CDN no longer carries that version's Linux binary. **Pinning is a
   dead end**, because old builds get pruned.
5. Which leaves one option: accept the new toolchain's formatting.

Before accepting, measure whether it changes anything. The **un-reformatted**
0.4.21 source under the new moon gives `moon check` exit 0 and `moon test`
415/415 — so `Int` → `Int32` is the formatter's canonical form, not a
requirement. After reformatting: check 0, three targets 343/415/343 all green,
self-scan 59/59 `actionable=0`, and the **six corpora's SUMMARY lines are
byte-identical**. None of those 19 files moved a single measurable number.

### Also found: a mutation script that silently stops matching

The reformat flipped the `.mbt` files from LF to CRLF, while
`mutate_0421.ps1` itself stayed LF — it is not MoonBit source, so the formatter
never touches it. Every multi-line pattern then matched nothing, and six of the
eight mutations reported NO-OP.

The gate **failed loudly** (NO-OP counts as a failure, which is the behaviour it
should have), but a gate that silently stops matching is one edit away from being
decorative. So the comparison now **normalises line endings on both sides** and
writes back in whatever style the file already used. All eight are killed
afterwards, and each restore is still byte-identical by SHA256 — which is also
what proves the normalisation round-trips.

### Tests

415 (js 343 / wasm 415 / wasm-gc 343). Self-scan 59/59, `actionable=0`,
`unreliable=0`, `withheld=0`.

## 0.4.20 — a method was being harvested as a top-level function

`impl T for U with fn m(...) { ... }`. Files understood 432 → **436**, withheld
176 → 172, unreliable 3193 → **3025**, and moui actionable **14 → 10**: the four
`undefined name 'self'` findings are gone.

### My first test was HOLLOW, and the mutation is what caught it

The first version asserted only that `self` was not reported undefined. Reverting
the fix left the whole suite green. The reason is not the intuitive one, and it
is in `Parser::skip`: it records a note and CONSUMES NOTHING. So before the fix
the cursor stopped ON `fn` and the top-level loop re-read
`with fn identity(self) { ... }` as an ordinary top-level FUNCTION — `self` was
bound all along, and the corpus finding was never about a missing binding.

What actually changed is the HARVEST. `collect_declared_names` saw a depth-0 `fn`
and recorded the method name `identity` as a package-level value, so every call
to `identity` anywhere in the package resolved to "defined".

### TWO places, because there are TWO readers

1. `skip_decl_braced`: the `fn` sentinel exists for `pub impl Eq for T` (no body;
   methods live in a separate block), and `with` only ever appears in the
   body-carrying form — so `with` is the discriminator.
2. `collect_declared_names`: a completely separate name reader that never goes
   through `skip_decl_braced`. Without its own guard the phantom name returns.

That is the second time the same 0.4.18 lesson has repeated — a generic
function's name missing from the sibling table was the same root cause.

Measured on the corpus: 1224 `impl ... with` headers across 221 files, of which
**1047 write `with fn`** and the other 177 OMIT `fn` entirely
(`pub impl ToJson for Affine with to_json(self : Affine)`). The 177 never met the
sentinel and were never wrong; the 1047 all were. None of the 1047 headers
carries more than one `fn`, so stopping after the first body leaves nothing
dangling.

### `trait`'s OWN name has to stay

The first version blocked the whole holder, so `trait Marker { ... }` stopped
harvesting `Marker` and turned a pre-existing pyroduct test red. A `trait`
declares a package-level TYPE and must be kept; `impl Eq for T` and `extend`
declare nothing — `Eq` is the trait being implemented, declared elsewhere — so
only `trait` contributes a name. Mutation M4 pins that on its own.

### The harvest fix shows NO benefit on moui, and that is expected

The corpus numbers are identical to parser-only (436 / 10). It repairs a
FABRICATED binding — a false NEGATIVE — not a visible finding. It prevents "a
method name called from the package resolving to defined". moui has no such
call, so it cannot be measured there. Its gate is
"0420: an impl method is not harvested as a top-level function", which tests
the harvester directly.

### Differential

| Corpus | 0.4.19 | 0.4.20 |
|---|---|---|
| `riantr/moonbit_image` 0.3.7 | parsed 1 / actionable 0 | **byte-identical on all six metrics** |
| `riantr/moonbit_labeler` 0.2.13 | parsed 23 / actionable 3 | **parsed 23 / actionable 3** |
| `moonbitlang/async` 0.22.4 | parsed 196 / actionable 30 | **parsed 206 / actionable 29** |
| `wzzc-dev/moui` 0.1.12 | parsed 432 / actionable 14 | **parsed 436 / actionable 10** |

Self-scan 56/56, `actionable=0`, `unreliable=0`, `withheld=0`.

### Four mutations, all killed, in BOTH directions

M1 removes the `with` exception (the fix is gone); M2 disables the sentinel
entirely — only the CONTROL test can catch that, because a bodiless impl would
run on and swallow the rest of the file; M3 removes the harvest guard; M4 drops
the `trait` name. M2 is the reason this gate exists: testing only "the fix is
gone" is not enough.

## 0.4.19 — 389 → 432: a literal bound as a variable, and a function type that ended the file

Same corpus, wzzc-dev/moui 0.1.12. Files understood 389 → **432** (71.1%),
withheld 219 → 176, unreliable 4388 → **3193**.

### `if x is Some(true)` bound the literal `true`

`core/view_node_test.mbt` reported `local variable 'true' assigned but may not
be used`. `parse_is_pattern` treated ANY name in the payload as a binding — but
a binding is a name that INTRODUCES A VARIABLE, and a keyword introduces none.

The test is `@lexer.is_moonbit_keyword`, **not** a second copy of the list in the
parser. That table already carries `true`/`false`, and it already holds a long
comment on why `self` is deliberately NOT in it; a private copy is exactly how
the two would drift. `self` therefore still binds (`if x is Some(self)` means
that), and that is pinned as a control test.

### Function types in annotations: 845 sites / 171 files

`on_input~ : ((String) -> Msg)?`, `key : (T) -> String`, `emit : (Msg) -> Unit`.
The `(` used to hit `expect_name`, report "expected type name", and end the file.

The annotation's elements are read by `type_annotation` ITSELF, which is what
makes nesting fall out: `((String) -> Msg)?` is a function type returning a
function type. It is rendered faithfully rather than flattened, so the string
the type lens receives still says what it said; `ann_to_ty` has no arm for a
`(`-leading annotation and returns `TUnknown`, which is the honest answer — the
lens models no function types, and unknown is what keeps every operation on one
quiet.

Return position has an extra trap: the tuple arm of `return_annotation` accepts
ANY `(`. The first version recognised a function type by the three tokens `(`,
`)`, `->` — which matches only `() -> T`, because `(Int) -> String` has `Int`
BETWEEN the brackets. The fixture (4 parse errors) is what caught it. It now
SCANS to the matching `)` and asks whether `->` follows.

### Honest entry: actionable went from 4 to 14

43 more readable files necessarily produced 9 new findings. **Seven of them are
false positives**, from three classes this release only made VISIBLE. All three
are measured and written down in SKILL:

| Class | Count | Corpus size | Root cause |
|---|---|---|---|
| Named arguments compared positionally | 5 | `ActionCommand::new(...)` ×5 | the call OMITS defaulted parameters and passes the rest by label; the lens drops labels and compares by position, so `description` (String) was checked against the 4th parameter `enabled` (Bool) |
| `self` in `impl ... with fn name(self)` | 4 | 1047 sites / 204 files | `skip_decl_braced`'s sentinel gives up on the impl body, so the parameters are never bound |
| `expr as Type` cast | 1 | 29 sites / 21 files | `as` is unhandled and read as a bare name |

The first two need an **AST change** (`ECall`'s arguments must carry labels;
`Param` must record whether it has a default) — not a one-line change. Not
attempted here; logged as next cycle's work.

The leading `is` matcher (`f(x)` then `is Some(_)` on the next line) was **not
settled** this round: the minimal probe could not reproduce a legal form, so no
fix was written on it. It stays a known gap.

### Differential

| Corpus | 0.4.18 | 0.4.19 |
|---|---|---|
| `riantr/moonbit_labeler` 0.2.13 | parsed 22 / actionable 3 | **parsed 23 / actionable 3** |
| `riantr/moonbit_image` 0.3.7 | parsed 1 / actionable 0 | **byte-identical on all six metrics** |
| `wzzc-dev/moui` 0.1.12 | parsed 389 / actionable 4 | **parsed 432 / actionable 14** |

labeler's unreliable fell 360 → 352 with actionable unchanged at 3. Self-scan
55/55, `actionable=0`, `unreliable=0`, `withheld=0`.

### One mutation survives, and it SHOULD

Four mutations, three killed. The fourth — "treat every `(`-leading return as a
function type" — survived, and the reason is honest: for every annotation this
lens can read, the tuple arm and the function-type arm consume EXACTLY the same
tokens. With no `->` after the close, `fn_type_annotation` renders it and
returns, and `ann_to_ty` gets an unknown either way. `n_parse` cannot tell them
apart, so the mutation is genuinely non-discriminating. The tuple test stays
anyway — not as a kill for this mutation, but as a regression test for a future
change that breaks tuple parsing.

And one instrument was simply wrong: the `.mbti` export of `is_moonbit_keyword`
has **no** mutation coverage, because `moon test` compiles from SOURCE and only
the SELF-SCAN reads the tracked `.mbti` interface files. Delete the export line
and all 391 tests stay green. That gap is real — it already bit once in 0.4.18
with `TTilde` — so the release check runs the self-scan and requires
`actionable=0`.

## 0.4.18 — a fresh corpus: 193 → 389 of 608 files, actionable 588 → 6

The first seventeen versions all scanned corpora this project already knew. This
one is a package never scanned before: **wzzc-dev/moui 0.1.12** (608 files). It
was chosen for one reason — `moon check` runs through it, so anything the
analyzer reports about it is either valid MoonBit it cannot read, or a real
defect. There is no third possibility.

Result: 193/608 files understood (31.7%), then **389/608 (63.9%)** after six
fixes; actionable **588 → 6**.

### Settle first, then act

One root cause was wrong, and wrong in exactly the way I assumed right. The `&`
in `data : &RuntimeViewNode` I had been reading as a reference type. `moon check`
says otherwise:

```
Error [4100] x : &Node
  ╰── The type Node is not a trait
Error [4091] x.n
  ╰── @moonbitlang/core/ref.Ref[Node] has no field n
```

`&T` is `Ref[T]`, and `T` must be a **trait** — moui only writes it on traits
(`&RuntimeViewNode`), which is the shape that typechecks. So the fix is not "add
a reference type": it is to consume the `&`, fold it into the type name, and let
`ann_to_ty` return `TUnknown` honestly (the same answer `Map[K,V]` already gets).

`~` also turned out to be two-sided. The compiler's own words: `The labels f~
are required by this function` (declaration) and `This function has no parameter
with label x~` (call).

### Six fixes, each costed

| Fix | Shape | Corpus volume |
|---|---|---|
| `&T` | `Ref[T]` annotation | 31 sites / 13 files |
| `~` | `label~ : T` / `x~` | 594 files |
| `fn[T]` | type parameters | 1563 sites / 266 files |
| `b"..."` | byte-string literal | 878 sites / 134 files |
| `{ ..base }` | struct update | 370 sites / 88 files |
| `.m(...)` | leading-dot continuation | 1124 lines / 131 files |

Files understood, fix by fix: 193 →(`&`)195 →(`~`)313 →(`fn[T]`)342 →(`{..}`)373 →(`.`)389.

### Three "read it and dropped it", not three rules

`b"..."`, `{ ..base }` and the leading-dot chain would each MANUFACTURE a new
false positive if the fix simply ate the tokens: the arguments inside a chain or
a spread are ordinary expressions, and dropping them reports a parameter that is
used only inside one as unused. So all three preserve the reads:

- the spread base is pushed under an **empty field name** — `walk`, `infer` and
  `interp` all destructure as `let (_, v) = f` and only ever traverse the value,
  so the empty name is invisible to them while the expression stays alive and
  `self` is still seen used;
- the leading-dot chain reuses the **real postfix builder** (`parse_postfix` split
  into a `parse_postfix_from`), so segments become `EMethodCall`s whose arguments
  are naturally in the tree.

### One honest entry: `b"..."` bought no readable files

The parsed count did not move at all (342 → 342). In moui `b"` is never a file's
*first* error — something earlier always blocks first. It is a real lexer defect
(mutation-verified: without it, `undefined variable 'b'` plus `expected ')'`),
but on this corpus it shows no benefit. Kept, and booked as such.

### The mutation script caught the script's own bug

Twelve mutations, eleven killed. The twelfth (the chain rewind) is deliberately
marked SURVIVED: removing `self.p = save` leaves the cursor past the separators,
but the enclosing statement loop calls `skip_seps` anyway, so the result is
identical. That line is **defensive**, and no test or corpus line distinguishes
it. It stays (the loop is correct on its own terms rather than because a caller
tidies up), but it is not pretended to be covered.

More worth recording: the script's own error. The first version detected
COMPILE-ERR by grepping for `Parse error`, and matched its own test **named**
"0418: &T in a parameter type is not a parse error" — reporting a mutation that
killed 2 tests as "build broke; not evidence". It now keys off whether a
`Total tests:` line exists at all. A fragile detector that hides a working gate
is worse than none: it would have pushed a real fix out of the release.

The `Buffer` gate was also written wrong first: it mentioned `Buffer` only in a
type annotation, and the `.mbt` frontend does not report unknown type names at
all — so the test was permanently green and mutation M12 survived it. The real
corpus shape is `Buffer(size_hint=12)`, a **constructor call**. Rewritten to the
corpus shape, it kills.

### Differential

| Corpus | 0.4.17 | 0.4.18 |
|---|---|---|
| `riantr/moonbit_labeler` 0.2.13 | parsed 18 / actionable 3 | **parsed 22 / actionable 3** |
| `riantr/moonbit_image` 0.3.7 | parsed 1 / actionable 0 | **parsed 1 / actionable 0 (byte-identical)** |
| `moonbit-community/proton` 0.3.4 | — | parsed 70 / actionable 45 |
| `moonbit-community/proton_contract` 0.3.4 | — | parsed 3 / actionable 1 |
| `moonbitlang/async` 0.22.4 | — | parsed 196 / actionable 30 |
| `wzzc-dev/moui` 0.1.12 | parsed 193 / actionable 588 | **parsed 389 / actionable 6** |

labeler's unreliable fell 612 → 360 and withheld 179 → 146 with actionable
unchanged at 3 — **more readable, no new verdicts**. moonbit_image is identical
on all six metrics.

Self-scan: 54/54 files understood, `actionable=0`, `unreliable=0`, `withheld=0`.

(A real problem surfaced here too: after adding `TTilde` the self-scan reported
2 × `undefined name 'TTilde'`. Not a code bug — `src/lexer/pkg.generated.mbti` is
a **git-tracked generated file** that did not follow, and neither `moon update`
nor `moon doc` rewrites it. After adding the variant by hand the self-scan
returns to 0.)

### Still unfixed (all parser; deliberately unchanged in behavior)

- A leading `is` expression (an `f(x)` followed by `is Some(_)` on the next line)
  is read as the bare name `is`, giving `undefined name 'is'`; `if x is Some(true)`
  binds the literal `true`, giving `local variable 'true'`. Three actionable in
  total, around `core/view_node_test.mbt`.
- The untyped `self` in `impl ... with fn layout(self, context)` is reported
  undefined — one finding.
- ~~After the three parser fixes 219 files are still not read whole; the dominant
  cause remains `unexpected token`.~~ **Superseded — measured, 0.4.30.** That
  bullet could not be acted on, because `unexpected token` named nothing: it was
  the catch-all arm of `parse_atom` with no token in the message, and the scanner
  tallies unreadable files *by reason message*, so 110 of wzzc-dev/moui 0.1.12's
  122 unreadable files were one anonymous row. `tok_desc` now names the token
  (exhaustively, all 46 `Tok` variants) and the same run became a 13-row
  distribution with every other SUMMARY number byte-identical.
- **`a..<=b`, the INCLUSIVE range.** The lexer carried a comment saying "`..=` is
  not modelled: it was not measured in the blocked corpus this token was added
  for". True when written; stale by the time anyone read it again, and it cost 4
  files of moui. Measured against the toolchain, one form per package with a
  broken canary beside each: `0..n` is **REJECTED** — "Missing `=` after `..` in
  range expression. Hint: use `a..<=b` for inclusive range or `a..<b` for
  exclusive" — `0..<=n` is accepted and `0..=<n` is rejected. So the inclusive
  form is `..<=`, and a bare `..` staying two TDots is **correct** rather than an
  omission. The four-character test has to run **before** the three-character one:
  the other order lexes `0..<=n` as `..<` followed by `=n`, which is exactly the
  bare-`..`-then-`=` shape the toolchain rejects.
  It is a **separate token** rather than another `TRange`: `walk`, `types::infer`
  and `interp` all treat `ERange(a, b)` the same, reading both operands and
  nothing else, so **none of them models inclusivity**. The inclusive end is
  therefore read and NOT analysed, and says so — otherwise `a..<=b` and `a..<b`
  are the same tree, and iterating n times versus n+1 times is not a difference
  to drop without saying it out loud.
- The nine largest classes behind that distribution were then fixed, in order — the
  `?` optional-argument shorthand `f(x?)`, a lambda used as a parameter's default
  value, a method chain continuing on the next line, a `match` whose subject starts
  on the following line, an **arrow lambda in expression position**, the
  **inclusive range**, the **qualified `is Type::Ctor` constructor**,
  **`(expr : Type)` ascription inside parentheses**, and **`value[:]` empty slice
  bounds**.
  **486/608 (79.9%) → 590/608 (97.0%)**, `unreliable` 1696 → 246, `withheld` 238 → 2.
- **`is Type::Ctor`: the ranking was wrong again, and in a new way.** The backlog
  called it "`is` patterns in *expression position*", which reads as "`parse_is` is
  never reached". It is reached, and has been at the right precedence tier for
  several releases. What is missing is *inside* `parse_is_pattern`: the lexer has
  **no** `TColonColon`, `::` is **two** `TColon` tokens, and the pattern reader
  bumped the constructor name and returned without consuming them. The surviving
  `:` walked back through `parse_cmp` into `parse_atom`'s catch-all — which is why
  the scanner's reason string reads ``unexpected token `:` `` on a line whose only
  `:` is a path marker. **That is the fourth time a reason string has been the wrong
  thing to rank by**, and the fourth time `blockers.ps1` — which joins each reason
  back to its blocking *source line* — gave the opposite answer. moui gained
  exactly the 5 files the re-rank named, no more; proton's `parsed` and `actionable`
  did not move, and its `unreliable` went 950 → 927.
- **This round overturned my own ranking twice, which is worth recording.** The first
  four classes were ranked by the scanner's *reason wording* (`unexpected token ':'`,
  `expected ')'`), and I read those rows as `is` patterns and function types. Joining
  them back to the actual source lines showed the largest class was neither: it was
  **arrow lambdas** — `(a, b) => …`, `(_n : T) => …` — unreadable in a `let`
  right-hand side and as a **positional** call argument.
  The cause is that three sites each handled part of it: `at_arrow_lambda` (bare
  `x =>` only) on the positional path, `at_lambda_head` (every spelling) only after a
  named `name =`, and nothing at all in `parse_expr`. So `g(a => a)` parsed and
  `g((a) => a)` and `let h = (a, b) => a + b` did not. **A reason string is not a
  reason.**
- The same branch surfaced two things that were not its own doing:
  1. **A comprehension's `=>` is spelled exactly like a lambda's.** Three call sites
     (the iterable, the guard, the body) now use `parse_or`; the first version missed
     the iterable and five comprehension tests went red immediately.
  2. **`at_lambda_head` had a lookahead that could cross the file.** It treats `::`
     as the colon of a parameter's type annotation, then scans to the next `=` — and
     `=>` is `TAssign` + `TGt`. So a `T::{}` followed, tens of lines later, by any
     `=>` was read as one enormous lambda head. **The self-scan found this, not the
     tests**: `src/core/core.mbt` and `src/lexer/lexer.mbt` dropped from 71/71 to
     69/71 while all 551 tests stayed green, because no test had a `::` expression
     and a `=>` in the same file. The regression test is therefore written as a PAIR.
- With the lookahead bounded, async's `actionable` goes 13 → 14 and proton's 54 → 61.
  **These 8 are not new defects — they are what the blind scan was hiding**: 4x
  `undefined name 'noraise'` (proton's `fn f() -> T noraise {`), 3x
  `no visible binding for 'InvalidSetting'` and 1x `'Waiting'` (the latter four are
  the standing cross-file suberror limitation). A/B measured: removing the
  doubled-colon guard alone does NOT bring them back (the bounds stop the scan
  first), removing the bounds alone does NOT either (the guard stops it first), and
  removing both reproduces the original `PARSED 0/1`. **A lookahead wide enough to
  eat a `=>` sixty lines away is not a reading worth keeping to buy that quiet.**
- `defer` fixed a class of FALSE POSITIVE rather than an unreadable file. Without the
  arm, `defer` was read as an ordinary identifier and reported
  `undefined name 'defer'` — a claim about the *analyzer*, on code `moon check`
  accepts with zero errors. async 0.22.4 **18 → 13**, proton 0.3.4 **55 → 54**, also
  A/B measured (arm switched off, same two corpora rescanned: **7 rows of
  `undefined name 'defer'` disappeared**, 5 in async and 2 in proton including
  `command/command.mbt:145`, with **zero** new findings introduced).
- proton went 55 → 56 → 54 → 61 across the changes. The `match` fix made one more file
  readable, which *exposed* more instances of this false positive. **Reading more
  files raising the false-positive count before lowering it is the normal shape of
  this metric.**
- **27** remain on moui. After `is Type::Ctor` landed, `blockers.ps1` was re-run and
  the order came out: `(expr : Type)` ascription in parens **6 files** (first),
  `value[:]` empty slice bounds **4**, `async fn(…)` in argument position **3**, the
  `fn f() -> T = "js" "sym"` FFI declaration form **2**, plus 5 singletons. The entry
  I had ranked first last round (`is`, then recorded as 4 files) was really 5, and
  the one I had third (`(expr : Type)`, recorded as 3) was really 6 — **the list had
  been ranked by the old reading all along.**
- `name?=value` is **settled: not a gap.** Both `?=` and `~=` come back MOON-BAD, so
  the toolchain itself rejects that call-argument form. Adding support for a spelling
  `moon check` will not accept would be the wrong move; it is recorded as a non-gap.
- **The same round produced a gap with 48 sites that blocks exactly ONE file, and
  that is the part worth keeping.** `is @pkg.Type::Ctor` — a package-qualified
  constructor — does not parse at all: the pattern head begins with `@`, `peek_name()`
  only accepts `TName`, so the reader returns having consumed nothing. 48 sites across
  the corpora, 32 of them in moui across 16 files. Scanning each of those 16 files
  **alone** (`_verify/pkg_head_impact.ps1`) gives `parsed=1/1` for fifteen of them and
  `parsed=0/1` for exactly one, `backend/macos/macos_services.mbt` — the other fifteen
  keep the site inside a `test` block, which is skipped whole. **Sites are not
  files**; ranking this at 32 would have put a one-file fix ahead of a six-file one.
  More worth recording: it is **invisible to the ranking tool too**. Cross-referencing
  "files containing an `@pkg` is-head" against `blockers.ps1`'s blocked list gives
  OVERLAP **0**, so the gap looks free — because `macos_services.mbt` is one of the
  four blocked files that print **no `PARTIAL` line at all**, having zero findings
  before its boundary. `blockers.ps1` says in its own header that its list is a
  lower bound, and this landed precisely outside it. ⇒ **A lower bound that agrees
  with "no problem" is not evidence of no problem**; cross-referencing two lists only
  tells you about the part both of them can see. Pinned as a KNOWN LIMIT with a
  control that drops the `@sqlite3.` prefix, in `parser_0436_test.mbt`.
- **`(expr : Type)` ascription in parentheses.** The grouping branch of `parse_atom`'s
  `TLParen` arm parsed the inner expression and then demanded `)`, which is where all
  six blocked files died — `expected ')'`, on a line whose `:` is a type marker and not
  a typo. The scope was settled by the toolchain rather than by convenience: four
  forms, one package each, canary beside every one.

  | form | moon | |
  |---|---|---|
  | `('0' : Int)` | **MOON-OK** | the only legal form, the one implemented |
  | `let y = 1 : Int` | MOON-BAD | no parentheses: rejected |
  | `(1 : Int, 2)` | MOON-BAD | ascription on a tuple element: rejected |
  | `(s : Int)` where `s : String` | MOON-BAD | so: an **assertion**, not a coercion |

  The last row is why there is **no subset-exclusion notice**, and it is the mirror of
  0.4.30's `..<=`. That one discards a value too and does get a notice, because an
  inclusive end turns n iterations into n+1. An ascription changes nothing at runtime
  — the compiler has already checked the type — so announcing a subset exclusion there
  would report a loss that does not happen. Gate 0437's M3 invents exactly that
  notice, and it is killed by a **control** (comparing the two spellings' report
  counts) rather than by a positive test.
- **The first UNDER-delivery of the round, worth its own line.** Ascription held
  **6 files** in the blocked list and delivered **+2**. The other four fail **earlier**,
  on something else, so fixing the ascription was never going to reach them — which is
  what "`blockers.ps1` ranks by *first* error" means. Three increments running, three
  times the list count and the delivered count disagree (`is` +5 against +5, `..<=`
  +5 against +4, ascription +2 against +6). ⇒ **A row count in `blockers.ps1` is not a
  forecast**; ranking by it is a heuristic, not a measurement. Delivered: `is` +5,
  `..<=` +5, ascription +2 — which does *not* preserve the order the lists gave.
  moui's `unreliable` 406 → 335, `withheld` 51 → 34, `notices` 3999 → 4050 (the right
  direction: a file that parses produces subset-exclusion notices, one that stops early
  cannot). The other five corpora are **byte-identical**. **25** blocked files remain.
- **`value[:]` — the largest jump of the round, and the first one that COST
  something.** `parse_postfix_from`'s bracket branch called `parse_expr()` for the
  START bound and only then asked `at(TColon)`, so a `:` sitting directly after `[`
  went to the expression parser and the file died with ``unexpected token `:` `` —
  the reason string on 8 of the blocked files, and on every one of those the `:` is a
  bound separator. The comment there said an open `[:n]` "is not in the corpus and
  reports honestly"; `chars[:index]` made that stale, and "reports honestly" was
  disguising a blocker. The missing bound becomes `EBigInt`, the same opaque
  placeholder the open END already used, because `const_eval` must not fold a bound
  it never read.
  moui **583 → 590 (+7, the round's largest)**, `unreliable` 335 → 246,
  `withheld` 34 → **2**, blocked files 25 → 18; proton 101 → 103, async 226 → 227.
- **But moui's `actionable` went 0 → 1 and proton's 61 → 63 — the first time this
  cycle that reading MORE files has raised an actionable anywhere.** Not a
  regression, and not free either, so the whole accounting is here rather than a
  claim of "no new defects":

  | corpus | new finding | recorded limitation |
  |---|---|---|
  | moui | `macos_native_ime.mbt:437` `parameter 'prefix' may not be used` | `prefix` IS used, at line **442**, inside a `catch { }` body; the `catch` arm consumes its block with `skip_braces`, so a read that happens only there is invisible (KNOWN LIMIT, pinned at `parser_0432_test.mbt:155`) |
  | proton | `app_control.mbt:5` `undefined name 'noraise'` | `parse_raise_effect` handles `!` and `raise E` but not `noraise` |
  | proton | `updater/hex.mbt:22,45` `no visible binding for 'MalformedSignature'` ×2 | a suberror variant used in a different file — the per-file `enum_ctors` limitation |

  All three are **pre-existing limitations of this analyzer** on code `moon check`
  accepts, and none is caused by the slice change, which only made those files
  readable. It is the shape this README described long ago: reading more files
  raises false positives before lowering them. Even so, moui's `actionable` has left
  0 for the first time, and that number IS the standing objective's own metric — so
  the pin moves up with the reason written down rather than quietly, and fixing the
  `catch`-body limitation is the way to move it back. That makes it the cheapest
  thing on the board: the finding is already located and the defect is already
  pinned as a test.
- `_verify/blockers.ps1` ranks *files that cannot be read*; `_verify/backlog.ps1`
  ranks *subset-exclusion notices*. They answer different questions and the
  conflation was the reason this bullet sat unfixed for fourteen releases: only
  the first moves the `parsed=` number.

## 0.4.17 — 11 → 9: one root cause was "0.4.16 wrote the probe wrong", the other "it read the answer and threw it away"

0.4.16 left 11. This release went back to the `Array::make` finding that 0.4.16
declared **unobservable** and therefore reverted. The conclusion was that the
unobservability came from a broken probe, not from the rule being wrong.

### `Array::make`: the probe never called the function

The behavioral lens analyzes a function body only when the body is **reached**
from a top-level statement. `rasterizer.mbt` calls `PixelBuffer::new` at line
**1378**; every 0.4.16 probe copied the definition and not that call. "Changing
the rule made no difference" was therefore guaranteed — it never ran.

With the call restored the finding reproduces, and a **second** fact turned up,
which overturns how it was read the first time:

| Probe | Result |
|---|---|
| top-level call present, the real line | reports `Byte::default` |
| top-level call removed | completely silent |
| `Array::make` called alone | **reported** |
| `Byte::default` called alone | **reported** |
| outer also missing + inner `Byte::default` | **only the inner is reported** |

The last row is the point: **a call that reports returns `ABottom`, and the
enclosing call is then never visited**. A nested chain therefore reports only
its innermost unknown name. Reading "adding `Byte::default` exposed
`Array::make` beside it" as whack-a-mole with no termination was wrong — that
was a **mask lifting**, not an endless list, and the family ends once the
callees are known.

### Why a table and not a rule

The rule version is "a call qualified on a builtin type is a builtin method,
stay quiet". A control settles it:

| Spelling | Result |
|---|---|
| `Array::make(4, 0)` | silent (the name is in the table) |
| `Array::mkae(4, 0)` | **reported** (the name is not) |

The rule silences both. So `src/core/builtin_methods.mbt` is a **generated
table**: 656 names, 642 read out of the toolchain's own
`moonbitlang/core/**/pkg.generated.mbti`, and 14 compiler builtins
(`Array::make`, `Map::new`, `StringBuilder::new`, …) that **no interface
declares**, each settled with `moon check` — one probe file calling all of them
bare, next to an impossible control name, and the toolchain flagged only the
control.

The generator ships with the repository at `tools/gen_builtin_methods.ps1` and
runs `moon fmt` itself. It has to be in the repository rather than a scratch
directory: `builtin_methods.mbt` says "do not edit by hand", and a generated
table whose generator is not committed rots silently — the next MoonBit adds
methods, nobody regenerates, and the analyzer goes back to reporting real
builtin calls as undefined. The table joins the ambient list in `builtins.mbt`, whose header has
always said that every use of that list **can only cost a missed report and
never invent a false alarm** — which is why it can be data.

### A 0.4.16 conclusion, falsified

The 0.4.16 test claimed "an unresolvable qualified call is silent — the mirror
image of the over-reporting". **False.** Its fixture was
`fn f() -> Int { Nope::also_missing() }` and `f` was **never called** — the same
probe defect as `Array::make`. Add `let top = f()` and the very same name is
reported.

Two silences stack and look like one: the behavioral lens needs the body
reached, and the type lens does not treat a `::` name as a type reference at
all. The test now asserts what is actually true.

### `Select`: an enum variant in a sibling file

`canvas_view_test.mbt:4917`:

```moonbit
fn every_mode() -> Array[Mode] {
  [Select, Rect, Polygon, Keypoint, EditBinding]
}
```

`Mode` and all five variants live in `app_moui/app.mbt:23`, the same package
directory. `collect_declared_names` collects only the names after a **top-level**
keyword, and an enum variant is brace-declared, so the depth-0 rule skipped it.
This is the cross-file twin of the in-file unit-variant gap 0.4.15 closed with a
path-tail fallback: `Mode::Select` goes through it, bare `[Select, ...]` does
not.

The fix enters the `enum` body — but a **payload type is not a variant**, or
`Conv2d(Params)` would make `Params` package-visible and silence a real finding
elsewhere. So the rule is: starts a line (or follows `{` / `,` / `|`) **and is
not inside parentheses**.

(Mettled along the way: the space-separated one-liner `enum E { A B }` is a
**parse error** — `moon check` says `expect ; or }`. The test was first written
assuming it legal, went red, and the answer came from the toolchain rather than
from a guess at the grammar.)

### The differential: 2 of 933 files changed verdict

| Corpus | 0.4.16 | 0.4.17 |
|---|---|---|
| `riantr/snn_mbt` 0.155.0 | 6 | **6** (all true positives, untouched) |
| `riantr/moonbit_doubleML` 0.139.0 | 0 | **0** |
| `riantr/moonbit_labeler` 0.2.13 | 5 | **3** |
| `riantr/moonbit_image` 0.3.7 | 0 | **0** |
| `riantr/pyroduct` 0.1.29 | 0 | **0** |
| Total | 11 | **9** |

File by file, only `rasterizer.mbt` and `canvas_view_test.mbt` changed verdict,
each losing **exactly one** actionable finding, with their notice counts (1 /
175) **unchanged**. The other 931 files are byte-identical.

The 3 left in labeler are `@core.SurfaceMetrics::new` ×1 and `@core.Size::new`
×2 — the `--extern-iface-dir .repos` invocation class 0.4.16 already settled.

Tests js 286 / wasm 358 / wasm-gc 286. Seven mutations, all killed. Two of them
test the SHAPE rather than the value: M3 puts a name that does not exist
(`Array::mkae`) into the table and the negative control has to go red; M4
installs 0.4.16's **rule** in place of the table and 8 tests go red — "a table
beats a rule" is measured, not chosen for style.

## 0.4.16 — 19 → 8, six of them TRUE positives: acknowledge "correct" first, then fix the rest

0.4.15 left 19 findings. This cycle did the thing the previous one skipped:
**adjudicating which ones are real.**

Six are **true positives** — the analyzer was right and the code has a problem:

| Site | Finding | Evidence |
|---|---|---|
| `neuron_identity.mbt` | parameter `dt` is never read | read the source; `dt` appears nowhere in the body |
| `dsac.mbt` ×2 + 3 × `examples/*/main.mbt` | `for a in 0..<n` binder `a`/`s` never read | same; probed that `moon check` warns on an unread for-binder too |

Three more are **not defects at all**: labeler's `@core.SurfaceMetrics::new` and
friends. The analyzer printed the reason itself — `FETCH ... pass
--extern-iface-dir .repos to index their interface names`. Rescanning with that
flag takes labeler from 5 findings to 2. **Those three were never a bug; they
were a usage mistake.**

The 9 that were genuinely fixed share one shape: **the information had already
been read, and was then discarded or never used.**

| Cause | Count | Site |
|---|---|---|
| a cross-package `const` typed as a FUNCTION | 4 | `IfaceSymTab.values`'s `Bool` was written `true` and read by nobody |
| a braced `suberror` body parsed as expressions | 4 | always routed to the "skip to end of line" path |
| `Byte::default` missing from the builtin list | 1 | — |

### Cross-package const: `3.0F * hz` reported as `'float' and 'fn hz'`

```moonbit
// snn_mbt/istdp.mbt
r: 3.0F * hz,   // hz is a `const hz : Float` from @snn_kw
```

The `.mbti` reader **already told** `const` from `fn` — it matches a different
prefix for each — and then threw the difference away, because both branches
produced a bare name. The `Bool` in `Map[String, Bool]` was written `true` and
never read. It is now `is_const`, and `merge` / `union` carry it.

The counter-test is mandatory: a cross-package **function** must still type as
`TUnknownFn`. Demoting it to `TUnknown` too would let the call handler check an
invented parameter count.

### Braced suberror

`suberror` has two shapes: `suberror Timeout of String` (one line) and
`pub suberror DecodeError { ... }` (braced). Both were routed to the line
skipper, so the braced shape stopped at the newline and the remaining `{ ... }`
was parsed as an expression block — every payload type inside it became an
undefined name, `String` four times over in `moonbit_image/types.mbt`.

The split now follows what actually follows the keyword, with the lookahead
bounded at 8 tokens (a `suberror X of T` header is never longer), so a later
declaration's brace cannot be mistaken for this one's. The counter-test: an
unbraced suberror must still parse, and the function declared AFTER it must
still exist.

### A finding in the opposite direction: this analyzer UNDER-reports

`Nope::also_missing()` — a qualified call whose callee cannot be resolved — is
reported **not at all**. That is not new; it is the mirror image of the
over-reporting 0.4.14–0.4.16 spent three releases removing:

> Qualified names were once OVER-reported (`Layer::ReLU`, `fn hz`); fixing that
> left them UNDER-reported.

I wrote this up as a test asserting the CURRENT behaviour, labelled KNOWN GAP.
Asserting a finding that does not exist yet would turn every release red for a
problem nobody has scoped. Moving in the right direction means first telling a
method receiver apart from a package alias, which this cycle does not do.

### Results

| Corpus | 0.4.13 | 0.4.14 | 0.4.15 | 0.4.16 |
|---|---|---|---|---|
| `snn_mbt` | 33 | 19 | 9 | **6** (all true) |
| `moonbit_doubleML` | 28 | 3 | 1 | **0** |
| `moonbit_labeler` | 6 | 5 | 5 | **5** (2 with `--extern-iface-dir`) |
| `moonbit_image` | 4 | 4 | 4 | **0** |
| `pyroduct` | 0 | 0 | 0 | **0** |
| Total | 71 | 31 | 19 | **11** |

Of the 11 left, six are true positives, three are usage, and two are in labeler
(one a `Byte::default`-like builtin, one hidden behind stdout truncation).

Tests: js 270 / wasm 342 / wasm-gc 270 (8 new). All four mutations killed,
restore verified byte-identical by SHA256; self-scan 52/52, actionable=0.

## 0.4.15 — 12 of the remaining 30: three causes, one of which nearly muted a whole rule

0.4.14 took the four corpora from 71 actionable findings down to 31. **One of
those 31 was a true positive** — `neuron_identity.mbt`'s `dt` parameter really
is never read, and the compiler warns about it too. That is the first genuine
one in this whole corpus set. The other 30 were triaged and three causes account
for 12 of them.

| Cause | Count | Evidence |
|---|---|---|
| an `extern "C"` parameter reported unused | 6 | probe: extern is silent, a normal fn beside it warns |
| `Bool == Bool` reported as unsupported operands | 2 | probe: 0 errors, 0 warnings |
| a UNIT (payload-less) enum variant unread | 4 | probe: 0 errors; the payload variant beside it already worked |

### Unit variants: payload resolves, unit does not, in the same file

```moonbit
enum Layer {
  Conv2d(Conv2dParam)   // resolves
  ReLU                 // reported undefined
}
```

This is not "the enum was not harvested". The harvest does collect both names —
but it stores the BARE name (`ReLU`), while the reference is the whole PATH
(`Layer::ReLU`). `Layer::Conv2d(p)` is a CALL, and the call path has its own
fallback; `Layer::ReLU` is a bare reference and does not.

The fix gives a qualified path a tail fallback (`@core.path_tail`), taken ONLY
after the whole path has already failed to resolve — so it can never turn a
resolvable path into an unresolved one, only rescue a path whose tail names
something real, which is exactly what a unit variant is.

The counter-test that keeps it honest: `Colour::Purple`, never declared, must
still be reported. Otherwise every mistyped enum path in every codebase goes
silent.

### "The body is empty" is NOT a usable proxy for extern

The tempting shortcut is that an extern function has no body, so "empty body ⇒
don't audit its parameters" would do. The probe killed it:

| Source | `moon check` |
|---|---|
| `extern "C" fn expf(x : Float) -> Float = "expf"` | silent |
| `fn p7(z : Float) -> Float { }` | **warns** |
| `fn p6(y : Float) -> Float { 1.0 }` | **warns** |

So the parser must record extern names explicitly (`ParseResult.extern_fns`),
following the same precedent as `enum_ctors`.

### Results

| Corpus | 0.4.13 | 0.4.14 | 0.4.15 |
|---|---|---|---|
| `snn_mbt` | 33 | 19 | **9** |
| `moonbit_doubleML` | 28 | 3 | **1** |
| `moonbit_labeler` | 6 | 5 | 5 |
| `moonbit_image` | 4 | 4 | 4 |
| `pyroduct` | 0 | 0 | **0** |
| Total | 71 | 31 | **19** |

`snn_mbt` lost 10 and `doubleML` lost 2 — exactly the per-cause counts.
`labeler` and `moonbit_image` did not move, because their causes are different
ones (cross-package constructors like `@core.X::new`, a missing builtin like
`Byte::default`, and `suberror` bodies being re-scanned).

Tests: js 263 / wasm 335 / wasm-gc 263 (7 new). All five mutations killed,
restore verified byte-identical by SHA256; self-scan 51/51, actionable=0.

### The harness's third self-inflicted bug

A mutation's replacement was written as PowerShell's `$true`, which is not
MoonBit syntax. Two mutations therefore failed to COMPILE, and the script
reported them as `COMPILE-ERR` — which looks just like "the suite caught it",
while it had caught nothing. **A mutation that cannot compile and a mutation
that succeeded in killing something must never be reported the same way.**

## 0.4.14 — pyroduct's zero was not "correct": four other corpora, three real defects plus one silent one

0.4.13 drove pyroduct's actionable count to 0, but that was pyroduct happening not
to exercise the analyzer, not the analyzer being right. Pointing the same binary at
four other published modules (`snn_mbt` / `moonbit_doubleML` / `moonbit_labeler` /
`moonbit_image`, 933 files) produced **71 actionable findings** immediately.

| Cause | Count | Evidence |
|---|---|---|
| `F`-suffixed float literals `0.0F` unmodelled → `undefined name 'F'` | 28 | valid per `moon run`; `7F` is the syntax error |
| `/` typed as float division → `cannot assign 'float' into '[int]'` | 14 | `7 / 2` is `3`, **not** 3.5 |
| exponent notation `1.0e-12` unlexed → `undefined name 'e'` | 14 | valid per `moon run` |
| `suberror` bodies re-scanned → `undefined variable 'String'` | 4 | the same line already reports ParseError |

All 68 adjudicated findings are false positives. **Zero true positives.**

### A defect that produces no finding at all

While fixing the above, a probe turned up something worse than any of them:

```
1.5 -> 1 | 0.25 -> 0 | 3.14159 -> 3
```

**Every float literal was losing its fractional part.** In `lexer.mbt`, `int_part`
was captured before the fraction was consumed, so the later
`slice(start, int_part)` cut the token back to its integer part.

It stayed invisible because the existing tests asserted only that the token *kind*
was `float` — which a truncated value satisfies perfectly. **A defect that emits no
finding leaves the analyzer silently wrong about every float it ever reads.** The
new tests therefore read the VALUE and the TOKEN COUNT.

### One fix that was measured, and then withdrawn

The constant folding and result type of `/` in `walk.mbt` / `interp.mbt` are also
wrong as MoonBit describes them (`OpDiv => None`, `AType("float")`). After fixing
all three:

- three of the five mutations **survived** (reverting them left the suite green);
- a differential scan over 933 files produced **byte-identical report streams**.

The constant-evaluation layer simply does not reach any emitted finding for a
division today. Under this project's rule — unobservable branches do not ship —
**those three changes were reverted**, with the reasoning recorded in the comments
at both sites. Claiming a fix that cannot be demonstrated is worse than leaving a
known, currently-harmless formulation in place.

### Results

| Corpus | Files | Parsed | Actionable |
|---|---|---|---|
| `riantr/snn_mbt` 0.155.0 | 673 | 234 → **603** | 33 → **19** |
| `riantr/moonbit_doubleML` 0.139.0 | 205 | 145 → **165** | 28 → **3** |
| `riantr/moonbit_labeler` 0.2.13 | 37 | 16 → 18 | 6 → **5** |
| `riantr/moonbit_image` 0.3.7 | 18 | 1 | 4 |
| `riantr/pyroduct` 0.1.29 (no regression) | 119 | 103 → **104** | **0** |
| Total actionable | | | 71 → **31** |

Tests: js 256 / wasm 328 / wasm-gc 256 (16 new). All five mutations killed, and
after each restore the file is verified byte-identical to before the run.

### Two self-inflicted bugs the harness caught

The verification script itself bit twice during this cycle:

1. A bare `Get-Content -Raw` decodes UTF-8 as GBK on a Chinese-locale Windows,
   rewriting `—` as `鈥?` **and eating the newline after it**, merging two comment
   lines. Reading by bytes and proving the restore with SHA256 fixed it.
2. In the differential script `"$v_"` parses as a variable *named* `v_` (empty), so
   both variants were written to the same file and the second overwrote the first.
   "Variant A vs variant B" had become a file compared against itself, reporting
   "identical". Now `${v_}`, and the comparison asserts both files exist first —
   two failed reads had once been scored as "same".

Criterion: **before comparing two results, prove both results exist.**

## 0.4.49 — the security deck's fourth chapter, given a family; and its other three chapters, counted

**WHAT THIS RELEASE IS.** The third NJU lecture deck, `13_Security.pdf` (*Static Analysis for
Security*, Tian Tan, Nanjing University, 86 pages), is read against this tree cell by cell. Four
chapters: information flow security, confidentiality and integrity, explicit flows and covert
channels, and taint analysis. Three increments close it, and they are three different kinds of
thing.

| increment | what it is | does it reach a user's report? |
|---|---|---|
| 0586 | the taint layer — the deck's fourth chapter, on the pointer analysis this tree already has | no — a library-level measurement |
| 0587 | the family `MSA-018 TaintFlow` — the deck's triples, as a report | **yes** |
| 0588 | the deck's other three chapters: counted, not described | no — but it pins the boundaries |
| 0589 | the installer ran twice — fixed, and pinned | no — the gate grows a check |

### THE TAINT ANALYSIS IS BUILT ON THE POINTER ANALYSIS THIS TREE ALREADY HAS

The deck's p.70 decides the shape: **"Taint and Pointer Analysis, Together"**. So there is no
second pointer analysis here — the seed is **one extra object per source call site**, and the
deck's own four rules (p.75: New, Assign, Store, Load) are the rules this tree already
implements, **in one place**, and they are **called** rather than copied.

The deck's own example is reproduced exactly:

    deck p.84   TaintFlows: { <3,7,0> }    ours   flow <3, 7, 0>

### THOSE FLOWS NOW HAVE A FAMILY: `MSA-018`, `TaintFlow`, severity Error

The roster's **eighteenth**, and the first family in this tree whose claim is about a **flow**
rather than about a place. It sits **at the sink**, because the sink call is what the reader has
to look at, and the source is named too:

    the sensitive argument 0 of 'log' may receive tainted data from 'get_password'

The sources and the sinks are **parameters**, not a built-in list: `--taint-source <fn>` names a
function whose result is tainted data, `--taint-sink <fn>:<idx>` names a sink and the index of
its sensitive argument — `log:0` is the deck's own `<log(String), 0>`. A malformed sink is
**refused** rather than dropped, because a dropped sink would scan the program and report
nothing, which looks exactly like a clean program.

### AND THE DECK'S OWN CHAPTER-2 EXAMPLE IS NOT REPORTED — MEASURED

The deck's integrity slide (p.40) carries the shape its whole chapter is about, and p.41 names
it: **"Injection errors (#1 cause of vulnerabilities in 2013-2019)"**. Three rows, and the third
is the control:

| the deck's program | reported |
|---|---|
| `cmd = "..." + x;` — concatenation | **no** |
| `cmd = "..." \{x};` — interpolation | **no** |
| the derived value removed | **yes** |

So the zero says the **derived value** is what the analysis does not follow, and the reason is
the pointer analysis's own expression model: a concatenation allocates a **new** string and an
interpolated string carries a **reference** rather than an object, so the tainted datum never
enters the derived variable's points-to set. The deck's own rule table (p.75) has four rules and
none of them is a rule for a derived value. The shape is not theoretical: **827** sites over the
seven pinned corpora carry a call's result into a string — **314** concatenations and **513**
interpolations.

**The rule that would close it is named, and not made.** It is *"a value derived from a tainted
datum carries the taint"*, and it belongs to the taint layer rather than to the pointer analysis
— which would make the taint analysis one rule **wider** than the deck's four, and would change
what this tool claims. It is written down rather than done.

### THE OTHER THREE CHAPTERS ARE COUNTED, NOT DESCRIBED

Chapter 1's security levels are a **two-level** lattice here against the deck's **five** (p.28),
so the tree answers the deck's question for two of its five levels. Chapter 1's noninterference
is a **relational** property — a comparison over two runs — and every analysis in this tree is a
one-run may-analysis: a different **kind** of question, not a smaller one. Chapter 3's four
covert channels are out of scope **by the deck's own decision** (p.61-62).

### AND A DEFECT IN THE DOCUMENTATION PROCESS WAS FOUND AND PINNED

The installer that writes an increment's prose ran twice over the same file: one family's
boundary text carried its paragraph **twice**, and two chapters lost their `## ` heading and
rendered as body text. The first is fixed in place, the second is fixed, and section 9 of the
release gate now counts headings and repeated sentences — so a prose defect cannot sit in the
tree again without the gate saying so. The gate is shown to go red on both.

### MEASURED

Own-source files 244 → **249**, own-source aggregated notices 1,757 → **1,788** and the printed
half **did not move** (157), the eight-tree total 23,259 → **23,290** split 3,971 + 19,288 →
**3,971 + 19,319**, the family roster **17 → 18**, tests 1,625 → **1,652** on wasm and 1,483 →
**1,510** on js and wasm-gc. The seven pinned corpora **did not move**.

### PUBLISHED

0.4.49 is tagged at `2d30afb` on both remotes, CI's `gate` and `publish` are green on that
commit, the GitHub release is published, and the registry serves it with `latest_version =
0.4.49`.

    published 0.4.49  wasm 17002698...  706965 bytes  checksum 5c19e207...  2026-11-15T04:01:06Z

AND THE PUBLISHED BYTES ARE CLEAN. MEASURED with the published coordinates: the artifact the
registry serves scans its own shipped source at **248/248** files parsed, `actionable=0`, and
it requires exactly the 93 contracted host symbols with no `moonbitlang/async` dependency.

**AND THE PUBLISHED ARTIFACT ACTUALLY CHANGED THIS TIME.** MEASURED, byte for byte: 0.4.48 was
685218 bytes and 0.4.49 is **706965** — the artifact **GREW by 21747 bytes**, and 598761 of the
685218 bytes in the common prefix differ, because the wasm layout shifts when the code grows.
That is the opposite of 0.4.48's release, whose artifact differed by exactly one byte.

THE REASON IS THAT THE TAINT LAYER IS REACHABLE FROM THE REPORT PIPELINE, which is the
difference between 0.4.48's four increments and these two, and it is measured by the non-test
call sites:

    src/flow/taint.mbt          non-test callers: src/pipeline/taintcheck.mbt
    src/pipeline/taintcheck.mbt  non-test callers: src/pipeline/pipeline.mbt,
                                               src/report/predicate.mbt

0.4.48's four new modules had NO non-test caller, so the published wasm — which is built
without the test files — did not carry them. These two DO have one, so the artifact carries
them, and it is bigger.

**AND THE PUBLISHED ARTIFACT FIRES THE NEW FAMILY**, measured at the published coordinate: with
`--taint-source readInput --taint-sink log:0` the published 0.4.49 reports

    12:3 - error: the sensitive argument 0 of 'log' may receive tainted data from
           'readInput' (TaintFlow) [structural, MSA-018, high]

and the SAME published artifact on the SAME program without the specification reports
`actionable=0`. The previous release refuses the question outright: the published 0.4.48
answers `ERROR unexpected extra argument: readInput`.

## 0.4.50 — the Datalog deck: an engine in the tree, the deck's own rules RUN, and a strata bug found by running them

**WHAT THIS RELEASE IS.** The fourth NJU lecture deck, `14_Datalog.pdf` (*Datalog-Based Program
Analysis*, Tian Tan, Nanjing University, 93 pages), is read against this tree cell by cell. Four
increments close it, and they are four different kinds of thing.

| increment | what it is | does it reach a user's report? |
|---|---|---|
| 0592 | the Datalog engine and the reader — the deck's language (p.18-59) | no — a library-level capability |
| 0593 | the deck's pointer rules, RUN and compared with `pta_run` | no — a measurement |
| 0594 | the deck's taint rules, RUN and compared with `taint_analyze` | no — and they found a bug |
| 0595 | the deck's first chapter, counted; its last two pages, checked | no — it pins the boundaries |

**NO NEW FINDING FAMILY.** The deck's rules are read and run, and the answer is compared with the
answer this tree already gives — it is a measurement of the deck's claim, not a second implementation
of it. The roster stays at eighteen families.

### THE DECK'S RULES ARE TEXT, AND THEY ROUND-TRIP

A rule built in code is the imperative form wearing a hat. A rule that is **text** can be read,
printed, and compared with the slide, and the round trip is pinned: what the reader parses is what
the printer writes back, byte for byte.

    deck p.70   VarPointsTo(x, o) <- New(x, o).
    ours        the same four lines, parsed, and printed back as the same four lines

AND THE ENGINE IS IN THE TREE, because p.92's third pro — "Benefit from off-the-shelf optimized
Datalog engines" — does not hold here, and it does not hold here for a reason that can be measured:
this tree has its own engine, and owning one cost it a bug.

### THE POINTER RULES AGREE WITH THE ANSWER THIS TREE ALREADY GIVES

The deck's four rules (p.70) are run over the deck's own program, and the points-to sets come out
identical to the ones `pta_run` gives on the same program:

    p -> {o1}   q -> {o1}   x -> {o3}   y -> {o4}      both readings

AND WHERE THEY DISAGREE, THE DISAGREEMENT IS NAMED, because the two relations do not mean the same
thing: the deck's `FieldPointsTo` holds the **pointers a field points at**, and `pta_run`'s field
cell holds the **values a field contains**. Both are right about their own relation, and the
comparison prints both answers rather than picking one.

### AND THE TAINT RULES FOUND A REAL BUG IN THIS ENGINE

This is the part that matters, because the increment was supposed to ADD a capability and it found
a DEFECT instead. The strata-ordering loop counted **predicates** against the number of **groups**
— two different things — so on a program with three IDB predicates in two strata it exited with the
second stratum **never evaluated**, and the `TaintFlow` rule was never run.

**THE SYMPTOM WAS INVISIBLE FROM THE ANSWER.** The program derived `VarPointsTo(s, t3)` — the
tainted datum *did* reach the sink's argument — and derived **no flow** from it. The relation was
right, the rule was right, the program was right; what was missing was a stratum. The only thing
that found it was running the deck's own rules.

AND THE FIX IS PINNED BY A ROW THAT IS **PROVEN TO FIRE**: the bug was reintroduced, the suite went
red on three rows, and the file was restored byte for byte.

### AND THE DECK'S FIRST CHAPTER IS COUNTED, NOT PARAPHRASED

The deck's first chapter (p.10-12) prints the imperative `Solve(main)` with a worklist and asks the
questions the imperative form leaves open. The list **grows** across the three pages, and by p.12 it
carries **five** bullets — the fifth, "How to connect PFG nodes and pointers?", is easy to miss, and
the first draft of the increment counted four.

**THE ANSWER IS NOT "the declarative form has no implementation details".** Measured against this
tool's own engine, the declarative form closes **four** of the deck's five questions and leaves
**one**: the points-to set's representation, which is exactly the deck's own "Hash set or bit
vector?". This engine stores tuples in a **hash set** of length-prefixed tuple keys — so the deck's
question is answered here by naming which of the deck's two options this tree takes, and the key's
injectivity is measured rather than asserted.

**AND "Cannot fully control performance" IS THE DECK'S OWN p.92 CONS LINE**, and this tree already
paid for it: the strata-ordering bug of 0594 is what the answer costs.

### THE MEASUREMENTS

### THE MEASUREMENTS

    the engine                 src/flow/datalog.mbt, datalog_parse.mbt
    the pointer reading        src/flow/datalog_pointer.mbt
    the taint reading          src/flow/datalog_taint.mbt
    the deck's first chapter   src/flow/datalog_deck.mbt

    the deck's rules, read     the pointer rules (p.70) and the taint rules (p.91)
                               round-trip verbatim: what the slide prints is what the
                               printer prints
    the pointer rules, run     p -> {o1}  q -> {o1}  x -> {o3}  y -> {o4} -- the SAME
                               four points-to sets `pta_run` gives on the deck's own
                               program
    the taint rules, run       TaintFlow(3, 7, 0) -- the triple the security deck's
                               p.84 prints, and the two readings AGREE
    the deck's five questions  FOUR closed, ONE open -- and the open one is the deck's
                               own "Hash set or bit vector?"
    the deck's p.92            three pros, two cons; one pro does NOT hold here
    the deck's p.93            three things, each naming the increment that did it

AND THE PINS THAT MOVED are this release's own source, and the seven corpora did not
move:

    own-source files         249 -> 258
    own-source notices     1,945 -> 2,013
    own-source printed       157 -> 157   (UNCHANGED)
    own-source aggregated 1,788 -> 1,856
    the eight-tree total   23,290 -> 23,358
    the eight-tree split     3,971 + 19,319 -> 3,971 + 19,387
    the test counts         1,652 -> 1,699 on wasm, 1,510 -> 1,557 on js and wasm-gc

### THE DECK IS COVERED

All three of p.93's three things are done, its five implementation questions are counted and
answered, and its three pros and two cons are checked against this tree's engine. The deck's
motivation prose and its worked examples are the language's own, and 0592's reader takes the deck's
syntax as it is.

### PUBLISHED

0.4.50 is tagged at `96784ea` on both remotes, CI's `gate` and `publish` are green on that
commit, and the registry serves it with `latest_version = 0.4.50`.

    published 0.4.50  wasm 0138A07D...  706965 bytes  checksum 65b0b165...  2026-11-15T14:11:03Z

AND THE PUBLISHED BYTES ARE CLEAN. MEASURED with the published coordinates: the artifact the
registry serves scans its own shipped source at **257/257** files parsed, `actionable=0`, notices
2013, and it requires exactly the 93 contracted host symbols with no `moonbitlang/async`
dependency.

**AND THE PUBLISHED ARTIFACT CHANGED BY EXACTLY TWO BYTES, AND THEY ARE THE VERSION DIGITS.**
MEASURED, byte for byte: published 0.4.49 was 706965 bytes and published 0.4.50 is **706965**
bytes — the artifact did **not** grow — and **2** of the bytes in the common prefix differ, at
offsets 706892 and 706893, which are the `4` and the `9` of the embedded coordinate
`riantr/moonbit_static_analysis@0.4.49`.

THE REASON IS MEASURED, and it is the non-test call sites: **THE DATALOG ENGINE HAS NO NON-TEST
CALLER** outside its own files.

    src/flow/datalog.mbt            datalog_check, datalog_solve, datalog_strata,
                                    datalog_tuples, datalog_has
    src/flow/datalog_pointer.mbt    dl_pointer_answer
    src/flow/datalog_taint.mbt      dl_taint_answer
    src/flow/datalog_deck.mbt       dl_questions, dl_claims, dl_things

Nothing in `src/pipeline`, `src/report` or `src/cli` calls any of them, so the published wasm —
which is built without the test files — does not carry the engine. **BUILT** and **AVAILABLE**
are different claims, and here they come apart in the other direction: the engine IS in the
published PACKAGE, as source, and a MoonBit program that depends on the package gets it.

AND THE PACKAGE CARRIES IT, BYTE FOR BYTE: the published tree has **239** `.mbt` files against
0.4.49's **230**, the nine that are new are exactly the nine Datalog modules, and every one of
them is byte-identical to the local tree.

**AND THE PUBLISHED ARTIFACT STILL FIRES THE FAMILY**, measured at the published coordinate:
with `--taint-source readInput --taint-sink log:0` the published 0.4.50 reports

    12:3 - error: the sensitive argument 0 of 'log' may receive tainted data from
           'readInput' (TaintFlow) [structural, MSA-018, high]

and the SAME published artifact on the SAME program without the specification reports
`actionable=0` — so the zero is the specification's doing and not the analyzer's. The published
0.4.49 answers the same question the same way, which is what a two-byte difference predicts.

**AND A CONTROL THAT PREVENTED A FALSE CLAIM.** The question "does the published artifact carry
the engine?" was asked, and the answer was measured FIRST: `TaintFlow`, `MSA-018`, `DeadStore`,
`MSA-015`, `UnusedLocal` and `taint_analyze` appear ZERO times in BOTH the 0.4.49 and the 0.4.50
artifacts, while the coordinate string IS present. So the strings are not stored literally in
this artifact — a fact about the BINARY and not about the release — and the absence of "datalog"
in the bytes therefore says NOTHING about whether the engine is in it. The claim this entry makes
is the one the bytes support.

## 0.4.51 — the IFDS deck: the exploded supergraph, the tabulation that fills it, and the boundary where distributivity ends

**WHAT THIS RELEASE IS.** The fifth NJU lecture deck, `15_IFDS.pdf` (*CFL-Reachability and IFDS*,
Yue Li, Nanjing University, 2021, 174 pages), is read against this tree cell by cell. Four
increments close it, and they are four different kinds of thing.

| increment | what it is | does it reach a user's report? |
|---|---|---|
| 0597 | the exploded supergraph and the glue edge — the deck's p.84 relation, RUN on this tree's own flow functions | no — a library-level capability |
| 0598 | the tabulation algorithm on the exploded supergraph — the deck's p.141 bound, MEASURED | no — a measurement |
| 0599 | the distributivity boundary — the deck's own algebra, MEASURED against `cprop` and `pta` | no — a measurement |
| 0600 | CFL-reachability — the realizable-path language, run over this tree's OWN supergraph | no — a measurement |

**NO NEW FINDING FAMILY.** The deck's algorithms are read and run, and the answers are compared
with the answers this tree already gives. It is a measurement of the deck's claim, not a second
implementation of it. The roster stays at eighteen families.

### THE GLUE EDGE IS A PARAMETER OF THE RELATION, NOT A CONSTANT

p.84 writes the IFDS relation with `(0,0)` **inside** `Rf`. The first draft of 0597 kept `(0,0)`
out of the relation and modelled the glue as a `0->0` node self-loop, and MEASUREMENT killed it:
the exploded supergraph then reached exactly one node, `0|0`.

    rel1(glue)    0->0  0->x@1  y@3->y@3
    rel1(noglue)  0->x@1  y@3->y@3

and the reach sets, on the same program:

    WITH glue     0|0  1|0  2|0  3|0  4|0  2|x@1  3|x@2  4|x@2  4|y@3
    WITHOUT glue  0|0

So the glue edge is a **parameter**: `ifds_reach_rel(gen, kill, node, facts, glue : Bool)`. A
measurement that cannot turn the thing off cannot measure it — and with the glue off, the same
tree reaches nothing but `0|0`.

### THE TABULATION FILLS THE EXPLODED SUPERGRAPH, AND IT REPRODUCES THIS TREE'S OWN ANALYSIS

0598 runs the deck's tabulation over the exploded supergraph and compares the result with
`reaching_in` — the tree's own reaching-definitions analysis — node by node. They agree:
`IN[2] = {x@1}`, `IN[3] = {x@2}`, `IN[4] = {x@2, y@3}`.

AND THE CONTROL IS THE POINT. With the `(0,0)` clause removed from the relation — the defect
0597's first draft had — the tabulation's answer is **EMPTY**. The two halves agree because the
tree's own transfer IS the tree's own relation, written as pairs.

### AND THE BOUND IS MEASURED, NOT QUOTED

p.141's bound is `O(E·D³)`. On this tree's exploded supergraph: `E = 14`, `D = 4`, so the bound
is `14 × 4³ = 896`. The walk followed **8** of the 14 edges. The first draft of the note said 10;
measurement corrected it, and the note was corrected in place.

### DISTRIBUTIVITY IS A QUESTION ABOUT THE TRANSFER, NOT ABOUT THE LATTICE

p.156-164 and p.165-172 ask the same question of constant propagation and of pointer analysis:
does the transfer distribute over the join of the facts? The deck's own algebra is
`F(x ∧ y) = F(x) ∧ F(y)`, read as "is the output the join of the outputs each fact produces
alone?" — measured on this tree's own `cprop` and `pta`.

    cprop  z = x + y    reads=2   z:all=5   one=⊥   distributes=false
    cprop  y = x        reads=1   y:all=2   one=2   distributes=true
    cprop  y = 2x + 3   reads=1   y:all=9   one=9   distributes=true
    cprop  z = 5        reads=0   z:all=5   one=5   distributes=true

    pta    x -> {o1}   y -> {o1}   z -> {o1}   o1.f -> {o1}
    alias  x, y     alias(x,y)=true   facts=4   one=false   distributes=false
    alias  x, x     alias(x,x)=true   facts=4   one=true    distributes=TRUE   <- the control
    load   y.f      load(y.f)={o1}     facts=4   one={}      distributes=false

The `alias(x,x)` row is the control: a function that only ever answers "false" is not measuring
the question.

### AND THE REALIZABLE PATH IS A LANGUAGE, NOT A PATH

0600 turns to CFL-reachability. The recognizer is a stack, and the stack IS the grammar read left
to right — an alternative parser would be a second implementation of the same language.

The deck's own words decide it, quoted the way the slides print them:

    p.29   (1 (2 e )2 )1 (3              realizable -- and NOT BALANCED
    p.39   e e (1 (2 e e e )2 )1 (3 (4 e  realizable -- and NOT BALANCED
    p.41   e(1eee)1e                      realizable
    p.42   e(1eee)1e(2eee)1               NOT realizable

And then this tree's OWN supergraph is measured with it. The tree's edge labels are

    0: 1:e,)0,)1 2: 3:e 4: 5:e,)2 6: 7:e,(0 8:e 9: 10:e 11: 12:e,(1 13:e,(2 14:e

The program's entry is **derived**, not assumed — it is the function no call reaches, node
**14**. From there the search produces the witness word

    e (2 e (0 e )1

with the stack holding `2` on top of `0`, and the pair counts are

    ordinary pairs      82
    realizable pairs    57
    EXCLUDED pairs      25

The third number is the difference, and it is there because a realizable path IS a path: the
distributive supergraph this tree already has — it carries the call-to-return edge, which is what
0599's half measured — holds paths that are not call sequences.

AND TWO DEFECTS THE MEASUREMENT FOUND IN THE INCREMENT'S OWN WORK, and neither is pinned as a
defect — both are FIXED. The search kept the **LAST** witness while its own comment promised the
**first**; it now keeps the first, which produces the canonical witness above. And the row named
"p.42's word" asserted on a word that is **on no slide**, while the row's own comment quoted the
slide's word — the slide's word is `e(1eee)1e(2eee)1`, and the row now builds THAT word. A row
that claims a slide and does not test it pins nothing, and the one deck word that was still
uncovered, p.39's own derivation, is now a row of its own.

### THE MEASUREMENTS

    the exploded supergraph   src/flow/ifds.mbt
    the tabulation            src/flow/ifds_tab.mbt
    the distributivity        src/flow/ifds_distrib.mbt
    the CFL recognizer        src/flow/cfl.mbt

    the glue edge             4 edges;  with it 14, without it 10
    the reach sets            with glue  0|0 1|0 2|0 3|0 4|0 2|x@1 3|x@2 4|x@2 4|y@3
                              without     0|0
    the tabulation            reproduces reaching_in node by node
                              IN[2]={x@1}  IN[3]={x@2}  IN[4]={x@2,y@3}
                              without (0,0): EMPTY
    the bound                 p.141  O(E·D^3)  E=14  D=4  -> 896;  the walk followed 8 of 14 edges
    the distributivity        cprop  z=x+y false;  y=x, y=2x+3, z=5 true
                              pta    alias(x,y) false;  alias(x,x) true (the control)
                              pta    load(y.f) false
    the CFL words             p.29 realizable, p.39 realizable, p.41 realizable,
                              p.42 NOT realizable
    this tree's supergraph    the entry is derived = node 14
                              witness  e (2 e (0 e )1
                              ordinary 82, realizable 57, excluded 25

AND THE PINS THAT MOVED are this release's own source, and the seven corpora did not move:

    own-source files         258 -> 266
    own-source notices     2,013 -> 2,052
    own-source printed       157 -> 157   (UNCHANGED)
    own-source aggregated  1,856 -> 1,895
    the eight-tree total   23,358 -> 23,397
    the eight-tree split     3,971 + 19,387 -> 3,971 + 19,426
    the test counts         1,699 -> 1,731 on wasm, 1,557 -> 1,589 on js and wasm-gc
    the NARRATIVE chapters    106 -> 111

### PUBLISHED

0.4.51 is tagged at `d811c02` on both remotes, CI's `gate` and `publish` are green on that
commit, and the registry serves it with `latest_version = 0.4.51`.

    published 0.4.51  wasm D57E80AE...  706965 bytes  checksum 008832d4...  2026-11-16T17:56:22Z

**AND THE PUBLISHED ARTIFACT CHANGED BY EXACTLY ONE BYTE, AND IT IS THE LAST DIGIT OF THE
VERSION.** MEASURED, byte for byte: published 0.4.50 was 706965 bytes and published 0.4.51 is
**706965** bytes — the artifact did **not** grow — and **1** of the bytes in the common prefix
differ, at offset 706893, which is the last digit of the embedded coordinate
`riantr/moonbit_static_analysis@0.4.51`. The coordinate string is found at offset 706857, so the
byte that moved is the version digit and nothing else.

THE REASON IS MEASURED, and it is the non-test call sites: **THE FOUR NEW IFDS MODULES HAVE NO
CALLER OUTSIDE `src/flow`**, and `src/flow` is not one of the packages the CLI is built from —
`src/pipeline`, `src/report`, `src/cli`, `src/jsoncli` and `src/sa` are. The whole set has
exactly one non-test call site outside its own files (`ifds_zero`, called from
`src/flow/ifds_tab.mbt`), and that one is inside `src/flow` too.

**AND THE PUBLISHED PACKAGE DOES CARRY THE LAYER'S SOURCE.** The published tree has **247**
`.mbt` files, 0.4.50 had **239**, the difference is **eight**, the eight are exactly the eight
new files, and every one of them is byte-identical to the local tree.

**AND THE PUBLISHED TREE SCANS ITS OWN SHIPPED SOURCE CLEAN**: 265/265 files parsed,
`actionable=0`, notices 2052 — the same three numbers this tree's own pins carry (2052 notices,
157 printed, 1895 aggregated).

**AND THE PUBLISHED ARTIFACT STILL FIRES THE FAMILY**, measured at the published coordinate:
with `--taint-source readInput --taint-sink log:0` the published 0.4.51 reports

    15:3 - error: the sensitive argument 0 of 'log' may receive tainted data from
           'readInput' (TaintFlow) [structural, MSA-018, high]
    SUMMARY  files=1  parsed=1  actionable=1

and the SAME published artifact on the SAME program without the specification reports
`actionable=0` — so the zero is the specification's doing and not the analyzer's. The published
0.4.50 answers the same question the same way, which is what a one-byte difference predicts.

## 0.4.52 — the Soundiness deck: a three-way verdict, the signature the `.mbti` reader threw away, and the hand-modelled surface measured against the declared one

**WHAT THIS RELEASE IS.** The sixth NJU lecture deck, `16_Soundiness.pdf` (*Soundiness*, Yue
Li and Tian Tan, Nanjing University, 2021 Fall, 68 pages), is read against this tree cell by
cell. Three increments close it, and they are three different kinds of thing.

| increment | what it is | does it reach a user's report? |
|---|---|---|
| 0602 | the deck's three-way verdict — sound / soundy / unsound — DERIVED per family from the CAUSE of each exclusion | no — a verdict about the families |
| 0603 | the cross-file signature the `.mbti` reader threw away, KEPT and MEASURED against the deck's p.40 pair | no — a measurement |
| 0604 | the hand-modelled native surface, MEASURED against the declared one — the deck's p.57 against the toolchain's own interfaces | no — a measurement |

**NO NEW FINDING FAMILY.** The deck's own vocabulary is read and applied to this tree, and
the numbers are compared with the numbers this tree already gives. The roster stays at
eighteen families.

### THE VERDICT IS DERIVED, NOT TYPED PER FAMILY

p.14 gives three verdicts, and p.13 the qualifier that makes the middle class a class:

    A soundy analysis aims to capture all dynamic behaviors with certain hard
    language features unsoundly handled within reason
    An unsound analysis deliberately ignores certain behaviors in its design
    for better efficiency, precision or accessibility

p.10 is the complaint this answers:

    Treatments to hard language features are usually omitted or only mentioned
    in an off-hand manner in some impl/eval parts in papers

So the tree now says what the deck says is missing: every unsound treatment it has, NAMED,
with the cause that decides the verdict. Each family declares its exclusions with a cause,
and `Family::soundiness` computes the verdict from those causes — no exclusion is sound, every
exclusion a hard feature is soundy, any deliberate exclusion is unsound — and
`check_family_roster.ps1` re-derives it from the SOURCE and compares it with the pin.

    sound=0  soundy=15  unsound=3

    X-ARG-TYPE-NAMED-ARITY    MSA-007  ArgTypeMismatch
    X-OP-PIPE-EXEMPT          MSA-008  OperatorMismatch
    X-NOSEC-REALITY           MSA-012  StaleNosec

A hand-written verdict would be a THIRD table to keep right, and this tree has already been
bitten by a hand-written table that rotted — `Family::id` and `family_by_id` are two tables
written down twice, which is why the roster gate exists at all.

### THE SIGNATURE THE READER THREW AWAY IS KEPT, AND MEASURED

p.32 is the problem, and it is a problem about what a reader KEEPS:

    Problem: Reflection targets cannot be resolved
    if the string values are statically unknown

p.35 is the answer, and it is an answer about WHERE the resolution happens:

    When string arguments cannot be resolved statically,
    infer the reflective targets at their usage points!

p.39 says what a resolved target has to SATISFY — and notice that it is a TYPE and an ARITY,
not a name:

    The reflective target method at line 175 must have one parameter and its
    declared type must be FrameworkCommandInterpreter or its sub/supertypes

AND THIS TREE HAD THE SAME DEFECT, IN THE SAME SHAPE. A `.mbti` declares a function's
PARAMETER LIST, and this tree's reader threw it away: it kept the NAME and dropped the
signature. The sentence that recorded the loss was written down in `src/types/infer.mbt`, and
it was FALSE — so it was corrected in place, with the measurement that refutes it.

MEASURED over the eight trees, and it is a PAIR, because a count of agreements with no count
of opportunities is a number about nothing:

    cross-file calls whose callee the .mbti declares a signature for   2,961
    of those, the ones whose declared arity agrees with the call      2,282

AND THE INFERENCE IS COUNTED AND NOT ENFORCED, and that is the deck's p.39 lesson rather
than a dodge: an inferred target has to be constrained by its TYPE, not by its NAME alone, and
this table has only the name.

### THE HAND-MODELLED SURFACE IS MEASURED AGAINST THE DECLARED ONE

p.57 names the practice:

    Current practice
    Manually models the critical native code

and p.60-61 give the ALTERNATIVE — the same behaviour written out in the high-level language
instead of modelled by hand — and p.63 names the newer way of reading the truth:

    Recent work
    Identifying Java Calls in Native Code via Binary Scanning (ISSTA 2020)

AND THIS TREE DOES THE FIRST THING: `src/core/builtin_methods.mbt` is a table of **1,344**
`Type::method` names over **40** built-in types, generated by `tools/gen_builtin_methods.ps1`
and stamped with the toolchain it was last read against. So 0604 measures it — against what
the interfaces DECLARE, which is the deck's alternative applied to this tree's own question.

    tree                declared  covered  missing  modelled-only
    moui                       0        0        0           1344
    moonbit_labeler            0        0        0           1344
    moonbit_image              0        0        0           1344
    async                     10        0       10           1344
    proton                     0        0        0           1344
    proton_contract            0        0        0           1344
    moonbit_core            1,123    1,076       47            268
    this repository            0        0        0           1344
    --------------------------------------------------------
    the eight trees         1,133    1,076       57

AND THE ZEROS ARE THE MEASUREMENT, NOT A GAP IN THE MEASUREMENT: the hand-modelled table is
the STANDARD LIBRARY's surface, and a user's own package declares no method of it — so only
the tree that IS the standard library says anything about it.

AND THE 47 ARE THE FALSE-POSITIVE DIRECTION, AND THEY DO NOT FIRE TODAY: MEASURED on
`moonbit_core`, 10 actionable findings, 0 of them `undefined function`, and 0 of the 47 named
in any finding. So the 47 are a FALLBACK gap, not a live false-positive generator, because
the `.mbti` files resolve them. And the 268 are the other direction — the MISSED-REPORT one,
which the table's own header says it accepts on purpose.

AND THE TABLE IS ONE TOOLCHAIN GENERATION BEHIND, WHICH IS MEASURED TOO: this host's
toolchain is `moon 0.1.20261104`, and its 139 `.mbti` files declare THE SAME 1,123 with THE
SAME 47 missing.

**SO 0604 PUBLISHES THE COVERAGE AND DOES NOT REGENERATE THE TABLE.** Regenerating it is a
release that changes what the analyzer FINDS — the table only ever SUPPRESSES — and that
belongs to a release that re-measures the seven corpora.

### AND THE PINS THAT MOVED are this release's own source, and the seven corpora did not move:

    own-source files         268 -> 273
    own-source notices     2,061 -> 2,079
    own-source printed       157 -> 158
    own-source aggregated  1,904 -> 1,921
    the eight-tree total   23,406 -> 23,424
    the eight-tree split     3,971 + 19,435 -> 3,972 + 19,452
    the p.40 pair          2,958 / 2,279 -> 2,961 / 2,282
    the native surface        -- -> 1,133 declared / 1,076 covered / 57 missing
    the test counts         1,731 -> 1,751 on wasm, 1,589 -> 1,609 on js and wasm-gc
    the NARRATIVE chapters    111 -> 115

### PUBLISHED

0.4.52 is tagged at `99ebfa5` on both remotes, CI's `gate` and `publish` are green on that
commit, and the registry serves it with `latest_version = 0.4.52`.

    published 0.4.52  wasm C1989B4C443B19F195D0014F2B690942A87DB012815A7CFD64D9FAF5B7B0DC3E  728514 bytes  checksum 6f051bb393f36f1ec4bba7c960b9f0984f807590aae9b7457c24c202f3adfca4  2026-11-17T12:51:03.713114+00:00

**AND THE ARTIFACT CHANGED BY 628,310 BYTES, BECAUSE THE NEW CODE IS IN IT.** MEASURED, byte
for byte: published 0.4.51 was 706965 bytes and published 0.4.52 is **728514** bytes
(+21,549), and **628,310** of the bytes in the common prefix differ. The two releases before
this one changed by TWO bytes and by ONE, and both of those were the version digit inside
the embedded coordinate. This one changed the code.

AND THE PROOF IS NOT THE SIZE, IT IS THE OUTPUT: the published artifact prints the two lines
this release added.

    published 0.4.52, --metrics
        METRICS  iface-sig  available=218  agrees=218  agree-share=100.0%
        METRICS  native-surface  modelled=1344  declared=0  covered=0  missing=0
                 modelled-only=1344

**AND THE PUBLISHED PACKAGE DOES CARRY THE LAYER'S SOURCE, AND IT IS THE SAME SOURCE.**

    published 0.4.52 carries 254 .mbt files; published 0.4.51 carried 247
    the difference is SEVEN, and the seven are exactly the seven new files
    and EVERY ONE of the 254 published .mbt files is BYTE-IDENTICAL to the local tree

**AND THE PUBLISHED TREE SCANS ITS OWN SHIPPED SOURCE CLEAN**: 272/272 files parsed,
`actionable=0`, notices 2079 — 158 printed and 1921 aggregated, the same three numbers this
tree's own pins carry.

**AND THE PUBLISHED ARTIFACT MEASURES moonbit_core THE SAME WAY THIS TREE DOES**, run with
the gate's own flags so the numbers are comparable and not merely similar: `actionable=30`,
`notices=13520`, `total=14366`, and the 0604 native surface `declared=1123 covered=1076
missing=47` — the local pin, digit for digit.

**AND THE SOUNDINESS VERDICT IS IN THE SHIPPED ARTIFACT**: `--explain-all` prints every
family's verdict with the cause of every exclusion, and `--explain MSA-007` prints
`soundiness unsound` together with both of its exclusions. The deck's p.10 complaint is
answered in the artifact a user installs, and not only in this repository's source.

**AND THE PUBLISHED ARTIFACT STILL FIRES THE FAMILY**, measured at the published coordinate:

    published 0.4.52, with --taint-source readInput --taint-sink log:0

        11:3 - error: the sensitive argument 0 of 'log' may receive tainted data from
               'readInput' (TaintFlow) [structural, MSA-018, high]
        SUMMARY  files=1  parsed=1  actionable=1

and the SAME published artifact on the SAME program WITHOUT the specification reports
`actionable=0` — so the zero is the specification's doing and not the analyzer's.

**AND THE HOST CONTRACT IS RED, AND THE CAUSE IS THE REGISTRY'S BUILDER, NOT THIS TREE.**
MEASURED on the published bytes and on this tree's own release build, of the SAME source:

    the LOCAL release build   107 imports, 93 from `moonbitlang/async`
    the PUBLISHED 0.4.52       106 imports, 92 from `moonbitlang/async`

    in the published and not in the local:   thread_pool/make_openat_job
    in the local and not in the published:   thread_pool/make_fsync_job
                                              thread_pool/make_open_stat_job

`moon publish` uploads the SOURCE and mooncakes compiles it SERVER-SIDE, so the published
artifact links against the registry's builder toolchain — and that toolchain is one
generation apart in the async file-IO job. Published 0.4.50 and 0.4.51 both matched the
contract exactly, so this arrived with this release.

**AND NO USER IS BROKEN BY THE RENAME, AND THAT IS MEASURED TOO**: the published 0.4.52
artifact RUNS on this machine, which IS the contracted floor (moon 0.1.20261104, bundled
core 0.10.20+65efd5b93), and the toolchain's runtime implements the file-IO job as
`moonbit_rt_make_openat_job`. What is red is the RECORD and the GATE: the contract demands
EXACT set equality in both directions, which is the wrong property when the BUILDER decides
the set, and the published-package stage of the release gate caught it. The next increment
widens the contract and turns the check into a subset check, which is the property a host
contract actually has.

## 0.5.0 — the host contract became a FLOOR, and the gate learned to say it could not read

**WHAT THIS RELEASE IS.** A MINOR version, and the reason is a property a user can feel: what
this package ASKS of the host it runs on. 0.4.52's own entry ended by pointing at this
increment — *"The next increment widens the contract and turns the check into a subset check,
which is the property a host contract actually has."* — and this is that increment.

    0606  the contract is a FLOOR, not a mirror: 93 -> 94 symbols, and the check is a subset
          check. The floor is the TOOLCHAIN's -- its bundled core AND its runtime.
          _verify/host_requirements.txt, _verify/check_host_requirements.ps1
    0607  the tree-restored check after every mutation gate: a gate that leaves the tree
          patched is NAMED, instead of poisoning the gates after it
    0608  that check must be able to FAIL LOUDLY: a reader that cannot read is not a clean
          tree, and the restore is byte-for-byte
    0609  a gate that was TERMINATED produced no verdict, and no verdict is not a FAILED gate

**NO NEW FINDING FAMILY, AND NOTHING CHANGES IN WHAT THE ANALYZER FINDS.** The roster stays at
eighteen families, and the code the analyzer runs is unchanged — 0.4.52's analysis is 0.5.0's
analysis. What changed is the CONTRACT between the artifact and the host, and the gate that
holds the two to it.

### THE CONTRACT IS A FLOOR, AND THE MEASUREMENT IS WHY

0.4.52's published-package stage went RED at the published coordinate, and the cause was not
this tree:

    -> FAIL: it requires 1 host symbol(s) the contract does not allow:
    FAIL: the contract lists 2 symbol(s) the artifact no longer requires:

MEASURED on the published bytes and on this tree's own release build, of the SAME source:

    the LOCAL release build   107 imports, 93 from `moonbitlang/async`
    the PUBLISHED 0.4.52       106 imports, 92 from `moonbitlang/async`

`moon publish` uploads the SOURCE and mooncakes compiles it SERVER-SIDE, so the published
artifact links against the registry's builder toolchain — and that toolchain is one generation
apart in the async file-IO job. Published 0.4.50 and 0.4.51 both matched the old contract
exactly — 107 imports, 93 each — so this arrived with 0.4.52.

**SO THE CONTRACT IS WIDENED TO 94 — THE UNION OF THE TWO BUILDS — AND THE CHECK BECOMES A
SUBSET CHECK.** A symbol OUTSIDE the contract is a FAILURE, because that is the direction that
drops a user; a symbol INSIDE it that one build does not ask for is a NOTE, because the
builder chooses the set. The gate's own self-test now asserts BOTH directions, so a check that
is still an equality test cannot pass.

**AND THE FLOOR IS THE TOOLCHAIN, NOT ONLY ITS CORE.** ONE of the 94 is not the core's to
provide: `thread_pool/make_openat_job`, the file-IO job, is implemented by the toolchain's C
RUNTIME as `moonbit_rt_make_openat_job` and declared by NO core.

    the bundled `moonbitlang/core` 0.10.20+65efd5b93   215 host externs
    the toolchain's C runtime                            288 `moonbit_rt_*` names
    together they cover all 94

and the contract carries `min-host-core: 0.10.20+65efd5b93` and
`min-host-toolchain: 0.1.20261104`, so the floor is a TOOLCHAIN and not a library version.

### AND NO USER IS BROKEN BY IT, AND THAT IS MEASURED TOO

The published 0.4.52 artifact RUNS on this machine, which IS the contracted floor, and the
toolchain's runtime implements the file-IO job. The union is a superset of what every build
asks for, so a host that satisfies the floor satisfies every published artifact.

### THE GATE LEARNED TO SAY IT COULD NOT MEASURE

The 0607 check that the tree is back at HEAD after every mutation gate was shown to go red in
the release gate's own self-test. Then the 0608 release run found that check's BLIND SPOT, and
it was a real one — MEASURED with the check's own body:

    git works, the tree is clean          ->  0 files  ->  the check passes
    git works, the tree carries a mutant  ->  1 file   ->  the check fails and names it
    git RUNS and EXITS NON-ZERO           ->  0 files  ->  the check PASSES
    git is NOT ON THE PATH                ->  0 files  ->  the check PASSES

The last two rows are the defect: a reader that COULD NOT READ left the caller with an empty
list, and an empty list reads as a clean tree. So the check now returns a VERDICT and not a
list — Ok, Files, Reason — and a reader that could not read says so and FAILS the run. It was
not hypothetical: in the failed run the machine was killed underneath the gate, the `git`
INSIDE the check was one of the victims, and the check reported a tree that was still PATCHED
as clean.

AND THE RESTORE IS BYTE-FOR-BYTE, because the old one was not: `git checkout HEAD -- src/`
wrote the file it restored as 62,420 bytes of CRLF where the blob is 61,242 bytes of LF, and
git then called the tree CLEAN. The restore now reads the blob as BYTES, writes them, and
verifies the result against the blob's SHA256.

AND 0609 IS THE OTHER HALF OF THE SAME LESSON: a gate that was TERMINATED produced NO VERDICT,
and no verdict is not a failed gate. The TRANSCRIPT carries the fact — a gate that ran to its
verdict prints `GATE OK` or `GATE FAILED`, and a gate that was killed prints neither — so the
row says `KILLED` and the run names it.

### THE DEPENDENCY STEP IS A MEASURED NO-OP, NOT A SKIPPED ONE

`moon.mod` has NO import block and imports **0** path(s) in total; the registry publishes no
dependencies for this module. The only external dependency is the toolchain-bundled
`moonbitlang/core/async`, deliberately UNPINNED so it tracks the user's own toolchain — because
a pin is what disagreed with the user's toolchain and broke 0.4.38. There is nothing on the
registry to bump.

### AND THE VERSION IS A MINOR ONE ON PURPOSE

0.4.52 → **0.5.0**, and the reason is the property that changed: a host contract is now a
FLOOR rather than a MIRROR, the floor is the toolchain rather than a single library, and the
contract carries a minimum host toolchain. A reader of this file has to be able to see that
this is not a patch.

### AND THE PUBLISHED ROW IS NOT HERE

The bytes do not exist until CI publishes them, so the `published 0.5.0 wasm <hash>` row is
written in the follow-up commit, after the publish — which is what 0.4.52 did too, and a hash
that did not exist yet would be a fiction.

### PUBLISHED

0.5.0 is tagged at `e11da29` on both remotes, CI's `gate` and `publish` are green on that
commit, and the registry serves it with `latest_version = 0.5.0`.

    published 0.5.0  wasm 2094215E25BE62B78994818407CD94F3635D17FFC3006778DDA41CBAB2DDB586  728513 bytes  checksum b7b76393766bdc61973bcce6c52441e48576893246050c6380cc404b79085e17  2026-11-18T13:38:17.131204+00:00

**AND THE ARTIFACT IS ONE BYTE SMALLER, AND EVERY BYTE THAT DIFFERS IS THE VERSION
COORDINATE.** MEASURED, byte for byte: published 0.4.52 was **728514** bytes and published
0.5.0 is **728513** bytes (**-1**), and **72** bytes differ in the 728513-byte common
prefix. That is more bytes than a version digit, so the difference is NAMED rather than
summarised -- and it is one thing: the embedded coordinate in the wasm `name` custom
section.

    the coordinate in 0.4.52   riantr/moonbit_static_analysis@0.4.52   37 characters
    the coordinate in 0.5.0   riantr/moonbit_static_analysis@0.5.0    36 characters
    the version string         "0.4.52" is SIX characters, "0.5.0" is FIVE

So the coordinate is one character shorter, the section's length prefixes shrink with it,
and everything after the coordinate MOVES by one byte -- which is why 72 bytes differ
while the code does not differ at all. The `producers`, `language` and `processed-by`
metadata is byte-identical on both sides (`v0.10.21+06da1ed44`), and the toolchain that
compiled them is the same one.

**AND THAT IS THE POINT: NO ANALYSIS CODE CHANGED.** 0.5.0's analysis is 0.4.52's
analysis. The four increments it carries (0606-0609) are about the CONTRACT between the
artifact and the host, and about the GATE that holds the two to it -- not about what the
analyzer finds. So the artifact's bytes are the same code, and the only thing that differs
is the coordinate that names it.

AND THE SOURCE SAYS THE SAME THING FROM THE OTHER SIDE. The 0.4.52 release commit and the
0.5.0 release commit differ in **ZERO** files under `src/` -- the whole difference between
them is ten files, and every one of them is a document, a `moon.mod`, or a file under
`_verify/`. So the published source of 0.5.0 IS the published source of 0.4.52, byte for
byte, and the artifact's one-byte difference is the coordinate and nothing else.

**AND THE HOST IMPORT SURFACE IS IDENTICAL, MEASURED WITH THE GATE'S OWN READER.**

    the PUBLISHED 0.4.52 artifact   106 imports, 92 from `moonbitlang/async`
    the PUBLISHED 0.5.0 artifact   106 imports, 92 from `moonbitlang/async`
    the symbols one asks for and the other does not, in EITHER direction: 0
    the symbols it asks for that are OUTSIDE the 94-symbol contract: 0

So the floor is still a floor, and the published 0.5.0 artifact is a SUBSET of the contract
of 94 symbols -- the same property 0.5.0's own release is about.

**AND THE PUBLISHED PACKAGE CARRIES THE LAYER'S SOURCE, AND IT IS THE SAME SOURCE.**

    published 0.5.0 carries 254 .mbt files
    and EVERY ONE of the 254 is BYTE-IDENTICAL to the local tree

**AND THE PUBLISHED TREE SCANS ITS OWN SHIPPED SOURCE CLEAN**: 272/272 files parsed,
`actionable=0`, notices=2079 -- and the family still fires at the published coordinate,
with the control that says the specification is what makes the difference:

    published 0.5.0, with --taint-source readInput --taint-sink log:0
        11:3 - error: the sensitive argument 0 of 'log' may receive tainted data from 'readInput' (TaintFlow) [structural, MSA-018, high]
    THE CONTROL: the same artifact, the same program, WITHOUT the specification
        SUMMARY  files=1  parsed=1  actionable=0

## 0.5.1 — the newest core refused this tree, and a release is gated on the core

**WHAT THIS RELEASE IS.** A PATCH version, and the reason is a property a user can feel in
the worst way: the release would not have built at all. Nothing about what the analyzer
finds changes -- the family roster is at eighteen, and this release adds none of them --
but the tree the registry compiles had to be repaired before it could be published.

    0611  the coverage measurement named two files, and one of them was wrong in its own
          header
    0612  the deck's own course map, and the map that names every deck named nine
    0613  the analyzer read its own documentation as twelve suppressions, and every one
          of them was prose
    0614  the published file count described the local tree, and neither the package nor a
          clean checkout
    0615  a switch that selected nothing, five gates that could not go red, and a pinned
          corpus the toolchain could not compile
    0616  the remainder was one number, and the sentence beside it named two of its five
          reasons -- and the two it named were the ones that report
    0617  a pointer that resolved on one machine and in no published copy -- and
          twenty-seven gates that named the repository instead of the tree
    0618  the skill file taught the sentence that had been refuted, and nothing read its
          numbers
    0619  the contract document said the evidence was twenty-four times smaller than it
          is, and nothing read it
    0620  the shipped CLI skill file showed a finding as an error that the tool demotes to
          a notice, and nothing ran the CLI to check
    0621  the workspace skill quoted a test count that was twenty-two times too small, and
          no gate had ever read it
    0622  the workspace skill measured its clean `.mbti` audit over a corpus that no longer
          exists, and nobody held the scope
    0623  the workspace skill's `.mbti` evidence was measured over another repository's
          corpus, and the packaged gate is red out of the box
    0624  two shipped documents told the reader a command the toolchain no longer has
          still works, and the claim carried its own expiry date
    0625  the floor moved and only the READMEs moved with it, and the patch that fixed
          the last defect inserted itself three times
    0626  the published tool and the published documents describe different analyzers, and
          nothing measured the gap
    0627  the cause the repository published for the proof failure was refuted by a WHY3
          experiment, and it was in four places at once
    0628  the goal's own checklist was a comment, and two of its pointers resolved to the
          wrong place
    0629  a document named a URL that does not exist, and the probe that should have
          caught it lied twice
    0630  the gate that caught its own rule, and a document may quote a dead address
    0631  the newest core refused the tree, and a release is gated on the core

### THE RELEASE WOULD NOT HAVE BUILT, AND THE RUNNER IS NOT THE MACHINE THAT CUTS IT

MEASURED 2026-11-20, on the tree as it stood, against the newest toolchain the CI runner
installs (`moon 0.1.20261119`, core `0.10.22+124d61d05`):

    moon check --deny-warn   ->  exit 1
      Error Warning (unused_package): Unused package 'moonbitlang/core/async'
      Failed with 0 warnings, 2 errors.

`moon check --deny-warn` is the FIRST thing the CI gate runs. Both workflows install the
toolchain with `install/unix.sh` and NO version, so the runner gets `latest` -- and the
installer resolves the core SEPARATELY, as `cores/core-$version.tar.gz`, which with
`version=latest` is the NEWEST core rather than the one the toolchain shipped with. So the
runner's core moves on its own, independently of the toolchain's version, and a tree that
compiles on the machine that cuts the release can still fail on the runner.

### THE TREE HAS TO BUILD ON BOTH CORES, AND THAT IS THE HARD PART

Dropping the import breaks the OLD core -- `Cannot use 'async fn main': package
moonbitlang/async is not imported` (error 4122). Keeping it breaks the NEW one --
`unused_package` (warning 0029), which `--deny-warn` turns into an error. The import is
REQUIRED by core 0.10.21 and UNUSED by core 0.10.22, so it STAYS and the warning is
silenced in the two packages that need it: `warnings = "-unused_package"`, PER PACKAGE, so
an import that is genuinely unused somewhere else still gets reported.

THE ARTIFACT DOES NOT MOVE: with and without the suppression the wasm has **106** imports
and **92** of them from `moonbitlang/async`, the contract stays at **93** symbols, and the
floor stays `moon 0.1.20261117 or later` -- the new core declares 213 host externs and the
runtime implements 288 more, and together they still cover all 93.

### A RELEASE IS NOW GATED ON THE CORE

`_verify/regate_newest_toolchain.ps1` runs the tree against the newest toolchain -- it is
the tool that found all of this -- and the release gate grew a stage that asks the registry
which core is the newest and holds it to the one this tree was re-gated on. When the
registry publishes a newer core, that stage goes RED and says what to do about it.

### AND THE DOCUMENTS THAT SHIP WERE CHECKED AGAINST WHAT THEY SAY

Two of them were wrong, and both fixes are measured:

* the workspace skill named `mooncakes.io/api-new/v0/manifest/...` to check the registry
  before choosing a version number. That URL answers **404**; the live one is
  `api/v0/manifest/...`, and it answers **200** carrying `latest_version`, `build_status`
  and the full version list. The version segment in that path is **ignored** -- `.../9.9.9`
  answers 200 with the LATEST manifest -- so a reader who typed a version into it had
  proved nothing.
* the goal's own checklist named a line that had moved and a file that had gained a
  sibling, so two of its pointers resolved to the wrong place.

## 0.4.13 — the last five: three causes, one of them a trap in narrowing a check

0.4.12 left 5. **All five are analyzer defects** — pyroduct's code is clean, and
`moon check` accepts every one of those files with zero errors.

| Cause | Count | Where |
|---|---|---|
| `color[u]`: a **`Map` treated as a list**, reported as an index type error | 2 | `src/paths.mbt` 135/152 |
| `self` read **only** inside an interpolation, reported as an unused parameter | 1 | `src/slot.mbt` 127 |
| `_`-prefixed unused binding/parameter — **the analyzer's rule was the opposite of the compiler's** | 2 | `src/algebra.mbt` 118, `audit/mbti.mbt` 69 |

### The first one nearly got traded for a worse bug

Indexing a `Map[String, Int]` with a `String` is **correct** — a map is indexed by
its key. The type lens never asked whether the subscript's base is a list at all;
it reported `list indices must be int` for any non-int index, putting an
`error:`-severity finding on a clean file.

The obvious fix is a precondition: only when the base is a `TList`. **That
immediately swallowed two real errors**, measured with a probe: `xs["k"]` on
`Array[String]` and on `Array[Int]`, both "Expr Type Mismatch" in `moon check`,
both caught by 0.4.12, both gone the moment the precondition went in.

The cause is that `ann_to_ty` does not recognise `Array[T]` (it knows only `[T]`,
which is not even valid MoonBit), and `type_annotation` **discards the `[...]`
entirely** via `skip_indexed` — so `Array[String]` reached the lens as bare
`"Array"`. The `TList` precondition could therefore **never fire**, and the check
had become a mute.

The real fix is to complete the type model, not to silence the check, and it took
three pieces: `ann_to_ty` learns `Array[T]`; the parser keeps the head's `[...]`
(its own comment there had argued "the type lens does not model containers, so
dropping it costs nothing" — that sentence was the bug's own explanation); and
`ty_assignable` recurses into `TList`, so `TList(TUnknown)` is assignable to
`TList(TStr]` rather than the "Unknown fits anything" rule being quietly defeated
one level down.

Measured on a probe of five subscripts, of which `moon check` calls 3 real errors:

| | real errors caught | false positives |
|---|---|---|
| 0.4.12 | 3 / 3 | **1** (the `Map`) |
| 0.4.13 | **3 / 3** | **0** |

⇒ **Lesson: before adding a precondition to a check, ask whether the types it now
depends on are even readable.** The precondition was correct, and the thing it
depends on was being thrown away upstream — so adding it muted the check, and it
muted it *plausibly*, because the check genuinely "only reports when the base is
a list".

⇒ **Paired: a comment defending a lossy decision becomes the bug's own
specification.** "This is not a compromise" is only true while its premise holds,
and it stops holding the moment someone tightens the premise it justifies.

### The `_` prefix: the analyzer's rule was the compiler's opposite

A leading `_` is MoonBit's discard convention. Probe — one file holding `_f` /
`_classes` / `_ok3` plus a non-underscore `plain` control: `moon check` warns on
`plain` and on **nothing else**. The analyzer exempted only the bare `_` and
asserted in a comment that "a name is not a discard pile" — an **argument, not a
measurement**, and one the compiler contradicted immediately.

⇒ **Lesson: probe an exemption rule before writing it down.** Both the rule and
its rationale were added in 0.4.8 and never checked against the toolchain.

### `self` is a conventional parameter name, not a keyword

The lexer listed `self` among the words that are not bindings inside an
interpolation, so `\{self.designation()}` recorded **no read** and a parameter
read only inside an interpolation was reported as never used. It was added in
0.4.8 alongside interpolation tracking, as a guess that `self` was syntax.

⇒ **Lesson: one read must have one answer on every path.** The bug was precisely
that "inside an interpolation counts as a read, inside a plain expression does
not". Pin **both** directions in the test, or pinning one looks like coverage.

### Two things the mutation run turned up

1. **The mutation harness's own filter matched zero tests.** Two guards reported
   GREEN because the `--filter` glob selected no test at all — an "all green" that
   proved nothing. The script now asserts `ran > 0` and reports `ran = 0` as
   INVALID.
2. **One fix that no test could kill.** I briefly had an empty list literal
   "adopt" its annotation type; muting it left the finding stream **byte-identical**
   on both corpora (496 and 528 findings), and no test failed. What actually
   carries it is the `TList` arm of `ty_assignable`. **A branch no test can fail
   and no corpus can distinguish is untested code that looks like a decision** —
   removed, with the reason recorded at both sites.

pyroduct **actionable 5 → 0**, total findings 632 → 627, exactly −5: nothing new
appeared anywhere. Self-scan 48/48, actionable=0. Tests 240 js / 312 wasm /
240 wasm-gc (24 new, 6 of them in a new `types_test.mbt` — a file that did not
exist before, and whose absence is why the regression above survived a whole
release). Eight guards, all mutation-verified.

## 0.4.10 — publishing 0.4.9 exposed two things the self-scan had been hiding

Releasing the provenance fix meant running the published package through itself
again — the check that found the `unknown` bug. That run came back
`actionable=2` where 0.4.8 had been clean, on two names in `provenance.mbt`:

```
no visible binding for 'is_coordinate'
no visible binding for 'split_coord'
```

Neither is a defect in the code. Both are this release reading its own source
and finding two things worth knowing about the tool.

**An `if` *expression* hides undefined names.** The same two names appear twice
in that one file, and only one was reported:

```moonbit
let stem = if is_coordinate(p.target) {   // line 226 — an if-EXPRESSION
  ...
if is_coordinate(target) {                // line 411 — an if-STATEMENT
```

`let x = if c { … } else { … }` is parsed, its branches are read, and then
**discarded** — it is outside the analyzed subset, and the notice says so. So a
name that does not exist inside such a branch is never reported. The 0.4.8
self-scan was clean partly for that reason: the calls sat inside a dropped
if-expression. Moving them into a plain function turned the if into a statement,
which is parsed in full, and two latent false negatives became two findings.

**A package-private helper in another file is invisible.** Cross-file
resolution goes through `.mbti` files, and a package-private `fn` appears in
none — so a file calling a sibling file's private helper reads as unbound. That
is what the two findings actually were: real bindings the analyzer has no way to
see. `is_coordinate` and `split_coord` are now `pub`, which puts them in the
interface, for the same reason `prov_or_unknown`, `stamp_utc` and
`scan_artifact_name` already were. The comment on each says why, so nobody
tidies them back into private and silently reintroduces the finding.

Neither class is fixed here: both are declared subset / visibility limits, and
both fail toward *silence* rather than noise. Worth knowing when a scan of a
multi-file package returns nothing.

## 0.4.9 — a `@latest` scan named its own artifact `unknown`

Scanning the published package through itself with the documented invocation:

```
moonx riantr/moonbit_static_analysis@latest riantr/moonbit_static_analysis@latest --mmd-auto
```

reported `46/46 parsed, actionable=0` — the published artifact scans itself
clean, which is the check the working tree cannot give you. But the artifact came
out named `riantr-moonbit_static_analysis_unknown_0.1.20260920_…mmd`, with
`version=unknown` in its own header, while the scan was reading
`.repos/riantr/moonbit_static_analysis/0.4.8/` — whose `moon.mod` declares
`version = "0.4.8"`.

`provenance_for` took the version from the coordinate when the target was one,
and never fell back to the tree. `@latest` names no version: `split_coord` blanks
it on purpose so `moon fetch` receives a bare module. So the one invocation the
tool's own header recommends as the example always wrote `unknown` — on the field
that exists to tell two scans apart.

A coordinate that **pinned** a version is still believed over the tree, since the
caller asked for that one; only the empty case falls back. Verified by running
the same coordinate scan after the fix:

```
MMD	riantr-moonbit_static_analysis_0.4.8_0.1.20260920_20261010T235302Z.mmd
  %% version=0.4.8
```

Tests: 207 js / 277 wasm / 207 wasm-gc.

## 0.4.8 — three self-scan rounds, mermaid artifact as the evidence

The scanner was pointed at itself for three rounds, each round taking the
previous round's output as its work list. Evidence was the mermaid artifact
(`--mmd '@'`); the **stdout text report is authoritative**, because the drawing
is lossy by construction (`findings_shown_per_file = 40`).

| round | parsed | actionable | what it fixed |
|---|---|---|---|
| start (0.4.7) | 46/46 | **104** | — |
| after round 2 | 46/46 | **8** | substitution skips, `walk_target` write-through, stale `.mbti` |
| after round 3 | 46/46 | **0** | string-interpolation reads were invisible |

Coverage never regressed. Suite: 208 js / 274 wasm / 208 wasm-gc, `--deny-warn`
clean.

**A substitution skip is a hole in the function frame.** A `match`, a `try` or
an fn literal is a declared scope limit — it moves no error line and costs no
coverage — but the region it skipped is where a binding's only assignment could
be, so `UnusedLocal` / `UnusedParam` / `ParamChanged` are now skipped for any
function containing one. This required the function's **whole extent** (header
to closing brace), which `SFunc` / `SLocalFunc` now carry. `104 → 8`.

**Writing through a parameter is a read, not a rebinding.** MoonBit structs are
references, so `self.field = v`, `v[0] = x` and `pair.0 = x` mutate the object
the parameter points at and leave the parameter alone. All three previously
counted as `ParamChanged`, producing a "changed by assignment" report whose own
advice ("no longer holds the value the caller passed") was false. `ParamChanged`
is now a bare-name rebinding only.

**A name read through `\{...}` is a read.** The interpolation body is copied
raw into the string payload, so it was never a token — a name read only that
way looked unread, and a name that does *not* exist inside one was never
reported at all. `TStr` now carries the names its interpolations reference and
the walk resolves them. **All 8** findings that survived the previous step were
this one defect: `mermaid.mbt` `anchor`, `pipeline.mbt` `i`/`s`/`r`, `parser.mbt`
`what` ×2, `interp.mbt` `name`, `cli/main.mbt` `live`. `8 → 0`.

Two notes on how those numbers were reached, because both are the kind of thing
that gets repeated as a rule:

- **Round 3's premise was wrong.** The 8 findings were slated for cleanup as
  dead code. They were not dead — deleting them would have removed working code
  to satisfy a false positive. The round found a defect in the analyzer instead.
- **The interpolation fix immediately manufactured two new false positives**,
  `no visible binding for '1'` and `'10'`, on `\{i + 1}` and `\{pct / 10}`: an
  identifier was allowed to start with a digit. Only the rescan over real code
  found them. Fixing a false positive and introducing one are the same class of
  action; the difference is running the scan again.

## 0.5.2 — the published 0.5.1 failed its own self-scan, and the fixtures were not the source

**WHAT THIS RELEASE IS.** A PATCH version, and the reason is a property a user can feel in
the worst way: the artifact the registry served for 0.5.1 could not pass its own
certification. Nothing about what the analyzer finds changes -- the family roster is at
eighteen, and this release adds none of them -- but the package the registry compiles
carried 24 deliberately defective files, and the analyzer that shipped with it reported all
fifteen of their defects as findings on its own shipped source.

    0632  the published 0.5.1 failed its own self-scan, and the fixtures were not the source

### THE RELEASE THAT FOUND IT

The release of 0.5.1 ran the gate three times, in the order this repository's own release
procedure states: the full gate (every mutation gate) BEFORE the tag, the gate with the
mutation gates skipped, and then the POST-PUBLISH check against the version the registry
actually served. The third run is the one that cannot pass before the package exists, and it
is the one that says whether the ARTIFACT is sound.

MEASURED 2026-11-20, on the artifact the registry served for `v0.5.1`:

    SCANNED  304 files under .repos/riantr/moonbit_static_analysis/0.5.1
    SUMMARY  files=304 parsed=304 actionable=15 notices=2136
    FAIL: actionable=15 on the analyzer's own source.

Every one of those fifteen findings is in the fixture directory. The tool's own source was
CLEAN -- 280 source files, no actionable finding -- and the host contract held on the
published bytes: 106 imports, 92 of them from `moonbitlang/async`, the contract 93.

### WHY THE REPOSITORY DID NOT SEE IT

`_verify/check_own_tree_clean.ps1` scans the tree with `--exclude _verify`, and
`_verify/selfscan_published.ps1` scans the shipped tree with no exclusion at all. Two gates,
one claim, two scopes -- and they agreed only BY ACCIDENT:

    v0.5.0    0  `.mbt` files under `_verify/`   the published package scanned CLEAN
    v0.5.1   24  `.mbt` files under `_verify/`   the published package scans RED

0615 put those twenty-four files there, and nothing else about the package changed.
`.moonignore` DELIBERATELY ships `_verify/` -- the gates are the evidence for every number
this project publishes -- and the fixtures are `.mbt` files that carry a real defect ON
PURPOSE, because `_verify/check_family_fires.ps1` reads them to prove each family fires.
They are the gate's INPUTS. They are not the tool's source.

### THE FIX IS THE PACKAGE, NOT THE GATE

Giving the published scan the same exclusion would leave 24 of the package's 304 source
files unread while the stage declared the package clean -- the shape the 0.4.30 lesson
already condemned. So the fixtures STOP SHIPPING: `.moonignore` names the two directories,
the two `.out` captures stay (they are not `.mbt`, and the self-scan's own self-test replays
them), and the package gate asserts the exception IN THE OTHER DIRECTION -- it derives the
fixture set from the tracked files and requires that none of them is in the package.

MEASURED, with the two rules removed from `.moonignore`:

    fixtures tracked: 24   in the package: 24   FAIL
    PACKAGE FAILED: 1 problem(s).        (exit 1)

and the file was restored byte-for-byte afterwards.

### THE TWO GATES NOW MEASURE THE SAME FILES

    the tree, scanned with --exclude _verify   files=280  actionable=0
    the package, after the fix                  files=280  actionable=0

and 280 is what the README already publishes as "this project's own source (280 files)". The
package's source count and the documentation's count are the same number now, which is
exactly what the 0.5.1 release was not.

### AND THE SENTENCE THE PUBLISH MOVED

The READMEs said "The published 0.5.0 artifact imports 92 symbols", and the published 0.5.1
artifact was measured: 106 imports, 92 of them from `moonbitlang/async`, the contract 93 --
the same numbers. So the sentence now names 0.5.1, and the number did not move.

## 0.5.3 -- the published package shipped a criterion that was false, and four proofs that never ran

**WHAT THIS RELEASE IS.** A PATCH version, and the analyzer is BYTE-IDENTICAL to what 0.5.2
shipped: `src/` has not moved since the 0.5.2 release commit (`git diff --stat 221bbf9 HEAD --
src` is empty), so nothing about what the analyzer finds changes -- the family roster is at
eighteen, and this release adds none of them. What this release fixes is the PACKAGE: the
documents and the gates that ship inside it, which every reader who installs it inherits.

    0636  a path that resolves is not a path that resolved when the task landed
    0637  a release that is superseded before its row is written leaves a hole nobody looks at
    0638  a proof that nobody runs is a comment, and a comment rots without saying so

### THE PACKAGE 0.5.2 SHIPPED SAID SOMETHING FALSE

`_verify/QA_TODO.md` TRAVELS WITH THE PACKAGE -- `.moonignore` deliberately ships `_verify/`,
because those gates are the evidence for every number this project publishes. The 0.5.2 package
therefore shipped a task criterion naming `_verify/check_own_tree_clean.ps1` as the file that
holds the committed-tree comparison. MEASURED on the published 0.5.2 package:

    the criterion names                 _verify/check_own_tree_clean.ps1
    that file contains                  0 occurrences of git, committed, untracked or HEAD
    it does not exist at 2e114fe        the increment T13 rides   (created at 0e42cb5, 0615)
    git log -S 'ls-tree' over it        empty
    git log -S 'ls-tree' over release.ps1   2e114fe

The criterion was false in the package a reader downloads, and false in the one way no gate
could see: every "does this path ship?" check was green on it.

### AND THE PACKAGE'S OWN GATE WAS RED ON THE PACKAGE'S OWN TREE

The package carried no published-bytes row for 0.5.2, nor for 0.5.1: 18 rows, the newest of
them 0.5.0. The transfer-scope gate asks whether the version this tree DECLARES has a row once
it is TAGGED, and 0.5.2 was tagged -- so a reader who checked out `v0.5.2` and ran the gate the
package ships got:

    FAIL: v0.5.2 is TAGGED but the record has no published-bytes row for it.
          A reader of that release cannot check the bytes they were given.

0637 fixed the CLASS of that hole: the obligation is now asked of EVERY tagged release from the
first recorded row onwards, and not only of the version the tree happens to declare. A release
that is superseded before its row is written can no longer leave a hole nobody looks at.

### FOUR OF THE PACKAGE'S OWN PROOFS NEVER RAN

The package's release gate ran 13 `-SelfTest` invocations; the repository's runs 20. The four
that were missing -- the family roster, the host requirements, the release freshness and the
transfer scope -- are four gates that PROVE they can go red, and a proof nobody runs is a
comment that rots without saying so. Two of the four had already rotted: the transfer-scope
fault named a line that no longer exists in the record, and all four release-freshness faults
asked their question with the tree's OWN condition, which the tree had just crossed out of.

    the package's release gate    13 -SelfTest invocations
    the repository's             20 -SelfTest invocations
    the four that never ran in the package
        the family roster, the host requirements, the release freshness, the transfer scope

### WHAT THE REPOSITORY NOW HOLDS THAT THE PACKAGE DID NOT

    the NARRATIVE pin        143 in the package    180 in the repository
    the NARRATIVE chapters   0636, 0637 and 0638 are absent from the package
    published-bytes rows     18 in the package     20 in the repository, with 0.5.1 and 0.5.2
    the eighth check         absent from the package's check_goal_checklist.ps1
    T13's criterion          names a file that never held the comparison

The eighth check is the one that makes the class unmissable: every path a "Done when" names
must have EXISTED at the commit its task rides, asked with `git cat-file -e`. Its self-test goes
red on the very defect this release exists to correct.

### AND THE SENTENCE THE PUBLISH WILL MOVE

The READMEs say "The published 0.5.2 artifact imports 92 symbols", and that sentence still names
0.5.2 in THIS release -- deliberately. The registry freezes a version's README at the moment it
publishes, and the import count belongs to the registry's builder toolchain rather than to this
repository: the number cannot be known before the bytes exist. So the sentence moves in the
increment that FOLLOWS the publish, measured on the published artifact -- exactly what increment
0633 did for 0.5.2.

## 0.5.4 -- a `let` pattern could carry a type annotation, and three of the four paths never asked

**WHAT THIS RELEASE IS.** A PATCH version. The analyzer's PUBLIC SURFACE DOES NOT MOVE: no new
family, no new AST node, no new field on a `pub` type -- `SLetDestruct(Array[String], Expr)` is
unchanged, and a `pub` enum gaining a field is a MINOR bump, not a patch. What this release fixes
is a construct the parser could not READ, and the cost of that was paid by every corpus the
analyzer was pointed at.

    0640  a rule that is not reached from every entry point is not a rule, and an
          unreadable file is a silence and not a finding

### THE DEFECT WAS AN ENTRY POINT, NOT A RULE

A `let` may carry a type annotation, and the parser has read one since long before this release:
`let b : Int = a + 1` gives `SLet("b", "Int", ..)`. The RULE was in the parser. What was missing
was the PATH TO IT: the three PATTERN paths -- the tuple, the struct and the constructor -- went
straight from the pattern to `expect(TAssign)`, with no room for a `:` between them.

    let (a, b) : (Int, Int) = p        ACCEPTED by the toolchain, UNREADABLE by the analyzer
    let C(r) : Shape = s               ACCEPTED by the toolchain, UNREADABLE by the analyzer
    let { x, .. } : Point = p          ACCEPTED by the toolchain, UNREADABLE by the analyzer

### AND THE COST OF ONE UNREAD LINE IS THE WHOLE FILE

`riantr/pyroduct` 0.1.5's `evolution/gate.mbt` is 190 lines, and the analyzer stopped at line
113:

    let (objective, causal) : (Objective, CausalPlan?) = match criterion {

MEASURED, before this release:

    PARTIAL  .mbt  read up to line 113, 2 after it not shown  ./pyroduct/evolution/gate.mbt
    SUMMARY  files=77 parsed=76 actionable=0 notices=296 unreliable=2 withheld=0 total=298

and after it:

    SUMMARY  files=77 parsed=77 actionable=0 notices=298 unreliable=0 withheld=0 total=298

An unreadable file is not a FINDING -- it is a SILENCE. The defect was invisible in the report
that reports defects, and it stayed invisible for every increment that scanned this corpus,
because the corpus was not in it.

### AND A PARSER THAT STOPS EARLY ALSO INVENTS

`riantr/moonbit_labeler` 0.2.13's `app_moui/app.mbt:1851` writes the same shape, so until this
release the analyzer stopped there too -- and a parameter in the unread remainder looked UNREAD.
MEASURED BOTH WAYS, rather than argued:

    with 0640's parser change REVERTED   UnusedLocal=701  UnusedParam=1339   (the pin, exactly)
    with 0640's parser change IN PLACE   UnusedLocal=701  UnusedParam=1338

The whole of the difference is that one file. So the fix REMOVED a false positive rather than
adding one: reading more code is what let the analyzer see the read.

### THE SECOND ANALYZER FOUND NOTHING HERE, AND THAT IS WORTH SAYING

`riantr/LunaFlow` 0.1.34 over the same tree reports 43 abstract findings and 0 actionable ones,
and every one of the 43 is an interval-shaped may-alarm rather than a witnessed access. The tool
that reads MORE languages did not find this one, because the construct is a PARSE question and not
a data-flow one -- and no amount of taint analysis will notice a file the front end stopped
reading.

### WHAT ELSE MOVED, AND WHY

    $NOTICE_TOTAL                     24110 -> 24130      the corpus half by 13, the own-source half by 7
    $NOTICE_SPLIT_PRINTED             4021 -> 4034        the corpus half: the notices below the line the parser used to stop at
    $NOTICE_SPLIT_AGGREGATED          20089 -> 20096      this increment's own seven test declarations
    $SELF_FILES                       280 -> 281          this increment's own test file
    $SELF_NOTICES                     test declaration 1800 -> 1807
    $SELF_AGGREGATED                  1970 -> 1977
    $SELF_CALLS                       sites 5611 -> 5619, not-verified 4489 -> 4497
    $SELF_UNCHECKED                   4589 -> 4597
    $SSA_COST                         files 262 -> 263, functions 1436 -> 1437
    $SUPPOFF_PARAM                    1339 -> 1338        ONE false positive removed; see above
    $UNVERIFIED_SPLIT_EIGHT           method 25150 -> 25158, not-verified 35547 -> 35555
    the `moonbit_labeler` corpus row  notices 698 -> 711, total 699 -> 712
    $NARRATIVE_CHAPTERS                181 -> 182
    $LOOP_RULES                       40 -> 41

AND WHAT DID NOT MOVE: `$SELF_PRINTED` (158), `$IFACE_SIG_AVAILABLE` (2943), `$IFACE_SIG_AGREES`
(2282), the `$SURFACE_*` row, `$UNVERIFIED_SPLIT_CORPORA`, `$RAISEQ_REACH`, `$RAISEQ_OTHERS`, the
`$SOUNDINESS_*` row, and the other SIX corpus rows -- including `moonbit_core`, whose own
`parsed=1705` of `files=1766` did not move.

### SETTLED AGAINST THE TOOLCHAIN

`_verify/settle_0640_let_pattern_annotation.ps1`, 5 ACCEPT rows + 1 RECORD + 2 controls, GATE OK.
The first draft of the corpus-shaped fixture was REJECTED by the toolchain with 4014 -- the
SCAFFOLD was wrong, not the claim -- and the settle caught it before the code did.

## 0.6.0 -- the recursion the analyzer could not see, and the reader that had to learn to read

**WHAT THIS RELEASE IS.** A MINOR version, and the reason is a property a user can feel: the
PUBLIC SURFACE MOVED. `pub(all) struct Module` gained a field (`types : Array[TypeDecl]`), and a
`pub` struct gaining a field breaks any consumer that constructs it -- so this is a MINOR bump
(0.5.x -> 0.6.0), not a patch. `src/ast/pkg.generated.mbti` also carries two new public types
(`TypeDecl`, `TypeKind`) and `src/types/pkg.generated.mbti` two more (`TypeGraph`, `TypeCycle`),
beside five new public functions.

**WHAT IT ADDS IS A CAPABILITY**, and it is the one 0647 named and could not deliver: the analyzer
now READS a type declaration instead of skipping it, and a type lens builds the type graph and
asks whether it has a cycle.

    0641  a tagged release with no bytes row is a release nobody can check
    0642  the verdict of a chained verification must be every stage's, not the last one's
    0643  a file that does work must not look like scratch, and a name that promises a file
          is a promise
    0644  a floor is a floor, and the gate that compared it as a mirror was wrong
    0645  the pre-flight and the mutation must read the same text
    0646  a red that cannot be attributed is not a verdict, and a red that cannot be read is
          not a measurement
    0647  the rings the deck never drew, and the recursion the analyzer cannot see
    0648  the recursion the analyzer could not see, and the reader that had to learn to read

### A RECURSIVE TYPE IS LEGAL MOONBIT, AND AN ALIAS CYCLE IS NOT

MEASURED against the toolchain, one shape per case, with a positive control beside it:

    enum Tree { Leaf(Int), Node(Tree, Tree) }        ACCEPTED
    struct Node { left : Node, right : Node }        ACCEPTED
    suberror E { Wrap(E) }                           ACCEPTED
    type A = Int                                     ACCEPTED (Warning 0003, unused type)
    type A = A                                       REJECTED  Error [4155]
        "Found cycle A -> A in `type alias` declaration."
    type A = B  +  type B = A                        REJECTED  Error [4155]
        "Found cycle A -> B -> A in `type alias` declaration."

So "this program has a recursive type" is never a defect in the reader's code, and the family
roster stays at EIGHTEEN: the recursive type goes through the existing DECLARED SCOPE LIMIT
channel -- FParse, the `type` lens, a message that carries the marker -- so it renders `notice:`
and its confidence is `undecided`.

### THE OBSERVATION IS INVERTED

In 0647 a recursive enum and a plain enum produced BYTE-IDENTICAL reports, and that identity was
the proof that the analyzer could not see the recursion at all. Now they differ:

    a recursive enum    notice: recursive type declaration is outside the analyzed subset; its
                        body was not analyzed and the type lens does not model recursive types
    a plain enum        notice: enum declaration is outside the analyzed subset; its body was
                        not analyzed
    a mutual recursion  TWO notices, one per declaration
    an alias cycle      notice: recursive type alias declaration is outside the analyzed subset;
                        the type lens does not model recursive type aliases

### THE READER HAD TO LEARN TO READ, AND TWO OF ITS BOUNDARIES WERE WRONG

    the brackets were counted TOGETHER, so a `]` inside a `(...)` never cancelled its `[`
        -> the payload scan ran to the end of the file
        -> `enum E { V(Array[Tree]) W(@core.Size) }` read as [Tree, Array, W]
        -> `W` is a CONSTRUCTOR, and reading it would have invented the edge E -> W

    the struct field scan stopped only at a COMMA, but MoonBit separates fields by a NEWLINE
        -> `struct Node { left : Node / right : Node }` read as [Node, right]
        -> `right` is the next FIELD'S NAME

A NAME read in the wrong POSITION becomes an EDGE, an edge becomes a CYCLE, and a cycle becomes
a FINDING about a program that has none.

### AND THE ANALYZER COULD NOT READ ITS OWN NEW SOURCE

Two of the four new files were reported PARTIAL with "expected loop variable" -- a tuple-paren
pattern (`for (a, b) in edges`) and a `for` header that `moon fmt` split across two lines. Both
shapes are known limits of the frontend, written down in this tree before this increment. An
analyzer that cannot read its own source has moved its own source OUT of the region it is
checked against -- and that region is the only tree where its output can be compared with a tree
that is supposed to have no defect in it.

### THE PINS THIS MOVED, every one of them MEASURED before it was written

    $SELF_FILES             284 -> 288      four new files under src/
    $SELF_NOTICES           test declaration 1826 -> 1848, enum declaration 35 -> 33,
                            if expression 101 -> 102, and a NEW KIND: recursive type
                            declaration = 6
    $SELF_PRINTED           158 -> 159
    $SELF_AGGREGATED        1996 -> 2022
    $SELF_CALLS             sites 5625 -> 5677, checked 1122 -> 1131,
                            not-verified 4503 -> 4546
    $SELF_UNCHECKED         4605 -> 4649
    $NOTICE_TOTAL           24149 -> 24176
    $NOTICE_SPLIT_PRINTED   4034 -> 4035
    $NOTICE_SPLIT_AGGREGATED 20115 -> 20141
    $UNVERIFIED_SPLIT_EIGHT not-callable 8145 -> 8147, method 25164 -> 25205,
                            not-verified 35561 -> 35604
    $SSA_COST               files 266 -> 270, functions 1439 -> 1457,
                            instructions 9222 -> 9315, declined 6549 -> 6637
    $NARRATIVE_CHAPTERS     189 -> 190
    $LOOP_RULES             48 -> 50

### AND A PIN THAT WAS WRONG

The eight-tree split is the seven corpora PLUS this repository's own source, and the own-source
half moved by +1 printed and +26 aggregated. The first version of that pin added the own-source
half's NEW ABSOLUTE VALUE to the old eight-tree total instead of its DELTA, so it counted that
half twice -- and it did not close: 4193 + 22137 = 26330 against a pinned total of 24176. Nothing
was looking at that, because the corpus stage checks the MEASURED split against the MEASURED
total (both right) and the PINNED split against the MEASURED split (a mismatch, but found
seventy minutes later, in the corpus stage, and reported as "corpus drift": the verdict was right
and the accusation was wrong). The gate now checks the PINS against EACH OTHER, before any stage
runs: with one pin moved by one it is FATAL, exit 1, and zero stages have run.

### AND THE PUBLISHED 0.5.4 IS NOT THIS ANALYZER

MEASURED, by running the published package against the registry and by matching its tree against
this repository's history:

    the published 0.5.4 scans its own shipped source   281/281 parsed, actionable=0,
                                                        notices=2135, unchecked=4597
    and its tree is byte-for-byte the commit d188813    574 of 574 files identical (100%)

and under that release the source moved by

    git diff --shortstat d188813..HEAD -- src/   ->  13 files changed, 2249 insertions(+), 4 deletions(-)

Thirteen files and 2,249 lines -- including the reader's two boundary fixes and a type lens that
does not exist in the published artifact at all. The tests moved with it: 1642 / 1807 / 1642
(js / wasm / wasm-gc) at the release, 1683 / 1848 / 1683 here.

**AND A CORRECTION, because the READMEs carried a statement that was false.** They said the
published 0.5.4 was cut "three comment lines" away from this tree, and that "no behavior moved
with them". That was true when it was written (at 0641) and it stopped being true as the
increments after it moved `src/`, and nothing measured it: the sentence is checked for its
PRESENCE and for the version it names, not for whether its body is still true. It is gone in this
release, because the version is set at this commit and `src/` has not moved under it.

### THE PUBLISHED ARTIFACT, AND THE SENTENCE THAT MOVES AFTER IT

The READMEs say "The published 0.5.4 artifact imports 92 symbols", and that sentence still names
0.5.4 in this release, deliberately: the registry freezes a version's README at the moment it
publishes, and the import count belongs to the registry's builder toolchain rather than to this
repository, so the number cannot be known before the bytes exist. The sentence moves in the
increment that FOLLOWS the publish, measured on the published artifact -- exactly what increment
0639 did for 0.5.3.

The tests are 1683 / 1848 / 1683 (js / wasm / wasm-gc).
## 0.6.1 -- the report is a file too, and the version number was decided by the implementation

**WHAT THIS RELEASE IS.** A PATCH version, and the reason is a property of the PUBLIC SURFACE:
it only GREW. Measured against the bytes the registry serves for `v0.6.0`, file by file: NO
public symbol was removed, `scan` is BYTE-IDENTICAL to the 0.6.0 one, and three symbols were
added (`scan_to`, `scan_artifact_stem`, `scan_report_name`). This repository's own rule is that a
broken public surface is a MINOR and an only-wider one is a PATCH, and the surface did not break
-- so 0.6.1 is the number the implementation earns, and 0.7.0 would have been a bigger number
than the change justified.

**WHAT IT ADDS IS A CAPABILITY**, and it is the one 0655 named: the text report is a FILE too.
`--out <path>` writes it where the reader says, and with no `--out` at all the report lands in
`_build/qa/<name>.md`, where the name is built from the target rather than guessed.

    0649  a release proves its own source by the blobs of its tag, and a gate that names a
          culprit it did not measure sends the reader to the wrong place
    0650  a row in the README that no gate could check, and the tripwire that now watches it
    0651  the tripwire's first run, and the shell that reads an exit code before the branch does
    0652  the core moved, the re-gate says the tree is still fine on it, and a hardcoded size is
          a number the world moves
    0653  the corpus moved while the gate was running, and the gate measured the remedy and then
          threw it away
    0654  the toolchain's core moved under the corpus, and five stages said so in five different
          numbers
    0655  the report is a file too, and the stdout is not allowed to notice
    0656  the version number was decided by the implementation, and so the implementation changed
    0657  the corpus moved again, and the remedy was printed whole

### THE STDOUT DID NOT MOVE, AND THAT IS THE POINT

The report is a second surface now, so the question is what happened to the FIRST one. Measured by
comparing the bytes of the build before `--out` with the bytes of this one, over the same tree:

    the old build's stdout        676 bytes
    this build's stdout           676 bytes        IDENTICAL
    the report file               676 bytes        == the stdout, byte for byte

Not "the same content": the same BYTES. `--out` takes a path, and the path is announced on
STDERR (`OUT\t<path>`), because a line on stdout would have changed the bytes a reader's script
reads. The MMD path is the other way round and stays on stdout, because those bytes are already
published. And the claim "the file is the stdout" has a SCOPE: it is true of the plain form
(676 = 676) and it is FALSE when `--mmd` is used at the same time (stdout 692, file 680).

TWO NEGATIVE CONTROLS, because a feature with only a positive control is a feature nobody
checked:

    `--out` with no value      stdout is exactly one line: `ERROR --out needs a path`
    `--out` onto a file's path stdout is the full 676 bytes, and the error is on stderr
    a fresh directory          `_build` is not even created

### THE SCAN RECORD, AND WHY IT NAMES 0.6.1 BEFORE 0.6.1 EXISTS

The READMEs publish a measurement of `riantr/LunaFlow@0.1.40` taken with a PUBLISHED analyzer, and
two gates hold the pin, the capture and the two READMEs to each other. The analyzer's version in
that record is PINNED TO `moon.mod`'s, by two independent gates: the version-reference check
demands that every `moonbit_static_analysis[@_]<v>` in a shipped document names `moon.mod`'s
version, and the scan-record check demands that both READMEs quote the pin's analyzer. A release
that bumps `moon.mod` therefore needs a capture OF THAT VERSION BEFORE THE PUBLISH -- and the
published 0.6.1 does not exist until the publish.

So the 0.6.1 capture was taken with THIS TREE'S OWN BUILD, and it was CALIBRATED against the
published artifact instead of being trusted:

    the committed capture, published 0.6.0 over 0.1.40   427 report lines
    the published 0.6.0 artifact, run again now         427 report lines   IDENTICAL
    THIS TREE'S OWN BUILD over the same corpus          427 report lines   IDENTICAL

Three runs, three identical report bodies: the analyzer's behaviour on this corpus did not move,
and for this corpus the local capture and the published capture are indistinguishable. The
increment AFTER the publish re-captures with the PUBLISHED 0.6.1 and compares, which is the same
ritual 0650 described for the corpus side.

AND THE FULL GATE DOES NOT GO GREEN ON THE RELEASE COMMIT, AND IT IS NOT SUPPOSED TO. Its own
header writes the order down: (1) the local gate -- the corpus pins and the own-source
self-scan -- is what has to be green BEFORE the version is bumped; (2) bump `moon.mod`, sync
the READMEs, commit, tag, push the tag, and CI publishes; (3) THEN the stage that scans the
version that was just published. MEASURED on this release, the full gate on the release
commit ABORTED at that stage:

    === published package self-scan ===
    ABORT: the scan produced no output. That is not a clean scan.

because 0.6.1 had not been published yet, so there was nothing for it to scan -- it reads the
PUBLISHED package, and the publish is what step 2 ends with. The header names this case
exactly ("a run that aborts here has NOT found a defect: it has found an ordering fact"), and
it also says that the corpus comparison after it is gated on the failure, so the aborted run
leaves the pins UNMEASURED and the remedy is to run them with `-SkipMutations` rather than to
read the abort as a regression. That is what was done, and the local gate on this tree is
GREEN.

The live registry probe would have been red as well, for the same reason: the registry serves
0.6.0 until this release publishes, and that red is the tripwire 0650 built -- it prints the
candidate remedy, and the next increment turns it green.

AND THE READMEs SAY "published" ONE COMMIT EARLY, which is a trade and not an oversight. The word
is true of the artifact this release publishes -- the registry freezes the documents with the
bytes, so the published 0.6.1 carries a statement that is true the moment it exists. The commit
BEFORE the publish carries it one step ahead, because the two gates that pin the record's
analyzer to `moon.mod`'s version leave no tree in between: put the documents on 0.6.0 and the
version-reference check fails, put them on 0.6.1 and the scan-record check fails until the
registry serves 0.6.1. Both were MEASURED, on a scratch copy, before this release was cut.

AND THE PUBLISH HAPPENED, AND THE COMPARISON WAS RUN. The registry now serves 0.6.1, and the
PUBLISHED artifact over the published corpus gives a report body that is byte-for-byte the 427
lines this tree's own build gave before the publish -- so the local capture is RATIFIED by the
published one, and the fixture in the tree now carries the PUBLISHED capture, because the
evidence has to be evidence of what a READER gets. The pin's fields did not move: same
analyzer, same corpus, same numbers. And the word "published" in the READMEs is no longer one
commit early: the registry froze the documents with the bytes, and the bytes exist.

AND THE PUBLISH MOVED A SENTENCE IN THE DOCUMENTS, and the increment after the publish is the one
that moves it. The two READMEs said "The published 0.6.0 artifact imports **92** symbols", and that
was true when the release commit froze them -- the registry freezes a version's documents with its
bytes, and the import count belongs to the registry's builder toolchain rather than to this
repository, so the number cannot be known before the bytes exist. The bytes exist now, and they
say something else: MEASURED, the published 0.6.1 artifact imports **93** symbols from
`moonbitlang/async`, this tree's own release build imports **93** as well -- the two sets are
IDENTICAL -- and the contract is still **94**, the one wider symbol being
`thread_pool/make_fsync_job`, which an older artifact needed and the toolchain still provides. The
sentence now says 0.6.1 and 93, measured off the bytes, and the gate that read the old sentence
red in three places at once is green on the new one.

AND THE SCOPE OF THE ANALYSIS AND THE SCOPE OF THE REPORT ARE ONE SWITCH IN THIS TREE, and only
one of them may be turned. MEASURED on this tree's own source: the plugin's bridge is a
single-file surface with an EMPTY cross-file symbol table, and on `src/sa/main.mbt` it answers
29 findings -- 18 notice/ParseError, 8 notice/UndefinedName, 1
warning/UnusedLocal, 2 warning/UnusedParam -- while the TREE scan of the same file answers
`defects=0 notices=18`, and all 7 distinct names the bridge calls unbound are
declared by that package's own files. A "no visible binding" finding is a statement about the
symbol table the caller gave, so an empty table turns every cross-file name into a notice that is
neither a defect nor an absence. The one scope knob this scanner has, `--exclude`, is described in
9 lines across 6 files in this tree and the descriptions do not agree; measured over four scans, it moves
the PRIVATE-name table (2163 -> 1997 names) while leaving the INTERFACE table alone
(141 types / 713 values), because it prunes the file list the private table is built from
and not the walk the interface table is built by -- so it is a filter on the ANALYSIS, not on the
report. And the cost measurement says a resident worker is the wrong next step: 1600 functions
cost 32.5 ms more than 40, which is below this host's own run-to-run spread, so the fixed
cost is the whole cost and batching N files into ONE request amortizes it. No analyzer behaviour
and no public interface changed in this increment.

AND THE DOCUMENTS WERE AUDITED, LINE BY LINE, against the two mooncakes pages this
repository is measured next to -- `capnp@0.1.0` and `discord@0.10.0` -- and the audit
found twelve defects, all of the same shape: a statement in a shipped document that had
stopped being true, and nothing in the gate looking at it. Six came from reading the two
files line by line, five from comparing the two files with each other, and one from
comparing every output block in them with what the CLI actually prints. The sum the two
READMEs published over the seven pinned corpora, "30,340 unchecked calls against 31
actionable findings", was EXACTLY the sum of the pins at 0615 and is now 30,288, because
`moonbit_core` moved -- and the corpus stage compares the pins with a live scan and never
looks at the READMEs, so that number could not go red. It is now DERIVED: the README gate
adds up the seven `unchecked=` and the seven `actionable=` out of the pin table and asks the
documents whether they say what the pins say, the way the census total already is. The
READMEs also asserted, as a present-tense fact, that an interface file "gives a name and
never a parameter list" -- a sentence this README itself calls WRONG in another section, and
which the CHANGELOG's 0.4.37 section must keep because that is what the tool said then; the
assertion form is now banned in both READMEs and the correction is required. Their CI list
named `moon test --target js --deny-warn` and omitted the wasm run that the workflow
file's own comment says is "the OTHER HALF of the SUITE", so it described a gate this
repository does not use. The proof paragraph published a historical measurement -- 21/21
goals VALID on 2026-10-03 -- with no scope on the date, next to a paragraph saying that on
the toolchain of 2026-11-20 the same goals come back 20 `unsat` and one `unknown`; it is
now dated. "Those 88 gates" sat two paragraphs after "89 mutation gates" and was wrong. And
the 827/314/513 taint-shape figure was a 0588 measurement whose counting rule was never
written down and whose corpus set no longer exists in full, so it now says what it is -- a
record of that measurement -- instead of reading as today's. Three habits of the reference
pages were adopted: a front-loaded capability-and-boundaries table with the out-of-scope
rows written down, a "what these commands do not prove" section, and the demo's expected
output pointed at `src/cli/SKILL.md`, whose every line the CLI-output gate checks against
what the CLI actually prints. A second pass compared the two files with EACH OTHER and found
five of them: the Chinese README said 4,546 where its own table and its own percentages said
4,538; it said `count=8330` where the measured run says `count=8390`; both files said "The
other 12403" where the tool prints "The other 12307"; the Chinese host section had
collapsed the toolchain's TWO layers and so never mentioned the 288 `moonbit_rt_*` names or
the one no core declares; and the Chinese provenance section had lost the paragraph about
the text report carrying the same four fields under the same stem. A third pass compared every
output block in the two files with what the CLI actually prints, and it found the sharpest of
the twelve: both READMEs paste the demo's output for one sample, and that paste had been saying
`2:10 - error: undefined variable 'missing' (UndefinedName) [structural+type+behavior]` since
2026-10-15, while the tool prints `2:10 - notice: ... [structural+type+behavior, MSA-002, low]`.
The severity is not cosmetic: an unresolved name may be a cross-file value, which the analyzer
deliberately does not call a defect -- and the READMEs' own table says so three hundred lines
above the paste. The gate built in 0620 to hold `src/cli/SKILL.md` to the tool read ONE
document; it now reads all three, selecting a README's output block by the marker the CLI itself
prints, and it was shown to go red three ways: the English README wrong, the Chinese README
wrong, and the marker deleted, which would have made the gate quietly blind. The three numbers
above were measured, not guessed: the same command the corpus stage runs, over the pinned
`moonbitlang/core`, reproduces the pin's SUMMARY byte for byte. No analyzer behaviour and no
public interface changed in this increment.

AND THE SHIPPED DOCUMENTS WERE AUDITED AGAINST WHAT THE SCANNER PRINTS, AND THAT FOUND THE
SAME SHAPE OF DEFECT IN THREE PLACES. The two READMEs and the root `SKILL.md` each paste a
block of the scanner's own output, and nothing was reading those blocks: the CLI-output gate
reads the demo block, the links gate reads the numbers, and neither asked whether the lines
around the numbers were lines the tool prints. All three had drifted -- the shape had moved
(no `unchecked=` field, a `SUMMARY` missing its third clause), the severity had moved
(`12:3 - error: ... (UndefinedName) [behavior]` where the tool prints `notice:` with the family
id and the confidence in the tag), and the two READMEs showed a scanner block whose `SUMMARY`
said `notices=212` next to a `NOTICES` table that said `notices=14081`, while the prose between
them said the two were one number. The blocks are now ONE scan of the pinned
`moonbitlang/core` corpus, with repository-relative paths so the lines are the same on any
machine, and a new gate re-scans that corpus and holds every one of those lines to the
scanner's own output -- and asks whether the `SUMMARY` and the `NOTICES` table in one document
are the same scan. It was shown to go red against the documents as they were at the previous
commit: 31 problems, and each of the three red on its own; and its own self-test shows it
catching a moved severity, a second scan's number, and a deleted block -- which is the way a
gate goes quietly blind. No analyzer behaviour and no public interface changed in this
increment.

### THE MEASUREMENT THIS RELEASE SHIPS

Taken on the published corpus `riantr/LunaFlow@0.1.40` with the analyzer of this release:

    files 78, parsed 75 (96.1%), actionable 3, notices 689, unreliable 39, withheld 0,
    unchecked 2899, total 731, notparse 3
    the three actionable findings are in fixtures/eva_demo/lib.mbt
    the largest raw-finding file is src/app/model.mbt, at 47
    `moon check --target all` over that tree: 93 warnings, 0 errors

### WHAT IS NOT CLAIMED

`scan` and `scan_to` have NO unit test of their own. What IS covered is measured: the four path
functions have tests, the CLI's `--out` contract is covered by two gate segments, and the public
surface was compared byte-for-byte against the `v0.6.0` tag. What is NOT covered is the entry
point itself, and this entry says so rather than implying otherwise.

## 0.7.0 -- sixty-seven projects, fifteen language shapes, and a version number the implementation earned

**WHAT THIS RELEASE IS.** A MINOR version, and the reason is a property of the PUBLIC
SURFACE: it BROKE. Measured against the bytes `v0.6.1` shipped, file by file:

| interface file | removed | added |
|---|---|---|
| `src/ast/pkg.generated.mbti` | none | `EChar(String)` in `pub(all) enum EKind` |
| `src/lexer/pkg.generated.mbti` | none | `TChar(String)` in `pub(all) enum Tok` |
| `src/parser/pkg.generated.mbti` | none | `collect_declared_names_with_ctors` |

NO public symbol was removed, and 0.6.1's rule ("a broken public surface is a MINOR, an
only-wider one is a PATCH") would have read this as a PATCH -- and that reading would have
been WRONG. "Nothing was removed" is not the same claim as "nothing broke": a consumer that
matched `EKind`'s twenty-seven variants EXHAUSTIVELY stops compiling the moment a
twenty-eighth exists. MEASURED, in the interface file a consumer imports
(`src/ast/pkg.generated.mbti`): `EKind` published 27 variants at `v0.6.1` and publishes 28
at this commit -- `EChar(String)` is the one that was added, and nothing was removed.

MEASURED, with the toolchain as the oracle -- two packages, one `pub(all) enum`, one
consumer in the other package:

    the consumer matches all three variants            -> compiles
    the consumer matches two of the three               -> Error 0011 partial_match ("C(_)")
    the enum grows a fourth variant and the consumer
    still matches the old three                        -> Error 0011 partial_match ("D(_)")

MoonBit requires an EXHAUSTIVE match on an enum imported from another package, so the third
row is the shape of a consumer that stops compiling. That is the same shape as 0.6.0's "a
`pub` struct gaining a field breaks any consumer that constructs it" -- so this is a MINOR
(0.6.x -> 0.7.0), and 0.6.2 would have been a number the implementation had not earned.

AND THE PUBLIC SURFACE IS A CHOICE, so the choice was examined before the number was picked.
The two variants cannot be hidden: the analyzer's own packages (`src/parser`, `src/walk`,
`src/types`, `src/interp`, `src/flow`) construct and match them, so the constructors have to
be public to them -- and a public constructor of a published package is public to every
consumer of that package. The alternative (keep the constructors private, reach them through
factory functions) would move every `match` on `EKind` and `Tok` in five packages with it,
which is a refactor of the analyzer's core and not of its release.

### THE CORPUS, AND THE FACT THAT IT WAS NOT TOUCHED

    67 directories, 67 MoonBit projects (no exclusion)
    1,077 .mbt   285 .mbti   33 .mbt.md   =  1,395 files the scanner reads
    16 git repositories   289 packages   67 with a moon.mod

The corpus was READ-ONLY for the whole round, and that is a measured claim and not a promise:
every project's source digest was compared before and after, and all 67 matched
(`ALL_SOURCES_UNCHANGED = True (same=67 changed=0 projects=67)`) -- with a NEGATIVE CONTROL,
because "the digests did not change" is only a measurement if a change CAN change them: on a
scratch copy, one line was edited and the digest was required to move (it did).

The compiler is the ground truth for the corpus as well: `moon check --no-mbti` over each
project gives exit 0 for 61 of them, exit 1 for 4 (`moonbit_ExploitProtection` 0029;
`moonbit_Themida`, `moonbit_WireShark`, `moonbit_pydbg` 4015) and exit -1 for 2
(`moonbit_ACG`, `moonbit_KuiwanCodeSecurity` -- "not in a Moon project", which is a BOUNDARY
and not a defect, and is therefore a column of its own).

### WHAT THE CORPUS MEASURED

Three different numbers in a report are three different questions, so they are counted
apart. Every number below is counted out of the scan artifacts, not typed in:

| | the release artifact of 2026-12-03 | this release | change |
|---|---:|---:|---|
| `SUMMARY.actionable` | **39** | **12** | **-27 (-69.2%)** |
| `METRICS findings.high` | 39 | **12** | -27 |
| `METRICS findings.low` | 88 | **2** | -86 |
| **the rows the reports print, high + low** | **127** | **14** | **-113 (-89.0%)** |
| `METRICS findings.undecided` (declared scope limits) | 6,256 | 6,269 | +13, and NOT a defect |
| `files` / `parsed` | 1,395 / 1,362 | 1,395 / **1,364** | **two more files understood** |

ZERO new findings: the per-project diff of the two rounds is FIXED 113 / ADDED 0.

AND THE FOURTEEN THAT REMAINED were read in the source, one by one:

| family | count | what they are |
|---|---:|---|
| `UnusedLocal` | 5 | an unused `for` loop variable, read and confirmed |
| `UnusedParam` | 4 | an unused parameter, read and confirmed |
| `DeadStore` | 3 | a value written and never read on any path |
| `UndefinedName` | 2 | a deliberately broken test fixture |

### THE SIX INCREMENTS

**0664 -- AN AMBIENT NAME WITH A READABLE SIGNATURE IS A CHECKED CALL.** The ambient table
typed every name it held as `TUnknown`, so a call to one resolved to "a value whose type we
could not determine" -- the `not-callable` class, which can never be checked, because there
is no signature to check the arguments against. The signature was often readable all along: a
`.mbti` declares the parameter list, the reader keeps it, and the table can say how many
arguments the callee takes. MEASURED on a 41-project corpus (1,156 files, 23,394 call
sites): 1,088 of the 3,897 `not-callable` sites name one of 31 ambient names the toolchain's
own core interfaces declare with a signature (`println` 473, `ignore` 234,
`Array::make` 88, `FixedArray::make` 70, `Bytes::from_array` 61, `Map::new` 28, and 25
more). Those 1,088 were calls the analyzer COULD have checked and did not.

**0665 -- EIGHT SHAPES, EACH ONE SETTLED WITH THE COMPILER.** `letrec` / `and` mutual
recursion groups; the character literal as its own node; five families of interpolation
(hyphenated alias, spaced labelled argument, lambda parameter, qualified path, hexadecimal
literal); and a type alias with type parameters in a `.mbti`. Each shape was settled with
one file and one compiler verdict before a line of the analyzer moved -- and each fix was
measured on the corpus: 78 false positives gone, **ADDED 0**.

**0666 -- SIX MORE SHAPES.** A hyphenated alias; `new` is not a reserved word; a string
interpolation nested in a string interpolation; a binding collector missing an `EBin` arm; a
`loop` expression with no production; and a public enum constructor from another package.
17 tests and a settle gate (`_verify/settle_0666_corpus_shapes.ps1`, 22 lines).

**0667 -- THE KEYWORD TABLE, SETTLED AT 37 WORDS x 4 POSITIONS.** Exactly three words were
accepted by the compiler in all four positions -- `or`, `init`, `finally` -- and all three
were deleted from the table. `finally` is not a clause of THIS toolchain at all:
`try { 1 } catch { _ => 2 }` is ACCEPTED and the same code with `finally` is REJECT 3002.
And the old comment on those entries -- "they never bind in any corpus file" -- was FALSE:
`let init = ...` occurs 8 times in the corpus (EVA `syntax/parser.mbt:370`; Kuiwan
`dataflow.mbt:120` and `frontc/parser.mbt:1571,1896,1924,2250`; PlatformIO `args.mbt:20`;
Themida `chacha20.mbt:63`). The corpus-side count did not move (FIXED 0 / ADDED 0), because
the defect was not on the corpus -- and that is said here instead of being read as "nothing
was fixed".

**0668 -- THE SAME TABLE, BUT AT ITS SITES.** The table is read in FOUR places
(`src/lexer/lexer.mbt:1473` `flush_interp_name`; `src/parser/parser.mbt:5251`
`pattern_binding_at`; `:5302` `rest_binding_at`; `:5366` `is_binding_head_name`), and 0667's
census had only adjudicated the first two -- the shapes it happened to write down did not
correspond to the other two sites, so those two were never decided by anything. 0668 decides
them (compiler verdicts, one file per site), adds 7 guards and an 18-line settle gate. Not
one line of analyzer source changed.

**0669 -- A MEASUREMENT THAT SAYS "DO NOT CHANGE", AND THE HONEST PART OF IT.** The `new`
silence had one candidate explanation left: the toolchain's core interfaces are indexed as
ambient names, and a WIDE index of them silences a name that should not be reported. So it
was measured, on a COPY of the analyzer (11,402 files, 108.6 MB) whose only difference is one
line (`src/sa/main.mbt`: the core index turned off), and the corpus was rescanned with it:
**FIXED 0 / ADDED 3** -- and all three of the new findings are FALSE POSITIVES (two
`undefined name 'CreateOrTruncate'`, which is the unit constructor of `CreateMode` in
`moonbitlang/async/fs`; one `unknown type 'Logger'`, which is `moonbitlang/core/builtin`).
So the wide core index suppresses ZERO true findings on this corpus, the verdict is **no
change**, and the increment that decides it changed no source line at all.

AND THE `new` SILENCE WAS EXPLAINED, not patched: it is not a second keyword table but the
toolchain's core interface environment-name table, which holds **363** bare names (307
top-level, 56 trait members). `core/buffer` declares `pub fn new(...)` bare;
`core/range` declares `pub fn[T : Step] iter(...)` bare (the type parameter sits between
`fn` and the name, which the first census's regular expression missed); `core/async/http`
declares `pub fn get(...)` bare; `to_string` is a trait member.

### WHAT IS NOT CLAIMED

* "ADDED 0" holds for THESE 67 projects and THIS set of commands. It is not an extrapolation.
* F6 (a public enum constructor is visible tree-wide) LOSES a true positive, and it is
  written in the open: the compiler rejects a constructor from a package that was never
  imported, and the analyzer accepts it. The trade was measured, not guessed.
* 0669's "do not change" is a measurement over THIS corpus, not a proof. The direction of
  narrowing an ambient table is false positives, and a change with no measurable benefit is
  not made.
* The published 0.7.0 artifact does not exist at the moment this section was written. The
  registry freezes the documents with the bytes, so the scan record is captured with THIS
  tree's own build and calibrated against the published artifact -- and the row is
  re-measured against the published bytes after the publish.

### THE SCAN RECORD, AND WHY IT NAMES 0.7.0 BEFORE 0.7.0 EXISTS

The READMEs publish a measurement of `riantr/LunaFlow@0.1.40` taken with a PUBLISHED analyzer, and
two gates hold the pin, the capture and the two READMEs to each other. The analyzer's version in
that record is PINNED TO `moon.mod`'s, by two independent gates: the version-reference check
demands that every `moonbit_static_analysis[@_]<v>` in a shipped document names `moon.mod`'s
version, and the scan-record check demands that both READMEs quote the pin's analyzer. A release
that bumps `moon.mod` therefore needs a capture OF THAT VERSION BEFORE THE PUBLISH -- and the
published 0.7.0 does not exist until the publish.

So the 0.7.0 capture was taken with THIS TREE'S OWN BUILD, and it was CALIBRATED against the
published artifact instead of being trusted:

    the committed capture, published 0.6.1 over 0.1.40   429 lines, 32,721 bytes
    the published 0.6.1 artifact, run again now         429 lines, 32,721 bytes
    THIS TREE'S OWN BUILD over the same corpus          430 lines, 32,796 bytes

The two published runs differ in EXACTLY two lines -- the scratch directory the fetch message
names -- so the corpus has not moved and the published artifact has not moved. And the extra line
the third run carries -- the one that takes it to 430 against the published build's 429 -- IS the
toolchain's core index saying so:

    IFACE	indexed the toolchain's own core interfaces: C:\Users\31379/.moon/lib/core
    IFACE	types=414	values=3654	(dirs=2)     (the published build: types=105 values=473 dirs=1)

SO THE RECORD'S FINDINGS DID NOT MOVE: files 78, parsed 75, actionable 3, notices 689, unreliable
39, withheld 0, total 731, and the three actionable findings are still all in the corpus's own
`fixtures/eva_demo/lib.mbt`, with the product source (`src/`) still at zero. What moved is
`unchecked`, 2,899 -> 3,023 -- and that is the core index accounting for it: more names resolve,
so more call sites are visited, and a call site whose callee has no readable signature is
counted as not verified. The pin moves that one field and nothing else.

AND THE FULL GATE DOES NOT GO GREEN ON THE RELEASE COMMIT BEFORE THE PUBLISH, and it is not
supposed to. Its own header writes the order down: (1) the local gate -- the corpus pins and the
own-source self-scan -- is what has to be green BEFORE the version is bumped; (2) bump `moon.mod`,
sync the READMEs, commit, tag, push the tag, and CI publishes; (3) THEN the stage that scans the
version that was just published. The increment AFTER the publish re-measures the record against
the published bytes and revises the documents from the result.

### THE CORPUS'S ACTIONABLE FINDINGS, AND THE ONE THIS RELEASE ADDS

`moonbit_core`'s actionable count moved **29 -> 22**, and the move was settled by the
COMPILER, not by an opinion. The eight findings the published 0.6.1 reported are all FALSE
POSITIVES of that analyzer, and each was checked against the compiler (MEASURED on a COPY
of the corpus -- the pinned one is read-only):

* `bigint/bigint.mbt:399,401` -- `unsupported operand types for '+': 'int' and 'str'`. The
  second operand on that line is a **Char** literal, and `Int32 + Char` is legal MoonBit.
  With `'0'` changed to `"0"` the compiler rejects that EXACT line ("has type : String,
  wanted : Int"), and with the Char literal the package checks clean. So the published
  analyzer mistyped a Char literal as a String.
* the other six -- `==` on arrays (`'[int]' and '[int]'`, `'[Unknown]' and '[Unknown]'`) in
  `diff/quickcheck_test.mbt`, `immut/vector_map/quickcheck_test.mbt` and
  `queue/quickcheck_test.mbt` -- the whole corpus checks CLEAN (`moon check --no-mbti
  --target all`, 0 errors), so the published analyzer could not read the `==` signature and
  claimed a mismatch that is not there.

AND THE ONE THIS RELEASE ADDS is a false positive too, and it is written in the open:
`bigint/decimal_wide.mbt:111` -- `unsupported operand types for '*': 'fn one (signature not
read)' and 'fn one (signature not read)'`. `one` is a package-level `let one : BigInt`, and
`divisor * divisor` is legal (that package checks clean, 0 errors). The analyzer's own
`is_const` guard types a cross-file `const` as "not callable, and therefore absorbing" --
a guard it added for exactly this shape -- but a cross-file package-level **`let`** is not
covered by it, so the callee became an `fn <name> (signature not read)` and the
multiplication fired. It is ONE finding on ONE corpus, it is a KNOWN false positive, and it
is not a claimed true one.

AND THE CORPUS MOVED WHILE THIS RELEASE WAS BEING CUT, and the live stage says so out loud
instead of letting it pass. MEASURED, `check_lunaflow_scan.ps1 -Live` on this tree:

    the capture, the pin and both READMEs    agree, field by field
    the live scan                            cannot run: `moonx ...@0.7.0` -> "Prebuilt wasm
                                             asset does not exist" -- so the record was NOT
                                             re-measured (exit 2 is UNKNOWN, not a failure)
    the latest of riantr/moonbit_static_analysis  0.7.0  FAIL -- the registry serves 0.6.1
    the latest of riantr/LunaFlow                  0.1.40 FAIL -- the registry serves 0.1.43

The FIRST red is the release order itself: 0.7.0 does not exist on the registry until CI
publishes this tag. The SECOND is the world moving: LunaFlow 0.1.43 was published at
2026-12-06T13:56:31Z, DURING this session, so the record's corpus is no longer the latest.
And the gate prints the candidate it measured, which is its own remedy:

    $LUNAFLOW_SCAN = 'analyzer=0.6.1|corpus=0.1.43|files=88|parsed=85|pct=96.5|actionable=3|notices=777|unreliable=39|withheld=0|unchecked=3122|total=819|notparse=3|src_actionable=0|defects_in=fixtures/eva_demo/lib.mbt|top_file=src/app/model.mbt|top_findings=47'

That candidate was measured with the PUBLISHED 0.6.1, so it is not what this release's record
must say: the record names the analyzer version in `moon.mod`, and 0.7.0 is not on the registry
until the tag is pushed. The increment AFTER the publish re-measures the record against the
published 0.7.0 bytes AND against the corpus the registry serves THEN, and revises the
documents from the result -- which is the order this file's own header writes down.

### THE RELEASE GATE FOUND TWO OF ITS OWN FIXTURES BROKEN BY THIS RELEASE

The full gate ran on the release commit and it went red on exactly two stages -- `mutate:0413` and
`mutate:0461` -- and both were the gate's OWN anchors, killed by this release's own source changes.

* **0413 N6** -- the anchor was `    | "init" => true`, the last row of the keyword table. Increments
  0667/0668 took `new` and `init` OUT of that table -- both are ordinary names, and `let init = 1` is
  ACCEPTED by the toolchain (the measurement is in the table's own comment) -- so the row the anchor
  named no longer exists. MEASURED: **1** site in v0.6.1's tree, **0** now. The pre-flight said so:
      PREFLIGHT MISS: N6 self is not a keyword  (src\lexer\lexer.mbt)
  and the gate ABORTED the whole gate without running a suite.
* **0461 M2** -- the anchor was the arming statement PLUS the closing brace. Increment 0666 put
  `enum_public = pub_pending` and its comment BETWEEN them, so the two-line anchor no longer matched.
  MEASURED: **1** site at v0.6.1, **0** now. Same verdict, same abort.
* **0413 N5** -- this one only appeared AFTER N6 was fixed and 0413 was re-run: a gate that aborts on
  the first missing anchor never runs the rows behind it. This release added the list-EQUALITY rule,
  and it reads the SAME text as the arm of `ty_assignable` the row names. MEASURED: **1** site at
  v0.6.1, **2** now -- and the harness replaces EVERY occurrence, so the row perturbed BOTH sites, the
  mutated source did not compile, and the row reported
      N5 TList assignability   COMPILE-ERR   0   KILLED   no Total tests line
  where it wants KILLED.

**NONE OF THE THREE ROWS WAS RETIRED.** The code each row mutates is still there, and the harness's own
instruction is to re-anchor a row onto the site it names -- retiring a row would drop the coverage
silently, and loosening the pre-flight would change the contract. So the anchors MOVED:

| row | the old anchor | the new anchor | after |
|---|---|---|---|
| 0413 N6 | `    \| "init" => true` | `    \| "and" => true` -- the table's last row now | KILLED, 2 of 1908 red |
| 0413 N5 | `(TList(a), TList(b)) => ty_assignable(a, b)` | the same, carrying the end of the line | KILLED, 2 of 1908 red |
| 0461 M2 | the arming + the closing brace | the arming statement itself | KILLED, 11 of 1737 red, named test confirmed |

and the two gates are green again, each re-run on its own:

    mutate_0413.ps1   exit 0   "6 killed, 0 expected survivor(s), of 8; every restore verified byte-identical"   GATE OK: 0.4.13 mutation gate
    mutate_0461.ps1   exit 0   "4 killed, 0 expected survivor(s), of 4; every restore verified byte-identical"   GATE OK: 0461

### THE CORE MOVED WHILE THIS RELEASE WAS BEING CUT, AND THE RE-GATE SCRIPT HAD THREE DEFECTS OF ITS OWN

The registry published a newer core on 2026-12-07 -- `0.1.20261207+ca74ebe6d`, whose own
`moon.mod` says `1.0.0-rc2+ca74ebe6d` -- and the gate's `newest core` stage said so out loud
instead of letting the release through:

    the registry publishes: 0.1.20261207+ca74ebe6d
    the tree was re-gated on: 1.0.0-rc1+3c0520448
    FAIL: the registry publishes a newer core (ca74ebe6d), and this tree was re-gated on 3c0520448.

THE FIX IS THE RE-GATE, and the re-gate is what that stage names. MEASURED on a COPY of this
tree -- a re-gate must not touch the tree it re-gates -- with `moon 0.1.20261207 (454d7df
2026-12-07)` and core `1.0.0-rc2+ca74ebe6d`: `update`, `check --deny-warn`, `fmt --check`, the
js and wasm and wasm-gc test runs and both wasm builds -- ALL EIGHT GREEN:

    REGATE OK: the tree builds and tests on moon moon 0.1.20261207 (454d7df 2026-12-07)
               with core 1.0.0-rc2+ca74ebe6d.

The tree did NOT have to be fixed for this core, and NOT ONE LINE OF `src/` CHANGED.

AND THE COMPILER'S ROW DID NOT MOVE, measured on BOTH cores over the SAME fetched tree
(`riantr/LunaFlow@0.1.40`): **93 warnings / 0 errors** under `1.0.0-rc1+3c0520448`, and **93
warnings / 0 errors** under `1.0.0-rc2+ca74ebe6d`. So the READMEs' row did not have to be
revised and the capture did not have to be re-taken -- the compiler says the same thing about
the same tree under both cores. The pin `$CORE_REGATED` moved from `1.0.0-rc1+3c0520448` to
`1.0.0-rc2+ca74ebe6d`, and it is the only pin that moved.

AND THE RE-GATE SCRIPT ITSELF HAD THREE DEFECTS, all measured on 2026-12-07:

* **A warm cache kept a stale toolchain.** The toolchain was downloaded only when
  `bin\moon.exe` was MISSING, so a second run in the day tested whatever the cache happened to
  hold while the core beside it was refreshed -- and the verdict line then named a toolchain that
  is not the one CI installs. MEASURED: the toolchain archive carries NO core (276 entries, 0 of
  them under `lib/core/`), so the toolchain and the core are two separate artifacts; the cached
  archive was 94,358,539 bytes against the server's 94,716,577.
* **The resume spliced two different artifacts.** `curl -C -` appended the new bytes to the
  smaller cached file. SHOWN, not argued: against a server that speaks RANGE, resuming a
  400-byte file of ANOTHER artifact produced a 1000-byte file with the right LENGTH and the
  wrong CONTENT -- neither artifact -- while the fixed `Get-File` produces the served artifact
  byte for byte.
* **The installed program was never tied to the archive**, so a warm cache could run a toolchain
  out of an archive the server had moved on from. MEASURED: the archive's central directory
  carries every entry's size (`bin/moon.exe` is 12,554,752 bytes in the archive and on disk), so
  the two can be compared for free.

The fixed script says WHICH artifact it has, and -- when it could not ask the server -- says THAT
IT DID NOT ASK. The stale-archive branch was exercised in the POSITIVE direction (the cached
archive IS the server's, 94,716,577 bytes, and the installed `moon.exe` IS the archive's copy,
12,554,752 bytes); its NEGATIVE direction was not exercised end to end, because the download link
currently serves about 4 KB/s (MEASURED: 81,920 bytes in 20 s) and a full re-download would take
hours. That is stated here rather than implied.

### THE GATE FOUND A PIN THAT HAD NOT MOVED, AND EVERY DOCUMENT THAT SHIPS WITH IT

A run of the gate went red on exactly ONE stage, and that stage is about the
ANALYZER'S OWN OUTPUT -- not about the corpus, not about the toolchain, and not
about this tree's own source:

    === per-function census vs pinned baseline ===
      [DRIFT ] moonbit_core     actionable pinned 46, actual 38; demoted pinned 16, actual 16
      FAIL: total 39, pinned 47.
      -> FAILED, 94s

    RELEASE GATE FAILED: perfunction-census

THE PIN WAS RIGHT AND THE ANALYZER HAD MOVED. MEASURED on the same corpus
(`moonbitlang/core` 0.1.20261126+3c0520448), with the same toolchain on this
machine (`moon version` says `moon 0.1.20261126 (ccd306a 2026-11-26)` -- the
re-gate of the newer core ran on a COPY, so the local toolchain did NOT move),
with the analyzer built from this tree:

    the census total            47 -> 39
    moonbit_core                46 -> 38
    family C                    6 -> 0     `==` between two arrays
    family D                    4 -> 2     `+` the operator table does not have
    every other family          unchanged
    the demoted set             16 -> 16   unchanged

THE EIGHT THAT LEFT THE CENSUS ARE SIX `==`-ON-ARRAYS AND TWO `Int + Char` -- THE
SAME SHAPES THE MODULE VIEW LOST ABOVE, COUNTED THROUGH THE OTHER LENS -- and
they are THE ONES THIS RELEASE MADE READABLE, and they were FALSE POSITIVES:
findings about code `moon check` accepts. 0664 taught the operator table that TWO
LISTS ARE COMPARABLE (`src/types/types.mbt`, the `OpEq` arm: `list_eq`), so `==`
between two arrays is no longer "unsupported operand types"; 0665 gave the
CHARACTER LITERAL its own node (`Tok.TChar` / `EKind.EChar`) and the behavioural
lens abstracts it to `AAny` (`src/interp/interp.mbt`), so `Int + Char` is no longer
"no method matching".

AND THAT IS SETTLED WITH THE COMPILER, not with an opinion. On a one-file
program that writes `a == b` over two `Array[Int]` and `c + 'z'`:
`moon check --target all` exits **0**, and the analyzer's per-function view
reports `actionable=0` -- neither shape is reported. What is left of family D
is measured, not guessed: the two remaining sites are `no method matching
+(Struct, Struct)` and `no method matching +(List, List)`.

THE CONTROL'S FILE COUNT MOVED WITH THEM, 17 -> 13, because the control counts
the files that CARRY AN ACTIONABLE FINDING, and eight findings left the corpus
with four of its files. The control itself did not change: the corpus is still
CLEAN (`moon check --target all` on a copy of it: exit 0, zero errors), and the
positive control still reads every file it touches -- **13 of 13** today.

AND EVERY DOCUMENT THAT SHIPS THE NUMBER WAS STALE, and they were stale
together: the two READMEs published 47 (the census total), 46 (`moonbit_core`),
30 and 1 (the module view's two numbers), 26 (the first of the three buckets their
prose named) and 17 (the control's file count), and `SKILL.md` published an even
OLDER census -- 58, 33 and 24 -- that had not been re-measured since 0.4.32. All of
them now say what the pins say: 39, 38, 22 and 1, and 13 -- and the prose's own
buckets now name the families the census printed (10 lens edges, 8 unreachable
code, 20 dead stores and 1 real defect) instead of lumping the 8 unreachable-code
findings in with the constructs the frontend does not read. The two READMEs'
numbers are DERIVED by the gate from the pin table -- `check_readme_links.ps1`
derives the census total and the control's file count out of `release.ps1` and asks
"does the README say what the pins say" -- and `SKILL.md` says the same in prose.

### AND WHY NOBODY NOTICED: THE STAGE THAT WOULD HAVE CAUGHT IT NEVER RAN

The census comparison sits AFTER the 89 mutation gates (section 5 of
`_verify/release.ps1` is the mutation gates; the census comparison is later in
the file), and the gate's structure is `if ($failed.Count -eq 0) { ... }` -- a
red stage SKIPS the ones behind it. MEASURED: the full run that ended with

    RELEASE GATE FAILED: mutate:0413, mutate:0461

carried NO census stage at all. So the release that moved the
MODULE VIEW's own pin (`moonbit_core` actionable 30 -> 22, in `940b60c`) left
the CENSUS pin behind, and nobody was told -- not because the gate was lenient,
but because the gate never reached the stage that would have said so.

"THE GATE DID NOT SAY" AND "THE GATE CHECKED IT AND IT WAS GREEN" ARE TWO
DIFFERENT CLAIMS, and this round was the first one. LOOP rule 71 records it,
and the rule count pin moved to 71 with it.

AND THIS RELEASE'S OWN TEXT WAS RE-ANCHORED BEFORE IT WAS CUT, because a sentence
that says "the last run" is a sentence that ages, and this section is about
sentences that age: "the last FULL run of this gate" became "the full run that
ended with `RELEASE GATE FAILED: mutate:0413, mutate:0461`", and LOOP rule 71 said
the same in the same words. The two READMEs' census prose was corrected with it --
their own family table says what each bucket is, and the prose now agrees with
the table.
AND THE SCAN-RECORD SECTION'S OWN POINTER WAS REPAIRED WITH IT: it said "the 430th
line of the third run is the toolchain's core index", and the third run's 430th
line is its SUMMARY -- the line the third run ADDS is the core index, at line 5,
and it is what takes the count from 429 to 430. MEASURED by diffing the two
captures, which are both in this repository's history: two scratch lines, the
core index, eight per-file `unchecked` counts, and the SUMMARY's one field --
nothing else.
AND A SENTENCE THAT NAMED A DIRECTORY WHERE THE GATE NAMES A PATTERN WAS TIGHTENED
WITH IT: the package-contents gate counts the SCAN-RECORD captures -- the files under
`_verify/fixtures/` whose name starts with `lunaflow_scan_` -- and it wants EXACTLY
ONE, but the sentence said "the captures under `_verify/fixtures/`", and that
directory holds THREE `.out` files, because the published self-scan's own two fixtures
live there too. A reader can check that sentence and find it false, and that is the
shape of this whole release. MEASURED from git, not remembered: the commit that added
the 0.7.0 capture (`940b60c`) carried it BESIDE the 0.6.1 one -- TWO files matching the
rule, and the rule wants ONE, which is where "the scan-record capture  2  FAIL (want
1)" came from -- and the 0.6.1 one was deleted (`50689ed`) rather than kept.
AND A COUNT IN THIS SECTION WAS WRONG, and it was the kind of wrong a reader can check. It
said "a consumer that matched `EKind`'s ten variants EXHAUSTIVELY stops compiling the
moment an eleventh exists". MEASURED, in the interface file a consumer imports
(`src/ast/pkg.generated.mbti`): `EKind` published **27** variants at `v0.6.1` and publishes
**28** at this commit, so the sentence means the twenty-seventh and the twenty-eighth.
`Tok` is the same shape: **53** at `v0.6.1`, **54** at this commit, for `TChar(String)`.
The ARGUMENT the sentence makes does not depend on the number -- a consumer that matched
EKind EXHAUSTIVELY stops compiling the moment the enum grows -- but a number a reader can
check and find wrong is a number that has to be right, and this section is about that.


## 0.7.1 -- a lookahead that read past the end of the interpolation, and a count that counted a directory that was not there

**WHAT THIS RELEASE IS.** A PATCH, and the number is a property of the PUBLIC SURFACE:
nothing was removed and nothing was added, so nothing broke and nothing grew.
MEASURED against the bytes `v0.7.0` shipped, over the sixteen interface files a
consumer imports:

    interface files              : 16
    public declarations added    : 0
    public declarations removed  : 0
    `EKind` (pub(all) enum)      : 28 -> 28   (unchanged)
    `Tok`   (pub(all) enum)      : 54 -> 54   (unchanged)

`EKind`'s twenty-eight variants and `Tok`'s fifty-four are the two exhaustive matches a
consumer writes, and both are exactly as wide as they were at `v0.7.0`. A MINOR would
have been a number the implementation had not earned.

### THE CORPUS, AND THE FACT THAT IT WAS NOT TOUCHED

    70 directories, 70 MoonBit projects (no exclusion)
    1,140 .mbt   305 .mbti   34 .mbt.md   =  1,479 files the scanner reads
    2,946 files in the trees   305 packages   70 with a moon.mod

The corpus was READ-ONLY for the whole round, and that is a measured claim and not a
promise: every project was copied before the compiler was run on it, and every copy was
compared before and after (`corpus_moved` is false for all 70 of them).

The compiler is the ground truth for the corpus as well: `moon check --no-mbti` over each
copy gives exit 0 for 66 of them and exit 1 for 4 (`moonbit_ExploitProtection`,
`moonbit_Themida`, `moonbit_WireShark`, `moonbit_pydbg`). There is no `exit -1` column
this time, and that is worth naming: the 12-06 round had two, and both were "not
in a Moon project" -- the cause was that the compiler was run at the project ROOT of two
projects whose `moon.mod` sits one level down (`moonbit_ACG` has it in `acg/`,
`moonbit_KuiwanCodeSecurity` in `sast-mbt/`). This round found the level first and ran
the compiler there, so two projects are adjudicated for the first time.

### TWO DEFECTS, AND THE COMPILER ADJUDICATED BOTH

**A LOOKAHEAD READ PAST THE END OF THE INTERPOLATION.** The interpolation's name is
flushed on the character that closes it (`}` / `"` / `'`), and the two lookaheads
(`at_lambda_head_after`, `at_labelled_arg_after`) read the RAW character stream FORWARD
from the cursor -- but `copy_interp` had already pushed that cursor past the end of the
interpolation at three flush points. So a `=` in string CONTENT was read as the label
separator of `f(name = value)`, and the name was dropped: a name that really is a READ
was dropped, so the finding was "a local variable assigned but may not be used".

The oracle is the compiler, not the analyzer's own opinion: `moon check --no-mbti` takes
`moonbit_BurpSuiteProfessional/message/url.mbt` with exit 0 and ZERO warnings, and the
POSITIVE CONTROL beside it shows the compiler does warn about an unused local
(`Warning (unused_value): Unused variable 'v'`) -- so its silence there means something.
The analyzer was stricter than the compiler, and it was WRONG.

The fix is the CURSOR, not the rule: `Lexer::flush_interp_name_at` moves the cursor onto
the closing character so the lookaheads see it, and that character is neither `=` nor
`=>`, so the lookahead stops. The rule itself did not move: a bare `=` INSIDE an
interpolation is still a label and is still not a read (0488), and `=>` still binds (0496).

**A COUNT COUNTED A DIRECTORY THAT WAS NOT THERE.** The `IFACE` line prints
`types=N values=M (dirs=K)`, and `K` was the length of the list of interface roots the
scanner was TOLD about -- so a root that could not be found was counted anyway. The
analyzer's own rule, written above that function, says the opposite: when the directory
cannot be found, nothing is indexed and nothing is said. The count broke the rule the
report stands on. The function now counts what it READ (a root counts only when `readdir`
succeeded) and prints that.

### THE MEASUREMENT: THE SAME TREE, BEFORE AND AFTER

Both sides of this comparison are the SAME tree over the SAME corpus, with the increment
as the only difference -- the local build before the two fixes against the local build
after them -- and the published `v0.7.0` scan over the same corpus agrees with the
"before" side on every number below. So the comparison carries no version difference,
and what moved is attributable to the increment.

    the files the scanner read      1,479 -> 1,479      (the scanned path list: 0 changed)
    files understood                1,442 -> 1,442
    `SUMMARY.actionable` (the HIGH findings)   14 -> 12
    actionable findings, high + low            16 -> 14
    `METRICS findings.low`                       2 -> 2
    `METRICS findings.undecided`             6,516 -> 6,516
    notices / unreliable / withheld    6,518 / 349 / 90   (unchanged)
    unchecked                          23,942          (unchanged)
    `IFACE (dirs=K)`     70 projects print 3  ->  66 print 2, 4 print 3
    `IFACE types` / `values`                  unchanged in every project

The two findings that disappeared are the two `encoded_key` false positives in
`moonbit_BurpSuiteProfessional` (2 -> 0), and nothing was added anywhere: REMOVED 2,
ADDED 0, and the only project whose metrics moved at all is that one. The family
distribution is back at the 12-06 baseline:

    before   UnusedLocal 7   UnusedParam 4   UndefinedName 2   DeadStore 3
    after    UnusedLocal 5   UnusedParam 4   UndefinedName 2   DeadStore 3

### THE BLAST RADIUS, MEASURED BY A RULE WRITTEN DOWN

The criterion is written into a script, so the list can be re-measured: the sites where
the interpolation closes and the very next character is `=`. MEASURED: **19 sites in 8
projects**.

    moonbit_Acunetix                     3
    moonbit_BurpSuiteProfessional        6
    moonbit_CIG                          1
    moonbit_CrowdStrike                  4
    moonbit_KuiwanCodeSecurity           1
    moonbit_QiAnXin                      2
    moonbit_TCPDump                      1
    moonbit_checksec                     1

9 of the 19 are in the three projects that are NEW to this round's corpus
(`moonbit_Acunetix`, `moonbit_BurpSuiteProfessional`, `moonbit_Checkmarx`); the other 10
are in projects the corpus carried before. Those 10 were in the corpus, and nobody had
measured them: "I looked and it is only those" is not a measurement.

### THE GUARDS

    src/lexer/lexer_0670_test.mbt        10 test blocks, 12 assertions
    _verify/settle_0670_interp_label_lookahead.ps1   338 lines, 12 rows, 12/12 OK, exit 0
    the test suite                       1,908 -> 1,918 assertions, red = 0

The test file asserts on the NAME LIST itself -- four defect shapes (`=` suffix, nested
string, nested character, `=>` suffix) and six controls (a bare interpolation, a
non-label suffix, `==`, a real labelled argument, a spaced spelling, a lambda head that
still binds) -- because a control beside each row is what makes a green row mean
something. The settle script asks the TOOLCHAIN about every shape (one shape, one file:
the corpus shape ACCEPTs with exit 0 and no warning, a genuinely unused local is warned
about, the arrow shape ACCEPTs, the nested string and the nested character are REJECTED
with Parse error 3002 -- so they are NOT corpus shapes, and the settle script says so
instead of pretending they are), and then asks the ANALYZER about the same shapes, which
is a different claim: "the compiler accepts it" and "the analyzer agrees" are two
sentences. It is registered as a stage of the release gate, and its stage name appears in
both READMEs, because a stage nobody can find is a stage nobody runs.

### THE VERSION NUMBER

0.7.0 -> 0.7.1. A PATCH: the public surface is unchanged (added 0, removed 0), two false
positives are gone, and no public symbol moved.

### THE CONTRACT WAS NARROWER THAN THE ARTIFACT, IN THE DIRECTION THAT DROPS USERS

The 0.7.1 release gate went red on four stages and not one line of the analyzer
changed: `src/` moved 0 bytes, the public surface added 0 and removed 0, the
test suite still holds 1,918 assertions, and the mutation roster still holds 89
gates. What the gate read was the books.

MEASURED from the artifact's own import section, by two readers that agree:

    the artifact asks for            95 symbols from `moonbitlang/async`
    the contract named               93 of them
    in the contract, build skips it  `thread_pool/make_fsync_job`
    outside the contract             `c_buffer/blit_from_c`, `c_buffer/length`

The direction decides how bad it is: a contract NARROWER than the artifact makes
the host supply a symbol the contract never promised, and that is the direction
that DROPS USERS. The other direction -- a contract wider than one build -- is
what a floor is for.

The PUBLISHED 0.7.0 artifact asks for the SAME 95: both set differences are
empty, so this was not the registry's builder drifting away from this host.

The two names came in with `@env.get_env_var` (commit `dbfd95a`, the 0.7.0
cycle): it goes through the core's `EnvSnapshot`, and its `length` and `copy`
are the two `moonbitlang/async` externs -- `c_buffer/length` and
`c_buffer/blit_from_c`. The increment that owed the contract two names is 0.7.0,
not 0670.

The contract is 96 now. The build still asks for 95; the contract is ONE wider,
and the one is `thread_pool/make_fsync_job`, an older artifact's symbol that the
toolchain still provides. A list equal to the build is a MIRROR, and a mirror is
a floor's opposite (0606).

### THE FLOOR DID NOT MOVE, AND THAT IS A MEASUREMENT

MEASURED in the core's own history (read at the commit SHAs; a `git fetch
--depth 1` was reset by the network, so the files were fetched by URL):

    symbol                declared at                                   core commit   date
    c_buffer/length       async/tls/tls.wasm.mbt                        9bc14cb       2026-11-10
    c_buffer/blit_from_c  async/internal/c_buffer/c_buffer.wasm.mbt     0153c9d0      2026-10-29

The core the floor names is `0.10.21+06da1ed44`, carried by the
`moon 0.1.20261117` toolchain of 2026-11-17 -- and both declarations are OLDER
than that date. So the list grows and the floor stays.

And the floor is still satisfiable on this host, measured in two layers:

    the bundled core declares        213 host externs, and declares all 96
    the runtime implements           289 `moonbit_rt_*` names
    the standalone async 0.22.5      223 ABI externs, covers only 91 of the 96
                                     (missing: five `thread_pool/*` symbols)

The third line is why the floor is a TOOLCHAIN: a toolchain that still bundles
the standalone module cannot instantiate this artifact.

THE SAME MEASUREMENT REFUTED THREE SENTENCES IN THE SHIPPED DOCUMENTS, and all
three are rewritten with the date they were measured:

  * the contract said the runtime supplies `thread_pool/make_openat_job` and that no core declares it -- the core declares it, at `core/async/internal/event_loop/thread_pool.wasm.mbt:286`, and the runtime implements it as `moonbit_rt_make_openat_job` in `fs.c`;
  * both READMEs said the runtime implements 288 `moonbit_rt_*` names -- it implements 289;
  * `moon.mod` repeated the same "no core declares it" sentence.

A present-tense number is a number that moves; a date is what keeps it a record.

### A TAGGED RELEASE WITH NO ROW

`v0.7.0` was tagged, published and installed, and the record of the published
bytes had no row for it. The gate said which release, not just that something
was wrong:

    FAIL: a TAGGED release has no published-bytes row: 0.7.0

The row is measured from the thing itself, by two paths that agree:

    the local registry copy     re-hashed SHA-256: 2CB8074610B96DBC79969615FCFE2A164AD0BF302C6C1F088FD3876C8B675451
                                size: 756356 bytes
    the registry's API          checksum: c914bfbad4784cf1dd5e303cdaf2bf1e6a0d31cb38cea1c73a9b4c379d2a8d7f
                                created_at: 2026-12-07T23:45:08.966833+00:00

The row is written AFTER the publish, because the hash does not exist before the
registry has compiled the bytes: cut the version -> run the gate -> tag -> CI
publishes -> add the row. The 0.7.0 lifecycle missed the last step; this
increment pays it, and does NOT file it under 0.7.1.

### THE DRIFTS BELONGED TO THE WORLD

`output-examples`: the shipped scan line said `IFACE types=1623 values=12532
(dirs=3)`; the same tree prints 12536 today, with `types` and `dirs` unchanged.
`~/.moon/lib/core` was refreshed (core `1.0.0-rc2+ca74ebe6d`), and that line is
the analyzer reading whatever core is installed.

`checklist`: `_verify/QA_TODO.md` quoted `files=295 parsed=295 actionable=0
notices=2241`, while the pin said 296 and 2251. The cause was increment 0670
itself: it added `src/lexer/lexer_0670_test.mbt` -- one file, ten tests, ten
notices. The checklist drifted with the increment that added it, and nobody
re-read it.

Both are the same kind of bookkeeping: the numbers follow the world, and the fix
is to re-measure and rewrite with a date, not to loosen the criterion.

AND THE SAME INCREMENT LEFT SIX COPIES OF ITS NUMBERS BEHIND. 0670 moved the
suite from 1908 to 1918 on wasm (1737 to 1747 on js and wasm-gc), the
own-source count from 295 to 296 files, the aggregated notices from 2082 to
2092, the notice total from 2241 to 2251, the call sites from 5797 to 5798
(not-verified 4552 to 4553), and the SSA cost from files 277 / functions 1478
/ partial 1473 / declined 6792 to 278 / 1479 / 1474 / 6798 -- and six shipped
documents still quoted the old numbers: `README.md`, `README.zh.md`,
`SKILL.md`, `EXTENSIONS.md`, `_verify/QA_TODO.md` and the workspace skill
under `.dsh`.

The readme-links gate named it 29 times, one per stale copy. The fix is to
rewrite each copy from the pin it duplicates, with 27 replacements that each
have to land EXACTLY once: a loose replace would move one of two identical old
numbers and leave the other, which is the same defect as two scans side by
side.

THE LAST STAGE SAID WHAT THE EARLIER ONES COULD NOT. With the pointer stage
green, the corpus stage ran for the first time on this tree and named three
drifts: the eight trees carry 24170 notices (pinned 24160), the split is 4055
printed / 20115 aggregated (pinned 4055 / 20105), and the remainder is
method=25681, not-verified=33851 (pinned 25680 / 33850).

None of it is new. The ten notices and the one unverified call are increment
0670's own test file: ten `test` declarations, all outside every function's
extent, which is why the AGGREGATED half moved by ten and the printed half did
not. The pins simply never moved with that increment -- and LOOP rule 71 says
why nothing noticed: this stage sits AFTER the pointer stage, and the pointer
stage was red, so the corpus pins were never read. A red stage does not only
hide itself; it silences every stage behind it.

The fix is four numbers, moved to what the corpus stage measured, and the 14
places in the documents that derive from them. The derived tree remainder then
computes itself: method 3938, not-verified 4553.

### THE GUARD, AND THE CONTROL BESIDE EVERY ROW

`_verify/settle_0671_host_contract.ps1` is a release-gate stage with 11 rows
(A1-A6, B1-B3, C1-C2). It reads the wasm import section with its own reader, so
it does not quote the gate's verdict; A5 is the control that the contract is ONE
wider than the build, and C1 is the control that the recorded row RE-HASHES.

The settle's own first draft stopped the symbol list at the first blank line --
and the pin `symbols: 96` is followed by a blank line, so it read 0 symbols and
would have called the contract contradictory. It was measured before it ran (pin
96, list 0), and fixed to parse the way the gate parses.

The stage is registered in `_verify/release.ps1`, its name appears in both
READMEs, and no mutation gate was added: the roster stays at 89.

### THE FULL GATE, RUN AFTER THE PUBLISH

The complete gate -- mutation gates included -- was run after the publish. It
listed 154 stages and exactly 1 failed: the published scan record, because the
registry's `riantr/LunaFlow` moved from 0.1.40 (78 files) to 0.1.44 (88 files)
under it.

That is upstream drift, not a defect this release introduced, and the gate did
not loosen anything to make it go away: it printed the candidate row, with
`analyzer=0.7.1` and `corpus=0.1.44` in it. Because that row has to be measured
with the version that was just published, the fix is a whole increment --
re-scan, re-capture, re-pin, and both READMEs -- not a version number.

And the 89 mutation gates DID run this time, and they are green: 477 mutations
killed, 41 survived with 40 declared equivalent and 0 unexpected. The 41st
SURVIVED line belongs to the harness's OWN self-test (`selftest-inconclusive`),
which manufactures an INCONCLUSIVE verdict on purpose and requires the gate to
FAIL on it -- so it is the verdict being checked, not a mutation that escaped.
That matters for one reason: this increment changed the BOOKS, and the mutation
gates measure the ANALYZER. Both green is what makes "only the books moved" a
measurement rather than a claim.

### THE VERSION NUMBER

0.7.0 -> 0.7.1 stays a PATCH: no `src/` line changed for this increment, the
public surface added 0 and removed 0, and the analyzer behaves exactly as it did
before. This increment corrected the books, not the artifact -- and that is what
the books are for.

### THE RECORD WENT STALE ON SOMEBODY ELSE'S PACKAGE, AND IT HELD TWO MEASUREMENTS

The red this record left standing is discharged here: the registry now serves
`riantr/LunaFlow@0.1.44` where the record named `0.1.40`. The analyzer did not
move -- it is still the published `0.7.1` -- so the record was re-taken with the
published artifact over the new corpus, in a scratch directory outside the tree.

TWO ROWS MOVED, AND NOT FOR THE SAME REASON:

    the analyzer's row   78 files / 75 parsed / 689 notices   ->   88 / 85 / 777
    the compiler's row   93 warnings / 0 errors               ->   100 / 0

The compiler's row moved under the SAME moonc (`1.0.0-rc2+ca74ebe6d`), so what
moved it was the tree, not the compiler -- and re-pinning the scan row alone would
have left the live stage red on the second row. What did NOT move is named too, so
the growth is not read as a regression: 3 actionable findings, still all of them in
`fixtures/eva_demo/lib.mbt`, still `src/app/model.mbt` at 47 raw findings, still 0
in `src/`, and the unreliable count held at 39.

The percentage cannot be derived, only read: 85 of 88 is 96.5909 per cent, which
rounds to 96.6 and truncates to 96.5, and the analyzer prints 96.5.

AND THE NOTE WAS STALE IN A WAY NO GATE COULD SEE. The provenance paragraph carried
a sha256 for a capture that had been re-taken since -- same size (32,796 bytes),
same line count (430), different bytes. No gate reads that sentence, so no gate
went red. The new capture's hash (34,162 bytes, 447 lines) is therefore written
beside the pin and re-hashed by `settle_0672_lunaflow_remeasured.ps1`, whose 12 rows
re-derive every field of the pin from the bytes and carry 3 controls.

## 0.7.2 -- three shapes were being told one sentence, and one of them named a defect the reader does not have

**This section was written before the release, and one paragraph is what the
release changed.** The version bump and the re-measured scan record land together,
because the published-record pin names the artifact the scan was RUN WITH: it now
says `riantr/moonbit_static_analysis@0.7.2`. The release then met a SECOND
variable, and the repository's own gate named it on the release commit -- `the
latest of riantr/LunaFlow  0.1.44  FAIL (the registry now serves 0.1.46) -- the
record is stale and must be re-measured`. Leaving the corpus where it was would
have shipped a record the gate calls stale, so BOTH ROWS WERE TAKEN AGAIN over the
tree the registry serves:

    88 files / 85 parsed (96.5%) / 777 notices / top 47 / 100 compiler warnings
 -> 93 / 90 (96.7%) / 830 / top 49 / 116

Neither reworded shape reaches either corpus's output, and that is measured rather
than assumed: the body is line-for-line identical under this build and under the
published `0.7.1` artifact -- 443 lines each, 0 differing on `0.1.44`, and 464 and
0 on `0.1.46`. So what moved is the CORPUS and the compiler's row, which is why
they were re-measured instead of carried. **Bumping the version without re-running
the scan would FALSIFY that measurement**, and re-pinning the analyzer without
re-measuring the corpus would have falsified the other one. The loop was then
closed by the published artifact itself: `check_lunaflow_scan -Live` re-ran
`@0.7.2` over the pinned corpus and reported live 93 / 90 / 3 / 830 / 39 / 0 /
3467 / 872, the compiler's 116 / 0, and the registry's latest for both packages --
and the capture committed here is that run's own bytes.

`FUnusedLocal` is one family with one sentence: `local variable 'n' assigned but
may not be used`. Three different things arrive there, and they want opposite
fixes:

```
let x = f()               nothing reads x; the assignment is dead.
for i in 0..<n { .. }     MoonBit ACCEPTS `for _ in 0..<n`.
let (a, b) = g()          same, and the `_` spelling is the same one.
```

On the second and third shapes the sentence is LITERALLY true and the advice is
wrong: nothing is being assigned for a value the reader should use, and the
language's own fix is the discard name. This repository already writes it --
`src/flow/avail_test.mbt:24` is `for _ in kinds {` -- so "write `_`" is a fix
the toolchain accepts rather than a style preference.

Measured on the WorkBuddy corpus (70 projects, 12 actionable findings read one
by one): 5 of the 12 are this shape -- 4 loop counters and 1 destructured
element. So this is NOT a suppression. All 12 are true findings; what moves is
the sentence, and only for the two shapes whose fix is the discard name.

WHAT CHANGED. The walker now records WHERE a binding came from. `Decl` keeps
its exact old wording, byte for byte, so the five assertions that pin that
string across `report_0500_test.mbt`, `report_0523_test.mbt` and
`mermaid_test.mbt` did not have to move. `ForLoop` and `Destructure` get
sentences that name the fix.

WHY IT IS A PATCH AND NOT A MINOR, MEASURED RATHER THAN ASSERTED. The origin
travels through `priv` types only -- `BindOrigin`, `PendingBind`, `Entry` -- and
is projected back to `Binding` at the single `WalkResult` boundary, so no
consumer can fail to compile. That is a claim, and it is measured the way
`LOOP.md` rule 65 says a version number has to be: against the TAG. All 17
generated interface files are byte-identical to `v0.7.1` -- added 0, removed 0.

A FOURTH VARIANT WAS REFUSED. A comprehension variable is never audited at all:
`walk_expr`'s `EComp` arm pushes a frame and pops it without calling
`audit_frame`, and the only two calls are the local-function frame and the
module pass. A sentence no branch can reach is a claim nobody can check, so
`BindOrigin` has three variants and the scope limit is PINNED by a test that
goes red the day the frame is audited.

THE MACHINE-FACING CHANNEL DID NOT MOVE WITH THE HUMAN-FACING ONE.
`Report::predicate` derives the check id and the subject NAME from the first
single-quoted run of the message, so every reworded sentence still yields
`local_never_read` carrying the right name -- asserted, not assumed.

TESTS 1918 -> 1923. The five new assertions are two shapes, two controls (the
dead-`let` sentence byte-for-byte, and the discard name still exempt) and the
pinned comprehension limit. The mutation roster is still 89 gates; gate 0439's
M5 was re-anchored onto the new `bind_pattern` body, because an anchor that
stops matching is indistinguishable from a deletion.

## 0.7.3 -- a `for` head with a tuple binder is read, and every pin in the release was measured again

**This release is 0.7.3 and not 0.7.2, because 0.7.2 is ALREADY PUBLISHED** -- another
session released it today. So this release is built on that published 0.7.2 lineage (the
0675 increment) and carries increment 0673 on top of it.

THE FIX. `for (a, b) in pairs` is a legal MoonBit loop head, and the frontend wanted a
NAME where the `(` is, so the file was reported `PARTIAL` from that line on -- and a
file the analyser cannot read is a file it says NOTHING about, which is the worst
outcome an analyser can have: the reader cannot tell it apart from a clean file.
Measured on the same two files: the published 0.7.1 parses 1 of 2 (50.0 %) and withholds
2 findings; this tree parses 2 of 2 (100.0 %) and withholds none.

SETTLED AGAINST THE COMPILER, NOT GUESSED. `_verify/settle_0673_tuple_for_binder.ps1`
-- 2 controls, 8 rows. The toolchain ACCEPTS `for (a) in xs`, `for (a, b) in pairs`,
`for (a, b, c) in triples`, `for (a, _) in pairs` and `for (a, b) in ps; len = 0 { .. }`,
and REJECTS a nested pattern (`for (a, (b, c)) in x` is REJECT(4014)) and a binder that
outlives the loop (4021). So the head is a list of names of any length, a nested pattern
is not read, and the two halves are separate bindings -- which is what makes the desugar
the source's own shape rather than a second spelling of it.

THE MODEL IS THE ONE THE COMMA FORM ALREADY HAS, so no AST node changed: a tuple head is
desugared into the `$pair` loop and the destructuring `let` that `for k, v in entries`
already used. The public interface does not move -- `git diff v0.7.2 HEAD -- '*.mbti'`
is empty, 17 generated interface files byte for byte -- so this is a PATCH and no
consumer's build can break.

**AND EVERY PIN IN THE RELEASE WAS MEASURED AGAIN, because the published 0.7.2's pins
were STALE.** They were never carried along with increment 0675, which added a file,
grew `src/walk/walk.mbt` by 238 lines and changed the walker's binding-origin tracking
-- and the walker's change moves the corpora half as well as the own-source half.
Measured on the same corpus and in the same environment, the published 0.7.2's own
analyser gives `available=2937 / agrees=2275` where its own pin says `2943 / 2281`:
**the published release was red against its own tree.**

THE A/B, SO THAT NOTHING HERE IS AN EXPLANATION INSTEAD OF A MEASUREMENT. The published
0.7.2 code and this tree were each run over the SAME pinned `moonbitlang/core` corpus
with the same arguments:

    the core corpus       the published 0.7.2 analyser  ->  this tree
    parsed                1696/1758 (96.4 %)             1700/1758 (96.7 %)
    notices               14081 (1774 printed)           14108 (1791 printed)
    unreliable/withheld   955 / 100                     809 / 86
    iface-sig             available=381 agrees=312       available=379 agrees=311

Seven files' rows changed in the whole corpus, and every one of them is a file that
writes `for (a, b) in`; no file lost a notice. The NOTPARSE table's
`unexpected token `,`` row is GONE -- the tuple head is read, so those files now fail
later, on whatever comes after it. And the interface index is byte-identical under both
analysers (`types=1504 values=11438`), which is why the `IFACE` row the shipped
documents carried was a STALE DOCUMENT rather than an effect of this increment.

THE RECORD. `riantr/LunaFlow@0.1.46` was re-measured with this tree's own wasm build:
parsed 90 -> 91, notparse 3 -> 2, unreliable 39 -> 24, total 872 -> 857.
`src/app/ipc.mbt` uses the tuple head and is READ now, so the NOTPARSE table's
`expected loop variable` row is gone. The notices (830), the actionable findings (3),
the unchecked calls (3467) and the withheld findings (0) did not move: the increment
reads a file it could not read before, and it does not invent findings in it.

**A CONTROL THAT WAS VACUOUS ON THE NEW NUMBER.** The record's percentage row required
the rounding and the truncation of the percentage to DISAGREE, so that a pin which
re-derived the number instead of reading it would be caught. On 91 of 93 they AGREE --
97.8494 per cent truncates to 97.8 and also rounds to 97.8 -- so the control was empty
and it went red on a pin that is exactly right. The row now checks the rule the
analyser actually uses (the truncation, `parsed * 1000 / files` in integer arithmetic)
and says which case the corpus is. That is strictly stronger than the row it replaces:
the old row never checked the truncation at all.

TESTS 1923 -> 1929 on wasm, 1752 -> 1758 on js and wasm-gc. The six new assertions are
the legal head and the node KINDS its desugar produces, the three-half head, the
one-half head, the nested head that is still refused, and the two forms the reader
already took.
