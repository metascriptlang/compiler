// Parity program — an `extern const` is module state with static storage that a task may read
// through a callee, as C promises: its type holds no counted memory.
// Axes: a Ptr, a cstring, a plain struct and a number, read on tasks; the same read on the main
// thread.
//
// @skip-js: these externs bind C symbols; the JS backend has no C linkage
// @skip-raiser: the Raiser calls no C function outside the host table std registers
// @stdout: true 6 7 41 true 6 7 41
// @exit: 0

@include("./ffi.h");

extern struct Pair from "CorpusPair" {
	a: int32;
	b: int32;
}
extern const corpusHandle: Ptr<void>;
extern const corpusName: cstring;
extern const corpusPair: Pair;
extern const corpusLimit: int32;

function handleSet(): boolean {
	return corpusHandle != null;
}
function nameLength(): int32 {
	return (corpusName as string).length;
}
function pairSum(): int32 {
	return corpusPair.a + corpusPair.b;
}
function limit(): int32 {
	return corpusLimit;
}

async function main(): Promise<void> {
	const h = spawn(() => handleSet());
	const n = spawn(() => nameLength());
	const p = spawn(() => pairSum());
	const l = spawn(() => limit());
	console.log(await h, await n, await p, await l, handleSet(), nameLength(), pairSum(), limit());
}
await main();
