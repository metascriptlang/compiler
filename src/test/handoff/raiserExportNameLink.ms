import { compileRaiser, compileRaiserChunks, runRaiser } from "../../compiler/compile";
import { linkRaiserChunks } from "../../codegen/raiser/chunks";
import { RaiserModule } from "../../raiser/module";
import { setRecoverableBuild, BUILD_STOPPED } from "../../compiler/io";
import { ModuleError } from "../../module/graph";
import { CliOptions, newCliOptions } from "../../compiler/options";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

function linkedChunks(file: string, opts: CliOptions): RaiserModule {
	const linked = linkRaiserChunks(compileRaiserChunks(file, opts));
	for (const e of linked.diagnostics) if (e.fatal) throw new Error(e.message);
	return linked.module;
}

function raiserPrints(source: string): string {
	return raiserPrintsFiles(source, "", false);
}

function raiserPrintsFiles(source: string, defs: string, chunked: boolean): string {
	const dir = tmpDir() + "/ms-exportNameLink-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	const file = dir + "/main.ms";
	if (!writeFile(file, source).ok) throw new Error(`cannot write ${file}`);
	if (defs != "" && !writeFile(dir + "/defs.ms", defs).ok) throw new Error(`cannot write ${dir}/defs.ms`);
	const refusals: string[] = [];
	const opts = newCliOptions();
	opts.structuredErrorHook = (path: string, e: ModuleError): void => { refusals.push(e.message); };
	setRecoverableBuild(true);
	try {
		const printed: string[] = [];
		const mod: RaiserModule = chunked ? linkedChunks(file, opts) : compileRaiser(file, opts);
		const ctx = runRaiser(mod, [file], (text: string): void => { printed.push(text); }, false);
		return ctx.lastError != "" ? ctx.lastError : printed.join("|");
	} catch (e) {
		if (e.message != BUILD_STOPPED) return `compile refused: ${e.message}`;
		return `compile refused: ${refusals.join("; ")}`;
	} finally {
		setRecoverableBuild(false);
		removeAll(dir);
	}
}

const DEFINITION = `@exportName("linkProbe")\nfunction probe(a: int32, b: int32): int32 { return a + b; }\n`;

test "an extern named like an exported definition runs that definition" {
	const printed = raiserPrints(`extern function linkProbe(a: int32, b: int32): int32;\n${DEFINITION}console.log(linkProbe(40, 2));\n`);
	assert printed == "42", printed;
}

test "an extern whose parameter differs from the exported definition is refused by both declarations" {
	const refused = raiserPrints(`extern function linkProbe(a: int32, b: float64): int32;\n${DEFINITION}console.log(linkProbe(40, 2));\n`);
	assert refused.includes("compile refused:") && refused.includes("extern 'linkProbe' is declared (int32, float64) => int32") && refused.includes("'probe' in") && refused.includes("is (int32, int32) => int32"), refused;
}

test "an extern whose result differs from the exported definition is refused by both declarations" {
	const refused = raiserPrints(`extern function linkProbe(a: int32, b: int32): string;\n${DEFINITION}console.log(linkProbe(40, 2));\n`);
	assert refused.includes("compile refused:") && refused.includes("extern 'linkProbe' is declared") && refused.includes("the definition exported under that name, 'probe'"), refused;
}

test "an extern variable whose type differs from the exported variable is refused by both declarations" {
	const refused = raiserPrints(`@exportName("linkCounter")\nlet counter: int32 = 5;\nextern let linkCounter: float64;\nconsole.log(linkCounter);\n`);
	assert refused.includes("compile refused:") && refused.includes("extern 'linkCounter' is declared") && refused.includes("'counter'"), refused;
}

const STRUCT_DEFS = `export struct Pair { a: int32; b: string; }
@exportName("linkSwap")
export function swap(p: Pair): Pair { return { a: p.a + 1, b: p.b + "!" }; }
`;

const STRUCT_MAIN = `import { Pair } from "./defs";
extern function linkSwap(p: Pair): Pair;
const out = linkSwap({ a: 1, b: "x" });
console.log(out.a + out.b);
`;

test "an extern in one module runs the definition another module exports, a struct and a string crossing" {
	assert raiserPrintsFiles(STRUCT_MAIN, STRUCT_DEFS, false) == "2x!", raiserPrintsFiles(STRUCT_MAIN, STRUCT_DEFS, false);
}

test "that call runs through chunks, the extern and the definition in different chunks" {
	assert raiserPrintsFiles(STRUCT_MAIN, STRUCT_DEFS, true) == "2x!", raiserPrintsFiles(STRUCT_MAIN, STRUCT_DEFS, true);
}

const BEFORE = `extern function linkLate(a: int32): int32;
console.log(linkLate(2));
@exportName("linkLate")
function late(a: int32): int32 { return a * 21; }
`;

test "an extern called before its definition in source order runs the definition" {
	assert raiserPrintsFiles(BEFORE, "", false) == "42", raiserPrintsFiles(BEFORE, "", false);
}

test "that call runs through chunks" {
	assert raiserPrintsFiles(BEFORE, "", true) == "42", raiserPrintsFiles(BEFORE, "", true);
}

test "a mismatch is refused through chunks by both declarations" {
	const refused = raiserPrintsFiles(`extern function linkProbe(a: int32, b: float64): int32;\n${DEFINITION}console.log(linkProbe(40, 2));\n`, "", true);
	assert refused.includes("compile refused:") && refused.includes("extern 'linkProbe' is declared") && refused.includes("the definition exported under that name, 'probe'"), refused;
}
