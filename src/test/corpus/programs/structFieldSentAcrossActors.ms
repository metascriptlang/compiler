// @stdout: 34 84 8 9
// note: a class with a scalar struct field is copied across an actor boundary with the field's bytes, kept by the actor, mutated there and returned as a new object

struct Pt { x: int32; y: int32; }
class Box { p: Pt = { x: 1, y: 2 }; tag: int32 = 0; }

actor Vault {
	held: Box | null = null;
	keep(b: Box): int32 { this.held = b; return b.p.x * 10 + b.p.y; }
	bump(): int32 {
		const h = this.held;
		if (h == null) return -1;
		h.p.x += 5;
		return h.p.x * 10 + h.p.y;
	}
	make(): Box {
		const b = new Box();
		b.p = { x: 8, y: 9 };
		return b;
	}
}

async function main(): Promise<void> {
	const v = new Vault();
	const a = new Box();
	a.p = { x: 3, y: 4 };
	const kept = await v.keep(move a);
	const bumped = await v.bump();
	const made = await v.make();
	console.log(kept, bumped, made.p.x, made.p.y);
}
main();
