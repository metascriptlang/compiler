// Emitted C of a typed array read as a Span in --release: the view's address and length come from the fields its constructor
// set, with no range check and no choice between its own bytes and its buffer's.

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
	assert c.contains("->data") && c.contains("->count"), c.slice(0, 400);
}

test "E2E C: an element loop over a Uint8Array, an Int32Array and a Float64Array reads no checked view field" {
	const kinds = ["Uint8Array", "Int32Array", "Float64Array"];
	for (const kind of kinds) {
		const body = `function f(a: ${kind}): number { let s: number = 0; for (let i = 0; i < a.length; i++) s += a[i]; return s; }`;
		const c = built(`loop${kind.toLowerCase()}`, body, `f(new ${kind}([1, 2, 3]))`);
		assert !c.startsWith("error:"), c.slice(0, 400);
		assert checkedViewFields(c) == "", `${kind}: ${checkedViewFields(c)}`;
		assert c.contains("->data") && c.contains("->count"), kind;
	}
}

test "E2E C: a typed array read in a loop takes the address its view keeps, whether the bytes are its own or its buffer's" {
	const flags = [["--release"], ["--danger"]];
	for (const kind of ["Uint8Array", "Int32Array", "Float64Array"]) {
		for (const f of flags) {
			const body = `function f(a: ${kind}): number { let s: number = 0; for (let i = 0; i < a.length; i++) { a[i] = a[i] + 1; s += a[i]; } return s; }`;
			const c = builtModuleC("typedArraySpan", `kept${kind.toLowerCase()}${f[0].slice(2)}`, `${body}\nconst a = new ${kind}([1, 2, 3]);\nconst shared = new ${kind}(a.buffer, 0, 3);\nconsole.log(f(a), f(shared));\n`, f);
			assert !c.startsWith("error:"), c.slice(0, 400);
			assert c.contains("->data"), `${kind} ${f[0]}`;
			assert !c.contains("msArrDataAtEither") && !c.contains("->store") && !c.contains("->own"), `${kind} ${f[0]}`;
		}
	}
}

test "E2E C: a typed array built from a length or over a buffer moves its bytes in, copying no payload" {
	const flags = [["--release"], ["--danger"]];
	for (const kind of ["Uint8Array", "Float32Array", "Float64Array"]) {
		for (const f of flags) {
			const body = `function f(n: number): number { return new ${kind}(n).length + new ${kind}(new ArrayBuffer(16), 8, 1).length; }`;
			const c = builtModuleC("typedArraySpan", `fresh${kind.toLowerCase()}${f[0].slice(2)}`, `${body}\nconsole.log(f(8));\n`, f);
			assert !c.startsWith("error:"), c.slice(0, 400);
			assert c.contains("msArrayPayloadNew("), `${kind} ${f[0]}`;
			assert !c.contains("msArrayUint8Copy("), `${kind} ${f[0]}`;
		}
	}
}
