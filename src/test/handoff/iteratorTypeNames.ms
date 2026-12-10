// Checker — Generator, IterableIterator and IteratorObject name an Iterator, and [Symbol.iterator] is the iteration protocol member

import { hasError, strictErrorCount, errorCount } from "./helpers";

const GEN = "function* gen(): Generator<int32> { yield 1; }\n";

test "a type name for an iterator is accepted as a parameter, a return, a variable and a generic argument" {
	assert strictErrorCount(GEN + "function take(it: Generator<int32, void, undefined>): int32 { for (const x of it) return x; return 0; }\nconsole.log(take(gen()));") == 0;
	assert strictErrorCount("function* a(): IterableIterator<string> { yield \"a\"; }\nfunction b(): IteratorObject<string> { return a(); }\nconsole.log(b().toArray().length);") == 0;
	assert strictErrorCount(GEN + "const it: IterableIterator<int32> = gen();\nconst many: Generator<int32>[] = [gen(), gen()];\nconst m = new Map<string, IteratorObject<int32>>();\nm.set(\"k\", it);\nconsole.log(many.length, m.size);") == 0;
}

test "a name for an iterator is the same type as Iterator" {
	assert strictErrorCount(GEN + "const a: Iterator<int32> = gen();\nconst b: Generator<int32> = a;\nconst c: IteratorObject<int32> = b;") == 0;
	assert hasError(GEN + "const s: Generator<string> = gen();", "Iterator<int32>");
}

test "a class with a Symbol.iterator generator is iterated by for-of, spread and destructuring" {
	const CLS = "class R { *[Symbol.iterator](): Generator<int32> { yield 1; yield 2; } }\n";
	assert strictErrorCount(CLS + "for (const x of new R()) console.log(x);") == 0;
	assert strictErrorCount(CLS + "const xs: int32[] = [...new R()];\nconst [a, b] = new R();\nconst it: Iterator<int32> = new R()[Symbol.iterator]();") == 0;
	assert hasError(CLS + "const s: string = [...new R()][0];", "int32");
}

test "a class declaring toItems and Symbol.iterator is refused as a redefinition" {
	const both = "class R {\n*toItems(): Iterator<int32> { yield 1; }\n*[Symbol.iterator](): Iterator<int32> { yield 2; }\n}\n";
	assert hasError(both, "redefinition of 'R.toItems'");
}

test "a Symbol.iterator that returns something that is not an iterator is refused where it is iterated" {
	const bad = "class B { [Symbol.iterator](): int32 { return 1; } }\n";
	assert hasError(bad + "for (const x of new B()) console.log(x);", "'toItems' of 'B' returns 'int32', which is not an iterator");
	assert errorCount(bad + "const xs = [...new B()];") > 0;
}
