// Conditional-symbol table — a port of the reference's (NIM-REF CK-114, CT-42): defineSymbol /
// undefSymbol / initDefines / definedSymbolNames plus a tiered isDefined lookup.
//
// A define is a name → string value; a valueless define stores "true", the
// reference's default. Primitive facts (backend, OS, gc, build
// mode, user -d flags) live in the table; derived answers (posix/unix/bsd families)
// are COMPUTED at lookup, never stored — as in the reference, where the target answers
// for the exact OS/CPU name and the alias set is a `case` in isDefined.
//
// Deliberate deviation, one axis only: the reference's table is style-INsensitive
// because its language is. MetaScript identifiers are case-sensitive, so define
// names are too — the rule is "defines follow the language's identifier rules",
// which is what the reference is expressing. Haxe's dash rule is adopted verbatim: a `-d:a-b`
// key reaches the source as `a_b`, since `a-b` lexes as subtraction.

import { arch } from "std/process";

export interface DefineTable {
	symbols: HashMap<string, string>;
	names: string[];
	seeded: string[];
}

export function createDefineTable(): DefineTable {
	const t: DefineTable = { symbols: new HashMap<string, string>(), names: [], seeded: [] };
	// std receivers typed Span<T> and this ref Vec<T> need the compiler that passes the payload of a T[] to a ref Vec<T>; the guard goes one sync cycle after it lands.
	defineSymbol(t, "msRefArrayPayload", "true");
	// std names IteratorResult a builtin only for the compiler that resolves it; the guard goes one sync cycle after it lands.
	defineSymbol(t, "msIteratorResultBuiltin", "true");
	// std declares an iterator helper over a ReturningIterator only for the compiler whose helpers accept one; the guard goes one sync cycle after it lands.
	defineSymbol(t, "msSteppedIteratorHelper", "true");
	return t;
}

export function normalizeDefineName(name: string): string {
	let out = "";
	for (let i = 0; i < name.length; i += 1) {
		const c = name.charAt(i);
		out = out + (c == "-" ? "_" : c);
	}
	return out;
}

export function defineSymbol(t: DefineTable, name: string, value: string): void {
	const key = normalizeDefineName(name);
	if (key == "") return;
	if (!t.symbols.has(key)) { t.names.push(key); }
	t.symbols.set(key, value);
}

export function undefSymbol(t: DefineTable, name: string): void {
	const key = normalizeDefineName(name);
	if (!t.symbols.has(key)) return;
	t.symbols.delete(key);
	const kept: string[] = [];
	for (const n of t.names) { if (n != key) kept.push(n); }
	t.names = kept;
}

export function hasSymbol(t: DefineTable, name: string): boolean {
	return t.symbols.has(normalizeDefineName(name));
}

// Raw value of a define ("" when absent). The `{.strdefine.}`-style typed read
// converts at the READ site; the table stays strings.
export function definedValue(t: DefineTable, name: string): string {
	const v = t.symbols.get(normalizeDefineName(name));
	return v != null ? v : "";
}

export function cpuPointerBytes(cpu: string): int32 {
	if (cpu == "amd64" || cpu == "x86_64" || cpu == "arm64" || cpu == "aarch64"
			|| cpu == "riscv64" || cpu == "mips64" || cpu == "mips64el"
			|| cpu == "powerpc64" || cpu == "powerpc64el" || cpu == "sparc64"
			|| cpu == "s390x" || cpu == "ia64" || cpu == "alpha" || cpu == "e2k"
			|| cpu == "loongarch64") return 8;
	if (cpu == "i386" || cpu == "386" || cpu == "arm" || cpu == "wasm32"
			|| cpu == "riscv32" || cpu == "mips" || cpu == "mipsel"
			|| cpu == "powerpc" || cpu == "sparc" || cpu == "hppa"
			|| cpu == "m68k" || cpu == "esp" || cpu == JS_CPU) return 4;
	if (cpu == "avr" || cpu == "msp430") return 2;
	return 0;
}

// Tiered lookup, the reference's shape: stored symbols first, then the
// computed OS-family aliases. An unknown symbol is FALSE, never an error
// — the open-world price both the reference and Haxe accept, answered by
// `msc --help-defines` rather than by a diagnostic.
export function isDefined(t: DefineTable, name: string): boolean {
	const key = normalizeDefineName(name);
	if (t.symbols.has(key)) return true;
	const os = definedValue(t, "os");
	return match (key) {
		"posix" | "unix" => os == "linux" || os == "macos" || os == "ios"
			|| os == "android" || os == "freebsd",
		"bsd" => os == "freebsd",
		"cpu32" => cpuPointerBytes(definedValue(t, "cpu")) == 4,
		"cpu64" => cpuPointerBytes(definedValue(t, "cpu")) == 8,
		"amd64" | "x86_64" => definedValue(t, "cpu") == "amd64" || definedValue(t, "cpu") == "x86_64",
		"arm64" | "aarch64" => definedValue(t, "cpu") == "arm64" || definedValue(t, "cpu") == "aarch64",
		_ => false,
	};
}

// The reference seeds initDefines BEFORE the command line is processed so a -d: switch
// wins. MetaScript parses argv in one pass, so
// the seeding runs after it and skips any name the user already set — same
// precedence, reached from the other side.
export function initDefines(t: DefineTable, backendName: string, targetOs: string, machineCpu: string, gcMode: string, mode: number): void {
	const os = targetOs == "darwin" ? "macos" : targetOs;
	const modeName = mode == 2 ? "danger" : (mode == 1 ? "release" : "debug");
	const cpu = cpuOfBackend(backendName, machineCpu);

	seed(t, "msc", "true");
	seed(t, backendName, "true");
	seed(t, os, "true");
	seed(t, cpu, "true");
	seed(t, gcMode, "true");
	seed(t, modeName, "true");

	seed(t, "backend", backendName);
	seed(t, "os", os);
	seed(t, "cpu", cpu);
	seed(t, "mm", gcMode);
	seed(t, "mode", modeName);
}

// A target with no OS runs the trap-only manual runtime; every other target asked for manual memory gets
// the runtime of --mm=none (type info, instanceof, checked conversions, the hosted error model).
export function memoryModeOnTarget(os: string, gcMode: string): string {
	return gcMode == "manual" && os != "bare" && os != "solana" ? "none" : gcMode;
}

// A JS build names no machine CPU, so no arch flag holds on it (NIM-REF CK-114).
const JS_CPU = "js";

export function cpuOfBackend(backendName: string, machineCpu: string): string {
	return backendName == "js" ? JS_CPU : machineCpu;
}

function seed(t: DefineTable, name: string, value: string): void {
	t.seeded.push(normalizeDefineName(name));
	if (hasSymbol(t, name)) return;
	defineSymbol(t, name, value);
}

// The directory of the project's build.ms, so compile-time code finds a project file from any working
// directory (NIM-REF CT-42).
export function seedProjectDir(t: DefineTable, dir: string): void {
	seed(t, "projectDir", dir);
}

// A name msc answers from its own options, on this build or another: a project define of it would
// turn `when solana` or `os == …` into a lie about the build.
const OPTION_NAMES = ["msc", "backend", "os", "cpu", "mm", "mode", "hcr", "wasmHalf", "asan", "tsan", "ubsan", "projectDir", "posix", "unix", "bsd", "cpu32", "cpu64",
	"c", "js", "raiser", "debug", "release", "danger", "drc", "none", "manual",
	"bare", "solana", "wasm", "emcc", "linux", "macos", "windows", "darwin", "freebsd", "ios", "android"];

export function isOptionDefine(t: DefineTable, name: string): boolean {
	const key = normalizeDefineName(name);
	return t.seeded.includes(key) || OPTION_NAMES.includes(key);
}

// A project config's defines (build.ms `defines`) go in under the command line: a name `-d:` already
// set keeps its command-line value (NIM-REF CT-42). Returns the first name msc reserves, "" when every name went in.
export function applyConfigDefines(t: DefineTable, keys: string[], values: string[]): string {
	for (const k of keys) { if (isOptionDefine(t, k)) return k; }
	for (let i = 0; i < keys.length && i < values.length; i += 1) {
		if (!hasSymbol(t, keys[i])) defineSymbol(t, keys[i], values[i]);
	}
	return "";
}

// `-d:name` / `-d:name=value` / `--define:...` — split on {':', '='}, as the
// reference does, and stores the remainder verbatim; a bare flag defaults to "true".
export function applyDefineSwitch(t: DefineTable, arg: string): void {
	let body = arg;
	if (body.startsWith("--define:")) { body = body.slice(9, body.length); }
	else if (body.startsWith("--define=")) { body = body.slice(9, body.length); }
	else if (body.startsWith("-d:")) { body = body.slice(3, body.length); }
	else if (body.startsWith("-d=")) { body = body.slice(3, body.length); }
	if (body == "") return;
	const eq = body.indexOf("=");
	if (eq >= 0) {
		defineSymbol(t, body.slice(0, eq), body.slice(eq + 1, body.length));
	} else {
		defineSymbol(t, body, "true");
	}
}

// `msc --help-defines`, the listing both the reference (--help-defines) and Haxe
// (--help-defines) ship in place of a typo diagnostic.
export function formatDefines(t: DefineTable): string {
	let out = "";
	for (const n of t.names) {
		const v = definedValue(t, n);
		out = out + "  " + n + (v == "true" ? "" : "=" + v) + "\n";
	}
	return out;
}

export function defineIdentity(t: DefineTable, except: string = ""): string {
	let out = "";
	for (const n of [...t.names].sort()) if (n != except) out = out + " -d:" + n + "=" + definedValue(t, n);
	return out;
}

export function retargetBackend(t: DefineTable, backendName: string): DefineTable {
	const out: DefineTable = { symbols: new HashMap<string, string>(), names: [], seeded: [...t.seeded] };
	for (const n of t.names) defineSymbol(out, n, definedValue(t, n));
	const previous = definedValue(t, "backend");
	if (previous != "") undefSymbol(out, previous);
	defineSymbol(out, backendName, "true");
	defineSymbol(out, "backend", backendName);
	const cpu = backendName == "js" ? JS_CPU : (previous == "js" && backendName == "c" ? arch : "");
	if (cpu != "") {
		undefSymbol(out, definedValue(out, "cpu"));
		defineSymbol(out, cpu, "true");
		defineSymbol(out, "cpu", cpu);
	}
	return out;
}

test "a retargeted table answers the new backend flag and keeps the other defines" {
	const t = createDefineTable();
	initDefines(t, "c", "linux", "amd64", "drc", 0);
	defineSymbol(t, "user", "7");
	const raiser = retargetBackend(t, "raiser");
	assert isDefined(raiser, "raiser") && !isDefined(raiser, "c");
	assert definedValue(raiser, "backend") == "raiser" && definedValue(raiser, "os") == "linux" && definedValue(raiser, "user") == "7";
	assert isDefined(t, "c") && !isDefined(t, "raiser");
}

test "a JS build names no machine cpu, so no arch flag holds, while C on the same machine keeps it" {
	for (const cpu of ["arm64", "aarch64", "amd64", "x86_64"]) {
		const js = createDefineTable();
		initDefines(js, "js", "macos", cpu, "drc", 0);
		assert definedValue(js, "cpu") == "js" && isDefined(js, "js"), cpu;
		assert !isDefined(js, "arm64") && !isDefined(js, "aarch64") && !isDefined(js, "amd64") && !isDefined(js, "x86_64"), cpu;
		const c = createDefineTable();
		initDefines(c, "c", "macos", cpu, "drc", 0);
		assert definedValue(c, "cpu") == cpu && isDefined(c, cpu), cpu;
	}
}

test "retargeting to JS drops the machine cpu, and from JS to C takes this machine's" {
	const c = createDefineTable();
	initDefines(c, "c", "linux", "amd64", "drc", 0);
	const js = retargetBackend(c, "js");
	assert definedValue(js, "cpu") == "js" && isDefined(js, "js") && !isDefined(js, "amd64") && !isDefined(js, "x86_64");
	const raiser = retargetBackend(js, "raiser");
	assert definedValue(raiser, "cpu") == "js" && !isDefined(raiser, "js") && !isDefined(raiser, "amd64");
	const back = retargetBackend(js, "c");
	assert definedValue(back, "cpu") == arch && isDefined(back, arch) && !isDefined(back, "js");
	const kept = retargetBackend(c, "raiser");
	assert definedValue(kept, "cpu") == "amd64" && isDefined(kept, "amd64");
}

test "defines given in another order have one identity, and another value has another" {
	const ab = createDefineTable();
	defineSymbol(ab, "alpha", "1");
	defineSymbol(ab, "beta", "true");
	const ba = createDefineTable();
	defineSymbol(ba, "beta", "true");
	defineSymbol(ba, "alpha", "1");
	assert defineIdentity(ab) == defineIdentity(ba);
	const redefined = createDefineTable();
	defineSymbol(redefined, "alpha", "0");
	defineSymbol(redefined, "beta", "true");
	defineSymbol(redefined, "alpha", "1");
	assert defineIdentity(redefined) == defineIdentity(ab);
	defineSymbol(ba, "alpha", "2");
	assert defineIdentity(ba) != defineIdentity(ab);
	undefSymbol(ba, "alpha");
	assert defineIdentity(ba) != defineIdentity(ab);
}

test "define: bare flag stores true" {
	const t = createDefineTable();
	defineSymbol(t, "myFlag", "true");
	assert isDefined(t, "myFlag");
	assert definedValue(t, "myFlag") == "true";
}

test "define: a fresh table carries only the capability symbols std reads while a builder predates them" {
	const names = createDefineTable().names;
	assert names.join(",") == "msRefArrayPayload,msIteratorResultBuiltin,msSteppedIteratorHelper", names.join(",");
}

test "define: unknown flag is false, never an error" {
	const t = createDefineTable();
	assert !isDefined(t, "maccos");
	assert definedValue(t, "maccos") == "";
}

test "define: dash normalizes to underscore (Haxe rule)" {
	const t = createDefineTable();
	applyDefineSwitch(t, "-d:my-flag");
	assert isDefined(t, "my_flag");
	assert isDefined(t, "my-flag");
}

test "define: -d carries a value" {
	const t = createDefineTable();
	applyDefineSwitch(t, "-d:tier=3");
	assert definedValue(t, "tier") == "3";
	assert isDefined(t, "tier");
}

test "define: --define: long form" {
	const t = createDefineTable();
	applyDefineSwitch(t, "--define:featureX=on");
	assert definedValue(t, "featureX") == "on";
}

test "define: undef removes" {
	const t = createDefineTable();
	defineSymbol(t, "gone", "true");
	undefSymbol(t, "gone");
	assert !isDefined(t, "gone");
}

test "initDefines seeds backend, os, cpu, mm and mode" {
	const t = createDefineTable();
	initDefines(t, "js", "darwin", "arm64", "manual", 0);
	assert isDefined(t, "js");
	assert isDefined(t, "macos");
	assert isDefined(t, "manual");
	assert isDefined(t, "debug");
	assert definedValue(t, "backend") == "js";
	assert definedValue(t, "os") == "macos";
	assert definedValue(t, "cpu") == "js";
	assert definedValue(t, "mm") == "manual";
	assert definedValue(t, "mode") == "debug";
}

test "initDefines never overwrites a user -d" {
	const t = createDefineTable();
	applyDefineSwitch(t, "-d:os=custom");
	initDefines(t, "c", "linux", "amd64", "drc", 1);
	assert definedValue(t, "os") == "custom";
	assert isDefined(t, "linux");
}

test "isDefined answers computed os families" {
	const t = createDefineTable();
	initDefines(t, "c", "linux", "amd64", "drc", 0);
	assert isDefined(t, "posix");
	assert isDefined(t, "unix");
	assert !isDefined(t, "bsd");
}

test "isDefined: windows is not posix" {
	const t = createDefineTable();
	initDefines(t, "c", "windows", "amd64", "drc", 0);
	assert !isDefined(t, "posix");
	assert isDefined(t, "windows");
}

test "formatDefines lists names with values" {
	const t = createDefineTable();
	initDefines(t, "c", "linux", "amd64", "drc", 2);
	const listing = formatDefines(t);
	assert listing.contains("  c\n");
	assert listing.contains("  backend=c\n");
	assert listing.contains("  danger\n");
}

test "a project define goes in under the command line" {
	const t = createDefineTable();
	applyDefineSwitch(t, "-d:tier=3");
	initDefines(t, "c", "solana", "sbf", "none", 2);
	assert applyConfigDefines(t, ["programId", "tier", "fast"], ["Fg6P", "1", "true"]) == "";
	assert definedValue(t, "programId") == "Fg6P";
	assert definedValue(t, "tier") == "3";
	assert isDefined(t, "fast");
}

test "a project define of a name msc answers is refused whole" {
	const t = createDefineTable();
	initDefines(t, "c", "macos", "arm64", "drc", 0);
	assert applyConfigDefines(t, ["programId", "solana"], ["Fg6P", "true"]) == "solana";
	assert !isDefined(t, "programId");
	assert applyConfigDefines(t, ["arm64"], ["true"]) == "arm64";
	assert applyConfigDefines(t, ["os"], ["linux"]) == "os";
}

test "each spelling of a cpu defines the other" {
	const t = createDefineTable();
	initDefines(t, "c", "linux", "x86_64", "drc", 0);
	assert isDefined(t, "amd64") && isDefined(t, "x86_64") && !isDefined(t, "arm64");
	const u = createDefineTable();
	applyDefineSwitch(u, "-d:cpu=aarch64");
	assert isDefined(u, "arm64") && isDefined(u, "aarch64") && !isDefined(u, "amd64");
	const v = createDefineTable();
	initDefines(v, "c", "linux", "riscv64", "drc", 0);
	assert !isDefined(v, "amd64") && !isDefined(v, "arm64");
}

test "cpu32 and cpu64 follow the target cpu's pointer width" {
	const t = createDefineTable();
	initDefines(t, "c", "emcc", "wasm32", "drc", 0);
	assert isDefined(t, "cpu32") && !isDefined(t, "cpu64");
	const u = createDefineTable();
	initDefines(u, "c", "linux", "amd64", "drc", 0);
	assert isDefined(u, "cpu64") && !isDefined(u, "cpu32");
	const v = createDefineTable();
	applyDefineSwitch(v, "-d:cpu=arm");
	assert isDefined(v, "cpu32");
	for (const machine of ["arm64", "amd64"]) {
		const js = createDefineTable();
		initDefines(js, "js", "linux", machine, "drc", 0);
		assert isDefined(js, "cpu32") && !isDefined(js, "cpu64"), machine;
		assert isDefined(retargetBackend(js, "raiser"), "cpu32") && isDefined(retargetBackend(js, "c"), "cpu64"), machine;
	}
}

test "memoryModeOnTarget: manual memory keeps the trap-only runtime on bare and solana only" {
	assert memoryModeOnTarget("bare", "manual") == "manual";
	assert memoryModeOnTarget("solana", "manual") == "manual";
	assert memoryModeOnTarget("linux", "manual") == "none";
	assert memoryModeOnTarget("macos", "manual") == "none";
	assert memoryModeOnTarget("linux", "drc") == "drc";
}
