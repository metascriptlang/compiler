import { cwd, env, execFileCapture } from "std/process";
import { writeFile, readFile, ensureDir } from "std/fs";
import { isAbsolute } from "std/fs/path";

function compilerPath(): string {
	const named = env.get("MSC");
	if (named != "") return isAbsolute(named) ? named : `${cwd()}/${named}`;
	return `${cwd()}/msc`;
}

function read(path: string): string {
	const r = readFile(path);
	return r.ok ? r.value : "";
}

function buildJs(name: string, source: string): string {
	const dir = `${cwd()}/out/jsFunctionKept-${name}-${performance.now().toString()}`;
	ensureDir(dir);
	if (!writeFile(`${dir}/main.ms`, source).ok) throw new Error("cannot write the program");
	const r = execFileCapture(compilerPath(), ["build", "--target=js", `--output=${dir}/main.js`, `${dir}/main.ms`], dir);
	if (!r.ok) throw new Error(r.error.output + r.error.errorOutput);
	return `${dir}/main.js`;
}

const AS_KEPT = "import { JsFunction } from \"std/ffi\";\nlet total: int32 = 0;\n"
	+ "extern function jsOn(name: string, f: JsFunction<(n: int32) => void>): void;\n"
	+ "function onTick(n: int32): void { total += n; }\n"
	+ "function keep(f: JsFunction<(n: int32) => void>): JsFunction<(n: int32) => void> { return f; }\n"
	+ "class Holder { f: JsFunction<(n: int32) => void>; constructor(f: JsFunction<(n: int32) => void>) { this.f = f; } }\n"
	+ "const k = new Holder(keep(JsFunction.from((n: int32): void => { total += n; })));\n"
	+ "const m = new Holder(JsFunction.from(onTick));\n"
	+ "jsOn(\"tick\", k.f);\njsOn(\"tock\", JsFunction.from(onTick));\nconsole.log(total);\n";

test "JS: from makes a new forwarding function and an extern call receives it" {
	const text = read(buildJs("emit", AS_KEPT));
	assert text.indexOf("JsFunction") < 0, text.slice(text.indexOf("JsFunction") - 200, text.indexOf("JsFunction") + 200);
	assert text.indexOf("(...args) =>") >= 0, text;
	assert text.indexOf("\"tock\", from_") >= 0, text;
}

const RUN = "import { JsFunction } from \"std/ffi\";\n"
	+ "type Tick = JsFunction<(n: int32) => int32>;\n"
	+ "extern function jsOn(name: string, f: Tick): void;\n"
	+ "let total: int32 = 0;\n"
	+ "const bump = (n: int32): int32 => { total += n; if (n < 0) throw new Error(\"negative\"); return total; };\n"
	+ "const a = JsFunction.from(bump);\nconst b = JsFunction.from(bump);\n"
	+ "jsOn(\"a1\", a);\njsOn(\"a2\", a);\njsOn(\"b\", b);\n";

const PRELUDE = "const seen = {};\nglobalThis.jsOn = (name, f) => { seen[name] = f; };\n";
const EPILOGUE = "\nconst out = [seen.a1 === seen.a2, seen.a1 !== seen.b, seen.a1(2), seen.b(3)];\n"
	+ "let thrown = \"\";\ntry { seen.a1(-1); } catch (e) { thrown = e.message; }\nconsole.log(out.join(\",\") + \"|\" + thrown);\n";

test "JS run: one owner is one function, two owners of a closure are two, calls forward arguments, results and throws" {
	const file = buildJs("run", RUN);
	const text = read(file);
	assert writeFile(file, PRELUDE + text + EPILOGUE).ok;
	const r = execFileCapture("node", [file]);
	assert r.ok, r.ok ? "" : r.error.errorOutput;
	assert r.value.trim() == "true,true,2,5|negative", r.value;
}
