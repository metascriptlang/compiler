// @stdout: 1 2 3 4 | 2 3 4 5 | -1 | -1
// @stdout: 5
// @exit: 1
// @xfail(danger): --danger drops bound checks, so the read past the end is undefined behaviour there, not an index error
// note: a span read inside the length a guard checked gives the same bytes on every backend, whether or not its
// check is dropped, and a read the guard does not cover still stops with the index error.

function four(s: Readonly<Span<uint8>>, at: int32): string {
	if (at < 0 || at + 4 > s.length) return "-1";
	let out = "";
	for (let k = 0; k < 4; k++) out += `${k == 0 ? "" : " "}${s[at + k]}`;
	return out;
}

function past(s: Readonly<Span<uint8>>, at: int32): int32 {
	if (at < 0 || at + 4 > s.length) return -1;
	return s[at + 4] as int32;
}

const bytes: uint8[] = [1, 2, 3, 4, 5];
console.log(`${four(bytes, 0)} | ${four(bytes, 1)} | ${four(bytes, 2)} | ${four(bytes, -1)}`);
console.log(`${past(bytes, 0)}`);
console.log(`unreachable ${past(bytes, 1)}`);
