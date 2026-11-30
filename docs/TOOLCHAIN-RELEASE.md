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
  the person's; changing it re-identifies every bundle. What stands between it and `true` is the two `GAPS`: an audit
  of the C/C++ runtime and system libraries each host's engine links, under their licences, and of the third-party
  code the components' `LICENSE.TXT` files list. Whether to run that audit is open with the person (2026-11-30); once
  they sign one off, the flag changes at each host's next revision, not in a revision of its own.

## Hosts and targets

A bundle is published for five hosts: x86_64-linux, aarch64-linux, aarch64-macos, x86_64-macos, x86_64-windows.
Windows on ARM as a host, msc itself running there, is deferred (the person, 2026-11-22); windows-arm64 as a target
builds from every host's bundle. Each bundle carries the nine targets of the scoreboard
(`tools/managedToolchain/platformMatrix.ms`); FreeBSD, and Linux or musl on a CPU other than x86_64 and arm64, are
refused by name and build only with `--cc=zig`, which msc downloads only when named (`docs/BUILD-PERF.md` §Measured
2026-11-21 to 2026-11-23). No repository of the workspace targets them (all 13 searched, 2026-11-30); a first one is
the trigger for an overlay of that target.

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

## The last run: x86_64-windows, revision 2

`llvm-23.1.4-2`, 2026-11-27 to 29, the Windows engine with ThinLTO (`docs/BUILD-PERF.md` §Measured 2026-11-27 to
2026-11-28 has the costs and the A/B). Steps 1 to 5 on d87 from main `95e4cbb9a43` with the flag; step 7 from the Mac,
with the person's word:

```
$ tools/managedToolchain/publishRelease.sh ~/work/msc-toolchain-release/llvm-23.1.4-2 llvm-23.1.4-2 \
    "LLVM 23.1.4, bundle revision 2" "x86_64-windows: the engine links with ThinLTO. Other hosts stay on llvm-23.1.4-1."
msc-toolchain-x86_64-windows-23.1.4-d42832032bac.tar.xz: OK
https://github.com/metascriptlang/msc-toolchain/releases/tag/llvm-23.1.4-2
msc-toolchain-x86_64-windows-23.1.4-d42832032bac.tar.xz: OK
row: url https://github.com/metascriptlang/msc-toolchain/releases/download/llvm-23.1.4-2/msc-toolchain-x86_64-windows-23.1.4-d42832032bac.tar.xz sha256 076844bbbcfa4c6c12a4f34b5efbb063f9f56e28bfe274490be86a6ccbd413ac
```

Then step 8, checked on d87 with a candidate carrying the new row (`.probe/rowWin082.sh`): the row matches the archive;
in a fresh home the archive installs through `MSC_TOOLCHAIN_ARCHIVE` under `toolchains/d42832032bac…`, and a second
build with no override selects it by the row (`hello 42`). Step 10 cannot run on d87, which has no route to github.com;
on rtx `MSC_TOOLCHAIN_ARCHIVE=<the release URL>,<sha256>,<identity>` downloaded it, and msc then refused it by name
(`bundle host x86_64-windows does not match x86_64-linux`), as a bundle of another host must be. Before the row
landed, the bundle went into d87's own `~/.metascript/toolchains/` the same way (`.probe/installWin082.sh`), beside
the installed `c3e8078fad04`, because a candidate pinning the new row could not build on d87 otherwise:
`toolchain.ms` 170 and `cc.ms` 243 tests passed there after it, and before it `msc test` stopped at the install prompt.

## Two builds of one engine

The overlays are the same bytes on every host, and two links a second apart through one bundle are byte-identical.
An engine is not reproducible yet. The Windows engine built a second time on d87 (`.probe/engineRepro083.sh`,
2026-11-30, 4172 s) from the same LLVM tarball, cache file, producer, bundle `c3e8078fad04`, cmake, ninja and 8 jobs
as `d42832032bac`'s, only in another work directory, printed:

```
files: 323 / 323; differing: 27
llvm.exe differing bytes: 100940490
```

The 27 are the names of the one multicall `llvm.exe` (110,909,440 bytes against 110,922,752); every header, runtime
and notice is the same. `stage0`'s clang and lld-link are the same bytes in both builds. The instrumented clang is
not: it names its profile directory, under the work directory, 53,255 times, and the merged profile differs
(59,400,224 bytes against 59,506,584), so the final stage built from it differs too, though the final `llvm.exe`
names no work path. Not measured: whether one work-directory path gives one engine, or the training run is itself
not deterministic. A release does not depend on it, since every row pins its archive's sha256; checking an engine
against its corresponding source does.
