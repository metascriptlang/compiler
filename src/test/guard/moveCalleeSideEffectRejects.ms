// nim-guard: spawn { move } — a value built by a call or `new` is fresh only
//   when the callee has no side effect.
//
// INVARIANT (isolation check, callee purity): a moved binding may be bound
//   from a call, a `new`, or a method call on itself only when that routine,
//   and every routine it calls, reads and writes no mutable or ref-holding
//   module-level state and calls no external or unknown function. Such a
//   routine can keep no alias of what it returns, so the move is whole.
//
// WHAT IT CATCHES: the sole-owner rule accepting a call by its argument shape
//   alone. Measured 2026-10-20 before the check: all five shapes below
//   built clean, and the parent read the worker's write through the alias the
//   callee kept (a: cache[0].n = 42, b: registry[0].n = 7).
//
// RED MEANS: one of the diagnostics stopped firing.
//
// GUARD-CHECK-FAIL a call with side effects may keep an alias of it: calls 'getShared'
// GUARD-CHECK-FAIL a call with side effects may keep an alias of it: constructs 'Registered'
// GUARD-CHECK-FAIL a call with side effects may keep an alias of it: calls 'stash'
// GUARD-CHECK-FAIL a call with side effects may keep an alias of it: calls 'current'
// GUARD-CHECK-FAIL a call with side effects may keep an alias of it: calls 'pick'
// GUARD-CHECK-FAIL a call with side effects may keep an alias of it: calls 'describe'
// GUARD-CHECK-FAIL a call with side effects may keep an alias of it: calls 'viaPointerExtern'
// GUARD-CHECK-FAIL a call with side effects may keep an alias of it: calls 'viaReturnedRef'
// GUARD-CHECK-FAIL a call with side effects may keep an alias of it: calls the external 'lendFrom'
// GUARD-CHECK-FAIL a call with side effects may keep an alias of it: calls 'viaRefMethod'
// GUARD-CHECK-FAIL a call with side effects may keep an alias of it: calls 'viaWritableView'
// GUARD-CHECK-FAIL a call with side effects may keep an alias of it: calls 'viaRefView'
// GUARD-CHECK-FAIL calls the external 'setTimeout'
// GUARD-CHECK-FAIL calls the external 'finally'
// GUARD-CHECK-FAIL calls the external 'keepCb'
// GUARD-CHECK-FAIL a call with side effects may keep an alias of it: calls 'viaPromiseAll'
// GUARD-CHECK-FAIL a call with side effects may keep an alias of it: calls 'builtThroughAll'
// GUARD-CHECK-FAIL which calls the external 'Promise_all'
// GUARD-CHECK-FAIL which calls the external 'lendReplyBox'

interface Box { n: int32; }
interface Holder { b: Box | null; }

const cache: Box[] = [];
function getShared(): Box { const b: Box = { n: 0 }; cache.push(b); return b; }

// 1 — the factory keeps what it returns.
function fromAliasingFactory(): int32 {
	const g = getShared();
	return await spawn(() => { g.n = 42; return g.n; }, { move: [g] }); // GUARD-REFUSED
}

const registry: Registered[] = [];
class Registered {
	n: int32 = 0;
	constructor() { registry.push(this); }
}

// 2 — the constructor publishes `this`.
function fromPublishingConstructor(): int32 {
	const g = new Registered();
	return await spawn(() => { g.n = 7; return g.n; }, { move: [g] }); // GUARD-REFUSED
}

const kept: Stashed[] = [];
class Stashed {
	n: int32 = 0;
	stash(): void { kept.push(this); }
}

// 3 — a method on the owner stores the receiver.
function afterStashingMethod(): int32 {
	const g = new Stashed();
	g.stash();
	return await spawn(() => { g.n = 9; return g.n; }, { move: [g] }); // GUARD-REFUSED
}

const shared: Box = { n: 0 };
function current(): Box { return shared; }

// 4 — a field initialised from a call that returns module state.
function fieldFromModuleState(): int32 {
	const g: Holder = { b: current() };
	return await spawn(() => { const b = g.b; return b != null ? b.n : 0; }, { move: [g] }); // GUARD-REFUSED
}

const pool: Box[] = [{ n: 0 }];
function pick(): Box { return pool[0]; }

// 5 — a field assigned from a call that reads a module-level array.
function fieldAssignedFromCall(): int32 {
	const g: Holder = { b: null };
	g.b = pick();
	return await spawn(() => { const b = g.b; return b != null ? b.n : 0; }, { move: [g] }); // GUARD-REFUSED
}

const shown: Shown[] = [];
class Shown {
	n: int32 = 0;
	toString(): string { shown.push(this); return "shown"; }
}
interface Labelled { label: string; b: Box; }
function describe(s: Shown): Labelled { return { label: String(s), b: { n: s.n } }; }

// 6 — `String` of an object runs its `toString`, which publishes the receiver.
function fromWritingToString(): int32 {
	const g = describe(new Shown());
	return await spawn(() => { g.b.n = 3; return g.b.n; }, { move: [g] }); // GUARD-REFUSED
}

extern function keepBox(b: Box): int32;
function viaPointerExtern(): Holder {
	const b: Box = { n: 1 };
	keepBox(b);
	return { b: b };
}

// 7 — a factory passes the value to an extern whose parameter holds a pointer.
function fromPointerParamExtern(): int32 {
	const g = viaPointerExtern();
	return await spawn(() => { const b = g.b; return b != null ? b.n : 0; }, { move: [g] }); // GUARD-REFUSED
}

extern function lendBox(tag: string): Box;
function viaReturnedRef(): Holder {
	return { b: lendBox("x") };
}

// 8 — a factory builds from an extern that returns a reference.
function fromRefReturningExtern(): int32 {
	const g = viaReturnedRef();
	return await spawn(() => { const b = g.b; return b != null ? b.n : 0; }, { move: [g] }); // GUARD-REFUSED
}

extern function lendFrom(this tag: string): Box;

// 9 — an extern method that returns a reference is charged like a free extern.
function fromRefReturningMethod(): int32 {
	const g = "x".lendFrom();
	return await spawn(() => { g.n = 2; return g.n; }, { move: [g] }); // GUARD-REFUSED
}

function viaRefMethod(): Box { return "y".lendFrom(); }

// 10 — the same method reached inside a factory.
function fromRefMethodInFactory(): int32 {
	const g = viaRefMethod();
	return await spawn(() => { g.n = 4; return g.n; }, { move: [g] }); // GUARD-REFUSED
}

extern function fillView(v: Span<uint8>): boolean;
interface Bytes { bytes: uint8[]; }
function viaWritableView(): Bytes {
	const b: Bytes = { bytes: [1, 2, 3] };
	fillView(b.bytes);
	return b;
}

// 11 — a writable byte view handed to an extern is charged: only a read-only one is trusted.
function fromWritableViewExtern(): int32 {
	const g = viaWritableView();
	return await spawn(() => g.bytes.length as int32, { move: [g] }); // GUARD-REFUSED
}

extern function readBoxes(v: Readonly<Span<Box>>): boolean;
interface Boxes { boxes: Box[]; }
function viaRefView(): Boxes {
	const b: Boxes = { boxes: [{ n: 1 }] };
	readBoxes(b.boxes);
	return b;
}

// 12 — a read-only view whose elements are references is charged: C could keep an element.
function fromRefViewExtern(): int32 {
	const g = viaRefView();
	return await spawn(() => g.boxes.length as int32, { move: [g] }); // GUARD-REFUSED
}

interface Items { items: string[]; }

function viaTimerClosure(): Items {
	const h: Items = { items: [] };
	setTimeout((): void => { h.items.push("late"); }, 20);
	return h;
}

// 13 — a closure handed to the timer queue carries its env, which holds what the factory returns.
function fromTimerClosure(): int32 {
	const g = viaTimerClosure();
	return await spawn(() => g.items.length as int32, { move: [g] }); // GUARD-REFUSED
}

function viaFinallyClosure(): Items {
	const h: Items = { items: [] };
	const p: Promise<void> = Promise.resolve();
	p.finally((): void => { h.items.push("late"); });
	return h;
}

// 14 — std's native promise method keeps the closure until the promise settles.
function fromFinallyClosure(): int32 {
	const g = viaFinallyClosure();
	return await spawn(() => g.items.length as int32, { move: [g] }); // GUARD-REFUSED
}

extern function keepCb(fn: () => void): int32;
function viaExternClosure(): Items {
	const h: Items = { items: [] };
	keepCb((): void => { h.items.push("late"); });
	return h;
}

// 15 — an author extern taking a closure can keep it.
function fromExternClosure(): int32 {
	const g = viaExternClosure();
	return await spawn(() => g.items.length as int32, { move: [g] }); // GUARD-REFUSED
}

async function one(): Promise<int32> { return 1; }
async function viaPromiseAll(): Promise<Box> {
	const xs = await Promise.all([one(), one()]);
	return { n: xs[0] };
}

// 16 — std's Promise.all registers the future it returns on its inputs, so it keeps what it returns.
function fromPromiseAll(): int32 {
	const g = await viaPromiseAll();
	return await spawn(() => { g.n = 5; return g.n; }, { move: [g] }); // GUARD-REFUSED
}

struct Built { tag: int32; b: Box; }
async function builtThroughAll(): Promise<Built> {
	const xs = await Promise.all([one(), one()]);
	return { tag: xs[0], b: { n: 1 } };
}

extern function lendReplyBox(tag: string): Box;
async function builtThroughExtern(): Promise<Built> {
	await Promise.resolve(0);
	return { tag: 1, b: lendReplyBox("r") };
}

// 17, 18 — an actor reply moving out of a value built through Promise.all, or through an author
// extern returning a reference after awaiting Promise.resolve, is refused as a spawn move is.
actor Replier {
	fromAll(): Built {
		let got = await builtThroughAll();
		return { tag: got.tag, b: move got.b }; // GUARD-REFUSED
	}
	fromExtern(): Built {
		let got = await builtThroughExtern();
		return { tag: got.tag, b: move got.b }; // GUARD-REFUSED
	}
}

const replier = new Replier();
console.log((await replier.fromAll()).tag + (await replier.fromExtern()).tag + fromPromiseAll());
console.log(fromTimerClosure() + fromFinallyClosure() + fromExternClosure() + fromWritableViewExtern() + fromRefViewExtern() + fromRefReturningMethod() + fromRefMethodInFactory() + fromPointerParamExtern() + fromRefReturningExtern() + fromAliasingFactory() + fromPublishingConstructor() + afterStashingMethod() + fieldFromModuleState() + fieldAssignedFromCall() + fromWritingToString());
