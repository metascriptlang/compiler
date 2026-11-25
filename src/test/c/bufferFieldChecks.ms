// A Buffer field op converts its offset once, under constant bounds a guard fact proves, and tests the
// length as an integer: its --release body carries no conversion check. corpus/programs/bufferFieldContracts.ms
// and bufferRangeErrorsFollowNode.ms hold what each op answers and throws on every backend.

import { builtModuleC } from "../helpers";

const program = `function main(): void {
	const b = Buffer.alloc(8);
	b.writeUInt32LE(7, 4);
	console.log(b.readUInt32LE(4), b.readUInt8(4));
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

test "a Buffer field op's offset conversion has no range check in --release" {
	const c = builtModuleC("bufferFieldChecks", "fields", program, ["--release"]);
	const body = bodyOf(c, "fieldStart");
	assert body != "", c;
	assert !body.contains("msCheckRange") && !body.contains("msCheckIndex"), body;
}
