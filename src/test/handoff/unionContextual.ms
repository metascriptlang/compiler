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
