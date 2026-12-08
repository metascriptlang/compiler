import { thrice } from "./deep";

export function twice(n: int32): int32 { return n * 2; }

export function sixfold(n: int32): int32 { return thrice(twice(n)); }

export class Tag {
	label: string = "tag";
}
