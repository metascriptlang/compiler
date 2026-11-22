import { compileRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule } from "../../raiser/module";
import { execModule } from "../../raiser/vm";
import { nativeMapKernelCalls, resetNativeMapKernelCalls } from "../../raiser/nativeMap";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

function keyOf(key: string, i: string): string {
	return key == "string" ? `${i}.toString()` : key == "boolean" ? `(${i} % 2 == 0)` : `${i} as ${key}`;
}

const LOOKUPS = (key: string): string => `const m = new Map<${key}, int64>();
let acc: int64 = 0;
for (let i = 0; i < 4; i += 1) {
	m.set(${keyOf(key, "i")}, i);
	acc += m.get(${keyOf(key, "i")}) ?? 0;
}
const s = new Set<${key}>();
s.add(${keyOf(key, "1")});
console.log(acc, m.has(${keyOf(key, "1")}), s.has(${keyOf(key, "1")}));
`;

function compiled(source: string): RaiserModule {
	const dir = tmpDir() + "/ms-nativeMap-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	try {
		const file = dir + "/main.ms";
		if (!writeFile(file, source).ok) throw new Error(`cannot write ${file}`);
		return compileRaiser(file, newCliOptions());
	} finally {
		removeAll(dir);
	}
}

function run(source: string): number {
	const mod = compiled(source);
	resetNativeMapKernelCalls();
	const vm = execModule(mod, false);
	if (vm.error != "") throw new Error(vm.error);
	return nativeMapKernelCalls();
}

test "a Map or Set of a builtin scalar key runs its hash and probe in the native kernels" {
	for (const key of ["int64", "float64", "int32", "boolean"]) {
		assert run(LOOKUPS(key)) >= 16, `${key}: the kernels did not serve the lookups`;
	}
}

test "a Map or Set of a string key never reaches the native kernels" {
	assert run(LOOKUPS("string")) == 0;
}
