// @skip-js: the JS backend refuses `Ptr<void> as Ptr<Pt>`, since a JS value has no byte representation or recoverable typed location
// @stdout: local 7 9 7 | field 11 22 | elem 1 5 6 | eq true false true false | nullable null set 3 | held 4 true 4 | class true 5 | widen true 3
// note: a Ptr of a scalar struct cast to Ptr<void> and back keeps the struct's address, whether it is a local, a class field or an array element: writes through either reach the struct, two casts of one struct compare equal and casts of two structs unequal, a nullable Ptr<void> is null or set, a Ptr<void> held in a class field reads back, a nullable Ptr of a struct widens to Ptr<void> with null kept, and a class cast to Ptr<void> still compares by identity

struct Pt { x: int32; y: int32; }
class Box { p: Pt = { x: 10, y: 20 }; held: Ptr<void> | null = null; }
class Tag { n: int32 = 5; }

function setX(raw: Ptr<void>, v: int32): void {
	const p = raw as Ptr<Pt>;
	p[].x = v;
}

function same(raw: Ptr<void>): Ptr<void> {
	return raw;
}

function widen(p: Ptr<Pt> | null): Ptr<void> {
	return p as Ptr<void>;
}

function xOf(raw: Ptr<void> | null): int32 {
	return raw == null ? -1 : (raw as Ptr<Pt>)[].x;
}

function main(): void {
	let a: Pt = { x: 1, y: 2 };
	const ra = a as Ptr<void>;
	setX(ra, 7);
	const back = ra as Ptr<Pt>;
	back[].y = 9;
	const local = `local ${a.x} ${a.y} ${back[].x}`;

	const box = new Box();
	const rf = box.p as Ptr<void>;
	setX(same(rf), 11);
	(rf as Ptr<Pt>)[].y = 22;
	const field = `field ${box.p.x} ${box.p.y}`;

	let xs: Pt[] = [{ x: 1, y: 1 }, { x: 2, y: 2 }];
	const re = xs[1] as Ptr<void>;
	setX(re, 5);
	(re as Ptr<Pt>)[].y = 6;
	const elem = `elem ${xs[0].x} ${xs[1].x} ${xs[1].y}`;

	let b: Pt = { x: 1, y: 2 };
	const ra2 = a as Ptr<void>;
	const rb = b as Ptr<void>;
	const eq = `eq ${ra == ra2} ${ra == rb} ${rf == (box.p as Ptr<void>)} ${re == (xs[0] as Ptr<void>)}`;

	let maybe: Ptr<void> | null = null;
	const before = maybe == null ? "null" : "set";
	maybe = ra;
	const after = maybe == null ? "null" : "set";
	setX(maybe!, 3);
	const nullable = `nullable ${before} ${after} ${xOf(maybe)}`;

	box.held = rf;
	setX(box.held!, 4);
	const held = `held ${box.p.x} ${box.held == rf} ${xOf(box.held)}`;

	const tag = new Tag();
	const rt = tag as Ptr<void>;
	const rt2 = tag as Ptr<void>;
	const cls = `class ${rt == rt2} ${(rt as Tag).n}`;

	const none: Ptr<void> | null = widen(null);
	const some: Ptr<void> | null = widen(a as Ptr<Pt>);
	const widened = `widen ${none == null} ${xOf(some)}`;

	console.log(local, "|", field, "|", elem, "|", eq, "|", nullable, "|", held, "|", cls, "|", widened);
}
main();
