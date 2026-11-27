// @stdout: 3 6
// @stdout: m=10
// @stdout: first second
// @stdout: m=25 second other
// @stdout: n=5 x other
// @stdout: 1.5 2.5
// @stdout: negative step: -1 25
// @exit: 0
// note: an @inline instance method, getter and setter are copied into every module that calls them
// (C), on a generic class once per instance with a managed and a plain type argument, and a method
// marked @noinline stays one routine. The copy keeps call semantics: a raise inside it leaves the
// object as it was. Same output on every lane.
import { Meter, Slot } from "./lib";
import { fromOther } from "./other";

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
