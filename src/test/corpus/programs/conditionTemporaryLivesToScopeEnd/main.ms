// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: elif taken: begin mk3 elif end destroy3 |
// @stdout: elif skipped: begin if end |
// @stdout: or evaluated: begin mk3 if end destroy3 |
// @stdout: or skipped: begin if end |
// @stdout: chain 2: mk1 mk2 two end destroy2 destroy1 |
// @stdout: chain 3: mk1 else end destroy1 |
// @stdout: chain 0: zero end |
// @stdout: and evaluated: mk4 if end destroy4 |
// @stdout: and skipped: else end |
// @stdout: or both: mk5 mk6 if end destroy6 destroy5 |
// @stdout: or value: mk7 mk8 end destroy8 destroy7 |
// @stdout: loop body: mk1 mk11 elif1 iter1 destroy11 destroy1 mk2 mk12 elif2 iter2 destroy12 destroy2 end |
// @stdout: loop or: mk1 if1 iter1 destroy1 mk2 if2 iter2 destroy2 end |
// @stdout: block: mk5 elif blockend destroy5 end |
// @stdout: class 2: new1 new2 two end drop2 drop1 |
// @stdout: class 0: zero end |
// @stdout: throws in condition: mk7 destroy7 caught end |
// @stdout: throws in arm: mk8 elif destroy8 caught end |
// @stdout: field: mk4 elif end destroy4 |
// @stdout: view: mk5 view8 end destroy5 |
// @stdout: early return: mk3 elif destroy3 2 |
// @stdout: module: mk1 two mk3 three end destroy3 destroy1 |
// note: a temporary built in an `else if` condition or in the right operand of `&&` or `||` belongs to the scope that holds the statement: it is destroyed at that scope's exit, after the arm and the statements that follow, once per loop iteration, on a throw and on a return, and only an operand that ran is built. The hook run on the slot of an operand that never ran is pinned by conditionTemporaryHookRunsOnEmptySlot.

import { topTrace } from "./top";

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

function mk(i: int32): R {
	note(`mk${i}`);
	return { id: i };
}

function elif(cond: boolean): void {
	note("begin");
	if (cond) { note("if"); }
	else if (mk(3).id == 3) { note("elif"); }
	else { note("else"); }
	note("end");
}

function or(cond: boolean): void {
	note("begin");
	if (cond || mk(3).id == 3) { note("if"); } else { note("else"); }
	note("end");
}

function chain(a: int32): void {
	if (a == 0) { note("zero"); }
	else if (mk(1).id == 5) { note("one"); }
	else if (a == 2 && mk(2).id == 2) { note("two"); }
	else { note("else"); }
	note("end");
}

function and(c: boolean): void {
	if (c && mk(4).id == 4) { note("if"); } else { note("else"); }
	note("end");
}

function orBoth(): void {
	if (mk(5).id == 0 || mk(6).id == 6) { note("if"); } else { note("else"); }
	note("end");
}

function orValue(): boolean {
	const b = mk(7).id == 0 || mk(8).id == 8;
	note("end");
	return b;
}

function loopBody(): void {
	for (let i = 1; i <= 2; i++) {
		if (mk(i).id == 99) { note(`if${i}`); }
		else if (mk(i + 10).id == i + 10) { note(`elif${i}`); }
		else { note(`else${i}`); }
		note(`iter${i}`);
	}
	note("end");
}

function loopOr(): void {
	let i = 1;
	while (i <= 2) {
		if (i == 99 || mk(i).id == i) { note(`if${i}`); }
		note(`iter${i}`);
		i++;
	}
	note("end");
}

function block(skip: boolean): void {
	{
		if (skip) { note("if"); }
		else if (mk(5).id == 5) { note("elif"); }
		note("blockend");
	}
	note("end");
}

class C {
	id: int32;
	constructor(i: int32) {
		note(`new${i}`);
		this.id = i;
	}
}

function onDestroy(this c: C): void { note(`drop${c.id}`); }

function classChain(a: int32): void {
	if (a == 0) { note("zero"); }
	else if (new C(1).id == 5) { note("one"); }
	else if (a == 2 && new C(2).id == 2) { note("two"); }
	else { note("else"); }
	note("end");
}

function boom(): boolean { throw new Error("boom"); }

function throwsInCondition(c: boolean): void {
	try {
		if (c) { note("if"); }
		else if (mk(7).id == 7 && boom()) { note("elif"); }
		else { note("else"); }
		note("unreached");
	} catch (e) {
		note("caught");
	}
	note("end");
}

function throwsInArm(c: boolean): void {
	try {
		if (c) { note("if"); }
		else if (mk(8).id == 8) {
			note("elif");
			boom();
		}
		note("unreached");
	} catch (e) {
		note("caught");
	}
	note("end");
}

struct Box { r: R; name: string; }

function mkBox(i: int32): Box { return { r: mk(i), name: "box" }; }

function label(this b: Box): Borrow<string> { return b.name; }

function churn(): int32 {
	const junk: string[] = [];
	for (let i = 0; i < 8; i += 1) junk.push("junk-" + `${i}` + "-padding-padding-x");
	return junk.length;
}

function field(c: boolean): void {
	if (c) { note("if"); }
	else if (mkBox(4).name.length == 3) { note("elif"); }
	note("end");
}

function view(c: boolean): void {
	if (c) { note("if"); }
	else if (mkBox(5).label().length == 3) { note(`view${churn()}`); }
	note("end");
}

function earlyReturn(c: boolean): int32 {
	if (c) { return 1; }
	else if (mk(3).id == 3) {
		note("elif");
		return 2;
	}
	note("unreached");
	return 3;
}

elif(false);
flush("elif taken");
elif(true);
flush("elif skipped");
or(false);
flush("or evaluated");
or(true);
flush("or skipped");
chain(2);
flush("chain 2");
chain(3);
flush("chain 3");
chain(0);
flush("chain 0");
and(true);
flush("and evaluated");
and(false);
flush("and skipped");
orBoth();
flush("or both");
orValue();
flush("or value");
loopBody();
flush("loop body");
loopOr();
flush("loop or");
block(false);
flush("block");
classChain(2);
flush("class 2");
classChain(0);
flush("class 0");
throwsInCondition(false);
flush("throws in condition");
throwsInArm(false);
flush("throws in arm");
field(false);
flush("field");
view(false);
flush("view");
note(`${earlyReturn(false)}`);
flush("early return");
console.log(`module: ${topTrace()}|`);
