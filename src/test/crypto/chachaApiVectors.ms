import {
	ChaChaKey, sealSync, openSync, seal, open,
} from "std/crypto/pure/chachaNative";
import { CryptoError, CryptoErrorKind } from "std/crypto/errors";
import { encodeHex, decodeHex } from "std/core/encoding";
import { readFile } from "std/fs";
import {
	JsonKind, asInt32, asString, at, getDynamicField, length, parseJson,
} from "std/core/json";

import {
	ChaChaKey as PublicKey,
	sealIetfWithNonceSync, openIetfWithNonceSync, sealIetfWithNonce, openIetfWithNonce,
	sealXChaChaWithNonceSync, openXChaChaWithNonceSync, sealXChaChaWithNonce, openXChaChaWithNonce,
} from "std/crypto/chacha20";

when (c) {
	import {
		ChaChaKey as NativeKey,
		sealSync as nativeSeal,
		openSync as nativeOpen,
	} from "./oracle/chacha20";
}

function pattern(length: int32): uint8[] {
	const bytes = new Array<uint8>(length);
	for (let i: int32 = 0; i < length; i++) {
		bytes[i] = ((i * 37 + 11) & 255) as uint8;
	}
	return bytes;
}

function must<T>(sink result: Result<T, CryptoError>): T {
	if (!result.ok) throw new Error(result.error.message);
	return result.value;
}

test "private ChaCha API opens or rejects every pinned Wycheproof wire blob" {
	const text = readFile(
		"std/crypto/test/vectors/xchacha20_poly1305_test.json",
	);
	assert text.ok;
	const parsed = parseJson(text.value);
	assert parsed.ok;
	const groups = parsed.value.getDynamicField("testGroups");
	assert groups.kind == JsonKind.Array;
	let valid = 0;
	let invalid = 0;
	let malformedNonce = 0;
	for (let g = 0; g < groups.length(); g++) {
		const tests = groups.at(g).getDynamicField("tests");
		assert tests.kind == JsonKind.Array;
		for (let t = 0; t < tests.length(); t++) {
			const vector = tests.at(t);
			const category = vector.getDynamicField("result").asString();
			assert category == "valid" || category == "invalid";
			const nonce = vector.getDynamicField("iv").asString();
			const wireHex = nonce +
				vector.getDynamicField("ct").asString() +
				vector.getDynamicField("tag").asString();
			const wire = wireHex.decodeHex();
			const key = must(ChaChaKey.import(
				vector.getDynamicField("key").asString().decodeHex(),
			));
			const opened = openSync(key, wire,
				vector.getDynamicField("aad").asString().decodeHex());
			const id = vector.getDynamicField("tcId").asInt32();
			if (category == "valid") {
				assert nonce.length == 48;
				assert opened.ok, `XChaCha tcId ${id}`;
				assert opened.value.encodeHex() ==
					vector.getDynamicField("msg").asString(),
					`XChaCha plaintext tcId ${id}`;
				valid++;
			} else {
				assert !opened.ok, `XChaCha accepted tcId ${id}`;
				invalid++;
				if (nonce.length != 48) malformedNonce++;
			}
			assert wire.encodeHex() == wireHex;
		}
	}
	assert valid == 246 && invalid == 69 && malformedNonce == 9;
	assert valid + invalid ==
		parsed.value.getDynamicField("numberOfTests").asInt32();
}

test "private ChaCha API keeps nonce ciphertext and tag wire format" {
	const key = must(ChaChaKey.import(new Array<uint8>(32)));
	const sealed = must(sealSync(key, "hé\0😀", "aad"));
	assert sealed.length == 48;
	assert must(openSync(key, sealed, "aad")).encodeHex() ==
		"68c3a900f09f9880";
	sealed[sealed.length - 1] = (sealed[sealed.length - 1] ^ 1) as uint8;
	const forged = openSync(key, sealed, "aad");
	assert !forged.ok && forged.error.kind ==
		CryptoErrorKind.AuthenticationFailed;
}

test "private ChaCha API requires exactly 32 UTF8 key bytes" {
	for (const length of [0, 1, 31, 33, 64] as int32[]) {
		const result = ChaChaKey.import(pattern(length));
		assert !result.ok && result.error.kind == CryptoErrorKind.InvalidKey;
		assert result.error.operation == "ChaChaKey.import";
	}
	assert ChaChaKey.import("é".repeat(16)).ok;
	assert !ChaChaKey.import("é".repeat(32)).ok;
}

test "private ChaCha API refuses short blobs and mismatched AAD" {
	const key = must(ChaChaKey.import(pattern(32)));
	for (const length of [0, 1, 23, 24, 39] as int32[]) {
		const result = openSync(key, pattern(length));
		assert !result.ok && result.error.kind == CryptoErrorKind.InvalidInput;
		assert result.error.operation == "open";
	}
	const sealed = must(sealSync(key, "", "hé\0😀"));
	assert sealed.length == 40;
	assert must(openSync(key, sealed, "hé\0😀")).length == 0;
	const wrong = openSync(key, sealed, "hé\0😁");
	const missing = openSync(key, sealed);
	assert !wrong.ok && wrong.error.kind == CryptoErrorKind.AuthenticationFailed;
	assert !missing.ok && missing.error.kind == CryptoErrorKind.AuthenticationFailed;
	const otherKey = must(ChaChaKey.import(new Array<uint8>(32)));
	assert !openSync(otherKey, sealed, "hé\0😀").ok;
}

test "private ChaCha API owns imported keys and copies each export" {
	const caller = pattern(32);
	const expected = caller.encodeHex();
	const key = must(ChaChaKey.import(caller));
	caller[0] = (caller[0] ^ 255) as uint8;
	assert key.exportRaw().encodeHex() == expected;
	const exported = key.exportRaw();
	exported[0] = (exported[0] ^ 255) as uint8;
	assert key.exportRaw().encodeHex() == expected;
	const generated = must(ChaChaKey.generate());
	assert generated.exportRaw().length == 32;
	assert must(openSync(generated, must(sealSync(generated, "")))).length == 0;
}

test "private ChaCha API preserves binary owners at block edges" {
	const callerKey = pattern(32);
	const keyBefore = callerKey.encodeHex();
	const key = must(ChaChaKey.import(callerKey));
	const aad = pattern(17);
	const aadBefore = aad.encodeHex();
	for (const length of [0, 1, 15, 16, 17, 63, 64, 65,
		127, 128, 129, 4096] as int32[]) {
		const plain = pattern(length);
		const expected = plain.encodeHex();
		const sealed = must(sealSync(key, plain, aad));
		const sealedBefore = sealed.encodeHex();
		assert sealed.length == length + 40;
		assert must(openSync(key, sealed, aad)).encodeHex() == expected;
		assert sealed.encodeHex() == sealedBefore;
		assert plain.encodeHex() == expected;
	}
	assert callerKey.encodeHex() == keyBefore;
	assert aad.encodeHex() == aadBefore;
	const first = must(sealSync(key, "same"));
	const second = must(sealSync(key, "same"));
	assert first.slice(0, 24).encodeHex() != second.slice(0, 24).encodeHex();
	assert must(openSync(key, first)).toString() == "same";
}

test "private ChaCha API async and sync consumers interoperate" {
	const key = must(ChaChaKey.import(pattern(32)));
	const text = "hé\0😀";
	const expected = "68c3a900f09f9880";
	assert must(openSync(key, must(await seal(key, text)))).encodeHex() == expected;
	assert must(await open(key, must(sealSync(key, text)))).encodeHex() == expected;
	const sealed = must(await seal(key, text, "aad"));
	assert must(await open(key, sealed, "aad")).encodeHex() == expected;
	const bad = await open(key, sealed, "bad");
	assert !bad.ok && bad.error.kind == CryptoErrorKind.AuthenticationFailed;
	const short = await open(key, pattern(39));
	assert !short.ok && short.error.kind == CryptoErrorKind.InvalidInput;
}

when (c) {
	test "private ChaCha API interoperates with native wire buffers" {
		const raw = pattern(32);
		const key = must(ChaChaKey.import(raw));
		const native = must(NativeKey.import(raw));
		for (const length of [0, 1, 63, 64, 65, 4096] as int32[]) {
			const plain = pattern(length);
			const expected = plain.encodeHex();
			const aad = "hé\0😀";
			assert must(nativeOpen(native, must(sealSync(key, plain, aad)), aad))
				.encodeHex() == expected;
			assert must(openSync(key, must(nativeSeal(native, plain, aad)), aad))
				.encodeHex() == expected;
		}
	}

	function consumeKey(sink key: ChaChaKey): void {}

	test "private ChaCha API native destruction clears cached key words" {
		const caller = pattern(32);
		const expected = caller.encodeHex();
		const key = must(ChaChaKey.import(caller));
		const words = key._words;
		consumeKey(move key);
		for (const word of words) assert word == 0;
		assert caller.encodeHex() == expected;
	}
}

const rfcPlain = "4c616469657320616e642047656e746c656d656e206f662074686520636c617373206f66202739393a204966204920636f756c64206f6666657220796f75206f6e6c79206f6e652074697020666f7220746865206675747572652c2073756e73637265656e20776f756c642062652069742e";
const rfcKey = "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f";
const rfcAad = "50515253c0c1c2c3c4c5c6c7";
const rfcSealed = "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b61161ae10b594f09e26a7e902ecbd0600691";
const draftSealed = "bd6d179d3e83d43b9576579493c0e939572a1700252bfaccbed2902c21396cbb731c7f1b0b4aa6440bf3a82f4eda7e39ae64c6708c54c216cb96b72e1213b4522f8c9ba40db5d945b11b69b982c1bb9e3f3fac2bc369488f76b2383565d3fff921f9664c97637da9768812f615c68b13b52ec0875924c1c7987947deafd8780acf49";

test "public ChaCha caller-nonce IETF seals and opens RFC 8439 2.8.2 byte-exact" {
	const key = must(PublicKey.import(rfcKey.decodeHex()));
	const nonce = "070000004041424344454647".decodeHex();
	const sealed = must(sealIetfWithNonceSync(key, nonce, rfcPlain.decodeHex(), rfcAad.decodeHex()));
	assert sealed.encodeHex() == rfcSealed;
	assert must(openIetfWithNonceSync(key, nonce, sealed, rfcAad.decodeHex())).encodeHex() == rfcPlain;
	assert must(await sealIetfWithNonce(key, nonce, rfcPlain.decodeHex(), rfcAad.decodeHex())).encodeHex() == rfcSealed;
	assert must(await openIetfWithNonce(key, nonce, sealed, rfcAad.decodeHex())).encodeHex() == rfcPlain;
}

test "public ChaCha caller-nonce XChaCha seals and opens draft-irtf-cfrg-xchacha A.3.1 byte-exact" {
	const key = must(PublicKey.import(rfcKey.decodeHex()));
	const nonce = "404142434445464748494a4b4c4d4e4f5051525354555657".decodeHex();
	const sealed = must(sealXChaChaWithNonceSync(key, nonce, rfcPlain.decodeHex(), rfcAad.decodeHex()));
	assert sealed.encodeHex() == draftSealed;
	assert must(openXChaChaWithNonceSync(key, nonce, sealed, rfcAad.decodeHex())).encodeHex() == rfcPlain;
	assert must(await sealXChaChaWithNonce(key, nonce, rfcPlain.decodeHex(), rfcAad.decodeHex())).encodeHex() == draftSealed;
	assert must(await openXChaChaWithNonce(key, nonce, sealed, rfcAad.decodeHex())).encodeHex() == rfcPlain;
}

test "public ChaCha caller-nonce forms take string and buffer inputs alike" {
	const key = must(PublicKey.import(rfcKey.decodeHex()));
	const nonce = "ab".repeat(12).decodeHex();
	const fromString = must(sealIetfWithNonceSync(key, nonce, "hé\0😀", "aad"));
	const fromBytes = must(sealIetfWithNonceSync(key, nonce, "hé\0😀".asBytes(), "aad".asBytes()));
	assert fromString.encodeHex() == fromBytes.encodeHex();
	assert fromString.length == 8 + 16;
	assert must(openIetfWithNonceSync(key, nonce, fromString, "aad")).encodeHex() == "68c3a900f09f9880";
}

test "public ChaCha caller-nonce forms refuse a wrong-length nonce as InvalidInput" {
	const key = must(PublicKey.import(rfcKey.decodeHex()));
	const ietf = must(sealIetfWithNonceSync(key, new Array<uint8>(12), "x"));
	const long = must(sealXChaChaWithNonceSync(key, new Array<uint8>(24), "x"));
	for (const length of [0, 11, 13, 23, 24, 25] as int32[]) {
		const bad = new Array<uint8>(length);
		if (length != 12) {
			const sealed = sealIetfWithNonceSync(key, bad, "x");
			const opened = openIetfWithNonceSync(key, bad, ietf);
			assert !sealed.ok && sealed.error.kind == CryptoErrorKind.InvalidInput;
			assert !opened.ok && opened.error.kind == CryptoErrorKind.InvalidInput;
		}
		if (length != 24) {
			const sealed = sealXChaChaWithNonceSync(key, bad, "x");
			const opened = openXChaChaWithNonceSync(key, bad, long);
			assert !sealed.ok && sealed.error.kind == CryptoErrorKind.InvalidInput;
			assert !opened.ok && opened.error.kind == CryptoErrorKind.InvalidInput;
		}
	}
	const asyncBad = await sealXChaChaWithNonce(key, new Array<uint8>(12), "x");
	assert !asyncBad.ok && asyncBad.error.kind == CryptoErrorKind.InvalidInput;
}

test "public ChaCha caller-nonce open fails on a tampered tag, body, aad, nonce and short blob" {
	const key = must(PublicKey.import(rfcKey.decodeHex()));
	const ietfNonce = new Array<uint8>(12);
	const xNonce = new Array<uint8>(24);
	const ietf = must(sealIetfWithNonceSync(key, ietfNonce, "payload", "aad"));
	const long = must(sealXChaChaWithNonceSync(key, xNonce, "payload", "aad"));
	for (const index of [0, (ietf.length as int32) - 1] as int32[]) {
		const copy = ietf.slice(0, ietf.length);
		copy[index] = (copy[index] ^ 1) as uint8;
		const forged = openIetfWithNonceSync(key, ietfNonce, copy, "aad");
		assert !forged.ok && forged.error.kind == CryptoErrorKind.AuthenticationFailed;
		const copyX = long.slice(0, long.length);
		copyX[index] = (copyX[index] ^ 1) as uint8;
		const forgedX = openXChaChaWithNonceSync(key, xNonce, copyX, "aad");
		assert !forgedX.ok && forgedX.error.kind == CryptoErrorKind.AuthenticationFailed;
	}
	assert !openIetfWithNonceSync(key, ietfNonce, ietf, "bad").ok;
	assert !openXChaChaWithNonceSync(key, xNonce, long, "bad").ok;
	const otherNonce = new Array<uint8>(12);
	otherNonce[0] = 1;
	assert !openIetfWithNonceSync(key, otherNonce, ietf, "aad").ok;
	const short = openIetfWithNonceSync(key, ietfNonce, pattern(15));
	assert !short.ok && short.error.kind == CryptoErrorKind.InvalidInput;
}

test "public ChaCha caller-nonce round trips an empty message and empty aad on both constructions" {
	const key = must(PublicKey.import(pattern(32)));
	const ietf = must(sealIetfWithNonceSync(key, new Array<uint8>(12), ""));
	const long = must(sealXChaChaWithNonceSync(key, new Array<uint8>(24), ""));
	assert ietf.length == 16 && long.length == 16;
	assert must(openIetfWithNonceSync(key, new Array<uint8>(12), ietf)).length == 0;
	assert must(openXChaChaWithNonceSync(key, new Array<uint8>(24), long)).length == 0;
	assert ietf.encodeHex() != long.encodeHex();
}

test "public ChaCha caller-nonce round trips at block edges and leaves its inputs unchanged" {
	const key = must(PublicKey.import(pattern(32)));
	const aad = pattern(17);
	const ietfNonce = pattern(12);
	const xNonce = pattern(24);
	for (const length of [1, 15, 16, 17, 63, 64, 65, 129, 4096] as int32[]) {
		const plain = pattern(length);
		const expected = plain.encodeHex();
		const ietf = must(sealIetfWithNonceSync(key, ietfNonce, plain, aad));
		const long = must(sealXChaChaWithNonceSync(key, xNonce, plain, aad));
		assert ietf.length == length + 16 && long.length == length + 16;
		assert must(openIetfWithNonceSync(key, ietfNonce, ietf, aad)).encodeHex() == expected;
		assert must(openXChaChaWithNonceSync(key, xNonce, long, aad)).encodeHex() == expected;
		assert plain.encodeHex() == expected;
	}
	assert ietfNonce.encodeHex() == pattern(12).encodeHex();
	assert xNonce.encodeHex() == pattern(24).encodeHex();
}
