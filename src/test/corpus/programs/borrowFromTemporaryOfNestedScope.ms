struct Opt { n: int32; val: string; }
struct Deep { inner: Opt; tag: int32; }
function get(this o: Opt): Borrow<string> { return o.val; }
function deepVal(this d: Deep): Borrow<string> { return d.inner.val; }
function lookup(this o: Opt, key: string): Borrow<string> { return o.val; }
function make(k: int32): Opt { return { n: k, val: "value-" + `${k}` + "-padding-padding" }; }
function makeDeep(k: int32): Deep { return { inner: make(k), tag: k }; }
function churn(): int32 { const junk: string[] = []; for (let i = 0; i < 8; i += 1) junk.push("junk-" + `${i}` + "-padding-padding-x"); return junk.length; }
function inIf(k: int32): string { let v: string = ""; if (v.length == 0) { v = make(k).get(); } churn(); return v; }
function inBlock(k: int32): string { let v: string = ""; { v = make(k).get(); } churn(); return v; }
function inLoop(k: int32): string { let v: string = ""; for (let i = 0; i < 2; i += 1) { v = make(k + i).get(); } churn(); return v; }
function inTry(k: int32): string { let v: string = ""; try { v = make(k).get(); } catch (e) { v = "caught"; } churn(); return v; }
function namedLocal(k: int32): string { let v: string = ""; if (k > 0) { const o = make(k); v = o.get(); } churn(); return v; }
function nested(k: int32): string { let v: string = ""; if (k > 0) { v = makeDeep(k).deepVal(); } churn(); return v; }
function sameScope(k: int32): string { const v = make(k).get(); churn(); return v; }
function keyArg(o: Opt, k: int32): string { const key = "k" + `${k}`; const v = o.lookup(key); churn(); return v; }
console.log(inIf(1));
console.log(inBlock(2));
console.log(inLoop(3));
console.log(inTry(5));
console.log(namedLocal(6));
console.log(nested(7));
console.log(sameScope(8));
console.log(keyArg(make(9), 9));
