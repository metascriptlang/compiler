// @stdout: 5:104.233.33|33|55357.56832.33|97.55296.98.33|122.33
// @stdout: 2,0,2,3,1
// @stdout: 0
// @stdout: ~ w0,w1,w2 0
// @stdout: -1 0 5
// @stdout: 5 hé,,😀,z
// @stdout: 2 k1,k2
import { shout, lengths, count, words, keep, stashed } from "./vecStringsWasm";

function sig(s: string): string {
	if (s.length == 0) { return "-"; }
	let out = "";
	for (let i = 0; i < s.length; i += 1) {
		if (i > 0) { out += "."; }
		out += `${s.charCodeAt(i)}`;
	}
	return out;
}

function sigs(ws: Vec<string>): string {
	const parts: Vec<string> = [];
	for (const w of ws) parts.push(sig(w));
	return `${ws.length}:${parts.join("|")}`;
}

const a: Vec<string> = ["hé", "", "😀", "a\uD800b", "z"];
console.log(sigs(shout(a, "!")));
console.log(lengths(a).join(","));
const none: Vec<string> = [];
console.log(`${shout(none, "?").length}`);
const w0 = words(-1);
const w1 = words(3);
const w2 = words(0);
console.log(`${w0 == null ? "~" : w0.join(",")} ${w1 == null ? "~" : w1.join(",")} ${w2 == null ? "~" : `${w2.length}`}`);
console.log(`${count(null)} ${count(none)} ${count(a)}`);
const b: Vec<string> = ["hé", "", "😀", "z"];
console.log(`${a.length} ${b.join(",")}`);
const k: Vec<string> = ["k1", "k2"];
const n = keep(move k);
console.log(`${n} ${stashed().join(",")}`);
