// Checker and transform — `for await` types its source as an async iterator, a toItemsAsync protocol or an iterable of promises, and an async generator runs on JavaScript only

import { hasError, strictErrorCount } from "./helpers";
import { parseSource } from "../../parser/statements/validation";
import { createDefineTable } from "../../compiler/defines";
import { NodeKind, ProgramData, FunctionDeclData, BlockStmtData, ForOfStmtData } from "../../ast/node";
import { compileToC, compileToJS } from "../helpers";

const PREAMBLE = "async function value(n: int32): Promise<int32> { return n; }\n";
const COUNTER = "class Counter {\n[Symbol.asyncIterator](): AsyncIterator<int32> {\nreturn { next: async (): Promise<IteratorResult<int32>> => ({ value: 1, done: true }), return: null };\n}\n}\n";

test "a for await over an array or an iterator of promises, an async iterator and a toItemsAsync class is accepted" {
	assert strictErrorCount(PREAMBLE + "async function main(): Promise<void> {\nfor await (const n of [value(1), value(2)]) console.log(n);\n}\nmain();") == 0;
	assert strictErrorCount(PREAMBLE + "function* gen(): Generator<Promise<int32>> { yield value(1); }\nasync function main(): Promise<void> {\nfor await (const n of gen()) console.log(n);\n}\nmain();") == 0;
	assert strictErrorCount("async function main(it: AsyncIterator<int32>): Promise<void> {\nfor await (const n of it) console.log(n);\n}") == 0;
	assert strictErrorCount(COUNTER + "async function main(): Promise<void> {\nfor await (const n of new Counter()) console.log(n);\n}\nmain();") == 0;
}

test "the element a for await binds is what the source resolves to, not the promise" {
	assert hasError(PREAMBLE + "async function main(): Promise<void> {\nfor await (const n of [value(1)]) { const s: string = n; }\n}", "int32");
	assert hasError(COUNTER + "async function main(): Promise<void> {\nfor await (const n of new Counter()) { const s: string = n; }\n}", "int32");
}

test "a for await over a value that is neither async nor iterable is refused where it is written" {
	assert hasError("async function main(): Promise<void> {\nfor await (const n of 5) console.log(n);\n}", "Property 'toItems' does not exist on type 'int32'");
	const bad = "class B { [Symbol.asyncIterator](): int32 { return 1; } }\n";
	assert hasError(bad + "async function main(): Promise<void> {\nfor await (const n of new B()) console.log(n);\n}", "'toItemsAsync' of 'B' returns 'int32', which is not an async iterator");
}

function loopsOf(source: string): ForOfStmtData[] {
	const parsed = parseSource(source, createDefineTable());
	if (!parsed.ok) throw new Error("internal: the probe source does not parse: " + parsed.error);
	const fn = (parsed.value.data as ProgramData).programStmts[0];
	const body = (fn.data as FunctionDeclData).fnBody;
	const loops: ForOfStmtData[] = [];
	for (const stmt of (body.data as BlockStmtData).statements) {
		if (stmt.kind == NodeKind.ForOfStmt) loops.push(stmt.data as ForOfStmtData);
	}
	return loops;
}

test "a for await loop says so in its own data, a plain for-of does not, a pattern and a label keep it" {
	const loops = loopsOf("async function main(xs: Promise<int32>[], ys: Promise<int32[]>[]): Promise<void> {\nfor await (const x of xs) console.log(x);\nfor (const x of xs) console.log(x);\nfor await (const [a, b] of ys) console.log(a + b);\nout: for await (const x of xs) break out;\n}");
	assert loops.length == 4;
	assert loops[0].forOfAwait && !loops[1].forOfAwait && loops[2].forOfAwait && loops[3].forOfAwait;
	assert loops[3].forOfLabel == "out";
}

test "for await takes a for-of loop" {
	const parsed = parseSource("async function main(): Promise<void> {\nfor await (let i = 0; i < 2; i += 1) console.log(i);\n}", createDefineTable());
	assert !parsed.ok;
	assert parsed.error.indexOf("'for await' takes a for-of loop") >= 0, parsed.error;
}

test "an async generator is typed as an AsyncIterator and runs on JavaScript" {
	const gen = PREAMBLE + "async function* inferred() { yield await value(1); }\nasync function* annotated(): AsyncGenerator<int32> { yield 2; }\nasync function main(): Promise<void> {\nfor await (const n of inferred()) { const x: int32 = n; }\nfor await (const n of annotated()) { const y: int32 = n; }\n}\nmain();";
	assert strictErrorCount(gen) == 0;
	assert compileToJS(gen).ok;
}

test "an async generator compiles on the C backend" {
	const gen = "async function* g(): AsyncGenerator<int32> { yield 2; }\nasync function main(): Promise<void> {\nfor await (const n of g()) console.log(n);\n}\nmain();";
	const c = compileToC(gen);
	assert c.ok, c.error;
}
