import { Buffer } from "std/core/buffer";
import { ByteInput } from "std/core/buffer/bytes";
import { CryptoError, CryptoErrorKind, cryptoError } from "../errors";
import { bytesOf, wipeIfCopied, outputArray, outputBuffer } from "./bytes";
import {
	Blake2sState, newBlake2s, updateBlake2s, finishBlake2sInto, wipeBlake2s,
} from "./blake2s";

when (js && nodejs) {
	import { nodeDigest, nodeInput } from "./nodeCrypto";
}

export { CryptoError, CryptoErrorKind } from "../errors";

function badHashSize(hashSize: int32, operation: string): CryptoError | null {
	if (hashSize < 1 || hashSize > 32) {
		return cryptoError(
			CryptoErrorKind.InvalidInput, operation,
			`hashSize must be 1-32, got ${hashSize}`,
		);
	}
	return null;
}

export function blake2sSync<D extends ByteInput>(
	data: D,
	hashSize: int32 = 32,
): Result<Buffer, CryptoError> {
	when (js && nodejs) {
		if (hashSize == 32) return Result.ok(nodeDigest("blake2s", nodeInput(data)));
	}
	const bad = badHashSize(hashSize, "blake2s");
	if (bad != null) return Result.err(bad);
	const state = newBlake2s(hashSize, []);
	const bytes = typeof data == "string" ? data.asBytes() : data;
	updateBlake2s(state, bytes, 0, bytes.length as int32);
	return Result.ok(digestOf(state));
}

function digestOf(state: Blake2sState): Buffer {
	const out = outputArray(state.outputSize);
	finishBlake2sInto(state, out, 0);
	return outputBuffer(out);
}

export function blake2sKeyedSync<D extends ByteInput, K extends ByteInput>(
	keyBytes: D,
	data: K,
	hashSize: int32 = 32,
): Result<Buffer, CryptoError> {
	const key = bytesOf(keyBytes);
	if (key.length < 1 || key.length > 32) {
		wipeIfCopied(keyBytes, key);
		return Result.err(cryptoError(
			CryptoErrorKind.InvalidKey, "blake2sKeyed", "key must be 1-32 bytes",
		));
	}
	const bad = badHashSize(hashSize, "blake2sKeyed");
	if (bad != null) {
		wipeIfCopied(keyBytes, key);
		return Result.err(bad);
	}
	const state = newBlake2s(hashSize, key);
	wipeIfCopied(keyBytes, key);
	const bytes = typeof data == "string" ? data.asBytes() : data;
	updateBlake2s(state, bytes, 0, bytes.length as int32);
	return Result.ok(digestOf(state));
}

export function blake2s<D extends ByteInput>(
	data: D,
	hashSize: int32 = 32,
): Promise<Result<Buffer, CryptoError>> {
	return Promise.resolve(blake2sSync(data, hashSize));
}

export function blake2sKeyed<D extends ByteInput, K extends ByteInput>(
	keyBytes: D,
	data: K,
	hashSize: int32 = 32,
): Promise<Result<Buffer, CryptoError>> {
	return Promise.resolve(blake2sKeyedSync(keyBytes, data, hashSize));
}

export class Blake2s {
	_state: Blake2sState;

	update<D extends ByteInput>(data: D): Blake2s {
		if (this._state.finished) {
			throw new Error("Blake2s.update: the hasher already produced its digest");
		}
		const bytes = (typeof data == "string" ? data.asBytes() : data);
		updateBlake2s(this._state, bytes, 0, bytes.length as int32);
		return this;
	}

	digest(): Buffer {
		if (this._state.finished) {
			throw new Error("Blake2s.digest: the hasher already produced its digest");
		}
		return digestOf(this._state);
	}

	onDestroy(): void {
		wipeBlake2s(this._state);
	}
}

export function createBlake2s(
	hashSize: int32 = 32,
): Result<Blake2s, CryptoError> {
	const bad = badHashSize(hashSize, "createBlake2s");
	if (bad != null) return Result.err(bad);
	return Result.ok({ _state: newBlake2s(hashSize, []) });
}
