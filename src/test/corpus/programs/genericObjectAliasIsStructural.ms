// @stdout: 2.5 2.5
// @stdout: 3.5 3.5
// @stdout: 1.5 9.5
// @stdout: 1.5
// @stdout: a a 1
// @stdout: a b
// @stdout: rex 1
// note: an instance of a generic object alias and an object type with the same fields are one object: assigning either way aliases it, and a narrower literal field reaches Readonly of the instance though the instance holds no reference; an instance reaches Readonly of an instance with wider arguments as the same object, nested too. Covered: instance into object type, object type into instance, argument (read and write), a narrowed field into Readonly<Box<number>>.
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
type Slot<T> = { held: T; n: number };

function heldOf(b: Readonly<Slot<"a" | "b">>): string { return b.held; }
function innerOf(b: Readonly<Slot<Slot<"a" | "b">>>): string { return b.held.held; }

const one: Slot<"a"> = { held: "a", n: 1 };
const wide: Readonly<Slot<"a" | "b">> = one;
console.log(heldOf(one), wide.held, wide.n);
const other: Slot<"a" | "b"> = { held: "b", n: 2 };
const nest: Slot<Slot<"a">> = { held: one, n: 3 };
console.log(innerOf(nest), heldOf(other));
class Dog { name: string = "rex"; }
class Puppy extends Dog { age: number = 1; }
function nameOf(b: Readonly<Slot<Dog>>): string { return b.held.name; }
const kennel: Slot<Puppy> = { held: new Puppy(), n: 4 };
console.log(nameOf(kennel), kennel.held.age);
