// @intDefine const — a module-level integer const that takes the define of its own name (-d:name=N or the
// project's build.ms) and keeps its literal initializer when there is none. The value folds as a literal
// const does, so it sizes a fixed array. Behaviour on the three backends: corpus intDefineSizesAnArray and
// intDefineKeepsItsInitializer.

import { compileToC, compileToJSWithStd, raiserErrors, refusedOnEveryBackend } from "../helpers";
import { DefineTable, createDefineTable, initDefines, applyDefineSwitch } from "../../compiler/defines";
import { hostTargetInfo } from "../../checker/types";

function definesWith(switches: string[]): DefineTable {
	const table = createDefineTable();
	initDefines(table, "c", "linux", "amd64", "drc", 0);
	for (const s of switches) applyDefineSwitch(table, s);
	return table;
}

const sized = "@intDefine const N: uint64 = 4;\nlet buf: uint8[N];\nbuf[0] = 1;\n";

function refusedWith(switches: string[], source: string, needle: string): string {
	return refusedOnEveryBackend(source, needle, definesWith(switches));
}

test "intDefine: no define keeps the initializer, which sizes the array in C" {
	const defines = definesWith([]);
	const c = compileToC(sized, hostTargetInfo(), false, false, false, defines);
	assert c.ok;
	assert c.value.includes("msSizedArray_uint8_t_4");
}

test "intDefine: -d:N=6 sizes the array in C, JS and the Raiser" {
	const defines = definesWith(["-d:N=6"]);
	const c = compileToC(sized, hostTargetInfo(), false, false, false, defines);
	assert c.ok;
	assert c.value.includes("msSizedArray_uint8_t_6");
	assert !c.value.includes("msSizedArray_uint8_t_4");
	assert compileToJSWithStd(sized, hostTargetInfo(), false, false, defines).ok;
	assert raiserErrors(sized, defines) == "";
}

test "intDefine: a signed const takes a negative define" {
	const defines = definesWith(["-d:N=-3"]);
	const src = "@intDefine const N: int8 = 4;\nlet buf: uint8[N + 5];\nbuf[1] = 1;\n";
	const c = compileToC(src, hostTargetInfo(), false, false, false, defines);
	assert c.ok;
	assert c.value.includes("msSizedArray_uint8_t_2");
}

test "intDefine: uint64 takes its whole range" {
	const defines = definesWith(["-d:N=18446744073709551615"]);
	assert compileToC("@intDefine const N: uint64 = 4;\nconsole.log(`${N}`);\n", hostTargetInfo(), false, false, false, defines).ok;
}

test "intDefine: a define that is not an integer is refused naming the define and the text" {
	for (const bad of ["abc", "0x10", "1.5", ""]) {
		assert refusedWith(["-d:N=" + bad], sized, "was set to an invalid integer: '" + bad + "'") == "";
	}
	assert refusedWith(["-d:N"], sized, "@intDefine const 'N' was set to an invalid integer: 'true'") == "";
}

test "intDefine: a define outside the declared type is refused, not wrapped" {
	assert refusedWith(["-d:N=256"], "@intDefine const N: uint8 = 4;\nconsole.log(`${N}`);\n", "was set to 256, outside uint8") == "";
	assert refusedWith(["-d:N=-1"], "@intDefine const N: uint64 = 4;\nconsole.log(`${N}`);\n", "was set to -1, outside uint64") == "";
	assert refusedWith(["-d:N=128"], "@intDefine const N: int8 = 4;\nconsole.log(`${N}`);\n", "was set to 128, outside int8") == "";
	assert refusedWith(["-d:N=-129"], "@intDefine const N: int8 = 4;\nconsole.log(`${N}`);\n", "was set to -129, outside int8") == "";
	assert refusedWith(["-d:N=9223372036854775808"], "@intDefine const N: int64 = 4;\nconsole.log(`${N}`);\n", "outside int64") == "";
	assert refusedWith(["-d:N=18446744073709551616"], "@intDefine const N: uint64 = 4;\nconsole.log(`${N}`);\n", "outside uint64") == "";
}

test "intDefine: anything but a module-level integer const with an integer literal is refused" {
	assert refusedWith([], "@intDefine let N: int32 = 4;\nconsole.log(`${N}`);\n", "@intDefine applies to a module-level const") == "";
	assert refusedWith([], "@intDefine function f(): int32 { return 1; }\nconsole.log(`${f()}`);\n", "@intDefine applies to a module-level const") == "";
	assert refusedWith([], "function f(): int32 {\n\t@intDefine const N: int32 = 4;\n\treturn N;\n}\nconsole.log(`${f()}`);\n", "@intDefine applies to a module-level const") == "";
	assert refusedWith([], "@intDefine const N: string = \"a\";\nconsole.log(N);\n", "takes an integer type") == "";
	assert refusedWith([], "@intDefine const N: float64 = 4;\nconsole.log(`${N}`);\n", "takes an integer type") == "";
	assert refusedWith([], "@intDefine const N = 4;\nconsole.log(`${N}`);\n", "takes an integer type") == "";
	assert refusedWith([], "const M: int32 = 2;\n@intDefine const N: int32 = M + 2;\nconsole.log(`${N}`);\n", "takes an integer literal initializer") == "";
	assert refusedWith([], "@intDefine(3) const N: int32 = 4;\nconsole.log(`${N}`);\n", "@intDefine takes no arguments") == "";
}

function picked(switches: string[], source: string): string {
	const defines = definesWith(switches);
	const c = compileToC(source, hostTargetInfo(), false, false, false, defines);
	const js = compileToJSWithStd(source, hostTargetInfo(), false, false, defines);
	if (!c.ok) return "C: " + c.error;
	if (!js.ok) return "JS: " + js.error;
	const inC = c.value.includes("pickedA") ? "A" : c.value.includes("pickedB") ? "B" : "none";
	const inJs = js.value.includes("pickedA") ? "A" : js.value.includes("pickedB") ? "B" : "none";
	return inC == inJs ? inC : "C " + inC + " JS " + inJs;
}

function whenOn(declaration: string, cond: string): string {
	return `${declaration}\nwhen (${cond}) { console.log("pickedA"); } else { console.log("pickedB"); }\n`;
}

test "intDefine: a `when` reads the initializer with no define, and the define when one is set" {
	const decl = "@intDefine const N: int32 = 4;";
	assert picked([], whenOn(decl, "N == 4")) == "A";
	assert picked([], whenOn(decl, "N == 6")) == "B";
	assert picked([], whenOn(decl, "N > 3 && N < 5")) == "A";
	assert picked(["-d:N=6"], whenOn(decl, "N == 4")) == "B";
	assert picked(["-d:N=6"], whenOn(decl, "N == 6")) == "A";
	assert picked(["-d:N=-3"], whenOn("@intDefine const N: int8 = 4;", "N < 0")) == "A";
	assert picked(["-d:N=-0"], whenOn(decl, "N == 0")) == "A";
	assert picked(["-d:N=-0"], whenOn(decl, "N < 0")) == "B";
	const negative = "@intDefine const N: int32 = -3;";
	assert picked([], whenOn(negative, "N < 0")) == "A";
	assert picked([], whenOn(negative, "N <= 0")) == "A";
	assert picked(["-d:N=4"], whenOn(negative, "N < 0")) == "B";
	const big = "@intDefine const U: uint64 = 18446744073709551615;";
	assert picked([], whenOn(big, "U == 18446744073709551615")) == "A";
	assert picked([], whenOn(big, "U > 9223372036854775807")) == "A";
	assert picked(["-d:U=7"], whenOn(big, "U == 18446744073709551615")) == "B";
}

test "intDefine: a `when` in a function body below the const, and an exported const, read it too" {
	const body = "@intDefine const N: int32 = 4;\nfunction f(): void {\n\twhen (N == 4) { console.log(\"pickedA\"); } else { console.log(\"pickedB\"); }\n}\nf();\n";
	assert picked([], body) == "A";
	assert picked(["-d:N=6"], body) == "B";
	assert picked([], whenOn("@intDefine export const N: int32 = 4;", "N == 4")) == "A";
	assert picked([], whenOn("export @intDefine const N: int32 = 4;", "N == 4")) == "A";
}

test "intDefine: a bare `when (N)` still asks whether the define is set" {
	const decl = "@intDefine const N: int32 = 4;";
	assert picked([], whenOn(decl, "N")) == "B";
	assert picked(["-d:N=6"], whenOn(decl, "N")) == "A";
}

test "intDefine: a bad define is reported once by the const and the `when` does not add a second error" {
	for (const bad of ["abc", "999"]) {
		const c = compileToC(whenOn("@intDefine const N: int8 = 4;", "N == 4"), hostTargetInfo(), false, false, false, definesWith(["-d:N=" + bad]));
		assert !c.ok;
		assert c.error.split("@intDefine const 'N'").length - 1 == 1;
	}
}
