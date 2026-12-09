// @skip-js: the JS backend refuses `Ptr<void> as Ptr<Pt>`, since a JS value has no byte representation or recoverable typed location
// @stdout: first true false | reversed true true | ne false true | held true false | other false true
// note: a pointer to an object and a pointer to its first field name one address, as on C, whichever side of the comparison holds which, and a pointer to a later field names another

struct Pt { x: int32; y: int32; }
class Owner { a: Pt = { x: 1, y: 2 }; b: Pt = { x: 3, y: 4 }; held: Ptr<void> | null = null; }

function main(): void {
	const o = new Owner();
	const p = o as Ptr<void>;
	const first = `first ${p == (o.a as Ptr<void>)} ${p == (o.b as Ptr<void>)}`;
	const reversed = `reversed ${(o.a as Ptr<void>) == p} ${p == p}`;
	const ne = `ne ${p != (o.a as Ptr<void>)} ${p != (o.b as Ptr<void>)}`;
	o.held = o.a as Ptr<void>;
	const held = `held ${o.held == p} ${o.held == (o.b as Ptr<void>)}`;
	const other = new Owner();
	const q = other as Ptr<void>;
	const others = `other ${q == (o.a as Ptr<void>)} ${q != p}`;
	console.log(first, "|", reversed, "|", ne, "|", held, "|", others);
}
main();
