// A @comptime const in a std module the prelude loads is evaluated on the Raiser prelude, not by building the prelude it
// belongs to again. The runtime root is a copy of the real std with one struct-of-fixed-arrays @comptime const appended to a
// prelude module; the program may or may not read it. Sibling of the graph-module case, which ./stdCryptoNotEmitted covers.
import { compileToCWithStd } from "../helpers";
import { resolveRuntimeDir, setHostRuntimeDir } from "../../utils/path";
import { join } from "std/fs/path";
import { cwd } from "std/process";
import { readFile, writeFile, ensureDir, removeAll, readDir, isDir, copyFile } from "std/fs";

const TABLE = `
export struct PreludeComptimeRow { limbs: uint64[6]; count: int32; }
export const preludeComptimeTable: Readonly<PreludeComptimeRow> = @comptime { return { limbs: [1, 2, 3, 4, 5, 6], count: 6 }; };
`;

function copyTree(from: string, to: string): void {
	ensureDir(to);
	for (const name of readDir(from)) {
		if (isDir(`${from}/${name}`)) copyTree(`${from}/${name}`, `${to}/${name}`);
		else copyFile(`${from}/${name}`, `${to}/${name}`);
	}
}

const realRoot = resolveRuntimeDir();
let fixtureRoot = "";

function useFixtureRuntime(): void {
	if (fixtureRoot == "") {
		fixtureRoot = `${cwd()}/out/preludeComptime`;
		removeAll(fixtureRoot);
		copyTree(join(realRoot, "std"), `${fixtureRoot}/std`);
		const target = `${fixtureRoot}/std/core/number/index.cms`;
		const original = readFile(target);
		if (!original.ok) throw new Error(`cannot read ${target}`);
		writeFile(target, original.value + TABLE);
	}
	setHostRuntimeDir(fixtureRoot);
}

test "a program that does not read a @comptime struct const of a prelude module checks" {
	useFixtureRuntime();
	defer setHostRuntimeDir(realRoot);
	const c = compileToCWithStd("console.log(1);\n");
	assert c.ok, c.ok ? "" : c.error;
}

test "a program that reads a @comptime struct const of a prelude module sees its baked value" {
	useFixtureRuntime();
	defer setHostRuntimeDir(realRoot);
	const c = compileToCWithStd("console.log(preludeComptimeTable.count + (preludeComptimeTable.limbs[5] as int32));\n");
	assert c.ok, c.ok ? "" : c.error;
}
