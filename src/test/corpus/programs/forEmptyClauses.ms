// @stdout: init 0 1 2
// @stdout: all 0 1
// @stdout: cond 0 1
// @stdout: typed 0 1
// @stdout: update 0 1 2
// @stdout: exprUpdate 1 2
// @stdout: both 0 1
// @stdout: continue 0 2 4
// note: each of the three `for` clauses is optional, in every combination.

function main(): void {
	let line = "init";
	let i = 0;
	for (; i < 3; i += 1) { line += " " + i.toString(); }
	console.log(line);

	line = "all";
	let a = 0;
	for (;;) { if (a >= 2) { break; } line += " " + a.toString(); a += 1; }
	console.log(line);

	line = "cond";
	for (let j = 0; ; j += 1) { if (j >= 2) { break; } line += " " + j.toString(); }
	console.log(line);

	line = "typed";
	for (let c: int32 = 0; ; c++) { if (c >= 2) { break; } line += " " + c.toString(); }
	console.log(line);

	line = "update";
	for (let k = 0; k < 3; ) { line += " " + k.toString(); k += 1; }
	console.log(line);

	line = "exprUpdate";
	let m = 0;
	for (m = 1; m < 3; ) { line += " " + m.toString(); m += 1; }
	console.log(line);

	line = "both";
	let n = 0;
	for (; n < 2; ) { line += " " + n.toString(); n += 1; }
	console.log(line);

	line = "continue";
	let p = 0;
	for (; p < 6; ) {
		const cur = p;
		p += 1;
		if (cur % 2 == 1) { continue; }
		line += " " + cur.toString();
	}
	console.log(line);
}
main();
