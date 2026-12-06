// Atomic<T> from std/atomic: every operation, on integer widths and boolean, as a local, a struct field and an array element.
// One thread: the thread-crossing gate still refuses a cell reached from spawn, so the concurrent pin waits for that step.
// The JS and Raiser backends print the same, because their cell is a plain value.
//
// @stdout: 5|5|7
// @stdout: false|7|7
// @stdout: true|9
// @stdout: 3|1|0|6|2|3
// @stdout: true|true|true|true
// @stdout: 255|254|-300|-299|4294967296|4294967295
// @stdout: 2147483647|-2147483648|-2147483648|2147483647
// @stdout: 255|0|0|255
// @stdout: 18446744073709551615|1|1|18446744073709551615
// @stdout: 1|2|3|4
// @exit: 0

import { Atomic, MemoryOrder } from "std/atomic";

struct Counters {
	hits: Atomic<int32>;
	flags: Atomic<uint8>[2];
}

function lines(): void {
	let a: Atomic<int32> = { value: 0 };
	a.store(5 as int32);
	const l1 = a.load();
	const l2 = a.fetchAdd(2 as int32, MemoryOrder.Relaxed);
	const l3 = a.load(MemoryOrder.Acquire);
	console.log(`${l1}|${l2}|${l3}`);

	let expected = 1 as int32;
	const miss = a.compareExchange(expected, 9 as int32);
	console.log(`${miss}|${expected}|${a.load()}`);
	expected = 7;
	const hit = a.compareExchange(expected, 9 as int32, MemoryOrder.AcquireRelease);
	console.log(`${hit}|${a.load()}`);
}

function ops(): void {
	let a: Atomic<int32> = { value: 3 };
	console.log(`${a.exchange(1 as int32)}|${a.fetchSub(1 as int32)}|${a.fetchOr(6 as int32)}|${a.fetchAnd(3 as int32)}|${a.fetchXor(1 as int32)}|${a.load()}`);
}

function flag(): void {
	let b: Atomic<boolean> = { value: false };
	b.store(true);
	const first = b.load();
	const old = b.exchange(false);
	let expected = false;
	const won = b.compareExchange(expected, true, MemoryOrder.SequentiallyConsistent, MemoryOrder.Relaxed);
	console.log(`${first}|${old}|${b.load()}|${won}`);
}

function widths(): void {
	let u8: Atomic<uint8> = { value: 255 };
	let i16: Atomic<int16> = { value: -300 };
	let u64: Atomic<uint64> = { value: 1 };
	const a = u8.load();
	const b = u8.fetchSub(1 as uint8) - 1;
	const c = i16.load();
	const d = i16.fetchAdd(1 as int16) + 1;
	u64.fetchAdd(4294967295 as uint64);
	const e = u64.load();
	u64.store(4294967295 as uint64);
	console.log(`${a}|${b}|${c}|${d}|${e}|${u64.load()}`);
}

function wraps(): void {
	let a: Atomic<int32> = { value: 2147483647 };
	const a1 = a.fetchAdd(1 as int32);
	const a2 = a.load();
	const a3 = a.fetchSub(1 as int32);
	console.log(`${a1}|${a2}|${a3}|${a.load()}`);
	let b: Atomic<uint8> = { value: 255 };
	const b1 = b.fetchAdd(1 as uint8);
	const b2 = b.load();
	const b3 = b.fetchSub(1 as uint8);
	console.log(`${b1}|${b2}|${b3}|${b.load()}`);
	let u: Atomic<uint64> = { value: 0 };
	u.store(18446744073709551615 as uint64);
	const u1 = u.fetchAdd(2 as uint64);
	const u2 = u.load();
	const u3 = u.fetchSub(2 as uint64);
	console.log(`${u1}|${u2}|${u3}|${u.load()}`);
}

function containers(): void {
	let c: Counters = { hits: { value: 0 }, flags: [{ value: 0 }, { value: 0 }] };
	c.hits.fetchAdd(1 as int32);
	c.hits.fetchAdd(1 as int32);
	c.flags[0].store(3 as uint8);
	c.flags[1].store(4 as uint8);
	console.log(`${c.hits.load() - 1}|${c.hits.load()}|${c.flags[0].load()}|${c.flags[1].load()}`);
}

lines();
ops();
flag();
widths();
wraps();
containers();
