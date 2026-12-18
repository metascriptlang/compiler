import { compileRaiser, compileRaiserChunks, runRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { createBuildSession } from "../../compiler/buildSession";
import { RaiserChunkSet } from "../../raiser/chunk";
import { encodeRaiserArtifact, loadRaiserArtifact, readRaiserArtifact, rehashedArtifact, chunkBodyRanges, checkedOperands, LoadErrorKind } from "../../raiser/artifact";
import { RAISER_RUNTIME_FINGERPRINT, RAISER_RUNTIME_OS, loadOnlyClosure, closureFingerprint } from "../../raiser/fingerprint";
import { RaiserModule } from "../../raiser/module";
import { RaiserValue, RaiserValueKind, raiserInt } from "../../raiser/value";
import { HostRoutines, registerHostFn, addHostRoutine, createHostRoutines, fallBackToProcessRoutines, HostCapability } from "../../raiser/hostRegistry";
import { HostCall } from "../../raiser/vm";
import { runtimeHostRoutines } from "../../raiser/hostTable";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const SHAPES = `export class Shape {
	side: int32;
	constructor(side: int32) {
		this.side = side;
	}
	area(): int32 {
		return 0;
	}
}

export class Square extends Shape {
	area(): int32 {
		return this.side * this.side;
	}
}

export function make(side: int32): Shape {
	return side > 2 ? new Square(side) : new Shape(side);
}
`;

const MAIN = `import { Square, make } from "./shapes";

extern function twice(n: int32): int32 from "test.twice";

let total: int32 = 0;
const names = new Map<string, int32>();
for (const side of [2, 3]) {
	const s = make(side);
	total += s.area();
	names.set(\`s\${side}\`, s.area());
	console.log(side, s.area(), s instanceof Square);
}
const next = (x: int32): int32 => x + total;
console.log(next(1), names.get("s3")!, twice(21), 1.5 * 3);
const lone = "a\\u{D800}b";
console.log(lone.length, lone.charCodeAt(1));
`;

const ABSENT = `extern function absent(n: int32): int32 from "test.absent";
console.log(absent(1));
`;

const TWICE = "(int32) => int32";

const SPANS_SIGNATURE = "((string | null)[]) => int32";

function twice(call: HostCall, args: RaiserValue[]): RaiserValue {
	return raiserInt(args[0].intVal * 2);
}

function spans(call: HostCall, args: RaiserValue[]): RaiserValue {
	return raiserInt(2);
}

// What a loading runtime registers process-wide: a loaded program's table reads it.
function registerTwice(signature: string): void {
	registerHostFn("test.twice", twice, HostCapability.Pure, signature);
}

// A compile reads only its own table, so the routines these programs call are put there.
function compiling(): HostRoutines {
	const routines = createHostRoutines();
	addHostRoutine(routines, "test.twice", twice, TWICE);
	addHostRoutine(routines, "test.spans", spans, SPANS_SIGNATURE);
	return routines;
}

function runtimeTable(): HostRoutines {
	return fallBackToProcessRoutines(runtimeHostRoutines());
}

function project(main: string): string {
	const dir = `${tmpDir()}/ms-raiserArtifact-${String(Math.floor(Math.random() * 1000000000))}`;
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	if (!writeFile(`${dir}/main.ms`, main).ok || !writeFile(`${dir}/shapes.ms`, SHAPES).ok) throw new Error(`cannot write ${dir}`);
	return dir;
}

function saved(dir: string): uint8[] {
	const built = compileRaiserChunks(`${dir}/main.ms`, newCliOptions(), createBuildSession(true, compiling()));
	return encodeRaiserArtifact(built.set, RAISER_RUNTIME_FINGERPRINT, RAISER_RUNTIME_OS, "");
}

function printed(mod: RaiserModule, routines: HostRoutines): string {
	let out = "";
	const ctx = runRaiser(mod, ["main"], (text: string): void => {
		out = out + text + "\n";
	}, true, "", false, null, false, routines);
	if (ctx.lastError != "") out = out + `error: ${ctx.lastError}\n`;
	return out;
}

function sameBytes(a: uint8[], b: uint8[]): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) if (a[i] != b[i]) return false;
	return true;
}

function refusal(bytes: uint8[], fingerprint: string = RAISER_RUNTIME_FINGERPRINT): string {
	const read = loadRaiserArtifact(bytes, fingerprint, RAISER_RUNTIME_OS, runtimeTable());
	return read.ok ? "" : read.error.message;
}

test "a saved program loads back and prints what the direct compile prints" {
	registerTwice(TWICE);
	const dir = project(MAIN);
	try {
		const routines = compiling();
		const direct = printed(compileRaiser(`${dir}/main.ms`, newCliOptions(), null, false, false, null, routines), routines);
		const runtime = runtimeTable();
		const back = loadRaiserArtifact(saved(dir), RAISER_RUNTIME_FINGERPRINT, RAISER_RUNTIME_OS, runtime);
		assert back.ok, back.ok ? "" : back.error.message;
		const again = printed(back.value, runtime);
		assert again == direct, `direct:\n${direct}loaded:\n${again}`;
		assert direct.includes("42") && direct.includes("3 55296"), direct;
	} finally {
		removeAll(dir);
	}
}

test "the bytes are the same from two fresh compiles, and saving what loaded gives them again" {
	registerTwice(TWICE);
	const dir = project(MAIN);
	try {
		const first = saved(dir);
		const second = saved(dir);
		assert sameBytes(first, second);
		const read = readRaiserArtifact(first, RAISER_RUNTIME_FINGERPRINT, RAISER_RUNTIME_OS, runtimeTable());
		assert read.ok, read.ok ? "" : read.error.message;
		assert sameBytes(encodeRaiserArtifact(read.value, RAISER_RUNTIME_FINGERPRINT, RAISER_RUNTIME_OS, ""), first);
	} finally {
		removeAll(dir);
	}
}

test "a load refuses another format, another runtime and host routines it cannot call, naming both values" {
	registerTwice(TWICE);
	const dir = project(MAIN);
	try {
		const bytes = saved(dir);
		const otherFormat = bytes.slice(0);
		otherFormat[4] = 6;
		assert refusal(otherFormat).includes("format 3"), refusal(otherFormat);
		const otherRuntime = refusal(bytes, "0000000000000000");
		assert otherRuntime.includes(RAISER_RUNTIME_FINGERPRINT) && otherRuntime.includes("0000000000000000"), otherRuntime;
		registerTwice("(string) => int32");
		const signature = refusal(bytes);
		assert signature.includes(TWICE) && signature.includes("(string) => int32"), signature;
		registerTwice("");
		assert refusal(bytes).includes("without a signature"), refusal(bytes);
		registerTwice(TWICE);
		assert refusal(bytes) == "", refusal(bytes);
		writeFile(`${dir}/main.ms`, ABSENT);
		const absent = refusal(saved(dir));
		assert absent.includes("test.absent") && absent.includes("does not register"), absent;
	} finally {
		removeAll(dir);
	}
}

const SPANS = `extern function spans(parts: (string | null)[]): int32 from "test.spans";
console.log(spans(["a", null]));
`;

test "a host routine whose parameter is an array of a union loads with the signature written as TypeScript spells it" {
	registerHostFn("test.spans", spans, HostCapability.Pure, SPANS_SIGNATURE);
	const dir = project(SPANS);
	try {
		assert refusal(saved(dir)) == "", refusal(saved(dir));
	} finally {
		removeAll(dir);
	}
}

test "every checked operand out of its range is refused at load" {
	registerTwice(TWICE);
	const dir = project(MAIN);
	try {
		const bytes = saved(dir);
		const read = readRaiserArtifact(bytes, RAISER_RUNTIME_FINGERPRINT, RAISER_RUNTIME_OS, runtimeTable());
		assert read.ok;
		const set: RaiserChunkSet = read.value;
		const all = set.chunks.slice(0);
		all.push(set.program);
		const tried: string[] = [];
		let refused = 0;
		for (const c of all) {
			for (const fn of c.functions) {
				const code = fn.source.code;
				for (let pc = 0; pc < code.length; pc += 1) {
					const checked = checkedOperands(code[pc].op);
					for (let k = 0; k < 3; k += 1) {
						const key = `${code[pc].op as int32}:${k}`;
						if (!checked[k] || tried.includes(key)) continue;
						tried.push(key);
						const held = [code[pc].a, code[pc].b, code[pc].c];
						for (const bad of [30000, -2]) {
							if (k == 0) code[pc].a = bad;
							else if (k == 1) code[pc].b = bad;
							else code[pc].c = bad;
							const why = refusal(encodeRaiserArtifact(set, RAISER_RUNTIME_FINGERPRINT, RAISER_RUNTIME_OS, ""));
							assert why != "", `op ${code[pc].op as int32} operand ${k} = ${bad} in ${c.id} was not refused`;
							refused += 1;
						}
						code[pc].a = held[0];
						code[pc].b = held[1];
						code[pc].c = held[2];
					}
				}
			}
		}
		assert refused >= 20, `only ${refused} operand mutations`;
		console.log(`operand mutations refused: ${refused} over ${tried.length} opcode operands`);
		assert refusal(encodeRaiserArtifact(set, RAISER_RUNTIME_FINGERPRINT, RAISER_RUNTIME_OS, "")) == "";
	} finally {
		removeAll(dir);
	}
}

test "random bytes are refused or load, and never stop the loader" {
	registerTwice(TWICE);
	const dir = project(MAIN);
	try {
		const bytes = saved(dir);
		const ranges = chunkBodyRanges(bytes);
		let seed: int64 = 20261121;
		const next = (bound: int32): int32 => {
			seed = (seed * 1103515245 + 12345) % 2147483648;
			return (seed % (bound as int64)) as int32;
		};
		let unhashed = 0;
		for (let i = 0; i < 150; i += 1) {
			const changed = bytes.slice(0);
			const at = next(bytes.length as int32);
			changed[at] = ((changed[at] as int32) ^ (1 + next(255))) as uint8;
			if (refusal(changed) != "") unhashed += 1;
		}
		assert unhashed == 150, `${150 - unhashed} unhashed byte changes loaded`;
		let loaded = 0;
		for (let i = 0; i < 150; i += 1) {
			const chunk = next((ranges.length / 2) as int32);
			const from = ranges[chunk * 2];
			const to = ranges[chunk * 2 + 1];
			if (to <= from) continue;
			const changed = bytes.slice(0);
			const at = from + next(to - from);
			changed[at] = ((changed[at] as int32) ^ (1 + next(255))) as uint8;
			if (refusal(rehashedArtifact(changed)) == "") loaded += 1;
		}
		assert loaded < 150;
		console.log(`random bytes: 150 of 150 unhashed refused; rehashed ${150 - loaded} refused, ${loaded} loaded`);
	} finally {
		removeAll(dir);
	}
}

test "the load-only closure reaches no parser, checker, transform or codegen module" {
	const closure = loadOnlyClosure(".");
	const front: string[] = [];
	for (const path of closure) {
		for (const dir of ["src/parser/", "src/checker/", "src/transform/", "src/codegen/", "src/analyzer/", "src/compiler/", "src/module/", "src/monomorphize/", "src/lexer/", "src/binder/"]) {
			if (path.startsWith(dir)) front.push(path);
		}
	}
	assert front.length == 0, front.join(", ");
	assert closure.includes("src/raiser/artifact.ms") && closure.includes("src/raiser/vm.ms"), closure.join(", ");
	assert closureFingerprint(".") == RAISER_RUNTIME_FINGERPRINT, `${closureFingerprint(".")} != ${RAISER_RUNTIME_FINGERPRINT} over ${closure.length} files`;
}
