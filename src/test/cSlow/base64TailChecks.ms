// The scalar base64 tails' group loops carry no overflow check: a length floor proves each loop's bound, the bound
// proves every index and step of the body, and the output is written through a cursor instead of a sum of two offsets.
// The std bodies are emitted only in a whole-program build (builtModuleC); corpus/programs/base64Rfc4648AndTails.ms
// runs these tails on every backend.

import { builtModuleC } from "../helpers";

const program = `import { encodeBase64Tail, decodeBase64Tail } from "std/core/encoding/base64";
function main(): void {
	const plain: uint8[] = [102, 111, 111, 98];
	const text: uint8[] = [0, 0, 0, 0, 0, 0, 0, 0];
	const back: uint8[] = [0, 0, 0, 0];
	const a: Span<uint8> = plain;
	const b: Span<uint8> = text;
	const c: Span<uint8> = back;
	encodeBase64Tail(a as Readonly<Ptr<uint8>>, 0, 4, b as Ptr<uint8>, 0, false);
	console.log(decodeBase64Tail(b as Readonly<Ptr<uint8>>, 0, 8, c as Ptr<uint8>, 0, 0, 4, false));
}
main();`;

function bodyOf(c: string, name: string): string {
	const lines = c.split("\n");
	const start = lines.findIndex((line: string): boolean => line.startsWith("static") && line.includes(`${name}__`) && line.endsWith(") {"));
	if (start < 0) return "";
	let end = start;
	while (end < lines.length && lines[end] != "}") end++;
	return lines.slice(start, end).join("\n");
}

function count(text: string, token: string): int32 {
	return text.split(token).length - 1;
}

test "the base64 encode tail checks only the offsets of its last partial group" {
	const c = builtModuleC("base64TailChecks", "tails", program, ["--release"]);
	const body = bodyOf(c, "encodeBase64Tail");
	assert body != "", c;
	assert count(body, "msAddI64(") == 1 && count(body, "msSubI64(") == 1 && !body.contains("msAddAssign("), body;
}

test "the base64 decode tail has no overflow check" {
	const c = builtModuleC("base64TailChecks", "tails", program, ["--release"]);
	const body = bodyOf(c, "decodeBase64Tail");
	assert body != "", c;
	for (const check of ["msAddI64(", "msSubI64(", "msAddAssign(", "msAddI32("]) assert !body.contains(check), body;
}
