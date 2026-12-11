// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: chained: mk1 body1 mk2 destroy1 body2 mk3 destroy2 destroy3 |
// @stdout: coalesced: mk1 body1 mk2 destroy1 body2 mk3 destroy2 destroy3 end |
// @stdout: kept: Turn,Turn,Draw a,b,c
// note: a raising call in a loop test is stored over by each test, so moving its value into the `?.` or `??` read leaves the stored place empty: the next test's store and the read each destroy a value once. Reported from UnderRealm, where a replay skip destroyed a frame twice.

let trace = "";

function note(s: string): void { trace = trace + s + " "; }

function flush(tag: string): void {
	console.log(`${tag}: ${trace}|`);
	trace = "";
}

struct R { id: int32; }

function onDestroy(this ref r: R): void {
	if (r.id != 0) note(`destroy${r.id}`);
}

struct Frame { caption: string; r: R; }

function frame(i: int32): Frame | null {
	if (i > 9) throw new Error("ran past the frames");
	note(`mk${i}`);
	return { caption: i < 3 ? "Turn" : "Draw", r: { id: i } };
}

function chained(): void {
	let i = 1;
	while (frame(i)?.caption == "Turn") {
		note(`body${i}`);
		i++;
	}
}

function coalesced(): void {
	let i = 1;
	while ((frame(i) ?? { caption: "none", r: { id: 0 } }).caption == "Turn") {
		note(`body${i}`);
		i++;
	}
	note("end");
}

struct Kept { caption: string; cards: string[]; }

const frames: Kept[] = [
	{ caption: "Turn", cards: ["a"] },
	{ caption: "Turn", cards: ["b"] },
	{ caption: "Draw", cards: ["c"] },
];
let at: int32 = 0;

function current(): Kept | null { return at < frames.length ? frames[at] : null; }

function kept(): void {
	while (current()?.caption == "Turn") { at = at + 1; }
	console.log(`kept: ${frames.map((f: Kept): string => f.caption).join(",")} ${frames.map((f: Kept): string => f.cards.join("")).join(",")}`);
}

chained();
flush("chained");
coalesced();
flush("coalesced");
kept();
