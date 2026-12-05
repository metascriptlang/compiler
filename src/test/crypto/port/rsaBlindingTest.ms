/**
 * The blinding pair kept on a private RSA key: every private operation squares it modulo n, so Vi * Vf^e = 1 holds
 * after each operation, the pair is never remade, a refused input leaves it alone and a wipe clears it. Each result
 * is checked by the vendored RSA of src/test/crypto/oracle. The JavaScript backend's BigInt arithmetic keeps no pair.
 */
import { RsaPrivateKey, RsaPublicKey, verifySync, encryptSync } from "../oracle/rsa";
import { pemDecode, pemEncode } from "std/crypto/pure/pem";
import { uintIsOne, uintCompare } from "std/crypto/pure/ff";
import { RsaBlinding, RsaPrivateData, rsaWipePrivate } from "std/crypto/pure/rsaKey";
import {
	rsaPrivateFromPkcs1,
	rsaPrivateFromPkcs8,
	rsaPrivateToPkcs8,
	rsaGenerate,
	rsaSignPkcs1,
	rsaSignPss,
	rsaOaepDecrypt,
} from "std/crypto/pure/rsa";
import { keyAPkcs8 } from "std/crypto/pure/rsaFixtures";

function expect(ok: boolean, what: string = "expectation failed"): void {
	if (!ok) throw new Error(what);
}

function pureOf(pem: string): RsaPrivateData {
	const block = pemDecode(pem);
	if (block == null) throw new Error("the key PEM does not decode");
	const key = block.label == "RSA PRIVATE KEY" ? rsaPrivateFromPkcs1(block.der) : rsaPrivateFromPkcs8(block.der);
	if (key == null) throw new Error("the pure side cannot parse the key");
	return key;
}

function vendorPublicOf(pem: string): RsaPublicKey {
	const key = RsaPrivateKey.importPemSync(pem);
	if (!key.ok) throw new Error("the vendor cannot parse the key");
	return key.value.publicKey();
}

function snapshot(key: RsaPrivateData): RsaBlinding | null {
	const pair = key.blinding;
	return pair == null ? null : { vi: pair.vi.slice(0), vf: pair.vf.slice(0) };
}

function checkPair(name: string, key: RsaPrivateData, before: RsaBlinding | null): void {
	const n = key.nModulus;
	const pair = key.blinding;
	if (n == null || pair == null) throw new Error(`${name}: no pair on the key after an operation`);
	const unblinder = n.powPublic(pair.vf, key.e);
	if (unblinder == null) throw new Error(`${name}: Vf^e is undefined`);
	expect(uintIsOne(n.mul(pair.vi, unblinder)), `${name}: Vi * Vf^e is not 1 modulo n`);
	if (before == null) {
		expect(!uintIsOne(pair.vf), `${name}: the first pair is trivial`);
		return;
	}
	expect(uintCompare(n.sq(before.vi), pair.vi) == 0, `${name}: Vi is not the square of the previous Vi`);
	expect(uintCompare(n.sq(before.vf), pair.vf) == 0, `${name}: Vf is not the square of the previous Vf`);
}

function exercise(name: string, pem: string): void {
	const key = pureOf(pem);
	const vendorPublic = vendorPublicOf(pem);
	expect(key.blinding == null, `${name}: a fresh key carries a pair`);
	let before = snapshot(key);
	for (let i = 0; i < 9; i++) {
		const text = `${name} operation ${i}`;
		const message: uint8[] = [...text.asBytes()];
		const kind = i % 3;
		if (kind == 0 || kind == 1) {
			const pss = kind == 1;
			const signature = pss ? rsaSignPss(key, "sha256", message) : rsaSignPkcs1(key, "sha256", message);
			if (signature == null) throw new Error(`${name}: operation ${i} refused to sign`);
			expect(verifySync(vendorPublic, message, signature, "sha256", pss ? "pss" : "pkcs1v15"), `${name}: bad signature ${i}`);
		} else {
			const sealed = encryptSync(vendorPublic, message);
			if (!sealed.ok) throw new Error(`${name}: the vendor cannot encrypt`);
			const opened = rsaOaepDecrypt(key, [...sealed.value]);
			if (opened == null) throw new Error(`${name}: operation ${i} refused to decrypt`);
			expect(opened.length == message.length);
			for (let at = 0; at < message.length; at++) expect(opened[at] == message[at]);
		}
		checkPair(`${name} after ${i + 1}`, key, before);
		before = snapshot(key);
	}
	const refused = new Array<uint8>(key.n.length);
	for (let at = 0; at < refused.length; at++) refused[at] = 255;
	expect(rsaOaepDecrypt(key, refused) == null);
	const unchanged = key.blinding;
	if (before == null || unchanged == null) throw new Error(`${name}: no pair to compare`);
	expect(uintCompare(before.vi, unchanged.vi) == 0 && uintCompare(before.vf, unchanged.vf) == 0, `${name}: a refused input moved the pair`);
	const pair = key.blinding;
	rsaWipePrivate(key);
	expect(key.blinding == null, `${name}: a wipe left the pair on the key`);
	if (pair == null) throw new Error(`${name}: no pair to wipe`);
	for (const limbs of [pair.vi, pair.vf]) {
		for (const limb of limbs) expect(limb == 0, `${name}: a wipe left pair limbs`);
	}
	expect(rsaSignPkcs1(key, "sha256", [1, 2, 3]) == null, `${name}: a wiped key still signs`);
}

test "the blinding pair of a fixture key stays inverse and squares on every operation" {
	when (c) { exercise("fixture 2048", keyAPkcs8); }
}

test "the blinding pair of a pure-generated 3072-bit key stays inverse and squares on every operation" {
	when (c) { exercise("generated 3072", pemEncode("PRIVATE KEY", rsaPrivateToPkcs8(rsaGenerate(3072)))); }
}

test "the blinding pair of a vendor-generated 4096-bit key imported from PEM stays inverse and squares" {
	when (c) {
		const generated = RsaPrivateKey.generateSync(4096);
		assert generated.ok;
		const exported = generated.value.exportPemSync();
		assert exported.ok;
		exercise("imported 4096", exported.value);
	}
}

test "a private operation on JavaScript leaves no blinding pair on the key" {
	when (js) {
		const key = pureOf(keyAPkcs8);
		const signature = rsaSignPkcs1(key, "sha256", [1, 2, 3]);
		expect(signature != null, "the JavaScript backend refused to sign");
		expect(key.blinding == null, "the JavaScript backend left a blinding pair on the key");
	}
}
