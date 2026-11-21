// @stdout: 1
// @stdout: empty
// @stdout: 7 s
// @stdout: 3 three
// @stdout: 2 x
// @stdout: 5 5
// @stdout: 2 1
// @stdout: 9 tag
// @stdout: 4 tag
// note: a generic written without its defaulted type arguments is the type written with them, for an interface, a class, a struct and a type alias, a default naming an earlier parameter included, so a value passes between the two spellings and reads its fields

interface Box<P, D = void> { p: P; }

function make(): Box<number, void> {
	return { p: 1 };
}

function take(b: Box<number>): number {
	return b.p;
}

console.log(take(make()).toString());

function makeMap(): Box<Map<string, string>, void> {
	return { p: new Map<string, string>() };
}

function emptyOf(b: Box<Map<string, string>>): string {
	return b.p.has("x") ? "has" : "empty";
}

console.log(emptyOf(makeMap()));

class Cell<T, Label = string> {
	value: T;
	label: Label;
	constructor(value: T, label: Label) {
		this.value = value;
		this.label = label;
	}
}

function cellText(c: Cell<int32, string>): string {
	return `${c.value} ${c.label}`;
}

const short: Cell<int32> = new Cell<int32>(7, "s");
console.log(cellText(short));

struct Pair<A, B = string> { a: A; b: B; }

function longPair(): Pair<int32, string> {
	return { a: 3, b: "three" };
}

function pairText(p: Pair<int32>): string {
	return `${p.a} ${p.b}`;
}

console.log(pairText(longPair()));

type Listed<T, U = T[]> = { head: T; rest: U; };

function listedLong(): Listed<string, string[]> {
	return { head: "x", rest: ["y", "z"] };
}

function listedText(l: Listed<string>): string {
	return `${l.rest.length} ${l.head}`;
}

console.log(listedText(listedLong()));

interface Same<T, U = T> { first: T; second: U; }

function sameSum(s: Same<int32, int32>): int32 {
	return s.first + s.second;
}

const twice: Same<int32> = { first: 2, second: 3 };
console.log(`${sameSum(twice)} ${twice.first + twice.second}`);

const mixed: Box<int32>[] = [];
const spelled: Box<int32, void> = { p: 2 };
mixed.push(spelled);
mixed.push({ p: 1 });
console.log(`${mixed[0].p} ${mixed[1].p}`);

class Tagged<T, Tag = string> {
	item: T;
	tag: Tag | null = null;
	constructor(item: T) {
		this.item = item;
	}
}

function taggedText(t: Tagged<int32, string>): string {
	return `${t.item} ${t.tag ?? "tag"}`;
}

console.log(taggedText(new Tagged(9)));

class Labelled extends Tagged<int32> {}

function labelledText(t: Tagged<int32, string>): string {
	return taggedText(t);
}

console.log(labelledText(new Labelled(4)));
