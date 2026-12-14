// @stdout: 3
// @stdout: 3
// @stdout: 1
// @stdout: 2
// @stdout: 4 c
// @stdout: 3 b
// @stdout: 2
// @stdout: 2
// @stdout: 3
// A generic rest parameter infers its type argument from the rest arguments, and from a spread array.
class Bag {}
type Pt = { x: int32; y: int32 };
function many<T>(...items: T[]): int32 {
	return items.length as int32;
}
function headAndRest<T>(first: T, ...items: T[]): int32 {
	return items.length as int32;
}
function lastOf<T>(...items: T[]): T {
	return items[items.length - 1];
}
function countOf<T>(...items: T[]): int32 {
	return items.length as int32;
}
function of<T>(this typeof Bag, ...items: T[]): int32 {
	return items.length as int32;
}
console.log(many<int32>(1, 2, 3));
console.log(many(1, 2, 3));
console.log(headAndRest("a", "b"));
const arr: int32[] = [4, 5];
console.log(many(...arr));
console.log(`${many("a", "b", "c", "d")} ${lastOf("a", "b", "c")}`);
console.log(`${many(1, 2, 3)} ${lastOf("a", "b")}`);
const pts: Pt[] = [{ x: 1, y: 2 }, { x: 3, y: 4 }];
console.log(countOf(...pts));
console.log(countOf({ x: 1, y: 2 } as Pt, { x: 3, y: 4 } as Pt));
console.log(Bag.of(7, 8, 9));
