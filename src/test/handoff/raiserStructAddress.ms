import { compileRaiser } from "../../compiler/compile";
import { setRecoverableBuild, BUILD_STOPPED } from "../../compiler/io";
import { ModuleError } from "../../module/graph";
import { CliOptions, newCliOptions } from "../../compiler/options";
import { RaiserModule, RaiserFunction } from "../../raiser/module";
import { RaiserOpcode } from "../../raiser/bytecode";
import { disasmFunc } from "../../raiser/disasm";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const CALLS = `struct Pt { x: int32; y: int32; }
class Holder { p: Pt = { x: 0, y: 0 }; }
function bump(ref p: Pt): void {
	p.x += 1;
	p.y = p.x + 2;
}
function viaLocal(): int32 {
	let a: Pt = { x: 1, y: 2 };
	bump(a);
	bump(a);
	return a.x + a.y;
}
function viaCell(): int32 {
	const h = new Holder();
	bump(h.p);
	return h.p.x + h.p.y;
}
console.log(viaLocal() + viaCell());
`;

const POINTERS = `struct Pt { x: int32; y: int32; }
function setX(p: Ptr<Pt>, v: int32): int32 {
	p[].x = v;
	return p[].y;
}
function viaLocal(): int32 {
	let a: Pt = { x: 1, y: 2 };
	const p = a as Ptr<Pt>;
	return setX(p, 5) + a.x;
}
console.log(viaLocal());
`;

const COUNTED_PTR = `struct Tag { name: string; n: int64; }
function setName(p: Ptr<Tag>, v: string): int64 {
	p[].name = v;
	return p[].n;
}
function viaLocal(): int64 {
	let t: Tag = { name: "a", n: 4 };
	const p = t as Ptr<Tag>;
	return setName(p, "b") + t.n;
}
function viaVoid(): int64 {
	let t: Tag = { name: "a", n: 4 };
	const raw = t as Ptr<void>;
	const q = raw as Ptr<Tag>;
	q[].name = "c";
	return t.name.length;
}
console.log(viaLocal(), viaVoid());
`;

const NESTED = `struct Pt { x: int32; y: int32; }
struct Pair { a: Pt; label: string; }
function peek(p: Ptr<void>): boolean { return p == null; }
function viaNested(): boolean {
	let pr: Pair = { a: { x: 1, y: 2 }, label: "p" };
	return peek(pr as Ptr<void>);
}
console.log(viaNested());
`;

const NESTED_REF = `struct Pt { x: int32; y: int32; }
struct Pair { a: Pt; b: Pt; n: int32; }
function grow(ref p: Pair): void {
	p.a.x += 1;
	p.b.y = p.a.x * 2;
}
function viaLocal(): int32 {
	let l: Pair = { a: { x: 1, y: 2 }, b: { x: 3, y: 4 }, n: 0 };
	grow(l);
	return l.a.x + l.b.y;
}
console.log(viaLocal());
`;

const VOIDS = `struct Pt { x: int32; y: int32; }
function viaVoid(): int32 {
	let a: Pt = { x: 1, y: 2 };
	const raw = a as Ptr<void>;
	const p = raw as Ptr<Pt>;
	p[].x = 5;
	return a.x;
}
console.log(viaVoid());
`;

const COUNTED_CALLS = `struct Tag { name: string; n: int64; }
function bump(ref t: Tag): void {
	t.n += 1;
	t.name = t.name + "!";
}
function size(ref t: Tag): int64 { return t.name.length + t.n; }
function rename(out t: Tag): void { t = { name: "new", n: 7 }; }
function viaLocal(): int64 {
	let t: Tag = { name: "ab", n: 1 };
	bump(t);
	rename(t);
	return size(t);
}
console.log(viaLocal());
`;

const COUNTED_FIELD = `struct Tag { name: string; n: int64; }
class Holder { t: Tag = { name: "a", n: 0 }; }
function bump(ref t: Tag): void { t.n += 1; }
function viaCell(): int64 {
	const h = new Holder();
	bump(h.t);
	return h.t.n;
}
console.log(viaCell());
`;

const COUNTED_PART = `struct Tag { name: string; n: int64; }
class Holder { t: Tag = { name: "a", n: 0 }; }
function grow(ref s: string): void { s = s + s; }
function viaParam(ref t: Tag): void { grow(t.name); }
function viaCell(): string {
	const h = new Holder();
	grow(h.t.name);
	viaParam(h.t);
	return h.t.name;
}
console.log(viaCell());
`;

function compiled(source: string, opts: CliOptions = newCliOptions()): RaiserModule {
	const dir = tmpDir() + "/ms-structAddress-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	try {
		const file = dir + "/main.ms";
		if (!writeFile(file, source).ok) throw new Error(`cannot write ${file}`);
		return compileRaiser(file, opts);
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

test "a scalar struct local passed by ref stays a frame block whose address the caller forms" {
	const mod = compiled(CALLS);
	const f = named(mod, "viaLocal");
	assert count(f, RaiserOpcode.NewObject) == 0, disasmFunc(f);
	assert count(f, RaiserOpcode.AddrSlot) == 2, disasmFunc(f);
	assert count(f, RaiserOpcode.AddrCell) == 0, disasmFunc(f);
}

test "a ref parameter of a scalar struct is read and written at its address with typed loads and stores" {
	const mod = compiled(CALLS);
	const f = named(mod, "bump");
	assert count(f, RaiserOpcode.LoadAt) >= 1 && count(f, RaiserOpcode.StoreAt) == 2, disasmFunc(f);
	assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.LoadSlot) == 0 && count(f, RaiserOpcode.StoreSlot) == 0, disasmFunc(f);
}

test "a scalar struct held in a cell passes the address of the cell's memory" {
	const mod = compiled(CALLS);
	const f = named(mod, "viaCell");
	assert count(f, RaiserOpcode.AddrCell) == 1 && count(f, RaiserOpcode.AddrSlot) == 0 && count(f, RaiserOpcode.NewObject) == 0, disasmFunc(f);
}

test "a Ptr of a scalar struct local is the address of its frame block, with no cell" {
	const mod = compiled(POINTERS);
	const f = named(mod, "viaLocal");
	assert count(f, RaiserOpcode.NewObject) == 0, disasmFunc(f);
	assert count(f, RaiserOpcode.AddrSlot) == 1 && count(f, RaiserOpcode.AddrCell) == 0, disasmFunc(f);
}

test "a callee taking a Ptr of a scalar struct reads and writes it with typed loads and stores" {
	const mod = compiled(POINTERS);
	const f = named(mod, "setX");
	assert count(f, RaiserOpcode.StoreAt) == 1 && count(f, RaiserOpcode.LoadAt) == 1, disasmFunc(f);
	assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.LoadSlot) == 0 && count(f, RaiserOpcode.StoreSlot) == 0 && count(f, RaiserOpcode.LoadDeref) == 0, disasmFunc(f);
}

test "a Ptr of a scalar struct local cast to Ptr<void> and back keeps the frame block's address and makes no copy" {
	const mod = compiled(VOIDS);
	const f = named(mod, "viaVoid");
	assert count(f, RaiserOpcode.NewObject) == 0, disasmFunc(f);
	assert count(f, RaiserOpcode.AddrSlot) == 1 && count(f, RaiserOpcode.AddrCell) == 1, disasmFunc(f);
}

test "a nested scalar struct local passed by ref stays a frame block whose address the caller forms" {
	const mod = compiled(NESTED_REF);
	const f = named(mod, "viaLocal");
	assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.AddrSlot) == 1 && count(f, RaiserOpcode.AddrCell) == 0, disasmFunc(f);
}

test "a ref parameter of a nested scalar struct reaches a nested part at its summed offset with typed loads and stores" {
	const mod = compiled(NESTED_REF);
	const f = named(mod, "grow");
	assert count(f, RaiserOpcode.LoadAt) >= 2 && count(f, RaiserOpcode.StoreAt) == 2, disasmFunc(f);
	assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.LoadSlot) == 0 && count(f, RaiserOpcode.StoreSlot) == 0, disasmFunc(f);
}

test "a local struct with a string passed by ref and out stays a frame block whose address the caller forms" {
	const mod = compiled(COUNTED_CALLS);
	const f = named(mod, "viaLocal");
	assert count(f, RaiserOpcode.NewObject) == 0, disasmFunc(f);
	assert count(f, RaiserOpcode.AddrSlot) == 3 && count(f, RaiserOpcode.AddrCell) == 0, disasmFunc(f);
}

test "a ref parameter of a struct with a string reads and writes its parts at its address, and a whole write counts through it" {
	const mod = compiled(COUNTED_CALLS);
	const f = named(mod, "bump");
	assert count(f, RaiserOpcode.LoadAt) >= 2 && count(f, RaiserOpcode.StoreAt) == 2, disasmFunc(f);
	assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.LoadSlot) == 0 && count(f, RaiserOpcode.StoreSlot) == 0, disasmFunc(f);
	const g = named(mod, "rename");
	assert count(g, RaiserOpcode.StoreAt) == 2 && count(g, RaiserOpcode.RcDec) >= 1, disasmFunc(g);
	assert count(g, RaiserOpcode.StoreSlot) == 0, disasmFunc(g);
}

test "a struct with a string held in a cell passes the address of the cell's memory, with no copy" {
	const mod = compiled(COUNTED_FIELD);
	const f = named(mod, "viaCell");
	assert count(f, RaiserOpcode.AddrCell) == 1 && count(f, RaiserOpcode.AddrSlot) == 0 && count(f, RaiserOpcode.NewObject) == 0, disasmFunc(f);
}

test "the string part of a struct held by its address is passed on as a typed address, with no cell" {
	const mod = compiled(COUNTED_PART);
	const f = named(mod, "viaParam");
	assert count(f, RaiserOpcode.Box) == 1 && count(f, RaiserOpcode.AddrField) == 0 && count(f, RaiserOpcode.NewObject) == 0, disasmFunc(f);
	const g = named(mod, "viaCell");
	assert count(g, RaiserOpcode.Box) == 1 && count(g, RaiserOpcode.AddrField) == 0, disasmFunc(g);
}

test "a Ptr of a struct with a string is the address of its frame block, read and written with typed loads and stores" {
	const mod = compiled(COUNTED_PTR);
	const f = named(mod, "viaLocal");
	assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.AddrSlot) == 1 && count(f, RaiserOpcode.AddrCell) == 0, disasmFunc(f);
	const g = named(mod, "setName");
	assert count(g, RaiserOpcode.StoreAt) == 1 && count(g, RaiserOpcode.LoadAt) >= 1 && count(g, RaiserOpcode.LoadSlot) == 0 && count(g, RaiserOpcode.LoadDeref) == 0, disasmFunc(g);
	const v = named(mod, "viaVoid");
	assert count(v, RaiserOpcode.NewObject) == 0 && count(v, RaiserOpcode.AddrSlot) == 1, disasmFunc(v);
}

function refusedWith(source: string): string {
	const refusals: string[] = [];
	const opts = newCliOptions();
	opts.structuredErrorHook = (path: string, e: ModuleError): void => { refusals.push(e.message); };
	setRecoverableBuild(true);
	try {
		compiled(source, opts);
		return "compiled";
	} catch (e) {
		if (e.message != BUILD_STOPPED) throw e;
		return refusals.join("; ");
	} finally {
		setRecoverableBuild(false);
	}
}

test "a struct that is not a struct of scalars cast to Ptr<void> stops the build, as it has no address and a copy would not alias" {
	const refused = refusedWith(NESTED);
	assert refused.includes("cannot convert Pair to Ptr<void> on the Raiser VM: only a struct of scalars has an address to give a Ptr<void>"), refused;
}
