// @stdout: all 4,3,2,1,
// @stdout: empty []
// @stdout: by two 5,3,1,
// @stdout: decrement 4,2,
// @stdout: floor 2,1,0,-2147483647,
// @stdout: lowest -2147483647

function collect(a: int32[]): string {
	let out = "";
	for (let i = a.length - 1; i >= 0; i -= 1) out += `${a[i]},`;
	return out;
}

function byTwo(a: int32[]): string {
	let out = "";
	for (let i = a.length - 1; i >= 0; i -= 2) out += `${a[i]},`;
	return out;
}

function decrement(a: int32[]): string {
	let out = "";
	for (let i = a.length - 1; i > 0; i--) {
		if (a[i] == 3) continue;
		out += `${a[i]},`;
	}
	return out;
}

function atTheFloor(): string {
	let out = "";
	for (let i: int32 = 2; i >= -2147483647; i -= 1) {
		out += `${i},`;
		if (i == 0) i = -2147483646;
	}
	return out;
}

function lowestStep(): string {
	let last: int32 = 0;
	for (let i: int32 = -2147483645; i >= -2147483647; i -= 1) last = i;
	return `${last}`;
}

console.log("all " + collect([1, 2, 3, 4]));
console.log("empty [" + collect([]) + "]");
console.log("by two " + byTwo([1, 2, 3, 4, 5]));
console.log("decrement " + decrement([1, 2, 3, 4]));
console.log("floor " + atTheFloor());
console.log("lowest " + lowestStep());
