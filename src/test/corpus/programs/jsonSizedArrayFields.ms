// A fixed-size array field T[N] reads from a JSON array of exactly N elements and writes as one:
// numbers, enum members, structs, strings, an empty T[0] and an array of fixed-size arrays round-trip
// through JSON.stringify and JSON.parse<T>; a wrong length, a wrong kind and a bad element are refused
// naming the field or the element; the lenient macro and CBOR read the same shapes.
//
// @stdout: {"w":[1.5,2,3,4],"n":1}
// @stdout: round {"w":[1.5,2,3,4],"n":1}
// @stdout: round {"tints":["Blue","Red"],"ps":[{"x":1,"y":2},{"x":3,"y":4}],"names":["a","b","c"],"flags":[]}
// @stdout: round {"rows":[[1,2],[3,4],[5,6]]}
// @stdout: field 'w': expected 4 elements, got 3
// @stdout: field 'w': expected 4 elements, got 5
// @stdout: field 'w': expected array, got string
// @stdout: field 'w[1]': expected number, got string
// @stdout: field 'flags': expected 0 elements, got 1
// @stdout: field 'tints[1]': 'Pink' is not a member of Tint; field 'ps[1].y': expected int, got null
// @stdout: lenient 4 7
// @stdout: cbor {"tints":["Green","Blue"],"ps":[{"x":5,"y":6},{"x":7,"y":8}],"names":["p","q","r"],"flags":[]}
// @exit: 0

import { jsonValueToStruct, jsonValueOf, jsonStringify, parseJson } from "std/serialize/json";
import { cborEncode, decode, cborValueToStruct, cborInt } from "std/serialize/cbor";

enum Tint { Red, Green, Blue }
struct P { x: int32; y: int32; }
struct W { w: float32[4]; n: int32; }
struct Mixed { tints: Tint[2]; ps: P[2]; names: string[3]; flags: boolean[0]; }
struct Many { rows: uint8[2][]; }

function round<T>(text: string): void {
	const back = JSON.parse<T>(text);
	console.log(back.ok && JSON.stringify(back.value) == text ? "round " + text : "broken " + (back.ok ? JSON.stringify(back.value) : back.error));
}

function refused<T>(text: string): void {
	const back = JSON.parse<T>(text);
	console.log(back.ok ? "accepted " + JSON.stringify(back.value) : back.error);
}

const a: W = { w: [1.5, 2.0, 3.0, 4.0], n: 1 };
console.log(jsonStringify(a));
round<W>(`{"w":[1.5,2,3,4],"n":1}`);
round<Mixed>(`{"tints":["Blue","Red"],"ps":[{"x":1,"y":2},{"x":3,"y":4}],"names":["a","b","c"],"flags":[]}`);
round<Many>(`{"rows":[[1,2],[3,4],[5,6]]}`);
refused<W>(`{"w":[1,2,3],"n":1}`);
refused<W>(`{"w":[1,2,3,4,5],"n":1}`);
refused<W>(`{"w":"x","n":1}`);
refused<W>(`{"w":[1,"b",3,4],"n":1}`);
refused<Mixed>(`{"tints":["Blue","Red"],"ps":[{"x":1,"y":2},{"x":3,"y":4}],"names":["a","b","c"],"flags":[true]}`);
refused<Mixed>(`{"tints":["Blue","Pink"],"ps":[{"x":1,"y":2},{"x":3}],"names":["a","b","c"],"flags":[]}`);

const pv = parseJson(`{"w":[1,2,3,4],"n":7}`);
if (pv.ok) {
	const lenient: W = jsonValueToStruct(pv.value, null as W | null);
	console.log("lenient " + lenient.w[3] + " " + lenient.n);
}
const m: Mixed = { tints: [Tint.Green, Tint.Blue], ps: [{ x: 5, y: 6 }, { x: 7, y: 8 }], names: ["p", "q", "r"], flags: [] };
const r = decode(cborEncode(m));
const mb: Mixed = cborValueToStruct(r.ok ? r.value : cborInt(0), null as Mixed | null);
console.log("cbor " + JSON.stringify(mb));
