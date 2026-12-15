# Incremental-compilation cases

Each `<name>.txt` is a sequence of edits that `src/test/ic/run.ms` drives through one warm build
session (`msc build main.ms --hcr --watch-replay`) and checks against a cold build of the same
sources at every step. The format follows the reference compiler's metamorphic IC suite.

- `#!FILE <path>` starts a source or input file; its text runs to the next directive. `main.ms` is the build root
  and the first step must write it. A later step's `#!FILE` rewrites that module.
- `#!STEP <attrs>` builds the files written so far. Attributes are `;`-separated:
  `expect: <stdout>` (a cold `msc run main.ms` prints it, `\n` for a newline), `noop`
  (nothing rechecked or relowered), `body-edit` (only the edited modules rechecked),
  `iface-edit` (an importer rechecked too), `modules: <n>` (rechecked count), `rechecked: <a.ms
  b.ms>` (exactly these project modules rechecked, sorted), `lowered: <n>`,
  `rebuilt` (the session must fall back to a full rebuild), `fails: <text>` (warm and cold both
  fail, cold with that text). `segments-restored: <n>` pins the number of modules a process-boundary
  build actually restores; it is checked by the `segments` replay, not the kept watch session.
  `segments-evict: <path>` removes exactly one matching segment before that replay step; a missing
  or ambiguous artifact fails the case. This forces a recheck without changing the source.
  `segments-flip-bool: <path>` changes one persisted true literal to false before that replay step,
  leaving its seal untouched; `artifactPayloadIntegrity.txt` pins the checksum miss and healed hit
  under the same cold-byte/diagnostic oracle.
- `env: NAME=VALUE` sets a variable for this step and the steps after it; the kept watch session sets it from its replay file (`env NAME=VALUE`) before that build, and a step may change only it. `define: NAME=VALUE` does the same for a define (`--define`; `define NAME=VALUE` in the replay file).
- `lowered-mode: <mode>` runs this step of the `lowered` replay under that `MSC_LOWER_UNITS_MODE` (default `rw`); `lowered-missed: <text>` declares that the `lowered:` line of the build with units names that miss; the step is then compared with the cold build like any other.
- `lowered-loaded: <a.ms b.ms>` pins which of the case's own modules the `lowered` replay loads from the units of the steps
  before instead of lowering them (sorted, space separated; empty for none). Std modules are not listed.
- `alive-from-rows: <a.ms b.ms>`, on a step with `analysed-reused`, pins which of the case's own modules the alive set
  takes from their stored reach rows, with every row key resolved; under `analysed-unverified` it also pins that none of
  their trees was walked. A verified step compares the rows' alive set with the walk of every tree and fails on a difference.
- A step with `analysed-unverified` also pins that no reused module's stage-T tree was walked to digest its bodies
  (`bodyDigests 0` on the `trees of reused modules read by:` line) and, under `MSC_UNIT_BUILD=1`, to home its names
  (`homeTree 0`) or to run the passes before analysis (`wholePrograms 0`, `hookDecls 0`: they take its stored rows); a
  verified step in the unit mode compares the names its stage-T unit homes, and what each pass settles and reads from the
  stored rows, with the walk of every tree, and fails on a difference.
- `emitted-objects: <a.ms b.ms>` makes every step of the `lowered` replay also build the program to objects with the same units,
  a new cache directory and an object store the steps share, and pins which of the case's own modules took their object from
  their stored record without reading its C text (sorted; empty for none); the program must print `expect`.
- `emitted-tree-free: <a.ms b.ms>`, on a step with `analysed-reused`, pins which of the case's own modules took their stored C
  record with its own-tree read answered by the unit the tree came from and the raise verdicts written into it after analysis,
  and every symbol read answered from the declaring module's symbols as its stored unit or this build's analysis holds them.
  A verified step still emits each taken module and fails on C that differs from its record, and on a tree that differs from
  the one the unit stands for.
- `analysed-raises-stood`, on an unverified step, fails when any reused module, std included, had its analysed tree decoded
  because its stored rows could not stand it in the pass after analysis.
- `analysed-decoded: <a.ms b.ms>`, on an unverified step with `analysed-reused`, pins which of the case's own reused modules
  had their analysed tree decoded (sorted; empty for none). The others stand by their stored rows in the pass after analysis,
  the alive set, the C facts and the claims, and take their C from their record; a module that emits and copies an @inline
  body of a reused module has that module's tree decoded. The step must print the line counting those decodes.
- `elision-walked: <n>` pins how many module trees the warm build's import elision walked (the `typeOnly.walked` tally of
  `MSC_FLOWS`); a module not checked again keeps the use read from its kept tree.
- `parsed: <n>` pins how many modules the warm build's loader parsed (the `load.parse` count of `MSC_FLOWS`); a kept
  session reads the imports of a module whose text did not change from its import record.
- `vmonly-walked: <n>` pins how many module trees the warm build's vm-only pass walked (the `vmOnly.walked` tally of
  `MSC_FLOWS`); a module not checked again keeps the references read from its kept tree.
- `core-emitted: <n>` pins how many core units (the modules outside every reloadable image) the warm build emitted again
  (the `emit.coreModules` tally of `MSC_FLOWS`); a core unit whose tree and alive facts did not change keeps its C.
- `raises-walked: <n>` pins how many module trees the warm build's raise inference walked (the `raises.walked` tally of
  `MSC_FLOWS`); a tree the session kept since the last build adds the walk it took then.
- `#!VERIFY` runs the warm session under `MSC_IC_VERIFY=1`: after each warm build the session builds the
  same sources cold in a child process and compares every C unit and the diagnostics, in order; a failed
  warm build is compared by its diagnostics alone. The runner checks that verdict against
  its own cold build at every step, and a disagreement fails the case even under `#!XFAIL`.
- `#!XFAIL <why>` marks a case red today for the named reason; the runner fails it once it
  turns green, so the marker is dropped with the fix.
- Lines before the first `#!FILE` describe the case.

`IC_ONLY=verifyCli` selects the command-level verifier regression in `src/test/ic/run.ms`: normal
and failed builds, and runs with program arguments, including an exactly-once runtime side effect.

`IC_ONLY=segments,checkedGroup,checkedInputs IC_SEGMENTS_TARGET=js` selects those two cases plus
process-boundary JS replay; unset `IC_SEGMENTS_TARGET` uses C. The kept watch session remains C.
Backend selection and the exact emitted-file/diagnostic/restore-count oracle live in
`src/test/ic/run.ms` (`runSegmentsCase`). A `noop` step still needs a `#!FILE` rewrite with identical
contents: `checkedGroup.txt` is the example. `checkedInputs.txt` requires native rebuilds because
its external input changes a held fixed-size array layout; it must not make a refused import reusable.

`IC_ONLY=lowered` replays the cases with a new process per step and one units directory kept across steps
(`MSC_LOWER_UNITS=<dir> MSC_LOWER_UNITS_MODE=rw`): a module whose unit is valid is loaded in place of its transform,
and the C and the diagnostics of every step must equal those of a build with no units. A case that carries
`lowered-loaded` runs a second time under `--danger`.

Every build of a case, the watch session, its cold builds and every `run`, starts from one store of the std unit and std
objects that is private to the run (`out/ic/sharedStore`, `out/ic/sharedStore-<index>of<count>` under `IC_SLICE`, because the
slices of one tree run at once), so std is checked once per run instead of once per build. One
build per case keeps no store: the first step's cold build of the `lowered` replay (and of its `--danger` run) checks std
from source, so each case still compares a build with the unit against one without. A case named with `IC_ONLY` and
without `lowered` has no such build. A cold `--hcr` build of the watch replay is kept and the `segments` replay of the same step reads it instead of
building the same sources again (C target). A step whose files, `env` and `define` equal an earlier step's (a `noop`
rewrite, an edit undone) takes that step's cold builds and its `run` instead of building them again, in the watch replay and the
`lowered` replay. `IC_TIMES=<file>` appends one row per msc process: label, wall ms, graph ms,
std unit state, units loaded, units transformed.

At every step the warm build's C must equal the cold build's byte for byte, its diagnostics (from its
build event) must equal those the cold build prints, in order, and a step after the
first must stay warm unless it says `rebuilt`.
