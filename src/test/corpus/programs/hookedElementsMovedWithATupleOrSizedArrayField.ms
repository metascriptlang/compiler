// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: tuple n=1,2 moves=2
// @stdout: sized b=3,4 moves=2
// @stdout: element arr=5,6 moves=2
// @stdout: field h=7,8 moves=2
// note: a struct whose tuple or sized-array field holds a user-onMove element runs that onMove once per element when the struct is moved whole, into a local, an array element or a class field
struct K { id: int32; }
struct P2 { pair: [K, K]; }
struct A2 { ks: K[2]; }
class H { held: P2 = { pair: [{ id: 0 }, { id: 0 }] }; }
let moves = 0;
function onMove(this ref dest: K, src: K): void { moves += 1; dest.id = src.id; }
function work(): void {
	let m: P2 = { pair: [{ id: 1 }, { id: 2 }] };
	let n: P2 = { pair: [{ id: 0 }, { id: 0 }] };
	n = move m;
	console.log(`tuple n=${n.pair[0].id},${n.pair[1].id} moves=${moves}`);
	moves = 0;
	let a: A2 = { ks: [{ id: 3 }, { id: 4 }] };
	let b: A2 = { ks: [{ id: 0 }, { id: 0 }] };
	b = move a;
	console.log(`sized b=${b.ks[0].id},${b.ks[1].id} moves=${moves}`);
	moves = 0;
	let arr: P2[] = [{ pair: [{ id: 0 }, { id: 0 }] }];
	let src: P2 = { pair: [{ id: 5 }, { id: 6 }] };
	arr[0] = move src;
	console.log(`element arr=${arr[0].pair[0].id},${arr[0].pair[1].id} moves=${moves}`);
	moves = 0;
	const h = new H();
	let from: P2 = { pair: [{ id: 7 }, { id: 8 }] };
	h.held = move from;
	console.log(`field h=${h.held.pair[0].id},${h.held.pair[1].id} moves=${moves}`);
}
work();
