// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: taken: begin new6 elif end drop6 |
// @stdout: skipped: begin if end |
// @stdout: chain: begin new6 new7 second end drop7 drop6 |
// @stdout: loop: new1 elif iter1 drop1 new2 elif iter2 drop2 end |
// note: an array a call returns, passed as a `Span` in an `else if` condition, is bound to a temporary ahead of that `if` by the pass that splits a span into data and length; the block that pass puts around the two belongs to the scope that holds the statement, so the array is destroyed at that scope's exit as any other temporary of an `else if` condition is (conditionTemporaryLivesToScopeEnd).

let trace = "";

function note(s: string): void { trace = trace + s + " "; }

function flush(tag: string): void {
	console.log(`${tag}: ${trace}|`);
	trace = "";
}

class C {
	id: int32;
	constructor(id: int32) {
		this.id = id;
		note(`new${id}`);
	}
}

function onDestroy(this c: C): void { note(`drop${c.id}`); }

function all(i: int32): C[] { return [new C(i)]; }

function count(s: Span<C>): int32 { return s.length; }

function elif(skip: boolean): void {
	note("begin");
	if (skip) { note("if"); }
	else if (count(all(6)) == 1) { note("elif"); }
	else { note("else"); }
	note("end");
}

function chain(skip: boolean): void {
	note("begin");
	if (skip) { note("if"); }
	else if (count(all(6)) == 2) { note("first"); }
	else if (count(all(7)) == 1) { note("second"); }
	note("end");
}

function loop(skip: boolean): void {
	for (let i = 1; i <= 2; i += 1) {
		if (skip) { note("if"); }
		else if (count(all(i)) == 1) { note("elif"); }
		note(`iter${i}`);
	}
	note("end");
}

elif(false);
flush("taken");
elif(true);
flush("skipped");
chain(false);
flush("chain");
loop(false);
flush("loop");
