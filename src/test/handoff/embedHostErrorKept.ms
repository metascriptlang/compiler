import {
	Interpreter, RaiserValue, RaiserHostValue, HostCall,
	createInterpreter, evalModule, selectRoutine, callRoutine, implementRoutine, runDueTimers, boxBool, hostValue,
} from "../../embed/index";
import { resolveRuntimeDir } from "../../utils/path";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const GUEST = `extern function refuse(n: int32): int32 from "embedHostErrorKept.refuse";\n`
	+ `class Holder { error: Error | null = null; }\n`
	+ `const kept = new Holder();\n`
	+ `function made(i: int32): Result<int32, string> { return i > 0 ? Result.ok(i) : Result.err("none"); }\n`
	+ `function inner(host: boolean): void {\n`
	+ `\ttry { if (host) { refuse(1); } else { throw new Error("thrown by the guest"); } }\n`
	+ `\tcatch (e) { kept.error = e; throw e; }\n`
	+ `}\n`
	+ `function later(): string {\n`
	+ `\tconst results: Result<int32, string>[] = [];\n`
	+ `\tfor (let i = 1; i < 9; i++) results.push(made(i));\n`
	+ `\tlet sum = 0;\n`
	+ `\tfor (const r of results) { if (r.ok) sum += r.value; }\n`
	+ `\tconst held = kept.error;\n`
	+ `\treturn \`kept \${held === null ? "none" : held.message} | sum \${sum}\`;\n`
	+ `}\n`
	+ `export function caught(host: boolean): string {\n`
	+ `\tlet outer = "none";\n`
	+ `\ttry { inner(host); } catch (e) { outer = e.message; }\n`
	+ `\treturn \`\${outer} | \${later()}\`;\n`
	+ `}\n`
	+ `export function arm(): void { setTimeout((): void => { inner(true); }, 0); }\n`
	+ `export function read(): string { return later(); }\n`;

function guestFile(): string {
	const dir = tmpDir() + "/ms-embedHostErrorKept-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	const file = dir + "/main.ms";
	if (!writeFile(file, GUEST).ok) throw new Error(`cannot write ${file}`);
	return file;
}

function loaded(file: string): Interpreter {
	const created = createInterpreter(resolveRuntimeDir());
	if (!created.ok) throw new Error(created.error);
	const interp = created.value;
	implementRoutine(interp, "embedHostErrorKept.refuse", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		throw new Error("refused by the host");
	});
	const evaluated = evalModule(interp, file);
	if (!evaluated.ok) throw new Error(evaluated.error.map((d) => d.message).join("; "));
	return interp;
}

function called(interp: Interpreter, name: string, args: RaiserHostValue[] = []): string {
	const routine = selectRoutine(interp, name);
	if (!routine.ok) return `unselected: ${routine.error}`;
	const r = callRoutine(interp, routine.value, args);
	return r.ok ? (name == "arm" ? "armed" : r.value.text()) : `failed: ${r.error.split("\n")[0]}`;
}

test "a host error caught, kept in a field and thrown on stays alive after the outer catch, as a guest error does" {
	const file = guestFile();
	const interp = loaded(file);
	const guest = called(interp, "caught", [hostValue(boxBool(false))]);
	assert guest == "thrown by the guest | kept thrown by the guest | sum 36", guest;
	const host = called(interp, "caught", [hostValue(boxBool(true))]);
	assert host == "refused by the host | kept refused by the host | sum 36", host;
	removeAll(file.slice(0, file.lastIndexOf("/")));
}

test "a host error kept in a field stays alive after it escapes a timer unhandled" {
	const file = guestFile();
	const interp = loaded(file);
	assert called(interp, "arm") == "armed";
	const turn = runDueTimers(interp);
	assert !turn.ok && turn.error.includes("unhandled exception: refused by the host"), turn.ok ? "the timer ran" : turn.error;
	const read = called(interp, "read");
	assert read == "kept refused by the host | sum 36", read;
	removeAll(file.slice(0, file.lastIndexOf("/")));
}
