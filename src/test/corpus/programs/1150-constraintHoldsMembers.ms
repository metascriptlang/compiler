// @stdout: 7 3 2 3
// @stdout: abc 3 2
// @stdout: 5:ab 4:wxyz
// @stdout: 6 6
// note: a type argument satisfies an object-shaped constraint by holding its members, by name with a fitting type: a string and an array through their length, a struct, an object literal and a class through their fields, and a named interface. Same output on every lane.
struct W { length: number; }
interface HasLength { length: number; }
class Named {
	length: number;
	name: string;
	constructor(length: number, name: string) { this.length = length; this.name = name; }
}
function len<T extends { length: number }>(a: T): number { return a.length; }
function longest<T extends { length: number }>(a: T, b: T): T { return a.length >= b.length ? a : b; }
function lenOf<T extends HasLength>(a: T): number { return a.length; }
function tag<T extends { length: number; name: string }>(a: T): string { return `${a.length}:${a.name}`; }
const w: W = { length: 7 };
console.log(`${len(w)} ${len({ length: 3 })} ${len([1, 2])} ${len("abc")}`);
console.log(`${longest("abc", "a")} ${longest([1, 2, 3], [1]).length} ${lenOf([1, 2])}`);
console.log(`${tag(new Named(5, "ab"))} ${tag({ length: 4, name: "wxyz" })}`);
console.log(`${lenOf(w) - 1} ${lenOf(new Named(6, "n"))}`);
