import { compileRaiser, runRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { disasmFunc } from "../../raiser/disasm";
import { RaiserModule } from "../../raiser/module";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const MAIN = `class N { children: N[] = []; tag: number = 0; }
function grow(n: N): void { n.children.push(new N()); }
function find(p: N, x: N): number {
	for (let i = 0; i < p.children.length; i += 1) { if (p.children[i] === x) return i; }
	return -1;
}
function growing(p: N): number {
	let n: number = 0;
	for (let i = 0; i < p.children.length && i < 5; i += 1) { grow(p); n += 1; }
	return n;
}
const p = new N();
const q = new N();
p.children.push(q);
console.log(find(p, q), growing(p));
`;

function count(mod: RaiserModule, name: string, op: string): number {
	for (const f of mod.functions) {
		if (f.name != name) continue;
		let n = 0;
		for (const line of disasmFunc(f).split("\n")) if (line.includes(`: ${op} `)) n += 1;
		return n;
	}
	throw new Error(`no function ${name}`);
}

function text(mod: RaiserModule, name: string): string {
	for (const f of mod.functions) if (f.name == name) return disasmFunc(f);
	return "";
}

function built(chunks: boolean): RaiserModule {
	const dir = `${tmpDir()}/ms-raiserChunksHoist-${String(Math.floor(Math.random() * 1000000000))}`;
	if (!mkdirExclusive(dir).ok || !writeFile(`${dir}/main.ms`, MAIN.split("function find(").join("@noinline function find(").split("function growing(").join("@noinline function growing(")).ok) throw new Error(`cannot write ${dir}`);
	try {
		const opts = newCliOptions();
		opts.viaChunks = chunks;
		return compileRaiser(`${dir}/main.ms`, opts);
	} finally {
		removeAll(dir);
	}
}

test "a saved program's loops read an array field and its length once, as the direct compile does, and keep the length a callee may change" {
	for (const chunks of [false, true]) {
		const mod = built(chunks);
		assert count(mod, "find", "LoadSlotR") == 1 && count(mod, "find", "ArrayLen") == 1, `chunks=${chunks}\n${text(mod, "find")}\n${text(mod, "growing")}`;
		assert count(mod, "growing", "LoadSlotR") == 1 && count(mod, "growing", "ArrayLen") > 1, `chunks=${chunks}\n${text(mod, "find")}\n${text(mod, "growing")}`;
		let out = "";
		const ctx = runRaiser(mod, ["main"], (text: string): void => { out = out + text + "\n"; });
		assert ctx.lastError == "" && out == "0 5\n", `chunks=${chunks} ${ctx.lastError} ${out}`;
	}
}
