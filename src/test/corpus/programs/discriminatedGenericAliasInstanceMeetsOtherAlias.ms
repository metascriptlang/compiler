// @stdout: s7 f:x s7 f:x s7 k none s7 null
// note: two discriminated generic aliases with the same members, instantiated alike, are two carriers in C. A value of one meeting the other as the parameter of a concrete or a generic callee, as a local, or under `| null`, is converted into the other's carrier, for a boolean and a string discriminant; C passed the argument's own carrier.

@passC("-Werror=incompatible-pointer-types");

type ResA<T> = { ok: true, value: T } | { ok: false, error: string };
type ResB<T> = { ok: true, value: T } | { ok: false, error: string };
type ShapeA<T> = { kind: "item", item: T } | { kind: "empty" };
type ShapeB<T> = { kind: "item", item: T } | { kind: "empty" };

function showC(r: ResB<int32>): string { return r.ok ? `s${r.value}` : `f:${r.error}`; }
function relayC(r: ResA<int32>): string { return showC(r); }
function showG<T>(r: ResB<T>): string { return r.ok ? `s${r.value}` : `f:${r.error}`; }
function relayG<T>(r: ResA<T>): string { return showG<T>(r); }
function kept(r: ResA<int32>): ResB<int32> { const b: ResB<int32> = r; return b; }
function showN(r: ResB<int32> | null): string { return r == null ? "null" : showC(r); }
function relayN(r: ResA<int32> | null): string { return showN(r); }
function itemOf(s: ShapeB<string>): string { return s.kind == "item" ? s.item : "none"; }
function relayShape(s: ShapeA<string>): string { return itemOf(s); }

const ok: ResA<int32> = { ok: true, value: 7 };
const bad: ResA<int32> = { ok: false, error: "x" };
const item: ShapeA<string> = { kind: "item", item: "k" };
const empty: ShapeA<string> = { kind: "empty" };
console.log(relayC(ok), relayC(bad), relayG<int32>(ok), relayG<int32>(bad), showC(kept(ok)), relayShape(item), relayShape(empty), relayN(ok), relayN(null));
