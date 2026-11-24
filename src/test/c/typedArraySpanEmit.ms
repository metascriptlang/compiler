// Emitted C of a typed array read as a Span in --release: the view's start and length come from its integer fields, with no range check.

import { builtModuleC } from "../helpers";

function checkedViewFields(c: string): string {
	for (const line of c.split("\n")) {
		if (line.contains("msCheckRangeI64(") && (line.contains("->byteOffset") || line.contains("->length"))) return line.trim();
	}
	return "";
}

function built(name: string, body: string, call: string): string {
	return builtModuleC("typedArraySpan", name, `${body}\nconsole.log(${call});\n`, ["--release"]);
}

test "E2E C: a Buffer field op views its bytes through the integer start and count" {
	const c = built("bufferfield", "function f(b: Buffer, at: number): number { b.writeDoubleBE(1.5, at); return b.readUInt32BE(at); }", "f(Buffer.alloc(16), 4)");
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert checkedViewFields(c) == "", checkedViewFields(c);
	assert c.contains("->byteStart") && c.contains("->count"), c.slice(0, 400);
}

test "E2E C: an element loop over a Uint8Array, an Int32Array and a Float64Array reads no checked view field" {
	const kinds = ["Uint8Array", "Int32Array", "Float64Array"];
	for (const kind of kinds) {
		const body = `function f(a: ${kind}): number { let s: number = 0; for (let i = 0; i < a.length; i++) s += a[i]; return s; }`;
		const c = built(`loop${kind.toLowerCase()}`, body, `f(new ${kind}([1, 2, 3]))`);
		assert !c.startsWith("error:"), c.slice(0, 400);
		assert checkedViewFields(c) == "", `${kind}: ${checkedViewFields(c)}`;
		assert c.contains("->byteStart") && c.contains("->count"), kind;
	}
}
