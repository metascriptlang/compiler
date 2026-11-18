import { compileRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule, RaiserFunction } from "../../raiser/module";
import { RaiserOpcode } from "../../raiser/bytecode";
import { disasmFunc } from "../../raiser/disasm";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const HELD = `function same(n: int32): int32 { return n <= 1 ? n : same(n >> 1); }
function picky(n: int32): int32 {
	if (n > 5) throw new Error("big");
	return n;
}
let seen: int32 = 0;
function holdsQuietCall(text: string, n: int32): void {
	const s = text + "!";
	seen = same(n) == 1 ? s.length : n;
}
function holdsRaisingCall(text: string, n: int32): void {
	const s = text + "!";
	seen = picky(n) == 1 ? s.length : n;
}
holdsQuietCall("a", 1);
holdsRaisingCall("b", 2);
console.log(String(seen));
`;

function compiled(source: string): RaiserModule {
	const dir = tmpDir() + "/ms-scopeTryFollowsInferredRaises-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	try {
		const file = dir + "/main.ms";
		if (!writeFile(file, source).ok) throw new Error(`cannot write ${file}`);
		return compileRaiser(file, newCliOptions());
	} finally {
		removeAll(dir);
	}
}

function named(mod: RaiserModule, name: string): RaiserFunction | null {
	for (const f of mod.functions) if (f.name == name) return f;
	return null;
}

function tries(f: RaiserFunction): int32 {
	let n: int32 = 0;
	for (const inst of f.code) if (inst.op == RaiserOpcode.Try) n += 1;
	return n;
}

test "a Raiser scope holding a counted local across a call that cannot raise runs without a Try" {
	const mod = compiled(HELD);
	const quiet = named(mod, "holdsQuietCall");
	const raising = named(mod, "holdsRaisingCall");
	assert quiet != null && raising != null;
	assert tries(quiet!) == 0, disasmFunc(quiet!);
	assert tries(raising!) == 1, disasmFunc(raising!);
}
