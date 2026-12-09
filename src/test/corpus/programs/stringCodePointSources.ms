// @stdout: array 3 a|😀|b
// @stdout: mapped a0|😀1|b2
// @stdout: iterator 3 a|😀|b
// @stdout: spread 3 a|😀|b
// @stdout: empty 0 0
// @stdout: latin h|é|l|l|o
// @stdout: lazy 😀b
// note: a string iterates by code point in TypeScript, so a surrogate pair is one element: Array.from(text), Array.from(text, fn), Iterator.from(text) and [...text] yield strings and agree with node; a for-of over a string yields UTF-8 bytes as char, which corpus 869-forOfStringBytes pins and this program leaves alone.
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
const none = "";
console.log("empty", Array.from(none).length, [...none].length);
console.log("latin", Array.from("héllo").join("|"));
console.log("lazy", Iterator.from(s).drop(1).toArray().join(""));
