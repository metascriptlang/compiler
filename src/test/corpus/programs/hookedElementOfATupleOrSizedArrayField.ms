// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @xfail(raiser): a whole-struct move of a tuple or sized-array field holding a user-onMove element stops on the Raiser (inbox 2026-12-15-raiser-a-whole-struct-move-of-a-tuple-or-sized-array-field-holding-a-user-onmove-element-fails-with-a-nil-address)
// @stdout: tuple c=1 a=1 copies=1
// @stdout: sized c=2 a=2 copies=2
// @stdout: deep c=5 a=5 copies=1
// @stdout: moved n=7 moves=1
// @stdout: destroys=9
struct K { id: int32; }
struct T2 { pair: [K, int32]; }
struct A2 { ks: K[2]; }
struct N3 { deep: [[K, int32], int32]; }
let copies = 0;
let moves = 0;
let destroys = 0;
function onCopy(this ref dest: K, src: K): void { copies += 1; dest.id = src.id; }
function onMove(this ref dest: K, src: K): void { moves += 1; dest.id = src.id; }
function onDestroy(this k: K): void { if (k.id != 0) destroys += 1; }
function work(): void {
	let a: T2 = { pair: [{ id: 1 }, 0] };
	let c: T2 = { pair: [{ id: 0 }, 0] };
	c = a;
	console.log(`tuple c=${c.pair[0].id} a=${a.pair[0].id} copies=${copies}`);
	copies = 0;
	let a2: A2 = { ks: [{ id: 1 }, { id: 2 }] };
	let c2: A2 = { ks: [{ id: 0 }, { id: 0 }] };
	c2 = a2;
	console.log(`sized c=${c2.ks[1].id} a=${a2.ks[1].id} copies=${copies}`);
	copies = 0;
	let a3: N3 = { deep: [[{ id: 5 }, 0], 0] };
	let c3: N3 = { deep: [[{ id: 0 }, 0], 0] };
	c3 = a3;
	console.log(`deep c=${c3.deep[0][0].id} a=${a3.deep[0][0].id} copies=${copies}`);
	let m: T2 = { pair: [{ id: 7 }, 0] };
	let n: T2 = { pair: [{ id: 0 }, 0] };
	n = move m;
	console.log(`moved n=${n.pair[0].id} moves=${moves}`);
}
work();
console.log(`destroys=${destroys}`);
