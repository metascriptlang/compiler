// @skip-js: `extern function` binds a C symbol; the JS backend has no C linkage
// @stdout: Ada!|3:4|Ada!|7
// @exit: 0
// note: an exported function takes and returns a string and a struct; the call through its extern declaration carries both. The definitions come first because the C backend declares an extern with no header only through the definition's own prototype.

struct Point {
	x: int32;
	y: int32;
}

@exportName("exportStructGreet")
function greet(name: string): string {
	return name + "!";
}

@exportName("exportStructShift")
function shift(p: Point, by: int32): Point {
	return { x: p.x + by, y: p.y + by };
}

extern function exportStructGreet(name: string): string;
extern function exportStructShift(p: Point, by: int32): Point;

function main(): void {
	const shifted = exportStructShift({ x: 1, y: 2 }, 2);
	const greeting = exportStructGreet("Ada");
	console.log(`${greeting}|${shifted.x}:${shifted.y}|${greeting}|${shifted.x + shifted.y}`);
}
main();
