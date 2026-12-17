class Small { v: int32; constructor(v: int32) { this.v = v; } }
class Large { v: float64; constructor(v: float64) { this.v = v; } }
async function small(): Promise<Small> { return new Small(7); }

function same<T extends readonly unknown[] | []>(values: T): T { return values; }
function size<T extends readonly unknown[]>(values: T): int32 { return values.length; }

const r = same([new Small(7), new Large(0.5), new Small(3)]);
const middle: Large = r[1];
console.log(`${r[0].v},${middle.v},${r.length}`);
const numbers = same([1, 2]);
console.log(numbers[0] + numbers[1]);
const pair: [Small, Large] = [new Small(1), new Large(2.5)];
console.log(same(pair)[1].v);
const promises: Promise<Small>[] = [small()];
console.log(`${size(promises)},${size(pair)},${size([1, 2, 3])}`);
