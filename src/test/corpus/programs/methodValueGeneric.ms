// @stdout: 5 hi
// @stdout: true true
// @stdout: 7 a
// @stdout: 9 9 4
// @stdout: 5 hi
// @stdout: 0
// @stdout: v5 3 z
// @stdout: false false 7
// @stdout: 3 4 6
// a method of a generic class read as a value is the method of that instance, and a generic method read
// into a typed slot is instantiated for it; both compare as the method, as in TS.
class Box<T> {
	v: T;
	constructor(v: T) { this.v = v; }
	get(): T { return this.v; }
	put(x: T, y: T): T { return x; }
	map<U>(f: (t: T) => U): U { return f(this.v); }
	static make<U>(u: U): U { return u; }
}

class Named extends Box<int32> {}

class Picker {
	n: int32 = 4;
	pick<U>(u: U): U { return u; }
	both<U>(u: U, k: int32): U { return u; }
}

function apply<F>(f: F): F { return f; }

function run(f: (u: int32) => int32): int32 {
	return f(7);
}

function main(): void {
	const a = new Box<int32>(5);
	const b = new Box<string>("hi");
	const f = a.get;
	const g = b.get;
	console.log(`${f()} ${g()}`);
	const c = new Box<int32>(6);
	const i = new Named(9);
	console.log(`${a.get === c.get} ${a.get === a.get}`);
	const p = new Picker();
	const asInt: (u: int32) => int32 = p.pick;
	const asString: (u: string) => string = p.pick;
	console.log(`${run(p.pick)} ${asString("a")}`);
	const inherited = i.get;
	console.log(`${inherited()} ${i.get.call(i)} ${p.pick.call(p, 4)}`);
	console.log(`${a.get.call(a)} ${b.get.apply(b, [])}`);
	console.log(asInt(0));
	const m: (f: (t: int32) => string) => string = a.map;
	const mk: (u: int32) => int32 = Box.make;
	console.log(`${m((t: int32): string => "v" + t)} ${mk(3)} ${b.put.bind(b, "z")("q")}`);
	console.log(`${a.put.bind(a, 1) === a.put.bind(a, 1)} ${a.get.bind(a) === a.get} ${a.put.bind(a, 7, 8)()}`);
	const viaApply: (u: int32) => int32 = apply(p.pick);
	const viaExplicit = apply<(u: int32) => int32>(p.pick);
	const viaGenericClass: (f: (t: int32) => int32) => int32 = apply(a.map);
	console.log(`${viaApply(3)} ${viaExplicit(4)} ${viaGenericClass((t: int32): int32 => t + 1)}`);
}

main();
