// A checked int32 sum of a narrow term takes all its remaining terms as one block when they cannot overflow, and
// keeps blocks of 1024 and the checked loop when the accumulator is too near its limit for the whole span.
//
// @stdout: 33521664 33521664 1500228 499500 0 35684296 -32768 -35672 2141005311 -2141005312 -33521664 2147483647

function* upTo(limit: int32): Iterator<int32> {
	for (let i: int32 = 0; i < limit; i++) yield i;
}

function constantBound(salt: int32): int32 {
	let total: int32 = 0;
	for (const x of upTo(65536)) total += (x ^ salt) & 1023;
	return total;
}

function runtimeBound(limit: int32, start: int32): int32 {
	let total: int32 = start;
	for (const x of upTo(limit)) total += x & 1023;
	return total;
}

function centered(limit: int32, start: int32): int32 {
	let total: int32 = start;
	for (const x of upTo(limit)) total += (x & 1023) - 512;
	return total;
}

function drain(limit: int32, start: int32): int32 {
	let total: int32 = start;
	for (const x of upTo(limit)) total -= x & 1023;
	return total;
}

console.log(
	constantBound(5), runtimeBound(65536, 0), runtimeBound(3000, 0), runtimeBound(1000, 499500 - 499500), runtimeBound(0, 0),
	runtimeBound(70000, 0), centered(65536, 0), centered(3000, 100),
	runtimeBound(65536, 2147483647 - 40000000), drain(65536, -2147483648 + 40000000), drain(65536, 0),
	runtimeBound(3000, 2147483647 - 1500228),
);
