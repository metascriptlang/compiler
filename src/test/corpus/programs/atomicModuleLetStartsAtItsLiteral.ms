// @stdout: start 0 7 -4 true 42 3
// @stdout: after 1 8 -4 false 42 3
// @skip-js: an imported C type has no JS representation
// @skip-raiser: the Raiser calls no C function outside the host table std registers
// note: a module let or const of an imported scalar whose C name is qualified (`_Atomic int`) starts at its literal; the old compiler cast the literal to that name, which C refuses as a static initializer.
@include("stdatomic.h");
extern type AtomicU8: uint8 from "_Atomic unsigned char";
extern type AtomicI32: int32 from "_Atomic int";
extern type AtomicBool: boolean from "_Atomic bool";
extern type CSize: uint64 from "size_t";
extern function loadU8(ref location: AtomicU8, order: int32): uint8 from "atomic_load_explicit";
extern function loadI32(ref location: AtomicI32, order: int32): int32 from "atomic_load_explicit";
extern function loadBool(ref location: AtomicBool, order: int32): boolean from "atomic_load_explicit";
extern function addI32(ref location: AtomicI32, value: int32, order: int32): int32 from "atomic_fetch_add_explicit";
extern const memory_order_seq_cst: int32;

let flag: AtomicU8 = 0;
let count: AtomicI32 = 7;
let offset: AtomicI32 = -4;
let ready: AtomicBool = true;
let size: CSize = 42;
const limit: AtomicI32 = 3;

function show(label: string): void {
	const o = memory_order_seq_cst;
	console.log(`${label} ${loadU8(flag, o)} ${loadI32(count, o)} ${loadI32(offset, o)} ${loadBool(ready, o)} ${size} ${limit}`);
}

show("start");
flag = 1;
addI32(count, 1, memory_order_seq_cst);
ready = false;
show("after");
