import { cwd, env, execFileCapture } from "std/process";
import { writeFile, ensureDir, readDir } from "std/fs";
import { isAbsolute } from "std/fs/path";

function compilerPath(): string {
	const named = env.get("MSC");
	if (named != "") return isAbsolute(named) ? named : `${cwd()}/${named}`;
	return `${cwd()}/msc`;
}

const yieldInExpression = `function* g(): Generator<int32, void, int32> { console.log(1 + (yield 2)); }
const it = g();
it.next(0);
it.next(5);
`;
const yieldRefusal = "a yield or await inside an expression is not supported on the C backend yet";

const float32ReadTwice = `class H { n: float32 = 1; }
const h = new H();
function holder(): H { return h; }
holder().n += 1.5;
console.log(h.n);
`;
const float32Refusal = "float32 '+=' needs a left side that can be read twice";

function sandbox(name: string, source: string): string {
	const dir = `${cwd()}/out/checkFull-${name}-${performance.now().toString()}`;
	ensureDir(dir);
	if (!writeFile(`${dir}/main.ms`, source).ok) throw new Error(`cannot write ${dir}/main.ms`);
	return dir;
}

interface Outcome {
	ok: boolean;
	text: string;
}

function msc(dir: string, args: string[]): Outcome {
	const r = execFileCapture(compilerPath(), args.concat(["main.ms", "--colors=off"]), dir);
	return r.ok ? { ok: true, text: r.value } : { ok: false, text: r.error.output + r.error.errorOutput };
}

function writtenOutputs(dir: string, rel: string, found: string[]): string[] {
	for (const entry of readDir(rel == "" ? dir : `${dir}/${rel}`)) {
		const path = rel == "" ? entry : `${rel}/${entry}`;
		if (entry.endsWith("/")) writtenOutputs(dir, path.slice(0, path.length - 1), found);
		else if (path != "main.ms" && !path.includes(".cache/")) found.push(path);
	}
	return found;
}

test "check --full refuses on C the late refusal build gives, which plain check passes" {
	const dir = sandbox("yieldC", yieldInExpression);
	const plain = msc(dir, ["check"]);
	assert plain.ok && plain.text.includes("OK no type errors in"), plain.text;
	const full = msc(dir, ["check", "--full"]);
	assert !full.ok && full.text.includes(yieldRefusal), full.text;
}

test "check --full follows --target: js lowers the yield C refuses" {
	const full = msc(sandbox("yieldJs", yieldInExpression), ["check", "--full", "--target=js"]);
	assert full.ok && full.text.includes("OK no errors in"), full.text;
}

test "check --full --target=js refuses the late refusal the js build gives, which C accepts" {
	const dir = sandbox("float32", float32ReadTwice);
	const plain = msc(dir, ["check", "--target=js"]);
	assert plain.ok && plain.text.includes("OK no type errors in"), plain.text;
	const js = msc(dir, ["check", "--full", "--target=js"]);
	assert !js.ok && js.text.includes(float32Refusal), js.text;
	const c = msc(dir, ["check", "--full"]);
	assert c.ok && c.text.includes("OK no errors in"), c.text;
}

test "a clean program passes check --full on C and js and nothing is emitted" {
	const dir = sandbox("clean", `console.log("hello");\n`);
	const c = msc(dir, ["check", "--full"]);
	assert c.ok && c.text.includes("OK no errors in"), c.text;
	const js = msc(dir, ["check", "--full", "--target=js"]);
	assert js.ok && js.text.includes("OK no errors in"), js.text;
	const written = writtenOutputs(dir, "", []);
	assert written.length == 0, written.join(", ");
}

test "--full outside check is refused by name" {
	const r = msc(sandbox("build", `console.log("hello");\n`), ["build", "--full"]);
	assert !r.ok && r.text.includes("--full requires check"), r.text;
}
