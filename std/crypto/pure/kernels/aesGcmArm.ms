/**
 * AES-GCM on Arm AES and PMULL, 8 blocks a pass: the AES rounds of a pass beside a Karatsuba GHASH of the previous pass's
 * cipher text against H^8..H^1, one reduction a pass. Entries take the portable key schedule of std/crypto/pure/aes.ms;
 * the caller checks aesGcmArmAvailable first, and on a CPU without the extensions every entry does nothing and the opens
 * return false. Its differential oracle is std/crypto/pure/kernels/aesHw.ms.
 */

when (arm64) {
	import { wipeBytes, declassify } from "../secret";
	import { pureCpuFeatures } from "../hw";
	import { readPtr, writePtr, roundKeyBytes, roundCount } from "./aesHw";
}

@include("runtime/crypto/cpuFeatures.h");

when (arm64) {
	@include("arm_neon.h");

	extern struct V from "uint8x16_t" {}
	extern struct U64 from "uint64x2_t" {}
	extern struct U32 from "uint32x4_t" {}
	extern struct P128 from "poly128_t" {}
	extern struct P64x2 from "poly64x2_t" {}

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
	extern function vreinterpretq_p64_u8(v: V): P64x2;
	extern function vreinterpretq_u32_u8(v: V): U32;
	extern function vreinterpretq_u8_u32(v: U32): V;
	extern function vtrn1q_u64(a: U64, b: U64): U64;
	extern function vtrn2q_u64(a: U64, b: U64): U64;
	extern function vmull_p64(a: uint64, b: uint64): P128;
	extern function vmull_high_p64(a: P64x2, b: P64x2): P128;
	extern function vsetq_lane_u32(x: uint32, v: U32, lane: int32): U32;
	extern function vaeseq_u8(a: V, k: V): V;
	extern function vaesmcq_u8(a: V): V;
	extern function __builtin_bswap32(x: uint32): uint32;

	const reductionConstant: uint64 = 0xc200000000000000;

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function load(p: Readonly<Ptr<uint8>>): V { return vld1q_u8(p); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function store(p: Ptr<uint8>, v: V): void { vst1q_u8(p, v); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function xorV(a: V, b: V): V { return veorq_u8(a, b); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function zero(): V { return vdupq_n_u8(0); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function swapHalves(v: V): V { return vextq_u8(v, v, 8); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function bswapV(v: V): V { return swapHalves(vrev64q_u8(v)); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function foldHalves(v: V): V { return veorq_u8(v, swapHalves(v)); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function lowLane(v: V): uint64 { return vgetq_lane_u64(vreinterpretq_u64_u8(v), 0); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulLow(a: V, b: V): V { return vreinterpretq_u8_p128(vmull_p64(lowLane(a), lowLane(b))); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulHigh(a: V, b: V): V { return vreinterpretq_u8_p128(vmull_high_p64(vreinterpretq_p64_u8(a), vreinterpretq_p64_u8(b))); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulConstant(v: V): V { return vreinterpretq_u8_p128(vmull_p64(lowLane(v), reductionConstant)); }
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function counterBlock(base: V, counter: uint32): V {
		return vreinterpretq_u8_u32(vsetq_lane_u32(__builtin_bswap32(counter), vreinterpretq_u32_u8(base), 3));
	}
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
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
	@inline function foldPair(a: V, b: V): V {
		const x = vreinterpretq_u64_u8(a);
		const y = vreinterpretq_u64_u8(b);
		return veorq_u8(vreinterpretq_u8_u64(vtrn1q_u64(x, y)), vreinterpretq_u8_u64(vtrn2q_u64(x, y)));
	}
	/**
	 * `a` is a block with the bytes of each 64-bit half reversed, `h[2i]` the halves-swapped twisted power H^(i+1) and
	 * `h[2i+1]` its two halves folded together.
	 */
	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulStep(a: V, h: Ptr<V>, i: int32, ref lo: V, ref mid: V, ref hi: V): void {
		const power = h[2 * i];
		lo = xorV(lo, mulHigh(a, power));
		hi = xorV(hi, mulLow(a, power));
		mid = xorV(mid, mulLow(foldHalves(a), h[2 * i + 1]));
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulPair(a: V, b: V, h: Ptr<V>, i: int32, ref lo: V, ref mid: V, ref hi: V): void {
		const powerA = h[2 * i + 2];
		const powerB = h[2 * i];
		const folded = foldPair(a, b);
		lo = xorV(xorV(lo, mulHigh(a, powerA)), mulHigh(b, powerB));
		hi = xorV(xorV(hi, mulLow(a, powerA)), mulLow(b, powerB));
		mid = xorV(xorV(mid, mulLow(folded, h[2 * i + 3])), mulHigh(folded, h[2 * i + 1]));
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function reduceProduct(lo: V, midIn: V, hi: V): V {
		const mid = xorV(xorV(midIn, lo), hi);
		const folded = xorV(xorV(mid, mulConstant(lo)), swapHalves(lo));
		return xorV(xorV(hi, swapHalves(folded)), mulConstant(folded));
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function mulFirstPower(a: V, h: Ptr<V>): V {
		let lo = zero();
		let mid = lo;
		let hi = lo;
		mulStep(a, h, 0, lo, mid, hi);
		return reduceProduct(lo, mid, hi);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function wipe(p: Ptr<uint8>, n: int64): void {
		wipeBytes(p[0..n]);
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

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function powersInit(h: Ptr<V>, keyBlock: V): void {
		const key = bswapV(keyBlock);
		const first = twist(key);
		h[0] = swapHalves(first);
		h[1] = foldHalves(first);
		let p = key;
		for (let i = 1; i < 8; i++) {
			p = mulFirstPower(swapHalves(p), h);
			const t = twist(p);
			h[2 * i] = swapHalves(t);
			h[2 * i + 1] = foldHalves(t);
		}
	}

	struct Secrets {
		rk: V[15];
		tagMask: V[1];
		h: V[16];
		block: uint8[16];
		ksBytes: uint8[16];
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function wipeSecrets(s: Ptr<Secrets>): void {
		wipe(s as Ptr<uint8>, sizeof(Secrets));
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function ghashBlock(h: Ptr<V>, acc: V, text: V): V {
		return mulFirstPower(xorV(vrev64q_u8(text), swapHalves(acc)), h);
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function ghashGroup(h: Ptr<V>, acc: V, a: Ptr<V>): V {
		a[0] = xorV(a[0], swapHalves(acc));
		let lo = zero();
		let mid = lo;
		let hi = lo;
		mulPair(a[0], a[1], h, 6, lo, mid, hi);
		mulPair(a[2], a[3], h, 4, lo, mid, hi);
		mulPair(a[4], a[5], h, 2, lo, mid, hi);
		mulPair(a[6], a[7], h, 0, lo, mid, hi);
		return reduceProduct(lo, mid, hi);
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function ghashBytes(h: Ptr<V>, accIn: V, bytes: Readonly<Ptr<uint8>>, count: int64): V {
		@noInit let blocks: V[8];
		const a = blocks as Ptr<V>;
		let acc = accIn;
		let p = bytes;
		let n = count;
		while (n >= 128) {
			for (let i = 0; i < 8; i++) a[i] = vrev64q_u8(load(p + 16 * i));
			acc = ghashGroup(h, acc, a);
			p += 128;
			n -= 128;
		}
		while (n >= 16) {
			acc = ghashBlock(h, acc, load(p));
			p += 16;
			n -= 16;
		}
		if (n > 0) {
			let pad: uint8[16] = [];
			for (let i = 0; i < n; i++) pad[i] = p[i];
			acc = ghashBlock(h, acc, load(pad as Ptr<uint8>));
		}
		return acc;
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function rounds8N(t: Ptr<V>, rk: Ptr<V>, nr: int32): void {
		encRound8(t, rk[0]); encRound8(t, rk[1]); encRound8(t, rk[2]); encRound8(t, rk[3]); encRound8(t, rk[4]);
		encRound8(t, rk[5]); encRound8(t, rk[6]); encRound8(t, rk[7]); encRound8(t, rk[8]);
		if (nr > 10) { encRound8(t, rk[9]); encRound8(t, rk[10]); }
		if (nr > 12) { encRound8(t, rk[11]); encRound8(t, rk[12]); }
		const k = rk[nr - 1];
		const last = rk[nr];
		for (let i = 0; i < 8; i++) t[i] = veorq_u8(vaeseq_u8(t[i], k), last);
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function rounds8(t: Ptr<V>, rk: Ptr<V>, nr: int32): void {
		if (nr == 10) rounds8N(t, rk, 10);
		else if (nr == 12) rounds8N(t, rk, 12);
		else rounds8N(t, rk, 14);
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function roundsHashN(t: Ptr<V>, rk: Ptr<V>, nr: int32, h: Ptr<V>, a: Ptr<V>, ref lo: V, ref mid: V, ref hi: V): void {
		encRound8(t, rk[0]);
		encRound8(t, rk[1]); mulPair(a[0], a[1], h, 6, lo, mid, hi);
		encRound8(t, rk[2]);
		encRound8(t, rk[3]); mulPair(a[2], a[3], h, 4, lo, mid, hi);
		encRound8(t, rk[4]);
		encRound8(t, rk[5]); mulPair(a[4], a[5], h, 2, lo, mid, hi);
		encRound8(t, rk[6]);
		encRound8(t, rk[7]); mulPair(a[6], a[7], h, 0, lo, mid, hi);
		encRound8(t, rk[8]);
		if (nr > 10) { encRound8(t, rk[9]); encRound8(t, rk[10]); }
		if (nr > 12) { encRound8(t, rk[11]); encRound8(t, rk[12]); }
		const k = rk[nr - 1];
		const last = rk[nr];
		for (let i = 0; i < 8; i++) t[i] = veorq_u8(vaeseq_u8(t[i], k), last);
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function roundsHash(t: Ptr<V>, rk: Ptr<V>, nr: int32, h: Ptr<V>, a: Ptr<V>, ref lo: V, ref mid: V, ref hi: V): void {
		if (nr == 10) roundsHashN(t, rk, 10, h, a, lo, mid, hi);
		else if (nr == 12) roundsHashN(t, rk, 12, h, a, lo, mid, hi);
		else roundsHashN(t, rk, 14, h, a, lo, mid, hi);
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function counters(t: Ptr<V>, base: V, counter: uint32): void {
		for (let i = 0; i < 8; i++) t[i] = counterBlock(base, counter + (i as uint32));
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function xorOutSeal(t: Ptr<V>, input: Readonly<Ptr<uint8>>, dst: Ptr<uint8>, a: Ptr<V>): void {
		for (let i = 0; i < 8; i++) {
			const out = xorV(load(input + 16 * i), t[i]);
			store(dst + 16 * i, out);
			a[i] = vrev64q_u8(out);
		}
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function xorOutOpen(t: Ptr<V>, input: Readonly<Ptr<uint8>>, dst: Ptr<uint8>, a: Ptr<V>): void {
		for (let i = 0; i < 8; i++) {
			const src = load(input + 16 * i);
			store(dst + 16 * i, xorV(src, t[i]));
			a[i] = vrev64q_u8(src);
		}
	}

	@codegenDecl("static inline __attribute__((always_inline)) MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	@inline function xorOut(t: Ptr<V>, input: Readonly<Ptr<uint8>>, dst: Ptr<uint8>, decrypt: boolean, a: Ptr<V>): void {
		if (decrypt) xorOutOpen(t, input, dst, a);
		else xorOutSeal(t, input, dst, a);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function gcmRun(s: Ptr<Secrets>, rkBytes: Readonly<Ptr<uint8>>, nr: int32, iv: Readonly<Ptr<uint8>>, aad: Readonly<Ptr<uint8>>, aadLen: int64,
			input: Readonly<Ptr<uint8>>, len: int64, dst: Ptr<uint8>, tag: Ptr<uint8>, decrypt: boolean, crypt: boolean, hash: boolean): void {
		const rk = s.rk as Ptr<V>;
		const h = s.h as Ptr<V>;
		@noInit let ksBlocks: V[8];
		@noInit let textBlocks: V[8];
		const ks = ksBlocks as Ptr<V>;
		const a = textBlocks as Ptr<V>;
		for (let i = 0; i <= nr; i++) rk[i] = load(rkBytes + 16 * i);

		let ivBlock: uint8[16] = [];
		for (let i = 0; i < 12; i++) ivBlock[i] = iv[i];
		const base = load(ivBlock as Ptr<uint8>);
		let acc = zero();
		if (hash) {
			s.tagMask[0] = aesRounds(counterBlock(base, 1), rk, nr);
			powersInit(h, aesRounds(zero(), rk, nr));
			acc = ghashBytes(h, acc, aad, aadLen);
		}

		let counter: uint32 = 2;
		let done: int64 = 0;
		if (crypt && hash) {
			if (len >= 128) {
				counters(ks, base, counter);
				counter += 8;
				rounds8(ks, rk, nr);
				xorOut(ks, input, dst, decrypt, a);
				done = 128;
				while (len - done >= 128) {
					counters(ks, base, counter);
					counter += 8;
					a[0] = xorV(a[0], swapHalves(acc));
					let lo = zero();
					let mid = lo;
					let hi = lo;
					roundsHash(ks, rk, nr, h, a, lo, mid, hi);
					acc = reduceProduct(lo, mid, hi);
					xorOut(ks, input + done, dst + done, decrypt, a);
					done += 128;
				}
				acc = ghashGroup(h, acc, a);
			}
		} else if (crypt) {
			while (len - done >= 128) {
				counters(ks, base, counter);
				counter += 8;
				rounds8(ks, rk, nr);
				xorOut(ks, input + done, dst + done, decrypt, a);
				done += 128;
			}
		} else if (hash) {
			while (len - done >= 128) {
				for (let i = 0; i < 8; i++) a[i] = vrev64q_u8(load(input + (done + 16 * i)));
				acc = ghashGroup(h, acc, a);
				done += 128;
			}
		}
		while (len - done >= 16) {
			const src = load(input + done);
			let text = src;
			if (crypt) {
				const out = xorV(src, aesRounds(counterBlock(base, counter), rk, nr));
				counter += 1;
				store(dst + done, out);
				if (!decrypt) text = out;
			}
			if (hash) acc = ghashBlock(h, acc, text);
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
			if (hash) acc = ghashBlock(h, acc, load(block));
		}

		if (hash) {
			let lengths: uint8[16] = [];
			const aadBits = (aadLen as uint64) * 8;
			const bodyBits = (len as uint64) * 8;
			for (let i = 0; i < 8; i++) {
				lengths[i] = (aadBits >> ((56 - 8 * i) as uint64)) as uint8;
				lengths[8 + i] = (bodyBits >> ((56 - 8 * i) as uint64)) as uint8;
			}
			acc = ghashBlock(h, acc, load(lengths as Ptr<uint8>));
			store(tag, xorV(s.tagMask[0], bswapV(acc)));
		}
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function gcmArmRun(rk: Readonly<Ptr<uint8>>, nr: int32, iv: Readonly<Ptr<uint8>>, aad: Readonly<Ptr<uint8>>, aadLen: int64,
			input: Readonly<Ptr<uint8>>, len: int64, dst: Ptr<uint8>, tag: Ptr<uint8>, decrypt: boolean): void {
		@noInit let s: Secrets;
		gcmRun(s as Ptr<Secrets>, rk, nr, iv, aad, aadLen, input, len, dst, tag, decrypt, true, true);
		wipeSecrets(s as Ptr<Secrets>);
	}

	@codegenDecl("MS_LIB_PRIVATE MS_CPU_AES_TARGET $# $#$#")
	@checks(false)
	function gcmArmOpen(rk: Readonly<Ptr<uint8>>, nr: int32, iv: Readonly<Ptr<uint8>>, aad: Readonly<Ptr<uint8>>, aadLen: int64,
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
}

const aesFeature = 4;

/** True when AES-GCM runs on the Arm AES and PMULL extensions with the 8-block schedule. */
export function aesGcmArmAvailable(): boolean {
	when (arm64) {
		return (pureCpuFeatures() & aesFeature) != 0;
	} else {
		return false;
	}
}

/** AES-GCM seal of `src[srcAt, +length)` into `dst[dstAt, +length)` (the same range is allowed) and the tag into `tag[tagAt, +16)`. */
export function aesGcmArmSeal(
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
	when (arm64) {
		const nr = roundCount(keys);
		gcmArmRun(roundKeyBytes(keys, nr), nr, readPtr(nonce, 0), readPtr(aad, 0), aad.length, readPtr(src, srcAt), length, writePtr(dst, dstAt), writePtr(tag, tagAt), false);
	}
}

/** AES-GCM open: true with the plain text in `dst[dstAt, +length)`, or false with `dst` untouched when the tag does not verify. */
export function aesGcmArmOpen(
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
	when (arm64) {
		const nr = roundCount(keys);
		return gcmArmOpen(roundKeyBytes(keys, nr), nr, readPtr(nonce, 0), readPtr(aad, 0), aad.length, readPtr(src, srcAt), length, readPtr(tag, tagAt), writePtr(dst, dstAt));
	} else {
		return false;
	}
}

/** AES-GCM open in one pass into a buffer only the caller holds: true with the plain text in `dst[dstAt, +length)`, or false with that range zeroed. */
export function aesGcmArmOpenFresh(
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
	when (arm64) {
		const nr = roundCount(keys);
		const out = writePtr(dst, dstAt);
		let computed: uint8[16] = [];
		const computedPtr = computed as Ptr<uint8>;
		gcmArmRun(roundKeyBytes(keys, nr), nr, readPtr(nonce, 0), readPtr(aad, 0), aad.length, readPtr(src, srcAt), length, out, computedPtr, true);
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
