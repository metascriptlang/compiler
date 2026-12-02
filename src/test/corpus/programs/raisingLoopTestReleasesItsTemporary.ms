// @stdout: while threw
// @stdout: do while threw
// @stdout: for threw
// @stdout: async while threw
// @stdout: reached 2 2
// note: an array a loop test builds before a later call in the same test raises is released when the raise leaves the loop, in a while, a do while, a for and a while inside an async function; the ledger of every lane and the Raiser's program-end audit see no array left. Same output on every lane.

function boom(n: number): number {
	if (n < 1) throw new RangeError("boom");
	return n;
}

function whileTest(n: number): number {
	let hits = 0;
	while ([1, 2].length + boom(n - hits) > 0) {
		if (hits == 2) break;
		hits += 1;
	}
	return hits;
}

function doWhileTest(n: number): number {
	let hits = 0;
	do {
		hits += 1;
		if (hits == 2) break;
	} while ([1, 2].length + boom(n - hits) > 0);
	return hits;
}

function forTest(n: number): number {
	let hits = 0;
	for (let i = 0; [1, 2].length + boom(n - i) > 0; i += 1) {
		if (hits == 2) break;
		hits += 1;
	}
	return hits;
}

async function asyncWhileTest(n: number): Promise<number> {
	let hits = 0;
	while ([1, 2].length + boom(n - hits) > 0) {
		if (hits == 2) break;
		hits += 1;
		await Promise.resolve(0);
	}
	return hits;
}

try { whileTest(1); } catch (e) { console.log("while threw"); }
try { doWhileTest(1); } catch (e) { console.log("do while threw"); }
try { forTest(1); } catch (e) { console.log("for threw"); }
try { await asyncWhileTest(1); } catch (e) { console.log("async while threw"); }
console.log(`reached ${whileTest(4)} ${forTest(5)}`);
