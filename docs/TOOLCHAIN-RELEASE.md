# Publishing a toolchain bundle revision

A host's prepared bundle (clang, lld and the LLVM tools in one engine, plus the C and C++ runtimes of every target) is
built from pinned source by the producers in `tools/managedToolchain/`, published as a release of
`github.com/metascriptlang/msc-toolchain`, and pinned by msc in `PUBLISHED_BUNDLES` (`src/compiler/toolchain.ms`).
This is the order, the checks between the steps, and what each step cost the last time it ran. Each producer prints
its arguments from its `USAGE`.

## Rules a release keeps

- **An uploaded archive is never replaced or deleted.** Every released msc pins the sha256 of the archive it
  downloads; a replaced archive fails every install of that msc. A changed bundle is a new tag
  `llvm-<llvm version>-<revision>` holding only the archives that changed; the rows of the other hosts keep pointing
  at the tag that holds theirs. `tools/managedToolchain/publishRelease.sh` refuses an existing tag.
- **The archive is uploaded before the msc that pins it lands.** A row pointing at an absent URL makes every machine
  without that bundle fail its first build.
- **Publishing is the person's word**, given for each new tag (the first, `llvm-23.1.4-1`, on 2026-11-22). The
  auto-mode harness refuses `gh release upload` and `gh release create`; the person runs the upload or switches the
  session to manual mode for it.
- **msc uses a bundle only under the identity its row pins** (`implicitBundle`). A host receives a new bundle by
  the install msc does on first use (download to `~/.metascript/toolchains/<identity>/`), by
  `tools/syncLocalBinary.ms` together with the msc that pins it, or on a gate host by merge-train's bundle swap; a
  host with no route to github.com (d87) gets it through `MSC_TOOLCHAIN_ARCHIVE=<archive>,<archive sha256>,<identity>`
  or the swap.
- `"redistributionCertified": false` in every archive (`sourceEnginePackage.ms` `GAPS`) is a licence statement and
  the person's; changing it re-identifies every bundle.

## Steps for one host

1. **Engine.** `prepareSourceEngine` from the pinned LLVM tarball (`LLVM_PROJECT` in `sourceEngine.ms` names its
   file and sha256), `llvmEngine.cmake`, cmake and ninja, then `packageSourceEngine` over its output and the extracted
   source. On Windows and Linux `--bundle` names the installed bundle, whose clang and C runtime build the first stage;
   on macOS `--cc`, `--cxx`, `--linker`. `--engine-host` cross-builds aarch64-linux on an x86_64 Linux host and
   x86_64-macos on a Mac. Costs: rtx 1051 s at 24 jobs; d87 4277 s at 8 with ThinLTO (2929 s without); a Mac 3174 s at
   10; disk about 15 GB of work on d87. The tarball is 179,272,572 bytes; d87 cannot download it, so copy it in
   (`scp -3` from rtx took 34 s).
2. **Overlays.** The nine target runtimes are host-independent and the same bytes on every host: reuse the previous
   revision's (on d87 `~/work/managed-075/overlays.tar`) unless a runtime itself changes, in which case
   `prepareTargetRuntime` and `prepareWindowsRuntime` rebuild them.
3. **Bundle.** `assembleBundle --engine <package> --overlay <dir> … --output <bundle>`; it prints the identity.
4. **Checks, with no zig on `PATH`**: a hello through the bundle (`MSC_NATIVE_TOOLCHAIN=<bundle>`); the scoreboard
   from the host, `platformMatrix.ms build --bundle=<bundle> --compilers=bundle` then `run` (d87 3606 s), whose FAIL
   rows must be the ones the published bundle of that host has; for an engine change, the compile-time A/B against
   the published bundle in a `run-remote --quiet` window (`docs/BUILD-PERF.md` §Measuring by flow and the 2026-11-27
   Windows section: on d87 judge by CPU and by `MSC_FLOWS`, not one wall cell).
5. **Archive.** `packBundle --bundle <bundle> --output <release dir> --url-base
   https://github.com/metascriptlang/msc-toolchain/releases/download/<tag>` writes
   `msc-toolchain-<host>-<version>-<identity12>.tar.xz`, its `SHA256SUMS` line and the row for `PUBLISHED_BUNDLES`.
   Then install it on the host from the archive: a fresh `HOME`, `MSC_AUTO_INSTALL_CC=0`,
   `MSC_TOOLCHAIN_ARCHIVE=<archive>,<sha256>,<identity>`, a hello builds and runs.
6. **Stage** the archives of the tag and one `SHA256SUMS` for them in one directory on the Mac
   (`~/work/msc-toolchain-release/<tag>/`) and check it with `shasum -a 256 -c SHA256SUMS`.
7. **Publish**, with the person's word: `tools/managedToolchain/publishRelease.sh <dir> <tag> "<title>" "<notes>"`
   uploads, downloads every asset back, checks it against `SHA256SUMS` and prints each row's URL and sha256.
8. **Row.** Replace the host's row in `PUBLISHED_BUNDLES` with the printed URL, sha256 and identity; the test
   "a published row names its archive by host and identity, with a full digest" checks its shape. The slice lands
   through the gate like any compiler change.
9. **Deliver.** The msc carrying the row reaches machines with `tools/syncLocalBinary.ms` (merge-train), which
   publishes a bundle beside it only when that msc pins it; gate hosts take the bundle through merge-train's swap.
10. **Install from the URL** on a host of that kind with a fresh `HOME` and `MSC_AUTO_INSTALL_CC=1`: msc downloads,
    verifies and builds a hello, and a second build downloads nothing.

## Not known yet

Whether two builds of one engine give the same bytes was never measured; the overlays do, and two links a second
apart through one bundle are byte-identical.
