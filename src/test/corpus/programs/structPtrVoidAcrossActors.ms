// @skip-js: the JS backend refuses `Ptr<void> as Ptr<Pt>`, since a JS value has no byte representation or recoverable typed location
// @stdout: actor 4 | spawn 1 | held 7 | local 9
// note: a Ptr<void> holding the address of a scalar struct crosses an actor message, a spawn's moved capture and a moved class field as the same address, so the receiver reads and writes the sender's struct as C does with a copied pointer

struct Pt { x: int32; y: int32; }
class Owner { pt: Pt = { x: 4, y: 2 }; }
class Holder { p: Ptr<void> | null = null; n: int32 = 3; }

actor Reader {
	n: int32;
	constructor() {
		this.n = 0;
	}
	put(p: Ptr<void>): void {
		this.n = (p as Ptr<Pt>)[].x;
	}
	take(h: Holder): void {
		const p = h.p;
		this.n = p == null ? -1 : (p as Ptr<Pt>)[].x + h.n;
	}
	bump(p: Ptr<void>): void {
		(p as Ptr<Pt>)[].y = 9;
	}
	get(): int32 {
		return this.n;
	}
}

function work(p: Ptr<void>): int32 {
	return (p as Ptr<Pt>)[].x;
}

async function main(): Promise<void> {
	const reader = new Reader();

	let a: Pt = { x: 4, y: 2 };
	let ra = a as Ptr<void>;
	reader.put(move ra);
	const actor = `actor ${await reader.get()}`;

	let b: Pt = { x: 1, y: 2 };
	let rb = b as Ptr<void>;
	const spawned = await spawn(() => work(rb), { move: [rb] });

	const owner = new Owner();
	const h = new Holder();
	h.p = owner.pt as Ptr<void>;
	reader.take(move h);
	const held = `held ${await reader.get()}`;

	let c: Pt = { x: 1, y: 1 };
	let rc = c as Ptr<void>;
	reader.bump(move rc);
	await reader.get();
	const local = `local ${c.y}`;

	console.log(actor, "|", `spawn ${spawned}`, "|", held, "|", local);
}
main();
