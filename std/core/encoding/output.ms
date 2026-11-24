export type EncodingIndex = float64;
export type EncodingBytes = Span<uint8>;
export type EncodingCursor = EncodingIndex;

export function encodingCursor(out: EncodingBytes, at: EncodingIndex): EncodingCursor {
	return at;
}

export function putEncodingByte(out: EncodingBytes, cursor: EncodingCursor, k: EncodingIndex, value: uint8): void {
	out[cursor + k] = value;
}

export type EncodingText = Readonly<Span<uint8>>;
export const emptyEncoding = "";

const MAX_EXACT_ENCODING_LENGTH: int64 = 9007199254740991;

export function newEncodingOutput(length: int64): uint8[] {
	if (length < 0 || length > MAX_EXACT_ENCODING_LENGTH) {
		throw new RangeError("encoding output length exceeds exact array index range");
	}
	return new Array<uint8>(length as float64);
}

export function newDecodingOutput(length: int64): uint8[] {
	return newEncodingOutput(length);
}

export function freshEncodingOutputBytes(value: uint8[]): uint8[] {
	return value;
}
