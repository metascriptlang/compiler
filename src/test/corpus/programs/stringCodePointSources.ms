// @stdout: array 3 a|😀|b
// @stdout: mapped a0|😀1|b2
// @stdout: iterator 3 a|😀|b
// @stdout: spread 3 a|😀|b
// @stdout: for-of 3 a|😀|b
// @stdout: empty 0 0
// @stdout: latin h|é|l|l|o
// @stdout: lazy 😀b
// note: a string iterates by code point in TypeScript, so a surrogate pair is one element: Array.from(text), Array.from(text, fn), Iterator.from(text), [...text] and a for-of yield strings and agree with node (corpus forOfStringCodePoints pins the for-of shapes).
function parts(text: string): string[] {
	return Array.from(text);
}

const s = "a😀b";
const copy = parts(s);
console.log("array", copy.length, copy.join("|"));
console.log("mapped", Array.from(s, (c, i) => c + i).join("|"));
const viaIterator = Iterator.from(s).toArray();
console.log("iterator", viaIterator.length, viaIterator.join("|"));
const spread: string[] = [...s];
console.log("spread", spread.length, spread.join("|"));
const forOf: string[] = [];
for (const c of s) forOf.push(c);
console.log("for-of", forOf.length, forOf.join("|"));
const none = "";
console.log("empty", Array.from(none).length, [...none].length);
console.log("latin", Array.from("héllo").join("|"));
console.log("lazy", Iterator.from(s).drop(1).toArray().join(""));
