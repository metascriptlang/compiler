// @stdout: field false true
// @stdout: local true
// @stdout: plain true false
// @skip-js: `extern function` binds a C symbol; the JS backend has no C linkage
// @skip-raiser: the Raiser calls no C function outside the host table std registers
// note: an extern type over boolean is spelled by its C name (`_Atomic bool`) as a class field, a function local and the pointee of a ref parameter, while a plain boolean beside it stays the runtime's boolean. The old compiler aborted on the declaration, because it wrote the shared boolean type's symbol.
@include("stdatomic.h");
extern type AtomicBool: boolean from "_Atomic bool";
extern type CBool: boolean from "bool";
extern function atomic_load_bool(ref location: AtomicBool, order: int32): boolean from "atomic_load_explicit";
extern function atomic_store_bool(ref location: AtomicBool, value: boolean, order: int32): void from "atomic_store_explicit";
extern const memory_order_acquire: int32;
extern const memory_order_release: int32;

class Flag {
	done: AtomicBool = false;
}

function raised(): boolean {
	let local: AtomicBool = false;
	atomic_store_bool(local, true, memory_order_release);
	return atomic_load_bool(local, memory_order_acquire);
}

const flag = new Flag();
const before = atomic_load_bool(flag.done, memory_order_acquire);
atomic_store_bool(flag.done, true, memory_order_release);
console.log(`field ${before} ${atomic_load_bool(flag.done, memory_order_acquire)}`);
console.log(`local ${raised()}`);
const imported: CBool = true;
const plain: boolean = !imported;
console.log(`plain ${imported} ${plain}`);
