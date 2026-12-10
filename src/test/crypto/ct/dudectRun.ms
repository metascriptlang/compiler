// dudect timing run of the native crypto port: `dudectRun <case> <measurements> <batches> <seed> [--null]` times the
// case on a fixed secret (class 0) against a fresh random secret (class 1) with the pinned upstream statistics
// (src/test/crypto/harness/dudect, driven from dudectHost.c), the class drawn at random per measurement. `--null` draws
// both classes at random, so no difference exists. Driven by tools/crypto/ctDudect.sh; `dudectRun --list` prints the
// cases this CPU runs. Passing is "no leakage evidence within this bound", never a proof of constant time.
//
// Exit: 0 no leakage evidence, 20 leakage, 21 inconclusive, 10 usage.

import { argv } from "std/process";
import { x25519 } from "std/crypto/pure/x25519";
import { ed25519Sign, ed25519PublicFromSeed } from "std/crypto/pure/ed25519";
import { ecdsaSignRaw, ecdhShared, ecPublicPoint } from "std/crypto/pure/weierstrass";
import { p256 } from "std/crypto/pure/p256";
import { p384 } from "std/crypto/pure/p384";
import { hashOf } from "std/crypto/pure/hash";
import { hmacOf } from "std/crypto/pure/hmac";
import { kindSha256, kindSha512 } from "std/crypto/pure/state";
import { blake2bOf } from "std/crypto/pure/blake2b";
import { expandKey, gcmSealWithNonce, cbcEncrypt } from "std/crypto/pure/aes";
import { aesGcm512Available, aesGcm512Seal } from "std/crypto/pure/kernels/aesGcm512";
import { aesGcm256Available, aesGcm256Seal } from "std/crypto/pure/kernels/aesGcm256";
import { aesGcmArmAvailable, aesGcmArmSeal } from "std/crypto/pure/kernels/aesGcmArm";
import { keyWords, xchachaSealInto } from "std/crypto/pure/chacha";
import { chacha512Available, chacha512Xor } from "std/crypto/pure/kernels/chacha20x16";
import { chachaSimdXor } from "std/crypto/pure/kernels/chacha20Simd";
import { poly1305IfmaAvailable, poly1305IfmaBlocks } from "std/crypto/pure/kernels/poly1305Ifma";
import { rsaIfmaAvailable, rsaIfmaK0, rsaIfmaModExp2 } from "std/crypto/pure/kernels/rsaIfma";
import { rsaAvx2Available, rsaAvx2K0, rsaAvx2ModExp } from "std/crypto/pure/kernels/rsaAvx2";
import { argon2Raw, Argon2Mode } from "std/crypto/pure/argon2";
import { pemDecode } from "std/crypto/pure/pem";
import { RsaPrivateData } from "std/crypto/pure/rsaKey";
import { rsaPrivateFromPkcs8, rsaSignPkcs1 } from "std/crypto/pure/rsa";
import { keyAPkcs8 } from "std/crypto/pure/rsaFixtures";
import { uintFromBytes, uintToBytes, uintGcdModinvOdd, limbsFor } from "std/crypto/pure/ff";
import { dudectRun } from "./dudect";

/** A deterministic, non-trivial input of `length` bytes for `seed`. */
function fixed(seed: int32, length: int32): uint8[] {
	const out = new Array<uint8>(length);
	let x = (0x9e3779b9 ^ (seed * 0x85ebca6b)) as uint32;
	for (let i = 0; i < length; i++) {
		x ^= x << 13;
		x ^= x >> 17;
		x ^= x << 5;
		out[i] = (x & 255) as uint8;
	}
	return out;
}

function or(found: uint8[] | null, what: string): uint8[] {
	if (found == null) throw new Error(`${what} returned null`);
	return found;
}

const message: uint8[] = [0x6d, 0x65, 0x74, 0x61, 0x73, 0x63, 0x72, 0x69, 0x70, 0x74];
const nonce12: uint8[] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];
const iv16: uint8[] = [16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1];

/** Each case and the length of the secret dudect varies. */
const cases: string[] = [
	"x25519", "ed25519Sign", "p256Sign", "p256Ecdh", "p384Sign", "p384Ecdh", "rsaSignPkcs1", "aesGcmSeal",
	"aesGcmSealLong", "aesCbcEncrypt", "xchachaSeal", "xchachaSealLong", "xchachaSealTail", "sha256", "hmacSha256", "blake2bKeyed", "argon2i",
	"aesGcm512SealLong", "aesGcm256SealLong", "aesGcmArmSealLong", "gcdModinv2048", "gcdModinvGeneric", "chacha512XorLong", "chachaSimdXorLong", "poly1305IfmaLong", "rsaIfmaModExp2", "rsaAvx2ModExp", "leakyBranch",
];
const lengths: int32[] = [32, 32, 32, 32, 48, 48, 64, 32, 32, 16, 32, 32, 32, 64, 32, 32, 16, 32, 32, 32, 256, 264, 32, 32, 64, 256, 128, 32];
if (lengths.length != cases.length) throw new Error(`dudectRun: ${cases.length} cases but ${lengths.length} secret lengths`);

let current = "";
let rsaKey: RsaPrivateData | null = null;
let p256Peer: uint8[] = [];
let p384Peer: uint8[] = [];

/** Deterministic bytes from a wrapping uint32 generator, which also runs under `--release`'s overflow checks. */
function wrappingBytes(seed: int32, length: int32): uint8[] {
	const out = new Array<uint8>(length);
	let s: uint32 = seed as uint32;
	for (let i = 0; i < length; i++) {
		s = s * 1103515245 + 12345;
		out[i] = ((s >> 16) & 255) as uint8;
	}
	return out;
}

/** Gcd and inverse of a secret `a` below a public odd `n`: 2048 bits takes the 33-limb kernel, 2112 the generic one. */
function gcdModinvOf(secret: Readonly<uint8[]>): uint8[] {
	const bits = secret.length * 8;
	const nBytes = wrappingBytes(26, secret.length);
	nBytes[0] = (nBytes[0] | 0xc0) as uint8;
	nBytes[nBytes.length - 1] = (nBytes[nBytes.length - 1] | 1) as uint8;
	const n = uintFromBytes(nBytes, limbsFor(bits));
	const aBytes = [...secret];
	aBytes[0] = 0x3f;
	const a = uintFromBytes(aBytes, limbsFor(bits));
	if (n == null || a == null) throw new Error("gcdModinv input does not fit");
	const found = uintGcdModinvOdd(a, n);
	const gcdBytes = or(uintToBytes(found.gcd, secret.length), "gcd");
	const inverseBytes = or(uintToBytes(found.inverse, secret.length), "inverse");
	return [...gcdBytes, ...inverseBytes];
}

/** The wide kernels on a CPU without their tier return 0 and leave the fallback to the caller, which would time the wrong code. */
function tierMissing(name: string): boolean {
	return (name == "aesGcm512SealLong" && !aesGcm512Available()) || (name == "aesGcm256SealLong" && !aesGcm256Available())
		|| (name == "aesGcmArmSealLong" && !aesGcmArmAvailable()) || (name == "chacha512XorLong" && !chacha512Available())
		|| (name == "poly1305IfmaLong" && !poly1305IfmaAvailable()) || (name == "rsaIfmaModExp2" && !rsaIfmaAvailable()) || (name == "rsaAvx2ModExp" && !rsaAvx2Available());
}

function word64(bytes: Readonly<uint8[]>, at: int32): uint64 {
	let v: uint64 = 0;
	for (let i = 7; i >= 0; i--) v = (v << 8) | (bytes[at + i] as uint64);
	return v;
}

/** The IFMA kernel over 64 blocks with limbs drawn from the secret: its timing does not depend on the limb values, so they need not be the powers of one r. */
function poly1305IfmaOf(secret: Readonly<uint8[]>): uint8[] {
	const pw = new Array<uint64>(40);
	for (let k = 0; k < 8; k++) {
		const r1 = word64(secret, 8 * ((k + 1) & 7)) & 0xfffffffffff;
		const r2 = word64(secret, 8 * ((k + 2) & 7)) & 0x3ffffffffff;
		pw[5 * k] = word64(secret, 8 * k) & 0xfffffffffff;
		pw[5 * k + 1] = r1;
		pw[5 * k + 2] = r2;
		pw[5 * k + 3] = r1 * 20;
		pw[5 * k + 4] = r2 * 20;
	}
	const h = new Array<uint64>(3);
	h[0] = word64(secret, 0) & 0xfffffffffff;
	h[1] = word64(secret, 8) & 0xfffffffffff;
	h[2] = word64(secret, 16) & 0x3ffffffffff;
	const plain = fixed(9, 1024);
	const taken = poly1305IfmaBlocks(
		((h as Span<uint64>) as Ptr<void>) as Ptr<uint64>,
		((pw as Span<uint64>) as Ptr<void>) as Ptr<uint64>,
		((plain as Span<uint8>) as Ptr<void>) as Ptr<uint8>,
		64,
	);
	if (taken != 64) throw new Error(`poly1305IfmaBlocks took ${taken} of 64 blocks`);
	const out = new Array<uint8>(24);
	for (let i = 0; i < 24; i++) out[i] = ((h[i >> 3] >> (((i & 7) * 8) as uint64)) & 255) as uint8;
	return out;
}

/** The two 1024-bit exponents of the IFMA dual exponentiation drawn from 256 secret bytes, over the fixture key's two primes and a fixed base. */
function rsaIfmaModExp2Of(secret: Readonly<uint8[]>): uint8[] {
	const key = rsaKey;
	if (key == null) throw new Error("rsa key not loaded");
	const mp = key.pModulus;
	const mq = key.qModulus;
	if (mp == null || mq == null || mp.w.length != 16 || mq.w.length != 16) throw new Error("rsaIfmaModExp2: the fixture primes are not 1024 bits");
	const base = new Array<uint64>(32);
	const exp = new Array<uint64>(32);
	const m = new Array<uint64>(32);
	const rr = new Array<uint64>(32);
	const res = new Array<uint64>(32);
	const k0 = [rsaIfmaK0(mp.w[0]), rsaIfmaK0(mq.w[0])];
	const plain = fixed(9, 256);
	for (let j = 0; j < 32; j++) {
		base[j] = word64(plain, 8 * j);
		exp[j] = word64(secret, 8 * j);
		m[j] = j < 16 ? mp.w[j] : mq.w[j - 16];
		rr[j] = j < 16 ? mp.wrr[j] : mq.wrr[j - 16];
	}
	base[15] &= 0x7fffffffffffffff;
	base[31] &= 0x7fffffffffffffff;
	rsaIfmaModExp2(
		(res as Span<uint64>) as Ptr<uint64>,
		(base as Span<uint64>) as Ptr<uint64>,
		(exp as Span<uint64>) as Ptr<uint64>,
		(m as Span<uint64>) as Ptr<uint64>,
		(rr as Span<uint64>) as Ptr<uint64>,
		(k0 as Span<uint64>) as Ptr<uint64>,
	);
	const out = new Array<uint8>(256);
	for (let i = 0; i < 256; i++) out[i] = ((res[i >> 3] >> (((i & 7) * 8) as uint64)) & 255) as uint8;
	return out;
}

/** The 1024-bit AVX2 exponentiation with an exponent of 128 secret bytes, over the fixture key's prime p and a fixed base. */
function rsaAvx2ModExpOf(secret: Readonly<uint8[]>): uint8[] {
	const key = rsaKey;
	if (key == null) throw new Error("rsa key not loaded");
	const mp = key.pModulus;
	if (mp == null || mp.w.length != 16) throw new Error("rsaAvx2ModExp: the fixture prime is not 1024 bits");
	let base: uint64[16] = [];
	let exp: uint64[16] = [];
	let m: uint64[16] = [];
	let rr: uint64[16] = [];
	let res: uint64[16] = [];
	const plain = fixed(9, 128);
	for (let j = 0; j < 16; j++) {
		base[j] = word64(plain, 8 * j);
		exp[j] = word64(secret, 8 * j);
		m[j] = mp.w[j];
		rr[j] = mp.wrr[j];
	}
	base[15] &= 0x7fffffffffffffff;
	rsaAvx2ModExp(res as Ptr<uint64>, base as Ptr<uint64>, exp as Ptr<uint64>, m as Ptr<uint64>, rr as Ptr<uint64>, rsaAvx2K0(m[0]));
	const out = new Array<uint8>(128);
	for (let i = 0; i < 128; i++) out[i] = ((res[i >> 3] >> (((i & 7) * 8) as uint64)) & 255) as uint8;
	return out;
}

function compute(name: string, secret: uint8[]): uint8[] {
	if (name == "x25519") return x25519(secret, fixed(2, 32));
	if (name == "ed25519Sign") return ed25519Sign(secret, ed25519PublicFromSeed(secret), message);
	if (name == "p256Sign") return or(ecdsaSignRaw(p256, kindSha256, secret, hashOf(kindSha256, message)), name);
	if (name == "p384Sign") return or(ecdsaSignRaw(p384, kindSha512, secret, hashOf(kindSha512, message)), name);
	if (name == "p256Ecdh") return or(ecdhShared(p256, secret, p256Peer), name);
	if (name == "p384Ecdh") return or(ecdhShared(p384, secret, p384Peer), name);
	if (name == "rsaSignPkcs1") {
		const key = rsaKey;
		if (key == null) throw new Error("rsa key not loaded");
		return or(rsaSignPkcs1(key, "sha256", secret), name);
	}
	if (name == "aesGcmSeal" || name == "aesGcmSealLong") {
		return [...gcmSealWithNonce(expandKey(secret), nonce12, fixed(9, name == "aesGcmSealLong" ? 1024 : 100), message)];
	}
	if (name == "aesGcm512SealLong" || name == "aesGcm256SealLong") {
		const plain = fixed(9, 1024);
		const sealed = new Array<uint8>(1024 + 16);
		if (name == "aesGcm512SealLong") aesGcm512Seal(expandKey(secret), nonce12, message, plain, 0, 1024, sealed, 0, sealed, 1024);
		else aesGcm256Seal(expandKey(secret), nonce12, message, plain, 0, 1024, sealed, 0, sealed, 1024);
		return sealed;
	}
	if (name == "aesGcmArmSealLong") {
		const plain = fixed(9, 1024);
		const sealed = new Array<uint8>(1024 + 16);
		aesGcmArmSeal(expandKey(secret), nonce12, message, plain, 0, 1024, sealed, 0, sealed, 1024);
		return sealed;
	}
	if (name == "chacha512XorLong") {
		const words = new Array<uint32>(8);
		keyWords(secret, words);
		const counterNonce = new Array<uint32>(3);
		const plain = fixed(9, 2048);
		const out = new Array<uint8>(2048);
		const done = chacha512Xor(words, counterNonce, 1, plain, 0, out, 0, 2048);
		if (done != 2048) throw new Error(`chacha512Xor did 2048 bytes as ${done}`);
		return out;
	}
	if (name == "chachaSimdXorLong") {
		const words = new Array<uint32>(8);
		keyWords(secret, words);
		const counterNonce = new Array<uint32>(3);
		const plain = fixed(9, 2048);
		const out = new Array<uint8>(2048);
		if (chachaSimdXor(words, counterNonce, 1, plain, 0, out, 0, 2048) == 0) throw new Error("chachaSimdXor did no bytes");
		return out;
	}
	if (name == "poly1305IfmaLong") return poly1305IfmaOf(secret);
	if (name == "rsaIfmaModExp2") return rsaIfmaModExp2Of(secret);
	if (name == "rsaAvx2ModExp") return rsaAvx2ModExpOf(secret);
	if (name == "aesCbcEncrypt") return [...cbcEncrypt(expandKey(secret), iv16, fixed(11, 64))];
	if (name == "xchachaSeal" || name == "xchachaSealLong" || name == "xchachaSealTail") {
		const words = new Array<uint32>(8);
		const plain = fixed(13, name == "xchachaSealLong" ? 1024 : name == "xchachaSealTail" ? 200 : 100);
		const sealed = new Array<uint8>(24 + plain.length + 16);
		for (let i = 0; i < 24; i++) sealed[i] = (i + 1) as uint8;
		keyWords(secret, words);
		xchachaSealInto(words, message, plain, sealed);
		return sealed;
	}
	if (name == "sha256") return hashOf(kindSha256, secret);
	if (name == "hmacSha256") return hmacOf(kindSha256, secret, message);
	if (name == "blake2bKeyed") return blake2bOf(32, secret, message);
	if (name == "argon2i") {
		const result = argon2Raw(secret, fixed(20, 16), 1, 64, 1, 32, Argon2Mode.Argon2i);
		if (!result.ok) throw new Error(`argon2: ${result.error}`);
		return result.value;
	}
	if (name == "gcdModinv2048" || name == "gcdModinvGeneric") return gcdModinvOf(secret);
	if (name == "leakyBranch") {
		let acc: uint8 = 0;
		for (let r = 0; r < ((secret[0] & 15) as int32) * 64; r++) acc = acc + message[r % message.length];
		const out = new Array<uint8>(32);
		for (let i = 0; i < 32; i++) out[i] = secret[i] ^ acc;
		return out;
	}
	throw new Error(`unknown case ${name}`);
}

/** dudect's do_one_computation: the current case on one input chunk, its output folded to a byte the host keeps. */
@exportName("msCtDudectCompute")
function computeChunk(data: Ptr<uint8>): uint8 {
	const length = lengths[cases.indexOf(current)];
	const secret = new Array<uint8>(length);
	for (let i = 0; i < length; i++) secret[i] = data[i];
	const out = compute(current, secret);
	let fold: uint8 = 0;
	for (const b of out) fold ^= b;
	return fold;
}

function parseCount(text: string): int64 {
	let value: int64 = 0;
	if (text.length == 0) return -1;
	for (let i = 0; i < text.length; i++) {
		const digit = text.charCodeAt(i) - 48;
		if (digit < 0 || digit > 9) return -1;
		value = value * 10 + digit;
	}
	return value;
}

function parseHex64(text: string): uint64 | null {
	if (text.length < 3 || text.length > 18 || !text.startsWith("0x")) return null;
	let value: uint64 = 0;
	for (let i = 2; i < text.length; i++) {
		const c = text.charCodeAt(i);
		const digit = c >= 48 && c <= 57 ? c - 48 : c >= 97 && c <= 102 ? c - 87 : -1;
		if (digit < 0) return null;
		value = (value << 4) | (digit as uint64);
	}
	return value;
}

function main(): int32 {
	const args = argv.slice(1);
	if (args.length == 1 && args[0] == "--list") {
		for (const c of cases) {
			if (tierMissing(c)) continue;
			console.log(c);
		}
		return 0;
	}
	const nullRun = args.length == 5 && args[4] == "--null";
	const measurements = args.length >= 4 ? parseCount(args[1]) : -1;
	const batches = args.length >= 4 ? parseCount(args[2]) : -1;
	const seed = args.length >= 4 ? parseHex64(args[3]) : null;
	if ((args.length != 4 && !nullRun) || !cases.includes(args[0]) || measurements < 1000 || measurements > 1000000
		|| batches < 2 || batches > 100000 || seed == null) {
		console.log(`usage: dudectRun <case> <measurements 1000..1000000> <batches 2..100000> <0xseed> [--null] | --list; got: ${args.join(" ")}`);
		return 10;
	}
	current = args[0];
	if (tierMissing(current)) {
		console.log(`SKIP ${current}: this CPU lacks the tier`);
		console.log("RESULT skipped");
		return 0;
	}
	const block = pemDecode(keyAPkcs8);
	if (block != null) rsaKey = rsaPrivateFromPkcs8(block.der);
	p256Peer = or(ecPublicPoint(p256, fixed(6, 32)), "p256 peer");
	p384Peer = or(ecPublicPoint(p384, fixed(7, 48)), "p384 peer");
	const fixedInput = fixed(1, lengths[cases.indexOf(current)]);
	console.log(`STAGE warm ${current} (${compute(current, fixedInput).length} output bytes)`);
	console.log(`CONFIG case=${current} secretBytes=${fixedInput.length} measurementsPerBatch=${measurements} batches=${batches} null=${nullRun}`);
	return dudectRun(fixedInput, measurements, batches, seed, nullRun);
}

const status = main();
if (status != 0) process.exit(status);
