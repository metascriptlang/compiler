// @stdout: 2.5 2.5
// @stdout: 3.5 3.5
// @stdout: 1.5 9.5
// @stdout: 1.5
// note: an instance of a generic object alias and an object type with the same fields are one object: assigning either way aliases it, and a narrower literal field reaches Readonly of the instance though the instance holds no reference. Covered: instance into object type, object type into instance, argument (read and write), a narrowed field into Readonly<Box<number>>.
type Box<T> = { value: T; tag: "box" | "bag" };

function rd(b: Readonly<Box<number>>): number { return b.value; }
function wr(b: Box<number>): void { b.value = 9.5; }

const a: Box<number> = { value: 1.5, tag: "box" };
const s: { value: number; tag: "box" | "bag" } = a;
s.value = 2.5;
console.log(a.value, s.value);
const plain: { value: number; tag: "box" | "bag" } = { value: 1.5, tag: "box" };
const viaBox: Box<number> = plain;
viaBox.value = 3.5;
console.log(viaBox.value, plain.value);
const arg: { value: number; tag: "box" | "bag" } = { value: 1.5, tag: "box" };
const before = rd(arg);
wr(arg);
console.log(before, arg.value);
const narrow: { value: number; tag: "box" } = { value: 1.5, tag: "box" };
console.log(rd(narrow));
