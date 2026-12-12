// A BitSet<E> reads and writes as the JSON array of its member names in ordinal order: a
// plain field, an empty and a full set, a set inside a nested struct and as an array
// element, a set at the top level and a set over 65 members, through JSON.stringify and
// JSON.parse<T>, the strict and the lenient macro; an unknown name, a wrong kind and an
// ordinal are refused naming the element.
//
// @stdout: {"flags":["A","B"]}
// @stdout: {"flags":[]}
// @stdout: {"flags":["A","B","C","D"]}
// @stdout: {"h":{"flags":["A","B"]},"many":[["A","D"],[]]}
// @stdout: ["B","D"]
// @stdout: {"big":["M0","M64"]}
// @stdout: round {"flags":["A","B"]}
// @stdout: round {"flags":[]}
// @stdout: round {"h":{"flags":["C"]},"many":[["A","D"],[]]}
// @stdout: round ["B","D"]
// @stdout: round {"big":["M1","M63","M64"]}
// @stdout: field 'flags[1]': 'Z' is not a member of Flag
// @stdout: field 'flags': expected array, got string
// @stdout: field 'flags[0]': expected Flag member name, got int
// @stdout: strict {A, B} 0 true
// @stdout: lenient {A, B}
// @exit: 0

import { jsonValueToStruct, jsonValueToStructE, jsonValueOf, jsonStringify, parseJson } from "std/serialize/json";

enum Flag { A, B, C, D }
enum Big { M0, M1, M2, M3, M4, M5, M6, M7, M8, M9, M10, M11, M12, M13, M14, M15, M16, M17, M18, M19, M20, M21, M22, M23, M24, M25, M26, M27, M28, M29, M30, M31, M32, M33, M34, M35, M36, M37, M38, M39, M40, M41, M42, M43, M44, M45, M46, M47, M48, M49, M50, M51, M52, M53, M54, M55, M56, M57, M58, M59, M60, M61, M62, M63, M64 }

struct Holder { flags: BitSet<Flag>; }
struct Outer { h: Holder; many: BitSet<Flag>[]; }
struct BigHolder { big: BitSet<Big>; }

function round<T>(text: string): void {
	const back = JSON.parse<T>(text);
	console.log(back.ok && JSON.stringify(back.value) == text ? "round " + text : "broken " + (back.ok ? JSON.stringify(back.value) : back.error));
}

function refused<T>(text: string): void {
	const back = JSON.parse<T>(text);
	console.log(back.ok ? "accepted" : back.error);
}

const h: Holder = { flags: (3 as uint8) as BitSet<Flag> };
console.log(jsonStringify(h));
const none: Holder = { flags: 0 as BitSet<Flag> };
console.log(JSON.stringify(none));
const all: Holder = { flags: Flag.A | Flag.B | Flag.C | Flag.D };
console.log(JSON.stringify(all));
const o: Outer = { h: h, many: [Flag.A | Flag.D, 0 as BitSet<Flag>] };
console.log(JSON.stringify(o));
const s: BitSet<Flag> = Flag.D | Flag.B;
console.log(JSON.stringify(s));
const big: BigHolder = { big: Big.M0 | Big.M64 };
console.log(JSON.stringify(big));

round<Holder>(`{"flags":["A","B"]}`);
round<Holder>(`{"flags":[]}`);
round<Outer>(`{"h":{"flags":["C"]},"many":[["A","D"],[]]}`);
round<BitSet<Flag>>(`["B","D"]`);
round<BigHolder>(`{"big":["M1","M63","M64"]}`);
refused<Holder>(`{"flags":["A","Z"]}`);
refused<Holder>(`{"flags":"A"}`);
refused<Holder>(`{"flags":[1]}`);

const pv = parseJson(`{"flags":["A","B"]}`);
if (pv.ok) {
	const errs: string[] = [];
	const w: Holder | null = null;
	const e: Holder = jsonValueToStructE(pv.value, w, errs, "h");
	console.log("strict " + e.flags.toString() + " " + errs.length + " " + (e.flags == h.flags));
	const lenient: Holder = jsonValueToStruct(pv.value, null as Holder | null);
	console.log("lenient " + lenient.flags.toString());
}
