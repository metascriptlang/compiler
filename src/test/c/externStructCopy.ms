import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

const header = `struct Named { int v; char name[8]; };
typedef struct { unsigned char file[16]; int size; } Stat;
struct Outer { struct Named inner; int w; };
static struct Named named = {7, "seven"};
static Stat statBlock = {"abc", 3};
static struct Outer outer = {{9, "nine"}, 1};
static struct Named* namedAt(int i) { return i == 0 ? &named : 0; }
static Stat* statAt(int i) { return i == 0 ? &statBlock : 0; }
static struct Outer* outerAt(int i) { return i == 0 ? &outer : 0; }
`;

const program = `@include("./tag.h");
extern struct Named from "struct Named" { v: int32; name: cstring; }
extern struct Stat from "Stat" { file: uint8[16]; size: int32; }
extern struct Outer from "struct Outer" { inner: Named; w: int32; }
extern function namedAt(i: int32): Ptr<Named> | null;
extern function statAt(i: int32): Ptr<Stat> | null;
extern function outerAt(i: int32): Ptr<Outer> | null;
function nameOf(p: Ptr<Named> | null): string { return p != null ? p.name as string : "null"; }
const o = outerAt(0);
console.log(nameOf(namedAt(0)), nameOf(namedAt(1)), statAt(0)!.size, o != null ? o.inner.v : 0);
`;

function run(): string {
	const dir = `${root}/out/externStructCopy`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/tag.h`, header);
	writeFile(`${dir}/m.ms`, program);
	const built = execFileResult(msc, ["build", `${dir}/m.ms`, "--output=prog"], dir);
	if (built.exitCode != 0) return `BUILD-FAILED ${built.output}${built.errorOutput}`;
	const ran = execFileResult(`${dir}/prog`, [], dir);
	return ran.exitCode == 0 ? ran.output.trim() : `exit ${ran.exitCode} ${ran.output}${ran.errorOutput}`;
}

test "a nullable pointer to an imported struct with a C array field builds, and an imported struct copies whole" {
	assert run() == "seven null 3 9", run();
}
