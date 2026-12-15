import { compileGlob, globMatch, Glob } from "std/fs/glob";
import { CORE_TIERS, optionalTiers, tierDirectory } from "./lanes";
import { entryModule, malformedEntry, SUITE_SLOW } from "./suiteSlow";

export const ORDER = ["tools", "build", "boundary", "cache", "suite", "lsp", "hcr", "tests", "crypto", "wasmmix", "fmt", "corpus", "san", "tsan", "guard", "solana", "toolchain"];
export const LADDER = ["tools", "build", "boundary", "cache", "suite", "lsp", "hcr", "tests", "crypto", "wasmmix", "fmt", "corpus", "san", "guard", "solana", "toolchain"];
export const LAND_LANES = ["tools", "build", "suite", "tests", "fmt", "corpus", "san"];
export const PHASES = [["build"], ["tools", "boundary", "cache", "suite", "tests", "crypto", "wasmmix", "fmt", "lsp", "guard"], ["hcr"], ["corpus"], ["san"], ["tsan"], ["solana"], ["toolchain"]];
const FLOOR = ["build", "suite"];
const PROGRAMS = "src/test/corpus/programs/";

function alternatives(pattern: string): string[] {
	const open = pattern.indexOf("{");
	if (open < 0) return [pattern];
	const close = pattern.indexOf("}", open);
	const made: string[] = [];
	for (const choice of pattern.substring(open + 1, close).split(",")) {
		for (const rest of alternatives(pattern.substring(close + 1))) made.push(`${pattern.substring(0, open)}${choice}${rest}`);
	}
	return made;
}

function globs(patterns: string[]): Glob[] {
	const made: Glob[] = [];
	for (const pattern of patterns) {
		for (const one of alternatives(pattern)) {
			const g = compileGlob(one);
			if (!g.ok) throw new Error(`gate: the path pattern '${one}' does not compile: ${g.error}`);
			made.push(g.value);
		}
	}
	return made;
}

function matches(set: Glob[], path: string): boolean {
	for (const g of set) if (globMatch(g, path)) return true;
	return false;
}

const inert = globs(["*.md", "/docs/", "/.claude/", "/.github/", "/.gitignore", "/LICENSE*", "/LICENSE*/", "/src/test/known-red.json"]);
const floorExempt = globs(["/tools/"]);
const solanaSdk = ["/std/{solana,crypto,meta,serialize/json}/", "/runtime/{solana,freestanding}/", "/tools/solana/", "/examples/{escrow,anchorBench}/", "/runtime/{manual,manualMm,mm,types}.h", "/runtime/core/system.h", "/src/test/c/solana*", "/src/test/c/solana*/"];
const solanaCompiler = ["/src/{checker,codegen/c,monomorphize}/", "/src/module/cparse/target.ms", "/src/compiler/meta/", "/src/compiler/{buildConfig,cc,compile,defines,options,toolchain}.ms", "/src/raiser/{hostTable,wire,bigintHost}.ms"];
const emits = ["/src/{analyzer,ast,binder,checker,codegen,diagnostics,lexer,module,monomorphize,parser,raiser,transform,utils}/", "/src/compiler/meta/", "/src/compiler/*.ms", "/src/index.ms", "/{std,runtime,vendor}/"];

interface Rule {
	lanes: string[];
	paths: Glob[];
}

function rule(lanes: string, patterns: string[]): Rule {
	return { lanes: lanes.split(","), paths: globs(patterns) };
}

const wasmmixOwn = rule("wasmmix", ["/src/compiler/wasmBoundary/", "/src/test/wasmmix/"]);
const hcrOwn = rule("hcr", ["/src/test/{hcr,ic}/", "/src/compiler/transam/", "/src/compiler/hcrAbi.ms", "/src/transform/native/hcr*", "/src/transform/native/hcr*/", "/{std,runtime}/hcr*", "/{std,runtime}/hcr*/", "/examples/hcrProbe/"]);
const lspOwn = rule("lsp", ["/src/compiler/lsp/", "/src/test/lsp/"]);
const solanaOwn = rule("solana", ["/{std,runtime}/solana/", "/runtime/freestanding/", "/tools/solana/", "/examples/{escrow,anchorBench}/", "/src/test/c/solana*", "/src/test/c/solana*/"]);
const guardOwn = rule("guard", ["/src/test/guard/", "/src/analyzer/", "/runtime/drc.*", "/runtime/drc.*/", "/runtime/{arena,manual}.h*", "/runtime/{arena,manual}.h*/", "/runtime/{promise,actor}/", "/src/transform/lowering/{destructorLifting,deferLower,ctorLower}.ms"]);
const RULES: Rule[] = [
	rule("tools", ["/tools/", "/build.ms"]),
	rule("toolchain", ["/tools/managedToolchain/", "/src/compiler/{cc,toolchain}.ms"]),
	rule("build", ["/tools/**/*.ms"]),
	rule("build,tools", ["/tools/bundler-plugin/", "/src/test/js/declarationBundlers/"]),
	rule("hcr", ["/src/test/{hcr,ic}/", "/src/compiler/transam/", "/src/compiler/{cache,compile,hcrAbi}.ms", "/src/transform/native/hcr*", "/src/transform/native/hcr*/", "/{std,runtime}/", "/examples/hcrProbe/"]),
	rule("tests", ["/src/test/{c,cSlow,js,handoff,handoffSlow,fmt,checker3pass,lang,crypto}/", "/src/test/helpers.ms", "/std/crypto/", "/runtime/crypto/", "/tools/crypto/"]),
	rule("crypto", ["/std/crypto/pure/", "/std/crypto/tls/", "/runtime/crypto/", "/src/test/crypto/"]),
	wasmmixOwn,
	rule("lsp", ["/src/compiler/{lsp,transam}/", "/src/checker/", "/src/test/lsp/", "/std/process/", "/runtime/process.h"]),
	rule("tests,corpus,wasmmix", emits),
	rule("solana", solanaSdk.concat(solanaCompiler)),
	rule("guard", ["/{std,runtime}/solana/"]),
	rule("guard", ["/src/test/guard/", "/src/compiler/meta/", "/src/raiser/{hostTable,wire,bigintHost}.ms", "/std/meta/", "/src/checker/bindNames.ms"]),
	rule("corpus,san", ["/src/test/corpus/"]),
	rule("san,guard", ["/src/analyzer/", "/runtime/drc.*", "/runtime/drc.*/", "/runtime/{arena,manual,manualMm,mm,types}.h*", "/runtime/{arena,manual,manualMm,mm,types}.h*/", "/runtime/core/system.h*", "/runtime/core/system.h*/", "/runtime/{promise,actor}/", "/src/transform/lowering/{destructorLifting,deferLower,ctorLower}.ms"]),
	rule("fmt", ["/src/compiler/fmt/", "/src/{parser,lexer}/", "/src/test/fmt/", "/std/meta/", "/{src,std}/**/*.ms"]),
	rule("cache", ["/src/compiler/{cache,cc,compile,toolchain}.ms", "/src/test/cache/"]),
	rule("boundary", ["/src/compiler/{buildConfig,cache,cc,commands,compile,defines,options,toolchain}.ms", "/src/compiler/meta/{hostTable,typeQuery}.ms", "/src/compiler/package/", "/src/raiser/hostTable.ms", "/src/index.ms", "/src/test/{nativeBuildBoundary,projectConfigCommands,preludePackKey,packageGitDeps}.ms", "/src/compiler/build/", "/std/build/", "/{runtime,vendor}/", "/std/{fs,process}/"]),
];
const rcScanned = globs(["/{src,std,runtime}/"]);
const reachesRaiser = globs(["/src/{raiser,codegen/raiser}/", "/src/{lexer,parser,binder,checker,module,monomorphize,transform,analyzer,ast,utils,embed}/", "/src/compiler/compile.ms", "/src/compiler/meta/", "/std/**/*.ms", "*.rms", "/src/test/corpus/run.ms", `/${PROGRAMS}`]);

export function isInert(path: string): boolean {
	return path == "" || matches(inert, path);
}

export function routeOf(path: string): string[] {
	const lanes: string[] = [];
	if (isInert(path)) return lanes;
	if (!matches(floorExempt, path)) for (const lane of FLOOR) lanes.push(lane);
	for (const r of RULES) {
		if (matches(r.paths, path)) for (const lane of r.lanes) lanes.push(lane);
	}
	return lanes;
}

export interface Ask {
	release: boolean;
	record: boolean;
	full: boolean;
	lanes: string[];
	added: string[];
	programs: string[];
}

export interface Choice {
	lanes: string[];
	why: string[][];
	land: boolean;
	narrowed: boolean;
	touched: string[];
	rcScan: boolean;
	raiser: boolean;
	wholeTiers: string[][];
	suiteSkips: string[];
	lines: string[];
	saidWhileChoosing: number;
}

function unique(names: string[]): string[] {
	const seen: string[] = [];
	for (const name of names) if (!seen.includes(name)) seen.push(name);
	return seen;
}

function touchedPrograms(paths: string[], named: string[], programs: string[]): string[] {
	const names: string[] = named.filter((n: string): boolean => n != "");
	for (const path of paths) {
		if (!path.startsWith(PROGRAMS)) continue;
		const first = path.substring(PROGRAMS.length).split("/")[0];
		names.push(first.endsWith(".ms") ? first.substring(0, first.length - 3) : first);
	}
	return programs.filter((p: string): boolean => names.includes(p));
}

function wholeFlag(asked: Ask, lane: string): string {
	if (asked.lanes.length > 0) return "--lanes";
	if (asked.release || asked.record) return "the full ladder";
	if (asked.full) return "the full gate";
	return asked.added.includes(lane) ? `--with ${lane}` : "";
}

export interface SuiteScope {
	whole: string;
	edited: string[];
	skips: string[];
}

export const BUILDER_PREDATES = "the builder predates --tests-skip-from";

export function suiteScope(entries: string[], paths: string[], asked: Ask, builderSkips: boolean = true): SuiteScope {
	const flag = wholeFlag(asked, "suite");
	const whole = flag != "" || builderSkips ? flag : BUILDER_PREDATES;
	const edited: string[] = [];
	for (const entry of entries) {
		const module = entryModule(entry);
		if (!edited.includes(module) && paths.some((path: string): boolean => path == module && !isInert(path))) edited.push(module);
	}
	const skips = whole != "" ? [] : entries.filter((entry: string): boolean => !edited.includes(entryModule(entry)));
	return { whole, edited, skips };
}

function suiteLines(entries: string[], scope: SuiteScope): string[] {
	if (entries.length == 0) return [];
	if (scope.whole != "") return [`gate: suite runs whole <- ${scope.whole}`];
	const lines = scope.skips.length == 0 ? [] : [`gate: suite skips its ${scope.skips.length} slow tests (${SUITE_SLOW}); a module's run when the change edits it, with --with suite or in the full gate`];
	for (const module of scope.edited) lines.push(`gate: suite runs the slow tests of ${module} <- ${module}`);
	return lines;
}

function wholeTiersWhy(paths: string[], asked: Ask): string[][] {
	const flag = wholeFlag(asked, "tests");
	const rows: string[][] = [];
	for (const tier of optionalTiers()) {
		const directory = tierDirectory(tier);
		let why = flag;
		if (why == "") {
			for (const path of paths) {
				if (isInert(path) || CORE_TIERS.includes(path) || !path.startsWith(directory)) continue;
				why = path;
				break;
			}
		}
		if (why != "") rows.push([tier, why]);
	}
	return rows;
}

function bareDirectory(tier: string): string {
	return tierDirectory(tier).substring(0, tierDirectory(tier).length - 1);
}

function wholeTierLines(rows: string[][]): string[] {
	if (rows.length == 0) {
		const cores = CORE_TIERS.map((tier: string): string => bareDirectory(tier)).join(" ");
		const whole = optionalTiers().map(bareDirectory).join(" ");
		return [`gate: tests runs the core tests (${cores}) and the small tiers; the tiers whole (${whole}) run when the change edits them, with --with tests or in the full gate`];
	}
	if (rows.length == optionalTiers().length) return [`gate: tests runs every tier whole <- ${rows[0][1]}`];
	return rows.map((row: string[]): string => `gate: tests runs ${bareDirectory(row[0])} whole <- ${row[1]}`);
}

export function choose(paths: string[], ask: Ask, programs: string[], suiteSlow: string[] = [], builderSkips: boolean = true): Result<Choice, string> {
	const refused = malformedEntry(suiteSlow);
	if (refused != null) return Result.err(refused);
	const why: string[][] = [];
	const lines: string[] = [];
	let chosen: string[] = [];
	if (ask.lanes.length > 0) {
		for (const lane of ask.lanes) {
			if (!ORDER.includes(lane)) return Result.err(`unknown lane '${lane}'`);
			why.push([lane, "--lanes"]);
		}
		chosen = ask.lanes.slice();
	} else if (ask.release || ask.record) {
		chosen = LADDER.slice();
		for (const lane of chosen) why.push([lane, "the full ladder"]);
	} else {
		const rows: string[] = [];
		for (const path of paths) for (const lane of routeOf(path)) rows.push(`${lane}\t${path}`);
		for (const row of unique(rows.sort())) why.push(row.split("\t"));
		chosen = unique(why.map((row: string[]): string => row[0]));
	}
	let land = false;
	const touched = touchedPrograms(paths, ask.programs, programs);
	if (ask.lanes.length == 0 && !ask.release && !ask.record && !ask.full) {
		land = true;
		let fullOnly = chosen.filter((lane: string): boolean => !LAND_LANES.includes(lane));
		chosen = chosen.filter((lane: string): boolean => LAND_LANES.includes(lane));
		for (const own of [wasmmixOwn, hcrOwn, lspOwn, solanaOwn, guardOwn]) {
			if (!paths.some((path: string): boolean => !isInert(path) && matches(own.paths, path))) continue;
			chosen.push(own.lanes[0]);
			fullOnly = fullOnly.filter((lane: string): boolean => lane != own.lanes[0]);
		}
		if (touched.length == 0) chosen = chosen.filter((lane: string): boolean => lane != "corpus" && lane != "san");
		for (const name of ask.programs) {
			if (name != "" && !programs.includes(name)) return Result.err(`--programs names '${name}', which is not a corpus program`);
		}
		if (ask.programs.length > 0 && touched.length > 0) {
			chosen = unique(chosen.concat(["corpus", "san"]));
			why.push(["corpus", "--programs"]);
			why.push(["san", "--programs"]);
		}
		for (const lane of ask.added) {
			if (!ORDER.includes(lane)) return Result.err(`unknown lane '${lane}' in --with`);
			chosen.push(lane);
			why.push([lane, "--with (the owner pays for it)"]);
			fullOnly = fullOnly.filter((other: string): boolean => other != lane);
			if (lane == "corpus" || lane == "san") land = false;
		}
		if (fullOnly.length > 0) lines.push(`gate: core only; ${fullOnly.join(" ")} run in the full gate (--full or --release; gate-queue submit --full)`);
	}
	if (chosen.includes("tsan") && !chosen.includes("san")) {
		why.push(["san", "tsan reads the program list the san run writes"]);
		chosen.push("san");
	}
	if (ask.lanes.length == 0 && chosen.some((lane: string): boolean => lane != "tools" && lane != "build") && !chosen.includes("build")) {
		why.push(["build", "the other lanes test the candidate; out/gate holds an earlier gate's"]);
		chosen.push("build");
	}
	const saidWhileChoosing = lines.length;
	const lanes = ORDER.filter((lane: string): boolean => chosen.includes(lane));
	const wholeLadder = ask.release || ask.record;
	const narrowable = ["corpus", "san"].filter((lane: string): boolean => lanes.includes(lane));
	let narrowed = false;
	let notNarrowed = "";
	if (narrowable.length > 0) {
		if (ask.lanes.length > 0) notNarrowed = "--lanes runs a lane whole";
		else if (wholeLadder) notNarrowed = "the full ladder";
		else if (!land) notNarrowed = "the full gate runs them whole";
		else narrowed = true;
	}
	const wholeTiers = wholeTiersWhy(paths, ask);
	const suite = suiteScope(suiteSlow, paths, ask, builderSkips);
	const live = paths.filter((path: string): boolean => !isInert(path));
	const scanned = live.filter((path: string): boolean => matches(rcScanned, path));
	const rcScan = wholeLadder || scanned.length > 0;
	const reaching = live.filter((path: string): boolean => matches(reachesRaiser, path));
	const raiser = wholeLadder || reaching.length > 0;
	const onlyPrograms = !wholeLadder && reaching.length > 0 && reaching.every((path: string): boolean => path.startsWith(PROGRAMS));
	const raiserWhy = wholeLadder ? "the full ladder" : reaching.length > 0 ? reaching[0] : "";
	if (lanes.length == 0) {
		lines.push(`gate: GREEN (no lane: ${paths.filter((path: string): boolean => path != "").length} changed path(s), none reach the compiler or a tool)`);
		return Result.ok({ lanes, why, land, narrowed, touched, rcScan, raiser, wholeTiers, suiteSkips: suite.skips, lines, saidWhileChoosing });
	}
	for (const lane of lanes) {
		const reasons = why.filter((row: string[]): boolean => row[0] == lane).map((row: string[]): string => row[1]);
		lines.push(`gate: ${lane} <- ${reasons.slice(0, 3).join(", ")}${reasons.length > 3 ? ` (+${reasons.length - 3} more)` : ""}`);
	}
	const label = narrowable.join(" and ");
	if (narrowed && land) lines.push(`gate: ${label} narrowed to the corpus programs the change adds or edits and those --programs names: ${touched.join(" ")}`);
	else if (narrowed) lines.push(`gate: ${label} narrowed to the programs with no recorded pass for their emits`);
	else if (notNarrowed != "") lines.push(`gate: no narrowing for ${label} (${notNarrowed})`);
	if (lanes.includes("suite")) {
		for (const line of suiteLines(suiteSlow, suite)) lines.push(line);
	}
	if (lanes.includes("tests")) {
		for (const line of wholeTierLines(wholeTiers)) lines.push(line);
	}
	if (lanes.includes("build")) {
		lines.push(rcScan ? `gate: build runs the emit rc scan <- ${wholeLadder ? "the full ladder" : scanned[0]}` : "gate: build without the emit rc scan (no change under src/, std/ or runtime/)");
	}
	if (lanes.includes("corpus")) {
		if (onlyPrograms) lines.push(`gate: corpus runs the raiser lane <- ${raiserWhy}; only corpus programs reach it, so a pass recorded without the raiser lane skips its program`);
		else if (raiser) lines.push(`gate: corpus runs the raiser lane <- ${raiserWhy}`);
		else lines.push("gate: corpus without the raiser lane (no change reaches the Raiser VM)");
	}
	return Result.ok({ lanes, why, land, narrowed, touched, rcScan, raiser, wholeTiers, suiteSkips: suite.skips, lines, saidWhileChoosing });
}

function ask(lanes: string[] = [], added: string[] = [], programs: string[] = [], release: boolean = false): Ask {
	return { release, record: false, full: false, lanes, added, programs };
}

function linesOf(paths: string[], asked: Ask, programs: string[] = [], suiteSlow: string[] = []): string {
	const made = choose(paths, asked, programs, suiteSlow);
	return made.ok ? made.value.lines.join("|") : `error: ${made.error}`;
}

function skipsOf(paths: string[], asked: Ask, suiteSlow: string[]): string {
	const made = choose(paths, asked, [], suiteSlow);
	return made.ok ? made.value.suiteSkips.join("|") : `error: ${made.error}`;
}

test "a document reaches no lane and a compiler file gets the floor and its rules" {
	assert routeOf("docs/PACKAGE.md").length == 0;
	assert routeOf("src/checker/README.md").length == 0;
	assert routeOf("LICENSE-MIT").length == 0;
	assert routeOf("src/checker/flow.ms").join(",") == "build,suite,lsp,tests,corpus,wasmmix,solana,fmt";
	assert routeOf("build.ms").join(",") == "build,suite,tools";
	assert routeOf("tools/gate.sh").join(",") == "tools";
	assert routeOf("tools/gate/select.ms").join(",") == "tools,build";
	assert routeOf("runtime/drc.h").join(",") == "build,suite,hcr,tests,corpus,wasmmix,san,guard,boundary";
	assert routeOf("src/compiler/wasmBoundary/jsSide.ms").join(",") == "build,suite,wasmmix,fmt";
	assert routeOf("src/test/wasmmix/programs/scalars/main.ms").join(",") == "build,suite,wasmmix,fmt";
	assert routeOf("src/compiler/lsp/server.ms").includes("wasmmix") == false;
	assert routeOf("src/test/c/solanaLayout.ms").join(",") == "build,suite,tests,solana,fmt";
}

test "the toolchain scoreboard runs on release or opt-in, not an ordinary land" {
	const paths = ["src/compiler/toolchain.ms"];
	const normal = choose(paths, ask(), []);
	const optIn = choose(paths, ask([], ["toolchain"]), []);
	const release = choose([], ask([], [], [], true), []);
	assert normal.ok && !normal.value.lanes.includes("toolchain");
	assert optIn.ok && optIn.value.lanes.includes("toolchain");
	assert release.ok && release.value.lanes.includes("toolchain");
}

test "a land gate keeps the core lanes and names the ones left to the full gate" {
	assert linesOf(["src/compiler/cache.ms"], ask()) == [
		"gate: core only; boundary cache hcr wasmmix run in the full gate (--full or --release; gate-queue submit --full)",
		"gate: build <- src/compiler/cache.ms",
		"gate: suite <- src/compiler/cache.ms",
		"gate: tests <- src/compiler/cache.ms",
		"gate: fmt <- src/compiler/cache.ms",
		"gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate",
		"gate: build runs the emit rc scan <- src/compiler/cache.ms",
	].join("|");
}

test "a land gate runs wasmmix for the boundary's own paths, and leaves it to the full gate for an emitting path" {
	const own = choose(["src/compiler/wasmBoundary/jsSide.ms"], ask(), []);
	const emitting = choose(["src/checker/flow.ms", "src/compiler/compile.ms", "src/compiler/placement.ms"], ask(), []);
	const both = choose(["src/test/wasmmix/run.ms"], ask([], ["wasmmix"]), []);
	assert own.ok && own.value.lanes.includes("wasmmix") && !own.value.lines.some((line: string): boolean => line.startsWith("gate: core only"));
	assert emitting.ok && !emitting.value.lanes.includes("wasmmix");
	assert both.ok && both.value.lanes.filter((lane: string): boolean => lane == "wasmmix").length == 1;
}

test "a land gate runs lsp, solana and guard for their own paths or by name, and leaves them to the full gate otherwise" {
	const general = choose(["src/checker/flow.ms", "src/compiler/meta/comptime.ms", "std/meta/node.ms"], ask(), []);
	assert general.ok && !general.value.lanes.includes("lsp") && !general.value.lanes.includes("solana") && !general.value.lanes.includes("guard");
	assert general.ok && general.value.lines.some((line: string): boolean => line.startsWith("gate: core only") && line.includes("lsp") && line.includes("guard") && line.includes("solana"));
	const lsp = choose(["src/compiler/lsp/server.ms"], ask(), []);
	const solana = choose(["std/solana/core.ms"], ask(), []);
	const guard = choose(["src/analyzer/inject.ms"], ask(), []);
	assert lsp.ok && lsp.value.lanes.includes("lsp") && solana.ok && solana.value.lanes.includes("solana") && guard.ok && guard.value.lanes.includes("guard");
	const named = choose(["src/checker/flow.ms"], ask([], ["lsp", "solana", "guard"]), []);
	assert named.ok && named.value.lanes.includes("lsp") && named.value.lanes.includes("solana") && named.value.lanes.includes("guard");
}

test "a land gate runs hcr for its own paths, and leaves it to the full gate for a std or runtime path" {
	const std = choose(["std/fs/index.ms", "runtime/drc.h"], ask(), []);
	const own = choose(["runtime/hcr.c"], ask(), []);
	const general = choose(["src/compiler/compile.ms", "src/compiler/cache.ms"], ask(), []);
	const incremental = choose(["src/compiler/transam/query.ms"], ask(), []);
	const full = choose(["std/fs/index.ms"], { ...ask(), full: true }, []);
	assert std.ok && !std.value.lanes.includes("hcr") && std.value.lines.some((line: string): boolean => line.startsWith("gate: core only") && line.includes("hcr"));
	assert own.ok && own.value.lanes.includes("hcr");
	assert general.ok && !general.value.lanes.includes("hcr") && incremental.ok && incremental.value.lanes.includes("hcr");
	assert full.ok && full.value.lanes.includes("hcr");
}

test "corpus and san run in a land gate only for a program the change touches or the owner names" {
	const programs = ["alpha", "beta"];
	assert linesOf(["src/test/corpus/programs/alpha/main.ms"], ask(), programs) == [
		"gate: build <- src/test/corpus/programs/alpha/main.ms",
		"gate: suite <- src/test/corpus/programs/alpha/main.ms",
		"gate: fmt <- src/test/corpus/programs/alpha/main.ms",
		"gate: corpus <- src/test/corpus/programs/alpha/main.ms",
		"gate: san <- src/test/corpus/programs/alpha/main.ms",
		"gate: corpus and san narrowed to the corpus programs the change adds or edits and those --programs names: alpha",
		"gate: build runs the emit rc scan <- src/test/corpus/programs/alpha/main.ms",
		"gate: corpus runs the raiser lane <- src/test/corpus/programs/alpha/main.ms; only corpus programs reach it, so a pass recorded without the raiser lane skips its program",
	].join("|");
	const named = ask([], [], ["beta"]);
	assert linesOf(["src/utils/color.ms"], named, programs).includes("gate: corpus <- src/utils/color.ms, --programs|gate: san <- --programs|gate: corpus and san narrowed to the corpus programs the change adds or edits and those --programs names: beta");
	assert linesOf(["src/utils/color.ms"], ask(), programs).includes("corpus") == false;
	const stranger = ask([], [], ["gamma"]);
	assert linesOf(["src/utils/color.ms"], stranger, programs) == "error: --programs names 'gamma', which is not a corpus program";
}

test "--with adds a lane the owner names, and corpus named there runs whole" {
	const added = ask([], ["cache", "corpus"]);
	const got = linesOf(["src/compiler/cache.ms"], added);
	assert got == [
		"gate: core only; boundary hcr wasmmix run in the full gate (--full or --release; gate-queue submit --full)",
		"gate: build <- src/compiler/cache.ms",
		"gate: cache <- src/compiler/cache.ms, --with (the owner pays for it)",
		"gate: suite <- src/compiler/cache.ms",
		"gate: tests <- src/compiler/cache.ms",
		"gate: fmt <- src/compiler/cache.ms",
		"gate: corpus <- src/compiler/cache.ms, --with (the owner pays for it)",
		"gate: no narrowing for corpus (the full gate runs them whole)",
		"gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate",
		"gate: build runs the emit rc scan <- src/compiler/cache.ms",
		"gate: corpus without the raiser lane (no change reaches the Raiser VM)",
	].join("|"), got;
	const unknown = ask([], ["nope"]);
	assert linesOf(["src/compiler/cache.ms"], unknown) == "error: unknown lane 'nope' in --with";
}

test "a land gate runs a tier whole when the change edits it, when the owner names tests, and in the full gate" {
	const whole = (paths: string[], asked: Ask): string => {
		const made = choose(paths, asked, []);
		if (!made.ok) return `error: ${made.error}`;
		const lines = made.value.lines.filter((l: string): boolean => l.startsWith("gate: tests runs"));
		if (lines.length == 0) return "no tests lane|";
		const named = made.value.wholeTiers.map((row: string[]): string => `${row[0]}<-${row[1]}`).join(",");
		return `${lines[0].includes("the core tests") ? "core" : lines.map((l: string): string => l.substring("gate: tests runs ".length)).join("; ")}|${named}`;
	};
	assert whole(["src/checker/flow.ms"], ask()) == "core|";
	assert whole(["src/test/c/core.ms"], ask()) == "core|";
	assert whole(["src/test/c/actor.ms"], ask()) == "src/test/c whole <- src/test/c/actor.ms|src/test/c/index.ms<-src/test/c/actor.ms";
	assert whole(["src/test/cSlow/a.ms"], ask()) == "src/test/cSlow whole <- src/test/cSlow/a.ms|src/test/cSlow/index.ms<-src/test/cSlow/a.ms";
	assert whole(["src/test/js/a.ms", "src/test/handoff/b.ms"], ask()) == "src/test/js whole <- src/test/js/a.ms; src/test/handoff whole <- src/test/handoff/b.ms|src/test/js/index.ms<-src/test/js/a.ms,src/test/handoff/index.ms<-src/test/handoff/b.ms";
	assert whole(["src/test/checker3pass/a.ms", "src/test/crypto/a.ms", "src/test/helpers.ms"], ask()) == "core|";
	assert whole(["src/test/cSlowX/a.ms"], ask()) == "no tests lane|";
	assert whole(["src/test/cSlow/notes.md", "src/checker/flow.ms"], ask()) == "core|";
	const every = (why: string): string => ["src/test/c/index.ms", "src/test/cSlow/index.ms", "src/test/js/index.ms", "src/test/handoff/index.ms", "src/test/handoffSlow/index.ms", "src/test/lang/index.ms"].map((t: string): string => `${t}<-${why}`).join(",");
	assert whole(["src/checker/flow.ms"], ask([], ["tests"])) == `every tier whole <- --with tests|${every("--with tests")}`;
	assert whole(["src/checker/flow.ms"], { ...ask(), full: true }) == `every tier whole <- the full gate|${every("the full gate")}`;
	assert whole(["src/checker/flow.ms"], ask([], [], [], true)) == `every tier whole <- the full ladder|${every("the full ladder")}`;
}

test "--lanes runs exactly the lanes it names, tsan bringing san" {
	const exact = ask(["tsan"]);
	assert linesOf(["docs/a.md"], exact) == "gate: san <- tsan reads the program list the san run writes|gate: tsan <- --lanes|gate: no narrowing for san (--lanes runs a lane whole)";
	const unknown = ask(["nope"]);
	assert linesOf([], unknown) == "error: unknown lane 'nope'";
}

test "the full ladder runs whatever the diff says, and inert paths alone run nothing" {
	const release = ask([], [], [], true);
	const made = choose(["docs/a.md"], release, []);
	assert made.ok && made.value.lanes.join(" ") == LADDER.join(" ");
	assert made.ok && made.value.lines.includes("gate: no narrowing for corpus and san (the full ladder)");
	assert made.ok && made.value.lines.includes("gate: build runs the emit rc scan <- the full ladder");
	assert linesOf(["docs/a.md", "README.md"], ask()) == "gate: GREEN (no lane: 2 changed path(s), none reach the compiler or a tool)";
}

test "a tools-only change builds no candidate, and a fourth reason is counted" {
	assert linesOf(["tools/wt.sh"], ask()) == "gate: tools <- tools/wt.sh";
	assert linesOf(["src/lexer/a.ms", "src/lexer/b.ms", "src/lexer/c.ms", "src/lexer/d.ms"], ask()).includes("gate: fmt <- src/lexer/a.ms, src/lexer/b.ms, src/lexer/c.ms (+1 more)");
}

test "a land's suite leaves out its listed slow tests, a module's run when the change edits it, and a flag runs it whole" {
	const list = ["src/checker/checkPass.ms > one", "src/checker/checkPass.ms > two > three", "src/compiler/cache.ms > slow"];
	const skipLine = (n: number): string => `gate: suite skips its ${n} slow tests (tools/gate/suiteSlow.txt); a module's run when the change edits it, with --with suite or in the full gate`;
	const beside = ["src/checker/flow.ms", "src/checker/checkPass.md", "src/compiler/cache.ms.md"];
	assert skipsOf(beside, ask(), list) == list.join("|");
	assert linesOf(beside, ask(), [], list).includes(`|${skipLine(3)}|gate: tests runs the core tests`);
	const one = ["src/checker/checkPass.ms", "src/checker/flow.ms"];
	assert skipsOf(one, ask(), list) == "src/compiler/cache.ms > slow";
	assert linesOf(one, ask(), [], list).includes(`|${skipLine(1)}|gate: suite runs the slow tests of src/checker/checkPass.ms <- src/checker/checkPass.ms|gate: tests runs`);
	const both = ["src/compiler/cache.ms", "src/checker/checkPass.ms"];
	assert skipsOf(both, ask(), list) == "";
	const bothLines = linesOf(both, ask(), [], list);
	assert !bothLines.includes("gate: suite skips") && bothLines.includes("|gate: suite runs the slow tests of src/checker/checkPass.ms <- src/checker/checkPass.ms|gate: suite runs the slow tests of src/compiler/cache.ms <- src/compiler/cache.ms|");
	const asks: Ask[] = [ask([], ["cache", "suite"]), { ...ask(), full: true }, ask([], [], [], true), { ...ask(), record: true }, ask(["suite"])];
	const whys = ["--with suite", "the full gate", "the full ladder", "the full ladder", "--lanes"];
	for (let i = 0; i < asks.length; i++) {
		assert skipsOf(one, asks[i], list) == "", whys[i];
		const said = linesOf(one, asks[i], [], list).split("|");
		assert said.includes(`gate: suite runs whole <- ${whys[i]}`) && !said.some((line: string): boolean => line.startsWith("gate: suite skips") || line.startsWith("gate: suite runs the slow")), whys[i];
	}
	assert skipsOf(beside, ask([], ["tests"]), list) == list.join("|");
	assert !linesOf(one, ask(), []).includes("gate: suite skips") && !linesOf(one, ask(), []).includes("gate: suite runs");
	assert linesOf(["docs/a.md"], ask(), [], list) == "gate: GREEN (no lane: 1 changed path(s), none reach the compiler or a tool)";
	assert linesOf(["tools/wt.sh"], ask(), [], list) == "gate: tools <- tools/wt.sh";
	const old = choose(one, ask(), [], list, false);
	assert old.ok && old.value.suiteSkips.length == 0 && old.value.lines.includes("gate: suite runs whole <- the builder predates --tests-skip-from");
	const oldFull = choose(one, { ...ask(), full: true }, [], list, false);
	assert oldFull.ok && oldFull.value.lines.includes("gate: suite runs whole <- the full gate") && !oldFull.value.lines.some((line: string): boolean => line.includes("predates"));
	const oldBare = choose(one, ask(), [], [], false);
	assert oldBare.ok && !oldBare.value.lines.some((line: string): boolean => line.includes("predates"));
	assert linesOf(one, ask(), [], ["src/checker/checkPass.ms two"]) == "error: tools/gate/suiteSlow.txt: 'src/checker/checkPass.ms two' is not '<module> > <test name>'";
}
