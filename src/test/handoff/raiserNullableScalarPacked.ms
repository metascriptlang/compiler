import { compileRaiser, runRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule, RaiserFunction } from "../../raiser/module";
import { RaiserOpcode } from "../../raiser/bytecode";
import { disasmFunc } from "../../raiser/disasm";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const NULLABLES = `function pick(a: number | null, b: number | null): number {
	if (a == null) return b ?? -1;
	return a + (b ?? 0);
}

function widen(x: number): number | null {
	return x > 0 ? x : null;
}

function bump(x: int32 | null): int32 | null {
	if (x == null) return null;
	return x + 1;
}

function narrow(x: int32 | null): int32 {
	if (x != null) return x + 1;
	return 0;
}

function local(x: number): number {
	let m: number | null = null;
	if (x > 1) m = x;
	return m ?? 5;
}

function chain(x: number): number {
	const a = x > 0 ? x : null;
	const b: number | null = a == null ? null : a * 2;
	return b ?? -1;
}

console.log(\`\${pick(null, 2)} \${pick(1, null)} \${widen(3)} \${widen(-1)} \${bump(1)} \${bump(null)} \${narrow(4)} \${narrow(null)} \${local(3)} \${local(0)} \${chain(2)} \${chain(-2)}\`);
`;

function compiledAndRun(source: string): { mod: RaiserModule, printed: string } {
	const dir = tmpDir() + "/ms-nullableScalarPacked-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	try {
		const file = dir + "/main.ms";
		if (!writeFile(file, source).ok) throw new Error(`cannot write ${file}`);
		const mod = compileRaiser(file, newCliOptions());
		const printed: string[] = [];
		const ctx = runRaiser(mod, [file], (text: string): void => { printed.push(text); }, false);
		return { mod, printed: ctx.lastError != "" ? ctx.lastError : printed.join("|") };
	} finally {
		removeAll(dir);
	}
}

function named(mod: RaiserModule, name: string): RaiserFunction {
	for (const f of mod.functions) if (f.name == name) return f;
	throw new Error(`no function ${name}`);
}

function boxes(f: RaiserFunction): int32 {
	let n: int32 = 0;
	for (const inst of f.code) if (inst.op == RaiserOpcode.Box || inst.op == RaiserOpcode.Unbox) n += 1;
	return n;
}

test "a number or int32 that may be null is held in its two-word frame block, with no box, in a parameter, a local and a result" {
	const run = compiledAndRun(NULLABLES);
	assert run.printed == "2 1 3 null 2 null 5 0 3 5 4 -1", run.printed;
	for (const name of ["pick", "widen", "bump", "narrow", "local", "chain"]) {
		const f = named(run.mod, name);
		assert boxes(f) == 0, `${name}\n${disasmFunc(f)}`;
	}
}
