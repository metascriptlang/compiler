export function ranked<T>(items: T[], score: (item: T) => number): T[] {
	items.sort((a: T, b: T): number => score(a) - score(b));
	return items;
}
