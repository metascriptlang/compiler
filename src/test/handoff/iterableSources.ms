// Checker — Iterator.from, Array.from, and a Map or Set built from an iterator type their element as TypeScript does

import { strictErrorCount, hasError } from "./helpers";

const GEN = "function* gen(): Iterator<int32> { yield 1; yield 2; }\nfunction* pairs(): Iterator<[string, int32]> { yield [\"a\", 1]; }\n";

test "Iterator.from takes an iterator, an array, a Set and a Map and keeps the element type" {
	assert strictErrorCount(GEN + "const a: Iterator<int32> = Iterator.from(gen());\nconst b: Iterator<int32> = Iterator.from([1, 2]);") == 0;
	assert strictErrorCount(GEN + "const s = new Set<int32>();\nconst c: Iterator<int32> = Iterator.from(s);") == 0;
	assert strictErrorCount(GEN + "const m = new Map<string, int32>();\nconst d: Iterator<[string, int32]> = Iterator.from(m);") == 0;
	assert hasError(GEN + "const a: Iterator<string> = Iterator.from(gen());", "Iterator<int32>");
}

test "Array.from takes the element type from its source, and a map function gives the result type" {
	assert strictErrorCount(GEN + "const a: int32[] = Array.from(gen());\nconst b: string[] = Array.from(gen(), (x) => `v${x}`);") == 0;
	assert strictErrorCount(GEN + "const c: int32[] = Array.from([1, 2]);\nconst d: number[] = Array.from([1, 2], (x, i) => x * i);") == 0;
	assert strictErrorCount(GEN + "const s = new Set<string>();\nconst e: string[] = Array.from(s);\nconst m = new Map<string, int32>();\nconst f: [string, int32][] = Array.from(m);") == 0;
	assert hasError(GEN + "const a: string[] = Array.from(gen());", "string[]");
}

test "a Map and a Set built from an iterator infer their type arguments from its element" {
	assert strictErrorCount(GEN + "const m: Map<string, int32> = new Map(pairs());\nconst s: Set<int32> = new Set(gen());") == 0;
	assert strictErrorCount(GEN + "const m = new Map(pairs());\nconst v: int32 = m.get(\"a\")!;\nconst s = new Set(gen());\nconst n: int32 = s.size;") == 0;
	assert hasError(GEN + "const s: Set<string> = new Set(gen());", "got 'Iterator<int32>'");
}

test "a Map built from a bracket list of pairs infers its type arguments as TypeScript does" {
	assert strictErrorCount("enum Kind { A, B }\nconst m = new Map([[\"a\", Kind.A], [\"b\", Kind.B]]);\nconst k: Kind = m.get(\"a\")!;") == 0;
	assert strictErrorCount("const m = new Map([[\"a\", 1], [\"b\", 2]]);\nconst v: int32 = m.get(\"a\")!;") == 0;
}
