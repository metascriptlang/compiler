/**
 * AES-GCM on VAES and VPCLMULQDQ over 512-bit registers: 16 blocks a pass, the AES rounds of a pass beside the GHASH
 * of the previous pass's cipher text against H^16..H^1, and a tail of fewer than 16 blocks under byte masks, each block
 * multiplied by its own power and reduced once. GHASH works on byte-reflected values with H carrying a factor x^-1, so a
 * product needs no bit reflection. Entries take the portable key schedule of std/crypto/pure/aes.ms; the caller checks
 * aesGcm512Available first, and on a CPU without the tier every entry does nothing and the opens return false.
 * Its differential oracle is std/crypto/pure/kernels/aesHw.ms.
 */


when (amd64 || x86_64) {
	import { wipeBytes, declassify } from "../secret";
	import { pureCpuFeatures } from "../hw";
	import { readPtr, writePtr, roundKeyBytes, roundCount } from "./aesHw";
}

@include("runtime/crypto/cpuFeatures.h");

when (amd64 || x86_64) {
	@include("immintrin.h");

	extern struct X from "__m128i" {}
	extern struct Z from "__m512i" {}

	extern function _mm_loadu_si128(p: Readonly<Ptr<X>>): X;
	extern function _mm_storeu_si128(p: Ptr<X>, v: X): void;
	extern function _mm_xor_si128(a: X, b: X): X;
	extern function _mm_shuffle_epi8(a: X, mask: X): X;
	extern function _mm_set_epi8(b15: int32, b14: int32, b13: int32, b12: int32, b11: int32, b10: int32, b9: int32, b8: int32, b7: int32, b6: int32, b5: int32, b4: int32, b3: int32, b2: int32, b1: int32, b0: int32): X;
	extern function _mm_aesenc_si128(a: X, k: X): X;
	extern function _mm_aesenclast_si128(a: X, k: X): X;
	extern function _mm512_loadu_si512(p: Readonly<Ptr<Z>>): Z;
	extern function _mm512_storeu_si512(p: Ptr<Z>, v: Z): void;
	extern function _mm512_maskz_loadu_epi8(k: uint64, p: Readonly<Ptr<uint8>>): Z;
	extern function _mm512_mask_storeu_epi8(p: Ptr<uint8>, k: uint64, v: Z): void;
	extern function _mm512_maskz_mov_epi8(k: uint64, v: Z): Z;
	extern function _mm512_broadcast_i32x4(v: X): Z;
	extern function _mm512_castsi512_si128(v: Z): X;
	extern function _mm512_zextsi128_si512(v: X): Z;
	extern function _mm512_extracti32x4_epi32(v: Z, lane: int32): X;
	extern function _mm512_inserti32x4(v: Z, x: X, lane: int32): Z;
	extern function _mm512_setzero_si512(): Z;
	extern function _mm512_set_epi32(e15: int32, e14: int32, e13: int32, e12: int32, e11: int32, e10: int32, e9: int32, e8: int32, e7: int32, e6: int32, e5: int32, e4: int32, e3: int32, e2: int32, e1: int32, e0: int32): Z;
	extern function _mm512_xor_si512(a: Z, b: Z): Z;
	extern function _mm512_add_epi32(a: Z, b: Z): Z;
	extern function _mm512_shuffle_epi8(a: Z, mask: Z): Z;
	extern function _mm512_shuffle_epi32(a: Z, imm: int32): Z;
	extern function _mm512_ternarylogic_epi32(a: Z, b: Z, c: Z, imm: int32): Z;
	extern function _mm512_clmulepi64_epi128(a: Z, b: Z, imm: int32): Z;
	extern function _mm512_aesenc_epi128(a: Z, k: Z): Z;
	extern function _mm512_aesenclast_epi128(a: Z, k: Z): Z;

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function load16(p: Readonly<Ptr<uint8>>): X { return _mm_loadu_si128(p as Readonly<Ptr<X>>); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function store16(p: Ptr<uint8>, v: X): void { _mm_storeu_si128(p as Ptr<X>, v); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function bswap16(v: X): X { return _mm_shuffle_epi8(v, _mm_set_epi8(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function load64(p: Readonly<Ptr<uint8>>): Z { return _mm512_loadu_si512(p as Readonly<Ptr<Z>>); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function store64(p: Ptr<uint8>, v: Z): void { _mm512_storeu_si512(p as Ptr<Z>, v); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function broadcast(p: Readonly<Ptr<uint8>>): Z { return _mm512_broadcast_i32x4(load16(p)); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function xorZ(a: Z, b: Z): Z { return _mm512_xor_si512(a, b); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function xor3(a: Z, b: Z, c: Z): Z { return _mm512_ternarylogic_epi32(a, b, c, 0x96); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function swapHalves(v: Z): Z { return _mm512_shuffle_epi32(v, 0x4e); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function mulLL(a: Z, b: Z): Z { return _mm512_clmulepi64_epi128(a, b, 0x00); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function mulLH(a: Z, b: Z): Z { return _mm512_clmulepi64_epi128(a, b, 0x10); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function mulHL(a: Z, b: Z): Z { return _mm512_clmulepi64_epi128(a, b, 0x01); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function mulHH(a: Z, b: Z): Z { return _mm512_clmulepi64_epi128(a, b, 0x11); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function enc(a: Z, k: Z): Z { return _mm512_aesenc_epi128(a, k); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function encLast(a: Z, k: Z): Z { return _mm512_aesenclast_epi128(a, k); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function lowLane(v: Z): X { return _mm512_castsi512_si128(v); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function lane0Only(v: X): Z { return _mm512_zextsi128_si512(v); }

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function bytesMask(count: int64): uint64 {
		return count >= 64 ? 0xffffffffffffffff : ((1 as uint64) << (count as uint64)) - 1;
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function horizontalXor(v: Z): Z {
		const a = _mm_xor_si128(lowLane(v), _mm512_extracti32x4_epi32(v, 1));
		const b = _mm_xor_si128(_mm512_extracti32x4_epi32(v, 2), _mm512_extracti32x4_epi32(v, 3));
		return lane0Only(_mm_xor_si128(a, b));
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function reduceInto(lo: Z, mi: Z, hi: Z, poly: Z): Z {
		const m = xor3(mi, swapHalves(lo), mulLH(lo, poly));
		return xor3(hi, swapHalves(m), mulLH(m, poly));
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function ghashMul(a: Z, b: Z, poly: Z): Z {
		return reduceInto(mulLL(a, b), xorZ(mulLH(a, b), mulHL(a, b)), mulHH(a, b), poly);
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function mulAccumulate(a: Z, b: Z, ref lo: Z, ref mi: Z, ref hi: Z): void {
		lo = xorZ(lo, mulLL(a, b));
		mi = xor3(mi, mulLH(a, b), mulHL(a, b));
		hi = xorZ(hi, mulHH(a, b));
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function ghash16(acc: Z, d0: Z, d1: Z, d2: Z, d3: Z, h: Readonly<Ptr<Z>>, poly: Z, mask: Z): Z {
		let lo = _mm512_setzero_si512();
		let mi = lo;
		let hi = lo;
		mulAccumulate(h[0], xorZ(_mm512_shuffle_epi8(d0, mask), acc), lo, mi, hi);
		mulAccumulate(h[1], _mm512_shuffle_epi8(d1, mask), lo, mi, hi);
		mulAccumulate(h[2], _mm512_shuffle_epi8(d2, mask), lo, mi, hi);
		mulAccumulate(h[3], _mm512_shuffle_epi8(d3, mask), lo, mi, hi);
		return horizontalXor(reduceInto(lo, mi, hi, poly));
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function round4(ref a0: Z, ref a1: Z, ref a2: Z, ref a3: Z, k: Z): void {
		a0 = enc(a0, k);
		a1 = enc(a1, k);
		a2 = enc(a2, k);
		a3 = enc(a3, k);
	}

	struct RoundKeys {
		first: Z;
		last: Z;
		early: Z[4];
		late: Z[9];
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function rounds4(ref a0: Z, ref a1: Z, ref a2: Z, ref a3: Z, k: Readonly<Ptr<RoundKeys>>, nr: int32): void {
		if (nr == 14) {
			round4(a0, a1, a2, a3, k.early[0]);
			round4(a0, a1, a2, a3, k.early[1]);
		}
		if (nr >= 12) {
			round4(a0, a1, a2, a3, k.early[2]);
			round4(a0, a1, a2, a3, k.early[3]);
		}
		round4(a0, a1, a2, a3, k.late[0]);
		round4(a0, a1, a2, a3, k.late[1]);
		round4(a0, a1, a2, a3, k.late[2]);
		round4(a0, a1, a2, a3, k.late[3]);
		round4(a0, a1, a2, a3, k.late[4]);
		round4(a0, a1, a2, a3, k.late[5]);
		round4(a0, a1, a2, a3, k.late[6]);
		round4(a0, a1, a2, a3, k.late[7]);
		round4(a0, a1, a2, a3, k.late[8]);
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function rounds1(a: Z, k: Readonly<Ptr<RoundKeys>>, nr: int32): Z {
		let x = a;
		if (nr == 14) {
			x = enc(x, k.early[0]);
			x = enc(x, k.early[1]);
		}
		if (nr >= 12) {
			x = enc(x, k.early[2]);
			x = enc(x, k.early[3]);
		}
		for (let i = 0; i < 9; i++) x = enc(x, k.late[i]);
		return encLast(x, k.last);
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function loadRoundKeys(k: Ptr<RoundKeys>, rk: Readonly<Ptr<uint8>>, nr: int32): void {
		k.first = broadcast(rk);
		k.last = broadcast(rk + 16 * nr);
		for (let i = 0; i < 9; i++) k.late[i] = broadcast(rk + 16 * (nr - 9 + i));
		for (let i = 0; i < 4; i++) k.early[i] = _mm512_setzero_si512();
		if (nr == 14) {
			k.early[0] = broadcast(rk + 16 * 1);
			k.early[1] = broadcast(rk + 16 * 2);
		}
		if (nr >= 12) {
			k.early[2] = broadcast(rk + 16 * (nr - 11));
			k.early[3] = broadcast(rk + 16 * (nr - 10));
		}
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function aesBlock(b: X, rk: Readonly<Ptr<uint8>>, nr: int32): X {
		let x = _mm_xor_si128(b, load16(rk));
		for (let r = 1; r < nr; r++) x = _mm_aesenc_si128(x, load16(rk + 16 * r));
		return _mm_aesenclast_si128(x, load16(rk + 16 * nr));
	}

	struct Secrets {
		powers: uint8[256];
		tagMask: uint8[16];
		block: uint8[16];
		twisted: uint64[2];
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	function wipe(p: Ptr<uint8>, n: int64): void {
		wipeBytes(p[0..n]);
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	@inline function constants(ref poly: Z, ref mask: Z): void {
		poly = _mm512_broadcast_i32x4(_mm_set_epi8(0xc2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1));
		mask = _mm512_broadcast_i32x4(_mm_set_epi8(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15));
	}

	/** H^16..H^1 into `s.powers`, H^k at byte 16 * (16 - k), each with the factor x^-1 the product consumes. */
	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	function keyPowers(s: Ptr<Secrets>, hashKey: X): void {
		let poly = _mm512_setzero_si512();
		let mask = poly;
		constants(poly, mask);
		const w = s.twisted as Ptr<uint64>;
		store16(w as Ptr<uint8>, bswap16(hashKey));
		const carry = w[1] >> 63;
		const high = ((w[1] << 1) | (w[0] >> 63)) ^ (0xc200000000000000 & (0 - carry));
		const low = (w[0] << 1) | carry;
		w[0] = low;
		w[1] = high;
		const h1 = load16(w as Ptr<uint8>);
		const h2 = ghashMul(lane0Only(h1), lane0Only(h1), poly);
		const h21 = _mm512_inserti32x4(h2, h1, 1);
		const h43 = ghashMul(_mm512_broadcast_i32x4(lowLane(h2)), h21, poly);
		let current = _mm512_inserti32x4(_mm512_inserti32x4(h43, lowLane(h2), 2), h1, 3);
		const step = _mm512_broadcast_i32x4(lowLane(h43));
		const powers = s.powers as Ptr<uint8>;
		store64(powers + 192, current);
		for (let i = 2; i >= 0; i--) {
			current = ghashMul(step, current, poly);
			store64(powers + 64 * i, current);
		}
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	function ghashBytes(accIn: Z, powers: Readonly<Ptr<uint8>>, bytes: Readonly<Ptr<uint8>>, count: int64): Z {
		let poly = _mm512_setzero_si512();
		let mask = poly;
		constants(poly, mask);
		let acc = accIn;
		let p = bytes;
		let n = count;
		if (n >= 256) {
			@noInit let hBlocks: Z[4];
			const h = hBlocks as Ptr<Z>;
			for (let i = 0; i < 4; i++) h[i] = load64(powers + 64 * i);
			while (n >= 256) {
				acc = ghash16(acc, load64(p), load64(p + 64), load64(p + 128), load64(p + 192), h, poly, mask);
				p += 256;
				n -= 256;
			}
		}
		const low4 = load64(powers + 192);
		while (n >= 64) {
			acc = horizontalXor(ghashMul(low4, xorZ(_mm512_shuffle_epi8(load64(p), mask), acc), poly));
			p += 64;
			n -= 64;
		}
		const h1 = lane0Only(load16(powers + 240));
		while (n >= 16) {
			acc = ghashMul(h1, xorZ(_mm512_shuffle_epi8(lane0Only(load16(p)), mask), acc), poly);
			p += 16;
			n -= 16;
		}
		if (n > 0) acc = ghashMul(h1, xorZ(_mm512_shuffle_epi8(_mm512_maskz_loadu_epi8(bytesMask(n), p), mask), acc), poly);
		return acc;
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	function ctrOnly(rk: Readonly<Ptr<uint8>>, nr: int32, counter: Z, input: Readonly<Ptr<uint8>>, len: int64, dst: Ptr<uint8>): void {
		let poly = _mm512_setzero_si512();
		let mask = poly;
		constants(poly, mask);
		@noInit let keys: RoundKeys;
		const k = keys as Ptr<RoundKeys>;
		loadRoundKeys(k, rk, nr);
		const inc = _mm512_set_epi32(0, 0, 0, 4, 0, 0, 0, 4, 0, 0, 0, 4, 0, 0, 0, 4);
		let le = counter;
		let done: int64 = 0;
		while (len - done >= 256) {
			let a0 = xorZ(_mm512_shuffle_epi8(le, mask), k.first);
			le = _mm512_add_epi32(le, inc);
			let a1 = xorZ(_mm512_shuffle_epi8(le, mask), k.first);
			le = _mm512_add_epi32(le, inc);
			let a2 = xorZ(_mm512_shuffle_epi8(le, mask), k.first);
			le = _mm512_add_epi32(le, inc);
			let a3 = xorZ(_mm512_shuffle_epi8(le, mask), k.first);
			le = _mm512_add_epi32(le, inc);
			rounds4(a0, a1, a2, a3, k, nr);
			const at = input + done;
			const to = dst + done;
			store64(to, encLast(a0, xorZ(load64(at), k.last)));
			store64(to + 64, encLast(a1, xorZ(load64(at + 64), k.last)));
			store64(to + 128, encLast(a2, xorZ(load64(at + 128), k.last)));
			store64(to + 192, encLast(a3, xorZ(load64(at + 192), k.last)));
			done += 256;
		}
		while (done < len) {
			const ks = rounds1(xorZ(_mm512_shuffle_epi8(le, mask), k.first), k, nr);
			le = _mm512_add_epi32(le, inc);
			const m = bytesMask(len - done);
			_mm512_mask_storeu_epi8(dst + done, m, xorZ(ks, _mm512_maskz_loadu_epi8(m, input + done)));
			done += 64;
		}
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	function cryptAndHash(rk: Readonly<Ptr<uint8>>, nr: int32, counter: Z, accIn: Z, powers: Readonly<Ptr<uint8>>,
			input: Readonly<Ptr<uint8>>, len: int64, dst: Ptr<uint8>, decrypt: boolean): Z {
		let poly = _mm512_setzero_si512();
		let mask = poly;
		constants(poly, mask);
		@noInit let keys: RoundKeys;
		const k = keys as Ptr<RoundKeys>;
		loadRoundKeys(k, rk, nr);
		const inc = _mm512_set_epi32(0, 0, 0, 4, 0, 0, 0, 4, 0, 0, 0, 4, 0, 0, 0, 4);
		let le = counter;
		let acc = accIn;
		let done: int64 = 0;
		if (len >= 256) {
			@noInit let hBlocks: Z[4];
			const h = hBlocks as Ptr<Z>;
			for (let i = 0; i < 4; i++) h[i] = load64(powers + 64 * i);
			let g0 = acc;
			let g1 = acc;
			let g2 = acc;
			let g3 = acc;
			if (!decrypt) {
				let a0 = xorZ(_mm512_shuffle_epi8(le, mask), k.first);
				le = _mm512_add_epi32(le, inc);
				let a1 = xorZ(_mm512_shuffle_epi8(le, mask), k.first);
				le = _mm512_add_epi32(le, inc);
				let a2 = xorZ(_mm512_shuffle_epi8(le, mask), k.first);
				le = _mm512_add_epi32(le, inc);
				let a3 = xorZ(_mm512_shuffle_epi8(le, mask), k.first);
				le = _mm512_add_epi32(le, inc);
				rounds4(a0, a1, a2, a3, k, nr);
				g0 = encLast(a0, xorZ(load64(input), k.last));
				g1 = encLast(a1, xorZ(load64(input + 64), k.last));
				g2 = encLast(a2, xorZ(load64(input + 128), k.last));
				g3 = encLast(a3, xorZ(load64(input + 192), k.last));
				store64(dst, g0);
				store64(dst + 64, g1);
				store64(dst + 128, g2);
				store64(dst + 192, g3);
				done = 256;
			}
			while (len - done >= 256) {
				const at = input + done;
				const to = dst + done;
				if (decrypt) {
					g0 = load64(at);
					g1 = load64(at + 64);
					g2 = load64(at + 128);
					g3 = load64(at + 192);
				}
				let a0 = xorZ(_mm512_shuffle_epi8(le, mask), k.first);
				le = _mm512_add_epi32(le, inc);
				let a1 = xorZ(_mm512_shuffle_epi8(le, mask), k.first);
				le = _mm512_add_epi32(le, inc);
				let a2 = xorZ(_mm512_shuffle_epi8(le, mask), k.first);
				le = _mm512_add_epi32(le, inc);
				let a3 = xorZ(_mm512_shuffle_epi8(le, mask), k.first);
				le = _mm512_add_epi32(le, inc);
				acc = ghash16(acc, g0, g1, g2, g3, h, poly, mask);
				rounds4(a0, a1, a2, a3, k, nr);
				g0 = encLast(a0, xorZ(load64(at), k.last));
				g1 = encLast(a1, xorZ(load64(at + 64), k.last));
				g2 = encLast(a2, xorZ(load64(at + 128), k.last));
				g3 = encLast(a3, xorZ(load64(at + 192), k.last));
				store64(to, g0);
				store64(to + 64, g1);
				store64(to + 128, g2);
				store64(to + 192, g3);
				done += 256;
			}
			if (!decrypt) acc = ghash16(acc, g0, g1, g2, g3, h, poly, mask);
		}
		if (done == len) return acc;
		let lo = _mm512_setzero_si512();
		let mi = lo;
		let hi = lo;
		let power = powers + (256 - (((len - done + 15) >> 4) << 4));
		while (len - done >= 64) {
			const ks = rounds1(xorZ(_mm512_shuffle_epi8(le, mask), k.first), k, nr);
			le = _mm512_add_epi32(le, inc);
			const text = load64(input + done);
			const out = xorZ(ks, text);
			store64(dst + done, out);
			mulAccumulate(load64(power), xorZ(_mm512_shuffle_epi8(decrypt ? text : out, mask), acc), lo, mi, hi);
			acc = _mm512_setzero_si512();
			power += 64;
			done += 64;
		}
		if (done < len) {
			const rest = len - done;
			const m = bytesMask(rest);
			const ks = rounds1(xorZ(_mm512_shuffle_epi8(le, mask), k.first), k, nr);
			const text = _mm512_maskz_loadu_epi8(m, input + done);
			const out = xorZ(ks, text);
			_mm512_mask_storeu_epi8(dst + done, m, out);
			const hashed = decrypt ? text : _mm512_maskz_mov_epi8(m, out);
			mulAccumulate(_mm512_maskz_loadu_epi8(bytesMask(((rest + 15) >> 4) << 4), power), xorZ(_mm512_shuffle_epi8(hashed, mask), acc), lo, mi, hi);
		}
		return horizontalXor(reduceInto(lo, mi, hi, poly));
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	function gcmRun(s: Ptr<Secrets>, rk: Readonly<Ptr<uint8>>, nr: int32, iv: Readonly<Ptr<uint8>>, aad: Readonly<Ptr<uint8>>, aadLen: int64,
			input: Readonly<Ptr<uint8>>, len: int64, dst: Ptr<uint8>, tag: Ptr<uint8>, decrypt: boolean, crypt: boolean, hash: boolean): void {
		let poly = _mm512_setzero_si512();
		let mask = poly;
		constants(poly, mask);
		const block = s.block as Ptr<uint8>;
		for (let i = 0; i < 12; i++) block[i] = iv[i];
		block[12] = 0;
		block[13] = 0;
		block[14] = 0;
		block[15] = 2;
		const counter = _mm512_add_epi32(_mm512_shuffle_epi8(broadcast(block), mask), _mm512_set_epi32(0, 0, 0, 3, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 0));
		const powers = s.powers as Ptr<uint8>;
		let acc = _mm512_setzero_si512();
		if (hash) {
			block[15] = 1;
			store16(s.tagMask as Ptr<uint8>, aesBlock(load16(block), rk, nr));
			keyPowers(s, aesBlock(lowLane(_mm512_setzero_si512()), rk, nr));
			acc = ghashBytes(acc, powers, aad, aadLen);
		}
		if (crypt && hash) acc = cryptAndHash(rk, nr, counter, acc, powers, input, len, dst, decrypt);
		else if (crypt) ctrOnly(rk, nr, counter, input, len, dst);
		else acc = ghashBytes(acc, powers, input, len);
		if (hash) {
			const aadBits = (aadLen as uint64) * 8;
			const bodyBits = (len as uint64) * 8;
			for (let i = 0; i < 8; i++) {
				block[i] = (aadBits >> ((56 - 8 * i) as uint64)) as uint8;
				block[8 + i] = (bodyBits >> ((56 - 8 * i) as uint64)) as uint8;
			}
			acc = ghashMul(lane0Only(load16(powers + 240)), xorZ(_mm512_shuffle_epi8(lane0Only(load16(block)), mask), acc), poly);
			store16(tag, _mm_xor_si128(load16(s.tagMask as Ptr<uint8>), bswap16(lowLane(acc))));
		}
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	function gcm512Run(rk: Readonly<Ptr<uint8>>, nr: int32, iv: Readonly<Ptr<uint8>>, aad: Readonly<Ptr<uint8>>, aadLen: int64,
			input: Readonly<Ptr<uint8>>, len: int64, dst: Ptr<uint8>, tag: Ptr<uint8>, decrypt: boolean): void {
		@noInit let s: Secrets;
		gcmRun(s as Ptr<Secrets>, rk, nr, iv, aad, aadLen, input, len, dst, tag, decrypt, true, true);
		wipe(s as Ptr<uint8>, sizeof(Secrets));
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX512_TARGET $# $#$#")
	@checks(false)
	function gcm512Open(rk: Readonly<Ptr<uint8>>, nr: int32, iv: Readonly<Ptr<uint8>>, aad: Readonly<Ptr<uint8>>, aadLen: int64,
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
		wipe(sp as Ptr<uint8>, sizeof(Secrets));
		return ok;
	}
}

const vaes512Feature = 8;

/** True when AES-GCM runs on VAES and VPCLMULQDQ over 512-bit registers. */
export function aesGcm512Available(): boolean {
	when (amd64 || x86_64) {
		return (pureCpuFeatures() & vaes512Feature) != 0;
	} else {
		return false;
	}
}

/** AES-GCM seal of `src[srcAt, +length)` into `dst[dstAt, +length)` (the same range is allowed) and the tag into `tag[tagAt, +16)`. */
export function aesGcm512Seal(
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
	when (amd64 || x86_64) {
		const nr = roundCount(keys);
		gcm512Run(roundKeyBytes(keys, nr), nr, readPtr(nonce, 0), readPtr(aad, 0), aad.length, readPtr(src, srcAt), length, writePtr(dst, dstAt), writePtr(tag, tagAt), false);
	}
}

/** AES-GCM open: true with the plain text in `dst[dstAt, +length)`, or false with `dst` untouched when the tag does not verify. */
export function aesGcm512Open(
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
	when (amd64 || x86_64) {
		const nr = roundCount(keys);
		return gcm512Open(roundKeyBytes(keys, nr), nr, readPtr(nonce, 0), readPtr(aad, 0), aad.length, readPtr(src, srcAt), length, readPtr(tag, tagAt), writePtr(dst, dstAt));
	} else {
		return false;
	}
}

/** AES-GCM open in one pass into a buffer only the caller holds: true with the plain text in `dst[dstAt, +length)`, or false with that range zeroed. */
export function aesGcm512OpenFresh(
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
	when (amd64 || x86_64) {
		const nr = roundCount(keys);
		const out = writePtr(dst, dstAt);
		let computed: uint8[16] = [];
		const computedPtr = computed as Ptr<uint8>;
		gcm512Run(roundKeyBytes(keys, nr), nr, readPtr(nonce, 0), readPtr(aad, 0), aad.length, readPtr(src, srcAt), length, out, computedPtr, true);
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
		return false;
	}
}
