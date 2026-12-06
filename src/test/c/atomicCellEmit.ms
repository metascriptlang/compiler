// Atomic<T> from std/atomic on the C backend: the cell is an `_Atomic` field of the size-matched C
// type and each operation is the C11 `*_explicit` call on that field with the order passed through.
// The instance bodies land in the module of the program that mints them, which the in-process
// helpers do not return, so the program is built with the compiler under test ($MSC, else `./msc`)
// and its emitted C read. The lang test atomicCell runs the same operations for their results.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

const PROGRAM = `import { Atomic, memory_order } from "std/atomic";
let a: Atomic<int32> = { value: 0 };
let u: Atomic<uint64> = { value: 0 };
let b: Atomic<boolean> = { value: false };
a.store(1 as int32);
console.log(a.load(), a.load(memory_order.memory_order_acquire), u.load(), b.load());
console.log(a.exchange(2 as int32), a.fetchAdd(1 as int32), a.fetchSub(1 as int32), a.fetchAnd(1 as int32), a.fetchOr(1 as int32), a.fetchXor(1 as int32));
let e = 1 as int32;
console.log(a.compareExchange(e, 2 as int32), a.compareExchangeWeak(e, 2 as int32, memory_order.memory_order_release, memory_order.memory_order_relaxed));
`;

function emittedC(): string {
	const dir = `${root}/out/atomicCellEmit`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/p.ms`, PROGRAM);
	const r = execFileResult(msc, ["build", "p.ms", "--danger", "--emit=c"], dir);
	if (r.exitCode != 0) return "";
	let all = "";
	for (const name of readDir(`${dir}/out/release`)) {
		if (!name.endsWith(".c")) continue;
		const text = readFile(`${dir}/out/release/${name}`);
		if (text.ok) all = all + text.value;
	}
	return all;
}

test "atomic emit: the cell field is _Atomic of the size-matched C type" {
	const c = emittedC();
	assert c != "";
	assert c.contains("_Atomic int32_t value;"), c;
	assert c.contains("_Atomic uint64_t value;"), c;
	assert c.contains("_Atomic bool value;"), c;
}

test "atomic emit: a load is atomic_load_explicit on the field with the order passed through" {
	const c = emittedC();
	assert c != "";
	assert c.contains("return atomic_load_explicit((&((*a_p0).value)), order_p1);"), c;
	assert c.contains(", memory_order_acquire)"), c;
	assert c.contains(", memory_order_seq_cst)"), c;
}

test "atomic emit: store, exchange, compare-exchange and fetch operations are the C11 explicit calls" {
	const c = emittedC();
	assert c != "";
	for (const name of ["store", "exchange", "fetch_add", "fetch_sub", "fetch_and", "fetch_or", "fetch_xor", "compare_exchange_strong", "compare_exchange_weak"]) {
		assert c.contains("atomic_" + name + "_explicit((&((*a_p0).value))"), name;
	}
}
