// @stdout: 2 0 2|3 0 1 2
import { Bag, Pair } from "./lib";
import { fromOther } from "./other";

const filled = new Bag<int32>([1, 2]);
const texts = new Bag<string>();
const pair = new Pair<int32>(1, 2);
console.log(`${filled.items.length} ${texts.items.length} ${pair.items.length}|${fromOther()}`);
