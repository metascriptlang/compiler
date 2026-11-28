// How the four costly bigint operations grow with size, on dense operands: run the same file on C
// (`msc run --release`) and on node (`msc run --target=js`), one binary at a time, and compare row by row.
// Each row prints the operation, the bit length, the best time of its runs in ms and a checksum both backends share.

const SLOW_MS = 1500;
const SIZES: int32[] = [64000, 256000, 1024000, 4096000, 16384000];

function dense(bits: int32, seed: bigint): bigint {
	let state = seed;
	let hex = "";
	for (let made: int32 = 0; made < bits; made += 64) {
		state = BigInt.asUintN(64, state ^ (state << 13n));
		state = state ^ (state >> 7n);
		state = BigInt.asUintN(64, state ^ (state << 17n));
		hex += state.toString(16).padStart(16, "0");
	}
	return BigInt.asUintN(bits, BigInt("0x" + hex)) | (1n << BigInt(bits - 1));
}

function best(runs: number, work: () => void): number {
	let least = Infinity;
	for (let i = 0; i < runs; i++) {
		const start = performance.now();
		work();
		const ms = performance.now() - start;
		if (ms < least) least = ms;
		if (ms > SLOW_MS / 3) break;
	}
	return least;
}

function row(op: string, bits: int32, ms: number, check: bigint): void {
	console.log(`${op} ${bits} ${ms.toFixed(1)} ${BigInt.asUintN(64, check)}`);
}

let mulOn = true;
let divOn = true;
let textOn = true;
let parseOn = true;
for (const bits of SIZES) {
	const a = dense(bits, 0x9e3779b97f4a7c15n);
	const b = dense(bits, 0xc2b2ae3d27d4eb4fn);
	const half = dense(bits / 2, 0x165667b19e3779f9n);
	if (mulOn) {
		let product = 0n;
		const ms = best(3, (): void => { product = a * b; });
		row("mul", bits, ms, product ^ (product >> BigInt(bits)));
		mulOn = ms < SLOW_MS;
	}
	if (divOn) {
		let quotient = 0n;
		const ms = best(3, (): void => { quotient = a / half; });
		row("div", bits, ms, quotient ^ (a % half));
		divOn = ms < SLOW_MS;
	}
	let text = "";
	if (textOn) {
		const ms = best(3, (): void => { text = a.toString(); });
		row("text", bits, ms, BigInt(text.length) * 1000003n + BigInt(text.charCodeAt(text.length >> 1)));
		textOn = ms < SLOW_MS;
	}
	if (parseOn && text != "") {
		let parsed = 0n;
		const ms = best(3, (): void => { parsed = BigInt(text); });
		row("parse", bits, ms, parsed == a ? 1n : 0n);
		parseOn = ms < SLOW_MS;
	}
}
