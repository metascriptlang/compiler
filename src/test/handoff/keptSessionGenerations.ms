// A kept session (watch, HCR) checks and builds again on each edit; what the replaced check and lowering made must not stay.
import { platform } from "std/process";
import { checkModuleGraph, createCheckSession, CheckSession } from "../../checker/orchestrator";
import { GcMode } from "../../checker/context";
import { hostTargetInfo, processTypeCount } from "../../checker/types";
import { processSymbolCount } from "../../checker/symbol";
import { MapEntry, createMapProvider, loadModuleGraph } from "../../module/loader";
import { resetBuildState, createBuildSession, BuildSession, heldCounts } from "../../compiler/buildSession";
import { compileRaiserChunks, runRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { linkRaiserChunks } from "../../codegen/raiser/chunks";
import { liveGenerations } from "../../checker/generation";
import { collectCycles } from "std/runtime";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const LIB = "export class Box<T> { v: T; constructor(v: T) { this.v = v; } }\nexport function twice<T>(x: T): T[] { return [x, x]; }\n";
const MAIN = (n: int32): string => `import { Box, twice } from "./lib";\nconst b = new Box<string>("s");\nconst xs: int32[] = twice(${n});\nconsole.log(b.v, xs.length);\nfunction local${n % 2}(): int32 { return ${n}; }\n`;

function check(session: CheckSession, n: int32): void {
	const entries: MapEntry[] = [{ entryPath: "/k/lib.ms", entrySource: LIB }, { entryPath: "/k/main.ms", entrySource: MAIN(n) }];
	const graph = loadModuleGraph("/k/main.ms", createMapProvider(entries));
	checkModuleGraph(graph, "", ".cms", platform, hostTargetInfo(), GcMode.Drc, null, session);
}

function held(): string {
	return `${processSymbolCount()} symbols, ${processTypeCount()} types`;
}

test "a kept session's edits of one module leave the process holding no more than after the second" {
	resetBuildState();
	const session = createCheckSession(true);
	check(session, 0);
	check(session, 1);
	const settled = held();
	for (let n = 2; n < 10; n += 1) check(session, n);
	assert held() == settled, `after 8 more edits: ${held()}; after 2: ${settled}`;
}

const BUILT_LIB = (n: int32): string => `export class Box<T> {\n\tv: T;\n\tconstructor(v: T) {\n\t\tthis.v = v;\n\t}\n}\n\nexport function twice<T>(x: T): T[] {\n\treturn [x, x];\n}\n\nexport function base(): int32 {\n\treturn ${n % 3};\n}\n`;
const BUILT_MAIN = (n: int32): string => `import { Box, twice, base } from "./lib";\n\nconst b = new Box<string>("s");\nconst xs: int32[] = twice(${n});\nconst m = new Map<string, Box<int32>>();\nm.set("k", new Box<int32>(base()));\nconsole.log(\`\${b.v} \${xs.length} \${m.get("k")!.v}\`);\n`;

function printed(entry: string, session: BuildSession): string {
	let out = "";
	const ctx = runRaiser(linkRaiserChunks(compileRaiserChunks(entry, newCliOptions(), session)).module, ["main"], (text: string): void => {
		out = out + text;
	});
	return ctx.lastError != "" ? `${out.trim()} error: ${ctx.lastError}` : out.trim();
}

function held(session: BuildSession): string {
	collectCycles();
	return `${processSymbolCount()} symbols, ${processTypeCount()} types, ${liveGenerations()} generations, session ${heldCounts(session).join("/")}`;
}

test "a kept build session's edits of one module leave the process holding no more than after the fourth" {
	const dir = `${tmpDir()}/ms-keptSessionHeld-${String(Math.floor(Math.random() * 1000000000))}`;
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	try {
		const session = createBuildSession(true);
		const outs: string[] = [];
		const series: string[] = [];
		for (let n = 0; n < 10; n += 1) {
			writeFile(`${dir}/lib.ms`, BUILT_LIB(n % 2 == 0 ? n : 0));
			writeFile(`${dir}/main.ms`, BUILT_MAIN(n));
			outs.push(printed(`${dir}/main.ms`, session));
			series.push(held(session));
		}
		assert outs[9] == "s 2 0", outs.join(" | ");
		assert series[9] == series[3], series.join("\n");
	} finally {
		removeAll(dir);
	}
}
