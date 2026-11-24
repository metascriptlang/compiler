import { HashState, HashBytes, kindSha256, kindSha224, kindSha512 } from "./state";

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

const k512: uint32[160] = [
	0x428a2f98, 0xd728ae22, 0x71374491, 0x23ef65cd, 0xb5c0fbcf, 0xec4d3b2f,
	0xe9b5dba5, 0x8189dbbc, 0x3956c25b, 0xf348b538, 0x59f111f1, 0xb605d019,
	0x923f82a4, 0xaf194f9b, 0xab1c5ed5, 0xda6d8118, 0xd807aa98, 0xa3030242,
	0x12835b01, 0x45706fbe, 0x243185be, 0x4ee4b28c, 0x550c7dc3, 0xd5ffb4e2,
	0x72be5d74, 0xf27b896f, 0x80deb1fe, 0x3b1696b1, 0x9bdc06a7, 0x25c71235,
	0xc19bf174, 0xcf692694, 0xe49b69c1, 0x9ef14ad2, 0xefbe4786, 0x384f25e3,
	0x0fc19dc6, 0x8b8cd5b5, 0x240ca1cc, 0x77ac9c65, 0x2de92c6f, 0x592b0275,
	0x4a7484aa, 0x6ea6e483, 0x5cb0a9dc, 0xbd41fbd4, 0x76f988da, 0x831153b5,
	0x983e5152, 0xee66dfab, 0xa831c66d, 0x2db43210, 0xb00327c8, 0x98fb213f,
	0xbf597fc7, 0xbeef0ee4, 0xc6e00bf3, 0x3da88fc2, 0xd5a79147, 0x930aa725,
	0x06ca6351, 0xe003826f, 0x14292967, 0x0a0e6e70, 0x27b70a85, 0x46d22ffc,
	0x2e1b2138, 0x5c26c926, 0x4d2c6dfc, 0x5ac42aed, 0x53380d13, 0x9d95b3df,
	0x650a7354, 0x8baf63de, 0x766a0abb, 0x3c77b2a8, 0x81c2c92e, 0x47edaee6,
	0x92722c85, 0x1482353b, 0xa2bfe8a1, 0x4cf10364, 0xa81a664b, 0xbc423001,
	0xc24b8b70, 0xd0f89791, 0xc76c51a3, 0x0654be30, 0xd192e819, 0xd6ef5218,
	0xd6990624, 0x5565a910, 0xf40e3585, 0x5771202a, 0x106aa070, 0x32bbd1b8,
	0x19a4c116, 0xb8d2d0c8, 0x1e376c08, 0x5141ab53, 0x2748774c, 0xdf8eeb99,
	0x34b0bcb5, 0xe19b48a8, 0x391c0cb3, 0xc5c95a63, 0x4ed8aa4a, 0xe3418acb,
	0x5b9cca4f, 0x7763e373, 0x682e6ff3, 0xd6b2b8a3, 0x748f82ee, 0x5defb2fc,
	0x78a5636f, 0x43172f60, 0x84c87814, 0xa1f0ab72, 0x8cc70208, 0x1a6439ec,
	0x90befffa, 0x23631e28, 0xa4506ceb, 0xde82bde9, 0xbef9a3f7, 0xb2c67915,
	0xc67178f2, 0xe372532b, 0xca273ece, 0xea26619c, 0xd186b8c7, 0x21c0c207,
	0xeada7dd6, 0xcde0eb1e, 0xf57d4f7f, 0xee6ed178, 0x06f067aa, 0x72176fba,
	0x0a637dc5, 0xa2c898a6, 0x113f9804, 0xbef90dae, 0x1b710b35, 0x131c471b,
	0x28db77f5, 0x23047d84, 0x32caab7b, 0x40c72493, 0x3c9ebe0a, 0x15c9bebc,
	0x431d67c4, 0x9c100d4c, 0x4cc5d4be, 0xcb3e42b6, 0x597f299c, 0xfc657e2a,
	0x5fcb6fab, 0x3ad6faec, 0x6c44198c, 0x4a475817,
];

const iv224: uint32[8] = [0xc1059ed8, 0x367cd507, 0x3070dd17, 0xf70e5939, 0xffc00b31, 0x68581511, 0x64f98fa7, 0xbefa4fa4];
const iv256: uint32[8] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
const iv384: uint32[16] = [
	0xcbbb9d5d, 0xc1059ed8, 0x629a292a, 0x367cd507, 0x9159015a, 0x3070dd17, 0x152fecd8, 0xf70e5939,
	0x67332667, 0xffc00b31, 0x8eb44a87, 0x68581511, 0xdb0c2e0d, 0x64f98fa7, 0x47b5481d, 0xbefa4fa4,
];
const iv512: uint32[16] = [
	0x6a09e667, 0xf3bcc908, 0xbb67ae85, 0x84caa73b, 0x3c6ef372, 0xfe94f82b, 0xa54ff53a, 0x5f1d36f1,
	0x510e527f, 0xade682d1, 0x9b05688c, 0x2b3e6c1f, 0x1f83d9ab, 0xfb41bd6b, 0x5be0cd19, 0x137e2179,
];

/** The initial chaining words of a SHA-2 kind into `state`: eight for SHA-224/256, sixteen (high word first) for SHA-384/512. */
export function sha2Iv(kind: int32, state: Span<uint32>): void {
	if (kind == kindSha256) {
		for (let i = 0; i < 8; i++) state[i] = iv256[i];
	} else if (kind == kindSha224) {
		for (let i = 0; i < 8; i++) state[i] = iv224[i];
	} else if (kind == kindSha512) {
		for (let i = 0; i < 16; i++) state[i] = iv512[i];
	} else {
		for (let i = 0; i < 16; i++) state[i] = iv384[i];
	}
}

function rotr(v: uint32, c: uint32): uint32 {
	return (v >> c) | (v << (32 - c));
}

when (!js) {
	export function compress256Words(state: Span<uint32>, data: HashBytes, off: int32): void {
		if (off < 0 || off + 64 > data.length || state.length < 8) unreachable("sha256: a block outside the input");
		let w0: uint32 = (((data[off + 0] as uint32) << 24) | ((data[off + 1] as uint32) << 16) | ((data[off + 2] as uint32) << 8) | (data[off + 3] as uint32));
		let w1: uint32 = (((data[off + 4] as uint32) << 24) | ((data[off + 5] as uint32) << 16) | ((data[off + 6] as uint32) << 8) | (data[off + 7] as uint32));
		let w2: uint32 = (((data[off + 8] as uint32) << 24) | ((data[off + 9] as uint32) << 16) | ((data[off + 10] as uint32) << 8) | (data[off + 11] as uint32));
		let w3: uint32 = (((data[off + 12] as uint32) << 24) | ((data[off + 13] as uint32) << 16) | ((data[off + 14] as uint32) << 8) | (data[off + 15] as uint32));
		let w4: uint32 = (((data[off + 16] as uint32) << 24) | ((data[off + 17] as uint32) << 16) | ((data[off + 18] as uint32) << 8) | (data[off + 19] as uint32));
		let w5: uint32 = (((data[off + 20] as uint32) << 24) | ((data[off + 21] as uint32) << 16) | ((data[off + 22] as uint32) << 8) | (data[off + 23] as uint32));
		let w6: uint32 = (((data[off + 24] as uint32) << 24) | ((data[off + 25] as uint32) << 16) | ((data[off + 26] as uint32) << 8) | (data[off + 27] as uint32));
		let w7: uint32 = (((data[off + 28] as uint32) << 24) | ((data[off + 29] as uint32) << 16) | ((data[off + 30] as uint32) << 8) | (data[off + 31] as uint32));
		let w8: uint32 = (((data[off + 32] as uint32) << 24) | ((data[off + 33] as uint32) << 16) | ((data[off + 34] as uint32) << 8) | (data[off + 35] as uint32));
		let w9: uint32 = (((data[off + 36] as uint32) << 24) | ((data[off + 37] as uint32) << 16) | ((data[off + 38] as uint32) << 8) | (data[off + 39] as uint32));
		let w10: uint32 = (((data[off + 40] as uint32) << 24) | ((data[off + 41] as uint32) << 16) | ((data[off + 42] as uint32) << 8) | (data[off + 43] as uint32));
		let w11: uint32 = (((data[off + 44] as uint32) << 24) | ((data[off + 45] as uint32) << 16) | ((data[off + 46] as uint32) << 8) | (data[off + 47] as uint32));
		let w12: uint32 = (((data[off + 48] as uint32) << 24) | ((data[off + 49] as uint32) << 16) | ((data[off + 50] as uint32) << 8) | (data[off + 51] as uint32));
		let w13: uint32 = (((data[off + 52] as uint32) << 24) | ((data[off + 53] as uint32) << 16) | ((data[off + 54] as uint32) << 8) | (data[off + 55] as uint32));
		let w14: uint32 = (((data[off + 56] as uint32) << 24) | ((data[off + 57] as uint32) << 16) | ((data[off + 58] as uint32) << 8) | (data[off + 59] as uint32));
		let w15: uint32 = (((data[off + 60] as uint32) << 24) | ((data[off + 61] as uint32) << 16) | ((data[off + 62] as uint32) << 8) | (data[off + 63] as uint32));
		let a: uint32 = state[0];
		let b: uint32 = state[1];
		let c: uint32 = state[2];
		let d: uint32 = state[3];
		let e: uint32 = state[4];
		let f: uint32 = state[5];
		let g: uint32 = state[6];
		let h: uint32 = state[7];
		let t: uint32 = 0;
		t = h + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + k256[0] + w0;
		d = d + t;
		h = t + (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
		t = g + (rotr(d, 6) ^ rotr(d, 11) ^ rotr(d, 25)) + ((d & e) ^ (~d & f)) + k256[1] + w1;
		c = c + t;
		g = t + (rotr(h, 2) ^ rotr(h, 13) ^ rotr(h, 22)) + ((h & a) ^ (h & b) ^ (a & b));
		t = f + (rotr(c, 6) ^ rotr(c, 11) ^ rotr(c, 25)) + ((c & d) ^ (~c & e)) + k256[2] + w2;
		b = b + t;
		f = t + (rotr(g, 2) ^ rotr(g, 13) ^ rotr(g, 22)) + ((g & h) ^ (g & a) ^ (h & a));
		t = e + (rotr(b, 6) ^ rotr(b, 11) ^ rotr(b, 25)) + ((b & c) ^ (~b & d)) + k256[3] + w3;
		a = a + t;
		e = t + (rotr(f, 2) ^ rotr(f, 13) ^ rotr(f, 22)) + ((f & g) ^ (f & h) ^ (g & h));
		t = d + (rotr(a, 6) ^ rotr(a, 11) ^ rotr(a, 25)) + ((a & b) ^ (~a & c)) + k256[4] + w4;
		h = h + t;
		d = t + (rotr(e, 2) ^ rotr(e, 13) ^ rotr(e, 22)) + ((e & f) ^ (e & g) ^ (f & g));
		t = c + (rotr(h, 6) ^ rotr(h, 11) ^ rotr(h, 25)) + ((h & a) ^ (~h & b)) + k256[5] + w5;
		g = g + t;
		c = t + (rotr(d, 2) ^ rotr(d, 13) ^ rotr(d, 22)) + ((d & e) ^ (d & f) ^ (e & f));
		t = b + (rotr(g, 6) ^ rotr(g, 11) ^ rotr(g, 25)) + ((g & h) ^ (~g & a)) + k256[6] + w6;
		f = f + t;
		b = t + (rotr(c, 2) ^ rotr(c, 13) ^ rotr(c, 22)) + ((c & d) ^ (c & e) ^ (d & e));
		t = a + (rotr(f, 6) ^ rotr(f, 11) ^ rotr(f, 25)) + ((f & g) ^ (~f & h)) + k256[7] + w7;
		e = e + t;
		a = t + (rotr(b, 2) ^ rotr(b, 13) ^ rotr(b, 22)) + ((b & c) ^ (b & d) ^ (c & d));
		t = h + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + k256[8] + w8;
		d = d + t;
		h = t + (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
		t = g + (rotr(d, 6) ^ rotr(d, 11) ^ rotr(d, 25)) + ((d & e) ^ (~d & f)) + k256[9] + w9;
		c = c + t;
		g = t + (rotr(h, 2) ^ rotr(h, 13) ^ rotr(h, 22)) + ((h & a) ^ (h & b) ^ (a & b));
		t = f + (rotr(c, 6) ^ rotr(c, 11) ^ rotr(c, 25)) + ((c & d) ^ (~c & e)) + k256[10] + w10;
		b = b + t;
		f = t + (rotr(g, 2) ^ rotr(g, 13) ^ rotr(g, 22)) + ((g & h) ^ (g & a) ^ (h & a));
		t = e + (rotr(b, 6) ^ rotr(b, 11) ^ rotr(b, 25)) + ((b & c) ^ (~b & d)) + k256[11] + w11;
		a = a + t;
		e = t + (rotr(f, 2) ^ rotr(f, 13) ^ rotr(f, 22)) + ((f & g) ^ (f & h) ^ (g & h));
		t = d + (rotr(a, 6) ^ rotr(a, 11) ^ rotr(a, 25)) + ((a & b) ^ (~a & c)) + k256[12] + w12;
		h = h + t;
		d = t + (rotr(e, 2) ^ rotr(e, 13) ^ rotr(e, 22)) + ((e & f) ^ (e & g) ^ (f & g));
		t = c + (rotr(h, 6) ^ rotr(h, 11) ^ rotr(h, 25)) + ((h & a) ^ (~h & b)) + k256[13] + w13;
		g = g + t;
		c = t + (rotr(d, 2) ^ rotr(d, 13) ^ rotr(d, 22)) + ((d & e) ^ (d & f) ^ (e & f));
		t = b + (rotr(g, 6) ^ rotr(g, 11) ^ rotr(g, 25)) + ((g & h) ^ (~g & a)) + k256[14] + w14;
		f = f + t;
		b = t + (rotr(c, 2) ^ rotr(c, 13) ^ rotr(c, 22)) + ((c & d) ^ (c & e) ^ (d & e));
		t = a + (rotr(f, 6) ^ rotr(f, 11) ^ rotr(f, 25)) + ((f & g) ^ (~f & h)) + k256[15] + w15;
		e = e + t;
		a = t + (rotr(b, 2) ^ rotr(b, 13) ^ rotr(b, 22)) + ((b & c) ^ (b & d) ^ (c & d));
		w0 = w0 + (rotr(w14, 17) ^ rotr(w14, 19) ^ (w14 >> 10)) + w9 + (rotr(w1, 7) ^ rotr(w1, 18) ^ (w1 >> 3));
		t = h + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + k256[16] + w0;
		d = d + t;
		h = t + (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
		w1 = w1 + (rotr(w15, 17) ^ rotr(w15, 19) ^ (w15 >> 10)) + w10 + (rotr(w2, 7) ^ rotr(w2, 18) ^ (w2 >> 3));
		t = g + (rotr(d, 6) ^ rotr(d, 11) ^ rotr(d, 25)) + ((d & e) ^ (~d & f)) + k256[17] + w1;
		c = c + t;
		g = t + (rotr(h, 2) ^ rotr(h, 13) ^ rotr(h, 22)) + ((h & a) ^ (h & b) ^ (a & b));
		w2 = w2 + (rotr(w0, 17) ^ rotr(w0, 19) ^ (w0 >> 10)) + w11 + (rotr(w3, 7) ^ rotr(w3, 18) ^ (w3 >> 3));
		t = f + (rotr(c, 6) ^ rotr(c, 11) ^ rotr(c, 25)) + ((c & d) ^ (~c & e)) + k256[18] + w2;
		b = b + t;
		f = t + (rotr(g, 2) ^ rotr(g, 13) ^ rotr(g, 22)) + ((g & h) ^ (g & a) ^ (h & a));
		w3 = w3 + (rotr(w1, 17) ^ rotr(w1, 19) ^ (w1 >> 10)) + w12 + (rotr(w4, 7) ^ rotr(w4, 18) ^ (w4 >> 3));
		t = e + (rotr(b, 6) ^ rotr(b, 11) ^ rotr(b, 25)) + ((b & c) ^ (~b & d)) + k256[19] + w3;
		a = a + t;
		e = t + (rotr(f, 2) ^ rotr(f, 13) ^ rotr(f, 22)) + ((f & g) ^ (f & h) ^ (g & h));
		w4 = w4 + (rotr(w2, 17) ^ rotr(w2, 19) ^ (w2 >> 10)) + w13 + (rotr(w5, 7) ^ rotr(w5, 18) ^ (w5 >> 3));
		t = d + (rotr(a, 6) ^ rotr(a, 11) ^ rotr(a, 25)) + ((a & b) ^ (~a & c)) + k256[20] + w4;
		h = h + t;
		d = t + (rotr(e, 2) ^ rotr(e, 13) ^ rotr(e, 22)) + ((e & f) ^ (e & g) ^ (f & g));
		w5 = w5 + (rotr(w3, 17) ^ rotr(w3, 19) ^ (w3 >> 10)) + w14 + (rotr(w6, 7) ^ rotr(w6, 18) ^ (w6 >> 3));
		t = c + (rotr(h, 6) ^ rotr(h, 11) ^ rotr(h, 25)) + ((h & a) ^ (~h & b)) + k256[21] + w5;
		g = g + t;
		c = t + (rotr(d, 2) ^ rotr(d, 13) ^ rotr(d, 22)) + ((d & e) ^ (d & f) ^ (e & f));
		w6 = w6 + (rotr(w4, 17) ^ rotr(w4, 19) ^ (w4 >> 10)) + w15 + (rotr(w7, 7) ^ rotr(w7, 18) ^ (w7 >> 3));
		t = b + (rotr(g, 6) ^ rotr(g, 11) ^ rotr(g, 25)) + ((g & h) ^ (~g & a)) + k256[22] + w6;
		f = f + t;
		b = t + (rotr(c, 2) ^ rotr(c, 13) ^ rotr(c, 22)) + ((c & d) ^ (c & e) ^ (d & e));
		w7 = w7 + (rotr(w5, 17) ^ rotr(w5, 19) ^ (w5 >> 10)) + w0 + (rotr(w8, 7) ^ rotr(w8, 18) ^ (w8 >> 3));
		t = a + (rotr(f, 6) ^ rotr(f, 11) ^ rotr(f, 25)) + ((f & g) ^ (~f & h)) + k256[23] + w7;
		e = e + t;
		a = t + (rotr(b, 2) ^ rotr(b, 13) ^ rotr(b, 22)) + ((b & c) ^ (b & d) ^ (c & d));
		w8 = w8 + (rotr(w6, 17) ^ rotr(w6, 19) ^ (w6 >> 10)) + w1 + (rotr(w9, 7) ^ rotr(w9, 18) ^ (w9 >> 3));
		t = h + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + k256[24] + w8;
		d = d + t;
		h = t + (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
		w9 = w9 + (rotr(w7, 17) ^ rotr(w7, 19) ^ (w7 >> 10)) + w2 + (rotr(w10, 7) ^ rotr(w10, 18) ^ (w10 >> 3));
		t = g + (rotr(d, 6) ^ rotr(d, 11) ^ rotr(d, 25)) + ((d & e) ^ (~d & f)) + k256[25] + w9;
		c = c + t;
		g = t + (rotr(h, 2) ^ rotr(h, 13) ^ rotr(h, 22)) + ((h & a) ^ (h & b) ^ (a & b));
		w10 = w10 + (rotr(w8, 17) ^ rotr(w8, 19) ^ (w8 >> 10)) + w3 + (rotr(w11, 7) ^ rotr(w11, 18) ^ (w11 >> 3));
		t = f + (rotr(c, 6) ^ rotr(c, 11) ^ rotr(c, 25)) + ((c & d) ^ (~c & e)) + k256[26] + w10;
		b = b + t;
		f = t + (rotr(g, 2) ^ rotr(g, 13) ^ rotr(g, 22)) + ((g & h) ^ (g & a) ^ (h & a));
		w11 = w11 + (rotr(w9, 17) ^ rotr(w9, 19) ^ (w9 >> 10)) + w4 + (rotr(w12, 7) ^ rotr(w12, 18) ^ (w12 >> 3));
		t = e + (rotr(b, 6) ^ rotr(b, 11) ^ rotr(b, 25)) + ((b & c) ^ (~b & d)) + k256[27] + w11;
		a = a + t;
		e = t + (rotr(f, 2) ^ rotr(f, 13) ^ rotr(f, 22)) + ((f & g) ^ (f & h) ^ (g & h));
		w12 = w12 + (rotr(w10, 17) ^ rotr(w10, 19) ^ (w10 >> 10)) + w5 + (rotr(w13, 7) ^ rotr(w13, 18) ^ (w13 >> 3));
		t = d + (rotr(a, 6) ^ rotr(a, 11) ^ rotr(a, 25)) + ((a & b) ^ (~a & c)) + k256[28] + w12;
		h = h + t;
		d = t + (rotr(e, 2) ^ rotr(e, 13) ^ rotr(e, 22)) + ((e & f) ^ (e & g) ^ (f & g));
		w13 = w13 + (rotr(w11, 17) ^ rotr(w11, 19) ^ (w11 >> 10)) + w6 + (rotr(w14, 7) ^ rotr(w14, 18) ^ (w14 >> 3));
		t = c + (rotr(h, 6) ^ rotr(h, 11) ^ rotr(h, 25)) + ((h & a) ^ (~h & b)) + k256[29] + w13;
		g = g + t;
		c = t + (rotr(d, 2) ^ rotr(d, 13) ^ rotr(d, 22)) + ((d & e) ^ (d & f) ^ (e & f));
		w14 = w14 + (rotr(w12, 17) ^ rotr(w12, 19) ^ (w12 >> 10)) + w7 + (rotr(w15, 7) ^ rotr(w15, 18) ^ (w15 >> 3));
		t = b + (rotr(g, 6) ^ rotr(g, 11) ^ rotr(g, 25)) + ((g & h) ^ (~g & a)) + k256[30] + w14;
		f = f + t;
		b = t + (rotr(c, 2) ^ rotr(c, 13) ^ rotr(c, 22)) + ((c & d) ^ (c & e) ^ (d & e));
		w15 = w15 + (rotr(w13, 17) ^ rotr(w13, 19) ^ (w13 >> 10)) + w8 + (rotr(w0, 7) ^ rotr(w0, 18) ^ (w0 >> 3));
		t = a + (rotr(f, 6) ^ rotr(f, 11) ^ rotr(f, 25)) + ((f & g) ^ (~f & h)) + k256[31] + w15;
		e = e + t;
		a = t + (rotr(b, 2) ^ rotr(b, 13) ^ rotr(b, 22)) + ((b & c) ^ (b & d) ^ (c & d));
		w0 = w0 + (rotr(w14, 17) ^ rotr(w14, 19) ^ (w14 >> 10)) + w9 + (rotr(w1, 7) ^ rotr(w1, 18) ^ (w1 >> 3));
		t = h + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + k256[32] + w0;
		d = d + t;
		h = t + (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
		w1 = w1 + (rotr(w15, 17) ^ rotr(w15, 19) ^ (w15 >> 10)) + w10 + (rotr(w2, 7) ^ rotr(w2, 18) ^ (w2 >> 3));
		t = g + (rotr(d, 6) ^ rotr(d, 11) ^ rotr(d, 25)) + ((d & e) ^ (~d & f)) + k256[33] + w1;
		c = c + t;
		g = t + (rotr(h, 2) ^ rotr(h, 13) ^ rotr(h, 22)) + ((h & a) ^ (h & b) ^ (a & b));
		w2 = w2 + (rotr(w0, 17) ^ rotr(w0, 19) ^ (w0 >> 10)) + w11 + (rotr(w3, 7) ^ rotr(w3, 18) ^ (w3 >> 3));
		t = f + (rotr(c, 6) ^ rotr(c, 11) ^ rotr(c, 25)) + ((c & d) ^ (~c & e)) + k256[34] + w2;
		b = b + t;
		f = t + (rotr(g, 2) ^ rotr(g, 13) ^ rotr(g, 22)) + ((g & h) ^ (g & a) ^ (h & a));
		w3 = w3 + (rotr(w1, 17) ^ rotr(w1, 19) ^ (w1 >> 10)) + w12 + (rotr(w4, 7) ^ rotr(w4, 18) ^ (w4 >> 3));
		t = e + (rotr(b, 6) ^ rotr(b, 11) ^ rotr(b, 25)) + ((b & c) ^ (~b & d)) + k256[35] + w3;
		a = a + t;
		e = t + (rotr(f, 2) ^ rotr(f, 13) ^ rotr(f, 22)) + ((f & g) ^ (f & h) ^ (g & h));
		w4 = w4 + (rotr(w2, 17) ^ rotr(w2, 19) ^ (w2 >> 10)) + w13 + (rotr(w5, 7) ^ rotr(w5, 18) ^ (w5 >> 3));
		t = d + (rotr(a, 6) ^ rotr(a, 11) ^ rotr(a, 25)) + ((a & b) ^ (~a & c)) + k256[36] + w4;
		h = h + t;
		d = t + (rotr(e, 2) ^ rotr(e, 13) ^ rotr(e, 22)) + ((e & f) ^ (e & g) ^ (f & g));
		w5 = w5 + (rotr(w3, 17) ^ rotr(w3, 19) ^ (w3 >> 10)) + w14 + (rotr(w6, 7) ^ rotr(w6, 18) ^ (w6 >> 3));
		t = c + (rotr(h, 6) ^ rotr(h, 11) ^ rotr(h, 25)) + ((h & a) ^ (~h & b)) + k256[37] + w5;
		g = g + t;
		c = t + (rotr(d, 2) ^ rotr(d, 13) ^ rotr(d, 22)) + ((d & e) ^ (d & f) ^ (e & f));
		w6 = w6 + (rotr(w4, 17) ^ rotr(w4, 19) ^ (w4 >> 10)) + w15 + (rotr(w7, 7) ^ rotr(w7, 18) ^ (w7 >> 3));
		t = b + (rotr(g, 6) ^ rotr(g, 11) ^ rotr(g, 25)) + ((g & h) ^ (~g & a)) + k256[38] + w6;
		f = f + t;
		b = t + (rotr(c, 2) ^ rotr(c, 13) ^ rotr(c, 22)) + ((c & d) ^ (c & e) ^ (d & e));
		w7 = w7 + (rotr(w5, 17) ^ rotr(w5, 19) ^ (w5 >> 10)) + w0 + (rotr(w8, 7) ^ rotr(w8, 18) ^ (w8 >> 3));
		t = a + (rotr(f, 6) ^ rotr(f, 11) ^ rotr(f, 25)) + ((f & g) ^ (~f & h)) + k256[39] + w7;
		e = e + t;
		a = t + (rotr(b, 2) ^ rotr(b, 13) ^ rotr(b, 22)) + ((b & c) ^ (b & d) ^ (c & d));
		w8 = w8 + (rotr(w6, 17) ^ rotr(w6, 19) ^ (w6 >> 10)) + w1 + (rotr(w9, 7) ^ rotr(w9, 18) ^ (w9 >> 3));
		t = h + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + k256[40] + w8;
		d = d + t;
		h = t + (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
		w9 = w9 + (rotr(w7, 17) ^ rotr(w7, 19) ^ (w7 >> 10)) + w2 + (rotr(w10, 7) ^ rotr(w10, 18) ^ (w10 >> 3));
		t = g + (rotr(d, 6) ^ rotr(d, 11) ^ rotr(d, 25)) + ((d & e) ^ (~d & f)) + k256[41] + w9;
		c = c + t;
		g = t + (rotr(h, 2) ^ rotr(h, 13) ^ rotr(h, 22)) + ((h & a) ^ (h & b) ^ (a & b));
		w10 = w10 + (rotr(w8, 17) ^ rotr(w8, 19) ^ (w8 >> 10)) + w3 + (rotr(w11, 7) ^ rotr(w11, 18) ^ (w11 >> 3));
		t = f + (rotr(c, 6) ^ rotr(c, 11) ^ rotr(c, 25)) + ((c & d) ^ (~c & e)) + k256[42] + w10;
		b = b + t;
		f = t + (rotr(g, 2) ^ rotr(g, 13) ^ rotr(g, 22)) + ((g & h) ^ (g & a) ^ (h & a));
		w11 = w11 + (rotr(w9, 17) ^ rotr(w9, 19) ^ (w9 >> 10)) + w4 + (rotr(w12, 7) ^ rotr(w12, 18) ^ (w12 >> 3));
		t = e + (rotr(b, 6) ^ rotr(b, 11) ^ rotr(b, 25)) + ((b & c) ^ (~b & d)) + k256[43] + w11;
		a = a + t;
		e = t + (rotr(f, 2) ^ rotr(f, 13) ^ rotr(f, 22)) + ((f & g) ^ (f & h) ^ (g & h));
		w12 = w12 + (rotr(w10, 17) ^ rotr(w10, 19) ^ (w10 >> 10)) + w5 + (rotr(w13, 7) ^ rotr(w13, 18) ^ (w13 >> 3));
		t = d + (rotr(a, 6) ^ rotr(a, 11) ^ rotr(a, 25)) + ((a & b) ^ (~a & c)) + k256[44] + w12;
		h = h + t;
		d = t + (rotr(e, 2) ^ rotr(e, 13) ^ rotr(e, 22)) + ((e & f) ^ (e & g) ^ (f & g));
		w13 = w13 + (rotr(w11, 17) ^ rotr(w11, 19) ^ (w11 >> 10)) + w6 + (rotr(w14, 7) ^ rotr(w14, 18) ^ (w14 >> 3));
		t = c + (rotr(h, 6) ^ rotr(h, 11) ^ rotr(h, 25)) + ((h & a) ^ (~h & b)) + k256[45] + w13;
		g = g + t;
		c = t + (rotr(d, 2) ^ rotr(d, 13) ^ rotr(d, 22)) + ((d & e) ^ (d & f) ^ (e & f));
		w14 = w14 + (rotr(w12, 17) ^ rotr(w12, 19) ^ (w12 >> 10)) + w7 + (rotr(w15, 7) ^ rotr(w15, 18) ^ (w15 >> 3));
		t = b + (rotr(g, 6) ^ rotr(g, 11) ^ rotr(g, 25)) + ((g & h) ^ (~g & a)) + k256[46] + w14;
		f = f + t;
		b = t + (rotr(c, 2) ^ rotr(c, 13) ^ rotr(c, 22)) + ((c & d) ^ (c & e) ^ (d & e));
		w15 = w15 + (rotr(w13, 17) ^ rotr(w13, 19) ^ (w13 >> 10)) + w8 + (rotr(w0, 7) ^ rotr(w0, 18) ^ (w0 >> 3));
		t = a + (rotr(f, 6) ^ rotr(f, 11) ^ rotr(f, 25)) + ((f & g) ^ (~f & h)) + k256[47] + w15;
		e = e + t;
		a = t + (rotr(b, 2) ^ rotr(b, 13) ^ rotr(b, 22)) + ((b & c) ^ (b & d) ^ (c & d));
		w0 = w0 + (rotr(w14, 17) ^ rotr(w14, 19) ^ (w14 >> 10)) + w9 + (rotr(w1, 7) ^ rotr(w1, 18) ^ (w1 >> 3));
		t = h + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + k256[48] + w0;
		d = d + t;
		h = t + (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
		w1 = w1 + (rotr(w15, 17) ^ rotr(w15, 19) ^ (w15 >> 10)) + w10 + (rotr(w2, 7) ^ rotr(w2, 18) ^ (w2 >> 3));
		t = g + (rotr(d, 6) ^ rotr(d, 11) ^ rotr(d, 25)) + ((d & e) ^ (~d & f)) + k256[49] + w1;
		c = c + t;
		g = t + (rotr(h, 2) ^ rotr(h, 13) ^ rotr(h, 22)) + ((h & a) ^ (h & b) ^ (a & b));
		w2 = w2 + (rotr(w0, 17) ^ rotr(w0, 19) ^ (w0 >> 10)) + w11 + (rotr(w3, 7) ^ rotr(w3, 18) ^ (w3 >> 3));
		t = f + (rotr(c, 6) ^ rotr(c, 11) ^ rotr(c, 25)) + ((c & d) ^ (~c & e)) + k256[50] + w2;
		b = b + t;
		f = t + (rotr(g, 2) ^ rotr(g, 13) ^ rotr(g, 22)) + ((g & h) ^ (g & a) ^ (h & a));
		w3 = w3 + (rotr(w1, 17) ^ rotr(w1, 19) ^ (w1 >> 10)) + w12 + (rotr(w4, 7) ^ rotr(w4, 18) ^ (w4 >> 3));
		t = e + (rotr(b, 6) ^ rotr(b, 11) ^ rotr(b, 25)) + ((b & c) ^ (~b & d)) + k256[51] + w3;
		a = a + t;
		e = t + (rotr(f, 2) ^ rotr(f, 13) ^ rotr(f, 22)) + ((f & g) ^ (f & h) ^ (g & h));
		w4 = w4 + (rotr(w2, 17) ^ rotr(w2, 19) ^ (w2 >> 10)) + w13 + (rotr(w5, 7) ^ rotr(w5, 18) ^ (w5 >> 3));
		t = d + (rotr(a, 6) ^ rotr(a, 11) ^ rotr(a, 25)) + ((a & b) ^ (~a & c)) + k256[52] + w4;
		h = h + t;
		d = t + (rotr(e, 2) ^ rotr(e, 13) ^ rotr(e, 22)) + ((e & f) ^ (e & g) ^ (f & g));
		w5 = w5 + (rotr(w3, 17) ^ rotr(w3, 19) ^ (w3 >> 10)) + w14 + (rotr(w6, 7) ^ rotr(w6, 18) ^ (w6 >> 3));
		t = c + (rotr(h, 6) ^ rotr(h, 11) ^ rotr(h, 25)) + ((h & a) ^ (~h & b)) + k256[53] + w5;
		g = g + t;
		c = t + (rotr(d, 2) ^ rotr(d, 13) ^ rotr(d, 22)) + ((d & e) ^ (d & f) ^ (e & f));
		w6 = w6 + (rotr(w4, 17) ^ rotr(w4, 19) ^ (w4 >> 10)) + w15 + (rotr(w7, 7) ^ rotr(w7, 18) ^ (w7 >> 3));
		t = b + (rotr(g, 6) ^ rotr(g, 11) ^ rotr(g, 25)) + ((g & h) ^ (~g & a)) + k256[54] + w6;
		f = f + t;
		b = t + (rotr(c, 2) ^ rotr(c, 13) ^ rotr(c, 22)) + ((c & d) ^ (c & e) ^ (d & e));
		w7 = w7 + (rotr(w5, 17) ^ rotr(w5, 19) ^ (w5 >> 10)) + w0 + (rotr(w8, 7) ^ rotr(w8, 18) ^ (w8 >> 3));
		t = a + (rotr(f, 6) ^ rotr(f, 11) ^ rotr(f, 25)) + ((f & g) ^ (~f & h)) + k256[55] + w7;
		e = e + t;
		a = t + (rotr(b, 2) ^ rotr(b, 13) ^ rotr(b, 22)) + ((b & c) ^ (b & d) ^ (c & d));
		w8 = w8 + (rotr(w6, 17) ^ rotr(w6, 19) ^ (w6 >> 10)) + w1 + (rotr(w9, 7) ^ rotr(w9, 18) ^ (w9 >> 3));
		t = h + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + k256[56] + w8;
		d = d + t;
		h = t + (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
		w9 = w9 + (rotr(w7, 17) ^ rotr(w7, 19) ^ (w7 >> 10)) + w2 + (rotr(w10, 7) ^ rotr(w10, 18) ^ (w10 >> 3));
		t = g + (rotr(d, 6) ^ rotr(d, 11) ^ rotr(d, 25)) + ((d & e) ^ (~d & f)) + k256[57] + w9;
		c = c + t;
		g = t + (rotr(h, 2) ^ rotr(h, 13) ^ rotr(h, 22)) + ((h & a) ^ (h & b) ^ (a & b));
		w10 = w10 + (rotr(w8, 17) ^ rotr(w8, 19) ^ (w8 >> 10)) + w3 + (rotr(w11, 7) ^ rotr(w11, 18) ^ (w11 >> 3));
		t = f + (rotr(c, 6) ^ rotr(c, 11) ^ rotr(c, 25)) + ((c & d) ^ (~c & e)) + k256[58] + w10;
		b = b + t;
		f = t + (rotr(g, 2) ^ rotr(g, 13) ^ rotr(g, 22)) + ((g & h) ^ (g & a) ^ (h & a));
		w11 = w11 + (rotr(w9, 17) ^ rotr(w9, 19) ^ (w9 >> 10)) + w4 + (rotr(w12, 7) ^ rotr(w12, 18) ^ (w12 >> 3));
		t = e + (rotr(b, 6) ^ rotr(b, 11) ^ rotr(b, 25)) + ((b & c) ^ (~b & d)) + k256[59] + w11;
		a = a + t;
		e = t + (rotr(f, 2) ^ rotr(f, 13) ^ rotr(f, 22)) + ((f & g) ^ (f & h) ^ (g & h));
		w12 = w12 + (rotr(w10, 17) ^ rotr(w10, 19) ^ (w10 >> 10)) + w5 + (rotr(w13, 7) ^ rotr(w13, 18) ^ (w13 >> 3));
		t = d + (rotr(a, 6) ^ rotr(a, 11) ^ rotr(a, 25)) + ((a & b) ^ (~a & c)) + k256[60] + w12;
		h = h + t;
		d = t + (rotr(e, 2) ^ rotr(e, 13) ^ rotr(e, 22)) + ((e & f) ^ (e & g) ^ (f & g));
		w13 = w13 + (rotr(w11, 17) ^ rotr(w11, 19) ^ (w11 >> 10)) + w6 + (rotr(w14, 7) ^ rotr(w14, 18) ^ (w14 >> 3));
		t = c + (rotr(h, 6) ^ rotr(h, 11) ^ rotr(h, 25)) + ((h & a) ^ (~h & b)) + k256[61] + w13;
		g = g + t;
		c = t + (rotr(d, 2) ^ rotr(d, 13) ^ rotr(d, 22)) + ((d & e) ^ (d & f) ^ (e & f));
		w14 = w14 + (rotr(w12, 17) ^ rotr(w12, 19) ^ (w12 >> 10)) + w7 + (rotr(w15, 7) ^ rotr(w15, 18) ^ (w15 >> 3));
		t = b + (rotr(g, 6) ^ rotr(g, 11) ^ rotr(g, 25)) + ((g & h) ^ (~g & a)) + k256[62] + w14;
		f = f + t;
		b = t + (rotr(c, 2) ^ rotr(c, 13) ^ rotr(c, 22)) + ((c & d) ^ (c & e) ^ (d & e));
		w15 = w15 + (rotr(w13, 17) ^ rotr(w13, 19) ^ (w13 >> 10)) + w8 + (rotr(w0, 7) ^ rotr(w0, 18) ^ (w0 >> 3));
		t = a + (rotr(f, 6) ^ rotr(f, 11) ^ rotr(f, 25)) + ((f & g) ^ (~f & h)) + k256[63] + w15;
		e = e + t;
		a = t + (rotr(b, 2) ^ rotr(b, 13) ^ rotr(b, 22)) + ((b & c) ^ (b & d) ^ (c & d));
		state[0] = state[0] + a;
		state[1] = state[1] + b;
		state[2] = state[2] + c;
		state[3] = state[3] + d;
		state[4] = state[4] + e;
		state[5] = state[5] + f;
		state[6] = state[6] + g;
		state[7] = state[7] + h;
	}

	function rotr64(v: uint64, c: uint64): uint64 {
		return (v >> c) | (v << (64 - c));
	}

	export function compress512Words(state: Span<uint32>, data: HashBytes, off: int32): void {
		if (off < 0 || off + 128 > data.length || state.length < 16) unreachable("sha512: a block outside the input");
		let w0: uint64 = (((((data[off + 0] as uint32) << 24) | ((data[off + 1] as uint32) << 16) | ((data[off + 2] as uint32) << 8) | (data[off + 3] as uint32)) as uint64) << 32) | ((((data[off + 4] as uint32) << 24) | ((data[off + 5] as uint32) << 16) | ((data[off + 6] as uint32) << 8) | (data[off + 7] as uint32)) as uint64);
		let w1: uint64 = (((((data[off + 8] as uint32) << 24) | ((data[off + 9] as uint32) << 16) | ((data[off + 10] as uint32) << 8) | (data[off + 11] as uint32)) as uint64) << 32) | ((((data[off + 12] as uint32) << 24) | ((data[off + 13] as uint32) << 16) | ((data[off + 14] as uint32) << 8) | (data[off + 15] as uint32)) as uint64);
		let w2: uint64 = (((((data[off + 16] as uint32) << 24) | ((data[off + 17] as uint32) << 16) | ((data[off + 18] as uint32) << 8) | (data[off + 19] as uint32)) as uint64) << 32) | ((((data[off + 20] as uint32) << 24) | ((data[off + 21] as uint32) << 16) | ((data[off + 22] as uint32) << 8) | (data[off + 23] as uint32)) as uint64);
		let w3: uint64 = (((((data[off + 24] as uint32) << 24) | ((data[off + 25] as uint32) << 16) | ((data[off + 26] as uint32) << 8) | (data[off + 27] as uint32)) as uint64) << 32) | ((((data[off + 28] as uint32) << 24) | ((data[off + 29] as uint32) << 16) | ((data[off + 30] as uint32) << 8) | (data[off + 31] as uint32)) as uint64);
		let w4: uint64 = (((((data[off + 32] as uint32) << 24) | ((data[off + 33] as uint32) << 16) | ((data[off + 34] as uint32) << 8) | (data[off + 35] as uint32)) as uint64) << 32) | ((((data[off + 36] as uint32) << 24) | ((data[off + 37] as uint32) << 16) | ((data[off + 38] as uint32) << 8) | (data[off + 39] as uint32)) as uint64);
		let w5: uint64 = (((((data[off + 40] as uint32) << 24) | ((data[off + 41] as uint32) << 16) | ((data[off + 42] as uint32) << 8) | (data[off + 43] as uint32)) as uint64) << 32) | ((((data[off + 44] as uint32) << 24) | ((data[off + 45] as uint32) << 16) | ((data[off + 46] as uint32) << 8) | (data[off + 47] as uint32)) as uint64);
		let w6: uint64 = (((((data[off + 48] as uint32) << 24) | ((data[off + 49] as uint32) << 16) | ((data[off + 50] as uint32) << 8) | (data[off + 51] as uint32)) as uint64) << 32) | ((((data[off + 52] as uint32) << 24) | ((data[off + 53] as uint32) << 16) | ((data[off + 54] as uint32) << 8) | (data[off + 55] as uint32)) as uint64);
		let w7: uint64 = (((((data[off + 56] as uint32) << 24) | ((data[off + 57] as uint32) << 16) | ((data[off + 58] as uint32) << 8) | (data[off + 59] as uint32)) as uint64) << 32) | ((((data[off + 60] as uint32) << 24) | ((data[off + 61] as uint32) << 16) | ((data[off + 62] as uint32) << 8) | (data[off + 63] as uint32)) as uint64);
		let w8: uint64 = (((((data[off + 64] as uint32) << 24) | ((data[off + 65] as uint32) << 16) | ((data[off + 66] as uint32) << 8) | (data[off + 67] as uint32)) as uint64) << 32) | ((((data[off + 68] as uint32) << 24) | ((data[off + 69] as uint32) << 16) | ((data[off + 70] as uint32) << 8) | (data[off + 71] as uint32)) as uint64);
		let w9: uint64 = (((((data[off + 72] as uint32) << 24) | ((data[off + 73] as uint32) << 16) | ((data[off + 74] as uint32) << 8) | (data[off + 75] as uint32)) as uint64) << 32) | ((((data[off + 76] as uint32) << 24) | ((data[off + 77] as uint32) << 16) | ((data[off + 78] as uint32) << 8) | (data[off + 79] as uint32)) as uint64);
		let w10: uint64 = (((((data[off + 80] as uint32) << 24) | ((data[off + 81] as uint32) << 16) | ((data[off + 82] as uint32) << 8) | (data[off + 83] as uint32)) as uint64) << 32) | ((((data[off + 84] as uint32) << 24) | ((data[off + 85] as uint32) << 16) | ((data[off + 86] as uint32) << 8) | (data[off + 87] as uint32)) as uint64);
		let w11: uint64 = (((((data[off + 88] as uint32) << 24) | ((data[off + 89] as uint32) << 16) | ((data[off + 90] as uint32) << 8) | (data[off + 91] as uint32)) as uint64) << 32) | ((((data[off + 92] as uint32) << 24) | ((data[off + 93] as uint32) << 16) | ((data[off + 94] as uint32) << 8) | (data[off + 95] as uint32)) as uint64);
		let w12: uint64 = (((((data[off + 96] as uint32) << 24) | ((data[off + 97] as uint32) << 16) | ((data[off + 98] as uint32) << 8) | (data[off + 99] as uint32)) as uint64) << 32) | ((((data[off + 100] as uint32) << 24) | ((data[off + 101] as uint32) << 16) | ((data[off + 102] as uint32) << 8) | (data[off + 103] as uint32)) as uint64);
		let w13: uint64 = (((((data[off + 104] as uint32) << 24) | ((data[off + 105] as uint32) << 16) | ((data[off + 106] as uint32) << 8) | (data[off + 107] as uint32)) as uint64) << 32) | ((((data[off + 108] as uint32) << 24) | ((data[off + 109] as uint32) << 16) | ((data[off + 110] as uint32) << 8) | (data[off + 111] as uint32)) as uint64);
		let w14: uint64 = (((((data[off + 112] as uint32) << 24) | ((data[off + 113] as uint32) << 16) | ((data[off + 114] as uint32) << 8) | (data[off + 115] as uint32)) as uint64) << 32) | ((((data[off + 116] as uint32) << 24) | ((data[off + 117] as uint32) << 16) | ((data[off + 118] as uint32) << 8) | (data[off + 119] as uint32)) as uint64);
		let w15: uint64 = (((((data[off + 120] as uint32) << 24) | ((data[off + 121] as uint32) << 16) | ((data[off + 122] as uint32) << 8) | (data[off + 123] as uint32)) as uint64) << 32) | ((((data[off + 124] as uint32) << 24) | ((data[off + 125] as uint32) << 16) | ((data[off + 126] as uint32) << 8) | (data[off + 127] as uint32)) as uint64);
		let a: uint64 = ((state[0] as uint64) << 32) | (state[1] as uint64);
		let b: uint64 = ((state[2] as uint64) << 32) | (state[3] as uint64);
		let c: uint64 = ((state[4] as uint64) << 32) | (state[5] as uint64);
		let d: uint64 = ((state[6] as uint64) << 32) | (state[7] as uint64);
		let e: uint64 = ((state[8] as uint64) << 32) | (state[9] as uint64);
		let f: uint64 = ((state[10] as uint64) << 32) | (state[11] as uint64);
		let g: uint64 = ((state[12] as uint64) << 32) | (state[13] as uint64);
		let h: uint64 = ((state[14] as uint64) << 32) | (state[15] as uint64);
		let t: uint64 = 0;
		t = h + (rotr64(e, 14) ^ rotr64(e, 18) ^ rotr64(e, 41)) + (g ^ (e & (f ^ g))) + 0x428a2f98d728ae22 + w0;
		d = d + t;
		h = t + (rotr64(a, 28) ^ rotr64(a, 34) ^ rotr64(a, 39)) + ((a & (b | c)) | (b & c));
		t = g + (rotr64(d, 14) ^ rotr64(d, 18) ^ rotr64(d, 41)) + (f ^ (d & (e ^ f))) + 0x7137449123ef65cd + w1;
		c = c + t;
		g = t + (rotr64(h, 28) ^ rotr64(h, 34) ^ rotr64(h, 39)) + ((h & (a | b)) | (a & b));
		t = f + (rotr64(c, 14) ^ rotr64(c, 18) ^ rotr64(c, 41)) + (e ^ (c & (d ^ e))) + 0xb5c0fbcfec4d3b2f + w2;
		b = b + t;
		f = t + (rotr64(g, 28) ^ rotr64(g, 34) ^ rotr64(g, 39)) + ((g & (h | a)) | (h & a));
		t = e + (rotr64(b, 14) ^ rotr64(b, 18) ^ rotr64(b, 41)) + (d ^ (b & (c ^ d))) + 0xe9b5dba58189dbbc + w3;
		a = a + t;
		e = t + (rotr64(f, 28) ^ rotr64(f, 34) ^ rotr64(f, 39)) + ((f & (g | h)) | (g & h));
		t = d + (rotr64(a, 14) ^ rotr64(a, 18) ^ rotr64(a, 41)) + (c ^ (a & (b ^ c))) + 0x3956c25bf348b538 + w4;
		h = h + t;
		d = t + (rotr64(e, 28) ^ rotr64(e, 34) ^ rotr64(e, 39)) + ((e & (f | g)) | (f & g));
		t = c + (rotr64(h, 14) ^ rotr64(h, 18) ^ rotr64(h, 41)) + (b ^ (h & (a ^ b))) + 0x59f111f1b605d019 + w5;
		g = g + t;
		c = t + (rotr64(d, 28) ^ rotr64(d, 34) ^ rotr64(d, 39)) + ((d & (e | f)) | (e & f));
		t = b + (rotr64(g, 14) ^ rotr64(g, 18) ^ rotr64(g, 41)) + (a ^ (g & (h ^ a))) + 0x923f82a4af194f9b + w6;
		f = f + t;
		b = t + (rotr64(c, 28) ^ rotr64(c, 34) ^ rotr64(c, 39)) + ((c & (d | e)) | (d & e));
		t = a + (rotr64(f, 14) ^ rotr64(f, 18) ^ rotr64(f, 41)) + (h ^ (f & (g ^ h))) + 0xab1c5ed5da6d8118 + w7;
		e = e + t;
		a = t + (rotr64(b, 28) ^ rotr64(b, 34) ^ rotr64(b, 39)) + ((b & (c | d)) | (c & d));
		t = h + (rotr64(e, 14) ^ rotr64(e, 18) ^ rotr64(e, 41)) + (g ^ (e & (f ^ g))) + 0xd807aa98a3030242 + w8;
		d = d + t;
		h = t + (rotr64(a, 28) ^ rotr64(a, 34) ^ rotr64(a, 39)) + ((a & (b | c)) | (b & c));
		t = g + (rotr64(d, 14) ^ rotr64(d, 18) ^ rotr64(d, 41)) + (f ^ (d & (e ^ f))) + 0x12835b0145706fbe + w9;
		c = c + t;
		g = t + (rotr64(h, 28) ^ rotr64(h, 34) ^ rotr64(h, 39)) + ((h & (a | b)) | (a & b));
		t = f + (rotr64(c, 14) ^ rotr64(c, 18) ^ rotr64(c, 41)) + (e ^ (c & (d ^ e))) + 0x243185be4ee4b28c + w10;
		b = b + t;
		f = t + (rotr64(g, 28) ^ rotr64(g, 34) ^ rotr64(g, 39)) + ((g & (h | a)) | (h & a));
		t = e + (rotr64(b, 14) ^ rotr64(b, 18) ^ rotr64(b, 41)) + (d ^ (b & (c ^ d))) + 0x550c7dc3d5ffb4e2 + w11;
		a = a + t;
		e = t + (rotr64(f, 28) ^ rotr64(f, 34) ^ rotr64(f, 39)) + ((f & (g | h)) | (g & h));
		t = d + (rotr64(a, 14) ^ rotr64(a, 18) ^ rotr64(a, 41)) + (c ^ (a & (b ^ c))) + 0x72be5d74f27b896f + w12;
		h = h + t;
		d = t + (rotr64(e, 28) ^ rotr64(e, 34) ^ rotr64(e, 39)) + ((e & (f | g)) | (f & g));
		t = c + (rotr64(h, 14) ^ rotr64(h, 18) ^ rotr64(h, 41)) + (b ^ (h & (a ^ b))) + 0x80deb1fe3b1696b1 + w13;
		g = g + t;
		c = t + (rotr64(d, 28) ^ rotr64(d, 34) ^ rotr64(d, 39)) + ((d & (e | f)) | (e & f));
		t = b + (rotr64(g, 14) ^ rotr64(g, 18) ^ rotr64(g, 41)) + (a ^ (g & (h ^ a))) + 0x9bdc06a725c71235 + w14;
		f = f + t;
		b = t + (rotr64(c, 28) ^ rotr64(c, 34) ^ rotr64(c, 39)) + ((c & (d | e)) | (d & e));
		t = a + (rotr64(f, 14) ^ rotr64(f, 18) ^ rotr64(f, 41)) + (h ^ (f & (g ^ h))) + 0xc19bf174cf692694 + w15;
		e = e + t;
		a = t + (rotr64(b, 28) ^ rotr64(b, 34) ^ rotr64(b, 39)) + ((b & (c | d)) | (c & d));
		w0 = w0 + (rotr64(w14, 19) ^ rotr64(w14, 61) ^ (w14 >> 6)) + w9 + (rotr64(w1, 1) ^ rotr64(w1, 8) ^ (w1 >> 7));
		t = h + (rotr64(e, 14) ^ rotr64(e, 18) ^ rotr64(e, 41)) + (g ^ (e & (f ^ g))) + 0xe49b69c19ef14ad2 + w0;
		d = d + t;
		h = t + (rotr64(a, 28) ^ rotr64(a, 34) ^ rotr64(a, 39)) + ((a & (b | c)) | (b & c));
		w1 = w1 + (rotr64(w15, 19) ^ rotr64(w15, 61) ^ (w15 >> 6)) + w10 + (rotr64(w2, 1) ^ rotr64(w2, 8) ^ (w2 >> 7));
		t = g + (rotr64(d, 14) ^ rotr64(d, 18) ^ rotr64(d, 41)) + (f ^ (d & (e ^ f))) + 0xefbe4786384f25e3 + w1;
		c = c + t;
		g = t + (rotr64(h, 28) ^ rotr64(h, 34) ^ rotr64(h, 39)) + ((h & (a | b)) | (a & b));
		w2 = w2 + (rotr64(w0, 19) ^ rotr64(w0, 61) ^ (w0 >> 6)) + w11 + (rotr64(w3, 1) ^ rotr64(w3, 8) ^ (w3 >> 7));
		t = f + (rotr64(c, 14) ^ rotr64(c, 18) ^ rotr64(c, 41)) + (e ^ (c & (d ^ e))) + 0x0fc19dc68b8cd5b5 + w2;
		b = b + t;
		f = t + (rotr64(g, 28) ^ rotr64(g, 34) ^ rotr64(g, 39)) + ((g & (h | a)) | (h & a));
		w3 = w3 + (rotr64(w1, 19) ^ rotr64(w1, 61) ^ (w1 >> 6)) + w12 + (rotr64(w4, 1) ^ rotr64(w4, 8) ^ (w4 >> 7));
		t = e + (rotr64(b, 14) ^ rotr64(b, 18) ^ rotr64(b, 41)) + (d ^ (b & (c ^ d))) + 0x240ca1cc77ac9c65 + w3;
		a = a + t;
		e = t + (rotr64(f, 28) ^ rotr64(f, 34) ^ rotr64(f, 39)) + ((f & (g | h)) | (g & h));
		w4 = w4 + (rotr64(w2, 19) ^ rotr64(w2, 61) ^ (w2 >> 6)) + w13 + (rotr64(w5, 1) ^ rotr64(w5, 8) ^ (w5 >> 7));
		t = d + (rotr64(a, 14) ^ rotr64(a, 18) ^ rotr64(a, 41)) + (c ^ (a & (b ^ c))) + 0x2de92c6f592b0275 + w4;
		h = h + t;
		d = t + (rotr64(e, 28) ^ rotr64(e, 34) ^ rotr64(e, 39)) + ((e & (f | g)) | (f & g));
		w5 = w5 + (rotr64(w3, 19) ^ rotr64(w3, 61) ^ (w3 >> 6)) + w14 + (rotr64(w6, 1) ^ rotr64(w6, 8) ^ (w6 >> 7));
		t = c + (rotr64(h, 14) ^ rotr64(h, 18) ^ rotr64(h, 41)) + (b ^ (h & (a ^ b))) + 0x4a7484aa6ea6e483 + w5;
		g = g + t;
		c = t + (rotr64(d, 28) ^ rotr64(d, 34) ^ rotr64(d, 39)) + ((d & (e | f)) | (e & f));
		w6 = w6 + (rotr64(w4, 19) ^ rotr64(w4, 61) ^ (w4 >> 6)) + w15 + (rotr64(w7, 1) ^ rotr64(w7, 8) ^ (w7 >> 7));
		t = b + (rotr64(g, 14) ^ rotr64(g, 18) ^ rotr64(g, 41)) + (a ^ (g & (h ^ a))) + 0x5cb0a9dcbd41fbd4 + w6;
		f = f + t;
		b = t + (rotr64(c, 28) ^ rotr64(c, 34) ^ rotr64(c, 39)) + ((c & (d | e)) | (d & e));
		w7 = w7 + (rotr64(w5, 19) ^ rotr64(w5, 61) ^ (w5 >> 6)) + w0 + (rotr64(w8, 1) ^ rotr64(w8, 8) ^ (w8 >> 7));
		t = a + (rotr64(f, 14) ^ rotr64(f, 18) ^ rotr64(f, 41)) + (h ^ (f & (g ^ h))) + 0x76f988da831153b5 + w7;
		e = e + t;
		a = t + (rotr64(b, 28) ^ rotr64(b, 34) ^ rotr64(b, 39)) + ((b & (c | d)) | (c & d));
		w8 = w8 + (rotr64(w6, 19) ^ rotr64(w6, 61) ^ (w6 >> 6)) + w1 + (rotr64(w9, 1) ^ rotr64(w9, 8) ^ (w9 >> 7));
		t = h + (rotr64(e, 14) ^ rotr64(e, 18) ^ rotr64(e, 41)) + (g ^ (e & (f ^ g))) + 0x983e5152ee66dfab + w8;
		d = d + t;
		h = t + (rotr64(a, 28) ^ rotr64(a, 34) ^ rotr64(a, 39)) + ((a & (b | c)) | (b & c));
		w9 = w9 + (rotr64(w7, 19) ^ rotr64(w7, 61) ^ (w7 >> 6)) + w2 + (rotr64(w10, 1) ^ rotr64(w10, 8) ^ (w10 >> 7));
		t = g + (rotr64(d, 14) ^ rotr64(d, 18) ^ rotr64(d, 41)) + (f ^ (d & (e ^ f))) + 0xa831c66d2db43210 + w9;
		c = c + t;
		g = t + (rotr64(h, 28) ^ rotr64(h, 34) ^ rotr64(h, 39)) + ((h & (a | b)) | (a & b));
		w10 = w10 + (rotr64(w8, 19) ^ rotr64(w8, 61) ^ (w8 >> 6)) + w3 + (rotr64(w11, 1) ^ rotr64(w11, 8) ^ (w11 >> 7));
		t = f + (rotr64(c, 14) ^ rotr64(c, 18) ^ rotr64(c, 41)) + (e ^ (c & (d ^ e))) + 0xb00327c898fb213f + w10;
		b = b + t;
		f = t + (rotr64(g, 28) ^ rotr64(g, 34) ^ rotr64(g, 39)) + ((g & (h | a)) | (h & a));
		w11 = w11 + (rotr64(w9, 19) ^ rotr64(w9, 61) ^ (w9 >> 6)) + w4 + (rotr64(w12, 1) ^ rotr64(w12, 8) ^ (w12 >> 7));
		t = e + (rotr64(b, 14) ^ rotr64(b, 18) ^ rotr64(b, 41)) + (d ^ (b & (c ^ d))) + 0xbf597fc7beef0ee4 + w11;
		a = a + t;
		e = t + (rotr64(f, 28) ^ rotr64(f, 34) ^ rotr64(f, 39)) + ((f & (g | h)) | (g & h));
		w12 = w12 + (rotr64(w10, 19) ^ rotr64(w10, 61) ^ (w10 >> 6)) + w5 + (rotr64(w13, 1) ^ rotr64(w13, 8) ^ (w13 >> 7));
		t = d + (rotr64(a, 14) ^ rotr64(a, 18) ^ rotr64(a, 41)) + (c ^ (a & (b ^ c))) + 0xc6e00bf33da88fc2 + w12;
		h = h + t;
		d = t + (rotr64(e, 28) ^ rotr64(e, 34) ^ rotr64(e, 39)) + ((e & (f | g)) | (f & g));
		w13 = w13 + (rotr64(w11, 19) ^ rotr64(w11, 61) ^ (w11 >> 6)) + w6 + (rotr64(w14, 1) ^ rotr64(w14, 8) ^ (w14 >> 7));
		t = c + (rotr64(h, 14) ^ rotr64(h, 18) ^ rotr64(h, 41)) + (b ^ (h & (a ^ b))) + 0xd5a79147930aa725 + w13;
		g = g + t;
		c = t + (rotr64(d, 28) ^ rotr64(d, 34) ^ rotr64(d, 39)) + ((d & (e | f)) | (e & f));
		w14 = w14 + (rotr64(w12, 19) ^ rotr64(w12, 61) ^ (w12 >> 6)) + w7 + (rotr64(w15, 1) ^ rotr64(w15, 8) ^ (w15 >> 7));
		t = b + (rotr64(g, 14) ^ rotr64(g, 18) ^ rotr64(g, 41)) + (a ^ (g & (h ^ a))) + 0x06ca6351e003826f + w14;
		f = f + t;
		b = t + (rotr64(c, 28) ^ rotr64(c, 34) ^ rotr64(c, 39)) + ((c & (d | e)) | (d & e));
		w15 = w15 + (rotr64(w13, 19) ^ rotr64(w13, 61) ^ (w13 >> 6)) + w8 + (rotr64(w0, 1) ^ rotr64(w0, 8) ^ (w0 >> 7));
		t = a + (rotr64(f, 14) ^ rotr64(f, 18) ^ rotr64(f, 41)) + (h ^ (f & (g ^ h))) + 0x142929670a0e6e70 + w15;
		e = e + t;
		a = t + (rotr64(b, 28) ^ rotr64(b, 34) ^ rotr64(b, 39)) + ((b & (c | d)) | (c & d));
		w0 = w0 + (rotr64(w14, 19) ^ rotr64(w14, 61) ^ (w14 >> 6)) + w9 + (rotr64(w1, 1) ^ rotr64(w1, 8) ^ (w1 >> 7));
		t = h + (rotr64(e, 14) ^ rotr64(e, 18) ^ rotr64(e, 41)) + (g ^ (e & (f ^ g))) + 0x27b70a8546d22ffc + w0;
		d = d + t;
		h = t + (rotr64(a, 28) ^ rotr64(a, 34) ^ rotr64(a, 39)) + ((a & (b | c)) | (b & c));
		w1 = w1 + (rotr64(w15, 19) ^ rotr64(w15, 61) ^ (w15 >> 6)) + w10 + (rotr64(w2, 1) ^ rotr64(w2, 8) ^ (w2 >> 7));
		t = g + (rotr64(d, 14) ^ rotr64(d, 18) ^ rotr64(d, 41)) + (f ^ (d & (e ^ f))) + 0x2e1b21385c26c926 + w1;
		c = c + t;
		g = t + (rotr64(h, 28) ^ rotr64(h, 34) ^ rotr64(h, 39)) + ((h & (a | b)) | (a & b));
		w2 = w2 + (rotr64(w0, 19) ^ rotr64(w0, 61) ^ (w0 >> 6)) + w11 + (rotr64(w3, 1) ^ rotr64(w3, 8) ^ (w3 >> 7));
		t = f + (rotr64(c, 14) ^ rotr64(c, 18) ^ rotr64(c, 41)) + (e ^ (c & (d ^ e))) + 0x4d2c6dfc5ac42aed + w2;
		b = b + t;
		f = t + (rotr64(g, 28) ^ rotr64(g, 34) ^ rotr64(g, 39)) + ((g & (h | a)) | (h & a));
		w3 = w3 + (rotr64(w1, 19) ^ rotr64(w1, 61) ^ (w1 >> 6)) + w12 + (rotr64(w4, 1) ^ rotr64(w4, 8) ^ (w4 >> 7));
		t = e + (rotr64(b, 14) ^ rotr64(b, 18) ^ rotr64(b, 41)) + (d ^ (b & (c ^ d))) + 0x53380d139d95b3df + w3;
		a = a + t;
		e = t + (rotr64(f, 28) ^ rotr64(f, 34) ^ rotr64(f, 39)) + ((f & (g | h)) | (g & h));
		w4 = w4 + (rotr64(w2, 19) ^ rotr64(w2, 61) ^ (w2 >> 6)) + w13 + (rotr64(w5, 1) ^ rotr64(w5, 8) ^ (w5 >> 7));
		t = d + (rotr64(a, 14) ^ rotr64(a, 18) ^ rotr64(a, 41)) + (c ^ (a & (b ^ c))) + 0x650a73548baf63de + w4;
		h = h + t;
		d = t + (rotr64(e, 28) ^ rotr64(e, 34) ^ rotr64(e, 39)) + ((e & (f | g)) | (f & g));
		w5 = w5 + (rotr64(w3, 19) ^ rotr64(w3, 61) ^ (w3 >> 6)) + w14 + (rotr64(w6, 1) ^ rotr64(w6, 8) ^ (w6 >> 7));
		t = c + (rotr64(h, 14) ^ rotr64(h, 18) ^ rotr64(h, 41)) + (b ^ (h & (a ^ b))) + 0x766a0abb3c77b2a8 + w5;
		g = g + t;
		c = t + (rotr64(d, 28) ^ rotr64(d, 34) ^ rotr64(d, 39)) + ((d & (e | f)) | (e & f));
		w6 = w6 + (rotr64(w4, 19) ^ rotr64(w4, 61) ^ (w4 >> 6)) + w15 + (rotr64(w7, 1) ^ rotr64(w7, 8) ^ (w7 >> 7));
		t = b + (rotr64(g, 14) ^ rotr64(g, 18) ^ rotr64(g, 41)) + (a ^ (g & (h ^ a))) + 0x81c2c92e47edaee6 + w6;
		f = f + t;
		b = t + (rotr64(c, 28) ^ rotr64(c, 34) ^ rotr64(c, 39)) + ((c & (d | e)) | (d & e));
		w7 = w7 + (rotr64(w5, 19) ^ rotr64(w5, 61) ^ (w5 >> 6)) + w0 + (rotr64(w8, 1) ^ rotr64(w8, 8) ^ (w8 >> 7));
		t = a + (rotr64(f, 14) ^ rotr64(f, 18) ^ rotr64(f, 41)) + (h ^ (f & (g ^ h))) + 0x92722c851482353b + w7;
		e = e + t;
		a = t + (rotr64(b, 28) ^ rotr64(b, 34) ^ rotr64(b, 39)) + ((b & (c | d)) | (c & d));
		w8 = w8 + (rotr64(w6, 19) ^ rotr64(w6, 61) ^ (w6 >> 6)) + w1 + (rotr64(w9, 1) ^ rotr64(w9, 8) ^ (w9 >> 7));
		t = h + (rotr64(e, 14) ^ rotr64(e, 18) ^ rotr64(e, 41)) + (g ^ (e & (f ^ g))) + 0xa2bfe8a14cf10364 + w8;
		d = d + t;
		h = t + (rotr64(a, 28) ^ rotr64(a, 34) ^ rotr64(a, 39)) + ((a & (b | c)) | (b & c));
		w9 = w9 + (rotr64(w7, 19) ^ rotr64(w7, 61) ^ (w7 >> 6)) + w2 + (rotr64(w10, 1) ^ rotr64(w10, 8) ^ (w10 >> 7));
		t = g + (rotr64(d, 14) ^ rotr64(d, 18) ^ rotr64(d, 41)) + (f ^ (d & (e ^ f))) + 0xa81a664bbc423001 + w9;
		c = c + t;
		g = t + (rotr64(h, 28) ^ rotr64(h, 34) ^ rotr64(h, 39)) + ((h & (a | b)) | (a & b));
		w10 = w10 + (rotr64(w8, 19) ^ rotr64(w8, 61) ^ (w8 >> 6)) + w3 + (rotr64(w11, 1) ^ rotr64(w11, 8) ^ (w11 >> 7));
		t = f + (rotr64(c, 14) ^ rotr64(c, 18) ^ rotr64(c, 41)) + (e ^ (c & (d ^ e))) + 0xc24b8b70d0f89791 + w10;
		b = b + t;
		f = t + (rotr64(g, 28) ^ rotr64(g, 34) ^ rotr64(g, 39)) + ((g & (h | a)) | (h & a));
		w11 = w11 + (rotr64(w9, 19) ^ rotr64(w9, 61) ^ (w9 >> 6)) + w4 + (rotr64(w12, 1) ^ rotr64(w12, 8) ^ (w12 >> 7));
		t = e + (rotr64(b, 14) ^ rotr64(b, 18) ^ rotr64(b, 41)) + (d ^ (b & (c ^ d))) + 0xc76c51a30654be30 + w11;
		a = a + t;
		e = t + (rotr64(f, 28) ^ rotr64(f, 34) ^ rotr64(f, 39)) + ((f & (g | h)) | (g & h));
		w12 = w12 + (rotr64(w10, 19) ^ rotr64(w10, 61) ^ (w10 >> 6)) + w5 + (rotr64(w13, 1) ^ rotr64(w13, 8) ^ (w13 >> 7));
		t = d + (rotr64(a, 14) ^ rotr64(a, 18) ^ rotr64(a, 41)) + (c ^ (a & (b ^ c))) + 0xd192e819d6ef5218 + w12;
		h = h + t;
		d = t + (rotr64(e, 28) ^ rotr64(e, 34) ^ rotr64(e, 39)) + ((e & (f | g)) | (f & g));
		w13 = w13 + (rotr64(w11, 19) ^ rotr64(w11, 61) ^ (w11 >> 6)) + w6 + (rotr64(w14, 1) ^ rotr64(w14, 8) ^ (w14 >> 7));
		t = c + (rotr64(h, 14) ^ rotr64(h, 18) ^ rotr64(h, 41)) + (b ^ (h & (a ^ b))) + 0xd69906245565a910 + w13;
		g = g + t;
		c = t + (rotr64(d, 28) ^ rotr64(d, 34) ^ rotr64(d, 39)) + ((d & (e | f)) | (e & f));
		w14 = w14 + (rotr64(w12, 19) ^ rotr64(w12, 61) ^ (w12 >> 6)) + w7 + (rotr64(w15, 1) ^ rotr64(w15, 8) ^ (w15 >> 7));
		t = b + (rotr64(g, 14) ^ rotr64(g, 18) ^ rotr64(g, 41)) + (a ^ (g & (h ^ a))) + 0xf40e35855771202a + w14;
		f = f + t;
		b = t + (rotr64(c, 28) ^ rotr64(c, 34) ^ rotr64(c, 39)) + ((c & (d | e)) | (d & e));
		w15 = w15 + (rotr64(w13, 19) ^ rotr64(w13, 61) ^ (w13 >> 6)) + w8 + (rotr64(w0, 1) ^ rotr64(w0, 8) ^ (w0 >> 7));
		t = a + (rotr64(f, 14) ^ rotr64(f, 18) ^ rotr64(f, 41)) + (h ^ (f & (g ^ h))) + 0x106aa07032bbd1b8 + w15;
		e = e + t;
		a = t + (rotr64(b, 28) ^ rotr64(b, 34) ^ rotr64(b, 39)) + ((b & (c | d)) | (c & d));
		w0 = w0 + (rotr64(w14, 19) ^ rotr64(w14, 61) ^ (w14 >> 6)) + w9 + (rotr64(w1, 1) ^ rotr64(w1, 8) ^ (w1 >> 7));
		t = h + (rotr64(e, 14) ^ rotr64(e, 18) ^ rotr64(e, 41)) + (g ^ (e & (f ^ g))) + 0x19a4c116b8d2d0c8 + w0;
		d = d + t;
		h = t + (rotr64(a, 28) ^ rotr64(a, 34) ^ rotr64(a, 39)) + ((a & (b | c)) | (b & c));
		w1 = w1 + (rotr64(w15, 19) ^ rotr64(w15, 61) ^ (w15 >> 6)) + w10 + (rotr64(w2, 1) ^ rotr64(w2, 8) ^ (w2 >> 7));
		t = g + (rotr64(d, 14) ^ rotr64(d, 18) ^ rotr64(d, 41)) + (f ^ (d & (e ^ f))) + 0x1e376c085141ab53 + w1;
		c = c + t;
		g = t + (rotr64(h, 28) ^ rotr64(h, 34) ^ rotr64(h, 39)) + ((h & (a | b)) | (a & b));
		w2 = w2 + (rotr64(w0, 19) ^ rotr64(w0, 61) ^ (w0 >> 6)) + w11 + (rotr64(w3, 1) ^ rotr64(w3, 8) ^ (w3 >> 7));
		t = f + (rotr64(c, 14) ^ rotr64(c, 18) ^ rotr64(c, 41)) + (e ^ (c & (d ^ e))) + 0x2748774cdf8eeb99 + w2;
		b = b + t;
		f = t + (rotr64(g, 28) ^ rotr64(g, 34) ^ rotr64(g, 39)) + ((g & (h | a)) | (h & a));
		w3 = w3 + (rotr64(w1, 19) ^ rotr64(w1, 61) ^ (w1 >> 6)) + w12 + (rotr64(w4, 1) ^ rotr64(w4, 8) ^ (w4 >> 7));
		t = e + (rotr64(b, 14) ^ rotr64(b, 18) ^ rotr64(b, 41)) + (d ^ (b & (c ^ d))) + 0x34b0bcb5e19b48a8 + w3;
		a = a + t;
		e = t + (rotr64(f, 28) ^ rotr64(f, 34) ^ rotr64(f, 39)) + ((f & (g | h)) | (g & h));
		w4 = w4 + (rotr64(w2, 19) ^ rotr64(w2, 61) ^ (w2 >> 6)) + w13 + (rotr64(w5, 1) ^ rotr64(w5, 8) ^ (w5 >> 7));
		t = d + (rotr64(a, 14) ^ rotr64(a, 18) ^ rotr64(a, 41)) + (c ^ (a & (b ^ c))) + 0x391c0cb3c5c95a63 + w4;
		h = h + t;
		d = t + (rotr64(e, 28) ^ rotr64(e, 34) ^ rotr64(e, 39)) + ((e & (f | g)) | (f & g));
		w5 = w5 + (rotr64(w3, 19) ^ rotr64(w3, 61) ^ (w3 >> 6)) + w14 + (rotr64(w6, 1) ^ rotr64(w6, 8) ^ (w6 >> 7));
		t = c + (rotr64(h, 14) ^ rotr64(h, 18) ^ rotr64(h, 41)) + (b ^ (h & (a ^ b))) + 0x4ed8aa4ae3418acb + w5;
		g = g + t;
		c = t + (rotr64(d, 28) ^ rotr64(d, 34) ^ rotr64(d, 39)) + ((d & (e | f)) | (e & f));
		w6 = w6 + (rotr64(w4, 19) ^ rotr64(w4, 61) ^ (w4 >> 6)) + w15 + (rotr64(w7, 1) ^ rotr64(w7, 8) ^ (w7 >> 7));
		t = b + (rotr64(g, 14) ^ rotr64(g, 18) ^ rotr64(g, 41)) + (a ^ (g & (h ^ a))) + 0x5b9cca4f7763e373 + w6;
		f = f + t;
		b = t + (rotr64(c, 28) ^ rotr64(c, 34) ^ rotr64(c, 39)) + ((c & (d | e)) | (d & e));
		w7 = w7 + (rotr64(w5, 19) ^ rotr64(w5, 61) ^ (w5 >> 6)) + w0 + (rotr64(w8, 1) ^ rotr64(w8, 8) ^ (w8 >> 7));
		t = a + (rotr64(f, 14) ^ rotr64(f, 18) ^ rotr64(f, 41)) + (h ^ (f & (g ^ h))) + 0x682e6ff3d6b2b8a3 + w7;
		e = e + t;
		a = t + (rotr64(b, 28) ^ rotr64(b, 34) ^ rotr64(b, 39)) + ((b & (c | d)) | (c & d));
		w8 = w8 + (rotr64(w6, 19) ^ rotr64(w6, 61) ^ (w6 >> 6)) + w1 + (rotr64(w9, 1) ^ rotr64(w9, 8) ^ (w9 >> 7));
		t = h + (rotr64(e, 14) ^ rotr64(e, 18) ^ rotr64(e, 41)) + (g ^ (e & (f ^ g))) + 0x748f82ee5defb2fc + w8;
		d = d + t;
		h = t + (rotr64(a, 28) ^ rotr64(a, 34) ^ rotr64(a, 39)) + ((a & (b | c)) | (b & c));
		w9 = w9 + (rotr64(w7, 19) ^ rotr64(w7, 61) ^ (w7 >> 6)) + w2 + (rotr64(w10, 1) ^ rotr64(w10, 8) ^ (w10 >> 7));
		t = g + (rotr64(d, 14) ^ rotr64(d, 18) ^ rotr64(d, 41)) + (f ^ (d & (e ^ f))) + 0x78a5636f43172f60 + w9;
		c = c + t;
		g = t + (rotr64(h, 28) ^ rotr64(h, 34) ^ rotr64(h, 39)) + ((h & (a | b)) | (a & b));
		w10 = w10 + (rotr64(w8, 19) ^ rotr64(w8, 61) ^ (w8 >> 6)) + w3 + (rotr64(w11, 1) ^ rotr64(w11, 8) ^ (w11 >> 7));
		t = f + (rotr64(c, 14) ^ rotr64(c, 18) ^ rotr64(c, 41)) + (e ^ (c & (d ^ e))) + 0x84c87814a1f0ab72 + w10;
		b = b + t;
		f = t + (rotr64(g, 28) ^ rotr64(g, 34) ^ rotr64(g, 39)) + ((g & (h | a)) | (h & a));
		w11 = w11 + (rotr64(w9, 19) ^ rotr64(w9, 61) ^ (w9 >> 6)) + w4 + (rotr64(w12, 1) ^ rotr64(w12, 8) ^ (w12 >> 7));
		t = e + (rotr64(b, 14) ^ rotr64(b, 18) ^ rotr64(b, 41)) + (d ^ (b & (c ^ d))) + 0x8cc702081a6439ec + w11;
		a = a + t;
		e = t + (rotr64(f, 28) ^ rotr64(f, 34) ^ rotr64(f, 39)) + ((f & (g | h)) | (g & h));
		w12 = w12 + (rotr64(w10, 19) ^ rotr64(w10, 61) ^ (w10 >> 6)) + w5 + (rotr64(w13, 1) ^ rotr64(w13, 8) ^ (w13 >> 7));
		t = d + (rotr64(a, 14) ^ rotr64(a, 18) ^ rotr64(a, 41)) + (c ^ (a & (b ^ c))) + 0x90befffa23631e28 + w12;
		h = h + t;
		d = t + (rotr64(e, 28) ^ rotr64(e, 34) ^ rotr64(e, 39)) + ((e & (f | g)) | (f & g));
		w13 = w13 + (rotr64(w11, 19) ^ rotr64(w11, 61) ^ (w11 >> 6)) + w6 + (rotr64(w14, 1) ^ rotr64(w14, 8) ^ (w14 >> 7));
		t = c + (rotr64(h, 14) ^ rotr64(h, 18) ^ rotr64(h, 41)) + (b ^ (h & (a ^ b))) + 0xa4506cebde82bde9 + w13;
		g = g + t;
		c = t + (rotr64(d, 28) ^ rotr64(d, 34) ^ rotr64(d, 39)) + ((d & (e | f)) | (e & f));
		w14 = w14 + (rotr64(w12, 19) ^ rotr64(w12, 61) ^ (w12 >> 6)) + w7 + (rotr64(w15, 1) ^ rotr64(w15, 8) ^ (w15 >> 7));
		t = b + (rotr64(g, 14) ^ rotr64(g, 18) ^ rotr64(g, 41)) + (a ^ (g & (h ^ a))) + 0xbef9a3f7b2c67915 + w14;
		f = f + t;
		b = t + (rotr64(c, 28) ^ rotr64(c, 34) ^ rotr64(c, 39)) + ((c & (d | e)) | (d & e));
		w15 = w15 + (rotr64(w13, 19) ^ rotr64(w13, 61) ^ (w13 >> 6)) + w8 + (rotr64(w0, 1) ^ rotr64(w0, 8) ^ (w0 >> 7));
		t = a + (rotr64(f, 14) ^ rotr64(f, 18) ^ rotr64(f, 41)) + (h ^ (f & (g ^ h))) + 0xc67178f2e372532b + w15;
		e = e + t;
		a = t + (rotr64(b, 28) ^ rotr64(b, 34) ^ rotr64(b, 39)) + ((b & (c | d)) | (c & d));
		w0 = w0 + (rotr64(w14, 19) ^ rotr64(w14, 61) ^ (w14 >> 6)) + w9 + (rotr64(w1, 1) ^ rotr64(w1, 8) ^ (w1 >> 7));
		t = h + (rotr64(e, 14) ^ rotr64(e, 18) ^ rotr64(e, 41)) + (g ^ (e & (f ^ g))) + 0xca273eceea26619c + w0;
		d = d + t;
		h = t + (rotr64(a, 28) ^ rotr64(a, 34) ^ rotr64(a, 39)) + ((a & (b | c)) | (b & c));
		w1 = w1 + (rotr64(w15, 19) ^ rotr64(w15, 61) ^ (w15 >> 6)) + w10 + (rotr64(w2, 1) ^ rotr64(w2, 8) ^ (w2 >> 7));
		t = g + (rotr64(d, 14) ^ rotr64(d, 18) ^ rotr64(d, 41)) + (f ^ (d & (e ^ f))) + 0xd186b8c721c0c207 + w1;
		c = c + t;
		g = t + (rotr64(h, 28) ^ rotr64(h, 34) ^ rotr64(h, 39)) + ((h & (a | b)) | (a & b));
		w2 = w2 + (rotr64(w0, 19) ^ rotr64(w0, 61) ^ (w0 >> 6)) + w11 + (rotr64(w3, 1) ^ rotr64(w3, 8) ^ (w3 >> 7));
		t = f + (rotr64(c, 14) ^ rotr64(c, 18) ^ rotr64(c, 41)) + (e ^ (c & (d ^ e))) + 0xeada7dd6cde0eb1e + w2;
		b = b + t;
		f = t + (rotr64(g, 28) ^ rotr64(g, 34) ^ rotr64(g, 39)) + ((g & (h | a)) | (h & a));
		w3 = w3 + (rotr64(w1, 19) ^ rotr64(w1, 61) ^ (w1 >> 6)) + w12 + (rotr64(w4, 1) ^ rotr64(w4, 8) ^ (w4 >> 7));
		t = e + (rotr64(b, 14) ^ rotr64(b, 18) ^ rotr64(b, 41)) + (d ^ (b & (c ^ d))) + 0xf57d4f7fee6ed178 + w3;
		a = a + t;
		e = t + (rotr64(f, 28) ^ rotr64(f, 34) ^ rotr64(f, 39)) + ((f & (g | h)) | (g & h));
		w4 = w4 + (rotr64(w2, 19) ^ rotr64(w2, 61) ^ (w2 >> 6)) + w13 + (rotr64(w5, 1) ^ rotr64(w5, 8) ^ (w5 >> 7));
		t = d + (rotr64(a, 14) ^ rotr64(a, 18) ^ rotr64(a, 41)) + (c ^ (a & (b ^ c))) + 0x06f067aa72176fba + w4;
		h = h + t;
		d = t + (rotr64(e, 28) ^ rotr64(e, 34) ^ rotr64(e, 39)) + ((e & (f | g)) | (f & g));
		w5 = w5 + (rotr64(w3, 19) ^ rotr64(w3, 61) ^ (w3 >> 6)) + w14 + (rotr64(w6, 1) ^ rotr64(w6, 8) ^ (w6 >> 7));
		t = c + (rotr64(h, 14) ^ rotr64(h, 18) ^ rotr64(h, 41)) + (b ^ (h & (a ^ b))) + 0x0a637dc5a2c898a6 + w5;
		g = g + t;
		c = t + (rotr64(d, 28) ^ rotr64(d, 34) ^ rotr64(d, 39)) + ((d & (e | f)) | (e & f));
		w6 = w6 + (rotr64(w4, 19) ^ rotr64(w4, 61) ^ (w4 >> 6)) + w15 + (rotr64(w7, 1) ^ rotr64(w7, 8) ^ (w7 >> 7));
		t = b + (rotr64(g, 14) ^ rotr64(g, 18) ^ rotr64(g, 41)) + (a ^ (g & (h ^ a))) + 0x113f9804bef90dae + w6;
		f = f + t;
		b = t + (rotr64(c, 28) ^ rotr64(c, 34) ^ rotr64(c, 39)) + ((c & (d | e)) | (d & e));
		w7 = w7 + (rotr64(w5, 19) ^ rotr64(w5, 61) ^ (w5 >> 6)) + w0 + (rotr64(w8, 1) ^ rotr64(w8, 8) ^ (w8 >> 7));
		t = a + (rotr64(f, 14) ^ rotr64(f, 18) ^ rotr64(f, 41)) + (h ^ (f & (g ^ h))) + 0x1b710b35131c471b + w7;
		e = e + t;
		a = t + (rotr64(b, 28) ^ rotr64(b, 34) ^ rotr64(b, 39)) + ((b & (c | d)) | (c & d));
		w8 = w8 + (rotr64(w6, 19) ^ rotr64(w6, 61) ^ (w6 >> 6)) + w1 + (rotr64(w9, 1) ^ rotr64(w9, 8) ^ (w9 >> 7));
		t = h + (rotr64(e, 14) ^ rotr64(e, 18) ^ rotr64(e, 41)) + (g ^ (e & (f ^ g))) + 0x28db77f523047d84 + w8;
		d = d + t;
		h = t + (rotr64(a, 28) ^ rotr64(a, 34) ^ rotr64(a, 39)) + ((a & (b | c)) | (b & c));
		w9 = w9 + (rotr64(w7, 19) ^ rotr64(w7, 61) ^ (w7 >> 6)) + w2 + (rotr64(w10, 1) ^ rotr64(w10, 8) ^ (w10 >> 7));
		t = g + (rotr64(d, 14) ^ rotr64(d, 18) ^ rotr64(d, 41)) + (f ^ (d & (e ^ f))) + 0x32caab7b40c72493 + w9;
		c = c + t;
		g = t + (rotr64(h, 28) ^ rotr64(h, 34) ^ rotr64(h, 39)) + ((h & (a | b)) | (a & b));
		w10 = w10 + (rotr64(w8, 19) ^ rotr64(w8, 61) ^ (w8 >> 6)) + w3 + (rotr64(w11, 1) ^ rotr64(w11, 8) ^ (w11 >> 7));
		t = f + (rotr64(c, 14) ^ rotr64(c, 18) ^ rotr64(c, 41)) + (e ^ (c & (d ^ e))) + 0x3c9ebe0a15c9bebc + w10;
		b = b + t;
		f = t + (rotr64(g, 28) ^ rotr64(g, 34) ^ rotr64(g, 39)) + ((g & (h | a)) | (h & a));
		w11 = w11 + (rotr64(w9, 19) ^ rotr64(w9, 61) ^ (w9 >> 6)) + w4 + (rotr64(w12, 1) ^ rotr64(w12, 8) ^ (w12 >> 7));
		t = e + (rotr64(b, 14) ^ rotr64(b, 18) ^ rotr64(b, 41)) + (d ^ (b & (c ^ d))) + 0x431d67c49c100d4c + w11;
		a = a + t;
		e = t + (rotr64(f, 28) ^ rotr64(f, 34) ^ rotr64(f, 39)) + ((f & (g | h)) | (g & h));
		w12 = w12 + (rotr64(w10, 19) ^ rotr64(w10, 61) ^ (w10 >> 6)) + w5 + (rotr64(w13, 1) ^ rotr64(w13, 8) ^ (w13 >> 7));
		t = d + (rotr64(a, 14) ^ rotr64(a, 18) ^ rotr64(a, 41)) + (c ^ (a & (b ^ c))) + 0x4cc5d4becb3e42b6 + w12;
		h = h + t;
		d = t + (rotr64(e, 28) ^ rotr64(e, 34) ^ rotr64(e, 39)) + ((e & (f | g)) | (f & g));
		w13 = w13 + (rotr64(w11, 19) ^ rotr64(w11, 61) ^ (w11 >> 6)) + w6 + (rotr64(w14, 1) ^ rotr64(w14, 8) ^ (w14 >> 7));
		t = c + (rotr64(h, 14) ^ rotr64(h, 18) ^ rotr64(h, 41)) + (b ^ (h & (a ^ b))) + 0x597f299cfc657e2a + w13;
		g = g + t;
		c = t + (rotr64(d, 28) ^ rotr64(d, 34) ^ rotr64(d, 39)) + ((d & (e | f)) | (e & f));
		w14 = w14 + (rotr64(w12, 19) ^ rotr64(w12, 61) ^ (w12 >> 6)) + w7 + (rotr64(w15, 1) ^ rotr64(w15, 8) ^ (w15 >> 7));
		t = b + (rotr64(g, 14) ^ rotr64(g, 18) ^ rotr64(g, 41)) + (a ^ (g & (h ^ a))) + 0x5fcb6fab3ad6faec + w14;
		f = f + t;
		b = t + (rotr64(c, 28) ^ rotr64(c, 34) ^ rotr64(c, 39)) + ((c & (d | e)) | (d & e));
		w15 = w15 + (rotr64(w13, 19) ^ rotr64(w13, 61) ^ (w13 >> 6)) + w8 + (rotr64(w0, 1) ^ rotr64(w0, 8) ^ (w0 >> 7));
		t = a + (rotr64(f, 14) ^ rotr64(f, 18) ^ rotr64(f, 41)) + (h ^ (f & (g ^ h))) + 0x6c44198c4a475817 + w15;
		e = e + t;
		a = t + (rotr64(b, 28) ^ rotr64(b, 34) ^ rotr64(b, 39)) + ((b & (c | d)) | (c & d));
		const sa = (((state[0] as uint64) << 32) | (state[1] as uint64)) + a;
		state[0] = (sa >> 32) as uint32;
		state[1] = (sa & 0xffffffff) as uint32;
		const sb = (((state[2] as uint64) << 32) | (state[3] as uint64)) + b;
		state[2] = (sb >> 32) as uint32;
		state[3] = (sb & 0xffffffff) as uint32;
		const sc = (((state[4] as uint64) << 32) | (state[5] as uint64)) + c;
		state[4] = (sc >> 32) as uint32;
		state[5] = (sc & 0xffffffff) as uint32;
		const sd = (((state[6] as uint64) << 32) | (state[7] as uint64)) + d;
		state[6] = (sd >> 32) as uint32;
		state[7] = (sd & 0xffffffff) as uint32;
		const se = (((state[8] as uint64) << 32) | (state[9] as uint64)) + e;
		state[8] = (se >> 32) as uint32;
		state[9] = (se & 0xffffffff) as uint32;
		const sf = (((state[10] as uint64) << 32) | (state[11] as uint64)) + f;
		state[10] = (sf >> 32) as uint32;
		state[11] = (sf & 0xffffffff) as uint32;
		const sg = (((state[12] as uint64) << 32) | (state[13] as uint64)) + g;
		state[12] = (sg >> 32) as uint32;
		state[13] = (sg & 0xffffffff) as uint32;
		const sh = (((state[14] as uint64) << 32) | (state[15] as uint64)) + h;
		state[14] = (sh >> 32) as uint32;
		state[15] = (sh & 0xffffffff) as uint32;
	}
}

when (js) {
	function compress256Block(h: HashState, data: HashBytes, off: int32): void {
		if (off < 0 || off + 64 > data.length) unreachable("sha256: a block outside the input");
		for (let i = 0; i < 16; i++) {
			const at = 4 * i;
			h.schedule[i] = ((data[off + at] as uint32) << 24) | ((data[off + at + 1] as uint32) << 16) | ((data[off + at + 2] as uint32) << 8) | (data[off + at + 3] as uint32);
		}
		let a = h.state[0];
		let b = h.state[1];
		let c = h.state[2];
		let d = h.state[3];
		let e = h.state[4];
		let f = h.state[5];
		let g = h.state[6];
		let hh = h.state[7];
		for (let i = 0; i < 64; i++) {
			if (i >= 16) {
				const w15 = h.schedule[(i + 1) & 15];
				const w2 = h.schedule[(i + 14) & 15];
				const s0 = rotr(w15, 7) ^ rotr(w15, 18) ^ (w15 >> 3);
				const s1 = rotr(w2, 17) ^ rotr(w2, 19) ^ (w2 >> 10);
				h.schedule[i & 15] = s1 + h.schedule[(i + 9) & 15] + s0 + h.schedule[i & 15];
			}
			const sigma1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
			const t1 = hh + sigma1 + ((e & f) ^ (~e & g)) + k256[i] + h.schedule[i & 15];
			const sigma0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
			const t2 = sigma0 + ((a & b) ^ (a & c) ^ (b & c));
			hh = g;
			g = f;
			f = e;
			e = d + t1;
			d = c;
			c = b;
			b = a;
			a = t1 + t2;
		}
		h.state[0] = h.state[0] + a;
		h.state[1] = h.state[1] + b;
		h.state[2] = h.state[2] + c;
		h.state[3] = h.state[3] + d;
		h.state[4] = h.state[4] + e;
		h.state[5] = h.state[5] + f;
		h.state[6] = h.state[6] + g;
		h.state[7] = h.state[7] + hh;
	}

	function compress256Wide(h: HashState, data: HashBytes, off: int32): void {
		if (off < 0 || off + 64 > data.length) unreachable("sha256: a block outside the input");
		let w0: uint32 = ((data[off + 0] as uint32) << 24) | ((data[off + 1] as uint32) << 16) | ((data[off + 2] as uint32) << 8) | (data[off + 3] as uint32);
		let w1: uint32 = ((data[off + 4] as uint32) << 24) | ((data[off + 5] as uint32) << 16) | ((data[off + 6] as uint32) << 8) | (data[off + 7] as uint32);
		let w2: uint32 = ((data[off + 8] as uint32) << 24) | ((data[off + 9] as uint32) << 16) | ((data[off + 10] as uint32) << 8) | (data[off + 11] as uint32);
		let w3: uint32 = ((data[off + 12] as uint32) << 24) | ((data[off + 13] as uint32) << 16) | ((data[off + 14] as uint32) << 8) | (data[off + 15] as uint32);
		let w4: uint32 = ((data[off + 16] as uint32) << 24) | ((data[off + 17] as uint32) << 16) | ((data[off + 18] as uint32) << 8) | (data[off + 19] as uint32);
		let w5: uint32 = ((data[off + 20] as uint32) << 24) | ((data[off + 21] as uint32) << 16) | ((data[off + 22] as uint32) << 8) | (data[off + 23] as uint32);
		let w6: uint32 = ((data[off + 24] as uint32) << 24) | ((data[off + 25] as uint32) << 16) | ((data[off + 26] as uint32) << 8) | (data[off + 27] as uint32);
		let w7: uint32 = ((data[off + 28] as uint32) << 24) | ((data[off + 29] as uint32) << 16) | ((data[off + 30] as uint32) << 8) | (data[off + 31] as uint32);
		let w8: uint32 = ((data[off + 32] as uint32) << 24) | ((data[off + 33] as uint32) << 16) | ((data[off + 34] as uint32) << 8) | (data[off + 35] as uint32);
		let w9: uint32 = ((data[off + 36] as uint32) << 24) | ((data[off + 37] as uint32) << 16) | ((data[off + 38] as uint32) << 8) | (data[off + 39] as uint32);
		let w10: uint32 = ((data[off + 40] as uint32) << 24) | ((data[off + 41] as uint32) << 16) | ((data[off + 42] as uint32) << 8) | (data[off + 43] as uint32);
		let w11: uint32 = ((data[off + 44] as uint32) << 24) | ((data[off + 45] as uint32) << 16) | ((data[off + 46] as uint32) << 8) | (data[off + 47] as uint32);
		let w12: uint32 = ((data[off + 48] as uint32) << 24) | ((data[off + 49] as uint32) << 16) | ((data[off + 50] as uint32) << 8) | (data[off + 51] as uint32);
		let w13: uint32 = ((data[off + 52] as uint32) << 24) | ((data[off + 53] as uint32) << 16) | ((data[off + 54] as uint32) << 8) | (data[off + 55] as uint32);
		let w14: uint32 = ((data[off + 56] as uint32) << 24) | ((data[off + 57] as uint32) << 16) | ((data[off + 58] as uint32) << 8) | (data[off + 59] as uint32);
		let w15: uint32 = ((data[off + 60] as uint32) << 24) | ((data[off + 61] as uint32) << 16) | ((data[off + 62] as uint32) << 8) | (data[off + 63] as uint32);
		let a: uint32 = h.state[0];
		let b: uint32 = h.state[1];
		let c: uint32 = h.state[2];
		let d: uint32 = h.state[3];
		let e: uint32 = h.state[4];
		let f: uint32 = h.state[5];
		let g: uint32 = h.state[6];
		let hh: uint32 = h.state[7];
		let t: uint32 = 0;
		for (let r = 0; r < 64; r += 16) {
			if (r > 0) {
				w0 = w0 + (((w14 >> 17) | (w14 << 15)) ^ ((w14 >> 19) | (w14 << 13)) ^ (w14 >> 10)) + w9 + (((w1 >> 7) | (w1 << 25)) ^ ((w1 >> 18) | (w1 << 14)) ^ (w1 >> 3));
				w1 = w1 + (((w15 >> 17) | (w15 << 15)) ^ ((w15 >> 19) | (w15 << 13)) ^ (w15 >> 10)) + w10 + (((w2 >> 7) | (w2 << 25)) ^ ((w2 >> 18) | (w2 << 14)) ^ (w2 >> 3));
				w2 = w2 + (((w0 >> 17) | (w0 << 15)) ^ ((w0 >> 19) | (w0 << 13)) ^ (w0 >> 10)) + w11 + (((w3 >> 7) | (w3 << 25)) ^ ((w3 >> 18) | (w3 << 14)) ^ (w3 >> 3));
				w3 = w3 + (((w1 >> 17) | (w1 << 15)) ^ ((w1 >> 19) | (w1 << 13)) ^ (w1 >> 10)) + w12 + (((w4 >> 7) | (w4 << 25)) ^ ((w4 >> 18) | (w4 << 14)) ^ (w4 >> 3));
				w4 = w4 + (((w2 >> 17) | (w2 << 15)) ^ ((w2 >> 19) | (w2 << 13)) ^ (w2 >> 10)) + w13 + (((w5 >> 7) | (w5 << 25)) ^ ((w5 >> 18) | (w5 << 14)) ^ (w5 >> 3));
				w5 = w5 + (((w3 >> 17) | (w3 << 15)) ^ ((w3 >> 19) | (w3 << 13)) ^ (w3 >> 10)) + w14 + (((w6 >> 7) | (w6 << 25)) ^ ((w6 >> 18) | (w6 << 14)) ^ (w6 >> 3));
				w6 = w6 + (((w4 >> 17) | (w4 << 15)) ^ ((w4 >> 19) | (w4 << 13)) ^ (w4 >> 10)) + w15 + (((w7 >> 7) | (w7 << 25)) ^ ((w7 >> 18) | (w7 << 14)) ^ (w7 >> 3));
				w7 = w7 + (((w5 >> 17) | (w5 << 15)) ^ ((w5 >> 19) | (w5 << 13)) ^ (w5 >> 10)) + w0 + (((w8 >> 7) | (w8 << 25)) ^ ((w8 >> 18) | (w8 << 14)) ^ (w8 >> 3));
				w8 = w8 + (((w6 >> 17) | (w6 << 15)) ^ ((w6 >> 19) | (w6 << 13)) ^ (w6 >> 10)) + w1 + (((w9 >> 7) | (w9 << 25)) ^ ((w9 >> 18) | (w9 << 14)) ^ (w9 >> 3));
				w9 = w9 + (((w7 >> 17) | (w7 << 15)) ^ ((w7 >> 19) | (w7 << 13)) ^ (w7 >> 10)) + w2 + (((w10 >> 7) | (w10 << 25)) ^ ((w10 >> 18) | (w10 << 14)) ^ (w10 >> 3));
				w10 = w10 + (((w8 >> 17) | (w8 << 15)) ^ ((w8 >> 19) | (w8 << 13)) ^ (w8 >> 10)) + w3 + (((w11 >> 7) | (w11 << 25)) ^ ((w11 >> 18) | (w11 << 14)) ^ (w11 >> 3));
				w11 = w11 + (((w9 >> 17) | (w9 << 15)) ^ ((w9 >> 19) | (w9 << 13)) ^ (w9 >> 10)) + w4 + (((w12 >> 7) | (w12 << 25)) ^ ((w12 >> 18) | (w12 << 14)) ^ (w12 >> 3));
				w12 = w12 + (((w10 >> 17) | (w10 << 15)) ^ ((w10 >> 19) | (w10 << 13)) ^ (w10 >> 10)) + w5 + (((w13 >> 7) | (w13 << 25)) ^ ((w13 >> 18) | (w13 << 14)) ^ (w13 >> 3));
				w13 = w13 + (((w11 >> 17) | (w11 << 15)) ^ ((w11 >> 19) | (w11 << 13)) ^ (w11 >> 10)) + w6 + (((w14 >> 7) | (w14 << 25)) ^ ((w14 >> 18) | (w14 << 14)) ^ (w14 >> 3));
				w14 = w14 + (((w12 >> 17) | (w12 << 15)) ^ ((w12 >> 19) | (w12 << 13)) ^ (w12 >> 10)) + w7 + (((w15 >> 7) | (w15 << 25)) ^ ((w15 >> 18) | (w15 << 14)) ^ (w15 >> 3));
				w15 = w15 + (((w13 >> 17) | (w13 << 15)) ^ ((w13 >> 19) | (w13 << 13)) ^ (w13 >> 10)) + w8 + (((w0 >> 7) | (w0 << 25)) ^ ((w0 >> 18) | (w0 << 14)) ^ (w0 >> 3));
			}
			t = hh + (((e >> 6) | (e << 26)) ^ ((e >> 11) | (e << 21)) ^ ((e >> 25) | (e << 7))) + ((e & f) ^ (~e & g)) + k256[r + 0] + w0;
			d = d + t;
			hh = t + (((a >> 2) | (a << 30)) ^ ((a >> 13) | (a << 19)) ^ ((a >> 22) | (a << 10))) + ((a & b) ^ (a & c) ^ (b & c));
			t = g + (((d >> 6) | (d << 26)) ^ ((d >> 11) | (d << 21)) ^ ((d >> 25) | (d << 7))) + ((d & e) ^ (~d & f)) + k256[r + 1] + w1;
			c = c + t;
			g = t + (((hh >> 2) | (hh << 30)) ^ ((hh >> 13) | (hh << 19)) ^ ((hh >> 22) | (hh << 10))) + ((hh & a) ^ (hh & b) ^ (a & b));
			t = f + (((c >> 6) | (c << 26)) ^ ((c >> 11) | (c << 21)) ^ ((c >> 25) | (c << 7))) + ((c & d) ^ (~c & e)) + k256[r + 2] + w2;
			b = b + t;
			f = t + (((g >> 2) | (g << 30)) ^ ((g >> 13) | (g << 19)) ^ ((g >> 22) | (g << 10))) + ((g & hh) ^ (g & a) ^ (hh & a));
			t = e + (((b >> 6) | (b << 26)) ^ ((b >> 11) | (b << 21)) ^ ((b >> 25) | (b << 7))) + ((b & c) ^ (~b & d)) + k256[r + 3] + w3;
			a = a + t;
			e = t + (((f >> 2) | (f << 30)) ^ ((f >> 13) | (f << 19)) ^ ((f >> 22) | (f << 10))) + ((f & g) ^ (f & hh) ^ (g & hh));
			t = d + (((a >> 6) | (a << 26)) ^ ((a >> 11) | (a << 21)) ^ ((a >> 25) | (a << 7))) + ((a & b) ^ (~a & c)) + k256[r + 4] + w4;
			hh = hh + t;
			d = t + (((e >> 2) | (e << 30)) ^ ((e >> 13) | (e << 19)) ^ ((e >> 22) | (e << 10))) + ((e & f) ^ (e & g) ^ (f & g));
			t = c + (((hh >> 6) | (hh << 26)) ^ ((hh >> 11) | (hh << 21)) ^ ((hh >> 25) | (hh << 7))) + ((hh & a) ^ (~hh & b)) + k256[r + 5] + w5;
			g = g + t;
			c = t + (((d >> 2) | (d << 30)) ^ ((d >> 13) | (d << 19)) ^ ((d >> 22) | (d << 10))) + ((d & e) ^ (d & f) ^ (e & f));
			t = b + (((g >> 6) | (g << 26)) ^ ((g >> 11) | (g << 21)) ^ ((g >> 25) | (g << 7))) + ((g & hh) ^ (~g & a)) + k256[r + 6] + w6;
			f = f + t;
			b = t + (((c >> 2) | (c << 30)) ^ ((c >> 13) | (c << 19)) ^ ((c >> 22) | (c << 10))) + ((c & d) ^ (c & e) ^ (d & e));
			t = a + (((f >> 6) | (f << 26)) ^ ((f >> 11) | (f << 21)) ^ ((f >> 25) | (f << 7))) + ((f & g) ^ (~f & hh)) + k256[r + 7] + w7;
			e = e + t;
			a = t + (((b >> 2) | (b << 30)) ^ ((b >> 13) | (b << 19)) ^ ((b >> 22) | (b << 10))) + ((b & c) ^ (b & d) ^ (c & d));
			t = hh + (((e >> 6) | (e << 26)) ^ ((e >> 11) | (e << 21)) ^ ((e >> 25) | (e << 7))) + ((e & f) ^ (~e & g)) + k256[r + 8] + w8;
			d = d + t;
			hh = t + (((a >> 2) | (a << 30)) ^ ((a >> 13) | (a << 19)) ^ ((a >> 22) | (a << 10))) + ((a & b) ^ (a & c) ^ (b & c));
			t = g + (((d >> 6) | (d << 26)) ^ ((d >> 11) | (d << 21)) ^ ((d >> 25) | (d << 7))) + ((d & e) ^ (~d & f)) + k256[r + 9] + w9;
			c = c + t;
			g = t + (((hh >> 2) | (hh << 30)) ^ ((hh >> 13) | (hh << 19)) ^ ((hh >> 22) | (hh << 10))) + ((hh & a) ^ (hh & b) ^ (a & b));
			t = f + (((c >> 6) | (c << 26)) ^ ((c >> 11) | (c << 21)) ^ ((c >> 25) | (c << 7))) + ((c & d) ^ (~c & e)) + k256[r + 10] + w10;
			b = b + t;
			f = t + (((g >> 2) | (g << 30)) ^ ((g >> 13) | (g << 19)) ^ ((g >> 22) | (g << 10))) + ((g & hh) ^ (g & a) ^ (hh & a));
			t = e + (((b >> 6) | (b << 26)) ^ ((b >> 11) | (b << 21)) ^ ((b >> 25) | (b << 7))) + ((b & c) ^ (~b & d)) + k256[r + 11] + w11;
			a = a + t;
			e = t + (((f >> 2) | (f << 30)) ^ ((f >> 13) | (f << 19)) ^ ((f >> 22) | (f << 10))) + ((f & g) ^ (f & hh) ^ (g & hh));
			t = d + (((a >> 6) | (a << 26)) ^ ((a >> 11) | (a << 21)) ^ ((a >> 25) | (a << 7))) + ((a & b) ^ (~a & c)) + k256[r + 12] + w12;
			hh = hh + t;
			d = t + (((e >> 2) | (e << 30)) ^ ((e >> 13) | (e << 19)) ^ ((e >> 22) | (e << 10))) + ((e & f) ^ (e & g) ^ (f & g));
			t = c + (((hh >> 6) | (hh << 26)) ^ ((hh >> 11) | (hh << 21)) ^ ((hh >> 25) | (hh << 7))) + ((hh & a) ^ (~hh & b)) + k256[r + 13] + w13;
			g = g + t;
			c = t + (((d >> 2) | (d << 30)) ^ ((d >> 13) | (d << 19)) ^ ((d >> 22) | (d << 10))) + ((d & e) ^ (d & f) ^ (e & f));
			t = b + (((g >> 6) | (g << 26)) ^ ((g >> 11) | (g << 21)) ^ ((g >> 25) | (g << 7))) + ((g & hh) ^ (~g & a)) + k256[r + 14] + w14;
			f = f + t;
			b = t + (((c >> 2) | (c << 30)) ^ ((c >> 13) | (c << 19)) ^ ((c >> 22) | (c << 10))) + ((c & d) ^ (c & e) ^ (d & e));
			t = a + (((f >> 6) | (f << 26)) ^ ((f >> 11) | (f << 21)) ^ ((f >> 25) | (f << 7))) + ((f & g) ^ (~f & hh)) + k256[r + 15] + w15;
			e = e + t;
			a = t + (((b >> 2) | (b << 30)) ^ ((b >> 13) | (b << 19)) ^ ((b >> 22) | (b << 10))) + ((b & c) ^ (b & d) ^ (c & d));
		}
		h.state[0] = h.state[0] + a;
		h.state[1] = h.state[1] + b;
		h.state[2] = h.state[2] + c;
		h.state[3] = h.state[3] + d;
		h.state[4] = h.state[4] + e;
		h.state[5] = h.state[5] + f;
		h.state[6] = h.state[6] + g;
		h.state[7] = h.state[7] + hh;
	}

	// A 64-bit word is two uint32 halves; each helper returns the high (H) or the low (L) half of one rotation,
	// by a count below 32 (S) or above 32 (B), so a call with a constant count has no branch.
	function rotrSH(hi: uint32, lo: uint32, n: uint32): uint32 {
		return (hi >> n) | (lo << (32 - n));
	}

	function rotrSL(hi: uint32, lo: uint32, n: uint32): uint32 {
		return (hi << (32 - n)) | (lo >> n);
	}

	function rotrBH(hi: uint32, lo: uint32, n: uint32): uint32 {
		return (hi << (64 - n)) | (lo >> (n - 32));
	}

	function rotrBL(hi: uint32, lo: uint32, n: uint32): uint32 {
		return (hi >> (n - 32)) | (lo << (64 - n));
	}

	function shrLow(hi: uint32, lo: uint32, n: uint32): uint32 {
		return (hi << (32 - n)) | (lo >> n);
	}

	function carry(sum: uint32, addend: uint32): uint32 {
		return sum < addend ? 1 : 0;
	}

	function compress512Block(h: HashState, data: HashBytes, off: int32): void {
		if (off < 0 || off + 128 > data.length) unreachable("sha512: a block outside the input");
		for (let i = 0; i < 16; i++) {
			const at = 8 * i;
			h.schedule[i] = ((data[off + at] as uint32) << 24) | ((data[off + at + 1] as uint32) << 16) | ((data[off + at + 2] as uint32) << 8) | (data[off + at + 3] as uint32);
			h.scheduleLow[i] = ((data[off + at + 4] as uint32) << 24) | ((data[off + at + 5] as uint32) << 16) | ((data[off + at + 6] as uint32) << 8) | (data[off + at + 7] as uint32);
		}
		let ah = h.state[0];
		let al = h.state[1];
		let bh = h.state[2];
		let bl = h.state[3];
		let ch = h.state[4];
		let cl = h.state[5];
		let dh = h.state[6];
		let dl = h.state[7];
		let eh = h.state[8];
		let el = h.state[9];
		let fh = h.state[10];
		let fl = h.state[11];
		let gh = h.state[12];
		let gl = h.state[13];
		let hh = h.state[14];
		let hl = h.state[15];
		for (let i = 0; i < 80; i++) {
			if (i >= 16) {
				const w15h = h.schedule[(i + 1) & 15];
				const w15l = h.scheduleLow[(i + 1) & 15];
				const s0h = rotrSH(w15h, w15l, 1) ^ rotrSH(w15h, w15l, 8) ^ (w15h >> 7);
				const s0l = rotrSL(w15h, w15l, 1) ^ rotrSL(w15h, w15l, 8) ^ shrLow(w15h, w15l, 7);
				const w2h = h.schedule[(i + 14) & 15];
				const w2l = h.scheduleLow[(i + 14) & 15];
				const s1h = rotrSH(w2h, w2l, 19) ^ rotrBH(w2h, w2l, 61) ^ (w2h >> 6);
				const s1l = rotrSL(w2h, w2l, 19) ^ rotrBL(w2h, w2l, 61) ^ shrLow(w2h, w2l, 6);
				let lo = s0l + s1l;
				let hi = s0h + s1h + carry(lo, s0l);
				const l7 = lo + h.scheduleLow[(i + 9) & 15];
				hi = hi + h.schedule[(i + 9) & 15] + carry(l7, lo);
				lo = l7;
				const l16 = lo + h.scheduleLow[i & 15];
				hi = hi + h.schedule[i & 15] + carry(l16, lo);
				h.schedule[i & 15] = hi;
				h.scheduleLow[i & 15] = l16;
			}
			const s1h = rotrSH(eh, el, 14) ^ rotrSH(eh, el, 18) ^ rotrBH(eh, el, 41);
			const s1l = rotrSL(eh, el, 14) ^ rotrSL(eh, el, 18) ^ rotrBL(eh, el, 41);
			const chooseh = (eh & fh) ^ (~eh & gh);
			const choosel = (el & fl) ^ (~el & gl);
			// t1 = hh + s1 + choose + k + w, accumulated one 64-bit addend at a time
			let t1l = hl + s1l;
			let t1h = hh + s1h + carry(t1l, hl);
			let next = t1l + choosel;
			t1h = t1h + chooseh + carry(next, t1l);
			t1l = next;
			next = t1l + k512[i * 2 + 1];
			t1h = t1h + k512[i * 2] + carry(next, t1l);
			t1l = next;
			next = t1l + h.scheduleLow[i & 15];
			t1h = t1h + h.schedule[i & 15] + carry(next, t1l);
			t1l = next;
			const s0h = rotrSH(ah, al, 28) ^ rotrBH(ah, al, 34) ^ rotrBH(ah, al, 39);
			const s0l = rotrSL(ah, al, 28) ^ rotrBL(ah, al, 34) ^ rotrBL(ah, al, 39);
			const majh = (ah & bh) ^ (ah & ch) ^ (bh & ch);
			const majl = (al & bl) ^ (al & cl) ^ (bl & cl);
			hh = gh;
			hl = gl;
			gh = fh;
			gl = fl;
			fh = eh;
			fl = el;
			const newEl = dl + t1l;
			eh = dh + t1h + carry(newEl, dl);
			el = newEl;
			dh = ch;
			dl = cl;
			ch = bh;
			cl = bl;
			bh = ah;
			bl = al;
			let t2l = s0l + majl;
			const t2h = s0h + majh + carry(t2l, s0l);
			const newAl = t1l + t2l;
			ah = t1h + t2h + carry(newAl, t1l);
			al = newAl;
		}
		let sum = h.state[1] + al;
		h.state[0] = h.state[0] + ah + carry(sum, al);
		h.state[1] = sum;
		sum = h.state[3] + bl;
		h.state[2] = h.state[2] + bh + carry(sum, bl);
		h.state[3] = sum;
		sum = h.state[5] + cl;
		h.state[4] = h.state[4] + ch + carry(sum, cl);
		h.state[5] = sum;
		sum = h.state[7] + dl;
		h.state[6] = h.state[6] + dh + carry(sum, dl);
		h.state[7] = sum;
		sum = h.state[9] + el;
		h.state[8] = h.state[8] + eh + carry(sum, el);
		h.state[9] = sum;
		sum = h.state[11] + fl;
		h.state[10] = h.state[10] + fh + carry(sum, fl);
		h.state[11] = sum;
		sum = h.state[13] + gl;
		h.state[12] = h.state[12] + gh + carry(sum, gl);
		h.state[13] = sum;
		sum = h.state[15] + hl;
		h.state[14] = h.state[14] + hh + carry(sum, hl);
		h.state[15] = sum;
	}
}

export function compress256(h: HashState, data: HashBytes, off: int32): void {
	when (!js) {
		compress256Words(h.state, data, off);
	} else {
		if (off + 512 <= data.length) compress256Wide(h, data, off);
		else compress256Block(h, data, off);
	}
}

export function compress512(h: HashState, data: HashBytes, off: int32): void {
	when (!js) {
		compress512Words(h.state, data, off);
	} else {
		compress512Block(h, data, off);
	}
}
