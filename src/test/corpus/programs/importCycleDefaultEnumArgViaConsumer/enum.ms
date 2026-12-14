import { px } from "./p";

export enum ReadNeed { Value, Items, Text, Slot }

export function served(d: number, need: ReadNeed = ReadNeed.Items): number {
	return match (need) { ReadNeed.Items => 2, ReadNeed.Text => 3, _ => d + px() };
}
