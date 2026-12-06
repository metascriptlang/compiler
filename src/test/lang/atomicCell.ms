// Language tests: Atomic<T> from std/atomic — every operation, with its result, on int32, uint64 and boolean.

import { Atomic, MemoryOrder, compareExchangeFailureOrder } from "std/atomic";

const relaxed = MemoryOrder.Relaxed;
const consume = MemoryOrder.Consume;
const acquire = MemoryOrder.Acquire;
const release = MemoryOrder.Release;
const acqRel = MemoryOrder.AcquireRelease;
const seqCst = MemoryOrder.SequentiallyConsistent;

test "atomic: a fresh cell is zero and store then load round-trip on int32" {
	let a: Atomic<int32> = { value: 0 };
	assert a.load() == 0;
	a.store(-5 as int32);
	assert a.load() == -5;
	a.store(7 as int32, release);
	assert a.load(acquire) == 7;
}

test "atomic: exchange returns the old value on int32 and uint64" {
	let a: Atomic<int32> = { value: 0 };
	a.store(3 as int32);
	assert a.exchange(9 as int32) == 3;
	assert a.load() == 9;
	let u: Atomic<uint64> = { value: 0 };
	u.store(18446744073709551615 as uint64);
	assert u.exchange(2 as uint64, acqRel) == 18446744073709551615;
	assert u.load() == 2;
}

test "atomic: fetch operations return the old value and apply the new one on int32" {
	let a: Atomic<int32> = { value: 0 };
	a.store(10 as int32);
	assert a.fetchAdd(5 as int32) == 10;
	assert a.fetchSub(3 as int32, relaxed) == 15;
	assert a.fetchAnd(6 as int32) == 12;
	assert a.fetchOr(9 as int32) == 4;
	assert a.fetchXor(5 as int32) == 13;
	assert a.load() == 8;
}

test "atomic: fetch operations on uint64 keep the high bits" {
	let u: Atomic<uint64> = { value: 0 };
	u.store(1 as uint64);
	assert u.fetchAdd(4294967295 as uint64) == 1;
	assert u.load() == 4294967296;
	assert u.fetchOr(18446744069414584320 as uint64) == 4294967296;
	assert u.fetchAnd(4294967295 as uint64) == 18446744069414584320;
	assert u.load() == 0;
}

test "atomic: a failed compare-exchange leaves the cell and writes the observed value into expected" {
	let a: Atomic<int32> = { value: 0 };
	a.store(7 as int32);
	let expected = 1 as int32;
	assert !a.compareExchange(expected, 9 as int32);
	assert expected == 7;
	assert a.load() == 7;
}

test "atomic: a successful compare-exchange stores desired and leaves expected" {
	let a: Atomic<int32> = { value: 0 };
	a.store(7 as int32);
	let expected = 7 as int32;
	assert a.compareExchange(expected, 9 as int32, acqRel);
	assert expected == 7;
	assert a.load() == 9;
}

test "atomic: the two-order compare-exchange takes a success and a failure order" {
	let a: Atomic<uint64> = { value: 0 };
	a.store(4 as uint64);
	let expected = 5 as uint64;
	assert !a.compareExchange(expected, 8 as uint64, seqCst, relaxed);
	assert expected == 4;
	assert a.compareExchange(expected, 8 as uint64, seqCst, relaxed);
	assert a.load() == 8;
}

test "atomic: the weak compare-exchange succeeds once a retry loop settles it" {
	let a: Atomic<int32> = { value: 0 };
	a.store(2 as int32);
	let expected = 2 as int32;
	while (!a.compareExchangeWeak(expected, 6 as int32)) {
		expected = 2;
	}
	assert a.load() == 6;
	expected = 1;
	assert !a.compareExchangeWeak(expected, 0 as int32, release, relaxed);
	assert expected == 6;
}

test "atomic: boolean load, store, exchange and compare-exchange" {
	let b: Atomic<boolean> = { value: false };
	assert !b.load();
	b.store(true);
	assert b.load();
	assert b.exchange(false) == true;
	assert !b.load();
	let expected = true;
	assert !b.compareExchange(expected, true);
	assert expected == false;
	assert b.compareExchange(expected, true, acquire);
	assert b.load();
}

test "atomic: the other integer widths hold their own range" {
	let a: Atomic<int8> = { value: 0 };
	a.store(-128 as int8);
	assert a.load() == -128;
	let b: Atomic<uint8> = { value: 0 };
	b.store(255 as uint8);
	assert b.fetchSub(1 as uint8) == 255;
	let c: Atomic<int16> = { value: 0 };
	c.store(-300 as int16);
	assert c.fetchAdd(1 as int16) == -300;
	let d: Atomic<uint16> = { value: 0 };
	d.store(65535 as uint16);
	assert d.load() == 65535;
	let e: Atomic<uint32> = { value: 0 };
	e.store(4294967295 as uint32);
	assert e.load() == 4294967295;
	let f: Atomic<int64> = { value: 0 };
	f.store(-9223372036854775807 as int64);
	assert f.fetchAdd(1 as int64) == -9223372036854775807;
}

test "atomic: the failure order derived from a single order is release to relaxed, acquire-release to acquire, else the same" {
	assert compareExchangeFailureOrder(release) == relaxed;
	assert compareExchangeFailureOrder(acqRel) == acquire;
	assert compareExchangeFailureOrder(relaxed) == relaxed;
	assert compareExchangeFailureOrder(consume) == consume;
	assert compareExchangeFailureOrder(acquire) == acquire;
	assert compareExchangeFailureOrder(seqCst) == seqCst;
}

test "atomic: fetchAdd and fetchSub wrap at both ends of int32 and uint8 and of uint64" {
	let a: Atomic<int32> = { value: 2147483647 };
	assert a.fetchAdd(1 as int32) == 2147483647;
	assert a.load() == -2147483648;
	assert a.fetchSub(1 as int32) == -2147483648;
	assert a.load() == 2147483647;
	let b: Atomic<uint8> = { value: 255 };
	assert b.fetchAdd(1 as uint8) == 255;
	assert b.load() == 0;
	assert b.fetchSub(1 as uint8) == 0;
	assert b.load() == 255;
	let u: Atomic<uint64> = { value: 0 };
	u.store(18446744073709551615 as uint64);
	assert u.fetchAdd(2 as uint64) == 18446744073709551615;
	assert u.load() == 1;
	assert u.fetchSub(2 as uint64) == 1;
	assert u.load() == 18446744073709551615;
}
