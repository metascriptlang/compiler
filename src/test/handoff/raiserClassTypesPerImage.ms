import { Interpreter, createInterpreter, saveProgram, loadProgram, spawnProgram, selectRoutine, callRoutine, RaiserHostValue, hostObject, hostValue, hostString, boxInt } from "../../embed/index";
import { LoadError } from "../../embed/load";
import { readRaiserArtifact } from "../../raiser/artifact";
import { linkChunks } from "../../raiser/chunk";
import { RaiserModule } from "../../raiser/module";
import { RaiserRegClass } from "../../raiser/bytecode";
import { RAISER_RUNTIME_FINGERPRINT, RAISER_RUNTIME_OS } from "../../raiser/fingerprint";
import { resolveRuntimeDir } from "../../utils/path";
import { ensureDir, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const FIRST = `class Holder {\n\tconstructor(public a: int32, public label: string) {}\n}\n`
	+ `class Hooked {\n\tconstructor(public n: int32) {}\n\tonDestroy(): void { console.log("hook ran"); }\n}\n`
	+ `interface Point { x: int32; label: string; }\n`
	+ `export function make(n: int32): Holder { return new Holder(n, "held"); }\n`
	+ `export function hooked(n: int32): Hooked { return new Hooked(n); }\n`
	+ `export function point(n: int32): Point { return { x: n, label: "p" }; }\n`
	+ `export function adder(n: int32): (k: int32) => int32 { return (k: int32): int32 => k + n; }\n`
	+ `export function read(h: Holder): string { return h instanceof Holder ? \`\${h.a} \${h.label}\` : "not a Holder"; }\n`;
const SECOND = `class Other {\n\tconstructor(public zz: int32, public pad: int32) {}\n}\n`
	+ `interface Point { x: int32; label: string; }\n`
	+ `export function make(n: int32): Other { return new Other(n, 0); }\n`
	+ `export function readAny(h: Other): string { return h instanceof Other ? \`Other \${h.zz}\` : "not an Other"; }\n`
	+ `export function readPoint(p: Point): string { return \`\${p.x} \${p.label}\`; }\n`
	+ `export function call(f: (k: int32) => int32): int32 { return f(1); }\n`;

const compiler = compilerInterpreter();
const saved = new Map<string, Uint8Array>();

function compilerInterpreter(): Interpreter {
	const created = createInterpreter(resolveRuntimeDir(), []);
	if (!created.ok) throw new Error(created.error);
	return created.value;
}

function bytesOf(source: string): Uint8Array {
	const known = saved.get(source);
	if (known != null) return known!;
	const dir = `${tmpDir()}/ms-class-types-${performance.now()}`;
	ensureDir(dir);
	writeFile(`${dir}/main.ms`, source);
	const bytes = saveProgram(compiler, `${dir}/main.ms`);
	removeAll(dir);
	if (!bytes.ok) throw new Error(bytes.error[0].message);
	saved.set(source, bytes.value);
	return bytes.value;
}

function running(r: Result<Interpreter, LoadError>): Interpreter {
	if (!r.ok) throw new Error(r.error.message);
	return r.value;
}

function called(interp: Interpreter, name: string, args: RaiserHostValue[]): Result<RaiserHostValue, string> {
	const routine = selectRoutine(interp, name);
	if (!routine.ok) return Result.err(routine.error);
	return callRoutine(interp, routine.value, args);
}

function value(r: Result<RaiserHostValue, string>): RaiserHostValue {
	if (!r.ok) throw new Error(r.error);
	return r.value;
}

function failure(r: Result<RaiserHostValue, string>): string {
	return r.ok ? "" : r.error;
}

function text(r: Result<RaiserHostValue, string>): string {
	return r.ok ? r.value.text() : `refused: ${r.error}`;
}

function keptPastItsProgram(): Result<RaiserHostValue, string> {
	const first = running(loadProgram(bytesOf(FIRST)));
	return called(first, "make", [hostValue(boxInt(7))]);
}

test "a class instance a host keeps past its program reads its own fields after another program loads" {
	const made = keptPastItsProgram();
	assert made.ok, failure(made);
	const kept = made.value;
	const second = running(loadProgram(bytesOf(SECOND)));
	const other = value(called(second, "make", [hostValue(boxInt(9))]));
	assert kept.field("a").root.intVal == 7 && kept.field("label").text() == "held", `a=${kept.field("a").root.intVal}`;
	assert other.field("zz").root.intVal == 9;
}

test "a class instance a host keeps goes back into its own program, and into a twin of it, as an instance of its class" {
	const first = running(loadProgram(bytesOf(FIRST)));
	const made = called(first, "make", [hostValue(boxInt(5))]);
	assert made.ok, failure(made);
	const kept = made.value;
	assert text(called(first, "read", [kept])) == "5 held", text(called(first, "read", [kept]));
	const twin = running(spawnProgram(first));
	assert text(called(twin, "read", [kept])) == "5 held", text(called(twin, "read", [kept]));
}

test "a class instance or a closure passed into another program is refused, naming the class and the struct or plain object to pass" {
	const first = running(loadProgram(bytesOf(FIRST)));
	const second = running(loadProgram(bytesOf(SECOND)));
	const made = called(first, "make", [hostValue(boxInt(5))]);
	assert made.ok, failure(made);
	const holder = made.value;
	const refused = text(called(second, "readAny", [holder]));
	assert refused.includes("an instance of class 'Holder' cannot be passed into another program") && refused.includes("pass a struct or plain object"), refused;
	const wrapped = text(called(second, "readAny", [hostObject(["inner"], [holder])]));
	assert wrapped.includes("an instance of class 'Holder'"), wrapped;
	const adder = value(called(first, "adder", [hostValue(boxInt(2))]));
	const closure = called(second, "call", [adder]);
	assert !closure.ok && closure.error.includes("a closure cannot be passed into another program") && closure.error.includes("pass a struct or plain object"), closure.ok ? "ran" : closure.error;
	assert text(called(second, "readPoint", [hostObject(["x", "label"], [hostValue(boxInt(1)), hostString("after")])])) == "1 after";
}

test "a struct passed into another program arrives with its fields by name" {
	const first = running(loadProgram(bytesOf(FIRST)));
	const second = running(loadProgram(bytesOf(SECOND)));
	const point = value(called(first, "point", [hostValue(boxInt(3))]));
	assert text(called(second, "readPoint", [point])) == "3 p", text(called(second, "readPoint", [point]));
}

test "a host value refuses an instance whose class has an onDestroy hook, naming the class, since the host's copy would drop it without the hook" {
	const first = running(loadProgram(bytesOf(FIRST)));
	const hooked = called(first, "hooked", [hostValue(boxInt(1))]);
	assert !hooked.ok && hooked.error.includes("a host value cannot keep an instance of class 'Hooked'") && hooked.error.includes("onDestroy"), hooked.ok ? "copied" : hooked.error;
	const plain = called(first, "make", [hostValue(boxInt(2))]);
	assert plain.ok && plain.value.field("a").root.intVal == 2, failure(plain);
}

function holderKindsOf(mod: RaiserModule): Readonly<RaiserRegClass[]> | null {
	for (const t of mod.classTypes) {
		if (t.name.endsWith("Holder")) return t.kinds;
	}
	return null;
}

test "two images linked from one chunk set own their class types, so a thread running one never counts the other's" {
	const bytes = bytesOf(FIRST);
	const raw: uint8[] = [];
	for (let i = 0; i < bytes.length; i += 1) raw.push(bytes[i]);
	const read = readRaiserArtifact(raw, RAISER_RUNTIME_FINGERPRINT, RAISER_RUNTIME_OS, null);
	assert read.ok;
	const first = holderKindsOf(linkChunks(read.value).module);
	const second = holderKindsOf(linkChunks(read.value).module);
	assert first != null && second != null, "no class Holder in the linked image";
	assert first! != second!, "both images hold one kinds array of class Holder";
}
