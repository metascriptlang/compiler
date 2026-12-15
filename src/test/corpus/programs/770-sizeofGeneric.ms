// Parity program — a generic body sees the real width of its bound type. A
// type argument inferred from an enum MEMBER, a named distinct, or a bigint
// each has to spell itself back into the substituted annotation; any of them
// degrading to `unknown` used to fold silently to zero. A bigint is a reference,
// so its width prints in pointers (`1p`): 8 bytes on 64-bit C, 4 on JS.
//
// @stdout: 4|1|8|1|1|1p|1
// @exit: 0

function inPointers(bytes: int32): string {
	const pointer = sizeof(Ptr<uint8>);
	return bytes % pointer == 0 ? `${bytes / pointer}p` : `${bytes} bytes`;
}

type MyId = distinct int32;
enum E { A, B, C }

function width<T>(v: T): int32 { return sizeof(T); }
function widthOfLocal<T>(v: T): int32 { const x: T = v; return sizeof(T); }

const e: E = E.A;
const parts: string[] = [
	width(1 as int32).toString(),
	width(1 as uint8).toString(),
	width(2.5 as float64).toString(),
	width(e).toString(),
	width(E.A).toString(),
	inPointers(width(1n)),
	widthOfLocal(E.A).toString(),
];
console.log(parts.join("|"));
