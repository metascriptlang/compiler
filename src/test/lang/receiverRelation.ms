type ReceiverBuffer = string;
type ReceiverCount = int32;

function shout(this s: string): string { return s + "!"; }

function orNil(this s: string | null): string { return s == null ? "nil" : "v:" + s; }

function twice(this n: number): number { return n * 2; }

function bufferSize(this b: ReceiverBuffer): number { return b.length; }

function countUp(this c: ReceiverCount): int32 { return c + 1; }

interface Round { kind: "round" | "oval"; r: number }
interface Boxy { kind: "boxy" | "cube"; side: number }
function area(this x: Readonly<Round>): number { return x.r * 3; }
function area(this x: Readonly<Boxy>): number { return x.side * x.side; }

class Counter { n = 1 }
function bump(this c: Counter): number { return c.n + 1; }
function total(this xs: number[]): number { let t: number = 0; for (const x of xs) t += x; return t; }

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

test "a satisfies value takes the one overload whose this its members fit" {
	const round = { kind: "round", r: 2 } satisfies Round;
	const boxy = { kind: "boxy", side: 4 } satisfies Boxy;
	assert round.area() == 6;
	assert boxy.area() == 16;
}

test "a named-type receiver resolves its overloaded extension" {
	const named: Boxy = { kind: "boxy", side: 3 };
	assert named.area() == 9;
}

test "a class receiver resolves its extension" {
	assert new Counter().bump() == 2;
}

test "an array receiver resolves its extension" {
	const xs: number[] = [1, 2, 3];
	assert xs.total() == 6;
}

function seek(this b: Buffer, value: number, at: number = 0): string { return `buffer ${value} ${at}`; }
function seek(this s: Readonly<Span<uint8>>, value: uint8, at: int32 = 0): string { return `view ${value} ${at}`; }

test "a Buffer takes its own extension over one it reaches only as a Span, whatever the argument types" {
	const bytes = Buffer.alloc(4);
	const plain = new Uint8Array(4);
	const array: uint8[] = [1, 2];
	const v: uint8 = 2;
	const k: int32 = -1;
	const n: number = -1;
	assert bytes.seek(v, k) == "buffer 2 -1";
	assert bytes.seek(2, k) == "buffer 2 -1";
	assert bytes.seek(2, n) == "buffer 2 -1";
	assert bytes.seek(2) == "buffer 2 0";
	assert plain.seek(v, k) == "view 2 -1";
	assert array.seek(v, k) == "view 2 -1";
}
