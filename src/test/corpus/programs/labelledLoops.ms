// note: A label names a for, while or do-while loop; break and continue leave the labelled loop from any depth, through a switch and through a nested loop, and one label name can be reused by later loops.
// @stdout: 4162 3 11 13 60

function pairs(): int32 {
	let acc: int32 = 0;
	outer: for (let i: int32 = 0; i < 5; i++) {
		for (let j: int32 = 0; j < 5; j++) {
			if (j == 3) { continue outer; }
			if (i == 3) { break outer; }
			acc = acc * 3 + i + j;
		}
		acc = acc + 100;
	}
	return acc;
}

function throughSwitch(): int32 {
	let n: int32 = 0;
	spin: while (true) {
		switch (n) {
			case 3: break spin;
			default: n++;
		}
	}
	return n;
}

function doWhile(): int32 {
	let k: int32 = 0;
	again: do {
		k++;
		for (let x: int32 = 1; x <= 3; x++) {
			if (x == 2) continue again;
			k += 10;
		}
	} while (k < 3);
	return k;
}

function reused(): int32 {
	let hits: int32 = 0;
	loop: for (let i: int32 = 0; i < 3; i++) {
		while (true) { hits++; continue loop; }
	}
	loop: for (let i: int32 = 0; i < 3; i++) {
		while (true) { hits += 10; break loop; }
	}
	return hits;
}

function perIteration(): int32 {
	const fns: (() => int32)[] = [];
	run: for (let i: int32 = 0; i < 4; i++) {
		for (let j: int32 = 0; j < 4; j++) {
			if (j == 1) continue run;
			fns.push((): int32 => i * 10 + j);
		}
	}
	let sum: int32 = 0;
	for (const f of fns) sum += f();
	return sum;
}

console.log(`${pairs()} ${throughSwitch()} ${doWhile()} ${reused()} ${perIteration()}`);
