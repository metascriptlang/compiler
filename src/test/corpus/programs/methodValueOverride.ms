// @stdout: 1 11 0
// @stdout: false true true
// @stdout: 12 1
// The method a read picks is the one the receiver's class runs, whatever type names the
// receiver, and `super.m` read as a value is the parent's method on the same object.
class Base {
	v: number = 1;
	tick(): number { return this.v; }
}
class Derived extends Base {
	tick(): number { return this.v + 10; }
	parent(): () => number { const s = super.tick; return s; }
}

function main(): void {
	const b = new Base();
	const d = new Derived();
	const asBase: Base = d;
	const fb = b.tick;
	const fd = d.tick;
	const fa = asBase.tick;
	console.log(`${fb()} ${fd()} ${new Base().tick === b.tick ? 0 : 2}`);
	console.log(`${fb === fd} ${fd === fa} ${fa() === fd()}`);
	const ft = asBase.tick;
	console.log(`${ft() + 1} ${d.parent()()}`);
}

main();
