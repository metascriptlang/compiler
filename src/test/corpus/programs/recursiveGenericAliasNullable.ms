// A mapped type whose conditional branch names its own instance through `| null` while that instance is
// still being built (`Entity<T>` over `Id<T>` fields, the Wings query row): the nullable field is a pointer
// or null on every level, so `!` reads through it, the false branch keeps the field, and Entity<Team>,
// Entity<Member> and Entity<Card> each instantiate it.
// @stdout: eng org root|ann eng org|-|ann eng|0 0
// @exit: 0

class Id<T> {
	key: Vec<uint8>;
	constructor(key: Vec<uint8>) { this.key = key; }
}
struct Team { name: string; parent: Id<Team> | null; }
struct Member { name: string; team: Id<Team>; }
struct Card { title: string; owner: Id<Member> | null; }
type Entity<T> = { readonly [K in keyof T]: T[K] extends Id<infer X> ? Entity<X> : T[K] extends Id<infer Y> | null ? Entity<Y> | null : T[K] };

function pick<R>(rows: Vec<R>, f: (row: Entity<R>) => string): number { return rows.length; }

const root: Entity<Team> = { name: "root", parent: null };
const org: Entity<Team> = { name: "org", parent: root };
const eng: Entity<Team> = { name: "eng", parent: org };
const ann: Entity<Member> = { name: "ann", team: eng };
const card: Entity<Card> = { title: "c", owner: ann };
const orphan: Entity<Card> = { title: "o", owner: null };

const teamLine = (t: Entity<Team>): string => t.name + " " + t.parent!.name + " " + t.parent!.parent!.name;
const memberLine = (m: Entity<Member>): string => m.name + " " + m.team.name + " " + m.team.parent!.name;
const ownerLine = (c: Entity<Card>): string => c.owner == null ? "-" : c.owner!.name + " " + c.owner!.team.name;
const members: Vec<Member> = [];
const cards: Vec<Card> = [];
const picked = pick(members, m => m.team.parent!.parent!.name).toString() + " " + pick(cards, c => c.owner!.team.parent!.name).toString();
console.log(teamLine(eng) + "|" + memberLine(ann) + "|" + ownerLine(orphan) + "|" + ownerLine(card) + "|" + picked);
