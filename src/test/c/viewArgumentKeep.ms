import { compileToC } from "../helpers";

function callerOf(callee: string, viewArg: string): string {
	const result = compileToC(`
${callee}
function run(): int64 {
	let xs: int32[] = [];
	for (let i: int32 = 0; i < 100; i += 1) xs.push(i);
	let total: int64 = 0;
	for (let k: int32 = 0; k < 10; k += 1) total += sum(${viewArg}, xs);
	return total + xs.length;
}
console.log(run());
`);
	return runBody(result);
}

function runBody(result: Result<string, string>): string {
	if (!result.ok) return `not compiled: ${result.error}`;
	const c = result.value;
	let at = c.indexOf("int64_t run__");
	while (at >= 0 && c.substring(at, c.indexOf("\n", at)).indexOf("{") < 0) at = c.indexOf("int64_t run__", at + 1);
	return at < 0 ? "no caller emitted" : c.substring(at, c.indexOf("\n}\n", at));
}

function copies(callee: string, viewArg: string): boolean {
	const caller = callerOf(callee, viewArg);
	if (!caller.contains("sum__")) throw new Error(caller);
	return caller.contains("msArrayCopy");
}

const READ_THEN_GROW = `function sum(view: Readonly<Span<int32>>, xs: int32[]): int64 {
	let s: int64 = 0;
	for (let i: int32 = 0; i < view.length; i += 1) s += view[i];
	if (s < 0) xs.push(1);
	return s;
}`;

const GROW_THEN_READ = `function sum(view: Readonly<Span<int32>>, xs: int32[]): int64 {
	if (xs.length < 0) xs.push(1);
	let s: int64 = 0;
	for (let i: int32 = 0; i < view.length; i += 1) s += view[i];
	return s;
}`;

const GROW_WHILE_READING = `function sum(view: Readonly<Span<int32>>, xs: int32[]): int64 {
	let s: int64 = 0;
	for (let i: int32 = 0; i < view.length; i += 1) { s += view[i]; if (s < 0) xs.push(1); }
	return s;
}`;

test "a view argument the callee reads only before it may grow the source is passed with no copy" {
	assert !copies(READ_THEN_GROW, "xs[3..13]"), "slice";
	assert !copies(READ_THEN_GROW, "xs"), "whole array";
}

test "a view argument the callee may read after it grows the source keeps its copy" {
	assert copies(GROW_THEN_READ, "xs[3..13]"), "slice";
	assert copies(GROW_THEN_READ, "xs"), "whole array";
}

test "a view argument read in the statement that may grow the source keeps its copy" {
	assert copies(GROW_WHILE_READING, "xs[3..13]"), "slice";
	assert copies(GROW_WHILE_READING, "xs"), "whole array";
}

function slicePinsSource(writes: string): boolean {
	const caller = runBody(compileToC(`
function viewOnly(view: Readonly<Span<int32>>): int64 {
	let s: int64 = 0;
	for (let i: int32 = 0; i < view.length; i += 1) s += view[i];
	return s;
}
function replace(ref xs: int32[]): void { xs = [7]; }
function run(): int64 {
	let xs: int32[] = [];
	for (let i: int32 = 0; i < 100; i += 1) xs.push(i);
	let total: int64 = 0;
	for (let k: int32 = 0; k < 10; k += 1) total += viewOnly(xs[3..13]);
	${writes}
	return total + xs.length;
}
console.log(run());
`));
	if (!caller.contains("viewOnly__")) throw new Error(caller);
	return caller.contains("msIncref");
}

test "a slice of a let no statement writes reads the source as a const, with no counted temp" {
	assert !slicePinsSource("");
}

test "a slice of a let some statement writes keeps the source in a counted temp" {
	assert slicePinsSource("xs = [1, 2];"), "assigned";
	assert slicePinsSource("replace(xs);"), "ref argument";
	assert slicePinsSource("const reset = (): void => { xs = []; }; reset();"), "assigned in a closure";
}

const ALIAS_THEN_GROW = `function sum(view: Readonly<Span<int32>>, xs: int32[]): int64 {
	const v = view;
	if (xs.length < 0) xs.push(1);
	let s: int64 = 0;
	for (let i: int32 = 0; i < v.length; i += 1) s += v[i];
	return s;
}`;

const REASSIGN_THEN_GROW = `function sum(view: Readonly<Span<int32>>, xs: int32[]): int64 {
	if (view.length > 1000) view = view[1..view.length];
	if (xs.length < 0) xs.push(1);
	let s: int64 = 0;
	for (let i: int32 = 0; i < view.length; i += 1) s += view[i];
	return s;
}`;

test "a view argument the callee reads through an alias after it may grow the source keeps its copy" {
	assert copies(ALIAS_THEN_GROW, "xs[3..13]"), "slice";
	assert copies(ALIAS_THEN_GROW, "xs"), "whole array";
}

test "a view parameter the callee reassigns and reads after it may grow the source keeps its copy" {
	assert copies(REASSIGN_THEN_GROW, "xs[3..13]"), "slice";
	assert copies(REASSIGN_THEN_GROW, "xs"), "whole array";
}

function copiesWholeSource(callee: string, viewArg: string): boolean {
	const caller = callerOf(callee, viewArg);
	if (!caller.contains("sum__")) throw new Error(caller);
	return caller.contains("msArrayCopy(");
}

function copiesWindow(callee: string, viewArg: string): boolean {
	return callerOf(callee, viewArg).contains("msArrayCopyWindow(");
}

test "a kept slice of plain elements copies its window, not its source" {
	assert copiesWindow(GROW_THEN_READ, "xs[3..13]"), "window";
	assert !copiesWholeSource(GROW_THEN_READ, "xs[3..13]"), "no whole copy";
	assert copiesWindow(ALIAS_THEN_GROW, "xs[3..13]"), "read through an alias";
}

test "a kept whole array of plain elements copies its elements, not its capacity" {
	assert copiesWindow(GROW_THEN_READ, "xs"), "window";
	assert !copiesWholeSource(GROW_THEN_READ, "xs"), "no whole copy";
}
