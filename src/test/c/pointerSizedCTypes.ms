// std/ffi/cTypes declares size_t and uintptr_t over the base of the target's pointer width, so
// sizeof folds to what the C type is there, and `cpu32` / `cpu64` name the width.

import { compileProjectToCWithStd, builtModuleC, MapEntry } from "../helpers";
import { setParserDefines, resetParserDefines } from "../../parser/context";
import { createDefineTable, applyDefineSwitch } from "../../compiler/defines";

const MAIN = "/proj/main.ms";
const USE = "import { CSize, UIntPtr } from \"std/ffi/cTypes\";\nlet n: CSize = 3;\nconsole.log(sizeof(CSize), sizeof(UIntPtr), n);\nwhen (cpu32) {\n\tconsole.log(\"flag32\");\n}\nwhen (cpu64) {\n\tconsole.log(\"flag64\");\n}\n";

function compileOn(os: string, cpu: string): string {
	const t = createDefineTable();
	applyDefineSwitch(t, "-d:c");
	applyDefineSwitch(t, "-d:backend=c");
	applyDefineSwitch(t, `-d:os=${os}`);
	applyDefineSwitch(t, `-d:cpu=${cpu}`);
	setParserDefines(t);
	const entries: MapEntry[] = [{ entryPath: MAIN, entrySource: USE }];
	const out = compileProjectToCWithStd(entries, MAIN);
	resetParserDefines();
	return out;
}

test "pointerSizedCTypes: size_t and uintptr_t are 4 bytes on wasm32 and arm and 8 on x86_64 and arm64" {
	for (const [os, cpu, bytes] of [["emcc", "wasm32", "4"], ["linux", "arm", "4"], ["linux", "x86_64", "8"], ["macos", "arm64", "8"]]) {
		const c = compileOn(os, cpu);
		assert !c.startsWith("ERROR"), c;
		assert c.contains("size_t n__"), c;
		assert c.contains(`msIntToString(${bytes})`), cpu + ": " + c;
		assert !c.contains(`msIntToString(${bytes == "4" ? "8" : "4"})`), cpu;
		assert c.contains(bytes == "4" ? "flag32" : "flag64"), cpu;
		assert !c.contains(bytes == "4" ? "flag64" : "flag32"), cpu;
	}
}

test "pointerSizedCTypes: a cpu with no known pointer width is refused by its name" {
	const c = builtModuleC("pointerSizedCTypes", "unknownCpu", USE, ["-d:cpu=bogus"]);
	assert c.startsWith("error:"), c;
	assert c.contains("no C target model for --os=linux --cpu=bogus") || c.contains("no size_t width is known for cpu 'bogus'"), c;
}
