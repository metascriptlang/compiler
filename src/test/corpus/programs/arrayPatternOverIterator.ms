// @stdout: closed
// @stdout: pair 7 8
// @stdout: closed
// @stdout: rest 7 2 8 9
// @stdout: closed
// @stdout: hole 8 9
// @stdout: default 7 5
// @stdout: closed
// @stdout: assign 7 8
// @stdout: closed
// @stdout: param 78
// @stdout: closed
// @stdout: helper 14 16
// @stdout: strings ann bob
// @stdout: nested 1 2 1
// @stdout: caught
// @stdout: array 1 2 4 s
function* count() {
	try {
		yield 7;
		yield 8;
		yield 9;
	} finally {
		console.log("closed");
	}
}

function* names() {
	yield "ann";
	yield "bob";
	yield "cy";
}

function* inner() {
	yield 1;
	yield 2;
	yield 3;
}

function* nested() {
	yield inner();
	yield inner();
}

function boom(): int32 {
	throw new Error("boom");
}

function sum([a, b]: Iterator<int32>): number {
	return a * 10 + b;
}

const [a, b] = count();
console.log("pair", a, b);

const [first, ...others] = count();
console.log("rest", first, others.length, others[0], others[1]);

const [, second, third] = count();
console.log("hole", second, third);

function* one() {
	yield 7;
}
const [p, q = 5] = one();
console.log("default", p, q);

let x = 0;
let y = 0;
[x, y] = count();
console.log("assign", x, y);

console.log("param", sum(count()));

const [m, n] = count().map((v) => v * 2);
console.log("helper", m, n);

const [s, t = "none"] = names();
console.log("strings", s, t);

const [[i, j], [k]] = nested();
console.log("nested", i, j, k);

try {
	const [u, w = boom()] = one();
	console.log("unreachable", u, w);
} catch (e) {
	console.log("caught");
}

const xs = [1, 2, 3];
const [e0, e1] = xs;
const pair: [number, string] = [4, "s"];
const [e2, e3] = pair;
console.log("array", e0, e1, e2, e3);
