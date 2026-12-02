// GUARD-CHECK-FAIL cannot return Span<int32>
// GUARD-CHECK-FAIL cannot return Span<uint8>
// GUARD-CHECK-FAIL cannot return Span<float64>
// GUARD-CHECK-FAIL cannot return Span<int16>
// GUARD-CHECK-FAIL 'passthrough' cannot return
// GUARD-CHECK-FAIL 'maybePassthrough' cannot return

function view(a: int32[]): Span<int32> { // GUARD-REFUSED
	return a;
}

class Buf {
	slice(b: uint8[]): Span<uint8> { // GUARD-REFUSED
		return b;
	}
}

const g = (a: float64[]): Span<float64> => a; // GUARD-REFUSED

let h: (a: int16[]) => Span<int16>; // GUARD-REFUSED

function passthrough(s: Span<int64>) { // GUARD-REFUSED
	return s;
}

function maybeView(a: Vec<uint8> | null): Readonly<Span<uint8>> | null { // GUARD-REFUSED
	return a;
}

function maybeWritable(a: Vec<int32> | null): Span<int32> | null { // GUARD-REFUSED
	return a;
}

class MaybeBuf {
	slice(b: uint8[] | null): Readonly<Span<uint8>> | null { // GUARD-REFUSED
		return b;
	}
}

const mg = (a: Vec<float64> | null): Readonly<Span<float64>> | null => a; // GUARD-REFUSED

function maybePassthrough(s: Readonly<Span<int64>> | null) { // GUARD-REFUSED
	return s;
}
