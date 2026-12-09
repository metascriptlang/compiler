// Parity program — JSON.parse<T> decodes a top-level array, string, number, boolean or enum as
// TypeScript's JSON.parse returns it, and a wrong top-level kind or element is an error that
// names it. Before the fix every non-object top level compiled and then always failed with
// "expected object at top level, got array".
// Axes: int32[], an array of structs, an array of arrays, string, number, int64, boolean,
// string[], an enum and an array of enums; a wrong top-level kind for an array, a string and
// a struct, a wrong element, a struct element missing a field, a sized int out of range, a
// name the enum does not declare.
//
// @stdout: ints ok 2 1 2
// @stdout: points ok 2 3 4
// @stdout: grid ok 3 1 2 0
// @stdout: text ok hi
// @stdout: num ok 1.5
// @stdout: big ok 42
// @stdout: flag ok true
// @stdout: names ok a,b
// @stdout: color ok true
// @stdout: colors ok 2 true
// @stdout: [{"x":1,"y":2},{"x":3,"y":4}]
// @stdout: notArray err expected array at top level, got object
// @stdout: badElement err field '[1]': expected int, got string
// @stdout: badPoint err field '[0].y': expected int, got null
// @stdout: notString err expected string at top level, got int
// @stdout: tooWide err expected int8 at top level, got 300
// @stdout: notObject err expected object at top level, got array
// @stdout: notColor err top level: 'Blue' is not a member of Color
// @exit: 0
enum Color {
	Red,
	Green,
}

struct Point {
	x: int32;
	y: int32;
}

const ints = JSON.parse<int32[]>("[1,2]");
console.log(ints.ok ? `ints ok ${ints.value.length} ${ints.value[0]} ${ints.value[1]}` : `ints err ${ints.error}`);

const points = JSON.parse<Point[]>(`[{"x":1,"y":2},{"x":3,"y":4}]`);
console.log(points.ok ? `points ok ${points.value.length} ${points.value[1].x} ${points.value[1].y}` : `points err ${points.error}`);

const grid = JSON.parse<int32[][]>("[[1],[2,3],[]]");
console.log(grid.ok ? `grid ok ${grid.value.length} ${grid.value[0][0]} ${grid.value[1].length} ${grid.value[2].length}` : `grid err ${grid.error}`);

const text = JSON.parse<string>(`"hi"`);
console.log(text.ok ? `text ok ${text.value}` : `text err ${text.error}`);

const num = JSON.parse<number>("1.5");
console.log(num.ok ? `num ok ${num.value}` : `num err ${num.error}`);

const big = JSON.parse<int64>("42");
console.log(big.ok ? `big ok ${big.value}` : `big err ${big.error}`);

const flag = JSON.parse<boolean>("true");
console.log(flag.ok ? `flag ok ${flag.value}` : `flag err ${flag.error}`);

const names = JSON.parse<string[]>(`["a","b"]`);
console.log(names.ok ? `names ok ${names.value.join(",")}` : `names err ${names.error}`);

const color = JSON.parse<Color>(`"Green"`);
console.log(color.ok ? `color ok ${color.value == Color.Green}` : `color err ${color.error}`);

const colors = JSON.parse<Color[]>(`["Red","Green"]`);
console.log(colors.ok ? `colors ok ${colors.value.length} ${colors.value[1] == Color.Green}` : `colors err ${colors.error}`);

if (points.ok) console.log(JSON.stringify(points.value));

const notArray = JSON.parse<int32[]>(`{"a":1}`);
console.log(notArray.ok ? "notArray ok — WRONG" : `notArray err ${notArray.error}`);

const badElement = JSON.parse<int32[]>(`[1,"x"]`);
console.log(badElement.ok ? "badElement ok — WRONG" : `badElement err ${badElement.error}`);

const badPoint = JSON.parse<Point[]>(`[{"x":1}]`);
console.log(badPoint.ok ? "badPoint ok — WRONG" : `badPoint err ${badPoint.error}`);

const notString = JSON.parse<string>("1");
console.log(notString.ok ? "notString ok — WRONG" : `notString err ${notString.error}`);

const tooWide = JSON.parse<int8>("300");
console.log(tooWide.ok ? "tooWide ok — WRONG" : `tooWide err ${tooWide.error}`);

const notObject = JSON.parse<Point>("[1,2]");
console.log(notObject.ok ? "notObject ok — WRONG" : `notObject err ${notObject.error}`);

const notColor = JSON.parse<Color>(`"Blue"`);
console.log(notColor.ok ? "notColor ok — WRONG" : `notColor err ${notColor.error}`);
