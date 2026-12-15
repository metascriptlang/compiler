import { checkProject, MapEntry } from "../helpers";
import { ModuleGraph } from "../../module/graph";
import { lookupModuleCtx } from "../../checker/instantiate";
import { canonicalModulePath } from "../../module/loader";

function errorsIn(graph: ModuleGraph, path: string): string[] {
	const ctx = lookupModuleCtx(graph.dispatchRegistry.instantiation, canonicalModulePath(null, path));
	const messages: string[] = [];
	if (ctx == null) {
		messages.push(`internal: ${path} was not checked`);
		return messages;
	}
	for (const e of ctx.errors) messages.push(e.message);
	return messages;
}

function hasMessage(messages: string[], text: string): boolean {
	for (const m of messages) {
		if (m.contains(text)) return true;
	}
	return false;
}

const twiceModule = `import { half } from "./lib/half";
export function twice() { return base() * 2; }
function base() { return 21; }
console.log(\`\${half()}\`);
`;

function halfModule(slot: string): string {
	return `import { twice } from "../main";
export function half() { const t = twice(); const s: ${slot} = t; return s; }
`;
}

test "importCycleInference: the module checked first reads a return type the other module infers, and a slot that does not fit is refused" {
	const entries: MapEntry[] = [
		{ entryPath: "src/main.ms", entrySource: twiceModule },
		{ entryPath: "src/lib/half.ms", entrySource: halfModule("string") },
	];
	const graph = checkProject(entries, "src/main.ms").graph;
	const messages = errorsIn(graph, "src/lib/half.ms");
	assert hasMessage(messages, "Type 'int32' is not assignable to type 'string'"), messages.join("\n");
	assert errorsIn(graph, "src/main.ms").length == 0, errorsIn(graph, "src/main.ms").join("\n");
}

test "importCycleInference: the same program with a slot that fits checks clean in both modules" {
	const entries: MapEntry[] = [
		{ entryPath: "src/main.ms", entrySource: twiceModule },
		{ entryPath: "src/lib/half.ms", entrySource: halfModule("number") },
	];
	const graph = checkProject(entries, "src/main.ms").graph;
	assert errorsIn(graph, "src/lib/half.ms").length == 0, errorsIn(graph, "src/lib/half.ms").join("\n");
	assert errorsIn(graph, "src/main.ms").length == 0, errorsIn(graph, "src/main.ms").join("\n");
}

test "importCycleInference: the module checked second reads a return type inferred while the first was checked" {
	const entries: MapEntry[] = [
		{ entryPath: "src/main.ms", entrySource: `import { half } from "./lib/half";
export function twice() { return 21 * 2; }
const s: string = half();
console.log(s);
` },
		{ entryPath: "src/lib/half.ms", entrySource: `import { twice } from "../main";
export function half() { return twice() / 2; }
` },
	];
	const graph = checkProject(entries, "src/main.ms").graph;
	const messages = errorsIn(graph, "src/main.ms");
	assert hasMessage(messages, "Type 'int32' is not assignable to type 'string'"), messages.join("\n");
}

test "importCycleInference: a const and a method of the other module are typed from their declarations" {
	const entries: MapEntry[] = [
		{ entryPath: "src/main.ms", entrySource: `import { useB } from "./a";
console.log(useB());
` },
		{ entryPath: "src/a.ms", entrySource: `import { readB } from "./b";
export const LIMIT = 4;
export class Counter {
	n: number;
	constructor(n: number) { this.n = n; }
	next() { return this.n + 1; }
}
export function useB(): string { return readB(); }
` },
		{ entryPath: "src/b.ms", entrySource: `import { Counter, LIMIT } from "./a";
export function readB(): string {
	const fromMethod: string = new Counter(4).next();
	const fromConst: string = LIMIT;
	return fromMethod + fromConst;
}
` },
	];
	const graph = checkProject(entries, "src/main.ms").graph;
	const messages = errorsIn(graph, "src/b.ms");
	assert messages.length == 2, messages.join("\n");
	assert hasMessage(messages, "is not assignable to type 'string'"), messages.join("\n");
}

test "importCycleInference: return types that read each other across the cycle are refused" {
	const entries: MapEntry[] = [
		{ entryPath: "src/main.ms", entrySource: `import { f } from "./a";
console.log(\`\${f(3)}\`);
` },
		{ entryPath: "src/a.ms", entrySource: `import { g } from "./b";
export function f(n: number) { return n <= 0 ? 0 : g(n - 1); }
` },
		{ entryPath: "src/b.ms", entrySource: `import { f } from "./a";
export function g(n: number) { return n <= 0 ? 1 : f(n - 1); }
` },
	];
	const graph = checkProject(entries, "src/main.ms").graph;
	const messages = errorsIn(graph, "src/a.ms");
	assert hasMessage(messages, "cannot infer the return type of 'g': 'f' reads it while 'g' is still being checked (g -> f -> g)"), messages.join("\n");
}

const rosterModule = `import { firstName } from "./reader";
export class Roster {
	names: HashMap<string, string>;
	constructor() { this.names = new HashMap<string, string>(); }
	describe(): string { return firstName(this); }
}
export function tally(): HashMap<string, number> { return new HashMap<string, number>(); }
`;

function readerModule(imported: string, read: string): string {
	return `import { ${imported} } from "./roster";
export function firstName(r: Roster): string { const seen: boolean = ${read}; return \`\${seen}\`; }
`;
}

// The roster module imports the reader first, so the reader is checked before the roster
// and reads the roster's declarations as the cycle registered them.
function rosterProject(reader: string): MapEntry[] {
	return [
		{ entryPath: "src/main.ms", entrySource: `import { Roster } from "./roster";
import { firstName } from "./reader";
console.log(firstName(new Roster()));
` },
		{ entryPath: "src/roster.ms", entrySource: rosterModule },
		{ entryPath: "src/reader.ms", entrySource: reader },
	];
}

test "importCycleInference: a field typed by a prelude class is read with its declared type by the module checked first" {
	const graph = checkProject(rosterProject(readerModule("Roster", `r.names.get("first")`)), "src/main.ms").graph;
	const messages = errorsIn(graph, "src/reader.ms");
	assert hasMessage(messages, "is not assignable to type 'boolean'"), messages.join("\n");
	assert errorsIn(graph, "src/roster.ms").length == 0, errorsIn(graph, "src/roster.ms").join("\n");
}

test "importCycleInference: a function return typed by a prelude class is read with its declared type by the module checked first" {
	const graph = checkProject(rosterProject(readerModule("Roster, tally", `tally().get("n")`)), "src/main.ms").graph;
	const messages = errorsIn(graph, "src/reader.ms");
	assert hasMessage(messages, "is not assignable to type 'boolean'"), messages.join("\n");
	assert errorsIn(graph, "src/roster.ms").length == 0, errorsIn(graph, "src/roster.ms").join("\n");
}

const cycleHost = `import { Plan } from "./ir";
export struct Failure { detail: string; }
export function planned(p: Plan): int32 { return p.n; }
`;
const cycleIr = `import { Value } from "./value";
export struct Plan { n: int32; v: Value; }
`;
const cycleValue = `import { failed } from "./codec";
export struct Value { n: int32; }
export function valueDetail(): string { return failed().detail; }
`;
const cycleLeaf = `import { Node } from "std/meta";
export macro leafMacro(n: Node): Node { return n; }
`;

// host -> ir -> value -> codec -> host, entered at host: codec is bound before the cycle settles its exports, and
// importing a macro module makes the walk collect codec's exports again while its bind still owns their Symbols.
function boundBeforeRecollected(codecRoutines: string, mainSource: string): MapEntry[] {
	return [
		{ entryPath: "src/main.ms", entrySource: mainSource },
		{ entryPath: "src/host.ms", entrySource: cycleHost },
		{ entryPath: "src/ir.ms", entrySource: cycleIr },
		{ entryPath: "src/value.ms", entrySource: cycleValue },
		{ entryPath: "src/leaf.ms", entrySource: cycleLeaf },
		{ entryPath: "src/codec.ms", entrySource: `import { Failure } from "./host";
import { leafMacro } from "./leaf";
export function failed(): Failure { return { detail: leafMacro("") }; }
${codecRoutines}` },
	];
}

test "importCycleInference: a function of a cycle member bound before its exports settle keeps the body its check walks" {
	const entries = boundBeforeRecollected(`function writeText(out: Vec<uint8>, s: string): void {}
export function textElement(value: string): Vec<uint8> {
	let out: Vec<uint8> = [];
	writeText(out, value);
	return out;
}
`, `import { planned } from "./host";
import { textElement } from "./codec";
const f: Sendable<(k: string) => Vec<uint8>> = (k: string): Vec<uint8> => textElement(k);
console.log(\`\${planned({ n: f("ab").length as int32, v: { n: 0 } })}\`);
`);
	const graph = checkProject(entries, "src/main.ms").graph;
	assert errorsIn(graph, "src/main.ms").length == 0, errorsIn(graph, "src/main.ms").join("\n");
	assert errorsIn(graph, "src/codec.ms").length == 0, errorsIn(graph, "src/codec.ms").join("\n");
}

test "importCycleInference: a constructor of a cycle member bound before its exports settle keeps the body its check walks" {
	const entries = boundBeforeRecollected(`function seed(): int32 { return 1; }
export class Box {
	n: int32 = 0;
	constructor() { this.n = seed(); }
}
`, `import { planned } from "./host";
import { Box } from "./codec";
const f: Sendable<() => int32> = (): int32 => new Box().n;
console.log(\`\${planned({ n: f(), v: { n: 0 } })}\`);
`);
	const graph = checkProject(entries, "src/main.ms").graph;
	assert errorsIn(graph, "src/main.ms").length == 0, errorsIn(graph, "src/main.ms").join("\n");
	assert errorsIn(graph, "src/codec.ms").length == 0, errorsIn(graph, "src/codec.ms").join("\n");
}
