// @stdout: actor=7 spawn=11
// @skip-raiser: no actors on the Raiser
// @serial
import { stop, ExitReason } from "std/actor";
struct Curve { keys: Vec<float32>; }
struct Sys { curve: Curve; count: int32; }
function mk(n: int32): Sys { return { curve: { keys: [1.5, 2.5] }, count: n }; }

actor Taker {
	total: int32;
	constructor() { this.total = 0; }
	take(s: Sys): void { this.total = this.total + s.curve.keys.length + s.count; }
	sum(): int32 { return this.total; }
}

function sendAll(t: Taker): void {
	let src: Vec<Sys> = [mk(1), mk(2)];
	for (const s of src) { t.take(s); }
	src = [];
}
async function spawnAll(): Promise<int32> {
	let src: Vec<Sys> = [mk(3), mk(4)];
	const ps: Promise<int32>[] = [];
	for (const s of src) { const c = s; ps.push(spawn(() => c.curve.keys.length + c.count)); }
	src = [];
	let k = 0;
	for (const p of ps) { k += await p; }
	return k;
}
async function main(): Promise<void> {
	const t = new Taker();
	sendAll(t);
	const n = await t.sum();
	const k = await spawnAll();
	console.log(`actor=${n} spawn=${k}`);
	stop(t.pid, ExitReason.Normal);
}
main();
