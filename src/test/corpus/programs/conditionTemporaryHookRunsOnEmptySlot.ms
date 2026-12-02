// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @xfail(raiser): the Raiser runs a hook on an empty slot only for a local the author declared, so the three `skipped` lines end without `bare0` and `loop test` starts without it; card 2026-12-01-raiser-runs-no-hook-on-the-empty-slot-of-a-compiler-temporary
// @stdout: elif skipped: if end bare0 |
// @stdout: elif taken: elif end bare1 |
// @stdout: or skipped: if end bare0 |
// @stdout: or taken: if end bare2 |
// @stdout: and skipped: else end bare0 |
// @stdout: and taken: if end bare3 |
// @stdout: loop test: bare0 body1 bare1 body2 bare2 bare3 end |
// note: the slot of an `else if` condition's temporary, or of the right operand of `&&` or `||`, belongs to the scope that holds the statement, which destroys it at its exit whether or not the operand ran: a struct hook runs on the empty slot, as it does on a moved-from value, so it must tolerate zeros. A loop's test stores each new value over the last one, so the hook runs on the empty slot at the first test.

let trace = "";

function note(s: string): void { trace = trace + s + " "; }

function flush(tag: string): void {
	console.log(`${tag}: ${trace}|`);
	trace = "";
}

struct Bare { id: int32; }

function onDestroy(this ref b: Bare): void { note(`bare${b.id}`); }

function mkBare(i: int32): Bare { return { id: i }; }

function elif(c: boolean): void {
	if (c) { note("if"); }
	else if (mkBare(1).id == 1) { note("elif"); }
	note("end");
}

function or(c: boolean): void {
	if (c || mkBare(2).id == 2) { note("if"); }
	note("end");
}

function and(c: boolean): void {
	if (c && mkBare(3).id == 3) { note("if"); } else { note("else"); }
	note("end");
}

function loopTest(): void {
	let i = 1;
	while (mkBare(i).id < 3) {
		note(`body${i}`);
		i++;
	}
	note("end");
}

elif(true);
flush("elif skipped");
elif(false);
flush("elif taken");
or(true);
flush("or skipped");
or(false);
flush("or taken");
and(false);
flush("and skipped");
and(true);
flush("and taken");
loopTest();
flush("loop test");
