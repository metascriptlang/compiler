import { newBlake2s, updateBlake2s, finishBlake2s, blake2sOf, wipeBlake2s } from "./blake2s";
import { encodeHex, decodeHex } from "../../core/encoding";

const noKey = new Array<uint8>(0);

function katKey(): uint8[] {
	const k = new Array<uint8>(32);
	for (let i = 0; i < 32; i++) k[i] = i as uint8;
	return k;
}

function seqBytes(n: int32): uint8[] {
	const b = new Array<uint8>(n);
	for (let i = 0; i < n; i++) b[i] = (i & 0xff) as uint8;
	return b;
}

test "BLAKE2s-256 RFC 7693 appendix B abc" {
	assert blake2sOf(32, noKey, "616263".decodeHex()).encodeHex()
		== "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982";
}

test "BLAKE2s-256 unkeyed empty" {
	assert blake2sOf(32, noKey, noKey).encodeHex()
		== "69217a3079908094e11121d042354a7c1f55b6482ca1a51e1b250dfd1ed0eef9";
}

test "BLAKE2s-256 unkeyed 64 and 65 bytes 0x00.. at the block edge" {
	assert blake2sOf(32, noKey, seqBytes(64)).encodeHex()
		== "56f34e8b96557e90c1f24b52d0c89d51086acf1b00f634cf1dde9233b8eaaa3e";
	assert blake2sOf(32, noKey, seqBytes(65)).encodeHex()
		== "1b53ee94aaf34e4b159d48de352c7f0661d0a40edff95a0b1639b4090e974472";
}

test "BLAKE2s-256 unkeyed 1000 bytes" {
	assert blake2sOf(32, noKey, seqBytes(1000)).encodeHex()
		== "b5f9d7799111edafc9326fbf667be98140b5e20ce5e151793c59125bf654ac18";
}

test "BLAKE2s output lengths 16 and 8 bits and 1 byte are parameters of the hash, not a truncation" {
	assert blake2sOf(16, noKey, "616263".decodeHex()).encodeHex() == "aa4938119b1dc7b87cbad0ffd200d0ae";
	assert blake2sOf(1, noKey, "616263".decodeHex()).encodeHex() == "0d";
	assert blake2sOf(8, "6b".decodeHex(), "616263".decodeHex()).encodeHex() == "dc16049ccdf930f7";
}

// katKey() = 0x00..0x1f; rows of the official blake2s-kat.txt (github.com/BLAKE2/BLAKE2 testvectors), input 0x00..(n-1)

test "BLAKE2s-256 keyed KAT length 0" {
	assert blake2sOf(32, katKey(), noKey).encodeHex()
		== "48a8997da407876b3d79c0d92325ad3b89cbb754d86ab71aee047ad345fd2c49";
}

test "BLAKE2s-256 keyed KAT length 1" {
	assert blake2sOf(32, katKey(), seqBytes(1)).encodeHex()
		== "40d15fee7c328830166ac3f918650f807e7e01e177258cdc0a39b11f598066f1";
}

test "BLAKE2s-256 keyed KAT length 63" {
	assert blake2sOf(32, katKey(), seqBytes(63)).encodeHex()
		== "c65382513f07460da39833cb666c5ed82e61b9e998f4b0c4287cee56c3cc9bcd";
}

test "BLAKE2s-256 keyed KAT length 64 one full block behind the key block" {
	assert blake2sOf(32, katKey(), seqBytes(64)).encodeHex()
		== "8975b0577fd35566d750b362b0897a26c399136df07bababbde6203ff2954ed4";
}

test "BLAKE2s-256 keyed KAT length 65" {
	assert blake2sOf(32, katKey(), seqBytes(65)).encodeHex()
		== "21fe0ceb0052be7fb0f004187cacd7de67fa6eb0938d927677f2398c132317a8";
}

test "BLAKE2s-256 keyed KAT length 255" {
	assert blake2sOf(32, katKey(), seqBytes(255)).encodeHex()
		== "3fb735061abc519dfe979e54c1ee5bfad0a9d858b3315bad34bde999efd724dd";
}

test "BLAKE2s-256 keyed 1000 bytes and keyed BLAKE2s-128 with a 32-byte key" {
	assert blake2sOf(32, katKey(), seqBytes(1000)).encodeHex()
		== "5754feae2a6eefffae7d7c689f2405d1ec46c7e48a9c6187e71c5421a757b95d";
	assert blake2sOf(16, katKey(), "616263".decodeHex()).encodeHex()
		== "61ba5f165c194692e09d12520cc4c74a";
}

test "BLAKE2s keyed with a one-byte key" {
	assert blake2sOf(32, "01".decodeHex(), "616263".decodeHex()).encodeHex()
		== "cf4ef70bd09e3929fbe666696b3db1827a4f13370ac1c4ffc128e17aeaf23843";
}

test "streaming abc in three 1-byte updates matches one-shot" {
	const abc = "616263".decodeHex();
	const s = newBlake2s(32, noKey);
	updateBlake2s(s, abc, 0, 1);
	updateBlake2s(s, abc, 1, 1);
	updateBlake2s(s, abc, 2, 1);
	assert finishBlake2s(s).encodeHex()
		== "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982";
}

test "streaming keyed 65 bytes split at 64 and 1 matches the KAT" {
	const data = seqBytes(65);
	const s = newBlake2s(32, katKey());
	updateBlake2s(s, data, 0, 64);
	updateBlake2s(s, data, 64, 1);
	assert finishBlake2s(s).encodeHex()
		== "21fe0ceb0052be7fb0f004187cacd7de67fa6eb0938d927677f2398c132317a8";
}

test "streaming 1000 bytes in uneven slices matches one-shot" {
	const data = seqBytes(1000);
	const s = newBlake2s(32, noKey);
	updateBlake2s(s, data, 0, 7);
	updateBlake2s(s, data, 7, 57);
	updateBlake2s(s, data, 64, 0);
	updateBlake2s(s, data, 64, 200);
	updateBlake2s(s, data, 264, 736);
	assert finishBlake2s(s).encodeHex()
		== "b5f9d7799111edafc9326fbf667be98140b5e20ce5e151793c59125bf654ac18";
}

test "finished flag is clear before and set after finishBlake2s" {
	const s = newBlake2s(32, noKey);
	assert !s.finished;
	updateBlake2s(s, "616263".decodeHex(), 0, 3);
	assert !s.finished;
	finishBlake2s(s);
	assert s.finished;
}

function updateRefused(off: int32, length: int32): boolean {
	const s = newBlake2s(32, noKey);
	try {
		updateBlake2s(s, "616263".decodeHex(), off, length);
	} catch (e) {
		return true;
	}
	return false;
}

test "updateBlake2s refuses a negative or out-of-range slice" {
	assert updateRefused(-1, 1);
	assert updateRefused(0, -1);
	assert updateRefused(2, 2);
	assert !updateRefused(3, 0);
}

test "a finished state refuses another update" {
	const s = newBlake2s(32, noKey);
	finishBlake2s(s);
	let refused = false;
	try {
		updateBlake2s(s, "616263".decodeHex(), 0, 3);
	} catch (e) {
		refused = true;
	}
	assert refused;
}

test "wipeBlake2s zeroes the chaining words, the working words and the pending block" {
	const s = newBlake2s(32, katKey());
	updateBlake2s(s, "616263".decodeHex(), 0, 3);
	wipeBlake2s(s);
	assert s.finished;
	for (const word of s.h) assert word == 0;
	for (const word of s.v) assert word == 0;
	for (const word of s.m) assert word == 0;
	for (const byte of s.block) assert byte == 0;
}
