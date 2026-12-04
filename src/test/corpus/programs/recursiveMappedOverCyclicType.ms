// A recursive mapped type applied to a type that reaches itself: a field through `| null`, a nested object
// two levels down, a mutually recursive pair, an array field and a mapped type of a mapped type each map
// every field through the alias again, a primitive field maps to itself, `!` strips the null a field's
// instance distributes to, and a generic function takes and returns the mapped value.
// @stdout: a b|r m r|x y x|t k1 k2 2|c eng org root
// @exit: 0

type Deep<U> = { [K in keyof U]: Deep<U[K]> };
function deep<U>(u: U, made: Deep<U>): Deep<U> { return made; }

type Node = { name: string; next: Node | null };
type Outer = { name: string; inner: { tag: string; back: Outer | null } };
type A = { b: B | null; s: string };
type B = { a: A | null; t: string };
type Tree = { name: string; kids: Tree[] };

class Id<T> {
	key: string;
	constructor(key: string) { this.key = key; }
}
struct Team { name: string; parent: Id<Team> | null; }
struct Card { title: string; team: Id<Team>; }
type Entity<T> = { readonly [K in keyof T]: T[K] extends Id<infer X> ? Entity<X> : T[K] extends Id<infer Y> | null ? Entity<Y> | null : T[K] };

function chain(): string {
	const n: Node = { name: "a", next: { name: "b", next: null } };
	const tail: Deep<Node> = { name: "b", next: null };
	const d = deep(n, { name: "a", next: tail });
	return d.name + " " + d.next!.name;
}

function twoLevels(): string {
	const root: Deep<Outer> = { name: "r", inner: { tag: "t", back: null } };
	const mid: Deep<Outer> = { name: "m", inner: { tag: "u", back: root } };
	const top = deep<Outer>({ name: "o", inner: { tag: "v", back: null } }, { name: "o", inner: { tag: "v", back: mid } });
	return top.inner.back!.inner.back!.name + " " + top.inner.back!.name + " " + mid.inner.back!.name;
}

function mutual(): string {
	const x: Deep<A> = { b: { a: { b: null, s: "x" }, t: "y" }, s: "w" };
	return x.b!.a!.s + " " + x.b!.t + " " + deep<A>({ b: null, s: "x" }, x.b!.a!).s;
}

function arrayField(): string {
	const t: Deep<Tree> = { name: "t", kids: [{ name: "k1", kids: [] }, { name: "k2", kids: [] }] };
	const kids = deep<Tree>({ name: "t", kids: [] }, t).kids;
	return t.name + " " + kids[0].name + " " + kids[1].name + " " + kids.length.toString();
}

function mappedOfMapped(): string {
	const root: Entity<Team> = { name: "root", parent: null };
	const org: Entity<Team> = { name: "org", parent: root };
	const eng: Entity<Team> = { name: "eng", parent: org };
	const p: Deep<Entity<Card>> = { title: "c", team: { name: eng.name, parent: { name: org.name, parent: { name: root.name, parent: null } } } };
	return p.title + " " + p.team.name + " " + p.team.parent!.name + " " + p.team.parent!.parent!.name;
}

console.log(chain() + "|" + twoLevels() + "|" + mutual() + "|" + arrayField() + "|" + mappedOfMapped());
