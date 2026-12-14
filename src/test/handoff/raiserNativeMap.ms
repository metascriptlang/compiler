import { compileRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule } from "../../raiser/module";
import { execModule } from "../../raiser/vm";
import { runtimeHostRoutines } from "../../raiser/hostTable";
import { disasmFunc } from "../../raiser/disasm";
import { RaiserOpcode } from "../../raiser/bytecode";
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

const CHURN = `function churn<K, V>(n: int32, mk: (i: int32) => K, mv: (i: int32) => V): int32 {
	const m = new Map<K, V>();
	const keys: K[] = [];
	const vals: V[] = [];
	const live: boolean[] = [];
	let bad: int32 = 0;
	for (let i = 0; i < n; i += 1) { keys.push(mk(i)); vals.push(mv(i)); live.push(true); m.set(keys[i], vals[i]); }
	if (m.size != n) bad += 1;
	for (let i = 0; i < n; i += 3) { vals[i] = mv(i + 1); m.set(keys[i], vals[i]); }
	if (m.size != n) bad += 1;
	let alive: int32 = n;
	for (let i = 0; i < n; i += 2) { if (m.delete(keys[i])) alive -= 1; live[i] = false; }
	for (let i = 0; i < n; i += 4) { vals[i] = mv(i + 2); m.set(keys[i], vals[i]); if (!live[i]) alive += 1; live[i] = true; }
	if (m.size != alive) bad += 1;
	for (let i = 0; i < n; i += 1) {
		const got = m.get(keys[i]);
		if (m.has(keys[i]) != live[i]) bad += 1;
		if (live[i]) { if (got === null || got != vals[i]) bad += 1; }
		else if (got !== null) bad += 1;
	}
	return bad;
}
console.log(churn<int64, int64>(700, (i: int32): int64 => (i as int64) * 7919 - 100, (i: int32): int64 => (i as int64) * 3));
console.log(churn<int32, float64>(300, (i: int32): int32 => -i * 17, (i: int32): float64 => (i as float64) * 0.5));
console.log(churn<uint8, boolean>(200, (i: int32): uint8 => i as uint8, (i: int32): boolean => i % 2 == 0));
console.log(churn<float64, int32>(500, (i: int32): float64 => (i as float64) * 0.5 - 40.0, (i: int32): int32 => i));
console.log(churn<uint64, int64>(400, (i: int32): uint64 => ((i as uint64) << 33) + 5, (i: int32): int64 => i as int64));
console.log(churn<float32, float64>(260, (i: int32): float32 => (i as float32) * 0.25, (i: int32): float64 => (i as float64) + 0.125));
console.log(churn<int8, boolean>(100, (i: int32): int8 => (i - 50) as int8, (i: int32): boolean => i % 3 == 0));
console.log(churn<boolean, int64>(2, (i: int32): boolean => i == 0, (i: int32): int64 => (i as int64) + 7));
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
	const vm = execModule(mod, runtimeHostRoutines(), false);
	if (vm.error != "") throw new Error(vm.error);
	ran = { mod, hostCalls: nativeMapHostCalls() };
	return ran!;
}

test "a Map or Set of a scalar key runs each get, has and set of an existing key as one host call, a string key none" {
	const calls = everyKeyThenGets().hostCalls;
	const expected = 10 * SCALAR_KEYS.length + 102;
	assert calls == expected, `${calls} host calls, expected ${expected}: 10 for each of ${SCALAR_KEYS.length} scalar key kinds, none for the string kind, 102 for the get loop`;
}

function namesOf(mod: RaiserModule): string[] {
	const names: string[] = [];
	for (const f of mod.functions) names.push(f.name);
	return names;
}

function disasmOf(mod: RaiserModule, prefix: string): string {
	for (const f of mod.functions) if (f.name.startsWith(prefix)) return disasmFunc(f);
	throw new Error(`no function named ${prefix}* in ${namesOf(mod).join(", ")}`);
}

const SCALAR_OPS = `function ops(m: Map<int64, int64>): string {
	m.set(1, 10);
	m.set(1, 11);
	return \`\${m.get(1) ?? 0} \${m.has(1)}\`;
}
const m = new Map<int64, int64>();
console.log(ops(m));
`;

const STRING_OPS = SCALAR_OPS.split("int64, int64").join("string, int64").replace("m.set(1, 10)", `m.set("1", 10)`).replace("m.set(1, 11)", `m.set("1", 11)`).replace("m.get(1)", `m.get("1")`).replace("m.has(1)", `m.has("1")`);

test "a Map call of a scalar key and value is a kernel at the call site, with no std wrapper compiled for it" {
	const mod = compiled(SCALAR_OPS);
	const text = disasmOf(mod, "ops");
	assert !text.includes("CallDirect") && !text.includes("Call "), `ops still calls VM code:\n${text}`;
	for (const name of namesOf(mod)) assert !((name.startsWith("Map_set") || name.startsWith("Map_get") || name.startsWith("Map_has")) && name.endsWith("int64_int64")), `${name} was compiled for a call the kernel serves`;
	resetNativeMapHostCalls();
	const vm = execModule(mod, runtimeHostRoutines(), false);
	assert vm.error == "" && vm.output == "11 true\n", vm.error + vm.output;
	assert nativeMapHostCalls() == 4, `${nativeMapHostCalls()} kernel calls for two sets, a get and a has`;
}

test "a Map call of a string key keeps the std wrapper" {
	const mod = compiled(STRING_OPS);
	const names = namesOf(mod).join(",");
	assert names.includes("Map_set") && names.includes("Map_get") && names.includes("Map_has"), names;
	const vm = execModule(mod, runtimeHostRoutines(), false);
	assert vm.error == "" && vm.output == "11 true\n", vm.error + vm.output;
}

test "a Map of a scalar key and a scalar value of each class finds, overwrites and misses through the native kernels" {
	const mod = compiled(SELF_CHECK);
	resetNativeMapHostCalls();
	const vm = execModule(mod, runtimeHostRoutines(), false);
	assert vm.error == "", vm.error;
	assert vm.output == "0\n0\n0\n0\n0\n0\n0\n0\n", vm.output;
	assert nativeMapHostCalls() > 0, "the native kernels were not reached";
}

test "a Map of each key and value class agrees with a model through insert, growth past capacity, overwrite, delete and reinsert" {
	const mod = compiled(CHURN);
	resetNativeMapHostCalls();
	const vm = execModule(mod, runtimeHostRoutines(), false);
	assert vm.error == "", vm.error;
	assert vm.output == "0\n0\n0\n0\n0\n0\n0\n0\n", vm.output;
	assert nativeMapHostCalls() > 5000, `${nativeMapHostCalls()} host calls: the kernels were not reached`;
}

function opCount(mod: RaiserModule, prefix: string, op: RaiserOpcode): int32 {
	let n: int32 = 0;
	for (const f of mod.functions) if (f.name.startsWith(prefix)) for (const inst of f.code) if (inst.op == op) n += 1;
	return n;
}

test "the entries of a Map are block elements: a std Map insert opens its entry in the entry array and the array of a scalar Map is a block array" {
	const mod = compiled(STRING_OPS);
	assert opCount(mod, "Map_set", RaiserOpcode.ArrayOpen) >= 1 && opCount(mod, "Map_set", RaiserOpcode.ArrayPush) == 0, disasmOf(mod, "Map_set");
	const scalar = compiled(SCALAR_OPS);
	assert opCount(scalar, "", RaiserOpcode.NewBlockArray) >= 1, "a Map of scalars made no block array for its entries";
}
