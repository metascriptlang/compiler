// @stdout: digest true hmac true pbkdf2 true hkdf true
// @stdout: abc ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
// @exit: 0
// @skip-raiser: the raiser std/crypto carries only the string-encoded hash family; none of these Bytes APIs
// note: each async hash and KDF gives the bytes its Sync form gives for the input as it was at the call, though the
// caller overwrites its buffers before awaiting; on JS that is the WebCrypto path, which reads some inputs after an await.

import { Buffer } from "std/core/buffer";
import { CryptoError, digest, digestSync, hmac, hmacSync, pbkdf2, pbkdf2Sync, hkdf, hkdfSync, toHex } from "std/crypto";

function hex(r: Result<Buffer, CryptoError>): string {
	if (!r.ok) return `error ${r.error.message}`;
	return toHex(r.value);
}

const key = new Uint8Array(32);
const data = new Uint8Array(1000);
for (let i = 0; i < data.length; i++) {
	data[i] = (i * 7) as uint8;
	if (i < key.length) key[i] = (i + 1) as uint8;
}
const part = data.subarray(3, 900);
const salt = data.subarray(0, 16);
const info = data.subarray(16, 32);

const wantDigest = hex(digestSync("sha256", part));
const wantHmac = hex(hmacSync("sha256", key, part));
const wantPbkdf2 = hex(pbkdf2Sync(key, salt, 1000, 32, "sha256"));
const wantHkdf = hex(hkdfSync("sha256", key, salt, info, 42));

const gotDigest = digest("sha256", part);
const gotHmac = hmac("sha256", key, part);
const gotPbkdf2 = pbkdf2(key, salt, 1000, 32, "sha256");
const gotHkdf = hkdf("sha256", key, salt, info, 42);
data.fill(0xff);
key.fill(0xff);

console.log(`digest ${hex(await gotDigest) == wantDigest} hmac ${hex(await gotHmac) == wantHmac} pbkdf2 ${hex(await gotPbkdf2) == wantPbkdf2} hkdf ${hex(await gotHkdf) == wantHkdf}`);
console.log(`abc ${hex(await digest("sha256", "abc"))}`);
