// @exit: 1
// @stdout: sub
// @stdout: Error: invalid object conversion: Sub is not Other
// @xfail(danger): --danger drops the forced conversion check, so the wrong downcast reads the other instance's memory instead of stopping
// note: a conversion down an extends chain to a class the value is not an instance of stops the program with the same error on C and on the Raiser, while the conversion to a class it is an instance of passes first.
class Base {
	tag(): string { return "base"; }
}
class Sub extends Base {
	tag(): string { return "sub"; }
}
class Other extends Base {
	tag(): string { return "other"; }
}
const x: Base = new Sub();
console.log((x as Sub).tag());
console.log((x as Other).tag());
