import { BoundaryKind } from "./boundaryKinds";
import { BoundaryErrorClass, BoundaryLeaf, STD_ERROR_LEAVES, leafLiteral } from "./manifest";

export function quoted(s: string): string {
	return "\"" + s.replaceAll("\\", "\\\\").replaceAll("\"", "\\\"") + "\"";
}

function jsFromWire(kind: BoundaryKind, expr: string): string {
	return match (kind) {
		BoundaryKind.Bool => `${expr} !== 0`,
		BoundaryKind.I8 => `(${expr} << 24) >> 24`,
		BoundaryKind.I16 => `(${expr} << 16) >> 16`,
		BoundaryKind.U8 => `${expr} & 255`,
		BoundaryKind.U16 => `${expr} & 65535`,
		BoundaryKind.U32 => `${expr} >>> 0`,
		BoundaryKind.U64 => `BigInt.asUintN(64, ${expr})`,
		BoundaryKind.String
			| BoundaryKind.I32
			| BoundaryKind.I64
			| BoundaryKind.F32
			| BoundaryKind.F64 => expr,
		_ => {
			throw new Error("internal: an error class carries a field of boundary kind " + BoundaryKind[kind]);
		},
	};
}

function errorReadValue(leaf: BoundaryLeaf): string {
	if (leaf.error == true) return leaf.nullable ? "r.ne()" : "r.e()";
	if (leaf.nullable) return `r.z((x) => ${jsFromWire(leaf.kind, "x")})`;
	return jsFromWire(leaf.kind, "r.v()");
}

function errorWireOf(kind: BoundaryKind): string {
	if (kind == BoundaryKind.String) return "s";
	if (kind == BoundaryKind.I64 || kind == BoundaryKind.U64) return "j";
	if (kind == BoundaryKind.F32 || kind == BoundaryKind.F64) return "d";
	return "i";
}

function errorWriteLeaf(leaf: BoundaryLeaf, v: string): string {
	if (leaf.error == true) return `w.e(${v});`;
	const wire = errorWireOf(leaf.kind);
	const zero = leaf.kind == BoundaryKind.String ? "\"\"" : wire == "j" ? "0n" : "0";
	const wired = (x: string): string => leaf.kind == BoundaryKind.Bool ? `(${x} ? 1 : 0)` : x;
	if (!leaf.nullable) return `w.${wire}(${wired(v)});`;
	return `w.i(${v} == null ? 0 : 1); w.${wire}(${wired(`(${v} ?? ${zero})`)});`;
}

function errorEntryLines(ref: string, leaves: BoundaryLeaf[]): string[] {
	const values = leaves.map((leaf) => errorReadValue(leaf));
	const writes = leaves.map((leaf) => errorWriteLeaf(leaf, `e.${leaf.path.join(".")}`));
	return [
		`\t\t{ c: ${ref}, rd: (r, o) => Object.assign(o, ${leafLiteral(leaves, values, 0)}), wr: (w, e) => { ${writes.join(" ")} } },`,
	];
}

function errorGlueLines(classes: BoundaryErrorClass[]): string[] {
	const stdWrite = "(w, e) => { w.s(String(e?.message ?? e)); w.s(String(e?.name ?? \"Error\")); }";
	const stdValues = STD_ERROR_LEAVES.map((leaf) => errorReadValue(leaf));
	const lines = [
		"const __msbEx = [];",
		"function __msbExRead() {",
		"\tconst a = __msbEx.splice(0, __msbEx.length);",
		"\tlet k = 0;",
		"\treturn {",
		"\t\tv() { return a[k++]; },",
		"\t\tz(f) { const g = a[k++]; const x = a[k++]; return g !== 0 ? f(x) : null; },",
		"\t\te() { k++; return __msbErrNext(this); },",
		"\t\tne() { return a[k++] !== 0 ? __msbErrNext(this) : null; },",
		"\t};",
		"}",
		"function __msbErrNext(r) {",
		"\tconst k = r.v();",
		"\tconst t = __msbErrs()[k];",
		"\tif (t === undefined) throw new Error(\"internal: wasm sent an error of class \" + k + \" that the glue has no entry for\");",
		"\treturn t.rd(r, t.c === null ? new Error() : Object.create(t.c.prototype));",
		"}",
		"let __msbErrT = null;",
		"function __msbErrs() {",
		"\treturn __msbErrT ??= [",
		`\t\t{ c: null, rd: (r, o) => Object.assign(o, ${leafLiteral(STD_ERROR_LEAVES, stdValues, 0)}), wr: ${stdWrite} },`,
	];
	for (const cls of classes) {
		if (cls.jsRef == "") {
			throw new Error(`internal: error class '${cls.name}' of '${cls.modulePath}' has no JS name`);
		}
		for (const l of errorEntryLines(cls.jsRef, cls.leaves)) lines.push(l);
	}
	for (const l of [
		"\t];",
		"}",
		"const __msbW = {",
		"\ti(v) { __msbMod._msb_exw_i(v); },",
		"\tj(v) { __msbMod._msb_exw_j(v); },",
		"\td(v) { __msbMod._msb_exw_d(v); },",
		"\ts(v) { const p = __msbEncOwned(v); __msbMod._msb_exw_s(p, __msbLen); },",
		"\te(v) { if (v == null) { this.i(0); return; } this.i(1); __msbErrPut(v); },",
		"};",
		"function __msbErrPut(e) {",
		"\tconst t = __msbErrs();",
		"\tlet k = 0;",
		"\tif (e !== null && typeof e === \"object\") {",
		"\t\tfor (let p = Object.getPrototypeOf(e); p !== null && k === 0; p = Object.getPrototypeOf(p)) {",
		"\t\t\tfor (let i = 1; i < t.length; i++) if (t[i].c.prototype === p) { k = i; break; }",
		"\t\t}",
		"\t}",
		"\t__msbW.i(k);",
		"\tt[k].wr(__msbW, e);",
		"}",
		"function __msbErrSend(e) {",
		"\t__msbMod._msb_exw_reset();",
		"\t__msbErrPut(e);",
		"}",
	]) lines.push(l);
	return lines;
}

const GLUE = [
	"const __msbTe = new TextEncoder();",
	"let __msbLen = 0;",
	"const __msbTd = new TextDecoder('utf-8', { ignoreBOM: true });",
	"function __msbHeapAlloc(n) {",
	"\tconst p = n > 4294967295 ? 0 : __msbMod._malloc(n);",
	"\tif (p === 0) throw new RangeError(\"wasm heap exhausted: cannot copy \" "
		+ "+ n + \" bytes into wasm memory\");",
	"\treturn p;",
	"}",
	"function __msbAlloc(n) {",
	"\tconst room = __msbEnd - __msbTop;",
	"\tif (n <= room) {",
	"\t\tconst a = n + 15 & -16;",
	"\t\tif (a <= room) {",
	"\t\t\tconst q = __msbTop;",
	"\t\t\t__msbTop = q + a;",
	"\t\t\treturn q;",
	"\t\t}",
	"\t}",
	"\treturn __msbHeapAlloc(n);",
	"}",
	"function __msbFree(p) {",
	"\tif (p < __msbBase || p >= __msbEnd) __msbMod._free(p);",
	"}",
	"function __msbRangeErr(a, off, n) {",
	"\tif (off >= 0 && (n === 0 || n >= 0 && off + n <= a.length)) return null;",
	"\treturn new "
		+ "RangeError(\"Span out of range of its array: offset \" + off + \", "
		+ "length \" + n + \", array length \" + a.length + \" (was the array "
		+ "resized while lent?)\");",
	"}",
	"function __msbInRange(a, off, n) {",
	"\tconst e = __msbRangeErr(a, off, n);",
	"\tif (e !== null) throw e;",
	"}",
	"function __msbCopyIn(a, off, n, T) {",
	"\t__msbInRange(a, off, n);",
	"\tconst p = __msbAlloc(n * T.BYTES_PER_ELEMENT || 1);",
	"\t__msbCopyTo(p, a, off, n, T);",
	"\t__msbLen = n;",
	"\treturn p;",
	"}",
	"function __msbCopyInOwned(a, off, n, T) {",
	"\t__msbInRange(a, off, n);",
	"\t__msbLen = n;",
	"\tif (n === 0) return 0;",
	"\tconst p = __msbHeapAlloc(8 + n * T.BYTES_PER_ELEMENT);",
	"\tconst h = __msbMod.HEAPU8;",
	"\th[p] = n; h[p + 1] = n >>> 8; h[p + 2] = n >>> 16; h[p + 3] = n >>> 24;",
	"\th[p + 4] = 0; h[p + 5] = 0; h[p + 6] = 0; h[p + 7] = 0;",
	"\t__msbCopyTo(p + 8, a, off, n, T);",
	"\treturn p;",
	"}",
	"function __msbCopyTo(p, a, off, n, T) {",
	"\t__msbInRange(a, off, n);",
	"\tif (T === Float32Array) {",
	"\t\tconst h = __msbMod.HEAPF32;",
	"\t\tconst at = p / 4;",
	"\t\tif (!Number.isInteger(at) || !Number.isInteger(n)",
	"\t\t\t|| at < 0 || n < 0 || at + n > h.length)",
	"\t\t\tthrow new RangeError(\"Float32 copy destination out of range\");",
	"\t\tif (ArrayBuffer.isView(a)) h.set(a.subarray(off, off + n), at);",
	"\t\telse if (off === 0 && n === a.length) h.set(a, at);",
	"\t\telse for (let i = 0; i < n; i++) h[at + i] = a[off + i];",
	"\t\treturn;",
	"\t}",
	"\tconst v = new T(__msbMod.HEAPU8.buffer, p, n);",
	"\tif (ArrayBuffer.isView(a)) v.set(a.subarray(off, off + n));",
	"\telse if (off === 0 && n === a.length) v.set(a);",
	"\telse for (let i = 0; i < n; i++) v[i] = a[off + i];",
	"}",
	"function __msbCopyBack(p, a, off, n, T, bool) {",
	"\t__msbInRange(a, off, n);",
	"\tconst v = new T(__msbMod.HEAPU8.buffer, p, n);",
	"\tif (!bool && n !== 0 && ArrayBuffer.isView(a)) a.set(v, off);",
	"\telse for (let i = 0; i < n; i++) a[off + i] = bool ? v[i] !== 0 : v[i];",
	"}",
	"function __msbVecOut(p, n, T, bool) {",
	"\tconst v = new T(__msbMod.HEAPU8.buffer, p, n);",
	"\tconst r = new Array(n);",
	"\tfor (let i = 0; i < n; i++) r[i] = bool ? v[i] !== 0 : v[i];",
	"\treturn r;",
	"}",
	"function __msbSeal(h, p, n) {",
	"\th[p] = n; h[p + 1] = n >>> 8; h[p + 2] = n >>> 16; h[p + 3] = n >>> 24;",
	"\th[p + 4] = 0; h[p + 5] = 0; h[p + 6] = 0; h[p + 7] = 0;",
	"\th[p + 8 + n] = 0;",
	"\t__msbLen = n;",
	"\treturn p;",
	"}",
	"function __msbEncAt(s, own) {",
	"\tconst n = s.length;",
	"\tif (own && n === 0) { __msbLen = 0; return 0; }",
	"\tconst hd = own ? 8 : 0;",
	"\tif (n <= 24) {",
	"\t\tconst p = __msbHeapAlloc(own ? n + 9 : n || 1);",
	"\t\tconst h = __msbMod.HEAPU8;",
	"\t\tconst o = p + hd;",
	"\t\tlet k = 0;",
	"\t\twhile (k < n) {",
	"\t\t\tconst c = s.charCodeAt(k);",
	"\t\t\tif (c >= 128) break;",
	"\t\t\th[o + k++] = c;",
	"\t\t}",
	"\t\tif (k === n) return own ? __msbSeal(h, p, n) : (__msbLen = n, p);",
	"\t\t__msbMod._free(p);",
	"\t}",
	"\tlet i = 0;",
	"\twhile (i < n && s.charCodeAt(i) < 128) i++;",
	"\tif (i === n) {",
	"\t\tconst p = __msbHeapAlloc(own ? n + 9 : n || 1);",
	"\t\tconst h = __msbMod.HEAPU8;",
	"\t\t__msbTe.encodeInto(s, h.subarray(p + hd, p + hd + n));",
	"\t\treturn own ? __msbSeal(h, p, n) : (__msbLen = n, p);",
	"\t}",
	"\tlet cap = n * 3;",
	"\tif (n > 4096) {",
	"\t\tcap = i;",
	"\t\tfor (let j = i; j < n; j++) {",
	"\t\t\tconst c = s.charCodeAt(j);",
	"\t\t\tif (c < 128) cap++;",
	"\t\t\telse if (c < 2048) cap += 2;",
	"\t\t\telse if (c >= 0xd800 && c < 0xdc00 && j + 1 < n && (s.charCodeAt(j + "
		+ "1) & 0xfc00) === 0xdc00) { cap += 4; j++; }",
	"\t\t\telse cap += 3;",
	"\t\t}",
	"\t}",
	"\tconst p = __msbHeapAlloc(own ? cap + 9 : cap);",
	"\tconst h = __msbMod.HEAPU8;",
	"\tlet o = p + hd;",
	"\tfor (i = 0; i < n; i++) {",
	"\t\tlet c = s.charCodeAt(i);",
	"\t\tif (c < 128) h[o++] = c;",
	"\t\telse if (c < 2048) { h[o++] = 192 | c >> 6; h[o++] = 128 | c & 63; }",
	"\t\telse if (c >= 0xd800 && c < 0xdc00 && i + 1 < n && (s.charCodeAt(i + "
		+ "1) & 0xfc00) === 0xdc00) {",
	"\t\t\tc = 0x10000 + ((c & 1023) << 10 | s.charCodeAt(++i) & 1023);",
	"\t\t\th[o++] = 240 | c >> 18; h[o++] = 128 | c >> 12 & 63; h[o++] = 128 | "
		+ "c >> 6 & 63; h[o++] = 128 | c & 63;",
	"\t\t} else { h[o++] = 224 | c >> 12; h[o++] = 128 | c >> 6 & 63; h[o++] = "
		+ "128 | c & 63; }",
	"\t}",
	"\tif (o - p - hd > cap) throw new Error(\"internal: string encoder wrote "
		+ "\" + (o - p - hd) + \" bytes into a block of \" + cap);",
	"\treturn own ? __msbSeal(h, p, o - p - hd) : (__msbLen = o - p, p);",
	"}",
	"function __msbEnc(s) {",
	"\treturn __msbEncAt(s, false);",
	"}",
	"function __msbEncOwned(s) {",
	"\tconst n = s.length;",
	"\tif (n > 0 && n <= 24) {",
	"\t\tconst p = __msbHeapAlloc(n + 9);",
	"\t\tconst h = __msbMod.HEAPU8;",
	"\t\tlet k = 0;",
	"\t\tfor (; k < n; k++) {",
	"\t\t\tconst c = s.charCodeAt(k);",
	"\t\t\tif (c >= 128) break;",
	"\t\t\th[p + 8 + k] = c;",
	"\t\t}",
	"\t\tif (k === n) return __msbSeal(h, p, n);",
	"\t\t__msbMod._free(p);",
	"\t}",
	"\treturn __msbEncAt(s, true);",
	"}",
	"function __msbDecLoop(h, p, end) {",
	"\tlet r = \"\";",
	"\twhile (p < end) {",
	"\t\tconst x = h[p];",
	"\t\tif (x < 128) { r += String.fromCharCode(x); p++; }",
	"\t\telse if (x < 224) { r += String.fromCharCode((x & 31) << 6 | h[p + 1] "
		+ "& 63); p += 2; }",
	"\t\telse if (x < 240) { r += String.fromCharCode((x & 15) << 12 | (h[p + "
		+ "1] & 63) << 6 | h[p + 2] & 63); p += 3; }",
	"\t\telse {",
	"\t\t\tconst c = ((x & 7) << 18 | (h[p + 1] & 63) << 12 | (h[p + 2] & 63) "
		+ "<< 6 | h[p + 3] & 63) - 65536;",
	"\t\t\tr += String.fromCharCode(55296 + (c >> 10), 56320 + (c & 1023)); p "
		+ "+= 4;",
	"\t\t}",
	"\t}",
	"\treturn r;",
	"}",
	"const __msbAsciiBuf = [];",
	"function __msbDec(p, len) {",
	"\tconst h = __msbMod.HEAPU8;",
	"\tif (len <= 48) {",
	"\t\tconst a = __msbAsciiBuf[len] ??= new Array(len);",
	"\t\tlet o = 0;",
	"\t\tfor (let k = 0; k < len; k++) { const c = h[p + k]; o |= c; a[k] = c; }",
	"\t\tif (o < 128) return String.fromCharCode.apply(null, a);",
	"\t\tif (len <= 16) return __msbDecLoop(h, p, p + len);",
	"\t}",
	"\tconst e = p + len;",
	"\tconst s = __msbTd.decode(h.subarray(p, e));",
	"\tif (s.indexOf(\"\\uFFFD\") < 0) return s;",
	"\tfor (let i = p; i + 1 < e; i++) {",
	"\t\tif (h[i] === 0xed && h[i + 1] >= 0xa0) return __msbDecLoop(h, p, e);",
	"\t}",
	"\treturn s;",
	"}",
];

const VIEW_GROUPS = [
	"function __msbGroups(vs) {",
	"\tconst g = vs.map((v, i) => i);",
	"\tfor (let i = 1; i < vs.length; i++) {",
	"\t\tfor (let j = 0; j < i; j++) {",
	"\t\t\tconst a = vs[i], b = vs[j];",
	"\t\t\tif (a !== null && b !== null && a[2] > 0 && b[2] > 0 && a[0] === "
		+ "b[0] && a[1] < b[1] + b[2] && b[1] < a[1] + a[2] && g[i] !== g[j]) {",
	"\t\t\t\tconst from = g[i];",
	"\t\t\t\tfor (let k = 0; k < g.length; k++) if (g[k] === from) g[k] = g[j];",
	"\t\t\t}",
	"\t\t}",
	"\t}",
	"\tconst groups = [];",
	"\tfor (let c = 0; c < vs.length; c++) {",
	"\t\tconst m = [];",
	"\t\tfor (let k = 0; k < vs.length; k++) if (g[k] === c) m.push(k);",
	"\t\tif (m.length > 0) groups.push(m);",
	"\t}",
	"\treturn groups;",
	"}",
];

const VIEWS_IN = [
	"function __msbCopyInViews(vs, blocks, f) {",
	"\tfor (const v of vs) if (v !== null) __msbInRange(v[0], v[1], v[2]);",
	"\tfor (const a of vs) for (const b of vs) {",
	"\t\tif (a !== null && b !== null && a[4] === \"copy\" && b[4] === "
		+ "\"write\" && a[0] === b[0] && a[2] > 0 && b[2] > 0 && a[1] < b[1] + "
		+ "b[2] && b[1] < a[1] + a[2]) {",
	"\t\t\tthrow new Error(f + \": \" + a[5] + \" is a Vec copied when the call "
		+ "starts and \" + b[5] + \" writes elements it holds, so the copy would "
		+ "miss the write: declare \" + a[5] + \" as a Readonly<Span>, which sees "
		+ "it\");",
	"\t\t}",
	"\t}",
	"\tconst r = new Array(vs.length).fill(null);",
	"\tfor (const m of __msbGroups(vs)) {",
	"\t\tif (vs[m[0]] === null) continue;",
	"\t\tconst T = vs[m[0]][3];",
	"\t\tfor (const k of m) if (vs[k][3] !== T) throw new Error(\"internal: "
		+ "views of one array differ in element type\");",
	"\t\tconst lo = Math.min(...m.map((k) => vs[k][1]));",
	"\t\tconst hi = Math.max(...m.map((k) => vs[k][1] + vs[k][2]));",
	"\t\tconst p = __msbAlloc((hi - lo) * T.BYTES_PER_ELEMENT || 1);",
	"\t\tblocks.push(p);",
	"\t\t__msbCopyTo(p, vs[m[0]][0], lo, hi - lo, T);",
	"\t\tfor (const k of m) r[k] = [p + (vs[k][1] - lo) * T.BYTES_PER_ELEMENT, "
		+ "vs[k][2]];",
	"\t}",
	"\treturn r;",
	"}",
];

const VIEWS_OUT = [
	"function __msbVecViews(rs) {",
	"\tconst out = new Array(rs.length);",
	"\tfor (const m of __msbGroups(rs.map((r) => [0, r[0], r[1] * "
		+ "r[2].BYTES_PER_ELEMENT]))) {",
	"\t\tconst T = rs[m[0]][2];",
	"\t\tfor (const k of m) if (rs[k][2] !== T) throw new Error(\"internal: "
		+ "views of one memory range differ in element type\");",
	"\t\tconst B = T.BYTES_PER_ELEMENT;",
	"\t\tconst lo = Math.min(...m.map((k) => rs[k][0]));",
	"\t\tconst hi = Math.max(...m.map((k) => rs[k][0] + rs[k][1] * B));",
	"\t\tconst base = __msbVecOut(lo, (hi - lo) / B, T, rs[m[0]][3]);",
	"\t\tfor (const k of m) out[k] = { base, off: (rs[k][0] - lo) / B, len: "
		+ "rs[k][1] };",
	"\t}",
	"\treturn out;",
	"}",
];

const CHECK_GLUE = [
	"function __msbBad(f, p, t, v) {",
	"\treturn new TypeError(f + \": \" + p + \" expected \" + t + \", found \" "
		+ "+ (v === null ? \"null\" : Array.isArray(v) ? \"array\" : typeof v));",
	"}",
	"function __msbType(v, k, t, f, p) {",
	"\tif (typeof v !== k || v === null) throw __msbBad(f, p, t, v);",
	"\treturn v;",
	"}",
	"function __msbHandle(v, t, f, p) {",
	"\t__msbType(v, \"object\", t, f, p);",
	"\tif (!(v.ptr instanceof __msbRef)) throw new TypeError(f + \": \" + p + \" expected \" + t + \" returned by a @wasm function\");",
	"\tif (v.ptr.t !== t) throw new TypeError(f + \": \" + p + \" expected \" + t + \", got \" + v.ptr.t);",
	"\treturn v;",
	"}",
	"function __msbObj(v, t, f, p) {",
	"\tif (v == null) throw __msbBad(f, p, t, v);",
	"\treturn v;",
	"}",
	"function __msbInt(v, k, lo, hi, t, f, p) {",
	"\tif (typeof v !== k) throw __msbBad(f, p, t, v);",
	"\tif (v < lo || v > hi || (k === \"number\" && !Number.isInteger(v))) "
		+ "throw new RangeError(f + \": \" + p + \" expected \" + t + \", got \" "
		+ "+ v);",
	"\treturn v;",
	"}",
	"function __msbWide(v, s, t, f, p) {",
	"\tif (typeof v !== \"bigint\") throw __msbBad(f, p, t, v);",
	"\tif ((s ? BigInt.asIntN(64, v) : BigInt.asUintN(64, v)) !== v) throw new "
		+ "RangeError(f + \": \" + p + \" expected \" + t + \", got \" + v);",
	"\treturn v;",
	"}",
	"function __msbCell(v, t, f, p) {",
	"\tif (!Array.isArray(v) || v.length !== 2 || typeof v[0] !== \"object\" || v[0] === null) "
		+ "throw __msbBad(f, p, t, v);",
	"\treturn v;",
	"}",
	"function __msbList(v, t, f, p) {",
	"\tif (typeof v !== \"object\" || v === null || !Number.isInteger(v.length) "
		+ "|| v.length < 0) throw __msbBad(f, p, t, v);",
	"\treturn v;",
	"}",
	"function __msbSpan(v, t, f, p) {",
	"\t__msbType(v, \"object\", t, f, p);",
	"\t__msbList(v.base, \"array\", f, p + \" base\");",
	"\tif (!Number.isInteger(v.off) || !Number.isInteger(v.len)) throw new "
		+ "TypeError(f + \": \" + p + \" expected \" + t + \" with integer off "
		+ "and len, got off \" + v.off + \" len \" + v.len);",
	"\treturn v;",
	"}",
	"function __msbElems(v, off, n, k, lo, hi, t, f, p) {",
	"\tif (k === \"boolean\" && ArrayBuffer.isView(v)) return v;",
	"\tif (k === \"number\" && lo === null && (v instanceof Float32Array "
		+ "|| v instanceof Float64Array)) return v;",
	"\tconst end = Math.min(off + n, v.length);",
	"\tfor (let i = Math.max(off, 0); i < end; i++) {",
	"\t\tconst x = v[i];",
	"\t\tif (typeof x === k && (lo === null || (x >= lo && x <= hi && (k !== "
		+ "\"number\" || Number.isInteger(x))))) continue;",
	"\t\tif (lo === null) __msbType(x, k, t, f, p + \" element \" + (i - off));",
	"\t\t__msbInt(x, k, lo, hi, t, f, p + \" element \" + (i - off));",
	"\t}",
	"\treturn v;",
	"}",
];

const ALIAS_GLUE = [
	"function __msbHolds(v, o) {",
	"\tif (v === o) return true;",
	"\tif (typeof v !== \"object\" || v === null || Array.isArray(v)) return false;",
	"\tfor (const k in v) if (__msbHolds(v[k], o)) return true;",
	"\treturn false;",
	"}",
	"function __msbShared(f, p, q) {",
	"\treturn new Error(f + \": \" + p + \" and \" + q + \" reach the same variable, and \" "
		+ "+ \"wasm works on a separate copy of each, so a write through one would be \" "
		+ "+ \"lost to the other: pass separate variables\");",
	"}",
	"function __msbAliased(cs, vs, f) {",
	"\tfor (let i = 0; i < cs.length; i++) {",
	"\t\tconst [c, n] = cs[i];",
	"\t\tconst v = c[0][c[1]];",
	"\t\tfor (let j = 0; j < i; j++) {",
	"\t\t\tconst [d, m] = cs[j];",
	"\t\t\tif (c[0] === d[0] && c[1] === d[1] || __msbHolds(v, d[0]) "
		+ "|| __msbHolds(d[0][d[1]], c[0])) throw __msbShared(f, m, n);",
	"\t\t}",
	"\t\tfor (const [b, off, len, m] of vs) {",
	"\t\t\tif (c[0] === b && c[1] >= off && c[1] < off + len) throw __msbShared(f, n, m);",
	"\t\t}",
	"\t}",
	"}",
];

const SLOT_LIMIT = 0x1000000;

const HANDLE_STATE = [
	"\tconst hk = [];",
	"\tconst hv = [];",
	"\tconst hl = [];",
	"\tconst hr = [];",
	"\tconst hu = [];",
	"\tconst hn = [];",
	"\tconst hf = [];",
	"\tconst hc = [];",
	"\tlet hUid = 1;",
	"\tconst hLive = (r) => r.i < hk.length && hu[r.i] === r.u && hk[r.i] === 2;",
	"\tconst hFinish = (i) => {",
	"\t\tconst p = hv[i];",
	"\t\thk[i] = 0;",
	"\t\thv[i] = undefined;",
	"\t\thn[i] = undefined;",
	"\t\thf.push(i);",
	"\t\tif (!dead) __msbMod._msb_release(p);",
	"\t};",
];

const HANDLE_METHODS = [
	"\t\town(p, type, label, vec, cls) {",
	"\t\t\tlet i = hf.pop();",
	"\t\t\tif (i === undefined) {",
	`\t\t\t\tif (hk.length >= ${SLOT_LIMIT}) throw new RangeError("boundary slot table full");`,
	"\t\t\t\ti = hk.length;",
	"\t\t\t\thk.push(0); hv.push(0); hl.push(0); hr.push(0); hu.push(0); hn.push(0); hc.push(null);",
	"\t\t\t}",
	"\t\t\thk[i] = 2; hv[i] = p; hl[i] = 0; hr[i] = 1; hu[i] = hUid++;",
	"\t\t\thn[i] = label || type; hc[i] = vec || null;",
	"\t\t\treturn new __msbRef(i, hu[i], hn[i], cls || null, p, type);",
	"\t\t},",
	"\t\tlive(r) { return hLive(r); },",
	"\t\thandleLeaks(out) {",
	"\t\t\tfor (let i = 0; i < hk.length; i++) {",
	"\t\t\t\tif (hk[i] === 2 || hk[i] === 3) out.push(\"msb leak: \" + hn[i] + "
		+ "\" never released\");",
	"\t\t\t}",
	"\t\t},",
	"\t\tat(r) {",
	"\t\t\tconst p = r?.p;",
	"\t\t\tif ((p | 0) !== 0) return p;",
	"\t\t\tif (!(r instanceof __msbRef)) throw new TypeError(\"expected a Handle "
		+ "returned by a @wasm function\");",
	"\t\t\tthrow new Error(\"use of \" + r.name + \" after release\");",
	"\t\t},",
	"\t\tlend(r) {",
	"\t\t\tif (!(r instanceof __msbRef)) throw new TypeError(\"expected a Handle "
		+ "returned by a @wasm function\");",
	"\t\t\tif (!hLive(r)) throw new Error(\"use of \" + r.name + \" after "
		+ "release\");",
	"\t\t\thl[r.i]++;",
	"\t\t\treturn hv[r.i];",
	"\t\t},",
	"\t\tview(r, f) {",
	"\t\t\tthis.enter();",
	"\t\t\tconst p = this.lend(r);",
	"\t\t\tconst [name, T] = hc[r.i];",
	"\t\t\tthis.lent += 1;",
	"\t\t\tvw.push([this.lent, r.name]);",
	"\t\t\ttry {",
	"\t\t\t\tconst ptr = __msbMod[\"_msb_vec_ptr_\" + name](p) >>> 0;",
	"\t\t\t\tconst len = __msbMod[\"_msb_vec_len_\" + name](p);",
	"\t\t\t\tconst mb = __msbMod.HEAPU8.buffer;",
	"\t\t\t\tf({ base: new T(mb, ptr, len), off: 0, len });",
	"\t\t\t\tthis.fresh(mb);",
	"\t\t\t} finally { vw.pop(); this.lent -= 1; this.unlend(r); }",
	"\t\t},",
	"\t\tunlend(r) { if (--hl[r.i] === 0 && hk[r.i] === 3) hFinish(r.i); },",
	"\t\tretain(r) {",
	"\t\t\tif (!hLive(r)) throw new Error(\"use of \" + r.name + \" after "
		+ "release\");",
	"\t\t\thr[r.i]++;",
	"\t\t},",
	"\t\trelease(r) {",
	"\t\t\tif (!hLive(r)) throw new Error(\"release of \" + r.name + \": "
		+ "already released\");",
	"\t\t\tif (--hr[r.i] !== 0) return;",
	"\t\t\tr.p = 0;",
	"\t\t\tif (hl[r.i] > 0) { hk[r.i] = 3; return; }",
	"\t\t\tconst mb = __msbMod.HEAPU8.buffer;",
	"\t\t\thFinish(r.i);",
	"\t\t\tif (this.lent > 0) this.fresh(mb);",
	"\t\t},",
];

const HANDLE_GLUE = [
	"const __msbSelf = Symbol(\"msb.self\");",
	"class __msbRef {",
	"\tconstructor(i, u, name, c, p, t) { this.i = i; this.u = u; this.name = name; this.c = c; this.o = null; this.p = p; this.t = t; }",
	"\tobject() {",
	"\t\tif (this.c === null) throw new Error(\"Handle.value() on a wasm-owned handle: pass it to a @wasm function\");",
	"\t\treturn this.o ??= new this.c(this);",
	"\t}",
	"\trelease() { __msb.release(this); }",
	"\tretain() { __msb.retain(this); return this; }",
	"\tview(f) { __msb.view(this, f); }",
	"\tset(i, x) { __msb.view(this, (s) => { if (!Number.isInteger(i) || i < 0 || i >= s.len) throw new RangeError(\"Handle.set index \" + i + \" out of range for length \" + s.len); s.base[s.off + i] = x; }); }",
	"\tget released() { return !__msb.live(this); }",
	"}",
	"__msbRef.prototype[Symbol.for(\"msb.ref\")] = true;",
	"if (Symbol.dispose) __msbRef.prototype[Symbol.dispose] = "
		+ "__msbRef.prototype.release;",
];

const LEAK_EXIT = [
	"if (typeof process !== \"undefined\") process.on(\"exit\", () => {",
	"\tconst leaks = __msb.report();",
	"\tfor (const l of leaks) console.error(l);",
	"\tif (process.env.MSB_LEAKS !== \"error\" || leaks.length === 0) return;",
	"\tif (!process.exitCode) process.exitCode = 1;",
	"});",
];

function reportLines(handles: boolean, tagged: boolean): string[] {
	const out = ["\t\treport() {", "\t\t\tconst out = [];"];
	if (handles) out.push("\t\t\tthis.handleLeaks(out);");
	if (tagged) {
		out.push("\t\t\tfor (let s = 0; s < vals.length; s++) {");
		out.push("\t\t\t\tif (vals[s] !== undefined && tags[s] !== undefined) "
			+ "out.push(\"msb leak: \" + tags[s] + \" never released\");");
		out.push("\t\t\t}");
	}
	out.push("\t\t\treturn out;");
	out.push("\t\t},");
	return out;
}

const SCRATCH_BYTES = 16384;

function scratchLines(used: boolean): string[] {
	if (!used) {
		return ["const __msbBase = 0;", "const __msbEnd = 0;", "let __msbTop = 0;"];
	}
	return [
		`const __msbBase = __msbMod._malloc(${SCRATCH_BYTES});`,
		`const __msbEnd = __msbBase === 0 ? 0 : __msbBase + ${SCRATCH_BYTES};`,
		"let __msbTop = __msbBase;",
	];
}

const WAIT_METHODS = [
	"\t\twait(id, p, k, w) {",
	"\t\t\tPromise.resolve(p).then((v) => {",
	"\t\t\t\tlet a;",
	"\t\t\t\ttry { a = w(v); } catch (e) { this.lost(id, k, e); return; }",
	"\t\t\t\tthis.back(() => __msbMod[\"_msb_got_\" + k](id, ...a));",
	"\t\t\t}, (e) => this.lost(id, k, e));",
	"\t\t},",
	"\t\tlost(id, k, e) {",
	"\t\t\tthis.back(() => {",
	"\t\t\t\tpending = e;",
	"\t\t\t\tthis.dirty = true;",
	"\t\t\t\t__msbErrSend(e);",
	"\t\t\t\t__msbMod[\"_msb_lost_\" + k](id);",
	"\t\t\t});",
	"\t\t},",
	"\t\tback(f) {",
	"\t\t\tif (dead) return;",
	"\t\t\ttry { f(); } catch (e) { throw this.die(e); }",
	"\t\t},",
];

const OBJECT_METHODS = [
	"\t\thold(v) {",
	"\t\t\tlet id = held.get(v);",
	"\t\t\tif (id === undefined) {",
	"\t\t\t\tid = this.push(v);",
	"\t\t\t\theld.set(v, id);",
	"\t\t\t}",
	"\t\t\treturn id;",
	"\t\t},",
	"\t\tdrop(id) {",
	"\t\t\theld.delete(this.obj(id));",
	"\t\t\tthis.pop(id);",
	"\t\t},",
];

const FN_METHODS = [
	"\t\tfn(id, make) {",
	"\t\t\tlet e = fns.get(id);",
	"\t\t\tif (e === undefined) {",
	"\t\t\t\te = { on: true };",
	"\t\t\t\te.f = make(e);",
	"\t\t\t\tfns.set(id, e);",
	"\t\t\t}",
	"\t\t\treturn e.f;",
	"\t\t},",
	"\t\tunfn(id) {",
	"\t\t\tconst e = fns.get(id);",
	"\t\t\tif (e === undefined) return;",
	"\t\t\te.on = false;",
	"\t\t\tfns.delete(id);",
	"\t\t},",
];

const SLOT_BITS: int32 = 16;
const SLOT_CAP: int32 = 1 << SLOT_BITS;
const SLOT_MASK: int32 = SLOT_CAP - 1;
const GEN_MASK: int32 = (1 << (31 - SLOT_BITS)) - 1;

export function preludeFor(
	wasmModuleUrl: string,
	checked: boolean,
	scratch: boolean,
	views: string[],
	handles: boolean,
	keeps: boolean,
	dev: boolean,
	cells: boolean = false,
	aliasing: boolean = false,
	jsCalls: string[] = [],
	waits: boolean = false,
	objects: boolean = false,
	wrappers: string[] = [],
	errorClasses: BoundaryErrorClass[] = [],
): string {
	const tagged = keeps && dev;
	const tableFull = `boundary table full: ${SLOT_CAP} live entries`;
	const staleSlot = `vals[s] === undefined || gens[s] !== id >>> ${SLOT_BITS}`;
	const rejectStale = (message: string): string => {
		return `\t\t\tif (${staleSlot}) throw new Error("${message}");`;
	};
	const rejectFull = `throw new RangeError("${tableFull}")`;
	const held = (message: string): string => {
		if (jsCalls.length == 0) return message;
		return `s < ${jsCalls.length} ? (${message}).replace("a kept callback", "a JS function")`
			+ `.replace("call the callback", "call it") : ${message}`;
	};
	const spanHeld = "\"a kept callback was called while '\" + this.span + \"' holds a copy "
		+ "of its Span, so a JS write to the array would be lost: take a Vec in '\" + "
		+ "this.span + \"', or call the callback from a function without a Span\"";
	const deadGlue = "the wasm half cannot run again: a trap or a host error "
		+ "left its frames unfinished";
	const grownView = "wasm memory grew while a Span view was open, so the view "
		+ "stopped seeing it: a Handle release inside the callback or view ran a "
		+ "destroy that allocated; release it after the callback or view returns";
	const lentGlue = "a wasm function was called while a Span was lent to a JS "
		+ "callback: the call could move or change the elements the callback's "
		+ "Span sees, so call it after the callback returns";
	const base = checked
		? GLUE.concat(views).concat(CHECK_GLUE)
		: GLUE.concat(views);
	const aliased = aliasing ? base.concat(ALIAS_GLUE) : base;
	const glue = (handles ? aliased.concat(HANDLE_GLUE) : aliased).concat(errorGlueLines(errorClasses));
	const factory = `(await import(${quoted(wasmModuleUrl)})).default`;
	return [
		"const __msb = (() => {",
		"\tconst vals = [];",
		"\tconst gens = [];",
		"\tconst free = [];",
		...(tagged ? ["\tconst tags = [];"] : []),
		...(objects ? ["\tconst held = new Map();"] : []),
		"\tconst fns = new Map();",
		"\tlet dead = false;",
		"\tlet cause;",
		"\tconst vw = [];",
		"\tlet pending = null;",
		"\tlet escaped = null;",
		...(handles ? HANDLE_STATE : []),
		"\treturn {",
		...(handles ? HANDLE_METHODS : []),
		tagged ? "\t\tpush(f, t) {" : "\t\tpush(f) {",
		"\t\t\tlet s = free.pop();",
		"\t\t\tif (s === undefined) {",
		`\t\t\t\tif (vals.length >= ${SLOT_CAP}) ${rejectFull};`,
		"\t\t\t\ts = vals.length;",
		"\t\t\t\tvals.push(undefined);",
		"\t\t\t\tgens.push(0);",
		"\t\t\t}",
		"\t\t\tvals[s] = f;",
		...(tagged ? ["\t\t\ttags[s] = t;"] : []),
		`\t\t\treturn (gens[s] << ${SLOT_BITS}) | s;`,
		"\t\t},",
		"\t\tpop(id) {",
		`\t\t\tconst s = id & ${SLOT_MASK};`,
		rejectStale("boundary entry released twice"),
		"\t\t\tvals[s] = undefined;",
		`\t\t\tgens[s] = (gens[s] + 1) & ${GEN_MASK};`,
		"\t\t\tfree.push(s);",
		"\t\t},",
		"\t\ttakes: [],",
		"\t\tdirty: false,",
		"\t\tlent: 0,",
		"\t\tcb(id) {",
		`\t\t\tconst s = id & ${SLOT_MASK};`,
		rejectStale("callback used after its call returned"),
		...(keeps ? [`\t\t\tif (this.span !== null) throw new Error(${held(spanHeld)});`] : []),
		...(cells ? [`\t\t\tif (this.cell !== null) throw new Error(${held("this.cell")});`] : []),
		"\t\t\treturn vals[s];",
		"\t\t},",
		...(keeps ? ["\t\tspan: null,"] : []),
		...(cells ? ["\t\tcell: null,"] : []),
		...(handles || tagged ? reportLines(handles, tagged) : []),
		`\t\tenter() {`,
		`\t\t\tif (dead) throw new Error("${deadGlue}", { cause });`,
		"\t\t\tif (this.lent !== 0) {",
		"\t\t\t\tconst top = vw[vw.length - 1];",
		"\t\t\t\tif (top !== undefined && top[0] === this.lent) {",
		"\t\t\t\t\tthrow new Error(\"boundary call while a view of \" + top[1] "
			+ "+ \" is open: the call could grow wasm memory\");",
		"\t\t\t\t}",
		`\t\t\t\tthrow new Error("${lentGlue}");`,
		"\t\t\t}",
		"\t\t},",
		"\t\tfresh(b) {",
		`\t\t\tif (__msbMod.HEAPU8.buffer !== b) throw new Error("${grownView}");`,
		"\t\t},",
		"\t\tdie(e) { if (!dead) { dead = true; cause = e; this.lent = Infinity; } return e; },",
		"\t\tfail(e, z) {",
		"\t\t\tif (dead) throw e;",
		"\t\t\tpending = e;",
		"\t\t\tthis.dirty = true;",
		"\t\t\t__msbErrSend(e);",
		"\t\t\t__msbMod._msb_fail();",
		"\t\t\treturn z;",
		"\t\t},",
		"\t\tex(v) { __msbEx.push(v); },",
		"\t\texs(p, n) { __msbEx.push(__msbDec(p >>> 0, n)); },",
		"\t\texend(m) {",
		"\t\t\tconst r = __msbExRead();",
		"\t\t\tthis.dirty = true;",
		"\t\t\tif (m === 0) { escaped = { e: __msbErrNext(r) }; return; }",
		"\t\t\tconst o = pending;",
		"\t\t\tpending = null;",
		"\t\t\tif (o === null) throw new Error(\"internal: wasm rethrew a JS error the glue no longer holds\");",
		"\t\t\t__msbErrs()[r.v()].rd(r, o);",
		"\t\t\tescaped = { e: o };",
		"\t\t},",
		"\t\ttAt: Infinity,",
		"\t\ttid: undefined,",
		"\t\twake(d) {",
		"\t\t\tif (d === 0) {",
		"\t\t\t\tqueueMicrotask(() => { this.pump(); });",
		"\t\t\t\treturn;",
		"\t\t\t}",
		"\t\t\tconst at = performance.now() + d;",
		"\t\t\tif (at >= this.tAt) return;",
		"\t\t\tclearTimeout(this.tid);",
		"\t\t\tthis.tAt = at;",
		"\t\t\tthis.tid = setTimeout(() => { this.tAt = Infinity; this.pump(); }, d);",
		"\t\t},",
		"\t\tpump() {",
		"\t\t\tif (dead) return;",
		"\t\t\tlet next;",
		"\t\t\ttry { next = __msbMod._msb_pump(); } catch (e) { throw this.die(e); }",
		"\t\t\tthis.flush();",
		"\t\t\tif (next >= 0) this.wake(next);",
		"\t\t},",
		"\t\tdone: [],",
		"\t\tasync(start, take) {",
		"\t\t\treturn new Promise((res, rej) => {",
		"\t\t\t\tconst id = this.push([res, rej, take]);",
		"\t\t\t\ttry { start(id); } catch (e) { this.pop(id); rej(e); return; }",
		"\t\t\t\tthis.flush();",
		"\t\t\t});",
		"\t\t},",
		"\t\tsettle(id, ok) {",
		"\t\t\tconst x = escaped;",
		"\t\t\tpending = null;",
		"\t\t\tescaped = null;",
		"\t\t\tif (ok === 0 && x === null) throw new Error(\"internal: a wasm future rejected with no error recorded\");",
		"\t\t\tthis.done.push(id, ok !== 0 ? null : x.e);",
		"\t\t},",
		"\t\tflush() {",
		"\t\t\tconst d = this.done;",
		"\t\t\tif (d.length === 0) return;",
		"\t\t\tthis.done = [];",
		"\t\t\tfor (let i = 0; i < d.length; i += 2) {",
		"\t\t\t\tconst id = d[i];",
		`\t\t\t\tconst e = vals[id & ${SLOT_MASK}];`,
		"\t\t\t\tthis.pop(id);",
		"\t\t\t\tif (d[i + 1] !== null) { e[1](d[i + 1]); continue; }",
		"\t\t\t\tif (e[2] === null) { e[0](undefined); continue; }",
		"\t\t\t\tlet v;",
		"\t\t\t\ttry { v = e[2](id); } catch (x) { e[1](x); continue; }",
		"\t\t\t\te[0](v);",
		"\t\t\t}",
		"\t\t},",
		...(waits ? WAIT_METHODS : []),
		...(objects ? [
			"\t\tobj(id) {",
			`\t\t\tconst s = id & ${SLOT_MASK};`,
			rejectStale("JS object used after wasm dropped its last reference"),
			"\t\t\treturn vals[s];",
			"\t\t},",
			...OBJECT_METHODS,
		] : []),
		...FN_METHODS,
		"\t\tleave() {",
		"\t\t\tthis.dirty = false;",
		"\t\t\tpending = null;",
		"\t\t\tif (escaped === null) return;",
		"\t\t\tconst x = escaped;",
		"\t\t\tescaped = null;",
		"\t\t\tthrow x.e;",
		"\t\t},",
		"\t};",
		"})();",
		glue.join("\n"),
		...jsCalls.map((call) => `__msb.push(${call});`),
		`const __msbMod = await ${factory}({ msb: __msb });`,
		...scratchLines(scratch),
		...wrappers,
		"__msbMod._MsMain();",
		...((handles || keeps) && dev ? LEAK_EXIT : []),
		"",
	].join("\n");
}

export function viewHelpers(viewsIn: boolean, viewsOut: boolean): string[] {
	const views: string[] = [];
	if (viewsIn || viewsOut) {
		for (const l of VIEW_GROUPS) views.push(l);
	}
	if (viewsIn) for (const l of VIEWS_IN) views.push(l);
	if (viewsOut) for (const l of VIEWS_OUT) views.push(l);
	return views;
}

test "js glue: float32 copy-in uses the live heap with aligned bounded element offsets" {
	const p = preludeFor("./half.mjs", false, true, [], false, false, false);
	const body = p.slice(
		p.indexOf("function __msbCopyTo("),
		p.indexOf("function __msbCopyBack("),
	);
	assert body.includes("if (T === Float32Array) {");
	assert body.includes("const h = __msbMod.HEAPF32;");
	assert body.includes("const at = p / 4;");
	assert body.includes("!Number.isInteger(at) || !Number.isInteger(n)");
	assert body.includes("at + n > h.length");
	assert body.includes("h.set(a.subarray(off, off + n), at)");
	assert body.includes("h.set(a, at)");
	assert body.includes("h[at + i] = a[off + i]");
}

test "js glue: copy-back and Vec results retain their bounded typed views" {
	const p = preludeFor("./half.mjs", false, true, [], false, false, false);
	const body = p.slice(
		p.indexOf("function __msbCopyBack("),
		p.indexOf("function __msbSeal("),
	);
	assert body.split("const v = new T(__msbMod.HEAPU8.buffer, p, n);").length == 3;
	assert !body.includes("__msbMod.HEAPF32");
}
