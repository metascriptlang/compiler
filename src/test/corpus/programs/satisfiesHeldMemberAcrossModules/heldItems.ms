export type Item = { id: string | number; label: string | null };
export const shared = { id: 7, label: "x" } satisfies Item;
export function make() {
	return { id: 5, label: "m" } satisfies Item;
}
