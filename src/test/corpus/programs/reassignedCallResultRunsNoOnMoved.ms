// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: local: release5 now6 release6
// @stdout: named: release5 now6 n6 release6
// @stdout: field: release1 field2 release2
// @stdout: element: release3 elem4 release4
// @stdout: class: release5 now6 release6
// note: a call result assigned into an existing place (a local, a field, an array element) is sunk into it with no was-moved hook on the temporary the call returned, so the struct's onMoved never runs; only the value the place held is destroyed. A class has no onMoved and is the control.
struct Tok { id: int32; }
struct Named { id: int32; name: string; }
class Res { id: int32; constructor(id: int32) { this.id = id; } }
class Box { t: Tok; constructor() { this.t = mint(1); } }

let seen: string = "";
function onMoved(this ref t: Tok): void { seen += ` moved-from${t.id}`; }
function onDestroy(this t: Tok): void { if (t.id != 0) seen += ` release${t.id}`; }
function onMoved(this ref n: Named): void { seen += ` moved-from${n.id}`; }
function onDestroy(this n: Named): void { if (n.id != 0) seen += ` release${n.id}`; }
function onDestroy(this r: Res): void { seen += ` release${r.id}`; }

function mint(id: int32): Tok { return { id }; }
function mintNamed(id: int32): Named { return { id, name: `n${id}` }; }
function makeRes(id: int32): Res { return new Res(id); }
function report(tag: string): void { console.log(`${tag}:${seen}`); seen = ""; }

function local(): void {
	let t = mint(5);
	t = mint(6);
	seen += ` now${t.id}`;
}
function named(): void {
	let t = mintNamed(5);
	t = mintNamed(6);
	seen += ` now${t.id} ${t.name}`;
}
function field(): void {
	const b = new Box();
	b.t = mint(2);
	seen += ` field${b.t.id}`;
}
function element(): void {
	const arr: Tok[] = [{ id: 3 }];
	arr[0] = mint(4);
	seen += ` elem${arr[0].id}`;
}
function control(): void {
	let r = makeRes(5);
	r = makeRes(6);
	seen += ` now${r.id}`;
}

local(); report("local");
named(); report("named");
field(); report("field");
element(); report("element");
control(); report("class");
