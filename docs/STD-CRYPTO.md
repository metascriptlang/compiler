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
| sha1/2, md5, HMAC, PBKDF2, HKDF | `pure/sha2.ms`, `sha1.ms`, `md5.ms`, `hmac.ms`; SHA-256 and SHA-512 blocks on the CPU's extension where it has one (`pure/kernels/shaHw.ms` over the C compiler's intrinsics: Armv8 SHA-2 and SHA-512, x86 SHA-NI by cpuid) | `subtle.digest`, `HMAC`, `PBKDF2`, `HKDF`; md5, sha224 and streaming hashers portable | `pure/sha2.ms`, `sha1.ms`, `md5.ms`, `hmac.ms` |
| AES-GCM, AES-CBC | `pure/aes.ms` and `ghash.ms`, fixsliced, with no table indexed by the key or the data; on the CPU's AES and carry-less multiply extensions where it has them (`pure/kernels/aesHw.ms`: Arm AES + PMULL, AES-NI + PCLMULQDQ) | `AES-GCM`, `AES-CBC` | `pure/aes.ms`, `ghash.ms` |
| XChaCha20-Poly1305 | `pure/chacha.ms`, `poly1305.ms`; the vector ChaCha20 of `pure/kernels/chacha20Simd.ms` (AVX2 and SSE2, NEON) and `pure/kernels/chacha20x16.ms` (AVX-512), and the 64-bit-limb Poly1305 of `pure/kernels/poly1305x64.ms` (AVX2, NEON) where the CPU has them | portable | `pure/chacha.ms`, `poly1305.ms` |
| blake2b, argon2 | `pure/blake2b.ms`, `argon2.ms` | portable | `pure/blake2b.ms`, `argon2.ms` |
| blake2s (`std/crypto/blake2s`; `"blake2s"` in `HashAlgorithm` for `digestSync`, HMAC, HKDF, PBKDF2) | `pure/blake2s.ms` | portable; under `nodejs` node's `blake2s256` for the unkeyed 32-byte digest, HMAC, HKDF and PBKDF2, the port for every other output size, keyed forms and the streaming class | `pure/blake2s.ms` (one kernel on both backends; 4 MiB hashed five times on node 24.1, Mac, 2026-11-22: 60-80 MB/s against 26-29 for noble-hashes `blake2s` in the same run, one run each) |
| Ed25519, X25519 | `pure/ed25519.ms`, `x25519.ms` on the 51-bit-limb field of `pure/fe25519.ms` | `Ed25519`, `X25519` where `subtle` has them | `pure/ed25519.ms`, `x25519.ms`, `field25519.ms`; also when `subtle` is missing (a browser outside a secure context) |
| RSA, ECDSA/ECDH P-256/384 | `pure/rsa.ms` on `ff.ms`; the private operation of a 2048-bit key on `pure/kernels/rsaIfma.ms` (AVX-512 IFMA, both CRT halves in one loop) where the CPU has IFMA, else on `pure/kernels/rsaAvx2.ms` (AVX2, one 1024-bit half at a time) where it has AVX2, chosen at run time (`MS_CRYPTO_PORTABLE=1` takes `ff.ms`); `pure/p256.ms`, `p384.ms`, whose base-point table is read by `pure/kernels/tableSelect.ms` (NEON, AVX2, SSE2) | `RSASSA-PKCS1-v1_5`, `RSA-PSS`, `RSA-OAEP`, `ECDSA`, `ECDH` | `pure/rsa.ms`, `p256.ms`, `p384.ms` on native `BigInt` |
| TLS | `std/crypto/tls/` (`client.ms`, `record.ms`, `x509.ms`, `rootStore.ms`) | none | none |

The vendored C (mbedTLS, Monocypher, the reference argon2) is the test oracle under `src/test/crypto/oracle/` and is linked by no program that only imports std: `nm` on a `--release` build of `src/bench/crypto/bench.ms`, which calls every family but TLS, lists no `mbedtls_` or `psa_` symbol and no Monocypher `crypto_` symbol (rtx, 2026-11-24, main 830554d4884 with the pilot moved out of std; the hardware kernels `msAesGcmHwOpen` and `msPureSha256Blocks` were listed then, not re-listed since). The same `nm` after the ChaCha20 vector kernel became MetaScript (rtx x86-64 and m1m arm64, `--release` of `bench.ms`, branch `wt/crypto-wide-kernels` at `8214061c2de3`, 2026-12-08) lists no `msChacha20Simd` and no `chacha20Simd` symbol, and one ChaCha kernel symbol, `chachaSimdXor__SstdZcryptoZpureZkernelsZchacha20U53imdOms_u0` (the `.ms` kernel; its module name is mangled, so the `chacha20Simd` pattern does not match it); the `mbedtls_`, `psa_` and `crypto_` patterns were not run again. `std/core/bigint` runs on its own kernel (`docs/STD-PORTS.md` §BigInt on the MetaScript kernel), and an install carries none of the three libraries: `tools/syncLocalBinary.ms` `VENDOR_LIBS` copies `vendor/miniz` only and deletes any other directory under the installed `vendor/`. From an install made that way, a program using `sha256` and `bigint` ran, `src/bench/crypto/bench.ms` built and the HCR case `hcrIndirect` passed (m1m and rtx, candidates of tree `dd195e8fcf3a` plus the change, 2026-11-28; not run on Windows).

## 3. C against Node

Numbers: `src/bench/crypto/baseline.md` (m1m and rtx, commands and trees there). The person closed the C-vs-Node work on 2026-11-03 on the rows the bench had then; the rows below were behind on that date:

- **Ed25519 sign/verify and X25519** (1.1-2.2x behind on both hosts): Monocypher's field is ten 25.5-bit limbs with 32x32-bit products; OpenSSL uses 51-bit limbs with 64x64→128 products (and assembly on x86-64). The fix was a 64-bit-limb field: since 2026-11-24 `pure/fe25519.ms` runs five 51-bit limbs after Go's `crypto/internal/edwards25519/field`, and on m1m Ed25519 signs in 20.9 us and verifies in 52.4 us against Node's 29.1 and 82.0, while X25519 takes 48.3 us against Node's 30.4 (`baseline.md`, the C table after the port).
- **SHA-512 at 1 MB on x86-64** (rtx 741 vs 1564 MB/s on 2026-11-04, m1m tied): then mbedTLS had no x86 SHA-512 kernel and Zen 5 has no SHA-512 instructions, while OpenSSL runs an AVX2/BMI2 kernel. On aarch64 the A64 SHA-512 instructions close the gap. On 2026-12-04 the `.ms` code ran 931 vs 1103 MB/s (1.18x, 1.4x in the loaded run), rtx only.
- **SHA-256 at 1 MB** within 3-5%: noise-level on loaded hosts.

Since 2026-11-05 RSA, P-256/384, SHA, AES and Poly1305 left mbedTLS for `.ms` code (§2). rtx was measured on 2026-12-04 and again on 2026-12-06, after three changes to the big-integer code (`baseline.md`, "rtx, 2026-12-06": main `1766391228b` plus the P-384 bench rows, node v24.1.0, `--release`, median of three rounds, one `--quiet` window, load average 2.45 before and 1.30 after, `./msc` built from the tree in the same call). C against Node on the rows that were 5-20x behind (time over Node's time, so above 1 is behind):

| row (rtx) | 2026-12-04 | 2026-12-06 | Node 2026-12-06 | C/Node, before to after |
|---|---|---|---|---|
| RSA-2048 sign | 2462 us | 219.3 us (2026-12-08, IFMA) | 188.6 us | 12.9x to 1.16x |
| RSA-2048 OAEP decrypt | 2453 us | 218.7 us (2026-12-08, IFMA) | 192.4 us | 13.8x to 1.14x |
| RSA-2048 verify | 20.22 us | 17.2 us (2026-12-08) | 15.2 us | 1.07x to 1.13x |
| ECDSA P-256 sign | 77.05 us | 41.04 us | 13.07 us | 5.56x to 3.14x |
| ECDSA P-256 verify | 310.8 us | 156.4 us | 33.42 us | 8.72x to 4.68x |
| ECDH P-256 | 272.1 us | 140.2 us | 50.19 us | 5.13x to 2.79x |
| ECDSA P-384 sign | not benched | 116.4 us | 399.8 us | 0.29x |
| ECDSA P-384 verify | not benched | 463.8 us | 331.9 us | 1.40x |
| ECDH P-384 | not benched | 398.6 us | 612.8 us | 0.65x |

The three RSA rows are not from the 2026-12-06 window: they are the RSA private-operation lane's run of 2026-12-08 on rtx at load 32-42 (the host was busy with gates), through `src/bench/crypto/bench.ms`'s RSA rows trimmed to those three and the same rows of `bench.node.mjs`, eight rounds alternating this tree, main `d87e5cdf672a` and Node, each row the median of its eight rounds of three (uptime printed each round; tree `90e04b14f59e11627181fb039408ed5bb5283a2c`, `--release`, a fresh 2048-bit key per process). Main read 885.2 us sign, 885.5 OAEP and 17.5 verify in the same calls (4.69x, 4.60x, 1.15x of Node's time), so the 4.0x fall of sign and OAEP is measured against main, interleaved, not against the older window; the 2026-12-06 values were 758.5 us, 762.9 us and 14.84 us. Node's own time fell 5-13% between the two earlier runs (the host was quieter), so the ratios fall less than the C times, which fell 1.6-3.2x. What each change moved, from the lanes' same-call measurements (rtx, `--release`) except where marked:

| stage | before | after | change |
|---|---|---|---|
| RSA-2048 sign | 2.5 ms = 1411 us blinding inverse + 2 x 523 us CRT exponentiation + 60 us | 758.5 us in the 2026-12-06 window, 219.3 us on 2026-12-08 | the pair is kept on the key and squared per use (sign 2.45 to 1.08 ms same call), and `ff.ms` runs fixed-width Montgomery and gcd kernels (one CRT exponentiation 541 to 370 us); then both CRT exponentiations run in one IFMA loop with unblinded, padded exponents (885 to 219 us, same interleaved call) |
| P-256 field multiply | 38 ns on 8 x 32-bit limbs (stage timer of 2026-12-04; the lane's same-call run read 53 ns) | 19.2 ns in the 2026-12-06 window (19.5 ns in the lane's same-call run) | four 64-bit limbs, a straight-line multiply, add and subtract |
| P-256 `mulDoubleBasePublic` | 299 us | 142.9 us in the window (about 150 us same call) | the field change; about 5100 field multiplies per call |
| P-256 verify | 311 us | 156.4 us | `mulDoubleBasePublic` is 91% of it, the rest (hash, parse, inverse mod n) was not split |
| P-384 field multiply, `mulDoubleBasePublic` | not measured | 39.1 ns, 430.2 us in the window | on 64-bit limbs; no before value |

The blinding pair of an RSA private key has one owner: a private key reaches `rsaPrivateOperation` only as its mutable type, and a key captured by a `spawn` thunk is a `Readonly` view the checker refuses, so the pair is a plain field with no lock. Signing through a borrowed key in parallel tasks, which does not compile today either, would need a pair per thread (OpenSSL keeps one pair per thread per key). Pin: `src/test/crypto/port/rsaBlindingTest.ms`, C only; the JS tier keeps no pair.

The private operation follows OpenSSL's `rsa_ossl.c` and `rsaz_exp_x2.c` (commit `6bc31a9f24e0`; BoringSSL `1008a51a02ec` for the exponent refusal): the base is blinded and the result checked against the public operation, as before, but `dp` and `dq` are no longer blinded by a random multiple of `p-1`; they are padded to the word width of their prime so the exponentiation walks the same bits whatever the value (`rsaPaddedExponent` in `pure/rsaArith.ms`), and an exponent whose value is wider than its prime fails the operation with `rsa: a CRT exponent is wider than its prime`, as BoringSSL's key freeze does. The table of 32 powers is read by scanning every entry under an equality mask (`rsaIfmaModExp2`), so no address depends on an exponent bit. Pins: `rsaExponentWidthTest.ms` (C and JS), `rsaIfma.ms` (C, IFMA hosts; the kernel is C only), `rsaDifferentialTest.ms` against `bigint`.

Constant time, rtx, 2026-12-08, load 29, `tools/crypto/ctDudect.sh` 2000 x 20 measurements: dudect finds no leakage evidence in `rsaSignPkcs1` (largest t 1.92, 1.85 with `MS_CRYPTO_PORTABLE=1`, which takes `ff.ms`) nor in `rsaIfmaModExp2`, the dual exponentiation called directly with exponents drawn from 256 secret bytes (largest t 1.95; its `--null` control 1.96), against 10.56 for `leakyBranch`. Taint (`tools/crypto/ctTaint.sh`, valgrind 3.26) is clean on `rsaSignPkcs1`, `rsaOaepDecrypt` and their reuse cases, with and without `MS_CRYPTO_PORTABLE=1`, and `leakyBranch`, `leakyIndex` and `noop` behave. It reaches only the `ff.ms` path: under valgrind `rsaIfmaAvailable()` reads false (true natively, same binary), because valgrind runs no AVX-512, and calling the kernel then stops at `rsaIfmaAmm: AVX-512 IFMA is not available`. The varied input of `rsaSignPkcs1` is the signed message under a fixed key; the key's own exponent is varied only in `rsaIfmaModExp2`. Not run: any host but rtx for dudect and taint, an arm64 RSA kernel (none exists), and the 2048-bit key of another size on IFMA.

On x86-64 without IFMA the halves run `rsaAvx2.ms`, the AVX2 1024-bit exponentiation of OpenSSL's `rsaz-avx2.pl` and `rsaz_exp.c` (`6bc31a9f24e0`: 29-bit digits, window 5, a table of 32 powers read by an equality-mask scan). OpenSSL itself takes that kernel only on AVX2 without ADX (Haswell) and a `mulx` kernel otherwise (`rsaz-avx2.pl:1774-1786`); here the `mulx` form through intrinsics measured slower than `ff.ms` (16 limbs, rtx, 2026-12-09: 321-351 ns against 285-293 ns per multiply), while OpenSSL's own AVX2 and `mulx` kernels tie on the i7-8700K (sign 501 and 522 us), so the AVX2 kernel serves every AVX2 CPU. The shifted operands are reloaded from memory each round, as the assembly does, through `freshBarrier64` in `pure/secret.cms` (a `valueBarrier64` the optimizer may not hoist); without it clang spilled them to a 2.3 KB frame. A dedicated square (`rsaz_1024_sqr_avx2`) was built and measured slower on rtx twice and is not used. Sign through the public API, 5 interleaved rounds, medians, 2026-12-09: d87 (i7-8700K, no IFMA) 595 us against Node 517 (1.15x; `ff.ms` 1384); rtx with `MS_CRYPTO_CPUCAP=~0x40` 296-341 us against Node with IFMA masked 357-380. Pins: `rsaAvx2.ms` (C, x86-64; plain, `MS_CRYPTO_PORTABLE=1` and `~0x80` cells) against `ff.ms` and `bigint`. Taint (rtx): 0 memcheck errors in `rsaAvx2ModExp`, `rsaSignPkcs1`, `rsaOaepDecrypt` and the reuse case, with and without `~0x40` (valgrind runs no AVX-512, so it takes the AVX2 branch); it found a compare-carry in the final subtraction, since made branch-free. Dudect (2000 x 20, rtx): `rsaAvx2ModExp` max t 1.97, `rsaSignPkcs1` 1.88, `-portable` 2.68, `-noifma` 2.43, `leakyBranch` 37.4. Not run: a Haswell CPU (no host and no emulator; a `--cpu=x86_64` build of the kernel holds no instruction Haswell lacks), taint or dudect on d87.

The P-256 and P-384 base-point multiply reads its precomputed table through `pure/kernels/tableSelect.ms`, after BoringSSL's `ecp_nistz256_select_w7` (`p256-nistz.cc.inc:181-187`, `p256-armv8-asm.pl:1627`, `1008a51a02ec`): every entry is loaded and kept under an equality mask, on NEON (arm64), AVX2 or SSE2 (x86-64, by `MS_CRYPTO_CPUCAP` bit 128), with the scalar loop of `pcurve.ms` as fallback and oracle. P-256 sign against Node, 5 interleaved rounds, per-round ratio median, 2026-12-09, with a compiler carrying the two parameter fixes of the arc (one landed, one queued): rtx 1.19x with the select against 1.68x without; m1m 1.28x (27.14 against 21.16 us) against 1.60x; with the installed compiler 1.56x and 1.40x. Verify and ECDH do not read the table and are unchanged (rtx verify 1.47x, m1m 1.21x). Pins: `tableSelect.ms` (every index of every window of both tables, plus a table with a distinct word per lane), the EC suites in plain, `~0x80` and `MS_CRYPTO_PORTABLE=1` cells on rtx and m1m, JS. Taint (rtx) 0 errors on each tier; dudect (2000 x 20) rtx `p256Sign` max t 1.07 / 0.96 portable / 0.75 SSE2, m1m 2.00 / 1.46, `leakyBranch` 59.6 and 29.3. Taint covered AVX2, SSE2 (`~0x80`) and portable on rtx; not run: taint on arm64 (no valgrind provisioned), any Windows host.

What is left to Node on C after these three changes, row by row (rtx, 2026-12-06):

- **RSA-2048 sign 219.3 us and OAEP decrypt 218.7 us on rtx, 1.16x and 1.14x (2026-12-08, above); 1079.5 us and 1081.4 us on m1m, 2.02x of Node's 533.2 and 535.2 us.** Stage timers (the exponentiation was 95% of the 846 us sign before) put the cost in the two CRT exponentiations, 1548 Montgomery calls each at 261 ns on `ff.ms`; Node's OpenSSL runs an AVX-512 IFMA dual exponentiation (`rsaz_exp_x2.c`), so the port now runs the same shape and reads 1.14-1.16x on rtx. m1m has no IFMA and runs `ff.ms`, 1.25x faster than main there (1353.8 us, 2.54x) from the unblinded padded exponents alone (1272-bit to 1024-bit walk); the rest of its 2.02x is the multiply itself. Two attempts at it lose and are not in the tree: a Montgomery multiply written as add-with-carry chains was 1.23x slower on m1m and 2.0x slower on rtx's `ff.ms` path (the product rows' array traffic costs more than the compare-formed carries it removes), and a dedicated Montgomery square after the reference's square-then-reduce was at best at parity at 16 limbs (rtx 1.0x, m1m 1.16x slower) and 12% faster only at 2048-bit moduli on rtx. The reference's M1 path is hand-scheduled assembly (`armv8-mont.pl`) that the C compiler does not reach from this source. Not built: an AVX2 kernel for x86 hosts without AVX-512 (they run `ff.ms`; `MS_CRYPTO_PORTABLE=1` on rtx, which takes that path, read a median 670 us sign against Node's 176-182 us, about 3.7x, six interleaved rounds at load 14-17 on 2026-12-08), an arm64 kernel, and any RSA size but 2048 on IFMA (other sizes take `ff.ms`).
- **ECDSA P-256 verify 156.4 us, 4.7x.** `mulDoubleBasePublic` is 142.9 us of it (measured). About 5100 field multiplies at 19.2 ns are 98 us of those (the multiply count is the card's, not re-counted), so about 45 us is add, subtract, select and the rest, not split further. The point formulas still follow the port's source structure; the parked options are Jacobian and affine mixed-add formulas, and an assembly or IFMA field.
- **ECDSA P-256 sign 41.04 us (3.1x) and ECDH P-256 140.2 us (2.8x).** No stage timer exists for the fixed-base and variable-base multiplies, so their cause is not measured; the same parked options apply.
- **ECDSA P-384 verify 463.8 us, 1.40x.** `mulDoubleBasePublic` is 430.2 us of it. P-384 sign and ECDH are ahead of Node (0.29x and 0.65x).
- **RSA-2048 verify 17.2 us, 1.13x of Node's 15.2 us on rtx (2026-12-08; main read 17.5 us in the same calls, 14.84 us on 2026-12-06 at lower load), 25.9 us on m1m against 17.3 us, 1.50x**; verify does not use the IFMA path (a 17-limb public exponent walk). The non-RSA rows (sha1 at 1 MB 2.0x, blake2b-512 2.0x, sha512 at 1 MB 1.57x) are outside this arc; their causes are untraced.

Other C rows in the same window: sha256 1.00x, md5 1.14x and x25519 1.38x of Node's time; AES-CBC, AES-GCM, ChaCha20-Poly1305, Ed25519, PBKDF2, HKDF, HMAC and the short hashes are at or ahead of Node.

Not verified: any host but rtx, Windows, aarch64; the run-to-run spread of one tree (one window, plus one smoke round: RSA sign 770 us, P-256 verify 162 us); the JS rows beyond the table in `baseline.md`.

On JS, a WebCrypto call copies its `Buffer` (a plain `Array` on that backend) into a `Uint8Array` and back, so a call carrying 1 MB runs at a tenth of Node or less for AES-GCM and 1.3x to 2.4x behind for SHA-256 (rtx, 2026-12-04 and 2026-12-06). The Sync rows run `std/crypto/pure` and range from ahead of Node (sha256 and sha512 on short inputs) to 136x behind (`sealSync` of 1 MB); sha256, sha512 and sha1 at 1 MB are 6-11x behind, blake2b-512 15x, `signSync` 11-13x, causes not traced (`baseline.md`, same table).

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
| Ed25519 sign / verify | 0.48 / 0.39 | 0.64 / 0.59 |
| X25519 shared secret | 0.47 | 0.71–0.74 |
| BLAKE2b 64 B / 16 KiB | 0.87 / 1.00 | 0.62 / 0.49 |

The window reserved every core, but the load averages at start still carried earlier jobs (m1m 12.8, rtx 13.6 over one minute).

The Ed25519 and X25519 rows are from 2026-11-28, tree `d49715cfdd7e`: the same bench, three runs a host interleaved with a build of the field as it was before (tree `dd195e8fcf3a`) by one candidate, no quiet window (load 15.7 on m1m's 8 cores, 12.8 on rtx's 32); the runs agreed within 3%. That earlier 51-bit field, of 2026-11-24, read 0.60 / 0.53 and 0.68–0.69 on m1m and 0.78 / 0.75 and 0.93 on rtx; the field before it, on 2026-11-08, 0.92 / 0.93 and 1.26–1.30, and 0.86 / 0.91 and 1.16. What the last step removed: a limb of a product is a sum of five 128-bit terms, and the field took the carry of each 64-bit add from a bit formula (`((a & b) | ((a | b) & ~sum)) >> 63`), which the C compiler keeps as five instructions a term where its own 128-bit add is one add-with-carry. `msMulAddHi64` (`runtime/core/mulWide.h`) adds a term in `unsigned __int128`: on arm64 `feMul` went from 254 instructions to 143 and `feSqr` from 144 to 99, with no conditional branch before or after (`objdump` of a `--danger --lto=off` build). On m1m the port now signs in 16.2 us, verifies in 38.3 us and agrees a secret in 31.5 us against Monocypher's 33.5, 97.4 and 66.6 (20.0, 51.8 and 45.6 before); on rtx 13.7, 36.0 and 29.7 against 21.4, 60.4 and 41.7 (16.6, 44.9 and 38.5 before). dudect (`tools/crypto/ctDudect.sh`, cases `x25519` and `ed25519Sign`, 40000 measurements each) reports no leakage evidence on either host with its `leakyBranch` control caught. The constant-time taint run over the port with these sums (`tools/crypto/ctTaint.sh`: 25 cases clean, argon2id flagged where RFC 9106 indexes by data, the two leaky controls caught, `noop` status 14) passed 28 of 28 on rtx, 2026-11-28, under valgrind 3.26.0 with glibc 2.43, the versions `tools/crypto/pins.tsv` names since the Ubuntu 24.04 host it was pinned to retired.

### The hardware kernels in MetaScript

SHA-256, SHA-512, AES-GCM, AES-CBC and the 64-bit-limb Poly1305 run on `.ms` kernels over the C compiler's intrinsics (`std/crypto/pure/kernels/`), each routine carrying its target through `@codegenDecl`, so a build for a baseline CPU (`--cpu=x86_64`, `--cpu=arm64`) carries them and cpuid or the OS picks them at run time. The C kernels they replace are their test oracle (`src/test/crypto/oracle/kernels/`, `src/test/crypto/port/*KernelDiffTest.ms`). `src/bench/crypto/kernels/{shaHw,poly1305x64}.ms` times both in one process, interleaved; each cell is the .ms kernel's time over the C's, three rounds, tree `70c25a97799`, 2026-12-02. rtx in a `run-remote.sh --quiet` window (load 1.3 at the start); arm64 on an M3 Max at load 3.6, not quiet (m1m's window was held by macOS media analysis):

| kernel, input | rtx `--release` / `--danger` | M3 Max `--release` / `--danger` |
|---|---|---|
| SHA-256, 1 / 16384 blocks | 0.98-0.99 / 0.99, 1.00 / 1.00 | 1.00 / 0.99-1.00, 0.99-1.00 / 0.99-1.01 |
| SHA-512, 1 / 16384 blocks | no x86 kernel | 1.04-1.05 / 1.01-1.02, 0.99-1.00 / 0.99-1.00 |
| Poly1305, 64 B / 1 KiB | 0.76-0.77 / 0.74, 0.93 / 0.97 | 0.53-0.54 / 0.49, 0.79 / 0.81 |
| Poly1305, 16 KiB / 1 MiB | 1.01 / 1.02, 1.02 / 1.02-1.03 | 0.94 / 0.94-0.95, 0.95-0.96 / 0.95-0.96 |

AES on `pure/kernels/aesHw.ms`, measured by `src/bench/crypto/kernels/aesHw.ms`, which writes one output buffer from both kernels and prints the median and the best-round ratio. Each cell is the best-round .ms/C over three runs of nine rounds, `--release`, tree `66f761563bb`, 2026-12-02, beside a control build that times the C kernel on both sides, whose spread is the noise floor. rtx and m1m not quiet, the M3 Max at load 8-12:

| row | rtx | m1m (M1 Pro) | M3 Max |
|---|---|---|---|
| GCM seal AES-128, 64 B / 1 KiB | 0.91-0.98 / 0.90-0.94 | 0.97-0.98 / 0.95 | 0.98-0.99 / 1.00-1.01 |
| GCM seal AES-128, 16 KiB / 1 MiB | 0.90-0.94 / 0.91-0.94 | 0.92 / 0.93-0.94 | 1.03-1.07 / 1.04-1.07 |
| GCM seal AES-256, 16 KiB | 0.87-0.97 | 1.00 | 1.02-1.03 |
| CBC decrypt AES-128, 16 KiB | 0.61-0.98 | 0.93 | 0.87-0.88 |
| control, C against C | 0.94-1.03 | 0.99-1.03 | 0.96-1.03 |

Three changes brought the M3's CBC decryption from 2.4 to 0.87. The 8-block rounds are written straight-line per key size, because clang at `-O2` leaves the round loop rolled where the C has `#pragma clang loop unroll(full)`, and MetaScript has no unroll directive. The 8 blocks in flight sit in locals that never escape: kept in the wiped `Secrets` struct, whose address reaches the wipe's asm, every block took a store and a reload inside the latency-bound AES chain. The GHASH accumulator is carried in a local through the loop for the same reason. Rejected: one `noinline` function per key size, to keep clang from merging the three specialised copies, measured CBC 1.23-1.26 on the M3, because the blocks then cross the call through memory. Not pinned: the M3's 3-7% on GCM from 16 KiB, which the same build on m1m does not show. Taint (`tools/crypto/ctTaint.sh`: GCM seal and open and CBC encryption and decryption, the 1 KiB ones reaching the 8-block loops) and dudect (`aesGcmSeal`, `aesGcmSealLong`, `aesCbcEncrypt`, on rtx and the M3) pass on the AES kernel.

The vector ChaCha20 kernel is MetaScript (`pure/kernels/chacha20Simd.ms`: eight blocks on AVX2 and four on SSE2 on x86-64, NEON on arm64); its C form is the differential oracle `src/test/crypto/oracle/ciphers/chacha20Simd.c`, and `runtime/crypto/` holds no ChaCha code. Kernel against oracle in one process, interleaved, median of 9 rounds, `--release`, 2026-12-08: rtx 0.94-0.99 from 256 B to 1 MiB, m1m within 0.5% (`src/bench/crypto/kernels/chachaSimd.ms`, ledger `chacha-step3.md`). Through the public API (`sealIetfWithNonceSync` and `sealSync` of `std/crypto/chacha20`, `src/bench/crypto/kernels/chachaApi.ms`; main `d87e5cdf672a`, the C kernel, built as this tree with its diff reversed; 7 rounds, one process per side, order alternating per round, `--release`) the branch/main median ratio per size from 64 B to 1 MiB is 0.992-1.002 on m1m, against a main-against-main control of 0.980-1.005 (load 8-15), and 0.984-1.021 on rtx, against a control of 0.867-1.088 (load 31-35, so rtx resolves nothing under about 10% today). On rtx the 1 KiB and larger rows run `chacha20x16.ms` (AVX-512) first and do not time this kernel; only the 256 B row (the 4-block path) and the 64 B row (no vector work) do, and an AVX2-only API comparison is not possible because main's kernel does not read `MS_CRYPTO_CPUCAP`. A tier is turned off for a run by `MS_CRYPTO_CPUCAP=~0x<hex>` (bits of `runtime/crypto/cpuFeatures.h`: SHA256 1, SHA512 2, AES 4, VAES_AVX512 8, VAES_AVX2 16, AVX512 32, AVX512_IFMA 64, AVX2 128), read once at start-up and only clearing detected bits, as OpenSSL's `OPENSSL_ia32cap` does with `~`; a value of another form aborts. `MS_CRYPTO_PORTABLE=1` clears all of them. The 4-block path runs on an AVX2 host under `~0x80`: `src/test/crypto/suite.sh` has that cell (`cpuCapTests.cms`, 12 tests; rtx, 2026-12-08), and with the mask ignored in `cpuFeatures.h` its `cpuCapMaskTest.cms` fails on rtx while the kernel-against-oracle tests still pass, because both paths give the same bytes (the routing itself is not observable from the output). Taint (Valgrind 3.26, rtx, `chachaSimdXorLong` over the kernel alone and `xchachaSealLong`) reports 0 memcheck errors on the AVX2 path and under `MS_CRYPTO_CPUCAP=~0x80` (SSE2), with `leakyBranch` and `leakyIndex` caught and `noop` reporting that taint never arrived. Dudect (2000 x 20, seed per run): `chachaSimdXorLong` max t +1.44 on AVX2, +2.72 with AVX2 masked, +3.49 on arm64 (m1m); `xchachaSealLong` +2.83 (AVX-512 path), +1.38 AVX2 masked, +1.31 portable, +2.45 on arm64; `leakyBranch` +66.02 on rtx and +79.95 on m1m, nulls +0.75 to +2.03; upstream reports leakage above 10. Not run: taint on arm64 (no Valgrind provisioned for it), either tool on Windows, and the 4-block path through the public API on a Linux host without AVX2.

Matching the vendored C does not reach OpenSSL. At 16 KiB, the port's public seal (`apiParityBench.ms --measure` built `--release`, AES-256 key, three runs) against `openssl speed -evp <cipher> -bytes 16384 -seconds 2` (two runs) on the same host, tree `d8991f14765`, 2026-12-03, neither quiet:

| GB/s at 16 KiB | rtx (OpenSSL 3.5.5, load 35 on 32 threads) | m1m (OpenSSL 3.6.2, load 16.5 on 8 cores) |
|---|---|---|
| AES-256-GCM seal, port / OpenSSL | 4.0-5.4 / 20.8-21.5 | 3.7-3.8 / 6.6 |
| ChaCha20-Poly1305 seal, port / OpenSSL | 2.8-3.0 / 6.2-6.4 | 1.4-1.5 / 1.8 |

OpenSSL's AES-128-GCM reads 23.8-24.5 on rtx and 8.0 on m1m. The cause, measured 2026-12-04 by masking OpenSSL's CPU features at 16 KiB: on rtx (Ryzen 9 9950X) `OPENSSL_ia32cap=":~0x60000010000"` (AVX512F, VAES, VPCLMULQDQ off) takes its AES-128/256-GCM from 23.8-24.5 / 20.8-21.5 to 6.7 / 6.3 GB/s, under the 128-bit kernel here (7.2 / 6.3), and ChaCha20 alone from 9.3 to 5.0 against the AVX2 kernel here at 4.7; masking AVX512IFMA (`":~0x200000"`) takes ChaCha20-Poly1305 from 6.3 to 4.4, so its Poly1305 runs on IFMA. On the M3 Max `OPENSSL_armcap=0x7f` (no SHA3 and no 8-block EOR3 schedule) takes AES-128/256-GCM from 8.4 / 7.1 to 6.4 / 6.2, against 6.95 / 6.1 here. An empty `OPENSSL_ia32cap` reads as no features at all (0.2 GB/s), not as the default.

AES-GCM on x86-64 now has two wider kernels before the 128-bit one, chosen at run time by the conditions in `runtime/crypto/cpuFeatures.h` `msCpuDetect`: `pure/kernels/aesGcm512.ms` (VAES and VPCLMULQDQ on zmm with AVX512BW/VL: 16 blocks a pass, H^16..H^1, byte-masked tails) and `pure/kernels/aesGcm256.ms` (the same on ymm with Karatsuba GHASH over H^8..H^1, for VAES without usable zmm). `src/bench/crypto/kernels/aesGcmVaes.ms` on rtx, tree `25200bbe6c3`, 2026-12-04, load 16, beside `openssl speed -evp` in the same window (two runs):

| GB/s (wide kernels best of 9 rounds, 128-bit median) | 512-bit | 256-bit | 128-bit | OpenSSL 3.5.5 |
|---|---|---|---|---|
| AES-128-GCM seal, 16 KiB | 25.4 | 14.1 | 6.9 | 26.7-27.0 |
| AES-128-GCM seal, 1 MiB | 27.2 | 14.6 | 7.2 | |
| AES-256-GCM seal, 16 KiB | 22.3 | 13.0 | 6.3 | 22.5-23.1 |
| AES-256-GCM seal, 1 MiB | 24.1 | 13.4 | 5.2 | |

The Sync seal above them (`apiParityBench.ms --measure`, AES-256, 16 KiB) took 1268-1295 ns in that window against the 512-bit kernel's 743: of the difference, the 12-byte nonce costs 133 ns, one `getrandom` system call, and the returned Buffer's allocation 77 ns, zeroed or not (a loop of each, tree `25200bbe6c3`). Both wide kernels pass `src/test/crypto/port/aesGcmVaesKernelDiffTest.ms` against the 128-bit kernel (every length to 1100 bytes, every key size, associated data across vector edges, in place) built default and `--release --cpu=x86_64`, and dudect (`aesGcmSeal`, `aesGcmSealLong`, `aesGcm512SealLong`, `aesGcm256SealLong`) finds no leakage evidence on rtx. Taint does not reach them: under valgrind 3.26 the CPU probe reports only the 128-bit tier (rtx, 2026-12-04), because valgrind runs no VAES or AVX-512.

arm64 AES-GCM now runs on `pure/kernels/aesGcmArm.ms` before `aesHw.ms`, which stays its oracle (`src/test/crypto/port/aesGcmArmKernelDiffTest.ms`): 8 blocks a pass, the AES rounds of a pass beside a Karatsuba GHASH (three PMULL a block, middle terms folded two blocks at a time) of the previous pass against H^8..H^1, one reduction a pass. Seal GB/s, `src/bench/crypto/kernels/aesGcmArm.ms` built `--release`, new / old kernel / `openssl speed -evp` (Homebrew 4.0.3) in the same call, tree `2deac35a4d8`, 2026-12-05:

| seal | m1m (M1 Pro, load 16-20) | M3 Max (load 7-9) |
|---|---|---|
| AES-128-GCM 1 KiB | 4.8 / 3.3 / 4.1 | 5.9 / 4.5 / 5.05 |
| AES-128-GCM 16 KiB | 8.1 / 5.3 / 7.7 | 9.9 / 6.9 / 9.5 |
| AES-256-GCM 16 KiB | 6.8 / 4.3 / 6.5 | 8.4 / 6.1 / 8.1 |
| AES-256-GCM 1 MiB | 6.9 / 4.3 / 6.7 | 8.8 / 6.1 / 8.55 |

Two changes closed the gap a first version left (0.80-0.87 of the old kernel's time, 18-25% behind OpenSSL on m1m): a per-block choice between the source and the output for the GHASH input cost 20% inside the 8-block loop and was hoisted out, and folding the middle terms two blocks at a time took 5%. EOR3 made no difference: a build where clang fused 72 `eor3` timed within 0.3% on m1m. dudect (`aesGcmArmSealLong`) finds no evidence on the M3; taint cannot run there (no valgrind on macOS arm64).

The Sync seal's per-call work, measured 2026-12-05 by stage timers on rtx at `--release` (XChaCha20-Poly1305 64 B: the nonce's `getrandom` 127 ns, HChaCha20 134, the Poly1305 key block 152, the XOR 138, Poly1305 43, the Buffer 12), took two changes. ChaCha20 under 256 bytes takes the Poly1305 key and the first 192 stream bytes from one four-block pass of the vector kernel into a stack scratch the call wipes, and a tail above one block takes one four-block pass (`chacha.ms`, pinned by `src/test/crypto/port/chachaTailTest.ms` at the 63-65, 191-193 and 255-257 byte edges); AES `sealSync` draws its nonce straight into the output (`aesSealLayoutTest.ms`). Seal ns, same call, interleaved, load 17-30, before / after: XChaCha20-Poly1305 64 B 610 / 495, 200 B 940 / 735, 1500 B 1310 / 1155; ChaCha20-Poly1305 64 B 350 / 240, 200 B 665 / 477. Then the nonce: Linux `ms_random_fill` (`runtime/crypto/randomFill.h`) calls libc `getrandom` through a weak reference when the loader resolves it, which glibc 2.41 and later serve from the vDSO, and the system call otherwise. A program keeps needing only `GLIBC_2.17`: the reference is `getrandom@GLIBC_2.25` with the weak flag on its version need, and glibc's loader skips a weak version it lacks (`elf/dl-version.c` `match_symbol`, read, not run on an old glibc). On rtx (glibc 2.43), same call, three interleaved passes at load 5: AES-256-GCM `sealSync` 64 B 225-228 to 134-139 ns, XChaCha20-Poly1305 64 B 571-577 to 517-521, `randomBytesSync(12)` 134 to 46; `strace -c` counts 2 `getrandom` system calls where the old build made 376,692.

`aesGcmVaesKernelDiffTest.ms` and `chacha20x16KernelDiffTest.ms` run with `src/test/crypto/port/cDiffTests.cms` since 2026-12-06 and skip a kernel the CPU lacks, as the arm64 test does on x86; before that no lane ran them.

ChaCha20-Poly1305 on x86-64 has a wider tier for each half, chosen the same way: `pure/kernels/chacha20x16.ms` (AVX-512F on zmm, sixteen blocks a pass over whole 1024-byte chunks, before the AVX2 kernel) and `pure/kernels/poly1305Ifma.ms` (AVX-512 IFMA: eight lanes of 44/44/42-bit limbs, each pass multiplying every lane by r^8 with 52-bit multiply-adds, taken from 16 blocks, before the AVX2 loop; `poly1305HwAead` makes the powers r^5..r^8 only when a stream has 256 bytes and the tier is present, and they do not show: 70 ns at 192 B without them, 67 at 256 B with them). A loop of each layer in one process on rtx, `--release`, tree `2c8cd322628`, 2026-12-05, load 12-14, two runs within 3%, beside `openssl speed -evp chacha20-poly1305` and `-evp chacha20` in the same call (their rows converted from bytes a second):

| ns a call | `chacha20Xor` | `poly1305HwAead` | `chacha20Poly1305SealInto` | Sync seal | OpenSSL 3.5.5 seal / ChaCha20 |
|---|---|---|---|---|---|
| 64 B | 137 | 42 | 337 | 595 | 108 / 104 |
| 256 B | 136 | 67 | 359 | 617 | 121 / 106 |
| 1 KiB | 132 | 105 | 395 | 662 | 185 / 119 |
| 16 KiB | 1717 | 870 | 2738 | 3086 | 2556 / 1706 |

At 16 KiB both kernels are at OpenSSL's (its Poly1305 is the difference of its two rows, about 850 ns), and what is left is paid once a call: about 155 ns in the core seal outside both kernels and 260-350 ns in the Sync entry above it (the nonce's `getrandom`, the returned Buffer and its copy), so the Sync seal reads 5.3 GB/s against 6.4 at 16 KiB and 5.5 times OpenSSL's time at 64 B; neither part is traced further. Before the IFMA tier the Sync seal took 3.50-3.64 us at 16 KiB and 3.06-3.15 after, interleaved in one call at load 25-47 (the before build is the same tree with the tier's threshold out of reach), and `src/bench/crypto/kernels/poly1305x64.ms` read the kernel at 0.78, 0.65, 0.67 and 0.67 of the C oracle's time at 64 B, 1 KiB, 16 KiB and 1 MiB. `src/test/crypto/port/poly1305x64KernelDiffTest.ms` reaches the tier on rtx (every length to 2100 bytes, an unaligned offset, all-ones and clamp-edge keys, to 1 MiB; built default, `--release --cpu=x86_64` and `--danger`, and 0 of 4 pass with one shift of the reduction changed), and dudect `xchachaSealLong` (64 blocks) finds no leakage evidence (largest t 1.26). Dudect also calls each kernel directly (`chacha512XorLong`, 2048 bytes, and `poly1305IfmaLong`, 64 blocks on limbs drawn from the secret, which the IFMA instructions time the same as the powers of one r; each throws if the kernel takes less than its whole input) and finds no leakage evidence on rtx, tree `fd550837571`, 2026-12-06, load 24, 2000 x 20 measurements: largest t 1.65 and 1.11, against 79.6 for `leakyBranch` and 3.85 and 1.50 for the `--null` controls. Taint does not reach either tier: under valgrind 3.26 `chacha512Available()` and `poly1305IfmaAvailable()` both read false on rtx, true natively. A build of both kernels' importers raises no warning on macOS arm64, wasm32 and linux x86-64 (there `dudectRun.ms` built `--danger --cc=clang` on rtx). Not run: ASan (rtx's toolchain ships no ASan runtime), and any host but rtx, the only one here with AVX-512.

With the Linux nonce through libc `getrandom` as well (tree `d8a926a934d` plus the `randomFill.h` change above), the public seal against `openssl speed -elapsed -evp chacha20-poly1305 -seconds 2` (OpenSSL 3.5.5) on rtx, three rounds interleaved in one call, `apiParityBench.ms --measure` built `--release`, 2026-12-06, load 22-28 from gates beside it:

| ChaCha20-Poly1305 seal | `sealSync` ns | OpenSSL ns | ratio |
|---|---|---|---|
| 64 B | 431.9-437.8 | 110-112 | 3.9 |
| 16 KiB | 3013.6-3031.4 | 2586-2621 | 1.16 |

The two do different work: `sealSync` is XChaCha20-Poly1305, so it draws a 24-byte nonce, runs an HChaCha20 and returns a new Buffer, while `openssl speed` encrypts in place under one context with no nonce drawn. At the layer they share, `chacha20Poly1305SealInto` reads 1.07 of OpenSSL's time at 16 KiB in the table above.

### At `--release`, the build an application ships

The table above was built `--danger`, which drops the bound and overflow checks. `--release` keeps them, and until 2026-11-24 the port's byte loops paid one of each per byte where the vendored C pays none. The same-process benches of `src/bench/crypto/vendor/` built `--release` read, as the port's time over the vendor's on m1m before the fix: PBKDF2-SHA256 2.18, HMAC-SHA256 on 64 B 1.63, SHA-512 on 64 B 1.62, SHA-1 and MD5 1.25-1.60, AES-CBC encryption from 1 KiB up 1.42-1.51, BLAKE2b 1.32-1.37, RIPEMD-160 1.17-1.19, X25519 1.12; built `--danger` on rtx the same rows read 0.77-1.03 and X25519 1.22.

What removed the checks is the compiler's own proof (`src/test/c/guardFactProofs.ms`), so the code stays checked wherever the proof does not reach:

- a block function opens with `if (off < 0 || off + 64 > data.length) unreachable(...)` and reads `data[off + c]` itself; the same read through a helper, `@inline` or not, keeps its check, which is why `sha2.ms` and `blake2b.ms` write their loads out;
- a word written as four bytes takes a guard per word (`const at = 4 * w; if (w >= state.length || at < 0 || at + 4 > out.length) unreachable(...)`); a guard on `4 * words` before the loop proves nothing about `4 * w`;
- a copy is a `for` over one span's `length`, eight bytes under one guard on the other span (`copyTail` in `hash.ms`); a `size` parameter guarded against both lengths, or a `while (a && b)` condition, proves nothing;
- a fixed array under a loop with literal bounds needs no guard, so an HMAC keeps its pads, both states and the inner digest in fixed arrays on the stack (`hmacStackInto`), which also removes its four allocations, and a PBKDF2 round keeps its digest as chaining words (`hashDigestAfter`), on JS too.

To see what a change leaves checked, emit with a compiler that loads the tree's std (`cp "$(command -v msc)" builder; ./builder build <bench>.ms --release --emit=c`) and count `msSpanAccess(` in the function under `out/release/`.

After the fix and the 51-bit field, every bench of `src/bench/crypto/vendor/` built `--release`, in one `run-remote.sh --quiet` window on m1m (tree `95d88e63f2aee5c63904a0ccdace250b6ba05911`, 2026-11-24, load 5.3 at the start and 4.1 at the end); each cell is the port's time over the vendor's, below 1 the port is faster:

| operation | 64 B | 1 KiB | 64 KiB |
|---|---|---|---|
| SHA-256 | 1.08 | 1.03 | 1.01 |
| SHA-512 | 1.14 | 1.01 | 1.00 |
| SHA-1 | 1.08 | 0.99 | 0.98 |
| MD5 | 1.08 | 1.00 | 1.00 |
| SHA3-256 / SHA3-512 | 0.84 / 0.69 | 0.92 / 0.91 | 0.93 / 0.95 |
| BLAKE2b | 0.88 | 1.00 | 1.01 |
| RIPEMD-160 | 0.99 | 1.00 | 1.01 |
| HMAC-SHA256 | 0.97 | 1.00 | 1.02 |
| AES-GCM seal | 0.45 | 0.60 | 0.98 |
| AES-CBC encrypt | 0.56 | 0.42 | 0.42 |
| ChaCha20-Poly1305 seal | 0.70 | 0.85 | 0.99 |

| operation | port's time over the vendor's |
|---|---|
| PBKDF2-SHA256, per iteration | 0.93 |
| Argon2id, 1 MiB t=1 / 19 MiB t=2 | 0.94 / 0.87 |
| Ed25519 sign / verify, 64 B | 0.62 / 0.54 |
| X25519 shared secret | 0.68 |
| P-256 sign / verify / ECDH | 0.54 / 0.59 / 0.74 |
| P-384 sign / verify / ECDH | 0.79 / 0.83 / 1.02 |
| RSA-2048 sign / verify / OAEP encrypt | 0.92 / 0.32 / 0.33 (before the unblinded padded exponents and the IFMA path; not re-measured against the vendor) |

The rows still behind the vendor are the 64-byte one-shot digests, 7 to 14% (10 to 30 ns a call), and P-384 ECDH. Not in this table: an rtx column from a quiet window (the same benches at load 14-17 on rtx the same day read PBKDF2 0.89, HMAC-SHA256 0.89-0.92 on 64 B, SHA-512 0.92-0.97 from 1 KiB up, SHA-1 0.77, AES-CBC 0.34-0.55, X25519 0.96, Ed25519 0.80 / 0.77), HKDF, which has no same-process bench, and Windows, where only the suite ran.
