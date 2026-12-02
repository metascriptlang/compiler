/**
 * AES-GCM and AES-CBC on the CPU's AES and carry-less multiply extensions (Arm AES + PMULL, x86-64 AES-NI +
 * PCLMULQDQ): GCM as 8 blocks of CTR and one aggregated GHASH per pass, and CBC, encryption serial and decryption 8
 * blocks per pass. The same algorithm as its differential oracle src/test/crypto/oracle/kernels/aesHw.c. Every entry
 * takes the portable key schedule of std/crypto/pure/aes.ms, and the caller checks aesHwAvailable first.
 */

import { wipeBytes, declassify } from "../secret";
import { pureCpuFeatures } from "../hw";

@include("runtime/crypto/cpuFeatures.h");

when (arm64) {
	@include("arm_neon.h");

	extern struct V from "uint8x16_t" {}
	extern struct U64 from "uint64x2_t" {}
	extern struct U32 from "uint32x4_t" {}
	extern struct P128 from "poly128_t" {}

	extern function vld1q_u8(p: Readonly<Ptr<uint8>>): V;
	extern function vst1q_u8(p: Ptr<uint8>, v: V): void;
	extern function veorq_u8(a: V, b: V): V;
	extern function vrev64q_u8(a: V): V;
	extern function vextq_u8(a: V, b: V, imm: int32): V;
	extern function vdupq_n_u8(x: uint8): V;
	extern function vgetq_lane_u64(v: U64, lane: int32): uint64;
	extern function vreinterpretq_u64_u8(v: V): U64;
	extern function vreinterpretq_u8_u64(v: U64): V;
	extern function vreinterpretq_u8_p128(v: P128): V;
	extern function vreinterpretq_u32_u8(v: V): U32;
	extern function vreinterpretq_u8_u32(v: U32): V;
	extern function vmull_p64(a: uint64, b: uint64): P128;
	extern function vshlq_n_u64(v: U64, n: int32): U64;
	extern function vshrq_n_u64(v: U64, n: int32): U64;
	extern function vsetq_lane_u32(x: uint32, v: U32, lane: int32): U32;
	extern function vaeseq_u8(a: V, k: V): V;
	extern function vaesmcq_u8(a: V): V;
	extern function vaesdq_u8(a: V, k: V): V;
	extern function vaesimcq_u8(a: V): V;
	extern function __builtin_bswap32(x: uint32): uint32;

	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function load(p: Readonly<Ptr<uint8>>): V { return vld1q_u8(p); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function store(p: Ptr<uint8>, v: V): void { vst1q_u8(p, v); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function xorV(a: V, b: V): V { return veorq_u8(a, b); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function bswapV(v: V): V {
		const r = vrev64q_u8(v);
		return vextq_u8(r, r, 8);
	}
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulLL(a: V, b: V): V {
		return vreinterpretq_u8_p128(vmull_p64(vgetq_lane_u64(vreinterpretq_u64_u8(a), 0), vgetq_lane_u64(vreinterpretq_u64_u8(b), 0)));
	}
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulHH(a: V, b: V): V {
		return vreinterpretq_u8_p128(vmull_p64(vgetq_lane_u64(vreinterpretq_u64_u8(a), 1), vgetq_lane_u64(vreinterpretq_u64_u8(b), 1)));
	}
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulLH(a: V, b: V): V {
		return vreinterpretq_u8_p128(vmull_p64(vgetq_lane_u64(vreinterpretq_u64_u8(a), 0), vgetq_lane_u64(vreinterpretq_u64_u8(b), 1)));
	}
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulHL(a: V, b: V): V {
		return vreinterpretq_u8_p128(vmull_p64(vgetq_lane_u64(vreinterpretq_u64_u8(a), 1), vgetq_lane_u64(vreinterpretq_u64_u8(b), 0)));
	}
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function shl1(v: V): V { return vreinterpretq_u8_u64(vshlq_n_u64(vreinterpretq_u64_u8(v), 1)); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function shl5(v: V): V { return vreinterpretq_u8_u64(vshlq_n_u64(vreinterpretq_u64_u8(v), 5)); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function shl57(v: V): V { return vreinterpretq_u8_u64(vshlq_n_u64(vreinterpretq_u64_u8(v), 57)); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function shr1(v: V): V { return vreinterpretq_u8_u64(vshrq_n_u64(vreinterpretq_u64_u8(v), 1)); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function shr5(v: V): V { return vreinterpretq_u8_u64(vshrq_n_u64(vreinterpretq_u64_u8(v), 5)); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function lowToHigh(v: V): V { return vextq_u8(vdupq_n_u8(0), v, 8); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function highToLow(v: V): V { return vextq_u8(v, vdupq_n_u8(0), 8); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function counterBlock(base: V, counter: uint32): V {
		return vreinterpretq_u8_u32(vsetq_lane_u32(__builtin_bswap32(counter), vreinterpretq_u32_u8(base), 3));
	}
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function aesRounds(b: V, rk: Ptr<V>, nr: int32): V {
		let x = b;
		for (let r = 0; r < nr - 1; r++) x = vaesmcq_u8(vaeseq_u8(x, rk[r]));
		return veorq_u8(vaeseq_u8(x, rk[nr - 1]), rk[nr]);
	}
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function encRound8(t: Ptr<V>, k: V): void {
		for (let i = 0; i < 8; i++) t[i] = vaesmcq_u8(vaeseq_u8(t[i], k));
	}
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function aesRounds8N(b: Ptr<V>, rk: Ptr<V>, nr: int32): void {
		@noInit let t: V[8];
		for (let i = 0; i < 8; i++) t[i] = b[i];
		const tp = t as Ptr<V>;
		encRound8(tp, rk[0]); encRound8(tp, rk[1]); encRound8(tp, rk[2]); encRound8(tp, rk[3]); encRound8(tp, rk[4]);
		encRound8(tp, rk[5]); encRound8(tp, rk[6]); encRound8(tp, rk[7]); encRound8(tp, rk[8]);
		if (nr > 10) { encRound8(tp, rk[9]); encRound8(tp, rk[10]); }
		if (nr > 12) { encRound8(tp, rk[11]); encRound8(tp, rk[12]); }
		const k = rk[nr - 1];
		const last = rk[nr];
		for (let i = 0; i < 8; i++) b[i] = veorq_u8(vaeseq_u8(t[i], k), last);
	}
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function aesInvMix(k: V): V { return vaesimcq_u8(k); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function aesDecRounds(b: V, dk: Ptr<V>, nr: int32): V {
		let x = b;
		for (let r = 0; r < nr - 1; r++) x = vaesimcq_u8(vaesdq_u8(x, dk[r]));
		return veorq_u8(vaesdq_u8(x, dk[nr - 1]), dk[nr]);
	}
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function decRound8(t: Ptr<V>, k: V): void {
		for (let i = 0; i < 8; i++) t[i] = vaesimcq_u8(vaesdq_u8(t[i], k));
	}
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function aesDecRounds8N(b: Ptr<V>, dk: Ptr<V>, nr: int32): void {
		@noInit let t: V[8];
		for (let i = 0; i < 8; i++) t[i] = b[i];
		const tp = t as Ptr<V>;
		decRound8(tp, dk[0]); decRound8(tp, dk[1]); decRound8(tp, dk[2]); decRound8(tp, dk[3]); decRound8(tp, dk[4]);
		decRound8(tp, dk[5]); decRound8(tp, dk[6]); decRound8(tp, dk[7]); decRound8(tp, dk[8]);
		if (nr > 10) { decRound8(tp, dk[9]); decRound8(tp, dk[10]); }
		if (nr > 12) { decRound8(tp, dk[11]); decRound8(tp, dk[12]); }
		const k = dk[nr - 1];
		const last = dk[nr];
		for (let i = 0; i < 8; i++) b[i] = veorq_u8(vaesdq_u8(t[i], k), last);
	}
} else when (amd64 || x86_64) {
	@include("immintrin.h");

	extern struct V from "__m128i" {}

	extern function _mm_loadu_si128(p: Readonly<Ptr<V>>): V;
	extern function _mm_storeu_si128(p: Ptr<V>, v: V): void;
	extern function _mm_xor_si128(a: V, b: V): V;
	extern function _mm_shuffle_epi8(a: V, mask: V): V;
	extern function _mm_set_epi8(b15: int32, b14: int32, b13: int32, b12: int32, b11: int32, b10: int32, b9: int32, b8: int32, b7: int32, b6: int32, b5: int32, b4: int32, b3: int32, b2: int32, b1: int32, b0: int32): V;
	extern function _mm_clmulepi64_si128(a: V, b: V, imm: int32): V;
	extern function _mm_slli_epi64(v: V, n: int32): V;
	extern function _mm_srli_epi64(v: V, n: int32): V;
	extern function _mm_slli_si128(v: V, n: int32): V;
	extern function _mm_srli_si128(v: V, n: int32): V;
	extern function _mm_insert_epi32(v: V, x: uint32, lane: int32): V;
	extern function _mm_aesenc_si128(a: V, k: V): V;
	extern function _mm_aesenclast_si128(a: V, k: V): V;
	extern function _mm_aesdec_si128(a: V, k: V): V;
	extern function _mm_aesdeclast_si128(a: V, k: V): V;
	extern function _mm_aesimc_si128(a: V): V;
	extern function __builtin_bswap32(x: uint32): uint32;

	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function load(p: Readonly<Ptr<uint8>>): V { return _mm_loadu_si128(p as Readonly<Ptr<V>>); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function store(p: Ptr<uint8>, v: V): void { _mm_storeu_si128(p as Ptr<V>, v); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function xorV(a: V, b: V): V { return _mm_xor_si128(a, b); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function bswapV(v: V): V { return _mm_shuffle_epi8(v, _mm_set_epi8(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulLL(a: V, b: V): V { return _mm_clmulepi64_si128(a, b, 0x00); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulHH(a: V, b: V): V { return _mm_clmulepi64_si128(a, b, 0x11); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulLH(a: V, b: V): V { return _mm_clmulepi64_si128(a, b, 0x10); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulHL(a: V, b: V): V { return _mm_clmulepi64_si128(a, b, 0x01); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function shl1(v: V): V { return _mm_slli_epi64(v, 1); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function shl5(v: V): V { return _mm_slli_epi64(v, 5); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function shl57(v: V): V { return _mm_slli_epi64(v, 57); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function shr1(v: V): V { return _mm_srli_epi64(v, 1); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function shr5(v: V): V { return _mm_srli_epi64(v, 5); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function lowToHigh(v: V): V { return _mm_slli_si128(v, 8); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function highToLow(v: V): V { return _mm_srli_si128(v, 8); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function counterBlock(base: V, counter: uint32): V {
		return _mm_insert_epi32(base, __builtin_bswap32(counter), 3);
	}
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function aesRounds(b: V, rk: Ptr<V>, nr: int32): V {
		let x = _mm_xor_si128(b, rk[0]);
		for (let r = 1; r < nr; r++) x = _mm_aesenc_si128(x, rk[r]);
		return _mm_aesenclast_si128(x, rk[nr]);
	}
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function encRound8(t: Ptr<V>, k: V): void {
		for (let i = 0; i < 8; i++) t[i] = _mm_aesenc_si128(t[i], k);
	}
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function aesRounds8N(b: Ptr<V>, rk: Ptr<V>, nr: int32): void {
		@noInit let t: V[8];
		const first = rk[0];
		for (let i = 0; i < 8; i++) t[i] = _mm_xor_si128(b[i], first);
		const tp = t as Ptr<V>;
		encRound8(tp, rk[1]); encRound8(tp, rk[2]); encRound8(tp, rk[3]); encRound8(tp, rk[4]); encRound8(tp, rk[5]);
		encRound8(tp, rk[6]); encRound8(tp, rk[7]); encRound8(tp, rk[8]); encRound8(tp, rk[9]);
		if (nr > 10) { encRound8(tp, rk[10]); encRound8(tp, rk[11]); }
		if (nr > 12) { encRound8(tp, rk[12]); encRound8(tp, rk[13]); }
		const last = rk[nr];
		for (let i = 0; i < 8; i++) b[i] = _mm_aesenclast_si128(t[i], last);
	}
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function aesInvMix(k: V): V { return _mm_aesimc_si128(k); }
	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function aesDecRounds(b: V, dk: Ptr<V>, nr: int32): V {
		let x = _mm_xor_si128(b, dk[0]);
		for (let r = 1; r < nr; r++) x = _mm_aesdec_si128(x, dk[r]);
		return _mm_aesdeclast_si128(x, dk[nr]);
	}
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function decRound8(t: Ptr<V>, k: V): void {
		for (let i = 0; i < 8; i++) t[i] = _mm_aesdec_si128(t[i], k);
	}
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function aesDecRounds8N(b: Ptr<V>, dk: Ptr<V>, nr: int32): void {
		@noInit let t: V[8];
		const first = dk[0];
		for (let i = 0; i < 8; i++) t[i] = _mm_xor_si128(b[i], first);
		const tp = t as Ptr<V>;
		decRound8(tp, dk[1]); decRound8(tp, dk[2]); decRound8(tp, dk[3]); decRound8(tp, dk[4]); decRound8(tp, dk[5]);
		decRound8(tp, dk[6]); decRound8(tp, dk[7]); decRound8(tp, dk[8]); decRound8(tp, dk[9]);
		if (nr > 10) { decRound8(tp, dk[10]); decRound8(tp, dk[11]); }
		if (nr > 12) { decRound8(tp, dk[12]); decRound8(tp, dk[13]); }
		const last = dk[nr];
		for (let i = 0; i < 8; i++) b[i] = _mm_aesdeclast_si128(t[i], last);
	}
}
when (arm64 || amd64 || x86_64) {

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function aesRounds8(b: Ptr<V>, rk: Ptr<V>, nr: int32): void {
		if (nr == 10) aesRounds8N(b, rk, 10);
		else if (nr == 12) aesRounds8N(b, rk, 12);
		else aesRounds8N(b, rk, 14);
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function aesDecRounds8(b: Ptr<V>, dk: Ptr<V>, nr: int32): void {
		if (nr == 10) aesDecRounds8N(b, dk, 10);
		else if (nr == 12) aesDecRounds8N(b, dk, 12);
		else aesDecRounds8N(b, dk, 14);
	}

	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulAccumulate(a: V, b: V, ref lo: V, ref mid: V, ref hi: V): void {
		lo = xorV(lo, mulLL(a, b));
		hi = xorV(hi, mulHH(a, b));
		mid = xorV(mid, xorV(mulLH(a, b), mulHL(a, b)));
	}

	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function reduceProduct(loIn: V, midIn: V, hiIn: V): V {
		let lo = xorV(loIn, lowToHigh(midIn));
		let hi = xorV(hiIn, highToLow(midIn));
		let t = shl1(lo);
		t = xorV(t, lo);
		t = shl5(t);
		t = xorV(t, lo);
		t = shl57(t);
		lo = xorV(lo, lowToHigh(t));
		hi = xorV(hi, highToLow(t));
		let u = shr5(lo);
		u = xorV(u, lo);
		u = shr1(u);
		u = xorV(u, lo);
		u = shr1(u);
		return xorV(xorV(hi, u), lo);
	}

	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function fieldMul(a: V, twistedB: V): V {
		let lo = xorV(a, a);
		let mid = lo;
		let hi = lo;
		mulAccumulate(a, twistedB, lo, mid, hi);
		return reduceProduct(lo, mid, hi);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function twist(v: V): V {
		let w: uint64[2] = [];
		store(w as Ptr<uint8>, v);
		const carry = w[1] >> 63;
		let high = (w[1] << 1) | (w[0] >> 63);
		const low = (w[0] << 1) | carry;
		high ^= 0xc200000000000000 & (0 - carry);
		w[0] = low;
		w[1] = high;
		const out = load(w as Ptr<uint8>);
		wipe(w as Ptr<uint8>, 16);
		return out;
	}

	struct Ghash {
		power: V[8];
		acc: V[1];
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function ghashInit(g: Ptr<Ghash>, keyBlock: V): void {
		const h = bswapV(keyBlock);
		g.power[0] = twist(h);
		let p = h;
		for (let i = 1; i < 8; i++) {
			p = fieldMul(p, g.power[0]);
			g.power[i] = twist(p);
		}
		g.acc[0] = xorV(h, h);
	}

	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function ghashBlock(g: Ptr<Ghash>, block: V): void {
		g.acc[0] = fieldMul(xorV(g.acc[0], bswapV(block)), g.power[0]);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function ghashBytes(g: Ptr<Ghash>, bytes: Readonly<Ptr<uint8>>, count: int64): void {
		let p = bytes;
		let n = count;
		while (n >= 16) {
			ghashBlock(g, load(p));
			p += 16;
			n -= 16;
		}
		if (n > 0) {
			let pad: uint8[16] = [];
			for (let i = 0; i < n; i++) pad[i] = p[i];
			ghashBlock(g, load(pad as Ptr<uint8>));
		}
	}

	@codegenDecl("static inline MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function ghash8(g: Ptr<Ghash>, acc: V, c: Ptr<V>): V {
		let lo = xorV(c[0], c[0]);
		let mid = lo;
		let hi = lo;
		mulAccumulate(xorV(acc, bswapV(c[0])), g.power[7], lo, mid, hi);
		for (let i = 1; i < 8; i++) mulAccumulate(bswapV(c[i]), g.power[7 - i], lo, mid, hi);
		return reduceProduct(lo, mid, hi);
	}

	struct Secrets {
		rk: V[15];
		dk: V[15];
		tagMask: V[1];
		g: Ghash;
		block: uint8[16];
		ksBytes: uint8[16];
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function wipe(p: Ptr<uint8>, n: int64): void {
		wipeBytes(p[0..n]);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function wipeSecrets(s: Ptr<Secrets>): void {
		wipe(s as Ptr<uint8>, sizeof(Secrets));
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function gcmRun(s: Ptr<Secrets>, rkBytes: Readonly<Ptr<uint8>>, nr: int32, iv: Readonly<Ptr<uint8>>, aad: Readonly<Ptr<uint8>>, aadLen: int64,
			input: Readonly<Ptr<uint8>>, len: int64, dst: Ptr<uint8>, tag: Ptr<uint8>, decrypt: boolean, crypt: boolean, hash: boolean): void {
		const rk = s.rk as Ptr<V>;
		const g = s.g as Ptr<Ghash>;
		@noInit let ksBlocks: V[8];
		@noInit let ctBlocks: V[8];
		const ks = ksBlocks as Ptr<V>;
		const ct = ctBlocks as Ptr<V>;
		for (let i = 0; i <= nr; i++) rk[i] = load(rkBytes + 16 * i);

		let ivBlock: uint8[16] = [];
		for (let i = 0; i < 12; i++) ivBlock[i] = iv[i];
		const base = load(ivBlock as Ptr<uint8>);
		if (hash) {
			s.tagMask[0] = aesRounds(counterBlock(base, 1), rk, nr);
			ghashInit(g, aesRounds(xorV(base, base), rk, nr));
			ghashBytes(g, aad, aadLen);
		}

		let counter: uint32 = 2;
		let done: int64 = 0;
		let acc = hash ? g.acc[0] : xorV(base, base);
		while (len - done >= 128) {
			if (crypt) {
				for (let i = 0; i < 8; i++) ks[i] = counterBlock(base, counter + (i as uint32));
				counter += 8;
				aesRounds8(ks, rk, nr);
				for (let i = 0; i < 8; i++) {
					const src = load(input + (done + 16 * i));
					const out = xorV(src, ks[i]);
					store(dst + (done + 16 * i), out);
					ct[i] = decrypt ? src : out;
				}
			} else {
				for (let i = 0; i < 8; i++) ct[i] = load(input + (done + 16 * i));
			}
			if (hash) acc = ghash8(g, acc, ct);
			done += 128;
		}
		if (hash) g.acc[0] = acc;
		while (len - done >= 16) {
			const src = load(input + done);
			let text = src;
			if (crypt) {
				const out = xorV(src, aesRounds(counterBlock(base, counter), rk, nr));
				counter += 1;
				store(dst + done, out);
				if (!decrypt) text = out;
			}
			if (hash) ghashBlock(g, text);
			done += 16;
		}
		if (done < len) {
			const rest = len - done;
			const block = s.block as Ptr<uint8>;
			const ksBytes = s.ksBytes as Ptr<uint8>;
			for (let i = 0; i < 16; i++) block[i] = 0;
			for (let i = 0; i < rest; i++) block[i] = input[done + i];
			if (crypt) {
				store(ksBytes, aesRounds(counterBlock(base, counter), rk, nr));
				for (let i = 0; i < rest; i++) dst[done + i] = block[i] ^ ksBytes[i];
				if (!decrypt) {
					for (let i = 0; i < rest; i++) block[i] = dst[done + i];
				}
			}
			if (hash) ghashBlock(g, load(block));
		}

		if (hash) {
			let lengths: uint8[16] = [];
			const aadBits = (aadLen as uint64) * 8;
			const bodyBits = (len as uint64) * 8;
			for (let i = 0; i < 8; i++) {
				lengths[i] = (aadBits >> ((56 - 8 * i) as uint64)) as uint8;
				lengths[8 + i] = (bodyBits >> ((56 - 8 * i) as uint64)) as uint8;
			}
			ghashBlock(g, load(lengths as Ptr<uint8>));
			store(tag, xorV(s.tagMask[0], bswapV(g.acc[0])));
		}
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function gcmHwRun(rk: Readonly<Ptr<uint8>>, nr: int32, iv: Readonly<Ptr<uint8>>, aad: Readonly<Ptr<uint8>>, aadLen: int64,
			input: Readonly<Ptr<uint8>>, len: int64, dst: Ptr<uint8>, tag: Ptr<uint8>, decrypt: boolean): void {
		@noInit let s: Secrets;
		gcmRun(s as Ptr<Secrets>, rk, nr, iv, aad, aadLen, input, len, dst, tag, decrypt, true, true);
		wipeSecrets(s as Ptr<Secrets>);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function gcmHwOpen(rk: Readonly<Ptr<uint8>>, nr: int32, iv: Readonly<Ptr<uint8>>, aad: Readonly<Ptr<uint8>>, aadLen: int64,
			input: Readonly<Ptr<uint8>>, len: int64, tag: Readonly<Ptr<uint8>>, dst: Ptr<uint8>): boolean {
		@noInit let s: Secrets;
		let computed: uint8[16] = [];
		const computedPtr = computed as Ptr<uint8>;
		const sp = s as Ptr<Secrets>;
		gcmRun(sp, rk, nr, iv, aad, aadLen, input, len, dst, computedPtr, true, false, true);
		let diff: uint8 = 0;
		for (let i = 0; i < 16; i++) diff |= computedPtr[i] ^ tag[i];
		const ok = declassify(diff as uint32) == 0;
		if (ok) gcmRun(sp, rk, nr, iv, aad, aadLen, input, len, dst, computedPtr, true, true, false);
		wipe(computedPtr, 16);
		wipeSecrets(sp);
		return ok;
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function cbcHwEncrypt(rkBytes: Readonly<Ptr<uint8>>, nr: int32, iv: Readonly<Ptr<uint8>>, input: Readonly<Ptr<uint8>>, len: int64, dst: Ptr<uint8>): void {
		@noInit let s: Secrets;
		const sp = s as Ptr<Secrets>;
		const rk = s.rk as Ptr<V>;
		for (let i = 0; i <= nr; i++) rk[i] = load(rkBytes + 16 * i);
		let chain = load(iv);
		for (let done: int64 = 0; done + 16 <= len; done += 16) {
			chain = aesRounds(xorV(load(input + done), chain), rk, nr);
			store(dst + done, chain);
		}
		wipeSecrets(sp);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function decryptKeys(s: Ptr<Secrets>, rkBytes: Readonly<Ptr<uint8>>, nr: int32): void {
		const rk = s.rk as Ptr<V>;
		const dk = s.dk as Ptr<V>;
		for (let i = 0; i <= nr; i++) rk[i] = load(rkBytes + 16 * i);
		dk[0] = rk[nr];
		for (let i = 1; i < nr; i++) dk[i] = aesInvMix(rk[nr - i]);
		dk[nr] = rk[0];
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function cbcHwDecrypt(rkBytes: Readonly<Ptr<uint8>>, nr: int32, iv: Readonly<Ptr<uint8>>, input: Readonly<Ptr<uint8>>, len: int64, dst: Ptr<uint8>): void {
		@noInit let s: Secrets;
		const sp = s as Ptr<Secrets>;
		decryptKeys(sp, rkBytes, nr);
		const dk = s.dk as Ptr<V>;
		let prev = load(iv);
		let done: int64 = 0;
		while (len - done >= 128) {
			@noInit let plainBlocks: V[8];
			@noInit let cipherBlocks: V[8];
			const b = plainBlocks as Ptr<V>;
			const c = cipherBlocks as Ptr<V>;
			for (let i = 0; i < 8; i++) {
				c[i] = load(input + (done + 16 * i));
				b[i] = c[i];
			}
			aesDecRounds8(b, dk, nr);
			store(dst + done, xorV(b[0], prev));
			for (let i = 1; i < 8; i++) store(dst + (done + 16 * i), xorV(b[i], c[i - 1]));
			prev = c[7];
			done += 128;
		}
		while (len - done >= 16) {
			const c = load(input + done);
			store(dst + done, xorV(aesDecRounds(c, dk, nr), prev));
			prev = c;
			done += 16;
		}
		wipeSecrets(sp);
	}

	@inline function readPtr(s: Readonly<Span<uint8>>, at: int64): Readonly<Ptr<uint8>> {
		return ((s as Readonly<Ptr<void>>) as Readonly<Ptr<uint8>>) + at;
	}

	@inline function writePtr(s: Span<uint8>, at: int64): Ptr<uint8> {
		return ((s as Ptr<void>) as Ptr<uint8>) + at;
	}

	@inline function roundKeyBytes(keys: Readonly<Span<uint64>>, nr: int32): Readonly<Ptr<uint8>> {
		return (((keys as Readonly<Ptr<void>>) as Readonly<Ptr<uint64>>) + (keys.length - 1 - 2 * (nr + 1))) as Readonly<Ptr<uint8>>;
	}

	@inline function roundCount(keys: Readonly<Span<uint64>>): int32 {
		return keys[keys.length - 1] as int32;
	}
}

const aesFeature = 4;

/** True when AES-GCM and AES-CBC run on the CPU's AES and carry-less multiply extensions. */
export function aesHwAvailable(): boolean {
	when (arm64 || amd64 || x86_64) {
		return (pureCpuFeatures() & aesFeature) != 0;
	} else {
		return false;
	}
}

/** AES-GCM seal of `src[srcAt, +length)` into `dst[dstAt, +length)` (the same range is allowed) and the tag into `tag[tagAt, +16)`. */
export function aesGcmHwSeal(
	keys: Readonly<Span<uint64>>,
	nonce: Readonly<Span<uint8>>,
	aad: Readonly<Span<uint8>>,
	src: Readonly<Span<uint8>>,
	srcAt: int64,
	length: int64,
	dst: Span<uint8>,
	dstAt: int64,
	tag: Span<uint8>,
	tagAt: int64,
): void {
	when (arm64 || amd64 || x86_64) {
		const nr = roundCount(keys);
		gcmHwRun(roundKeyBytes(keys, nr), nr, readPtr(nonce, 0), readPtr(aad, 0), aad.length, readPtr(src, srcAt), length, writePtr(dst, dstAt), writePtr(tag, tagAt), false);
	} else {
		throw new Error("aesGcmHwSeal: no AES kernel for this cpu; callers check aesHwAvailable first");
	}
}

/** AES-GCM open: true with the plain text in `dst[dstAt, +length)`, or false with `dst` untouched when the tag does not verify. */
export function aesGcmHwOpen(
	keys: Readonly<Span<uint64>>,
	nonce: Readonly<Span<uint8>>,
	aad: Readonly<Span<uint8>>,
	src: Readonly<Span<uint8>>,
	srcAt: int64,
	length: int64,
	tag: Readonly<Span<uint8>>,
	tagAt: int64,
	dst: Span<uint8>,
	dstAt: int64,
): boolean {
	when (arm64 || amd64 || x86_64) {
		const nr = roundCount(keys);
		return gcmHwOpen(roundKeyBytes(keys, nr), nr, readPtr(nonce, 0), readPtr(aad, 0), aad.length, readPtr(src, srcAt), length, readPtr(tag, tagAt), writePtr(dst, dstAt));
	} else {
		throw new Error("aesGcmHwOpen: no AES kernel for this cpu; callers check aesHwAvailable first");
	}
}

/** AES-GCM open in one pass into a buffer only the caller holds: true with the plain text in `dst[dstAt, +length)`, or false with that range zeroed. */
export function aesGcmHwOpenFresh(
	keys: Readonly<Span<uint64>>,
	nonce: Readonly<Span<uint8>>,
	aad: Readonly<Span<uint8>>,
	src: Readonly<Span<uint8>>,
	srcAt: int64,
	length: int64,
	tag: Readonly<Span<uint8>>,
	tagAt: int64,
	dst: Span<uint8>,
	dstAt: int64,
): boolean {
	when (arm64 || amd64 || x86_64) {
		const nr = roundCount(keys);
		const out = writePtr(dst, dstAt);
		let computed: uint8[16] = [];
		const computedPtr = computed as Ptr<uint8>;
		gcmHwRun(roundKeyBytes(keys, nr), nr, readPtr(nonce, 0), readPtr(aad, 0), aad.length, readPtr(src, srcAt), length, out, computedPtr, true);
		const tagPtr = readPtr(tag, tagAt);
		let diff: uint8 = 0;
		for (let i = 0; i < 16; i++) diff |= computedPtr[i] ^ tagPtr[i];
		wipe(computedPtr, 16);
		if (declassify(diff as uint32) != 0) {
			wipe(out, length);
			return false;
		}
		return true;
	} else {
		throw new Error("aesGcmHwOpenFresh: no AES kernel for this cpu; callers check aesHwAvailable first");
	}
}

/** AES-CBC encryption of the whole blocks of `src` into `dst`, then of `dst`'s last block, which the caller filled with the rest of `src` and the padding, in place. */
export function aesCbcHwEncrypt(
	keys: Readonly<Span<uint64>>,
	iv: Readonly<Span<uint8>>,
	src: Readonly<Span<uint8>>,
	dst: Span<uint8>,
): void {
	when (arm64 || amd64 || x86_64) {
		const nr = roundCount(keys);
		const rk = roundKeyBytes(keys, nr);
		const out = writePtr(dst, 0);
		const whole = dst.length - 16;
		cbcHwEncrypt(rk, nr, readPtr(iv, 0), readPtr(src, 0), whole, out);
		cbcHwEncrypt(rk, nr, whole != 0 ? out + (whole - 16) : readPtr(iv, 0), out + whole, 16, out + whole);
	} else {
		throw new Error("aesCbcHwEncrypt: no AES kernel for this cpu; callers check aesHwAvailable first");
	}
}

/** AES-CBC decryption of the whole blocks of `src` into `dst` of the same length. */
export function aesCbcHwDecrypt(
	keys: Readonly<Span<uint64>>,
	iv: Readonly<Span<uint8>>,
	src: Readonly<Span<uint8>>,
	dst: Span<uint8>,
): void {
	when (arm64 || amd64 || x86_64) {
		const nr = roundCount(keys);
		cbcHwDecrypt(roundKeyBytes(keys, nr), nr, readPtr(iv, 0), readPtr(src, 0), src.length, writePtr(dst, 0));
	} else {
		throw new Error("aesCbcHwDecrypt: no AES kernel for this cpu; callers check aesHwAvailable first");
	}
}
