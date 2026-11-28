# Windows Host Traps (paid for 2026-09-05)

Only relevant when the dev box is Windows. On macOS/Linux hosts, skip.

- **Corpus `MSC=` must name a `.exe`.** The runner spawns the subject through
  `cmd.exe`, which refuses extension-less binaries — an extension-less MSC
  once produced an 863-fail corpus run where every cell said "build failed"
  for a reason that had nothing to do with the compiler. The guard runner
  fails the other way: with an extension-less `MSC=` its `[drc]` cell printed
  `Up to date` and reused the previous candidate's binary (2026-10-31), so
  check `out/guard/logs/<name>.drc.build` before trusting a guard verdict
  across candidates.
- **A Windows C test driver forwarding to another compiler must re-quote argv.**
  `_spawnv` joins the supplied strings into a command line; first-hop quoting
  does not survive that second hop. The native-boundary drivers use the same
  MS CRT escaping algorithm as `std/process/winCommandLine.ms` `windowsArg`. Measured
  2026-10-05 on the `812f6661` integration candidate: the unquoted driver split
  `project outputs/local` and Zig rejected trailing `.d.tmp` tokens as inputs;
  the corrected driver passed 8/8 real project-cache cases in both spaced
  directory variants, including debug/release reuse and source invalidation.
- **msc spawns clang with the target's directory as cwd.** A stale
  `runtime/` / `std/` / `vendor/` tree parked next to your targets (a
  temp-dir graveyard from an older session did exactly this: an old
  `dispatch.h` without `cancelled`, while the repo's copy was current) wins
  the quoted-include search and produces header errors that "can't be true".
  Delete stale support trees near targets FIRST; never start by reading
  compiler source.
- **pwsh `git show X | Set-Content` corrupts non-ASCII source** (one mangled
  char broke a `fit.ms` export list). Use `git checkout -- <file>` instead.
- **`Start-Process` ExitCode is sometimes empty even after `-Wait`** — judge
  runs by artifacts (test totals in the log, built binaries), not
  `$p.ExitCode`.
- Strip ANSI before grepping logs: ``-replace "`e\[[0-9;]*m",""``.
- The SAN lane needs libasan; scoop MinGW has none (`cannot find -lasan`), so
  `MSCORPUS_SAN=1` is host-blocked until a toolchain with ASan arrives.
- **Tracked symlinks need `core.symlinks=true`.** With it false, Git writes
  `src/test/guard/fixtures/moduleIdentity/link` as a one-line text file and
  `moduleIdentityPhysicalPath` fails with `Cannot resolve module '../link/dep'`.
  Developer Mode lets Git create the link unprivileged: `git config
  core.symlinks true`, then `rm <link> && git checkout -f -- <link>` in each
  checkout (the setting is shared by every worktree).
- **A 1 ms timer fires about every 15.6 ms on Windows.** A test that expects a tick of
  `setInterval(…, 1)` inside a short sleep must make the window longer than that. Measured
  2026-11-22 on d87, installed 746ddd7bf0c, danger: a 1 ms interval counted over twelve 15 ms
  sleeps gave `2 1 1 1 1 1 1 1 1 1 1 1` (rtx Linux: 14 or 15 each); corpus
  `actorLendHoldsJobsOnEveryAwaitedForm` failed 8-10 of 20 danger runs with 15 ms windows and
  0 of 20 (danger and default) with 50 ms windows.
- **`/tmp` is two directories.** A native program writes `/tmp/x` to `C:/tmp/x`, and Git Bash's `sh`
  names `/tmp` as `%LOCALAPPDATA%/Temp`. Measured 2026-11-25 on d87, installed fe470835e: a program
  built by msc wrote `/tmp/zprobe-native-1272.txt`, the file was at `C:/tmp/zprobe-native-1272.txt`,
  and `sh -c 'ls /tmp/zprobe-native-1272.txt'` spawned by that program answered `No such file or
  directory`. A test that hands a path to `sh` names the drive, as `withDrive` in
  `src/test/projectConfigCommands.ms` and `makeRoot` in `src/test/nativeBuildBoundary.ms` do; before
  that, the aged-scratch case of the first file failed with `exited with 1` on a `touch` of a
  directory `sh` could not see.
- **`bash` spawned by a native program is not Git Bash.** Same run: `execFileCapture("bash", ["-c",
  "echo from-bash"])` exited 1 where the same call with `sh` printed `from-sh`, although Git Bash's
  own `command -v bash` is `/usr/bin/bash`. `C:\Windows\System32\bash.exe`, the WSL launcher, exists
  on the host, and Windows searches the system directory before `PATH`. Tests spawn `sh`.
- **A test that moves `HOME` and `USERPROFILE` hides the prepared toolchain**, which msc finds under
  `~/.metascript` (`msc-toolchain` or `toolchains/<identity>`), so it names the bundle in `MSC_NATIVE_TOOLCHAIN` first
  (`withCacheRootFixture` in `src/test/nativeBuildBoundary.ms`). `--cc=clang` is no way around it:
  the `clang` on `PATH` is Scoop's and prints `Target: x86_64-pc-windows-msvc`.
- **A C driver that appends to a log opened in text mode writes CRLF.** The call log of the
  native-boundary compiler driver compared as `expected=--version actual=--version` and failed until
  each line was trimmed.
