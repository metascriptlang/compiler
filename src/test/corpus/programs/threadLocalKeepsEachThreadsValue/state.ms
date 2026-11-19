export struct Seen { last: int32; writes: int32; }

@threadLocal export let current: int32;
@threadLocal let seen: Seen;

export function mark(id: int32): void {
	current = id;
	seen.last = id;
	seen.writes += 1;
}

export function marked(id: int32): boolean {
	return seen.last == id && seen.writes > 0;
}

export function writes(): int32 {
	return seen.writes;
}
