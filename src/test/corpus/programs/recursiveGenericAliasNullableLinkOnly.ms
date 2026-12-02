// A mapped type whose only field is the nullable link to its own instance, built while that instance is
// still awaiting its body: every node a chain holds is counted through the link, so the tail a later binding
// still holds reads back whole after the head is replaced, and every node is freed once.
// @stdout: 5 1
// @exit: 0

class Id<T> {
	key: Vec<uint8>;
	constructor(key: Vec<uint8>) { this.key = key; }
}
struct Chain { next: Id<Chain> | null; }
type Entity<T> = { readonly [K in keyof T]: T[K] extends Id<infer X> ? Entity<X> : T[K] extends Id<infer Y> | null ? Entity<Y> | null : T[K] };

function depth(c: Entity<Chain>): int32 {
	let d = 0;
	let p: Entity<Chain> | null = c;
	while (p != null) {
		d += 1;
		p = p!.next;
	}
	return d;
}

let chain: Entity<Chain> = { next: null };
for (let i = 0; i < 5; i += 1) chain = { next: chain };
const kept: Entity<Chain> | null = chain.next;
chain = { next: null };
console.log(`${depth(kept!)} ${depth(chain)}`);
