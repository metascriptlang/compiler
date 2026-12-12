// @stdout: 3 null 1 6 9 null
// note: a generic union alias parameter (`Res<T>`, `Wrap<T>`, `U<T> = T | string`) infers T from an argument that is not an instance of the same alias (a member the declaration narrowed to, a primitive, a plain union), as it does from an instance of the alias itself; the checker refused with `cannot instantiate: 'T'`.

type Res<T> = { ok: true, value: T } | { ok: false, error: string };
type Wrap<T> = { inner: T } | { none: true };
type U<T> = T | string;

function okOf<T>(r: Res<T>): T | null { return r.ok ? r.value : null; }
function innerOf<T>(w: Wrap<T>): T | null { return "inner" in w ? w.inner : null; }
function numberOf<T>(u: U<T>): T | null { return typeof u == "string" ? null : u; }
function viaGeneric<T>(w: Wrap<T>): T | null { return innerOf(w); }
function plain(u: int32 | string): string { const v = numberOf(u); return `${v}`; }

const r: Res<int32> = { ok: true, value: 3 };
const f: Res<int32> = { ok: false, error: "x" };
const w: Wrap<int32> = { inner: 1 };
const u: U<int32> = 6;
const n: Wrap<int32> = { none: true };
console.log(okOf(r), okOf<int32>(f), innerOf(w), numberOf(u), plain(9), viaGeneric<int32>(n));
