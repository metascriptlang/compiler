import {
	Interpreter, RaiserValue, RaiserVM, System,
	createInterpreter, evalModule, selectRoutine, callRoutine, machineSystem,
	implementRoutine, implementRoutineInPlace,
	boxString, unboxInt, boxInt, hostValue, hostArgInt, hostReturnInt,
} from "../../embed/index";
import { resolveRuntimeDir } from "../../utils/path";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const GUEST = `extern function greet(n: int32): string from "embedRoutines.greet";\n`
	+ `extern function scaled(n: int32): int32 from "embedRoutines.scaled";\n`
	+ `export function say(n: int32): string { return \`\${greet(n)} \${scaled(n)}\`; }\n`
	+ `console.log(say(1));\n`;

function guestFile(): string {
	const dir = tmpDir() + "/ms-embedRoutines-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	const file = dir + "/main.ms";
	if (!writeFile(file, GUEST).ok) throw new Error(`cannot write ${file}`);
	return file;
}

function opened(system: System | null): Interpreter {
	const created = createInterpreter(resolveRuntimeDir(), [], system);
	if (!created.ok) throw new Error(created.error);
	return created.value;
}

function given(interp: Interpreter, label: string, factor: int32): Interpreter {
	implementRoutine(interp, "embedRoutines.greet", (args: RaiserValue[]): RaiserValue => boxString(`${label} ${unboxInt(args[0])}`));
	implementRoutineInPlace(interp, "embedRoutines.scaled", (vm: RaiserVM): void => { hostReturnInt(vm, hostArgInt(vm, 0) * factor); });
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

test "two interpreters given the same routine name each call their own, and one given none calls the process's" {
	implementRoutine("embedRoutines.greet", (args: RaiserValue[]): RaiserValue => boxString(`process ${unboxInt(args[0])}`));
	implementRoutineInPlace("embedRoutines.scaled", (vm: RaiserVM): void => { hostReturnInt(vm, hostArgInt(vm, 0)); });
	const file = guestFile();
	const a = given(opened(machineSystem()), "a", 2);
	const b = given(opened(machineSystem()), "b", 3);
	const plain = opened(machineSystem());
	assert evaluated(a, file) == "a 1 2\n", evaluated(a, file);
	assert evaluated(b, file) == "b 1 3\n", evaluated(b, file);
	assert evaluated(plain, file) == "process 1 1\n", evaluated(plain, file);
	for (let n: int32 = 1; n <= 3; n += 1) {
		assert said(a, n) == `a ${n} ${n * 2}`, said(a, n);
		assert said(b, n) == `b ${n} ${n * 3}`, said(b, n);
		assert said(plain, n) == `process ${n} ${n}`, said(plain, n);
	}
	given(b, "b again", 5);
	assert said(b, 4) == "b again 4 20", said(b, 4);
	assert said(a, 4) == "a 4 8", said(a, 4);
	removeAll(file.slice(0, file.lastIndexOf("/")));
}
