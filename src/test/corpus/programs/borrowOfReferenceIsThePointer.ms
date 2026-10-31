// @stdout: true true 1 3 1 5 1 1 3 true
// note: a Borrow of a class or an array reference is the reference itself: the view a callee returns from its first parameter is the caller's object, identical to it in every lane. Under --danger the view was once the address of the callee's parameter slot, gone after the return.
class Box { n: int32 = 1; }
function mine(this a: Box): Borrow<Box> { return a; }
function mineArr(this a: int32[]): Borrow<int32[]> { return a; }
function readN(b: Borrow<Box>): int32 { return b.n; }
function len(b: Borrow<int32[]>): int32 { return b.length + b[1]; }
function pass(b: Borrow<Box>): int32 { return readN(b); }
const a = new Box();
const xs: int32[] = [1, 2, 3];
const lb: Borrow<Box> = a;
const la: Borrow<int32[]> = xs;
console.log(`${a.mine() === a} ${xs.mineArr() === xs} ${a.mine().n} ${xs.mineArr().length} ${readN(a)} ${len(xs)} ${pass(a)} ${lb.n} ${la.length} ${lb === a}`);
