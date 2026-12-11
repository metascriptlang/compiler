# std/crypto bench baseline

Each table is one `src/bench/run.sh crypto 3` run: the median of three runs per arm, each run itself the median of
three rounds of at least 250 ms. `candidate` is std/crypto on the C backend built `--release`; `js` is the same
`bench.ms` built `--target=js` and run by node, so an async row there is WebCrypto and a Sync row is the portable
code of `std/crypto/pure`; `node` is `bench.node.mjs` on node:crypto, always its synchronous call. The command:

```
~/metascript/.gate-host/run-remote.sh <host flags> -- sh -c 'cp "$(command -v msc)" builder && \
  ./builder build src/index.ms --danger --lto=off --output=msc-cand && \
  MSC=./msc-cand MSBENCH_COMMIT=<sha> src/bench/run.sh crypto 3'
```

The hosts are shared, so a table carries its load; compare a new run against the table of the same host only.

## m1m — Apple M1 Pro, macOS arm64, node 24.1.0

Commit `2ff2a96f6a8`, tree `ed5b3421a64`, 2026-11-03, load 13.1 before, 13.5 after (8 cores).

| row | unit | candidate | node |
|---|---|---|---|
| sha256 digest 32 B | us/op | 0.078 | 0.57 |
| sha256 digest 1 KB | MB/s | 2101 | 1031 |
| sha256 digest 64 KB | MB/s | 2380 | 2344 |
| sha256 digest 1 MB | MB/s | 2341 | 2403 |
| sha512 digest 64 B | us/op | 0.134 | 0.607 |
| sha512 digest 1 MB | MB/s | 1416 | 1408 |
| hmac-sha256 32 B | us/op | 0.213 | 1.273 |
| pbkdf2-sha256 100k | us/op | 7305 | 21306 |
| hkdf-sha256 32 B | us/op | 0.718 | 6.834 |
| randomBytes 32 B | us/op | 0.28 | 1.132 |
| ed25519 sign 64 B | us/op | 35.1 | 30.7 |
| ed25519 verify 64 B | us/op | 103.5 | 85.7 |
| x25519 shared | us/op | 70.7 | 32.0 |
| aes-256-gcm seal 1 MB | MB/s | 5200 | 3203 |
| chacha20-poly1305 seal 1 MB | MB/s | 1531 | 1530 |
| sha256 stream 16x64 KB | MB/s | 2270 | 2392 |

The rows behind node are the 25519 field (Monocypher's 10x25.5-bit limbs) and, within 3 to 5%, sha256 at 1 MB.

## rtx — AMD Ryzen 9 9950X, Linux x86_64, node 24.1.0

Commit `43cc3103de9`, tree `be370ad7937`, 2026-11-05, load 2.73 before, 1.25 after (32 threads), `--cores 2`.

| row | unit | candidate | js | node |
|---|---|---|---|---|
| sha256 digest 32 B | us/op | 0.046 | 1.412 | 0.922 |
| sha256 digest 1 KB | MB/s | 2392 | 131 | 767 |
| sha256 digest 64 KB | MB/s | 2677 | 157 | 2584 |
| sha256 digest 1 MB | MB/s | 2663 | 157 | 2680 |
| sha512 digest 64 B | us/op | 0.206 | 8.744 | 1.065 |
| sha512 digest 1 MB | MB/s | 724 | 9.7 | 1551 |
| sha256 digest 1 MB async | MB/s | 2655 | 1332 | 2681 |
| sha1 digest 1 MB | MB/s | 1073 | 180 | 2823 |
| md5 digest 1 MB | MB/s | 1001 | 361 | 1144 |
| blake2b-512 digest 1 MB | MB/s | 848 | 25.8 | 1886 |
| hmac-sha256 32 B | us/op | 0.182 | 6.251 | 1.343 |
| pbkdf2-sha256 100k | us/op | 7654 | 11788 | 11547 |
| hkdf-sha256 32 B | us/op | 0.462 | 16.09 | 5.301 |
| randomBytes 32 B | us/op | 0.136 | 1.41 | 1.274 |
| argon2id t3 m4M p1 | us/op | 1694 | 117780 | - |
| ed25519 sign 64 B | us/op | 21.3 | 21.8 | 16.8 |
| ed25519 signSync 64 B | us/op | 21.2 | 188.5 | 16.7 |
| ed25519 verify 64 B | us/op | 59.2 | 57.1 | 46.8 |
| x25519 shared | us/op | 40.4 | 26.7 | 21.0 |
| aes-256-gcm seal 1 MB | MB/s | 6763 | 263 | 3463 |
| aes-256-gcm open 1 MB | MB/s | 7216 | 263 | 3580 |
| aes-256-gcm sealSync 1 MB | MB/s | 6752 | 43.9 | 3496 |
| aes-256-cbc encrypt 1 MB | MB/s | 1001 | 221 | 1349 |
| chacha20-poly1305 seal 1 MB | MB/s | 3536 | 73.4 | 3365 |
| chacha20-poly1305 open 1 MB | MB/s | 3546 | 74.4 | 3304 |
| rsa-2048 sign pkcs1 64 B | us/op | 3022 | 233 | 169 |
| rsa-2048 verify pkcs1 64 B | us/op | 74.0 | 34.9 | 12.7 |
| rsa-2048 oaep decrypt 32 B | us/op | 2975 | 235 | 170 |
| ecdsa-p256 sign 64 B | us/op | 166 | 23.0 | 13.2 |
| ecdsa-p256 verify 64 B | us/op | 581 | 41.7 | 34.4 |
| ecdh-p256 shared | us/op | 390 | 86.7 | 51.7 |
| sha256 stream 16x64 KB | MB/s | 2628 | 155 | 2679 |

Each MetaScript row awaits its async form per op while node calls its sync form, so a gap is the whole API path, not
the engine alone; OAEP decrypt and ECDH on C also import and destroy a PSA key per call (`runtime/crypto/rsa/rsa.c`,
`runtime/crypto/curves/ec.c`). The verify and open rows were timed before `bench.ms` checked their results outside
the clock; the one-round run of the checked bench (rtx, rc 0, every verify and open row present) shows they time the
success path.

The numbers in the next two paragraphs are those of 2026-11-05; the tables of 2026-12-04 and 2026-12-06 below replace them.

C rows behind node: RSA-2048 (sign and decrypt 18x, verify 6x) and P-256 (sign 13x, verify 17x, ECDH 8x) on mbedTLS
PSA; sha1 (2.6x), blake2b-512 (2.2x) and sha512 (2.1x) at 1 MB; aes-256-cbc (1.35x); the three 25519 rows (1.2-1.9x).

JS rows: WebCrypto reaches node's speed only where a call carries little data (RSA, ECDSA, Ed25519, X25519, PBKDF2).
On 1 MB inputs it runs at a tenth of node (aes-gcm 263 vs 3463 MB/s) or half (sha256 async 1332 vs 2681), because
`Buffer` on JS is a plain `Array` and each call copies it into a `Uint8Array` and back (`msAesGcmSeal` and
`msAesBytes` in `std/crypto/aes/index.jms`). The Sync rows run the portable code and are 4x (ed25519 signSync) to
160x (sha512) behind node; argon2id takes 118 ms per hash against 1.7 ms on C.

### rtx and m1m, 2026-12-11, the RSA and EC rows at the close of arc crypto-wide-kernels

The nine RSA and EC rows only, as `bench.ms`'s and `bench.node.mjs`'s own rows (copies with the other rows cut, harness unchanged), arms `candidate node` alternating in each round, `src/bench/run.sh crypto 9`, `--release`. Tree: main `e5ca4b285634` plus the three commits of `fix-sized-array-param-ptr` (landed as `7dcbd4163dd7`); the cleanup slice landed after it moves no measured path. `msc-cand` built from that tree in the same call. node v24.1.0. Cells are the median of nine rounds; the ratio column is the median of the nine per-round ratios.

m1m (Apple M1 Pro, Darwin arm64, no IFMA), one `--quiet 8` window (ledger `QUIET BEGIN` 2026-12-10T23:43:28Z, `QUIET END` 23:48:37Z), load 13.5 before (the tail of the build) and 1.9 after; per-round ratios spread under 0.03:

| row | unit | candidate | node | C/node |
|---|---|---|---|---|
| rsa-2048 sign pkcs1 64 B | us/op | 1043.8 | 517.6 | 2.02x |
| rsa-2048 verify pkcs1 64 B | us/op | 24.66 | 16.78 | 1.47x |
| rsa-2048 oaep decrypt 32 B | us/op | 1045.1 | 519.3 | 2.02x |
| ecdsa-p256 sign 64 B | us/op | 26.36 | 20.45 | 1.29x |
| ecdsa-p256 verify 64 B | us/op | 67.10 | 55.16 | 1.22x |
| ecdh-p256 shared | us/op | 60.82 | 82.58 | 0.74x |
| ecdsa-p384 sign 64 B | us/op | 77.73 | 573.7 | 0.14x |
| ecdsa-p384 verify 64 B | us/op | 213.4 | 468.3 | 0.45x |
| ecdh-p384 shared | us/op | 185.0 | 869.0 | 0.21x |

rtx (Ryzen 9 9950X, AVX-512 IFMA): no quiet window opened in eleven hours of waiting (gates ran back to back), so the table is a `--ab` run at load 17.2 before and 16.1 after (1-minute values; 39.4 and 34.8 over 15 minutes). The per-round ratios spread widely, so the range of the nine is given beside the median; compare a ratio only within this table:

| row | unit | candidate | node | C/node median | range of 9 |
|---|---|---|---|---|---|
| rsa-2048 sign pkcs1 64 B | us/op | 210.7 | 173.9 | 1.21x | 1.10-1.35 |
| rsa-2048 verify pkcs1 64 B | us/op | 16.40 | 13.55 | 1.21x | 1.12-1.88 |
| rsa-2048 oaep decrypt 32 B | us/op | 211.4 | 176.3 | 1.22x | 1.04-1.37 |
| ecdsa-p256 sign 64 B | us/op | 20.49 | 14.17 | 1.42x | 1.21-1.66 |
| ecdsa-p256 verify 64 B | us/op | 53.47 | 36.69 | 1.48x | 1.08-2.15 |
| ecdh-p256 shared | us/op | 48.06 | 54.36 | 0.90x | 0.85-1.20 |
| ecdsa-p384 sign 64 B | us/op | 52.36 | 426.2 | 0.12x | 0.11-0.17 |
| ecdsa-p384 verify 64 B | us/op | 148.4 | 359.7 | 0.42x | 0.35-0.59 |
| ecdh-p384 shared | us/op | 126.5 | 649.4 | 0.19x | 0.12-0.27 |

Two earlier whole-bench runs on rtx the same night (load 13.6 to 78.1) were dropped: node's own AES-GCM read 734-1263 MB/s against 3463 in the 2026-12-06 window, so the host, not the code, set those numbers.

### rtx and m1m, 2026-12-08, the RSA rows after the IFMA dual exponentiation and the unblinded padded exponents

Only the three RSA rows were re-run, as `bench.ms`'s own rows and `bench.node.mjs`'s (copies with the other rows cut, harness unchanged), `--release`, a fresh 2048-bit key per process. Each round ran this tree (`90e04b14f59e11627181fb039408ed5bb5283a2c`), main `d87e5cdf672a` and node one after another, eight rounds, uptime printed each round; cells are the median of the eight rounds, each round the harness's median of three. rtx (Ryzen 9 9950X, AVX-512 IFMA, node v24.1.0) load 31.99-41.84 in the rounds, so only the ratios within a round compare; m1m (Apple M1 Pro class, Darwin 25.5.0, node v24.1.0, no IFMA, so `ff.ms`) load 3.9-5.9.

| row | host | unit | this tree | main | node | tree / node | main / node |
|---|---|---|---|---|---|---|---|
| rsa-2048 sign pkcs1 64 B | rtx | us/op | 219.3 | 885.2 | 188.6 | 1.16 | 4.69 |
| rsa-2048 verify pkcs1 64 B | rtx | us/op | 17.2 | 17.5 | 15.2 | 1.13 | 1.15 |
| rsa-2048 oaep decrypt 32 B | rtx | us/op | 218.7 | 885.5 | 192.4 | 1.14 | 4.60 |
| rsa-2048 sign pkcs1 64 B | m1m | us/op | 1079.5 | 1353.8 | 533.2 | 2.02 | 2.54 |
| rsa-2048 verify pkcs1 64 B | m1m | us/op | 25.9 | 25.9 | 17.3 | 1.50 | 1.50 |
| rsa-2048 oaep decrypt 32 B | m1m | us/op | 1081.4 | 1356.5 | 535.2 | 2.02 | 2.53 |

Ranges over the eight rounds: rtx sign 211.8-229.7 (tree), 852.1-1216.2 (main), 183.4-224.3 (node); m1m sign 1078.4-1079.8, 1353.1-1355.1, 532.1-534.1. Not measured: Windows, an x86 host without AVX-512 (it runs `ff.ms`), the other rows of this file.

### rtx, 2026-12-06, C and JS against node, after the RSA blinding pair, the `ff.ms` kernels and the 64-bit P-256/P-384 field

Re-measured because arc crypto-node-remeasure landed three changes after the 2026-12-04 rows: the RSA private key keeps its blinding pair and squares it per use, `ff.ms` runs fixed-width Montgomery and gcd kernels, and the P-256/P-384 field runs on 64-bit limbs with a straight-line P-256 multiply. Tree: main `1766391228b` plus the bench commit just before the one that carries this section (rows `ecdsa-p384 sign/verify` and `ecdh-p384 shared` in `bench.ms` and `bench.node.mjs`); the candidate and the js build were made by `./msc` built from that tree in the same call (`msc build src/index.ms --danger --lto=off --output=msc`), the C row by `--release`. rtx (Ryzen 9 9950X, 32 threads), node v24.1.0, arms `candidate js node`, median of three rounds. One `--quiet 20` window of 7 min (ledger `QUIET BEGIN` 2026-12-05T20:09:32Z, `QUIET END` 20:16:30Z), load average 2.45, 4.40, 9.15 before and 1.30, 2.25, 6.43 after (the 1-minute value before is the tail of the one-round smoke run that ended 20 s earlier). `--cores 8` declared for the compiler build; the bench is single-threaded.

```
echo "candidate js node" > src/bench/crypto/arms     # as 2026-12-04: arms overwritten in the remote copy
~/metascript/.gate-host/run-remote.sh --quiet 20 --host rtx --cores 8 --job "crypto-node-remeasure: bench rows" -- bash -c \
  'msc build src/index.ms --danger --lto=off --output=msc; uptime; src/bench/run.sh crypto 3; uptime; \
   ./msc build scratch/ecBench.ms --release --output=ecBench && ./ecBench'
```

A ratio is time over node's time (us/op rows) or node's rate over the row's rate (MB/s rows), so above 1 is behind node. The js columns are WebCrypto on the async rows and `std/crypto/pure` on the Sync rows and the `stream` row, as on 2026-12-04. The 2026-12-04 table above has no P-384 rows, so those three have no earlier value.

| row | unit | candidate | js | node | C/node | js/node |
|---|---|---|---|---|---|---|
| sha256 digest 32 B | us/op | 0.052 | 0.391 | 0.918 | 0.06 | 0.43 |
| sha256 digest 1 KB | MB/s | 2413 | 315.2 | 783.1 | 0.32 | 2.48 |
| sha256 digest 64 KB | MB/s | 2777 | 409.6 | 2640 | 0.95 | 6.45 |
| sha256 digest 1 MB | MB/s | 2738 | 412.6 | 2746 | 1.00 | 6.65 |
| sha512 digest 64 B | us/op | 0.221 | 1.358 | 1.121 | 0.20 | 1.21 |
| sha512 digest 1 MB | MB/s | 998.6 | 176.9 | 1564 | 1.57 | 8.84 |
| sha256 digest 1 MB async | MB/s | 2744 | 2058 | 2751 | 1.00 | 1.34 |
| sha1 digest 1 MB | MB/s | 1448 | 480.3 | 2909 | 2.01 | 6.06 |
| md5 digest 1 MB | MB/s | 1041 | 601.2 | 1182 | 1.14 | 1.97 |
| blake2b-512 digest 1 MB | MB/s | 947.7 | 123.3 | 1921 | 2.03 | 15.58 |
| hmac-sha256 32 B | us/op | 0.149 | 1.729 | 1.305 | 0.11 | 1.32 |
| pbkdf2-sha256 100k | us/op | 6944 | 11756 | 11521 | 0.60 | 1.02 |
| hkdf-sha256 32 B | us/op | 0.578 | 17.12 | 5.303 | 0.11 | 3.23 |
| randomBytes 32 B | us/op | 0.129 | 1.384 | 1.227 | 0.11 | 1.13 |
| argon2id t3 m4M p1 | us/op | 3045 | 29733 | - | - | - |
| ed25519 sign 64 B | us/op | 13.59 | 23.31 | 16.56 | 0.82 | 1.41 |
| ed25519 signSync 64 B | us/op | 13.36 | 235.2 | 16.58 | 0.81 | 14.19 |
| ed25519 verify 64 B | us/op | 34.17 | 60.36 | 45.98 | 0.74 | 1.31 |
| x25519 shared | us/op | 28.4 | 28.93 | 20.52 | 1.38 | 1.41 |
| aes-256-gcm seal 1 MB | MB/s | 22083 | 113.1 | 3591 | 0.16 | 31.76 |
| aes-256-gcm open 1 MB | MB/s | 22473 | 123.2 | 3545 | 0.16 | 28.77 |
| aes-256-gcm sealSync 1 MB | MB/s | 22231 | 18.29 | 3559 | 0.16 | 194.62 |
| aes-256-cbc encrypt 1 MB | MB/s | 1535 | 106.4 | 1356 | 0.88 | 12.75 |
| chacha20-poly1305 seal 1 MB | MB/s | 5589 | 304.1 | 3477 | 0.62 | 11.43 |
| chacha20-poly1305 open 1 MB | MB/s | 5568 | 304.1 | 3416 | 0.61 | 11.23 |
| rsa-2048 sign pkcs1 64 B | us/op | 758.5 | 213.7 | 165.1 | 4.59 | 1.29 |
| rsa-2048 verify pkcs1 64 B | us/op | 14.84 | 28.23 | 12.59 | 1.18 | 2.24 |
| rsa-2048 oaep decrypt 32 B | us/op | 762.9 | 214.1 | 167.9 | 4.54 | 1.27 |
| ecdsa-p256 sign 64 B | us/op | 41.04 | 25.68 | 13.07 | 3.14 | 1.97 |
| ecdsa-p256 verify 64 B | us/op | 156.4 | 45.25 | 33.42 | 4.68 | 1.35 |
| ecdh-p256 shared | us/op | 140.2 | 92.06 | 50.19 | 2.79 | 1.83 |
| ecdsa-p384 sign 64 B | us/op | 116.4 | 437.8 | 399.8 | 0.29 | 1.10 |
| ecdsa-p384 verify 64 B | us/op | 463.8 | 363.5 | 331.9 | 1.40 | 1.10 |
| ecdh-p384 shared | us/op | 398.6 | 1316 | 612.8 | 0.65 | 2.15 |
| sha256 stream 16x64 KB | MB/s | 2772 | 399.2 | 2775 | 1.00 | 6.95 |
Same rows, 2026-12-04 run B to 2026-12-06 (C column, us/op; ratio to node in brackets): rsa-2048 sign 2462 (12.9x) to 758.5 (4.59x); oaep decrypt 2453 (13.8x) to 762.9 (4.54x); rsa verify 20.22 (1.07x) to 14.84 (1.18x); ecdsa-p256 sign 77.05 (5.56x) to 41.04 (3.14x); verify 310.8 (8.72x) to 156.4 (4.68x); ecdh-p256 272.1 (5.13x) to 140.2 (2.79x). Node's own time on the RSA and P-256 rows is 5-13% lower in this window than in run B (RSA sign 190.2 to 165.1 us), so the ratios fall less than the C times do. Rows outside RSA and EC (AES-GCM C 6274 to 22082 MB/s, sha1 1095 to 1448, and others) also differ from 2026-12-04, but this arc changed no code on those paths: other commits landed in between (for example the crypto-wide-kernels arc) and the 2026-12-04 run was at load 13-16, so none of those differences is attributed here.

Stage numbers, same window, `scratch/ecBench.ms` (an untracked scratch of the arc's EC lane; not in the repo): P-256 field multiply 19.2 ns, `mulDoubleBasePublic` 142.9 us (2026-12-04: 38 ns and 299 us); P-384 field multiply 39.1 ns, `mulDoubleBasePublic` 430.2 us (no earlier value). Not measured: m1m, Windows, aarch64, the `noble` arm, any host but rtx; RSA stage split (no timer in the tree; the lanes' same-call numbers are in `docs/STD-CRYPTO.md` §3); one window, so the run-to-run spread of the same tree is not known beyond the smoke run (1 round, load 3.46): RSA sign 770 us, P-256 verify 162 us.

### rtx, 2026-12-04, C and JS against node, after the `.ms` ports

Re-measured because `docs/STD-CRYPTO.md` §2 moved RSA, P-256/384, SHA, AES and Poly1305 onto `.ms` code after the table above. Commit `35cf1e5d785`, tree `902c25a92166869e26d533d80b2263f33e249a1e`, rtx (Ryzen 9 9950X, 32 threads), node v24.1.0. The candidate and the js build were made by the host's `msc` (`binary 8189bc23b4`, 2026-12-04T15:42:43+07:00; `~/.metascript/BUILD` reads `web 177f04c27 2026-10-20`), not by a build of the tree. Arms `candidate js node` only: `src/bench/crypto/arms` was overwritten in the remote copy (`noble`, `js-node` and `js-port` were not run). `--cores 2`, `--host rtx`, no `--quiet` window.

```
~/metascript/.gate-host/run-remote.sh --cores 2 --host rtx --job "<job>" -- sh -c 'echo "candidate js node" > src/bench/crypto/arms; \
  uptime; MSBENCH_COMMIT=35cf1e5d785 src/bench/run.sh crypto 3; uptime'
```

Two runs of `crypto 3`. Run B is the table: load 16.35 before, 13.09 after (32 threads). Run A ran on a loaded host (load 54.24 before, 29.15 after) and is not averaged in; its ratios are the last two columns. A ratio is time over node's time (us/op rows) or node's rate over the row's rate (MB/s rows), so above 1 is behind node. The js columns are WebCrypto on the async rows, and `std/crypto/pure` on the Sync rows (`digestSync`, `blake2bSync`, `hmacSync`, `randomBytesSync`, `signSync`, `sealSync`) and the `stream` row.

| row | unit | candidate | js | node | C/node | js/node | C/node, run A | js/node, run A |
|---|---|---|---|---|---|---|---|---|
| sha256 digest 32 B | us/op | 0.056 | 0.435 | 0.694 | 0.08 | 0.63 | 0.07 | 0.71 |
| sha256 digest 1 KB | MB/s | 2263 | 295.4 | 942.9 | 0.42 | 3.19 | 0.30 | 4.18 |
| sha256 digest 64 KB | MB/s | 2587 | 385.9 | 2501 | 0.97 | 6.48 | 1.03 | 16.53 |
| sha256 digest 1 MB | MB/s | 2580 | 391.3 | 2508 | 0.97 | 6.41 | 1.33 | 10.74 |
| sha512 digest 64 B | us/op | 0.237 | 1.368 | 1.526 | 0.16 | 0.90 | 0.27 | 1.96 |
| sha512 digest 1 MB | MB/s | 931.1 | 168.3 | 1103 | 1.18 | 6.55 | 1.40 | 10.86 |
| sha256 digest 1 MB async | MB/s | 2558 | 1717 | 2498 | 0.98 | 1.45 | 1.01 | 2.38 |
| sha1 digest 1 MB | MB/s | 1095 | 457.2 | 2648 | 2.42 | 5.79 | 2.59 | 13.98 |
| md5 digest 1 MB | MB/s | 946.1 | 567.1 | 1069 | 1.13 | 1.89 | 1.28 | 2.94 |
| blake2b-512 digest 1 MB | MB/s | 869.6 | 117.9 | 1782 | 2.05 | 15.11 | 1.38 | 15.94 |
| hmac-sha256 32 B | us/op | 0.183 | 1.831 | 1.236 | 0.15 | 1.48 | 0.10 | 1.63 |
| pbkdf2-sha256 100k | us/op | 7576 | 1.204e+04 | 1.217e+04 | 0.62 | 0.99 | 0.42 | 1.01 |
| hkdf-sha256 32 B | us/op | 0.627 | 17.53 | 5.824 | 0.11 | 3.01 | 0.10 | 3.25 |
| randomBytes 32 B | us/op | 0.205 | 1.29 | 1.142 | 0.18 | 1.13 | 0.14 | 1.28 |
| argon2id t3 m4M p1 | us/op | 3312 | 3.154e+04 | - | - | - | - | - |
| ed25519 sign 64 B | us/op | 14.63 | 25.03 | 17.61 | 0.83 | 1.42 | 0.63 | 1.40 |
| ed25519 signSync 64 B | us/op | 14.74 | 268 | 23.43 | 0.63 | 11.44 | 0.69 | 12.82 |
| ed25519 verify 64 B | us/op | 37.83 | 66.42 | 75.77 | 0.50 | 0.88 | 0.64 | 1.46 |
| x25519 shared | us/op | 30.46 | 40.01 | 29.72 | 1.03 | 1.35 | 1.42 | 1.55 |
| aes-256-gcm seal 1 MB | MB/s | 6274 | 95.37 | 1607 | 0.26 | 16.85 | 0.31 | 22.03 |
| aes-256-gcm open 1 MB | MB/s | 6613 | 91.45 | 2542 | 0.38 | 27.80 | 0.53 | 30.23 |
| aes-256-gcm sealSync 1 MB | MB/s | 6280 | 16.21 | 2213 | 0.35 | 136.48 | 0.53 | 168.68 |
| aes-256-cbc encrypt 1 MB | MB/s | 1436 | 93.85 | 1172 | 0.82 | 12.49 | 0.73 | 14.50 |
| chacha20-poly1305 seal 1 MB | MB/s | 3392 | 260.3 | 2286 | 0.67 | 8.78 | 0.73 | 12.08 |
| chacha20-poly1305 open 1 MB | MB/s | 3402 | 198 | 2736 | 0.80 | 13.82 | 0.63 | 10.27 |
| rsa-2048 sign pkcs1 64 B | us/op | 2462 | 220.1 | 190.2 | 12.94 | 1.16 | 19.58 | 1.67 |
| rsa-2048 verify pkcs1 64 B | us/op | 20.22 | 40.09 | 18.97 | 1.07 | 2.11 | 1.52 | 1.94 |
| rsa-2048 oaep decrypt 32 B | us/op | 2453 | 274.1 | 177.7 | 13.81 | 1.54 | 16.65 | 1.52 |
| ecdsa-p256 sign 64 B | us/op | 77.05 | 36 | 13.85 | 5.56 | 2.60 | 6.36 | 2.67 |
| ecdsa-p256 verify 64 B | us/op | 310.8 | 64.55 | 35.63 | 8.72 | 1.81 | 9.79 | 1.51 |
| ecdh-p256 shared | us/op | 272.1 | 97.11 | 53.02 | 5.13 | 1.83 | 4.80 | 1.84 |
| sha256 stream 16x64 KB | MB/s | 2585 | 378.7 | 2531 | 0.98 | 6.68 | 1.12 | 9.53 |

Raw logs stay on the measuring machine, not in the repo.

Not measured: m1m (its load average was 410 when the job was cancelled after 35 minutes in the queue, so a run there would time the other jobs), Windows, aarch64 Linux, the `noble` arm, and the Sync rows on any host but rtx. One host and two runs; node's own rate moved by up to 2x between the runs (aes-256-gcm seal 1351 and 1607 MB/s against 3463 on 2026-11-05), so a ratio under 1.5 on one run is not a difference.

Rows behind node on C in both runs, cause not traced: RSA-2048 sign (12.9x, 19.6x) and OAEP decrypt (13.8x, 16.7x), ECDSA P-256 verify (8.7x, 9.8x) and sign (5.6x, 6.4x), ECDH P-256 (5.1x, 4.8x), sha1 at 1 MB (2.4x, 2.6x), blake2b-512 at 1 MB (2.05x in run B, 1.4x in run A). RSA-2048 verify (1.07x, 1.5x), sha512 at 1 MB (1.18x, 1.4x), md5 and x25519 are within the spread of the runs. AES-256-CBC, AES-GCM, ChaCha20-Poly1305, Ed25519, PBKDF2, HKDF and HMAC are at or ahead of node. On the RSA and P-256 rows the js column (WebCrypto, async) is 1.2x to 2.6x behind node in run B.

JS Sync rows against node, run B (run A): sha256 1 MB 6.4x (10.7x), sha512 1 MB 6.6x (10.9x), sha1 1 MB 5.8x (14.0x), md5 1.9x (2.9x), blake2b-512 15.1x (15.9x), ed25519 signSync 11.4x (12.8x), aes-256-gcm sealSync 136x (169x), hmac-sha256 32 B 1.5x (1.6x), randomBytes 32 B 1.1x (1.3x); sha256 32 B and sha512 64 B are ahead of node in run B (0.63x and 0.90x). The 2026-11-05 range of 4x to 160x is now 1.1x to 136x; the causes of the large ones are not traced.

### rtx, 2026-11-04, the C-only table

Commit `2c3a0e48024`, tree `184c43ae6c1`, 2026-11-04, load 14.7 before, 6.5 after (32 threads).

| row | unit | candidate | node |
|---|---|---|---|
| sha256 digest 32 B | us/op | 0.047 | 0.851 |
| sha256 digest 1 KB | MB/s | 2344 | 856 |
| sha256 digest 64 KB | MB/s | 2611 | 2564 |
| sha256 digest 1 MB | MB/s | 2648 | 2713 |
| sha512 digest 64 B | us/op | 0.202 | 1.287 |
| sha512 digest 1 MB | MB/s | 741 | 1564 |
| hmac-sha256 32 B | us/op | 0.174 | 1.207 |
| pbkdf2-sha256 100k | us/op | 7839 | 11521 |
| hkdf-sha256 32 B | us/op | 0.442 | 5.604 |
| randomBytes 32 B | us/op | 0.134 | 1.494 |
| ed25519 sign 64 B | us/op | 20.8 | 17.0 |
| ed25519 verify 64 B | us/op | 57.8 | 46.1 |
| x25519 shared | us/op | 39.7 | 21.3 |
| aes-256-gcm seal 1 MB | MB/s | 6890 | 3324 |
| chacha20-poly1305 seal 1 MB | MB/s | 3594 | 3432 |
| sha256 stream 16x64 KB | MB/s | 2631 | 2593 |

The rows behind node are sha512 at 1 MB (half of node's speed; on m1m it ties), the three 25519 rows, and, within
3%, sha256 at 1 MB.

## m1m — the C backend after the port and the C speed pass

`src/bench/run.sh crypto 1` with arms `candidate node`, the candidate built from the tree (`--danger --lto=off`), in a
`run-remote.sh --quiet` window after the same-process benches of `docs/STD-CRYPTO.md` §6: tree
`95d88e63f2aee5c63904a0ccdace250b6ba05911` (commit `b9cf6c16b3c`), 2026-11-24, load 3.7 before, 2.7 after. `candidate` is
the `.ms` port on C built `--release`; in the m1m table above it was the vendored C.

| row | unit | candidate | node |
|---|---|---|---|
| sha256 digest 32 B | us/op | 0.08 | 0.552 |
| sha256 digest 1 KB | MB/s | 2125 | 1076 |
| sha256 digest 64 KB | MB/s | 2425 | 2430 |
| sha256 digest 1 MB | MB/s | 2429 | 2452 |
| sha512 digest 64 B | us/op | 0.146 | 0.589 |
| sha512 digest 1 MB | MB/s | 1411 | 1453 |
| sha256 digest 1 MB async | MB/s | 2431 | 2479 |
| sha1 digest 1 MB | MB/s | 828 | 2437 |
| md5 digest 1 MB | MB/s | 654 | 666 |
| blake2b-512 digest 1 MB | MB/s | 1048 | 1063 |
| hmac-sha256 32 B | us/op | 0.189 | 1.246 |
| pbkdf2-sha256 100k | us/op | 6568 | 20539 |
| hkdf-sha256 32 B | us/op | 0.912 | 6.409 |
| randomBytes 32 B | us/op | 0.237 | 1.073 |
| argon2id t3 m4M p1 | us/op | 3870 | - |
| ed25519 sign 64 B | us/op | 20.9 | 29.1 |
| ed25519 signSync 64 B | us/op | 20.8 | 29.6 |
| ed25519 verify 64 B | us/op | 52.4 | 82.0 |
| x25519 shared | us/op | 48.3 | 30.4 |
| aes-256-gcm seal 1 MB | MB/s | 4106 | 3240 |
| aes-256-gcm open 1 MB | MB/s | 4157 | 3336 |
| aes-256-gcm sealSync 1 MB | MB/s | 4140 | 3284 |
| aes-256-cbc encrypt 1 MB | MB/s | 1012 | 1080 |
| chacha20-poly1305 seal 1 MB | MB/s | 1491 | 1580 |
| chacha20-poly1305 open 1 MB | MB/s | 1474 | 1573 |
| rsa-2048 sign pkcs1 64 B | us/op | 3936 | 518 |
| rsa-2048 verify pkcs1 64 B | us/op | 31.4 | 16.9 |
| rsa-2048 oaep decrypt 32 B | us/op | 3990 | 518 |
| ecdsa-p256 sign 64 B | us/op | 133 | 20.7 |
| ecdsa-p256 verify 64 B | us/op | 505 | 55.1 |
| ecdh-p256 shared | us/op | 424 | 82.7 |
| sha256 stream 16x64 KB | MB/s | 2420 | 2468 |

Against the vendored C of the 2026-11-03 table on the same host: pbkdf2-sha256 7305 -> 6568 us, ed25519 sign 35.1 -> 20.9
and verify 103.5 -> 52.4, x25519 70.7 -> 48.3, hmac-sha256 0.213 -> 0.189, sha256 at 32 B 0.078 -> 0.08; hkdf-sha256
0.718 -> 0.912 and sha512 at 64 B 0.134 -> 0.146 are slower, and no same-process bench says whether that is the port
or the runtime between the two dates (`Buffer` became a class on 2026-11-09). Before the C speed pass the same bench
read pbkdf2 15127 us, aes-256-cbc 300 MB/s, hmac 0.35 us and x25519 76.1 us on this host (2026-11-23, tree of
`2b6455be07a`, load 14.8), because `--release` kept a bound check per byte in the port's loops (`docs/STD-CRYPTO.md` §6).
Behind node: sha1 at 1 MB (node runs the Armv8 SHA-1 instructions, the port has no SHA-1 kernel), x25519, and the
RSA and P-256 rows.

## rtx — the MetaScript port on JS against noble, one round

`js-port` is `bench.ms` built `--target=js` and run by node 24.1.0 with `crypto.subtle` removed, so every row, async
included, runs the port in `std/crypto/pure`; `noble` is `bench.noble.mjs` on @noble/hashes, curves and ciphers
2.4.0. One round only (`src/bench/run.sh crypto 1` with arms `js-port noble`, a smoke run), tree of 2fe17f02cfa plus
the two arms, 2026-11-09, load 1.20 before, 1.95 after. noble has no RSA.

| row | unit | js-port | noble |
|---|---|---|---|
| sha256 digest 32 B | us/op | 1.606 | 0.665 |
| sha256 digest 1 KB | MB/s | 111.696 | 292.878 |
| sha256 digest 64 KB | MB/s | 111.582 | 350.115 |
| sha256 digest 1 MB | MB/s | 107.375 | 346.227 |
| sha512 digest 64 B | us/op | 8.863 | 1.259 |
| sha512 digest 1 MB | MB/s | 9.507 | 182.545 |
| sha256 digest 1 MB async | MB/s | 81.561 | 345.382 |
| sha1 digest 1 MB | MB/s | 122.403 | 451.859 |
| md5 digest 1 MB | MB/s | 202.673 | 137.433 |
| blake2b-512 digest 1 MB | MB/s | 25.225 | 79.825 |
| hmac-sha256 32 B | us/op | 4.116 | 2.625 |
| pbkdf2-sha256 100k | us/op | 128828.585 | 58535.765 |
| hkdf-sha256 32 B | us/op | 13.227 | 4.72 |
| randomBytes 32 B | us/op | 1.715 | 1.216 |
| argon2id t3 m4M p1 | us/op | 96912.941 | 29561.97 |
| ed25519 sign 64 B | us/op | 248.77 | 273.287 |
| ed25519 signSync 64 B | us/op | 247.21 | 270.093 |
| ed25519 verify 64 B | us/op | 568.175 | 631.803 |
| x25519 shared | us/op | 495.032 | 557.945 |
| aes-256-gcm seal 1 MB | MB/s | 17.788 | 100.684 |
| aes-256-gcm open 1 MB | MB/s | 17.866 | 103.331 |
| aes-256-gcm sealSync 1 MB | MB/s | 17.757 | 104.39 |
| aes-256-cbc encrypt 1 MB | MB/s | 11.986 | 187.233 |
| chacha20-poly1305 seal 1 MB | MB/s | 32.943 | 346.333 |
| chacha20-poly1305 open 1 MB | MB/s | 32.977 | 350.89 |
| rsa-2048 sign pkcs1 64 B | us/op | 2061.343 | - |
| rsa-2048 verify pkcs1 64 B | us/op | 105.303 | - |
| rsa-2048 oaep decrypt 32 B | us/op | 2091.025 | - |
| ecdsa-p256 sign 64 B | us/op | 585.689 | 255.057 |
| ecdsa-p256 verify 64 B | us/op | 1087.594 | 1167.18 |
| ecdh-p256 shared | us/op | 525.712 | 1468.931 |
| sha256 stream 16x64 KB | MB/s | 110.359 | 349.984 |

Read: the curves run as fast as noble (Ed25519, X25519, ECDSA verify within 12%; ECDH 2.8 times faster, ECDSA sign 2.3
times slower). The 32-bit hashes are 3 to 4 times slower (SHA-256 107 against 346 MB/s), the 64-bit ones far slower
(SHA-512 9.5 against 183 MB/s, BLAKE2b 25 against 80), and the ciphers 6 to 15 times slower (AES-256-GCM 18 against 101
MB/s, ChaCha 33 against 346). MD5 is faster.

Where the gap comes from, same host and day, load 1.49 before, 2.34 after: the js-port rows by build mode, one round
each, MB/s (pbkdf2 and the curves us/op).

| row | default | `--release` | `--danger` | noble |
|---|---|---|---|---|
| sha256 digest 1 MB | 101.9 | 108.6 | 131.0 | 346.2 |
| sha512 digest 1 MB | 9.35 | 9.48 | 16.3 | 182.5 |
| blake2b-512 digest 1 MB | 25.1 | 25.4 | 39.5 | 79.8 |
| aes-256-gcm sealSync 1 MB | 17.8 | 17.6 | 25.5 | 104.4 |
| chacha20-poly1305 seal 1 MB | 32.9 | 33.3 | 37.9 | 346.3 |
| pbkdf2-sha256 100k | 130216 | 117943 | 96756 | 58536 |

The checks the default build keeps (overflow, bounds) cost 1.3 to 1.7 times; the rest of the gap is the code shape. A
`node --cpu-prof` of 20 SHA-512 digests of 1 MB built `--danger`: 57.5% self time in `compress512Block`, 19.4% in
`rotrHigh` and 12.2% in `rotrLow`, which take the rotation count as an argument, branch on it and are not inlined, and
every `uint32` result is normalised with `>>> 0`, so values above 2^31 leave the int32 range. noble rotates with one
function per constant count and computes in int32 (`| 0`).

## rtx — the MetaScript port on JS against noble, after the JS pass

Same arms and recipe as the table above (`src/bench/run.sh crypto 1`, arms `js-port noble`, node 24.1.0 with
`crypto.subtle` removed, noble 2.4.0, one round), on main `0eaed8d8f6f`, 2026-11-20, with the host's copied `msc`
(`042e4d5e23e`) loading this tree's std. rtx was shared with gates: load 16.2 before, 15.3 after, so compare ratios
within this table, not absolute numbers against the one above.

| row | unit | js-port | noble |
|---|---|---|---|
| sha256 digest 32 B | us/op | 1.783 | 0.774 |
| sha256 digest 1 KB | MB/s | 171.174 | 266.176 |
| sha256 digest 64 KB | MB/s | 224.175 | 319.796 |
| sha256 digest 1 MB | MB/s | 229.368 | 302.493 |
| sha512 digest 64 B | us/op | 2.281 | 1.411 |
| sha512 digest 1 MB | MB/s | 125.13 | 164.193 |
| sha256 digest 1 MB async | MB/s | 229.555 | 313.257 |
| sha1 digest 1 MB | MB/s | 295.731 | 449.019 |
| md5 digest 1 MB | MB/s | 358.84 | 122.578 |
| blake2b-512 digest 1 MB | MB/s | 89.921 | 73.314 |
| hmac-sha256 32 B | us/op | 3.035 | 2.843 |
| pbkdf2-sha256 100k | us/op | 119887.263 | 64863.1 |
| hkdf-sha256 32 B | us/op | 10.259 | 5.205 |
| randomBytes 32 B | us/op | 1.519 | 1.438 |
| argon2id t3 m4M p1 | us/op | 61902.765 | 33464.445 |
| ed25519 sign 64 B | us/op | 305.55 | 325.123 |
| ed25519 signSync 64 B | us/op | 327.056 | 310.532 |
| ed25519 verify 64 B | us/op | 610.498 | 762.324 |
| x25519 shared | us/op | 622.724 | 619.098 |
| aes-256-gcm seal 1 MB | MB/s | 16.52 | 84.079 |
| aes-256-gcm open 1 MB | MB/s | 16.035 | 92.395 |
| aes-256-gcm sealSync 1 MB | MB/s | 16.368 | 93.213 |
| aes-256-cbc encrypt 1 MB | MB/s | 12.074 | 176.349 |
| chacha20-poly1305 seal 1 MB | MB/s | 145.148 | 278.128 |
| chacha20-poly1305 open 1 MB | MB/s | 160.001 | 187.331 |
| rsa-2048 sign pkcs1 64 B | us/op | 2397.402 | - |
| rsa-2048 verify pkcs1 64 B | us/op | 116.576 | - |
| rsa-2048 oaep decrypt 32 B | us/op | 2392.846 | - |
| ecdsa-p256 sign 64 B | us/op | 132.476 | 309.486 |
| ecdsa-p256 verify 64 B | us/op | 641.31 | 1272.655 |
| ecdh-p256 shared | us/op | 569.288 | 1648.129 |
| sha256 stream 16x64 KB | MB/s | 232.524 | 318.782 |

Read: ahead of noble on ECDSA sign (2.3 times, the per-curve base table of `std/crypto/pure/bigCurve.ms` `mulBase`, a
port of noble's own signed fixed window without its scalar blinding), ECDSA verify (2.0), ECDH (2.9), BLAKE2b (1.2),
MD5 and Ed25519 verify; level on Ed25519 sign and X25519. Behind on the SHA-2 family (0.7 to 0.8 at 1 MB, 0.4 at 32 B),
HMAC/HKDF at small sizes, PBKDF2 and Argon2id (0.54), ChaCha20-Poly1305 (0.52 seal), and AES (0.07 to 0.2): noble's
AES reads secret-indexed tables, which std/crypto refuses. The async SHA-256 row now equals the sync one; in the table above it was 81.6
against 107.4.

## rtx — the MetaScript port on JS against noble, at the close of the JS work

Same arms and recipe as the two tables above (`src/bench/run.sh crypto 1`, arms `js-port noble`, node 24.1.0 with
`crypto.subtle` removed, noble 2.4.0, one round), main `63f7a0c7e42` (tree `34795a673042`), 2026-11-21, the
candidate built from that tree. rtx was shared with gates at load 25.5 before and 15.6 after, heavier than the table
above, so read the ratios.

| row | unit | js-port | noble |
|---|---|---|---|
| sha256 digest 32 B | us/op | 0.455 | 0.985 |
| sha256 digest 1 KB | MB/s | 237.526 | 274.984 |
| sha256 digest 64 KB | MB/s | 265.769 | 331.897 |
| sha256 digest 1 MB | MB/s | 292.28 | 337.081 |
| sha512 digest 64 B | us/op | 1.621 | 1.625 |
| sha512 digest 1 MB | MB/s | 162.007 | 180.066 |
| sha256 digest 1 MB async | MB/s | 286.585 | 336.914 |
| sha1 digest 1 MB | MB/s | 435.502 | 458.871 |
| md5 digest 1 MB | MB/s | 528.957 | 133.334 |
| blake2b-512 digest 1 MB | MB/s | 110.102 | 77.423 |
| hmac-sha256 32 B | us/op | 2.075 | 3.165 |
| pbkdf2-sha256 100k | us/op | 80819.936 | 60303.957 |
| hkdf-sha256 32 B | us/op | 5.336 | 5.791 |
| randomBytes 32 B | us/op | 1.505 | 1.52 |
| argon2id t3 m4M p1 | us/op | 37969.154 | 30676.274 |
| ed25519 sign 64 B | us/op | 243.153 | 279.971 |
| ed25519 signSync 64 B | us/op | 252.569 | 280.216 |
| ed25519 verify 64 B | us/op | 653.751 | 639.68 |
| x25519 shared | us/op | 527.093 | 563.22 |
| aes-256-gcm seal 1 MB | MB/s | 16.726 | 102.33 |
| aes-256-gcm open 1 MB | MB/s | 16.471 | 102.878 |
| aes-256-gcm sealSync 1 MB | MB/s | 16.41 | 101.721 |
| aes-256-cbc encrypt 1 MB | MB/s | 10.974 | 189.114 |
| chacha20-poly1305 seal 1 MB | MB/s | 137.689 | 215.989 |
| chacha20-poly1305 open 1 MB | MB/s | 149.798 | 245.022 |
| rsa-2048 sign pkcs1 64 B | us/op | 2196.202 | - |
| rsa-2048 verify pkcs1 64 B | us/op | 108.902 | - |
| rsa-2048 oaep decrypt 32 B | us/op | 2330.23 | - |
| ecdsa-p256 sign 64 B | us/op | 120.808 | 418.273 |
| ecdsa-p256 verify 64 B | us/op | 651.742 | 1937.901 |
| ecdh-p256 shared | us/op | 569.537 | 2303.887 |
| sha256 stream 16x64 KB | MB/s | 259.68 | 342.063 |

Read: ahead of noble on SHA-256 at 32 B (2.2 times), HMAC (1.5), HKDF (1.1), BLAKE2b (1.4), MD5, ECDSA sign (3.5),
ECDSA verify (3.0), ECDH (4.0), Ed25519 sign (1.15) and X25519; level on SHA-512 at 64 B, SHA-1, randomBytes and
Ed25519 verify. Behind on SHA-256/512 at 1 KB and up (0.86 to 0.9), PBKDF2 (0.75), Argon2id (0.81), ChaCha20-Poly1305
(0.6 to 0.64 in this run; 0.85 seal in a one-row bench on a quiet oci-u, 207 against 244 MB/s) and AES
(0.06 to 0.16), which reads secret-indexed tables in noble and none in std/crypto.

What the JS work tried and dropped, rtx and oci-u, node 24.1, each against the same tree without it:

- `| 0` in a kernel whose loads stay uint32, and holding only some of a routine's uint32 locals as int32 bits: slower,
  the engine merging the two representations at every loop phi (sha512 64 B 1.30 -> 1.46 us; Argon2id 32 -> 52 ms with
  its straight-line `mulHigh` held). The JS pass holds a whole routine or none (docs/LANG.md §Sized Integer Types).
- Writing ChaCha's rotation inline instead of the `rotl` helper: no gain on rtx once the pass holds the kernel.
- A 160-word SHA-512 schedule together with a two-block pending Uint8Array per hash state: twice the time at 32 B.
- `fill(0)` for wipes instead of the byte loop: no gain.
- A module-level schedule shared by every hash state: refused under `spawn`, which may run two states at once.
- noble's float `mulHigh` in Argon2id: 55 against 45 ms for the 16-bit halves kept.
- A transform rule proving `for (i = k; i < view.length; i++)` span reads in bounds: 1% on PBKDF2 and HKDF, not built.

## oci-u — why JS ChaCha20-Poly1305 ran at 0.6 to 0.85 of noble, and what closed it

2026-11-22, oci-u, node 24.1.0, noble 2.4.0, one process per row, interleaved rounds, median of 5, load 3.7 to 4.5, IETF sync API, js-port default build. Each arm against the same tree without it (MB/s):

| arm | seal 1 MB | seal 1 KB | seal 64 B | xor 1 MB | poly 1 MB |
|---|---|---|---|---|---|
| base | 240 | 166 | 29.7 | 459 | 503 |
| words XOR | 277 | 179 | 29.6 | 616 | 504 |
| words XOR + typed scratch (kept) | 284 | 192 | 34.5 | 616 | 527 |
| noble | 260 | 123 | 20.0 | 649 | 442 |

The gap was the keystream XOR: bytewise through the Span (64 loads and 64 stores per block) against noble's Uint32Array words; a cpu-prof of the seal row put chachaXor at 22% of the port against 6-9% for noble's runCipher. `std/crypto/pure/chachaWords.jms` returns an in-place Uint32Array view for a 4-aligned typed array on a little-endian host and an empty one otherwise, and `chachaXor` takes the word path from 128 bytes (from 64, seal 64 B lost 3%). The one-time key, tag, length block and Poly1305 block became fixed arrays. Measured to cost nothing: the one-time key straight from the keystream block; Poly1305 absorb held as int32 bits (+2 to 3%, inside the spread); the `>>> 0` trims inside chachaCore and rotl removed by hand from the emitted JS (283.7 against 283.7). `--danger` is +3%, the whole cost of the default build's checks. `src/bench/run.sh crypto 3` on the final candidate, XChaCha through the async API: seal 224.8 against 239.0 (0.94), open 225.2 against 238.0 (0.95), against a micro-bench ratio of 1.09; what separates the two (the async Result wrapper, the output zero-fill, HChaCha, or the rows before it in one process) was not isolated. Poly1305 alone runs at 1.14 of noble (504 against 442).

## rtx — Argon2id on JS against noble, closing the gap

Standalone harness (one fresh node 24.1.0 process per variant per round, interleaved with noble 2.4.0, medians of 25 repetitions per process, t3 m4096 p1) and `src/bench/run.sh crypto 3`, rtx shared with other sessions (load 5-15), 2026-11-22. A `node --cpu-prof` of the port before the change had the BlaMka G at 21.8 ms against noble's 23.1 ms, and the block compression around it at 11 ms against 5.6 ms.

The cause was in the block compression: its scratch `address` was a plain Array while the memory was a Uint32Array, so the element accesses saw two kinds and went polymorphic.

| step | argon2id ms | vs previous |
|---|---|---|
| before | 35.2 | |
| address scratch a Uint32Array, Span parameters, spans hoisted | 32.1 | -9% |
| XOR branch hoisted out of the copy loop | 31.6 | -1.6% |
| one loop of bitwise-only G, so the uint32 pass holds the halves | about 2% less | paired median 0.98 over 30 rounds, p25 0.968, p75 0.988 |

`run.sh crypto 3` after: js-port 31.03 ms against noble 30.34 (0.98, was 0.81); C 3.13 ms, unchanged (A/B base vs final 4.87 vs 4.82 ms, 9 rounds); BLAKE2b-512 1 MB 118.4 against noble 77.1 MB/s (1.54x). RFC 9106 vectors and `suite.sh` (685/685) green on C and JS.

Tried and not kept, each against the same tree without it: dropping the Span (35.5 -> 45 ms), one interleaved low/high scratch like noble's, and inlining `mulHigh` into G (neither beat the spread). Holding the halves as int32 bits gave nothing while the scratch was polymorphic. The remaining gap, about 2%, is within run-to-run spread.

## JS SHA-2 and PBKDF2 against noble, fresh-process A/B

2026-11-22. One fresh node process per variant per round, one row per process, median of 25 repetitions inside, 25 rounds, paired per-round time ratio median [p25 p75], below 1 faster; node 24.1 on rtx and oci-u, 24.20 on d87.

- PBKDF2-SHA256 100k: each round's two digests hashed through one primed block (`primeShort`, `hashShortInto` in hash.ms, used by hmac.ms `pbkdf2Into` on JS) run at 0.867 [0.861 0.872] of the tree without it (d87, load 1-21); HMAC 0.984 [0.971 1.028] and SHA-256 32 B 0.966 [0.882 1.174], unchanged. Profile before (rtx, 8 x 100k): compress 355 of 598 ms against noble's `process` 301 of 473 ms; copy, pad and digest 222 ms against about 140.
- Dropped, each against the same tree: SHA-256 rotations written inline so the int32-bits pass holds the kernel, 0.997 [0.991 1.038] (the pass did hold it); the same for SHA-512 with a bitwise carry, 1.504, slower; SHA-256 with the 16 schedule words in locals and the rounds unrolled by 4, 1 MB 0.79 [0.75 0.80] and PBKDF2 0.86 but SHA-256 32 B 1.44 and HMAC up to 1.50 (no deopt in `--trace-deopt`; cause not found); the block words loaded through a helper, no gain.
- Left: SHA-256/512 at 1 KB and up stay at 0.9-0.96 of noble; the unrolled kernel closes it only at the cost of small hashes.

## SHA-256 on JS, a bulk kernel for long inputs

2026-11-22, d87, node 24.20.0, the same fresh-process paired A/B (25 rounds, interleaved with noble). A kernel with the 16 schedule words in locals and the rounds unrolled by 4 runs at 0.74 of the old kernel's time at 64 KB and 1 MB, and is slower while cold: V8 tiers a larger function up later (the unrolled kernel still on Maglev after about 8k calls, the old one on TurboFan after about 4k; `--trace-turbo-inlining` showed neither inlined, so not an inlining budget). It runs only while at least 8 blocks remain in the caller's buffer; single blocks, HMAC and PBKDF2 keep the old kernel.

| row | vs before, median [p25 p75] |
|---|---|
| 32 B | 1.024 [0.970 1.136] |
| 256 B | 1.012 [0.987 1.050] |
| 512 B | 1.112 [1.089 1.133] |
| 1 KB | 0.919 [0.895 0.994] |
| 64 KB | 0.741 [0.736 0.747] |
| 1 MB | 0.739 [0.732 0.742] |
| HMAC 32 B | 1.009 [0.977 1.015] |
| PBKDF2 | 1.003 [0.997 1.008] |

SHA-256 1 MB against noble went from 1.34 to 0.99 of its time. The 512 B hump is the wide kernel's cold phase just above the threshold (a threshold of 128 put it at 256 B, 1.58); a process that hashes only a few KB gets no gain. SHA-512 has no unrolled kernel: its earlier inline attempt was slower and a larger 80-round hi/lo function would stay cold longer.

## SHA-512/384 on JS, an unrolled kernel measured and dropped

2026-11-22, oci-u (load 37) and rtx (load 28-31), node 24.1.0, the paired fresh-process A/B, 7 and 9 rounds; both hosts above the load the method asks for, the spreads tight enough to read the direction. A kernel with the 16 rounds unrolled and the 32 schedule halves in locals (inline rotations, a bitwise or a helper carry), entered only with 1 KB or more left, against the loop kernel: 1 MB 1.09 to 1.75, 64 KB 1.08 to 1.72, 2 KB 2.2 (just above the entry), 64 B, HMAC and PBKDF2 unchanged (the kernel never runs there). V8 does reach TurboFan with it; the likely cost is about 48 live 32-bit locals spilling on x64. A smaller unroll returns to the array schedule, the shape already dropped above (1.5). The loop kernel stays: SHA-512 1 MB at 1.04 of noble's time, HMAC-SHA512 and PBKDF2-SHA512 at about 1.15; the remaining gap is the carry arithmetic of the two 32-bit halves.

## ChaCha20-Poly1305 on JS, the bench row against the micro-bench

2026-11-22, oci-u at load 15-22, node 24.1.0, one fresh process per variant, median of 25 repetitions, 25 rounds interleaved, 1 MB, ratio = noble time / port time (above 1, the port is faster). XChaCha seal sync 0.97 [0.95 1.01]; async 0.99 [0.95 1.02]; fixed nonce 0.98; IETF with a caller nonce 0.99 [0.96 1.01]; open sync 1.01 [0.96 1.02]; async 1.00 [0.95 1.01]; the same rows after the other rows in one process 0.95-0.99. The 1.09 of the section above came from a micro-bench that reused its output buffer: the kernel into a reused output reads 1.03, and allocating the 1 MB output per call, which the API must and noble does, costs about 7% of a seal. No single factor (HChaCha subkey, random nonce, Promise and Result wrapper, input form, preceding rows) separates the two beyond about 1.5%, each within noise; the bench row's 0.94 is inside its own 3-round spread. So ChaCha20-Poly1305 on JS is level with noble, not ahead.
