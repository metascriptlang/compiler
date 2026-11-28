import { compileToC, compileProjectToC, MapEntry } from "../helpers";

const LIB_PATH = "test/inlineFunctions/lib.ms";
const OTHER_PATH = "test/inlineFunctions/other.ms";
const MAIN_PATH = "test/inlineFunctions/main.ms";

const LIB = `export struct Span2 {
	low: int32;
	high: int32;
}

@inline
export function twice(n: int32): int32 {
	return n * 2;
}

export function plain(n: int32): int32 {
	return n + 7;
}

@inline
export function \`+\`(this a: Span2, b: Span2): Span2 {
	return { low: a.low + b.low, high: a.high + b.high };
}

@inline
export function width(this s: Span2): int32 {
	return s.high - s.low;
}

export class Box {
	n: int32;

	@inline
	constructor(n: int32) {
		this.n = n;
	}

	@inline
	static of(n: int32): Box {
		return new Box(n * 2);
	}
}

@inline
export function made(this typeof Box, n: int32): Box {
	return new Box(n + 3);
}

export class Cell<T> {
	v: T;

	@inline
	constructor(v: T) {
		this.v = v;
	}
}

export class IntCell extends Cell<int32> {
	@inline
	constructor(n: int32) {
		super(n + 1);
	}
}
`;

const OTHER = `import { twice, Span2, width, Box } from "./lib";

export function fromOther(n: int32): int32 {
	const s: Span2 = { low: n, high: twice(n) };
	return s.width() + new Box(n).n;
}
`;

const MAIN = `import { twice, plain, Span2, width, Box, made, Cell, IntCell } from "./lib";
import { fromOther } from "./other";

const n: int32 = 20;
const a: Span2 = { low: 1, high: 5 };
const b: Span2 = { low: 2, high: 9 };
console.log(twice(n), plain(n), (a + b).width(), fromOther(n), Box.of(n).n, Box.made(n).n, new Cell<string>("c").v, new IntCell(n).v);
`;

function emitted(): string {
	const entries: MapEntry[] = [
		{ entryPath: LIB_PATH, entrySource: LIB },
		{ entryPath: OTHER_PATH, entrySource: OTHER },
		{ entryPath: MAIN_PATH, entrySource: MAIN },
	];
	return compileProjectToC(entries, MAIN_PATH);
}

function moduleC(cCode: string, stem: string): string {
	const units = cCode.split("#include <stdint.h>\n");
	for (const unit of units) {
		if (unit.contains(`Z${stem}Oms__Init000(void) {`)) return unit;
	}
	return "";
}

function defines(unit: string, routine: string): boolean {
	const lines = unit.split("\n");
	for (const line of lines) {
		if (line.contains(routine + "__") && line.endsWith(") {")) return true;
	}
	return false;
}

function definesStaticInline(unit: string, routine: string): boolean {
	const lines = unit.split("\n");
	for (const line of lines) {
		if (line.startsWith("static inline ") && line.contains(routine + "__") && line.endsWith(") {")) return true;
	}
	return false;
}

test "an @inline function is defined static inline in every module that calls it" {
	const cCode = emitted();
	assert !cCode.startsWith("ERROR"), cCode;
	const main = moduleC(cCode, "main");
	const other = moduleC(cCode, "other");
	assert main != "" && other != "";
	assert definesStaticInline(main, "twice");
	assert definesStaticInline(other, "twice");
	assert definesStaticInline(main, "plus");
	assert definesStaticInline(main, "width");
	assert definesStaticInline(other, "width");
}

function definesStaticInlineInit(unit: string, cls: string): boolean {
	const lines = unit.split("\n");
	for (const line of lines) {
		if (line.startsWith("static inline void " + cls + "__") && line.contains("_init(") && line.endsWith(") {")) return true;
	}
	return false;
}

test "an @inline constructor and static method are defined static inline in every module that calls them" {
	const cCode = emitted();
	assert !cCode.startsWith("ERROR"), cCode;
	const main = moduleC(cCode, "main");
	const other = moduleC(cCode, "other");
	assert definesStaticInlineInit(main, "Box");
	assert definesStaticInlineInit(other, "Box");
	assert definesStaticInline(main, "Box_of");
	assert !definesStaticInline(other, "Box_of");
}

test "an @inline static extension is defined static inline in the module that calls it" {
	const cCode = emitted();
	assert !cCode.startsWith("ERROR"), cCode;
	assert definesStaticInline(moduleC(cCode, "main"), "made");
}

function definesStaticInlineGenericInit(unit: string, cls: string): boolean {
	const lines = unit.split("\n");
	for (const line of lines) {
		if (line.startsWith("static inline void " + cls + "_") && line.contains("_init(") && line.endsWith(") {")) return true;
	}
	return false;
}

test "an @inline constructor of a generic class is defined static inline in the module that builds an instance, and through super" {
	const cCode = emitted();
	assert !cCode.startsWith("ERROR"), cCode;
	const main = moduleC(cCode, "main");
	assert definesStaticInlineGenericInit(main, "Cell"), main;
	assert definesStaticInlineInit(main, "IntCell");
}

test "a module that declares an @inline function but never calls it has no copy" {
	const lib = moduleC(emitted(), "lib");
	assert lib != "";
	assert !defines(lib, "twice");
	assert !defines(lib, "width");
	assert !defines(lib, "Box_of");
	assert !definesStaticInlineInit(lib, "Box");
	assert defines(lib, "plain");
}

test "a plain function stays one definition in its own module" {
	const main = moduleC(emitted(), "main");
	assert !defines(main, "plain");
}

const METHOD_LIB_PATH = "test/inlineMethods/lib.ms";
const METHOD_OTHER_PATH = "test/inlineMethods/other.ms";
const METHOD_MAIN_PATH = "test/inlineMethods/main.ms";

const METHOD_LIB = `export class Meter {
	n: int32 = 0;

	@inline
	add(k: int32): int32 {
		this.n = this.n + k;
		return this.n;
	}

	@inline
	get doubled(): int32 {
		return this.n * 2;
	}

	@inline
	set reading(v: int32) {
		this.n = v;
	}

	@noinline
	cold(): int32 {
		return this.n - 1;
	}
}

export class Slot<T> {
	held: T;

	constructor(held: T) {
		this.held = held;
	}

	@inline
	value(): T {
		return this.held;
	}
}

export class Shape {
	side: int32 = 2;

	@inline
	area(): int32 {
		return this.side * this.side;
	}
}

export class Square extends Shape {
	@inline
	area(): int32 {
		return super.area() + 1;
	}
}
`;

const METHOD_OTHER = `import { Meter, Square } from "./lib";

export function fromOther(m: Meter): int32 {
	m.reading = m.add(1);
	return m.doubled + new Square().area();
}
`;

const METHOD_MAIN = `import { Meter, Slot, Shape, Square } from "./lib";
import { fromOther } from "./other";

function areaOf(s: Shape): int32 {
	return s.area();
}

const m = new Meter();
m.reading = 4;
console.log(m.add(2), m.doubled, m.cold(), fromOther(m), new Slot<string>("s").value(), areaOf(new Shape()), areaOf(new Square()));
`;

function emittedMethods(): string {
	const entries: MapEntry[] = [
		{ entryPath: METHOD_LIB_PATH, entrySource: METHOD_LIB },
		{ entryPath: METHOD_OTHER_PATH, entrySource: METHOD_OTHER },
		{ entryPath: METHOD_MAIN_PATH, entrySource: METHOD_MAIN },
	];
	return compileProjectToC(entries, METHOD_MAIN_PATH);
}

function definitionLine(unit: string, routine: string): string {
	for (const line of unit.split("\n")) {
		if (line.contains(routine) && line.endsWith(") {")) return line;
	}
	return "";
}

test "an @inline instance method, getter and setter are defined static inline in every module that calls them" {
	const cCode = emittedMethods();
	assert !cCode.startsWith("ERROR"), cCode;
	const main = moduleC(cCode, "main");
	const other = moduleC(cCode, "other");
	assert main != "" && other != "";
	for (const routine of ["Meter_add", "Meter_get_doubled", "Meter_set_reading"]) {
		assert definesStaticInline(main, routine), routine;
		assert definesStaticInline(other, routine), routine;
		assert !defines(moduleC(cCode, "lib"), routine), routine;
	}
	assert definitionLine(main, "Slot_value_").startsWith("static inline "), main;
}

test "an @noinline instance method keeps one out-of-line definition with the attribute" {
	const cCode = emittedMethods();
	assert !cCode.startsWith("ERROR"), cCode;
	assert definitionLine(moduleC(cCode, "lib"), "Meter_cold__").startsWith("__attribute__((noinline)) "), moduleC(cCode, "lib");
	assert !defines(moduleC(cCode, "main"), "Meter_cold");
}

const SHAPES = `class Shape {
	side: int32 = 2;
	BASE_AREA
	BASE_NAME
}
class Square extends Shape {
	OVER_AREA
	OVER_NAME
}
function show(s: Shape): string { return \`\${s.name} \${s.area()}\`; }
console.log(show(new Square()));
`;

function shapes(baseArea: string, overArea: string, baseName: string, overName: string): string {
	return refusal(SHAPES.replace("BASE_AREA", baseArea + "area(): int32 { return this.side * this.side; }")
		.replace("OVER_AREA", overArea + "area(): int32 { return this.side * 10; }")
		.replace("BASE_NAME", baseName + "get name(): string { return \"shape\"; }")
		.replace("OVER_NAME", overName + "get name(): string { return \"square\"; }"));
}

test "an @inline method an override reaches compiles in every combination of marks" {
	assert shapes("", "", "", "") == "";
	assert shapes("@inline ", "@inline ", "@inline ", "@inline ") == "";
	assert shapes("@inline ", "", "", "@inline ") == "";
	assert shapes("", "@inline ", "@inline ", "") == "";
	assert shapes("@noinline ", "@inline ", "", "@noinline ") == "";
}

test "a call through the base of an overridden @inline method goes to an ordinary dispatcher that calls each body's copy" {
	const cCode = emittedMethods();
	assert !cCode.startsWith("ERROR"), cCode;
	const main = moduleC(cCode, "main");
	assert definesStaticInline(main, "Shape_area"), main;
	assert definesStaticInline(main, "Square_area"), main;
	const dispatcher = definitionLine(main, "msDisp_Shape_area");
	assert dispatcher != "" && !dispatcher.startsWith("static inline "), main;
	const other = moduleC(cCode, "other");
	assert definesStaticInline(other, "Square_area"), other;
	assert definesStaticInline(other, "Shape_area"), other;
	assert definitionLine(other, "msDisp_Shape_area") == "", other;
}

function refusal(source: string): string {
	const c = compileToC(source);
	return c.ok ? "" : c.error;
}

const ADD_ONE = `@inline
function addOne(n: int32): int32 {
	return n + 1;
}
`;

test "@inline is refused on anything but a module-level function" {
	const rows = [
		`function outer(k: int32): int32 {\n\t@inline\n\tfunction inner(n: int32): int32 { return n + k; }\n\treturn inner(3);\n}\nconsole.log(outer(4));\n`,
		`@inline\nconst k: int32 = 4;\nconsole.log(k);\n`,
	];
	for (const row of rows) assert refusal(row).contains("@inline applies to a module-level function"), row;
}

test "@inline on a class member takes a method, an accessor or the constructor implementation" {
	assert refusal(`class G<T> {\n\tv: T;\n\t@inline\n\tconstructor(v: T) { this.v = v; }\n}\nconsole.log(new G<int32>(4).v);\n`) == "";
	assert refusal(`class S {\n\tv: number = 0;\n\t@inline\n\tconstructor(v: number);\n\tconstructor(v: number | string) { this.v = 1; }\n}\nconsole.log(new S(4).v);\n`).contains("@inline goes on the constructor implementation");
	assert refusal(`class K {\n\t@inline\n\tstatic f(n: int32): int32 { return n + 1; }\n}\nconsole.log(K.f(4));\n`) == "";
	assert refusal(`class A {\n\t@inline\n\tm(n: int32): int32 { return n + 1; }\n}\nconsole.log(new A().m(4));\n`) == "";
	assert refusal(`class A {\n\tn: int32 = 1;\n\t@inline\n\tget v(): int32 { return this.n; }\n\t@inline\n\tset v(x: int32) { this.n = x; }\n}\nconst a = new A();\na.v = 3;\nconsole.log(a.v);\n`) == "";
	assert refusal(`class O {\n\t@inline\n\tm(x: int32): int32;\n\tm(x: int32 | string): int32 { return 1; }\n}\nconsole.log(new O().m(2));\n`).contains("@inline goes on the method implementation");
	assert refusal(`abstract class B {\n\t@inline\n\tabstract m(): int32;\n}\nclass C extends B {\n\tm(): int32 { return 1; }\n}\nconsole.log(new C().m());\n`).contains("@inline needs a function with a body");
	assert refusal(`class G {\n\t@inline\n\tpick<T>(v: T): T { return v; }\n}\nconsole.log(new G().pick<int32>(4));\n`).contains("@inline on a generic method is not supported");
	assert refusal(`actor Counter {\n\tn: int32 = 0;\n\t@inline\n\tbump(): int32 { this.n += 1; return this.n; }\n}\nconsole.log(1);\n`).contains("@inline applies to a module-level function, or a method, accessor or constructor of a class");
	assert refusal(`class A {\n\t@inline @noinline\n\tget v(): int32 { return 1; }\n}\nconsole.log(new A().v);\n`).contains("'get v' cannot be both @inline and @noinline");
}

test "@inline needs a body, takes no arguments and exports no C symbol" {
	assert refusal(`@inline\nextern function abs(n: int32): int32 from "abs";\nconsole.log(abs(-4));\n`).contains("@inline needs a function with a body");
	assert refusal(`@inline("always")\nfunction f(n: int32): int32 { return n + 1; }\nconsole.log(f(4));\n`).contains("@inline takes no arguments");
	assert refusal(`@inline @exportName("ex_c")\nexport function ex(n: int32): int32 { return n + 1; }\nconsole.log(ex(4));\n`).contains("no single C symbol to export");
}

test "an @inline function does not convert to a function value" {
	const rows = [
		`function apply(f: (n: int32) => int32, x: int32): int32 { return f(x); }\nconsole.log(apply(addOne, 3));\n`,
		`const h = addOne;\nconsole.log(h(1));\n`,
		`function pick(f: ((n: int32) => int32) | null): int32 { return f !== null ? f(2) : 0; }\nconsole.log(pick(addOne));\n`,
		`const fs: ((n: int32) => int32)[] = [addOne];\nconsole.log(fs[0](3));\n`,
	];
	for (const row of rows) assert refusal(ADD_ONE + row).contains("@inline function"), row;
	assert refusal(ADD_ONE + `function apply(f: (n: int32) => int32, x: int32): int32 { return f(x); }\nconsole.log(apply((n: int32): int32 => addOne(n), 3));\n`) == "";
}

test "an @inline function cannot own a static slot" {
	const source = `@inline\nfunction once(): int32 {\n\tstatic const t: int32 = 4;\n\treturn t;\n}\nconsole.log(once());\n`;
	assert refusal(source).contains("cannot own a 'static' slot");
}
