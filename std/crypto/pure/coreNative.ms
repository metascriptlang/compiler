import { Buffer } from "std/core/buffer";
import { ByteInput } from "std/core/buffer/bytes";
import {
	encodeHex, encodeBase64,
} from "../../core/encoding";
import { hashKind, hashOf } from "./hash";
import { hashOutputSize } from "./state";
import {
	Ripemd160State,
	newRipemd160, updateRipemd160, finishRipemd160, finishRipemd160Into, ripemd160Of,
} from "./ripemd160";
import {
	Sha3State, newSha3, updateSha3, finishSha3, finishSha3Into,
} from "./sha3";
import {
	Blake2sState, newBlake2s, updateBlake2s, finishBlake2s, finishBlake2sInto,
} from "./blake2s";
import { wipeBytes } from "./secret";
import {
	CryptoError, randomFailed, invalidAlgorithm,
	invalidInput, invalidEncoding,
} from "../errors";

export type HashAlgorithm =
	| "sha256" | "sha512" | "sha384" | "sha224"
	| "sha1" | "md5" | "ripemd160"
	| "sha3-224" | "sha3-256" | "sha3-384" | "sha3-512"
	| "blake2s";

when (js) {
	import { randomFill } from "./random";
}

when (!(js && nodejs)) {
	import { HashState, wipeHashState } from "./state";
	import { newHash, updateHash, finishHashInto, hashInto } from "./hash";
	import {
		HmacState, newHmac, updateHmac, finishHmacInto, hmacInto, wipeHmac,
	} from "./hmac";
}

when (js && nodejs) {
	import {
		NodeHash, nodeInput, nodeDigest, nodeHmac, nodeHashNew, nodeHmacNew, nodeHashUpdate, nodeHashDigest,
	} from "./nodeCrypto";
}

when (c) {
	@include("runtime/crypto/randomFill.h");
	extern function osRandomFill(
		buffer: Ptr<uint8>,
		length: uint64,
	): int32 from "ms_random_fill";
}

function drawBytes(size: int32): Buffer | null {
	when (js) {
		try {
			const out = new Buffer(size);
			randomFill(out);
			return out;
		} catch (e) {
			return null;
		}
	} else {
		const out = new Buffer(size);
		if (size == 0) return out;
		const span: Span<uint8> = out;
		if (osRandomFill(span as Ptr<uint8>, size as uint64) != 0) return null;
		return out;
	}
}

// ===== Random =====

const MAX_BYTES = 2147483647;
const MAX_SAFE = 9007199254740991;
const RANGE_LIMIT = 281474976710656;

export function randomBytesSync(
	size: number,
): Result<Buffer, CryptoError> {
	if (!(size >= 0) || Math.floor(size) != size || size > MAX_BYTES) {
		return Result.err(randomFailed("Random byte generation failed"));
	}
	const drawn = drawBytes(size as int32);
	if (drawn == null) {
		return Result.err(randomFailed("Random byte generation failed"));
	}
	return Result.ok(drawn);
}

export async function randomBytes(
	size: number,
): Promise<Result<Buffer, CryptoError>> {
	return randomBytesSync(size);
}

function isSafeInteger(value: number): boolean {
	return Math.floor(value) == value && Math.abs(value) <= MAX_SAFE;
}

function drawUint64(): uint64 | null {
	when (js) {
		const drawn = drawBytes(8);
		if (drawn == null) return null;
		let x: uint64 = 0;
		for (let i = 0; i < 8; i++) x = (x << 8) | (drawn[i] as uint64);
		return x;
	} else {
		let drawn: uint8[8] = [0];
		const span: Span<uint8> = drawn;
		if (osRandomFill(span as Ptr<uint8>, 8) != 0) return null;
		let x: uint64 = 0;
		for (let i = 0; i < 8; i++) x = (x << 8) | (drawn[i] as uint64);
		return x;
	}
}

function mulHigh(x: uint64, n: uint64): uint64 {
	const mask: uint64 = 0xffffffff;
	const x0 = x & mask;
	const x1 = x >> 32;
	const n0 = n & mask;
	const n1 = n >> 32;
	const p01 = x0 * n1;
	const p10 = x1 * n0;
	const mid = ((x0 * n0) >> 32) + (p01 & mask) + (p10 & mask);
	return x1 * n1 + (p01 >> 32) + (p10 >> 32) + (mid >> 32);
}

function uintLessThan(lessThan: uint64): uint64 | null {
	let x = drawUint64();
	if (x == null) return null;
	if (x * lessThan < lessThan) {
		const zero: uint64 = 0;
		let t = zero - lessThan;
		if (t >= lessThan) {
			t -= lessThan;
			if (t >= lessThan) t %= lessThan;
		}
		while (x * lessThan < t) {
			x = drawUint64();
			if (x == null) return null;
		}
	}
	return mulHigh(x, lessThan);
}

export function randomIntSync(
	min: number,
	max: number,
): Result<number, CryptoError> {
	if (!isSafeInteger(min)) {
		return Result.err(
			invalidInput("random", "min must be a safe integer"),
		);
	}
	if (!isSafeInteger(max)) {
		return Result.err(
			invalidInput("random", "max must be a safe integer"),
		);
	}
	if (!(max > min)) {
		return Result.err(
			invalidInput("random", "max must be greater than min"),
		);
	}
	const range = max - min;
	if (range >= RANGE_LIMIT) {
		return Result.err(
			invalidInput("random", "max - min must be less than 2^48"),
		);
	}
	const drawn = uintLessThan(range as uint64);
	if (drawn == null) {
		return Result.err(
			randomFailed("Random integer generation failed"),
		);
	}
	return Result.ok(min + (drawn as number));
}

export async function randomInt(
	min: number,
	max: number,
): Promise<Result<number, CryptoError>> {
	return randomIntSync(min, max);
}

export function randomUUIDSync(): Result<string, CryptoError> {
	const b = drawBytes(16);
	if (b == null) {
		return Result.err(randomFailed("UUID generation failed"));
	}
	b[6] = (b[6] & 0x0f) | 0x40;
	b[8] = (b[8] & 0x3f) | 0x80;
	const hex = b.encodeHex();
	return Result.ok(
		`${hex.slice(0, 8)}-${hex.slice(8, 12)}-` +
		`${hex.slice(12, 16)}-${hex.slice(16, 20)}-` +
		`${hex.slice(20, 32)}`,
	);
}

export async function randomUUID(): Promise<Result<string, CryptoError>> {
	return randomUUIDSync();
}

// ===== Timing-Safe Comparison =====

export function timingSafeEqual<A extends ByteInput, B extends ByteInput>(a: A, b: B): boolean {
	return timingSafeEqualSpan(typeof a == "string" ? a.asBytes() : a, typeof b == "string" ? b.asBytes() : b);
}

function timingSafeEqualSpan(x: Readonly<Span<uint8>>, y: Readonly<Span<uint8>>): boolean {
	if (x.length != y.length) return false;
	let acc: uint8 = 0;
	for (let i = 0; i < x.length; i++) acc = acc | (x[i] ^ y[i]);
	const one: uint32 = 1;
	return ((((acc as uint32) - one) >> 8) & one) == one;
}

function sha3BitsOf(algorithm: string): int32 {
	if (algorithm == "sha3-224") return 224;
	if (algorithm == "sha3-256") return 256;
	if (algorithm == "sha3-384") return 384;
	if (algorithm == "sha3-512") return 512;
	return -1;
}

function isExtAlg(algorithm: string): boolean {
	return algorithm == "ripemd160" || algorithm == "blake2s" || sha3BitsOf(algorithm) >= 0;
}

test "RIPEMD finalization clears empty and long-key chaining states" {
	for (const length of [200, 0]) {
		const key = new Array<uint8>(length);
		for (let index = 0; index < length; index++) {
			key[index] = (index & 255) as uint8;
		}
		const expected = ripemd160Of(key).encodeHex();
		const state = newRipemd160();
		updateRipemd160(state, key);
		const digest = finishRipemd160(state);
		assert digest.encodeHex() == expected;
		for (const word of state.h) assert word == 0;
	}
}

function extOutputSize(algorithm: string): int32 {
	if (algorithm == "ripemd160") return 20;
	if (algorithm == "blake2s") return 32;
	const bits = sha3BitsOf(algorithm);
	if (bits < 0) throw new Error("bad ext algorithm: " + algorithm);
	return bits >> 3;
}

function extOneShotInto(
	algorithm: string,
	data: Readonly<Span<uint8>>,
	out: Span<uint8>,
): void {
	if (algorithm == "ripemd160") {
		const state = newRipemd160();
		updateRipemd160(state, data);
		finishRipemd160Into(state, out);
		return;
	}
	if (algorithm == "blake2s") {
		const state = newBlake2s(32, []);
		updateBlake2s(state, data, 0, data.length as int32);
		finishBlake2sInto(state, out, 0);
		return;
	}
	const state = newSha3(sha3BitsOf(algorithm));
	updateSha3(state, data);
	finishSha3Into(state, out);
}

function extOneShot(
	algorithm: string,
	data: Readonly<Span<uint8>>,
): uint8[] {
	const out = new Array<uint8>(extOutputSize(algorithm));
	extOneShotInto(algorithm, data, out);
	return out;
}

class ExtHmacCtx {
	_opad: uint8[];
	_inner: Ripemd160State | Sha3State | Blake2sState;
}

function newExtHmac(
	algorithm: string,
	key: Readonly<Span<uint8>>,
): ExtHmacCtx {
	const isRipemd = algorithm == "ripemd160";
	const isBlake = algorithm == "blake2s";
	const bits = isRipemd || isBlake ? 0 : sha3BitsOf(algorithm);
	if (!isRipemd && !isBlake && bits < 0) {
		throw new Error("newExtHmac: bad algorithm " + algorithm);
	}
	const blockSize = isRipemd || isBlake ? 64 : 200 - (bits >> 2);
	const pad = new Array<uint8>(blockSize);
	if (key.length > blockSize) {
		const kh = extOneShot(algorithm, key);
		for (let i = 0; i < kh.length; i++) pad[i] = kh[i];
		wipeBytes(kh);
	} else {
		for (let i = 0; i < key.length; i++) pad[i] = key[i];
	}
	const opad = new Array<uint8>(blockSize);
	for (let i = 0; i < blockSize; i++) {
		opad[i] = (pad[i] ^ 0x5c) as uint8;
		pad[i] = (pad[i] ^ 0x36) as uint8;
	}
	let inner: Ripemd160State | Sha3State | Blake2sState;
	if (isRipemd) {
		const r = newRipemd160();
		updateRipemd160(r, pad);
		inner = r;
	} else if (isBlake) {
		const b = newBlake2s(32, []);
		updateBlake2s(b, pad, 0, blockSize);
		inner = b;
	} else {
		const s = newSha3(bits);
		updateSha3(s, pad);
		inner = s;
	}
	wipeBytes(pad);
	return { _opad: opad, _inner: inner };
}

function updateExtHmac(
	ctx: ExtHmacCtx,
	data: Readonly<Span<uint8>>,
): void {
	const inner = ctx._inner;
	if (inner instanceof Ripemd160State) {
		updateRipemd160(inner, data);
	} else if (inner instanceof Blake2sState) {
		updateBlake2s(inner, data, 0, data.length as int32);
	} else {
		updateSha3(inner, data);
	}
}

function finishExtHmac(ctx: ExtHmacCtx): Buffer {
	const inner = ctx._inner;
	let result: Buffer;
	if (inner instanceof Ripemd160State) {
		const id = finishRipemd160(inner);
		const outer = newRipemd160();
		updateRipemd160(outer, ctx._opad);
		updateRipemd160(outer, id);
		result = new Buffer(20);
		finishRipemd160Into(outer, result);
		wipeBytes(id);
	} else if (inner instanceof Blake2sState) {
		const id = finishBlake2s(inner);
		const outer = newBlake2s(32, []);
		updateBlake2s(outer, ctx._opad, 0, ctx._opad.length as int32);
		updateBlake2s(outer, id, 0, 32);
		result = new Buffer(32);
		finishBlake2sInto(outer, result, 0);
		wipeBytes(id);
	} else {
		const id = finishSha3(inner);
		const outer = newSha3(inner.bits);
		updateSha3(outer, ctx._opad);
		updateSha3(outer, id);
		result = new Buffer(outer.bits >> 3);
		finishSha3Into(outer, result);
		wipeBytes(id);
	}
	wipeBytes(ctx._opad);
	return result;
}

export function init(): boolean {
	return true;
}

export function cleanup(): void {}

// ===== Hash and HMAC =====

export function digestSync<D extends ByteInput>(
	algorithm: HashAlgorithm,
	data: D,
): Result<Buffer, CryptoError> {
	const kind = hashKind(algorithm);
	when (js && nodejs) {
		if (kind < 0 && !isExtAlg(algorithm)) return Result.err(invalidAlgorithm(algorithm));
		return Result.ok(nodeDigest(algorithm, nodeInput(data)));
	} else {
		if (kind >= 0) {
			const out = new Buffer(hashOutputSize(kind));
			hashInto(kind, typeof data == "string" ? data.asBytes() : data, out);
			return Result.ok(out);
		}
		if (!isExtAlg(algorithm)) {
			return Result.err(invalidAlgorithm(algorithm));
		}
		const out = new Buffer(extOutputSize(algorithm));
		extOneShotInto(algorithm, typeof data == "string" ? data.asBytes() : data, out);
		return Result.ok(out);
	}
}

export function hmacSync<K extends ByteInput, D extends ByteInput>(
	algorithm: HashAlgorithm,
	key: K,
	data: D,
): Result<Buffer, CryptoError> {
	const kind = hashKind(algorithm);
	when (js && nodejs) {
		if (kind < 0 && !isExtAlg(algorithm)) return Result.err(invalidAlgorithm(algorithm));
		return Result.ok(nodeHmac(algorithm, nodeInput(key), nodeInput(data)));
	} else {
		if (kind >= 0) {
			const mac = new Buffer(hashOutputSize(kind));
			hmacInto(
				kind,
				typeof key == "string" ? key.asBytes() : key,
				typeof data == "string" ? data.asBytes() : data,
				mac,
			);
			return Result.ok(mac);
		}
		if (!isExtAlg(algorithm)) {
			return Result.err(invalidAlgorithm(algorithm));
		}
		const ctx = newExtHmac(algorithm, typeof key == "string" ? key.asBytes() : key);
		updateExtHmac(ctx, typeof data == "string" ? data.asBytes() : data);
		return Result.ok(finishExtHmac(ctx));
	}
}

export function digest<D extends ByteInput>(
	algorithm: HashAlgorithm,
	data: D,
): Promise<Result<Buffer, CryptoError>> {
	return Promise.resolve(digestSync(algorithm, data));
}

export function hmac<K extends ByteInput, D extends ByteInput>(
	algorithm: HashAlgorithm,
	key: K,
	data: D,
): Promise<Result<Buffer, CryptoError>> {
	return Promise.resolve(hmacSync(algorithm, key, data));
}

export function sha256Sync<D extends ByteInput>(data: D): Result<Buffer, CryptoError> {
	return digestSync("sha256", data);
}
export function sha384Sync<D extends ByteInput>(data: D): Result<Buffer, CryptoError> {
	return digestSync("sha384", data);
}
export function sha512Sync<D extends ByteInput>(data: D): Result<Buffer, CryptoError> {
	return digestSync("sha512", data);
}
export function sha1Sync<D extends ByteInput>(data: D): Result<Buffer, CryptoError> {
	return digestSync("sha1", data);
}
export function md5Sync<D extends ByteInput>(data: D): Result<Buffer, CryptoError> {
	return digestSync("md5", data);
}

export function sha256<D extends ByteInput>(data: D): Promise<Result<Buffer, CryptoError>> {
	return digest("sha256", data);
}
export function sha384<D extends ByteInput>(data: D): Promise<Result<Buffer, CryptoError>> {
	return digest("sha384", data);
}
export function sha512<D extends ByteInput>(data: D): Promise<Result<Buffer, CryptoError>> {
	return digest("sha512", data);
}
export function sha1<D extends ByteInput>(data: D): Promise<Result<Buffer, CryptoError>> {
	return digest("sha1", data);
}
export function md5<D extends ByteInput>(data: D): Promise<Result<Buffer, CryptoError>> {
	return digest("md5", data);
}

when (js && nodejs) {
	export class Hasher {
		_hash: NodeHash;
		_done: boolean;

		static create(algorithm: HashAlgorithm): Hasher {
			if (hashKind(algorithm) < 0 && !isExtAlg(algorithm)) {
				throw new Error(`createHash: could not start "${algorithm}"`);
			}
			return { _hash: nodeHashNew(algorithm), _done: false };
		}

		update<D extends ByteInput>(data: D): Hasher {
			if (!this._done) nodeHashUpdate(this._hash, nodeInput(data));
			return this;
		}

		digest(): Buffer {
			if (this._done) return new Buffer(0);
			this._done = true;
			return nodeHashDigest(this._hash);
		}
	}

	export class Hmac {
		_hash: NodeHash;
		_done: boolean;

		static create<K extends ByteInput>(algorithm: HashAlgorithm, key: K): Hmac {
			if (hashKind(algorithm) < 0 && !isExtAlg(algorithm)) {
				throw new Error(`createHmac: could not start "${algorithm}"`);
			}
			return { _hash: nodeHmacNew(algorithm, nodeInput(key)), _done: false };
		}

		update<D extends ByteInput>(data: D): Hmac {
			if (!this._done) nodeHashUpdate(this._hash, nodeInput(data));
			return this;
		}

		digest(): Buffer {
			if (this._done) return new Buffer(0);
			this._done = true;
			return nodeHashDigest(this._hash);
		}
	}
} else {
	export class Hasher {
		_ctx: HashState | Ripemd160State | Sha3State | Blake2sState;

		static create(algorithm: HashAlgorithm): Hasher {
			const kind = hashKind(algorithm);
			if (kind >= 0) return { _ctx: newHash(kind) };
			if (algorithm == "ripemd160") return { _ctx: newRipemd160() };
			if (algorithm == "blake2s") return { _ctx: newBlake2s(32, []) };
			const bits = sha3BitsOf(algorithm);
			if (bits < 0) {
				throw new Error(
					`createHash: could not start "${algorithm}"`,
				);
			}
			return { _ctx: newSha3(bits) };
		}

		update<D extends ByteInput>(data: D): Hasher {
			const ctx = this._ctx;
			if (ctx instanceof HashState) {
				if (ctx.finished) return this;
				updateHash(ctx, typeof data == "string" ? data.asBytes() : data);
			} else if (ctx instanceof Ripemd160State) {
				if (ctx.finished) return this;
				updateRipemd160(ctx, typeof data == "string" ? data.asBytes() : data);
			} else if (ctx instanceof Blake2sState) {
				if (ctx.finished) return this;
				const bytes = typeof data == "string" ? data.asBytes() : data;
				updateBlake2s(ctx, bytes, 0, bytes.length as int32);
			} else {
				if (ctx.finished) return this;
				updateSha3(ctx, typeof data == "string" ? data.asBytes() : data);
			}
			return this;
		}

		digest(): Buffer {
			const ctx = this._ctx;
			if (ctx instanceof HashState) {
				if (ctx.finished) return new Buffer(0);
				const out = new Buffer(ctx.outputSize);
				finishHashInto(ctx, out);
				wipeHashState(ctx);
				return out;
			} else if (ctx instanceof Ripemd160State) {
				if (ctx.finished) return new Buffer(0);
				const out = new Buffer(20);
				finishRipemd160Into(ctx, out);
				return out;
			} else if (ctx instanceof Blake2sState) {
				if (ctx.finished) return new Buffer(0);
				const out = new Buffer(32);
				finishBlake2sInto(ctx, out, 0);
				return out;
			} else {
				if (ctx.finished) return new Buffer(0);
				const sha3: Sha3State = ctx;
				const out = new Buffer(sha3.bits >> 3);
				finishSha3Into(sha3, out);
				return out;
			}
		}
	}

	export class Hmac {
		_ctx: HmacState | ExtHmacCtx;
		_done: boolean;

		static create<K extends ByteInput>(algorithm: HashAlgorithm, key: K): Hmac {
			const kind = hashKind(algorithm);
			if (kind < 0 && !isExtAlg(algorithm)) {
				throw new Error(
					`createHmac: could not start "${algorithm}"`,
				);
			}
			const secret = typeof key == "string" ? key.asBytes() : key;
			const ctx: HmacState | ExtHmacCtx = kind >= 0 ?
				newHmac(kind, secret) : newExtHmac(algorithm, secret);
			return { _ctx: ctx, _done: false };
		}

		update<D extends ByteInput>(data: D): Hmac {
			if (!this._done) {
				const ctx = this._ctx;
				if (ctx instanceof HmacState) {
					updateHmac(ctx, typeof data == "string" ? data.asBytes() : data);
				} else {
					updateExtHmac(ctx, typeof data == "string" ? data.asBytes() : data);
				}
			}
			return this;
		}

		digest(): Buffer {
			if (this._done) return new Buffer(0);
			this._done = true;
			const ctx = this._ctx;
			if (ctx instanceof HmacState) {
				const buf = new Buffer(ctx.inner.outputSize);
				finishHmacInto(ctx, buf);
				wipeHmac(ctx);
				return buf;
			}
			return finishExtHmac(ctx);
		}
	}
}

export function createHash(algorithm: HashAlgorithm): Hasher {
	return Hasher.create(algorithm);
}

export function createHmac<K extends ByteInput>(algorithm: HashAlgorithm, key: K): Hmac {
	return Hmac.create(algorithm, key);
}

export function getHashes(): HashAlgorithm[] {
	const all: HashAlgorithm[] = [
		"sha256", "sha512", "sha384", "sha224", "sha1", "md5",
		"ripemd160", "sha3-256", "sha3-384", "sha3-512", "sha3-224", "blake2s",
	];
	return all.filter(
		(name) => hashKind(name) >= 0 || isExtAlg(name),
	);
}

export function isHashSupported(algorithm: string): boolean {
	return hashKind(algorithm) >= 0 || isExtAlg(algorithm);
}

export function encodedHash(
	algorithm: string,
	data: string,
	encoding: string,
): string {
	const kind = hashKind(algorithm);
	if (kind >= 0) {
		const digest = hashOf(kind, data.asBytes().slice(0));
		return encoding == "base64"
			? digest.encodeBase64()
			: digest.encodeHex();
	}
	if (!isExtAlg(algorithm)) return "";
	const digest = extOneShot(algorithm, data.asBytes().slice(0));
	return encoding == "base64"
		? digest.encodeBase64()
		: digest.encodeHex();
}

export function base64String(data: string): string {
	return data.asBytes().encodeBase64();
}

// ===== Encoding =====

export function toHex<D extends ByteInput>(data: D): string {
	return encodeHex(typeof data == "string" ? data.asBytes() : data);
}

export function fromHex(hex: string): Result<Buffer, CryptoError> {
	const length = hex.decodedHexLength();
	const raw = new Buffer(length < 0 ? 0 : length as number);
	if (length < 0 || !hex.decodeHexInto(raw)) {
		return Result.err(
			invalidEncoding(
				"fromHex",
				"not an even-length hexadecimal string",
			),
		);
	}
	return Result.ok(raw);
}

export function toBase64<D extends ByteInput>(data: D): string {
	return encodeBase64(typeof data == "string" ? data.asBytes() : data);
}

export function fromBase64(b64: string): Result<Buffer, CryptoError> {
	if (b64.byteLength == 0) {
		return Result.ok(new Buffer(0));
	}
	const length = b64.decodedBase64Length();
	const raw = new Buffer(length < 0 ? 0 : length as number);
	if (length < 0 || !b64.decodeBase64Into(raw)) {
		return Result.err(
			invalidEncoding(
				"fromBase64",
				"not canonical padded base64",
			),
		);
	}
	return Result.ok(raw);
}
