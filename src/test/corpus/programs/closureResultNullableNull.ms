// @stdout: union box
// @stdout: union-int box
// @stdout: bare 7
// @stdout: bare-lambda
// @stdout: union-str box
// @stdout: field box
// @stdout: end 5 true
// A closure that declares the nullable union as its result and returns null, called through a
// slot of the same type: a function-typed payload, an int32, a string, no capture, a field.
class Box { v: string = "box"; }
type Done = () => void;
class Holder { cb: (() => int32 | null) | null = null; }

const keepDone: (() => Done | null)[] = [];
const keepInt: (() => int32 | null)[] = [];
const keepStr: (() => string | null)[] = [];

function laterDone(cb: () => Done | null): void { keepDone.push(cb); }
function laterInt(cb: () => int32 | null): void { keepInt.push(cb); }
function laterStr(cb: () => string | null): void { keepStr.push(cb); }

function main(): void {
	const b = new Box();
	laterDone((): Done | null => { console.log("union " + b.v); return null; });
	laterInt((): int32 | null => { console.log("union-int " + b.v); return null; });
	laterStr((): string | null => { console.log("union-str " + b.v); return null; });
	laterInt((): int32 | null => { console.log("bare 7"); return null; });
	const h = new Holder();
	h.cb = (): int32 | null => { console.log("field " + b.v); return null; };
	laterInt(() => { console.log("bare-lambda"); return null; });
	let nulls = 0;
	for (const f of keepDone) { if (f() == null) nulls += 1; }
	for (const f of keepInt) { if (f() == null) nulls += 1; }
	for (const f of keepStr) { if (f() == null) nulls += 1; }
	const fc = h.cb;
	const fieldNull = fc != null && fc() == null;
	console.log("end " + String(nulls) + " " + String(fieldNull));
}
main();
