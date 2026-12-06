// @xfail(raiser): a view of a nested class field reads the array that replaced it on the Raiser: card .inbox/compiler/2026-12-04-raiser-a-view-of-a-nested-class-field-reads-the-replaced-array
// @stdout: nested 10 10 10
function churn(): int32 {
	const junk: string[] = [];
	for (let i = 0; i < 64; i++) junk.push("x" + i.toString() + "y");
	const nums: int32[][] = [];
	for (let i = 0; i < 64; i++) nums.push([9, 9, 9, 9, 9, 9, 9, 9]);
	return junk.length + nums.length;
}

function sumInts(v: Readonly<Span<int32>>): int32 {
	let sum = 0;
	for (let i = 0; i < v.length; i++) sum = sum + v[i];
	return sum;
}

function four(): int32[] {
	const a: int32[] = [];
	for (let i: int32 = 1; i <= 4; i++) a.push(i);
	return a;
}

struct Held {
	s: Readonly<Span<int32>>;
	n: int32;
}

class Box {
	a: int32[] = four();
}

class Deep {
	box: Box = new Box();

	held(): Held {
		return { s: this.box.a, n: 1 };
	}
}

class Deeper {
	deep: Deep = new Deep();

	held(): Held {
		return { s: this.deep.box.a, n: 1 };
	}
}

function replaceBoxThenSum(d: Deep, h: Held): int32 {
	d.box = new Box();
	d.box.a = [];
	churn();
	return sumInts(h.s);
}

function replaceDeepThenSum(o: Deeper, h: Held): int32 {
	o.deep = new Deep();
	o.deep.box.a = [];
	churn();
	return sumInts(h.s);
}

function throughTwoCalls(d: Deep, h: Held): int32 {
	return replaceBoxThenSum(d, h);
}

function nested(): string {
	const d = new Deep();
	const oneLevel = replaceBoxThenSum(d, d.held());
	const o = new Deeper();
	const twoLevels = replaceDeepThenSum(o, o.held());
	const e = new Deep();
	const twoCalls = throughTwoCalls(e, e.held());
	return `nested ${oneLevel} ${twoLevels} ${twoCalls}`;
}
console.log(nested());
