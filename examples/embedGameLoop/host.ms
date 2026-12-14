import { createInterpreter, evalModule, selectRoutine, callRoutine, implementRoutine, implementRoutineInPlace, Interpreter, Routine, RaiserValue, HostCall, RaiserHostValue, hostValue, boxInt, boxFloat, boxVoid, unboxInt, unboxFloat, hostArgFloat, hostReturnFloat } from "../../src/embed/index";
import { argv, exit } from "std/process";

const BALLS: int32 = 1000;
const FRAMES: int32 = 600;
const CALLS: int32 = 1000000;

function routine(interp: Interpreter, name: string): Routine {
	const selected = selectRoutine(interp, name);
	if (!selected.ok) {
		console.log(selected.error);
		exit(1);
	}
	return selected.value;
}

function call(interp: Interpreter, r: Routine, args: RaiserHostValue[]): RaiserValue {
	const result = callRoutine(interp, r, args);
	if (!result.ok) {
		console.log(result.error);
		exit(1);
	}
	return result.value.root;
}

function rounded(x: number, scale: number): number {
	return Math.round(x * scale) / scale;
}

const root = argv.length > 1 ? argv[1] : ".";
const created = createInterpreter(root);
if (!created.ok) {
	console.log(created.error);
	exit(1);
}
const interp = created.value;

let spawnedCount = 0;
implementRoutine("game.spawned", (call: HostCall, args: RaiserValue[]): RaiserValue => {
	spawnedCount += 1;
	return boxVoid();
});

implementRoutineInPlace("game.sqrtInPlace", (call: HostCall): void => {
	hostReturnFloat(call, Math.sqrt(hostArgFloat(call, 0)));
});
implementRoutine("game.sqrtBoxed", (call: HostCall, args: RaiserValue[]): RaiserValue => boxFloat(Math.sqrt(unboxFloat(args[0]))));

const script = argv.length > 2 ? argv[2] : "examples/embedGameLoop/game.ms";
const t0 = performance.now();
const evaluated = evalModule(interp, script);
if (!evaluated.ok) {
	for (const d of evaluated.error) console.log(`${d.file}:${d.line}:${d.column} ${d.message}`);
	exit(1);
}
console.log(`check + compile + run module: ${Math.round(performance.now() - t0)} ms`);

const balls = unboxInt(call(interp, routine(interp, "start"), [hostValue(boxInt(BALLS))]));
console.log(`start: ${balls} balls, host saw ${spawnedCount} spawned() calls`);

const update = routine(interp, "update");
const dt = hostValue(boxFloat(1.0 / 60.0));
const t1 = performance.now();
let frames: int32 = 0;
for (let f: int32 = 0; f < FRAMES; f += 1) frames = unboxInt(call(interp, update, [dt])) as int32;
const perFrame = (performance.now() - t1) / (FRAMES as number);
console.log(`update: ${frames} frames, ${rounded(perFrame, 1000)} ms per frame for ${BALLS} balls, ball 0 at x=${rounded(unboxFloat(call(interp, routine(interp, "ballX"), [hostValue(boxInt(0))])), 100)}`);

const noop = routine(interp, "noop");
const t2 = performance.now();
for (let i: int32 = 0; i < CALLS; i += 1) call(interp, noop, []);
const perCall = (performance.now() - t2) * 1000000.0 / (CALLS as number);
console.log(`host -> script call: ${rounded(perCall, 10)} ns per call (${CALLS} calls of noop)`);

function perIteration(interp: Interpreter, name: string): number {
	const loop = routine(interp, name);
	call(interp, loop, [hostValue(boxInt(1000))]);
	const t = performance.now();
	const result = unboxFloat(call(interp, loop, [hostValue(boxInt(CALLS))]));
	const ns = (performance.now() - t) * 1000000.0 / (CALLS as number);
	if (result < 1.0) exit(1);
	return rounded(ns, 10);
}

function nativeSqrtLoop(n: int32): number {
	let acc = 1.0;
	for (let i: int32 = 0; i < n; i += 1) acc = Math.sqrt(acc + 2.0);
	return acc;
}

const t3 = performance.now();
const native = nativeSqrtLoop(CALLS);
const nativeNs = rounded((performance.now() - t3) * 1000000.0 / (CALLS as number), 100);
console.log(`script -> host sqrt, ns per loop iteration: std in-place ${perIteration(interp, "stdSqrtLoop")} · embedder in-place ${perIteration(interp, "inPlaceSqrtLoop")} · embedder boxed ${perIteration(interp, "boxedSqrtLoop")} · native C loop ${nativeNs} (${native > 1.0})`);
