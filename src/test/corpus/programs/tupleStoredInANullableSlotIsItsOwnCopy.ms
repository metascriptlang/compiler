// @stdout: held made made made | scalar 9 1 | local 9 1 | nullable 1 1 9 | nested 9 2 | struct 9 1 | shared 9 1 2
// note: a tuple copied into a `T | null` slot is its own copy, as every other tuple copy is: a tuple member's value is copied and an array member stays shared. Before, the Raiser shared the tuple between the slot and its source, so `held = made; return made` let the caller's destructuring move the elements out of the held tuple and the next `held ?? make()` returned nil closures ("attempt to access a nil address"; UnderRealm's settings panel in the Alloium editor).
let held: [() => string, (v: string) => void] | null = null;

function make(): [() => string, (v: string) => void] {
	let v = "made";
	return [(): string => v, (n: string): void => { v = n; }];
}

function heldPair(): [() => string, (v: string) => void] {
	const made = held ?? make();
	held = made;
	return made;
}

let scalarHeld: [number, string] | null = null;

function scalar(): string {
	let a: [number, string] = [1, "x"];
	scalarHeld = a;
	a[0] = 9;
	return `scalar ${a[0]} ${scalarHeld![0]}`;
}

function local(): string {
	let m: [number, string] | null = null;
	let a: [number, string] = [1, "x"];
	if (m == null) m = a;
	a[0] = 9;
	return `local ${a[0]} ${m![0]}`;
}

function nullable(): string {
	let a: [number, string] = [1, "x"];
	let m: [number, string] | null = a;
	let b: [number, string] | null = m;
	b![0] = 9;
	return `nullable ${a[0]} ${m![0]} ${b![0]}`;
}

function nested(): string {
	let a: [number, [number, string]] = [1, [2, "y"]];
	let m: [number, [number, string]] | null = null;
	m = a;
	a[1][0] = 9;
	return `nested ${a[1][0]} ${m![1][0]}`;
}

struct Holder { t: [number, string] }

function inStruct(): string {
	let s: Holder = { t: [1, "x"] };
	let m: Holder | null = null;
	m = s;
	s.t[0] = 9;
	return `struct ${s.t[0]} ${m!.t[0]}`;
}

function shared(): string {
	let a: [number, number[]] = [1, [5]];
	let m: [number, number[]] | null = null;
	m = a;
	a[1].push(6);
	a[0] = 9;
	return `shared ${a[0]} ${m![0]} ${m![1].length}`;
}

const [r1, w1] = heldPair();
const [r2, w2] = heldPair();
const [r3, w3] = heldPair();
console.log(`held ${r1()} ${r2()} ${r3()} | ${scalar()} | ${local()} | ${nullable()} | ${nested()} | ${inStruct()} | ${shared()}`);
