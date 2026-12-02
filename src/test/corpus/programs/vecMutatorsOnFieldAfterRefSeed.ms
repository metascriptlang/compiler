// @stdout: 549840
// note: sort, reverse and fill on a Vec field of numbers and of strings, with the numbers filled through a `ref` parameter, leave the total exactly 549840 on every lane. Before the ref-extern receiver fix the optimized build summed 549839.9999999999.
struct Bag { n: Vec<number>; s: Vec<string>; }

function seed(ref n: Vec<number>, count: number): void {
	n.setLength(0);
	let x: number = 12345;
	for (let i = 0; i < count; i += 1) {
		x = (x * 1103515245 + 12345) % 2147483648;
		n.push(x % 100000);
	}
}

function main(): void {
	let bag: Bag = { n: [], s: [] };
	let acc: number = 0;
	for (let r = 0; r < 5; r += 1) {
		seed(bag.n, 20000);
		bag.n.sort();
		bag.n.reverse();
		acc += bag.n[0];
		bag.s.setLength(0);
		for (let i = 0; i < 5000; i += 1) bag.s.push(`k${(i * 7919) % 20011}`);
		bag.s.sort();
		bag.s.reverse();
		acc += bag.s.length;
		bag.s.fill("z");
		acc += bag.s.length;
	}
	console.log(acc);
}
main();
