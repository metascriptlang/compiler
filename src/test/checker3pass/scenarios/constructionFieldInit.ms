import { checkOnly } from "../helpers";

const LITERAL = "must be initialized";
const NEW_LEAVES = "without a value: the class has no constructor";

const SRC_LITERAL_REFUSED = `
class Item { v: int32 = 7; }
struct Holds { xs: int32[]; }
class Bag<T> {
	n: int32;
	items: T[];
	r: Item;
	m: Map<string, int32>;
	f: () => int32;
	h: Holds;
	init: int32[] = [];
}
interface Shape { name: string; points: int32[]; }
const b: Bag<string> = { n: 1 };
const s: Shape = { name: "s" };
const h: Holds = {};
`;

const SRC_LITERAL_ACCEPTED = `
class Item { v: int32 = 7; }
struct P { x: int32; y: float64; }
type Sink = (text: string) => void;
class Bag {
	n: int32;
	p: P;
	text: string;
	opt?: int32[];
	maybe: Item | null;
	cb: Sink | null;
	items: int32[];
}
const b: Bag = { n: 1, items: [] };
const c: Bag = { items: [2], opt: [1], maybe: new Item() };
`;

const SRC_NEW_REFUSED = `
class Item { v: int32 = 7; }
class Rec { n: int32; items: int32[]; init: int32[] = []; }
class Child extends Rec { more: Item; }
class Gen<T> { xs: T[]; }
const a = new Rec();
const b = new Child();
const c = new Gen<string>();
`;

const SRC_NEW_ACCEPTED = `
class Item { v: int32 = 7; }
class Init { n: int32; items: int32[] = []; r: Item = new Item(); f: () => int32 = (): int32 => 1; opt?: Item; }
class Built { items: int32[]; constructor() { this.items = []; } }
class FromBuilt extends Built { n: int32; }
const a = new Init();
const b = new Built();
const c = new FromBuilt();
`;

function hasLine(errors: string[], part: string, tail: string): boolean {
	for (const e of errors) if (e.contains(part) && e.contains(tail)) return true;
	return false;
}

test "an object literal that omits a field whose type has no default value is refused" {
	const errors = checkOnly(SRC_LITERAL_REFUSED).errors;
	for (const name of ["items", "r", "m", "f", "h", "points", "xs"]) {
		assert hasLine(errors, `field '${name}'`, LITERAL), `'${name}' must be refused: ` + errors.join("\n");
	}
	assert !hasLine(errors, "field 'n'", LITERAL), errors.join("\n");
	assert !hasLine(errors, "field 'init'", LITERAL), "the literal takes the initializer of 'init': " + errors.join("\n");
}

test "value, optional and nullable fields may be omitted from an object literal" {
	const errors = checkOnly(SRC_LITERAL_ACCEPTED).errors;
	assert errors.length == 0, errors.join("\n");
}

test "an object literal cannot run an initializer that reads this" {
	const src = `
class T { a: int32 = 1; b: int32 = this.a + 1; }
const t: T = { a: 5 };
const u: T = { a: 5, b: 2 };
`;
	const errors = checkOnly(src).errors;
	assert hasLine(errors, "field 'b' of 'T' has an initializer that reads 'this'", "give 'b' a value in the literal"), errors.join("\n");
	let refusals = 0;
	for (const e of errors) if (e.contains("reads 'this'")) refusals += 1;
	assert refusals == 1, errors.join("\n");
}

test "new of a class without a constructor is refused when a field has no default value and no initializer" {
	const errors = checkOnly(SRC_NEW_REFUSED).errors;
	assert hasLine(errors, "'new Rec()' leaves 'items' without", NEW_LEAVES), errors.join("\n");
	assert hasLine(errors, "'new Child()' leaves 'items', 'more' without", NEW_LEAVES), errors.join("\n");
	assert hasLine(errors, "'new Gen()' leaves 'xs' without", NEW_LEAVES), errors.join("\n");
	assert !hasLine(errors, "'init'", NEW_LEAVES), errors.join("\n");
}

test "new of a struct is refused when it leaves out a field whose type has no default value" {
	const src = `
struct Holds { tag: string; xs: int32[]; }
struct Box<T> { v: T; items: T[]; }
const a = new Holds();
const b = new Holds("t");
const c = new Box<int32>(1);
const d = new Holds("t", [1]);
`;
	const errors = checkOnly(src).errors;
	let refusals = 0;
	for (const e of errors) if (e.contains("field 'xs'") && e.contains(LITERAL)) refusals += 1;
	assert refusals == 2, errors.join("\n");
	assert hasLine(errors, "field 'items'", LITERAL), errors.join("\n");
	assert errors.length == 3, errors.join("\n");
}

test "new is accepted when every such field has an initializer or a constructor assigns it" {
	const errors = checkOnly(SRC_NEW_ACCEPTED).errors;
	assert errors.length == 0, errors.join("\n");
}

test "a nullable function has a default value: null" {
	const src = `
type Sink = (text: string) => void;
interface Ctx { n: int32; a: Sink | null; b: ((t: string) => void) | null; }
const x: Ctx = { n: 1 };
function g(c: boolean): int32 {
	let f: (() => int32) | null;
	if (c) f = (): int32 => 1;
	return f == null ? 0 : 2;
}
`;
	const errors = checkOnly(src).errors;
	assert errors.length == 0, errors.join("\n");
}

const SRC_ALIAS_REFUSED = `
interface Store { serial: int32; }
type Getter<T> = () => T;
type D<T> = distinct (() => T);
type DPlain = distinct (() => string);
type Handle = distinct Store;
interface Owner { store: Store; count: int32; }
interface ViaGeneric { label: string; suffix: Getter<string>; }
interface ViaDistinct { label: string; suffix: D<string>; }
interface ViaPlain { label: string; suffix: DPlain; }
interface ViaHandle { label: string; h: Handle; }
interface Outer { inner: Owner; }
const a: Owner = { count: 1 };
const b: ViaGeneric = { label: "a" };
const c: ViaDistinct = { label: "a" };
const d: ViaPlain = { label: "a" };
const e: ViaHandle = { label: "a" };
const f: Outer = { inner: { count: 1 } };
`;

const SRC_ALIAS_ACCEPTED = `
interface Store { serial: int32; }
type Getter<T> = () => T;
type D<T> = distinct (() => T);
type Id = distinct int32;
class Fresh { v: int32 = 1; }
interface Owner { store: Store; count: int32; name: string; id: Id; }
interface Loose { store?: Store; other: Store | null; get?: Getter<string>; dist: D<string> | null; }
class Holder { fresh: Fresh = new Fresh(); count: int32; }
const s: Store = { serial: 1 };
const a: Owner = { store: s, count: 1 };
const b: Loose = {};
const h: Holder = { count: 1 };
const g: Getter<string> = (): string => "x";
const d: D<string> = g as D<string>;
const c: Loose = { dist: d, get: g };
`;

test "an omitted interface field is refused, and so is a function behind a generic alias or distinct" {
	const errors = checkOnly(SRC_ALIAS_REFUSED).errors;
	assert hasLine(errors, "field 'store'", LITERAL), errors.join("\n");
	for (const shown of ["Getter<string>", "D<string>", "DPlain", "Handle"]) {
		assert hasLine(errors, `type '${shown}' has no default value`, LITERAL), `'${shown}' must be refused: ` + errors.join("\n");
	}
	assert !hasLine(errors, "field 'label'", LITERAL), errors.join("\n");
}

test "given, optional and nullable interface and function fields, and a distinct value field, are accepted" {
	const errors = checkOnly(SRC_ALIAS_ACCEPTED).errors;
	assert errors.length == 0, errors.join("\n");
}

const SRC_LITERAL_SET_REFUSED = `
type F = "a" | "b";
type N = 3 | 4;
type Mixed = "Z" | 1;
type Spaced = 1 | "";
struct S { f: F; n: int32; s: string; }
struct T { s: S; }
struct Nums { k: N; one: 7; yes: true; n: int32; }
struct Mixes { m: Mixed; sp: Spaced; n: int32; }
class C { f: F; n: int32 = 0; }
export function make(): S { return { n: 1 }; }
const y: S = { n: 2 };
const t: T = {};
const ns: Nums = { n: 1 };
const ms: Mixes = { n: 1 };
const c = new C();
const lit: C = { n: 1 };
const grown = new Array<S>(2);
const letters = new Array<F>(2);
let v: Vec<S> = [];
v.length = 3;
const sized: F[2] = [];
`;

const SRC_LITERAL_SET_KEPT = `
type F = "a" | "b";
type E = "" | "x";
type Z = 0 | 3;
struct K { e: E; o: F | null; z: Z; no: false; n: int32; }
interface Loose { opt?: F; n: int32; }
const k: K = { n: 1 };
const l: Loose = { n: 1 };
const es = new Array<E>(2);
let ks: Vec<K> = [];
ks.length = 2;
const given: K[] = [];
given.push({ e: "x", o: "a", z: 3, no: false, n: 2 });
`;

test "a field whose literal type or literal union leaves out its zero has no default value" {
	const errors = checkOnly(SRC_LITERAL_SET_REFUSED).errors;
	assert errors.filter((e: string): boolean => e.contains("field 'f'") && e.contains(LITERAL)).length == 3, "both S literals and the class literal: " + errors.join("\n");
	for (const name of ["s", "k", "one", "yes", "m", "sp"]) {
		assert hasLine(errors, `field '${name}'`, LITERAL), `'${name}' must be refused: ` + errors.join("\n");
	}
	assert hasLine(errors, "'new C()' leaves 'f' without", NEW_LEAVES), errors.join("\n");
	assert hasLine(errors, "new Array<S>(count) would fill the array with default values", "type 'S' has no default value"), errors.join("\n");
	assert hasLine(errors, "new Array<F>(count) would fill the array with default values", "has no default value"), errors.join("\n");
	assert hasLine(errors, "'length' cannot be assigned on an array whose elements have no default value", "type 'S' has no default value"), errors.join("\n");
	assert hasLine(errors, "2 of 2 slots are left without a value", "has no default value"), errors.join("\n");
	assert !hasLine(errors, "field 'n'", LITERAL), errors.join("\n");
}

test "a literal union holding its zero, a nullable or optional one, and a false literal keep their default value" {
	const errors = checkOnly(SRC_LITERAL_SET_KEPT).errors;
	assert errors.length == 0, errors.join("\n");
}
