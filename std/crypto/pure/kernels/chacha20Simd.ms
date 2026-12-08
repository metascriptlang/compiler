when (arm64 || amd64 || x86_64) {
	import { portableForced } from "../hw";
}

@include("string.h");

extern function memset(p: Ptr<uint8>, c: int32, n: int64): Ptr<uint8>;

@checks(false)
function wipe(p: Ptr<uint8>, n: int64): void {
	memset(p, 0, n);
	@emit(`__asm__ volatile("" : : "r"(${p}) : "memory");`);
}

const SIGMA: uint32[4] = [0x61707865, 0x3320646e, 0x79622d32, 0x6b206574];

@checks(false)
function loadBase(base: Ptr<uint32>, key: Readonly<Span<uint32>>, nonce: Readonly<Span<uint32>>, counter: uint32): void {
	for (let i: int32 = 0; i < 4; i++) base[i] = SIGMA[i];
	for (let i: int32 = 0; i < 8; i++) base[4 + i] = key[i];
	base[12] = counter;
	base[13] = nonce[0];
	base[14] = nonce[1];
	base[15] = nonce[2];
}

when (arm64) {
	@include("arm_neon.h");

	export function chachaSimdForceSse2(on: boolean): void {}

	extern struct U32x4 from "uint32x4_t" {}
	extern struct U32x4x2 from "uint32x4x2_t" { val: U32x4[2]; }
	extern struct U16x8 from "uint16x8_t" {}
	extern struct U8x16 from "uint8x16_t" {}
	extern struct U64x2 from "uint64x2_t" {}
	extern struct U64x1 from "uint64x1_t" {}

	extern function vld1q_u32(p: Readonly<Ptr<uint32>>): U32x4;
	extern function vld1q_u8(p: Readonly<Ptr<uint8>>): U8x16;
	extern function vst1q_u8(p: Ptr<uint8>, v: U8x16): void;
	extern function vdupq_n_u32(v: uint32): U32x4;
	extern function vaddq_u32(a: U32x4, b: U32x4): U32x4;
	extern function veorq_u32(a: U32x4, b: U32x4): U32x4;
	extern function veorq_u8(a: U8x16, b: U8x16): U8x16;
	extern function vshlq_n_u32(a: U32x4, n: int32): U32x4;
	extern function vsriq_n_u32(a: U32x4, b: U32x4, n: int32): U32x4;
	extern function vreinterpretq_u16_u32(a: U32x4): U16x8;
	extern function vreinterpretq_u32_u16(a: U16x8): U32x4;
	extern function vreinterpretq_u8_u32(a: U32x4): U8x16;
	extern function vreinterpretq_u32_u8(a: U8x16): U32x4;
	extern function vreinterpretq_u64_u32(a: U32x4): U64x2;
	extern function vreinterpretq_u8_u64(a: U64x2): U8x16;
	extern function vrev32q_u16(a: U16x8): U16x8;
	extern function vqtbl1q_u8(a: U8x16, idx: U8x16): U8x16;
	extern function vtrnq_u32(a: U32x4, b: U32x4): U32x4x2;
	extern function vget_low_u64(a: U64x2): U64x1;
	extern function vget_high_u64(a: U64x2): U64x1;
	extern function vcombine_u64(a: U64x1, b: U64x1): U64x2;

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline function rotl12(x: U32x4): U32x4 {
		return vsriq_n_u32(vshlq_n_u32(x, 12), x, 20);
	}

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline function rotl7(x: U32x4): U32x4 {
		return vsriq_n_u32(vshlq_n_u32(x, 7), x, 25);
	}

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline function qr(x: Ptr<U32x4>, a: int32, b: int32, c: int32, d: int32, rot8: U8x16): void {
		x[a] = vaddq_u32(x[a], x[b]);
		x[d] = vreinterpretq_u32_u16(vrev32q_u16(vreinterpretq_u16_u32(veorq_u32(x[d], x[a]))));
		x[c] = vaddq_u32(x[c], x[d]);
		x[b] = rotl12(veorq_u32(x[b], x[c]));
		x[a] = vaddq_u32(x[a], x[b]);
		x[d] = vreinterpretq_u32_u8(vqtbl1q_u8(vreinterpretq_u8_u32(veorq_u32(x[d], x[a])), rot8));
		x[c] = vaddq_u32(x[c], x[d]);
		x[b] = rotl7(veorq_u32(x[b], x[c]));
	}

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline function doubleRound(x: Ptr<U32x4>, rot8: U8x16): void {
		qr(x, 0, 4, 8, 12, rot8);
		qr(x, 1, 5, 9, 13, rot8);
		qr(x, 2, 6, 10, 14, rot8);
		qr(x, 3, 7, 11, 15, rot8);
		qr(x, 0, 5, 10, 15, rot8);
		qr(x, 1, 6, 11, 12, rot8);
		qr(x, 2, 7, 8, 13, rot8);
		qr(x, 3, 4, 9, 14, rot8);
	}

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline function rotr32(x: uint32, n: uint32): uint32 {
		return ((x >> n) | (x << (32 - n))) as uint32;
	}

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline function sqr(z: Ptr<uint32>, a: int32, b: int32, c: int32, d: int32): void {
		z[a] += z[b];
		z[d] = rotr32(z[d] ^ z[a], 16);
		z[c] += z[d];
		z[b] = rotr32(z[b] ^ z[c], 20);
		z[a] += z[b];
		z[d] = rotr32(z[d] ^ z[a], 24);
		z[c] += z[d];
		z[b] = rotr32(z[b] ^ z[c], 25);
	}

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline function scalarDoubleRound(z: Ptr<uint32>): void {
		sqr(z, 0, 4, 8, 12);
		sqr(z, 1, 5, 9, 13);
		sqr(z, 2, 6, 10, 14);
		sqr(z, 3, 7, 11, 15);
		sqr(z, 0, 5, 10, 15);
		sqr(z, 1, 6, 11, 12);
		sqr(z, 2, 7, 8, 13);
		sqr(z, 3, 4, 9, 14);
	}

	@checks(false)
	function storeSet(x: Ptr<U32x4>, dst: Ptr<uint8>, src: Readonly<Ptr<uint8>>): void {
		for (let g: int32 = 0; g < 4; g++) {
			const a = vtrnq_u32(x[4 * g], x[4 * g + 1]);
			const b = vtrnq_u32(x[4 * g + 2], x[4 * g + 3]);
			const a0 = vreinterpretq_u64_u32(a.val[0]);
			const a1 = vreinterpretq_u64_u32(a.val[1]);
			const b0 = vreinterpretq_u64_u32(b.val[0]);
			const b1 = vreinterpretq_u64_u32(b.val[1]);
			const row0 = vcombine_u64(vget_low_u64(a0), vget_low_u64(b0));
			const row1 = vcombine_u64(vget_low_u64(a1), vget_low_u64(b1));
			const row2 = vcombine_u64(vget_high_u64(a0), vget_high_u64(b0));
			const row3 = vcombine_u64(vget_high_u64(a1), vget_high_u64(b1));
			const at = g * 16;
			vst1q_u8(dst + at, veorq_u8(vreinterpretq_u8_u64(row0), vld1q_u8(src + at)));
			vst1q_u8(dst + (64 + at), veorq_u8(vreinterpretq_u8_u64(row1), vld1q_u8(src + (64 + at))));
			vst1q_u8(dst + (128 + at), veorq_u8(vreinterpretq_u8_u64(row2), vld1q_u8(src + (128 + at))));
			vst1q_u8(dst + (192 + at), veorq_u8(vreinterpretq_u8_u64(row3), vld1q_u8(src + (192 + at))));
		}
	}

	@checks(false)
	function simdXor(dst: Ptr<uint8>, src: Readonly<Ptr<uint8>>, n: int64, base: Ptr<uint32>, ref ctr: uint64): int64 {
		const lanes: uint32[4] = [0, 1, 2, 3];
		const rot8Idx: uint8[16] = [3, 0, 1, 2, 7, 4, 5, 6, 11, 8, 9, 10, 15, 12, 13, 14];
		const lane = vld1q_u32(lanes as Ptr<uint32>);
		const rot8 = vld1q_u8(rot8Idx as Ptr<uint8>);
		const four = vdupq_n_u32(4);
		let done: int64 = 0;

		@noInit let s: U32x4[16];
		@noInit let x: U32x4[16];
		@noInit let y: U32x4[16];
		@noInit let z: uint32[16];
		@noInit let k: uint32[16];
		const sp = s as Ptr<U32x4>;
		const xp = x as Ptr<U32x4>;
		const yp = y as Ptr<U32x4>;
		const zp = z as Ptr<uint32>;
		const kp = k as Ptr<uint32>;

		while (n - done >= 576 && (ctr as uint32) <= 0xfffffff6) {
			base[12] = ctr as uint32;
			base[13] = (ctr >> 32) as uint32;
			for (let i: int32 = 0; i < 16; i++) sp[i] = vdupq_n_u32(base[i]);
			sp[12] = vaddq_u32(sp[12], lane);
			for (let i: int32 = 0; i < 16; i++) {
				xp[i] = sp[i];
				yp[i] = sp[i];
			}
			yp[12] = vaddq_u32(yp[12], four);
			for (let i: int32 = 0; i < 16; i++) zp[i] = base[i];
			zp[12] = (ctr + 8) as uint32;
			zp[13] = ((ctr + 8) >> 32) as uint32;
			for (let r: int32 = 0; r < 10; r++) {
				doubleRound(xp, rot8);
				doubleRound(yp, rot8);
				scalarDoubleRound(zp);
			}
			for (let i: int32 = 0; i < 16; i++) xp[i] = vaddq_u32(xp[i], sp[i]);
			sp[12] = vaddq_u32(sp[12], four);
			for (let i: int32 = 0; i < 16; i++) yp[i] = vaddq_u32(yp[i], sp[i]);
			for (let i: int32 = 0; i < 16; i++) kp[i] = base[i];
			kp[12] = (ctr + 8) as uint32;
			kp[13] = ((ctr + 8) >> 32) as uint32;
			for (let i: int32 = 0; i < 16; i++) kp[i] += zp[i];
			storeSet(xp, dst + done, src + done);
			storeSet(yp, dst + (done + 256), src + (done + 256));
			const kb = kp as Readonly<Ptr<uint8>>;
			for (let g: int32 = 0; g < 4; g++) {
				const v = veorq_u8(vld1q_u8(kb + (g * 16)), vld1q_u8(src + (done + 512 + g * 16)));
				vst1q_u8(dst + (done + 512 + g * 16), v);
			}
			done += 576;
			ctr += 9;
		}

		while (n - done >= 256 && (ctr as uint32) <= 0xfffffffb) {
			base[12] = ctr as uint32;
			base[13] = (ctr >> 32) as uint32;
			for (let i: int32 = 0; i < 16; i++) sp[i] = vdupq_n_u32(base[i]);
			sp[12] = vaddq_u32(sp[12], lane);
			for (let i: int32 = 0; i < 16; i++) xp[i] = sp[i];
			for (let r: int32 = 0; r < 10; r++) doubleRound(xp, rot8);
			for (let i: int32 = 0; i < 16; i++) xp[i] = vaddq_u32(xp[i], sp[i]);
			storeSet(xp, dst + done, src + done);
			done += 256;
			ctr += 4;
		}

		wipe(base as Ptr<uint8>, 64);
		wipe(sp as Ptr<uint8>, 256);
		wipe(xp as Ptr<uint8>, 256);
		wipe(yp as Ptr<uint8>, 256);
		wipe(zp as Ptr<uint8>, 64);
		wipe(kp as Ptr<uint8>, 64);
		return done;
	}
} else when (amd64 || x86_64) {
	@include("immintrin.h");
	@include("cpuid.h");

	extern struct M128 from "__m128i" {}
	extern struct M256 from "__m256i" {}

	extern function _mm_loadu_si128(p: Readonly<Ptr<M128>>): M128;
	extern function _mm_storeu_si128(p: Ptr<M128>, v: M128): void;
	extern function _mm_set1_epi32(v: uint32): M128;
	extern function _mm_set_epi32(e3: int32, e2: int32, e1: int32, e0: int32): M128;
	extern function _mm_add_epi32(a: M128, b: M128): M128;
	extern function _mm_xor_si128(a: M128, b: M128): M128;
	extern function _mm_or_si128(a: M128, b: M128): M128;
	extern function _mm_slli_epi32(a: M128, n: int32): M128;
	extern function _mm_srli_epi32(a: M128, n: int32): M128;
	extern function _mm_unpacklo_epi32(a: M128, b: M128): M128;
	extern function _mm_unpackhi_epi32(a: M128, b: M128): M128;
	extern function _mm_unpacklo_epi64(a: M128, b: M128): M128;
	extern function _mm_unpackhi_epi64(a: M128, b: M128): M128;

	extern function _mm256_loadu_si256(p: Readonly<Ptr<M256>>): M256;
	extern function _mm256_storeu_si256(p: Ptr<M256>, v: M256): void;
	extern function _mm256_set1_epi32(v: uint32): M256;
	extern function _mm256_set_epi32(e7: int32, e6: int32, e5: int32, e4: int32, e3: int32, e2: int32, e1: int32, e0: int32): M256;
	extern function _mm256_set_epi8(e31: int8, e30: int8, e29: int8, e28: int8, e27: int8, e26: int8, e25: int8, e24: int8, e23: int8, e22: int8, e21: int8, e20: int8, e19: int8, e18: int8, e17: int8, e16: int8, e15: int8, e14: int8, e13: int8, e12: int8, e11: int8, e10: int8, e9: int8, e8: int8, e7: int8, e6: int8, e5: int8, e4: int8, e3: int8, e2: int8, e1: int8, e0: int8): M256;
	extern function _mm256_add_epi32(a: M256, b: M256): M256;
	extern function _mm256_xor_si256(a: M256, b: M256): M256;
	extern function _mm256_or_si256(a: M256, b: M256): M256;
	extern function _mm256_slli_epi32(a: M256, n: int32): M256;
	extern function _mm256_srli_epi32(a: M256, n: int32): M256;
	extern function _mm256_shuffle_epi8(a: M256, b: M256): M256;
	extern function _mm256_unpacklo_epi32(a: M256, b: M256): M256;
	extern function _mm256_unpackhi_epi32(a: M256, b: M256): M256;
	extern function _mm256_unpacklo_epi64(a: M256, b: M256): M256;
	extern function _mm256_unpackhi_epi64(a: M256, b: M256): M256;
	extern function _mm256_permute2x128_si256(a: M256, b: M256, imm: int32): M256;

	extern function __get_cpuid(level: uint32, a: Ptr<uint32>, b: Ptr<uint32>, c: Ptr<uint32>, d: Ptr<uint32>): int32;
	extern function __get_cpuid_count(level: uint32, sub: uint32, a: Ptr<uint32>, b: Ptr<uint32>, c: Ptr<uint32>, d: Ptr<uint32>): int32;

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline function rotl(x: M128, n: int32): M128 {
		return _mm_or_si128(_mm_slli_epi32(x, n), _mm_srli_epi32(x, 32 - n));
	}

	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline)) $# $#$#")
	@inline function qr(x: Ptr<M128>, a: int32, b: int32, c: int32, d: int32): void {
		x[a] = _mm_add_epi32(x[a], x[b]);
		x[d] = rotl(_mm_xor_si128(x[d], x[a]), 16);
		x[c] = _mm_add_epi32(x[c], x[d]);
		x[b] = rotl(_mm_xor_si128(x[b], x[c]), 12);
		x[a] = _mm_add_epi32(x[a], x[b]);
		x[d] = rotl(_mm_xor_si128(x[d], x[a]), 8);
		x[c] = _mm_add_epi32(x[c], x[d]);
		x[b] = rotl(_mm_xor_si128(x[b], x[c]), 7);
	}

	@checks(false)
	function storeSet(x: Ptr<M128>, dst: Ptr<uint8>, src: Readonly<Ptr<uint8>>): void {
		for (let g: int32 = 0; g < 4; g++) {
			const a0 = _mm_unpacklo_epi32(x[4 * g], x[4 * g + 1]);
			const a1 = _mm_unpackhi_epi32(x[4 * g], x[4 * g + 1]);
			const b0 = _mm_unpacklo_epi32(x[4 * g + 2], x[4 * g + 3]);
			const b1 = _mm_unpackhi_epi32(x[4 * g + 2], x[4 * g + 3]);
			const row0 = _mm_unpacklo_epi64(a0, b0);
			const row1 = _mm_unpackhi_epi64(a0, b0);
			const row2 = _mm_unpacklo_epi64(a1, b1);
			const row3 = _mm_unpackhi_epi64(a1, b1);
			const at = g * 16;
			_mm_storeu_si128((dst + at) as Ptr<M128>, _mm_xor_si128(row0, _mm_loadu_si128((src + at) as Readonly<Ptr<M128>>)));
			_mm_storeu_si128((dst + (64 + at)) as Ptr<M128>, _mm_xor_si128(row1, _mm_loadu_si128((src + (64 + at)) as Readonly<Ptr<M128>>)));
			_mm_storeu_si128((dst + (128 + at)) as Ptr<M128>, _mm_xor_si128(row2, _mm_loadu_si128((src + (128 + at)) as Readonly<Ptr<M128>>)));
			_mm_storeu_si128((dst + (192 + at)) as Ptr<M128>, _mm_xor_si128(row3, _mm_loadu_si128((src + (192 + at)) as Readonly<Ptr<M128>>)));
		}
	}

	@checks(false)
	function detectAvx2(): boolean {
		let regs: uint32[4] = [0, 0, 0, 0];
		const r = regs as Ptr<uint32>;
		if (__get_cpuid(1, r, r + 1, r + 2, r + 3) == 0 || (regs[2] & (1 << 27)) == 0 || (regs[2] & (1 << 28)) == 0) return false;
		let lo: uint32 = 0;
		let hi: uint32 = 0;
		@emit(`__asm__ volatile("xgetbv" : "=a"(${lo}), "=d"(${hi}) : "c"(0));`);
		return (lo & 6) == 6 && __get_cpuid_count(7, 0, r, r + 1, r + 2, r + 3) != 0 && (regs[1] & (1 << 5)) != 0;
	}

	const avx2Usable: boolean = detectAvx2();
	let sse2Forced: boolean = false;

	/** Runs the 4-block path on a CPU that has the 8-block one, so the tests and the bench reach it. */
	export function chachaSimdForceSse2(on: boolean): void {
		sse2Forced = on;
	}

	/** One quarter round on eight blocks at once; the shuffles take the 16 and 8 bit rotations. Needs the avx2 target feature. */
	@checks(false)
	@codegenDecl("static inline __attribute__((always_inline, target(\"avx2\"))) $# $#$#")
	@inline function qr8(x: Ptr<M256>, a: int32, b: int32, c: int32, d: int32, rot16: M256, rot8: M256): void {
		x[a] = _mm256_add_epi32(x[a], x[b]);
		x[d] = _mm256_shuffle_epi8(_mm256_xor_si256(x[d], x[a]), rot16);
		x[c] = _mm256_add_epi32(x[c], x[d]);
		const t12 = _mm256_xor_si256(x[b], x[c]);
		x[b] = _mm256_or_si256(_mm256_slli_epi32(t12, 12), _mm256_srli_epi32(t12, 20));
		x[a] = _mm256_add_epi32(x[a], x[b]);
		x[d] = _mm256_shuffle_epi8(_mm256_xor_si256(x[d], x[a]), rot8);
		x[c] = _mm256_add_epi32(x[c], x[d]);
		const t7 = _mm256_xor_si256(x[b], x[c]);
		x[b] = _mm256_or_si256(_mm256_slli_epi32(t7, 7), _mm256_srli_epi32(t7, 25));
	}

	/** Word i of eight consecutive blocks in one ymm register. Needs the avx2 target feature. */
	@checks(false)
	@codegenDecl("MS_LIB_PRIVATE __attribute__((target(\"avx2\"))) $# $#$#")
	function avx2Xor(dst: Ptr<uint8>, src: Readonly<Ptr<uint8>>, n: int64, base: Ptr<uint32>, ref ctr: uint64): int64 {
		const lane = _mm256_set_epi32(7, 6, 5, 4, 3, 2, 1, 0);
		const rot16 = _mm256_set_epi8(13, 12, 15, 14, 9, 8, 11, 10, 5, 4, 7, 6, 1, 0, 3, 2, 13, 12, 15, 14, 9, 8, 11, 10, 5, 4, 7, 6, 1, 0, 3, 2);
		const rot8 = _mm256_set_epi8(14, 13, 12, 15, 10, 9, 8, 11, 6, 5, 4, 7, 2, 1, 0, 3, 14, 13, 12, 15, 10, 9, 8, 11, 6, 5, 4, 7, 2, 1, 0, 3);
		@noInit let s: M256[16];
		@noInit let x: M256[16];
		const sp = s as Ptr<M256>;
		const xp = x as Ptr<M256>;
		let done: int64 = 0;
		if (n >= 512) {
			for (let i: int32 = 0; i < 16; i++) sp[i] = _mm256_set1_epi32(base[i]);
		}
		while (n - done >= 512 && (ctr as uint32) <= 0xfffffff7) {
			const word12 = _mm256_add_epi32(_mm256_set1_epi32(ctr as uint32), lane);
			const word13 = _mm256_set1_epi32((ctr >> 32) as uint32);
			sp[12] = word12;
			sp[13] = word13;
			for (let i: int32 = 0; i < 12; i++) xp[i] = sp[i];
			xp[12] = word12;
			xp[13] = word13;
			xp[14] = sp[14];
			xp[15] = sp[15];
			for (let r: int32 = 0; r < 10; r++) {
				qr8(xp, 0, 4, 8, 12, rot16, rot8);
				qr8(xp, 1, 5, 9, 13, rot16, rot8);
				qr8(xp, 2, 6, 10, 14, rot16, rot8);
				qr8(xp, 3, 7, 11, 15, rot16, rot8);
				qr8(xp, 0, 5, 10, 15, rot16, rot8);
				qr8(xp, 1, 6, 11, 12, rot16, rot8);
				qr8(xp, 2, 7, 8, 13, rot16, rot8);
				qr8(xp, 3, 4, 9, 14, rot16, rot8);
			}
			for (let i: int32 = 0; i < 16; i++) xp[i] = _mm256_add_epi32(xp[i], sp[i]);
			for (let g: int32 = 0; g < 2; g++) {
				const w = xp + (8 * g);
				const a0 = _mm256_unpacklo_epi32(w[0], w[1]);
				const a1 = _mm256_unpackhi_epi32(w[0], w[1]);
				const a2 = _mm256_unpacklo_epi32(w[2], w[3]);
				const a3 = _mm256_unpackhi_epi32(w[2], w[3]);
				const a4 = _mm256_unpacklo_epi32(w[4], w[5]);
				const a5 = _mm256_unpackhi_epi32(w[4], w[5]);
				const a6 = _mm256_unpacklo_epi32(w[6], w[7]);
				const a7 = _mm256_unpackhi_epi32(w[6], w[7]);
				const b0 = _mm256_unpacklo_epi64(a0, a2);
				const b1 = _mm256_unpackhi_epi64(a0, a2);
				const b2 = _mm256_unpacklo_epi64(a1, a3);
				const b3 = _mm256_unpackhi_epi64(a1, a3);
				const b4 = _mm256_unpacklo_epi64(a4, a6);
				const b5 = _mm256_unpackhi_epi64(a4, a6);
				const b6 = _mm256_unpacklo_epi64(a5, a7);
				const b7 = _mm256_unpackhi_epi64(a5, a7);
				const at = done + g * 32;
				_mm256_storeu_si256((dst + at) as Ptr<M256>, _mm256_xor_si256(_mm256_permute2x128_si256(b0, b4, 0x20), _mm256_loadu_si256((src + at) as Readonly<Ptr<M256>>)));
				_mm256_storeu_si256((dst + (at + 64)) as Ptr<M256>, _mm256_xor_si256(_mm256_permute2x128_si256(b1, b5, 0x20), _mm256_loadu_si256((src + (at + 64)) as Readonly<Ptr<M256>>)));
				_mm256_storeu_si256((dst + (at + 128)) as Ptr<M256>, _mm256_xor_si256(_mm256_permute2x128_si256(b2, b6, 0x20), _mm256_loadu_si256((src + (at + 128)) as Readonly<Ptr<M256>>)));
				_mm256_storeu_si256((dst + (at + 192)) as Ptr<M256>, _mm256_xor_si256(_mm256_permute2x128_si256(b3, b7, 0x20), _mm256_loadu_si256((src + (at + 192)) as Readonly<Ptr<M256>>)));
				_mm256_storeu_si256((dst + (at + 256)) as Ptr<M256>, _mm256_xor_si256(_mm256_permute2x128_si256(b0, b4, 0x31), _mm256_loadu_si256((src + (at + 256)) as Readonly<Ptr<M256>>)));
				_mm256_storeu_si256((dst + (at + 320)) as Ptr<M256>, _mm256_xor_si256(_mm256_permute2x128_si256(b1, b5, 0x31), _mm256_loadu_si256((src + (at + 320)) as Readonly<Ptr<M256>>)));
				_mm256_storeu_si256((dst + (at + 384)) as Ptr<M256>, _mm256_xor_si256(_mm256_permute2x128_si256(b2, b6, 0x31), _mm256_loadu_si256((src + (at + 384)) as Readonly<Ptr<M256>>)));
				_mm256_storeu_si256((dst + (at + 448)) as Ptr<M256>, _mm256_xor_si256(_mm256_permute2x128_si256(b3, b7, 0x31), _mm256_loadu_si256((src + (at + 448)) as Readonly<Ptr<M256>>)));
			}
			done += 512;
			ctr += 8;
		}
		wipe(sp as Ptr<uint8>, 512);
		wipe(xp as Ptr<uint8>, 512);
		return done;
	}

	@checks(false)
	function simdXor(dst: Ptr<uint8>, src: Readonly<Ptr<uint8>>, n: int64, base: Ptr<uint32>, ref ctr: uint64): int64 {
		const lane = _mm_set_epi32(3, 2, 1, 0);
		let done: int64 = avx2Usable && !sse2Forced ? avx2Xor(dst, src, n, base, ctr) : 0;
		@noInit let s: M128[16];
		@noInit let x: M128[16];
		const sp = s as Ptr<M128>;
		const xp = x as Ptr<M128>;
		if (n - done >= 256) {
			for (let i: int32 = 0; i < 16; i++) sp[i] = _mm_set1_epi32(base[i]);
		}
		while (n - done >= 256 && (ctr as uint32) <= 0xfffffffb) {
			const word12 = _mm_add_epi32(_mm_set1_epi32(ctr as uint32), lane);
			const word13 = _mm_set1_epi32((ctr >> 32) as uint32);
			sp[12] = word12;
			sp[13] = word13;
			for (let i: int32 = 0; i < 12; i++) xp[i] = sp[i];
			xp[12] = word12;
			xp[13] = word13;
			xp[14] = sp[14];
			xp[15] = sp[15];
			for (let r: int32 = 0; r < 10; r++) {
				qr(xp, 0, 4, 8, 12);
				qr(xp, 1, 5, 9, 13);
				qr(xp, 2, 6, 10, 14);
				qr(xp, 3, 7, 11, 15);
				qr(xp, 0, 5, 10, 15);
				qr(xp, 1, 6, 11, 12);
				qr(xp, 2, 7, 8, 13);
				qr(xp, 3, 4, 9, 14);
			}
			for (let i: int32 = 0; i < 16; i++) xp[i] = _mm_add_epi32(xp[i], sp[i]);
			storeSet(xp, dst + done, src + done);
			done += 256;
			ctr += 4;
		}

		wipe(base as Ptr<uint8>, 64);
		wipe(sp as Ptr<uint8>, 256);
		wipe(xp as Ptr<uint8>, 256);
		return done;
	}
}

when (arm64 || amd64 || x86_64) {
	/** IETF ChaCha20 over the leading whole blocks it batches, the bytes done (0 when forced portable). */
	export function chachaSimdXor(key: Readonly<Span<uint32>>, nonce: Readonly<Span<uint32>>, counter: uint32, src: Readonly<Span<uint8>>, srcOff: int64, dst: Span<uint8>, dstOff: int64, length: int64): int64 {
		if (portableForced()) return 0;
		@noInit let base: uint32[16];
		const bp = base as Ptr<uint32>;
		loadBase(bp, key, nonce, counter);
		let ctr: uint64 = (counter as uint64) | ((nonce[0] as uint64) << 32);
		const from = (src as Readonly<Ptr<uint8>>) + srcOff;
		const to = (dst as Ptr<uint8>) + dstOff;
		return simdXor(to, from, length, bp, ctr);
	}
} else {
	export function chachaSimdForceSse2(on: boolean): void {}

	export function chachaSimdXor(key: Readonly<Span<uint32>>, nonce: Readonly<Span<uint32>>, counter: uint32, src: Readonly<Span<uint8>>, srcOff: int64, dst: Span<uint8>, dstOff: int64, length: int64): int64 {
		return 0;
	}
}
