// @stdout: title 2
// note: variant of moduleConstAliasAfterLoweredBody: the local reads a field of the const, and the closure reaches a generic instance whose uint64 arithmetic the JS backend lowers in bytes.ms first. The cursor inference reads the const's judgment, recorded while that body was still checked.

import { lowBytes } from "./bytes";

struct Encoder {
	encode: (value: int32) => uint8[];
}

struct Label {
	text: string;
}

function encoder(encode: (value: int32) => uint8[]): Encoder {
	return { encode: encode };
}

function label(text: string): Label {
	return { text: text };
}

const bytes = encoder((value: int32): uint8[] => lowBytes(value));
const title = label("title");

function titleText(): string {
	const text = title.text;
	return text;
}

console.log(titleText() + " " + String(bytes.encode(258)[0]));
