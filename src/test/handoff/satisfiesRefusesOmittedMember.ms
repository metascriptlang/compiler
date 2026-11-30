// `{…} satisfies T` refuses a literal that omits a member T requires, in the literal and in every nested literal position
// (object member, array or tuple element, conditional branch); an optional member and a class field with an initializer may be left out,
// and a literal outside the operand (call argument, function body, annotation) keeps the zero-value rule.
import { hasError, strictErrorCount } from "./helpers";

const MISSING_B = "Property 'b' is missing in type '";
const PAIR = "type Pair = { a: number; b: string };\n";

test "satisfiesRefusesOmittedMember: a required member the literal omits is refused once, at the literal" {
	const source = PAIR + "const v = { a: 1 } satisfies Pair;\nconsole.log(v.b);";
	assert strictErrorCount(source) == 1;
	assert hasError(source, MISSING_B);
	assert hasError(source, "but required in type '{ a: number; b: string; }'");
	assert hasError(source, "annotate the literal to take the default");
}

test "satisfiesRefusesOmittedMember: several omitted members are listed together" {
	assert hasError("type Trio = { a: number; b: string; c: boolean };\nconst v = { a: 1 } satisfies Trio;", "is missing the following properties from type '{ a: number; b: string; c: boolean; }': b, c");
}

test "satisfiesRefusesOmittedMember: a key of a literal-key Record the literal omits is refused" {
	const source = "const t = { a: 1, b: 2 } satisfies Record<\"a\" | \"b\" | \"c\", number>;\nconsole.log(t.c);";
	assert strictErrorCount(source) == 1;
	assert hasError(source, "Property 'c' is missing in type '");
	assert strictErrorCount("const t = { a: 1, b: 2, c: 3 } satisfies Record<\"a\" | \"b\" | \"c\", number>;\nconsole.log(t.c);") == 0;
}

test "satisfiesRefusesOmittedMember: a nested literal that omits a member is refused at the nested literal" {
	const source = "type Outer = { n: number; inner: { a: number; b: string } };\n" +
		"const o = { n: 1, inner: { a: 1 } } satisfies Outer;";
	assert strictErrorCount(source) == 1;
	assert hasError(source, MISSING_B);
	assert strictErrorCount("type Outer = { n: number; inner: { a: number; b: string } };\nconst o = { n: 1, inner: { a: 1, b: \"x\" } } satisfies Outer;") == 0;
}

test "satisfiesRefusesOmittedMember: `as const satisfies` refuses the omitted member too" {
	const source = PAIR + "const v = { a: 1 } as const satisfies Pair;";
	assert strictErrorCount(source) == 1;
	assert hasError(source, MISSING_B);
}

test "satisfiesRefusesOmittedMember: a nullable target and a union target are asked about the member the literal resolved to" {
	assert hasError(PAIR + "const v = { a: 1 } satisfies Pair | null;", MISSING_B);
	const variants = "type A = { kind: \"a\"; n: number };\ntype B = { kind: \"b\"; s: string };\ntype U = A | B;\n";
	assert hasError(variants + "const u = { kind: \"b\" } satisfies U;", "Property 's' is missing in type '");
	assert strictErrorCount(variants + "const u = { kind: \"b\", s: \"x\" } satisfies U;") == 0;
	assert hasError("type Box<T> = { value: T; tag: string };\nconst b = { value: 1 } satisfies Box<number>;", "Property 'tag' is missing in type '");
}

test "satisfiesRefusesOmittedMember: an optional member may be left out" {
	assert strictErrorCount("type P = { a: number; b?: string };\nconst p = { a: 1 } satisfies P;\nconsole.log(p.a);") == 0;
}

test "satisfiesRefusesOmittedMember: a class field with an initializer may be left out, one without is refused" {
	assert strictErrorCount("class K { n: number = 7; m: number; }\nconst o = { m: 1 } satisfies K;\nconsole.log(o.n);") == 0;
	assert hasError("class K { n: number = 7; m: number; }\nconst o = { n: 1 } satisfies K;", "Property 'm' is missing in type '");
}

test "satisfiesRefusesOmittedMember: a type with no default keeps its own error" {
	const source = "class Holder { v: number = 0; }\ntype Needs = { h: Holder; n: number };\nconst x = { n: 1 } satisfies Needs;";
	assert strictErrorCount(source) == 1;
	assert hasError(source, "field 'h' must be initialized");
}

test "satisfiesRefusesOmittedMember: an annotation keeps the zero value for an omitted member" {
	assert strictErrorCount(PAIR + "const v: Pair = { a: 1 };\nconsole.log(v.b);") == 0;
}

test "satisfiesRefusesOmittedMember: a spread keeps the zero-value rule" {
	assert strictErrorCount(PAIR + "const base = { a: 1 };\nconst v = { ...base } satisfies Pair;") == 0;
}

test "satisfiesRefusesOmittedMember: a literal annotated inside a function-valued member keeps the zero-value rule" {
	const source = PAIR + "const w = { f: () => { const x: Pair = { a: 1 }; return x.a; } } satisfies { f: () => number };\nconsole.log(w.f());";
	assert strictErrorCount(source) == 0;
}

test "satisfiesRefusesOmittedMember: the message names the target the author wrote, not the literal's narrowed shape" {
	const narrowed = "const v = { a: 1, k: \"x\" } satisfies { a: number; k: \"x\" | \"y\"; b: string };";
	assert strictErrorCount(narrowed) == 1;
	assert hasError(narrowed, "but required in type '{ a: number; k: \"x\" | \"y\"; b: string; }'");
	assert hasError("interface Shp { a: number; b: string }\nconst v = { a: 1 } satisfies Shp;", "but required in type 'Shp'");
	assert hasError("type Box<T> = { value: T; tag: string };\nconst b = { value: 1 } satisfies Box<number>;", "but required in type 'Box<number>'");
	assert hasError("interface Shp { a: number; b: string }\nconst v = { a: 1 } as const satisfies Shp;", "but required in type 'Shp'");
	assert hasError("interface Shp { a: number; b: string }\nconst v = { a: 1 } satisfies Shp | null;", "but required in type 'Shp'");
	assert hasError("interface A { kind: \"a\"; n: number }\ninterface B { kind: \"b\"; s: string }\nconst u = { kind: \"b\" } satisfies A | B;", "but required in type 'B'");
	assert hasError("interface A { n: number }\ninterface B { s: string; t: number }\nconst u = { s: \"x\" } satisfies A | B;", "but required in type 'B'");
}

test "satisfiesRefusesOmittedMember: an array of literals is checked element by element" {
	const source = PAIR + "const r = [{ a: 1 }] satisfies Pair[];";
	assert strictErrorCount(source) == 1;
	assert hasError(source, MISSING_B);
	assert strictErrorCount(PAIR + "const r = [{ a: 1, b: \"x\" }, { a: 2, b: \"y\" }] satisfies Pair[];") == 0;
}

test "satisfiesRefusesOmittedMember: an array nested in a member is checked too" {
	const source = PAIR + "const r = { items: [{ a: 1 }] } satisfies { items: Pair[] };";
	assert strictErrorCount(source) == 1;
	assert hasError(source, MISSING_B);
	assert strictErrorCount(PAIR + "const r = { items: [{ a: 1, b: \"x\" }] } satisfies { items: Pair[] };") == 0;
}

test "satisfiesRefusesOmittedMember: a tuple element is checked against its own position" {
	assert hasError(PAIR + "const t = [1, { a: 1 }] satisfies [number, Pair];", MISSING_B);
	assert strictErrorCount(PAIR + "const t = [1, { a: 1, b: \"x\" }] satisfies [number, Pair];") == 0;
}

test "satisfiesRefusesOmittedMember: each branch of a conditional is checked" {
	assert hasError(PAIR + "const c = (true ? { a: 1 } : { a: 1, b: \"x\" }) satisfies Pair;", MISSING_B);
	assert hasError(PAIR + "const c = (true ? { a: 1, b: \"x\" } : { a: 1 }) satisfies Pair;", MISSING_B);
	assert strictErrorCount(PAIR + "const c = (true ? { a: 1, b: \"x\" } : { a: 2, b: \"y\" }) satisfies Pair;") == 0;
}

test "satisfiesRefusesOmittedMember: a literal that is a call argument inside the operand keeps the zero-value rule" {
	const source = PAIR + "function id(p: Pair): Pair { return p; }\nconst w = { p: id({ a: 1 }) } satisfies { p: Pair };";
	assert strictErrorCount(source) == 0;
}

test "satisfiesRefusesOmittedMember: a class method, getter and static member are not required members" {
	const source = "class K { m: number = 0; static s: number = 1; get g(): number { return 2; } meth(): number { return 3; } }\nconst k = { m: 1 } satisfies K;\nconsole.log(k.m);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesRefusesOmittedMember: a field declared in the parent class is required unless the parent initializes it" {
	const required = "class P { id: number; tag: string = \"t\"; }\nclass D extends P { x: number = 0; }\nconst a = { x: 1 } satisfies D;";
	assert strictErrorCount(required) == 1;
	assert hasError(required, "Property 'id' is missing in type '");
	assert strictErrorCount("class P { id: number = 5; tag: string = \"t\"; }\nclass D extends P { x: number; }\nconst a = { x: 1 } satisfies D;") == 0;
}

test "satisfiesRefusesOmittedMember: a union with no discriminant takes a literal that fits one member and refuses one that fits none" {
	const union = "type U = { a: number } | { b: string; c: number };\n";
	assert strictErrorCount(union + "const ok = { a: 1 } satisfies U;") == 0;
	assert strictErrorCount(union + "const ok = { b: \"x\", c: 1 } satisfies U;") == 0;
	assert strictErrorCount(union + "const bad = { b: \"x\" } satisfies U;") >= 1;
}

test "satisfiesRefusesOmittedMember: an intersection target requires the members of both sides" {
	const sides = "type A = { a: number }; type B = { b: string };\n";
	assert strictErrorCount(sides + "const ok = { a: 1, b: \"x\" } satisfies A & B;") == 0;
	assert hasError(sides + "const bad = { a: 1 } satisfies A & B;", "Property 'b' is missing in type '");
}
