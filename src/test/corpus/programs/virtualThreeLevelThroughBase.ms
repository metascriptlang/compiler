// @stdout: 3 | 6 | 4 | 0 | 26 | 9 | 3 6 4 0 3 6 4 0
// note: a method called through the base type in a loop runs the override of each object's own class over a three-level chain: a leaf that overrides, the base class itself, a middle class whose own subclass overrides again, and a class that does not override and so inherits its parent's override. Same output on every lane.
class Shape {
	area(): float64 { return 0.0; }
}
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
class Tile extends Sq {}
const shapes: Shape[] = [];
for (let i = 0; i < 4; i += 1) {
	const k = i % 4;
	if (k == 0) shapes.push(new Circle(1.0));
	else if (k == 1) shapes.push(new Rect(2.0, 3.0));
	else if (k == 2) shapes.push(new Sq(2.0));
	else shapes.push(new Shape());
}
let a = 0.0;
let line = "";
for (let rep = 0; rep < 2; rep += 1) {
	for (const s of shapes) { a = a + s.area(); line = line + s.area() + " "; }
}
const tile: Shape = new Tile(3.0);
console.log(shapes[0].area(), "|", shapes[1].area(), "|", shapes[2].area(), "|", shapes[3].area(), "|", a, "|", tile.area(), "|", line.trim());
