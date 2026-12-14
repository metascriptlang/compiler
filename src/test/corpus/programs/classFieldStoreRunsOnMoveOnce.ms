// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: constructed moves=0
// @stdout: field b=1 moves=1
// @stdout: field call b=2 moves=2
// @stdout: elem xs=3 moves=3
// note: building a class whose field holds a struct with an onMove runs no hook, and each later store into a field or an element runs it once
struct K { id: int32; }
class Box { k: K = { id: 0 }; }
let moves: int32 = 0;
function onMove(this ref dest: K, src: K): void { moves += 1; dest.id = src.id; }
function mkK(id: int32): K { return { id: id }; }
function work(): void {
	const b = new Box();
	console.log(`constructed moves=${moves}`);
	let a = mkK(1);
	b.k = move a;
	console.log(`field b=${b.k.id} moves=${moves}`);
	b.k = mkK(2);
	console.log(`field call b=${b.k.id} moves=${moves}`);
	const xs: K[] = [mkK(0)];
	let a2 = mkK(3);
	xs[0] = move a2;
	console.log(`elem xs=${xs[0].id} moves=${moves}`);
}
work();
