// @stdout: vec 0 4 | shared 0 4 | call 0 4 | local 0 4 | global 0 4 | quiet 0 4
class VBox { items: Vec<int32> = []; }
class SBox { items: int32[] = []; }
function same(b: VBox): VBox { return b; }
function lendVec(b: VBox, f: (v: Readonly<Span<int32>>) => string): string { return f(b.items); }
function lendShared(b: SBox, f: (v: Readonly<Span<int32>>) => string): string { return f(b.items); }
function lendCall(b: VBox, f: (v: Readonly<Span<int32>>) => string): string { return f(same(b).items); }
function lendLocal(b: VBox, f: (v: Readonly<Span<int32>>) => string): string {
	const x = same(b);
	return f(x.items);
}
let held: VBox = new VBox();
function lendGlobal(f: (v: Readonly<Span<int32>>) => string): string { return f(held.items); }

function vbox(): VBox {
	const b = new VBox();
	for (let i = 0; i < 4; i += 1) b.items.push(i);
	return b;
}

function run(): void {
	const a = vbox();
	const vec = lendVec(a, (v: Readonly<Span<int32>>): string => {
		for (let i = 0; i < 200; i += 1) a.items.push(i);
		return `${v[0]} ${v.length}`;
	});
	const s = new SBox();
	for (let i = 0; i < 4; i += 1) s.items.push(i);
	const shared = lendShared(s, (v: Readonly<Span<int32>>): string => {
		for (let i = 0; i < 200; i += 1) s.items.push(i);
		return `${v[0]} ${v.length}`;
	});
	const c = vbox();
	const call = lendCall(c, (v: Readonly<Span<int32>>): string => {
		for (let i = 0; i < 200; i += 1) c.items.push(i);
		return `${v[0]} ${v.length}`;
	});
	const d = vbox();
	const local = lendLocal(d, (v: Readonly<Span<int32>>): string => {
		for (let i = 0; i < 200; i += 1) d.items.push(i);
		return `${v[0]} ${v.length}`;
	});
	held = vbox();
	const global = lendGlobal((v: Readonly<Span<int32>>): string => {
		for (let i = 0; i < 200; i += 1) held.items.push(i);
		return `${v[0]} ${v.length}`;
	});
	const q = vbox();
	const quiet = lendVec(q, (v: Readonly<Span<int32>>): string => `${v[0]} ${v.length}`);
	console.log(`vec ${vec} | shared ${shared} | call ${call} | local ${local} | global ${global} | quiet ${quiet}`);
}
run();
