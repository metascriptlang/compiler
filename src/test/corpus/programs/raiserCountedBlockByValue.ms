// @stdout: 707
// @stdout: 8
// @stdout: 42
// @stdout: 4104
// @stdout: 14
// @stdout: 44
// @stdout: 9034
// @stdout: 19
// @stdout: 454
// @stdout: 0,1,caught boomIn 599caught boomIn 599
// @stdout: boomArg 2 4
// @stdout: 443
// @stdout: 54
// note: a local value struct holding a string stays a frame block when it crosses a call by value: passed with the caller's copy kept, passed at its last use, taken by a sink parameter, returned from a local or a parameter, received into a local and replaced in a loop, passed through a recursive and a generic function, and left on a raise in the callee or in a later argument; a use inside a closure keeps its cell. The strings are built at run time, and the program-end audit and the SAN ledger see nothing live.

struct Tag { name: string; n: int64 }
struct Two { a: string; k: int64; b: string }
const names: string[] = ["ab", "cd"];

function weigh(t: Tag): int64 {
	return t.name.length + t.n;
}

function eat(sink t: Tag): int64 {
	return t.name.length * 10 + t.n;
}

function make(i: int64): Tag {
	const t: Tag = { name: names[i & 1] + "m" + i, n: i };
	return t;
}

function same(t: Tag): Tag {
	return t;
}

function sameSunk(sink t: Tag): Tag {
	return t;
}

function weighTwo(w: Two): int64 {
	return w.a.length * 100 + 10 * w.k + w.b.length;
}

function makeTwo(i: int64): Two {
	const w: Two = { a: "a" + names[i & 1] + i, k: i, b: "b" + i };
	return w;
}

function depth(t: Tag, k: int64): int64 {
	if (k == 0) return t.name.length + t.n;
	return depth(t, k - 1) + 1;
}

function grow(t: Tag, k: int64): Tag {
	if (k == 0) return t;
	const u: Tag = { name: names[k & 1] + t.name.length, n: 1 + t.n };
	return grow(u, k - 1);
}

function ident<T>(x: T): T {
	return x;
}

function boomIn(t: Tag): int64 {
	if (1 < t.n) throw new Error("boomIn " + t.name.length + t.name.charCodeAt(0));
	return t.n;
}

function boomArg(k: int64): int64 {
	throw new Error("boomArg " + k);
}

function pair(t: Tag, k: int64): int64 {
	return k + t.n;
}

function copyKept(): int64 {
	const t: Tag = { name: names[1] + "c" + 7, n: 3 };
	const w = weigh(t);
	return w * 100 + t.name.length + t.n;
}

function lastUse(): int64 {
	const t: Tag = { name: names[0] + "l" + 8, n: 4 };
	return weigh(t);
}

function sinkMove(): int64 {
	const t: Tag = { name: names[1] + "s" + 5, n: 2 };
	return eat(t);
}

function sinkCopy(): int64 {
	const t: Tag = { name: names[0] + "k" + 6, n: 1 };
	const r = eat(t);
	return r * 100 + t.name.length;
}

function returnedParam(): int64 {
	const t: Tag = { name: names[1] + "p" + 9, n: 5 };
	const u = same(t);
	const v = sameSunk(t);
	return u.name.length + v.n + t.n;
}

function replacedInLoop(): int64 {
	let r: Tag = make(0);
	let s: int64 = 0;
	for (let i: int64 = 1; i < 6; i = i + 1) {
		r = make(i);
		s = s + r.name.length + r.n;
		if (i == 4) continue;
		s = s + 1;
	}
	return s + r.n;
}

function recursion(): int64 {
	const t: Tag = { name: names[0] + "r" + 3, n: 1 };
	const g = grow(t, 3);
	return depth(t, 4) * 1000 + g.name.length * 10 + g.n;
}

function generic(): int64 {
	const t: Tag = { name: names[1] + "g" + 2, n: 6 };
	const u = ident<Tag>(t);
	const w: Two = { a: "ga" + names[0], k: 1, b: "gb" + names[1] };
	const x = ident<Two>(w);
	return u.name.length + u.n + x.a.length + x.b.length + x.k;
}

function twoStrings(): int64 {
	const w = makeTwo(5);
	const z = weighTwo(w);
	return z + makeTwo(6).b.length;
}

function raiseInCallee(): string {
	const t: Tag = { name: names[1] + "e" + 1, n: 0 };
	let seen = "";
	for (let i: int64 = 0; i < 4; i = i + 1) {
		const u: Tag = { name: t.name + i, n: i };
		try {
			seen = seen + boomIn(u) + ",";
		} catch (e) {
			seen = seen + "caught " + (e as Error).message;
		}
	}
	return seen;
}

function raiseInArgument(): string {
	const t: Tag = { name: names[0] + "a" + 4, n: 2 };
	try {
		return "no " + pair(t, boomArg(t.n));
	} catch (e) {
		return (e as Error).message + " " + t.name.length;
	}
}

function discarded(): int64 {
	make(5);
	make(6).name.length;
	return weigh(make(7)) + weighTwo(makeTwo(3));
}

function captured(): int64 {
	const t: Tag = { name: names[1] + "z" + 1, n: 2 };
	const f = (): int64 => t.name.length + t.n;
	return weigh(t) + f() + eat(t);
}

console.log(copyKept());
console.log(lastUse());
console.log(sinkMove());
console.log(sinkCopy());
console.log(returnedParam());
console.log(replacedInLoop());
console.log(recursion());
console.log(generic());
console.log(twoStrings());
console.log(raiseInCallee());
console.log(raiseInArgument());
console.log(discarded());
console.log(captured());
