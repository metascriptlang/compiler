export struct Tag { name: string; n: int64 }
const names: string[] = ["ab", "cd"];

export function mk(i: int64): Tag {
	const t: Tag = { name: names[i & 1] + "m" + i, n: i };
	return t;
}

export function weigh(t: Tag): int64 {
	return t.name.length + t.n;
}

export function same(t: Tag): Tag {
	return t;
}

export function eat(sink t: Tag): int64 {
	return t.name.length * 10 + t.n;
}
