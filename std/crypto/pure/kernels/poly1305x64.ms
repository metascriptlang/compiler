/**
 * Poly1305 over three 44/44/42-bit limbs held in 64-bit words, the products summed in 128 bits, with an AVX2 block
 * loop on x86-64 (long inputs first on AVX-512 IFMA, poly1305Ifma.ms) and a NEON one on arm64. The same algorithm and instruction sequence as its differential oracle
 * src/test/crypto/oracle/kernels/poly1305x64.c; the 128-bit sums come from runtime/core/mulWide.h.
 */
import { wipeBytes } from "../secret";
import { portableForced } from "../hw";

when (amd64 || x86_64) {
	import { poly1305IfmaAvailable, poly1305IfmaBlocks } from "./poly1305Ifma";
}

@include("runtime/core/mulWide.h");
@include("string.h");

extern function mulAddHi64(hi: uint64, lo: uint64, a: uint64, b: uint64): uint64 from "msMulAddHi64";
extern function copyBytes(dst: Ptr<void>, src: Readonly<Ptr<void>>, count: uint64): Ptr<void> from "memcpy";

const mask44: uint64 = 0xfffffffffff;
const mask42: uint64 = 0x3ffffffffff;
const mask26: uint64 = 0x3ffffff;

/** rp[5 * k ..] holds r^(k+1) as limbs r0, r1, r2 and the folded multiples s1 = 20 * r1, s2 = 20 * r2. */
struct PolyState {
	rp: uint64[40];
	h0: uint64;
	h1: uint64;
	h2: uint64;
}

struct Limbs3 {
	h0: uint64;
	h1: uint64;
	h2: uint64;
}

struct Wide3 {
	lo0: uint64;
	hi0: uint64;
	lo1: uint64;
	hi1: uint64;
	lo2: uint64;
	hi2: uint64;
}

@checks(false)
@inline
function load64(p: Readonly<Ptr<uint8>>): uint64 {
	@noInit let v: uint64[1];
	copyBytes(v as Ptr<void>, p as Readonly<Ptr<void>>, 8);
	return v[0];
}

@checks(false)
@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
@inline
function mulAcc(this ref d: Wide3, a0: uint64, a1: uint64, a2: uint64, p: Readonly<Ptr<uint64>>): void {
	d.hi0 = mulAddHi64(d.hi0, d.lo0, a0, p[0]);
	d.lo0 = d.lo0 + a0 * p[0];
	d.hi0 = mulAddHi64(d.hi0, d.lo0, a1, p[4]);
	d.lo0 = d.lo0 + a1 * p[4];
	d.hi0 = mulAddHi64(d.hi0, d.lo0, a2, p[3]);
	d.lo0 = d.lo0 + a2 * p[3];
	d.hi1 = mulAddHi64(d.hi1, d.lo1, a0, p[1]);
	d.lo1 = d.lo1 + a0 * p[1];
	d.hi1 = mulAddHi64(d.hi1, d.lo1, a1, p[0]);
	d.lo1 = d.lo1 + a1 * p[0];
	d.hi1 = mulAddHi64(d.hi1, d.lo1, a2, p[4]);
	d.lo1 = d.lo1 + a2 * p[4];
	d.hi2 = mulAddHi64(d.hi2, d.lo2, a0, p[2]);
	d.lo2 = d.lo2 + a0 * p[2];
	d.hi2 = mulAddHi64(d.hi2, d.lo2, a1, p[1]);
	d.lo2 = d.lo2 + a1 * p[1];
	d.hi2 = mulAddHi64(d.hi2, d.lo2, a2, p[0]);
	d.lo2 = d.lo2 + a2 * p[0];
}

@checks(false)
@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
@inline
function carry(d: Wide3): Limbs3 {
	let c = (d.hi0 << 20) | (d.lo0 >> 44);
	let h0 = d.lo0 & mask44;
	const lo1 = d.lo1 + c;
	const hi1 = mulAddHi64(d.hi1, d.lo1, c, 1);
	c = (hi1 << 20) | (lo1 >> 44);
	let h1 = lo1 & mask44;
	const lo2 = d.lo2 + c;
	const hi2 = mulAddHi64(d.hi2, d.lo2, c, 1);
	c = (hi2 << 22) | (lo2 >> 42);
	const h2 = lo2 & mask42;
	h0 += c * 5;
	c = h0 >> 44;
	h0 &= mask44;
	h1 += c;
	return { h0, h1, h2 };
}

/** (h + m[0]) * r^k + m[1] * r^(k-1) + ... + m[k-1] * r: the k products are independent, so only one carry chain stays serial per k blocks. */
@checks(false)
@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
@inline
function polyStep(ref h: Limbs3, rp: Readonly<Ptr<uint64>>, m: Readonly<Ptr<uint8>>, k: int32): void {
	let d: Wide3 = { lo0: 0, hi0: 0, lo1: 0, hi1: 0, lo2: 0, hi2: 0 };
	for (let i = 0; i < k; i++) {
		const t0 = load64(m + 16 * i);
		const t1 = load64(m + 16 * i + 8);
		let a0 = t0 & mask44;
		let a1 = ((t0 >> 44) | (t1 << 20)) & mask44;
		let a2 = ((t1 >> 24) & mask42) | ((1 as uint64) << 40);
		if (i == 0) {
			a0 += h.h0;
			a1 += h.h1;
			a2 += h.h2;
		}
		d.mulAcc(a0, a1, a2, rp + 5 * (k - 1 - i));
	}
	h = carry(d);
}

@checks(false)
function toLimbs26(l: Ptr<uint64>, a0In: uint64, a1In: uint64, a2In: uint64): void {
	let a0 = a0In;
	let a1 = a1In;
	let a2 = a2In;
	let c: uint64 = 0;
	for (let i = 0; i < 2; i++) {
		c = a0 >> 44;
		a0 &= mask44;
		a1 += c;
		c = a1 >> 44;
		a1 &= mask44;
		a2 += c;
		c = a2 >> 42;
		a2 &= mask42;
		a0 += c * 5;
	}
	c = a0 >> 44;
	a0 &= mask44;
	a1 += c;
	l[0] = a0 & mask26;
	l[1] = ((a0 >> 26) | (a1 << 18)) & mask26;
	l[2] = (a1 >> 8) & mask26;
	l[3] = ((a1 >> 34) | (a2 << 10)) & mask26;
	l[4] = a2 >> 16;
}

@checks(false)
function fromSums26(ref st: PolyState, e0: uint64, e1: uint64, e2: uint64, e3: uint64, e4: uint64): void {
	let d0 = e0;
	let d1 = e1;
	let d2 = e2;
	let d3 = e3;
	let d4 = e4;
	let c = d0 >> 26;
	d0 &= mask26;
	d1 += c;
	c = d1 >> 26;
	d1 &= mask26;
	d2 += c;
	c = d2 >> 26;
	d2 &= mask26;
	d3 += c;
	c = d3 >> 26;
	d3 &= mask26;
	d4 += c;
	c = d4 >> 26;
	d4 &= mask26;
	d0 += c * 5;
	c = d0 >> 26;
	d0 &= mask26;
	d1 += c;
	let lo = d0;
	let hi: uint64 = 0;
	hi = mulAddHi64(hi, lo, d1, (1 as uint64) << 26);
	lo = lo + (d1 << 26);
	hi = mulAddHi64(hi, lo, d2, (1 as uint64) << 52);
	lo = lo + (d2 << 52);
	hi += d3 << 14;
	st.h0 = lo & mask44;
	st.h1 = ((hi << 20) | (lo >> 44)) & mask44;
	st.h2 = (hi >> 24) + (d4 << 16);
}

@checks(false)
function powers26(pw: Ptr<uint64>, ref st: PolyState): void {
	const rp = st.rp as Ptr<uint64>;
	for (let k = 0; k < 4; k++) toLimbs26(pw + 5 * k, rp[5 * k], rp[5 * k + 1], rp[5 * k + 2]);
	for (let k = 0; k < 4; k++) {
		let d: Wide3 = { lo0: 0, hi0: 0, lo1: 0, hi1: 0, lo2: 0, hi2: 0 };
		d.mulAcc(rp[15], rp[16], rp[17], rp + 5 * k);
		const h = carry(d);
		toLimbs26(pw + 5 * (4 + k), h.h0, h.h1, h.h2);
	}
}

@checks(false)
function wipeWords(p: Ptr<uint64>, count: int32): void {
	wipeBytes((p as Ptr<uint8>)[0..count * 8]);
}

when (amd64 || x86_64) {
	@include("immintrin.h");
	@include("cpuid.h");

	extern struct M256 from "__m256i" {}
	extern function mul32(a: M256, b: M256): M256 from "_mm256_mul_epu32";
	extern function add64(a: M256, b: M256): M256 from "_mm256_add_epi64";
	extern function and256(a: M256, b: M256): M256 from "_mm256_and_si256";
	extern function or256(a: M256, b: M256): M256 from "_mm256_or_si256";
	extern function srl64(a: M256, count: int32): M256 from "_mm256_srli_epi64";
	extern function sll64(a: M256, count: int32): M256 from "_mm256_slli_epi64";
	extern function set1(x: int64): M256 from "_mm256_set1_epi64x";
	extern function set4(e3: int64, e2: int64, e1: int64, e0: int64): M256 from "_mm256_set_epi64x";
	extern function loadu(p: Readonly<Ptr<M256>>): M256 from "_mm256_loadu_si256";
	extern function storeu(p: Ptr<M256>, v: M256): void from "_mm256_storeu_si256";
	extern function unpacklo64(a: M256, b: M256): M256 from "_mm256_unpacklo_epi64";
	extern function unpackhi64(a: M256, b: M256): M256 from "_mm256_unpackhi_epi64";
	extern function zeroall(): void from "_mm256_zeroall";
	extern function cpuid(leaf: uint32, a: Ptr<uint32>, b: Ptr<uint32>, c: Ptr<uint32>, d: Ptr<uint32>): int32 from "__get_cpuid";
	extern function cpuidCount(leaf: uint32, sub: uint32, a: Ptr<uint32>, b: Ptr<uint32>, c: Ptr<uint32>, d: Ptr<uint32>): int32 from "__get_cpuid_count";

	struct V5 {
		v0: M256;
		v1: M256;
		v2: M256;
		v3: M256;
		v4: M256;
	}

	const avx2MinBlocks = 32;

	@checks(false)
	function detectAvx2(): boolean {
		let regs: uint32[4] = [0, 0, 0, 0];
		const r = regs as Ptr<uint32>;
		if (cpuid(1, r, r + 1, r + 2, r + 3) == 0 || (regs[2] & (1 << 27)) == 0 || (regs[2] & (1 << 28)) == 0) return false;
		let lo: uint32 = 0;
		let hi: uint32 = 0;
		@emit(`__asm__ volatile("xgetbv" : "=a"(${lo}), "=d"(${hi}) : "c"(0));`);
		return (lo & 6) == 6 && cpuidCount(7, 0, r, r + 1, r + 2, r + 3) != 0 && (regs[1] & (1 << 5)) != 0;
	}

	const avx2Usable: boolean = detectAvx2();

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@inline
	function sum5(x0: M256, x1: M256, x2: M256, x3: M256, x4: M256): M256 {
		return add64(add64(add64(x0, x1), add64(x2, x3)), x4);
	}

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@inline
	function vMul(a: V5, r: V5, s: V5): V5 {
		return {
			v0: sum5(mul32(a.v0, r.v0), mul32(a.v1, s.v4), mul32(a.v2, s.v3), mul32(a.v3, s.v2), mul32(a.v4, s.v1)),
			v1: sum5(mul32(a.v0, r.v1), mul32(a.v1, r.v0), mul32(a.v2, s.v4), mul32(a.v3, s.v3), mul32(a.v4, s.v2)),
			v2: sum5(mul32(a.v0, r.v2), mul32(a.v1, r.v1), mul32(a.v2, r.v0), mul32(a.v3, s.v4), mul32(a.v4, s.v3)),
			v3: sum5(mul32(a.v0, r.v3), mul32(a.v1, r.v2), mul32(a.v2, r.v1), mul32(a.v3, r.v0), mul32(a.v4, s.v4)),
			v4: sum5(mul32(a.v0, r.v4), mul32(a.v1, r.v3), mul32(a.v2, r.v2), mul32(a.v3, r.v1), mul32(a.v4, r.v0)),
		};
	}

	/** Four blocks, one per 64-bit lane in the order b0, b2, b1, b3 that the unpack leaves them in. */
	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@inline
	function vLoad(m: Readonly<Ptr<uint8>>, mask: M256, hibit: M256): V5 {
		const x0 = loadu(m as Readonly<Ptr<M256>>);
		const x1 = loadu((m + 32) as Readonly<Ptr<M256>>);
		const lo = unpacklo64(x0, x1);
		const hi = unpackhi64(x0, x1);
		return {
			v0: and256(lo, mask),
			v1: and256(srl64(lo, 26), mask),
			v2: and256(or256(srl64(lo, 52), sll64(hi, 12)), mask),
			v3: and256(srl64(hi, 14), mask),
			v4: or256(srl64(hi, 40), hibit),
		};
	}

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@inline
	function vCarry(dIn: V5, mask: M256): V5 {
		let d0 = dIn.v0;
		let d1 = dIn.v1;
		let d2 = dIn.v2;
		let d3 = dIn.v3;
		let d4 = dIn.v4;
		let c0 = srl64(d0, 26);
		let c3 = srl64(d3, 26);
		d0 = and256(d0, mask);
		d3 = and256(d3, mask);
		d1 = add64(d1, c0);
		d4 = add64(d4, c3);
		const c1 = srl64(d1, 26);
		const c4 = srl64(d4, 26);
		d1 = and256(d1, mask);
		d4 = and256(d4, mask);
		d2 = add64(d2, c1);
		d0 = add64(d0, add64(c4, sll64(c4, 2)));
		const c2 = srl64(d2, 26);
		c0 = srl64(d0, 26);
		d2 = and256(d2, mask);
		d0 = and256(d0, mask);
		d3 = add64(d3, c2);
		d1 = add64(d1, c0);
		c3 = srl64(d3, 26);
		d3 = and256(d3, mask);
		d4 = add64(d4, c3);
		return { v0: d0, v1: d1, v2: d2, v3: d3, v4: d4 };
	}

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@inline
	function vAdd(a: V5, n: V5): V5 {
		return { v0: add64(a.v0, n.v0), v1: add64(a.v1, n.v1), v2: add64(a.v2, n.v2), v3: add64(a.v3, n.v3), v4: add64(a.v4, n.v4) };
	}

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@inline
	function folded(r: V5): V5 {
		return { v0: r.v0, v1: add64(r.v1, sll64(r.v1, 2)), v2: add64(r.v2, sll64(r.v2, 2)), v3: add64(r.v3, sll64(r.v3, 2)), v4: add64(r.v4, sll64(r.v4, 2)) };
	}

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@inline
	function splat(pw: Ptr<uint64>, k: int32): V5 {
		return {
			v0: set1(pw[5 * k] as int64),
			v1: set1(pw[5 * k + 1] as int64),
			v2: set1(pw[5 * k + 2] as int64),
			v3: set1(pw[5 * k + 3] as int64),
			v4: set1(pw[5 * k + 4] as int64),
		};
	}

	/** The limb i of the powers x, y, z, w in lanes 0 to 3, lane 3 first as _mm256_set_epi64x takes it. */
	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@inline
	function lane(pw: Ptr<uint64>, i: int32, x: int32, y: int32, z: int32, w: int32): M256 {
		return set4(pw[5 * w + i] as int64, pw[5 * z + i] as int64, pw[5 * y + i] as int64, pw[5 * x + i] as int64);
	}

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@inline
	function lanes(pw: Ptr<uint64>, x: int32, y: int32, z: int32, w: int32): V5 {
		return { v0: lane(pw, 0, x, y, z, w), v1: lane(pw, 1, x, y, z, w), v2: lane(pw, 2, x, y, z, w), v3: lane(pw, 3, x, y, z, w), v4: lane(pw, 4, x, y, z, w) };
	}

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@inline
	function startLane(x: M256, n: uint64): M256 {
		return add64(x, set4(0, 0, 0, n as int64));
	}

	@checks(false)
	@codegenDecl("MS_LIB_PRIVATE __attribute__((target(\"avx2\"))) $# $#$#")
	function avx2Blocks(ref st: PolyState, mIn: Readonly<Ptr<uint8>>, steps: int64): void {
		let m = mIn;
		@noInit let pw: uint64[40];
		@noInit let hl: uint64[5];
		const pwp = pw as Ptr<uint64>;
		const hlp = hl as Ptr<uint64>;
		powers26(pwp, st);
		toLimbs26(hlp, st.h0, st.h1, st.h2);
		const mask = set1(0x3ffffff);
		const hibit = set1(1 << 24);
		let r = splat(pwp, 7);
		let s = folded(r);
		let a = vLoad(m, mask, hibit);
		let b = vLoad(m + 64, mask, hibit);
		a = { v0: startLane(a.v0, hl[0]), v1: startLane(a.v1, hl[1]), v2: startLane(a.v2, hl[2]), v3: startLane(a.v3, hl[3]), v4: startLane(a.v4, hl[4]) };
		let d: V5 = a;
		let e: V5 = b;
		for (let g: int64 = 1; g < steps; g++) {
			m = m + 128;
			d = vMul(a, r, s);
			e = vMul(b, r, s);
			d = vCarry(d, mask);
			e = vCarry(e, mask);
			a = vLoad(m, mask, hibit);
			b = vLoad(m + 64, mask, hibit);
			a = vAdd(a, d);
			b = vAdd(b, e);
		}
		r = lanes(pwp, 7, 5, 6, 4);
		s = folded(r);
		d = vMul(a, r, s);
		r = lanes(pwp, 3, 1, 2, 0);
		s = folded(r);
		e = vMul(b, r, s);
		d = vAdd(d, e);
		@noInit let o: uint64[20];
		@noInit let t: uint64[5];
		const op = o as Ptr<uint64>;
		storeu((op) as Ptr<M256>, d.v0);
		storeu((op + 4) as Ptr<M256>, d.v1);
		storeu((op + 8) as Ptr<M256>, d.v2);
		storeu((op + 12) as Ptr<M256>, d.v3);
		storeu((op + 16) as Ptr<M256>, d.v4);
		for (let i = 0; i < 5; i++) t[i] = o[4 * i] + o[4 * i + 1] + o[4 * i + 2] + o[4 * i + 3];
		fromSums26(st, t[0], t[1], t[2], t[3], t[4]);
		zeroall();
		wipeWords(pwp, 40);
		wipeWords(hlp, 5);
		wipeWords(op, 20);
		wipeWords(t as Ptr<uint64>, 5);
	}

	@checks(false)
	function polyVecBlocks(ref st: PolyState, m: Readonly<Ptr<uint8>>, blocks: int64): int64 {
		if (blocks < avx2MinBlocks || !avx2Usable) return 0;
		avx2Blocks(st, m, blocks >> 3);
		return blocks & ~(7 as int64);
	}
} else when (arm64) {
	@include("arm_neon.h");

	extern struct U8x16 from "uint8x16_t" {}
	extern struct U32x2 from "uint32x2_t" {}
	extern struct U64x2 from "uint64x2_t" {}
	extern function vld1q_u8(p: Readonly<Ptr<uint8>>): U8x16;
	extern function vreinterpretq_u64_u8(a: U8x16): U64x2;
	extern function vtrn1q_u64(a: U64x2, b: U64x2): U64x2;
	extern function vtrn2q_u64(a: U64x2, b: U64x2): U64x2;
	extern function vdupq_n_u64(x: uint64): U64x2;
	extern function vandq_u64(a: U64x2, b: U64x2): U64x2;
	extern function vorrq_u64(a: U64x2, b: U64x2): U64x2;
	extern function vaddq_u64(a: U64x2, b: U64x2): U64x2;
	extern function vshrq_n_u64(a: U64x2, count: int32): U64x2;
	extern function vshlq_n_u64(a: U64x2, count: int32): U64x2;
	extern function vmovn_u64(a: U64x2): U32x2;
	extern function vdup_n_u32(x: uint32): U32x2;
	extern function vcreate_u32(x: uint64): U32x2;
	extern function vadd_u32(a: U32x2, b: U32x2): U32x2;
	extern function vmull_u32(a: U32x2, b: U32x2): U64x2;
	extern function vmlal_u32(acc: U64x2, a: U32x2, b: U32x2): U64x2;
	extern function vaddvq_u64(a: U64x2): uint64;

	struct N5 {
		v0: U32x2;
		v1: U32x2;
		v2: U32x2;
		v3: U32x2;
		v4: U32x2;
	}

	struct D5 {
		v0: U64x2;
		v1: U64x2;
		v2: U64x2;
		v3: U64x2;
		v4: U64x2;
	}

	const nv = 3;
	const neonMinBlocks = 24;

	@checks(false)
	@inline
	function nLoad(m: Readonly<Ptr<uint8>>): N5 {
		const x = vreinterpretq_u64_u8(vld1q_u8(m));
		const y = vreinterpretq_u64_u8(vld1q_u8(m + 16));
		const lo = vtrn1q_u64(x, y);
		const hi = vtrn2q_u64(x, y);
		const mask = vdupq_n_u64(0x3ffffff);
		return {
			v0: vmovn_u64(vandq_u64(lo, mask)),
			v1: vmovn_u64(vandq_u64(vshrq_n_u64(lo, 26), mask)),
			v2: vmovn_u64(vandq_u64(vorrq_u64(vshrq_n_u64(lo, 52), vshlq_n_u64(hi, 12)), mask)),
			v3: vmovn_u64(vandq_u64(vshrq_n_u64(hi, 14), mask)),
			v4: vmovn_u64(vorrq_u64(vshrq_n_u64(hi, 40), vdupq_n_u64(1 << 24))),
		};
	}

	@checks(false)
	@inline
	function nMul(a: N5, r: N5, s: N5): D5 {
		let d0 = vmull_u32(a.v0, r.v0);
		let d1 = vmull_u32(a.v0, r.v1);
		let d2 = vmull_u32(a.v0, r.v2);
		let d3 = vmull_u32(a.v0, r.v3);
		let d4 = vmull_u32(a.v0, r.v4);
		d0 = vmlal_u32(d0, a.v1, s.v4);
		d1 = vmlal_u32(d1, a.v1, r.v0);
		d2 = vmlal_u32(d2, a.v1, r.v1);
		d3 = vmlal_u32(d3, a.v1, r.v2);
		d4 = vmlal_u32(d4, a.v1, r.v3);
		d0 = vmlal_u32(d0, a.v2, s.v3);
		d1 = vmlal_u32(d1, a.v2, s.v4);
		d2 = vmlal_u32(d2, a.v2, r.v0);
		d3 = vmlal_u32(d3, a.v2, r.v1);
		d4 = vmlal_u32(d4, a.v2, r.v2);
		d0 = vmlal_u32(d0, a.v3, s.v2);
		d1 = vmlal_u32(d1, a.v3, s.v3);
		d2 = vmlal_u32(d2, a.v3, s.v4);
		d3 = vmlal_u32(d3, a.v3, r.v0);
		d4 = vmlal_u32(d4, a.v3, r.v1);
		d0 = vmlal_u32(d0, a.v4, s.v1);
		d1 = vmlal_u32(d1, a.v4, s.v2);
		d2 = vmlal_u32(d2, a.v4, s.v3);
		d3 = vmlal_u32(d3, a.v4, s.v4);
		d4 = vmlal_u32(d4, a.v4, r.v0);
		return { v0: d0, v1: d1, v2: d2, v3: d3, v4: d4 };
	}

	@checks(false)
	@inline
	function nCarry(dIn: D5): D5 {
		let d0 = dIn.v0;
		let d1 = dIn.v1;
		let d2 = dIn.v2;
		let d3 = dIn.v3;
		let d4 = dIn.v4;
		const mask = vdupq_n_u64(0x3ffffff);
		let c0 = vshrq_n_u64(d0, 26);
		let c3 = vshrq_n_u64(d3, 26);
		d0 = vandq_u64(d0, mask);
		d3 = vandq_u64(d3, mask);
		d1 = vaddq_u64(d1, c0);
		d4 = vaddq_u64(d4, c3);
		const c1 = vshrq_n_u64(d1, 26);
		const c4 = vshrq_n_u64(d4, 26);
		d1 = vandq_u64(d1, mask);
		d4 = vandq_u64(d4, mask);
		d2 = vaddq_u64(d2, c1);
		d0 = vaddq_u64(d0, vaddq_u64(c4, vshlq_n_u64(c4, 2)));
		const c2 = vshrq_n_u64(d2, 26);
		c0 = vshrq_n_u64(d0, 26);
		d2 = vandq_u64(d2, mask);
		d0 = vandq_u64(d0, mask);
		d3 = vaddq_u64(d3, c2);
		d1 = vaddq_u64(d1, c0);
		c3 = vshrq_n_u64(d3, 26);
		d3 = vandq_u64(d3, mask);
		d4 = vaddq_u64(d4, c3);
		return { v0: d0, v1: d1, v2: d2, v3: d3, v4: d4 };
	}

	@checks(false)
	@inline
	function nAdd(a: N5, n: N5): N5 {
		return { v0: vadd_u32(a.v0, n.v0), v1: vadd_u32(a.v1, n.v1), v2: vadd_u32(a.v2, n.v2), v3: vadd_u32(a.v3, n.v3), v4: vadd_u32(a.v4, n.v4) };
	}

	@checks(false)
	@inline
	function nNarrow(d: D5, n: N5): N5 {
		return { v0: vadd_u32(vmovn_u64(d.v0), n.v0), v1: vadd_u32(vmovn_u64(d.v1), n.v1), v2: vadd_u32(vmovn_u64(d.v2), n.v2), v3: vadd_u32(vmovn_u64(d.v3), n.v3), v4: vadd_u32(vmovn_u64(d.v4), n.v4) };
	}

	@checks(false)
	@inline
	function nSplat(pw: Ptr<uint64>, k: int32): N5 {
		return {
			v0: vdup_n_u32(pw[5 * k] as uint32),
			v1: vdup_n_u32(pw[5 * k + 1] as uint32),
			v2: vdup_n_u32(pw[5 * k + 2] as uint32),
			v3: vdup_n_u32(pw[5 * k + 3] as uint32),
			v4: vdup_n_u32(pw[5 * k + 4] as uint32),
		};
	}

	@checks(false)
	@inline
	function nSplatFolded(pw: Ptr<uint64>, k: int32): N5 {
		return {
			v0: vdup_n_u32((pw[5 * k] * 5) as uint32),
			v1: vdup_n_u32((pw[5 * k + 1] * 5) as uint32),
			v2: vdup_n_u32((pw[5 * k + 2] * 5) as uint32),
			v3: vdup_n_u32((pw[5 * k + 3] * 5) as uint32),
			v4: vdup_n_u32((pw[5 * k + 4] * 5) as uint32),
		};
	}

	@checks(false)
	@inline
	function nPair(pw: Ptr<uint64>, x: int32, y: int32, scale: uint64): N5 {
		return {
			v0: vcreate_u32((pw[5 * x] * scale) | ((pw[5 * y] * scale) << 32)),
			v1: vcreate_u32((pw[5 * x + 1] * scale) | ((pw[5 * y + 1] * scale) << 32)),
			v2: vcreate_u32((pw[5 * x + 2] * scale) | ((pw[5 * y + 2] * scale) << 32)),
			v3: vcreate_u32((pw[5 * x + 3] * scale) | ((pw[5 * y + 3] * scale) << 32)),
			v4: vcreate_u32((pw[5 * x + 4] * scale) | ((pw[5 * y + 4] * scale) << 32)),
		};
	}

	@checks(false)
	@inline
	function nStart(a: N5, hl: Ptr<uint64>): N5 {
		return {
			v0: vadd_u32(a.v0, vcreate_u32(hl[0])),
			v1: vadd_u32(a.v1, vcreate_u32(hl[1])),
			v2: vadd_u32(a.v2, vcreate_u32(hl[2])),
			v3: vadd_u32(a.v3, vcreate_u32(hl[3])),
			v4: vadd_u32(a.v4, vcreate_u32(hl[4])),
		};
	}

	@checks(false)
	function neonBlocks(ref st: PolyState, mIn: Readonly<Ptr<uint8>>, steps: int64): void {
		let m = mIn;
		@noInit let pw: uint64[40];
		@noInit let hl: uint64[5];
		const pwp = pw as Ptr<uint64>;
		const hlp = hl as Ptr<uint64>;
		powers26(pwp, st);
		toLimbs26(hlp, st.h0, st.h1, st.h2);
		const r = nSplat(pwp, 2 * nv - 1);
		const s = nSplatFolded(pwp, 2 * nv - 1);
		let a0 = nLoad(m);
		let a1 = nLoad(m + 32);
		let a2 = nLoad(m + 64);
		a0 = nStart(a0, hlp);
		for (let g: int64 = 1; g < steps; g++) {
			m = m + 32 * nv;
			a0 = nNarrow(nCarry(nMul(a0, r, s)), nLoad(m));
			a1 = nNarrow(nCarry(nMul(a1, r, s)), nLoad(m + 32));
			a2 = nNarrow(nCarry(nMul(a2, r, s)), nLoad(m + 64));
		}
		const d0 = nMul(a0, nPair(pwp, 5, 4, 1), nPair(pwp, 5, 4, 5));
		const d1 = nMul(a1, nPair(pwp, 3, 2, 1), nPair(pwp, 3, 2, 5));
		const d2 = nMul(a2, nPair(pwp, 1, 0, 1), nPair(pwp, 1, 0, 5));
		const tot0 = vaddq_u64(vaddq_u64(vaddq_u64(vdupq_n_u64(0), d0.v0), d1.v0), d2.v0);
		const tot1 = vaddq_u64(vaddq_u64(vaddq_u64(vdupq_n_u64(0), d0.v1), d1.v1), d2.v1);
		const tot2 = vaddq_u64(vaddq_u64(vaddq_u64(vdupq_n_u64(0), d0.v2), d1.v2), d2.v2);
		const tot3 = vaddq_u64(vaddq_u64(vaddq_u64(vdupq_n_u64(0), d0.v3), d1.v3), d2.v3);
		const tot4 = vaddq_u64(vaddq_u64(vaddq_u64(vdupq_n_u64(0), d0.v4), d1.v4), d2.v4);
		let t: uint64[5] = [vaddvq_u64(tot0), vaddvq_u64(tot1), vaddvq_u64(tot2), vaddvq_u64(tot3), vaddvq_u64(tot4)];
		fromSums26(st, t[0], t[1], t[2], t[3], t[4]);
		wipeWords(pwp, 40);
		wipeWords(hlp, 5);
		wipeWords(t as Ptr<uint64>, 5);
	}

	@checks(false)
	function polyVecBlocks(ref st: PolyState, m: Readonly<Ptr<uint8>>, blocks: int64): int64 {
		if (blocks < neonMinBlocks) return 0;
		const per = 2 * nv;
		const steps = blocks / per;
		neonBlocks(st, m, steps);
		return steps * per;
	}
}

function wideTierPresent(): boolean {
	when (amd64 || x86_64) {
		return poly1305IfmaAvailable();
	} else {
		return false;
	}
}

@checks(false)
@inline
function takeVector(ref st: PolyState, m: Readonly<Ptr<uint8>>, blocks: int64): int64 {
	when (amd64 || x86_64) {
		@noInit let hl: uint64[3];
		const hlp = hl as Ptr<uint64>;
		hl[0] = st.h0;
		hl[1] = st.h1;
		hl[2] = st.h2;
		const wide = poly1305IfmaBlocks(hlp, st.rp as Ptr<uint64>, m, blocks);
		if (wide > 0) {
			st.h0 = hl[0];
			st.h1 = hl[1];
			st.h2 = hl[2];
		}
		wipeWords(hlp, 3);
		if (wide > 0) return wide;
		return polyVecBlocks(st, m, blocks);
	} else when (arm64) {
		return polyVecBlocks(st, m, blocks);
	} else {
		return 0;
	}
}

@checks(false)
function polyBlocks(ref st: PolyState, mIn: Readonly<Ptr<uint8>>, blocksIn: int64): void {
	let m = mIn;
	let blocks = blocksIn;
	const took = takeVector(st, m, blocks);
	m = m + 16 * took;
	blocks -= took;
	const rp = st.rp as Ptr<uint64>;
	let h: Limbs3 = { h0: st.h0, h1: st.h1, h2: st.h2 };
	while (blocks >= 4) {
		polyStep(h, rp, m, 4);
		m = m + 64;
		blocks -= 4;
	}
	if (blocks >= 2) {
		polyStep(h, rp, m, 2);
		m = m + 32;
		blocks -= 2;
	}
	if (blocks >= 1) {
		polyStep(h, rp, m, 1);
		m = m + 16;
		blocks -= 1;
	}
	st.h0 = h.h0;
	st.h1 = h.h1;
	st.h2 = h.h2;
}

/** Whole 16-byte blocks of data, then the remainder zero-padded to one more block. */
@checks(false)
function polyPadded(ref st: PolyState, data: Readonly<Ptr<uint8>>, len: int64): void {
	polyBlocks(st, data, len >> 4);
	const rest = len & 15;
	if (rest > 0) {
		let block: uint8[16] = [0];
		copyBytes(block as Ptr<void>, (data + (len - rest)) as Readonly<Ptr<void>>, rest as uint64);
		polyBlocks(st, block as Ptr<uint8>, 1);
	}
}

@checks(false)
function polyFinal(ref st: PolyState, mac: Ptr<uint8>, pad: Readonly<Ptr<uint8>>): void {
	let h0 = st.h0;
	let h1 = st.h1;
	let h2 = st.h2;
	let c: uint64 = 0;

	c = h1 >> 44;
	h1 &= mask44;
	h2 += c;
	c = h2 >> 42;
	h2 &= mask42;
	h0 += c * 5;
	c = h0 >> 44;
	h0 &= mask44;
	h1 += c;
	c = h1 >> 44;
	h1 &= mask44;
	h2 += c;
	c = h2 >> 42;
	h2 &= mask42;
	h0 += c * 5;
	c = h0 >> 44;
	h0 &= mask44;
	h1 += c;

	let g0 = h0 + 5;
	c = g0 >> 44;
	g0 &= mask44;
	let g1 = h1 + c;
	c = g1 >> 44;
	g1 &= mask44;
	const g2 = h2 + c - ((1 as uint64) << 42);

	const takeG = (g2 >> 63) - 1;
	const keepH = ~takeG;
	h0 = (h0 & keepH) | (g0 & takeG);
	h1 = (h1 & keepH) | (g1 & takeG);
	h2 = (h2 & keepH) | (g2 & takeG);

	const t0 = load64(pad);
	const t1 = load64(pad + 8);
	h0 += t0 & mask44;
	c = h0 >> 44;
	h0 &= mask44;
	h1 += (((t0 >> 44) | (t1 << 20)) & mask44) + c;
	c = h1 >> 44;
	h1 &= mask44;
	h2 += ((t1 >> 24) & mask42) + c;
	h2 &= mask42;

	const words: uint64[2] = [h0 | (h1 << 44), (h1 >> 20) | (h2 << 24)];
	copyBytes(mac as Ptr<void>, words as Readonly<Ptr<void>>, 16);
}

/** The ChaCha20-Poly1305 tag over `aad` and `text[off, +length)` under `authKey` into `tag`; false when MS_CRYPTO_PORTABLE forces the portable code. */
export function poly1305HwAead(tag: Span<uint8>, authKey: Readonly<Span<uint8>>, aad: Readonly<Span<uint8>>, text: Readonly<Span<uint8>>, off: int64, length: int64): boolean {
	if (portableForced()) return false;
	const key = (authKey as Readonly<Ptr<void>>) as Readonly<Ptr<uint8>>;
	const aadp = (aad as Readonly<Ptr<void>>) as Readonly<Ptr<uint8>>;
	const textp = (text as Readonly<Ptr<void>>) as Readonly<Ptr<uint8>>;
	@noInit let st: PolyState;
	const t0 = load64(key);
	const t1 = load64(key + 8);
	st.rp[0] = t0 & 0xffc0fffffff;
	st.rp[1] = ((t0 >> 44) | (t1 << 20)) & 0xfffffc0ffff;
	st.rp[2] = (t1 >> 24) & 0x00ffffffc0f;
	st.rp[3] = st.rp[1] * (5 << 2);
	st.rp[4] = st.rp[2] * (5 << 2);
	const rp = st.rp as Ptr<uint64>;
	const powers = (aad.length >= 256 || length >= 256) && wideTierPresent() ? 8 : 4;
	for (let k = 1; k < powers; k++) {
		let d: Wide3 = { lo0: 0, hi0: 0, lo1: 0, hi1: 0, lo2: 0, hi2: 0 };
		d.mulAcc(rp[5 * (k - 1)], rp[5 * (k - 1) + 1], rp[5 * (k - 1) + 2], rp);
		const h = carry(d);
		rp[5 * k] = h.h0;
		rp[5 * k + 1] = h.h1;
		rp[5 * k + 2] = h.h2;
		rp[5 * k + 3] = h.h1 * (5 << 2);
		rp[5 * k + 4] = h.h2 * (5 << 2);
	}

	st.h0 = 0;
	st.h1 = 0;
	st.h2 = 0;

	polyPadded(st, aadp, aad.length);
	polyPadded(st, textp + off, length);
	const sizes: uint64[2] = [aad.length as uint64, length as uint64];
	polyBlocks(st, sizes as Ptr<uint8>, 1);
	polyFinal(st, tag as Ptr<uint8>, key + 16);

	wipeBytes((st as Ptr<uint8>)[0..sizeof(PolyState)]);
	return true;
}
