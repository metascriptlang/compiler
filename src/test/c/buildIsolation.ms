import { env } from "std/process";
import { removeAll } from "std/fs";
import { join } from "std/fs/path";
import { compileToC } from "../helpers";
import { resetBuildState } from "../../compiler/buildSession";
import { buildPreludeContext, preludeContextFor, checkProgram, checkProgramWithRegistry } from "../../checker/checkPass";
import { dispatchEntryCount, CheckerContext, ExportRegistry, createContext, errorCount } from "../../checker/context";
import { duVariantRegistry, duVariantMark, duVariantsFrom, TargetInfo } from "../../checker/types";
import { Type } from "../../ast/node";
import { preludePackStats, writePreludePack, tryLoadPreludePack, emptyPreludeTables } from "../../checker/preludePack";
import { parseSource } from "../../parser/statements/validation";
import { resolveRuntimeDir } from "../../utils/path";
import { ModuleGraph, Module } from "../../module/graph";
import { deferredEffectMark } from "../../checker/effects";
import { createDefineTable } from "../../compiler/defines";

const MAP_SRC = "const m = new Map<string, int32>();\nm.set(\"k\", 1);\nconst s = new HashSet<string>([\"a\"]);\nconsole.log(m.get(\"k\"), s.size);\n";
const CLASS_SRC = "class A { v: int32; constructor(v: int32 = 3) { this.v = v; } f(): int32 { return this.v; } }\nclass B extends A { f(): int32 { return this.v + 1; } }\nconst x: A = new B();\nconsole.log(x.f());\n";
const DU_SRC = "type Shape = { kind: \"c\", r: float64 } | { kind: \"s\", w: float64 };\nfunction area(s: Shape): float64 { return s.kind == \"c\" ? s.r * s.r : s.w * s.w; }\nconsole.log(area({ kind: \"c\", r: 2.0 }));\n";

const VIEW_SRC = "class Sym { name: string = \"\"; }\nfunction placedOf(m: Readonly<HashMap<Sym, Sym>>, s: Readonly<Sym>): Readonly<Sym> { return m.readonlyGet(s) ?? s; }\nconsole.log(placedOf(new HashMap<Sym, Sym>(), new Sym()).name);\n";

function perBuildTables(ctx: CheckerContext): string {
	return `${duVariantRegistry().length}|${dispatchEntryCount(ctx.dispatchRegistry)}`;
}

function preludeWithoutPack(): CheckerContext {
	env.set("MSC_NO_PRELUDE_PACK", "1");
	try {
		return buildPreludeContext("", createDefineTable(), ".cms");
	} finally {
		env.delete("MSC_NO_PRELUDE_PACK");
	}
}

function sameC(a: Result<string, string>, b: Result<string, string>): boolean {
	return a.ok && b.ok && a.value == b.value;
}

test "a compile emits the same C whatever the compiles before it built" {
	const t32: TargetInfo = { ptrSize: 4, floatSize: 8, cpu: "i386", os: "linux" };
	const map1 = compileToC(MAP_SRC);
	const class1 = compileToC(CLASS_SRC);
	const du1 = compileToC(DU_SRC);
	const map32First = compileToC(MAP_SRC, t32);
	assert sameC(compileToC(MAP_SRC), map1);
	assert sameC(compileToC(CLASS_SRC), class1);
	assert sameC(compileToC(DU_SRC), du1);
	assert sameC(compileToC(MAP_SRC, t32), map32First);
}

test "a view of the shared prelude brings what loading that prelude puts in the per-build tables" {
	compileToC("const x: int32 = 1;\n");
	resetBuildState();
	const empty = perBuildTables(createContext());
	const loaded = perBuildTables(preludeWithoutPack());
	resetBuildState();
	assert perBuildTables(createContext()) == empty;
	const view = preludeContextFor("", ".cms", createDefineTable());
	assert loaded != empty;
	assert perBuildTables(view) == loaded, `view ${perBuildTables(view)}, loaded ${loaded}, empty ${empty}`;
}

test "a prelude checked from source settles the effect checks its modules queued, so none runs in a later program's check" {
	resetBuildState();
	const before = deferredEffectMark();
	preludeWithoutPack();
	assert deferredEffectMark() == before, `${deferredEffectMark() - before} deferred effect checks left by the prelude`;
}

const PACK_ENV = ["HOME", "MSC_GLOBAL_CACHE_DIR", "MSC_NO_GLOBAL_CACHE", "MSC_NO_PRELUDE_PACK"];

function withPrivatePackCache(run: (std: string) => void): void {
	const prev = PACK_ENV.map((name: string): string => env.get(name));
	const home = `out/test/buildIsolationHome.${performance.now()}`;
	env.set("HOME", home);
	env.delete("MSC_GLOBAL_CACHE_DIR");
	env.delete("MSC_NO_GLOBAL_CACHE");
	env.delete("MSC_NO_PRELUDE_PACK");
	try {
		run(join(resolveRuntimeDir(), "std"));
	} finally {
		for (let i = 0; i < PACK_ENV.length; i += 1) {
			if (prev[i] == "") env.delete(PACK_ENV[i]);
			else env.set(PACK_ENV[i], prev[i]);
		}
		removeAll(home);
	}
}

function freshPrelude(std: string): CheckerContext {
	resetBuildState();
	return buildPreludeContext(std, createDefineTable(), ".cms");
}

function servedFromPack(): boolean {
	return preludePackStats()[3] == 1;
}

function checkedAgainst(prelude: CheckerContext): string {
	const shapes: string[] = [];
	for (const src of [DU_SRC, CLASS_SRC, VIEW_SRC]) {
		const pr = parseSource(src, createDefineTable());
		if (!pr.ok) return pr.error;
		const ctx = checkProgramWithRegistry(pr.value, null as unknown as ExportRegistry, null as unknown as ModuleGraph, null as unknown as Module, prelude);
		shapes.push(`${errorCount(ctx)}:${perBuildTables(ctx)}`);
	}
	return shapes.join(" ");
}

test "a prelude served from a warm pack brings the per-build tables the prelude checked from source brings" {
	withPrivatePackCache((std: string): void => {
		const checked = perBuildTables(freshPrelude(std));
		assert !servedFromPack();
		const packed = perBuildTables(freshPrelude(std));
		assert servedFromPack();
		assert checked != "0|0";
		assert packed == checked;
	});
}

test "programs checked against a prelude served from a warm pack see what they see against the prelude checked from source" {
	withPrivatePackCache((std: string): void => {
		const checked = checkedAgainst(freshPrelude(std));
		assert !servedFromPack();
		assert checked.startsWith("0:") && !checked.contains(" 1:");
		const packed = freshPrelude(std);
		assert servedFromPack();
		assert checkedAgainst(packed) == checked, checkedAgainst(packed);
	});
}

const FAULT = "interface Box { n: int32; }\ninterface Fault { m: string; }\n";
const JOIN = "export function joined(): int32 {\n\tconst r = next(1);\n\tlet n = 0;\n\tif (r.ok) n = 1;\n\telse n = 2;\n\treturn r.ok ? n : 0;\n}\n";
const JOINED_NULLABLE_OK_SRC = FAULT + "function next(n: int32): Result<Box | null, Fault> {\n\tif (n > 2) return Result.err({ m: \"x\" });\n\treturn Result.ok(null);\n}\n" + JOIN;
const JOINED_VOID_OK_SRC = FAULT + "function next(n: int32): Result<void, Fault> {\n\tif (n > 2) return Result.err({ m: \"x\" });\n\treturn Result.ok(undefined);\n}\n" + JOIN;

function variantsAfterPack(src: string): string {
	let shown = "";
	withPrivatePackCache((std: string): void => {
		resetBuildState();
		const baseline = duVariantRegistry().length;
		const parsed = parseSource(src, createDefineTable());
		if (!parsed.ok) {
			shown = parsed.error;
			return;
		}
		const mark = duVariantMark();
		const fresh = checkProgram(parsed.value);
		const tables = emptyPreludeTables();
		tables.duVariants = duVariantsFrom(mark);
		const marked = tables.duVariants.length;
		const distinct = new HashSet<Type>(tables.duVariants).size;
		const checked = duVariantRegistry().length - baseline;
		writePreludePack("buildIsolation-du", "buildIsolation-du-stamp", fresh, tables);
		resetBuildState();
		const loaded = tryLoadPreludePack("buildIsolation-du", "buildIsolation-du-stamp");
		const packed = duVariantRegistry().length - baseline;
		const facts = `${errorCount(fresh)} errors, ${marked} marks of ${distinct} variants, ${checked} checked, ${packed} packed`;
		shown = loaded == null ? "the pack did not load"
			: errorCount(fresh) == 0 && marked > distinct && checked == distinct && packed == checked ? "" : facts;
	});
	return shown;
}

test "a Result narrowed on ok and joined again registers its variants once, so a pack replays the registry its check built" {
	assert variantsAfterPack(JOINED_NULLABLE_OK_SRC) == "", variantsAfterPack(JOINED_NULLABLE_OK_SRC);
	assert variantsAfterPack(JOINED_VOID_OK_SRC) == "", variantsAfterPack(JOINED_VOID_OK_SRC);
}
