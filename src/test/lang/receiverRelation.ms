type ReceiverBuffer = string;
type ReceiverCount = int32;

function shout(this s: string): string { return s + "!"; }

function orNil(this s: string | null): string { return s == null ? "nil" : "v:" + s; }

function twice(this n: number): number { return n * 2; }

function bufferSize(this b: ReceiverBuffer): number { return b.length; }

function countUp(this c: ReceiverCount): int32 { return c + 1; }

test "a string literal receives a string extension" {
	const lit = "abc";
	assert lit.shout() == "abc!";
	assert "inline".shout() == "inline!";
}

test "a value and null receive a nullable extension" {
	const s: string = "x";
	let m: string | null = null;
	assert s.orNil() == "v:x";
	assert m.orNil() == "nil";
}

test "an integer converts into a number receiver as a call would" {
	const k = 7;
	assert k.twice() == 14;
	assert (5).twice() == 10;
}

test "an alias of a primitive receives by its target" {
	const b: ReceiverBuffer = "hello";
	const c: ReceiverCount = 4;
	assert b.bufferSize() == 5;
	assert "zz".bufferSize() == 2;
	assert c.countUp() == 5;
}

interface Round { kind: "round" | "oval"; r: number }
interface Boxy { kind: "boxy" | "cube"; side: number }
function area(this x: Readonly<Round>): number { return x.r * 3; }
function area(this x: Readonly<Boxy>): number { return x.side * x.side; }

class Counter { n = 1 }
function bump(this c: Counter): number { return c.n + 1; }
function total(this xs: number[]): number { let t: number = 0; for (const x of xs) t += x; return t; }

test "a satisfies value takes the one overload whose this its members fit" {
	const round = { kind: "round", r: 2 } satisfies Round;
	const boxy = { kind: "boxy", side: 4 } satisfies Boxy;
	assert round.area() == 6;
	assert boxy.area() == 16;
}

test "a named, a class and an array receiver resolve as before" {
	const named: Boxy = { kind: "boxy", side: 3 };
	const xs: number[] = [1, 2, 3];
	assert named.area() == 9;
	assert new Counter().bump() == 2;
	assert xs.total() == 6;
}

interface Disc { kind: "round" | "oval"; r: number }
interface DiscBase { kind: "round" | "oval" }
function weigh(s: Readonly<Disc>): string { return "disc" + s.r; }
function weigh(s: string): string { return "text" + s; }
function sized(s: Readonly<Disc>): string;
function sized(s: Readonly<DiscBase>): string;
function sized(s: Readonly<Disc> | Readonly<DiscBase>): string { return "kind:" + s.kind; }

test "an overloaded function takes a satisfies value, its copy and a named value as a single function does" {
	const kept = { kind: "round", r: 2 } satisfies Disc;
	const copy = kept;
	const named: Disc = { kind: "oval", r: 3 };
	assert weigh(kept) == "disc2";
	assert weigh(copy) == "disc2";
	assert weigh(named) == "disc3";
	assert weigh("x") == "textx";
}

test "an overload set of signatures takes a satisfies value that two of them admit" {
	const kept = { kind: "round", r: 2 } satisfies Disc;
	const named: Disc = { kind: "oval", r: 3 };
	assert sized(kept) == "kind:round";
	assert sized(named) == "kind:oval";
}
