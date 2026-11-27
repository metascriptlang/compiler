import { tally, doubled, mark, setTally, setMark } from "./state";

export function tallyAdd(by: int32): void {
	setTally(tally + by);
}

export function tallyRead(): int32 {
	return tally;
}

export function doubledRead(): int32 {
	return doubled;
}

export function markSet(n: int32): void {
	setMark(n);
}

export function markRead(): int32 {
	return mark;
}
