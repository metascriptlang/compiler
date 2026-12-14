// @stdout: while 3 3
// @stdout: guarded 3 3
// @stdout: for 3 3
// @stdout: doWhile 3 3
// @stdout: field 4 4
// note: a loop test that hands a struct with a string on by value, from a ref parameter or a class field, runs on every backend
struct Cur { text: string; at: int32; }
function peek(c: Cur): boolean { return c.at < c.text.length; }
function viaWhile(ref c: Cur): int32 { let n = 0; while (peek(c)) { c.at += 1; n += 1; } return n; }
function viaGuard(ref c: Cur): int32 { let first = true; let n = 0; while (first || peek(c)) { first = false; c.at += 1; n += 1; } return n; }
function viaFor(ref c: Cur): int32 { let n = 0; for (; peek(c); c.at += 1) { n += 1; } return n; }
function viaDoWhile(ref c: Cur): int32 { let n = 0; do { c.at += 1; n += 1; } while (peek(c)); return n; }
class Holder { c: Cur = { text: "abcd", at: 0 }; }
function viaField(h: Holder): int32 { let n = 0; while (peek(h.c)) { h.c.at += 1; n += 1; } return n; }
let a: Cur = { text: "abc", at: 0 };
console.log(`while ${viaWhile(a)} ${a.at}`);
let b: Cur = { text: "abc", at: 0 };
console.log(`guarded ${viaGuard(b)} ${b.at}`);
let c: Cur = { text: "abc", at: 0 };
console.log(`for ${viaFor(c)} ${c.at}`);
let d: Cur = { text: "abc", at: 0 };
console.log(`doWhile ${viaDoWhile(d)} ${d.at}`);
const h = new Holder();
console.log(`field ${viaField(h)} ${h.c.at}`);
