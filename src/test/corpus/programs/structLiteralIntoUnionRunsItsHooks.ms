// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: r2 closed: r1
// @stdout: true closed: r1 r2 r3 r4
// @stdout: n r10 closed: r1 r2 r3 r4 r5 r9
// @stdout: object closed: r1 r2 r3 r4 r5 r9 r10 r8 s11 r12
// @stdout: closed: r1 r2 r3 r4 r5 r9 r10 r8 s11 r12 s13.

struct R { id: int32; }
struct S { id: int32; tag: string; }
let closed = "closed:";
function onDestroy(this r: R): void { if (r.id != 0) closed += ` r${r.id}`; }
function onDestroy(this s: S): void { if (s.id != 0) closed += ` s${s.id}`; }

type RU = R | int32;
type RW = R | string | null;
type RSN = R | S | int32;
struct Box { r: RU; }

function show(u: RU): string { return typeof u == "number" ? "n" : `r${u.id}`; }

function scalarArm(): void {
	let u: RU = { id: 1 };
	u = 5;
	u = { id: 2 };
	console.log(`${show(u)} ${closed}`);
}

function nullableArm(): void {
	let w: RW = { id: 3 };
	w = "x";
	w = { id: 4 };
	w = null;
	console.log(`${w == null} ${closed}`);
}

function inContainers(): void {
	const arr: RU[] = [{ id: 5 }, 6, 7];
	arr[0] = { id: 8 };
	let b: Box = { r: { id: 9 } };
	b.r = { id: 10 };
	console.log(`${show(arr[1])} ${show(b.r)} ${closed}`);
}

function threeArms(): void {
	let t: RSN = { id: 11, tag: "s" };
	t = { id: 12 };
	t = 0;
	t = { id: 13, tag: "t" };
	console.log(`${typeof t} ${closed}`);
}

scalarArm();
nullableArm();
inContainers();
threeArms();
console.log(`${closed}.`);
