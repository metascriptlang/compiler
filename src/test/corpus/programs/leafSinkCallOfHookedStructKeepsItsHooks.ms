// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: copy and destroy: copy=1 dies=1
// @stdout: left: copy=0 dies=1
// note: a one-line call that takes a hooked struct as a sink parameter and returns one of its fields still copies its argument through onCopy and destroys the parameter through onDestroy, as on C.
struct R { id: int32; }
let copies: int32 = 0;
let dies: int32 = 0;
function onDestroy(this ref r: R): void { dies += 1; }
function onCopy(this ref dest: R, src: R): void { copies += 1; dest.id = src.id; }
function mk(id: int32): R { return { id: id }; }
function eat(sink r: R): int32 { return r.id; }
function stat(label: string): void {
	console.log(`${label}: copy=${copies} dies=${dies}`);
	copies = 0;
	dies = 0;
}
function run(): void {
	const e = mk(3);
	console.log(eat(e) + e.id);
	stat("copy and destroy");
}
run();
stat("left");
