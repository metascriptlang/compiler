// @stdout: 1 1 2 3 4 5 6
// note: two generic union aliases with the same members, instantiated with the same argument, are two carriers in C. A value of one meeting the other as a parameter, return, local or pushed element is converted into the other's carrier; into an anonymous union of the same members it is converted too, and into its own alias it passes as is.

@passC("-Werror=incompatible-pointer-types");

struct Click { x: int32 }
struct Key { code: int32 }
type EvA<T> = Click | Key | T;
type EvB<T> = Click | Key | T;

function take(e: EvB<string>): int32 { return 1; }
function passOn(e: EvA<string>): int32 { return take(e); }
function back(e: EvA<string>): EvB<string> { return e; }
function anon(e: Click | Key | string): int32 { return 2; }
function same(e: EvA<string>): int32 { return 3; }

const s: EvA<string> = "s";
const b: EvB<string> = s;
const arr: EvB<string>[] = [];
arr.push(s);
const r = back(s);
console.log(passOn(s), take(b), anon(s), same(s), typeof r == "string" ? 4 : 0, arr.length + 4, typeof b == "string" ? 6 : 0);
