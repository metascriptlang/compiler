// @stdout: points 7 empty 0 codes 97,98,99, field 4 concat 3 skip 2 pair 1 chars <a>a!<b>b! break x bytes 11/6
// note: a for-of over a string yields each code point as a string, as TypeScript's string iterator does: a non-ASCII letter and a surrogate pair are one element each, over a parameter, a field, a concatenation and a literal, with continue and break. The UTF-8 bytes are a for-of over `s.asBytes()`, each a uint8.

class Named { name: string; constructor(n: string) { this.name = n; } }

function count(s: string): int32 {
	let n: int32 = 0;
	for (const ch of s) { n = n + 1; }
	return n;
}

function codes(s: string): string {
	let out = "";
	for (const ch of s) { out = out + String(ch.charCodeAt(0)) + ","; }
	return out;
}

function fieldPoints(o: Named): int32 {
	let n: int32 = 0;
	for (const ch of o.name) { n = n + 1; }
	return n;
}

function concatPoints(a: string, b: string): int32 {
	let n: int32 = 0;
	for (const ch of a + b) { n = n + 1; }
	return n;
}

function skipVowels(s: string): int32 {
	let n: int32 = 0;
	for (const ch of s) {
		if (ch == "a" || ch == "e") continue;
		n = n + 1;
	}
	return n;
}

function bytesOf(s: string): string {
	let n: int32 = 0;
	let high: int32 = 0;
	for (const b of s.asBytes()) {
		n = n + 1;
		if (b >= 0x80) high = high + 1;
	}
	return `${n}/${high}`;
}

let printed = "";
for (const c of "ab") { console.log(c); printed = printed + "<" + c + ">" + `${c}!`; }
let first = "";
for (const c of "xyz") { if (c == "y") break; first = first + c; }

console.log(`points ${count("héllo\u{1F600}!")} empty ${count("")} codes ${codes("abc")} field ${fieldPoints(new Named("abéc"))} concat ${concatPoints("a", "éb")} skip ${skipVowels("bead")} pair ${count("\u{1F600}")} chars ${printed} break ${first} bytes ${bytesOf("héllo\u{1F600}!")}`);
