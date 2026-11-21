// Route 15g: Checker — a literal meeting a union formal is typed from the union's sole member of its kind

import { strictErrorCount, hasError } from "./helpers";

const SETTER = "type Setter<T> = (v: T | ((prev: T) => T)) => void;\n";

test "an unannotated arrow is typed from the sole function member of a union formal" {
	assert strictErrorCount("function take(v: int32 | ((prev: int32) => int32)): int32 { return 1; }\ntake(c => c + 1);") == 0;
}

test "an array literal is typed from the sole array member of a union formal" {
	assert strictErrorCount("function take(v: number[] | ((prev: number[]) => number[])): int32 { return 1; }\ntake([1, 2]);\ntake([]);") == 0;
}

test "an object literal is typed from the sole struct member of a union formal" {
	assert strictErrorCount("interface Point { x: int32; }\nfunction take(v: Point | ((prev: Point) => Point)): int32 { return 1; }\ntake({ x: 1 });") == 0;
}

test "the value-or-updater setter alias accepts literals of both shapes" {
	assert strictErrorCount(SETTER + "const s: Setter<number[]> = (v) => {};\ns([1, 2]);\ns(p => [p.length]);") == 0;
	assert strictErrorCount(SETTER + "const s: Setter<int32> = (v) => {};\ns(4);\ns(c => c * 2);") == 0;
}

test "a union with two function members gives an unannotated arrow no contextual type" {
	assert strictErrorCount("function take(v: (() => int32) | ((p: int32) => int32)): int32 { return 1; }\ntake(c => c + 1);") == 1;
}

test "a nullable array formal still types the literal from the array member" {
	assert strictErrorCount("function take(v: number[] | null): int32 { return 1; }\ntake([1, 2]);\ntake([]);") == 0;
}

const PQ = "type P = { a: number };\ntype Q = { a: number; b: string };\ntype V = P | Q;\n";

test "an object literal with a key no member of an undiscriminated union declares is refused" {
	const refusal = "'c' does not exist in type '{ a: number; } | { a: number; b: string; }'";
	assert hasError(PQ + "const v: V = { a: 1, b: \"s\", c: true };", refusal);
	assert hasError(PQ + "function take(v: V): number { return v.a; }\ntake({ a: 1, b: \"s\", c: true });", refusal);
	assert hasError(PQ + "const v: P | Q | null = { a: 1, b: \"s\", c: true };", refusal);
	assert strictErrorCount(PQ + "const v: V = { a: 1, b: \"s\", c: true };") == 1;
}

test "an object literal whose keys no single member of a union declares together is refused" {
	const source = "type A = { a: number };\ntype B = { b: string };\nconst v: A | B = { a: 1, b: \"s\" };";
	assert hasError(source, "no member of '{ a: number; } | { b: string; }' declares 'a' and 'b' together");
	assert strictErrorCount(source) == 1;
}

test "an object literal one member of an undiscriminated union declares whole still fits it" {
	assert strictErrorCount(PQ + "const v: V = { a: 1, b: \"s\" };\nconst w: V = { a: 1 };\nconsole.log(v.a, w.a);") == 0;
}

test "an empty object literal asserted to an undiscriminated union is left as it was" {
	assert strictErrorCount("type D = { text: string } | { isSoft: boolean } | { flat: number; broken: number };\nfunction kindOf(d: D): int32 { return 1; }\nconsole.log(kindOf({} as D));") == 0;
}

const SPLIT = "type A = { a: number };\ntype B = { b: string };\ntype AB = { a: number; b: string };\nfunction hasAB(v: A | B): string { return \"b\" in v ? \"b\" : \"a\"; }\nconst c: AB = { a: 1, b: \"s\" };\n";

test "a named object stored as a union member without a key another member declares is refused" {
	const refusal = "it would be stored as a member without 'b', which another member declares";
	assert hasError(SPLIT + "console.log(hasAB(c));", refusal);
	assert strictErrorCount(SPLIT + "console.log(hasAB(c));") == 1;
}

test "the refusal of a dropped key holds at every position a union takes a value" {
	const refusal = "it would be stored as a member without 'b', which another member declares";
	const positions = [
		"const v: A | B = c;",
		"let v: A | B = { a: 2 };\nv = c;",
		"function mk(): A | B { return c; }",
		"const vs: (A | B)[] = [c];",
		"const v: A | B | null = c;",
		"const v: Readonly<A | B> = c;",
		"type Holder = { held: A | B };\nconst h: Holder = { held: c };",
	];
	for (const position of positions) {
		assert hasError(SPLIT + position, refusal);
		assert strictErrorCount(SPLIT + position) == 1;
	}
}

test "a named object converted to one member of the union is accepted" {
	assert strictErrorCount(SPLIT + "const v: A | B = c as A;\nconsole.log(hasAB(v), hasAB(c as A));") == 0;
}

test "a named object whose extra key no member declares is still stored as the fullest member" {
	assert strictErrorCount(PQ + "type R = { a: number; b: string; c: boolean };\nconst big: R = { a: 1, b: \"s\", c: true };\nconst v: V = big;\nconsole.log(v.a);") == 0;
}

test "a spread into an undiscriminated union builds the fullest member it gives every field of" {
	assert strictErrorCount(PQ + "const big = { a: 1, b: \"s\", c: true };\nconst v: V = { ...big };\nconst w: V = { ...big, a: 2 };\nfunction take(u: V): number { return u.a; }\nconsole.log(v.a, w.a, take({ ...big }));") == 0;
}

test "a spread whose fields fit no single member of a union is refused" {
	const split = "type A = { a: number };\ntype B = { b: string };\nconst ab = { a: 1, b: \"s\" };\nconst v: A | B = { ...ab };";
	assert hasError(split, "the fields 'a', 'b' fit no single member of '{ a: number; } | { b: string; }'");
	assert strictErrorCount(split) == 1;
	const none = PQ + "const cc = { c: true };\nconst v: V = { ...cc };";
	assert hasError(none, "the fields 'c' fit no single member of '{ a: number; } | { a: number; b: string; }'");
	assert strictErrorCount(none) == 1;
}

test "a key written beside a spread that no member of the union declares is refused" {
	const source = PQ + "const p = { a: 1 };\nconst v: V = { ...p, zz: 1 };";
	assert hasError(source, "'zz' does not exist in type '{ a: number; } | { a: number; b: string; }'");
	assert strictErrorCount(source) == 1;
}
