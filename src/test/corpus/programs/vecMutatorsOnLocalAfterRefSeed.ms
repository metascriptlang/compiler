// @stdout: 549840
// note: the Vec-local variant of vecMutatorsOnFieldAfterRefSeed: sort, reverse and fill on a Vec local of numbers and of strings, the numbers filled through a `ref` parameter.
function seed(ref n: Vec<number>, count: number): void {
	n.setLength(0);
	let x: number = 12345;
	for (let i = 0; i < count; i += 1) {
		x = (x * 1103515245 + 12345) % 2147483648;
		n.push(x % 100000);
	}
}

function main(): void {
	let n: Vec<number> = [];
	let s: Vec<string> = [];
	let acc: number = 0;
	for (let r = 0; r < 5; r += 1) {
		seed(n, 20000);
		n.sort();
		n.reverse();
		acc += n[0];
		s.setLength(0);
		for (let i = 0; i < 5000; i += 1) s.push(`k${(i * 7919) % 20011}`);
		s.sort();
		s.reverse();
		acc += s.length;
		s.fill("z");
		acc += s.length;
	}
	console.log(acc);
}
main();
