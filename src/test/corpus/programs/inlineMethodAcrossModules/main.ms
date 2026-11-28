// @stdout: 3 6
// @stdout: m=10
// @stdout: first second
// @stdout: m=25 second other
// @stdout: n=5 x other
// @stdout: 1.5 2.5
// @stdout: negative step: -1 25
// @stdout: other shape 4 square 5 tile 5
// @stdout: main shape 4 square 5 tile 5
// @stdout: direct square 5 tile 5
// @stdout: fill base 0,7,7,7,7 checked 0,17,17,17,17 direct 0,18,18,0,0 refused out of range: 0..9
// @exit: 0
// note: an @inline instance method, getter and setter are copied into every module that calls them
// (C), on a generic class once per instance with a managed and a plain type argument, and a method
// marked @noinline stays one routine. The copy keeps call semantics: a raise inside it leaves the
// object as it was. An overridden @inline method or getter is called through the calling module's
// dispatcher, which calls each override's copy; a super call reaches the parent's copy, and a direct
// call on the subclass copies its body. Same output on every lane.
import { Meter, Slot, Shape, Square, Tile, Bytes, CheckedBytes } from "./lib";
import { fromOther, describeShape, squareDirect, fillThroughBase } from "./other";

const m = new Meter("m");
console.log(m.add(3), m.doubled);
m.reading = 10;
console.log(m.describe());
const s = new Slot<string>("first");
console.log(s.swap("second"), s.value);
console.log(fromOther(m, s));
console.log(fromOther(new Meter("n"), new Slot<string>("x")));
const nums = new Slot<number>(1.5);
console.log(nums.swap(2.5), nums.value);
let caught = "";
try {
	m.add(-1);
} catch (e) {
	caught = e.message;
}
console.log(caught, m.count);
const shapes: Shape[] = [new Shape(), new Square(), new Tile()];
let viaOther = "other";
let viaMain = "main";
for (const sh of shapes) {
	viaOther = `${viaOther} ${describeShape(sh)}`;
	viaMain = `${viaMain} ${sh.name} ${sh.area()}`;
}
console.log(viaOther);
console.log(viaMain);
console.log(`direct ${squareDirect(new Square())} ${squareDirect(new Tile())}`);
const checked = new CheckedBytes();
let refused = "";
try {
	checked.fill(1, 0, 9);
} catch (e) {
	refused = e.message;
}
console.log(`fill base ${fillThroughBase(new Bytes(), 7)} checked ${fillThroughBase(new CheckedBytes(), 7)} direct ${checked.fill(8, 1, 3).data.join(",")} refused ${refused}`);
