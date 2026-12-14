import { cwd, env, execFileCapture, platform } from "std/process";
import { chmod, copyFile, ensureDir, writeFile } from "std/fs";
import { isAbsolute } from "std/fs/path";

function compilerPath(): string {
	const named = env.get("MSC");
	if (named != "") return isAbsolute(named) ? named : `${cwd()}/${named}`;
	return `${cwd()}/msc`;
}

interface Stored {
	compiler: string;
	work: string;
}

function storedCompiler(name: string): Stored {
	const dir = `${cwd()}/out/libDir-${name}-${performance.now().toString()}`;
	const compiler = `${dir}/o/0123abcd/msc`;
	ensureDir(`${dir}/o/0123abcd`);
	ensureDir(`${dir}/work`);
	if (!copyFile(compilerPath(), compiler).ok || !chmod(compiler, 0o755).ok) throw new Error("cannot place a compiler in " + dir);
	if (!writeFile(`${dir}/work/main.ms`, `console.log("built against the named root");\n`).ok) throw new Error("cannot write " + dir);
	return { compiler, work: `${dir}/work` };
}

function run(s: Stored, vars: string[]): string {
	const r = execFileCapture("env", ["-u", "MSC_LIB_DIR"].concat(vars).concat(["MSC_NO_UPDATE_CHECK=1", s.compiler, "run", "--colors=off", "main.ms"]), s.work);
	return r.ok ? r.value : "FAILED " + r.error.output + r.error.errorOutput;
}

test "a compiler standing outside its tree builds against the root MSC_LIB_DIR names" {
	if (platform == "windows") return;
	const s = storedCompiler("named");
	const alone = run(s, []);
	assert alone.startsWith("FAILED"), alone;
	const out = run(s, [`MSC_LIB_DIR=${cwd()}`]);
	assert !out.startsWith("FAILED") && out.includes("built against the named root"), out;
}

test "a named root that holds no std stops the compiler, naming it" {
	if (platform == "windows") return;
	const s = storedCompiler("empty");
	const out = run(s, [`MSC_LIB_DIR=${s.work}`]);
	assert out.startsWith("FAILED"), out;
	assert out.includes(`MSC_LIB_DIR=${s.work}: no std/core/system/index.ms under it`), out;
}
