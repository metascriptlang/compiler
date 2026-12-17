class Item { v: int32; constructor(v: int32) { this.v = v; } }
async function item(n: int32): Promise<Item | null> { await sleepAsync(1); return n > 0 ? new Item(n) : null; }

const called = await Promise.all([item(0), item(4)]);
console.log(`${called.length} ${called[0] == null} ${called[1]!.v}`);
const written: Promise<Item | null>[] = [Promise.resolve(null), item(5)];
const read = await Promise.all(written);
console.log(`${read.length} ${read[0] == null} ${read[1]!.v}`);

async function side(n: int32): Promise<"left" | "right"> { await sleepAsync(1); return n > 0 ? "left" : "right"; }
async function big(n: int32): Promise<bigint | null> { await sleepAsync(1); return n > 0 ? 70000000000000000000n : null; }

const sides = await Promise.all([side(0), side(1)]);
console.log(`${sides[0]} ${sides[1]}`);
const bigs = await Promise.all([big(1), big(0)]);
console.log(`${bigs[0]} ${bigs[1] == null}`);
const mixed = await Promise.all([side(1), big(1), item(6)]);
console.log(`${mixed[0]} ${mixed[1]} ${mixed[2]!.v}`);
