// @stdout: local true true
// @stdout: field true true
// @stdout: module true true true
// @stdout: generic true true true
// @stdout: assigned 2 4 6
// note: a value struct `| null` initialised with `null` is absent at a local, a field and module scope (a `const`, a `let` and an exported `const`), for a plain and a generic struct, and takes a value afterwards. Same output on every backend.

struct VP { a: int32; b: int32 }
struct GB<T> { a: T; b: int32 }

const moduleConst: VP | null = null;
let moduleLet: VP | null = null;
export const moduleExported: VP | null = null;
const genericConst: GB<int32> | null = null;
let genericLet: GB<string> | null = null;
const genericExported: GB<int32> | null = null;

class Holder {
	vp: VP | null = null;
	gb: GB<int32> | null = null;
}

function absentNow(): VP | null { return null; }

const local: VP | null = null;
console.log("local", local == null, absentNow() == null);

const holder = new Holder();
console.log("field", holder.vp == null, holder.gb == null);
console.log("module", moduleConst == null, moduleLet == null, moduleExported == null);
console.log("generic", genericConst == null, genericLet == null, genericExported == null);

moduleLet = { a: 1, b: 2 };
holder.vp = { a: 3, b: 4 };
genericLet = { a: "x", b: 6 };
console.log("assigned", moduleLet!.b, holder.vp!.b, genericLet!.b);
