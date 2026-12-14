// @stdout: by-value plain=true method=true constCall=false param=true deep=4 tree=3 ref=leaf-xxxx:2 var=1:0 sink=2:2 stored=2:2 closure=2:2 fnArg=1.5 fnLocal=1.5 global=4.5 async=4
struct Curve { keys: Vec<float32>; }
struct Sys { curve: Curve; count: int32; playing: boolean; }

let out = "by-value";

function mk(n: int32): Sys { return { curve: { keys: [1.5, 2.5] }, count: n, playing: false }; }

function alive(sys: Sys): boolean { return sys.playing || sys.count > 0; }
function aliveThis(this sys: Sys): boolean { return sys.playing || sys.count > 0; }

function viaPlainCall(systems: Vec<Sys>): boolean {
	for (const sys of systems) { if (alive(sys)) { return true; } }
	return false;
}
function viaMethod(systems: Vec<Sys>): boolean {
	for (const sys of systems) { if (sys.aliveThis()) { return true; } }
	return false;
}
function constThenCall(systems: Vec<Sys>): boolean {
	const sys = systems[0];
	return alive(sys);
}
function paramCall(sys: Sys): boolean { return alive(sys); }

const v: Vec<Sys> = [mk(0), mk(1)];
out += ` plain=${viaPlainCall(v)} method=${viaMethod(v)} constCall=${constThenCall(v)} param=${paramCall(v[1])}`;

struct D1 { k: Vec<float32>; }
struct D2 { a: D1; }
struct D3 { a: D2; }
struct D4 { a: D3; }
struct D5 { a: D4; }
struct D6 { a: D5; }
struct D7 { a: D6; }
struct D8 { a: D7; }
struct D9 { a: D8; }
struct D10 { a: D9; }
function deepKeys(x: D10): int32 { return x.a.a.a.a.a.a.a.a.a.k.length; }
function viaDeep(all: Vec<D10>): int32 {
	let n = 0;
	for (const x of all) { n += deepKeys(x); }
	return n;
}
const d: D10 = { a: { a: { a: { a: { a: { a: { a: { a: { a: { k: [1.5, 2.5] } } } } } } } } } };
out += ` deep=${viaDeep([d, d])}`;

struct Tree { v: int32; kids: Vec<Tree>; }
function treeSize(t: Tree): int32 {
	let n = 1;
	for (const k of t.kids) { n += treeSize(k); }
	return n;
}
function viaRecursive(all: Vec<Tree>): int32 {
	let n = 0;
	for (const t of all) { n += treeSize(t); }
	return n;
}
out += ` tree=${viaRecursive([{ v: 1, kids: [{ v: 2, kids: [] }] }, { v: 3, kids: [] }])}`;

class Leaf { v: string; constructor(v: string) { this.v = v; } }
class Node { leaf: Leaf | null; constructor(l: Leaf) { this.leaf = l; } }
struct Pack { node: Node; tags: Vec<int32>; }
function dropLeaf(p: Pack): int32 { p.node.leaf = null; return p.tags.length; }
function viaRef(packs: Vec<Pack>): string {
	const p = packs[0];
	const leaf = p.node.leaf;
	const n = dropLeaf(p);
	return `${leaf != null ? leaf.v : "none"}:${n}`;
}
const packs: Vec<Pack> = [{ node: new Node(new Leaf(`leaf-${"x".repeat(4)}`)), tags: [1, 2] }];
out += ` ref=${viaRef(packs)}`;

function grow(ref s: Sys): void { s.count += 1; }
function viaVar(systems: Vec<Sys>): string {
	let s = systems[0];
	grow(s);
	return `${s.count}:${systems[0].count}`;
}
out += ` var=${viaVar(v)}`;

let kept: Vec<Sys> = [];
function keep(sink s: Sys): void { kept.push(s); }
function viaSink(systems: Vec<Sys>): string {
	for (const s of systems) { keep(s); }
	return `${kept.length}:${kept[1].curve.keys.length}`;
}
out += ` sink=${viaSink(v)}`;

let stored: Vec<Sys> = [];
function store(s: Sys): void { stored.push(s); }
function viaStore(): string {
	let src: Vec<Sys> = [mk(1), mk(2)];
	for (const s of src) { store(s); }
	src[0].curve.keys.push(9.5);
	src = [];
	return `${stored.length}:${stored[0].curve.keys.length}`;
}
out += ` stored=${viaStore()}`;

function reader(s: Sys): () => int32 { return (): int32 => s.curve.keys.length; }
function viaClosure(): string {
	let src: Vec<Sys> = [mk(1), mk(2)];
	const fns: (() => int32)[] = [];
	for (const s of src) { fns.push(reader(s)); }
	src = [];
	return `${fns[0]()}:${fns[1]()}`;
}
out += ` closure=${viaClosure()}`;

function readAfter(s: Sys, f: () => void): number { f(); return s.curve.keys[0]; }
function viaFnArg(): number {
	let src: Vec<Sys> = [mk(1)];
	let r: number = 0;
	for (const s of src) { r = readAfter(s, (): void => { src[0].curve.keys = [7.5]; }); }
	return r;
}
out += ` fnArg=${viaFnArg()}`;
function viaFnLocal(): number {
	let src: Vec<Sys> = [mk(1)];
	const replace = (): void => { src[0].curve.keys = [7.5]; };
	let r: number = 0;
	for (const s of src) { r = readAfter(s, replace); }
	return r;
}
out += ` fnLocal=${viaFnLocal()}`;

let g: Vec<Sys> = [mk(3)];
function replaceG(s: Sys): number { g = [mk(4)]; return s.curve.keys[0] + s.count; }
function viaGlobalSource(): number {
	const s = g[0];
	return replaceG(s);
}
out += ` global=${viaGlobalSource()}`;

async function later(s: Sys): Promise<int32> {
	await Promise.resolve(0);
	return s.curve.keys.length;
}
async function viaAsync(): Promise<int32> {
	let src: Vec<Sys> = [mk(1), mk(2)];
	const ps: Promise<int32>[] = [];
	for (const s of src) { ps.push(later(s)); }
	src = [];
	let total = 0;
	for (const p of ps) { total += await p; }
	return total;
}
out += ` async=${await viaAsync()}`;
console.log(out);
