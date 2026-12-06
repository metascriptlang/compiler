// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: first operand wins: then end [] [p] |
// @stdout: both ran: end [q] [p] |
// @stdout: or skips the group: then end [] |
// @stdout: and skips its right: end [] |
// @stdout: group runs: then end [r] |
// note: a struct with a string field, in a nested `a || (b && c)`: every operand's temporary belongs to the enclosing statement's scope, so the hook runs on the empty slot of an operand that never ran, where the string field is empty.

let trace = "";

function note(s: string): void { trace = trace + s + " "; }

function flush(tag: string): void {
	console.log(`${tag}: ${trace}|`);
	trace = "";
}

struct Named { id: int32; name: string; }

function onDestroy(this ref n: Named): void { note(`[${n.name}]`); }

function mk(i: int32, name: string): Named { return { id: i, name }; }

function nested(a: boolean, b: boolean): void {
	if (mk(1, "p").id == 1 && a || mk(2, "q").id == 2 && b) { note("then"); }
	note("end");
}

function orAnd(c: boolean, d: boolean): void {
	if (c || (d && mk(3, "r").id == 3)) { note("then"); }
	note("end");
}

nested(true, true);
flush("first operand wins");
nested(false, false);
flush("both ran");
orAnd(true, true);
flush("or skips the group");
orAnd(false, false);
flush("and skips its right");
orAnd(false, true);
flush("group runs");
