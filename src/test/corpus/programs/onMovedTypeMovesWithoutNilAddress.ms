// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: end
// @stdout: destroy R 9
// @stdout: destroy R 6
// @stdout: end2
// @stdout: destroy R 5
// @stdout: end3
// @stdout: destroy Q 7 seven
// @stdout: destroy Q 4 four
// @stdout: end4
// @stdout: destroy Q 3 three

struct R { id: int32; }
function onDestroy(this r: R): void { console.log(`destroy R ${r.id}`); }
function onMoved(this ref r: R): void { console.log(`moved R ${r.id}`); r.id = -1; }
function mk(id: int32): R { return { id: id }; }
struct Holder { r: R; tag: string; }

struct Q { id: int32; label: string; }
function onDestroy(this q: Q): void { console.log(`destroy Q ${q.id} ${q.label}`); }
function onMoved(this ref q: Q): void { console.log(`moved Q ${q.id} ${q.label}`); q.id = -1; }
function mkQ(id: int32, label: string): Q { return { id: id, label: label }; }
struct QHolder { q: Q; tag: string; }

function intoHolder(): void {
	const t = mk(9);
	const h: Holder = { r: t, tag: "t" };
	console.log("end");
}

function reassign(): void {
	let a = mk(5);
	let b = mk(6);
	b = a;
	console.log("end2");
}

function stringStructIntoHolder(): void {
	const t = mkQ(7, "seven");
	const h: QHolder = { q: t, tag: "t" };
	console.log("end3");
}

function stringStructReassign(): void {
	let a = mkQ(3, "three");
	let b = mkQ(4, "four");
	b = a;
	console.log("end4");
}

intoHolder();
reassign();
stringStructIntoHolder();
stringStructReassign();
