// note: Promise.all of a boolean, a narrow or 64-bit integer and a Vec<int32> element reads each element as written, from async calls and from spawns.
// @stdout: true false true 3
// @stdout: 3 6 9
// @stdout: 5 10
// @stdout: 2 2 5
// @stdout: false true
// @stdout: 2 40

async function flag(n: int32): Promise<boolean> { return n > 1; }
async function small(n: int32): Promise<int8> { return (n * 3) as int8; }
async function wide(n: int32): Promise<uint64> { return (n * 5) as uint64; }
async function row(n: int32): Promise<Vec<int32>> { return [n, n + 1]; }

async function main(): Promise<void> {
	const f = await Promise.all([flag(2), flag(0), flag(3)]);
	console.log(`${f[0]} ${f[1]} ${f[2]} ${f.length}`);
	const s = await Promise.all([small(1), small(2), small(3)]);
	console.log(`${s[0]} ${s[1]} ${s[2]}`);
	const w = await Promise.all([wide(1), wide(2)]);
	console.log(`${w[0]} ${w[1]}`);
	const r = await Promise.all([row(1), row(5)]);
	console.log(`${r.length} ${r[0][1]} ${r[1][0]}`);

	const bs: Promise<boolean>[] = [];
	const hs: Promise<Vec<int32>>[] = [];
	for (let c: int32 = 0; c < 2; c++) {
		let part: Vec<int32> = [c, c + 1];
		const odd = c == 1;
		bs.push(spawn((): boolean => odd));
		hs.push(spawn((): Vec<int32> => {
			let out: Vec<int32> = [];
			for (const x of part) out.push(x * 10);
			return out;
		}, { move: [part] }));
	}
	const sb = await Promise.all(bs);
	console.log(`${sb[0]} ${sb[1]}`);
	const parts = await Promise.all(hs);
	let total: int32 = 0;
	for (const p of parts) for (const y of p) total += y;
	console.log(`${parts.length} ${total}`);
}
await main();
