// @stdout: votes 2
// note: the first const passes a closure that reaches lowBytes, whose uint64 arithmetic the JS backend lowers in bytes.ms before this module's transform. Whether `votes` stays immutable is judged while every body is still checked, and the cursor inference of the local aliasing it reads that judgment instead of walking the lowered body. Variant: moduleConstFieldAliasAfterLoweredInstance.

import { lowBytes } from "./bytes";

struct Encoder {
	encode: (value: int32) => uint8[];
}

struct Table {
	name: string;
}

function encoder(encode: (value: int32) => uint8[]): Encoder {
	return { encode: encode };
}

function table(name: string): Table {
	return { name: name };
}

const bytes = encoder((value: int32): uint8[] => lowBytes(value));
const votes = table("votes");

function votesName(): string {
	const held = votes;
	return held.name;
}

console.log(votesName() + " " + String(bytes.encode(258)[0]));
