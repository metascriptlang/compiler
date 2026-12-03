// @stdout: call threw
// @stdout: call sink threw
// @stdout: new threw
// @stdout: super threw
// @stdout: super three threw
// @stdout: super raise first threw
// @stdout: reached 3 2
// note: an owned argument evaluated before a later argument whose call raises is released when the raise leaves the call, through a plain call, a sink parameter, new and super alike; the ledger of every lane and the Raiser's program-end audit see no array left. Same output on every lane.

function boom(n: number): number {
	if (n < 1) throw new RangeError("boom");
	return n;
}

function take(own: number[], n: number): number {
	return own.length + n;
}

function takeSink(sink own: number[], n: number): number {
	return own.length + n;
}

class Base {
	own: number[];
	n: number;
	constructor(sink own: number[], n: number) {
		this.own = own;
		this.n = n;
	}
}

class Kid extends Base {
	constructor(n: number) {
		super([], boom(n));
	}
}

class Three {
	own: number[];
	n: number;
	more: number[];
	constructor(sink own: number[], n: number, sink more: number[]) {
		this.own = own;
		this.n = n;
		this.more = more;
	}
}

class KidThree extends Three {
	constructor(n: number) {
		super([], boom(n), [1]);
	}
}

class Last {
	n: number;
	own: number[];
	constructor(n: number, sink own: number[]) {
		this.n = n;
		this.own = own;
	}
}

class KidLast extends Last {
	constructor(n: number) {
		super(boom(n), [1, 2]);
	}
}

try { console.log(take([1], boom(0))); } catch (e) { console.log("call threw"); }
try { console.log(takeSink([1], boom(0))); } catch (e) { console.log("call sink threw"); }
try { new Base([1], boom(0)); } catch (e) { console.log("new threw"); }
try { new Kid(0); } catch (e) { console.log("super threw"); }
try { new KidThree(0); } catch (e) { console.log("super three threw"); }
try { new KidLast(0); } catch (e) { console.log("super raise first threw"); }
const kid = new KidLast(3);
console.log(`reached ${kid.n} ${kid.own.length}`);
