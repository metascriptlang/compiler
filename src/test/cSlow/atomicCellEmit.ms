// Atomic<T> from std/atomic on the C backend: the cell is an `_Atomic` field of the size-matched C
// type and each operation is the C11 `*_explicit` call on that field with the order lowered by a private routine.
// The instance bodies land in the module of the program that mints them, which the in-process
// helpers do not return, so the program is built with the compiler under test ($MSC, else `./msc`)
// and its emitted C read. The lang test atomicCell runs the same operations for their results.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

const PROGRAM = `import { Atomic, MemoryOrder } from "std/atomic";
let a = Atomic.create<int32>(0);
let u = Atomic.create<uint64>(0);
let b = Atomic.create<boolean>(false);
a.store(1 as int32);
console.log(a.load(), a.load(MemoryOrder.Acquire), u.load(), b.load());
console.log(a.exchange(2 as int32), a.fetchAdd(1 as int32), a.fetchSub(1 as int32), a.fetchAnd(1 as int32), a.fetchOr(1 as int32), a.fetchXor(1 as int32));
let e = 1 as int32;
console.log(a.compareExchange(e, 2 as int32), a.compareExchangeWeak(e, 2 as int32, MemoryOrder.Release, MemoryOrder.Relaxed));
`;

const POINTER_PROGRAM = `import { Atomic } from "std/atomic";
let head = Atomic.create<Ptr<void> | null>(null);
let seen: Ptr<void> | null = null;
head.store(seen);
console.log(head.exchange(seen) == null, head.load() == null, head.compareExchange(seen, null), head.compareExchangeWeak(seen, null));
`;

const TYPED_POINTER_PROGRAM = `import { Atomic } from "std/atomic";
struct Node { v: int32; }
let nodes: Node[1] = [{ v: 1 }];
let head = Atomic.create<Ptr<Node> | null>(null);
let seen: Ptr<Node> | null = null;
head.store(nodes[0] as Ptr<Node>);
console.log(head.exchange(seen) == null, head.load() == null, head.compareExchange(seen, null), head.compareExchangeWeak(seen, null));
`;

function emittedC(): string {
	return emittedCOf(PROGRAM);
}

function emittedCOf(program: string): string {
	const dir = `${root}/out/atomicCellEmit`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/p.ms`, program);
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

test "atomic emit: a load is atomic_load_explicit on the field with the order lowered to the C constant by a static inline routine" {
	const c = emittedC();
	assert c != "";
	assert c.contains("return atomic_load_explicit((&((*a_p0).value)), __call_"), c;
	assert c.contains("static inline memory_order lower__"), c;
	assert c.contains("return memory_order_acquire;"), c;
	assert c.contains("return memory_order_acq_rel;"), c;
	assert c.contains("return memory_order_seq_cst;"), c;
	assert c.contains("(&(a__"), c;
	assert c.contains("_Acquire);"), c;
	assert c.contains("_SequentiallyConsistent);"), c;
}

test "atomic emit: store, exchange, compare-exchange and fetch operations are the C11 explicit calls" {
	const c = emittedC();
	assert c != "";
	for (const name of ["store", "exchange", "fetch_add", "fetch_sub", "fetch_and", "fetch_or", "fetch_xor", "compare_exchange_strong", "compare_exchange_weak"]) {
		assert c.contains("atomic_" + name + (name.startsWith("compare") ? "_explicit(" : "_explicit((&((*a_p0).value))")), name;
	}
}

test "atomic emit: a pointer cell is a void* _Atomic field and each operation is the same C11 explicit call on it, as an extern type spelled void* _Atomic emits" {
	const c = emittedCOf(POINTER_PROGRAM);
	assert c != "";
	assert c.contains("void* _Atomic value;"), c;
	assert !c.contains("_Atomic uint64_t value;"), c;
	for (const name of ["store", "exchange", "load", "compare_exchange_strong", "compare_exchange_weak"]) {
		assert c.contains("atomic_" + name + (name.startsWith("compare") ? "_explicit(" : "_explicit((&((*a_p0).value))")), name;
	}
}

test "atomic emit: a typed pointer cell is the same void* _Atomic field and the same explicit calls as a Ptr<void> cell" {
	const c = emittedCOf(TYPED_POINTER_PROGRAM);
	assert c != "";
	assert c.contains("void* _Atomic value;"), c;
	for (const name of ["store", "exchange", "load", "compare_exchange_strong", "compare_exchange_weak"]) {
		assert c.contains("atomic_" + name + (name.startsWith("compare") ? "_explicit(" : "_explicit((&((*a_p0).value))")), name;
	}
}
