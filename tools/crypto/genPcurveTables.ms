// Writes std/crypto/pure/pcurveBaseTable.ms, the native base-point tables of std/crypto/pure/pcurve, and
// std/crypto/pure/pcurveMath.ms, its P-256 and P-384 parameters as literal data. The parameters are
// literals so the checker bakes them as static data and a program without elliptic curves runs no module
// initialiser that would keep a curve module alive. This file holds the parameters as 32-bit words.
// Run from the repository root: msc run tools/crypto/genPcurveTables.ms

import { Point, basePoint, dbl, addPoints, baseWindowBits } from "std/crypto/pure/pcurve";
import { mul, invert, words64, Limbs, Modulus, CurveMath, modulus, limbs } from "std/crypto/pure/montgomery";
import { exists, writeFile } from "std/fs";

export const pcurveBaseTablePath = "std/crypto/pure/pcurveBaseTable.ms";
export const pcurveMathPath = "std/crypto/pure/pcurveMath.ms";

type RawModulus = { m: uint32[12]; r2: uint32[12]; one: uint32[12]; invExp: uint32[12] };
type RawCurve = {
	words: int32;
	field: RawModulus;
	order: RawModulus;
	b: uint32[12];
	gx: uint32[12];
	gy: uint32[12];
	sqrtExp: uint32[12];
	squareExp: uint32[12];
};

const p256Raw: RawCurve = {
	words: 8,
	field: {
		m: [
			0xffffffff, 0xffffffff, 0xffffffff, 0x00000000, 0x00000000, 0x00000000,
			0x00000001, 0xffffffff, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
		],
		r2: [
			0x00000003, 0x00000000, 0xffffffff, 0xfffffffb, 0xfffffffe, 0xffffffff,
			0xfffffffd, 0x00000004, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
		],
		one: [
			0x00000001, 0x00000000, 0x00000000, 0xffffffff, 0xffffffff, 0xffffffff,
			0xfffffffe, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
		],
		invExp: [
			0xfffffffd, 0xffffffff, 0xffffffff, 0x00000000, 0x00000000, 0x00000000,
			0x00000001, 0xffffffff, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
		],
	},
	order: {
		m: [
			0xfc632551, 0xf3b9cac2, 0xa7179e84, 0xbce6faad, 0xffffffff, 0xffffffff,
			0x00000000, 0xffffffff, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
		],
		r2: [
			0xbe79eea2, 0x83244c95, 0x49bd6fa6, 0x4699799c, 0x2b6bec59, 0x2845b239,
			0xf3d95620, 0x66e12d94, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
		],
		one: [
			0x039cdaaf, 0x0c46353d, 0x58e8617b, 0x43190552, 0x00000000, 0x00000000,
			0xffffffff, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
		],
		invExp: [
			0xfc63254f, 0xf3b9cac2, 0xa7179e84, 0xbce6faad, 0xffffffff, 0xffffffff,
			0x00000000, 0xffffffff, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
		],
	},
	b: [
		0x29c4bddf, 0xd89cdf62, 0x78843090, 0xacf005cd, 0xf7212ed6, 0xe5a220ab,
		0x04874834, 0xdc30061d, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
	gx: [
		0x18a9143c, 0x79e730d4, 0x5fedb601, 0x75ba95fc, 0x77622510, 0x79fb732b,
		0xa53755c6, 0x18905f76, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
	gy: [
		0xce95560a, 0xddf25357, 0xba19e45c, 0x8b4ab8e4, 0xdd21f325, 0xd2e88688,
		0x25885d85, 0x8571ff18, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
	sqrtExp: [
		0x00000000, 0x00000000, 0x40000000, 0x00000000, 0x00000000, 0x40000000,
		0xc0000000, 0x3fffffff, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
	squareExp: [
		0xffffffff, 0xffffffff, 0x7fffffff, 0x00000000, 0x00000000, 0x80000000,
		0x80000000, 0x7fffffff, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
	],
};

const p384Raw: RawCurve = {
	words: 12,
	field: {
		m: [
			0xffffffff, 0x00000000, 0x00000000, 0xffffffff, 0xfffffffe, 0xffffffff,
			0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
		],
		r2: [
			0x00000001, 0xfffffffe, 0x00000000, 0x00000002, 0x00000000, 0xfffffffe,
			0x00000000, 0x00000002, 0x00000001, 0x00000000, 0x00000000, 0x00000000,
		],
		one: [
			0x00000001, 0xffffffff, 0xffffffff, 0x00000000, 0x00000001, 0x00000000,
			0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
		],
		invExp: [
			0xfffffffd, 0x00000000, 0x00000000, 0xffffffff, 0xfffffffe, 0xffffffff,
			0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
		],
	},
	order: {
		m: [
			0xccc52973, 0xecec196a, 0x48b0a77a, 0x581a0db2, 0xf4372ddf, 0xc7634d81,
			0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
		],
		r2: [
			0x19b409a9, 0x2d319b24, 0xdf1aa419, 0xff3d81e5, 0xfcb82947, 0xbc3e483a,
			0x4aab1cc5, 0xd40d4917, 0x28266895, 0x3fb05b7a, 0x2b39bf21, 0x0c84ee01,
		],
		one: [
			0x333ad68d, 0x1313e695, 0xb74f5885, 0xa7e5f24d, 0x0bc8d220, 0x389cb27e,
			0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
		],
		invExp: [
			0xccc52971, 0xecec196a, 0x48b0a77a, 0x581a0db2, 0xf4372ddf, 0xc7634d81,
			0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
		],
	},
	b: [
		0x9d412dcc, 0x08118871, 0x7a4c32ec, 0xf729add8, 0x1920022e, 0x77f2209b,
		0x94938ae2, 0xe3374bee, 0x1f022094, 0xb62b21f4, 0x604fbff9, 0xcd08114b,
	],
	gx: [
		0x49c0b528, 0x3dd07566, 0xa0d6ce38, 0x20e378e2, 0x541b4d6e, 0x879c3afc,
		0x59a30eff, 0x64548684, 0x614ede2b, 0x812ff723, 0x299e1513, 0x4d3aadc2,
	],
	gy: [
		0x4b03a4fe, 0x23043dad, 0x7bb4a9ac, 0xa1bfa8bf, 0x2e83b050, 0x8bade756,
		0x68f4ffd9, 0xc6c35219, 0x3969a840, 0xdd800226, 0x5a15c5e9, 0x2b78abc2,
	],
	sqrtExp: [
		0x40000000, 0x00000000, 0xc0000000, 0xbfffffff, 0xffffffff, 0xffffffff,
		0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x3fffffff,
	],
	squareExp: [
		0x7fffffff, 0x00000000, 0x80000000, 0x7fffffff, 0xffffffff, 0xffffffff,
		0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x7fffffff,
	],
};

function modulusOf(words: int32, r: Readonly<RawModulus>): Modulus {
	return modulus(words, r.m, r.r2, r.one, r.invExp);
}

function curveMath(r: Readonly<RawCurve>): CurveMath {
	return {
		field: modulusOf(r.words, r.field),
		order: modulusOf(r.words, r.order),
		b: limbs(r.b),
		gx: limbs(r.gx),
		gy: limbs(r.gy),
		sqrtExp: limbs(r.sqrtExp),
		squareExp: limbs(r.squareExp),
	};
}

const p256Math = curveMath(p256Raw);
const p384Math = curveMath(p384Raw);

function affineWords(cm: Readonly<CurveMath>, points: Readonly<Point[]>, stride: int32): uint64[] {
	const f = cm.field;
	const prefix: Limbs[] = [];
	let acc = f.one;
	for (const p of points) {
		prefix.push(acc);
		acc = mul(f, acc, p.z);
	}
	let inv = invert(f, acc);
	const out = new Array<uint64>(2 * stride * points.length);
	for (let i = points.length - 1; i >= 0; i--) {
		const zinv = mul(f, inv, prefix[i]);
		inv = mul(f, inv, points[i].z);
		const x = mul(f, points[i].x, zinv);
		const y = mul(f, points[i].y, zinv);
		const xw = words64(x);
		const yw = words64(y);
		for (let w = 0; w < stride; w++) {
			out[2 * stride * i + w] = xw[w];
			out[2 * stride * i + stride + w] = yw[w];
		}
	}
	return out;
}

function baseWindowWords(cm: Readonly<CurveMath>): uint64[] {
	const bits = baseWindowBits(cm);
	const entries: int32 = 1 << (bits - 1);
	const points: Point[] = [];
	let base = basePoint(cm);
	for (let i = 0; i <= 32 * cm.field.words / bits; i++) {
		let multiple = base;
		points.push(multiple);
		for (let j = 2; j <= entries; j++) {
			multiple = addPoints(cm, multiple, base);
			points.push(multiple);
		}
		for (let j = 0; j < bits; j++) base = dbl(cm, base);
	}
	return affineWords(cm, points, cm.field.words >> 1);
}

function tableText(name: string, words: Readonly<uint64[]>): string {
	const lines: string[] = [];
	for (let i = 0; i < words.length; i += 4) {
		const row: string[] = [];
		for (let j = i; j < i + 4 && j < words.length; j++) row.push(`0x${words[j].toString(16).padStart(16, "0")}`);
		lines.push(`\t${row.join(", ")},`);
	}
	return `export const ${name}: Readonly<uint64[]> = [\n${lines.join("\n")}\n];\n`;
}

function wordsText(words: Readonly<uint64[]>, perRow: int32, width: int32, depth: int32): string {
	const tabs = "\t".repeat(depth);
	const lines: string[] = [];
	for (let i = 0; i < words.length; i += perRow) {
		const row: string[] = [];
		for (let j = i; j < i + perRow && j < words.length; j++) row.push(`0x${words[j].toString(16).padStart(width, "0")}`);
		lines.push(`${tabs}${row.join(", ")},`);
	}
	return `[\n${lines.join("\n")}\n${"\t".repeat(depth - 1)}]`;
}

function nativeWords(a: Limbs): uint64[] {
	const w = words64(a);
	const out: uint64[] = [];
	for (let i = 0; i < 6; i++) out.push(w[i]);
	return out;
}

function words32(a: Readonly<uint32[12]>): uint64[] {
	const out: uint64[] = [];
	for (let i = 0; i < 12; i++) out.push(a[i] as uint64);
	return out;
}

/** -m^-1 mod 2^64, the native backend's mPrime, computed here so the text does not depend on the backend that runs the generator. */
function mPrime64(m: Readonly<uint32[12]>): uint64 {
	const m0 = (m[0] as uint64) | ((m[1] as uint64) << 32);
	let inv = m0;
	for (let i = 0; i < 6; i++) inv *= (2 as uint64) - m0 * inv;
	return (0 as uint64) - inv;
}

/** Whether the native backend takes the P-256 field kernels for this modulus: `p256Limbs` of the native build. */
function isP256Prime(words: int32, m: Readonly<uint32[12]>): boolean {
	const p256: uint32[] = [0xffffffff, 0xffffffff, 0xffffffff, 0, 0, 0, 1, 0xffffffff, 0, 0, 0, 0];
	for (let i = 0; i < 12; i++) {
		if (m[i] != p256[i]) return false;
	}
	return words == 8;
}

/** -m^-1 mod 2^32, the JavaScript backend's mPrime. */
function mPrime32(m0: uint32): uint32 {
	let inv = m0;
	for (let i = 0; i < 5; i++) inv *= (2 as uint32) - m0 * inv;
	return (0 as uint32) - inv;
}

function moduleText(native: boolean, words: int32, r: Readonly<RawModulus>): string {
	const md = modulusOf(words, r);
	const limbText = (name: string, a: Readonly<uint32[12]>, b: Limbs): string =>
		native ? `\t\t${name}: ${wordsText(nativeWords(b), 3, 16, 3)},\n` : `\t\t${name}: ${wordsText(words32(a), 6, 8, 3)},\n`;
	const mPrime = native ? `0x${mPrime64(r.m).toString(16).padStart(16, "0")}` : `0x${mPrime32(r.m[0]).toString(16).padStart(8, "0")}`;
	return `\t{\n\t\twords: ${words},\n${limbText("m", r.m, md.m)}\t\tp256: ${native && isP256Prime(words, r.m)},\n\t\tmPrime: ${mPrime},\n`
		+ `${limbText("r2", r.r2, md.r2)}${limbText("one", r.one, md.one)}${limbText("invExp", r.invExp, md.invExp)}\t}`;
}

function curveText(name: string, native: boolean, r: Readonly<RawCurve>): string {
	const cm = curveMath(r);
	const limbField = (key: string, a: Readonly<uint32[12]>, b: Limbs): string =>
		native ? `\t${key}: ${wordsText(nativeWords(b), 3, 16, 2)},\n` : `\t${key}: ${wordsText(words32(a), 6, 8, 2)},\n`;
	return `export const ${name}: Readonly<CurveMath> = {\n\tfield: ${moduleText(native, r.words, r.field).trimStart()},\n`
		+ `\torder: ${moduleText(native, r.words, r.order).trimStart()},\n`
		+ limbField("b", r.b, cm.b) + limbField("gx", r.gx, cm.gx) + limbField("gy", r.gy, cm.gy)
		+ limbField("sqrtExp", r.sqrtExp, cm.sqrtExp) + limbField("squareExp", r.squareExp, cm.squareExp) + "};\n";
}

export function pcurveMathText(): string {
	return [
		"// Generated by tools/crypto/genPcurveTables.ms; edit the generator, not this file.\n",
		"// Regenerate from the repository root: msc run tools/crypto/genPcurveTables.ms\n",
		"/** The P-256 and P-384 parameters as literals: 64-bit limbs on the native backend, 32-bit words on JavaScript. */\n",
		"\n",
		"import { CurveMath } from \"./montgomery\";\n",
		"\n",
		"when (c) {\n",
		curveText("p256Math", true, p256Raw).split("\n").map((l: string) => l == "" ? l : `\t${l}`).join("\n"),
		"\n",
		curveText("p384Math", true, p384Raw).split("\n").map((l: string) => l == "" ? l : `\t${l}`).join("\n"),
		"} else {\n",
		curveText("p256Math", false, p256Raw).split("\n").map((l: string) => l == "" ? l : `\t${l}`).join("\n"),
		"\n",
		curveText("p384Math", false, p384Raw).split("\n").map((l: string) => l == "" ? l : `\t${l}`).join("\n"),
		"}\n",
	].join("");
}

export function pcurveBaseTableText(): string {
	return [
		"// Generated by tools/crypto/genPcurveTables.ms from ./pcurve; edit the generator, not this file.\n",
		"// Regenerate from the repository root: msc run tools/crypto/genPcurveTables.ms\n",
		"/**\n",
		" * Window i of a curve holds j·2^(b·i)·G for j = 1 to 2^(b-1) as affine x then y, Montgomery form, little-endian\n",
		" * 64-bit limbs, with b = 7 for P-256 and 4 for P-384 (`baseWindowBits`), 32·words / b + 1 windows: entry j of\n",
		" * window i starts at `(2^(b-1) * i + j - 1) * 2 * limbs`, with 4 limbs per coordinate for P-256 and 6 for P-384.\n",
		" */\n",
		tableText("p256Windows", baseWindowWords(p256Math)),
		"\n",
		tableText("p384Windows", baseWindowWords(p384Math)),
	].join("");
}

when (!testBuild) {
	if (!exists("std/crypto/pure/pcurve.ms")) throw new Error("genPcurveTables: run it from the repository root");
	const written = writeFile(pcurveBaseTablePath, pcurveBaseTableText());
	if (!written.ok) throw new Error(`genPcurveTables: cannot write ${pcurveBaseTablePath}`);
	const writtenMath = writeFile(pcurveMathPath, pcurveMathText());
	if (!writtenMath.ok) throw new Error(`genPcurveTables: cannot write ${pcurveMathPath}`);
}
