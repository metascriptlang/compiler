import { execFileResult, cwd, env, platform } from "std/process";
import { writeFile, ensureDir, removeAll, readDir, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const SWITCHES = ["MSC_NO_GLOBAL_CACHE", "MSC_NO_PRELUDE_PACK", "MSC_GLOBAL_CACHE_DIR", "MSC_CACHE_DIR"];

function scratchRoot(): string {
	const base = platform == "windows" ? "C:/tmp" : "/tmp";
	ensureDir(base);
	let n = performance.now() as int64;
	while (exists(`${base}/msc-macro-cache-states-${n}`)) n = n + 1;
	return `${base}/msc-macro-cache-states-${n}`;
}

function macroProgram(body: string): string {
	return `import { Node, NodeKind } from "std/meta";
macro probe(n: Node): Node { ${body} return { kind: NodeKind.StringLiteral, line: n.line, column: n.column, value: text }; }
console.log(probe(0));
`;
}

function packsIn(store: string): int32 {
	let count = 0;
	if (!exists(`${store}/prelude`)) return 0;
	for (const stamp of readDir(`${store}/prelude`)) {
		if (!stamp.endsWith("/")) continue;
		for (const name of readDir(`${store}/prelude/${stamp}`)) if (name.endsWith(".pk")) count += 1;
	}
	return count;
}

function runInEachCacheState(source: string): string[] {
	const prev = SWITCHES.map((name: string): string => env.get(name));
	for (const name of SWITCHES) env.delete(name);
	const dir = scratchRoot();
	ensureDir(dir);
	writeFile(`${dir}/main.ms`, source);
	const store = `${dir}/store`;
	const results: string[] = [];
	try {
		const states = [["--no-global-cache"], [`--global-cache-dir=${store}`], [`--global-cache-dir=${store}`]];
		for (let i = 0; i < states.length; i += 1) {
			const r = execFileResult(msc, ["run", `--cache-dir=${dir}/local${i}`, ...states[i], "main.ms"], dir);
			const lines = r.output.trim().split("\n");
			results.push(r.exitCode == 0 ? `printed ${lines[lines.length - 1].trim()}` : `exit ${r.exitCode}: ${(r.output + r.errorOutput).trim()}`);
			if (i == 1) results.push(`packs ${packsIn(store) > 0}`);
		}
	} finally {
		for (let i = 0; i < SWITCHES.length; i += 1) {
			if (prev[i] == "") env.delete(SWITCHES[i]);
			else env.set(SWITCHES[i], prev[i]);
		}
		removeAll(dir);
	}
	return results;
}

function stateMismatch(source: string, printed: string): string {
	const r = runInEachCacheState(source);
	const want = `printed ${printed}`;
	return r[0] == want && r[1] == want && r[2] == "packs true" && r[3] == want ? "" : r.join("\n");
}

test "a macro body calling Buffer.alloc prints 13 without a store, with a fresh store and with the pack it wrote" {
	const mismatch = stateMismatch(macroProgram("const b = Buffer.alloc(4); b[1] = 9; const text = `${b[1] + b.length}`;"), "13");
	assert mismatch == "", mismatch;
}

test "a macro body calling Uint8Array.from prints 11 without a store, with a fresh store and with the pack it wrote" {
	const mismatch = stateMismatch(macroProgram("const b = Uint8Array.from([4, 9]); const text = `${b[1] + b.length}`;"), "11");
	assert mismatch == "", mismatch;
}

test "a macro body calling setTimeout is refused with one diagnostic without a store, with a fresh store and with the pack it wrote" {
	const r = runInEachCacheState(`import { Node, NodeKind } from "std/meta";
export macro starts(node: Node): Node {
	const t = setTimeout((): void => {}, 0);
	return { kind: NodeKind.StringLiteral, line: node.line, column: node.column, value: "x" };
}
console.log(starts(0));
`);
	const text = r.join("\n");
	assert r[0].startsWith("exit 1: ") && r[0].contains("at comptime: symbol is mutable") && !r[0].contains("internal"), text;
	assert r[2] == "packs true" && r[1] == r[0] && r[3] == r[0], text;
}
