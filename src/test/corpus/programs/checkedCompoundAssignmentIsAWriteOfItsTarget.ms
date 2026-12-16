// @stdout: copy ++ 1 2|copy += 1 11|element ++ 1 2|argument += 1 11|argument ++ 1 2|argument element += 1 11
struct R { id: int32; }
struct Big { r: R; a: int32[16]; }
class O {
	r: R = { id: 1 };
	items: R[] = [{ id: 1 }];
	b: Big = { r: { id: 1 }, a: [1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1] };
}
function onDestroy(this ref r: R): void {}
function onCopy(this ref d: R, s: R): void { d.id = s.id; }

function copyStep(o: O): string { const c = o.r; o.r.id++; return `copy ++ ${c.id} ${o.r.id}`; }
function copyAdd(o: O): string { const c = o.r; o.r.id += 10; return `copy += ${c.id} ${o.r.id}`; }
function elementStep(o: O): string { const c = o.items[0]; o.items[0].id++; return `element ++ ${c.id} ${o.items[0].id}`; }
function argumentAdd(b: Big, o: O): string { o.b.r.id += 10; return `argument += ${b.r.id} ${o.b.r.id}`; }
function argumentStep(b: Big, o: O): string { o.b.r.id++; return `argument ++ ${b.r.id} ${o.b.r.id}`; }
function argumentElement(b: Big, o: O): string { o.b.a[0] += 10; return `argument element += ${b.a[0]} ${o.b.a[0]}`; }

function run(): string {
	const x = new O();
	const y = new O();
	const z = new O();
	return [copyStep(new O()), copyAdd(new O()), elementStep(new O()), argumentAdd(x.b, x), argumentStep(y.b, y), argumentElement(z.b, z)].join("|");
}
console.log(run());
