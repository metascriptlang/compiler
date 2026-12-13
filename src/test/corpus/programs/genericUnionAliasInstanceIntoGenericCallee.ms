// @stdout: 1 1 2 2 n7 L n8
// note: a value of one generic union alias meeting a generic callee whose parameter is another alias with the same members, instantiated alike, is converted into that alias's carrier, from a generic and from a concrete caller, for struct members and for a class member; C passed the argument's own carrier.

@passC("-Werror=incompatible-pointer-types");

struct Click { x: int32 }
struct Key { code: int32 }
class Leaf { id: int32 = 0; }
type EvA<T> = Click | Key | T;
type EvB<T> = Click | Key | T;
type NodeA<T> = T | Leaf;
type NodeB<T> = T | Leaf;

function take<T>(e: EvB<T>): int32 { return 1; }
function pass<T>(e: EvA<T>): int32 { return take<T>(e); }
function passConcrete(e: EvA<string>): int32 { return take<string>(e); }
function bump<T>(e: EvB<T>): int32 { return 2; }

function show<T>(v: NodeB<T>): string { return typeof v == "number" ? `n${v}` : "L"; }
function relay<T>(v: NodeA<T>): string { return show<T>(v); }
function relayConcrete(v: NodeA<number>): string { return show<number>(v); }

function leaf(id: int32): Leaf { const l = new Leaf(); l.id = id; return l; }

const s: EvA<string> = "s";
const seven: NodeA<number> = 7;
const three: NodeA<number> = leaf(3);
console.log(pass<string>(s), passConcrete(s), bump<string>(s), bump<Key>({ code: 1 }), relay<number>(seven), relayConcrete(three), relayConcrete(8));
