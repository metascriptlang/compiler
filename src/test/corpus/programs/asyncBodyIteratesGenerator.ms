// @stdout: plain 6
// @stdout: sum 6
// @stdout: first over 1 is 2
// @stdout: none over 9 is -1
// @stdout: words ab
// @stdout: awaited 6
// @stdout: method 16
// @stdout: arrow 1
// @stdout: expression 6
function* ints(): Generator<int32> {
	yield 1;
	yield 2;
	yield 3;
}

function* words(): Generator<string> {
	yield "a";
	yield "b";
}

async function plain(): Promise<void> {
	let t = 0;
	for (const n of ints()) t += n;
	console.log(`plain ${t}`);
}

async function sum(): Promise<int32> {
	let t = 0;
	for (const n of ints()) t += n;
	return t;
}

async function firstOver(limit: int32): Promise<int32> {
	for (const n of ints()) {
		if (n > limit) return n;
	}
	return -1;
}

async function joined(): Promise<string> {
	let s = "";
	for (const w of words()) s += w;
	return s;
}

async function awaited(): Promise<int32> {
	let t = 0;
	for await (const n of ints()) t += n;
	return t;
}

class Box {
	base: int32 = 10;
	async total(): Promise<int32> {
		let t = this.base;
		for (const n of ints()) t += n;
		return t;
	}
}

const arrow = async (): Promise<int32> => {
	let t = 0;
	for (const n of ints()) {
		if (n == 2) break;
		t += n;
	}
	return t;
};

const expression = async function (): Promise<int32> {
	let t = 0;
	for (const n of ints()) t += n;
	return t;
};

async function main(): Promise<void> {
	await plain();
	console.log(`sum ${await sum()}`);
	console.log(`first over 1 is ${await firstOver(1)}`);
	console.log(`none over 9 is ${await firstOver(9)}`);
	console.log(`words ${await joined()}`);
	console.log(`awaited ${await awaited()}`);
	console.log(`method ${await new Box().total()}`);
	console.log(`arrow ${await arrow()}`);
	console.log(`expression ${await expression()}`);
}
main();
