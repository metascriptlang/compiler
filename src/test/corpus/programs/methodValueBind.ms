// @stdout: 16 13
// @stdout: xy10
// @stdout: 42 7
// @stdout: 12 45 42
// @stdout: false false false
// @stdout: 101 102 10
// bind with leading arguments is partial application, and bind on a function value is a new function value
// of the same type with `this` ignored; every bind is a fresh value that equals no other.
class Counter {
	n: number = 3;
	add(a: number, b: number): number { return this.n + a + b; }
	label(p: string, q: string): string { return p + q + this.n; }
	static make(k: number, m: number): number { return k * m; }
}

class Pal {
	tag: string = "p";
}

function main(): void {
	const a = new Counter();
	const o = new Counter();
	o.n = 10;
	const f = a.add.bind(o, 1);
	const g = a.add.bind(o, 1, 2);
	console.log(`${f(5)} ${g()}`);
	console.log(a.label.bind(o, "x")("y"));
	const s = Counter.make.bind(Counter, 6);
	console.log(`${s(7)} ${Counter.make.bind(Counter, 7, 1)()}`);
	const arrow = (x: number, y: number): number => x * 10 + y;
	console.log(`${arrow.bind(a)(1, 2)} ${arrow.bind(a, 4)(5)} ${arrow.bind(a, 4, 2)()}`);
	console.log(`${a.add.bind(o, 1) === a.add.bind(o, 1)} ${arrow.bind(a) === arrow} ${arrow.bind(a, 4) === arrow.bind(a, 4)}`);
	function plain(x: number): number { return x + 100; }
	const pl = new Pal();
	const withObj = (t: Pal, n: number): string => t.tag + n;
	console.log(`${plain.bind(null)(1)} ${plain.bind(null, 2)()} ${withObj.bind(a, pl)(9).length + 8}`);
}

main();
