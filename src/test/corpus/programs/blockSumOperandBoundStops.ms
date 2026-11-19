// @exit: 1
// @stdout: start -1998000 -2004000 2004000
// @stdout: refused -2361306 -2367306
// @stdout: over- or underflow
// @xfail(danger): --danger drops the overflow check on C, so the int32 term wraps instead of stopping
// @skip-raiser: the raiser stops with the same message but writes it to stderr, which the raiser lane does not read; src/raiser/vm.ms and src/codegen/raiser/eval.ms pin the raiser check
// note: a checked int32 add or subtract with one narrow operand (k & 1, k & 3) is bounded in its sticky block by the
// other operand's magnitude; a block holding 2147483644 or -2147483648 is refused and rerun checked, which sums it
// exactly, and 0 - -2147483648 stops at that element.

function addNarrowFirst(xs: int32[]): int32 {
	let t: int32 = 0;
	for (const [k, x] of xs.entries()) t += ((k as int32) & 1) + x;
	return t;
}

function subNarrowLast(xs: int32[]): int32 {
	let t: int32 = 0;
	for (const [k, x] of xs.entries()) t += x - ((k as int32) & 3);
	return t;
}

function subNarrowFirst(xs: int32[]): int32 {
	let t: int32 = 0;
	for (const [k, x] of xs.entries()) t += ((k as int32) & 3) - x;
	return t;
}

const xs: int32[] = [];
for (let i: int32 = 0; i < 3000; i++) xs.push(i * 333 % 1000000 - 500000);
console.log(`start ${addNarrowFirst(xs)} ${subNarrowLast(xs)} ${subNarrowFirst(xs)}`);
xs[2046] = 2147483644;
xs[2048] = -2147483648;
console.log(`refused ${addNarrowFirst(xs)} ${subNarrowLast(xs)}`);
console.log(subNarrowFirst(xs));
console.log("unreachable");
