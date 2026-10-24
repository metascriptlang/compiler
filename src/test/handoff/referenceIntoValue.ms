import { strictErrorCount, hasError } from "./helpers";

const pre = "interface Counter<T> extends Iterator<T> { peek: () => T | null; }\n"
	+ "interface Plain { next: () => IteratorResult<int32>; }\n"
	+ "class Tick { next: () => IteratorResult<int32>; constructor(n: () => IteratorResult<int32>) { this.next = n; } }\n"
	+ "interface Cell { x: int32; y: int32; }\n"
	+ "function takes(it: Iterator<int32>): void {}\n";

function inFn(stmts: string): string {
	return pre + "function t(counter: Counter<int32>, plain: Plain, tick: Tick, cell: Cell): void { " + stmts + " }";
}

test "a reference value is refused into the Iterator value slot at assignment, return and parameter" {
	assert strictErrorCount(inFn("const it: Iterator<int32> = counter;")) == 1;
	assert strictErrorCount(pre + "function give(counter: Counter<int32>): Iterator<int32> { return counter; }") == 1;
	assert strictErrorCount(inFn("takes(counter);")) == 1;
}

test "the refusal holds for a plain interface and a class with the same shape" {
	assert strictErrorCount(inFn("const a: Iterator<int32> = plain;")) == 1;
	assert strictErrorCount(inFn("const b: Iterator<int32> = tick;")) == 1;
}

test "the refusal names the value type the author writes" {
	assert hasError(inFn("const it: Iterator<int32> = counter;"), "is a reference and 'Iterator<int32>' is a value");
	assert hasError(inFn("takes(counter);"), "is a reference and 'Iterator<int32>' is a value");
}

test "a reference still converts to another reference and to an anonymous object type" {
	assert strictErrorCount(inFn("const view: { x: int32 } = cell;")) == 0;
	assert strictErrorCount(inFn("const same: Cell = cell;")) == 0;
}

test "a value still converts to the Iterator it is built as" {
	assert strictErrorCount(inFn("const it: Iterator<int32> = { next: counter.next };")) == 0;
}
