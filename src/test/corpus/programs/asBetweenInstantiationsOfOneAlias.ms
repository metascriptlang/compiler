// @exit: 1
// @stdout: plain e1
// @stdout: flat e2
// @stdout: nested e3
// @stdout: open s4
// @stdout: distinct 7
// @stdout: member '{ ok: false; error: string; } | { ok: true; value: Q; }' is not accessible for type
// note: `as` between two instantiations of one union alias with other type arguments re-tags by member, as between two plain unions: a held member the target also has converts, one it lacks stops the program (tsc reads it as `undefined`). Arguments equal up to distinct read in place.
struct P { x: int32; }
struct Q { y: string; }
type D = distinct P;
type RA = { ok: true, value: P } | { ok: false, error: string };
type RQ = { ok: true, value: Q } | { ok: false, error: string };
type ResA<T> = { ok: true, value: T } | { ok: false, error: string };
type Open<T> = T | string;

function plainErr(): RA { return { ok: false, error: "e1" }; }
function failed(e: string): ResA<P> { return { ok: false, error: e }; }
function held(): ResA<P> { return { ok: true, value: { x: 7 } }; }
function nested(): ResA<ResA<P>> { return { ok: false, error: "e3" }; }
function open(): Open<P> { return "s4"; }

const plain = plainErr() as RQ;
console.log("plain " + (plain.ok ? "ok" : plain.error));
const flat = failed("e2") as ResA<Q>;
console.log("flat " + (flat.ok ? "ok" : flat.error));
const deep = nested() as ResA<ResA<Q>>;
console.log("nested " + (deep.ok ? "ok" : deep.error));
const text = open() as Open<Q>;
console.log("open " + (typeof text == "string" ? text : "q"));
const kept = held();
const same = kept as ResA<D>;
console.log("distinct " + (same.ok ? `${(same.value as P).x}` : same.error));
const lost = held() as ResA<Q>;
console.log("unreached " + (lost.ok ? lost.value.y : lost.error));
