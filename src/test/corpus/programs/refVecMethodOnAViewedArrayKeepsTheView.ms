// @stdout: param 2 2 | field 2 2 | insert 2 7,2,3 | local 1 2 2,3
// @skip-js: JS reads the viewed array live, so a shrink hands back the shifted element there; the snapshot-or-live choice is open, as in viewArgumentKeepsItsSourceWhenTheCalleeShrinksIt
// note: a user method on `this ref arr: Vec<T>` takes a T[] by its payload, so a call that shrinks or grows that array through it keeps the view argument's source, as std's T[] mutators do
function dropFirst<T>(this ref arr: Vec<T>): void { arr.shift(); }
function insertFirst<T>(this ref arr: Vec<T>, sink item: T): void { arr.splice(0, 0, item); }
function viaParam(s: Readonly<Span<int32>>, xs: int32[]): int32 { xs.dropFirst(); return s[1]; }
class Box { items: int32[] = [1, 2, 3]; }
function viaField(s: Readonly<Span<int32>>, b: Box): int32 { b.items.dropFirst(); return s[1]; }
function viaInsert(s: Readonly<Span<int32>>, xs: int32[]): int32 { xs.insertFirst(7); xs.splice(1, 1); return s[1]; }
const a: int32[] = [1, 2, 3];
const ra = viaParam(a[0..3], a);
const box = new Box();
const rb = viaField(box.items[0..3], box);
const c: int32[] = [1, 2, 3];
const rc = viaInsert(c[0..3], c);
let d: int32[] = [1, 2, 3];
const first = (() => { const x = d[0]; d.dropFirst(); return x; })();
console.log(`param ${ra} ${a.length} | field ${rb} ${box.items.length} | insert ${rc} ${c.join(",")} | local ${first} ${d.length} ${d.join(",")}`);
