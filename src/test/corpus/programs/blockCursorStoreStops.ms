// @exit: 1
// @stdout: start 2000
// @stdout: Error: index 2000 out of bounds (length 2000)
// @xfail(danger): --danger drops bound checks, so the store past the end is undefined behaviour there, not an index error
// @skip-raiser: the raiser stops with the same message but writes it to stderr, which the raiser lane does not read; src/raiser/vm.ms pins the raiser bound check
// note: a block of stores at a cursor checks before it runs that the array has room for a store on every step; a
// block the array may not hold runs only the checked loop, which stops at the first store past the end, so the SAN
// cell sees no write past the array.

function compactInto(a: int32[], out: int32[]): int32 {
	let n: int32 = 0;
	for (let i = 0; i < a.length; i++) { const x = a[i]; if (x % 3 != 0) { out[n] = x * 2; n += 1; } }
	return n;
}

const a: int32[] = [];
for (let i: int32 = 0; i < 5000; i++) a.push((i * 7 + 3) % 1000);
const short: int32[] = [];
for (let i: int32 = 0; i < 2000; i++) short.push(0);
console.log(`start ${short.length}`);
console.log(compactInto(a, short));
console.log("unreachable");
