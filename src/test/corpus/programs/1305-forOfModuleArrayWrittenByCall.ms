// @stdout: for-of-module-array sum=2:13 direct=28:cfg: call=28:cfg: virtual=28:cfg: closure=28:cfg: holder=28:cfg: replace=28:cfg: rows=2:60
let out = "for-of-module-array";
function report(name: string, text: string): void { out += ` ${name}=${text.length}:${text.substring(0, 4)}`; }
function fresh(): string { return `cfg:${"x".repeat(24)}`; }

class Box { v: string; constructor(v: string) { this.v = v; } }
function churn(): void {
	const spare: Box[] = [];
	for (let i = 0; i < 8; i += 1) spare.push(new Box(fresh()));
}

const boxes: Box[] = [];
function load(): void {
	while (boxes.length > 0) boxes.pop();
	boxes.push(new Box(fresh()));
}
function dropLast(): void { boxes.pop(); }

class Dropper { drop(): void {} }
class BoxDropper extends Dropper { drop(): void { boxes.pop(); } }

class Holder { list: Box[]; constructor() { this.list = boxes; } }
function makeHolder(): Holder { return new Holder(); }

let swapped: Box[] = [];
const grid: int32[][] = [];

class Shape { area(): float64 { return 0.0; } }
class Circle extends Shape {
	r: float64;
	constructor(r: float64) { super(); this.r = r; }
	area(): float64 { return this.r * this.r * 3.0; }
}
class Rect extends Shape {
	w: float64;
	h: float64;
	constructor(w: float64, h: float64) { super(); this.w = w; this.h = h; }
	area(): float64 { return this.w * this.h; }
}
class Sq extends Rect {
	constructor(s: float64) { super(s, s); }
	area(): float64 { return this.w * this.w; }
}
const shapes: Shape[] = [new Circle(1.0), new Rect(2.0, 3.0), new Sq(2.0)];
function total(): float64 {
	let a = 0.0;
	for (const s of shapes) a = a + s.area();
	return a;
}

function direct(): void {
	load();
	for (const b of boxes) { boxes.pop(); churn(); report("direct", b.v); break; }
}
function viaCall(): void {
	load();
	for (const b of boxes) { dropLast(); churn(); report("call", b.v); break; }
}
function viaVirtual(): void {
	load();
	const d: Dropper = new BoxDropper();
	for (const b of boxes) { d.drop(); churn(); report("virtual", b.v); break; }
}
function viaClosure(): void {
	load();
	const drop = (): void => { boxes.pop(); };
	for (const b of boxes) { drop(); churn(); report("closure", b.v); break; }
}
function viaHolder(): void {
	load();
	for (const b of boxes) { const h = makeHolder(); h.list.pop(); churn(); report("holder", b.v); break; }
}
function viaReplace(): void {
	swapped = [new Box(fresh())];
	for (const b of swapped) { swapped = []; churn(); report("replace", b.v); break; }
}

function viaRows(): void {
	grid.push([10, 20, 30]);
	for (const row of grid) {
		grid.pop();
		const spare: int32[][] = [];
		for (let i = 0; i < 8; i += 1) spare.push([7, 7, 7]);
		report("rows", String(row[0] + row[1] + row[2]));
		break;
	}
}

function main(): void {
	report("sum", String(Math.round(total())));
	direct();
	viaCall();
	viaVirtual();
	viaClosure();
	viaHolder();
	viaReplace();
	viaRows();
	console.log(out);
}
main();
