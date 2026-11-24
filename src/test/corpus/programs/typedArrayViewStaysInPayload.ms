// @stdout: in 3 1 | start Start offset 5 is outside the bounds of the buffer | length Invalid typed array length: 3 | fraction Start offset 0.5 is outside the bounds of the buffer | negative Invalid typed array length: -1 | nan Invalid typed array length: NaN | align start offset of TypedArray should be a multiple of 8 | wide Invalid typed array length: 4 | wide-in 3 8 | store Invalid typed array length: 50
// @skip-js: TypedArray is the host's abstract class on JS and no global there, so a direct subclass cannot be declared
// @skip-raiser: the raiser has no function-table entry for TypedArray's constructor called from a user subclass
// note: TypedArray's constructor is exported, so a direct subclass reaches it with any offset and length; it refuses a view that leaves its payload or misaligns its elements with the RangeError the public constructors give, because a view's span trusts those fields.
import { TypedArray } from "std/core/typed";

class Bytes extends TypedArray<uint8> {
	constructor(offset: number, length: number) { super([1, 2, 3, 4], null, offset, length); }
}
class Doubles extends TypedArray<float64> {
	constructor(store: ArrayBuffer, offset: number, length: number) { super([], store, offset, length); }
}
class Shared extends TypedArray<uint8> {
	constructor(store: ArrayBuffer, length: number) { super(new Array<uint8>(100), store, 0, length); }
}

function attempt(label: string, make: () => string): string {
	try { return `${label} ${make()}`; } catch (e) { return `${label} ${(e as Error).message}`; }
}

const rows = [
	attempt("in", () => { const v = new Bytes(1, 3); return `${v.length} ${v.byteOffset}`; }),
	attempt("start", () => `${new Bytes(5, 0).length}`),
	attempt("length", () => `${new Bytes(2, 3).length}`),
	attempt("fraction", () => `${new Bytes(0.5, 1).length}`),
	attempt("negative", () => `${new Bytes(0, -1).length}`),
	attempt("nan", () => `${new Bytes(0, NaN).length}`),
	attempt("align", () => `${new Doubles(new ArrayBuffer(32), 4, 1).length}`),
	attempt("wide", () => `${new Doubles(new ArrayBuffer(32), 8, 4).length}`),
	attempt("wide-in", () => { const v = new Doubles(new ArrayBuffer(32), 8, 3); return `${v.length} ${v.byteOffset}`; }),
	attempt("store", () => `${new Shared(new ArrayBuffer(8), 50).length}`),
];
console.log(rows.join(" | "));
