import { Bag, Pair } from "./lib";

export function fromOther(): string {
	const filled = new Bag<int32>([4, 5, 6]);
	const empty = new Bag<int32>();
	const texts = new Bag<string>(["o"]);
	const pair = new Pair<int32>(8, 9);
	return `${filled.items.length} ${empty.items.length} ${texts.items.length} ${pair.items.length}`;
}
