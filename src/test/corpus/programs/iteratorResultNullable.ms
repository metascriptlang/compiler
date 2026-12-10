// @stdout: local true 7 true
// @stdout: null true true
// @stdout: field true 7 true
// @stdout: return true true 7 false
// @stdout: text a true
// @stdout: iterator true 1
// note: `IteratorResult<T> | null` and `Iterator<T> | null` are `T | null` over a value struct: a local takes a call result or null, a field and a return carry either, and `== null` and a narrowed read test the carrier's presence, as for a user struct. Same output on every backend.

function mk(): IteratorResult<int32> { return { value: 7, done: true }; }
function mkText(): IteratorResult<string> { return { value: "a", done: false }; }
function pick(present: boolean): IteratorResult<int32> | null { return present ? mk() : null; }
function none(): IteratorResult<int32> | null { return null; }
function* one(): Generator<int32> { yield 1; }

class Slot { r: IteratorResult<int32> | null = null; }

let present = true;
const fromCall: IteratorResult<int32> | null = present ? mk() : null;
console.log("local", fromCall != null, fromCall != null ? fromCall.value : -1, fromCall != null && fromCall.done);

const fromNull: IteratorResult<int32> | null = null;
console.log("null", fromNull == null, none() == null);

const slot = new Slot();
const before = slot.r == null;
slot.r = mk();
console.log("field", before, slot.r != null ? slot.r.value : -1, slot.r != null);

const yes = pick(true);
const no = pick(false);
console.log("return", yes != null, no == null, yes != null ? yes.value : -1, no != null);

let text: IteratorResult<string> | null = null;
text = mkText();
console.log("text", text != null ? text.value : "none", text != null && !text.done);

let it: Iterator<int32> | null = null;
const absent = it == null;
it = one();
console.log("iterator", absent, it != null ? it.next().value : -1);
