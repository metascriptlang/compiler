// @stdout: bool true false
// @stdout: resolved true true|array true false true
// @stdout: u8 200 7|i8 -5 6|i16 -300 301|enum true false
// @stdout: race true|any false|raceEnum true|anyEnum false
// @stdout: actor true false
// @exit: 0
// note: Promise.all collects each one-byte value (boolean, uint8, int8, a one-byte enum) into its own array slot: a boolean slot is one byte, not a double, and an enum future holds its value inline, not in a box; Promise.race and Promise.any deliver boolean and enum values, and an actor method returning boolean joins like any other future.

enum E { A, B }

async function yes(): Promise<boolean> { return true; }
async function no(): Promise<boolean> { return false; }
async function u8(n: uint8): Promise<uint8> { return n; }
async function i8(n: int8): Promise<int8> { return n; }
async function i16(n: int16): Promise<int16> { return n; }
async function en(e: E): Promise<E> { return e; }

actor Flags {
	ok(): boolean { return true; }
	bad(): boolean { return false; }
}

async function main(): Promise<void> {
	const b = await Promise.all([yes(), no()]);
	console.log(`bool ${b[0]} ${b[1]}`);
	const p: Promise<boolean>[] = [Promise.resolve(true), Promise.resolve(true)];
	const r = await Promise.all(p);
	const arr = await Promise.all([yes(), no(), yes()]);
	console.log(`resolved ${r[0]} ${r[1]}|array ${arr[0]} ${arr[1]} ${arr[2]}`);
	const a = await Promise.all([u8(200), u8(7)]);
	const c = await Promise.all([i8(-5), i8(6)]);
	const d = await Promise.all([i16(-300), i16(301)]);
	const e = await Promise.all([en(E.B), en(E.A)]);
	console.log(`u8 ${a[0]} ${a[1]}|i8 ${c[0]} ${c[1]}|i16 ${d[0]} ${d[1]}|enum ${e[0] == E.B} ${e[1] == E.B}`);
	const rc = await Promise.race([yes(), yes()]);
	const an = await Promise.any([no(), no()]);
	const re = await Promise.race([en(E.B), en(E.B)]);
	const ae = await Promise.any([en(E.A), en(E.A)]);
	console.log(`race ${rc}|any ${an}|raceEnum ${re == E.B}|anyEnum ${ae == E.B}`);
	const f = new Flags();
	const fs = await Promise.all([f.ok(), f.bad()]);
	console.log(`actor ${fs[0]} ${fs[1]}`);
}
await main();
