// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: made 1
// @stdout: base hook 11
// @stdout: made 2
// @stdout: base hook 22
// @stdout: made 3
// @stdout: base hook 33
// @stdout: made 4
// @stdout: base hook 44
// @stdout: made 5
// @stdout: base hook 55
// @stdout: made 6
// @stdout: leaf hook 66
// @stdout: base hook 66
// @stdout: made 7
// @stdout: made 8
// @stdout: holder hook 88
// @stdout: made 9
// @stdout: holder hook 99
// @stdout: made 10
// @stdout: holder hook 100
// @stdout: made 11
// @stdout: holder hook 111
// @stdout: ring hooks 2
// @stdout: end
// note: a base class's onDestroy runs for a subclass that adds only scalar fields and has no hook of its own, through a deeper subclass, a generic subclass, a generic subclass of a generic base (int32 and string arguments, two levels down), a plain subclass of a generic instance, a Base-typed local, a Base array and the cycle collector; a subclass with its own hook runs it first and then the base's.

import { collectCycles } from "std/runtime";

class Base {
	id: int32 = 1;
}
function onDestroy(this b: Base): void {
	console.log(`base hook ${b.id}`);
}
class Mid extends Base {
	m: int32 = 2;
}
class Low extends Mid {
	n: int32 = 3;
}
class Box<T> extends Base {
	v: T;
	constructor(v: T) {
		super();
		this.v = v;
	}
}
class Leaf extends Base {
	k: int32 = 4;
}
function onDestroy(this l: Leaf): void {
	console.log(`leaf hook ${l.id}`);
}

function one(): void {
	const b = new Mid();
	b.id = 11;
	console.log("made 1");
}
function two(): void {
	const b = new Low();
	b.id = 22;
	console.log("made 2");
}
function three(): void {
	const b = new Box<int32>(7);
	b.id = 33;
	console.log("made 3");
}
function four(): void {
	const b: Base = new Mid();
	b.id = 44;
	console.log("made 4");
}
function five(): void {
	const all: Base[] = [new Mid()];
	all[0].id = 55;
	console.log("made 5");
}
function six(): void {
	const l = new Leaf();
	l.id = 66;
	console.log("made 6");
}

class Holder<T> {
	id: int32 = 1;
	v: T;
	constructor(v: T) {
		this.v = v;
	}
}
function onDestroy<T>(this h: Holder<T>): void {
	console.log(`holder hook ${h.id}`);
}
class Pair<T> extends Holder<T> {
	w: T;
	constructor(v: T) {
		super(v);
		this.w = v;
	}
}
class Tri<T> extends Pair<T> {
	z: T;
	constructor(v: T) {
		super(v);
		this.z = v;
	}
}
class Fixed extends Holder<int32> {
	k: int32 = 5;
	constructor() {
		super(0);
	}
}
function eight(): void {
	const p = new Pair<int32>(3);
	p.id = 88;
	console.log("made 8");
}
function nine(): void {
	const p = new Pair<string>("s");
	p.id = 99;
	console.log("made 9");
}
function ten(): void {
	const p = new Tri<string>("t");
	p.id = 100;
	console.log("made 10");
}
function eleven(): void {
	const p = new Fixed();
	p.id = 111;
	console.log("made 11");
}

let ringHooks: int32 = 0;
class RingBase {
	id: int32 = 0;
	peer: RingBase | null = null;
}
function onDestroy(this r: RingBase): void {
	ringHooks += 1;
}
class RingMid extends RingBase {
	m: int32 = 2;
}
function seven(): void {
	const a = new RingMid();
	const b = new RingMid();
	a.peer = b;
	b.peer = a;
	console.log("made 7");
}

one();
two();
three();
four();
five();
six();
seven();
eight();
nine();
ten();
eleven();
collectCycles();
console.log(`ring hooks ${ringHooks}`);
console.log("end");
