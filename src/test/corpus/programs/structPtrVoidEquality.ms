// @skip-js: the JS backend refuses `Ptr<void> as Ptr<Pt>`, since a JS value has no byte representation or recoverable typed location
// @stdout: field true false | elem true false | local true false | held true | arg true
// note: Ptr<void> equality compares the address, so two casts of one struct field, array element or local are equal, casts of different ones are not, and an address stored in a field or passed through a call stays equal to a fresh cast

struct Pt { x: int32; y: int32; }
class Owner { a: Pt = { x: 1, y: 2 }; b: Pt = { x: 3, y: 4 }; held: Ptr<void> | null = null; }

function same(p: Ptr<void>, q: Ptr<void>): boolean {
	return p == q;
}

function main(): void {
	const o = new Owner();
	const field = `field ${(o.a as Ptr<void>) == (o.a as Ptr<void>)} ${(o.a as Ptr<void>) == (o.b as Ptr<void>)}`;

	let xs: Pt[] = [{ x: 1, y: 1 }, { x: 2, y: 2 }];
	const elem = `elem ${(xs[1] as Ptr<void>) == (xs[1] as Ptr<void>)} ${(xs[0] as Ptr<void>) == (xs[1] as Ptr<void>)}`;

	let l: Pt = { x: 1, y: 2 };
	let m: Pt = { x: 1, y: 2 };
	const local = `local ${(l as Ptr<void>) == (l as Ptr<void>)} ${(l as Ptr<void>) == (m as Ptr<void>)}`;

	o.held = o.b as Ptr<void>;
	const held = `held ${o.held == (o.b as Ptr<void>)}`;

	const arg = `arg ${same(l as Ptr<void>, l as Ptr<void>)}`;

	console.log(field, "|", elem, "|", local, "|", held, "|", arg);
}
main();
