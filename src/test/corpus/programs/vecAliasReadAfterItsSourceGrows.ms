// @stdout: bigint 12345678901234567890 3
// @stdout: string a c
// @stdout: int32 1 3
// @stdout: field 7 9
struct Bag { items: Vec<int32>; }

function bigints(a: bigint): string {
	let v: Vec<bigint> = [a];
	const w = v;
	v.push(3n);
	return `bigint ${w[0]} ${v[1]}`;
}

function strings(): string {
	let v: Vec<string> = ["a"];
	const w = v;
	v.push("b");
	v.push("c");
	return `string ${w[0]} ${v[2]}`;
}

function ints(): string {
	let v: Vec<int32> = [1];
	const w = v;
	for (let i = 0; i < 64; i++) v.push(3);
	return `int32 ${w[0]} ${v[1]}`;
}

function field(): string {
	let b: Bag = { items: [7] };
	const w = b.items;
	for (let i = 0; i < 64; i++) b.items.push(9);
	return `field ${w[0]} ${b.items[1]}`;
}

console.log(bigints(12345678901234567890n));
console.log(strings());
console.log(ints());
console.log(field());
