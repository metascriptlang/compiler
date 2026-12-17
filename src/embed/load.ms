// The load-only entry: check a saved Raiser program and run its module bodies, linking no parser, checker or transform.

import { RaiserContext, createContext, load, execute } from "../raiser/context";
import { LoadError, LoadErrorKind, LoadedArtifact, readArtifactOver, reloadRaiserArtifact, unservedHost } from "../raiser/artifact";
import { RaiserChunk, RaiserChunkLink, RaiserChunkSet, RaiserProgramRecord, linkChunks } from "../raiser/chunk";
import { RaiserModule } from "../raiser/module";
import { RaiserPrintSink } from "../raiser/marshal";
import { RaiserRegistry, registryOf, runningTables, changedCalls, commitLink, rollbackLink } from "../raiser/registry";
import { RaiserVM, RaiserModuleStatus, vmCallHeld, vmReleaseRun } from "../raiser/vm";
import { RAISER_RUNTIME_FINGERPRINT, RAISER_RUNTIME_OS } from "../raiser/fingerprint";
import { closeHostChildren } from "../raiser/hostTable";
import { HostRoutines } from "../raiser/hostRegistry";

export { LoadError, LoadErrorKind, LoadedArtifact } from "../raiser/artifact";

export interface LoadedRun {
	run: RaiserContext;
	artifact: LoadedArtifact;
	registry: RaiserRegistry;
}

export interface Swap {
	reloaded: string[];   // the chunks it read, checked and published
	reset: string[];      // module variables whose type changed: new storage, initialized again
}

let runtimeOs: string = RAISER_RUNTIME_OS;

// Loads from now on check programs against `os`, as a runtime compiled for it would; returns the OS it replaces.
export function _setRuntimeOsForTests(os: string): string {
	const was = runtimeOs;
	runtimeOs = os;
	return was;
}

// A danger build drops the run-time checks a loaded program leans on (closure signatures, slot masks), so it loads none.
export function loadsPrograms(): boolean {
	when (mode == "danger") { return false; }
	return true;
}

// `print` takes each line the program prints; the VM keeps none of them.
function runRead(read: Result<LoadedArtifact, LoadError>, argv: string[], print: RaiserPrintSink, routines: HostRoutines): Result<LoadedRun, LoadError> {
	if (!read.ok) return Result.err(read.error);
	let ls: RaiserChunkLink | null = null;
	try {
		ls = linkChunks(read.value.set);
	} catch (e) {
		return Result.err({ kind: LoadErrorKind.Malformed, message: `the chunks do not link: ${e.message}` });
	}
	return Result.ok(started(ls!.module, registryOf(ls!, read.value), argv, print, routines));
}

function started(mod: RaiserModule, reg: RaiserRegistry, argv: string[], print: RaiserPrintSink, routines: HostRoutines): LoadedRun {
	const ctx = createContext(routines, false);
	ctx.programArgv = argv;
	ctx.hostTurns = true;
	ctx.printSink = print;
	ctx.sinkOnly = true;
	load(ctx, mod);
	execute(ctx);
	closeHostChildren(routines);
	if (ctx.vm != null) reg.vms.push(ctx.vm!);
	return { run: ctx, artifact: reg.artifact, registry: reg };
}

function refusedHere(): LoadError | null {
	if (!loadsPrograms()) return { kind: LoadErrorKind.DangerBuild, message: "this runtime is a --danger build, which loads no saved program" };
	return null;
}

export function runSavedProgram(bytes: uint8[], argv: string[], print: RaiserPrintSink, routines: HostRoutines): Result<LoadedRun, LoadError> {
	const refused = refusedHere();
	if (refused != null) return Result.err(refused!);
	return runRead(readArtifactOver(bytes, RAISER_RUNTIME_FINGERPRINT, runtimeOs, null, routines), argv, print, routines);
}

// A changed program for `running` in a fresh VM: only the chunks it changed are read and checked, and its module bodies run anew.
export function rerunSavedProgram(bytes: uint8[], argv: string[], running: LoadedArtifact, print: RaiserPrintSink, routines: HostRoutines): Result<LoadedRun, LoadError> {
	const refused = refusedHere();
	if (refused != null) return Result.err(refused!);
	return runRead(reloadRaiserArtifact(bytes, RAISER_RUNTIME_FINGERPRINT, runtimeOs, running, routines), argv, print, routines);
}

export function spawnSavedRun(from: LoadedRun, argv: string[], print: RaiserPrintSink, routines: HostRoutines): Result<LoadedRun, LoadError> {
	const refused = refusedHere();
	if (refused != null) return Result.err(refused!);
	const vm = from.run.vm;
	if (vm == null || !from.registry.vms.includes(vm!)) return Result.err({ kind: LoadErrorKind.Init, message: "the program has no running VM to share" });
	const unserved = unservedHost(from.registry.artifact.hosts, routines);
	if (unserved != "") return Result.err({ kind: LoadErrorKind.UnknownHost, message: unserved });
	return Result.ok(started(vm!.mod, from.registry, argv, print, routines));
}

export function leaveSavedProgram(reg: RaiserRegistry, run: RaiserContext): void {
	if (run.vm == null) return;
	const at = reg.vms.indexOf(run.vm!);
	if (at >= 0) reg.vms.splice(at, 1);
}

function allChunks(set: RaiserChunkSet): RaiserChunk[] {
	const all = set.chunks.slice(0);
	all.push(set.program);
	return all;
}

function chunkNamed(set: RaiserChunkSet, id: string): RaiserChunk | null {
	for (const c of allChunks(set)) if (c.id == id) return c;
	return null;
}

function sameRecords(a: RaiserProgramRecord[], b: RaiserProgramRecord[]): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) {
		if (a[i].name != b[i].name || a[i].hasTLA != b[i].hasTLA || a[i].requested.join(",") != b[i].requested.join(",")) return false;
		if ((a[i].init < 0) != (b[i].init < 0)) return false;
	}
	return true;
}

// A class, interface or struct whose fields changed: objects of the old layout may be alive (docs/HCR.md §TypeInfo
// across reloads), so "" only when none did.
function changedLayout(before: RaiserChunkSet, after: RaiserChunkSet, fresh: boolean[]): string {
	const all = allChunks(after);
	for (let i = 0; i < all.length; i += 1) {
		if (!fresh[i]) continue;
		const old = chunkNamed(before, all[i].id);
		if (old == null) continue;
		for (const layout of all[i].layouts) {
			for (const held of old!.layouts) {
				if (held.name == layout.name && held.key != layout.key) return `the layout of type '${layout.name}' in module '${all[i].id}' changed`;
			}
		}
	}
	return "";
}

function sourceName(symbol: string): string {
	const hash = symbol.lastIndexOf("#");
	return hash > 0 ? symbol.slice(0, hash) : symbol;
}

// Module variables a reload gives new storage because their type changed.
function resetVariables(before: RaiserChunkSet, after: RaiserChunkSet, fresh: boolean[]): string[] {
	const reset: string[] = [];
	const all = allChunks(after);
	for (let i = 0; i < all.length; i += 1) {
		if (!fresh[i]) continue;
		const old = chunkNamed(before, all[i].id);
		if (old == null) continue;
		for (const g of all[i].globals) {
			if (g.copyKey != "" || g.symbol.endsWith("/guard") || g.symbol == "__loaded") continue;
			for (const held of old!.globals) {
				if (held.copyKey == "" && held.symbol == g.symbol && held.key != g.key) reset.push(`${all[i].id}.${sourceName(g.symbol)}`);
			}
		}
	}
	return reset;
}

function placedAt(reg: RaiserRegistry, c: RaiserChunk, local: int32): int32 {
	const held = reg.placed.get(c.id);
	return held != null && local >= 0 && local < held!.length ? held![local] : -1;
}

// Runs one routine of the program from the host, "" or what stopped it.
function runRoutine(vm: RaiserVM, index: int32): string {
	vmCallHeld(vm, index, [], []);
	const failed = vm.error;
	vmReleaseRun(vm);
	return failed;
}

interface HandlerFailure {
	module: string;
	error: string;
}

// Runs the before- or after-reload handlers of the first `count` chunks of `set`, in load order; the chunk whose
// handler threw and what it threw, or null.
function failingHandler(vm: RaiserVM, reg: RaiserRegistry, set: RaiserChunkSet, before: boolean, count: int32): HandlerFailure | null {
	const all = allChunks(set);
	for (let i = 0; i < count && i < all.length; i += 1) {
		for (const local of before ? all[i].beforeReload : all[i].afterReload) {
			const index = placedAt(reg, all[i], local);
			if (index < 0) continue;
			const error = runRoutine(vm, index);
			if (error != "") return { module: all[i].id, error };
		}
	}
	return null;
}

function resumeFailure(resumed: HandlerFailure | null): string {
	return resumed != null ? `; resuming then failed in the after-reload handler of module '${resumed.module}': ${resumed.error}` : "";
}

function chunkIndex(set: RaiserChunkSet, id: string): int32 {
	const all = allChunks(set);
	for (let i = 0; i < all.length; i += 1) if (all[i].id == id) return i as int32;
	return -1;
}

// A module reached only through import() whose body has not run yet keeps waiting for it.
function awaitsFirstImport(vm: RaiserVM, mod: RaiserModule, initIndex: int32): boolean {
	for (let r = 0; r < mod.records.length; r += 1) {
		if (mod.records[r].init == initIndex) return vm.sched.modules.states[r].status != RaiserModuleStatus.Evaluated;
	}
	return false;
}

function refusal(kind: LoadErrorKind, message: string): Result<Swap, LoadError> {
	return Result.err({ kind, message });
}

// A changed program swapped into the VM that runs `running` (docs/HCR.md §Per-symbol registry, §Host runtime): only
// its changed chunks are read; every module variable keeps its value, a new one is initialized, and a routine already
// called, held or running continues in its newest body at its next call. Handlers quiesce the old generation and
// resume the new one. A refusal, or a handler or initializer that throws, leaves the running program as it was. `print`
// takes each line the handlers and initializers print.
export function swapSavedProgram(bytes: uint8[], running: LoadedRun, print: RaiserPrintSink): Result<Swap, LoadError> {
	const refused = refusedHere();
	if (refused != null) return Result.err(refused!);
	const vm = running.run.vm;
	const reg = running.registry;
	if (vm == null || !reg.vms.includes(vm!)) return refusal(LoadErrorKind.Init, "the running program has no VM to reload into");
	const read = reloadRaiserArtifact(bytes, RAISER_RUNTIME_FINGERPRINT, runtimeOs, reg.artifact, vm!.routines);
	if (!read.ok) return Result.err(read.error);
	const next = read.value;
	const before = reg.artifact.set;
	const unchanged = new HashSet<string>();
	const reloaded: string[] = [];
	for (let i = 0; i < next.ids.length; i += 1) {
		if (next.fresh[i]) reloaded.push(next.ids[i]);
		else unchanged.add(next.ids[i]);
	}
	if (reloaded.length == 0) return Result.ok({ reloaded, reset: [] });
	if (!sameRecords(before.records, next.set.records)) return refusal(LoadErrorKind.RestartRequired, "the modules the program imports with import() changed");
	const layout = changedLayout(before, next.set, next.fresh);
	if (layout != "") return refusal(LoadErrorKind.RestartRequired, layout);
	let ls: RaiserChunkLink | null = null;
	try {
		ls = linkChunks(next.set, runningTables(reg, vm!.mod, vm!.globals.length as int32, unchanged));
	} catch (e) {
		return refusal(LoadErrorKind.Malformed, `the chunks do not link: ${e.message}`);
	}
	const calls = changedCalls(reg, vm!.mod, ls!);
	if (calls != "") return refusal(LoadErrorKind.RestartRequired, calls);
	const reset = resetVariables(before, next.set, next.fresh);

	const vms = reg.vms.slice(0);
	const sink = vm!.printSink;
	vm!.printSink = print;
	try {
		const known = allChunks(before).length as int32;
		for (let v = 0; v < vms.length; v += 1) {
			const quiesced = failingHandler(vms[v], reg, before, true, known);
			if (quiesced == null) continue;
			let resumed = failingHandler(vms[v], reg, before, false, chunkIndex(before, quiesced.module));
			for (let w = 0; w < v && resumed == null; w += 1) resumed = failingHandler(vms[w], reg, before, false, known);
			return refusal(LoadErrorKind.Rejected, `the before-reload handler of module '${quiesced.module}' threw: ${quiesced.error}${resumeFailure(resumed)}`);
		}
		const pub = commitLink(reg, vm!.mod, ls!, unchanged);
		let failed: HandlerFailure | null = null;
		let initFailed = false;
		const all = allChunks(next.set);
		for (let v = 0; v < vms.length && failed == null; v += 1) {
			for (let i = 0; i < all.length - 1 && failed == null; i += 1) {
				if (!next.fresh[i] || all[i].init < 0) continue;
				const index = placedAt(reg, all[i], all[i].init);
				if (index < 0 || awaitsFirstImport(vms[v], vm!.mod, index)) continue;
				const error = runRoutine(vms[v], index);
				if (error != "") {
					failed = { module: all[i].id, error };
					initFailed = true;
				}
			}
			if (failed == null) failed = failingHandler(vms[v], reg, next.set, false, all.length as int32);
		}
		if (failed == null) {
			reg.artifact = next;
			running.artifact = next;
			return Result.ok({ reloaded, reset });
		}
		rollbackLink(reg, vm!.mod, pub);
		let resumed: HandlerFailure | null = null;
		for (let v = 0; v < vms.length && resumed == null; v += 1) resumed = failingHandler(vms[v], reg, before, false, known);
		return refusal(LoadErrorKind.Rejected, `the ${initFailed ? "initializer" : "after-reload handler"} of module '${failed.module}' threw: ${failed.error}; rolled back ${reloaded.join(",")}${resumeFailure(resumed)}`);
	} finally {
		vm!.printSink = sink;
	}
}
