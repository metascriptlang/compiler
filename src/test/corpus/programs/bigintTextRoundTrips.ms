// @stdout: trips 264 of 264 digest 152847
// @stdout: text 255 15 5 0 g000000000000 -200000000000000000000000000000001 -1000000000000000000000
// note: bigint text round trips through toString(radix) and BigInt(text) for every radix 2..36 around word and chunk boundaries, on both signs; the digest folds every text and the oracle is node.

function digestOf(text: string, seed: number): number {
	let h = seed;
	for (let i = 0; i < text.length; i++) h = (h * 31 + text.charCodeAt(i)) % 1000003;
	return h;
}

function prefixOf(radix: int32): string {
	return radix == 16 ? "0x" : radix == 8 ? "0o" : radix == 2 ? "0b" : "";
}

let h: number = 7;
let trips = 0;
let total = 0;
const widths: bigint[] = [7n, 8n, 9n, 31n, 32n, 33n, 59n, 60n, 61n, 63n, 64n, 65n, 127n, 128n, 129n, 300n];
for (const w of widths) {
	for (const d of [-1n, 0n, 1n]) {
		const v = (1n << w) + d;
		for (let radix: int32 = 2; radix <= 36; radix++) {
			for (const x of [v, -v]) {
				const text = x.toString(radix);
				h = digestOf(text, h);
				if (radix == 10 || (x > 0n && prefixOf(radix) != "")) {
					total++;
					if (BigInt(prefixOf(radix) + text) == x) trips++;
				}
			}
		}
	}
}
for (const digits of [17, 18, 19, 36, 37, 38]) {
	let nines = "";
	let power = "1";
	for (let i = 0; i < digits; i++) {
		nines += "9";
		power += "0";
	}
	for (const text of [nines, power, "-" + nines, "-" + power]) {
		total++;
		if (BigInt(text).toString() == text) trips++;
	}
}
console.log(`trips ${trips} of ${total} digest ${h}`);
console.log(`text ${BigInt("  0x00fF  ")} ${BigInt("0O17")} ${BigInt("0B101")} ${BigInt("-000")} ${(1n << 64n).toString(32)} ${(-(1n << 65n) - 1n).toString(4)} ${(-(1n << 63n)).toString(8)}`);
