// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors and no object cells
// note: a class cell keeps each field at the C backend's offset and width, so int8, int16, int32, bool, float32, float64, int64 and ref fields, an inherited class and a cycle through a ref field read, write and destroy as C does.
// @stdout: read: -5 -300 -70000 true 1.5 -2.25 1099511627776 w true
// @stdout: write: 127 32767 2147483647 false 0.25 1e+100 -9007199254740993 wide true
// @stdout: step: 126 32766
// @stdout: copy: 126 32766 2147483647 false 0.25 1e+100 -9007199254740993 copy true | 126 32766 2147483647 false 0.25 1e+100 -9007199254740993 wide true
// @stdout: derived: -128 -300 -70000 true 1.5 -2.25 1099511627776 w true 31000 255
// @stdout: derivedStep: 30000
// @stdout: destroyed: [-128 -300 -70000 true 1.5 -2.25 1099511627776 w true][126 32766 2147483647 false 0.25 1e+100 -9007199254740993 copy true][126 32766 2147483647 false 0.25 1e+100 -9007199254740993 wide true]
// @stdout: cycle: 2 3
import { collectCycles } from "std/runtime";

class Wide {
	a: int8 = -5;
	b: int16 = -300;
	c: int32 = -70000;
	flag: boolean = true;
	f: float32 = 1.5;
	d: number = -2.25;
	n: int64 = 1099511627776;
	next: Wide | null = null;
	tag: string = "w";
}

class Wider extends Wide {
	extra: int16 = 31000;
	small: uint8 = 250;
}

let log = "";
let destroyed = 0;
let destroyedN: int64 = 0;

function show(w: Wide): string {
	return `${w.a} ${w.b} ${w.c} ${w.flag} ${w.f} ${w.d} ${w.n} ${w.tag} ${w.next == null}`;
}

function onDestroy(this w: Wide): void {
	log += `[${show(w)}]`;
	destroyed++;
	destroyedN += w.n;
}

function clone(w: Wide): Wide {
	const c = new Wide();
	c.a = w.a; c.b = w.b; c.c = w.c; c.flag = w.flag; c.f = w.f; c.d = w.d; c.n = w.n; c.tag = w.tag;
	return c;
}

function run(): void {
	const w = new Wide();
	console.log("read: " + show(w));
	w.a = 127; w.b = 32767; w.c = 2147483647; w.flag = false; w.f = 0.25; w.d = 1e100; w.n = -9007199254740993; w.tag = "wide";
	console.log("write: " + show(w));
	w.a = w.a - 1;
	w.b = w.b - 1;
	console.log("step: " + w.a + " " + w.b);
	const c = clone(w);
	c.tag = "copy";
	console.log("copy: " + show(c) + " | " + show(w));
	const d = new Wider();
	d.a = -128;
	d.small = 255;
	console.log("derived: " + show(d) + " " + d.extra + " " + d.small);
	d.extra = d.extra - 1000;
	console.log("derivedStep: " + d.extra);
}

run();
console.log("destroyed: " + log);
log = "";
destroyed = 0;
destroyedN = 0;

function ring(): void {
	const x = new Wide();
	const y = new Wide();
	x.tag = "x"; y.tag = "y"; x.n = 1; y.n = 2;
	x.next = y;
	y.next = x;
}
ring();
collectCycles();
console.log("cycle: " + destroyed + " " + destroyedN);
