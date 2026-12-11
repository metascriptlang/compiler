// The key a read names its symbol by tells apart the symbols a build holds: two enums of one module that both have a member
// `Same` give two keys, and the instances of one generic give one key each. A build in census mode refuses a key that two
// symbols with different facts share.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";
import { unescapeP } from "../../checker/rowCodec";
import { makeSymbol } from "../../checker/symbol";
import { createFunction, createStruct, createMaybeType, createUnion, createStringLiteral, int32Type, stringType } from "../../checker/types";
import { SymbolKind } from "../../ast/node";
import { emitSymKeyIn, shapeReadDigest, UNKEYABLE } from "../../codegen/c/types";
import { buildModuleNameRoots, registerItemPaths } from "../../codegen/c/names";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Built {
	ok: boolean = false;
	log: string = "";
	symKeys: string[] = [];
}

// The sym reads the record of main.ms holds and one key per read.
function build(name: string, files: string[][], census: boolean): Built {
	const dir = `${root}/out/emitKeyIdentity/${name}`;
	removeAll(dir);
	ensureDir(dir);
	for (const f of files) writeFile(`${dir}/${f[0]}`, f[1]);
	env.set("MSC_LOWER_UNITS", `${dir}/units`);
	env.set("MSC_LOWER_UNITS_MODE", "write");
	env.set("MSC_LOWER_EMITTED", "1");
	if (census) env.set("MSC_LOWER_EMITTED_PROBE", "census");
	const r = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	for (const v of ["MSC_LOWER_UNITS", "MSC_LOWER_UNITS_MODE", "MSC_LOWER_EMITTED", "MSC_LOWER_EMITTED_PROBE"]) env.set(v, "");
	const out = new Built();
	out.ok = r.exitCode == 0;
	out.log = `${r.output}${r.errorOutput}`.substring(0, 1500);
	if (!out.ok) return out;
	for (const f of readDir(`${dir}/units`)) {
		if (!f.endsWith(".m")) continue;
		const text = readFile(`${dir}/units/${f}`);
		if (!text.ok) continue;
		const lines = text.value.split("\n");
		const path = unescapeP(lines[1].split("\t")[1]);
		if (!path.endsWith("/main.ms")) continue;
		for (const line of lines) {
			const c = line.split("\t");
			if (c[0] != "R" || c.length != 4) continue;
			if (unescapeP(c[1]) == "sym") out.symKeys.push(unescapeP(c[2]));
		}
	}
	return out;
}

const KINDS = `export enum First { Same, Other }
export enum Second { Other, Same }
`;

const KINDS_MAIN = `import { First, Second } from "./kinds";
const a: First = First.Same;
const b: Second = Second.Same;
console.log(a == First.Same, b == Second.Same);
`;

test "the members of two enums that share a name have two keys" {
	const b = build("enums", [["kinds.ms", KINDS], ["main.ms", KINDS_MAIN]], false);
	assert b.ok, b.log;
	const same = b.symKeys.filter((k: string): boolean => k.includes("Same"));
	assert same.length >= 2 && same.some((k: string): boolean => k.startsWith("First:Same.")) && same.some((k: string): boolean => k.startsWith("Second:Same.")), `member keys: ${same.join(" | ")}`;
	const census = build("enumsCensus", [["kinds.ms", KINDS], ["main.ms", KINDS_MAIN]], true);
	assert census.ok, census.log;
}

test "the instances of one generic have one key each" {
	const generic = makeSymbol("id", SymbolKind.Function, null, false);
	const ofInt = makeSymbol("id", SymbolKind.Function, createFunction([int32Type()], ["x"], int32Type()), false);
	const ofString = makeSymbol("id", SymbolKind.Function, createFunction([stringType()], ["x"], stringType()), false);
	for (const s of [generic, ofInt, ofString]) s.modulePath = "/m/gen.ms";
	ofInt.instantiatedFrom = generic;
	ofString.instantiatedFrom = generic;
	ofInt.itemModule = 1;
	ofString.itemModule = 1;
	const roots = buildModuleNameRoots();
	registerItemPaths(roots, ["", "/m/gen.ms"]);
	const a = emitSymKeyIn(roots, ofInt);
	const b = emitSymKeyIn(roots, ofString);
	assert a != b && a.startsWith("id.0.") && b.startsWith("id.0."), `${a} | ${b}`;
	assert emitSymKeyIn(roots, generic) != a, "an instance has the key of its generic";
}

test "a field and a function of one name have two keys" {
	const roots = buildModuleNameRoots();
	const fn = makeSymbol("leading", SymbolKind.Function, createFunction([], [], int32Type()), false);
	const field = makeSymbol("leading", SymbolKind.Property, int32Type(), false);
	fn.modulePath = "/m/comments.ms";
	field.modulePath = "/m/comments.ms";
	assert emitSymKeyIn(roots, fn) != emitSymKeyIn(roots, field), emitSymKeyIn(roots, fn);
}

test "two Maybe types of one name read one shape" {
	const roots = buildModuleNameRoots();
	const plain = createMaybeType(stringType());
	const literals = createMaybeType(createUnion([createStringLiteral("a"), createStringLiteral("b")]));
	assert plain != literals && plain.typeName == literals.typeName, `${plain.typeName} | ${literals.typeName}`;
	assert shapeReadDigest(roots, plain) == shapeReadDigest(roots, literals), `${shapeReadDigest(roots, plain)} | ${shapeReadDigest(roots, literals)}`;
}

test "an instance whose type has no key names the reason" {
	const roots = buildModuleNameRoots();
	const generic = makeSymbol("id", SymbolKind.Function, null, false);
	const keyless = createStruct("Keyless", [], [], true);
	const inst = makeSymbol("id", SymbolKind.Function, createFunction([keyless], ["x"], keyless), false);
	generic.modulePath = "/m/gen.ms";
	inst.modulePath = "/m/gen.ms";
	inst.instantiatedFrom = generic;
	inst.itemModule = 1;
	registerItemPaths(roots, ["", "/m/gen.ms"]);
	const k = emitSymKeyIn(roots, inst);
	assert k.includes(`@${UNKEYABLE}(`) && k.includes("Keyless"), k;
}

test "the instances of one generic with one argument minted by two modules have two keys" {
	const roots = buildModuleNameRoots();
	const generic = makeSymbol("id", SymbolKind.Function, null, false);
	const a = makeSymbol("id", SymbolKind.Function, createFunction([int32Type()], ["x"], int32Type()), false);
	const b = makeSymbol("id", SymbolKind.Function, createFunction([int32Type()], ["x"], int32Type()), false);
	for (const s of [generic, a, b]) s.modulePath = "/m/gen.ms";
	a.instantiatedFrom = generic;
	b.instantiatedFrom = generic;
	a.itemModule = 5;
	b.itemModule = 6;
	registerItemPaths(roots, ["", "", "", "", "", "/m/a.ms", "/m/b.ms"]);
	assert emitSymKeyIn(roots, a) != emitSymKeyIn(roots, b), emitSymKeyIn(roots, a);
	assert emitSymKeyIn(roots, a).endsWith("#/m/a.ms"), emitSymKeyIn(roots, a);
	registerItemPaths(roots, ["", "", "", "", "", "", "", "/m/c.ms", "/m/b.ms"]);
	b.itemModule = 8;
	assert emitSymKeyIn(roots, b).endsWith("#/m/b.ms"), "a key follows the module, not its index";
}

test "an instance minted by a module no index names has a key that names the reason" {
	const roots = buildModuleNameRoots();
	const generic = makeSymbol("id", SymbolKind.Function, null, false);
	const inst = makeSymbol("id", SymbolKind.Function, createFunction([int32Type()], ["x"], int32Type()), false);
	generic.modulePath = "/m/gen.ms";
	inst.modulePath = "/m/gen.ms";
	inst.instantiatedFrom = generic;
	inst.itemModule = 900;
	const k = emitSymKeyIn(roots, inst);
	assert k.includes(`@${UNKEYABLE}(`) && k.includes("900"), k;
}
