// @stdout: replaced 10|grown field 10|grown vec 10|module array 10|module vec 10|raising field 33|raising slice 33|whole 55|nested 10
struct Held { s: Readonly<Span<int32>>; n: int32; }
struct Outer { h: Held; k: int32; }
struct VecRows { items: Vec<int32>; n: int32; }
struct Rows { items: int32[]; n: int32; }

function vec(n: int32, base: int32): Vec<int32> {
	let a: Vec<int32> = [];
	for (let i = 0; i < n; i++) a.push(base + i);
	return a;
}

function list(n: int32, base: int32): int32[] {
	const a: int32[] = [];
	for (let i = 0; i < n; i++) a.push(base + i);
	return a;
}

function checked(n: int32): int32 {
	if (n > 100) throw new Error("n");
	return n;
}

let moduleList: int32[] = list(4, 7);
let moduleVec: Vec<int32> = vec(4, 7);

function replace(ref r: VecRows, h: Held): int32 {
	r.items = vec(64, 500);
	return h.s[3];
}

function growField(ref r: Rows, h: Held): int32 {
	for (let i: int32 = 0; i < 300; i++) r.items.push(i);
	r.items[3] = 99;
	return h.s[3];
}

function growVec(ref v: Vec<int32>, h: Held): int32 {
	for (let i: int32 = 0; i < 300; i++) v.push(i);
	v[3] = 99;
	return h.s[3];
}

function growModuleList(h: Held): int32 {
	for (let i: int32 = 0; i < 300; i++) moduleList.push(i);
	moduleList[3] = 99;
	return h.s[3];
}

function growModuleVec(h: Held): int32 {
	for (let i: int32 = 0; i < 300; i++) moduleVec.push(i);
	moduleVec[3] = 99;
	return h.s[3];
}

function growNested(o: Outer, xs: int32[]): int32 {
	for (let i: int32 = 0; i < 300; i++) xs.push(i);
	xs[3] = 99;
	return o.h.s[3];
}

function growThenSum(h: Held, xs: int32[]): int32 {
	for (let i: int32 = 0; i < 100; i++) xs.push(-1);
	return h.s[0] + h.s[1] + h.n;
}

function growThenSumAll(h: Held, xs: int32[]): int32 {
	for (let i: int32 = 0; i < 100; i++) xs.push(-1);
	let sum: int32 = 0;
	for (let i: int32 = 0; i < h.s.length; i++) sum += h.s[i];
	return sum;
}

function run(): string {
	let a: VecRows = { items: vec(64, 7), n: 1 };
	const replaced = replace(a, { s: a.items, n: a.n });
	let b: Rows = { items: list(4, 7), n: 1 };
	const field = growField(b, { s: b.items, n: 1 });
	let c = vec(4, 7);
	const grown = growVec(c, { s: c, n: 1 });
	const fromList = growModuleList({ s: moduleList, n: 1 });
	const fromVec = growModuleVec({ s: moduleVec, n: 1 });
	const d: int32[] = [10, 20, 30];
	const raising = growThenSum({ s: d, n: checked(3) }, d);
	const e: int32[] = [10, 20, 30];
	const slice = growThenSum({ s: e[0..2], n: 3 }, e);
	const f = list(10, 1);
	const whole = growThenSumAll({ s: f, n: 0 }, f);
	const g = list(4, 7);
	const nested = growNested({ h: { s: g, n: checked(2) }, k: 1 }, g);
	return `replaced ${replaced}|grown field ${field}|grown vec ${grown}|module array ${fromList}|module vec ${fromVec}|raising field ${raising}|raising slice ${slice}|whole ${whole}|nested ${nested}`;
}
console.log(run());
