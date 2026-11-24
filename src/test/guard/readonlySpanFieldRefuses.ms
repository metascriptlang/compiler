// A `Readonly<Span<T>>` kept in a class field, a tuple or a struct returned past its source's frame is refused like the
// writable `Span<T>` is. The accepted neighbour, a view struct filled from the first parameter, is the corpus program
// viewStructFromFirstParam.
// GUARD-CHECK-FAIL field 'bytes' of 'Reader' cannot hold Readonly<Span<uint8>>
// GUARD-CHECK-FAIL cannot hold Readonly<Span<uint8>> inside it
// GUARD-CHECK-FAIL 's' escapes its stack frame: 'mk' returns Tok, a struct that holds a view
// GUARD-CHECK-FAIL 'xs' escapes its stack frame: 'mkw' returns Win, a struct that holds a view

struct Tok { text: Readonly<Span<char>>; }
struct Win { nums: Readonly<Span<int32>>; }

class Reader {
	bytes: Readonly<Span<uint8>>; // GUARD-REFUSED
	constructor(bytes: Readonly<Span<uint8>>) { this.bytes = bytes; }
}

function mkPair(): [int32, Readonly<Span<uint8>>] { // GUARD-REFUSED
	const a: uint8[] = [1, 2, 3];
	return [1, a];
}

function mk(): Tok {
	const s = "ab".repeat(40);
	const t: Tok = { text: s };
	return t; // GUARD-REFUSED
}

function mkw(): Win {
	const xs: int32[] = [];
	for (let i = 0; i < 64; i++) xs.push(i + 1);
	const w: Win = { nums: xs };
	return w; // GUARD-REFUSED
}
