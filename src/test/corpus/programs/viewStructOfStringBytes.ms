// @stdout: tag 4 99
// @stdout: copy 4 100
struct Tok { text: Readonly<Span<uint8>>; }
function tag(b: Tok, label: string): Tok { return label.length > 0 ? b : b; }
function copied(t: Tok): Tok { return { ...t }; }
const s = "abcd".repeat(1);
const t = copied(tag({ text: s.asBytes() }, "x"));
console.log("tag", t.text.length, t.text[2]);
const again = copied(t);
console.log("copy", again.text.length, again.text[3]);
