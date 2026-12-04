// A mapped type over a type parameter intersected with an object type merges into one object once
// the parameter is known: the mark is a real field, built, read and passed with the mapped fields. A
// conditional tests the mark with `infer X | null`, so an entity maps to its Id, a plain object maps
// field by field, `string | null` stays itself and a nested entity field becomes an Id. A mapped
// type whose keys are `keyof T | "mark"` has T's keys and the literal one.
// @stdout: plan 7 unmarked
// @stdout: ship plan m1
// @stdout: c8 y z r m2
// @stdout: keyed plan unmarked
// @exit: 0

struct Id<T> { key: string; }
struct Member { id: uint32; name: string; }
struct Card { id: uint32; title: string; owner: Id<Member> | null; }

type Marked<T> = { readonly [K in keyof T]: T[K] } & { readonly mark: T | null };
type Pulled<U> = U extends { readonly mark: infer X | null } ? Id<X> : { [K in keyof U]: Pulled<U[K]> };
type Keyed<T> = { readonly [K in keyof T | "mark"]: K extends keyof T ? T[K] : T | null };
type Row = { title: string; owner: Marked<Member> };

function titleOf(c: Marked<Card>): string { return c.title; }
function pulled<U>(u: U, made: Pulled<U>): Pulled<U> { return made; }

const card: Marked<Card> = { id: 7, title: "plan", owner: null, mark: null };
console.log(titleOf(card) + " " + card.id + " " + (card.mark === null ? "unmarked" : "marked"));

const back: Card = { id: 7, title: "plan", owner: null };
const marked: Marked<Card> = { id: 8, title: "ship", owner: { key: "m1" }, mark: back };
console.log(titleOf(marked) + " " + marked.mark!.title + " " + marked.owner!.key);

const id: Id<Card> = pulled(marked, { key: "c8" });
const plain = pulled({ title: "x" }, { title: "y" });
const plainTitle: string = plain.title;
const text: string | null = pulled<string | null>(null, "z");
const row: Row = { title: "r", owner: { id: 1, name: "ann", mark: null } };
const flat = pulled(row, { title: "r", owner: { key: "m2" } });
const flatOwner: Id<Member> = flat.owner;
console.log(id.key + " " + plainTitle + " " + (text ?? "null") + " " + flat.title + " " + flatOwner.key);

const keyed: Keyed<Card> = { id: 9, title: "plan", owner: null, mark: null };
console.log("keyed " + keyed.title + " " + (keyed.mark === null ? "unmarked" : "marked"));
