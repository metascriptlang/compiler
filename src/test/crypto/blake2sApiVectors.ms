import {
	blake2sSync, blake2sKeyedSync, createBlake2s,
	blake2s, blake2sKeyed,
} from "std/crypto/blake2s";
import {
	createHash, createHmac, digestSync, getHashes, hkdfSync, hmacSync, isHashSupported, pbkdf2Sync, CryptoError, CryptoErrorKind,
} from "std/crypto";
import { encodeHex, decodeHex } from "std/core/encoding";

when (c) {
	import { Blake2sState } from "std/crypto/pure/blake2s";
}

function pattern(length: int32): uint8[] {
	const bytes = new Array<uint8>(length);
	for (let i: int32 = 0; i < length; i++) bytes[i] = (i & 255) as uint8;
	return bytes;
}

function must<T>(sink result: Result<T, CryptoError>): T {
	if (!result.ok) throw new Error(result.error.message);
	return result.value;
}

function hex(text: string): uint8[] {
	return text.decodeHex().slice(0);
}

test "public Blake2s RFC 7693 appendix B abc and empty" {
	assert must(blake2sSync("abc")).encodeHex() ==
		"508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982";
	assert must(blake2sSync("")).encodeHex() ==
		"69217a3079908094e11121d042354a7c1f55b6482ca1a51e1b250dfd1ed0eef9";
	assert must(digestSync("blake2s", "abc")).encodeHex() ==
		"508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982";
}

test "public Blake2s keyed KAT rows at lengths 0 1 63 64 65 255" {
	const key = pattern(32);
	const expected = [
		"48a8997da407876b3d79c0d92325ad3b89cbb754d86ab71aee047ad345fd2c49",
		"40d15fee7c328830166ac3f918650f807e7e01e177258cdc0a39b11f598066f1",
		"c65382513f07460da39833cb666c5ed82e61b9e998f4b0c4287cee56c3cc9bcd",
		"8975b0577fd35566d750b362b0897a26c399136df07bababbde6203ff2954ed4",
		"21fe0ceb0052be7fb0f004187cacd7de67fa6eb0938d927677f2398c132317a8",
		"3fb735061abc519dfe979e54c1ee5bfad0a9d858b3315bad34bde999efd724dd",
	];
	const lengths = [0, 1, 63, 64, 65, 255] as int32[];
	for (let i = 0; i < 6; i++) {
		assert must(blake2sKeyedSync(key, pattern(lengths[i]))).encodeHex() == expected[i];
	}
}

test "public Blake2s keyed 128-bit MAC and one-byte output" {
	assert must(blake2sKeyedSync(pattern(32), "abc", 16)).encodeHex() == "61ba5f165c194692e09d12520cc4c74a";
	assert must(blake2sSync("abc", 16)).encodeHex() == "aa4938119b1dc7b87cbad0ffd200d0ae";
	assert must(blake2sSync("abc", 1)).encodeHex() == "0d";
}

test "public Blake2s streaming matches one-shot at every output size and block edge" {
	const bytes = pattern(129);
	for (let size: int32 = 1; size <= 32; size++) {
		const expected = must(blake2sSync(bytes, size));
		const hash = must(createBlake2s(size));
		hash.update(bytes.slice(0, 63)).update(bytes.slice(63));
		const digest = hash.digest();
		assert digest.length == size;
		assert digest.encodeHex() == expected.encodeHex();
	}
	assert must(blake2sSync(pattern(1000))).encodeHex() ==
		"b5f9d7799111edafc9326fbf667be98140b5e20ce5e151793c59125bf654ac18";
}

test "public Blake2s async forms match the sync forms for UTF8 and binary input" {
	const text = "hé\0😀";
	const bytes = [104, 195, 169, 0, 240, 159, 152, 128] as uint8[];
	assert must(await blake2s(text)).encodeHex() == must(blake2sSync(bytes)).encodeHex();
	const key = "é".repeat(16);
	assert must(await blake2sKeyed(key, text, 24)).encodeHex() ==
		must(blake2sKeyedSync(key, bytes, 24)).encodeHex();
	assert !(await blake2s(text, 0)).ok;
	assert !(await blake2sKeyed("", text)).ok;
}

test "public Blake2s refuses a bad output size or key length by kind and operation" {
	for (const size of [-2147483648, -1, 0, 33, 64, 2147483647] as int32[]) {
		const plain = blake2sSync("abc", size);
		const keyed = blake2sKeyedSync("key", "abc", size);
		const stream = createBlake2s(size);
		assert !plain.ok && plain.error.kind == CryptoErrorKind.InvalidInput;
		assert !keyed.ok && keyed.error.kind == CryptoErrorKind.InvalidInput;
		assert !stream.ok && stream.error.kind == CryptoErrorKind.InvalidInput;
		assert plain.error.operation == "blake2s";
		assert keyed.error.operation == "blake2sKeyed";
	}
	const empty = blake2sKeyedSync("", "abc", 0);
	assert !empty.ok && empty.error.kind == CryptoErrorKind.InvalidKey;
	assert blake2sKeyedSync(pattern(1), "").ok;
	assert blake2sKeyedSync(pattern(32), "").ok;
	assert !blake2sKeyedSync(pattern(33), "").ok;
	assert blake2sKeyedSync("é".repeat(16), "").ok;
	assert !blake2sKeyedSync("é".repeat(17), "").ok;
}

test "public Blake2s consumed hasher is cleared and cannot be reused" {
	const hash = must(createBlake2s()).update("secret\0message");
	const state = hash._state;
	const digest = hash.digest();
	const expected = digest.encodeHex();
	assert state.finished;
	for (const word of state.h) assert word == 0;
	for (const byte of state.block) assert byte == 0;
	let digestError = "";
	let updateError = "";
	try { hash.digest(); } catch (error) { digestError = error.message; }
	try { hash.update("more"); } catch (error) { updateError = error.message; }
	assert digestError == "Blake2s.digest: the hasher already produced its digest";
	assert updateError == "Blake2s.update: the hasher already produced its digest";
	assert digest.encodeHex() == expected;
}

when (c) {
	test "public Blake2s native destruction finalises an abandoned hasher" {
		const state = abandoned();
		for (const word of state.h) assert word == 0;
		for (const byte of state.block) assert byte == 0;
	}

	function abandoned(): Blake2sState {
		const hash = must(createBlake2s()).update("unfinished secret");
		const state = hash._state;
		return state;
	}
}

test "HashAlgorithm blake2s is listed and supported" {
	assert isHashSupported("blake2s");
	assert getHashes().includes("blake2s");
}

test "HashAlgorithm blake2s streaming hasher matches the one-shot digest" {
	const h = createHash("blake2s");
	h.update("a").update("bc");
	assert h.digest().encodeHex() == "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982";
	assert h.digest().length == 0;
}

test "HMAC-BLAKE2s agrees with an independent implementation at every key length edge" {
	assert must(hmacSync("blake2s", "chaining-key", "input")).encodeHex() ==
		"922b6ec0fc4fe7e5906094e9cd56e78d0b732630ef9287d9ad0853a5c36c37ee";
	assert must(hmacSync("blake2s", "", "")).encodeHex() ==
		"eaf4bb25938f4d20e72656bbbc7a9bf63c0c18537333c35bdb67db1402661acd";
	assert must(hmacSync("blake2s", pattern(64), "abc")).encodeHex() ==
		"3a0ef09eac123871fb79852ec512086d013abff437bd68ca03630932bd6ba81f";
	assert must(hmacSync("blake2s", pattern(65), "abc")).encodeHex() ==
		"44d87b3939dec16bc76cbd83e3982ac0a4eafab8a5b87c8c2adbd0da7d5c9695";
	assert must(hmacSync("blake2s", pattern(100), "abc")).encodeHex() ==
		"c1b751501db12b753069a918627b623179be55c8cc7ca5c4e14bdf32274ac656";
}

test "streaming HMAC-BLAKE2s matches the one-shot MAC" {
	const mac = createHmac("blake2s", "chaining-key");
	mac.update("in").update("put");
	assert mac.digest().encodeHex() == "922b6ec0fc4fe7e5906094e9cd56e78d0b732630ef9287d9ad0853a5c36c37ee";
}

function kdf(keyHex: string, inputHex: string, count: int32): string {
	return encodeHex(must(hkdfSync("blake2s", hex(inputHex), hex(keyHex), [] as uint8[], 32 * count)));
}

test "HKDF over BLAKE2s gives the KDF1 KDF2 KDF3 outputs of the WireGuard test vectors" {
	assert kdf("746573742d6b6579", "746573742d696e707574", 3) ==
		"6f0e5ad38daba1bea8a0d213688736f19763239305e0f58aba697f9ffc41c633" +
		"df1194df20802a4fe594cde27e92991c8cae66c366e8106aaa937a55fa371e8a" +
		"fac6e2745a325f5dc5d11a5b165aad08b0ada28e7b4e666b7c077934a4d76c24";
	assert kdf("776972656775617264", "776972656775617264", 3) ==
		"491d43bbfdaa8750aaf535e334ecbfe5129967cd64635101c566d4caefda96e8" +
		"1e71a379baefd8a79aa4662212fcafe19a23e2b609a3db7d6bcba8f560e3d25f" +
		"31e1ae48bddfbe5de38f295e5452b1909a1b4e38e183926af3780b0c1e1f0160";
	assert kdf("", "", 3) ==
		"8387b46bf43eccfcf349552a095d8315c4055beb90208fb1be23b894bc2ed5d0" +
		"58a0e5f6faefccf4807bff1f05fa8a9217945762040bcec2f4b4a62bdfe0e86e" +
		"0ce6ea98ec548f8e281e93e32db65621c45eb18dc6f0a7ad94178610a2f7338e";
	assert kdf("746573742d6b6579", "746573742d696e707574", 1) ==
		"6f0e5ad38daba1bea8a0d213688736f19763239305e0f58aba697f9ffc41c633";
}

test "HKDF over BLAKE2s with info and a partial last block, and its length limit" {
	assert must(hkdfSync("blake2s", "ikm", "salt", "info", 42)).encodeHex() ==
		"5b429114d70756a16527934cce271d75eff53ce211f8577fe4e7c5ce0f4b23f2bc69483d2a6a940494ed";
	assert must(hkdfSync("blake2s", "ikm", "", "", 70)).encodeHex() ==
		"1e6a28f02837dd76d9cf5f4ab937b7a7125617309478950021410d018e1a0467cb09ea6bbb223bfa4f66d65af122a5848072e951dcd243c0814ea6f446c2396b833bb4c545a7";
	assert hkdfSync("blake2s", "ikm", "", "", 255 * 32).ok;
	const over = hkdfSync("blake2s", "ikm", "", "", 255 * 32 + 1);
	assert !over.ok && over.error.kind == CryptoErrorKind.InvalidInput;
}

test "PBKDF2 accepts blake2s through the same dispatch as the other hashes" {
	assert must(pbkdf2Sync("pw", "salt", 3, 40, "blake2s")).encodeHex() ==
		"e58fc154da8b4ed854821c83557c3b2b2135b8246c3f79ea2db33021b99953095f35a46f2fb2609e";
}
