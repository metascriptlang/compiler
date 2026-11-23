// @exit: 1
// @stdout: kept 6
// @xfail(danger): --danger drops overflow checks, so the overflowing difference wraps there instead of stopping
// note: a counter that starts from a parameter has no floor, so the difference of the bound and the counter keeps its overflow check and stops at the boundary.

function edge(w: int32, start: int32): int32 {
	for (let k: int32 = start; k < w; k++) {
		return w - 1 - k;
	}
	return 0;
}

function main(): void {
	console.log(`kept ${edge(10, 3)}`);
	console.log(`unreachable ${edge(10, -2147483648)}`);
}

main();
