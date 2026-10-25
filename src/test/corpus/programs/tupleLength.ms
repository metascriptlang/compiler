// @stdout: fixed:2
// @stdout: optional:1:2
// @stdout: rest:2:0:1
// @stdout: field:3
// @stdout: empty:0
// note: a tuple's length is its element count, typed as the literal (or the union of literals when elements are
// optional); a tuple-typed rest in a generic reads the length of the arguments it took, and the empty tuple has 0.
interface Holder { triple: [string, int32, boolean]; }

function fixed(t: [string, int32]): int32 { return t.length as int32; }
function count<A extends unknown[]>(...args: A): number { return args.length; }
function none(e: []): number { return e.length; }

const short: [string, int32?] = ["a"];
const full: [string, int32?] = ["a", 1];
const holder: Holder = { triple: ["a", 1, true] };
const optionalLength: 1 | 2 = short.length;
const fixedLength: 2 = full.length as 2;

console.log("fixed:" + fixed(["a", 1]).toString());
console.log("optional:" + short.length.toString() + ":" + full.length.toString());
console.log("rest:" + count("a", 1).toString() + ":" + count().toString() + ":" + count(7).toString());
console.log("field:" + holder.triple.length.toString());
console.log("empty:" + none([]).toString());
