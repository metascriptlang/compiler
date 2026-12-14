import { compileRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule, RaiserFunction } from "../../raiser/module";
import { RaiserOpcode } from "../../raiser/bytecode";
import { disasmFunc } from "../../raiser/disasm";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const SHAPES = `class Shape {
	area(): float64 { return 0.0; }
}
class Circle extends Shape {
	r: float64;
	constructor(r: float64) { super(); this.r = r; }
	area(): float64 { return this.r * this.r * 3.0; }
}
class Rect extends Shape {
	w: float64;
	h: float64;
	constructor(w: float64, h: float64) { super(); this.w = w; this.h = h; }
	area(): float64 { return this.w * this.h; }
}
class Sq extends Rect {
	constructor(s: float64) { super(s, s); }
	area(): float64 { return this.w * this.w; }
}
`;

const HIERARCHY = SHAPES + `function sum(shapes: Shape[]): float64 {
	let a = 0.0;
	for (const s of shapes) a = a + s.area();
	return a;
}
console.log(sum([new Circle(1.0), new Rect(2.0, 3.0), new Sq(2.0)]));
`;

const SHAPE_ARRAYS = SHAPES + `const shapes: Shape[] = [new Circle(1.0), new Rect(2.0, 3.0), new Sq(2.0)];
`;

const MODULE_SHAPES = SHAPE_ARRAYS + `const maybe: (Shape | null)[] = [new Circle(1.0), null, new Sq(2.0)];
function total(): float64 {
	let a = 0.0;
	for (const s of shapes) a = a + s.area();
	return a;
}
function totalMaybe(): float64 {
	let a = 0.0;
	for (const s of maybe) { if (s != null) a = a + s.area(); }
	return a;
}
console.log(total(), totalMaybe());
`;

function compiled(source: string): RaiserModule {
	const dir = tmpDir() + "/ms-virtualDispatch-" + String(Math.floor(Math.random() * 1000000000));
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

test "the dispatcher tests each override once and forwards the receiver without a checked conversion" {
	const mod = compiled(HIERARCHY);
	const f = named(mod, "msDisp_Shape_area");
	assert count(f, RaiserOpcode.InstanceOf) == 0 && count(f, RaiserOpcode.BrNotInstance) == 3, disasmFunc(f);
	assert count(f, RaiserOpcode.ObjConv) == 0, disasmFunc(f);
	assert count(f, RaiserOpcode.CallDirect) == 4 && count(f, RaiserOpcode.Call) == 0, disasmFunc(f);
}

test "the loop calls the dispatcher directly and tests no class itself" {
	const mod = compiled(HIERARCHY);
	const f = named(mod, "sum");
	assert count(f, RaiserOpcode.CallDirect) == 1 && count(f, RaiserOpcode.InstanceOf) == 0, disasmFunc(f);
}

const CONDITIONS = `class Animal {}
class Dog extends Animal {}
class Cat extends Animal {}
function onClass(a: Animal): int32 { if (a instanceof Dog) return 1; return 0; }
function onNullable(a: Animal | null): int32 { if (a instanceof Dog) return 1; return 0; }
function onUnion(a: Dog | Cat): int32 { if (a instanceof Dog) return 1; return 2; }
function onUnknown(a: unknown): int32 { if (a instanceof Dog) return 1; return 0; }
function asValue(a: Animal): boolean { return a instanceof Dog; }
console.log(onClass(new Dog()), onNullable(null), onUnion(new Cat()), onUnknown(new Cat()), asValue(new Cat()));
`;

test "an instanceof condition on a class-typed operand is one fused branch and an operand of another class keeps the test and the branch" {
	const mod = compiled(CONDITIONS);
	for (const name of ["onClass", "onNullable", "onUnion"]) {
		const f = named(mod, name);
		assert count(f, RaiserOpcode.BrNotInstance) == 1 && count(f, RaiserOpcode.InstanceOf) == 0, disasmFunc(f);
	}
	const dyn = named(mod, "onUnknown");
	assert count(dyn, RaiserOpcode.BrNotInstance) == 0 && count(dyn, RaiserOpcode.InstanceOf) == 1, disasmFunc(dyn);
	const value = named(mod, "asValue");
	assert count(value, RaiserOpcode.BrNotInstance) == 0 && count(value, RaiserOpcode.InstanceOf) == 1, disasmFunc(value);
}

function lendsItsElement(f: RaiserFunction): boolean {
	return count(f, RaiserOpcode.RcInc) == 0 && count(f, RaiserOpcode.RcDec) == 0 && count(f, RaiserOpcode.Try) == 0;
}

test "a for-of over a module-level array of classes lends each element to a call of an overridden method" {
	const f = named(compiled(MODULE_SHAPES), "total");
	assert lendsItsElement(f), disasmFunc(f);
	assert count(f, RaiserOpcode.CallDirect) == 1, disasmFunc(f);
}

test "a for-of over a module-level array of nullable classes lends each element" {
	const f = named(compiled(MODULE_SHAPES), "totalMaybe");
	assert lendsItsElement(f), disasmFunc(f);
}
