// @stdout: read 3
// @stdout: loop 33
// @stdout: written after last read 1 5
// @stdout: source written 3 0
// @stdout: callee writes source 3 0
// @stdout: through another alias 1 7
// @stdout: stepped through another alias 1 2
// @stdout: local written 11 1
// @stdout: stored 1 1 0
// @stdout: captured 3
// @stdout: rebound 30
// @stdout: across await 1 9
// @stdout: across yield 1 9

struct P { x: int32; y: int32; }
class S { ps: P[] = []; }
class Holder { last: P = { x: 0, y: 0 }; }

function fresh(): S {
	const s = new S();
	s.ps.push({ x: 1, y: 2 });
	s.ps.push({ x: 10, y: 20 });
	return s;
}

function read(s: S, i: int32): int32 {
	const p = s.ps[i];
	return p.x + p.y;
}

function loop(s: S): int32 {
	let total: int32 = 0;
	for (let i: int32 = 0; i < s.ps.length; i++) {
		const p = s.ps[i];
		total += p.x + p.y;
	}
	return total;
}

function writtenAfterLastRead(s: S): int32 {
	const p = s.ps[0];
	const v = p.x;
	s.ps[0].x = 5;
	return v;
}

function sourceWritten(s: S, i: int32): int32 {
	const p = s.ps[i];
	s.ps[i] = { x: 0, y: 0 };
	return p.x + p.y;
}

function zero(s: S, i: int32): void {
	s.ps[i].x = 0;
	s.ps[i].y = 0;
}

function calleeWritesSource(s: S, i: int32): int32 {
	const p = s.ps[i];
	zero(s, i);
	return p.x + p.y;
}

function throughAnotherAlias(s: S, t: S, i: int32): int32 {
	const p = s.ps[i];
	t.ps[i].x = 7;
	return p.x;
}

function steppedThroughAnotherAlias(s: S, t: S, i: int32): int32 {
	const p = s.ps[i];
	t.ps[i].x++;
	return p.x;
}

function localWritten(s: S, i: int32): int32 {
	let p = s.ps[i];
	p.x = 10;
	return p.x + 1;
}

function stored(s: S, out: P[], h: Holder, i: int32): void {
	const p = s.ps[i];
	out.push(p);
	h.last = p;
	s.ps[i].x = 0;
}

function captured(s: S, i: int32): () => int32 {
	const p = s.ps[i];
	return (): int32 => p.x + p.y;
}

function rebound(s: S): int32 {
	let p = s.ps[0];
	p = s.ps[1];
	return p.x + p.y;
}

async function readAcrossAwait(s: S): Promise<int32> {
	const p = s.ps[0];
	await Promise.resolve(0);
	return p.x;
}

function* readAcrossYield(s: S): Iterator<int32> {
	const p = s.ps[0];
	yield 0;
	yield p.x;
}

async function main(): Promise<void> {
	console.log(`read ${read(fresh(), 0)}`);
	console.log(`loop ${loop(fresh())}`);
	const w = fresh();
	console.log(`written after last read ${writtenAfterLastRead(w)} ${w.ps[0].x}`);

	const a = fresh();
	console.log(`source written ${sourceWritten(a, 0)} ${a.ps[0].x}`);

	const b = fresh();
	console.log(`callee writes source ${calleeWritesSource(b, 0)} ${b.ps[0].x}`);

	const c = fresh();
	console.log(`through another alias ${throughAnotherAlias(c, c, 0)} ${c.ps[0].x}`);

	const d = fresh();
	console.log(`stepped through another alias ${steppedThroughAnotherAlias(d, d, 0)} ${d.ps[0].x}`);

	const e = fresh();
	console.log(`local written ${localWritten(e, 0)} ${e.ps[0].x}`);

	const f = fresh();
	const out: P[] = [];
	const h = new Holder();
	stored(f, out, h, 0);
	console.log(`stored ${out[0].x} ${h.last.x} ${f.ps[0].x}`);

	const g = fresh();
	const k = captured(g, 0);
	g.ps[0].x = 0;
	g.ps[0].y = 0;
	console.log(`captured ${k()}`);

	console.log(`rebound ${rebound(fresh())}`);

	const m = fresh();
	const pending = readAcrossAwait(m);
	m.ps[0].x = 9;
	console.log(`across await ${await pending} ${m.ps[0].x}`);

	const n = fresh();
	const it = readAcrossYield(n);
	it.next();
	n.ps[0].x = 9;
	console.log(`across yield ${it.next().value} ${n.ps[0].x}`);
}

await main();
