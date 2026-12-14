import { compileRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule, RaiserFunction } from "../../raiser/module";
import { RaiserOpcode, isSlotLoad, isSlotStore } from "../../raiser/bytecode";
import { disasmFunc } from "../../raiser/disasm";
import { execModule } from "../../raiser/vm";
import { runtimeHostRoutines } from "../../raiser/hostTable";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const SOURCE = `struct Pt { x: int64; y: int64; }
struct Pair { x: int32; y: int32; }
class H { tag: int64 = 0; p: Pt = { x: 0, y: 0 }; }
class K { q: Pair = { x: 0, y: 0 }; tail: int64 = 0; }
function whole(h: H, n: int64): int64 {
	let s: int64 = 0;
	for (let i: int64 = 0; i < n; i += 1) {
		h.p = { x: i, y: i + 1 };
		s += h.p.x + h.p.y;
	}
	return s;
}
function part(h: H, n: int64): int64 {
	let s: int64 = 0;
	for (let i: int64 = 0; i < n; i += 1) {
		h.p.x = i;
		h.p.y += 1;
	}
	return h.p.x + h.p.y + s;
}
function sum(p: Pt): int64 { return p.x + p.y; }
function byValue(h: H): int64 { return sum(h.p); }
function second(k: K): int32 {
	k.q = { x: 1, y: 2 };
	return k.q.x + k.q.y + (k.tail as int32);
}
function copyOut(h: H): int64 {
	const q = h.p;
	h.p.x = 9;
	return q.x;
}
console.log(whole(new H(), 3), part(new H(), 3), byValue(new H()), second(new K()), copyOut(new H()));
`;

const COUNTED = `struct Named { name: string; n: int64; }
struct Pair2 { a: string; b: string; n: int32; }
class NH { before: int64 = 1; t: Named = { name: "", n: 0 }; after: int64 = 2; }
class PH { p: Pair2 = { a: "", b: "", n: 0 }; }
function whole(h: NH, names: string[], n: int64): int64 {
	let s: int64 = 0;
	for (let i: int64 = 0; i < n; i += 1) {
		h.t = { name: names[i & 1], n: i };
		s += h.t.name.length + h.t.n;
	}
	return s;
}
function part(h: NH): int64 {
	h.t.n += 2;
	h.t.name = "pp";
	return h.t.name.length + h.t.n + h.after;
}
function twoStrings(h: PH, x: string, y: string): int32 {
	h.p = { a: x, b: y, n: 3 };
	return h.p.a.length + h.p.b.length + h.p.n;
}
function weigh(t: Named): int64 { return t.name.length + t.n; }
function passed(h: NH): int64 { return weigh(h.t); }
function copyOut(h: NH): string {
	const q = h.t;
	h.t.n = 9;
	return q.name + q.n;
}
const nh = new NH();
console.log(whole(nh, ["ab", "cd"], 5), part(nh), twoStrings(new PH(), "x", "yz"), passed(nh), copyOut(nh));
`;

const NESTED = `struct Pt { x: int32; y: int32; }
struct Pair { a: Pt; b: Pt; n: int32; }
class H { before: int32 = 3; pr: Pair = { a: { x: 0, y: 0 }, b: { x: 0, y: 0 }, n: 0 }; after: int32 = 5; }
function wholeNested(h: H): int32 {
	h.pr = { a: { x: 1, y: 2 }, b: { x: 3, y: 4 }, n: 5 };
	return h.pr.b.y;
}
function partNested(h: H): int32 {
	h.pr.a.x = 9;
	h.pr.b.y += 1;
	return h.pr.a.x + h.pr.n;
}
console.log(wholeNested(new H()), partNested(new H()));
`;

const GENERIC = `struct Lesson { step: int32; score: float64; }
struct Wrapped<T> { value: T; }
class Gen<T> {
	value: T;
	constructor(v: T) { this.value = v; }
	set(v: T): void { this.value = v; }
}
const l: Lesson = { step: 1, score: 2.5 };
const g = new Gen<Lesson>(l);
const first = g.value.step;
g.set({ step: 4, score: 0.5 });
const later = g.value.step;
const read = JSON.parse<Wrapped<Lesson>>(\`{"value":{"step":7,"score":1.5}}\`);
if (!read.ok) throw new Error("did not decode");
g.value = read.value.value;
g.value.score += 1;
const d = new Gen<Lesson>(read.value.value);
console.log(\`\${first} \${later} \${g.value.step} \${g.value.score} \${d.value.step} \${d.value.score}\`);
`;

const UNTRACK = `let tracking = true;
function untrack<T>(fn: () => T): T {
	const prev = tracking;
	tracking = false;
	try {
		return fn();
	} finally {
		tracking = prev;
	}
}
struct Vec3 { x: float32; y: float32; z: float32; }
`;

const AT_TWELVE = UNTRACK + `struct Box { min: Vec3; max: Vec3; }
struct Held { items: number[]; box: Box; on: boolean; }
const held = untrack((): Held => ({ items: [1, 2], box: { min: { x: 1, y: 2, z: 3 }, max: { x: 4, y: 5, z: 6 } }, on: true }));
console.log(\`\${held.items.length} \${held.box.min.z} \${held.box.max.x} \${held.box.max.z} \${held.on}\`);
`;

const AT_FOUR = UNTRACK + `struct Edge { id: int32; at: Vec3; }
struct Link { name: string; edge: Edge; }
function link(id: int32): Link { return { name: \`l\${id}\`, edge: { id, at: { x: id as float32, y: (id + 1) as float32, z: (id + 2) as float32 } } }; }
function put(ref to: Link, from: Link): void { to = from; }
const viaFinally = untrack((): Link => link(4));
let l = link(1);
put(l, link(20));
const kept = l.edge.at.z;
l = link(30);
console.log(\`\${viaFinally.edge.at.z} \${kept} \${l.name} \${l.edge.at.y}\`);
`;

function ranOutput(source: string): string {
	try {
		const vm = execModule(compiled(source), runtimeHostRoutines(), false);
		return `${vm.error}|${vm.output.trim()}`;
	} catch (e) {
		return e.message;
	}
}

function compiled(source: string): RaiserModule {
	const dir = tmpDir() + "/ms-inlineFields-" + String(Math.floor(Math.random() * 1000000000));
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

function count(f: RaiserFunction, op: RaiserOpcode): int32 {
	let n: int32 = 0;
	for (const inst of f.code) if (inst.op == op) n += 1;
	return n;
}

function slotLoads(f: RaiserFunction): int32 {
	let n: int32 = 0;
	for (const inst of f.code) if (isSlotLoad(inst.op)) n += 1;
	return n;
}

function slotStores(f: RaiserFunction): int32 {
	let n: int32 = 0;
	for (const inst of f.code) if (isSlotStore(inst.op)) n += 1;
	return n;
}

test "a whole write and a part read of a scalar struct field of a class allocate no cell and release nothing" {
	const f = named(compiled(SOURCE), "whole");
	assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.RcDec) == 0, disasmFunc(f);
	assert slotLoads(f) == 2 && slotStores(f) == 0, disasmFunc(f);
	assert count(f, RaiserOpcode.StoreAt) == 2 && count(f, RaiserOpcode.LoadAt) == 0, disasmFunc(f);
}

test "a part of a scalar struct field is one slot opcode with a place inside the field's extent, and no address is formed" {
	const f = named(compiled(SOURCE), "part");
	assert slotStores(f) == 2 && slotLoads(f) == 3 && count(f, RaiserOpcode.NewObject) == 0, disasmFunc(f);
	assert count(f, RaiserOpcode.StoreAt) == 0 && count(f, RaiserOpcode.LoadAt) == 0 && count(f, RaiserOpcode.AddrCell) == 0, disasmFunc(f);
}

test "a scalar struct field passed by value to a packed callee and copied into a local allocates no cell" {
	const mod = compiled(SOURCE);
	for (const name of ["byValue", "copyOut"]) {
		const f = named(mod, name);
		assert count(f, RaiserOpcode.NewObject) == 0 && slotLoads(f) == 0 && count(f, RaiserOpcode.AddrCell) >= 1, disasmFunc(f);
	}
}

test "a struct field of 8 bytes at an offset past the cell start is reached by the cell's memory plus the offset, in a class with a field after it" {
	const f = named(compiled(SOURCE), "second");
	assert count(f, RaiserOpcode.NewObject) == 0 && slotLoads(f) == 3 && slotStores(f) == 0, disasmFunc(f);
}

test "a nested scalar struct field of a class is written whole into the cell without a cell of its own" {
	const f = named(compiled(NESTED), "wholeNested");
	assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.RcDec) == 0, disasmFunc(f);
	assert count(f, RaiserOpcode.StoreAt) == 5 && slotStores(f) == 0, disasmFunc(f);
}

test "a part of a nested scalar struct field of a class is one slot opcode at the summed offset, and no address is formed" {
	const f = named(compiled(NESTED), "partNested");
	assert slotStores(f) == 2 && slotLoads(f) == 3 && count(f, RaiserOpcode.NewObject) == 0, disasmFunc(f);
	assert count(f, RaiserOpcode.AddrCell) == 0 && count(f, RaiserOpcode.LoadAt) == 0 && count(f, RaiserOpcode.StoreAt) == 0, disasmFunc(f);
}

test "a scalar struct field of a generic class instance is stored by its constructor, a method, an assignment and a decoded value, and read back" {
	const vm = execModule(compiled(GENERIC), runtimeHostRoutines(), false);
	assert vm.error == "" && vm.output.trim() == "1 4 7 2.5 7 1.5", `${vm.error}\n${vm.output}`;
}

test "an inline struct field 12 bytes into its cell is exchanged through a finally in chunks aligned at their offsets" {
	const ran = ranOutput(AT_TWELVE);
	assert ran == "|2 3 4 6 true", ran;
}

test "an inline struct field 4 bytes into its cell is exchanged through a finally, assigned by ref and reassigned in chunks aligned at their offsets" {
	const ran = ranOutput(AT_FOUR);
	assert ran == "|6 22 l30 31", ran;
}

test "a whole write of a struct with a string part into a class field allocates no cell and counts the strings in place" {
	const f = named(compiled(COUNTED), "whole");
	assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.AddrCell) == 0, disasmFunc(f);
	assert count(f, RaiserOpcode.RcInc) == 1 && count(f, RaiserOpcode.StoreSlotR) == 1 && count(f, RaiserOpcode.LoadSlotR) == 2, disasmFunc(f);
}

test "a write of a struct of two strings into a class field counts each string once and allocates no cell" {
	const f = named(compiled(COUNTED), "twoStrings");
	assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.RcInc) == 2 && count(f, RaiserOpcode.StoreSlotR) == 2 && count(f, RaiserOpcode.LoadSlotR) == 4, disasmFunc(f);
}

test "a part of a struct with a string part in a class field is one slot opcode with a place inside the field's extent" {
	const f = named(compiled(COUNTED), "part");
	assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.AddrCell) == 0 && count(f, RaiserOpcode.LoadAt) == 0 && count(f, RaiserOpcode.StoreAt) == 0, disasmFunc(f);
	assert count(f, RaiserOpcode.LoadSlotR) == 2 && count(f, RaiserOpcode.StoreSlotR) == 1, disasmFunc(f);
}

test "a struct with a string part read from a class field into a local and passed by value runs and leaves no string uncounted" {
	const vm = execModule(compiled(COUNTED), runtimeHostRoutines(), false);
	assert vm.error == "" && vm.output.trim() == "20 10 6 8 pp6", `${vm.error}\n${vm.output}`;
}
