// @stdout: flags 0 0 7 0
// @stdout: plain 0 5 0 0
// @stdout: counters 0 0 3 0
// @stdout: local 9 4 hits 0 2
// @skip-js: an imported C type has no JS representation
// @xfail(raiser): the Raiser native bridge does not carry a ref to an imported scalar (atomic_fetch_add, atomic_load)
@include("stdlib.h")
@include("stdatomic.h")
extern type DivT: uint64 from "div_t";
extern function div(num: int32, den: int32): DivT;
extern type AtomicU32: uint32 from "_Atomic uint32_t";
extern function atomic_fetch_add(ref a: AtomicU32, v: uint32): uint32;
extern function atomic_load(ref a: AtomicU32): uint32;

let quotients: DivT[4];
let flags: uint64[4];
let plain: uint32[4];
let counters: AtomicU32[4];

function fill(): void {
	quotients[1] = div(7, 2);
	flags[2] = 7;
	plain[1] = 5;
	atomic_fetch_add(counters[2], 3);
}

function locals(): void {
	const local: uint32[2] = [9, 4];
	let hits: AtomicU32[2] = [];
	atomic_fetch_add(hits[1], 2);
	console.log(`local ${local[0]} ${local[1]} hits ${atomic_load(hits[0])} ${atomic_load(hits[1])}`);
}

fill();
console.log(`flags ${flags[0]} ${flags[1]} ${flags[2]} ${flags[3]}`);
console.log(`plain ${plain[0]} ${plain[1]} ${plain[2]} ${plain[3]}`);
console.log(`counters ${atomic_load(counters[0])} ${atomic_load(counters[1])} ${atomic_load(counters[2])} ${atomic_load(counters[3])}`);
locals();
