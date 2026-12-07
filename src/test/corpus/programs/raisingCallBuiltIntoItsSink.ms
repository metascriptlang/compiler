// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: lit: R8;
// @stdout: arg: R7;
// @stdout: nested: R4;
// @stdout: dyn: R6 R5;
// @stdout: sinkArg: keep8 R8;
// @stdout: push: R5;
// @stdout: viewArg: view7 R7;
// @stdout: litRaise: R0 caught;
// @stdout: argRaise: R0 caught;
// @stdout: classOk: C1 C2;
// @stdout: classRaise: C0 C3 caught;
struct R { id: int32; }
struct Holder { r: R; tag: string; }
class Cell {
	id: int32;
	constructor(id: int32) {
		if (id > 100) throw new Error("id out of range");
		this.id = id;
	}
}
struct Outer { h: Holder; }

let seen: string = "";

function onDestroy(this r: R): void { seen += ` R${r.id}`; }

function mk(id: int32): R {
	if (id > 100) throw new Error("id out of range");
	return { id: id };
}
function onDestroy(this c: Cell): void { seen += ` C${c.id}`; }
function keep(sink r: R): void { seen += ` keep${r.id}`; }
function view(r: R): void { seen += ` view${r.id}`; }
function take(h: Holder): void { }

function lit(): void { const h: Holder = { r: mk(8), tag: "t" }; }
function arg(): void { take({ r: mk(7), tag: "t" }); }
function nested(): void { const o: Outer = { h: { r: mk(4), tag: "t" } }; }
function dyn(): void { const xs: R[] = [mk(6), mk(5)]; }
function sinkArg(): void { keep(mk(8)); }
function push(): void { const xs: R[] = []; xs.push(mk(5)); }
function viewArg(): void { view(mk(7)); }
function litRaise(): void { const h: Holder = { r: mk(200), tag: "t" }; }
function argRaise(): void { take({ r: mk(200), tag: "t" }); }

function classOk(): void { const xs: Cell[] = [new Cell(1), new Cell(2)]; }
function classRaise(): void { const xs: Cell[] = [new Cell(3), new Cell(200)]; }

function report(name: string, f: () => void): void {
	seen = "";
	try { f(); } catch (e) { seen += " caught"; }
	console.log(`${name}:${seen};`);
}

report("lit", lit);
report("arg", arg);
report("nested", nested);
report("dyn", dyn);
report("sinkArg", sinkArg);
report("push", push);
report("viewArg", viewArg);
report("litRaise", litRaise);
report("argRaise", argRaise);
report("classOk", classOk);
report("classRaise", classRaise);
