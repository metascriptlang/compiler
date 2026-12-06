/**
 * AES-GCM on VAES and VPCLMULQDQ over 256-bit registers, for a CPU that has them without AVX-512 or that slows under
 * zmm: 8 blocks a pass, the AES rounds of a pass beside a Karatsuba GHASH of the previous pass's cipher text against
 * H^8..H^1, whose 64-bit halves are XORed once per call; whole blocks left after the passes are each multiplied by
 * their own power and reduced once, and a last partial block runs alone through a zero-padded copy. GHASH works on
 * byte-reflected values with H carrying a factor x^-1, as in std/crypto/pure/kernels/aesGcm512.ms. Entries take the
 * portable key schedule of std/crypto/pure/aes.ms; the caller checks aesGcm256Available first, and on a CPU without
 * the tier every entry does nothing and the opens return false. Its differential oracle is
 * std/crypto/pure/kernels/aesHw.ms.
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
	extern struct Y from "__m256i" {}

	extern function _mm_loadu_si128(p: Readonly<Ptr<X>>): X;
	extern function _mm_storeu_si128(p: Ptr<X>, v: X): void;
	extern function _mm_xor_si128(a: X, b: X): X;
	extern function _mm_add_epi32(a: X, b: X): X;
	extern function _mm_set_epi32(e3: int32, e2: int32, e1: int32, e0: int32): X;
	extern function _mm_setzero_si128(): X;
	extern function _mm_shuffle_epi8(a: X, mask: X): X;
	extern function _mm_set_epi8(b15: int32, b14: int32, b13: int32, b12: int32, b11: int32, b10: int32, b9: int32, b8: int32, b7: int32, b6: int32, b5: int32, b4: int32, b3: int32, b2: int32, b1: int32, b0: int32): X;
	extern function _mm_aesenc_si128(a: X, k: X): X;
	extern function _mm_aesenclast_si128(a: X, k: X): X;
	extern function _mm256_loadu_si256(p: Readonly<Ptr<Y>>): Y;
	extern function _mm256_storeu_si256(p: Ptr<Y>, v: Y): void;
	extern function _mm256_broadcastsi128_si256(v: X): Y;
	extern function _mm256_castsi256_si128(v: Y): X;
	extern function _mm256_zextsi128_si256(v: X): Y;
	extern function _mm256_extracti128_si256(v: Y, lane: int32): X;
	extern function _mm256_inserti128_si256(v: Y, x: X, lane: int32): Y;
	extern function _mm256_setzero_si256(): Y;
	extern function _mm256_set_epi32(e7: int32, e6: int32, e5: int32, e4: int32, e3: int32, e2: int32, e1: int32, e0: int32): Y;
	extern function _mm256_xor_si256(a: Y, b: Y): Y;
	extern function _mm256_add_epi32(a: Y, b: Y): Y;
	extern function _mm256_shuffle_epi8(a: Y, mask: Y): Y;
	extern function _mm256_shuffle_epi32(a: Y, imm: int32): Y;
	extern function _mm256_unpacklo_epi64(a: Y, b: Y): Y;
	extern function _mm256_unpackhi_epi64(a: Y, b: Y): Y;
	extern function _mm256_clmulepi64_epi128(a: Y, b: Y, imm: int32): Y;
	extern function _mm256_aesenc_epi128(a: Y, k: Y): Y;
	extern function _mm256_aesenclast_epi128(a: Y, k: Y): Y;

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function load16(p: Readonly<Ptr<uint8>>): X { return _mm_loadu_si128(p as Readonly<Ptr<X>>); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function store16(p: Ptr<uint8>, v: X): void { _mm_storeu_si128(p as Ptr<X>, v); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function bswap16(v: X): X { return _mm_shuffle_epi8(v, _mm_set_epi8(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function load32(p: Readonly<Ptr<uint8>>): Y { return _mm256_loadu_si256(p as Readonly<Ptr<Y>>); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function store32(p: Ptr<uint8>, v: Y): void { _mm256_storeu_si256(p as Ptr<Y>, v); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function broadcast(p: Readonly<Ptr<uint8>>): Y { return _mm256_broadcastsi128_si256(load16(p)); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function xorY(a: Y, b: Y): Y { return _mm256_xor_si256(a, b); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function swapHalves(v: Y): Y { return _mm256_shuffle_epi32(v, 0x4e); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function mulLL(a: Y, b: Y): Y { return _mm256_clmulepi64_epi128(a, b, 0x00); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function mulLH(a: Y, b: Y): Y { return _mm256_clmulepi64_epi128(a, b, 0x10); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function mulHL(a: Y, b: Y): Y { return _mm256_clmulepi64_epi128(a, b, 0x01); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function mulHH(a: Y, b: Y): Y { return _mm256_clmulepi64_epi128(a, b, 0x11); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function enc(a: Y, k: Y): Y { return _mm256_aesenc_epi128(a, k); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function encLast(a: Y, k: Y): Y { return _mm256_aesenclast_epi128(a, k); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function lowLane(v: Y): X { return _mm256_castsi256_si128(v); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function lane0Only(v: X): Y { return _mm256_zextsi128_si256(v); }

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function foldLanes(v: Y): Y { return lane0Only(_mm_xor_si128(lowLane(v), _mm256_extracti128_si256(v, 1))); }

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function reduceInto(lo: Y, mi: Y, hi: Y, poly: Y): Y {
		const m = xorY(xorY(mi, swapHalves(lo)), mulLH(lo, poly));
		return xorY(xorY(hi, swapHalves(m)), mulLH(m, poly));
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function ghashMul(a: Y, b: Y, poly: Y): Y {
		return reduceInto(mulLL(a, b), xorY(mulLH(a, b), mulHL(a, b)), mulHH(a, b), poly);
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function mulAccumulate(a: Y, b: Y, ref lo: Y, ref mi: Y, ref hi: Y): void {
		lo = xorY(lo, mulLL(a, b));
		mi = xorY(mi, xorY(mulLH(a, b), mulHL(a, b)));
		hi = xorY(hi, mulHH(a, b));
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function halvesXored(v: Y): Y { return xorY(_mm256_unpackhi_epi64(v, v), v); }

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function karatsubaPart(h: Y, d: Y, ref lo: Y, ref hi: Y): void {
		lo = xorY(lo, mulLL(h, d));
		hi = xorY(hi, mulHH(h, d));
	}

	/** GHASH of 8 blocks against H^8..H^1 with Karatsuba products: `h` the powers, `x` their halves XORed (8,6,7,5 and 4,2,3,1). */
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function ghash8(acc: Y, d0: Y, d1: Y, d2: Y, d3: Y, h: Readonly<Ptr<Y>>, x: Readonly<Ptr<Y>>, poly: Y, mask: Y): Y {
		const b0 = xorY(_mm256_shuffle_epi8(d0, mask), acc);
		const b1 = _mm256_shuffle_epi8(d1, mask);
		const b2 = _mm256_shuffle_epi8(d2, mask);
		const b3 = _mm256_shuffle_epi8(d3, mask);
		let lo = mulLL(h[0], b0);
		let hi = mulHH(h[0], b0);
		karatsubaPart(h[1], b1, lo, hi);
		karatsubaPart(h[2], b2, lo, hi);
		karatsubaPart(h[3], b3, lo, hi);
		let mi = _mm256_clmulepi64_epi128(halvesXored(b0), x[0], 0x00);
		mi = xorY(mi, _mm256_clmulepi64_epi128(halvesXored(b1), x[0], 0x10));
		mi = xorY(mi, _mm256_clmulepi64_epi128(halvesXored(b2), x[1], 0x00));
		mi = xorY(mi, _mm256_clmulepi64_epi128(halvesXored(b3), x[1], 0x10));
		return foldLanes(reduceInto(lo, xorY(xorY(mi, lo), hi), hi, poly));
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function round4(ref a0: Y, ref a1: Y, ref a2: Y, ref a3: Y, k: Y): void {
		a0 = enc(a0, k);
		a1 = enc(a1, k);
		a2 = enc(a2, k);
		a3 = enc(a3, k);
	}

	struct RoundKeys {
		first: Y;
		last: Y;
		early: Y[4];
		late: Y[9];
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function rounds4(ref a0: Y, ref a1: Y, ref a2: Y, ref a3: Y, k: Readonly<Ptr<RoundKeys>>, nr: int32): void {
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

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function rounds1(a: Y, k: Readonly<Ptr<RoundKeys>>, nr: int32): Y {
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

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function loadRoundKeys(k: Ptr<RoundKeys>, rk: Readonly<Ptr<uint8>>, nr: int32): void {
		k.first = broadcast(rk);
		k.last = broadcast(rk + 16 * nr);
		for (let i = 0; i < 9; i++) k.late[i] = broadcast(rk + 16 * (nr - 9 + i));
		for (let i = 0; i < 4; i++) k.early[i] = _mm256_setzero_si256();
		if (nr == 14) {
			k.early[0] = broadcast(rk + 16 * 1);
			k.early[1] = broadcast(rk + 16 * 2);
		}
		if (nr >= 12) {
			k.early[2] = broadcast(rk + 16 * (nr - 11));
			k.early[3] = broadcast(rk + 16 * (nr - 10));
		}
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function aesBlock(b: X, rk: Readonly<Ptr<uint8>>, nr: int32): X {
		let x = _mm_xor_si128(b, load16(rk));
		for (let r = 1; r < nr; r++) x = _mm_aesenc_si128(x, load16(rk + 16 * r));
		return _mm_aesenclast_si128(x, load16(rk + 16 * nr));
	}

	struct Secrets {
		powers: uint8[128];
		xored: uint8[64];
		tagMask: uint8[16];
		block: uint8[16];
		pad: uint8[16];
		twisted: uint64[2];
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	function wipe(p: Ptr<uint8>, n: int64): void {
		wipeBytes(p[0..n]);
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function constants(ref poly: Y, ref mask: Y): void {
		poly = _mm256_broadcastsi128_si256(_mm_set_epi8(0xc2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1));
		mask = _mm256_broadcastsi128_si256(_mm_set_epi8(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15));
	}

	/** H^8..H^1 into `s.powers`, H^k at byte 16 * (8 - k), and the XORed 64-bit halves of each into `s.xored`. */
	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	function keyPowers(s: Ptr<Secrets>, hashKey: X): void {
		let poly = _mm256_setzero_si256();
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
		const step = _mm256_broadcastsi128_si256(lowLane(h2));
		const h21 = _mm256_inserti128_si256(h2, h1, 1);
		const h43 = ghashMul(step, h21, poly);
		const h65 = ghashMul(step, h43, poly);
		const h87 = ghashMul(step, h65, poly);
		const powers = s.powers as Ptr<uint8>;
		store32(powers, h87);
		store32(powers + 32, h65);
		store32(powers + 64, h43);
		store32(powers + 96, h21);
		const xored = s.xored as Ptr<uint8>;
		store32(xored, xorY(_mm256_unpacklo_epi64(h87, h65), _mm256_unpackhi_epi64(h87, h65)));
		store32(xored + 32, xorY(_mm256_unpacklo_epi64(h43, h21), _mm256_unpackhi_epi64(h43, h21)));
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function padded(s: Ptr<Secrets>, bytes: Readonly<Ptr<uint8>>, count: int64): X {
		const pad = s.pad as Ptr<uint8>;
		for (let i = 0; i < 16; i++) pad[i] = 0;
		for (let i = 0; i < count; i++) pad[i] = bytes[i];
		return load16(pad);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	function ghashBytes(s: Ptr<Secrets>, accIn: Y, bytes: Readonly<Ptr<uint8>>, count: int64): Y {
		let poly = _mm256_setzero_si256();
		let mask = poly;
		constants(poly, mask);
		const powers = s.powers as Ptr<uint8>;
		let acc = accIn;
		let p = bytes;
		let n = count;
		if (n >= 128) {
			@noInit let hBlocks: Y[4];
			@noInit let xBlocks: Y[2];
			const h = hBlocks as Ptr<Y>;
			const x = xBlocks as Ptr<Y>;
			for (let i = 0; i < 4; i++) h[i] = load32(powers + 32 * i);
			x[0] = load32((s.xored as Ptr<uint8>));
			x[1] = load32((s.xored as Ptr<uint8>) + 32);
			while (n >= 128) {
				acc = ghash8(acc, load32(p), load32(p + 32), load32(p + 64), load32(p + 96), h, x, poly, mask);
				p += 128;
				n -= 128;
			}
		}
		const low2 = load32(powers + 96);
		while (n >= 32) {
			acc = foldLanes(ghashMul(low2, xorY(_mm256_shuffle_epi8(load32(p), mask), acc), poly));
			p += 32;
			n -= 32;
		}
		const h1 = lane0Only(load16(powers + 112));
		if (n >= 16) {
			acc = ghashMul(h1, xorY(_mm256_shuffle_epi8(lane0Only(load16(p)), mask), acc), poly);
			p += 16;
			n -= 16;
		}
		if (n > 0) acc = ghashMul(h1, xorY(_mm256_shuffle_epi8(lane0Only(padded(s, p, n)), mask), acc), poly);
		return acc;
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	@inline function lastPartial(s: Ptr<Secrets>, rk: Readonly<Ptr<uint8>>, nr: int32, firstCounter: X, blocks: int64,
			input: Readonly<Ptr<uint8>>, count: int64, dst: Ptr<uint8>): X {
		const counter = _mm_add_epi32(firstCounter, _mm_set_epi32(0, 0, 0, blocks as int32));
		const text = padded(s, input, count);
		const out = _mm_xor_si128(text, aesBlock(bswap16(counter), rk, nr));
		const pad = s.pad as Ptr<uint8>;
		store16(pad, out);
		for (let i = 0; i < count; i++) dst[i] = pad[i];
		for (let i = count; i < 16; i++) pad[i] = 0;
		return load16(pad);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	function ctrOnly(s: Ptr<Secrets>, rk: Readonly<Ptr<uint8>>, nr: int32, firstCounter: X, input: Readonly<Ptr<uint8>>, len: int64, dst: Ptr<uint8>): void {
		let poly = _mm256_setzero_si256();
		let mask = poly;
		constants(poly, mask);
		@noInit let keys: RoundKeys;
		const k = keys as Ptr<RoundKeys>;
		loadRoundKeys(k, rk, nr);
		const inc = _mm256_set_epi32(0, 0, 0, 2, 0, 0, 0, 2);
		let le = _mm256_add_epi32(_mm256_broadcastsi128_si256(firstCounter), _mm256_set_epi32(0, 0, 0, 1, 0, 0, 0, 0));
		const whole = (len >> 4) << 4;
		let done: int64 = 0;
		while (whole - done >= 128) {
			let a0 = xorY(_mm256_shuffle_epi8(le, mask), k.first);
			le = _mm256_add_epi32(le, inc);
			let a1 = xorY(_mm256_shuffle_epi8(le, mask), k.first);
			le = _mm256_add_epi32(le, inc);
			let a2 = xorY(_mm256_shuffle_epi8(le, mask), k.first);
			le = _mm256_add_epi32(le, inc);
			let a3 = xorY(_mm256_shuffle_epi8(le, mask), k.first);
			le = _mm256_add_epi32(le, inc);
			rounds4(a0, a1, a2, a3, k, nr);
			const at = input + done;
			const to = dst + done;
			store32(to, encLast(a0, xorY(load32(at), k.last)));
			store32(to + 32, encLast(a1, xorY(load32(at + 32), k.last)));
			store32(to + 64, encLast(a2, xorY(load32(at + 64), k.last)));
			store32(to + 96, encLast(a3, xorY(load32(at + 96), k.last)));
			done += 128;
		}
		while (whole - done >= 32) {
			const ks = rounds1(xorY(_mm256_shuffle_epi8(le, mask), k.first), k, nr);
			le = _mm256_add_epi32(le, inc);
			store32(dst + done, xorY(ks, load32(input + done)));
			done += 32;
		}
		if (whole - done == 16) {
			const ks = lowLane(rounds1(xorY(_mm256_shuffle_epi8(le, mask), k.first), k, nr));
			store16(dst + done, _mm_xor_si128(ks, load16(input + done)));
			done += 16;
		}
		if (done < len) lastPartial(s, rk, nr, firstCounter, done >> 4, input + done, len - done, dst + done);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	function cryptAndHash(s: Ptr<Secrets>, rk: Readonly<Ptr<uint8>>, nr: int32, firstCounter: X, accIn: Y,
			input: Readonly<Ptr<uint8>>, len: int64, dst: Ptr<uint8>, decrypt: boolean): Y {
		let poly = _mm256_setzero_si256();
		let mask = poly;
		constants(poly, mask);
		@noInit let keys: RoundKeys;
		const k = keys as Ptr<RoundKeys>;
		loadRoundKeys(k, rk, nr);
		const powers = s.powers as Ptr<uint8>;
		const inc = _mm256_set_epi32(0, 0, 0, 2, 0, 0, 0, 2);
		let le = _mm256_add_epi32(_mm256_broadcastsi128_si256(firstCounter), _mm256_set_epi32(0, 0, 0, 1, 0, 0, 0, 0));
		let acc = accIn;
		const whole = (len >> 4) << 4;
		let done: int64 = 0;
		if (whole >= 128) {
			@noInit let hBlocks: Y[4];
			@noInit let xBlocks: Y[2];
			const h = hBlocks as Ptr<Y>;
			const x = xBlocks as Ptr<Y>;
			for (let i = 0; i < 4; i++) h[i] = load32(powers + 32 * i);
			x[0] = load32((s.xored as Ptr<uint8>));
			x[1] = load32((s.xored as Ptr<uint8>) + 32);
			let g0 = acc;
			let g1 = acc;
			let g2 = acc;
			let g3 = acc;
			if (!decrypt) {
				let a0 = xorY(_mm256_shuffle_epi8(le, mask), k.first);
				le = _mm256_add_epi32(le, inc);
				let a1 = xorY(_mm256_shuffle_epi8(le, mask), k.first);
				le = _mm256_add_epi32(le, inc);
				let a2 = xorY(_mm256_shuffle_epi8(le, mask), k.first);
				le = _mm256_add_epi32(le, inc);
				let a3 = xorY(_mm256_shuffle_epi8(le, mask), k.first);
				le = _mm256_add_epi32(le, inc);
				rounds4(a0, a1, a2, a3, k, nr);
				g0 = encLast(a0, xorY(load32(input), k.last));
				g1 = encLast(a1, xorY(load32(input + 32), k.last));
				g2 = encLast(a2, xorY(load32(input + 64), k.last));
				g3 = encLast(a3, xorY(load32(input + 96), k.last));
				store32(dst, g0);
				store32(dst + 32, g1);
				store32(dst + 64, g2);
				store32(dst + 96, g3);
				done = 128;
			}
			while (whole - done >= 128) {
				const at = input + done;
				const to = dst + done;
				if (decrypt) {
					g0 = load32(at);
					g1 = load32(at + 32);
					g2 = load32(at + 64);
					g3 = load32(at + 96);
				}
				let a0 = xorY(_mm256_shuffle_epi8(le, mask), k.first);
				le = _mm256_add_epi32(le, inc);
				let a1 = xorY(_mm256_shuffle_epi8(le, mask), k.first);
				le = _mm256_add_epi32(le, inc);
				let a2 = xorY(_mm256_shuffle_epi8(le, mask), k.first);
				le = _mm256_add_epi32(le, inc);
				let a3 = xorY(_mm256_shuffle_epi8(le, mask), k.first);
				le = _mm256_add_epi32(le, inc);
				acc = ghash8(acc, g0, g1, g2, g3, h, x, poly, mask);
				rounds4(a0, a1, a2, a3, k, nr);
				g0 = encLast(a0, xorY(load32(at), k.last));
				g1 = encLast(a1, xorY(load32(at + 32), k.last));
				g2 = encLast(a2, xorY(load32(at + 64), k.last));
				g3 = encLast(a3, xorY(load32(at + 96), k.last));
				store32(to, g0);
				store32(to + 32, g1);
				store32(to + 64, g2);
				store32(to + 96, g3);
				done += 128;
			}
			if (!decrypt) acc = ghash8(acc, g0, g1, g2, g3, h, x, poly, mask);
		}
		if (done < whole) {
			let lo = _mm256_setzero_si256();
			let mi = lo;
			let hi = lo;
			let power = powers + (128 - (whole - done));
			while (whole - done >= 32) {
				const ks = rounds1(xorY(_mm256_shuffle_epi8(le, mask), k.first), k, nr);
				le = _mm256_add_epi32(le, inc);
				const text = load32(input + done);
				const out = xorY(ks, text);
				store32(dst + done, out);
				mulAccumulate(load32(power), xorY(_mm256_shuffle_epi8(decrypt ? text : out, mask), acc), lo, mi, hi);
				acc = _mm256_setzero_si256();
				power += 32;
				done += 32;
			}
			if (whole - done == 16) {
				const ks = lowLane(rounds1(xorY(_mm256_shuffle_epi8(le, mask), k.first), k, nr));
				const text = load16(input + done);
				const out = _mm_xor_si128(ks, text);
				store16(dst + done, out);
				mulAccumulate(lane0Only(load16(power)), xorY(_mm256_shuffle_epi8(lane0Only(decrypt ? text : out), mask), acc), lo, mi, hi);
				done += 16;
			}
			acc = foldLanes(reduceInto(lo, mi, hi, poly));
		}
		if (done < len) {
			const out = lastPartial(s, rk, nr, firstCounter, done >> 4, input + done, len - done, dst + done);
			const hashed = decrypt ? padded(s, input + done, len - done) : out;
			acc = ghashMul(lane0Only(load16(powers + 112)), xorY(_mm256_shuffle_epi8(lane0Only(hashed), mask), acc), poly);
		}
		return acc;
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	function gcmRun(s: Ptr<Secrets>, rk: Readonly<Ptr<uint8>>, nr: int32, iv: Readonly<Ptr<uint8>>, aad: Readonly<Ptr<uint8>>, aadLen: int64,
			input: Readonly<Ptr<uint8>>, len: int64, dst: Ptr<uint8>, tag: Ptr<uint8>, decrypt: boolean, crypt: boolean, hash: boolean): void {
		let poly = _mm256_setzero_si256();
		let mask = poly;
		constants(poly, mask);
		const block = s.block as Ptr<uint8>;
		for (let i = 0; i < 12; i++) block[i] = iv[i];
		block[12] = 0;
		block[13] = 0;
		block[14] = 0;
		block[15] = 2;
		const firstCounter = bswap16(load16(block));
		const powers = s.powers as Ptr<uint8>;
		let acc = _mm256_setzero_si256();
		if (hash) {
			block[15] = 1;
			store16(s.tagMask as Ptr<uint8>, aesBlock(load16(block), rk, nr));
			keyPowers(s, aesBlock(_mm_setzero_si128(), rk, nr));
			acc = ghashBytes(s, acc, aad, aadLen);
		}
		if (crypt && hash) acc = cryptAndHash(s, rk, nr, firstCounter, acc, input, len, dst, decrypt);
		else if (crypt) ctrOnly(s, rk, nr, firstCounter, input, len, dst);
		else acc = ghashBytes(s, acc, input, len);
		if (hash) {
			const aadBits = (aadLen as uint64) * 8;
			const bodyBits = (len as uint64) * 8;
			for (let i = 0; i < 8; i++) {
				block[i] = (aadBits >> ((56 - 8 * i) as uint64)) as uint8;
				block[8 + i] = (bodyBits >> ((56 - 8 * i) as uint64)) as uint8;
			}
			acc = ghashMul(lane0Only(load16(powers + 112)), xorY(_mm256_shuffle_epi8(lane0Only(load16(block)), mask), acc), poly);
			store16(tag, _mm_xor_si128(load16(s.tagMask as Ptr<uint8>), bswap16(lowLane(acc))));
		}
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	function gcm256Run(rk: Readonly<Ptr<uint8>>, nr: int32, iv: Readonly<Ptr<uint8>>, aad: Readonly<Ptr<uint8>>, aadLen: int64,
			input: Readonly<Ptr<uint8>>, len: int64, dst: Ptr<uint8>, tag: Ptr<uint8>, decrypt: boolean): void {
		@noInit let s: Secrets;
		gcmRun(s as Ptr<Secrets>, rk, nr, iv, aad, aadLen, input, len, dst, tag, decrypt, true, true);
		wipe(s as Ptr<uint8>, sizeof(Secrets));
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_VAES_AVX2_TARGET $# $#$#")
	@checks(false)
	function gcm256Open(rk: Readonly<Ptr<uint8>>, nr: int32, iv: Readonly<Ptr<uint8>>, aad: Readonly<Ptr<uint8>>, aadLen: int64,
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

const vaes256Feature = 16;

/** True when AES-GCM runs on VAES and VPCLMULQDQ over 256-bit registers. */
export function aesGcm256Available(): boolean {
	when (amd64 || x86_64) {
		return (pureCpuFeatures() & vaes256Feature) != 0;
	} else {
		return false;
	}
}

/** AES-GCM seal of `src[srcAt, +length)` into `dst[dstAt, +length)` (the same range is allowed) and the tag into `tag[tagAt, +16)`. */
export function aesGcm256Seal(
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
		gcm256Run(roundKeyBytes(keys, nr), nr, readPtr(nonce, 0), readPtr(aad, 0), aad.length, readPtr(src, srcAt), length, writePtr(dst, dstAt), writePtr(tag, tagAt), false);
	}
}

/** AES-GCM open: true with the plain text in `dst[dstAt, +length)`, or false with `dst` untouched when the tag does not verify. */
export function aesGcm256Open(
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
		return gcm256Open(roundKeyBytes(keys, nr), nr, readPtr(nonce, 0), readPtr(aad, 0), aad.length, readPtr(src, srcAt), length, readPtr(tag, tagAt), writePtr(dst, dstAt));
	} else {
		return false;
	}
}

/** AES-GCM open in one pass into a buffer only the caller holds: true with the plain text in `dst[dstAt, +length)`, or false with that range zeroed. */
export function aesGcm256OpenFresh(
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
		gcm256Run(roundKeyBytes(keys, nr), nr, readPtr(nonce, 0), readPtr(aad, 0), aad.length, readPtr(src, srcAt), length, out, computedPtr, true);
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
