# std/crypto — design

One crypto API on every backend: the same call gives the same bytes on C and on JS. This file owns the decisions behind the public surface, where each backend's implementation comes from, what was measured against Node, and how the cross-implementation test constants were made. The surface itself is the code: `std/crypto/index.cms` and `index.jms` (hash, HMAC, KDF, random, encoding), one folder per algorithm family (`aes`, `chacha20`, `blake2b`, `argon2`, `ed25519`, `x25519`, `rsa`, `ec`, `tls`), errors in `std/crypto/errors.ms`.

## 1. The contract

Decided by the person on 2026-11-01 ("async-first on every backend", `*Sync` kept, WebCrypto on JS with portable `.ms` for what it lacks); the last three rules were recommended in the same brief and accepted ("tiếp nha").

- **An operation without a suffix is async** and returns `Promise<Result<T, CryptoError>>`. WebCrypto is async-only, so an async default is the only shape that is the same call on both backends. On C the async form calls the Sync form inside the async function without spawning; measured on 2026-11-01 at 305 ns against 250-345 ns for the Sync call (tree not recorded), so the async default costs a native caller nothing.
- **Every async operation has a `*Sync` twin** ("để ai cần thì vẫn có thể dùng bản sync", confirmed for all of them). Code on a `spawn` worker uses the Sync forms, because a thunk returning a promise cannot be spawned. On JS every Sync form runs the portable code in `std/crypto/pure/`, since WebCrypto has no sync API; random is the exception (`crypto.getRandomValues` is sync).
- **Encoding is sync under its plain name** (`toHex`, `fromHex`, `toBase64`, `fromBase64`, `timingSafeEqual`): nothing in it waits, so it has no async form.
- **Results are `Buffer`; there is no `encoding` parameter.** Callers format with `toHex`/`toBase64`. A malformed `fromHex`/`fromBase64` input is a `Result.err`, never an empty or partial buffer.
- **Inputs are `Bytes`, and a string means its UTF-8 bytes** on every backend, as Node's `update(string)` does.
- **Errors are `Result<T, CryptoError>`; nothing throws** except a call on a destroyed key, which is a programming error and throws `Error`. The JS tier maps WebCrypto rejections onto `CryptoErrorKind`.
- **Keys are opaque classes** carrying their algorithm, so a key of the wrong algorithm is a compile-time type error. `onDestroy` frees and wipes the native state on C and drops the `CryptoKey` on JS. Raw, PEM and seed bytes leave a key only through an explicit import/export call. An Ed25519 private key holds its public key, so signing does not derive it again (deriving it per sign cost 2x).

Out of the contract, on purpose: non-blocking TLS on the io engine (`TlsConnection` keeps blocking reads and writes), argon2 secret and associated-data inputs (added when a consumer asks).

## 2. Where each backend's code comes from

| family | C (`index.cms`) | JS async (`index.jms`) | JS Sync and fallback |
|---|---|---|---|
| sha1/2, md5, HMAC, PBKDF2, HKDF | mbedTLS md, SHA-256 rounds in `runtime/crypto/sha256Hw.c` (Armv8 SHA, x86 SHA-NI by cpuid), SHA-512 on A64 SHA-512 instructions where present | `subtle.digest`, `HMAC`, `PBKDF2`, `HKDF`; md5, sha224 and streaming hashers portable | `pure/sha2.ms`, `sha1.ms`, `md5.ms`, `hmac.ms` |
| AES-GCM, AES-CBC | `runtime/crypto/ciphers/aesGcmHw.c` (Arm AES+PMULL, AES-NI+PCLMUL) over the vendor GCM | `AES-GCM`, `AES-CBC` | `pure/aes.ms`, `ghash.ms` |
| XChaCha20-Poly1305 | `runtime/crypto/ciphers/chacha20*.c`, `poly1305*.c`; Monocypher 4.0.2 as tail and byte oracle | portable | `pure/chacha.ms`, `poly1305.ms` |
| blake2b, argon2 | Monocypher, vendor argon2 | portable | `pure/blake2b.ms`, `argon2.ms` |
| blake2s (`std/crypto/blake2s`; `"blake2s"` in `HashAlgorithm` for `digestSync`, HMAC, HKDF, PBKDF2) | `pure/blake2s.ms` | portable; under `nodejs` node's `blake2s256` for the unkeyed 32-byte digest, HMAC, HKDF and PBKDF2, the port for every other output size, keyed forms and the streaming class | `pure/blake2s.ms` (one kernel on both backends; 4 MiB hashed five times on node 24.1, Mac, 2026-11-22: 60-80 MB/s against 26-29 for noble-hashes `blake2s` in the same run, one run each) |
| Ed25519, X25519 | Monocypher (`runtime/crypto/curves/`) | `Ed25519`, `X25519` where `subtle` has them | `pure/ed25519.ms`, `x25519.ms`, `field25519.ms`; also when `subtle` is missing (a browser outside a secure context) |
| RSA, ECDSA/ECDH P-256/384 | mbedTLS PSA | `RSASSA-PKCS1-v1_5`, `RSA-PSS`, `RSA-OAEP`, `ECDSA`, `ECDH` | `pure/rsa.ms`, `p256.ms`, `p384.ms` on native `BigInt` |
| TLS | mbedTLS | none | none |

The `.ms` rewrite of every C path is arc `std-crypto-ms`; until its default switch the C column stays as above.

## 3. C against Node

Numbers: `src/bench/crypto/baseline.md` (m1m and rtx, commands and trees there). The person closed the C-vs-Node work on 2026-11-03 on the rows the bench had then; the rows below were behind on that date:

- **Ed25519 sign/verify and X25519** (1.1-2.2x behind on both hosts): Monocypher's field is ten 25.5-bit limbs with 32x32-bit products; OpenSSL uses 51-bit limbs with 64x64→128 products (and assembly on x86-64). The fix is a 64-bit-limb field, which arc `std-crypto-ms` carries in its `.ms` Ed25519.
- **SHA-512 at 1 MB on x86-64** (rtx 741 vs 1564 MB/s; m1m ties): mbedTLS has no x86 SHA-512 kernel, and Zen 5 has no SHA-512 instructions; OpenSSL runs an AVX2/BMI2 kernel. On aarch64 the A64 SHA-512 instructions close the gap.
- **SHA-256 at 1 MB** within 3-5%: noise-level on loaded hosts.

The rows added on 2026-11-05 put more of the C tier behind Node on rtx; their causes are not traced yet: RSA-2048 sign and OAEP decrypt (18x) and verify (6x), P-256 ECDSA and ECDH (8-17x), all on mbedTLS PSA; sha1, blake2b-512 and sha512 at 1 MB (2.1-2.6x); AES-256-CBC (1.35x).

On JS, a WebCrypto call copies its `Buffer` (a plain `Array` on that backend) into a `Uint8Array` and back, so a call carrying 1 MB runs at a tenth of Node for AES-GCM and half for SHA-256; the Sync rows run `std/crypto/pure` and are 4x to 160x behind Node (`baseline.md`, rtx table of 2026-11-05).

## 4. Constants made by other implementations

The interop pins hold keys, signatures and ciphertexts made outside this repo, so a regression that keeps C and JS agreeing with each other but not with the world still fails:

- `src/test/corpus/programs/cryptoJsRsaInterop.ms` and `cryptoJsRsaSync.ms`: RSA-2048 and P-256/P-384 material from one C run (mbedTLS), one JS run on those keys (WebCrypto) and one Node run. The Node half is regenerated with this script (node 24, `node gen.js`), whose `name=value` lines become the `node*` constants:

```js
const crypto = require("node:crypto");
function line(name, text) { console.log(name + "=" + JSON.stringify(text)); }
const rsa = crypto.generateKeyPairSync("rsa", { modulusLength: 2048, privateKeyEncoding: { type: "pkcs8", format: "pem" }, publicKeyEncoding: { type: "spki", format: "pem" } });
line("nodeRsaPkcs8Pem", rsa.privateKey);
line("nodeRsaPublicPem", rsa.publicKey);
line("nodeRsaSig", crypto.sign("sha256", Buffer.from("abc"), rsa.privateKey).toString("hex"));
line("nodeRsaPssSig", crypto.sign("sha256", Buffer.from("abc"), { key: rsa.privateKey, padding: crypto.constants.RSA_PKCS1_PSS_PADDING, saltLength: 32 }).toString("hex"));
line("nodeRsaOaep", crypto.publicEncrypt({ key: rsa.publicKey, padding: crypto.constants.RSA_PKCS1_OAEP_PADDING, oaepHash: "sha256" }, Buffer.from("oaep from node")).toString("hex"));
for (const [name, curve, hash] of [["p256", "prime256v1", "sha256"], ["p384", "secp384r1", "sha384"]]) {
	const a = crypto.generateKeyPairSync("ec", { namedCurve: curve, privateKeyEncoding: { type: "pkcs8", format: "pem" }, publicKeyEncoding: { type: "spki", format: "pem" } });
	const b = crypto.generateKeyPairSync("ec", { namedCurve: curve });
	line("node" + name + "Pkcs8Pem", a.privateKey);
	line("node" + name + "PublicPem", a.publicKey);
	line("node" + name + "Sig", crypto.sign(hash, Buffer.from("abc"), a.privateKey).toString("hex"));
	line("node" + name + "PeerPublicPem", b.publicKey.export({ type: "spki", format: "pem" }));
	line("node" + name + "Shared", crypto.diffieHellman({ privateKey: crypto.createPrivateKey(a.privateKey), publicKey: b.publicKey }).toString("hex"));
	line("node" + name + "PeerPkcs8Pem", b.privateKey.export({ type: "pkcs8", format: "pem" }));
}
```

  The C and JS halves come from running the pin's own sign/encrypt calls on each backend and printing the hex; PKCS#1 v1.5 signing is deterministic, so their constants must reproduce exactly, while PSS, OAEP and ECDSA are randomized and are checked by verifying, not by equality.
- `src/test/corpus/programs/chachaBlockBoundaries.ms`: blobs sealed by Monocypher `crypto_aead_lock` (key, nonce and pattern scheme in its header). A rebuilt generator must reproduce every existing entry byte for byte before it adds one.
- `src/test/crypto/aeadOracle.c`: AEAD seal and open held to the vendored libraries at test time.

## 5. Tables generated in this repo

`std/crypto/pure/pcurveBaseTable.ms`, the native P-256/P-384 base-point tables, is written by `tools/crypto/genPcurveTables.ms` from `pcurve`'s own `precompute` and committed; the header of the generated file carries the regenerate command. `src/test/crypto/pcurveBaseTable.ms` regenerates the text and compares it with the committed file, so editing the curve code without regenerating goes red in the `tests` lane.

Why committed and not `@comptime`: every `msc check` of a program whose imports reach `pcurve` ran these folds in the comptime evaluator. Measured on m1m, tree `3f2d3f80b8a3`, `msc check` of a program calling `mulBase`: 0.61 s with the committed table (5 runs), 3.43 s with the `@comptime` folds (3 runs). A persisted fold cache was built and dropped on 2026-11-08 as a mechanism neither reference has. This matches how others ship such tables: ring commits `p256-nistz-table.h` ("generated by make_tables.go", ring 0.17.14), curve25519-dalek commits `ED25519_BASEPOINT_TABLE` as a literal (`backend/serial/u64/constants.rs`, 4.1.3), Nim commits `lib/pure/includes/unicode_ranges.nim` from `tools/unicode_parsedata.nim` (15dd34468). Zig computes its base multiples at comptime (`pcurves/p384.zig` `basePointPc`, 16d31ceed5), but only 15 points, not the window table.

Cost of the pin on rtx, tree `0d21c5c1438e` plus the renamed test: 77 ms on C and 275 ms on JS inside the runner. The gate selects the `tests` lane for `std/crypto/`, `src/test/crypto/` and `tools/crypto/`, so an edit to the generator alone also runs the pin.

## 6. Speed against the vendored C

`src/bench/crypto/vendor/apiParityBench.ms --measure` (built `--danger`) times each operation through the public Sync API on the port and on the vendored oracle (`src/test/crypto/oracle/**`), after checking that both give the same bytes. Each row is port ns / vendored ns, three rounds in a `run-remote.sh --quiet` window, tree `a105ca92a26d`, 2026-11-08. Rounds agreed within 2%.

| operation | ARM m1m | x86 rtx |
|---|---|---|
| AES-GCM seal 64 B / 16 KiB | 0.99 / 1.00 | 0.96 / 1.00 |
| ChaCha20-Poly1305 seal 64 B / 16 KiB | 1.08 / 1.00 | 1.01 / 1.02 |
| Ed25519 sign / verify | 0.92 / 0.93 | 0.86 / 0.91 |
| X25519 shared secret | 1.26–1.30 | 1.16 |
| BLAKE2b 64 B / 16 KiB | 0.87 / 1.00 | 0.62 / 0.49 |

X25519 is the one operation slower than the vendor (Monocypher) on both machines. The window reserved every core, but the load averages at start still carried earlier jobs (m1m 12.8, rtx 13.6 over one minute).
