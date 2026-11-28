function lowByte(value: uint64): uint8 {
	return (value & 255) as uint8;
}

export function lowBytes(value: int32): uint8[] {
	return [lowByte(value as uint64)];
}
