// @stdout: 8 26 -1 28 26 1 0 7 1000
// note: a span index, a signed sum, a counter step and an integer conversion that a guard, a loop condition or the left of && proves inside its range are not checked and give the values a checked one gives, on int32 and int64.

function readAt32(s: Readonly<Span<uint8>>, at: int32): int32 {
	if (at < 0 || at + 4 > s.length) return -1;
	return (s[at] as int32) + (s[at + 3] as int32) + (at + 3);
}

function readAt64(s: Readonly<Span<uint8>>, at: int64): int64 {
	if (at < 0 || at + 4 > s.length) return -1;
	return (s[at] as int64) + (s[at + 3] as int64) + (at + 3);
}

function sixes(s: Readonly<Span<uint8>>, n: int64): int64 {
	let i: int64 = 0;
	let t: int64 = 0;
	while (i + 6 <= n) {
		t += s[i + 1] + s[i + 5];
		i += 6;
	}
	return t;
}

function both(s: Readonly<Span<uint8>>, at: int32): int32 {
	return at >= 0 && at + 4 <= s.length && s[at + 3] == 4 ? 1 : 0;
}

function narrow(x: int64): int32 {
	if (x < 0 || x > 2147483647) return -1;
	return x as int32;
}

function whole(x: number): int64 {
	if (!(x >= 0 && x <= 4000000000)) return -1;
	return x as int64;
}

function main(): void {
	const a: uint8[] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];
	console.log(readAt32(a, 0), readAt32(a, 6), readAt32(a, 9), sixes(a, 12), readAt64(a, 6), both(a, 0), both(a, 9), narrow(7), whole(1000));
}

main();
