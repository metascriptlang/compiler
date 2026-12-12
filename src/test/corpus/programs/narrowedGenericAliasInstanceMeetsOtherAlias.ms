// @stdout: s7 f:x s7 f:x s7 s7 s7 f:x s7 s7 k none s7
// note: a discriminated generic alias instance whose declared value narrowed to one member at its initializer meets another alias with the same members: as a parameter, an array literal element, an index-assigned element, a rest and an explicit generic argument, through `as`, and into a non-generic alias; the build threw on its identity-less body union. A value that is not narrowed meets an alias with its members in the other order through `as`, which C reinterpreted, reading the wrong member.

@passC("-Werror=incompatible-pointer-types");

type ResA<T> = { ok: true, value: T } | { ok: false, error: string };
type ResB<T> = { ok: true, value: T } | { ok: false, error: string };
type ResC<T> = { ok: false, error: string } | { ok: true, value: T };
type ResP = { ok: true, value: int32 } | { ok: false, error: string };
type ShapeA<T> = { kind: "item", item: T } | { kind: "empty" };
type ShapeB<T> = { kind: "item", item: T } | { kind: "empty" };

function show(r: ResB<int32>): string { return r.ok ? `s${r.value}` : `f:${r.error}`; }
function showC(r: ResC<int32>): string { return r.ok ? `s${r.value}` : `f:${r.error}`; }
function showP(r: ResP): string { return r.ok ? `s${r.value}` : `f:${r.error}`; }
function take(...xs: ResB<int32>[]): string { return show(xs[0]); }
function pick<T>(x: T, xs: T[]): T { return x; }
function itemOf(s: ShapeB<string>): string { return s.kind == "item" ? s.item : "none"; }
function made(good: boolean): ResA<int32> { return good ? { ok: true, value: 7 } : { ok: false, error: "x" }; }

const ok: ResA<int32> = { ok: true, value: 7 };
const bad: ResA<int32> = { ok: false, error: "x" };
const item: ShapeA<string> = { kind: "item", item: "k" };
const empty: ShapeA<string> = { kind: "empty" };
const listed: ResB<int32>[] = [ok, bad];
const assigned: ResB<int32>[] = [bad];
assigned[0] = ok;
console.log(show(ok), show(bad), show(listed[0]), show(listed[1]), show(assigned[0]), take(ok), show(pick<ResB<int32>>(ok, listed)),
	showC(made(false) as ResC<int32>), showC(made(true) as ResC<int32>), show(ok as ResB<int32>), itemOf(item), itemOf(empty), showP(ok));
