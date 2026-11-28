// @stdout: 14 X
// @stdout: 82
// @stdout: got x PLAIN 8
// @stdout: n7 A:- B:see docs
// @stdout: 9 n8
// @stdout: 8
// @stdout: 4 1
// @stdout: s 8
// @stdout: 5
// @stdout: 12
// @stdout: 6
// @stdout: 6 1
// @stdout: 16 1 circle 6
// @stdout: 1 2 3
// @stdout: 14 x
// @stdout: 4 7 x 5
// note: `{…} satisfies T` keeps the member each field of T holds, so a read takes that member, an object rest copies the remaining fields in T's layout, a store is checked against it and written in T's layout, and a copy into a writable T still stores its own member; accepted by tsc 5.9.2 and printing node's lines.
type Item = { id: string | number; label: string | null };
const it = { id: 7, label: "x" } satisfies Item;
console.log(it.id * 2, it.label.toUpperCase());

type Mode = "dev" | "prod";
interface Config { mode: Mode; port: number }
const part = { port: 81 } satisfies Partial<Config>;
console.log(part.port + 1);

interface ErrorData { name: string; title: string; message?: string | ((p: string) => string); hint?: string }
const withFn = { name: "A", title: "t", message: (p: string) => "got " + p } satisfies ErrorData;
const withText = { name: "B", title: "t", message: "plain", hint: "see docs" } satisfies ErrorData;
console.log(withFn.message("x"), withText.message.toUpperCase(), withText.hint.length);

function show(x: Readonly<Item>): string { return typeof x.id == "number" ? "n" + x.id : "s" + x.id; }
function title(e: Readonly<ErrorData>): string { return e.name + ":" + (e.hint ?? "-"); }
console.log(show(it), title(withFn), title(withText));

it.id = 8;
console.log(it.id + 1, show(it));

interface Limits { max: number | null; min?: number }
const lim = { max: 10, min: 2 } satisfies Limits;
console.log(lim.max - lim.min);

interface Node2 { next: { v: number } | null; tag: string | number }
const n2 = { next: { v: 3 }, tag: "t" } satisfies Node2;
console.log(n2.next.v + 1, n2.tag.length);

const copy: Item = { ...it };
copy.id = "s";
console.log(copy.id, it.id);

function pick(): number { const local = { id: 2.5, label: null } satisfies Item; return local.id * 2; }
console.log(pick());

function early(): number { return late.id * 3; }
const late = { id: 4, label: null } satisfies Item;
console.log(early());
late.id += 1;
late.id++;
console.log(late.id);
const frozen = { id: 5, label: "f" } as const satisfies Item;
console.log(frozen.id + 1, frozen.label.length);

const { id: did, label: dlabel = "none" } = it;
const { kind: dkind, id: dsid } = { kind: "circle", id: 3 } satisfies { kind: "circle" | "square"; id: string | number };
console.log(did * 2, dlabel.length, dkind, dsid * 2);

interface Inner2 { kind: "a" | "b"; n: number }
interface Outer3 { next: Inner2 | null; alt: Inner2 | string }
const nest = { next: { kind: "a", n: 1 }, alt: { kind: "b", n: 3 } } satisfies Outer3;
const nextCopy: Inner2 = nest.next;
const altCopy: Inner2 = nest.alt;
console.log(nextCopy.n, nest.next.n + 1, altCopy.n);

const fresh = { id: 7, label: "x" } satisfies Item;
const { id: restId, ...rest } = fresh;
console.log(restId * 2, rest.label);
type Item3 = { id: string | number; label: string | null; n: number; tag: string | number };
const three = { id: 7, label: "x", n: 4, tag: 5 } satisfies Item3;
const { n: threeN, ...rest3 } = three;
console.log(threeN, rest3.id, rest3.label, rest3.tag);
