import { cwd, env, execFileCapture, platform } from "std/process";
import { exists, writeFile, ensureDir } from "std/fs";
import { isAbsolute } from "std/fs/path";

function compilerPath(): string {
	const named = env.get("MSC");
	if (named != "") return isAbsolute(named) ? named : `${cwd()}/${named}`;
	return `${cwd()}/msc`;
}

const modules: string[][] = [
	["main.ms", `import "./a";\nimport "./b";\nimport "./c";\nimport "./d";\n`],
	["a.ms", `test "a passes" { assert 1 + 1 == 2; }\n`],
	["b.ms", `test "b passes" { assert 2 + 1 == 3; }\n`],
	["c.ms", `test "c passes" { assert 2 + 2 == 4; }\n`],
	["d.ms", `test "d breaks" { assert 2 + 2 == 5; }\n`],
];

function sandbox(name: string): string {
	const dir = `${cwd()}/out/testsNoExec-${name}-${performance.now().toString()}`;
	ensureDir(dir);
	for (const module of modules) {
		if (!writeFile(`${dir}/${module[0]}`, module[1]).ok) throw new Error("cannot write " + dir);
	}
	return dir;
}

function ran(program: string, args: string[], dir: string): string {
	const r = execFileCapture(program, args, dir);
	return r.ok ? "OK " + r.value : `FAILED(${r.error.exitCode}) ` + r.error.output + r.error.errorOutput;
}

function mscTest(dir: string, flags: string[]): string {
	return ran(compilerPath(), ["test", "main.ms", "--tests-in-dir", "--colors=off"].concat(flags), dir);
}

function binaryIn(dir: string): string {
	return `${dir}/main-tests${platform == "windows" ? ".exe" : ""}`;
}

function moduleLines(out: string): string[] {
	const picked: string[] = [];
	for (const line of out.split("\n")) {
		const end = line.indexOf(".ms (1) ");
		if (end < 0) continue;
		const path = line.substring(0, end + 3);
		picked.push(path.substring(path.lastIndexOf("/") + 1));
	}
	return picked.sort();
}

function linkedOnly(name: string, flags: string[]): string {
	const dir = sandbox(name);
	const bin = binaryIn(dir);
	const out = mscTest(dir, ["--tests-no-exec", `--output=${bin}`].concat(flags));
	if (!out.startsWith("OK ") || out.includes("Test Files") || out.includes("d breaks") || !exists(bin)) throw new Error(`--tests-no-exec should link ${bin} and run nothing: ${out}`);
	return dir;
}

test "msc test --tests-no-exec links the binary at --output= and runs no test" {
	linkedOnly("link", []);
}

test "a run-time shard of the linked binary runs the modules its compile-time shard runs" {
	const dir = linkedOnly("shard", []);
	for (const shard of ["0/2", "1/2"]) {
		const atRun = ran(binaryIn(dir), [`--shard=${shard}`], dir);
		const atCompile = mscTest(dir, [`--tests-shard=${shard}`]);
		const picked = moduleLines(atRun);
		assert picked.length == 2 && picked.join(",") == moduleLines(atCompile).join(","), `${shard}: run time\n${atRun}\ncompile time\n${atCompile}`;
		assert atRun.startsWith("FAILED") == atCompile.startsWith("FAILED"), `${shard}: run time\n${atRun}\ncompile time\n${atCompile}`;
	}
}

test "a run-time shard of a danger build splits the modules between the shards" {
	const dir = linkedOnly("danger", ["--danger"]);
	const first = moduleLines(ran(binaryIn(dir), ["--shard=0/2"], dir));
	const second = moduleLines(ran(binaryIn(dir), ["--shard=1/2"], dir));
	assert first.concat(second).sort().join(",") == "a.ms,b.ms,c.ms,d.ms", `${first.join(",")} | ${second.join(",")}`;
}

test "the linked binary refuses a shard outside its count by name" {
	const dir = linkedOnly("bad", []);
	for (const bad of ["2/2", "1/0", "x/2", "1"]) {
		const out = ran(binaryIn(dir), [`--shard=${bad}`], dir);
		assert out.startsWith("FAILED(2)") && out.includes(`--shard wants <index>/<count> with 0 <= index < count, got '${bad}'`), out;
	}
}

test "msc test --target=js refuses --tests-no-exec by name" {
	const out = mscTest(sandbox("js"), ["--target=js", "--tests-no-exec"]);
	assert out.startsWith("FAILED"), out;
	assert out.includes("--tests-no-exec links a C test binary"), out;
}
