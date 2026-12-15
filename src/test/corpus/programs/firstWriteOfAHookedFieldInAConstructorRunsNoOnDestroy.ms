// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: ctor built: moved=0 dies=0 id=3
// @stdout: ctor left: moved=0 dies=1
struct R { id: int32; }
let moved: int32 = 0;
let dies: int32 = 0;
function onDestroy(this ref r: R): void { dies += 1; }
function onCopy(this ref dest: R, src: R): void { dest.id = src.id; }
function onMoved(this ref r: R): void { moved += 1; r.id = 0; }
function mk(id: int32): R { return { id: id }; }
class Box {
	r: R;
	constructor(id: int32) { this.r = mk(id); }
}
function build(): void {
	const b = new Box(3);
	console.log(`ctor built: moved=${moved} dies=${dies} id=${b.r.id}`);
}
build();
console.log(`ctor left: moved=${moved} dies=${dies}`);
