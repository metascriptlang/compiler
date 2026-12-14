// Checker and transform — an async generator's yield and return await a promise operand, a sending one types its yield read, and the iterator offers no throw

import { hasError, strictErrorCount } from "./helpers";
import { compileToC } from "../helpers";

const PREAMBLE = "async function value(n: int32): Promise<int32> { return n; }\n";

test "a yield or return of a promise is typed as its awaited value" {
	assert strictErrorCount(PREAMBLE + "async function* g(): AsyncGenerator<int32, int32> { yield value(1); return value(2); }") == 0;
	assert hasError(PREAMBLE + "async function* g(): AsyncGenerator<string> { yield value(1); }", "Type 'Promise<int32>' is not assignable to type 'string'");
	assert hasError(PREAMBLE + "async function* g(): AsyncGenerator<string, string> { yield \"a\"; return value(1); }", "not assignable to type 'string'");
}

test "an async generator returns a value of its element type" {
	assert strictErrorCount("async function* g(): AsyncGenerator<int32, int32> { yield 1; return 2; }") == 0;
	assert hasError("async function* g(): AsyncGenerator<int32, int32> { yield 1; return \"x\"; }", "Type 'string' is not assignable to type 'int32'");
}

test "the value of a yield is what next(value) sends, typed by the TNext of the declared type" {
	assert strictErrorCount("async function* g(): AsyncGenerator<int32, void, string> { const s: string = yield 1; yield 2; }\nasync function main(): Promise<void> { const it = g(); await it.next(\"a\"); }") == 0;
	assert hasError("async function* g(): AsyncGenerator<int32, void, string> { const s: int32 = yield 1; }", "int32");
	assert hasError("async function* g(): AsyncGenerator<int32> { const s = yield 1; }", "the value of 'yield' cannot be read");
	assert hasError("async function* g(): AsyncGenerator<int32, void, string> { yield 1; }\nasync function main(): Promise<void> { await g().next(); }", "Too few arguments");
}

test "an async generator's iterator has no throw member, and a yield read elsewhere than a statement is refused" {
	assert hasError("async function* g(): AsyncGenerator<int32> { yield 1; }\nasync function main(): Promise<void> { await g().throw(\"boom\"); }", "Property 'throw' does not exist on type 'AsyncIterator<int32>'");
	const c = compileToC("async function* g(): AsyncGenerator<int32, void, int32> { const s = 1 + (yield 1); yield s; }\nasync function main(): Promise<void> { await g().next(1); }\nmain();");
	assert !c.ok;
	assert c.error.indexOf("a yield in an async generator must be a statement of its own") >= 0, c.error;
}

test "an async generator's return value is checked against R, and yield* reads the delegate's R" {
	assert strictErrorCount("async function* g(): AsyncGenerator<int32, string> { yield 1; return \"x\"; }") == 0;
	assert hasError("async function* g(): AsyncGenerator<int32, string> { yield 1; return 2; }", "Type 'int32' is not assignable to type 'string'");
	assert strictErrorCount("async function* i(): AsyncGenerator<int32, string> { yield 1; return \"x\"; }\nasync function* o(): AsyncGenerator<int32, string> { const r: string = yield* i(); return r; }") == 0;
	assert strictErrorCount("async function* g() { yield 1; return \"x\"; }\nasync function main(): Promise<void> { const r = await g().next(); if (r.done) { const s: string = r.value; } }") == 0;
}
