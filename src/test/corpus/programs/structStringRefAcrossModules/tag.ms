export struct Tag { name: string; n: int64; }

export function grow(ref t: Tag, by: int64): void {
	t.n += by;
	t.name = t.name + t.name;
}

export function fill(out t: Tag, n: int64): void {
	t = { name: "fill".repeat(2), n };
}

export function describe(ref t: Tag): string {
	return `${t.name}:${t.n}`;
}
