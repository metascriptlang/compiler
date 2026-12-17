// Raiser VM — run context: the module to run, its settings, and the record of the last run

import {
	RaiserValue, RaiserConst, raiserNil, raiserInt,
	RaiserArrayHeap, createArrayHeap,
	RaiserObjectHeap, createStructHeap
} from "./value";
import { RaiserModule, makeTestModule } from "./module";
import { RaiserOpcode, RaiserInstruction, raiserABC, raiserABx } from "./bytecode";
import { RaiserVM, createVM, execLoop, vmDumpStack, vmOrphanFailures } from "./vm";
import { RaiserPrintSink } from "./marshal";
import { HostRoutines } from "./hostRegistry";

// --- Context ---

export interface RaiserContext {
	mod: RaiserModule;
	hasModule: boolean;
	lastResult: RaiserValue;
	lastOutput: string;
	arrayHeap: RaiserArrayHeap;
	objectHeap: RaiserObjectHeap;
	lastError: string;
	comptime: boolean;
	auditLedger: boolean;
	orphanFailures: string[];   // futures that failed with nobody reading them
	programArgv: string[] | null;   // the program's `argv`; null leaves the host's own argv visible
	selfCommand: string[] | null;   // the command that starts the program again; null when the run has none
	printSink: RaiserPrintSink | null;
	sinkOnly: boolean;   // the VM's `sinkOnly`
	vm: RaiserVM | null;   // the VM of the last execute, kept so a host can call into it
	restrictedSource: string;   // non-empty: the whole run may call only pure and file-read hosts, and errors name this source
	hostTurns: boolean;   // the embedding host drives the event loop (vm.ms `hostTurns`)
	routines: HostRoutines | null;   // the host routine table the VM reads
}

export function createContext(routines: HostRoutines | null, comptime: boolean = true): RaiserContext {
	const haltCode: RaiserInstruction[] = [raiserABC(RaiserOpcode.Halt, 0, 0, 0)];
	const haltConsts: RaiserConst[] = [raiserNil()];
	const emptyMod = makeTestModule(haltCode, haltConsts);
	const nilResult = raiserNil();
	const arrayHeap = createArrayHeap();
	const objectHeap = createStructHeap();
	const orphanFailures: string[] = [];
	return { mod: emptyMod, hasModule: false, lastResult: nilResult, lastOutput: "", arrayHeap, objectHeap, lastError: "", comptime, auditLedger: true, orphanFailures, programArgv: null, selfCommand: null, printSink: null, sinkOnly: false, vm: null, restrictedSource: "", hostTurns: false, routines };
}

export function load(ctx: RaiserContext, mod: RaiserModule): void {
	ctx.mod = mod;
	ctx.hasModule = true;
}

export function execute(ctx: RaiserContext): boolean {
	if (!ctx.hasModule) return false;
	const vm = createVM(ctx.mod, ctx.routines, ctx.comptime);
	vm.auditLedger = ctx.auditLedger;
	vm.programArgv = ctx.programArgv;
	vm.selfCommand = ctx.selfCommand;
	vm.printSink = ctx.printSink;
	vm.sinkOnly = ctx.sinkOnly;
	vm.hostCallsRestricted = ctx.restrictedSource != "";
	vm.hostPolicySource = ctx.restrictedSource;
	vm.hostTurns = ctx.hostTurns;
	execLoop(vm);
	ctx.vm = vm;
	ctx.lastResult = vm.exitValue;
	ctx.lastOutput = vm.output;
	ctx.arrayHeap = vm.arrayHeap;
	ctx.objectHeap = vm.objectHeap;
	ctx.orphanFailures = vmOrphanFailures(vm);
	if (vm.error != "") {
		ctx.lastError = `${vm.error}\n${vmDumpStack(vm)}`;
		return false;
	}
	ctx.lastError = "";
	return true;
}

// --- Tests ---
test "create + load + execute" {
	const ctx = createContext(null);
	const mod = makeTestModule(
		[raiserABx(RaiserOpcode.LoadConst, 0, 0), raiserABC(RaiserOpcode.Halt, 0, 0, 0)],
		[raiserInt(42)]
	);
	load(ctx, mod);
	execute(ctx);
	assert ctx.lastResult.intVal == 42;
}

test "execute without load returns false" {
	const ctx = createContext(null);
	const ok = execute(ctx);
	assert !ok;
}

test "load replaces module" {
	const ctx = createContext(null);
	const mod1 = makeTestModule(
		[raiserABx(RaiserOpcode.LoadConst, 0, 0), raiserABC(RaiserOpcode.Halt, 0, 0, 0)],
		[raiserInt(10)]
	);
	const mod2 = makeTestModule(
		[raiserABx(RaiserOpcode.LoadConst, 0, 0), raiserABC(RaiserOpcode.Halt, 0, 0, 0)],
		[raiserInt(20)]
	);
	load(ctx, mod1);
	execute(ctx);
	assert ctx.lastResult.intVal == 10;

	load(ctx, mod2);
	execute(ctx);
	assert ctx.lastResult.intVal == 20;
}

test "output captured" {
	const ctx = createContext(null);
	const mod = makeTestModule(
		[
			raiserABx(RaiserOpcode.LoadConst, 0, 0),
			raiserABC(RaiserOpcode.Print, 0, 0, 0),
			raiserABC(RaiserOpcode.Halt, 0, 0, 0),
		],
		[raiserInt(99)]
	);
	load(ctx, mod);
	execute(ctx);
	assert ctx.lastOutput == "99\n";
}

test "error propagates with stack trace" {
	const ctx = createContext(null);
	const mod = makeTestModule(
		[
			raiserABx(RaiserOpcode.LoadConst, 0, 0),
			raiserABx(RaiserOpcode.LoadConst, 1, 1),
			raiserABC(RaiserOpcode.DivI64, 2, 0, 1),
			raiserABC(RaiserOpcode.Halt, 2, 0, 0),
		],
		[raiserInt(10), raiserInt(0)]
	);
	load(ctx, mod);
	const ok = execute(ctx);
	assert !ok;
	assert ctx.lastError.length > 0;
}
