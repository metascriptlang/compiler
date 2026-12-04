// @stdout: local 1 false 2 3 | cell 5 false 4.5 7 | reset 0 true 0.5 1 | ext 10
// note: a ref, out and this-ref parameter of a scalar struct declared in another module is the address of the caller's struct, from a frame block local and from a cell held in a class field, so caller and callee in separate chunks agree on the by-address parameter

import { Gauge, advance, reset, bumpLo } from "./lib/gauge";

class Rack { g: Gauge = { lo: 4, on: true, hi: 1.5, n: 3 }; }

function main(): void {
	let a: Gauge = { lo: 0, on: true, hi: 1, n: 1 };
	advance(a, 1);
	const local = `local ${a.lo} ${a.on} ${a.hi} ${a.n}`;
	const r = new Rack();
	advance(r.g, 3);
	const cell = `cell ${r.g.lo} ${r.g.on} ${r.g.hi} ${r.g.n}`;
	let z: Gauge;
	reset(out z);
	const rs = `reset ${z.lo} ${z.on} ${z.hi} ${z.n}`;
	let e: Gauge = { lo: 1, on: false, hi: 0, n: 0 };
	e.bumpLo();
	r.g.bumpLo();
	const ext = `ext ${e.lo + r.g.lo}`;
	console.log(local, "|", cell, "|", rs, "|", ext);
}
main();
