// @stdout: 43 0.5 1.5 2 1 40
// @stdout: 3 0.5
// @stdout: 4 7 9 1
// @stdout: 2 7 9
function grown(xs: Vec<float64>, extra: float64): Vec<float64> {
	let ys = xs;
	for (let i = 0; i < 40; i += 1) ys.push(extra + i);
	return ys;
}
function appended(xs: Vec<int32>[]): Vec<int32> {
	let ys = xs[0];
	ys.push(1);
	ys.push(1);
	return ys;
}
const fs: Vec<float64> = [0.5, 1.5, 2];
const g = grown(fs, 1);
console.log(`${g.length} ${g[0]} ${g[1]} ${g[2]} ${g[3]} ${g[42]}`);
console.log(`${fs.length} ${fs[0]}`);
const rows: Vec<int32>[] = [[7, 9]];
const a = appended(rows);
console.log(`${a.length} ${a[0]} ${a[1]} ${a[3]}`);
console.log(`${rows[0].length} ${rows[0][0]} ${rows[0][1]}`);
