# Incremental-compilation cases

Each `<name>.txt` is a sequence of edits that `src/test/ic/run.ms` drives through one warm build
session (`msc build main.ms --hcr --watch-replay`) and checks against a cold build of the same
sources at every step. The format follows the reference compiler's metamorphic IC suite.

- `#!FILE <path>` starts a module; its text runs to the next directive. `main.ms` is the build root
  and the first step must write it. A later step's `#!FILE` rewrites that module.
- `#!STEP <attrs>` builds the files written so far. Attributes are `;`-separated:
  `expect: <stdout>` (a cold `msc run main.ms` prints it, `\n` for a newline), `noop`
  (nothing rechecked or relowered), `body-edit` (only the edited modules rechecked),
  `iface-edit` (an importer rechecked too), `modules: <n>` (rechecked count), `rechecked: <a.ms
  b.ms>` (exactly these project modules rechecked, sorted), `lowered: <n>`,
  `rebuilt` (the session may fall back to a full rebuild), `fails: <text>` (warm and cold both
  fail, cold with that text). `segments-restored: <n>` pins the number of modules a process-boundary
  build actually restores; it is checked by the `segments` replay, not the kept watch session.
- `#!VERIFY` runs the warm session under `MSC_IC_VERIFY=1`: after each warm build the session builds the
  same sources cold in a child process and compares every C unit and the diagnostics, in order; a failed
  warm build is compared by its diagnostics alone. The runner checks that verdict against
  its own cold build at every step, and a disagreement fails the case even under `#!XFAIL`.
- `#!XFAIL <why>` marks a case red today for the named reason; the runner fails it once it
  turns green, so the marker is dropped with the fix.
- Lines before the first `#!FILE` describe the case.

`IC_ONLY=verifyCli` selects the command-level verifier regression in `src/test/ic/run.ms`: normal
and failed builds, and runs with program arguments, including an exactly-once runtime side effect.

At every step the warm build's C must equal the cold build's byte for byte, its diagnostics (from its
build event) must equal those the cold build prints, in order, and a step after the
first must stay warm unless it says `rebuilt`.
