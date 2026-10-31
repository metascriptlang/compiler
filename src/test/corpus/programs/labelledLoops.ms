// note: A label names a for, for-of, while or do-while loop; break and continue leave the labelled loop from any depth, through a switch and through a nested loop, and one label name can be reused by later loops.
// @stdout: 4162 3 11 13 60 2087 134 244 82 163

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

function overArray(): int32 {
	const rows: int32[][] = [[1, 2, 3], [4, 5, 6], [7, 8, 9]];
	let acc: int32 = 0;
	lp: for (const row of rows) {
		for (const x of row) {
			if (x == 2) continue lp;
			if (x == 8) break lp;
			acc = acc * 2 + x;
		}
		acc += 1000;
	}
	return acc;
}

function direct(): int32 {
	let acc: int32 = 0;
	d: for (const x of [1, 2, 3, 4, 5, 6]) {
		if (x == 2) continue d;
		if (x == 5) break d;
		acc = acc * 10 + x;
	}
	return acc;
}

function overString(): int32 {
	let n: int32 = 0;
	let seen: int32 = 0;
	s: for (const ch of "abcdefgh") {
		seen++;
		for (let k: int32 = 0; k < 2; k++) {
			if (seen == 3) continue s;
			if (seen == 6) break s;
			n += seen * 10 + k;
		}
	}
	return n;
}

function overMap(): int32 {
	const m = new Map<int32, int32>();
	m.set(1, 10); m.set(2, 20); m.set(3, 30); m.set(4, 40);
	let acc: int32 = 0;
	mm: for (const [k, v] of m) {
		for (let t: int32 = 0; t < 2; t++) {
			if (k == 2) continue mm;
			if (k == 4) break mm;
			acc += v + t;
		}
	}
	return acc;
}

function* count(): Iterator<int32> {
	for (let i: int32 = 1; i <= 6; i++) yield i;
}

function overIterator(): int32 {
	let acc: int32 = 0;
	it: for (const x of count()) {
		for (let k: int32 = 0; k < 2; k++) {
			if (x == 2) continue it;
			if (x == 5) break it;
			acc += x * 10 + k;
		}
	}
	return acc;
}

console.log(`${pairs()} ${throughSwitch()} ${doWhile()} ${reused()} ${perIteration()} ${overArray()} ${direct()} ${overString()} ${overMap()} ${overIterator()}`);
