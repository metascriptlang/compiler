// Raiser VM — Host routine tables
//
// Each VM reads the host routines of one table (`HostRoutines`): the runtime
// bridges (raiser/hostTable.ms `registerRuntimeHosts`) and the compiler's meta
// bridges are registered into it, with the slots those bridges keep between
// calls, and an embedder adds its routines to its interpreter's table.
// The process registry below holds only what `registerHostFn` and the
// deprecated process-wide `implementRoutine` overloads put there; only a loaded
// program's table falls back to it, until those overloads go. A compile reads
// its own table alone.
//
import { RaiserValue, raiserNil } from "./value";
import { Atomic } from "std/atomic";
import { RaiserInPlaceHostFn, RaiserVM, HostCall } from "./vm";
import { ChildCore } from "std/process/native";
import { ZipReader, ZipWriter } from "std/compress/zip";
import { System } from "../utils/system";

// Every registered host call has this shape: the call it serves, then its boxed arguments.
export type RaiserHostFn = (call: HostCall, args: RaiserValue[]) => RaiserValue;


export enum HostCapability {
	Unsafe,
	Pure,
	FileRead,
	ChildProcess,
	Local,
}

export interface HostEntry {
	name: string;
	fn: RaiserHostFn;
	inPlace: int32;  // the in-place call's id, unique in the process, or -1 when the routine takes boxed arguments
	inPlaceFn: RaiserInPlaceHostFn | null;
	capability: HostCapability;
	leaf: boolean;  // in place and spawns no child: it cannot run the VM again, so a call saves no floor and resumes no run
	live: boolean;  // false once _resetHostRegistryForTests dropped it, so a call site that cached it resolves again
	viaSystem: boolean;
	signature: string;  // what the registering host declared the routine takes and returns; "" when it declared nothing
	runtime: boolean;   // a bridge the runtime itself registers, which the runtime fingerprint covers instead of a signature
	declared: boolean;  // declared for compiling only: the interpreter that runs the program implements it
}

interface HostRegistry {
	entries: Map<string, HostEntry>;
}

// The process registry: what registerHostFn and the deprecated process-wide implementRoutine overloads register.
const _registry: HostRegistry = { entries: new Map<string, HostEntry>() };

// What a build records about the files, variables and processes compile-time code reaches; a loaded program records nothing.
export interface CompileTimeObserver {
	read: (path: string) => void;
	env: (name: string) => void;
	process: () => void;
	capture: (key: string, run: () => string) => string;
}

// What the runtime bridges of one table keep between calls, as the C runtime keeps it per thread: the errno a poll
// reads, the last spawn's result, the children and zip handles it issued, and the build that records what it reads.
// `system` is the file system and environment the bridges reach: the embedder's sandbox, or null for the machine.
export interface HostSlots {
	system: System | null;
	lastFsErrno: number;
	spawnStdout: string;
	spawnStderr: string;
	spawnExitCode: number;
	spawnSignal: number;
	spawnOk: number;
	spawnPipeOk: number;
	spawnErrno: number;
	children: (ChildCore | null)[];
	zipReaders: (ZipReader | null)[];
	zipWriters: (ZipWriter | null)[];
	compileTime: CompileTimeObserver | null;
}

export function createHostSlots(system: System | null = null): HostSlots {
	return { system, lastFsErrno: 0, spawnStdout: "", spawnStderr: "", spawnExitCode: 0, spawnSignal: 0, spawnOk: 0, spawnPipeOk: 1, spawnErrno: 0, children: [], zipReaders: [], zipWriters: [], compileTime: null };
}

export interface HostRoutines {
	entries: Map<string, HostEntry>;
	stamp: int32;
	slots: HostSlots;
	runtimeLoaded: boolean;  // registerRuntimeHosts filled it
	loopLimit: int64;        // --max-vm-iterations of the compile this table serves; 0 leaves the VM's own budget
	unrecordedCalls: int32;  // compile-time host calls whose input no build records
	processFallback: Map<string, HostEntry> | null;  // the process registry a loaded program's table reads after its own; null on a compile's
}

let _routineStamps = Atomic.create<int32>(0);

function nextRoutineStamp(): int32 {
	return _routineStamps.fetchAdd(1 as int32) + 1;
}

export function createHostRoutines(system: System | null = null): HostRoutines {
	return { entries: new Map<string, HostEntry>(), stamp: nextRoutineStamp(), slots: createHostSlots(system), runtimeLoaded: false, loopLimit: 0, unrecordedCalls: 0, processFallback: null };
}

// A loaded program's table, which still serves routines the deprecated process-wide overloads registered.
export function fallBackToProcessRoutines(routines: HostRoutines): HostRoutines {
	routines.processFallback = _registry.entries;
	return routines;
}

export function hostRoutinesSystem(routines: HostRoutines | null): System | null {
	return routines != null ? routines.slots.system : null;
}

// A VM reading this table is sandboxed when the table's bridges reach the embedder's system instead of the machine.
export function hostRoutinesSandboxed(routines: HostRoutines | null): boolean {
	return hostRoutinesSystem(routines) != null;
}

export function hostRoutinesStamp(routines: HostRoutines | null): int32 {
	return routines == null ? 0 : routines.stamp;
}

// --- Public API ---

// Last write wins and the entry object stays, so a call site that cached it sees the new fn.
function storeHostEntry(entries: Map<string, HostEntry>, name: string, fn: RaiserHostFn, capability: HostCapability, signature: string, runtime: boolean): HostEntry {
	if (entries.has(name)) {
		const entry = entries.get(name)!;
		entry.fn = fn;
		entry.inPlace = -1;
		entry.inPlaceFn = null;
		entry.capability = capability;
		entry.leaf = false;
		entry.viaSystem = false;
		entry.signature = signature;
		entry.runtime = runtime;
		entry.declared = false;
		return entry;
	}
	const newEntry: HostEntry = { name, fn, inPlace: -1, inPlaceFn: null, capability, leaf: false, live: true, viaSystem: false, signature, runtime, declared: false };
	entries.set(name, newEntry);
	return newEntry;
}

export function registerHostFn(
	name: string,
	fn: RaiserHostFn,
	capability: HostCapability = HostCapability.Unsafe,
	signature: string = "",
): void {
	storeHostEntry(_registry.entries, name, fn, capability, signature, false);
}

// A routine the runtime or the compiler registers into a table, unless the embedder already put one of that name
// there, which it keeps; `runtime` marks a bridge the runtime fingerprint covers. Null when the name was taken.
export function storeHostIn(routines: HostRoutines, name: string, fn: RaiserHostFn, capability: HostCapability, runtime: boolean): HostEntry | null {
	if (routines.entries.has(name)) {
		const held = routines.entries.get(name)!;
		const embedders = !held.runtime && held.viaSystem;
		if (embedders || held.runtime != runtime) return null;
	} else {
		routines.stamp = nextRoutineStamp();
	}
	return storeHostEntry(routines.entries, name, fn, capability, "", runtime);
}

export function addRuntimeHost(routines: HostRoutines, name: string, fn: RaiserHostFn, capability: HostCapability = HostCapability.Unsafe): void {
	storeHostIn(routines, name, fn, capability, true);
}

export function routeHostIn(routines: HostRoutines, name: string): void {
	const entry = routines.entries.get(name);
	if (entry == null) throw new Error(`no host function '${name}' to route through the system`);
	entry.viaSystem = true;
}

export function addHostRoutine(routines: HostRoutines, name: string, fn: RaiserHostFn, signature: string): HostEntry {
	if (!routines.entries.has(name)) routines.stamp = nextRoutineStamp();
	const entry = storeHostEntry(routines.entries, name, fn, HostCapability.Unsafe, signature, false);
	entry.viaSystem = true;
	return entry;
}

export function declaredOnlyMessage(name: string): string {
	return `host routine '${name}' is declared for compile only; the interpreter that runs the program implements it`;
}

// A name and signature a compile may call without the routine: the call compiles and records its signature; the VM refuses to run it by name.
export function declareHostRoutine(routines: HostRoutines, name: string, signature: string): HostEntry {
	const entry = addHostRoutine(routines, name, (call: HostCall, args: RaiserValue[]): RaiserValue => raiserNil(), signature);
	entry.declared = true;
	return entry;
}

export function placeHostEntryInPlace(entry: HostEntry, inPlace: RaiserInPlaceHostFn): void {
	entry.inPlace = nextRoutineStamp();
	entry.inPlaceFn = inPlace;
	entry.leaf = entry.capability != HostCapability.ChildProcess;
}

export function setHostEntryInPlace(name: string, inPlace: RaiserInPlaceHostFn): void {
	placeHostEntryInPlace(_registry.entries.get(name)!, inPlace);
}

function inPlaceNamed(entries: Map<string, HostEntry>, id: int32): string {
	for (const name of entries.keys()) if (entries.get(name)!.inPlace == id) return name;
	return "";
}

export function inPlaceHostName(routines: HostRoutines | null, id: int32): string {
	if (routines == null) return "";
	const own = inPlaceNamed(routines.entries, id);
	const fallback = routines.processFallback;
	return own != "" || fallback == null ? own : inPlaceNamed(fallback, id);
}

export function lookupHostIn(routines: HostRoutines | null, name: string): HostEntry | null {
	if (routines == null) return null;
	if (routines.entries.has(name)) return routines.entries.get(name)!;
	const fallback = routines.processFallback;
	return fallback != null && fallback.has(name) ? fallback.get(name)! : null;
}

const UNRECORDED_PURE_HOSTS: readonly string[] = ["msMetaGetImpl", "msBuildOption", "msBuildGlob", "msBuildMscExe", "msBuildSystemIntegration"];

export function noteComptimeHostCall(routines: HostRoutines | null, capability: HostCapability, name: string): void {
	if (routines != null && (capability != HostCapability.Pure || UNRECORDED_PURE_HOSTS.includes(name))) routines.unrecordedCalls += 1;
}

export function hostEntryAllowedInRestrictedMode(entry: HostEntry): boolean {
	return entry.capability == HostCapability.Pure || entry.capability == HostCapability.FileRead;
}

export function routeHostFnThroughSystem(name: string): void {
	const entry = _registry.entries.get(name);
	if (entry == null) throw new Error(`no host function '${name}' to route through the system`);
	entry.viaSystem = true;
}

export function hostEntryAllowedInSandbox(entry: HostEntry): boolean {
	return entry.viaSystem || entry.capability == HostCapability.Pure || entry.capability == HostCapability.Local;
}

export function hostEntrySpawnsChild(entry: HostEntry): boolean {
	return entry.capability == HostCapability.ChildProcess;
}

export function hostRegistrySize(): number {
	return _registry.entries.size;
}

// --- Host raise ---
// A routine raises on the call it serves: the VM's check after the call takes it.

export function raiseFromHost(call: HostCall, message: string, fatal: boolean): void {
	call.hostRaise = message;
	call.hostRaiseFatal = fatal;
	call.hostRaised = true;
}

export function hostRaiseIsFatal(vm: RaiserVM): boolean {
	return vm.hostRaiseFatal;
}

export function takeHostRaise(vm: RaiserVM): string | null {
	const message = vm.hostRaise;
	vm.hostRaise = null;
	vm.hostRaiseFatal = false;
	vm.hostRaised = false;
	return message;
}

// Test-only: reset state between test runs.
export function _resetHostRegistryForTests(): void {
	for (const name of _registry.entries.keys()) {
		const entry = _registry.entries.get(name)!;
		entry.live = false;
		entry.leaf = false;
	}
	_registry.entries.clear();
}

// --- Tests ---

import { raiserInt, RaiserValueKind, heapStringText, createArrayHeap } from "./value";
import { createVM } from "./vm";
import { createRaiserModule, raiserConstString } from "./module";

function testCall(): HostCall {
	return createVM(createRaiserModule("host", [], -1), null);
}

function loaded(): HostRoutines {
	return fallBackToProcessRoutines(createHostRoutines());
}

test "a compile's table reads only its own routines, and a loaded program's also those registered process-wide" {
	_resetHostRegistryForTests();
	registerHostFn("processOnly", (call: HostCall, args: RaiserValue[]): RaiserValue => raiserInt(1));
	const compiling = createHostRoutines();
	assert lookupHostIn(compiling, "processOnly") == null;
	assert lookupHostIn(null, "processOnly") == null;
	assert lookupHostIn(loaded(), "processOnly") != null;
	declareHostRoutine(compiling, "processOnly", "");
	assert lookupHostIn(compiling, "processOnly")!.declared;
	_resetHostRegistryForTests();
}

test "an in-place routine is named from the table that reads it" {
	_resetHostRegistryForTests();
	registerHostFn("placed", (call: HostCall, args: RaiserValue[]): RaiserValue => raiserNil());
	const routines = loaded();
	const entry = lookupHostIn(routines, "placed")!;
	placeHostEntryInPlace(entry, (call: HostCall): void => {});
	assert inPlaceHostName(routines, entry.inPlace) == "placed";
	assert inPlaceHostName(createHostRoutines(), entry.inPlace) == "";
	_resetHostRegistryForTests();
}

test "register and lookup host fn" {
	_resetHostRegistryForTests();
	const echoFn: RaiserHostFn = (call: HostCall, args: RaiserValue[]): RaiserValue => {
		return args[0];
	};
	registerHostFn("echo", echoFn);
	const entry = lookupHostIn(loaded(), "echo");
	assert entry != null;
	const call = testCall();
	const result = entry!.fn(call, [raiserConstString(call.mod, "hello")]);
	assert result.kind == RaiserValueKind.String;
	assert heapStringText(createArrayHeap(), result) == "hello";
}

test "each table counts the compile-time host calls with no recorded input that reach it" {
	const a = createHostRoutines();
	const b = createHostRoutines();
	noteComptimeHostCall(a, HostCapability.Pure, "msBuildOption");
	noteComptimeHostCall(a, HostCapability.FileRead, "msFsReadFile");
	noteComptimeHostCall(a, HostCapability.Pure, "msMathSqrt");
	noteComptimeHostCall(null, HostCapability.Unsafe, "msProcessSpawn");
	assert a.unrecordedCalls == 2 && b.unrecordedCalls == 0;
}

test "lookup missing returns null" {
	_resetHostRegistryForTests();
	assert lookupHostIn(loaded(), "nonexistent") == null;
}

test "registry size tracks entries" {
	_resetHostRegistryForTests();
	assert hostRegistrySize() == 0;
	const fn1: RaiserHostFn = (call: HostCall, args: RaiserValue[]): RaiserValue => args[0];
	const fn2: RaiserHostFn = (call: HostCall, args: RaiserValue[]): RaiserValue => args[0];
	registerHostFn("a", fn1);
	registerHostFn("b", fn2);
	assert hostRegistrySize() == 2;
}

test "re-registration overwrites" {
	_resetHostRegistryForTests();
	const fnA: RaiserHostFn = (call: HostCall, args: RaiserValue[]): RaiserValue => raiserInt(1);
	const fnB: RaiserHostFn = (call: HostCall, args: RaiserValue[]): RaiserValue => raiserInt(2);
	registerHostFn("dup", fnA);
	registerHostFn("dup", fnB);
	assert hostRegistrySize() == 1;
	const first = lookupHostIn(loaded(), "dup")!;
	registerHostFn("dup", fnA);
	assert first.fn(testCall(), []).intVal == 1;
	assert lookupHostIn(loaded(), "dup")!.fn(testCall(), []).intVal == 1;
	registerHostFn("dup", fnB);
	assert first.fn(testCall(), []).intVal == 2;
	assert first.live;
	_resetHostRegistryForTests();
	assert !first.live;
	assert lookupHostIn(loaded(), "dup") == null;
}

test "restricted host access allows only classified pure and file-read hosts" {
	_resetHostRegistryForTests();
	const fn: RaiserHostFn = (call: HostCall, args: RaiserValue[]): RaiserValue => raiserInt(args.length);
	registerHostFn("unsafe", fn);
	registerHostFn("pure", fn, HostCapability.Pure);
	registerHostFn("read", fn, HostCapability.FileRead);
	assert !hostEntryAllowedInRestrictedMode(lookupHostIn(loaded(), "unsafe")!);
	assert hostEntryAllowedInRestrictedMode(lookupHostIn(loaded(), "pure")!);
	assert hostEntryAllowedInRestrictedMode(lookupHostIn(loaded(), "read")!);
	assert lookupHostIn(loaded(), "missing") == null;
}

