import { readDir, readFile } from "std/fs";
import { cwd } from "std/process";

let _sink: (modulePath: string) => void = (modulePath: string): void => {};
let _installed = false;

export function installBodyReadSink(sink: ((modulePath: string) => void) | null): ((modulePath: string) => void) | null {
	const outer = _installed ? _sink : null;
	_installed = sink != null;
	if (sink != null) _sink = sink;
	return outer;
}

let _verdictSink: ((modulePath: string) => void) | null = null;
let _importShapeSink: (() => void) | null = null;

export function installVerdictReadSink(sink: ((modulePath: string) => void) | null): ((modulePath: string) => void) | null {
	const outer = _verdictSink;
	_verdictSink = sink;
	return outer;
}

export function recordVerdictRead(modulePath: string): void {
	if (_verdictSink != null) _verdictSink!(modulePath);
}

export function installImportShapeSink(sink: (() => void) | null): (() => void) | null {
	const outer = _importShapeSink;
	_importShapeSink = sink;
	return outer;
}

export function recordImportShapeRead(): void {
	if (_importShapeSink != null) _importShapeSink!();
}

let _consumedSink: (owner: string, modulePath: string) => void = (owner: string, modulePath: string): void => {};
let _consumedInstalled = false;
const _owners: string[] = [];

export function recordBodyRead(modulePath: string): void {
	if (_installed && modulePath != "") _sink(modulePath);
	recordConsumed(modulePath);
}

let _factSink: ((modulePath: string) => void) | null = null;

export function installFactReadSink(sink: ((modulePath: string) => void) | null): ((modulePath: string) => void) | null {
	const outer = _factSink;
	_factSink = sink;
	return outer;
}

// A read of a routine's judged facts, which its module's interface carries; where no reader tells it apart, it reads the body.
export function recordFactRead(modulePath: string): void {
	if (_factSink != null) _factSink!(modulePath);
	else recordBodyRead(modulePath);
}

let _declSink: ((modulePath: string) => void) | null = null;

export function installDeclReadSink(sink: ((modulePath: string) => void) | null): ((modulePath: string) => void) | null {
	const outer = _declSink;
	_declSink = sink;
	return outer;
}

// A read of what a module's routine declarations settle (a routine's write summary, retained parameters, view-return
// slots); where no reader tells it apart, it reads the body.
export function recordDeclRead(modulePath: string): void {
	if (_declSink == null) {
		recordBodyRead(modulePath);
		return;
	}
	if (modulePath != "") _declSink!(modulePath);
	recordConsumed(modulePath);
}

export function installConsumedSink(sink: ((owner: string, modulePath: string) => void) | null): ((owner: string, modulePath: string) => void) | null {
	const outer = _consumedInstalled ? _consumedSink : null;
	_consumedInstalled = sink != null;
	if (sink != null) _consumedSink = sink;
	return outer;
}

export function recordsConsumed(): boolean {
	return _consumedInstalled;
}

export function enterOwner(modulePath: string): int32 {
	_owners.push(modulePath);
	return _owners.length - 1;
}

export function leaveOwner(depth: int32): void {
	_owners.shrink(depth);
}

export function recordConsumed(modulePath: string): void {
	if (!_consumedInstalled || _owners.length == 0 || modulePath == "") return;
	const owner = _owners[_owners.length - 1];
	if (owner != modulePath) _consumedSink(owner, modulePath);
}

interface ReaderSite {
	file: string;
	readers: int32;
	records: int32;
}

// A reader token is a primitive that hands out another module's routine body, program or context; a file
// that gains or loses one fails here until its row says how many recordBodyRead and recordDeclRead calls guard it.
const READER_TOKENS = ["routineBody(", "lookupModuleProgram(", "lookupModuleCtx(", "pickBodyCtx(", "declaringModuleCtx(", "preludeBodyCtx(", "foreignBody("];

const SITES: ReaderSite[] = [
	{ file: "checker/instantiate.ms", readers: 16, records: 2 },
	{ file: "checker/template.ms", readers: 0, records: 1 },
	{ file: "checker/checkPass.ms", readers: 8, records: 0 },
	{ file: "checker/checkExprPass.ms", readers: 1, records: 0 },
	{ file: "checker/moveCheck.ms", readers: 4, records: 2 },
	{ file: "checker/refExclusive.ms", readers: 2, records: 1 },
	{ file: "checker/callResolve.ms", readers: 4, records: 0 },
	{ file: "checker/getterReceiver.ms", readers: 1, records: 1 },
	{ file: "checker/ctorRoutine.ms", readers: 1, records: 0 },
	{ file: "checker/varPartitions.ms", readers: 32, records: 15 },
	{ file: "checker/places.ms", readers: 8, records: 0 },
	{ file: "checker/effects.ms", readers: 11, records: 10 },
	{ file: "checker/sendable.ms", readers: 12, records: 1 },
	{ file: "checker/converterCycle.ms", readers: 3, records: 1 },
	{ file: "checker/importElision.ms", readers: 3, records: 0 },
	{ file: "checker/vmOnly.ms", readers: 1, records: 0 },
	{ file: "checker/orchestrator.ms", readers: 9, records: 0 },
	{ file: "checker/moduleSegment.ms", readers: 2, records: 0 },
	{ file: "compiler/meta/expand.ms", readers: 4, records: 1 },
	{ file: "compiler/meta/decorators.ms", readers: 1, records: 0 },
	{ file: "compiler/meta/stdTags.ms", readers: 1, records: 0 },
	{ file: "compiler/meta/typeQuery.ms", readers: 1, records: 1 },
	{ file: "compiler/compile.ms", readers: 12, records: 0 },
	{ file: "compiler/wasmBoundary/initOnce.ms", readers: 1, records: 0 },
	{ file: "compiler/wasmBoundary/jsCalls.ms", readers: 3, records: 0 },
	{ file: "compiler/transam/index.ms", readers: 6, records: 0 },
	{ file: "compiler/lsp/handlers/lifecycle.ms", readers: 3, records: 0 },
	{ file: "codegen/raiser/eval.ms", readers: 7, records: 3 },
	{ file: "transform/lowering/iterInline.ms", readers: 5, records: 4 },
	{ file: "transform/lowering/jsPointerLower.ms", readers: 2, records: 0 },
	{ file: "transform/lowering/methodDispatchLower.ms", readers: 1, records: 0 },
	{ file: "transform/lowering/jsCursorMark.ms", readers: 1, records: 0 },
	{ file: "transform/lowering/jsViewArgSnapshot.ms", readers: 1, records: 0 },
	{ file: "analyzer/cursors.ms", readers: 1, records: 0 },
	// runsNativeOnC asks of another reloadable unit's routine only whether its declaration has a body, which its symbol flags (ImportC, OverloadSig, NativeMethod, Forward) carry into that unit's interface digest.
	{ file: "analyzer/writeEffects.ms", readers: 11, records: 2 },
];

function occurrences(text: string, token: string): int32 {
	let n = 0;
	let at = text.indexOf(token, 0);
	while (at >= 0) {
		n += 1;
		at = text.indexOf(token, at + token.length);
	}
	return n;
}

function scan(root: string, dir: string, found: HashMap<string, int32[]>): void {
	for (const entry of readDir(`${root}/${dir}`)) {
		const isFolder = entry.endsWith("/");
		const name = isFolder ? entry.slice(0, entry.length - 1) : entry;
		const rel = dir == "" ? name : `${dir}/${name}`;
		if (isFolder) {
			if (rel != "test") scan(root, rel, found);
			continue;
		}
		if (!name.endsWith(".ms") || rel == "checker/bodyReads.ms") continue;
		const text = readFile(`${root}/${rel}`);
		if (!text.ok) throw new Error(`body reads: cannot read ${rel}`);
		let readers = 0;
		for (const token of READER_TOKENS) readers += occurrences(text.value, token);
		found.set(rel, [readers, occurrences(text.value, "recordBodyRead(") + occurrences(text.value, "recordDeclRead(")]);
	}
}

function surveyFailures(found: HashMap<string, int32[]>, sites: ReaderSite[]): string[] {
	const failures: string[] = [];
	const listed = new HashSet<string>();
	for (const site of sites) {
		listed.add(site.file);
		const row = found.get(site.file);
		if (row == null) failures.push(`${site.file}: listed but not found`);
		else if (row[0] != site.readers) failures.push(`${site.file}: ${row[0]} reader tokens, list says ${site.readers}; classify the new reader and call recordBodyRead where it reads another module's body`);
		else if (row[1] != site.records) failures.push(`${site.file}: ${row[1]} record calls, list says ${site.records}`);
	}
	for (const file of found.keys()) {
		const row = found.get(file)!;
		if (!listed.has(file) && (row[0] > 0 || row[1] > 0)) failures.push(`${file}: ${row[0]} reader tokens and ${row[1]} record calls, not in the list`);
	}
	return failures;
}

test "no sink makes a record a no-op" {
	recordBodyRead("/a.ms");
}

test "an installed sink receives the module and the previous sink is restored" {
	const seen: string[] = [];
	const outer = installBodyReadSink((p: string): void => { seen.push(p); });
	assert outer == null;
	recordBodyRead("/b.ms");
	recordBodyRead("");
	const inner = installBodyReadSink(null);
	assert inner != null;
	recordBodyRead("/c.ms");
	assert seen.length == 1 && seen[0] == "/b.ms";
}

test "a fact read goes to its own reader, and to the body readers when it has none" {
	const bodies: string[] = [];
	const facts: string[] = [];
	const outerBodies = installBodyReadSink((p: string): void => { bodies.push(p); });
	recordFactRead("/a.ms");
	const outerFacts = installFactReadSink((p: string): void => { facts.push(p); });
	recordFactRead("/b.ms");
	installFactReadSink(outerFacts);
	installBodyReadSink(outerBodies);
	assert bodies.join(" ") == "/a.ms" && facts.join(" ") == "/b.ms", `${bodies.join(" ")} | ${facts.join(" ")}`;
}

test "a consumed read is given to the owner on top, never to the module it reads, and leaving restores the outer owner" {
	const seen: string[] = [];
	recordConsumed("/a.ms");
	const outer = installConsumedSink((owner: string, modulePath: string): void => { seen.push(`${owner}>${modulePath}`); });
	recordConsumed("/a.ms");
	const m = enterOwner("/m.ms");
	recordConsumed("/a.ms");
	const x = enterOwner("/x.ms");
	recordBodyRead("/y.ms");
	recordConsumed("/x.ms");
	leaveOwner(x);
	recordConsumed("/b.ms");
	leaveOwner(m);
	recordConsumed("/c.ms");
	installConsumedSink(outer);
	assert !recordsConsumed();
	assert seen.join(" ") == "/m.ms>/a.ms /x.ms>/y.ms /m.ms>/b.ms", seen.join(" ");
}

test "every file that reads another module's body is listed and records it" {
	const found = new HashMap<string, int32[]>();
	scan(`${cwd()}/src`, "", found);
	const failures = surveyFailures(found, SITES);
	assert failures.length == 0, failures.join("\n");
}

test "the survey reports a reader added without a recorder" {
	const found = new HashMap<string, int32[]>();
	found.set("checker/new.ms", [1, 0]);
	found.set("checker/dropped.ms", [2, 0]);
	const failures = surveyFailures(found, [{ file: "checker/dropped.ms", readers: 2, records: 1 }]);
	assert failures.length == 2;
}
