// A module's final lowered tree is written as rows and read back before the rest of the build
// sees it (MSC_LOWER_ROUNDTRIP=1), and the build must not be able to tell: every emitted C file and
// the program's output are the same with and without the flag. Each program exercises one thing a
// checked tree never holds: an inlined iterator body, loop labels, a lowered switch, a lifted closure
// with its env, a destructor hook on a generic instance, an async state machine.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Built {
	ok: boolean = false;
	log: string = "";
	files: string[] = [];
	texts: string[] = [];
	output: string = "";
}

function filesUnder(dir: string, prefix: string, out: Built): void {
	for (const name of readDir(dir)) {
		if (name.endsWith("/")) {
			filesUnder(`${dir}/${name.replace("/", "")}`, `${prefix}${name}`, out);
			continue;
		}
		if (!name.endsWith(".c")) continue;
		const text = readFile(`${dir}/${name}`);
		if (!text.ok) continue;
		out.files.push(`${prefix}${name}`);
		out.texts.push(text.value);
	}
}

function build(name: string, source: string, danger: boolean, flag: boolean): Built {
	const dir = `${root}/out/loweredRoundTrip/${name}${danger ? "Danger" : ""}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/main.ms`, source);
	env.set("MSC_LOWER_ROUNDTRIP", flag ? "1" : "");
	const args = ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"];
	const runArgs = ["run"];
	if (danger) {
		args.push("--danger");
		runArgs.push("--danger");
	}
	runArgs.push(`${dir}/main.ms`);
	const r = execFileResult(msc, args, dir);
	const out = new Built();
	out.ok = r.exitCode == 0;
	out.log = `${r.output}${r.errorOutput}`;
	if (out.ok) {
		filesUnder(`${dir}/out`, "", out);
		const ran = execFileResult(msc, runArgs, dir);
		out.output = `${ran.exitCode}|${ran.output}`;
	}
	env.set("MSC_LOWER_ROUNDTRIP", "");
	return out;
}

function firstDifference(a: Built, b: Built): string {
	if (!a.ok || !b.ok) return `build failed: ${a.ok ? "" : a.log} ${b.ok ? "" : b.log}`.substring(0, 1500);
	if (a.files.length != b.files.length) return `${a.files.length} C files without the flag, ${b.files.length} with it`;
	for (let i = 0; i < a.files.length; i += 1) {
		if (a.files[i] != b.files[i]) return `file ${a.files[i]} against ${b.files[i]}`;
		if (a.texts[i] == b.texts[i]) continue;
		const x = a.texts[i].split("\n");
		const y = b.texts[i].split("\n");
		for (let k = 0; k < x.length && k < y.length; k += 1) {
			if (x[k] != y[k]) return `${a.files[i]}:${k + 1}: ${x[k]} | ${y[k]}`;
		}
		return `${a.files[i]}: lengths ${x.length} and ${y.length}`;
	}
	if (a.output != b.output) return `output ${a.output} against ${b.output}`;
	return "";
}

function same(name: string, source: string, expected: string): string {
	for (const danger of [false, true]) {
		const off = build(name, source, danger, false);
		const on = build(name, source, danger, true);
		const moved = firstDifference(off, on);
		if (moved != "") return `${name}${danger ? " --danger" : ""}: ${moved}`;
		if (off.files.length == 0) return `${name} emitted no C`;
		if (!off.output.startsWith("0|") || !off.output.contains(expected)) return `${name}: ${off.output}`;
	}
	return "";
}

test "an inlined iterator body keeps its inline frames through the round trip" {
	const moved = same("inlined", `function* count(n: int32): Iterator<int32> {
	for (let i: int32 = 0; i < n; i++) {
		yield i;
	}
}
function* tail(this xs: string[], from: int32): Iterator<string> {
	for (let i: int32 = from; i < xs.length; i++) {
		yield xs[i];
	}
}
let sum: int32 = 0;
for (const x of count(5)) {
	if (x == 3) break;
	sum += x;
}
let joined: string = "";
const words: string[] = ["a", "b", "c"];
for (const w of words.tail(1)) {
	joined = joined + w;
}
console.log(sum, joined);
`, "3 bc\n");
	assert moved == "", moved;
}

test "loop labels (for, for-of, do-while) and a lowered switch keep their lowering fields through the round trip" {
	const moved = same("labels", `const xs: int32[] = [1, 2, 3];
for (let i: int32 = 0; i < 4; i++) {
	switch (i) {
		case 1: continue;
		case 3: break;
		default: console.log(i);
	}
}
for (const x of xs) {
	switch (x) {
		case 1: continue;
		default: console.log(x);
	}
}
let k: int32 = 0;
do {
	k++;
	switch (k) {
		case 1: continue;
		default: console.log(k);
	}
} while (k < 3);
`, "0\n2\n2\n3\n2\n3\n");
	assert moved == "", moved;
}

test "a lifted closure keeps its env through the round trip" {
	const moved = same("closure", `function make(n: int32): () => int32 {
	let c: int32 = n;
	return (): int32 => {
		c += 1;
		return c;
	};
}
const f = make(5);
f();
console.log(f());
`, "7\n");
	assert moved == "", moved;
}

test "a lifted destructor hook of a generic instance keeps its owner through the round trip" {
	const moved = same("hook", `class Bag<T> {
	n: T;
	constructor(n: T) { this.n = n; }
	onDestroy(): void { console.log("bye"); }
}
function use(): int32 {
	const b = new Bag<int32>(3);
	return b.n;
}
console.log(use());
`, "bye\n3\n");
	assert moved == "", moved;
}

test "an async routine keeps its state machine through the round trip" {
	const moved = same("async", `async function add(a: int32, b: int32): Promise<int32> {
	return a + b;
}
async function run(): Promise<void> {
	const x = await add(1, 2);
	console.log(x);
}
run();
`, "3\n");
	assert moved == "", moved;
}

test "a negative zero literal keeps its sign through the round trip" {
	const moved = same("negativeZero", `function zero(): float64 {
	return -0.0;
}
console.log(1 / zero());
`, "-Infinity\n");
	assert moved == "", moved;
}
