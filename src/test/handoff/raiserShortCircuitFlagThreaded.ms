import { compileRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule, RaiserFunction } from "../../raiser/module";
import { disasmFunc } from "../../raiser/disasm";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const TESTS = `function andAt(text: string, i: int32, word: string): boolean {
	if (text.charCodeAt(i) == word.charCodeAt(0) && word == text.slice(i, i + word.length)) return true;
	return false;
}
function orAt(text: string, i: int32, word: string): boolean {
	if (text.charCodeAt(i) != word.charCodeAt(0) || word != text.slice(i, i + word.length)) return false;
	return true;
}
console.log(andAt("a-ab", 2, "ab") && orAt("a-ab", 2, "ab"));
`;

function compiled(source: string): RaiserModule {
	const dir = tmpDir() + "/ms-shortCircuitFlagThreaded-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	try {
		const file = dir + "/main.ms";
		if (!writeFile(file, source).ok) throw new Error(`cannot write ${file}`);
		return compileRaiser(file, newCliOptions());
	} finally {
		removeAll(dir);
	}
}

function named(mod: RaiserModule, name: string): RaiserFunction {
	for (const f of mod.functions) if (f.name == name) return f;
	throw new Error(`no function ${name}`);
}

function branchesIntoFlagTest(f: RaiserFunction): int32 {
	const lines = disasmFunc(f).split("\n").filter((line: string): boolean => !line.startsWith(";") && line.includes(": "));
	let n: int32 = 0;
	for (let pc = 0; pc < lines.length; pc += 1) {
		const line = lines[pc];
		let target: int64 = -1;
		const arrow = line.indexOf("->");
		if (arrow >= 0) target = pc + 1 + parseInt(line.slice(arrow + 2));
		const jump = line.indexOf(": Jump ");
		if (jump >= 0) target = pc + 1 + parseInt(line.slice(jump + 7));
		if (target >= 0 && target < lines.length && (lines[target].includes(": BTruthy ") || lines[target].includes(": BrEqI64Imm ") || lines[target].includes(": BrNeI64Imm "))) n += 1;
	}
	return n;
}

test "the first operand of an && whose right operand makes a fresh value branches past the flag's test" {
	const f = named(compiled(TESTS), "andAt");
	assert branchesIntoFlagTest(f) == 0, disasmFunc(f);
}

test "the first operand of an || whose right operand makes a fresh value branches past the flag's test" {
	const f = named(compiled(TESTS), "orAt");
	assert branchesIntoFlagTest(f) == 0, disasmFunc(f);
}

function flagStoresLeft(f: RaiserFunction): int32 {
	const lines = disasmFunc(f).split("\n").filter((line: string): boolean => !line.startsWith(";") && line.includes(": "));
	let flag = "";
	for (const line of lines) {
		const at = line.indexOf(": BrEqI64Imm ") >= 0 ? line.indexOf(": BrEqI64Imm ") + 13 : line.indexOf(": BrNeI64Imm ") >= 0 ? line.indexOf(": BrNeI64Imm ") + 13 : -1;
		if (at >= 0) flag = line.slice(at, line.indexOf(" ", at));
	}
	if (flag == "") return -1;
	let n: int32 = 0;
	for (const line of lines) if (line.includes(": LoadConstW " + flag + " ") || line.includes(": LoadInt " + flag + " ")) n += 1;
	return n;
}

test "the flag of a fresh-operand && or || keeps no initial store once its test is branched past" {
	const mod = compiled(TESTS);
	assert flagStoresLeft(named(mod, "andAt")) == 0, disasmFunc(named(mod, "andAt"));
	assert flagStoresLeft(named(mod, "orAt")) == 0, disasmFunc(named(mod, "orAt"));
}

const GUARDED = `function pick(text: string, i: int32, word: string): string {
	try {
		if (text.charCodeAt(i) == word.charCodeAt(0) && word == text.slice(i, i + word.length)) return "hit";
		if (i > 2) throw new Error("far");
		return "miss";
	} catch (e) {
		return "caught " + e.message;
	} finally {
		console.log("left");
	}
}
console.log(pick("a-ab", 2, "ab"));
`;

test "a fresh-operand && inside a try with a catch and a finally is threaded past its flag's test and keeps no initial store" {
	const f = named(compiled(GUARDED), "pick");
	const text = disasmFunc(f);
	assert text.includes(": Catch ") && text.includes(": FinallyEnd "), text;
	assert branchesIntoFlagTest(f) == 0, text;
	assert flagStoresLeft(f) == 0, text;
}

const READ_BY_HANDLER = `function tally(i: int32): string {
	let step: int32 = 0;
	try {
		step = 7;
		if (i > 2) throw new Error("far");
		step = 1;
		return "done at " + String(step);
	} catch (e) {
		return "caught at " + String(step);
	}
}
console.log(tally(1) + tally(3));
`;

test "a constant stored before a raise and overwritten on the way that returns is kept for the catch that reads it" {
	const text = disasmFunc(named(compiled(READ_BY_HANDLER), "tally"));
	let stores = 0;
	for (const line of text.split("\n")) if (line.includes(": LoadInt ") && line.endsWith(" #7")) stores += 1;
	assert stores == 1, text;
}
