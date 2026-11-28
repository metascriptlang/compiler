export function writeLow<B>(ref out: B, value: uint64): void {
	out.push((value & 255) as uint8);
}

export function lowBytes(value: int32): uint8[] {
	let out: uint8[] = [];
	writeLow(out, value as uint64);
	return out;
}
