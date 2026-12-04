// @stdout: nullable -1 false 1 true 10 true -1 | held 20 40 true false | reached 11 31 true | whole 31 40 11 20 | retarget true true 7 40
// note: a Ptr of a scalar struct is the struct's address wherever it is held: nullable (set, tested against null, read), a struct field, a class field, an array element, a closure capture, a retargeted Ptr<Ptr>, and p[] read and written as a whole

struct Pt { x: int32; y: int32; }
struct Holder { at: Ptr<Pt>; tag: int32; }
class Cursor { at: Ptr<Pt>; constructor(p: Ptr<Pt>) { this.at = p; } }

function readOpt(p: Ptr<Pt> | null): int32 {
	return p == null ? -1 : p[].x;
}

function setOpt(p: Ptr<Pt> | null, v: int32): boolean {
	if (p == null) return false;
	p[].x = v;
	return true;
}

function swapWhole(p: Ptr<Pt>, q: Ptr<Pt>): void {
	const t = p[];
	p[] = q[];
	q[] = t;
}

function retarget(pp: Ptr<Ptr<Pt>>, to: Ptr<Pt>): void {
	pp[] = to;
}

function main(): void {
	let a: Pt = { x: 1, y: 2 };
	let b: Pt = { x: 3, y: 4 };
	const pa = a as Ptr<Pt>;
	const pb = b as Ptr<Pt>;

	let maybe: Ptr<Pt> | null = null;
	const none = readOpt(maybe);
	const unset = setOpt(maybe, 99);
	maybe = pa;
	const some = readOpt(maybe);
	const set = setOpt(maybe, 10);
	const same = maybe == pa;
	maybe = null;
	const again = readOpt(maybe);
	const nullable = `nullable ${none} ${unset} ${some} ${set} ${a.x} ${same} ${again}`;

	const h: Holder = { at: pb, tag: 1 };
	h.at[].y = 40;
	const c = new Cursor(pa);
	c.at[].y = 20;
	const held = `held ${a.y} ${b.y} ${h.at == pb} ${c.at == pb}`;

	const ps: Ptr<Pt>[] = [pa, pb];
	ps[1][].x = 30;
	const bumpAll = (): void => {
		pa[].x += 1;
		pb[].x += 1;
	};
	bumpAll();
	const reached = `reached ${a.x} ${b.x} ${ps[0] == pa}`;

	swapWhole(pa, pb);
	const whole = `whole ${a.x} ${a.y} ${b.x} ${b.y}`;

	const slots: Ptr<Pt>[] = [pa, pa];
	const view: Span<Ptr<Pt>> = slots;
	const pp = view as Ptr<Ptr<Pt>>;
	retarget(pp, pb);
	pp[][].y = 7;
	const retargeted = `retarget ${slots[0] == pb} ${slots[1] == pa} ${b.y} ${a.y}`;

	console.log(nullable, "|", held, "|", reached, "|", whole, "|", retargeted);
}
main();
