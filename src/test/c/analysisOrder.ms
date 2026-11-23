// What a module's analysis reads of another module does not depend on which of the two is analysed first: each test
// builds a project of two modules that import each other with the compiler under test ($MSC, else `./msc`) and
// compares what the two emit for the same code. The single-module side is in callbackReaderClones.ms.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

function side(own: string, other: string): string {
	return `import { each${other} } from "./${other.toLowerCase()}";
export function each${own}(xs: string[], fn: (s: string) => string[]): int32 {
	let n: int32 = 0;
	for (let i = 0; i < xs.length; i++) n += fn(xs[i]).length as int32;
	return n;
}
export function run${own}(xs: string[]): int32 {
	return each${other}(xs, (s: string): string[] => s.split(" "));
}
`;
}

function emitted(name: string): string {
	const dir = `${root}/out/analysisOrder/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/a.ms`, side("A", "B"));
	writeFile(`${dir}/b.ms`, side("B", "A"));
	writeFile(`${dir}/main.ms`, "import { runA } from \"./a\";\nimport { runB } from \"./b\";\nconsole.log(runA([\"a b\", \"c\"]) + runB([\"d\"]));\n");
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	if (built.exitCode != 0) throw new Error(`${built.output}${built.errorOutput}`);
	return cUnder(`${dir}/out`);
}

function cUnder(dir: string): string {
	let code = "";
	for (const name of readDir(dir)) {
		if (name.endsWith("/")) {
			code += cUnder(`${dir}/${name.replace("/", "")}`);
			continue;
		}
		if (!name.endsWith(".c")) continue;
		const text = readFile(`${dir}/${name}`);
		if (text.ok) code += text.value;
	}
	return code;
}

function calls(code: string, token: string): int32 {
	let n: int32 = 0;
	for (const line of code.split("\n")) {
		if (line.contains(token) && line.contains("return")) n += 1;
	}
	return n;
}

test "two modules that import each other call each other's callback reader through its clone" {
	const code = emitted("cycle");
	assert calls(code, "eachAdollarlent_") == 1, "runB calls the clone of eachA";
	assert calls(code, "eachBdollarlent_") == 1, "runA calls the clone of eachB";
}
