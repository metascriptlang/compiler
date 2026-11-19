// optimizer.nim wasMovedDestroyPair: a pair inside one block is elided, a try-body wasMoved never pairs with a finally destroy; JS runs no struct hooks, so no GUARD-JS lane.
// A call result written into a declared literal is consumed in place, with no temporary to destroy
// (injectdestructors.nim `p`: nkObjConstr passes its fields as sinkArg, a call in sinkArg is consumed).

struct R { id: int32; name: string; }
struct Holder { r: R; tag: string; }

const log: string[] = [];
let longestNote: int32 = 100;

function onDestroy(this x: R): void { log.push(x.id.toString()); }
function mk(n: int32): R { return { id: n, name: "n" }; }
function noteOrRaise(what: string): void {
	if (what.length > longestNote) throw new Error("note too long");
	log.push(what);
}

function literal(): void {
	const t: R = { id: 4, name: "n" };
	const h: Holder = { r: t, tag: "t" };
}

function quiet(): void {
	const t = mk(4);
	const h: Holder = { r: t, tag: "t" };
}

function raisingAfter(): void {
	const t = mk(9);
	const h: Holder = { r: t, tag: "t" };
	noteOrRaise("end");
}

function callResult(): void {
	const h: Holder = { r: mk(8), tag: "t" };
}

function raisingBefore(): void {
	const t = mk(7);
	noteOrRaise("mid");
	const h: Holder = { r: t, tag: "t" };
}

literal();
log.push("|");
quiet();
log.push("|");
raisingAfter();
log.push("|");
callResult();
log.push("|");
raisingBefore();

const got = log.join(",");
if (got == "4,|,4,|,end,9,0,|,8,|,mid,7,0") {
	console.log("GUARD-OK");
} else {
	console.log("GUARD-RED " + got);
	process.exit(1);
}
