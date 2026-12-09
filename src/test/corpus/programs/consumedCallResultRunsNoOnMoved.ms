// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: arrayLit: built 3; release 3;
// @stdout: arrayLitRaising: built 13; release 13;
// @stdout: objField: built 4; release 4;
// @stdout: objFieldRaising: built 14; release 14;
// @stdout: tupleLit: built 5; release 5;
// @stdout: tupleRaising: built 15; release 15;
// @stdout: sinkArg: took 6; release 6;
// @stdout: sinkArgRaising: took 16; release 16;
// note: a call result consumed by an array literal, an object literal field, a tuple or a sink parameter is built into its destination; nothing is moved out of a named value, so no onMoved runs.
struct Tok { id: int32; }
struct Holder { t: Tok; tag: int32; }
let limit: int32 = 100;
let events = "";
function onMoved(this ref t: Tok): void { events += `moved-from ${t.id}; `; t.id = 0; }
function onDestroy(this t: Tok): void {
	if (t.id == 0) return;
	events += `release ${t.id};`;
}
function mint(id: int32): Tok { return { id }; }
function mintRaising(id: int32): Tok {
	if (id > limit) throw new Error("too big");
	return { id };
}
function report(name: string): void {
	console.log(`${name}: ${events}`);
	events = "";
}
function take(sink t: Tok): void { events += `took ${t.id}; `; }
function arrayLit(): void {
	const arr: Tok[] = [mint(3)];
	events += `built ${arr[0].id}; `;
}
function arrayLitRaising(): void {
	const arr: Tok[] = [mintRaising(13)];
	events += `built ${arr[0].id}; `;
}
function objField(): void {
	const h: Holder = { t: mint(4), tag: 1 };
	events += `built ${h.t.id}; `;
}
function objFieldRaising(): void {
	const h: Holder = { t: mintRaising(14), tag: 1 };
	events += `built ${h.t.id}; `;
}
function tupleLit(): void {
	const tp: [Tok, int32] = [mint(5), 1];
	events += `built ${tp[0].id}; `;
}
function tupleRaising(): void {
	const tp: [Tok, int32] = [mintRaising(15), 1];
	events += `built ${tp[0].id}; `;
}
arrayLit(); report("arrayLit");
arrayLitRaising(); report("arrayLitRaising");
objField(); report("objField");
objFieldRaising(); report("objFieldRaising");
tupleLit(); report("tupleLit");
tupleRaising(); report("tupleRaising");
take(mint(6)); report("sinkArg");
take(mintRaising(16)); report("sinkArgRaising");
