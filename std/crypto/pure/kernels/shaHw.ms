import { pureCpuFeatures } from "../hw";
const k256: uint32[64] = [
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];
const k512: uint64[80] = [
	0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc,
	0x3956c25bf348b538, 0x59f111f1b605d019, 0x923f82a4af194f9b, 0xab1c5ed5da6d8118,
	0xd807aa98a3030242, 0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2,
	0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235, 0xc19bf174cf692694,
	0xe49b69c19ef14ad2, 0xefbe4786384f25e3, 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65,
	0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5,
	0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4,
	0xc6e00bf33da88fc2, 0xd5a79147930aa725, 0x06ca6351e003826f, 0x142929670a0e6e70,
	0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df,
	0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b,
	0xa2bfe8a14cf10364, 0xa81a664bbc423001, 0xc24b8b70d0f89791, 0xc76c51a30654be30,
	0xd192e819d6ef5218, 0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8,
	0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8,
	0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb, 0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3,
	0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec,
	0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b,
	0xca273eceea26619c, 0xd186b8c721c0c207, 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178,
	0x06f067aa72176fba, 0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b,
	0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c,
	0x4cc5d4becb3e42b6, 0x597f299cfc657e2a, 0x5fcb6fab3ad6faec, 0x6c44198c4a475817,
];

const sha256Feature = 1;
const sha512Feature = 2;

when (amd64 || x86_64) {
	@include("immintrin.h");

	extern struct M128 from "__m128i" {}
	extern function _mm_loadu_si128(p: Readonly<Ptr<M128>>): M128;
	extern function _mm_storeu_si128(p: Ptr<M128>, v: M128): void;
	extern function _mm_add_epi32(a: M128, b: M128): M128;
	extern function _mm_set_epi64x(high: int64, low: int64): M128;
	extern function _mm_shuffle_epi32(a: M128, imm: int32): M128;
	extern function _mm_shuffle_epi8(a: M128, mask: M128): M128;
	extern function _mm_alignr_epi8(a: M128, b: M128, imm: int32): M128;
	extern function _mm_blend_epi16(a: M128, b: M128, imm: int32): M128;
	extern function _mm_sha256rnds2_epu32(a: M128, b: M128, w: M128): M128;
	extern function _mm_sha256msg1_epu32(a: M128, b: M128): M128;
	extern function _mm_sha256msg2_epu32(a: M128, b: M128): M128;

	function load(p: Readonly<Ptr<uint8>>, at: int64): M128 {
		return _mm_loadu_si128((p[at..at + 16] as Readonly<Ptr<uint8>>) as Readonly<Ptr<M128>>);
	}

	function loadK(at: int64): M128 {
		const p = k256 as Readonly<Ptr<uint32>>;
		return _mm_loadu_si128((p[at..at + 4] as Readonly<Ptr<uint32>>) as Readonly<Ptr<M128>>);
	}

	function loadState(p: Ptr<uint32>, at: int64): M128 {
		return _mm_loadu_si128((p[at..at + 4] as Ptr<uint32>) as Readonly<Ptr<M128>>);
	}

	function storeState(p: Ptr<uint32>, at: int64, v: M128): void {
		_mm_storeu_si128((p[at..at + 4] as Ptr<uint32>) as Ptr<M128>, v);
	}

	@codegenDecl("MS_LIB_PRIVATE __attribute__((target(\"sha,sse4.1,ssse3\"))) $# $#$#")
	function sha256X86Kernel(st: Ptr<uint32>, msg: Readonly<Ptr<uint8>>, blocks: int64): void {
		const bswap = _mm_set_epi64x(0x0c0d0e0f08090a0b, 0x0405060700010203);
		let tmp = _mm_shuffle_epi32(loadState(st, 0), 0xB1);
		let state1 = _mm_shuffle_epi32(loadState(st, 4), 0x1B);
		let state0 = _mm_alignr_epi8(tmp, state1, 8);
		state1 = _mm_blend_epi16(state1, tmp, 0xF0);

		for (let block: int64 = 0; block < blocks; block++) {
			const at = block * 64;
			const state0Orig = state0;
			const state1Orig = state1;
			let m0 = _mm_shuffle_epi8(load(msg, at), bswap);
			let m1 = _mm_shuffle_epi8(load(msg, at + 16), bswap);
			let m2 = _mm_shuffle_epi8(load(msg, at + 32), bswap);
			let m3 = _mm_shuffle_epi8(load(msg, at + 48), bswap);

			for (let t: int64 = 0; t < 64; t += 16) {
				{
					const w = _mm_add_epi32(m0, loadK(t));
					state1 = _mm_sha256rnds2_epu32(state1, state0, w);
					state0 = _mm_sha256rnds2_epu32(state0, state1, _mm_shuffle_epi32(w, 0x0E));
					if ((t) < 48) {
						m0 = _mm_sha256msg2_epu32(_mm_add_epi32(_mm_sha256msg1_epu32(m0, m1), _mm_alignr_epi8(m3, m2, 4)), m3);
					}
				}
				{
					const w = _mm_add_epi32(m1, loadK(t + 4));
					state1 = _mm_sha256rnds2_epu32(state1, state0, w);
					state0 = _mm_sha256rnds2_epu32(state0, state1, _mm_shuffle_epi32(w, 0x0E));
					if ((t + 4) < 48) {
						m1 = _mm_sha256msg2_epu32(_mm_add_epi32(_mm_sha256msg1_epu32(m1, m2), _mm_alignr_epi8(m0, m3, 4)), m0);
					}
				}
				{
					const w = _mm_add_epi32(m2, loadK(t + 8));
					state1 = _mm_sha256rnds2_epu32(state1, state0, w);
					state0 = _mm_sha256rnds2_epu32(state0, state1, _mm_shuffle_epi32(w, 0x0E));
					if ((t + 8) < 48) {
						m2 = _mm_sha256msg2_epu32(_mm_add_epi32(_mm_sha256msg1_epu32(m2, m3), _mm_alignr_epi8(m1, m0, 4)), m1);
					}
				}
				{
					const w = _mm_add_epi32(m3, loadK(t + 12));
					state1 = _mm_sha256rnds2_epu32(state1, state0, w);
					state0 = _mm_sha256rnds2_epu32(state0, state1, _mm_shuffle_epi32(w, 0x0E));
					if ((t + 12) < 48) {
						m3 = _mm_sha256msg2_epu32(_mm_add_epi32(_mm_sha256msg1_epu32(m3, m0), _mm_alignr_epi8(m2, m1, 4)), m2);
					}
				}
			}

			state0 = _mm_add_epi32(state0, state0Orig);
			state1 = _mm_add_epi32(state1, state1Orig);
		}

		tmp = _mm_shuffle_epi32(state0, 0x1B);
		state1 = _mm_shuffle_epi32(state1, 0xB1);
		storeState(st, 0, _mm_blend_epi16(tmp, state1, 0xF0));
		storeState(st, 4, _mm_alignr_epi8(state1, tmp, 8));
	}

	/** SHA-256 compression of `blocks` blocks of `data` from `off` on the x86 SHA extensions; the blocks done, 0 without the extension. Needs the target features sha, sse4.1, ssse3 on sha256X86Kernel and the externs it inlines. */
	export function sha256HwBlocksMs(state: Span<uint32>, data: Readonly<Span<uint8>>, off: int64, blocks: int64): int64 {
		if ((pureCpuFeatures() & sha256Feature) == 0) return 0;
		if (blocks == 0) return 0;
		const base = data as Readonly<Ptr<uint8>>;
		sha256X86Kernel(state as Ptr<uint32>, base[off..off + blocks * 64] as Readonly<Ptr<uint8>>, blocks);
		return blocks;
	}

	/** x86-64 has no SHA-512 extension: always 0, the caller runs its portable code. */
	export function sha512HwBlocksMs(state: Span<uint32>, data: Readonly<Span<uint8>>, off: int64, blocks: int64): int64 {
		return 0;
	}
} else when (arm64 || aarch64) {
	@include("arm_neon.h");

	extern struct U32x4 from "uint32x4_t" {}
	extern struct U8x16 from "uint8x16_t" {}
	extern struct U64x2 from "uint64x2_t" {}
	extern function vld1q_u32(p: Readonly<Ptr<uint32>>): U32x4;
	extern function vst1q_u32(p: Ptr<uint32>, v: U32x4): void;
	extern function vld1q_u8(p: Readonly<Ptr<uint8>>): U8x16;
	extern function vld1q_u64(p: Readonly<Ptr<uint64>>): U64x2;
	extern function vst1q_u64(p: Ptr<uint64>, v: U64x2): void;
	extern function vaddq_u32(a: U32x4, b: U32x4): U32x4;
	extern function vaddq_u64(a: U64x2, b: U64x2): U64x2;
	extern function vrev32q_u8(a: U8x16): U8x16;
	extern function vrev64q_u8(a: U8x16): U8x16;
	extern function vreinterpretq_u32_u8(a: U8x16): U32x4;
	extern function vreinterpretq_u64_u8(a: U8x16): U64x2;
	extern function vsha256su0q_u32(a: U32x4, b: U32x4): U32x4;
	extern function vsha256su1q_u32(a: U32x4, b: U32x4, c: U32x4): U32x4;
	extern function vextq_u64(a: U64x2, b: U64x2, n: int32): U64x2;

	function loadK256(at: int64): U32x4 {
		const p = k256 as Readonly<Ptr<uint32>>;
		return vld1q_u32(p[at..at + 4] as Readonly<Ptr<uint32>>);
	}

	function loadWords(p: Ptr<uint32>, at: int64): U32x4 {
		return vld1q_u32(p[at..at + 4] as Readonly<Ptr<uint32>>);
	}

	function loadBytes(p: Readonly<Ptr<uint8>>, at: int64): U8x16 {
		return vld1q_u8(p[at..at + 16] as Readonly<Ptr<uint8>>);
	}

	@codegenDecl("static inline __attribute__((target(\"+sha2\"))) $# $#$#")
	@inline
	function sha256Round(ref abcd: U32x4, ref efgh: U32x4, w: U32x4): void {
		let copy = abcd;
		@emit(`__asm__("mov %2.16b, %0.16b\\n\\t" "sha256h %q0, %q1, %3.4s\\n\\t" "sha256h2 %q1, %q2, %3.4s" : "+w"(${abcd}), "+w"(${efgh}), "=&w"(${copy}) : "w"(${w}));`);
	}

	@codegenDecl("static inline __attribute__((target(\"+sha2\"))) $# $#$#")
	@inline
	function sha256Step(ref abcd: U32x4, ref efgh: U32x4, sched: U32x4, k: int64): void {
		const w = vaddq_u32(sched, loadK256(k));
		sha256Round(abcd, efgh, w);
	}

	@codegenDecl("static inline __attribute__((target(\"+sha2\"))) $# $#$#")
	@inline
	function sha256Schedule(a: U32x4, b: U32x4, c: U32x4, d: U32x4): U32x4 {
		return vsha256su1q_u32(vsha256su0q_u32(a, b), c, d);
	}

	@codegenDecl("MS_LIB_PRIVATE __attribute__((target(\"+sha2\"))) $# $#$#")
	function sha256Armv8Kernel(st: Ptr<uint32>, msg: Readonly<Ptr<uint8>>, blocks: int64): void {
		let abcd = loadWords(st, 0);
		let efgh = loadWords(st, 4);

		for (let block: int64 = 0; block < blocks; block++) {
			const at = block * 64;
			const abcdOrig = abcd;
			const efghOrig = efgh;
			let s0 = vreinterpretq_u32_u8(vrev32q_u8(loadBytes(msg, at)));
			let s1 = vreinterpretq_u32_u8(vrev32q_u8(loadBytes(msg, at + 16)));
			let s2 = vreinterpretq_u32_u8(vrev32q_u8(loadBytes(msg, at + 32)));
			let s3 = vreinterpretq_u32_u8(vrev32q_u8(loadBytes(msg, at + 48)));

			sha256Step(abcd, efgh, s0, 0);
			sha256Step(abcd, efgh, s1, 4);
			sha256Step(abcd, efgh, s2, 8);
			sha256Step(abcd, efgh, s3, 12);
			for (let t: int64 = 16; t < 64; t += 16) {
				s0 = sha256Schedule(s0, s1, s2, s3);
				sha256Step(abcd, efgh, s0, t);
				s1 = sha256Schedule(s1, s2, s3, s0);
				sha256Step(abcd, efgh, s1, t + 4);
				s2 = sha256Schedule(s2, s3, s0, s1);
				sha256Step(abcd, efgh, s2, t + 8);
				s3 = sha256Schedule(s3, s0, s1, s2);
				sha256Step(abcd, efgh, s3, t + 12);
			}

			abcd = vaddq_u32(abcd, abcdOrig);
			efgh = vaddq_u32(efgh, efghOrig);
		}

		vst1q_u32(st[0..4] as Ptr<uint32>, abcd);
		vst1q_u32(st[4..8] as Ptr<uint32>, efgh);
	}

	@codegenDecl("static inline __attribute__((target(\"+sha3\"))) $# $#$#")
	@inline
	function sha512su0(x: U64x2, y: U64x2): U64x2 {
		@emit(`__asm__("sha512su0 %0.2D,%1.2D" : "+w"(${x}) : "w"(${y}));`);
		return x;
	}

	@codegenDecl("static inline __attribute__((target(\"+sha3\"))) $# $#$#")
	@inline
	function sha512su1(x: U64x2, y: U64x2, z: U64x2): U64x2 {
		@emit(`__asm__("sha512su1 %0.2D,%1.2D,%2.2D" : "+w"(${x}) : "w"(${y}), "w"(${z}));`);
		return x;
	}

	@codegenDecl("static inline __attribute__((target(\"+sha3\"))) $# $#$#")
	@inline
	function sha512h(x: U64x2, y: U64x2, z: U64x2): U64x2 {
		@emit(`__asm__("sha512h %q0,%q1,%2.2D" : "+w"(${x}) : "w"(${y}), "w"(${z}));`);
		return x;
	}

	@codegenDecl("static inline __attribute__((target(\"+sha3\"))) $# $#$#")
	@inline
	function sha512h2(x: U64x2, y: U64x2, z: U64x2): U64x2 {
		@emit(`__asm__("sha512h2 %q0,%q1,%2.2D" : "+w"(${x}) : "w"(${y}), "w"(${z}));`);
		return x;
	}

	function loadK512(at: int64): U64x2 {
		const p = k512 as Readonly<Ptr<uint64>>;
		return vld1q_u64(p[at..at + 2] as Readonly<Ptr<uint64>>);
	}

	function loadWide(p: Readonly<Ptr<uint8>>, at: int64): U64x2 {
		return vreinterpretq_u64_u8(vrev64q_u8(vld1q_u8(p[at..at + 16] as Readonly<Ptr<uint8>>)));
	}

	@codegenDecl("MS_LIB_PRIVATE __attribute__((target(\"+sha3\"))) $# $#$#")
	function sha512Kernel(st: Ptr<uint64>, msg: Readonly<Ptr<uint8>>, blocks: int64): void {
		let ab = vld1q_u64(st[0..2] as Readonly<Ptr<uint64>>);
		let cd = vld1q_u64(st[2..4] as Readonly<Ptr<uint64>>);
		let ef = vld1q_u64(st[4..6] as Readonly<Ptr<uint64>>);
		let gh = vld1q_u64(st[6..8] as Readonly<Ptr<uint64>>);

		for (let block: int64 = 0; block < blocks; block++) {
			const at = block * 128;
			const abOrig = ab;
			const cdOrig = cd;
			const efOrig = ef;
			const ghOrig = gh;

			let s0 = loadWide(msg, at);
			let s1 = loadWide(msg, at + 16);
			let s2 = loadWide(msg, at + 32);
			let s3 = loadWide(msg, at + 48);
			let s4 = loadWide(msg, at + 64);
			let s5 = loadWide(msg, at + 80);
			let s6 = loadWide(msg, at + 96);
			let s7 = loadWide(msg, at + 112);

			let initialSum = ab;
			let sum = ab;
			let intermed = ab;

			initialSum = vaddq_u64(s0, loadK512(0));
			sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), gh);
			intermed = sha512h(sum, vextq_u64(ef, gh, 1), vextq_u64(cd, ef, 1));
			gh = sha512h2(intermed, cd, ab);
			cd = vaddq_u64(cd, intermed);

			initialSum = vaddq_u64(s1, loadK512(2));
			sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), ef);
			intermed = sha512h(sum, vextq_u64(cd, ef, 1), vextq_u64(ab, cd, 1));
			ef = sha512h2(intermed, ab, gh);
			ab = vaddq_u64(ab, intermed);

			initialSum = vaddq_u64(s2, loadK512(4));
			sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), cd);
			intermed = sha512h(sum, vextq_u64(ab, cd, 1), vextq_u64(gh, ab, 1));
			cd = sha512h2(intermed, gh, ef);
			gh = vaddq_u64(gh, intermed);

			initialSum = vaddq_u64(s3, loadK512(6));
			sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), ab);
			intermed = sha512h(sum, vextq_u64(gh, ab, 1), vextq_u64(ef, gh, 1));
			ab = sha512h2(intermed, ef, cd);
			ef = vaddq_u64(ef, intermed);

			initialSum = vaddq_u64(s4, loadK512(8));
			sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), gh);
			intermed = sha512h(sum, vextq_u64(ef, gh, 1), vextq_u64(cd, ef, 1));
			gh = sha512h2(intermed, cd, ab);
			cd = vaddq_u64(cd, intermed);

			initialSum = vaddq_u64(s5, loadK512(10));
			sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), ef);
			intermed = sha512h(sum, vextq_u64(cd, ef, 1), vextq_u64(ab, cd, 1));
			ef = sha512h2(intermed, ab, gh);
			ab = vaddq_u64(ab, intermed);

			initialSum = vaddq_u64(s6, loadK512(12));
			sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), cd);
			intermed = sha512h(sum, vextq_u64(ab, cd, 1), vextq_u64(gh, ab, 1));
			cd = sha512h2(intermed, gh, ef);
			gh = vaddq_u64(gh, intermed);

			initialSum = vaddq_u64(s7, loadK512(14));
			sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), ab);
			intermed = sha512h(sum, vextq_u64(gh, ab, 1), vextq_u64(ef, gh, 1));
			ab = sha512h2(intermed, ef, cd);
			ef = vaddq_u64(ef, intermed);

			for (let t: int64 = 16; t < 80; t += 16) {
				s0 = sha512su1(sha512su0(s0, s1), s7, vextq_u64(s4, s5, 1));
				initialSum = vaddq_u64(s0, loadK512(t));
				sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), gh);
				intermed = sha512h(sum, vextq_u64(ef, gh, 1), vextq_u64(cd, ef, 1));
				gh = sha512h2(intermed, cd, ab);
				cd = vaddq_u64(cd, intermed);

				s1 = sha512su1(sha512su0(s1, s2), s0, vextq_u64(s5, s6, 1));
				initialSum = vaddq_u64(s1, loadK512(t + 2));
				sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), ef);
				intermed = sha512h(sum, vextq_u64(cd, ef, 1), vextq_u64(ab, cd, 1));
				ef = sha512h2(intermed, ab, gh);
				ab = vaddq_u64(ab, intermed);

				s2 = sha512su1(sha512su0(s2, s3), s1, vextq_u64(s6, s7, 1));
				initialSum = vaddq_u64(s2, loadK512(t + 4));
				sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), cd);
				intermed = sha512h(sum, vextq_u64(ab, cd, 1), vextq_u64(gh, ab, 1));
				cd = sha512h2(intermed, gh, ef);
				gh = vaddq_u64(gh, intermed);

				s3 = sha512su1(sha512su0(s3, s4), s2, vextq_u64(s7, s0, 1));
				initialSum = vaddq_u64(s3, loadK512(t + 6));
				sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), ab);
				intermed = sha512h(sum, vextq_u64(gh, ab, 1), vextq_u64(ef, gh, 1));
				ab = sha512h2(intermed, ef, cd);
				ef = vaddq_u64(ef, intermed);

				s4 = sha512su1(sha512su0(s4, s5), s3, vextq_u64(s0, s1, 1));
				initialSum = vaddq_u64(s4, loadK512(t + 8));
				sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), gh);
				intermed = sha512h(sum, vextq_u64(ef, gh, 1), vextq_u64(cd, ef, 1));
				gh = sha512h2(intermed, cd, ab);
				cd = vaddq_u64(cd, intermed);

				s5 = sha512su1(sha512su0(s5, s6), s4, vextq_u64(s1, s2, 1));
				initialSum = vaddq_u64(s5, loadK512(t + 10));
				sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), ef);
				intermed = sha512h(sum, vextq_u64(cd, ef, 1), vextq_u64(ab, cd, 1));
				ef = sha512h2(intermed, ab, gh);
				ab = vaddq_u64(ab, intermed);

				s6 = sha512su1(sha512su0(s6, s7), s5, vextq_u64(s2, s3, 1));
				initialSum = vaddq_u64(s6, loadK512(t + 12));
				sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), cd);
				intermed = sha512h(sum, vextq_u64(ab, cd, 1), vextq_u64(gh, ab, 1));
				cd = sha512h2(intermed, gh, ef);
				gh = vaddq_u64(gh, intermed);

				s7 = sha512su1(sha512su0(s7, s0), s6, vextq_u64(s3, s4, 1));
				initialSum = vaddq_u64(s7, loadK512(t + 14));
				sum = vaddq_u64(vextq_u64(initialSum, initialSum, 1), ab);
				intermed = sha512h(sum, vextq_u64(gh, ab, 1), vextq_u64(ef, gh, 1));
				ab = sha512h2(intermed, ef, cd);
				ef = vaddq_u64(ef, intermed);
			}

			ab = vaddq_u64(ab, abOrig);
			cd = vaddq_u64(cd, cdOrig);
			ef = vaddq_u64(ef, efOrig);
			gh = vaddq_u64(gh, ghOrig);
		}

		vst1q_u64(st[0..2] as Ptr<uint64>, ab);
		vst1q_u64(st[2..4] as Ptr<uint64>, cd);
		vst1q_u64(st[4..6] as Ptr<uint64>, ef);
		vst1q_u64(st[6..8] as Ptr<uint64>, gh);
	}

	/** SHA-256 compression of `blocks` blocks of `data` from `off` on the Armv8 SHA2 extension; the blocks done, 0 without it. Needs target feature sha2 on sha256Armv8Kernel. */
	export function sha256HwBlocksMs(state: Span<uint32>, data: Readonly<Span<uint8>>, off: int64, blocks: int64): int64 {
		if ((pureCpuFeatures() & sha256Feature) == 0) return 0;
		if (blocks == 0) return 0;
		const base = data as Readonly<Ptr<uint8>>;
		sha256Armv8Kernel(state as Ptr<uint32>, base[off..off + blocks * 64] as Readonly<Ptr<uint8>>, blocks);
		return blocks;
	}

	/** SHA-512 compression of `blocks` blocks on the Armv8.2 SHA512 extension, the state as sixteen words, high word first in each pair; the blocks done, 0 without it. Needs target feature sha3 on sha512Kernel. */
	export function sha512HwBlocksMs(pairs: Span<uint32>, data: Readonly<Span<uint8>>, off: int64, blocks: int64): int64 {
		if ((pureCpuFeatures() & sha512Feature) == 0) return 0;
		if (blocks == 0) return 0;
		let st: uint64[8] = [0];
		for (let i = 0; i < 8; i++) st[i] = ((pairs[2 * i] as uint64) << 32) | (pairs[2 * i + 1] as uint64);
		const base = data as Readonly<Ptr<uint8>>;
		sha512Kernel(st as Ptr<uint64>, base[off..off + blocks * 128] as Readonly<Ptr<uint8>>, blocks);
		for (let i = 0; i < 8; i++) {
			pairs[2 * i] = (st[i] >> 32) as uint32;
			pairs[2 * i + 1] = st[i] as uint32;
		}
		return blocks;
	}
} else {
	export function sha256HwBlocksMs(state: Span<uint32>, data: Readonly<Span<uint8>>, off: int64, blocks: int64): int64 {
		return 0;
	}

	export function sha512HwBlocksMs(state: Span<uint32>, data: Readonly<Span<uint8>>, off: int64, blocks: int64): int64 {
		return 0;
	}
}
