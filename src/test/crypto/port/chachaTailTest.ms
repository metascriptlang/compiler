import { chacha20Xor, chacha20Poly1305SealInto, chacha20Poly1305OpenInto, chacha20Poly1305SealAt, chacha20Poly1305OpenAt, keyWords } from "std/crypto/pure/chacha";
import { decodeHex } from "std/core/encoding";

let rngState: uint64 = 0x2545f4914f6cdd1d;

function nextByte(): uint8 {
	rngState ^= rngState << 13;
	rngState ^= rngState >> 7;
	rngState ^= rngState << 17;
	return ((rngState >> 24) & 255) as uint8;
}

function randomBytes(count: int32): uint8[] {
	const out = new Array<uint8>(count);
	for (let i = 0; i < count; i++) out[i] = nextByte();
	return out;
}

function sameBytes(a: Readonly<Span<uint8>>, b: Readonly<Span<uint8>>): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i++) {
		if (a[i] != b[i]) return false;
	}
	return true;
}

function rotl(x: uint32, n: uint32): uint32 {
	return (x << n) | (x >> (32 - n));
}

function load32(bytes: Readonly<Span<uint8>>, at: int32): uint32 {
	return (bytes[at] as uint32) | ((bytes[at + 1] as uint32) << 8) | ((bytes[at + 2] as uint32) << 16) | ((bytes[at + 3] as uint32) << 24);
}

/** RFC 8439 section 2.3: one block of key stream, serialized little-endian. */
function referenceBlock(key: Readonly<uint32[]>, nonce: Readonly<Span<uint8>>, counter: uint32): uint8[] {
	const init: uint32[] = [0x61707865, 0x3320646e, 0x79622d32, 0x6b206574, key[0], key[1], key[2], key[3], key[4], key[5], key[6], key[7], counter, load32(nonce, 0), load32(nonce, 4), load32(nonce, 8)];
	const x = init.slice(0);
	const q = (a: int32, b: int32, c: int32, d: int32): void => {
		x[a] = x[a] + x[b];
		x[d] = rotl(x[d] ^ x[a], 16);
		x[c] = x[c] + x[d];
		x[b] = rotl(x[b] ^ x[c], 12);
		x[a] = x[a] + x[b];
		x[d] = rotl(x[d] ^ x[a], 8);
		x[c] = x[c] + x[d];
		x[b] = rotl(x[b] ^ x[c], 7);
	};
	for (let r = 0; r < 10; r++) {
		q(0, 4, 8, 12);
		q(1, 5, 9, 13);
		q(2, 6, 10, 14);
		q(3, 7, 11, 15);
		q(0, 5, 10, 15);
		q(1, 6, 11, 12);
		q(2, 7, 8, 13);
		q(3, 4, 9, 14);
	}
	const out = new Array<uint8>(64);
	for (let i = 0; i < 16; i++) {
		const w = x[i] + init[i];
		for (let b = 0; b < 4; b++) out[4 * i + b] = ((w >> ((8 * b) as uint32)) & 255) as uint8;
	}
	return out;
}

function referenceStream(key: Readonly<uint32[]>, nonce: Readonly<Span<uint8>>, counter: uint32, length: int32): uint8[] {
	const out = new Array<uint8>(length);
	for (let b = 0; b * 64 < length; b++) {
		const block = referenceBlock(key, nonce, counter + (b as uint32));
		for (let i = 0; i < 64 && b * 64 + i < length; i++) out[b * 64 + i] = block[i];
	}
	return out;
}

function keyOf(raw: Readonly<Span<uint8>>): uint32[] {
	const words = new Array<uint32>(8);
	if (!keyWords(raw, words)) throw new Error("internal: keyWords refused 32 bytes");
	return words;
}

const rfcPlain = "4c616469657320616e642047656e746c656d656e206f662074686520636c617373206f66202739393a204966204920636f756c64206f6666657220796f75206f6e6c79206f6e652074697020666f7220746865206675747572652c2073756e73637265656e20776f756c642062652069742e";
const rfcKey = "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f";
const rfcAad = "50515253c0c1c2c3c4c5c6c7";
const rfcNonce = "070000004041424344454647";
const rfcSealed = "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b61161ae10b594f09e26a7e902ecbd0600691";

const edgeLengths: int32[] = [0, 1, 63, 64, 65, 127, 128, 129, 191, 192, 193, 255, 256, 257, 319, 320, 321, 383, 384, 385, 1023, 1024, 1025, 1300];

test "the pure ChaCha20-Poly1305 seal and open give RFC 8439 section 2.8.2 byte for byte" {
	const key = keyOf(rfcKey.decodeHex());
	const nonce = rfcNonce.decodeHex();
	const aad = rfcAad.decodeHex();
	const expected = rfcSealed.decodeHex();
	const sealed = new Array<uint8>(expected.length);
	assert chacha20Poly1305SealInto(key, nonce, aad, rfcPlain.decodeHex(), sealed);
	assert sameBytes(sealed, expected);
	const opened = new Array<uint8>(expected.length - 16);
	assert chacha20Poly1305OpenInto(key, nonce, aad, expected, opened);
	assert sameBytes(opened, rfcPlain.decodeHex());
}

test "the pure ChaCha20-Poly1305 seal and open in place give RFC 8439 section 2.8.2 at an offset" {
	const key = keyOf(rfcKey.decodeHex());
	const nonce = rfcNonce.decodeHex();
	const aad = rfcAad.decodeHex();
	const plain = rfcPlain.decodeHex();
	const expected = rfcSealed.decodeHex();
	const buf = randomBytes(5 + expected.length + 3);
	const head = buf.slice(0, 5);
	const tail = buf.slice(5 + expected.length);
	for (let i = 0; i < plain.length; i++) buf[5 + i] = plain[i];
	assert chacha20Poly1305SealAt(key, nonce, aad, buf, 5, plain.length as int32);
	assert sameBytes(buf.slice(5, 5 + expected.length), expected);
	assert sameBytes(buf.slice(0, 5), head) && sameBytes(buf.slice(5 + expected.length), tail);
	assert chacha20Poly1305OpenAt(key, nonce, aad, buf, 5, plain.length as int32);
	assert sameBytes(buf.slice(5, 5 + plain.length), plain);
}

test "the ChaCha20 key stream matches the reference at every pass boundary and counter" {
	const key = keyOf(randomBytes(32));
	const nonce = randomBytes(12);
	for (const length of edgeLengths) {
		const blocks = ((length + 63) >> 6) as int64;
		for (const counter of [0, 1, 7, 0xffffff00, 0xfffffff0 as uint32, 0xfffffffa as uint32, 0xfffffffb as uint32, 0xfffffffc as uint32, 0xfffffffd as uint32, 0xffffffff as uint32] as uint32[]) {
			const dst = randomBytes(length);
			const fits = blocks <= 4294967296 - (counter as int64);
			assert chacha20Xor(key, nonce, counter, new Array<uint8>(length), dst) == fits, `bounds ${length} ${counter}`;
			if (fits) {
				const stream = referenceStream(key, nonce, counter, length);
				assert sameBytes(dst, stream), `key stream length ${length} counter ${counter}`;
			}
		}
	}
}

test "the ChaCha20 key stream XORs over a source that is not zero" {
	const key = keyOf(randomBytes(32));
	const nonce = randomBytes(12);
	for (const length of edgeLengths) {
		const src = randomBytes(length);
		const dst = new Array<uint8>(length);
		assert chacha20Xor(key, nonce, 1, src, dst);
		const stream = referenceStream(key, nonce, 1, length);
		for (let i = 0; i < length; i++) assert dst[i] == (src[i] ^ stream[i]), `byte ${i} of ${length}`;
	}
}

test "the Poly1305 key of a seal is the first 32 bytes of block 0 and its body the stream from block 1" {
	const key = keyOf(randomBytes(32));
	const nonce = randomBytes(12);
	for (const length of edgeLengths) {
		const plain = randomBytes(length);
		const sealed = new Array<uint8>(length + 16);
		assert chacha20Poly1305SealInto(key, nonce, [], plain, sealed);
		const stream = referenceStream(key, nonce, 1, length);
		for (let i = 0; i < length; i++) assert sealed[i] == (plain[i] ^ stream[i]), `body byte ${i} of ${length}`;
		const opened = new Array<uint8>(length);
		assert chacha20Poly1305OpenInto(key, nonce, [], sealed, opened), `open ${length}`;
		assert sameBytes(opened, plain);
		const forged = sealed.slice(0);
		forged[length + (length & 15)] ^= 1;
		assert !chacha20Poly1305OpenInto(key, nonce, [], forged, new Array<uint8>(length)), `forged tag ${length}`;
		const bodyForged = sealed.slice(0);
		if (length > 0) {
			bodyForged[length - 1] ^= 0x80;
			assert !chacha20Poly1305OpenInto(key, nonce, [], bodyForged, new Array<uint8>(length)), `forged body ${length}`;
		}
	}
}
