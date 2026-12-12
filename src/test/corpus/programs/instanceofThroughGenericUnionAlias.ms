// @stdout: n7 L1 s8 L2 T3 L4 v L5 null n
// note: `v instanceof C` on a parameter typed as an instance of a generic union alias (`NodeB<T> = T | Leaf`) tests the member the union holds, from a generic and a concrete parameter, through a three-member alias and a nullable one, as it does on a plain `T | Leaf`; C passed the union struct where a class pointer was expected.

@passC("-Werror=incompatible-pointer-types");

class Leaf { id: int32 = 0; }
class Twig { size: int32 = 0; }
type NodeB<T> = T | Leaf;
type Tree<T> = Leaf | Twig | T;

function show<T>(v: NodeB<T>): string { return v instanceof Leaf ? `L${v.id}` : `n${v}`; }
function showConcrete(v: NodeB<string>): string { return v instanceof Leaf ? `L${v.id}` : `s${v}`; }
function kind<T>(t: Tree<T>): string {
	if (t instanceof Twig) return `T${t.size}`;
	if (t instanceof Leaf) return `L${t.id}`;
	return "v";
}
function maybe<T>(v: NodeB<T> | null): string { return v instanceof Leaf ? `L${v.id}` : v == null ? "null" : "n"; }

function leaf(id: int32): Leaf { const l = new Leaf(); l.id = id; return l; }
function twig(size: int32): Twig { const t = new Twig(); t.size = size; return t; }

const seven: number = 7;
const nine: number = 9;
const six: number = 6;
console.log(show<number>(seven), show<number>(leaf(1)), showConcrete("8"), showConcrete(leaf(2)), kind<number>(twig(3)), kind<number>(leaf(4)), kind<number>(nine), maybe<number>(leaf(5)), maybe<number>(null), maybe<number>(six));
