// Raiser VM — Host routine tables
//
// Each VM reads the host routines of one table (`HostRoutines`): the runtime
// bridges (raiser/hostTable.ms `registerRuntimeHosts`) and the compiler's meta
// bridges are registered into it, with the slots those bridges keep between
// calls, and an embedder adds its routines to its interpreter's table.
// The process registry below holds only what `registerHostFn` and the
// deprecated process-wide `implementRoutine` overloads put there; a table
// lookup falls back to it until those overloads go.
//
import { RaiserValue, RaiserObjectHeap, RaiserArrayHeap, createStructHeap, createArrayHeap, raiserNil } from "./value";
import { Atomic } from "std/atomic";
import { RaiserInPlaceHostFn } from "./vm";
import { ChildCore } from "std/process/native";
import { ZipReader, ZipWriter } from "std/compress/zip";

// Every registered host call has this shape. Wrappers handle per-native
// type-specific marshalling internally.
export type RaiserHostFn = (args: RaiserValue[]) => RaiserValue;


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
export interface HostSlots {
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

export function createHostSlots(): HostSlots {
	return { lastFsErrno: 0, spawnStdout: "", spawnStderr: "", spawnExitCode: 0, spawnSignal: 0, spawnOk: 0, spawnPipeOk: 1, spawnErrno: 0, children: [], zipReaders: [], zipWriters: [], compileTime: null };
}

export interface HostRoutines {
	entries: Map<string, HostEntry>;
	stamp: int32;
	slots: HostSlots;
	runtimeLoaded: boolean;  // registerRuntimeHosts filled it
}

let _routineStamps = Atomic.create<int32>(0);
let _activeRoutines: HostRoutines | null = null;

function nextRoutineStamp(): int32 {
	return _routineStamps.fetchAdd(1 as int32) + 1;
}

export function createHostRoutines(): HostRoutines {
	return { entries: new Map<string, HostEntry>(), stamp: nextRoutineStamp(), slots: createHostSlots(), runtimeLoaded: false };
}

export function setActiveHostRoutines(routines: HostRoutines | null): void {
	_activeRoutines = routines;
}

export function activeHostRoutines(): HostRoutines | null {
	return _activeRoutines;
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
	const entry = addHostRoutine(routines, name, (args: RaiserValue[]): RaiserValue => raiserNil(), signature);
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
	const own = routines != null ? inPlaceNamed(routines.entries, id) : "";
	return own != "" ? own : inPlaceNamed(_registry.entries, id);
}

export function lookupHostIn(routines: HostRoutines | null, name: string): HostEntry | null {
	if (routines != null && routines.entries.has(name)) return routines.entries.get(name)!;
	if (!_registry.entries.has(name)) return null;
	return _registry.entries.get(name)!;
}

export function lookupHost(name: string): HostEntry | null {
	return lookupHostIn(_activeRoutines, name);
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

// --- Active VM heaps ---
// A boxed bridge receives RaiserValue args with no VM, so vmHandleCallHost
// publishes the executing VM's heaps here before it and restores the previous
// pair after, which leaves the outer VM's heaps active when a bridge that ran a
// nested VM resumes. An in-place bridge reads only the VM it is handed: nothing
// is published for it, so its calls save and restore nothing.

let _activeObjectHeap: RaiserObjectHeap | null = null;
let _activeArrayHeap: RaiserArrayHeap | null = null;
let _activeProgramArgv: string[] | null = null;
let _activeSelfCommand: string[] | null = null;

export function setActiveHostHeaps(objHeap: RaiserObjectHeap | null, arrHeap: RaiserArrayHeap | null): void {
	_activeObjectHeap = objHeap;
	_activeArrayHeap = arrHeap;
}

export function activeHostObjectHeap(): RaiserObjectHeap | null {
	return _activeObjectHeap;
}

export function activeHostArrayHeap(): RaiserArrayHeap | null {
	return _activeArrayHeap;
}

export function hostStateActive(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, programArgv: string[] | null, selfCommand: string[] | null): boolean {
	return _activeObjectHeap == objHeap && _activeArrayHeap == arrHeap && _activeProgramArgv == programArgv && _activeSelfCommand == selfCommand;
}

let _hostRaise: string | null = null;
let _hostRaiseFatal: boolean = false;
let _hostRaised: boolean = false;

export function raiseFromHost(message: string, fatal: boolean): void {
	_hostRaise = message;
	_hostRaiseFatal = fatal;
	_hostRaised = true;
}

export function hostRaised(): boolean {
	return _hostRaised;
}

export function hostRaiseIsFatal(): boolean {
	return _hostRaiseFatal;
}

export function takeHostRaise(): string | null {
	const message = _hostRaise;
	_hostRaise = null;
	_hostRaiseFatal = false;
	_hostRaised = false;
	return message;
}

export function setActiveProgramArgv(programArgv: string[] | null): void {
	_activeProgramArgv = programArgv;
}

export function activeProgramArgv(): string[] | null {
	return _activeProgramArgv;
}

export function setActiveSelfCommand(command: string[] | null): void {
	_activeSelfCommand = command;
}

export function activeSelfCommand(): string[] | null {
	return _activeSelfCommand;
}

// Test-only: reset state between test runs.
export function _resetHostRegistryForTests(): void {
	for (const name of _registry.entries.keys()) {
		const entry = _registry.entries.get(name)!;
		entry.live = false;
		entry.leaf = false;
	}
	_registry.entries.clear();
	_activeObjectHeap = createStructHeap();
	_activeArrayHeap = createArrayHeap();
	_activeProgramArgv = null;
	_activeSelfCommand = null;
	_hostRaise = null;
	_hostRaiseFatal = false;
	_hostRaised = false;
}

// --- Tests ---

import { raiserConstString, raiserInt, RaiserValueKind, heapStringText } from "./value";

test "register and lookup host fn" {
	_resetHostRegistryForTests();
	const echoFn: RaiserHostFn = (args: RaiserValue[]): RaiserValue => {
		return args[0];
	};
	registerHostFn("echo", echoFn);
	const entry = lookupHost("echo");
	assert entry != null;
	const result = entry!.fn([raiserConstString("hello")]);
	assert result.kind == RaiserValueKind.String;
	assert heapStringText(createArrayHeap(), result) == "hello";
}

test "lookup missing returns null" {
	_resetHostRegistryForTests();
	assert lookupHost("nonexistent") == null;
}

test "registry size tracks entries" {
	_resetHostRegistryForTests();
	assert hostRegistrySize() == 0;
	const fn1: RaiserHostFn = (args: RaiserValue[]): RaiserValue => args[0];
	const fn2: RaiserHostFn = (args: RaiserValue[]): RaiserValue => args[0];
	registerHostFn("a", fn1);
	registerHostFn("b", fn2);
	assert hostRegistrySize() == 2;
}

test "re-registration overwrites" {
	_resetHostRegistryForTests();
	const fnA: RaiserHostFn = (args: RaiserValue[]): RaiserValue => raiserInt(1);
	const fnB: RaiserHostFn = (args: RaiserValue[]): RaiserValue => raiserInt(2);
	registerHostFn("dup", fnA);
	registerHostFn("dup", fnB);
	assert hostRegistrySize() == 1;
	const first = lookupHost("dup")!;
	registerHostFn("dup", fnA);
	assert first.fn([]).intVal == 1;
	assert lookupHost("dup")!.fn([]).intVal == 1;
	registerHostFn("dup", fnB);
	assert first.fn([]).intVal == 2;
	assert first.live;
	_resetHostRegistryForTests();
	assert !first.live;
	assert lookupHost("dup") == null;
}

test "restricted host access allows only classified pure and file-read hosts" {
	_resetHostRegistryForTests();
	const fn: RaiserHostFn = (args: RaiserValue[]): RaiserValue => raiserInt(args.length);
	registerHostFn("unsafe", fn);
	registerHostFn("pure", fn, HostCapability.Pure);
	registerHostFn("read", fn, HostCapability.FileRead);
	assert !hostEntryAllowedInRestrictedMode(lookupHost("unsafe")!);
	assert hostEntryAllowedInRestrictedMode(lookupHost("pure")!);
	assert hostEntryAllowedInRestrictedMode(lookupHost("read")!);
	assert lookupHost("missing") == null;
}

test "active host heaps publish and read back" {
	const oh = createStructHeap();
	const ah = createArrayHeap();
	setActiveHostHeaps(oh, ah);
	assert activeHostObjectHeap() != null;
	assert activeHostArrayHeap() != null;
}

test "active program argv publishes, reads back and resets" {
	_resetHostRegistryForTests();
	assert activeProgramArgv() == null;
	setActiveProgramArgv(["tool.ms", "a"]);
	const got = activeProgramArgv();
	assert got != null;
	if (got != null) {
		assert got.length == 2;
		assert got[1] == "a";
	}
	_resetHostRegistryForTests();
	assert activeProgramArgv() == null;
}
