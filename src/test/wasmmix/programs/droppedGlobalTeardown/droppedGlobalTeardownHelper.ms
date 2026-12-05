const table = new Map<string, int32>();

export function remember(key: string, value: int32): int32 {
	table.set(key, value);
	return table.size as int32;
}

export function factor(): int32 {
	return 2;
}
