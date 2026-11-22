import { compileRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule } from "../../raiser/module";
import { execModule } from "../../raiser/vm";
import { disasmFunc } from "../../raiser/disasm";
import { nativeMapHostCalls, resetNativeMapHostCalls } from "../../raiser/nativeMap";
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
	resetNativeMapHostCalls();
	const vm = execModule(mod, false);
	if (vm.error != "") throw new Error(vm.error);
	return nativeMapHostCalls();
}

const GETS = `const m = new Map<int64, int64>();
m.set(1, 10);
m.set(2, 20);
let acc: int64 = 0;
for (let i: int64 = 0; i < 100; i += 1) acc += m.get(i % 3) ?? 0;
console.log(acc);
`;

const EMPTY_GETS = `const m = new Map<int64, int64>();
let acc: int64 = 0;
for (let i: int64 = 0; i < 100; i += 1) acc += m.get(i) ?? 0;
console.log(acc);
`;

test "a Map or Set of a scalar key runs each get, has and set of an existing key as one host call" {
	for (const key of ["int64", "float64", "int32", "boolean"]) {
		assert run(LOOKUPS(key)) == 10, `${key}: the callbacks did not serve the operations one call each`;
	}
}

test "a Map or Set of a string key never reaches the native callbacks" {
	assert run(LOOKUPS("string")) == 0;
}

test "a get loop makes one host call per get and calls no hash, probe or comparison" {
	assert run(GETS) == 102;
	const mod = compiled(EMPTY_GETS);
	let seen = 0;
	for (const f of mod.functions) {
		if (!f.name.includes("Map_get_") || !f.name.endsWith("int64_int64")) continue;
		seen += 1;
		assert !disasmFunc(f).includes("CallDirect"), `${f.name} still calls VM code:\n${disasmFunc(f)}`;
	}
	assert seen == 1, `expected one Map get instance, saw ${seen}`;
}
