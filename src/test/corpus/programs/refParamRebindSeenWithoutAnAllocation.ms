// @stdout: forward gs-xxx33 assign gs-xxx33 alias a1-xxx33 qq
// A borrow from a ref parameter outlives a callee or an assignment that rebinds the location, when nothing
// in the call or the assignment allocates.
function fresh(tag: string): string { return tag + "-" + "x".repeat(30); }
let other = fresh("qq");
let others: string[] = [fresh("o0"), fresh("o1")];
function setStr(ref s: string): void { s = other; }
function forward(ref a: string): string { const t = a; setStr(a); return t.substring(0, 6) + t.length.toString(); }
function assign(ref a: string, ref b: string): string { const t = a; b = other; return t.substring(0, 6) + t.length.toString(); }
function alias(ref a: string[], ref b: string[]): string { const t = a[1]; b = others; return t.substring(0, 6) + t.length.toString(); }
let gs = fresh("gs");
const r1 = forward(gs);
gs = fresh("gs");
const r2 = assign(gs, gs);
let g: string[] = [fresh("a0"), fresh("a1")];
const r3 = alias(g, g);
const junk: string[] = [];
for (let i = 0; i < 64; i++) junk.push(fresh("j" + i.toString()));
console.log(`forward ${r1} assign ${r2} alias ${r3} ${gs.substring(0, 2)}`);
