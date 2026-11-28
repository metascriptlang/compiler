// @stdout: n7 n7 circle2 square3 6
// @stdout: disk2 n7 textx disk3
// note: a kept `{…} satisfies T` value reaches an extension function whose `this` is Readonly<T> (on the value, on a copy of it and on a generic Box<number>) and an overloaded function whose parameter is Readonly<T> as a named value does, with the overload line accepted by tsc 5.9.2 and printing node's line and the extension line having no node twin because method syntax is MetaScript-only.
type Item = { id: string | number; label: string | null };
const it = { id: 7, label: "x" } satisfies Item;
function heldLabel(this x: Readonly<Item>): string { return typeof x.id == "number" ? "n" + x.id : "s" + x.id; }
interface Disk { kind: "circle" | "square"; size: number }
function disk(this d: Readonly<Disk>): string { return d.kind + d.size; }
interface Box<T> { v: T }
function unbox<T>(this b: Readonly<Box<T>>): T { return b.v; }
const heldCopy = it;
const named: Disk = { kind: "square", size: 3 };
console.log(it.heldLabel(), heldCopy.heldLabel(), ({ kind: "circle", size: 2 } satisfies Disk).disk(), named.disk(), ({ v: 5 } satisfies Box<number>).unbox() + 1);

function measure(d: Readonly<Disk>): string;
function measure(i: Readonly<Item>): string;
function measure(s: string): string;
function measure(x: Readonly<Disk> | Readonly<Item> | string): string {
	if (typeof x == "string") return "text" + x;
	return "kind" in x ? "disk" + x.size : typeof x.id == "number" ? "n" + x.id : "s" + x.id;
}
console.log(measure({ kind: "circle", size: 2 } satisfies Disk), measure(it), measure("x"), measure(named));
