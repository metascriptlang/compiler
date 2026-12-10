import {
	Interpreter, PrintStream,
	createInterpreter, evalModule, saveProgram, loadProgram, selectRoutine, callRoutine,
	boxInt, hostValue,
} from "../../embed/index";
import { resolveRuntimeDir } from "../../utils/path";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const GUEST = `console.log("a");\nconsole.error("b");\nconsole.warn("c");\nconsole.log("d");\n`
	+ `export function chatter(n: int32): void { for (let i: int32 = 0; i < n; i += 1) { console.log(\`out \${i}\`); console.error(\`err \${i}\`); } }\n`;

function guestFile(): string {
	const dir = tmpDir() + "/ms-embedPrintSink-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	const file = dir + "/main.ms";
	if (!writeFile(file, GUEST).ok) throw new Error(`cannot write ${file}`);
	return file;
}

function removeGuest(file: string): void {
	removeAll(file.slice(0, file.lastIndexOf("/")));
}

function opened(): Interpreter {
	const created = createInterpreter(resolveRuntimeDir());
	if (!created.ok) throw new Error(created.error);
	return created.value;
}

function chatter(interp: Interpreter, n: int32): void {
	const routine = selectRoutine(interp, "chatter");
	if (!routine.ok) throw new Error(routine.error);
	const r = callRoutine(interp, routine.value, [hostValue(boxInt(n))]);
	if (!r.ok) throw new Error(r.error);
}

function loaded(file: string, heard: string[] | null): Interpreter {
	const saved = saveProgram(opened(), file);
	if (!saved.ok) throw new Error(saved.error[0].message);
	const sink = (text: string, stream: PrintStream): void => { heard!.push(`${stream == PrintStream.Err ? "err" : "out"} ${text}`); };
	const r = loadProgram(saved.value, null, heard != null ? sink : null);
	if (!r.ok) throw new Error(r.error.message);
	return r.value;
}

test "a sink hears console.log as out and console.error and console.warn as err, in the order the guest wrote them" {
	const file = guestFile();
	const heard: string[] = [];
	const interp = opened();
	interp.printSink = (text: string, stream: PrintStream): void => { heard.push(`${stream == PrintStream.Err ? "err" : "out"} ${text}`); };
	const evaluated = evalModule(interp, file);
	assert evaluated.ok, evaluated.ok ? "" : evaluated.error[0].message;
	chatter(interp, 2);
	assert heard.join("|") == "out a|err b|err c|out d|out out 0|err err 0|out out 1|err err 1", heard.join("|");
	removeGuest(file);
}

test "a sink handed to loadProgram hears the module bodies' prints, then every later call's" {
	const file = guestFile();
	const heard: string[] = [];
	const interp = loaded(file, heard);
	assert heard.join("|") == "out a|err b|err c|out d", heard.join("|");
	chatter(interp, 1);
	assert heard.join("|") == "out a|err b|err c|out d|out out 0|err err 0", heard.join("|");
	removeGuest(file);
}

test "printing lines under a sink grows neither the interpreter's output nor its VM's" {
	const file = guestFile();
	let count = 0;
	const evaluated = opened();
	evaluated.printSink = (text: string): void => { count += 1; };
	const result = evalModule(evaluated, file);
	assert result.ok && result.value.output == "", result.ok ? result.value.output : result.error[0].message;
	const fromLoad = loaded(file, null);
	fromLoad.printSink = (text: string): void => { count += 1; };
	for (const interp of [evaluated, fromLoad]) {
		const kept = interp.output.length;
		const keptByVm = interp.run!.vm!.output.length;
		chatter(interp, 200);
		assert interp.output.length == kept, `${interp.output.length - kept} lines kept`;
		assert interp.run!.vm!.output.length == keptByVm, `${interp.run!.vm!.output.length - keptByVm} bytes kept by the VM`;
	}
	assert count == 4 + 400 + 400, `${count} lines heard`;
	removeGuest(file);
}

test "with no sink, output keeps each console.log line and no console.error or console.warn line" {
	const file = guestFile();
	const evaluated = opened();
	const result = evalModule(evaluated, file);
	assert result.ok && result.value.output == "a\nd\n", result.ok ? result.value.output : result.error[0].message;
	const fromLoad = loaded(file, null);
	for (const interp of [evaluated, fromLoad]) {
		chatter(interp, 2);
		assert interp.output.join("|") == "a|d|out 0|out 1", interp.output.join("|");
	}
	removeGuest(file);
}
