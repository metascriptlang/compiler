// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: n9 closed: 8
// @stdout: closed: 8 10
// @stdout: 22 sx null closed: 8 10
// @stdout: closed: 8 10 22
// @stdout: 31 closed: 8 10 22
// @stdout: closed: 8 10 22 31

struct R { id: int32; }
let closed = "closed:";
function onDestroy(this r: R): void { if (r.id != 0) closed += ` ${r.id}`; }
function mk(id: int32): R { return { id: id }; }

type T = R | int32;
type W = R | string | null;
struct Box { u: T; }

function idU(u: T): string {
	if (typeof u == "number") return "n" + u.toString();
	return u.id.toString();
}

function idW(w: W): string {
	if (w == null) return "null";
	if (typeof w == "string") return "s" + w.toString();
	return w.id.toString();
}

function elementArgument(): void {
	const arr: T[] = [mk(8), 9, mk(10)];
	arr[0] = 11;
	const held = idU(arr[1]);
	console.log(`${held} ${closed}`);
}

function structArmArgument(): void {
	const arr: W[] = ["x", null, mk(22)];
	const a = idW(arr[2]);
	const b = idW(arr[0]);
	const c = idW(arr[1]);
	console.log(`${a} ${b} ${c} ${closed}`);
}

function fieldArgument(): void {
	const box: Box = { u: mk(31) };
	const held = idU(box.u);
	console.log(`${held} ${closed}`);
}

elementArgument();
console.log(closed);
structArmArgument();
console.log(closed);
fieldArgument();
console.log(closed);
