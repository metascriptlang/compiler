/**
 * IETF ChaCha20 over 512-bit registers: 16 blocks a pass, one state word per register across the 16 blocks, the
 * double rounds on 32-bit lanes with AVX-512's rotate, then a 16x16 word transpose into block order before the XOR.
 * The entry does the leading whole 1024-byte chunks and returns their length; the caller finishes the rest from
 * counter + done / 64. A chunk whose lane counters would wrap the 32-bit counter is left to the caller too. On a CPU
 * without the tier it does nothing and returns 0.
 */


when (amd64 || x86_64) {
	import { wipeBytes } from "../secret";
	import { pureCpuFeatures } from "../hw";
	import { readPtr, writePtr } from "./aesHw";
}

@include("runtime/crypto/cpuFeatures.h");

when (amd64 || x86_64) {
	@include("immintrin.h");

	extern struct Z from "__m512i" {}

	extern function _mm512_loadu_si512(p: Readonly<Ptr<Z>>): Z;
	extern function _mm512_storeu_si512(p: Ptr<Z>, v: Z): void;
	extern function _mm512_set1_epi32(x: uint32): Z;
	extern function _mm512_set_epi32(e15: int32, e14: int32, e13: int32, e12: int32, e11: int32, e10: int32, e9: int32, e8: int32, e7: int32, e6: int32, e5: int32, e4: int32, e3: int32, e2: int32, e1: int32, e0: int32): Z;
	extern function _mm512_add_epi32(a: Z, b: Z): Z;
	extern function _mm512_xor_si512(a: Z, b: Z): Z;
	extern function _mm512_rol_epi32(a: Z, imm: int32): Z;
	extern function _mm512_unpacklo_epi32(a: Z, b: Z): Z;
	extern function _mm512_unpackhi_epi32(a: Z, b: Z): Z;
	extern function _mm512_unpacklo_epi64(a: Z, b: Z): Z;
	extern function _mm512_unpackhi_epi64(a: Z, b: Z): Z;
	extern function _mm512_shuffle_i32x4(a: Z, b: Z, imm: int32): Z;

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function add(a: Z, b: Z): Z { return _mm512_add_epi32(a, b); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function xorZ(a: Z, b: Z): Z { return _mm512_xor_si512(a, b); }

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function quarter(ref a: Z, ref b: Z, ref c: Z, ref d: Z): void {
		a = add(a, b);
		d = _mm512_rol_epi32(xorZ(d, a), 16);
		c = add(c, d);
		b = _mm512_rol_epi32(xorZ(b, c), 12);
		a = add(a, b);
		d = _mm512_rol_epi32(xorZ(d, a), 8);
		c = add(c, d);
		b = _mm512_rol_epi32(xorZ(b, c), 7);
	}

	/** Words w..w+3 of 16 blocks into four registers, each 128-bit lane k of register i holding block 4k+i's words. */
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function interleave4(ref x0: Z, ref x1: Z, ref x2: Z, ref x3: Z): void {
		const lo01 = _mm512_unpacklo_epi32(x0, x1);
		const lo23 = _mm512_unpacklo_epi32(x2, x3);
		const hi01 = _mm512_unpackhi_epi32(x0, x1);
		const hi23 = _mm512_unpackhi_epi32(x2, x3);
		x0 = _mm512_unpacklo_epi64(lo01, lo23);
		x1 = _mm512_unpackhi_epi64(lo01, lo23);
		x2 = _mm512_unpacklo_epi64(hi01, hi23);
		x3 = _mm512_unpackhi_epi64(hi01, hi23);
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function pairLanes(ref low: Z, ref high: Z): void {
		const a = _mm512_shuffle_i32x4(low, high, 0x44);
		high = _mm512_shuffle_i32x4(low, high, 0xee);
		low = a;
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function xorStore(dst: Ptr<uint8>, src: Readonly<Ptr<uint8>>, at: int64, v: Z): void {
		_mm512_storeu_si512((dst + at) as Ptr<Z>, xorZ(v, _mm512_loadu_si512((src + at) as Readonly<Ptr<Z>>)));
	}

	struct State {
		words: Z[16];
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AVX512_TARGET $# $#$#")
	@checks(false)
	function wipe(p: Ptr<uint8>, n: int64): void {
		wipeBytes(p[0..n]);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AVX512_TARGET $# $#$#")
	@checks(false)
	function xor16(key: Readonly<Ptr<uint32>>, nonce: Readonly<Ptr<uint32>>, counter: uint32, src: Readonly<Ptr<uint8>>, dst: Ptr<uint8>, length: int64): int64 {
		@noInit let state: State;
		const s = state.words as Ptr<Z>;
		s[0] = _mm512_set1_epi32(0x61707865);
		s[1] = _mm512_set1_epi32(0x3320646e);
		s[2] = _mm512_set1_epi32(0x79622d32);
		s[3] = _mm512_set1_epi32(0x6b206574);
		for (let i = 0; i < 8; i++) s[4 + i] = _mm512_set1_epi32(key[i]);
		s[13] = _mm512_set1_epi32(nonce[0]);
		s[14] = _mm512_set1_epi32(nonce[1]);
		s[15] = _mm512_set1_epi32(nonce[2]);
		const lanes = _mm512_set_epi32(15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0);
		let block: uint64 = counter;
		let done: int64 = 0;
		while (length - done >= 1024 && block + 15 <= 0xffffffff) {
			s[12] = add(_mm512_set1_epi32(block as uint32), lanes);
			let x0 = s[0];
			let x1 = s[1];
			let x2 = s[2];
			let x3 = s[3];
			let x4 = s[4];
			let x5 = s[5];
			let x6 = s[6];
			let x7 = s[7];
			let x8 = s[8];
			let x9 = s[9];
			let x10 = s[10];
			let x11 = s[11];
			let x12 = s[12];
			let x13 = s[13];
			let x14 = s[14];
			let x15 = s[15];
			for (let r = 0; r < 10; r++) {
				quarter(x0, x4, x8, x12);
				quarter(x1, x5, x9, x13);
				quarter(x2, x6, x10, x14);
				quarter(x3, x7, x11, x15);
				quarter(x0, x5, x10, x15);
				quarter(x1, x6, x11, x12);
				quarter(x2, x7, x8, x13);
				quarter(x3, x4, x9, x14);
			}
			x0 = add(x0, s[0]);
			x1 = add(x1, s[1]);
			x2 = add(x2, s[2]);
			x3 = add(x3, s[3]);
			x4 = add(x4, s[4]);
			x5 = add(x5, s[5]);
			x6 = add(x6, s[6]);
			x7 = add(x7, s[7]);
			x8 = add(x8, s[8]);
			x9 = add(x9, s[9]);
			x10 = add(x10, s[10]);
			x11 = add(x11, s[11]);
			x12 = add(x12, s[12]);
			x13 = add(x13, s[13]);
			x14 = add(x14, s[14]);
			x15 = add(x15, s[15]);
			interleave4(x0, x1, x2, x3);
			interleave4(x4, x5, x6, x7);
			interleave4(x8, x9, x10, x11);
			interleave4(x12, x13, x14, x15);
			pairLanes(x0, x4);
			pairLanes(x1, x5);
			pairLanes(x2, x6);
			pairLanes(x3, x7);
			pairLanes(x8, x12);
			pairLanes(x9, x13);
			pairLanes(x10, x14);
			pairLanes(x11, x15);
			const at = done;
			xorStore(dst, src, at, _mm512_shuffle_i32x4(x0, x8, 0x88));
			xorStore(dst, src, at + 64, _mm512_shuffle_i32x4(x1, x9, 0x88));
			xorStore(dst, src, at + 128, _mm512_shuffle_i32x4(x2, x10, 0x88));
			xorStore(dst, src, at + 192, _mm512_shuffle_i32x4(x3, x11, 0x88));
			xorStore(dst, src, at + 256, _mm512_shuffle_i32x4(x0, x8, 0xdd));
			xorStore(dst, src, at + 320, _mm512_shuffle_i32x4(x1, x9, 0xdd));
			xorStore(dst, src, at + 384, _mm512_shuffle_i32x4(x2, x10, 0xdd));
			xorStore(dst, src, at + 448, _mm512_shuffle_i32x4(x3, x11, 0xdd));
			xorStore(dst, src, at + 512, _mm512_shuffle_i32x4(x4, x12, 0x88));
			xorStore(dst, src, at + 576, _mm512_shuffle_i32x4(x5, x13, 0x88));
			xorStore(dst, src, at + 640, _mm512_shuffle_i32x4(x6, x14, 0x88));
			xorStore(dst, src, at + 704, _mm512_shuffle_i32x4(x7, x15, 0x88));
			xorStore(dst, src, at + 768, _mm512_shuffle_i32x4(x4, x12, 0xdd));
			xorStore(dst, src, at + 832, _mm512_shuffle_i32x4(x5, x13, 0xdd));
			xorStore(dst, src, at + 896, _mm512_shuffle_i32x4(x6, x14, 0xdd));
			xorStore(dst, src, at + 960, _mm512_shuffle_i32x4(x7, x15, 0xdd));
			done += 1024;
			block += 16;
		}
		wipe(state.words as Ptr<uint8>, sizeof(State));
		return done;
	}
}

const avx512Feature = 32;

/** True when ChaCha20 runs 16 blocks a pass on 512-bit registers. */
export function chacha512Available(): boolean {
	when (amd64 || x86_64) {
		return (pureCpuFeatures() & avx512Feature) != 0;
	} else {
		return false;
	}
}

/** XORs the ChaCha20 key stream from block `counter` over the leading whole 1024-byte chunks of `src[srcOff, +length)` into `dst` at `dstOff`, returning the bytes done. */
export function chacha512Xor(
	key: Readonly<Span<uint32>>,
	nonce: Readonly<Span<uint32>>,
	counter: uint32,
	src: Readonly<Span<uint8>>,
	srcOff: int64,
	dst: Span<uint8>,
	dstOff: int64,
	length: int64,
): int64 {
	when (amd64 || x86_64) {
		if (length < 1024 || !chacha512Available()) return 0;
		return xor16(((key as Readonly<Ptr<void>>) as Readonly<Ptr<uint32>>), ((nonce as Readonly<Ptr<void>>) as Readonly<Ptr<uint32>>), counter, readPtr(src, srcOff), writePtr(dst, dstOff), length);
	} else {
		return 0;
	}
}
