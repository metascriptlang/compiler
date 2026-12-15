# Advanced contracts: boundaries and evidence

Use this guide before combining memory, native bindings, retained callbacks or parallel work.
It explains which promises are independent and where the compiler stops knowing. It does not
add language rules or certify every accepted program as safe.

## One home per question

- [LANG.md](LANG.md): language meaning, typing, conversions and lifetime rules.
- [LANG-PREFERENCE.md](LANG-PREFERENCE.md): how an application author applies those rules.
- This page: boundary obligations, evidence standards and unresolved concept distinctions.
- [ANALYZER.md](ANALYZER.md), [PIPELINE.md](PIPELINE.md) and [RAISER.md](RAISER.md): compiler/evaluator architecture.
- [TESTING.md](TESTING.md): verification recipes. A test name is a place to check, not a fresh pass.

A design record explains a choice; it is not an additional specification. A historical
“complete” label, accepted declaration or reference-compiler feature is not support evidence.
Internal reference/divergence and cross-thread design records live under machine-local
`paper/`; public explanations must remain intelligible without them.

## Keep these questions separate

| Question | Why another answer does not settle it |
|---|---|
| Storage and layout | Inline storage, a shared cell and a raw address have different representations. A cast is not a conversion. |
| Access | Read-onlyness alone does not settle retention, make all aliases immutable or establish exclusive access. The underlying owning/borrowed contract still matters. |
| Ownership and lifetime | Keeping a target alive does not prevent mutation or concurrent access. A non-owning edge needs an owner/lifetime proof. |
| Effects | Which operands or hidden cells a call can write is separate from whether it reads hidden state or returns an alias. |
| Result aliasing and isolation | “No hidden writes” does not prove a fresh result or permission to move an existing alias across threads. |
| Concurrent callability | A function callable on a worker is not thereby free of hidden state, thread affinity or retained arguments. |
| Failure | A typed error value, a thrown exception, a rejected promise and a fatal runtime failure are different paths. |

These are independent obligations, not a request for one new wrapper per row. Reuse an
existing construct when it proves the required fact; do not merge contracts merely because
their names overlap.

## Two boundaries

### Foreign boundary: the implementation is outside MetaScript

For `extern`, raw `Ptr<T>` addresses and retained foreign callbacks, the compiler can check
what is declared on the MetaScript side, not whether foreign code honors the declaration.
The binding author must establish the missing facts:

- ABI/layout, width, alignment, calling convention and the actual native symbol;
- nullability, valid range, initialization and pointer validity;
- who owns, retains and releases the data, and whether the call stores an address;
- hidden reads/writes and return aliases, independently of operand writes;
- allowed threads, reentrancy, callback lifetime, cancellation and teardown ordering.

An address does not keep its target alive. A `Handle<T>` retention obligation is not an
ABI, race-freedom or thread-affinity proof. A read-only argument declaration does not prove
that foreign code refrains from writing through another address. Review the real foreign
consumer, including unregister/join/release paths, rather than only the binding's signature.
See [the authoring standard's FFI recipes](LANG-PREFERENCE.md#10-use-c-directly-make-the-boundary-explicit).

The old extern-only `@pure` marker and its separate `WritesCell`/`constReadEffect` policy
were removed on main `fb69f51edc9`, without a replacement marker. Borrowed operands now reach
the native-call gate in `passedViewEffect` / `foreignSlotTakesNothing`
(`src/checker/effects.ms`). This is not mathematical purity, a no-hidden-read promise,
a fresh-return proof or optimization permission. Availability and checked scope are recorded
[below](#approved-contract-transitions). Return isolation in `src/checker/sendable.ms` remains
a separate obligation.

### Internal proof boundary: both ends are MetaScript

For `Borrow<T>`, `Cursor<T>` and compiler-inferred views, missing lifetime/access checks are
implementation gaps, not a fundamental inability to inspect foreign code. A type's accepted
spelling does not establish that every escape, returned view, owner mutation or stored edge
has been checked.

In particular, do not treat today's `Cursor<T>` as a checked weak reference or a liveness
counter. Its C representation follows its inner type (`getTypeDesc` in `src/codegen/c/types.ms`);
its non-owning classification is in `src/analyzer/classify.ms`. A primitive value target
and a managed-reference target are therefore not interchangeable evidence for a proposed
managed-header check.

The approved Cursor target is a proven no-count view, not an unchecked request to omit RC.
Prefer inference where it establishes the owner/use interval; an explicit annotation must
not substitute for that proof. Mutability and nullability remain independent. Parameter and
result views need their lender; read-only Borrow is not a universal mutable-view substitute.

A migration must distinguish mutable local/data views, identity-only collections, stored
back edges, arena links and join-protected worker views. Field versus local alone is not a
lifetime proof. Making a view owning can change retention/cycles; adding counter writes can
change thread safety. Neither is a documentation-only rename. The separate approved Unowned
stored-edge contract is defined in [LANG](LANG.md#stored-back-edges-unownedt), not by renaming
all existing cursors.

## Pointer/view tools: which side, which proof

This is a boundary/status guide, not another signature or layout reference. “Checked” below
names a kind of check, not a certificate that every path is implemented correctly.

| Tool | Boundary and current limit |
|---|---|
| `extern` | Foreign. MetaScript declaration/argument checks do not inspect the foreign body, hidden aliases or whether the declared effect/thread contract is honored. |
| `Ptr<T>` | Raw-address boundary. Type/address-shape checks do not prove target lifetime, allocation extent, alignment or foreign retention. An internal raw-address use does not become safe merely because no FFI call occurs. |
| `Handle<T>` | `Handle.retain` explicitly retains; `Handle.borrow` does not. Neither proves that the foreign user has stopped before release/owner death, callback affinity or absence of races. Those need the real registration/teardown consumer. |
| `Borrow<T>` | Internal, checkable access/lifetime proof. Not complete: the tested returned-call root bypasses readonly checks that locals/parameters enforce. Do not promote that acceptance to writable access. |
| `Cursor<T>` | Internal no-count view treatment. The approved target requires lender/lifetime proof; current explicit annotations are not a certificate of that proof or a weak-reference liveness check. |
| `Unowned<T>` | Does not keep the target alive and never becomes null. On main (arc `unified-drc`; the husk runtime is `afe30adc25be`): the target is destroyed with its last strong reference, its memory is kept until the last edge goes, and a read through a dead edge stops, on C and Raiser, 64- and 32-bit; JS reads never stop. Unlike `Cursor<T>`, the read is checked. Checked scope below. |
| `Span<T>` / `Readonly<Span<T>>` | Internal source-relative views; readonly additionally restricts writes through that view. Neither owns its source. The view/storage cases named in LANG are scoped pins, not proof for every escape or foreign pointer. |
| `Ref<T>` / parameter `ref` | A managed storage tool and a parameter mode, respectively; not synonyms for raw `Ptr`. Follow LANG's distinct lifetime/write-back contracts. Casting their address across FFI reintroduces the foreign obligations. |
| `Readonly<T>` | Restricts access without replacing T's owning/borrowed contract or freezing every alias. It does not by itself prove hidden foreign effects, no retention, fresh returns or thread safety. |

## Approved contract transitions

Approved direction and shipped enforcement are separate facts. As of this 2026-11-05 pass:

| Contract | Direction and availability |
|---|---|
| `@pure` | Removed with `WritesCell`/`constReadEffect` on main `fb69f51edc9`. No replacement purity marker or whole-function `func` contract. Installed binary/support `d60be1a7f75` at this follow-up predates it; landing is not toolchain sync. |
| Cursor | Retain inference/no-count views; an explicit no-count request must not override lender/lifetime proof. This is the approved target, not proof that every current local, stored or returned shape is enforced. |
| Unowned | Fields and own-array elements landed on main `8f166cdb812` (a free with edges remaining stops); arc `unified-drc` replaced that on main with destroy-at-strong-zero and a checked read, arrays of Unowned anywhere and 32-bit counts; a type argument or union member stays refused. Rerun 2026-12-15 on the installed `864310add1fe`: a dead read stops on C, danger and the Raiser, JS prints ([LANG](LANG.md#stored-back-edges-unownedt)). |

The landed native-call gate follows borrowed operands: module consts, parameters bound to
them, task views and pointer casts of those views. The receiving parameter determines the
charge. Strings/scalars, readonly Ptr/Span over value-only data and by-value arrays over
value-only elements can pass. Counted handles, opaque `Ptr<void>` (even readonly), writable
pointers, Ref receivers (`&`, such as push) and ref/out remain restricted. Containers of cursors
and compiler-recognized std builtins that write nothing are exempt; sink slots remain subject
to `sinkStoreOf`, not a blanket ban or permission. A helper's native call on only its locals
does not taint an unrelated readonly source. See `foreignSlotTakesNothing` for slot classification.

Actor methods also run `StoresBorrowed`: storing a module const into a field is refused in
the named guard. **Enforcement hole:** a const entering a class-method body as `this` is not
followed; the receiver coverage here is for extension methods. Do not generalize these pins
to every actor/lent-capture path. Foreign readonly compliance, retained aliases and hidden
global state remain binding trust. No result freshness or optimization permission follows.

T1 evidence: GREEN gate `q1105155051-rtx`, tip `ab915948ed4`, source tree
`f5db953877015c2902c7f01179c942de7e13a9a9`, identical to landed `fb69f51edc9`.
Its guard log records `ok readonlyConstReadPathWritesNothing [drc]` and
`ok readonlyConstStdBuiltinsWriteNothing [drc]`. These guards invoke checker subprocesses:
16 shapes on C/JS (32 checks), and 10 builtin/user-extern shapes (13 checks; accepted
C-only builtins are not claimed on JS). Both guard sources match the landed tree.
This follow-up inspects existing gate evidence; it adds no FFI runtime, SAN or hidden-alias proof.

For Unowned, target/holder destruction order is observable: a target that dies before its
holder is destroyed on time and a later read through the edge stops (`Error: an Unowned<N> edge was read after its N
was destroyed`), while a holder that never reads the dead edge exits cleanly. Arena links need a proved bulk teardown.
Evidence (candidates of `wt/unified-drc`, rtx and d87, 2026-11-09): corpus `unownedEdge*`, `unownedArrayHeldAnywhere`,
`unownedLocalArrayReadAfterTargetDies`, `unownedHuskFreedByLastEdge` on C, danger and Raiser (JS on the programs with
no stop), `src/test/c/unownedEdge.ms` (18), guard `bareWasmUnownedEdges` on wasm32. A graph lent to spawned workers is read
through its edges without a count on the shared targets: guard `unownedEdgeLentToSpawnsRaceFree` (eight spawns, drc and TSan
cells green on a candidate, red on the installed `9a9713925d5a` with a ThreadSanitizer race and a ledger abort; rtx, 2026-11-10)
and `src/test/c/unownedEdge.ms` (20). The dead mark a worker checks sits in the header's `allocSize`, which only a destroy
writes, so the owner may count the target and collect through it during the lend: corpus
`unownedEdgeReadByWorkersWhileTheParentCountsItsTarget` and `unownedEdgeReadByWorkersWhileTheParentsCollectorRuns` TSan
clean 3/3 on a candidate, a ThreadSanitizer race 2/2 with the dead mark in the `rc` word; an `Unowned<Readonly<T>>` edge
reads the same mark (`unownedReadonlyEdgeReadByWorkersWhileTheParentCountsItsTarget`, TSan clean 3/3, a race 3/3 while its
read first asked whether the target was immortal, which reads `rc`); a target dead before the lend stops
the worker's read (`unownedEdgeDeadBeforeTheLendStopsAWorkerRead`); rtx, 2026-11-13. Not established: async frames, an Unowned edge stored or released on another thread, HCR,
and the gate of the landed slice; the main `8f166cdb812` evidence (gate `q1105115549-rtx`) covers the earlier
stop-at-free contract only.

## What a status means

Every status needs a shape, a backend/host and an evidence level:

| Status | Meaning |
|---|---|
| Supported in the checked scope | A named real consumer produced the expected result. State what neighboring shapes were not exercised. |
| Enforcement hole | A promised restriction is bypassed or an unsafe shape is accepted. Keep the intended contract separate from the observed acceptance. |
| Unsupported shape | A valid, controlled example is explicitly refused or cannot execute as required. Do not generalize one failed spelling into absence of the capability. |
| Unverified correspondence | The reference analogy, implementation trace or consumer evidence is insufficient. Say what observation would settle it. |

Source tracing locates an implementation; `msc check` observes acceptance/refusal; emitted
code observes lowering; execution observes a particular runtime path. None substitutes for
the next level. C/JS output parity does not prove native retention, absence of races or
teardown safety. A sanitizer, counter or scheduler stress check answers only its own question.

Reuse evidence while its covered behavior, input and toolchain are unchanged. Record the
source tree, binary/support provenance, exact input/command, expected and actual output,
backend/host, and exclusions. Installed-compiler evidence is not a source-matched candidate
certificate. Run the smallest check that distinguishes the claim before expanding coverage.

## Bounded findings, not new features

The following checks used installed binary/support `56ad1fdf80f`, not a candidate built from
this worktree. Source inspection used tree `86631abd2642dd573ca4763ca099dfdeddc62b8e`.
They do not certify current `main`, all native layouts or all thread-crossing forms.

| Observation | Classification and limit |
|---|---|
| `734-vecPodStructAssign`: C, JS, Raiser and parity passed; four copy/detach assertions | Supports that POD Vec copy case, not arbitrary nested owner hooks. |
| `failedIndexInTryStops`: exit 1, `before` only; `bufferFieldOutsideThrowsRangeError`: nine caught errors, `untouched 0 0 0 0`; eight C/JS/Raiser/parity cells passed | Fatal indexing and catchable Buffer failures are different contracts, not universal bounds-error catchability. |
| `998-typeArgNamedLikeTheGenericModulesType`, `221-genericExtProtocol`, `686-macroBindsAPrivateHelper`: twelve C/JS/Raiser/parity cells passed | Definition scope, caller extensions and bound private helpers in those consumers; not every open-name/cache interaction. |
| Borrow-returning calls accepted writes/ref uses rejected for Borrow locals/parameters | Enforcement hole in the tested call-root shape; acceptance is not permission to write. See `borrowRoot` in `src/checker/assignable.ms`. |
| An unresolved generic constraint accepted arbitrary arguments | Enforcement hole, not support for operation-based concepts or arbitrary external constraints. |
| A bare no-argument macro identifier passed check but emitted an unexpanded C identifier; explicit `greeting()` emitted the string | Expansion hole in that form; no C link/run was claimed. Use an explicit call in examples. |

Two additional documentation probes ran with `msc run --target=c|js|raiser <probe.ms>` on
remote m1m (macOS arm64), sequentially under an eight-core admission. All **6/6 cells passed**
in 7.402 s using the same installed binary/support `56ad1fdf80f`:

- Result-returning async functions rejected through an awaited rejection and a synchronous
  throwing callee; returning an Err value fulfilled. Output: `rejected operand`,
  `rejected callee`, `error typed`.
- String/bytes: `AB ZB`, `2 65 66`, `3 3` after decoding, mutating the bytes, reading the string
  view and mutating an array alias. The complete byte probe is in LANG's bridge section.

Source SHA256s: `fe330cf54a96334ae7dd6a52b8634fb5bfce98c3b9456c8753c01a36cd9e089b`
(async paths), `cdf50fdab74a3cda398da1e19ce6815a2e184a9e207927f27c84093dcc53c941`
(byte bridge). Native binary SHA256 before/after was
`402c53e84ff11ec29516962e6083a2daad56c2ed6d06d3afebff496ad27e3d81`.
The first async probe omitted discriminant narrowing and failed checking; it was discarded,
not counted as evidence about rejection. These are documentation measurements, not new
registered regression tests, a source-matched compiler build or a sanitizer run.

A separate optional-union/struct presence module ran on the same installed compiler with
`msc run --target=c|js|raiser <probe.ms>` on remote m1m under eight-core admission: **3/3 cells**,
2.947 s, each printing `absent`, `number 0`, `text[]`, `text[E]`, `row absent`, `row 7`.
It is reproduced in [LANG's nullable section](LANG.md#6-nullable-types-and-maybet-deep-dive).
Source SHA256 `eabe72f5ea990735531b32e22d524f4b47c91d5801e1e5fde13c6698c6accfa9`;
log SHA256 `2ebef4512df0be1dd3501c8b22235b3880ae0a9964b08b234ca643081a50ef93`.
Zero/empty-string presence, union narrowing and struct nullability are the checked axes, not
arbitrary nested optionals, native layout equality or a separate public Maybe constructor API.

The six existing runtime consumers above produced **24 pass, 0 fail, 0 xfail, 0 xpass** in
three targeted runs (21 s, 12 s, 16 s). Commands selected only those exact programs and
C/JS/Raiser cells, with `MSC` naming the installed compiler; no danger/SAN/full suite ran.
The selection/provenance record is the machine-local `paper/NIM-MAP.md` §§19–28. Those
research transcripts are not portable regression pins or an exhaustive safety audit.

## Missing, overlapping and removal candidates

| Finding | Author-visible use or loss; disposition |
|---|---|
| `Ptr`, `Handle`, `Borrow`, `Readonly`, `Cursor` look similar | They answer different address, retention, access and lifetime questions. No runtime redundancy is established by the naming overlap. |
| Read-only views versus mutable non-owning data views | Keep mutability separate from no-count lifetime proof. The approved Cursor target does not make read-only Borrow a replacement for mutable AST/VM views; each migration still needs proof. |
| Stored non-owning back edges | Unowned fields/own-array elements landed at `8f166cdb812`; the Swift-style semantics above are on main (arc `unified-drc`). Compiler graph/arena/context migrations still need their own lifetime/teardown proof. |
| Foreign operand writes versus hidden effects and result aliasing | The marker was removed by the landed operand-sensitive gate. Foreign hidden-state trust, operand permissions and result isolation remain distinct; not all are compiler proofs. |
| Maybe versus union | Presence over a payload union is not the payload union alone. Neither nullable lowering nor similar names justify deleting its absence state or promising arbitrary nested Option states. |
| Structural constraints versus operation-based concepts | Structural shape does not require arbitrary operations to resolve. A missing concept mechanism needs a concrete consumer, not automatic porting from a reference manual. |
| Unsupported static/value generics and type-position `typeof` queries of ordinary values | Authors lose those compile-time forms. Checked refusal of const generics or `typeof local` is not evidence against namespace-import queries or runtime `typeof`. |
| Stale names and competing “complete specifications” | This is established documentation redundancy. Redirect obsolete documents to the owning contract instead of maintaining parallel rules. |

## Array and byte contract — landed

The direction std-ms relayed on 2026-11-05 is on `main`. Measured 2026-11-24 with the installed `msc` (`~/.metascript/BUILD`
binary `5bacb4cbbd6`), one program per row, C and `--target=js` printing the same:

- A typed array passes as `Readonly<Span<uint8>>` without a copy: a write to the array after the
  span was taken showed through it (`spanOfTyped 5`). A `Buffer` slice summed through a
  `Readonly<Span<uint8>>` parameter read the shared bytes. A std byte input is that span, with
  string where text is accepted; an owned byte output is a `Buffer`.
- `ArrayBuffer` and the typed arrays are owning views over one payload: `u.buffer === u.buffer` is
  true, `u.subarray(1, 3)` shares (a write through it showed in `u[1]`, same `buffer`) and
  `u.slice(1, 3)` copies (a write left `u[1]` alone, different `buffer`).
- `Buffer` is a `Uint8Array` subclass with Node semantics (`b instanceof Uint8Array` true); `slice`
  shares and `Buffer.from(b)` copies. It is neither a `uint8[]` brand nor widened implicitly:
  `const a: uint8[] = buf` is refused (`Type 'Buffer' is not assignable to type 'uint8[]'`), and so is
  `arr as Buffer`.
- `Vec<T>` and the shared `T[]` both stay: `let w = v; w.push(4)` on a `Vec<uint8>` of 3 left `v` at 3
  and `w` at 4 (copied value). A `uint8[]` reached through two names showed one length (4) after one
  push (reference aliasing).
- Not measured here: payload stealing (a last use of an aliased `T[]` alone must not move its payload;
  sole ownership or an equivalent proof is required), the Raiser, and the integer view fields and
  `number` getters of lane `std-ms-string-buffer2`, which are not on `main`.

The approved @pure removal is scoped to the transition above; it does not remove effect
analysis or prove any other runtime construct redundant. Further removals must name their
consumers, replacement proof and author-visible loss; a new mechanism still needs the
applicable reference trace and the person's decision. Experimental reference features
without a consumer are gaps in correspondence, not a backlog mandate.
