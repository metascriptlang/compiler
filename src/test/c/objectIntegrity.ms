// A cached object a build finds truncated or flipped is a counted miss that recompiles, even with the link
// output gone so the link would otherwise use it. An object whose bytes are intact but whose mtime moved
// (a copied cache) is still a hit and is not counted.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readFileBytes, writeFileBytes, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const BASE = `${root}/out/objectIntegrity`;

class Run {
	code: int64 = 0;
	log: string = "";
	out: string = "";
}

function project(name: string): string {
	const dir = `${BASE}/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/a.ms`, "export function twice(x: int32): int32 { return x * 2; }\n");
	writeFile(`${dir}/main.ms`, "import { twice } from \"./a\";\nconsole.log(twice(21));\n");
	return dir;
}

function build(dir: string): Run {
	removeAll(`${dir}/out/debug/main`);
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	env.set("MSC_CACHE_DIR", `${dir}/cache`);
	const r = execFileResult(msc, ["build", "main.ms", "--time"], dir);
	const out = new Run();
	out.code = r.exitCode;
	out.log = `${r.output}${r.errorOutput}`;
	if (r.exitCode == 0) {
		const ran = execFileResult(`${dir}/out/debug/main`, [], dir);
		out.out = ran.output.trim();
	}
	return out;
}

function objectOf(dir: string): string {
	for (const n of readDir(`${dir}/cache`)) {
		if (n.endsWith(".o.cfp") && n.contains("_a_x_ms.")) return `${dir}/cache/${n.slice(0, n.length - 4)}`;
	}
	return "";
}

function bytesOf(path: string): uint8[] {
	const out: uint8[] = [];
	const r = readFileBytes(path);
	if (!r.ok) return out;
	for (let i = 0; i < r.value.length; i += 1) out.push(r.value[i]);
	return out;
}

test "a truncated or flipped object is a counted miss and the build recompiles it" {
	for (const kind of ["truncate half", "flip a byte"]) {
		const dir = project("damaged");
		const first = build(dir);
		assert first.code == 0 && first.out == "42", first.log.slice(0, 500);
		const object = objectOf(dir);
		assert object != "", "no object of a.ms in the cache";
		const intact = bytesOf(object);
		const damaged: uint8[] = kind == "truncate half" ? intact.slice(0, intact.length / 2) : intact.slice(0, intact.length);
		if (kind == "flip a byte") damaged[intact.length / 2] = (damaged[intact.length / 2] ^ 1) as uint8;
		assert writeFileBytes(object, damaged).ok, "cannot damage the object";
		const second = build(dir);
		assert second.code == 0 && second.out == "42", `${kind}: ${second.code} ${second.log}`.slice(0, 600);
		assert second.log.contains("object content changed"), `${kind}: no counted miss:\n${second.log}`.slice(0, 600);
		assert bytesOf(object).length == intact.length, `${kind}: the object was not recompiled`;
	}
}

test "an intact object with a moved mtime is still a hit and counts nothing" {
	const dir = project("touched");
	const first = build(dir);
	assert first.code == 0, first.log.slice(0, 500);
	const object = objectOf(dir);
	assert writeFileBytes(object, bytesOf(object)).ok, "cannot rewrite the object";
	const second = build(dir);
	assert second.code == 0 && second.out == "42", second.log.slice(0, 500);
	assert !second.log.contains("objectCache:"), `a rewritten identical object was counted:\n${second.log}`.slice(0, 600);
}
