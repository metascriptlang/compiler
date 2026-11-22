// Parity program — an `extern const` has static storage, so its address outlives the call that
// takes it, as a module-level `const`'s does.
// Axes: the address returned, the address of a struct field of it returned, the address kept in a
// module-level slot; two constants.
//
// @skip-js: these externs bind C symbols; the JS backend has no C linkage
// @skip-raiser: the Raiser calls no C function outside the host table std registers
// @stdout: true true true true 7 8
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
extern const corpusRoots: Roots;
extern const corpusSpare: Roots;
extern function corpusRootsAddress(): Readonly<Ptr<Roots>>;
extern function corpusInnerAddress(): Readonly<Ptr<Inner>>;

let kept: Readonly<Ptr<Roots>> | null = null;

function rootsAddress(): Readonly<Ptr<Roots>> {
	return corpusRoots as Readonly<Ptr<Roots>>;
}

function innerAddress(): Readonly<Ptr<Inner>> {
	return corpusRoots.inner as Readonly<Ptr<Inner>>;
}

function spareAddress(): Readonly<Ptr<Roots>> {
	return corpusSpare as Readonly<Ptr<Roots>>;
}

function keep(): void {
	kept = corpusRoots as Readonly<Ptr<Roots>>;
}

keep();
console.log(
	rootsAddress() == corpusRootsAddress(),
	innerAddress() == corpusInnerAddress(),
	kept == corpusRootsAddress(),
	spareAddress() != rootsAddress(),
	rootsAddress().len,
	spareAddress().len,
);
