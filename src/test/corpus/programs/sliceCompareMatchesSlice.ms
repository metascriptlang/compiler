// @stdout: hit: true false;
// @stdout: clamped: true false;
// @stdout: negative: true true;
// @stdout: empty: true true true false;
// @stdout: notEqual: false true;
// @stdout: nonAscii: true true false;
// @stdout: astral: true false;
// @stdout: effectOnRight: true abcd>zzzz;
// @stdout: mirrored: true;
// @stdout: freshReceiver: true false;
// @stdout: value: true false;
// @stdout: schemes: 8 7 4 0 0;
const SCHEMES: Readonly<string[]> = ["https://", "http://", "tel:"];

function schemeAt(text: string, i: int32): int32 {
	for (const scheme of SCHEMES) {
		if (text.charCodeAt(i) == scheme.charCodeAt(0) && text.slice(i, i + scheme.length) == scheme) {
			return scheme.length as int32;
		}
	}
	return 0;
}

let s1 = "abcd";
let trail = "";
function bump(): string {
	trail = `${s1}>`;
	s1 = "zzzz";
	trail += s1;
	return "ab";
}

function fresh(n: int32): string {
	let out = "";
	for (let i = 0; i < n; i++) out += String.fromCharCode(0x61 + i);
	return out;
}

const text = "see https://x";
const u = "héllo wörld";
const a = "a😀b";
let i: int32 = 4;
let j: int32 = 12;

console.log(`hit: ${text.slice(i, i + 8) == "https://"} ${text.slice(0, 3) == "sea"};`);
console.log(`clamped: ${text.slice(j, 20) == "x"} ${text.slice(j, 20) == "xy"};`);
console.log(`negative: ${text.slice(-1, 13) == "x"} ${text.slice(-5, -1) == "s://"};`);
console.log(`empty: ${text.slice(5, 5) == ""} ${text.slice(7, 3) == ""} ${text.slice(20, 30) == ""} ${text.slice(5, 5) == "a"};`);
console.log(`notEqual: ${text.slice(0, 3) != "see"} ${text.slice(0, 3) !== "sea"};`);
console.log(`nonAscii: ${u.slice(1, 5) == "éllo"} ${u.slice(7, 9) == "ör"} ${u.slice(0, 2) == "he"};`);
console.log(`astral: ${a.slice(1, 3) == "😀"} ${a.slice(0, 2) == "a"};`);
const effect = s1.slice(0, 2) == bump();
console.log(`effectOnRight: ${effect} ${trail};`);
const s2 = "abc";
console.log(`mirrored: ${"ab" == s2.slice(0, 2)};`);
console.log(`freshReceiver: ${fresh(4).slice(1, 3) == "bc"} ${fresh(4).slice(1, 3) == "cd"};`);
const v = text.slice(i, i + 5) == "https";
const w = text.slice(i, i + 5) != "https";
console.log(`value: ${v} ${w};`);
console.log(`schemes: ${schemeAt(text, 4)} ${schemeAt("http://a", 0)} ${schemeAt("tel:1", 0)} ${schemeAt("htt", 0)} ${schemeAt(text, 0)};`);
