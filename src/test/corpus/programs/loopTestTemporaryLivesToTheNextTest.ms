// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: while: mk1 body1 mk2 destroy1 body2 mk3 destroy2 destroy3 end |
// @stdout: or: mk1 body1 mk2 destroy1 body2 mk3 destroy2 destroy3 end |
// @stdout: and: mk1 body1 mk2 destroy1 body2 mk3 destroy2 destroy3 end |
// @stdout: for: mk1 body1 mk2 destroy1 body2 mk3 destroy2 destroy3 end |
// @stdout: continue: mk1 body1 mk2 destroy1 mk3 destroy2 body3 mk4 destroy3 destroy4 end |
// @stdout: break: mk1 body1 mk2 destroy1 destroy2 end |
// @stdout: nested: mk10 body10 mk11 destroy10 body11 mk12 destroy11 destroy12 inner1 mk20 body20 mk21 destroy20 body21 mk22 destroy21 destroy22 inner2 end |
// @stdout: throws in test: mk1 body1 mk2 destroy1 destroy2 caught end |
// @stdout: throws in body: mk1 body1 destroy1 caught end |
// @stdout: return: mk1 mk2 destroy1 destroy2 2 |
// @stdout: two: mk1 mk11 body1 mk2 destroy1 mk12 destroy11 body2 mk3 destroy2 mk13 destroy12 destroy13 destroy3 end |
// @stdout: class: new1 body1 new2 drop1 body2 new3 drop2 drop3 end |
// @stdout: ternary: mk1 body1 mk2 destroy1 body2 mk3 destroy2 destroy3 end |
// @stdout: do while: body1 mk2 destroy2 body2 mk3 destroy3 end |
// note: a temporary built by the test of a `while` or `for` loop belongs to the scope around the loop: each test builds the new value, destroys the one the last test left and stores the new one, so one value is alive while the body runs and none accumulates; the last is destroyed where the loop ends, before the statement after it, on a break, a throw and a return too. The hook run on the empty slot at the first test is pinned by conditionTemporaryHookRunsOnEmptySlot. The test of a `do while` runs inside the body, so its temporary is destroyed at the end of each iteration.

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

function plain(): void {
	let i = 1;
	while (mk(i).id < 3) {
		note(`body${i}`);
		i++;
	}
	note("end");
}

function or(c: boolean): void {
	let i = 1;
	while (c || mk(i).id < 3) {
		note(`body${i}`);
		i++;
		if (i > 4) { break; }
	}
	note("end");
}

function and(): void {
	let i = 1;
	while (i < 5 && mk(i).id < 3) {
		note(`body${i}`);
		i++;
	}
	note("end");
}

function forLoop(): void {
	for (let i = 1; mk(i).id < 3; i++) { note(`body${i}`); }
	note("end");
}

function continues(): void {
	let i = 0;
	while (mk(i + 1).id < 4) {
		i++;
		if (i == 2) { continue; }
		note(`body${i}`);
	}
	note("end");
}

function breaks(): void {
	let i = 1;
	while (mk(i).id < 9) {
		if (i == 2) { break; }
		note(`body${i}`);
		i++;
	}
	note("end");
}

function nested(): void {
	for (let k = 1; k <= 2; k++) {
		let i = k * 10;
		while (mk(i).id < k * 10 + 2) {
			note(`body${i}`);
			i++;
		}
		note(`inner${k}`);
	}
	note("end");
}

function boom(i: int32): boolean {
	if (i == 2) { throw new Error("boom"); }
	return true;
}

function throwsInTest(): void {
	let i = 1;
	try {
		while (mk(i).id < 5 && boom(i)) {
			note(`body${i}`);
			i++;
		}
		note("unreached");
	} catch (e) {
		note("caught");
	}
	note("end");
}

function throwsInBody(): void {
	let i = 1;
	try {
		while (mk(i).id < 5) {
			note(`body${i}`);
			boom(i + 1);
			i++;
		}
		note("unreached");
	} catch (e) {
		note("caught");
	}
	note("end");
}

function returns(): int32 {
	let i = 1;
	while (mk(i).id < 5) {
		if (i == 2) { return i; }
		i++;
	}
	return 0;
}

function two(): void {
	let i = 1;
	while (mk(i).id < mk(i + 10).id - 9 + 2 - i) {
		note(`body${i}`);
		i++;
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

function classTest(): void {
	let i = 1;
	while (new C(i).id < 3) {
		note(`body${i}`);
		i++;
	}
	note("end");
}

function ternary(c: boolean): void {
	let i = 1;
	while ((c ? mk(i) : mk(i + 100)).id < 3) {
		note(`body${i}`);
		i++;
	}
	note("end");
}

function doWhile(): void {
	let i = 1;
	do {
		note(`body${i}`);
		i++;
	} while (mk(i).id < 3);
	note("end");
}

plain();
flush("while");
or(false);
flush("or");
and();
flush("and");
forLoop();
flush("for");
continues();
flush("continue");
breaks();
flush("break");
nested();
flush("nested");
throwsInTest();
flush("throws in test");
throwsInBody();
flush("throws in body");
note(`${returns()}`);
flush("return");
two();
flush("two");
classTest();
flush("class");
ternary(true);
flush("ternary");
doWhile();
flush("do while");
