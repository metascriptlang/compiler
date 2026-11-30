// `{…} satisfies T` refuses a literal that omits a member T requires, in the literal and in a nested one;
// an optional member and a class field with an initializer may be left out, and a literal outside the operand keeps the zero-value rule.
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
