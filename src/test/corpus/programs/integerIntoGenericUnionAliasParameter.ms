// @stdout: n7 n8 L n9 n10 T
// note: an integer passed where a generic callee's parameter is an instance of a generic union alias (`NodeB<number>` for `type NodeB<T> = T | Leaf`) widens into the alias's number member, as a literal and as an `int32` value, from a concrete and a generic caller, through a two- and a three-member alias, as it does into a plain `number | Leaf`; C passed the integer's address as the union.

@passC("-Werror=incompatible-pointer-types");

class Leaf { id: int32 = 0; }
class Twig { size: int32 = 0; }
type NodeB<T> = T | Leaf;
type Tree<T> = Leaf | Twig | T;

function show<T>(v: NodeB<T>): string { return typeof v == "number" ? `n${v}` : "L"; }
function kind<T>(t: Tree<T>): string { return typeof t == "number" ? `n${t}` : t instanceof Twig ? "T" : "L"; }
function relay<T>(i: int32): string { return show<number>(i); }

const i: int32 = 8;
console.log(show<number>(7), show<number>(i), show<number>(new Leaf()), kind<number>(9), relay<string>(10), kind<number>(new Twig()));
