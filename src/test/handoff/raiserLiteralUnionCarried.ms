import { compileRaiser, runRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule, RaiserFunction } from "../../raiser/module";
import { RaiserOpcode } from "../../raiser/bytecode";
import { disasmFunc } from "../../raiser/disasm";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const LITERALS = `enum Color { Red, Green, Blue }
type Step = 2 | 5 | 7;
type Half = 0.5 | 1.5;
type Warm = Color.Green | Color.Blue;
type Flag = true | false;

class Holder {
	step: Step = 7;
	half: Half = 1.5;
	color: Warm = Color.Blue;
}

function next(s: Step): Step {
	return s == 2 ? 5 : s == 5 ? 7 : 2;
}

function letter(c: Warm): string {
	switch (c) {
		case Color.Green: return "g";
		case Color.Blue: return "b";
	}
}

function halve(h: Half): Half {
	return h == 0.5 ? 1.5 : 0.5;
}

function flip(f: Flag): Flag {
	return !f;
}

function reads(h: Holder): string {
	h.step = next(h.step);
	h.half = halve(h.half);
	return \`\${h.step}\${h.half}\`;
}

console.log(\`\${next(2)} \${letter(Color.Green)} \${flip(true)} \${reads(new Holder())}\${letter(new Holder().color)}\`);
`;

function compiledAndRun(source: string): { mod: RaiserModule, printed: string } {
	const dir = tmpDir() + "/ms-literalUnionCarried-" + String(Math.floor(Math.random() * 1000000000));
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

test "a union of number literals of one base is held in its base register class, with no box, as C holds it" {
	const run = compiledAndRun(LITERALS);
	assert run.printed == "5 g false 20.5b", run.printed;
	for (const name of ["next", "halve", "reads"]) {
		const f = named(run.mod, name);
		assert boxes(f) == 0, `${name}\n${disasmFunc(f)}`;
	}
}
