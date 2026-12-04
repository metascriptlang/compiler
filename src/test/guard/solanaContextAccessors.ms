// The account table, instruction data and result accessors of an `--os=solana` program are std
// functions (`std/solana/kernel.cms`), each a `static inline` copy in the module that calls it, and they
// read the program context through the C struct `msSolanaContext`, so the C compiler forwards the entry's
// stores to them. A table slot read as zero is declared impossible with `__builtin_unreachable`, as the
// pre-port header did: the `unreachable` statement is a raise, a call on every account read.
//
// WHY A SUBPROCESS: the observable is the C the compiler emits for a std module, which a program's own
// tests cannot reach. The compiler under test is $MSC, else `./msc`.
//
// RED MEANS: the accessors are no longer a std `static inline` function (the header defines them again
// or they went out of line), they reach the context by an integer address and a cast, or the
// zero-slot hint is a raise.
// GREEN POST-FIX: GUARD-OK.
import { execFileResult, cwd, exit, env } from "std/process";
import { writeFile, ensureDir, removeAll, exists, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const dir = `${root}/out/guardSolanaContextAccessors`;

let failed = 0;

function report(msg: string): void {
	console.log(`GUARD-FAIL ${msg}`);
	failed = failed + 1;
}

removeAll(dir);
ensureDir(dir);
writeFile(`${dir}/prog.ms`, "import { account, logU64 } from \"std/solana\";\nfunction main(): void { const first = account(0); if (first.ok) { logU64(1); } }\nmain();\n");

const built = execFileResult(msc, ["build", "prog.ms", "--os=solana", "--release", "--emit=c"], dir);
if (built.exitCode != 0) {
	report(`--emit=c failed: ${built.output}${built.errorOutput}`);
	exit(1);
}

function accessor(): string {
	const folder = `${dir}/out/release`;
	if (!exists(folder)) return "";
	for (const name of readDir(folder)) {
		if (!name.endsWith(".c")) continue;
		const text = readFile(`${folder}/${name}`);
		if (!text.ok) continue;
		const head = text.value.indexOf("static inline uint64_t msSolAccountAt__");
		if (head < 0) continue;
		const open = text.value.indexOf(") {\n", head);
		if (open < 0) continue;
		const close = text.value.indexOf("\n}\n", open);
		if (close > open) return text.value.slice(open, close);
	}
	return "";
}

const body = accessor();
if (body == "") report("no std function msSolAccountAt is emitted as a static inline in a module");
else {
	if (!body.contains("msSolContext()")) report("msSolAccountAt does not take the context from msSolContext()");
	if (!body.contains(".accountTable)[")) report("msSolAccountAt does not read the table through the context struct");
	if (!body.contains("__builtin_unreachable")) report("a table slot of zero is not declared impossible with __builtin_unreachable");
	if (body.contains("msRaiseUnreachable")) report("a table slot of zero raises: a call on every account read");
}

if (failed != 0) exit(1);
console.log("GUARD-OK");
