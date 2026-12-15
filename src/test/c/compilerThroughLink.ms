import { cwd, env, execFileResult, platform } from "std/process";
import { chmod, copyFile, ensureDir, readFile, realpath, symlink, writeFile } from "std/fs";
import { isAbsolute } from "std/fs/path";

function compilerPath(): string {
	const named = env.get("MSC");
	if (named == "") return `${cwd()}/msc`;
	return isAbsolute(named) ? named : `${cwd()}/${named}`;
}

const EXE = platform == "windows" ? ".exe" : "";

function sandbox(name: string): string {
	const dir = `${cwd()}/out/compilerThroughLink-${name}-${performance.now().toString()}`;
	if (!ensureDir(dir).ok) throw new Error(`cannot create ${dir}`);
	return realpath(dir);
}

function write(path: string, text: string): void {
	if (!writeFile(path, text).ok) throw new Error(`cannot write ${path}`);
}

function link(target: string, path: string): void {
	const made = symlink(target, path);
	if (!made.ok) throw new Error(`cannot link ${path} to ${target}: ${made.error.message}`);
}

function install(dir: string, root: string): void {
	ensureDir(`${dir}/bin`);
	const exe = `${dir}/bin/msc${EXE}`;
	const compiler = compilerPath().endsWith(EXE) ? compilerPath() : `${compilerPath()}${EXE}`;
	if (!copyFile(compiler, exe).ok) throw new Error(`cannot copy ${compiler} to ${exe}`);
	if (platform != "windows") chmod(exe, 493);
	for (const tree of ["std", "runtime", "src", "vendor"]) link(`${root}/${tree}`, `${dir}/${tree}`);
}

test "execPath is the program's real path when it was started through a link" {
	if (platform == "windows") return;
	const dir = sandbox("execPath");
	write(`${dir}/where.ms`, `import { execPath } from "std/process";\nconsole.log(execPath);\n`);
	const built = execFileResult(compilerPath(), ["build", "where.ms", `--output=${dir}/where`], dir);
	assert built.exitCode == 0, built.output + built.errorOutput;
	link(`${dir}/where`, `${dir}/alias`);
	const r = execFileResult(`${dir}/alias`, [], dir);
	assert r.output.trim() == `${dir}/where`, r.output;
}

// The build moves the link itself, from a @comptime block, so the move always falls between the compiler's start and
// its later reads of std and runtime. The second install has an empty std, so any read of it fails the build.
test "a build keeps the install it started with when the link it was started through moves to another" {
	const dir = sandbox("moved");
	const root = cwd();
	install(`${dir}/first`, root);
	ensureDir(`${dir}/second/bin`);
	write(`${dir}/second/bin/msc${EXE}`, "not a compiler");
	ensureDir(`${dir}/second/std/core/system`);
	write(`${dir}/second/std/core/system/index.ms`, "");
	const started = `${dir}/msc${EXE}`;
	link(`${dir}/first/bin/msc${EXE}`, started);
	link(`${dir}/second/bin/msc${EXE}`, `${dir}/next${EXE}`);
	write(`${dir}/app.ms`, `import { rename } from "std/fs";\nconst moved = @comptime {\n\treturn rename(${JSON.stringify(`${dir}/next${EXE}`)}, ${JSON.stringify(started)}).ok;\n};\nconsole.log(\`moved \${moved}\`);\n`);
	const r = execFileResult(started, ["run", "app.ms"], dir);
	assert r.exitCode == 0 && r.output.trim().endsWith("moved true"), `exit ${r.exitCode}: ${r.output}${r.errorOutput}`;
	assert (try readFile(started) catch "") == "not a compiler";
}
