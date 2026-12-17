import { Interpreter, createInterpreter, saveProgram, loadProgram, spawnProgram, closeInterpreter, reloadProgram, reloadProgramInPlace, selectRoutine, callRoutine, Reload, HostRoutine, declareRoutine, HostCall, RaiserValue, boxInt } from "../../embed/index";
import { LoadError, LoadErrorKind } from "../../embed/load";
import { resolveRuntimeDir } from "../../utils/path";
import { ensureDir, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const LIFECYCLE = `@beforeReload\nfunction quiesce(): void { console.log("before v1"); }\n\n@afterReload\nfunction resume(): void { console.log("after v1"); }\n\n`
	+ `console.log("init v1");\nexport function label(): string { return "v1"; }\n`;
const MAIN = `import { label } from "./lifecycle";\nlet count: int32 = 0;\n`
	+ "export function step(): string { count += 1; return `${label()} ${count}`; }\n";

function projectOutsideRuntimeRoot(lifecycle: string): string {
	const dir = `${tmpDir()}/ms-shared-${performance.now()}`;
	ensureDir(dir);
	writeFile(`${dir}/lifecycle.ms`, lifecycle);
	writeFile(`${dir}/main.ms`, MAIN);
	return dir;
}

function editor(): Interpreter {
	const created = createInterpreter(resolveRuntimeDir(), []);
	if (!created.ok) throw new Error(created.error);
	return created.value;
}

const compiler = editor();
const compiledOnce = new Map<string, Uint8Array>();

function program(version: string): Uint8Array {
	const known = compiledOnce.get(version);
	if (known != null) return known!;
	const lifecycle = version == "v2 throws on resume"
		? LIFECYCLE.replaceAll("v1", "v2").replace(`console.log("after v2");`, `throw new Error("cannot resume");`)
		: LIFECYCLE.replaceAll("v1", version);
	const dir = projectOutsideRuntimeRoot(lifecycle);
	const bytes = saveProgram(compiler, `${dir}/main.ms`);
	removeAll(dir);
	if (!bytes.ok) throw new Error(bytes.error[0].message);
	compiledOnce.set(version, bytes.value);
	return bytes.value;
}

function running(r: Result<Interpreter, LoadError>): Interpreter {
	if (!r.ok) throw new Error(r.error.message);
	return r.value;
}

function step(interp: Interpreter): string {
	const routine = selectRoutine(interp, "step");
	if (!routine.ok) return `no step: ${routine.error}`;
	const r = callRoutine(interp, routine.value, []);
	if (!r.ok) return `failed: ${r.error}`;
	return r.value.text();
}

function printed(r: Result<Reload, LoadError>): string {
	if (!r.ok) return `refused: ${r.error.message}`;
	return r.value.output.map((line: string): string => line.trim()).join("|");
}

function said(interp: Interpreter): string {
	return interp.output.map((line: string): string => line.trim()).join("|");
}

test "a spawned interpreter shares its program's module and keeps its own module state" {
	const app = running(loadProgram(program("v1")));
	const twin = running(spawnProgram(app));
	assert app.run!.vm!.mod == twin.run!.vm!.mod, "the spawned interpreter decoded its own module";
	assert said(twin) == "init v1", said(twin);
	assert step(app) == "v1 1" && step(app) == "v1 2", step(app);
	assert step(twin) == "v1 1", step(twin);
}

test "an in-place reload through one interpreter of a program swaps every one, each keeping its state" {
	const app = running(loadProgram(program("v1")));
	const twin = running(spawnProgram(app));
	step(app);
	step(app);
	step(twin);
	const swapped = reloadProgramInPlace(twin, program("v2"));
	assert printed(swapped) == "before v1|after v2", printed(swapped);
	assert said(app) == "init v1|before v1|after v2", said(app);
	assert step(app) == "v2 3", step(app);
	assert step(twin) == "v2 2", step(twin);
}

test "a rejected in-place reload leaves every interpreter of the program on the old code" {
	const app = running(loadProgram(program("v1")));
	const twin = running(spawnProgram(app));
	const refused = reloadProgramInPlace(app, program("v2 throws on resume"));
	assert printed(refused).includes("cannot resume") && printed(refused).includes("rolled back lifecycle.ms"), printed(refused);
	assert step(app) == "v1 1", step(app);
	assert step(twin) == "v1 1", step(twin);
}

test "a closed interpreter is not reached by a later reload of its program, and the others are" {
	const app = running(loadProgram(program("v1")));
	const twin = running(spawnProgram(app));
	closeInterpreter(twin);
	const swapped = reloadProgramInPlace(app, program("v2"));
	assert printed(swapped) == "before v1|after v2", printed(swapped);
	assert said(twin) == "init v1", said(twin);
	assert step(app) == "v2 1", step(app);
	assert step(twin).startsWith("no step"), step(twin);
	assert !reloadProgramInPlace(twin, program("v1")).ok, "a closed interpreter reloaded";
}

test "an interpreter spawned after an in-place reload runs the reloaded program" {
	const app = running(loadProgram(program("v1")));
	assert reloadProgramInPlace(app, program("v2")).ok;
	const twin = running(spawnProgram(app));
	assert said(twin) == "init v2", said(twin);
	assert step(twin) == "v2 1", step(twin);
	const swapped = reloadProgramInPlace(app, program("v1"));
	assert printed(swapped) == "before v2|after v1", printed(swapped);
	assert said(twin) == "init v2|before v2|after v1", said(twin);
	assert step(twin) == "v1 2", step(twin);
}

test "a reload in a fresh VM takes one interpreter out of the shared program" {
	const app = running(loadProgram(program("v1")));
	const twin = running(spawnProgram(app));
	const fresh = reloadProgram(twin, program("v2"));
	assert fresh.ok, printed(fresh);
	assert app.run!.vm!.mod != twin.run!.vm!.mod, "the reloaded interpreter still shares the old module";
	assert step(twin) == "v2 1", step(twin);
	const swapped = reloadProgramInPlace(app, program("v2"));
	assert printed(swapped) == "before v1|after v2", printed(swapped);
	assert said(twin) == "init v2", said(twin);
	assert step(app) == "v2 1", step(app);
}

function answering(answer: int32): HostRoutine {
	return { name: "sharedTest.answer", signature: "() => int32", routine: (call: HostCall, args: RaiserValue[]): RaiserValue => boxInt(answer) };
}

test "a spawned interpreter calls the routines it is given, and is refused by name without one its program calls" {
	const dir = projectOutsideRuntimeRoot(LIFECYCLE);
	writeFile(`${dir}/main.ms`, `extern function answer(): int32 from "sharedTest.answer";\nconsole.log(\`answer \${answer()}\`);\n`
		+ "export function step(): string { return `${answer()}`; }\n");
	const declaring = editor();
	declareRoutine(declaring, "sharedTest.answer", "() => int32");
	const saved = saveProgram(declaring, `${dir}/main.ms`);
	removeAll(dir);
	assert saved.ok, saved.ok ? "" : saved.error[0].message;
	const app = running(loadProgram(saved.value, null, null, [answering(1)]));
	const twin = running(spawnProgram(app, null, [answering(2)]));
	assert said(app) == "answer 1", said(app);
	assert said(twin) == "answer 2", said(twin);
	assert step(app) == "1" && step(twin) == "2", step(twin);
	const ungiven = spawnProgram(app);
	assert !ungiven.ok && ungiven.error.kind == LoadErrorKind.UnknownHost, ungiven.ok ? "spawned" : ungiven.error.message;
	assert ungiven.error.message.includes("the program calls host routine 'sharedTest.answer' () => int32, which this runtime does not register"), ungiven.error.message;
	const unsigned = answering(3);
	unsigned.signature = "";
	const refused = spawnProgram(app, null, [unsigned]);
	assert !refused.ok && refused.error.message.includes("'sharedTest.answer' as () => int32; it is registered without a signature"), refused.ok ? "spawned" : refused.error.message;
}
