// A program that does not import elliptic-curve crypto emits and links none of its modules: their parameter
// tables are baked data, so a curve module is dead code until a program reaches one of its functions. Builds
// hello world with the compiler under test ($MSC, else `./msc`) and lists the emitted C modules.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const ecModules = ["montgomery", "pcurve", "p256", "p384", "weierstrass"];

test "hello world emits none of the elliptic-curve modules" {
	const dir = `${root}/out/stdCryptoNotEmitted`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/main.ms`, "console.log(\"hi\");\n");
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	if (built.exitCode != 0) throw new Error(`${built.output}${built.errorOutput}`);
	for (const name of readDir(`${dir}/out/debug`)) {
		for (const mod of ecModules) {
			assert !name.contains(`ZcryptoZpureZ${mod}Oms`), `hello world emitted ${name}`;
		}
	}
}
