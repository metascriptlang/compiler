// Route 15c: Checker — a bound type param must accept every later argument

import { strictErrorCount, hasError } from "./helpers";
import { compileToC } from "../helpers";

const EQ2 = "function eq2<T>(a: T, b: T): boolean { return a == b; }\n";
const ID2 = "function id2<T>(a: T, b: T): T { return a; }\n";
const TPL_ID2 = "template id2<T>(a: T, b: T): T { return a; }\n";
const TPL_T2 = "template t2<T, U>(a: T, b: U, c: T): T { return a; }\n";
const CLASSES = "class Animal { name: string = \"\"; }\nclass Dog extends Animal { breed: string = \"\"; }\nfunction pair<T>(a: T, b: T): T { return a; }\nconst dog = new Dog();\nconst animal = new Animal();\n";

// ===== Rejected: a later argument contradicts the binding =====

test "second argument contradicting an inferred T is rejected" {
	assert hasError(EQ2 + "const c = eq2(\"s\", 3);", "Argument type mismatch in 'eq2' arg 1: got int32, expected string");
}

test "the diagnostic names the argument that bound T" {
	assert hasError(EQ2 + "const c = eq2(\"s\", 3);", "'T' was bound by argument 0");
}

test "a body without any operator still reports the mismatch" {
	assert hasError(ID2 + "const c = id2(\"s\", 3);", "Argument type mismatch in 'id2' arg 1");
}

test "struct bound first rejects a string second" {
	const src = "struct P { m: int32; }\nfunction pick<T>(a: T, b: T): T { return a; }\nconst p: P = { m: 1 };\nconst c = pick(p, \"s\");";
	assert hasError(src, "Argument type mismatch in 'pick' arg 1: got string, expected P");
}

test "T bound through an array element rejects a bad scalar" {
	const src = "function first<T>(xs: T[], v: T): T { return v; }\nconst a: int32[] = [1, 2];\nconst c = first(a, \"s\");";
	assert hasError(src, "Argument type mismatch in 'first' arg 1: got string, expected int32");
}

test "an int64 argument after an int32 binding is rejected" {
	const src = "function pick<T>(a: T, b: T): T { return a; }\nconst v: int32 = 1;\nconst w: int64 = 5;\nconst c = pick(v, w);";
	assert hasError(src, "Argument type mismatch in 'pick' arg 1: got int64, expected int32");
}

test "the diagnostic names the widest candidate when it comes later" {
	const src = CLASSES + "function pair3<T>(a: T, b: T, c: T): T { return a; }\nconst c = pair3(dog, animal, \"s\");";
	assert hasError(src, "Argument type mismatch in 'pair3' arg 2: got string, expected Animal — 'T' was bound by argument 1");
}

test "sibling classes with no common binding are rejected" {
	const src = CLASSES + "class Cat extends Animal { lives: int32 = 9; }\nconst cat = new Cat();\nconst c = pair(dog, cat);";
	assert hasError(src, "Argument type mismatch in 'pair' arg 1: got Cat, expected Dog");
}

test "an explicit type arg the arguments contradict is still rejected" {
	assert hasError(CLASSES + "const c = pair<Dog>(dog, animal);", "Argument type mismatch in 'pair' arg 1: got Animal, expected Dog");
}

const NULLABLE_BOX = "class Box<T> { value: T; constructor(value: T) { this.value = value; } }\nstruct Ev { url: string; }\nfunction put<T>(box: Box<T>, value: T): void { box.value = value; }\nconst box = new Box<Ev | null>(null);\n";

test "a struct argument after T was bound to the struct or null is accepted" {
	assert strictErrorCount(NULLABLE_BOX + "const ev: Ev = { url: \"/a\" };\nput(box, ev);") == 0;
}

test "a string argument after T was bound to string or null is accepted" {
	const src = "class Box<T> { value: T; constructor(value: T) { this.value = value; } }\nfunction put<T>(box: Box<T>, value: T): void { box.value = value; }\nconst box = new Box<string | null>(null);\nput(box, \"a\");";
	assert strictErrorCount(src) == 0;
}

test "an argument outside a nullable binding is still rejected" {
	assert hasError(NULLABLE_BOX + "put(box, 3);", "Argument type mismatch in 'put' arg 1: got int32, expected Ev | null");
}

test "a function returning X is still refused where T was bound through a function returning X | null" {
	const src = "struct Ev { url: string; }\nfunction f<T>(a: () => T, b: () => T): void {}\nconst x = (): Ev => ({ url: \"a\" });\nconst y = (): Ev | null => null;\nf(x, y);";
	assert strictErrorCount(src) > 0;
}

function errorOnC(source: string): string {
	const c = compileToC(source);
	return c.ok ? "" : c.error;
}

test "an explicit type arg of a static generic is checked against the arguments" {
	const fromOk = errorOnC("const r = Result.ok<string, string>(5);");
	assert fromOk.contains("Argument type mismatch in 'ok' arg 0: got int32, expected string");
	const fromErr = errorOnC("const r = Result.err<string, string>(5);");
	assert fromErr.contains("Argument type mismatch in 'err' arg 0: got int32, expected string");
}

const HOLDER = "class Holder {\n\tkeep<T>(v: T): T { return v; }\n"
	+ "\tstatic skeep<T>(v: T): T { return v; }\n}\n"
	+ "class Box<T> { static make(v: T): T { return v; } }\n"
	+ "const h = new Holder();\n";

test "a method's explicit type argument types its literal argument" {
	const src = HOLDER + "const a = h.keep<int8>(-5);\nconst w: int8 = a;\n"
		+ "const xs = h.keep<number[]>([1, 2]);";
	assert strictErrorCount(src) == 0;
}

test "a static method's explicit type argument types its literal argument" {
	const src = HOLDER + "const a = Holder.skeep<int8>(-5);\nconst w: int8 = a;\n"
		+ "const b = Box.make<int16>(-30000);\nconst v: int16 = b;";
	assert strictErrorCount(src) == 0;
}

test "a builtin static's explicit type argument types its literal argument" {
	const src = "const p = Promise.resolve<float32>(5);\nconst f: float32 = await p;\n"
		+ "const r = Result.ok<number[], string>([1, 2]);";
	assert strictErrorCount(src) == 0;
}

test "a method's explicit type argument still refuses a contradicting typed argument" {
	const src = HOLDER + "const x: int32 = 3;\nconst a = h.keep<int8>(x);";
	assert hasError(src, "Argument type mismatch in 'keep' arg 0: got int32, expected int8");
}

test "a method's explicit type argument refuses a literal it cannot hold" {
	assert hasError(HOLDER + "const a = h.keep<int8>(300);", "cannot convert 300 to int8");
}

// ===== Rejected: the same rule inside template expansion =====

test "template argument contradicting an inferred T is rejected" {
	assert hasError(TPL_ID2 + "const c = id2(\"s\", 3);", "Argument type mismatch in 'id2' arg 1: got int32, expected string");
}

test "template reports the third argument against the first binding" {
	assert hasError(TPL_T2 + "const c = t2(\"s\", 1, 2);", "Argument type mismatch in 't2' arg 2: got int32, expected string");
}

// ===== Accepted =====

test "matching arguments infer T without complaint" {
	assert strictErrorCount(EQ2 + "const c = eq2(\"s\", \"t\");") == 0;
}

test "explicit type args keep working" {
	assert strictErrorCount(EQ2 + "const c = eq2<string>(\"s\", \"t\");") == 0;
}

test "widening int32 into a float64 binding is accepted" {
	const src = "function pick<T>(a: T, b: T): T { return a; }\nconst c = pick(2.5, 1);";
	assert strictErrorCount(src) == 0;
}

test "a subtype argument fits a supertype binding" {
	assert strictErrorCount(CLASSES + "const c = pair(animal, dog);") == 0;
}

test "a base-class argument widens the binding instead of failing" {
	assert strictErrorCount(CLASSES + "const c = pair(dog, animal);") == 0;
}

test "a float64 argument widens an int32 binding" {
	const src = "function pick<T>(a: T, b: T): T { return a; }\nconst c = pick(1, 2.5);";
	assert strictErrorCount(src) == 0;
}

test "the common base is found regardless of argument order" {
	const src = CLASSES + "class Cat extends Animal { lives: int32 = 9; }\nconst cat = new Cat();\nfunction pair3<T>(a: T, b: T, c: T): T { return a; }\n";
	assert strictErrorCount(src + "const c = pair3(dog, cat, animal);") == 0;
	assert strictErrorCount(src + "const c = pair3(dog, animal, cat);") == 0;
	assert strictErrorCount(src + "const c = pair3(animal, dog, cat);") == 0;
}

test "a narrower interface widens a wider structural binding" {
	const src = "interface P { a: int32; }\ninterface PB { a: int32; b: int32; }\nfunction pair<T>(a: T, b: T): T { return a; }\nconst x: PB = { a: 1, b: 2 };\nconst y: P = { a: 3 };\nconst c = pair(x, y);";
	assert strictErrorCount(src) == 0;
}

test "an explicit base type arg is not second-guessed" {
	assert strictErrorCount(CLASSES + "const c = pair<Animal>(dog, animal);") == 0;
}

test "a template widens to the base class too" {
	const src = "class Animal { name: string = \"\"; }\nclass Dog extends Animal { breed: string = \"\"; }\ntemplate tpair<T>(a: T, b: T): T { return a; }\nconst dog = new Dog();\nconst animal = new Animal();\nconst c = tpair(dog, animal);";
	assert strictErrorCount(src) == 0;
}

test "a lambda typed from the formal does not report a conflict" {
	const src = "function mapAll<T, U>(xs: T[], f: (x: T) => U): U[] {\n\tconst out: U[] = [];\n\tfor (const x of xs) out.push(f(x));\n\treturn out;\n}\nconst a: int32[] = [1, 2];\nconst r = mapAll(a, (x: int32): string => \"v\");";
	assert strictErrorCount(src) == 0;
}

test "a template with matching arguments expands cleanly" {
	assert strictErrorCount(TPL_ID2 + "const c = id2(\"s\", \"t\");") == 0;
}

// ===== Explicit type arguments: arity is checked before binding =====

const TPL_CLASSES = "class Animal { name: string = \"\"; }\nclass Dog extends Animal { breed: string = \"\"; }\ntemplate tp<T>(a: T, b: T): T { return a; }\nconst dog = new Dog();\nconst animal = new Animal();\n";

test "too few explicit type arguments on a function are rejected" {
	assert hasError("function f2<A, B>(a: A, b: B): A { return a; }\nconst r = f2<string>(\"s\", 1);", "Wrong number of type arguments to 'f2': expected 2, got 1");
}

test "too many explicit type arguments on a function are rejected" {
	assert hasError("function f1<T>(a: T): T { return a; }\nconst r = f1<string, int32>(\"s\");", "Wrong number of type arguments to 'f1': expected 1, got 2");
}

test "explicit type arguments on a non-generic function are rejected" {
	assert hasError("function g(a: string): string { return a; }\nconst r = g<string>(\"s\");", "Wrong number of type arguments to 'g': expected 0, got 1");
}

test "a static method checks explicit type argument arity" {
	assert hasError("class K { static m<A, B>(a: A, b: B): A { return a; } }\nconst r = K.m<string>(\"s\", 1);", "Wrong number of type arguments to 'm': expected 2, got 1");
}

test "a template checks explicit type argument arity" {
	assert hasError("template t2<A, B>(a: A, b: B): A { return a; }\nconst r = t2<string>(\"s\", 1);", "Wrong number of type arguments to 't2': expected 2, got 1");
}

test "a class constructor checks explicit type argument arity" {
	assert hasError("class Box<T> { v: T; constructor(v: T) { this.v = v; } }\nconst b = new Box<string, int32>(\"s\");", "Wrong number of type arguments to 'Box': expected 1, got 2");
}

test "matching explicit type argument counts are accepted" {
	assert strictErrorCount("function f2<A, B>(a: A, b: B): A { return a; }\nconst r = f2<string, int32>(\"s\", 1);") == 0;
	assert strictErrorCount("class Pair<A, B> { a: A; b: B; constructor(a: A, b: B) { this.a = a; this.b = b; } }\nconst p = new Pair<string, int32>(\"s\", 1);") == 0;
}

// ===== Explicit type arguments seed the template binding =====

test "a template argument contradicting an explicit type argument is rejected" {
	assert hasError(TPL_ID2 + "const c = id2<string>(3, 4);", "Argument type mismatch in 'id2' arg 0: got int32, expected string");
}

test "an explicit template binding is not widened by a later argument" {
	assert hasError(TPL_CLASSES + "const c = tp<Dog>(animal, dog);", "Argument type mismatch in 'tp' arg 0: got Animal, expected Dog");
}

test "a template finds the common base regardless of argument order" {
	const src = TPL_CLASSES + "class Cat extends Animal { lives: int32 = 9; }\nconst cat = new Cat();\ntemplate tp3<T>(a: T, b: T, c: T): T { return a; }\nconst c = tp3(dog, cat, animal);";
	assert strictErrorCount(src) == 0;
}

test "a template still rejects siblings with no covering candidate" {
	const src = TPL_CLASSES + "class Cat extends Animal { lives: int32 = 9; }\nconst cat = new Cat();\nconst c = tp(dog, cat);";
	assert hasError(src, "Argument type mismatch in 'tp' arg 1: got Cat, expected Dog");
}

test "an explicit template binding accepts subclass arguments in any order" {
	assert strictErrorCount(TPL_CLASSES + "const c = tp<Animal>(dog, animal);") == 0;
}

// ===== One diagnostic per explicit mismatch; rest params check their element =====

test "an explicit mismatch on a function is reported exactly once" {
	assert strictErrorCount("function pair<T>(a: T, b: T): T { return a; }\nconst c = pair<string>(\"s\", 3);") == 1;
}

test "a generic rest parameter accepts matching trailing arguments" {
	assert strictErrorCount("function all<T>(...xs: T[]): T { return xs[0]; }\nconst c = all<string>(\"a\", \"b\");") == 0;
	assert strictErrorCount("function f<T>(a: T, ...rest: T[]): T { return a; }\nconst c = f(\"a\", \"b\", \"c\");") == 0;
}

test "a generic rest parameter rejects a contradicting trailing argument by element type" {
	assert hasError("function f<T>(a: T, ...rest: T[]): T { return a; }\nconst c = f(\"a\", 3);", "Argument type mismatch in 'f' arg 1: got int32, expected string");
}

test "a type-parameter default is not read as another parameter" {
	const src = "function f<T, E = Map<string, int32>>(a: T): T { return a; }\n";
	assert strictErrorCount(src + "const r = f<int32, Map<string, int32>>(1);") == 0;
	assert strictErrorCount(src + "const r = f(\"s\");") == 0;
	assert strictErrorCount(src + "const r = f<int32>(1);") == 0;
	assert hasError(src + "const r = f<int32, int32, int32>(1);", "Wrong number of type arguments to 'f': expected 1 to 2, got 3");
}

// ===== A constrained type parameter binds under its own name =====

test "an explicit type argument on a constrained parameter is still checked" {
	const src = CLASSES + "function g<T extends Animal>(a: T, b: T): T { return a; }\nconst c = g<Dog>(dog, animal);";
	assert hasError(src, "Argument type mismatch in 'g' arg 1: got Animal, expected Dog");
}

test "a constrained parameter accepts a covering explicit type argument" {
	const src = CLASSES + "function g<T extends Animal>(a: T, b: T): T { return a; }\nconst c = g<Animal>(dog, animal);";
	assert strictErrorCount(src) == 0;
}

test "a constrained template parameter checks its explicit binding" {
	const src = TPL_CLASSES + "template tg<T extends Animal>(a: T, b: T): T { return a; }\nconst c = tg<Dog>(dog, animal);";
	assert hasError(src, "Argument type mismatch in 'tg' arg 1: got Animal, expected Dog");
}

test "a constrained template parameter checks its inferred binding" {
	const src = TPL_CLASSES + "template tg<T extends Animal>(a: T, b: T): T { return a; }\nconst c = tg(dog, \"s\");";
	assert hasError(src, "Argument type mismatch in 'tg' arg 1: got string, expected Dog");
}

test "a numeric constraint keeps the explicit type argument over a wider literal" {
	const src = "function g<T extends number>(a: T, b: T): T { return a; }\n";
	assert hasError(src + "const c = g<int32>(1, 2.5);", "Argument type mismatch in 'g' arg 1: got float64, expected int32");
	assert strictErrorCount(src + "const c = g<float64>(1, 2.5);") == 0;
}

test "a constrained parameter after an unconstrained one keeps its explicit binding" {
	const src = CLASSES + "function g<U, T extends Animal>(u: U, a: T, b: T): T { return a; }\nconst c = g<string, Dog>(\"u\", dog, animal);";
	assert hasError(src, "Argument type mismatch in 'g' arg 2: got Animal, expected Dog");
}

// ===== A constraint limits what may bind its type parameter =====

const BOXED = CLASSES + "class Box { name: int32 = 7; }\nfunction g<T extends Animal>(a: T): T { return a; }\n";

test "an inferred binding outside its constraint is rejected at the argument" {
	assert hasError(BOXED + "const c = g(\"s\");", "Type 'string' does not satisfy constraint 'Animal' for type parameter 'T' in 'g'");
	assert hasError(BOXED + "const c = g(new Box());", "Type 'Box' does not satisfy constraint 'Animal' for type parameter 'T' in 'g'");
}

test "an explicit type argument outside its constraint is rejected" {
	assert hasError(BOXED + "const c = g<string>(\"s\");", "Type 'string' does not satisfy constraint 'Animal' for type parameter 'T' in 'g'");
}

test "a binding inside its constraint is accepted" {
	assert strictErrorCount(BOXED + "const c = g(dog);\nconst d = g<Dog>(dog);\nconst e = g(animal);") == 0;
}

test "a method's constraint binds its own type parameter, not the class parameter it shadows" {
	const src = CLASSES + "class Holder<T> {\n\tv: T;\n\tconstructor(v: T) { this.v = v; }\n\tkeep<T extends Animal>(a: T): T { return a; }\n}\nconst h = new Holder<int32>(1);\n";
	assert hasError(src + "const c = h.keep(5);", "Type 'int32' does not satisfy constraint 'Animal' for type parameter 'T' in 'keep'");
	assert strictErrorCount(src + "const c = h.keep(dog);\nconst d = h.keep<Dog>(dog);") == 0;
}

test "a numeric constraint rejects a string and accepts every number" {
	const src = "function h<T extends number>(a: T): T { return a; }\n";
	assert hasError(src + "const c = h(\"s\");", "does not satisfy constraint");
	assert strictErrorCount(src + "const c = h(3);\nconst d = h(2.5);") == 0;
}

test "a union binding meets a wider union constraint member by member" {
	const src = "function h<T extends string | number | boolean>(a: T): int32 { return 0; }\nfunction pick(f: boolean): string | number { return f ? \"s\" : 1; }\n";
	assert strictErrorCount(src + "const c = h(pick(true));") == 0;
	assert strictErrorCount(src + "const c = h<string | number>(pick(true));") == 0;
	assert hasError("function h<T extends string | boolean>(a: T): int32 { return 0; }\nfunction pick(f: boolean): string | number { return f ? \"s\" : 1; }\nconst c = h(pick(true));", "Type 'number | string' does not satisfy constraint");
}

test "a union of a string and a typed array meets a byte-input constraint that holds a view" {
	const src = "function h<B extends string | Uint8Array | Readonly<Span<uint8>>>(b: B): int32 { return 0; }\nfunction pick(f: boolean): string | Uint8Array { return f ? \"s\" : new Uint8Array(2); }\n";
	assert strictErrorCount(src + "const c = h(pick(true));") == 0;
}

test "a numeric literal argument takes its type parameter's constraint as context, and one the constraint cannot hold is still refused" {
	const src = "function b<D extends uint8>(d: D): int32 { return 0; }\nfunction v<D extends uint8[]>(d: D): int32 { return 0; }\nfunction n<D extends string | Uint8Array | Readonly<Span<uint8>>>(d: D): int32 { return 0; }\n";
	assert strictErrorCount(src + "const c = b(200) + v([1, 2]) + n([97, 98]);") == 0;
	assert hasError(src + "const c = b(300);", "300");
	assert hasError(src + "const c = v([1, 256]);", "256");
}

test "a typeof test on a type-parameter value is decided per instance; one its constraint cannot pass and a concrete parameter still narrow to never" {
	const generic = "function f<B extends string | uint8[]>(b: B): int32 { if (typeof b == \"string\") return 0; return b.length as int32; }\nconst a: uint8[] = [1];\nconst c = f(\"s\") + f(a);";
	assert strictErrorCount(generic) == 0;
	assert hasError("function g(b: string): int32 { if (typeof b == \"string\") return 0; return b.length as int32; }", "does not exist on type 'never'");
	assert hasError("function h<B extends string | uint8[]>(b: B): int32 { if (typeof b == \"number\") return b.length as int32; return 0; }\nconst c = h(\"s\");", "does not exist on type 'never'");
}

test "a constraint naming an earlier type parameter is checked after both bind" {
	const src = "function k<T, U extends T[]>(a: T, b: U): T { return a; }\n";
	assert hasError(src + "const c = k(1, [\"s\"]);", "does not satisfy constraint");
	assert strictErrorCount(src + "const c = k(1, [2]);") == 0;
}

test "a constrained template parameter rejects a binding outside its constraint" {
	const src = TPL_CLASSES + "template tg<T extends Animal>(a: T): T { return a; }\n";
	assert hasError(src + "const c = tg(\"s\");", "Type 'string' does not satisfy constraint 'Animal' for type parameter 'T' in 'tg'");
	assert hasError(src + "const c = tg<string>(\"s\");", "Type 'string' does not satisfy constraint 'Animal' for type parameter 'T' in 'tg'");
	assert strictErrorCount(src + "const c = tg(dog);") == 0;
}

test "a constraint with its own type arguments is read whole" {
	const arr = "function f<T extends Array<int32>>(a: T): T { return a; }\n";
	assert hasError(arr + "const c = f([\"s\"]);", "does not satisfy constraint");
	assert strictErrorCount(arr + "const c = f([1]);") == 0;
	const map = "function m<T extends Map<string, int32>, U>(a: T, b: U): U { return b; }\n";
	assert hasError(map + "const c = m(\"s\", 1);", "Type 'string' does not satisfy constraint");
	assert strictErrorCount(map + "const c = m(new Map<string, int32>(), 1);") == 0;
}

test "a union constraint is read whole" {
	const src = "function u<T extends string | int32>(a: T): T { return a; }\n";
	assert hasError(src + "const c = u(true);", "does not satisfy constraint");
	assert strictErrorCount(src + "const c = u(\"s\");\nconst d = u(3);") == 0;
}

test "an extension's own constrained parameter is checked when its receiver binds it" {
	const src = CLASSES + "function tagged<T extends Animal>(this xs: T[]): int32 { return xs.length; }\n";
	assert hasError(src + "const c = [\"s\"].tagged();", "Type 'string' does not satisfy constraint 'Animal' for type parameter 'T' in 'tagged'");
	assert strictErrorCount(src + "const d: Dog[] = [dog];\nconst c = d.tagged();") == 0;
}

test "a method's and a static method's own constraint is checked" {
	const src = CLASSES + "class H { n: int32 = 0; pick<T extends Animal>(a: T): T { return a; } static take<T extends Animal>(a: T): T { return a; } }\n";
	assert hasError(src + "const c = new H().pick(\"s\");", "Type 'string' does not satisfy constraint 'Animal' for type parameter 'T' in 'pick'");
	assert hasError(src + "const c = H.take(\"s\");", "Type 'string' does not satisfy constraint 'Animal' for type parameter 'T' in 'take'");
	assert strictErrorCount(src + "const c = new H().pick(dog);\nconst d = H.take(animal);") == 0;
}

const ROOT = "interface Root { user: string; n: int32; }\n";
const AT = ROOT + "type At<T, K extends keyof T> = T[K];\n";

test "a type reference checks a constraint naming a sibling parameter against the arguments" {
	assert strictErrorCount(AT + "const x: At<Root, \"user\"> = \"u\";") == 0;
	assert hasError(AT + "const x: At<Root, \"nope\"> = \"u\";", "Type '\"nope\"' does not satisfy constraint '\"user\" | \"n\"' for type parameter 'K' in 'At'");
	const slot = ROOT + "interface Slot<T, K extends keyof T> { v: T[K]; }\n";
	assert strictErrorCount(slot + "const s: Slot<Root, \"user\"> = { v: \"u\" };") == 0;
	assert hasError(slot + "const s: Slot<Root, \"nope\"> = { v: \"u\" };", "for type parameter 'K' in 'Slot'");
	const cell = ROOT + "class Cell<T, K extends keyof T> { v: T[K]; constructor(v: T[K]) { this.v = v; } }\n";
	assert strictErrorCount(cell + "function f(c: Cell<Root, \"user\">): string { return c.v; }") == 0;
	assert hasError(cell + "function f(c: Cell<Root, \"nope\">): int32 { return 0; }", "for type parameter 'K' in 'Cell'");
	const sub = "type Sub<T, U extends T> = U;\n";
	assert strictErrorCount(sub + "const x: Sub<int32, int32> = 3;") == 0;
	assert hasError(sub + "const x: Sub<int32, string> = \"a\";", "Type 'string' does not satisfy constraint 'int32' for type parameter 'U' in 'Sub'");
}

test "a type reference's constraint binds its declaration's parameters, not the enclosing routine's" {
	const outer = AT + "interface Other { zzz: int32; }\nfunction outer<T>(t: T, r: Root): int32 {\n\tconst x: At<Root, \"KEY\"> = r.n;\n\treturn x;\n}\nconst o: Other = { zzz: 1 };\nconst s = outer<Other>(o, { user: \"u\", n: 1 });\n";
	assert strictErrorCount(outer.replace("KEY", "n")) == 0;
	assert hasError(outer.replace("KEY", "zzz"), "Type '\"zzz\"' does not satisfy constraint '\"user\" | \"n\"' for type parameter 'K' in 'At'");
}

test "a constraint may name a type parameter declared after it" {
	const rev = ROOT + "type Rev<K extends keyof T, T> = T[K];\n";
	assert strictErrorCount(rev + "const x: Rev<\"user\", Root> = \"u\";") == 0;
	assert hasError(rev + "const x: Rev<\"nope\", Root> = \"u\";", "for type parameter 'K' in 'Rev'");
}

// ===== One rule settles every candidate of a type parameter =====

const PAIR = "interface Pair<A, B> { first: A; second: B; }\nfunction same<T>(p: Pair<T, T>): T { return p.first; }\n";

test "numeric candidates inside one argument are refused alike in either order" {
	const a = PAIR + "const p: Pair<int32, float64> = { first: 1, second: 2.5 };\nconst c = same(p);";
	const b = PAIR + "const p: Pair<float64, int32> = { first: 2.5, second: 1 };\nconst c = same(p);";
	assert hasError(a, "Argument type mismatch in 'same' arg 0: got Pair");
	assert hasError(b, "Argument type mismatch in 'same' arg 0: got Pair");
	assert !hasError(a, "is bound to both");
	assert strictErrorCount(a) == 1;
	assert strictErrorCount(b) == 1;
}

test "class candidates inside one argument are refused alike in either order" {
	const a = CLASSES + PAIR + "const p: Pair<Dog, Animal> = { first: dog, second: animal };\nconst c = same(p);";
	const b = CLASSES + PAIR + "const p: Pair<Animal, Dog> = { first: animal, second: dog };\nconst c = same(p);";
	assert hasError(a, "Argument type mismatch in 'same' arg 0: got Pair");
	assert hasError(b, "Argument type mismatch in 'same' arg 0: got Pair");
}

test "sibling candidates inside one argument are rejected" {
	const src = CLASSES + "class Cat extends Animal { lives: int32 = 9; }\n" + PAIR + "const cat = new Cat();\nconst p: Pair<Dog, Cat> = { first: dog, second: cat };\nconst c = same(p);";
	assert hasError(src, "Argument type mismatch in 'same' arg 0");
}

test "candidates across arguments settle on the wider one in either order" {
	assert strictErrorCount("function pick<T>(a: T, b: T): T { return a; }\nconst c = pick(1, 2.5);\nconst d = pick(2.5, 1);") == 0;
	assert strictErrorCount(CLASSES + "const c = pair(animal, dog);\nconst d = pair(dog, animal);") == 0;
}
