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

const LOOKUPS = (key: string, n: string): string => `function probe${n}(): string {
	const m = new Map<${key}, int64>();
	let acc: int64 = 0;
	for (let i = 0; i < 4; i += 1) {
		m.set(${keyOf(key, "i")}, i);
		acc += m.get(${keyOf(key, "i")}) ?? 0;
	}
	const s = new Set<${key}>();
	s.add(${keyOf(key, "1")});
	return \`\${acc} \${m.has(${keyOf(key, "1")})} \${s.has(${keyOf(key, "1")})}\`;
}
console.log(probe${n}());
`;

const SCALAR_KEYS = ["int64", "float64", "int32", "boolean"];

function everyKey(): string {
	let source = LOOKUPS("string", "S");
	for (let i = 0; i < SCALAR_KEYS.length; i += 1) source += LOOKUPS(SCALAR_KEYS[i], i.toString());
	return source;
}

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

const GETS = `const m = new Map<int64, int64>();
m.set(1, 10);
m.set(2, 20);
let acc: int64 = 0;
for (let i: int64 = 0; i < 100; i += 1) acc += m.get(i % 3) ?? 0;
console.log(acc);
`;

const SELF_CHECK = `function agree<K, V>(keys: K[], first: V[], second: V[], absent: K): int32 {
	const m = new Map<K, V>();
	let bad: int32 = 0;
	for (let i = 0; i < keys.length; i += 1) m.set(keys[i], first[i]);
	for (let i = 0; i < keys.length; i += 1) m.set(keys[i], second[i]);
	for (let i = 0; i < keys.length; i += 1) {
		const got = m.get(keys[i]);
		if (got === null || got != second[i]) bad += 1;
		if (!m.has(keys[i])) bad += 1;
	}
	if (m.has(absent) || m.get(absent) !== null) bad += 1;
	if (m.size != keys.length) bad += 1;
	return bad;
}
const nan = Number.NaN;
console.log(agree<float32, int64>([1.5 as float32, -2.5 as float32, nan as float32], [1, 2, 3], [4, 5, 6], 9.5 as float32));
console.log(agree<uint8, boolean>([0 as uint8, 255 as uint8, 7 as uint8], [true, false, true], [false, true, true], 9 as uint8));
console.log(agree<int8, float64>([-128 as int8, -1 as int8, 0 as int8, 127 as int8], [1.5, 2.5, 3.5, 4.5], [5.5, 6.5, 7.5, 8.5], 5 as int8));
console.log(agree<int16, int32>([-300 as int16, 300 as int16], [1, 2], [3, 4], 0 as int16));
console.log(agree<boolean, float64>([true], [1.5], [2.5], false));
console.log(agree<float64, float64>([nan, 0.0, 1.5], [1.5, 2.5, 3.5], [4.5, 5.5, 6.5], 2.5));
console.log(agree<uint64, int64>([(1 as uint64) << 40, 7 as uint64, (255 as uint64) << 56], [1, 2, 3], [4, 5, 6], 8 as uint64));
console.log(agree<int64, int64>([-5, 0, 1000003], [1, 2, 3], [4, 5, 6], 6));
`;

interface Ran {
	mod: RaiserModule;
	hostCalls: number;
}

let ran: Ran | null = null;

function everyKeyThenGets(): Ran {
	if (ran != null) return ran;
	const mod = compiled(everyKey() + GETS);
	resetNativeMapHostCalls();
	const vm = execModule(mod, false);
	if (vm.error != "") throw new Error(vm.error);
	ran = { mod, hostCalls: nativeMapHostCalls() };
	return ran!;
}

test "a Map or Set of a scalar key runs each get, has and set of an existing key as one host call, a string key none" {
	const calls = everyKeyThenGets().hostCalls;
	const expected = 10 * SCALAR_KEYS.length + 102;
	assert calls == expected, `${calls} host calls, expected ${expected}: 10 for each of ${SCALAR_KEYS.length} scalar key kinds, none for the string kind, 102 for the get loop`;
}

test "a get of a scalar Map calls no hash, probe or comparison in VM code" {
	let seen = 0;
	for (const f of everyKeyThenGets().mod.functions) {
		if (!f.name.includes("Map_get_") || !f.name.endsWith("int64_int64")) continue;
		seen += 1;
		assert !disasmFunc(f).includes("CallDirect"), `${f.name} still calls VM code:\n${disasmFunc(f)}`;
	}
	assert seen == 1, `expected one Map get instance, saw ${seen}`;
}

test "a Map of a scalar key and a scalar value of each class finds, overwrites and misses through the native kernels" {
	const mod = compiled(SELF_CHECK);
	resetNativeMapHostCalls();
	const vm = execModule(mod, false);
	assert vm.error == "", vm.error;
	assert vm.output == "0\n0\n0\n0\n0\n0\n0\n0\n", vm.output;
	assert nativeMapHostCalls() > 0, "the native kernels were not reached";
}
