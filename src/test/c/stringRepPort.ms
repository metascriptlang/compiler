// The string representation's allocation, growth, append, clear, equality and float parse are MetaScript
// (std/core/string/rep.cms) under their old C names: the emitted std unit defines each name and
// runtime/core/string.c no longer does. Solana keeps the float parse out of the unit.

import { builtModuleC } from "../helpers";
import { cwd } from "std/process";
import { readFile, readDir } from "std/fs";

const exported = ["msStringNew", "msStringFromCStr", "msStringNewCap", "msStringNewLen", "msStringPrepareAdd", "msStringAppendSlow", "msStringClear", "msStringEquals", "msStringParseFloat"];

const program = `function main(): void {
	let s = "";
	for (let i = 0; i < 3; i++) s += "ab";
	console.log(s == "ababab", parseFloat("1.5"));
}
main();`;

const solanaProgram = `function main(): int32 {
	let s = "";
	for (let i = 0; i < 3; i++) s += "ab";
	return s.length;
}
main();`;

function repUnit(name: string, source: string, flags: string[]): string {
	const own = builtModuleC("stringRepPort", name, source, flags);
	if (own.startsWith("error:")) return own;
	const at = `${cwd()}/out/stringRepPort/${name}/out`;
	for (const mode of readDir(at)) {
		const text = readFile(`${at}/${mode}/SstdZcoreZstringZrepOcms.c`);
		if (text.ok) return text.value;
	}
	return "error: no C unit for std/core/string/rep";
}

function definesAny(text: string, name: string): boolean {
	return text.split("\n").some((line: string): boolean => line.contains(` ${name}(`) && line.endsWith(") {"));
}

test "the emitted std unit defines each string representation name the runtime header declares" {
	const c = repUnit("main", program, ["--release"]);
	assert !c.startsWith("error:"), c;
	for (const name of exported) assert definesAny(c, name), `${name}\n${c}`;
}

test "runtime/core/string.c defines none of the names the std unit defines" {
	const text = readFile(`${cwd()}/runtime/core/string.c`);
	assert text.ok;
	for (const name of exported) assert !definesAny(text.value, name), name;
}

test "a Solana unit has no float parse" {
	const c = repUnit("solana", solanaProgram, ["--release", "--os=solana"]);
	assert !c.startsWith("error:"), c;
	assert definesAny(c, "msStringNew"), c;
	assert !c.contains("msStringParseFloat"), c;
}
