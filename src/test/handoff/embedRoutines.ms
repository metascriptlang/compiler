import {
	Interpreter, RaiserValue, RaiserVM, HostCall, System,
	createInterpreter, evalModule, selectRoutine, callRoutine, machineSystem,
	implementRoutine, implementRoutineInPlace, runDueTimers, runReadyWork, nextTimerDelayMs, nextTimerDueMs, pendingHostPromises,
	boxString, boxVoid, unboxInt, boxInt, boxFloat, hostValue, hostString, hostArgInt, hostReturnInt, hostReturnFloat,
	HostPromise, hostPromise, hostPromiseValue, resolveHostPromise, rejectHostPromise,
} from "../../embed/index";
import { compileRaiser, runRaiser } from "../../compiler/compile";
import { HOST_PROMISE_POLL_MS } from "../../raiser/vm";
import { newCliOptions } from "../../compiler/options";
import { HostRoutines, HostCapability, createHostRoutines, storeHostIn } from "../../raiser/hostRegistry";
import { resolveRuntimeDir } from "../../utils/path";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const GUEST = `extern function greet(n: int32): string from "embedRoutines.greet";\n`
	+ `extern function scaled(n: int32): int32 from "embedRoutines.scaled";\n`
	+ `export function say(n: int32): string { return \`\${greet(n)} \${scaled(n)}\`; }\n`
	+ `console.log(say(1));\n`;

function guestFile(source: string = GUEST): string {
	const dir = tmpDir() + "/ms-embedRoutines-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	const file = dir + "/main.ms";
	if (!writeFile(file, source).ok) throw new Error(`cannot write ${file}`);
	return file;
}

function opened(system: System | null): Interpreter {
	const created = createInterpreter(resolveRuntimeDir(), [], system);
	if (!created.ok) throw new Error(created.error);
	return created.value;
}

function given(interp: Interpreter, label: string, factor: int32): Interpreter {
	implementRoutine(interp, "embedRoutines.greet", (call: HostCall, args: RaiserValue[]): RaiserValue => boxString(call, `${label} ${unboxInt(args[0])}`));
	implementRoutineInPlace(interp, "embedRoutines.scaled", (call: HostCall): void => { hostReturnInt(call, hostArgInt(call, 0) * factor); });
	return interp;
}

function evaluated(interp: Interpreter, file: string): string {
	const r = evalModule(interp, file);
	return r.ok ? r.value.output : `refused: ${r.error[0].message}`;
}

function said(interp: Interpreter, n: int32): string {
	const routine = selectRoutine(interp, "say");
	if (!routine.ok) return `unselected: ${routine.error}`;
	const r = callRoutine(interp, routine.value, [hostValue(boxInt(n))]);
	return r.ok ? r.value.text() : `failed: ${r.error}`;
}

function refusedByName(output: string): boolean {
	return output.startsWith("refused: ") && (output.includes("'embedRoutines.greet'") || output.includes("'embedRoutines.scaled'"));
}

test "a guest calls the routines its interpreter was given, and another interpreter's guest is refused them by name, in both opening orders" {
	for (const system of [null, machineSystem()]) {
		const file = guestFile();
		const first = given(opened(system), "first", 10);
		assert evaluated(first, file) == "first 1 10\n", evaluated(first, file);
		const bare = evaluated(opened(system), file);
		assert refusedByName(bare), bare;
		assert said(first, 2) == "first 2 20", said(first, 2);

		const bareFirst = evaluated(opened(system), file);
		assert refusedByName(bareFirst), bareFirst;
		const later = given(opened(system), "later", 100);
		assert evaluated(later, file) == "later 1 100\n", evaluated(later, file);
		assert said(later, 3) == "later 3 300", said(later, 3);
		removeAll(file.slice(0, file.lastIndexOf("/")));
	}
}

const SIGNING_GUEST = `import { randomBytesSync, toHex } from "std/crypto";\n`
	+ `import { Ed25519PrivateKey, sign } from "std/crypto/ed25519";\n`
	+ `const seed = new Array<uint8>(32);\n`
	+ `for (let i = 0; i < 32; i++) seed[i] = i as uint8;\n`
	+ `const drawn = randomBytesSync(8);\n`
	+ `console.log(drawn.ok ? drawn.value.length : -1);\n`
	+ `const key = Ed25519PrivateKey.fromSeedSync(seed);\n`
	+ `if (key.ok) {\n`
	+ `	const exported = key.value.publicKey().exportSync();\n`
	+ `	if (exported.ok) console.log(toHex(exported.value));\n`
	+ `	const signed = await sign(key.value, "abc");\n`
	+ `	if (signed.ok) console.log(toHex(signed.value));\n`
	+ `}\n`;

test "a sandboxed guest given no routine draws random bytes and signs with Ed25519 to the compiled tier's bytes" {
	const file = guestFile(SIGNING_GUEST);
	const output = evaluated(opened(machineSystem()), file);
	assert output == "8\n"
		+ "03a107bff3ce10be1d70dd18e74bc09967e4d6309ba50d5f1ddc8664125531b8\n"
		+ "cc46d62d3754f41754b27b6ea2cb2c272bafa7a5a1f6062bd060f414e50caaeac2da66ad39cef4424a90236ea907b7d8057e3443dc5abfc9986967ee7213a407\n", output;
	removeAll(file.slice(0, file.lastIndexOf("/")));
}

test "two interpreters given the same routine name each call their own, and one given none is refused the process's" {
	implementRoutine("embedRoutines.greet", (call: HostCall, args: RaiserValue[]): RaiserValue => boxString(call, `process ${unboxInt(args[0])}`));
	implementRoutineInPlace("embedRoutines.scaled", (call: HostCall): void => { hostReturnInt(call, hostArgInt(call, 0)); });
	const file = guestFile();
	const a = given(opened(machineSystem()), "a", 2);
	const b = given(opened(machineSystem()), "b", 3);
	const plain = opened(machineSystem());
	assert evaluated(a, file) == "a 1 2\n", evaluated(a, file);
	assert evaluated(b, file) == "b 1 3\n", evaluated(b, file);
	const refused = evaluated(plain, file);
	assert refused.startsWith("refused: ") && refused.includes("no host bridge for 'embedRoutines.greet'"), refused;
	for (let n: int32 = 1; n <= 3; n += 1) {
		assert said(a, n) == `a ${n} ${n * 2}`, said(a, n);
		assert said(b, n) == `b ${n} ${n * 3}`, said(b, n);
	}
	given(b, "b again", 5);
	assert said(b, 4) == "b again 4 20", said(b, 4);
	assert said(a, 4) == "a 4 8", said(a, 4);
	removeAll(file.slice(0, file.lastIndexOf("/")));
}

const PENDING_GUEST = `extern function later(tag: string): Promise<string> from "embedRoutines.later";\n`
	+ `async function show(tag: string): Promise<void> {\n`
	+ `\ttry { console.log(tag + " got " + await later(tag)); } catch (e) { console.log(tag + " caught " + e.message); }\n`
	+ `}\n`
	+ `export function start(): void { show("kept"); show("refused"); console.log("started"); }\n`;

test "a guest awaits a promise its embedder's routine settles on a later host turn, and catches one the routine rejects" {
	const file = guestFile(PENDING_GUEST);
	const interp = opened(machineSystem());
	const held: HostPromise[] = [];
	implementRoutine(interp, "embedRoutines.later", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		const promise = hostPromise(call);
		held.push(promise);
		return hostPromiseValue(promise);
	});
	assert evaluated(interp, file) == "", evaluated(interp, file);
	assert pendingHostPromises(interp) == 0, `${pendingHostPromises(interp)} pending before the guest called the routine`;
	const routine = selectRoutine(interp, "start");
	if (!routine.ok) throw new Error(routine.error);
	const started = callRoutine(interp, routine.value, []);
	if (!started.ok) throw new Error(started.error);
	assert held.length == 2, `${held.length} promises`;
	assert pendingHostPromises(interp) == 2, `${pendingHostPromises(interp)} pending while the guest awaits two`;
	const pending = nextTimerDelayMs(interp);
	assert pending >= 0 && pending <= HOST_PROMISE_POLL_MS, `${pending} ms while two host promises are held`;
	const idle = runDueTimers(interp);
	assert idle.ok && interp.output.join("|") == "started", interp.output.join("|");
	resolveHostPromise(held[0], hostString("the value"));
	rejectHostPromise(held[1], "the host refused");
	const turn = runDueTimers(interp);
	if (!turn.ok) throw new Error(turn.error);
	assert interp.output.join("|") == "started|kept got the value|refused caught the host refused", interp.output.join("|");
	assert pendingHostPromises(interp) == 0, `${pendingHostPromises(interp)} pending once both settled`;
	assert nextTimerDelayMs(interp) == -1, `${nextTimerDelayMs(interp)} ms once every host promise settled`;
	removeAll(file.slice(0, file.lastIndexOf("/")));
}

function runPrints(source: string, routines: HostRoutines): string {
	const file = guestFile(source);
	const printed: string[] = [];
	const ctx = runRaiser(compileRaiser(file, newCliOptions(), null, false, false, null, routines), [file], (text: string): void => { printed.push(text); }, false, "", false, null, false, routines);
	removeAll(file.slice(0, file.lastIndexOf("/")));
	if (ctx.lastError != "") return `error: ${ctx.lastError}`;
	return ctx.vm != null && ctx.vm!.unsettled ? `${printed.join("|")} (unsettled)` : printed.join("|");
}

test "a program run waits on the host's loop for the promise a routine settles there, and ends unsettled when nothing can" {
	const routines = createHostRoutines();
	storeHostIn(routines, "embedRoutines.soon", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		const promise = hostPromise(call);
		setTimeout((): void => { resolveHostPromise(promise, hostString("from the loop")); }, 20);
		return hostPromiseValue(promise);
	}, HostCapability.Unsafe, false);
	storeHostIn(routines, "embedRoutines.never", (call: HostCall, args: RaiserValue[]): RaiserValue => hostPromiseValue(hostPromise(call)), HostCapability.Unsafe, false);
	const soon = runPrints(`extern function soon(): Promise<string> from "embedRoutines.soon";\n`
		+ `async function main(): Promise<void> { console.log("got " + await soon()); }\nmain();\n`, routines);
	assert soon == "got from the loop", soon;
	const never = runPrints(`extern function never(): Promise<string> from "embedRoutines.never";\n`
		+ `console.log("waiting");\nconsole.log("got " + await never());\n`, routines);
	assert never == "waiting (unsettled)", never;
}

const CLOCKED_GUEST = `extern function jump(): void from "embedRoutines.jump";\n`
	+ `const fired: string[] = [];\n`
	+ `export function reads(): string { return \`perf=\${performance.now()} date=\${Date.now()}\`; }\n`
	+ `export function start(): void { setInterval((): void => { fired.push(\`\${performance.now()}\`); }, 1000); }\n`
	+ `export function arm(): void {\n`
	+ `\tsetTimeout((): void => { fired.push("a"); }, 500);\n`
	+ `\tsetTimeout((): void => { fired.push("b"); }, 200);\n`
	+ `\tsetTimeout((): void => { fired.push("c"); }, 500);\n`
	+ `\tsetTimeout((): void => { fired.push("d"); }, 500);\n`
	+ `}\n`
	+ `export function seen(): string { return fired.join(","); }\n`;

const EPOCH_MS = 1767225600000;
let suppliedMs: number = 0;
let jumpedAt: number = 0;

function clocked(boxed: boolean): Interpreter {
	const interp = opened(null);
	if (boxed) {
		implementRoutine(interp, "msPerformanceNow", (call: HostCall, args: RaiserValue[]): RaiserValue => boxFloat(suppliedMs));
		implementRoutine(interp, "msTimeNow", (call: HostCall, args: RaiserValue[]): RaiserValue => boxFloat(EPOCH_MS + suppliedMs));
	} else {
		implementRoutineInPlace(interp, "msPerformanceNow", (call: HostCall): void => { hostReturnFloat(call, suppliedMs); });
		implementRoutineInPlace(interp, "msTimeNow", (call: HostCall): void => { hostReturnFloat(call, EPOCH_MS + suppliedMs); });
	}
	implementRoutine(interp, "embedRoutines.jump", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		suppliedMs += 100000;
		jumpedAt = performance.now();
		return boxVoid();
	});
	return interp;
}

function textCall(interp: Interpreter, name: string): string {
	const routine = selectRoutine(interp, name);
	if (!routine.ok) return `unselected: ${routine.error}`;
	const r = callRoutine(interp, routine.value, []);
	return r.ok ? r.value.text() : `failed: ${r.error}`;
}

function ran(interp: Interpreter, name: string): void {
	const routine = selectRoutine(interp, name);
	if (!routine.ok) throw new Error(routine.error);
	const r = callRoutine(interp, routine.value, []);
	if (!r.ok) throw new Error(r.error);
}

function steppedTo(interp: Interpreter, target: number): void {
	for (let step = 0; step < 100; step += 1) {
		const wait = nextTimerDelayMs(interp);
		if (wait < 0 || suppliedMs + wait > target) break;
		suppliedMs += wait;
		const turn = runDueTimers(interp);
		if (!turn.ok) throw new Error(turn.error);
	}
	suppliedMs = target;
	const last = runDueTimers(interp);
	if (!last.ok) throw new Error(last.error);
}

test "an interval fires at each due time of the time an embedder supplies, as the guest reads it, in-place and boxed" {
	const file = guestFile(CLOCKED_GUEST);
	for (const boxed of [false, true]) {
		suppliedMs = 0;
		const interp = clocked(boxed);
		assert evaluated(interp, file) == "", evaluated(interp, file);
		assert textCall(interp, "reads") == `perf=0 date=${EPOCH_MS}`, textCall(interp, "reads");
		ran(interp, "start");
		assert nextTimerDelayMs(interp) == 1000, `${nextTimerDelayMs(interp)} ms to the first beat`;
		steppedTo(interp, 3500);
		assert textCall(interp, "seen") == "1000,2000,3000", `boxed=${boxed}: ${textCall(interp, "seen")}`;
		assert textCall(interp, "reads") == `perf=3500 date=${EPOCH_MS + 3500}`, textCall(interp, "reads");
		assert nextTimerDelayMs(interp) == 500, `${nextTimerDelayMs(interp)} ms to the fourth beat`;
	}
	removeAll(file.slice(0, file.lastIndexOf("/")));
}

test "timers due at the same supplied time fire in the order they were armed" {
	const file = guestFile(CLOCKED_GUEST);
	suppliedMs = 0;
	const interp = clocked(false);
	assert evaluated(interp, file) == "", evaluated(interp, file);
	ran(interp, "arm");
	steppedTo(interp, 500);
	assert textCall(interp, "seen") == "b,a,c,d", textCall(interp, "seen");
	assert nextTimerDelayMs(interp) == -1, `${nextTimerDelayMs(interp)} ms with every timer fired`;
	removeAll(file.slice(0, file.lastIndexOf("/")));
}

test "the VM's own wait for a timer ends when the supplied time passes its due time" {
	const file = guestFile(CLOCKED_GUEST + `const woke = new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 3000); });\njump();\nawait woke;\nconsole.log("woke");\n`);
	suppliedMs = 0;
	const interp = clocked(false);
	const out = evaluated(interp, file);
	const waited = performance.now() - jumpedAt;
	assert out == "woke\n", out;
	assert waited < 1500, `${waited} ms of host time for a wait the supplied time already passed`;
	removeAll(file.slice(0, file.lastIndexOf("/")));
}

test "an interpreter given no time routine keeps the host clock beside one given a time" {
	const file = guestFile(CLOCKED_GUEST);
	suppliedMs = 0;
	const given = clocked(false);
	const plain = opened(null);
	implementRoutine(plain, "embedRoutines.jump", (call: HostCall, args: RaiserValue[]): RaiserValue => boxVoid());
	assert evaluated(given, file) == "", evaluated(given, file);
	assert evaluated(plain, file) == "", evaluated(plain, file);
	ran(given, "start");
	ran(plain, "arm");
	steppedTo(given, 3500);
	const early = runDueTimers(plain);
	assert early.ok && textCall(plain, "seen") == "", textCall(plain, "seen");
	const wait = nextTimerDelayMs(plain);
	assert wait > 0 && wait <= 200, `${wait} ms on the host clock`;
	const until = performance.now() + 550;
	while (performance.now() < until) {}
	const turn = runDueTimers(plain);
	if (!turn.ok) throw new Error(turn.error);
	assert textCall(plain, "seen") == "b,a,c,d", textCall(plain, "seen");
	assert !textCall(plain, "reads").startsWith("perf=3500 "), textCall(plain, "reads");
	removeAll(file.slice(0, file.lastIndexOf("/")));
}

const SETTLE_GUEST = `extern function later(tag: string): Promise<string> from "embedRoutines.later";\n`
	+ `const log: string[] = [];\n`
	+ `export function armIn(ms: int32): void { setTimeout((): void => { log.push(\`timer \${ms}\`); }, ms); }\n`
	+ `export function askThen(): void { later("then").then((v: string): void => { log.push(v); }); }\n`
	+ `async function awaited(): Promise<void> { log.push(await later("await")); }\n`
	+ `export function askAwait(): void { awaited(); }\n`
	+ `export function seen(): string { return log.join(","); }\n`;

function replying(interp: Interpreter, held: HostPromise[]): Interpreter {
	implementRoutine(interp, "embedRoutines.later", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		const promise = hostPromise(call);
		held.push(promise);
		return hostPromiseValue(promise);
	});
	return interp;
}

function ranWith(interp: Interpreter, name: string, n: int32): void {
	const routine = selectRoutine(interp, name);
	if (!routine.ok) throw new Error(routine.error);
	const r = callRoutine(interp, routine.value, [hostValue(boxInt(n))]);
	if (!r.ok) throw new Error(r.error);
}

test "the next timer's due time is the supplied time it was armed at plus its delay, fractional, after the time moved on" {
	const file = guestFile(SETTLE_GUEST);
	suppliedMs = 0.5;
	const interp = replying(clocked(false), []);
	assert evaluated(interp, file) == "", evaluated(interp, file);
	ranWith(interp, "armIn", 2);
	suppliedMs = 1;
	assert nextTimerDueMs(interp) == 2.5, `due at ${nextTimerDueMs(interp)}`;
	suppliedMs = 2.5;
	const turn = runDueTimers(interp);
	if (!turn.ok) throw new Error(turn.error);
	assert textCall(interp, "seen") == "timer 2", textCall(interp, "seen");
	assert nextTimerDueMs(interp) == -1, `due at ${nextTimerDueMs(interp)} with no timer armed`;
	removeAll(file.slice(0, file.lastIndexOf("/")));
}

test "the next timer's due time ignores the host promise poll while a host promise is held, and is -1 with none armed" {
	const file = guestFile(SETTLE_GUEST);
	suppliedMs = 0;
	const held: HostPromise[] = [];
	const interp = replying(clocked(false), held);
	assert evaluated(interp, file) == "", evaluated(interp, file);
	ran(interp, "askThen");
	assert pendingHostPromises(interp) == 1, `${pendingHostPromises(interp)} pending`;
	assert nextTimerDueMs(interp) == -1, `due at ${nextTimerDueMs(interp)} with only a host promise held`;
	ranWith(interp, "armIn", 100);
	assert nextTimerDueMs(interp) == 100, `due at ${nextTimerDueMs(interp)} while a host promise is held`;
	resolveHostPromise(held[0], hostString("then"));
	const turn = runDueTimers(interp);
	if (!turn.ok) throw new Error(turn.error);
	assert textCall(interp, "seen") == "then", textCall(interp, "seen");
	assert nextTimerDueMs(interp) == 100, `due at ${nextTimerDueMs(interp)} once the promise settled`;
	removeAll(file.slice(0, file.lastIndexOf("/")));
}

test "a ready-work turn runs answered host replies and leaves a timer due now unfired, on a supplied and on the host clock" {
	const file = guestFile(SETTLE_GUEST);
	for (const supplied of [true, false]) {
		suppliedMs = 0;
		const held: HostPromise[] = [];
		const interp = replying(supplied ? clocked(false) : opened(null), held);
		assert evaluated(interp, file) == "", evaluated(interp, file);
		ran(interp, "askThen");
		ran(interp, "askAwait");
		ranWith(interp, "armIn", 0);
		resolveHostPromise(held[0], hostString("then"));
		resolveHostPromise(held[1], hostString("await"));
		const landed = runReadyWork(interp);
		if (!landed.ok) throw new Error(landed.error);
		const seen = textCall(interp, "seen");
		assert seen.includes("then") && seen.includes("await") && !seen.includes("timer"), `supplied=${supplied}: ${seen}`;
		assert pendingHostPromises(interp) == 0, `${pendingHostPromises(interp)} pending`;
		assert nextTimerDelayMs(interp) == 0, `${nextTimerDelayMs(interp)} ms to a timer due now`;
		const turn = runDueTimers(interp);
		if (!turn.ok) throw new Error(turn.error);
		assert textCall(interp, "seen").endsWith(",timer 0"), `supplied=${supplied}: ${textCall(interp, "seen")}`;
	}
	removeAll(file.slice(0, file.lastIndexOf("/")));
}
