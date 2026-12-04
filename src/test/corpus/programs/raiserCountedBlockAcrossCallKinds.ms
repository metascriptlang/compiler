// @stdout: 16 16 17
// @stdout: 5 6
// @stdout: 26 4
// @stdout: 7 9
// @stdout: finally 1
// @stdout: 5
// @stdout: finally 2
// @stdout: caught two abm2
// @stdout: finally 3
// @stdout: 7
// @stdout: 4
// @stdout: caught half cdm1abm2
// @stdout: 7
// @stdout: 9 109
// @stdout: 46 9
// @stdout: -1 26
// @stdout: 12 31 22
// @stdout: 10 20 5,6,7
// @stdout: 41 13
// @stdout: done
// note: a struct of a string and a number crosses every kind of call by value with the same result: a conditional and an early return, a reassigned parameter, try and finally, a raise between two built values, mutual recursion, a default and a nullable parameter, a method, a function value, an arrow, a callback of map, and an async function across its awaits. Same output on every lane.

struct Tag { name: string; n: int64 }
const names: string[] = ["ab", "cd"];

function mk(i: int64): Tag {
	const t: Tag = { name: names[i & 1] + "m" + i, n: i };
	return t;
}

function weigh(t: Tag): int64 {
	return t.name.length + t.n;
}

function same(t: Tag): Tag {
	return t;
}

function pick(c: boolean, a: Tag, b: Tag): Tag {
	if (c) return a;
	return b;
}

function firstBig(limit: int64): Tag {
	for (let i: int64 = 0; i < 10; i += 1) {
		const t = mk(i * 7);
		if (weigh(t) > limit) return t;
	}
	return mk(0);
}

function reassign(t: Tag, k: int64): int64 {
	if (k > 1) t = mk(k);
	return weigh(t);
}

function tryIt(i: int64): Tag {
	const t = mk(i);
	try {
		if (i == 2) throw new Error("two " + t.name);
		return t;
	} finally {
		console.log("finally", i);
	}
}

function halfBuilt(i: int64): Tag {
	const a = mk(i);
	const b = mk(i + 1);
	if (i == 1) throw new Error("half " + a.name + b.name);
	return pick(i == 0, a, b);
}

function even(t: Tag, k: int64): int64 {
	if (k == 0) return weigh(t);
	return odd(t, k - 1);
}

function odd(t: Tag, k: int64): int64 {
	if (k == 0) return weigh(t) + 100;
	return even(t, k - 1);
}

function withDefault(k: int64, t: Tag = mk(40)): int64 {
	return weigh(t) + k;
}

function maybe(t: Tag | null): int64 {
	if (t == null) return -1;
	return weigh(t);
}

class Holder {
	seen: int64 = 0;
	take(t: Tag): int64 {
		this.seen += t.n;
		return weigh(t) + this.seen;
	}
	give(i: int64): Tag {
		return mk(i + this.seen);
	}
}

async function later(t: Tag): Promise<int64> {
	const before = weigh(t);
	await Promise.resolve(0);
	const u = mk(before);
	await Promise.resolve(0);
	return before + weigh(t) + weigh(u);
}

async function laterTag(i: int64): Promise<Tag> {
	const t = mk(i);
	await Promise.resolve(0);
	return t;
}

const top = mk(11);
console.log(weigh(top), weigh(same(top)), weigh(same(mk(12))));
mk(13);
same(mk(14));
console.log(weigh(pick(true, mk(1), mk(2))), weigh(pick(false, mk(1), mk(2))));
console.log(weigh(firstBig(20)), weigh(firstBig(1000)));
console.log(reassign(mk(3), 0), reassign(mk(3), 5));
for (let i: int64 = 1; i < 4; i += 1) {
	try { console.log(weigh(tryIt(i))); } catch (e) { console.log("caught", (e as Error).message); }
}
for (let i: int64 = 0; i < 3; i += 1) {
	try { console.log(weigh(halfBuilt(i))); } catch (e) { console.log("caught", (e as Error).message); }
}
console.log(even(mk(5), 6), even(mk(5), 7));
console.log(withDefault(1), withDefault(2, mk(3)));
console.log(maybe(null), maybe(mk(21)));
const h = new Holder();
console.log(h.take(mk(4)), h.take(top), weigh(h.give(2)));
const fn: (t: Tag) => int64 = weigh;
const arrow = (t: Tag): int64 => weigh(t) * 2;
console.log(fn(mk(6)), arrow(mk(6)), [mk(1), mk(2), mk(3)].map((t: Tag): int64 => weigh(t)).join(","));
console.log(await later(mk(8)), weigh(await laterTag(9)));
console.log("done");
