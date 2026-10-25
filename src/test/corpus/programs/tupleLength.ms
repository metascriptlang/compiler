// @stdout: fixed:2
// @stdout: rest:2:0:1
// @stdout: field:3
// @stdout: empty:0
// @stdout: once:2:1
// @stdout: guarded:0:0
// @stdout: ctor:2:1
// note: a tuple's length is its element count, typed as the literal; a tuple-typed rest in a generic reads the length of the arguments it took, and the empty tuple has 0.
interface Holder { triple: [string, int32, boolean]; }

function fixed(t: [string, int32]): int32 { return t.length as int32; }
function count<A extends unknown[]>(...args: A): number { return args.length; }
function none(e: []): number { return e.length; }

const holder: Holder = { triple: ["a", 1, true] };
let made: int32 = 0;
function make(): [string, int32] { made += 1; return ["m", made]; }
const exact: 2 = make().length;
const guarded = (made > 100 && make().length == 2) ? 1 : 0;

console.log("fixed:" + fixed(["a", 1]).toString());
console.log("rest:" + count("a", 1).toString() + ":" + count().toString() + ":" + count(7).toString());
console.log("field:" + holder.triple.length.toString());
console.log("empty:" + none([]).toString());
console.log("once:" + exact.toString() + ":" + made.toString());
console.log("guarded:" + guarded.toString() + ":" + (made - 1).toString());
class Sized { n: int32 = make().length; }
const before = made;
const sized = new Sized();
console.log("ctor:" + sized.n.toString() + ":" + (made - before).toString());
