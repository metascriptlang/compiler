// @skip-js: the JS backend runs no onDestroy hook
// @stdout: destroyed 8 | 4 7 | 1
// note: an owner's onDestroy reads its inline struct field while the cell is alive, a subclass reads the base's field through the base type and lays its own struct field past it, and a module-level owner holds its field like a local one

struct Pt { x: int32; y: int32; }

class Dying { p: Pt = { x: 1, y: 2 }; }
let seen: int32 = 0;
function onDestroy(this d: Dying): void { seen = d.p.x; }

class Base { p: Pt = { x: 1, y: 2 }; }
class Derived extends Base { q: Pt = { x: 3, y: 4 }; n: int32 = 7; }

function readBase(b: Base): int32 { return b.p.x; }

const global = new Base();

function main(): void {
	let d: Dying | null = new Dying();
	d.p.x = 8;
	d = null;
	const e = new Derived();
	e.p.x = 4;
	console.log(`destroyed ${seen}`, "|", `${readBase(e)} ${e.n}`, "|", `${global.p.x}`);
}
main();
