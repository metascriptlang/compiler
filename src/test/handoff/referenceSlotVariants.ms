import { strictErrorCount, hasError } from "./helpers";

const pre = "interface Counter<T> extends Iterator<T> { peek: () => T | null; }\n"
	+ "interface Cell { x: int32; y: int32; }\n"
	+ "class Tick { next: () => IteratorResult<int32>; constructor(n: () => IteratorResult<int32>) { this.next = n; } }\n"
	+ "class Gen<T> { v: T; constructor(v: T) { this.v = v; } }\n"
	+ "interface Pair<T> { a: T; b: T; }\n";

function inFn(stmts: string): string {
	return pre + "function t(it: Iterator<int32>, strs: Iterator<string>, counter: Counter<int32>, cell: Cell, tick: Tick, gen: Gen<int32>, genS: Gen<string>, pair: Pair<int32>, pairS: Pair<string>, p: Promise<int32>, ps: Promise<string>, r: Result<int32, string>, rs: Result<string, string>): void { " + stmts + " }";
}

test "a reference value is refused into the Promise value slot" {
	assert strictErrorCount(inFn("const a: Promise<int32> = counter;")) == 1;
	assert strictErrorCount(inFn("const a: Promise<int32> = tick;")) == 1;
	assert strictErrorCount(inFn("const a: Promise<int32> = gen;")) == 1;
	assert hasError(inFn("const a: Promise<int32> = counter;"), "is a reference and 'Promise<int32>' is a value");
	assert hasError(inFn("const a: Promise<int32> = gen;"), "is a reference and 'Promise<int32>' is a value");
}

test "a reference value is refused into the Result value slot" {
	assert strictErrorCount(inFn("const a: Result<int32, string> = cell;")) == 1;
	assert strictErrorCount(inFn("const a: Result<int32, string> = gen;")) == 1;
	assert hasError(inFn("const a: Result<int32, string> = cell;"), "is a reference and 'Result<int32, string>' is a value");
}

test "a derived interface is refused into the Iterator slot it extends" {
	assert strictErrorCount(inFn("const a: Iterator<int32> = counter;")) == 1;
	assert hasError(inFn("const a: Iterator<int32> = counter;"), "is a reference and 'Iterator<int32>' is a value");
}

test "a reference goes into a slot of its own declaration's type" {
	assert strictErrorCount(inFn("const a: Iterator<int32> = it;")) == 0;
	assert strictErrorCount(inFn("const a: Counter<int32> = counter;")) == 0;
	assert strictErrorCount(inFn("const a: Gen<int32> = gen;")) == 0;
	assert strictErrorCount(inFn("const a: Pair<int32> = pair;")) == 0;
	assert strictErrorCount(inFn("const a: Promise<int32> = p;")) == 0;
	assert strictErrorCount(inFn("const a: Result<int32, string> = r;")) == 0;
}

test "a generic instance of the same base with other arguments is still refused" {
	assert strictErrorCount(inFn("const a: Iterator<int32> = strs;")) == 1;
	assert strictErrorCount(inFn("const a: Gen<int32> = genS;")) == 1;
	assert strictErrorCount(inFn("const a: Pair<int32> = pairS;")) == 1;
	assert strictErrorCount(inFn("const a: Promise<int32> = ps;")) == 1;
	assert strictErrorCount(inFn("const a: Result<int32, string> = rs;")) == 1;
}

const extPre = "interface Counter<T> extends Iterator<T> { peek: () => T | null; }\n"
	+ "struct Held<T> { it: Counter<T>; }\n"
	+ "function tag<T>(this it: Iterator<T>): string { return \"iterator\"; }\n"
	+ "function tagInt(this it: Iterator<int32>): string { return \"int\"; }\n";

test "an extension on a spelled base is found through a user interface and a struct field" {
	assert strictErrorCount(extPre + "function t(c: Counter<int32>): string { return c.tag(); }") == 0;
	assert strictErrorCount(extPre + "function t(h: Held<int32>): string { return h.it.tag(); }") == 0;
}

test "an extension on a spelled base with other arguments is not found" {
	assert strictErrorCount(extPre + "function t(c: Counter<string>): string { return c.tagInt(); }") == 1;
}

test "a non-generic extension on a spelled base refuses an interface value and names the copy the author writes" {
	const src = extPre + "function t(c: Counter<int32>): string { return c.tagInt(); }";
	assert strictErrorCount(src) == 1;
	assert hasError(src, "an interface or class value is a reference and 'Iterator<int32>' is a value: write the fields you keep into a new 'Iterator<int32>'");
}
