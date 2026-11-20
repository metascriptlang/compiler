// Parity program — a module-level `extern let` or `extern var` has static storage, so its
// address outlives the call that takes it, as a module-level `let`'s does.
// Axes: the address returned, the address of a struct field of it returned, the address kept
// in a module-level slot, and a result an extern call derives from a field passed by `ref`;
// `let` and `var`.
//
// @skip-js: these externs bind C symbols; the JS backend has no C linkage
// @skip-raiser: the Raiser calls no C function outside the host table std registers
// @stdout: true true true true true 7 true
// @exit: 0

@include("./ffi.h");

extern struct Inner from "CorpusInner" {
	depth: int32;
}
extern struct Roots from "CorpusRoots" {
	head: Ptr<void> | null;
	inner: Inner;
	len: int32;
}
extern let corpusRoots: Roots;
extern var corpusSpare: Roots;
extern function corpusRootsAddress(): Ptr<Roots>;
extern function corpusInnerAddress(): Ptr<Inner>;
extern function corpusSwap(
	ref slot: Ptr<void> | null,
	value: Ptr<void> | null,
): Ptr<void> | null;

let kept: Ptr<Roots> | null = null;

function rootsAddress(): Ptr<Roots> {
	return corpusRoots as Ptr<Roots>;
}

function innerAddress(): Ptr<Inner> {
	return corpusRoots.inner as Ptr<Inner>;
}

function spareAddress(): Ptr<Roots> {
	return corpusSpare as Ptr<Roots>;
}

function keep(): void {
	kept = corpusRoots as Ptr<Roots>;
}

function swapHead(value: Ptr<void> | null): Ptr<void> | null {
	return corpusSwap(corpusRoots.head, value);
}

keep();
rootsAddress().len = 7;
const first = swapHead(spareAddress() as Ptr<void>);
const second = swapHead(null);
console.log(
	rootsAddress() == corpusRootsAddress(),
	innerAddress() == corpusInnerAddress(),
	kept == corpusRootsAddress(),
	spareAddress() != rootsAddress(),
	first == null,
	corpusRoots.len,
	second == spareAddress() as Ptr<void>,
);
