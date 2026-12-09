// @stdout: nums 0|
// @stdout: names 0|
// @stdout: points 0|
// @stdout: refilled 1|9
// @stdout: zipped 1:10,2:20,3:30
// Emptying an array through its length in a generic routine resizes it whatever the element type and
// whatever order the std modules were loaded in.
class Point {
	constructor(public x: int32) {}
}

function empty<T>(items: T[]): T[] {
	items.length = 0;
	return items;
}

function show<T>(items: T[], text: (x: T) => string): string {
	return items.length + "|" + items.map(text).join(",");
}

console.log("nums " + show<number>(empty<number>([1, 2, 3]), (x: number) => String(x)));
console.log("names " + show<string>(empty<string>(["a", "b"]), (x: string) => x));
console.log("points " + show<Point>(empty<Point>([new Point(1), new Point(2)]), (p: Point) => String(p.x)));
const again = empty<number>([4, 5]);
again.push(9);
console.log("refilled " + show<number>(again, (x: number) => String(x)));
const pairs: string[] = [];
for (const [a, b] of Iterator.zip([[1, 2, 3].values(), [10, 20, 30].values()])) pairs.push(a + ":" + b);
console.log("zipped " + pairs.join(","));
