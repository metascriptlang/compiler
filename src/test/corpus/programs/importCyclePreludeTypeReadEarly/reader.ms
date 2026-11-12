import { Roster, tally } from "./roster";

export function firstName(r: Roster): string {
	const name = r.names.get("first");
	return name ?? "none";
}

export function lastName(r: Roster): string {
	const name = r.names.get("last");
	return name ?? "none";
}

export function count(): number {
	const n = tally().get("n");
	return n ?? 0;
}
