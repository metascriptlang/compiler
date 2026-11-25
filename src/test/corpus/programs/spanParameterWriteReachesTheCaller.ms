// @stdout: spread 65 | push 65 66 | shared 65 | local 65 65 | after 65 7 | field 65 65 | member 65 | kept 65 cursor 1
function spread(text: string, buf: Span<uint8>): void {
	const source: Vec<uint8> = [...text.asBytes()];
	buf[0] = source[0];
}

function pushed(buf: Span<uint8>): void {
	const own: uint8[] = [];
	own.push(65);
	own.push(66);
	buf[0] = own[0];
	buf[1] = own[1];
}

function readsThenWrites(other: Readonly<Span<uint8>>, buf: Span<uint8>): void {
	let own: Vec<uint8> = [...other];
	own.push(7);
	buf[0] = own[0];
	buf[1] = own[own.length - 1];
}

let out: Vec<uint8> = new Array(4);
let pushedInto: Vec<uint8> = new Array(4);
let shared: uint8[] = new Array(4);

function local(): string {
	let v: Vec<uint8> = new Array(4);
	spread("AB", v);
	let u: uint8[] = new Array(4);
	spread("AB", u);
	return `local ${v[0]} ${u[0]}`;
}

function after(): string {
	const text: Vec<uint8> = [65, 66];
	let v: Vec<uint8> = new Array(4);
	readsThenWrites(text, v);
	return `after ${v[0]} ${v[1]}`;
}

class Holder {
	buf: Vec<uint8> = new Array(4);
}

struct Packet {
	buf: Vec<uint8>;
}

function fields(): string {
	const h = new Holder();
	spread("AB", h.buf);
	let p: Packet = { buf: new Array(4) };
	spread("AB", p.buf);
	return `field ${h.buf[0]} ${p.buf[0]}`;
}

class Encoder {
	log: uint8[] = [];
	put(buf: Span<uint8>): void {
		this.log.push(1);
		buf[0] = 65;
	}
}

function member(): string {
	const e = new Encoder();
	let v: Vec<uint8> = new Array(4);
	e.put(v);
	return `member ${v[0]}`;
}

let gvec: Vec<int32> = [1, 2, 3, 4];

function growThenRead(v: Readonly<Span<int32>>): int32 {
	for (let i: int32 = 0; i < 3000; i += 1) gvec.push(i);
	const junk: int32[][] = [];
	for (let i = 0; i < 64; i++) junk.push([9, 9, 9, 9, 9, 9, 9, 9]);
	return v[0];
}

function cursor(): int32 {
	const c = gvec;
	return growThenRead(c);
}

let gv: uint8[] = [65, 66];

function resetThenRead(v: Readonly<Span<uint8>>): int32 {
	const own: Vec<uint8> = [...v];
	gv = [own[1]];
	const junk: uint8[][] = [];
	for (let i = 0; i < 64; i++) junk.push([9, 9, 9, 9, 9, 9, 9, 9]);
	return v[0] as int32;
}

spread("AB", out);
pushed(pushedInto);
spread("AB", shared);
console.log(`spread ${out[0]} | push ${pushedInto[0]} ${pushedInto[1]} | shared ${shared[0]} | ${local()} | ${after()} | ${fields()} | ${member()} | kept ${resetThenRead(gv)} cursor ${cursor()}`);
