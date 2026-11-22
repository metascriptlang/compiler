// A checked int32 sum of a narrow term that starts so near the limit that the whole span is refused stops at the
// element that overflows: 3000 terms land exactly on the limit, the 3001st raises.
//
// @exit: 1
// @stdout: 2147483647
// @stdout: over- or underflow
// @xfail(danger): --danger drops the overflow check on C, so the sum wraps instead of stopping
// @skip-raiser: the raiser stops with the same message but writes it to stderr, which the raiser lane does not read; src/raiser/vm.ms and src/codegen/raiser/eval.ms pin the raiser check

function* upTo(limit: int32): Iterator<int32> {
	for (let i: int32 = 0; i < limit; i++) yield i;
}

function sum(limit: int32): int32 {
	let total: int32 = 2147483647 - 1500228;
	for (const x of upTo(limit)) total += x & 1023;
	return total;
}

console.log(sum(3000));
console.log(sum(3001));
