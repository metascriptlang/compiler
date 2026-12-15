// Parity program — sizeof folds to the real width at compile time, and the
// folded literal is built through the number-literal constructor rather than
// reinterpreted onto the union variant (which read the four trailing fields
// from stack garbage and printed an address). A size that holds a reference
// (bigint, an object union, a Promise) prints in pointers (`2p`), because a
// pointer is 8 bytes on a 64-bit C target and 4 on JS.
//
// @stdout: 4|1|8|8|8|1|16|4|1p|2p|2p|1p|24
// @exit: 0

function inPointers(bytes: int32): string {
	const pointer = sizeof(Ptr<uint8>);
	return bytes % pointer == 0 ? `${bytes / pointer}p` : `${bytes} bytes`;
}

type MyId = distinct int32;
enum E { A, B, C }
struct P { x: int32; y: int32 }

type R =
	| { ok: true, value: int32 }
	| { ok: false, error: string };

type Shape =
	| { kind: "circle", r: float64 }
	| { kind: "rect", w: float64, h: float64 };

const parts: string[] = [
	sizeof(int32).toString(),
	sizeof(uint8).toString(),
	sizeof(int64).toString(),
	sizeof(float64).toString(),
	sizeof(P).toString(),
	sizeof(E).toString(),
	sizeof(string).toString(),
	sizeof(MyId).toString(),
	inPointers(sizeof(bigint)),
	inPointers(sizeof(R)),
	inPointers(sizeof(Shape)),
	inPointers(sizeof(Promise<int32>)),
	sizeof(Result<int32, string>).toString(),
];
console.log(parts.join("|"));
