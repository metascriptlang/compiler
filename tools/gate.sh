#!/usr/bin/env bash
set -uo pipefail
export LC_ALL=C

INERT='\.md$|^docs/|^\.claude/|^\.github/|^\.gitignore$|^LICENSE|^src/test/known-red\.json$'
FLOOR_EXEMPT='^tools/'
SOLANA_SDK='^(std/(solana|crypto|meta|serialize/json)|runtime/(solana|freestanding)|tools/solana|examples/(escrow|anchorBench))/|^runtime/((manual|manualMm|mm|types)\.h|core/system\.h)$|^src/test/c/solana'
SOLANA_COMPILER='^src/(checker|codegen/c|monomorphize)/|^src/module/cparse/target\.ms$|^src/compiler/(meta/|(buildConfig|cc|compile|defines|options|toolchain)\.ms$)|^src/raiser/(hostTable|wire|bigintHost)\.ms$'
WASMMIX_OWN='^src/compiler/wasmBoundary/|^src/test/wasmmix/'
LSP_OWN='^src/compiler/lsp/|^src/test/lsp/'
SOLANA_OWN='^(std|runtime)/solana/|^runtime/freestanding/|^tools/solana/|^examples/(escrow|anchorBench)/|^src/test/c/solana'
GUARD_OWN='^src/test/guard/|^src/analyzer/|^runtime/(drc\.|arena\.h|manual\.h|promise/|actor/)|^src/transform/lowering/(destructorLifting|deferLower|ctorLower)\.ms$'
HCR_OWN='^src/test/(hcr|ic)/|^src/compiler/transam/|^src/compiler/hcrAbi\.ms$|^src/transform/native/hcr|^(std|runtime)/hcr|^examples/hcrProbe/'
EMITS='^src/(analyzer|ast|binder|checker|codegen|diagnostics|lexer|module|monomorphize|parser|raiser|transform|utils)/|^src/compiler/(meta/|[^/]+\.ms$)|^src/index\.ms$|^(std|runtime|vendor)/'
RULES=(
  'tools|^tools/|^build\.ms$'
  'toolchain|^tools/managedToolchain/|^src/compiler/(cc|toolchain)\.ms$'
  'build|^tools/.*\.ms$'
  'build,tools|^tools/bundler-plugin/|^src/test/js/declarationBundlers/'
  'hcr|^src/test/(hcr|ic)/|^src/compiler/transam/|^src/compiler/(cache|compile|hcrAbi)\.ms$|^src/transform/native/hcr|^(std|runtime)/|^examples/hcrProbe/'
  'tests|^src/test/(c|cSlow|js|handoff|handoffSlow|fmt|checker3pass|lang|crypto)/|^src/test/helpers\.ms$|^std/crypto/|^runtime/crypto/|^tools/crypto/'
  'crypto|^std/crypto/(pure|tls)/|^runtime/crypto/|^src/test/crypto/'
  "wasmmix|$WASMMIX_OWN"
  'lsp|^src/compiler/(lsp|transam)/|^src/checker/|^src/test/lsp/|^std/process/|^runtime/process\.h$'
  "tests,corpus,wasmmix|$EMITS"
  "solana|$SOLANA_SDK|$SOLANA_COMPILER"
  'guard|^(std|runtime)/solana/'
  'guard|^src/test/guard/|^src/compiler/meta/|^src/raiser/(hostTable|wire|bigintHost)\.ms$|^std/meta/|^src/checker/bindNames\.ms$'
  'corpus,san|^src/test/corpus/'
  'san,guard|^src/analyzer/|^runtime/(drc\.|arena\.h|manual\.h|manualMm\.h|mm\.h|types\.h|core/system\.h|promise/|actor/)|^src/transform/lowering/(destructorLifting|deferLower|ctorLower)\.ms$'
  'fmt|^src/(compiler/fmt|parser|lexer)/|^src/test/fmt/|^std/meta/|^(src|std)/.*\.ms$'
  'cache|^src/compiler/(cache|cc|compile|toolchain)\.ms$|^src/test/cache/'
  'boundary|^src/compiler/(buildConfig|cache|cc|commands|compile|defines|options|toolchain)\.ms$|^src/compiler/(meta/(hostTable|typeQuery)\.ms$|package/)|^src/raiser/hostTable\.ms$|^src/index\.ms$|^src/test/(nativeBuildBoundary|projectConfigCommands|preludePackKey|packageGitDeps)\.ms$|^src/compiler/build/|^std/build/|^(runtime|vendor)/|^std/(fs|process)/'
)
DEFAULT_LANES="build suite"
ORDER="tools build boundary cache suite lsp hcr tests crypto wasmmix fmt corpus san tsan guard solana toolchain"
LADDER="build boundary cache suite lsp hcr tests crypto wasmmix fmt corpus san guard solana toolchain"
PHASES=("build" "tools boundary cache suite tests crypto wasmmix fmt lsp guard" "hcr" "corpus" "san" "tsan" "solana" "toolchain")
KNOWN_LANES="boundary cache suite lsp hcr tests crypto wasmmix fmt corpus san tsan guard solana toolchain"
# The land gate keeps the core (the person, 2026-12-11: "lsp và solana là hoàn toàn optional - chỉ khi nào mình cần tới thì mới
# chỉ định và chạy riêng nó", "tương tự cho guard"): build, suite, tests, the slice's own formatting, and corpus with san for
# the programs the slice adds or edits and those the owner names. lsp, solana, guard, hcr and wasmmix run at land only for
# their own paths (the *_OWN rules) or by --with. Left to the full gate
# (--full, --release): cache 10.1m, never red; boundary 8.4m, red 5%; tsan. No gate emits every corpus program to skip
# those with a recorded pass any more: over 105 gates that select took 22.5 h and saved at most 11 h of corpus and san.
# wasmmix (28m median, 11m median past its phase over 55 gates to 2026-12-08) runs at land only for its own paths, WASMMIX_OWN.
# hcr (58m median on rtx, its own phase, 2026-12-03..10) runs at land only for its own paths, HCR_OWN: a std or runtime change
# that breaks hot reload shows in the full gate or at release (the person, 2026-12-10: "đồng ý cả 2").
# The tests lane's slow tiers (SLOW_TIERS: 1536 s of its 2187 s, 2026-12-10) run at land only when the change edits a file under
# them, or the owner names them with --with tests; the full gate and the release run them always (the person, 2026-12-10: "the
# land gate runs only the tests under 2 s, the slow ones when the diff reaches them or in the full gate"). Every test runs the whole
# pipeline, so an import closure would reach them from any compiler edit and select nothing.
LAND_LANES="tools build suite tests fmt corpus san"
RC_SCAN_PATHS='^(src|std|runtime)/'
# The Raiser compiles through the same front end as C (lexer to analyzer, the driver, comptime) and the std .ms bodies, so a
# change there reaches the Raiser cells too: genericDeclarationEmitsOnlyInstances [raiser] landed red through a checker change.
RAISER_PATHS='^src/(raiser|codegen/raiser)/|^src/(lexer|parser|binder|checker|module|monomorphize|transform|analyzer|ast|utils|embed)/|^src/compiler/(compile\.ms$|meta/)|^std/.*\.ms$|\.rms$|^src/test/corpus/run\.ms$|^src/test/corpus/programs/'
SELECT_BLIND='^(runtime|std|vendor)/|^src/test/corpus/[^/]*$|^src/(raiser|codegen/raiser)/|^src/transform/raiserLowering\.ms$|^src/compiler/meta/hostTable\.ms$|^src/compiler/(buildConfig|cache|cc|compile|defines|options|toolchain)\.ms$'
SELECT_STD='^std/.*\.(ms|cms|jms)$'

usage() {
  cat <<'USAGE'
usage: tools/gate.sh [--base <rev>] [--release] [--lanes a,b] [--dry-run] [--record]

Pick the verification lanes from the paths a change touches, run them one
after another, and compare every red against src/test/known-red.json.

  --base <rev>   diff against <rev> (default: main); uncommitted paths count too
  --release      the full ladder, whatever the diff says
  --lanes a,b    run exactly these lanes: tools build boundary cache suite lsp hcr tests crypto wasmmix fmt corpus san tsan guard solana toolchain
  --programs a,b corpus programs the owner picks for corpus and san, beside the ones the change adds or edits; the owner
                 knows what its change reaches, so this replaces the select's emit of every program
  --full        the lanes the diff selects, all of them, corpus and san on every program: the full gate a release
                 or a suspect change asks for
  --with a,b     add these lanes to the core the land gate runs (the owner pays for what its change can reach);
                 tests brings the slow tiers (src/test/cSlow, src/test/handoffSlow), which a land runs only for its own paths;
                 corpus or san named here run every program, not only the touched ones
                 (tsan brings san, whose run writes the program list tsan reads)
  --dry-run      print the chosen lanes and the paths that pulled each one in
  --record       run the ladder on a clean main and rewrite known-red.json (macOS only)
  --local        with --record: write the reds the shared set lacks to this machine's
                 ~/.metascript/known-red.local.json instead, which a gate host replaces
                 every gate; a red only one platform or host shows is not recorded: it
                 gets a compiler inbox card (~/metascript/.inbox/compiler/), and --record
                 runs on macOS on a clean main
  --reuse        read a lane log that already ended instead of running that lane again
  --reds <lane> <log>  print the failure names the gate reads out of a lane log
  --select       print the corpus programs with no recorded pass for their emitted C and JS
  --tree-key <rev>  print the key of the src, std and runtime tree at <rev> (what msc.key holds)
  --route        read paths on stdin, print "lane<TAB>path" for each lane a path picks
  --self-test    check routing, red parsers, shared-cache publication and real C/JS emit guards

One gate at a time runs per machine: a run with any lane besides tools, and
--select, queues first-come first-served in ~/.metascript/gates and starts when
every gate ahead of it has finished or died. It names the gate it waits behind
about once a minute; the wait is not capped by GATE_WAIT_MAX and shows in the
ledger wait column. Only the running gate counts when worker slots are split.
--dry-run, a tools-only run and the --emit-one children of a running gate never
queue, nor does a run with GATE_QUEUE=0, whose caller admitted it on measured free CPU and RAM (a
gate host running several gates in their own checkouts). An empty registry file is a running gate whose gate.sh predates the queue;
it is waited for like any other. A registry file that does not parse stops the
run and names the file.

The build lane builds the candidate with the worktree builder, then rebuilds it with
itself and compares the two link response files (objects and link flags, output path
ignored); equal means a fixed point, otherwise the newer one becomes the candidate and
is rebuilt once more. Still unequal after three generations is the red
"self-host: no fixed point after 3 generations".

For src/test-only changes, gen1 still runs the native build and its input checks.
If its output is byte-identical to the unchanged builder, gen1 already proves the
fixed point; otherwise the full bootstrap runs. --release and --record always
run the full bootstrap. The identity shortcut requires the same physical support
root; installed or symlinked builders use the full bootstrap. Response-based
verification still regenerates gen1's link evidence. Current emit-RC scans and
all selected test lanes still run.

A GREEN run whose build lane produced the candidate for the clean src, std and runtime tree
of HEAD makes that candidate the worktree builder ./msc (the old one stays as
msc.prev, the tree key goes to msc.key); a failed swap prints "builder not
refreshed" and changes neither verdict nor exit code. --tree-key <rev> prints
the key for any rev, which tools/wt.sh land compares with msc.key.

Every path that is not inert and not under tools/ gets build and suite; a rule
only adds lanes to that floor. The tools lane runs after the build lane and checks
a changed tools/*.ms with the candidate, the compiler that will run it once this
change lands, so a changed tools/*.ms also gets build. Native plugin and declaration
bundler consumer changes also get build and tools, with strict native acceptance
using MSC set to the gate candidate. The tests lane compiles its tiers with the
candidate, so a pin there tests the change rather than the previous compiler.
It runs every fast tier when the compiler changed (a path under src/ outside
src/test/, or one select cannot see), else only the fast tiers whose module graph
holds a changed path; the slow tiers join when the change edits a file under
them, --with tests names them, or the gate is --full or --release.

corpus and san run the programs that have no recorded pass. A program's key is the digest of
its candidate emit (C, --danger C and JS, from one per-gate source/std workspace), its own files, the
support stamp (runtime, vendor, std files no emit shows, the corpus runner, the compiler files that
choose build flags, the host C compiler and node) and the lane's cells (raiser on or off, SAN). A
program whose cells all passed gets a file under ~/.metascript/cache/gate-results/v1/<lane>/<key>,
written by rename and trimmed after 7 days unused; a red, a known red, a flaky program, a run the
environment narrowed (MSCORPUS_FILTER, _LANES, _ONLY ...) and a lane that did not finish record
nothing, and a program whose emit failed always runs. --lanes, --release and --record read no
record and run the lane whole; they still emit the candidate beside the tests lane and write the
passes, so the next narrowed gate finds them.

A known red that has turned green is named as known-now-green but does not fail
the run: whether this change or an earlier commit on main fixed it, dropping the
entry only makes the set stricter. A GREEN run writes the tracked set without
those entries to out/gate/known-red.pruned.json, and tools/wt.sh land commits it
as "test: drop known-red entries that are green" before main moves. A stale entry
of the machine-local file is named with its file instead, because every worktree
on the host reads that file and a gate host replaces it every gate.

Every entry needs a non-empty "note" saying why it is still red or naming the
card that owns it; an empty one stops the run before any lane. --record writes
new entries with an empty note, so the run that records is the run that fills them.
A row the change adds (absent at the merge base with --base, in any section) also
needs "approved": the date and the person's words accepting it; without one the run
is RED before any lane, even when known-red.json is the only changed path.

The "flaky" section names programs that fail at random (a hang, a timeout), by
program rather than by lane. Their reds are counted and printed but are never new,
never known, and never known-now-green — a program that fails half the time cannot
answer either question. Putting one there needs a run that shows both outcomes.

A run that ends BUSY (75) keeps the lanes that ended green in out/gate/resume. The
next run reads their logs instead of running them, and waits for free CPU only before a
phase with a lane left to run, when HEAD, a clean status, the resolved --base, the
lanes and options, ./msc, both known-red files, the corpus/guard/hcr selector
environment and the candidate binary are all unchanged; any other ending drops the record.

exit: 0 no new red · 1 new red · 2 usage · 75 machine busy past GATE_WAIT_MAX
env:  GATE_WAIT_MAX seconds to wait, once the queue is passed, until the CPU sampled now has a fifth of the gate's core share idle (default 1800, 0 = refuse at once, < 0 = skip the check)
      GATE_PAR outer lane slots; when set, also caps selector emit and corpus build workers unless MSCORPUS_BUILD_JOBS is set
      GATE_PAR_FILE, GATE_WORKERS_FILE  files a gate host rewrites; each phase rereads them for GATE_PAR and the corpus build width
      MSCORPUS_BUILD_JOBS width of selector emit and corpus build workers, kept across phases; it replaces the GATE_PAR cap on them
      these limits do not cap aggregate processes or compiler-internal parallelism
      GATE_ADOPT=0 skips the candidate emit that keys a whole run's pass records; for a host whose cache does not outlive the gate
ledger: one row per lane and per run (lane secs rc red known new flaky wait) appended to GATE_LEDGER (default ~/.metascript/gate.tsv)
        one row per selection decision (step secs kept total cached_corpus cached_san unkeyed) appended to
        GATE_SELECT_LEDGER (default ~/.metascript/gate-select.tsv); step is tier-select, select,
        select-cache, select-whole, select-off or keys; select-cache counts the programs the corpus lane runs (kept), all programs
        (total), those with a recorded pass per lane and those without a key; select-off has zero seconds and empty counts, keys only seconds and total
USAGE
}

say() { printf '%s\n' "$*"; }
fmt_secs() { printf '%dm%02ds' $(($1 / 60)) $(($1 % 60)); }
die() { printf 'gate: %s\n' "$*" >&2; exit 2; }
cap_jobs() {
  local jobs=$1 cap
  for cap in "$@"; do
    [ -n "$cap" ] || continue
    [[ "$cap" =~ ^[0-9]+$ ]] && [ "$cap" -gt 0 ] 2>/dev/null || die "worker limit must be a positive integer: '$cap'"
    cap=$((10#$cap))
    [ "$jobs" -le "$cap" ] || jobs=$cap
  done
  printf '%s\n' "$((10#$jobs))"
}
# A gate host rebalances lanes among its running gates; each phase starts with the share last written for this gate,
# because a share fixed at the gate's start kept a gate admitted beside five waiting slices at 6 lanes for its whole run.
reread_share() {
  local file_par file_workers
  if [ -n "${GATE_PAR_FILE:-}" ] && file_par=$(cat "$GATE_PAR_FILE" 2>/dev/null) && [ "$file_par" -ge 1 ] 2>/dev/null && [ "$file_par" != "${GATE_PAR:-}" ]; then
    say "gate: $file_par lanes from $GATE_PAR_FILE (was ${GATE_PAR:-unset})"; GATE_PAR=$file_par; PAR=$(cap_jobs "$GATE_PAR") || return
  fi
  if [ -n "${GATE_WORKERS_FILE:-}" ] && file_workers=$(cat "$GATE_WORKERS_FILE" 2>/dev/null) && [ "$file_workers" -ge 1 ] 2>/dev/null; then corpus_build_limit=$file_workers; fi
}

slow_starts() {
  local n=$1 slow=0 t
  shift
  while [ "$n" -gt 0 ]; do
    t=${EPOCHREALTIME//[.,]/}
    "$@" >/dev/null 2>&1
    [ $((${EPOCHREALTIME//[.,]/} - t)) -le 500000 ] || slow=$((slow + 1))
    n=$((n - 1))
  done
  echo "$slow"
}
warn_slow_starts() {
  local slow
  [ -n "${EPOCHREALTIME:-}" ] || return 0
  slow=$(slow_starts 20 /usr/bin/true)
  [ "$slow" -lt 5 ] || say "gate: WARNING this host is stalling on process start ($slow of 20 took over 0.5 s); every lane will run several times slower until a reboot clears it"
}
ledger_fmt() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$@"; }
ledger() {
  [ -s "$GATE_LEDGER" ] || printf 'ts\ttree\tlane\tsecs\trc\tred\tknown\tnew\tflaky\twait\n' >"$GATE_LEDGER"
  ledger_fmt "$(date '+%F %T')" "$(basename "$TOP")" "$@" >>"$GATE_LEDGER"
}
select_ledger_fmt() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$@"; }
select_ledger() {
  [ -s "$GATE_SELECT_LEDGER" ] || printf 'ts\ttree\tstep\tsecs\tkept\ttotal\tcached_corpus\tcached_san\tunkeyed\n' >"$GATE_SELECT_LEDGER"
  select_ledger_fmt "$(date '+%F %T')" "$(basename "$TOP")" "$@" >>"$GATE_SELECT_LEDGER"
}
record_select_off() {
  [ -n "$select_why" ] && [ -n "$select_label" ] || return 0
  select_ledger select-off 0 "" "" "" "" ""
}
managed_zig() {
  local z="${HOME:-$USERPROFILE}/.metascript/zig/zig"
  [ -x "$z" ] || z="$z.exe"
  [ -x "$z" ] && printf '%s' "$z"
}
tool_ids() {
  local t v z bundle
  for t in cc clang gcc zig node; do
    if [ "$t" = zig ] && z=$(managed_zig); then printf 'zig managed %s\n' "$("$z" version 2>&1 | head -1)"; continue; fi
    command -v "$t" >/dev/null 2>&1 || { printf '%s absent\n' "$t"; continue; }
    if [ "$t" = zig ]; then v=$(zig version 2>&1 | head -1); else v=$("$t" --version 2>&1 | head -1); fi
    printf '%s %s %s\n' "$t" "$(command -v "$t")" "$v"
  done
  bundle=$(native_bundle)
  printf 'toolchain %s\n' "$([ -n "$bundle" ] && cat "$bundle/IDENTITY" 2>/dev/null || echo absent)"
}
# The bundle the candidate msc builds with when no --cc is given, asked of that msc, which owns the lookup; empty when it has none.
native_bundle() {
  local resource
  resource=$("${CAND:-msc}" cc -print-resource-dir </dev/null 2>/dev/null) || return 0
  printf '%s' "${resource%/lib/clang/*}"
}

# The inputs of a corpus cell that no emit shows. The src/compiler files pick cc flags, linking and the build cache;
# a build that reads another file to choose them is not keyed.
support_stamp() (
  local d
  cd "$1" || return 1
  [ -d runtime ] && [ -d vendor ] && [ -d std ] && [ -d src/test/corpus ] || return 1
  export -f hash_files
  {
    printf 'platform %s\n' "$(uname -sm)"
    tool_ids
    {
      find -L runtime vendor -type f -print0
      find -L std -type f ! -name '*.ms' ! -name '*.cms' ! -name '*.jms' ! -name '*.rms' -print0
      find src/test/corpus -maxdepth 1 -type f -print0
      find src/compiler -maxdepth 1 -type f \( -name buildConfig.ms -o -name cache.ms -o -name cc.ms -o -name compile.ms \
        -o -name defines.ms -o -name options.ms -o -name toolchain.ms \) -print0 2>/dev/null
    } | LC_ALL=C sort -z | xargs -0 -r bash -c 'hash_files "$@"' _
    d=$(pwd -P)
    while :; do
      [ ! -f "$d/build.ms" ] || printf 'ambient %s %s\n' "$d" "$(hash_files <"$d/build.ms")"
      [ "$d" != "$(dirname "$d")" ] || break
      d=$(dirname "$d")
    done
  } | digest
)

raiser_stamp() (
  cd "$1" || return 1
  export -f hash_files
  {
    find -L src/raiser src/codegen/raiser -type f -print0
    find -L std -type f -name '*.rms' -print0
    find src/transform/raiserLowering.ms src/compiler/meta/hostTable.ms -type f -print0 2>/dev/null
  } | LC_ALL=C sort -z | xargs -0 -r bash -c 'hash_files "$@"' _ | digest
)

compiler_changed() { grep -E '^src/' | grep -vE '^src/test/' >/dev/null; }

raiser_scope() {
  local triggers
  triggers=$(printf '%s\n' "$1" | grep -Ev "$INERT" | grep -E "$RAISER_PATHS")
  raiser_why=$(printf '%s\n' "$triggers" | head -1) raiser_on=0 corpus_key=corpus
  [ -n "$triggers" ] || return 0
  raiser_on=1
  printf '%s\n' "$triggers" | grep -v '^src/test/corpus/programs/' >/dev/null || corpus_key=corpus-plain
}

tier_touched() {
  awk -v deps="$1" -v top="$2" 'BEGIN { while ((getline d < deps) > 0) mods[d] = 1 }
    (top "/" $0) in mods { hit = 1; exit }
    END { exit !hit }'
}

tier_select() {
  local f dir deps emits="" t0=$SECONDS n=0 all
  all=$(set -- $TIERS; printf '%s' "$#")
  if awk -F'\t' '{ print $2 }' "$OUT/why" | grep -E "$SELECT_BLIND" >/dev/null; then
    say "tier-select: blind paths in the diff, whole"; select_ledger tier-select 0 "$all" "$all" "" "" ""; return 1
  fi
  if awk -F'\t' '{ print $2 }' "$OUT/why" | compiler_changed; then
    say "tier-select: the compiler changed, whole"; select_ledger tier-select 0 "$all" "$all" "" "" ""; return 1
  fi
  rm -rf "$OUT/tier"; mkdir -p "$OUT/tier"
  for f in $TIERS; do
    n=$((n + 1)); dir="$OUT/tier/$n"; mkdir -p "$dir"
    (cd "$dir" && bounded env -u FORCE_COLOR NO_COLOR=1 "$CAND" build "$TOP/$f" --emit=c --gendeps >log 2>&1) &
    emits="$emits $!"
  done
  wait $emits
  n=0
  for f in $TIERS; do
    n=$((n + 1)); deps=$(ls "$OUT/tier/$n"/out/*/*.deps 2>/dev/null | head -1)
    if [ -z "$deps" ] || [ ! -s "$deps" ] || awk -F'\t' '{ print $2 }' "$OUT/why" | tier_touched "$deps" "$TOP"; then printf '%s\n' "$f"; fi
  done >"$OUT/tier/keep"
  say "tier-select: $(grep -c . "$OUT/tier/keep" | tr -d ' ')/$n tiers compile a changed path, $(fmt_secs $((SECONDS - t0)))"
  ledger tier-select $((SECONDS - t0)) 0 0 0 0 0 "${ADMIT_WAITED:-0}"
  select_ledger tier-select "$((SECONDS - t0))" "$(grep -c . "$OUT/tier/keep" | tr -d ' ')" "$n" "" "" ""
  return 0
}

digest() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d' ' -f1; }
tree_key() {
  local t
  t=$({ git ls-tree "$1" src/ | grep -v $'\tsrc/test$'; git ls-tree "$1" std runtime; } 2>/dev/null)
  [ -n "$t" ] && printf '%s\n' "$t" | git hash-object --stdin
}
refresh_builder() {
  local src=$1 dest=$2 key=$3 tmp="$2.new" prev="${2%.exe}.prev"
  cp "$src" "$tmp" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; say "gate: builder not refreshed: cannot copy $src to $tmp"; return 1; }
  if [ -e "$dest" ]; then
    rm -f "$prev"
    mv "$dest" "$prev" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; say "gate: builder not refreshed: cannot move $dest aside"; return 1; }
  fi
  mv "$tmp" "$dest" 2>/dev/null || {
    rm -f "$tmp" 2>/dev/null; [ ! -e "$prev" ] || mv "$prev" "$dest" 2>/dev/null
    say "gate: builder not refreshed: cannot move the new builder to $dest"; return 1
  }
  printf '%s\n' "$key" >"${dest%.exe}.key" 2>/dev/null || { say "gate: builder not refreshed: cannot write ${dest%.exe}.key"; return 1; }
  say "gate: builder refreshed: $dest is the candidate for tree ${key:0:12} (previous kept as ${prev##*/})"
}

adopt_builder() {
  local verdict=$1 ran=$2 dest="$TOP/msc.green"
  [ "$verdict" = GREEN ] || return 0
  case " $ran " in *" build "*) ;; *) return 0 ;; esac
  [ -n "$cand_key" ] && [ "$(cat "$CAND.key" 2>/dev/null)" = "$cand_key" ] || return 0
  [ -z "$(git -C "$TOP" status --porcelain -- src std runtime)" ] && [ "$(cd "$TOP" && tree_key HEAD)" = "$cand_key" ] || return 0
  [ ! -e "$TOP/msc.exe" ] || dest="$TOP/msc.green.exe"
  if [ "$(cat "$TOP/msc.key" 2>/dev/null)" = "$cand_key" ] || [ "$(cat "$TOP/msc.green.key" 2>/dev/null)" = "$cand_key" ]; then
    say "gate: builder already current for tree ${cand_key:0:12}"
    return 0
  fi
  refresh_builder "$CAND" "$dest" "$cand_key" || return 0
}

promote_builder() {
  local green="$TOP/msc.green" dest="$TOP/msc" key
  [ ! -e "$TOP/msc.exe" ] || { green="$TOP/msc.green.exe"; dest="$TOP/msc.exe"; }
  [ -e "$green" ] || return 0
  key=$(cat "$TOP/msc.green.key" 2>/dev/null)
  [ -n "$key" ] && [ "$key" = "$(cd "$TOP" && tree_key "$base")" ] || return 0
  refresh_builder "$green" "$dest" "$key" && rm -f "$green" "$TOP/msc.green.key" "$TOP/msc.green.prev"
}

file_digest() { if [ -f "$1" ]; then digest <"$1"; else echo none; fi; }

same_bootstrap_root() (
  local root out
  [ "$BUILDER" = "$TOP/msc" ] && [ ! -L "$BUILDER" ] && [ ! -L "$CAND" ] \
    && [ -f "$TOP/std/core/system/index.ms" ] \
    && [ ! -e "$TOP/out/std/core/system/index.ms" ] \
    && [ ! -e "$OUT/std/core/system/index.ms" ] || return 1
  root=$(cd "$TOP" && pwd -P) && out=$(cd "$OUT" && pwd -P) || return 1
  [ "$out" = "$root/out/gate" ]
)

resume_key() {
  local head base_sha
  [ "$record" -eq 0 ] && [ -z "$(git status --porcelain)" ] || return 1
  head=$(git rev-parse HEAD) && base_sha=$(git rev-parse --verify -q "$base^{commit}") || return 1
  {
    printf 'gate-resume-v1\nhead %s\nbase %s\nlanes %s\nopts %s|%s|%s|%s\n' "$head" "$base_sha" "$lanes" "$release" "$lanes_arg" "$select" "$raiser_on"
    printf 'builder %s\nknown %s\nlocal %s\n' "$(file_digest "$BUILDER")" "$(file_digest "$KNOWN")" "$(file_digest "$KNOWN_LOCAL")"
    env | grep -E '^(MSCORPUS|GUARD|HCR)_' | grep -vE '^(MSCORPUS_BUILD_JOBS|MSCORPUS_JOBS|GUARD_SHARD|GUARD_CLAIMS|HCR_SHARD)=' | sort || true
  } | digest
}

resume_open() {
  local f="$OUT/resume"
  KEPT="" RESUME_KEY=$(resume_key) || RESUME_KEY=""
  if [ -n "$RESUME_KEY" ] && [ "$(sed -n 's/^key //p' "$f" 2>/dev/null)" = "$RESUME_KEY" ] && grep -qx busy "$f" \
    && [ "$(sed -n 's/^cand //p' "$f")" = "$(file_digest "$CAND")" ]; then
    KEPT=$(sed -n 's/^green //p' "$f" | paste -sd' ' -)
  fi
  rm -f "$f"
  [ -z "$RESUME_KEY" ] || printf 'key %s\n' "$RESUME_KEY" >"$f"
  [ -z "$KEPT" ] || say "gate: resuming after a load timeout on the same tree and candidate, kept green: $KEPT"
}
resume_kept() { case " $KEPT " in *" $1 "*) return 0 ;; esac; return 1; }
resume_green() { [ -z "$RESUME_KEY" ] || printf 'green %s\n' "$1" >>"$OUT/resume"; }
resume_busy() { [ -z "$RESUME_KEY" ] || printf 'cand %s\nbusy\n' "$(file_digest "$CAND")" >>"$OUT/resume"; }
resume_close() { rm -f "$OUT/resume"; }
skip_lane() { { [ "$reuse" -eq 1 ] || resume_kept "$1"; } && [ "$(tail -1 "$OUT/$1.log" 2>/dev/null)" = END ]; }

idle_pct() {
  if [ -r /proc/stat ]; then
    { head -1 /proc/stat; sleep 0.5; head -1 /proc/stat; } | awk '{i=$5+$6; t=0; for(k=2;k<=NF;k++) t+=$k; if (NR==1) {i0=i; t0=t} else print 100*(i-i0)/(t-t0)}'
  else
    top -l 2 -n 0 -s 1 | awk '/^CPU usage/ {i=$7} END {print i+0}'
  fi
}
free_cores() { awk -v i="$(idle_pct)" -v n="$(cores)" 'BEGIN{printf "%.1f\n", i*n/100}'; }
admit() {
  local max=${GATE_WAIT_MAX:-1800} t0=$SECONDS shown=-60 f need
  [ "$max" -ge 0 ] || return 0
  need=$(share_of_cores 5) || exit $?
  while :; do
    f=$(free_cores)
    awk -v f="$f" -v n="$need" 'BEGIN{exit !(f>=n)}' && { ADMIT_WAITED=$((ADMIT_WAITED + SECONDS - t0)); return 0; }
    [ $((SECONDS - t0)) -lt "$max" ] || { ADMIT_WAITED=$((ADMIT_WAITED + SECONDS - t0)); ledger busy 0 75 0 0 0 0 "$ADMIT_WAITED"; resume_busy; say "gate: BUSY $f free cores < $need after $((SECONDS - t0))s"; exit 75; }
    if [ $((SECONDS - t0 - shown)) -ge 60 ]; then shown=$((SECONDS - t0)); say "gate: waiting, $f free cores < $need (${shown}s/${max}s)"; fi
    sleep 5
  done
}

resume_self_test() (
  local d bad=0 g="git -c user.name=t -c user.email=t@t" k
  d=$(mktemp -d) || return 1
  TOP="$d/wt" OUT="$d/wt/out/gate" CAND="$d/wt/out/gate/msc" BUILDER="$d/wt/msc" KNOWN="$d/known.json" KNOWN_LOCAL="$d/local.json"
  GATE_LEDGER="$d/gate.tsv" base=main lanes="build suite corpus solana" release=0 lanes_arg="" select=1 raiser_on=0 record=0 reuse=0
  unset MSCORPUS_FILTER MSCORPUS_ONLY
  mkdir -p "$OUT" && cd "$d" && git init -q -b main wt && cd wt || return 1
  printf 'out/\nmsc\n' >.gitignore; printf '{}\n' >"$KNOWN"; printf 'a\n' >a.ms
  $g add -A && $g commit -qm base && git branch -q base0 && printf 'b\n' >b.ms && $g add -A && $g commit -qm work || return 1
  printf 'builder\n' >"$BUILDER"; printf 'cand\n' >"$CAND"
  for k in build suite corpus solana; do printf 'x\nSECS=1\nRC=0\nEND\n' >"$OUT/$k.log"; done
  greens() { resume_open >/dev/null; resume_green build; resume_green suite; }
  seed() { greens; resume_busy; }
  kept_after() { resume_open >/dev/null; [ "$KEPT" = "$1" ] || { printf 'FAIL resume: %s: kept "%s", want "%s"\n' "$2" "$KEPT" "$1"; bad=1; }; }
  seed; kept_after "build suite" "a BUSY run on the same tree"
  skip_lane suite && skip_lane build && ! skip_lane corpus || { printf 'FAIL resume: skip_lane does not follow the kept set\n'; bad=1; }
  printf 'x\n' >"$OUT/suite.log"; ! skip_lane suite || { printf 'FAIL resume: a kept lane whose log did not end was skipped\n'; bad=1; }
  printf 'x\nSECS=1\nRC=0\nEND\n' >"$OUT/suite.log"
  resume_green build; resume_green suite; resume_green corpus; resume_busy
  kept_after "build suite corpus" "a second BUSY run keeps what the first kept"
  resume_green build; kept_after "" "a run that did not end BUSY"
  seed; resume_close; kept_after "" "a run that ended GREEN or RED"
  ( GATE_WAIT_MAX=0 ADMIT_WAITED=0; share_of_cores() { echo 2; }; load1() { echo 99; }; free_cores() { echo 2.0; }; admit >/dev/null ); k=$?
  [ "$k" -eq 0 ] || { printf 'FAIL resume: admit with free cores while the load average reads 99 exited %s, not 0\n' "$k"; bad=1; }
  greens; ( GATE_WAIT_MAX=0 ADMIT_WAITED=0; share_of_cores() { echo 2; }; load1() { echo 0; }; free_cores() { echo 1.9; }; admit >/dev/null ); k=$?
  [ "$k" -eq 75 ] || { printf 'FAIL resume: admit short of free cores while the load average reads 0 exited %s, not 75\n' "$k"; bad=1; }
  kept_after "build suite" "the record admit leaves when it gives up"
  seed; printf 'c\n' >c.ms; $g add -A; $g commit -qm more; kept_after "" "another HEAD"
  seed; printf 'dirty\n' >>a.ms; kept_after "" "a dirty tree"; git checkout -q -- a.ms
  seed; printf 'untracked\n' >u.ms; kept_after "" "an untracked file"; rm -f u.ms
  seed; base=base0; kept_after "" "another base"; base=main
  seed; lanes="build suite corpus"; kept_after "" "other lanes"; lanes="build suite corpus solana"
  seed; release=1; kept_after "" "--release"; release=0
  seed; printf 'builder2\n' >"$BUILDER"; kept_after "" "another builder"
  seed; printf '{"suite":{}}\n' >"$KNOWN"; kept_after "" "another known-red set"
  seed; printf '{}\n' >"$KNOWN_LOCAL"; kept_after "" "a machine-local known-red file appeared"
  seed; printf '{"suite":{}}\n' >"$KNOWN_LOCAL"; kept_after "" "another machine-local known-red set"
  seed; export MSCORPUS_FILTER=leak; kept_after "" "a corpus filter"; unset MSCORPUS_FILTER
  seed; export MSCORPUS_BUILD_JOBS=3; kept_after "build suite" "a different build width"; unset MSCORPUS_BUILD_JOBS
  seed; printf 'cand2\n' >"$CAND"; kept_after "" "another candidate"
  seed; rm -f "$CAND"; kept_after "" "a candidate that is gone"
  seed; record=1; kept_after "" "--record"; record=0
  [ ! -e "$OUT/resume" ] || { printf 'FAIL resume: --record left a record behind\n'; bad=1; }
  cd / && rm -rf "$d"
  return $bad
)

list_programs() {
  local e n dir=${1:-$TOP/src/test/corpus/programs}
  for e in "$dir"/* "$dir"/.[!.]*; do
    [ -e "$e" ] || continue
    n=${e##*/}
    if [ -d "$e" ]; then
      [ -f "$e/main.ms" ] && printf '%s %s\n' "$n" "$e/main.ms"
    else
      case "$n" in *.ms) printf '%s %s\n' "${n%.ms}" "$e" ;; esac
    fi
  done
}

narrow_for() {
  narrow="" only_csv=""
  [ "$select" -eq 1 ] || return 0
  [ "$1" != tests ] || return 0
  only_csv=$(paste -sd, "$EMIT/only.$([ "$1" = tsan ] && printf san || printf '%s' "$1")")
  [ -n "$only_csv" ] || return 0
  narrow="MSCORPUS_ONLY=$only_csv "
}

select_leaves_nothing() {
  [ "$1" != tests ] && [ "$select" -eq 1 ] && [ -z "$only_csv" ]
}

TIERS="src/test/c/index.ms src/test/c/core.ms src/test/cSlow/index.ms src/test/js/index.ms src/test/js/core.ms src/test/handoff/index.ms src/test/handoff/core.ms src/test/handoffSlow/index.ms src/test/checker3pass/index.ms src/test/lang/index.ms src/test/lang/core.ms src/test/fmt/index.ms src/test/helpers.ms src/test/crypto/index.ms"
SHARDED_TIERS="src/test/c/index.ms src/test/cSlow/index.ms src/test/handoff/index.ms"
SLOW_TIERS="src/test/cSlow/index.ms src/test/handoffSlow/index.ms"
CORE_TIERS="src/test/c/core.ms src/test/js/core.ms src/test/handoff/core.ms src/test/lang/core.ms"
JOINED_TIER=src/test/core.ms
JOINED_MEMBERS="$CORE_TIERS src/test/checker3pass/index.ms src/test/fmt/index.ms src/test/helpers.ms src/test/crypto/index.ms"
joined_csv=""
TEST_SHARDS=${GATE_TEST_SHARDS:-3}

guard_probe_names() {
  local f b
  for f in src/test/guard/*.ms; do
    b=${f##*/}
    b=${b%.ms}
    [ "$b" = run ] || printf '%s\n' "$b"
  done
}

unrun_claims() {
  local name rc=0
  while read -r name; do
    [ -f "$1/done/$name" ] || { printf 'FAIL %s: no shard ran it\n' "$name"; rc=1; }
  done < <(guard_probe_names)
  return $rc
}

test_jobs() {
  local f i
  for f in $TIERS; do
    case " $SHARDED_TIERS " in
      *" $f "*) if [ "$TEST_SHARDS" -gt 1 ]; then for ((i = 0; i < TEST_SHARDS; i++)); do printf '%s %s\n' "$f" "$i/$TEST_SHARDS"; done; continue; fi ;;
    esac
    printf '%s -\n' "$f"
  done
}

# the kept members of the joined tier compile as one test binary: their jobs become its one job, where the first stood
joined_jobs() { awk -v m=" $JOINED_MEMBERS " -v j="$JOINED_TIER" 'index(m, " " $1 " ") { if (!d++) print j " -"; next } { print }'; }

# joined_tiers KEEP: the members the joined binary tests, comma-joined, when KEEP holds only some; empty when it holds them all
joined_tiers() {
  local t kept="" n=0 all=0
  for t in $JOINED_MEMBERS; do
    all=$((all + 1))
    grep -qxF "$t" "$1" 2>/dev/null || continue
    n=$((n + 1)); kept="${kept:+$kept,}$t"
  done
  [ "$n" -eq "$all" ] || printf '%s' "$kept"
}

member_filter() { case $1 in */index.ms | */core.ms) printf '/%s/' "${1%/*}" ;; *) printf '/%s > ' "$1" ;; esac; }

# the --tests-filter of each member joined_csv keeps, one a line, for a joined binary run directly
joined_filter_args() { local t; for t in ${joined_csv//,/ }; do printf -- '--tests-filter=%s\n' "$(member_filter "$t")"; done; }

full_tier() { printf '%s' "${1%core.ms}index.ms"; }

optional_tiers() {
  local f c
  for f in $TIERS; do
    case " $SLOW_TIERS " in *" $f "*) printf '%s\n' "$f"; continue ;; esac
    for c in $CORE_TIERS; do [ "$(full_tier "$c")" != "$f" ] || printf '%s\n' "$f"; done
  done
}

whole_flag() {
  if [ -n "$lanes_arg" ]; then printf '%s' "--lanes"; return; fi
  if [ "$release" -eq 1 ] || [ "$record" -eq 1 ]; then printf '%s' "the full ladder"; return; fi
  if [ "$full" -eq 1 ]; then printf '%s' "the full gate"; return; fi
  case ",$with_arg," in *,"$1",*) printf '%s' "--with $1" ;; esac
}

tier_reason() {
  local d p
  p=$(whole_flag tests)
  [ -z "$p" ] || { printf '%s' "$p"; return; }
  d=${1%index.ms}
  p=$(printf '%s\n' "$paths" | grep -vE "$INERT" | awk -v d="$d" -v core=" $CORE_TIERS " 'index($0, d) == 1 && index(core, " " $0 " ") == 0 { print; exit }')
  [ -z "$p" ] || printf '%s' "$p"
}

tier_scope() {
  local keep="$OUT/tier/keep" f optional
  mkdir -p "$OUT/tier"
  [ -f "$keep" ] || printf '%s\n' $TIERS >"$keep"
  optional=" $(optional_tiers | paste -sd' ' -) "
  for f in $TIERS; do
    if [[ "$optional" == *" $f "* ]]; then
      [ -n "$(tier_reason "$f")" ] || continue
    else
      case " $CORE_TIERS " in *" $f "*) [ -z "$(tier_reason "$(full_tier "$f")")" ] || continue ;; esac
      grep -qxF "$f" "$keep" || continue
    fi
    printf '%s\n' "$f"
  done >"$keep.scoped"
  mv "$keep.scoped" "$keep"
}

bare_dir() { local d=${1%index.ms}; d=${d%core.ms}; printf '%s' "${d%/}"; }

tier_lines() {
  local f why first="" n=0 all=0 whole
  for f in $(optional_tiers); do
    all=$((all + 1)); why=$(tier_reason "$f")
    [ -n "$why" ] || continue
    n=$((n + 1)); first=${first:-$why}; whole="${whole:-}$(printf 'gate: tests runs %s whole <- %s' "$(bare_dir "$f")" "$why")"$'\n'
  done
  if [ "$n" -eq 0 ]; then
    say "gate: tests runs the core tests ($(for f in $CORE_TIERS; do bare_dir "$f"; printf ' '; done | sed 's/ $//')) and the small tiers; the tiers whole ($(for f in $(optional_tiers); do bare_dir "$f"; printf ' '; done | sed 's/ $//')) run when the change edits them, with --with tests or in the full gate"
  elif [ "$n" -eq "$all" ]; then say "gate: tests runs every tier whole <- $first"
  else printf '%s' "$whole" | while read -r why; do say "$why"; done
  fi
}

SUITE_SLOW=tools/gate/suiteSlow.txt
suite_skip=""
suite_option=0

standing_builder() {
  if [ -x "$TOP/msc" ]; then printf '%s' "$TOP/msc"; else command -v msc; fi
}

builder_skips_tests() {
  case "$("$1" --help 2>&1)" in *--tests-skip-from*) return 0 ;; esac
  return 1
}

suite_whole() {
  local why
  why=$(whole_flag suite)
  if [ -n "$why" ]; then printf '%s' "$why"; return; fi
  [ "$suite_option" -eq 1 ] || printf '%s' "the builder predates --tests-skip-from"
}

suite_slow_entries() {
  [ -f "$TOP/$SUITE_SLOW" ] || return 0
  awk '{ sub(/^[ \t]+/, ""); sub(/[ \t\r]+$/, "") } $0 != "" && substr($0, 1, 1) != "#"' "$TOP/$SUITE_SLOW"
}

suite_malformed() {
  suite_slow_entries | awk 'index($0, " > ") <= 1 { print; exit }'
}

suite_edited() {
  { printf '%s\n' "$paths" | grep -vE "$INERT" | sed 's/^/P /'; suite_slow_entries | sed 's/^/E /'; } | awk '
    { kind = substr($0, 1, 1); rest = substr($0, 3) }
    kind == "P" { live[rest] = 1; next }
    { m = substr(rest, 1, index(rest, " > ") - 1); if (live[m] && !seen[m]++) print m }'
}

suite_skips() {
  [ -z "$(suite_whole)" ] || return 0
  { suite_edited | sed 's/^/M /'; suite_slow_entries | sed 's/^/E /'; } | awk '
    { kind = substr($0, 1, 1); rest = substr($0, 3) }
    kind == "M" { edited[rest] = 1; next }
    { m = substr(rest, 1, index(rest, " > ") - 1); if (!edited[m]) print rest }'
}

suite_skip_file() {
  local f="$OUT/suite.skip"
  suite_skips >"$f"
  if [ -s "$f" ]; then printf '%s' "$f"; else rm -f "$f"; fi
}

suite_lines() {
  local n why m
  [ -n "$(suite_slow_entries)" ] || return 0
  why=$(suite_whole)
  if [ -n "$why" ]; then say "gate: suite runs whole <- $why"; return; fi
  n=$(suite_skips | grep -c .)
  [ "$n" -eq 0 ] || say "gate: suite skips its $n slow tests ($SUITE_SLOW); a module's run when the change edits it, with --with suite or in the full gate"
  suite_edited | while read -r m; do say "gate: suite runs the slow tests of $m <- $m"; done
}

LANE_LIMIT=${GATE_LANE_LIMIT:-5400}
kill_group() {
  local w
  if [ -r "/proc/$1/winpid" ]; then
    for w in $(ps | awk -v g="$1" '$1 !~ /^[0-9]+$/ { $1 = ""; $0 = $0 } $3 == g { print $4 }'); do
      taskkill //T //F //PID "$w" >/dev/null 2>&1
    done
  fi
  kill -KILL -- "-$1" 2>/dev/null
}

bounded() {
  local pid waited=0
  set -m; "$@" <&0 & pid=$!; set +m
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$LANE_LIMIT" ]; then
      kill_group "$pid"; wait "$pid" 2>/dev/null
      printf '\nTIMEOUT after %ss, process tree killed: %s\n' "$LANE_LIMIT" "$*" >&2
      return 124
    fi
    sleep 1; waited=$((waited + 1))
  done
  wait "$pid"
}

hash_files() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

EMIT_VMEM_KB=${GATE_EMIT_VMEM_KB:-16777216}
cap_emit_memory_on_linux() { ulimit -v "$EMIT_VMEM_KB" 2>/dev/null || [ "$(uname -s)" != Linux ]; }

emit_many() {
  local bin=$1 root=$GATE_EMIT_DIR work real i n h p c_rc js_rc text
  local -a args dirs files
  local -A sum crc jrc count ctext
  shift; args=("$@")
  for ((i = 0; i < ${#args[@]}; i += 3)); do dirs+=("$root/${args[i]}"); done
  work="$root/.sig.$$"
  cap_emit_memory_on_linux || { echo "emit: cannot cap the address space at ${EMIT_VMEM_KB} KB" >&2; exit 1; }
  rm -rf "${dirs[@]}" "$work"; mkdir -p "${dirs[@]}" "$work" || exit 1
  for ((i = 0; i < ${#args[@]}; i += 3)); do
    n=${args[i]}
    cd "$root/$n" || exit 1
    "$bin" build "${args[i + 2]}" --emit=c >c.log 2>&1; c_rc=$?
    "$bin" build "${args[i + 2]}" --emit=c --danger >>c.log 2>&1 || c_rc=1
    "$bin" build "${args[i + 2]}" --target=js --output=out.js >js.log 2>&1; js_rc=$?
    [ -f out.js ] || : >out.js
    crc[$n]=$c_rc jrc[$n]=$js_rc count[$n]=0 ctext[$n]=""
  done
  cd "$root" || exit 1
  shopt -s globstar nullglob dotglob
  for ((i = 0; i < ${#args[@]}; i += 3)); do n=${args[i]}; files+=("$n"/out/**/*.c "$n/c.log" "$n/js.log" "$n/out.js"); done
  if [ -n "${GATE_WORK_ROOT:-}" ]; then
    real=$(cd "$GATE_WORK_ROOT" && pwd -P) || exit 1
    GATE_WORK_REAL=$real perl -pi -e 's/\Q$ENV{GATE_WORK_REAL}\E/\@work/g; s/\Q$ENV{GATE_WORK_ROOT}\E/\@work/g' "${files[@]}" || exit 1
  fi
  hash_files "${files[@]}" | LC_ALL=C sort -k2 >"$work/sums" || exit 1
  while read -r h p; do
    p=${p#\*}; sum[$p]=$h; n=${p%%/*}
    case "$p" in "$n"/out/*.c) count[$n]=$((${count[$n]} + 1)); ctext[$n]+="$h ${p#*/}"$'\n' ;; esac
  done <"$work/sums"
  for ((i = 0; i < ${#args[@]}; i += 3)); do
    n=${args[i]}
    text="rc=${crc[$n]}"$'\n'
    [ "${crc[$n]}" -eq 0 ] || text+="log ${sum[$n/c.log]}"$'\n'
    printf '%s%s' "$text" "${ctext[$n]}" >"$work/$n.c"
    if [ "${jrc[$n]}" -eq 0 ]; then h=${sum[$n/out.js]}; else h=${sum[$n/js.log]}; fi
    printf 'rc=%s\n%s\n' "${jrc[$n]}" "$h" >"$work/$n.js"
  done
  cd "$work" && hash_files ./*.c ./*.js >sigs || exit 1
  while read -r h p; do p=${p#\*}; sum[sig:${p#./}]=$h; done <sigs
  for ((i = 0; i < ${#args[@]}; i += 3)); do
    n=${args[i]}
    printf '%s\t%s\t%s\t%s\t%s\n' "${args[i + 1]}" "${sum[sig:$n.c]}" "${sum[sig:$n.js]}" "${crc[$n]}" "${count[$n]}"
  done
  cd "$root" && rm -rf "$work"
}

emit_one() (emit_many "$@")

if [ "${1:-}" = --emit-one ]; then
  bin=${2:?}; shift 2
  [ $# -ge 3 ] && [ $(($# % 3)) -eq 0 ] || { echo "--emit-one takes a compiler and index/name/entry triples" >&2; exit 2; }
  emit_many "$bin" "$@"
  exit 0
fi
if [ "${1:-}" = --tree-key ]; then tree_key "${2:?--tree-key needs a rev}"; exit $?; fi

TOP=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git checkout"
cd "$TOP" || die "cannot enter $TOP"
GATE_SH="$TOP/tools/gate.sh"
KNOWN="$TOP/src/test/known-red.json"
OUT="$TOP/out/gate"
CAND="$OUT/msc"
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) CAND="$CAND.exe" ;;
esac
EXE_SUFFIX=""
case "$CAND" in *.exe) EXE_SUFFIX=.exe ;; esac
RESULTS="${HOME:-$USERPROFILE}/.metascript/cache/gate-results/v1"
emit_work_of() { printf '%s/emit-work' "$1"; }
EMIT_WORK=$(emit_work_of "$OUT")
EMIT="$OUT/emit"
GATE_LEDGER=${GATE_LEDGER:-$HOME/.metascript/gate.tsv}
GATE_SELECT_LEDGER=${GATE_SELECT_LEDGER:-$HOME/.metascript/gate-select.tsv}

noresult_cause() {
  sed $'s/\x1b\\[[0-9;]*m//g' | grep -E '^(error|Error|internal|fatal)|: error: ' | head -3
}

reds_of() {
  local lane=$1 log=$2 rc=$3
  case "$lane" in
    build)
      sed -n 's/^FAIL \(self-host: .*[^)]\)\( ([^)]*)\)\{0,1\}$/\1/p' "$log"
      [ "$rc" -eq 0 ] || grep -q '^FAIL self-host: ' "$log" || echo "build" ;;
    boundary) sed -n 's/^FAIL  \(.*\)  expected=.*$/\1/p; s/^boundary: setup step failed: \(.*\) (root .*$/setup: \1/p' "$log" ;;
    cache) sed -n 's/^FAIL  \(.*\)  expected=.*$/\1/p; s/^cache: setup step failed: \(.*\) (root .*$/setup: \1/p' "$log" ;;
    tools) sed -nE 's/^FAIL (.*): (bash -n|self-test|check|run)$/\1/p' "$log" ;;
    toolchain)
      sed -n 's/^FAIL matrix //p' "$log"
      grep -qx 'matrix: complete' "$log" || echo 'setup: incomplete toolchain matrix' ;;
    suite|tests)
      # a Git Bash tree /c/x prints its files as C:/x: main's triage tree outside the checkout (~/.metascript/gate-main) named
      # every red absolute on d87, none matched the slice's, and main's Windows reds stayed every slice's (2026-12-01)
      sed $'s/\x1b\\[[0-9;]*m//g' "$log" | awk -v top="$TOP/" '
        BEGIN { wtop = top ~ /^\/[a-zA-Z]\// ? toupper(substr(top, 2, 1)) ":" substr(top, 3) : top }
        /^NORESULT / { sub(/^NORESULT /,""); print; next }
        /^ FAIL  / { f=$0; sub(/^ FAIL  /,"",f); if (index(f,top)==1) f=substr(f,length(top)+1); else if (index(f,wtop)==1) f=substr(f,length(wtop)+1); next }
        /^  × / { t=$0; sub(/^  × /,"",t); print f " > " t }
      '
      ;;
    corpus|san|tsan) sed -n 's/^ *✗ FAIL \([^]]*\]\).*$/\1/p' "$log" ;;
    guard|hcr|lsp) sed -n 's/^FAIL \([^:]*\):.*$/\1/p' "$log" ;;
    solana) sed -n 's/^FAIL solana \([^:]*\):.*$/\1/p' "$log" ;;
    crypto)
      sed -nE 's/^RED +([a-z]+ [^ ]+) .*$/\1/p' "$log"
      [ "$rc" -eq 0 ] || grep -q '^RED ' "$log" || echo "crypto setup" ;;
    wasmmix)
      sed -nE 's/^  FAIL (.+)$/\1/p; s/^unit ([^ :]+): *$/\1/p; s/^unit ([^ :]+): Tests .*failed.*$/\1/p; /^wasmmix setup: /p' "$log"
      [ "$rc" -eq 0 ] || grep -qE '^(  FAIL |unit [^ :]+: *$|unit [^ :]+: Tests .*failed|wasmmix setup: )' "$log" || echo "wasmmix setup: exit $rc with no named failure" ;;
    fmt) sed -nE 's/^(LOSSY|UNSTABLE|NO-FMT|UNREADABLE) (.*\.ms).*$/\2/p' "$log" ;;
  esac | sort -u
}

tsan_pulls_san() {
  awk '{ print; has[$0] = 1 } END { if (has["tsan"] && !has["san"]) print "san" }'
}

route_paths() {
  RULES_TXT=$(printf '%s\n' "${RULES[@]}") INERT_RE=$INERT EXEMPT_RE=$FLOOR_EXEMPT DEFAULT_TXT=$DEFAULT_LANES awk '
    BEGIN {
      n = split(ENVIRON["RULES_TXT"], rule, "\n")
      for (i = 1; i <= n; i++) { k = index(rule[i], "|"); lanes[i] = substr(rule[i], 1, k - 1); re[i] = substr(rule[i], k + 1) }
      nd = split(ENVIRON["DEFAULT_TXT"], floor, " ")
    }
    $0 == "" || $0 ~ ENVIRON["INERT_RE"] { next }
    {
      if ($0 !~ ENVIRON["EXEMPT_RE"]) for (j = 1; j <= nd; j++) print floor[j] "\t" $0
      for (i = 1; i <= n; i++) if ($0 ~ re[i]) { m = split(lanes[i], l, ","); for (j = 1; j <= m; j++) print l[j] "\t" $0 }
    }'
}

program_keys() {
  awk -F'\t' -v dir="src/test/corpus/programs/" '
    function prog(p,   n, a) { sub("^" dir, "", p); n = split(p, a, "/"); if (n == 1) sub(/\.ms$/, "", a[1]); return a[1] }
    $1 == "key" { key[prog($3)] = key[prog($3)] $2 ";"; next }
    $1 == "dirty" { n = split($3, r, " -> "); for (i = 1; i <= n; i++) outside[prog(r[i])] = 1; next }
    $1 == "ref" {
      c = index($3, ":"); p = substr($3, 1, c - 1); m = substr($3, c + 2)
      rel = p; sub("^" dir, "", rel); depth = split(rel, a, "/") - 2
      if (depth < 0 || gsub(/\.\.\//, "", m) > depth) outside[prog(p)] = 1
      next }
    END { for (p in key) if (!(p in outside)) print p " " key[p] }'
}

cores() { sysctl -n hw.ncpu 2>/dev/null || nproc; }

GATES_DIR="${HOME:-$USERPROFILE}/.metascript/gates"
KNOWN_LOCAL="${GATE_KNOWN_LOCAL:-${HOME:-$USERPROFILE}/.metascript/known-red.local.json}"

known_of() {
  local f
  for f in "$KNOWN" "$KNOWN_LOCAL"; do
    [ -f "$f" ] && jq -r --arg l "$1" '.[$l] // {} | keys[]' "$f"
  done | tr -d '\r' | sort -u
}

flaky_ids() {
  local f
  for f in "$KNOWN" "$KNOWN_LOCAL"; do
    [ -f "$f" ] && jq -r '.flaky // {} | keys[]' "$f"
  done | tr -d '\r' | sort -u
}

known_file_of() {
  if [ -f "$KNOWN_LOCAL" ] && jq -e --arg l "$1" --arg n "$2" '.[$l][$n] != null' "$KNOWN_LOCAL" >/dev/null 2>&1; then
    echo "$KNOWN_LOCAL"
  else
    echo "src/test/known-red.json"
  fi
}

known_unapproved() {
  local mb
  mb=$(git merge-base "$1" HEAD) || return
  { git show "${mb}:src/test/known-red.json" 2>/dev/null || echo '{}'; cat "$KNOWN"; } | jq -rs '
    (.[0] // {}) as $w | .[1] | to_entries[] | .key as $l | .value | to_entries[] | .key as $n
    | select((($w[$l] // {}) | has($n)) | not) | select((.value.approved // "") == "")
    | "  needs approval: \($l) · \($n)"'
}

known_format() {
  local flags=-r
  case "$OSTYPE" in cygwin*|msys*|mingw*) flags=-br ;; esac
  jq "$flags" '
    "{\n" + ([to_entries | sort_by(.key)[] |
      "  \(.key | @json): {" +
      (if (.value | length) == 0 then "" else
        "\n" + ([.value | to_entries | sort_by(.key)[] | "    \(.key | @json): \(.value | tojson)"] | join(",\n")) + "\n  "
      end) + "}"] | join(",\n")) + "\n}"'
}

prune_known() {
  local stale=$1 dest=$2
  [ -f "$KNOWN" ] || return 0
  jq --rawfile stale "$stale" '
    reduce ($stale | split("\n")[] | select(length > 0) | split("\t")) as [$l, $n]
      (.; if has($l) then .[$l] |= del(.[$n]) else . end)' "$KNOWN" | known_format >"$dest.next" || { rm -f "$dest.next"; return 1; }
  if [ "$(jq -S . "$dest.next")" = "$(jq -S . "$KNOWN")" ]; then rm -f "$dest.next"; else mv "$dest.next" "$dest"; fi
}

known_local_self_test() (
  local d bad=0
  case "$KNOWN_LOCAL" in "$GATES_DIR"/*) printf 'FAIL known local: %s sits in the gate queue directory, whose scan refuses it\n' "$KNOWN_LOCAL"; bad=1 ;; esac
  d=$(mktemp -d) || return 1
  KNOWN="$d/shared.json" KNOWN_LOCAL="$d/local.json"
  printf '{"corpus":{"a [c]":{"since":"x","note":"n"}},"flaky":{"f":{"since":"x","note":"n"}}}\n' >"$KNOWN"
  [ "$(known_of corpus | paste -sd, -)" = "a [c]" ] || { printf 'FAIL known local: a missing local file changed the shared set\n'; bad=1; }
  printf '{"corpus":{"b [c]":{"since":"y","note":"host"}},"flaky":{"g":{"since":"y","note":"host"}}}\n' >"$KNOWN_LOCAL"
  [ "$(known_of corpus | paste -sd, -)" = "a [c],b [c]" ] || { printf 'FAIL known local: the local reds are not read beside the shared ones\n'; bad=1; }
  [ "$(flaky_ids | paste -sd, -)" = "f,g" ] || { printf 'FAIL known local: the local flaky ids are not read\n'; bad=1; }
  [ "$(known_file_of corpus 'b [c]')" = "$KNOWN_LOCAL" ] || { printf 'FAIL known local: a local red is not named by its file\n'; bad=1; }
  [ "$(known_file_of corpus 'a [c]')" = "src/test/known-red.json" ] || { printf 'FAIL known local: a shared red is named by the local file\n'; bad=1; }
  rm -rf "$d"
  return $bad
)

stale_known_self_test() (
  local d w bad=0 out rc g="git -c user.name=t -c user.email=t@t"
  d=$(mktemp -d) || return 1
  w="$d/wt"
  mkdir -p "$w/tools" "$w/src/test" "$w/out/gate" "$d/home"
  cp "$GATE_SH" "$w/tools/gate.sh"
  printf '#!/bin/sh\nexit 0\n' >"$w/msc"; chmod +x "$w/msc"; cp "$w/msc" "$w/out/gate/msc$EXE_SUFFIX"
  printf 'out/\nmsc\n' >"$w/.gitignore"
  printf '{"fmt":{"a.ms":{"since":"x","note":"n"},"b.ms":{"since":"x","note":"n"},"c.ms":{"since":"x","note":"n"}},"flaky":{"c.ms":{"since":"x","note":"n"}}}\n' >"$w/src/test/known-red.json"
  printf '{"fmt":{"d.ms":{"since":"y","note":"host"}}}\n' >"$d/local.json"
  (cd "$w" && git init -q -b main && $g add -A && $g commit -qm base) >/dev/null || return 1
  run() {
    printf '%s\nSECS=1\nRC=1\nEND\n' "$1" >"$w/out/gate/fmt.log"
    (cd "$w" && HOME="$d/home" USERPROFILE="$d/home" GATE_KNOWN_LOCAL="$d/local.json" GATE_WAIT_MAX=-1 \
      GATE_LEDGER="$d/gate.tsv" GATE_SELECT_LEDGER="$d/select.tsv" bash tools/gate.sh --lanes fmt --reuse 2>&1)
  }
  out=$(run $'LOSSY b.ms: x\nLOSSY c.ms: x'); rc=$?
  [ "$rc" -eq 0 ] || { printf 'FAIL stale known: a run whose only finding is known-now-green exited %s:\n%s\n' "$rc" "$out"; bad=1; }
  [[ "$out" == *"known-now-green: a.ms (src/test/known-red.json)"* && "$out" == *"known-now-green: d.ms ($d/local.json)"* ]] \
    || { printf 'FAIL stale known: the stale entries are not named:\n%s\n' "$out"; bad=1; }
  [[ "$out" != *"known-now-green: c.ms"* ]] || { printf 'FAIL stale known: a flaky id was reported known-now-green\n'; bad=1; }
  [ "$(jq -c '{fmt: (.fmt | keys), flaky: (.flaky | keys)}' "$w/out/gate/known-red.pruned.json" 2>&1)" = '{"fmt":["b.ms","c.ms"],"flaky":["c.ms"]}' ] \
    || { printf 'FAIL stale known: the pruned set is not the tracked set without a.ms: %s\n' "$(cat "$w/out/gate/known-red.pruned.json" 2>&1)"; bad=1; }
  [ "$(known_format <"$w/out/gate/known-red.pruned.json")" = "$(cat "$w/out/gate/known-red.pruned.json")" ] \
    || { printf 'FAIL stale known: the pruned set is not in the --record layout\n'; bad=1; }
  [ "$(jq -c . "$d/local.json")" = '{"fmt":{"d.ms":{"since":"y","note":"host"}}}' ] || { printf 'FAIL stale known: the machine-local file was rewritten\n'; bad=1; }
  [[ "$out" == *"~/metascript/.inbox/compiler/"* ]] || { printf 'FAIL stale known: the machine-local entry does not point at the compiler inbox\n'; bad=1; }
  out=$(run $'LOSSY b.ms: x\nLOSSY e.ms: x'); rc=$?
  [ "$rc" -eq 1 ] && [[ "$out" == *"new: e.ms"* ]] || { printf 'FAIL stale known: a new red beside a known-now-green exited %s\n' "$rc"; bad=1; }
  [ ! -e "$w/out/gate/known-red.pruned.json" ] || { printf 'FAIL stale known: a RED run left a pruned set for the land to commit\n'; bad=1; }
  for f in red.all red new; do : >"$w/out/gate/fmt.$f"; chmod 444 "$w/out/gate/fmt.$f"; done
  out=$(run ''); rc=$?
  [ "$rc" -eq 1 ] || { printf 'FAIL lost write: a lane that exited 1 naming nothing, whose red files could not be written, exited %s:\n%s\n' "$rc" "$out"; bad=1; }
  for f in red.all red new; do chmod 644 "$w/out/gate/fmt.$f"; done
  rm -rf "$d"
  return $bad
)

QUEUE_POLL=2

queue_write() { printf '%s %s %s\n' "$MY_TICKET" "$1" "$(basename "$TOP")" >"$GATES_DIR/.w.$$" && mv -f "$GATES_DIR/.w.$$" "$GATES_DIR/$$"; }

queue_scan() {
  local f p t s n rows="" left ahead_pid ahead_name
  Q_MAX=0 Q_HOLDERS=0 Q_FIRST="" Q_AHEAD=0 Q_BEHIND="" Q_BEHIND_PID=""
  for f in "$GATES_DIR"/.w.* "$GATES_DIR"/.m.*; do
    [ -e "$f" ] || continue
    kill -0 "${f##*.}" 2>/dev/null || rm -rf "$f"
  done
  for f in "$GATES_DIR"/*; do
    [ -e "$f" ] || continue
    p=${f##*/}
    [[ "$p" =~ ^[0-9]+$ ]] || die "gate queue: unexpected file $f"
    kill -0 "$p" 2>/dev/null || { rm -f "$f"; continue; }
    if [ -e "$f" ] && [ ! -s "$f" ]; then Q_HOLDERS=$((Q_HOLDERS + 1)); Q_BEHIND_PID=$p Q_BEHIND="a gate.sh without the queue"; continue; fi
    if ! IFS=' ' read -r t s n <"$f" 2>/dev/null; then [ -e "$f" ] || continue; die "gate queue: unparseable registry file $f"; fi
    [[ "$t" =~ ^[0-9]+$ ]] && { [ "$s" = wait ] || [ "$s" = hold ]; } && [ -n "$n" ] || die "gate queue: unparseable registry file $f"
    [ "$t" -le "$Q_MAX" ] || Q_MAX=$t
    if [ "$s" = hold ]; then Q_HOLDERS=$((Q_HOLDERS + 1)); Q_BEHIND_PID=$p Q_BEHIND=$n; else rows="$rows$t $p $n"$'\n'; fi
  done
  [ -n "$rows" ] || return 0
  rows=$(printf '%s' "$rows" | sort -k1,1n -k2,2n)
  Q_FIRST=$(awk 'NR == 1 { print $2 }' <<<"$rows")
  left=$(awk -v p="$$" '$2 == p { exit } { n++; l = $2 " " $3 } END { print n + 0, l }' <<<"$rows")
  read -r Q_AHEAD ahead_pid ahead_name <<<"$left"
  if [ "$Q_HOLDERS" -eq 0 ] && [ "$Q_AHEAD" -gt 0 ]; then Q_BEHIND_PID=$ahead_pid Q_BEHIND=$ahead_name; fi
  return 0
}

queue_lock() {
  local m tmp="$GATES_DIR/.m.$$" try
  for try in 1 2; do
    rm -rf "$tmp"; mkdir -p "$tmp/$$" || die "gate queue: cannot create $tmp"
    perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' "$tmp" "$GATES_DIR/.lock" 2>/dev/null && return 0
    rm -rf "$tmp"
    for m in "$GATES_DIR/.lock"/*; do
      [ -e "$m" ] || continue
      m=${m##*/}
      [[ "$m" =~ ^[0-9]+$ ]] || die "gate queue: unexpected entry $GATES_DIR/.lock/$m"
      ! kill -0 "$m" 2>/dev/null || return 1
      rmdir "$GATES_DIR/.lock/$m" 2>/dev/null
    done
    rmdir "$GATES_DIR/.lock" 2>/dev/null
  done
  return 1
}

queue_acquire() {
  local t0=$SECONDS shown=-60
  mkdir -p "$GATES_DIR" || die "cannot create $GATES_DIR"
  queue_scan; MY_TICKET=$((Q_MAX + 1))
  queue_write wait || die "gate queue: cannot write $GATES_DIR/$$"
  while :; do
    queue_scan
    if [ "$Q_HOLDERS" -eq 0 ] && [ "$Q_FIRST" = "$$" ] && queue_lock; then queue_write hold || die "gate queue: cannot write $GATES_DIR/$$"; break; fi
    if [ $((SECONDS - t0 - shown)) -ge 60 ]; then
      shown=$((SECONDS - t0))
      say "gate: queued behind ${Q_BEHIND:-another gate} (pid ${Q_BEHIND_PID:-?}), $Q_AHEAD waiting ahead, ${shown}s"
    fi
    sleep "$QUEUE_POLL"
  done
  ADMIT_WAITED=$((${ADMIT_WAITED:-0} + SECONDS - t0))
  [ "$shown" -lt 0 ] || say "gate: left the queue after $((SECONDS - t0))s"
}

queue_release() {
  rm -f "$GATES_DIR/$$"
  rmdir "$GATES_DIR/.lock/$$" 2>/dev/null && rmdir "$GATES_DIR/.lock" 2>/dev/null
  return 0
}

live_gates() {
  queue_scan
  [ "$Q_HOLDERS" -ge 1 ] || Q_HOLDERS=1
  echo "$Q_HOLDERS"
}

share_of_cores() {
  local g w
  g=$(live_gates) || exit $?
  w=$(( $(cores) / g / $1 ))
  [ "$w" -ge 1 ] || w=1
  echo "$w"
}

rsp_norm() { sed -E 's#[/\\]+boot[0-9]+([/\\]+msc)#\1#g' "$1"; }

rsp_diff() {
  local only_a only_b
  only_a=$(comm -23 <(rsp_norm "$1" | sort) <(rsp_norm "$2" | sort) | grep -c .)
  only_b=$(comm -13 <(rsp_norm "$1" | sort) <(rsp_norm "$2" | sort) | grep -c .)
  if [ "$only_b" -gt "$only_a" ]; then only_a=$only_b; fi
  if [ "$only_a" -eq 0 ] && ! cmp -s <(rsp_norm "$1") <(rsp_norm "$2"); then only_a=1; fi
  echo "$only_a"
}

self_host_boot() {
  local cand=$1 ccflag=$2 dir ext="" n gen diffs rc
  dir=$(dirname "$cand")
  case "$cand" in *.exe) ext=.exe ;; esac
  rm -f "$dir/gen3_link.rsp"
  for n in 2 3; do
    gen="$dir/boot$n/msc$ext"
    rm -rf "$dir/boot$n"; mkdir -p "$dir/boot$n"
    env -u NO_COLOR -u FORCE_COLOR "$cand" build src/index.ms --danger $ccflag --output="$gen"; rc=$?
    if [ "$rc" -ne 0 ]; then rm -rf "$dir/boot$n"; say "FAIL self-host: gen$n build failed (exit $rc)"; return 1; fi
    if cmp -s "$cand" "$gen"; then
      say "gate: self-host gen$n = gen$((n - 1)) (byte-identical fixed point)"
      rm -rf "$dir/boot$n"; return 0
    fi
    diffs=""
    [ -f "${cand}_link.rsp" ] && [ -f "${gen}_link.rsp" ] && diffs=$(rsp_diff "${cand}_link.rsp" "${gen}_link.rsp")
    if [ "$diffs" = 0 ]; then
      say "gate: self-host gen$n = gen$((n - 1)) (fixed point)"
      rm -rf "$dir/boot$n"; return 0
    fi
    if [ "$n" -eq 3 ] && [ -z "$diffs" ]; then
      rm -rf "$dir/boot$n"
      say "FAIL self-host: no fixed point after 3 generations (gen2 and gen3 differ, and a generation wrote no link response file)"
      return 1
    fi
    if [ "$n" -eq 3 ]; then
      cp "${gen}_link.rsp" "$dir/gen3_link.rsp"
      rm -rf "$dir/boot$n"
      say "FAIL self-host: no fixed point after 3 generations ($diffs link inputs differ)"
      comm -3 <(rsp_norm "${cand}_link.rsp" | sort) <(rsp_norm "$dir/gen3_link.rsp" | sort) | head -6 | sed 's/^/  /'
      say "  gen2 inputs: ${cand}_link.rsp · gen3 inputs: $dir/gen3_link.rsp"
      return 1
    fi
    say "gate: self-host gen$n differs from gen$((n - 1))${diffs:+ in $diffs link inputs}, building gen$((n + 1))"
    rm -f "$cand" "${cand}_link.rsp" "${cand%.exe}.pdb"
    mv "$gen" "$cand" && { [ ! -f "${gen}_link.rsp" ] || mv "${gen}_link.rsp" "${cand}_link.rsp"; } || { say "FAIL self-host: cannot promote gen$n"; return 1; }
    [ ! -e "${gen%.exe}.pdb" ] || mv "${gen%.exe}.pdb" "${cand%.exe}.pdb"
    rm -rf "$dir/boot$n"
  done
}

# The test binaries build as release (-O2 without LTO) in every gate but the release ladder, which keeps debug (-O0 with UB
# checks): measured on rtx 2026-11-30, a tier compiled in 28 s and ran in 1 s against 25 s and 19 s in debug after a one-line
# compiler edit, LTO added 9 s of link, and danger gained nothing; a Raiser tier ran 10.7x faster on d87.
test_mode() { if [ "${release:-0}" -eq 1 ]; then echo debug; else echo release; fi; }
test_flags() { [ "$(test_mode)" = debug ] || printf '%s\n' --release --lto=off; }
test_one() {
  local bin=$1 f=$2 part=$3; shift 3
  printf 'gate: test job=%s %s\n' "${part##*/}" "$*" >"$part"
  env -u NO_COLOR -u FORCE_COLOR MSC="$bin" "$bin" test --time $(test_flags) "$f" "$@" >>"$part" 2>&1
  local rc=$?
  case $rc in 137|143) echo "(exit $rc)" >>"$part" ;; esac
  echo $rc >"$part.rc"
}

# A test process (`msc test src/index.ms`, the suite, or a tier `msc test <index> --tests-in-dir`) holds GBs at its peak
# whatever the lane count: one gate's tests phase started every tier at once and reached 42-56 GB, and two such phases on oci-u
# (94 GB) made earlyoom kill gates' test processes (10:48Z, 16:21Z, 17:08Z 2026-10-30). So one starts only while the RAM
# available keeps it above a tenth of the host's RAM (earlyoom's kill line, doubled) after every test process running on
# this host, from any gate, has grown to its own peak: a ticket holds each running test's measured peak, and what the test
# processes hold now is already out of the RAM available. Charged per gate at a fixed 3.5 GB, while the handoff tier peaked
# at 6.7 GB and the suite started unchecked, 8 of 123 rtx gates were killed on 2026-11-29 with 6-9 gates in flight (gate
# anon 78.9 of 89 GB); charging only the tests started in the last minute still let earlyoom kill 14 test processes of
# 3.3-6.4 GB on 2026-11-30, because a tier grows through its whole run. A test waits only while another test on the host
# is running, so one too big for the host still runs, alone.
# A tier or the suite killed by a signal earlyoom sends runs again once.
TEST_JOB_KB=$((3500 * 1024))
TEST_RAM=${GATE_TEST_RAM:-$HOME/.metascript/gate-test-ram}
MEMINFO=/proc/meminfo
# macOS has no /proc/meminfo, so a Mac gate admitted every test job at once whatever its RAM; there the two lines the
# check reads come from hw.memsize and vm_stat's free, inactive and speculative pages, written fresh before each read
DARWIN_MEMINFO=${TMPDIR:-/tmp}/gate-meminfo.$$
[ "$(uname -s)" != Darwin ] || MEMINFO=$DARWIN_MEMINFO
darwin_meminfo() {
  [ "$MEMINFO" = "$DARWIN_MEMINFO" ] || return 0
  vm_stat | awk -v t="$(sysctl -n hw.memsize)" '/page size of/ { p = $8 } /^Pages free/ { f = $3 } /^Pages inactive/ { i = $3 } /^Pages speculative/ { s = $3 }
    END { printf "MemTotal: %d kB\nMemAvailable: %d kB\n", t / 1024, (f + i + s) * p / 1024 }' >"$MEMINFO"
}
test_peak_kb() {
  local k
  k=$(cat "$TEST_RAM/peak.$1" 2>/dev/null) || k=$(cat "$TEST_RAM"/peak.* 2>/dev/null | sort -n | tail -1)
  echo "${k:-$TEST_JOB_KB}"
}
# record_test_peak <node> <graph output>: the largest MaxRSS the build summary printed, rounded up past its whole unit
record_test_peak() {
  local kb
  kb=$(printf '%s\n' "$2" | grep -oE 'MaxRSS:[0-9]+[GMKB]' | awk -F: '{
    n = substr($2, 1, length($2) - 1); u = substr($2, length($2))
    b = (n + 1) * (u == "G" ? 1e9 : u == "M" ? 1e6 : u == "K" ? 1e3 : 1)
    if (b > m) m = b } END { if (m) printf "%d", m / 1024 }')
  [ -n "$kb" ] || return 0
  mkdir -p "$TEST_RAM" && printf '%s\n' "$kb" >"$TEST_RAM/peak.$1.$$" && mv "$TEST_RAM/peak.$1.$$" "$TEST_RAM/peak.$1"
}
# a ticket is "<KB> <gate pid>" in run.*; one whose gate is gone counts for nothing and goes
live_test_tickets() {
  local t kb pid windows=0
  case "$OSTYPE" in cygwin*|msys*|mingw*) windows=1 ;; esac
  for t in "$TEST_RAM"/run.*; do
    [ -f "$t" ] || continue
    read -r kb pid <"$t" 2>/dev/null
    if kill -0 "$pid" 2>/dev/null || { [ "$windows" -eq 1 ] && [[ $pid =~ ^[1-9][0-9]*$ ]] &&
      MSYS2_ARG_CONV_EXCL='*' tasklist.exe /FI "PID eq $pid" /NH /FO CSV 2>/dev/null | grep -Fq ",\"$pid\","; }; then
      echo "$t $kb"
    else
      rm -f "$t"
    fi
  done
}
# KB the test processes on this host hold now: a test compiling (`msc test --time`, so --time comes right after test in every
# test command of the gate) or running (`_test_*`)
test_rss_kb() {
  local procs
  procs=$(grep -lsaE 'test.--time|/_test_' /proc/[0-9]*/cmdline 2>/dev/null | sed 's#/cmdline$#/status#')
  [ -n "$procs" ] || { echo 0; return; }
  # shellcheck disable=SC2086
  cat $procs 2>/dev/null | awk '/^VmRSS:/ { s += $2 } END { print s + 0 }'
}
test_ram_room() {
  darwin_meminfo
  [ -r "$MEMINFO" ] || return 0
  local owed
  owed=$(live_test_tickets | awk -v held="$(test_rss_kb)" '{ s += $2 } END { o = s - held; print (o > 0 ? o : 0) }')
  awk -v j="$(test_peak_kb "$1")" -v o="$owed" '/^MemTotal/ { t = $2 } /^MemFree/ { f = $2 } /^MemAvailable/ { a = $2 } END { if (a == "") a = f; exit !(a - j - o >= t / 10) }' "$MEMINFO"
}
# A solana test node's process tree: the gate's largest anon under the solana lane over its 19 native nodes at once
# (47.7 GB, rtx, 135 gates to 2026-12-10); a node's MaxRSS is its largest process alone, 1 GB.
SOLANA_NODE_KB=2633000
# solana nodes at once that the RAM holds by test_ram_room's rule, at least one; nothing where no meminfo is read
solana_jobs() {
  darwin_meminfo
  [ -r "$MEMINFO" ] || return 0
  local owed
  owed=$(live_test_tickets | awk -v held="$(test_rss_kb)" '{ s += $2 } END { o = s - held; print (o > 0 ? o : 0) }')
  awk -v j="$SOLANA_NODE_KB" -v o="$owed" '/^MemTotal/ { t = $2 } /^MemAvailable/ { a = $2 } END { n = int((a - o - t / 10) / j); print (n > 1 ? n : 1) }' "$MEMINFO"
}
# test_ticket <node>: waits for the RAM to hold the node, then prints the ticket that counts it until the caller removes it
test_ticket() {
  local p
  until test_ram_room "$1"; do [ -n "$(live_test_tickets)" ] || break; sleep 2; done
  mkdir -p "$TEST_RAM" && p=$(mktemp "$TEST_RAM/run.XXXXXX") && printf '%s %s\n' "$(test_peak_kb "$1")" "$$" >"$p" && echo "$p"
}
# ticketed_test <node> <command...>
ticketed_test() {
  local ticket rc
  ticket=$(test_ticket "$1"); shift
  "$@"; rc=$?
  rm -f "$ticket"
  return $rc
}

test_ram_self_test() (
  local d got bad=0
  d=$(mktemp -d) || return 1
  trap 'rm -rf "$d"' EXIT
  TEST_RAM=$d/ram MEMINFO=$d/meminfo
  printf 'MemTotal: %d kB\nMemAvailable: %d kB\n' $((90 * 1048576)) $((20 * 1048576)) >"$MEMINFO"
  record_test_peak tests.handoff $'+- lane tests.handoff success 9m MaxRSS:6G\n+- msc reused 1s MaxRSS:150M'
  [ "$(cat "$TEST_RAM/peak.tests.handoff")" = $((7000000000 / 1024)) ] || { printf 'FAIL test ram: a 6G peak is kept as %s KB\n' "$(cat "$TEST_RAM/peak.tests.handoff")"; bad=1; }
  record_test_peak tests.c0 'failure'
  [ ! -e "$TEST_RAM/peak.tests.c0" ] || { printf 'FAIL test ram: a run with no MaxRSS recorded a peak\n'; bad=1; }
  [ "$(test_peak_kb tests.c0)" = $((7000000000 / 1024)) ] || { printf 'FAIL test ram: an unmeasured node is not charged the largest peak\n'; bad=1; }
  test_ram_room tests.handoff || { printf 'FAIL test ram: 20 GB available does not hold a 7 GB test over a 9 GB line\n'; bad=1; }
  test_rss_kb() { echo "$held"; }
  local held=0
  printf '%s %s\n' $((7 * 1048576)) $$ >"$TEST_RAM/run.live"
  ! test_ram_room tests.handoff || { printf 'FAIL test ram: a running test that has not reached its peak is not counted\n'; bad=1; }
  held=$((6 * 1048576))
  test_ram_room tests.handoff || { printf 'FAIL test ram: what a running test already holds is counted twice\n'; bad=1; }
  printf '%s %s\n' $((7 * 1048576)) 999999999 >"$TEST_RAM/run.dead"
  test_ram_room tests.handoff && [ ! -e "$TEST_RAM/run.dead" ] || { printf 'FAIL test ram: a ticket of a gone gate is counted or kept\n'; bad=1; }
  rm -f "$TEST_RAM"/run.*
  held=0
  [ "$(solana_jobs)" = $(((20 - 9) * 1048576 / SOLANA_NODE_KB)) ] || { printf 'FAIL solana jobs: 20 GB available over a 9 GB line gave %s nodes at once\n' "$(solana_jobs)"; bad=1; }
  printf '%s %s\n' $((7 * 1048576)) $$ >"$TEST_RAM/run.live"
  [ "$(solana_jobs)" = $(((20 - 9 - 7) * 1048576 / SOLANA_NODE_KB)) ] || { printf 'FAIL solana jobs: a test that has not reached its peak is not counted, got %s\n' "$(solana_jobs)"; bad=1; }
  rm -f "$TEST_RAM"/run.*
  printf 'MemTotal: %d kB\nMemFree: %d kB\nSwapTotal: 0 kB\n' $((90 * 1048576)) $((20 * 1048576)) >"$MEMINFO"
  test_ram_room tests.handoff || { printf 'FAIL test ram: a Windows meminfo, whose MemFree is what MemAvailable says elsewhere, holds no 7 GB test in 20 GB free\n'; bad=1; }
  printf 'MemTotal: %d kB\nMemAvailable: %d kB\n' $((90 * 1048576)) $((1 * 1048576)) >"$MEMINFO"
  [ "$(solana_jobs)" = 1 ] || { printf 'FAIL solana jobs: a host short of RAM runs %s nodes at once, not one\n' "$(solana_jobs)"; bad=1; }
  [ -z "$(MEMINFO=$d/none solana_jobs)" ] || { printf 'FAIL solana jobs: a host with no meminfo got a job count\n'; bad=1; }
  got=$(test_ticket tests.handoff) && [ -f "$got" ] || { printf 'FAIL test ram: a test waits with no other test on the host\n'; bad=1; }
  rm -f "$got"
  ticketed_test tests.handoff true
  [ -z "$(ls "$TEST_RAM"/run.* 2>/dev/null)" ] || { printf 'FAIL test ram: a finished test left its ticket\n'; bad=1; }
  if [ "$(uname -s)" = Darwin ]; then
    MEMINFO=$DARWIN_MEMINFO; darwin_meminfo
    grep -qE '^MemAvailable: [1-9][0-9]* kB$' "$MEMINFO" && grep -qE '^MemTotal: [1-9][0-9]* kB$' "$MEMINFO" \
      || { printf 'FAIL test ram: macOS gives the RAM check no MemTotal and MemAvailable from vm_stat\n'; bad=1; }
    rm -f "$DARWIN_MEMINFO"
  fi
  return $bad
)

test_one_self_test() (
  local d f="src/test/lang/entry with space.ms" part code got want bad=0
  d=$(mktemp -d) || return 1
  trap 'rm -rf "$d"' EXIT
  cat >"$d/compiler" <<'FAKE'
#!/bin/bash
printf '%s\n' "$@" >"$GATE_TEST_ARGS"
[ -z "${NO_COLOR+x}${FORCE_COLOR+x}" ] || exit 9
[ "$MSC" = "$0" ] || exit 8
case " $* " in *" --time "*) printf 'compiled in 1.0ms\n' ;; esac
if [ "$GATE_TEST_RC" != 0 ]; then
  printf ' FAIL  %s\n\n  × preserved failure\n' "$GATE_TEST_ENTRY"
fi
exit "$GATE_TEST_RC"
FAKE
  chmod +x "$d/compiler"
  export GATE_TEST_ARGS="$d/args" GATE_TEST_ENTRY="$f" GATE_TEST_RC
  part="$d/result"
  for code in 0 7; do
    GATE_TEST_RC=$code
    NO_COLOR=1 FORCE_COLOR=1 test_one "$d/compiler" "$f" "$part" --tests-in-dir --tests-shard=1/3
    got=$(paste -sd'|' "$d/args")
    want="test|--time|--release|--lto=off|$f|--tests-in-dir|--tests-shard=1/3"
    [ "$got" = "$want" ] || { printf 'FAIL test timing: argv %s\n' "$got"; bad=1; }
    [ "$(head -1 "$part")" = "gate: test job=result --tests-in-dir --tests-shard=1/3" ] \
      && grep -q '^compiled in ' "$part" \
      || { printf 'FAIL test timing: missing job identity or compiled timing\n'; bad=1; }
    [ "$(<"$part.rc")" = "$code" ] || { printf 'FAIL test timing: exit %s was lost\n' "$code"; bad=1; }
    got=$(reds_of tests "$part" "$code")
    want=""; [ "$code" = 0 ] || want="$f > preserved failure"
    [ "$got" = "$want" ] || { printf 'FAIL test timing: failure extraction %s\n' "$got"; bad=1; }
    if [ "$code" = 0 ]; then
      printf 'NORESULT %s\n  compiler cause\n' "$f" >>"$part"
      got=$(grep -F -A1 -- "$f" "$part")
      want=$(printf 'NORESULT %s\n  compiler cause' "$f")
      [ "$got" = "$want" ] || { printf 'FAIL test timing: job identity hid the NORESULT cause\n'; bad=1; }
    fi
  done
  return $bad
)

# A new red counts against the slice only when its diff causes it: the proof LANDING.md asked owners to run by hand (the
# same test red on a candidate of main) the gate now runs itself. Each new red a rerun can judge runs TRIAGE_RUNS times on
# this candidate and on main's, both at once; red on main even once, or red here fewer than twice, is not the slice's.
# On 2026-10-29..30, 66 of 93 reds were not the slice's and each one cost its owner a re-proof and a new gate; a flake now
# lands on a slice at most ~7% of the time, while a red the diff causes every time stays the slice's.
TRIAGE_RUNS=3 TRIAGE_LIMIT=${GATE_TRIAGE_LIMIT:-1200}
TRIAGE_LANES=" corpus san tsan guard hcr lsp tests suite wasmmix "

triage_subject() {
  case "$1" in
    tests|suite) printf '%s\n' "${2%% > *}" ;;
    *) printf '%s\n' "${2% \[*\]}" ;;
  esac
}

# names a rerun can judge: a named test whose own file the diff leaves alone, since a test the slice edits has no main twin
triage_eligible() {
  local lane=$1 name subj
  while IFS= read -r name; do
    case "$name" in *"no result"|*"no named failure"*|"timed out"|setup:*|"self-host: "*|"wasmmix setup: "*) continue ;; esac
    [ "$lane" != wasmmix ] || case "$name" in *.ms) continue ;; esac
    subj=$(triage_subject "$lane" "$name")
    [ -n "$subj" ] || continue
    printf '%s\n' "$paths" | grep -F -- "$subj" >/dev/null && continue
    printf '%s\n' "$name"
  done
}

# lane names main slice main-finished slice-finished: a red is main's when one finished rerun of main shows it, and not the
# slice's when fewer than two finished reruns of the slice show it
triage_judge() {
  local name s m sl fm fs
  while IFS= read -r name; do
    s=$(triage_subject "$1" "$name")
    m=$(grep -cxF -- "$name" "$3"); sl=$(grep -cxF -- "$name" "$4")
    fm=$(grep -cxF -- "$s" "$5"); fs=$(grep -cxF -- "$s" "$6")
    if [ "$m" -gt 0 ]; then printf '%s\tred on main %s/%s\n' "$name" "$m" "$fm"
    elif [ "$sl" -lt 2 ]; then printf '%s\tred %s/%s on this candidate, 0/%s on main\n' "$name" "$sl" "$fs" "$fm"
    fi
  done <"$2"
}

copy_vendor() {
  mkdir -p "$2" && (cd "$1" && tar cf - --exclude=.git .) | (cd "$2" && tar xf -)
}

# triage_cached <names> <cache>: the names an earlier gate of this main saw red on main's candidate are not the slice's; prints
# them as triage_judge does and leaves the others in <names>, because rerunning a red that stands on main in every gate cost
# 273 of 542 gates a main build and reruns, about 23 h a week (2026-11-26..12-10)
triage_cached() {
  [ -s "$2" ] || return 0
  grep -xF -f "$2" "$1" | sed 's/$/\tred on main (an earlier gate of this main)/'
  grep -vxF -f "$2" "$1" >"$1.next"; mv "$1.next" "$1"
}

# the file of names red on main's candidate at the merge base's tree, beside that tree's candidate
triage_cache() {
  local mb
  mb=$(git merge-base "$base" HEAD 2>/dev/null) || return 1
  printf '%s/%s.red.%s\n' "${GATE_MAIN_DIR:-${HOME:-$USERPROFILE}/.metascript/gate-main}" "$(git rev-parse "$mb^{tree}")" "$1"
}

# root of a candidate built from the merge base, shared by the gates on this host by tree; the caller removes <root>.lock
triage_main() {
  local mb tree d lock old
  mb=$(git merge-base "$base" HEAD) && tree=$(git rev-parse "$mb^{tree}") || return 1
  d="${GATE_MAIN_DIR:-${HOME:-$USERPROFILE}/.metascript/gate-main}/$tree" lock="$d.lock"
  mkdir -p "${d%/*}" || return 1
  until mkdir "$lock" 2>/dev/null; do
    kill -0 "$(cat "$lock/pid" 2>/dev/null)" 2>/dev/null || rm -rf "$lock"
    sleep 5
  done
  echo $$ >"$lock/pid"
  if [ ! -x "$d/out/gate/msc" ]; then
    rm -rf "$d"; git worktree prune
    { git worktree add -q -f --detach "$d" "$mb" && copy_vendor "$TOP/vendor" "$d/vendor" && cp -p "$BUILDER" "$d/msc" \
      && (cd "$d" && ./msc build src/index.ms --danger $CC_FLAG --output=out/gate/msc); } >&2 || { rm -rf "$lock"; return 1; }
    ls -dt "${d%/*}"/*/ | grep -v '\.lock/$' | tail -n +4 | while read -r old; do [ -d "${old%/}.lock" ] || rm -rf "${old%/}" "${old%/}".red.*; done
  fi
  printf '%s\n' "$d"
}

# lane tree compiler builder names runs out: every run's failing names appended to out; fails when a run names nothing it
# could judge (a harness that did not run is no evidence either way)
reruns_through_graph() {
  local lane=$1 tree=$2 csv=$5 out
  local -a more=()
  [ "$lane" != lsp ] || csv=lsp
  [ "$lane" != corpus ] || more=("-DcorpusRaiser=$raiser_on")
  rm -f "$tree/out/reruns/$lane".*.log
  out=$(cd "$tree" && env -u NO_COLOR -u FORCE_COLOR "$4" build --colors=off "-Drerun=$lane=$csv" "-DrerunCount=$6" "-Dsubject=$3" \
    "-DlaneLimit=$((TRIAGE_LIMIT / $6))" "-DlaneRun=$GRAPH_RUN" "-DtestMode=$(test_mode)" ${more[@]+"${more[@]}"} reruns 2>&1) \
    || { printf '%s\n' "$out" | tail -40; printf 'triage: the build of the reruns of %s in %s failed\n' "$lane" "$tree"; return 1; }
}

triage_side() (
  local lane=$1 tree=$2 cmp=$3 bld=$4 runs=$6 out=$7 csv i log rc f graph=0 list="$7.tsanlist"
  csv=$(while IFS= read -r f; do triage_subject "$lane" "$f"; done <"$5" | sort -u | paste -sd, -)
  : >"$out"; : >"$out.finished"; : >"$out.timedout"
  if through_graph "$lane"; then
    graph=1
    if [ "$lane" = tsan ] && [ "$tree" != "$TOP" ]; then
      "$BUILDER" run "$TOP/tools/build/baseReruns.ms" "$tree" "$bld" "$cmp" "tsan=$csv" "$runs" "$((TRIAGE_LIMIT / runs))" || return 1
    else
      reruns_through_graph "$lane" "$tree" "$cmp" "$bld" "$csv" "$runs" || return 1
    fi
  elif [ "$lane" = tsan ]; then
    if [ "$tree" != "$TOP" ]; then
      list="$tree/out/corpus/threaded.txt"
      if [ -e "$list" ]; then
        cp -p "$list" "$out.threaded" || return 1
        trap 'mv -f "$out.threaded" "$list" || exit 1' EXIT
      else
        trap 'rm -f "$list" || exit 1' EXIT
      fi
    fi
    (cd "$tree" && env -u FORCE_COLOR NO_COLOR=1 MSCORPUS_SAN=1 MSCORPUS_ONLY="$csv" MSCORPUS_CELL_TIMEOUT_MS=120000 \
      MSC="$cmp" "$bld" run src/test/corpus/run.ms "$list") >"$out.san.log" 2>&1 || { printf 'triage: SAN prerequisite failed (%s.san.log)\n' "$out"; return 1; }
  fi
  for ((i = 1; i <= runs; i++)); do
    log="$out.$i"
    if [ "$graph" -eq 1 ]; then graph_lane_log "$tree/out/reruns" "$lane.$i" >"$log" 2>&1; rc=$?; else
    (
      cd "$tree" || exit 2
      case "$lane" in
        corpus|san|tsan)
          # a san rerun writes out/corpus/threaded.txt keyed to its narrowed selection, and the tsan lane after it refused
          # the slice's list (await-wake-regression, q1104115816-rtx, 2026-11-04), so the san lane's list is put back
          [ "$lane" != san ] || [ ! -f out/corpus/threaded.txt ] || cp -p out/corpus/threaded.txt "$out.threaded"
          if [ "$lane" = tsan ]; then
            env -u FORCE_COLOR NO_COLOR=1 MSCORPUS_TSAN=1 MSCORPUS_ONLY="$csv" MSCORPUS_CELL_TIMEOUT_MS=120000 \
              MSC="$cmp" "$bld" run src/test/corpus/run.ms "$list"; r=$?
          else
            env -u FORCE_COLOR NO_COLOR=1 MSCORPUS_ONLY="$csv" MSCORPUS_CELL_TIMEOUT_MS=120000 \
              $([ "$lane" = san ] && echo MSCORPUS_SAN=1) \
              $([ "$lane" = corpus ] && [ "$raiser_on" -eq 1 ] && echo MSCORPUS_RAISER=1) \
              MSC="$cmp" "$bld" run src/test/corpus/run.ms; r=$?
          fi
          [ "$lane" != san ] || [ ! -f "$out.threaded" ] || mv -f "$out.threaded" out/corpus/threaded.txt
          exit $r ;;
        guard) env -u FORCE_COLOR NO_COLOR=1 GUARD_ONLY="$csv" MSC="$cmp" "$cmp" run --target=raiser src/test/guard/run.ms ;;
        hcr) r=0; for f in ${csv//,/ }; do env -u FORCE_COLOR NO_COLOR=1 HCR_ONLY="$f" MSC="$cmp" "$cmp" run --target=raiser src/test/hcr/run.ms || r=1; done; exit $r ;;
        lsp) env -u FORCE_COLOR NO_COLOR=1 MSC="$cmp" "$cmp" run --target=raiser src/test/lsp/run.ms ;;
        tests|suite)
          [ "$lane" = tests ] || cmp=$bld
          r=0; for f in ${csv//,/ }; do env -u NO_COLOR -u FORCE_COLOR MSC="$cmp" "$cmp" test --time $(test_flags) "$f" --tests-in-dir || r=1; done; exit $r ;;
      esac
    ) >"$log" 2>&1; rc=$?
    fi
    if grep -q '^TIMEOUT after ' "$log"; then
      printf 'triage: run %s in %s timed out after %s\n' "$i" "$tree" "$(sed -n 's/^TIMEOUT after \([0-9]*s\).*/\1/p' "$log" | head -1)" | tee -a "$out.timedout"
      continue
    fi
    (TOP=$tree; reds_of "$lane" "$log" "$rc") >"$log.reds"
    if [ "$rc" -ne 0 ] && [ ! -s "$log.reds" ]; then printf 'triage: run %s in %s: exit %s with no named failure\n' "$i" "$tree" "$rc"; return 1; fi
    for f in ${csv//,/ }; do
      if grep -F -- "$f" "$log" >/dev/null; then echo "$f" >>"$out.finished"; else printf 'triage: run %s in %s never ran %s\n' "$i" "$tree" "$f"; fi
    done
    cat "$log.reds" >>"$out"
  done
)

# lane names main-finished slice-finished: the names whose subject ran in fewer than two finished reruns on a side, which
# stay the slice's: a name absent from both sides' reds would otherwise be judged "red 0/N on this candidate" and leave the
# slice while it never ran at all (q1127214452-rtx), and a run that timed out is no evidence (q1213231934-mac)
triage_short() {
  local name s
  while IFS= read -r name; do
    s=$(triage_subject "$1" "$name")
    [ "$(grep -cxF -- "$s" "$3")" -ge 2 ] && [ "$(grep -cxF -- "$s" "$4")" -ge 2 ] || printf '%s\n' "$name"
  done <"$2"
}

# lane: moves the new reds that are not the slice's from $OUT/<lane>.new to $OUT/<lane>.notyours
triage_lane() {
  local lane=$1 n d slice main limit=$TRIAGE_LIMIT cache
  : >"$OUT/$lane.notyours"; rm -f "$OUT/$lane.judged" "$OUT/$lane.unjudged" "$OUT/$lane.notyours.cached" "$OUT/$lane.tri.main" "$OUT/$lane.tri.slice"
  [ "$record" -eq 0 ] && [ "$release" -eq 0 ] && [ "${GATE_TRIAGE:-1}" != 0 ] || return 0
  case "$TRIAGE_LANES" in *" $lane "*) ;; *) return 0 ;; esac
  triage_eligible "$lane" <"$OUT/$lane.new" >"$OUT/$lane.triage"
  n=$(grep -c . "$OUT/$lane.triage" | tr -d ' ')
  [ "$n" -gt 0 ] || return 0
  cache=$(triage_cache "$lane") && triage_cached "$OUT/$lane.triage" "$cache" >"$OUT/$lane.notyours.cached"
  if [ -s "$OUT/$lane.notyours.cached" ]; then
    say "  triage: $(grep -c . "$OUT/$lane.notyours.cached" | tr -d ' ') red(s) an earlier gate saw on this main stay off this slice without a rerun"
    cat "$OUT/$lane.notyours.cached" >"$OUT/$lane.notyours"
    if ! grep -q . "$OUT/$lane.triage"; then
      : >"$OUT/$lane.judged"
      cut -f1 "$OUT/$lane.notyours" | grep -vxF -f - "$OUT/$lane.new" >"$OUT/$lane.new.next"
      mv "$OUT/$lane.new.next" "$OUT/$lane.new"
      return 0
    fi
  fi
  ! through_graph "$lane" || limit=$((TRIAGE_LIMIT + 300))
  d=$(triage_main 2>>"$OUT/$lane.triage.log") || { say "  triage: no candidate of main could be built here ($OUT/$lane.triage.log), so the new reds stay the slice's"; return 0; }
  LANE_LIMIT=$limit bounded triage_side "$lane" "$TOP" "$CAND" "$BUILDER" "$OUT/$lane.triage" "$TRIAGE_RUNS" "$OUT/$lane.tri.slice" >>"$OUT/$lane.triage.log" 2>&1 &
  slice=$!
  LANE_LIMIT=$limit bounded triage_side "$lane" "$d" "$d/out/gate/msc" "$d/msc" "$OUT/$lane.triage" "$TRIAGE_RUNS" "$OUT/$lane.tri.main" >>"$OUT/$lane.triage.log" 2>&1 &
  main=$!
  wait "$slice"; slice=$?; wait "$main"; main=$?
  rm -rf "$d/out/corpus" "$d/out/hcr" "$d.lock"
  if [ "$slice" -ne 0 ] || [ "$main" -ne 0 ]; then say "  triage: a rerun could not judge ($OUT/$lane.triage.log), so the new reds stay the slice's"; return 0; fi
  cat "$OUT/$lane.tri.slice.timedout" "$OUT/$lane.tri.main.timedout" | while IFS= read -r n; do say "  $n"; done
  triage_short "$lane" "$OUT/$lane.triage" "$OUT/$lane.tri.main.finished" "$OUT/$lane.tri.slice.finished" >"$OUT/$lane.unjudged"
  if [ -s "$OUT/$lane.unjudged" ]; then
    say "  triage: $(while IFS= read -r n; do triage_subject "$lane" "$n"; done <"$OUT/$lane.unjudged" | sort -u | paste -sd' ' -) finished fewer than two reruns on a side, so $(grep -c . "$OUT/$lane.unjudged" | tr -d ' ') red(s) of it stay the slice's"
    grep -vxF -f "$OUT/$lane.unjudged" "$OUT/$lane.triage" >"$OUT/$lane.triage.next"; mv "$OUT/$lane.triage.next" "$OUT/$lane.triage"
  fi
  [ -z "$cache" ] || [ ! -f "$OUT/$lane.tri.main" ] || sort -u "$OUT/$lane.tri.main" >>"$cache"
  triage_judge "$lane" "$OUT/$lane.triage" "$OUT/$lane.tri.main" "$OUT/$lane.tri.slice" "$OUT/$lane.tri.main.finished" "$OUT/$lane.tri.slice.finished" >>"$OUT/$lane.notyours"
  : >"$OUT/$lane.judged"
  cut -f1 "$OUT/$lane.notyours" | grep -vxF -f - "$OUT/$lane.new" >"$OUT/$lane.new.next"
  mv "$OUT/$lane.new.next" "$OUT/$lane.new"
}

triage_self_test() (
  local d bad=0 got GATE_GRAPH_LANES=""
  d=$(mktemp -d) || return 1
  trap 'rm -rf "$d"' EXIT
  [ "$(triage_subject corpus 'httpServeBinaryBody [danger]')" = httpServeBinaryBody ] || { echo "FAIL triage: corpus subject"; bad=1; }
  printf '%s\n' 'standing [c]' 'fresh [c]' >"$d/cachedNames"; printf '%s\n' 'standing [c]' 'other [js]' >"$d/cache"
  got="$(triage_cached "$d/cachedNames" "$d/cache" | cut -f1)|$(paste -sd, "$d/cachedNames")|$(triage_cached "$d/cachedNames" "$d/none"; paste -sd, "$d/cachedNames")"
  [ "$got" = 'standing [c]|fresh [c]|fresh [c]' ] || { echo "FAIL triage: a red cached for this main is judged without a rerun and the others are rerun: $got"; bad=1; }
  [ "$(triage_subject tests 'src/test/c/json.ms > parses numbers')" = src/test/c/json.ms ] || { echo "FAIL triage: tests subject"; bad=1; }
  paths=$'src/test/corpus/programs/editedProgram.ms\nsrc/checker/checkPass.ms'
  got=$(printf '%s\n' 'editedProgram [c]' 'httpServeBinaryBody [c]' 'src/test/c/index.ms > no result' 'guard shard 1/4: exit 1 with no named failure' 'timed out' \
    | triage_eligible corpus | paste -sd'|' -)
  [ "$got" = 'httpServeBinaryBody [c]' ] || { echo "FAIL triage: eligible kept '$got'"; bad=1; }
  printf '%s\n' 'onMain [c]' 'once [c]' 'twice [c]' 'never [c]' >"$d/names"
  printf '%s\n' 'onMain [c]' >"$d/main"
  printf '%s\n' 'once [c]' 'twice [c]' 'twice [c]' 'onMain [c]' >"$d/slice"
  printf '%s\n' onMain once twice never onMain once twice never >"$d/finished"
  got=$(triage_judge corpus "$d/names" "$d/main" "$d/slice" "$d/finished" "$d/finished" | paste -sd'|' -)
  [ "$got" = $'onMain [c]\tred on main 1/2|once [c]\tred 1/2 on this candidate, 0/2 on main|never [c]\tred 0/2 on this candidate, 0/2 on main' ] \
    || { echo "FAIL triage: judged not the slice's '$got', want onMain, once, never, each over its two finished runs"; bad=1; }
  printf '%s\n' onMain once onMain once >"$d/once"
  got=$(triage_short corpus "$d/names" "$d/finished" "$d/once" | paste -sd'|' -)
  [ "$got" = 'twice [c]|never [c]' ] || { echo "FAIL triage: a name that finished fewer than two reruns on a side stays unjudged: '$got'"; bad=1; }
  mkdir -p "$d/tree/out/corpus"; echo 'only=' >"$d/tree/out/corpus/threaded.txt"; printf '%s\n' 'p1 [c]' >"$d/new"
  printf '#!/bin/bash\necho "only=$MSCORPUS_ONLY" >out/corpus/threaded.txt\necho "  ✗ FAIL p1 [c] exit 1"\nexit 1\n' >"$d/bld"; chmod +x "$d/bld"
  triage_side san "$d/tree" "$d/bld" "$d/bld" "$d/new" 1 "$d/tri" >/dev/null
  [ "$(cat "$d/tree/out/corpus/threaded.txt")" = 'only=' ] || { echo "FAIL triage: a san rerun left threaded.txt as '$(cat "$d/tree/out/corpus/threaded.txt")', want the lane's 'only='"; bad=1; }
  local TOP="$d/slice-tree" side
  mkdir -p "$TOP/out/corpus" "$d/base/out/corpus" || return 1
  printf '%s\n' 'p1 [tsan]' >"$d/tsanNew"
  printf '%s\n' '#!/bin/bash' 'file=${3:-out/corpus/threaded.txt}; [ ! -f legacy ] || file=out/corpus/threaded.txt' 'if [ "$MSCORPUS_SAN" = 1 ]; then echo prep >>calls; echo "$MSC:$MSCORPUS_ONLY" >"$file"; test ! -e fail; exit; fi' 'echo trial >>calls; [ "$(cat "$file")" = "$MSC:p1" ] || exit 8; echo "  ✗ FAIL p1 [tsan] exit 66"; exit 1' >"$d/tsanRunner"
  chmod +x "$d/tsanRunner"; touch "$d/base/legacy"
  for side in "$TOP" "$d/base"; do
    printf '%s\n' ordinary >"$side/out/corpus/threaded.txt"
    triage_side tsan "$side" "$side/candidate" "$d/tsanRunner" "$d/tsanNew" 2 "$side/judged" || bad=1
    [ "$(paste -sd, "$side/calls")|$(wc -l <"$side/judged" | tr -d ' ')|$(cat "$side/out/corpus/threaded.txt")" = 'prep,trial,trial|2|ordinary' ] || { echo 'FAIL triage: TSan trials did not use their own list'; bad=1; }
    rm "$side/out/corpus/threaded.txt" "$side/calls"; touch "$side/fail"
    if triage_side tsan "$side" "$side/candidate" "$d/tsanRunner" "$d/tsanNew" 2 "$side/failed"; then bad=1; fi
    [ "$(cat "$side/calls")" = prep ] && [ ! -s "$side/failed" ] && [ ! -e "$side/out/corpus/threaded.txt" ] || { echo 'FAIL triage: a failed prerequisite leaked its list or ran a trial'; bad=1; }
  done
  printf '%s\n' hcrFirst hcrSecond >"$d/hcrNew"
  printf '#!/bin/bash\ncase ",$HCR_ONLY," in *,hcrFirst,*) echo "FAIL hcrFirst: stops the runner"; exit 1 ;; esac\necho "ok   hcrSecond"\n' >"$d/hcr"; chmod +x "$d/hcr"
  printf '#!/bin/bash\nmkdir -p out/reruns\nprintf "%%s\\n" "$*" >out/reruns/argv\nprintf "  ✗ FAIL p1 [c] exit 1\\n\\nSECS=1\\nRC=1\\nEND\\n" >out/reruns/corpus.1.log\n' >"$d/graph"; chmod +x "$d/graph"
  got=$(GATE_GRAPH_LANES=corpus GRAPH_RUN=7 TRIAGE_LIMIT=1200 raiser_on=0 triage_side corpus "$d/tree" /cand "$d/graph" "$d/new" 1 "$d/graphTri" 2>&1; echo "rc=$?|$(cat "$d/graphTri")|$(cat "$d/tree/out/reruns/argv")")
  [ "$got" = 'rc=0|p1 [c]|build --colors=off -Drerun=corpus=p1 -DrerunCount=1 -Dsubject=/cand -DlaneLimit=1200 -DlaneRun=7 -DtestMode=release -DcorpusRaiser=0 reruns' ] \
    || { echo "FAIL triage: a corpus rerun through the build graph: $got"; bad=1; }
  triage_side hcr "$d/tree" "$d/hcr" "$d/hcr" "$d/hcrNew" 1 "$d/hcrTri" >/dev/null && [ "$(cat "$d/hcrTri")" = hcrFirst ] \
    || { echo "FAIL triage: an hcr rerun of two names, the first red, judged '$(cat "$d/hcrTri" 2>/dev/null)', want hcrFirst with hcrSecond run"; bad=1; }
  printf '%s\n' 'guardRed [drc]' 'inRunner' >"$d/guardNew"
  printf '#!/bin/bash\necho "FAIL guardRed [drc]: still red"\nexit 1\n' >"$d/guard"; chmod +x "$d/guard"
  got=$(triage_side guard "$d/tree" "$d/guard" "$d/guard" "$d/guardNew" 1 "$d/guardTri" >/dev/null; echo "rc=$?|$(paste -sd, "$d/guardTri")|$(paste -sd, "$d/guardTri.finished")")
  [ "$got" = 'rc=0|guardRed [drc]|guardRed' ] \
    || { echo "FAIL triage: a guard rerun that never runs one name still judges the others and counts only what ran: $got"; bad=1; }
  printf '#!/bin/bash\nmkdir -p out/reruns\nprintf "FAIL guardRed [drc]: red\\nTIMEOUT after 400s, process tree killed\\n\\nSECS=400\\nRC=137\\nEND\\n" >out/reruns/guard.1.log\nprintf "FAIL guardRed [drc]: red\\n\\nSECS=9\\nRC=1\\nEND\\n" >out/reruns/guard.2.log\n' >"$d/graphGuard"; chmod +x "$d/graphGuard"
  got=$(GATE_GRAPH_LANES=guard GRAPH_RUN=7 TRIAGE_LIMIT=1200 triage_side guard "$d/tree" /cand "$d/graphGuard" "$d/guardNew" 2 "$d/timedTri" 2>&1 | grep -c 'triage: run 1 in .* timed out after 400s'; echo "|$(paste -sd, "$d/timedTri")|$(paste -sd, "$d/timedTri.finished")|$(grep -c . "$d/timedTri.timedout")")
  [ "$got" = $'1\n|guardRed [drc]|guardRed|1' ] || { echo "FAIL triage: a rerun that timed out is named and counts for nothing: $got"; bad=1; }
  return $bad
)

boot_self_test() {
  local bad=0 d cand got rc
  d=$(mktemp -d) || return 1
  cand="$d/out/gate/msc.exe"
  mkdir -p "$d/out/gate"
  cat >"$d/fake" <<FAKE
#!/bin/bash
D=$d
n=\$(( \$(cat \$D/count) + 1 )); echo \$n >\$D/count
[ ! -e \$D/fail.\$n ] || exit 3
out=""; for a; do case \$a in --output=*) out=\${a#--output=} ;; esac; done
mkdir -p "\$(dirname "\$out")"
tag="gen\$n"; [ ! -e \$D/tag.\$n ] || tag=\$(cat \$D/tag.\$n)
{ cat \$D/fake; echo "# \$tag"; } >"\$out"; chmod +x "\$out"
[ -e \$D/norsp ] || { cat \$D/rsp.\$n; echo "-Wl,--out=\$out"; } >"\${out}_link.rsp"
: >"\${out%.exe}.pdb"
FAKE
  setup() {
    rm -rf "$d/out" "$d"/rsp.* "$d"/fail.* "$d"/tag.* "$d/norsp"; mkdir -p "$d/out/gate"
    { cat "$d/fake"; echo "# gen1"; } >"$cand"; chmod +x "$cand"; echo 1 >"$d/count"
    printf 'a.o\nb.o\n' >"$d/rsp.1"; { cat "$d/rsp.1"; echo "-Wl,--out=$cand"; } >"${cand}_link.rsp"
    : >"${cand%.exe}.pdb"
  }
  left() { find "$d/out" -type f | sed "s#$d/out/gate/##" | sort | paste -sd, -; }
  setup; printf 'a.o\nb.o\n' >"$d/rsp.2"
  got=$(self_host_boot "$cand" "--cc=x"); rc=$?
  { [ "$rc" -eq 0 ] && [[ "$got" == *"gen2 = gen1 (fixed point)"* ]] && [ "$(tail -1 "$cand")" = "# gen1" ] && [ "$(cat "$d/count")" = 2 ] \
    && [ "$(left)" = "msc.exe,msc.exe_link.rsp,msc.pdb" ]; } || { printf 'FAIL boot: fixed point at gen2: rc=%s left=%s out "%s"\n' "$rc" "$(left)" "$got"; bad=1; }
  setup; printf 'a.o\nc.o\n' >"$d/rsp.2"; cp "$d/rsp.2" "$d/rsp.3"
  got=$(self_host_boot "$cand" ""); rc=$?
  { [ "$rc" -eq 0 ] && [[ "$got" == *"gen2 differs from gen1 in 1 link inputs, building gen3"* ]] && [[ "$got" == *"gen3 = gen2 (fixed point)"* ]] \
    && [ "$(tail -1 "$cand")" = "# gen2" ] && grep -q '^c.o$' "${cand}_link.rsp" && [ "$(left)" = "msc.exe,msc.exe_link.rsp,msc.pdb" ]; } \
    || { printf 'FAIL boot: fixed point at gen3: rc=%s left=%s out "%s"\n' "$rc" "$(left)" "$got"; bad=1; }
  setup; printf 'a.o\nc.o\n' >"$d/rsp.2"; printf 'a.o\nd.o\n' >"$d/rsp.3"
  got=$(self_host_boot "$cand" ""); rc=$?
  { [ "$rc" -eq 1 ] && [[ "$got" == *"FAIL self-host: no fixed point after 3 generations (1 link inputs differ)"* ]] && [[ "$got" == *"d.o"* ]] \
    && [[ "$got" == *"gen3 inputs: $d/out/gate/gen3_link.rsp"* ]] && [ "$(left)" = "gen3_link.rsp,msc.exe,msc.exe_link.rsp,msc.pdb" ]; } \
    || { printf 'FAIL boot: no fixed point: rc=%s left=%s out "%s"\n' "$rc" "$(left)" "$got"; bad=1; }
  printf '%s\n' "$got" >"$d/log"
  got=$(reds_of build "$d/log" 1 | paste -sd'|' -)
  [ "$got" = "self-host: no fixed point after 3 generations" ] || { printf 'FAIL boot: reds_of build: got "%s"\n' "$got"; bad=1; }
  setup; touch "$d/norsp"; rm "${cand}_link.rsp"; echo same >"$d/tag.2"; echo same >"$d/tag.3"
  got=$(self_host_boot "$cand" ""); rc=$?
  { [ "$rc" -eq 0 ] && [[ "$got" == *"gen2 differs from gen1, building gen3"* ]] && [[ "$got" == *"gen3 = gen2 (byte-identical fixed point)"* ]] \
    && [ "$(tail -1 "$cand")" = "# same" ] && [ "$(left)" = "msc.exe,msc.pdb" ]; } \
    || { printf 'FAIL boot: no link response file, gen3 byte-identical: rc=%s left=%s out "%s"\n' "$rc" "$(left)" "$got"; bad=1; }
  setup; touch "$d/norsp"; rm "${cand}_link.rsp"
  got=$(self_host_boot "$cand" ""); rc=$?
  { [ "$rc" -eq 1 ] && [[ "$got" == *"FAIL self-host: no fixed point after 3 generations (gen2 and gen3 differ, and a generation wrote no link response file)"* ]] \
    && [ "$(left)" = "msc.exe,msc.pdb" ]; } \
    || { printf 'FAIL boot: no link response file, no fixed point: rc=%s left=%s out "%s"\n' "$rc" "$(left)" "$got"; bad=1; }
  printf '%s\n' "$got" >"$d/log"
  got=$(reds_of build "$d/log" 1 | paste -sd'|' -)
  [ "$got" = "self-host: no fixed point after 3 generations" ] || { printf 'FAIL boot: reds_of without link response file: got "%s"\n' "$got"; bad=1; }
  setup; touch "$d/fail.2"
  got=$(self_host_boot "$cand" ""); rc=$?
  { [ "$rc" -eq 1 ] && [[ "$got" == *"FAIL self-host: gen2 build failed (exit 3)"* ]] && [ "$(left)" = "msc.exe,msc.exe_link.rsp,msc.pdb" ]; } \
    || { printf 'FAIL boot: failing gen2: rc=%s left=%s out "%s"\n' "$rc" "$(left)" "$got"; bad=1; }
  printf '%s\n' "$got" >"$d/log"
  got=$(reds_of build "$d/log" 1 | paste -sd'|' -)
  [ "$got" = "self-host: gen2 build failed" ] || { printf 'FAIL boot: reds_of gen2 failure: got "%s"\n' "$got"; bad=1; }
  printf 'compile error\n' >"$d/log"
  got=$(reds_of build "$d/log" 1 | paste -sd'|' -)
  [ "$got" = "build" ] || { printf 'FAIL boot: reds_of plain build failure: got "%s"\n' "$got"; bad=1; }
  printf 'FAIL self-host: emit-reached rc op on a Type in genX__m_u0 at src/codegen/c/x.ms:9\n  msIncrefCyclic(t_1_);\n' >"$d/log"
  got=$(reds_of build "$d/log" 1 | paste -sd'|' -)
  [ "$got" = "self-host: emit-reached rc op on a Type in genX__m_u0 at src/codegen/c/x.ms:9" ] || { printf 'FAIL boot: reds_of emit rc scan: got "%s"\n' "$got"; bad=1; }
  rm -rf "$d"
  return $bad
}

adopt_self_test() {
  local bad=0 d got saveTOP=$TOP saveCAND=$CAND savekey=${cand_key-} g="git -c user.name=t -c user.email=t@t"
  d=$(mktemp -d) || return 1
  TOP="$d/wt"; CAND="$d/wt/out/gate/msc.exe"
  mkdir -p "$TOP/src" "$TOP/std" "$TOP/out/gate"
  printf 'a\n' >"$TOP/src/a.ms"; printf 'b\n' >"$TOP/std/b.ms"
  (cd "$TOP" && git init -q . && $g add -A src std && $g commit -qm x) >/dev/null 2>&1
  local k; k=$(cd "$TOP" && tree_key HEAD)
  got=$(cd "$TOP" && bash "$saveTOP/tools/gate.sh" --tree-key HEAD)
  [ -n "$k" ] && [ "$got" = "$k" ] || { printf 'FAIL adopt: --tree-key "%s" is not tree_key "%s"\n' "$got" "$k"; bad=1; }
  got=$(cd "$saveTOP" && bash tools/gate.sh --tree-key HEAD)
  [ "$got" = "$(tree_key HEAD)" ] || { printf 'FAIL adopt: --tree-key HEAD differs from tree_key in the real checkout\n'; bad=1; }
  reset() { rm -rf "$TOP"/msc "$TOP"/msc.exe "$TOP"/msc.key "$TOP"/msc.prev "$TOP"/msc.new "$TOP"/msc.green*; printf 'old\n' >"$TOP/msc"; printf 'new\n' >"$CAND"; printf '%s\n' "$k" >"$CAND.key"; cand_key=$k; }
  reset; adopt_builder GREEN " tools build suite" >/dev/null
  { [ "$(cat "$TOP/msc")" = old ] && [ "$(cat "$TOP/msc.green")" = new ] && [ "$(cat "$TOP/msc.green.key")" = "$k" ] && [ ! -e "$TOP/msc.green.new" ]; } \
    || { printf 'FAIL adopt: a GREEN candidate must wait as msc.green until main is its tree, since an unlanded one can emit a runtime main lacks (msc=%s green=%s)\n' "$(cat "$TOP/msc" 2>&1)" "$(cat "$TOP/msc.green" 2>&1)"; bad=1; }
  local saveBase=$base; base=no-such-rev; promote_builder >/dev/null
  [ "$(cat "$TOP/msc")" = old ] || { printf 'FAIL adopt: promoted msc.green although main is not its tree\n'; bad=1; }
  base=HEAD; promote_builder >/dev/null; base=$saveBase
  { [ "$(cat "$TOP/msc")" = new ] && [ "$(cat "$TOP/msc.prev")" = old ] && [ "$(cat "$TOP/msc.key")" = "$k" ] && [ ! -e "$TOP/msc.green" ]; } \
    || { printf 'FAIL adopt: main at the GREEN tree did not promote msc.green (msc=%s prev=%s)\n' "$(cat "$TOP/msc" 2>&1)" "$(cat "$TOP/msc.prev" 2>&1)"; bad=1; }
  printf 'newer\n' >"$CAND"; rm -f "$TOP/msc.key"; adopt_builder GREEN " build" >/dev/null
  printf 'newest\n' >"$CAND"; rm -f "$TOP/msc.green.key"; adopt_builder GREEN " build" >/dev/null
  { [ "$(cat "$TOP/msc.green")" = newest ] && [ "$(cat "$TOP/msc.green.prev")" = newer ]; } || { printf 'FAIL adopt: .prev was not rotated\n'; bad=1; }
  got=$(adopt_builder GREEN " build"); printf 'x\n' >"$CAND"
  adopt_builder GREEN " build" >/dev/null
  { [ "$(cat "$TOP/msc.green")" = newest ] && [[ "$got" == *"already current"* ]]; } || { printf 'FAIL adopt: swapped although msc.green.key already equals the key: "%s"\n' "$got"; bad=1; }
  reset; adopt_builder RED " build" >/dev/null
  { [ "$(cat "$TOP/msc")" = old ] && [ ! -e "$TOP/msc.key" ]; } || { printf 'FAIL adopt: adopted on RED\n'; bad=1; }
  reset; adopt_builder GREEN " tools" >/dev/null
  { [ "$(cat "$TOP/msc")" = old ] && [ ! -e "$TOP/msc.key" ]; } || { printf 'FAIL adopt: adopted when the build lane did not run\n'; bad=1; }
  reset; printf 'other\n' >"$CAND.key"; adopt_builder GREEN " build" >/dev/null
  [ "$(cat "$TOP/msc")" = old ] || { printf 'FAIL adopt: adopted a candidate whose key does not match\n'; bad=1; }
  reset; cand_key=""; adopt_builder GREEN " build" >/dev/null
  [ "$(cat "$TOP/msc")" = old ] || { printf 'FAIL adopt: adopted although the tree was dirty at the start\n'; bad=1; }
  reset; printf 'dirty\n' >>"$TOP/src/a.ms"; adopt_builder GREEN " build" >/dev/null
  [ "$(cat "$TOP/msc")" = old ] || { printf 'FAIL adopt: adopted although src is dirty now\n'; bad=1; }
  (cd "$TOP" && git checkout -q -- src/a.ms)
  reset; rm -f "$CAND"; mkdir "$TOP/msc.new"
  got=$(adopt_builder GREEN " build"); rc=$?
  { [ "$rc" -eq 0 ] && [[ "$got" == "gate: builder not refreshed: "* ]] && [ "$(cat "$TOP/msc")" = old ]; } \
    || { printf 'FAIL adopt: failure path: rc=%s, out "%s"\n' "$rc" "$got"; bad=1; }
  rm -rf "$TOP/msc.new"; reset; mv "$TOP/msc" "$TOP/msc.exe"
  adopt_builder GREEN " build" >/dev/null; saveBase=$base; base=HEAD; promote_builder >/dev/null; base=$saveBase
  { [ "$(cat "$TOP/msc.exe")" = new ] && [ "$(cat "$TOP/msc.prev")" = old ] && [ ! -e "$TOP/msc.green.exe" ]; } || { printf 'FAIL adopt: msc.exe naming\n'; bad=1; }
  TOP=$saveTOP CAND=$saveCAND cand_key=$savekey
  rm -rf "$d"
  return $bad
}

queue_self_test() {
  local bad=0 keep_dir=$GATES_DIR keep_poll=$QUEUE_POLL out h w w2 a i got rc home pids=""
  GATES_DIR=$(mktemp -d) || return 1
  out="$GATES_DIR.out" QUEUE_POLL=0.2
  fake() { printf '%s %s fake\n' "$3" "$2" >"$GATES_DIR/$1"; }
  live() { sleep 120 >/dev/null 2>&1 & LIVE=$!; pids="$pids $LIVE"; }
  settle() { rm -rf "$GATES_DIR"/* "$GATES_DIR"/.lock; : >"$out"; }
  seen() { for ((i = 0; i < 100; i++)); do grep -q "$1" "$2" 2>/dev/null && return 0; sleep 0.2; done; return 1; }
  held() { for ((i = 0; i < 50; i++)); do grep -q ' hold ' "$GATES_DIR/$$" 2>/dev/null && return 0; sleep 0.2; done; return 1; }
  queue_acquire >"$out"
  { [[ "$(<"$GATES_DIR/$$")" == "1 hold "* ]] && [ -d "$GATES_DIR/.lock/$$" ] && [ ! -s "$out" ]; } || { printf 'FAIL queue: acquire when free\n'; bad=1; }
  queue_release
  { [ ! -e "$GATES_DIR/$$" ] && [ ! -e "$GATES_DIR/.lock" ]; } || { printf 'FAIL queue: release leaves the file or the lock\n'; bad=1; }
  live; h=$LIVE; fake "$h" hold 1; mkdir -p "$GATES_DIR/.lock/$h"
  ( queue_acquire >"$out" ) & a=$!
  seen "behind fake" "$out"
  { [ "$(cut -d' ' -f2 "$GATES_DIR/$$")" = wait ] && kill -0 "$a" 2>/dev/null && grep -q "behind fake (pid $h)" "$out"; } || { printf 'FAIL queue: wait while a live holder exists\n'; bad=1; }
  kill "$h"; wait "$h" 2>/dev/null
  held || { printf 'FAIL queue: no reclaim from a dead holder\n'; bad=1; }
  { [ -d "$GATES_DIR/.lock/$$" ] && [ ! -e "$GATES_DIR/.lock/$h" ] && [ ! -e "$GATES_DIR/$h" ]; } || { printf 'FAIL queue: dead holder left its marker or file\n'; bad=1; }
  wait "$a"; queue_release; settle
  live; h=$LIVE; live; w=$LIVE; fake "$h" hold 1; mkdir -p "$GATES_DIR/.lock/$h"; fake "$w" wait 2
  ( queue_acquire >"$out" ) & a=$!
  seen "behind fake" "$out"
  [ "$(cut -d' ' -f1 "$GATES_DIR/$$")" = 3 ] || { printf 'FAIL queue: ticket after two live gates: got "%s"\n' "$(<"$GATES_DIR/$$")"; bad=1; }
  kill "$h"; wait "$h" 2>/dev/null
  sleep 2
  { [ "$(cut -d' ' -f2 "$GATES_DIR/$$")" = wait ] && [ ! -d "$GATES_DIR/.lock/$$" ]; } || { printf 'FAIL queue: FIFO, took the lock ahead of an older waiter\n'; bad=1; }
  kill "$w"; wait "$w" 2>/dev/null
  held || { printf 'FAIL queue: FIFO, did not start once the older waiter was gone\n'; bad=1; }
  wait "$a"; queue_release; settle
  live; h=$LIVE; live; w=$LIVE; live; w2=$LIVE; fake "$h" hold 1; fake "$w" wait 2; fake "$w2" wait 3
  got="$(live_gates) $(share_of_cores 1) $(cores)"
  [ "$got" = "1 $(cores) $(cores)" ] || { printf 'FAIL queue: waiters counted by live_gates/share_of_cores: got "%s"\n' "$got"; bad=1; }
  settle; fake "$w" wait 1; fake "$w2" wait 2
  [ "$(live_gates)" = 1 ] || { printf 'FAIL queue: live_gates with waiters only\n'; bad=1; }
  fake "$h" hold 3; fake "$w" hold 1
  [ "$(live_gates)" = 2 ] || { printf 'FAIL queue: live_gates with two holders\n'; bad=1; }
  settle; printf 'junk\n' >"$GATES_DIR/$h"
  got=$( (queue_scan) 2>&1 ); rc=$?
  { [ "$rc" -eq 2 ] && [[ "$got" == *"$GATES_DIR/$h"* ]]; } || { printf 'FAIL queue: junk registry file: rc=%s, got "%s"\n' "$rc" "$got"; bad=1; }
  : >"$GATES_DIR/$h"; fake "$w" hold 1
  got=$( (live_gates) 2>&1 ); rc=$?
  { [ "$rc" -eq 0 ] && [ "$got" = 2 ]; } || { printf 'FAIL queue: a pre-queue gate (empty file) is not a holder: rc=%s, got "%s"\n' "$rc" "$got"; bad=1; }
  settle; : >"$GATES_DIR/$h"
  ( queue_acquire >"$out" ) & a=$!
  seen "behind a gate.sh without the queue (pid $h)" "$out" || { printf 'FAIL queue: no wait behind a pre-queue gate\n'; bad=1; }
  kill "$h"; wait "$h" 2>/dev/null
  held || { printf 'FAIL queue: no start once the pre-queue gate died\n'; bad=1; }
  wait "$a"; queue_release
  settle; : >"$GATES_DIR/notapid"
  got=$( (queue_scan) 2>&1 ); rc=$?
  { [ "$rc" -eq 2 ] && [[ "$got" == *"$GATES_DIR/notapid"* ]]; } || { printf 'FAIL queue: foreign file in the registry: rc=%s\n' "$rc"; bad=1; }
  home=$(mktemp -d)
  GATE_EMIT_DIR="$home/e" HOME="$home" USERPROFILE="$home" bash "$TOP/tools/gate.sh" --emit-one true 1 x "$home/x.ms" >/dev/null 2>&1
  { [ -d "$home/e/1" ] && [ ! -e "$home/.metascript" ]; } || { printf 'FAIL queue: --emit-one touched the queue or did not run\n'; bad=1; }
  kill $pids 2>/dev/null
  rm -rf "$home" "$GATES_DIR" "$out"
  GATES_DIR=$keep_dir QUEUE_POLL=$keep_poll
  return $bad
}

restamp() { find "$@" -type f -exec touch {} +; }

prepare_emit_workspace() {
  local part
  local -a copy=(cp -aL)
  case "$OSTYPE" in darwin*) copy=(/bin/cp -caL) ;; esac
  mkdir -p "$EMIT_WORK/bin/cand" || return 1
  for part in src std runtime vendor; do
    rm -rf "$EMIT_WORK/$part"
    "${copy[@]}" "$TOP/$part" "$EMIT_WORK/$part" || return 1
  done
  restamp "$EMIT_WORK/std" "$EMIT_WORK/src" && [ -f "$EMIT_WORK/std/core/system/index.ms" ]
}

stage_emit_compiler() {
  local bin="$EMIT_WORK/bin/cand/msc$EXE_SUFFIX"
  [ -f "$EMIT_WORK/std/core/system/index.ms" ] || return 1
  rm -f "$bin"
  cp "$1" "$bin" && chmod +x "$bin" || return 1
  printf '%s' "$bin"
}

stable_programs() {
  list_programs | while read -r name entry; do
    printf '%s %s/%s\n' "$name" "$EMIT_WORK" "${entry#"$TOP/"}"
  done
}

build_width() { cap_jobs "$(share_of_cores "$1")" "${corpus_build_limit:-${GATE_PAR:-}}"; }

emit_width() {
  local share=2
  [ "$(find "${SLOTS_DIR:-/nonexistent}" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)" -gt 1 ] || share=1
  build_width "$share"
}

emit_batch() {
  local per=$((($1 + $2 * 2 - 1) / ($2 * 2)))
  [ "$per" -le 20 ] || per=20
  echo "$per"
}

emit_side() {
  local jobs scrub rows
  jobs=$(emit_width) || return $?
  mkdir -p "$2"
  mapfile -t scrub < <(compgen -e | grep '^MSC' | grep -vx MSC_NATIVE_TOOLCHAIN | while read -r v; do printf -- '-u\n%s\n' "$v"; done)
  mapfile -t rows < <(awk '{ print NR, $0 }')
  [ "${#rows[@]}" -gt 0 ] || return 0
  printf '%s\n' "${rows[@]}" | bounded env -u FORCE_COLOR "${scrub[@]}" GATE_EMIT_DIR="$2" GATE_WORK_ROOT="${EMIT_WORK:-}" NO_COLOR=1 \
    xargs -r -P "$jobs" -n "$(($(emit_batch "${#rows[@]}" "$jobs") * 3))" "$GATE_SH" --emit-one "$1"
}

reusable_programs() (
  local dir=src/test/corpus/programs
  cd "$EMIT_WORK" || return 1
  export -f hash_files
  {
    find "$dir" -type f -print0 | LC_ALL=C sort -z | xargs -0 -r bash -c 'hash_files "$@"' _ \
      | awk '{ p = $2; sub(/^\*/, "", p); print "key\t" $1 "@" p "\t" p }'
    { grep -rEo "[\"'\`]\.{1,2}/(\.\./)*" "$dir" || [ $? -eq 1 ]; } | awk '{ print "ref\t\t" $0 }'
  } | program_keys
)

write_keys() {
  local stamp=$1 raiser=$2 dir="$EMIT/material" kind
  export -f hash_files
  rm -rf "$dir"; mkdir -p "$dir/corpus" "$dir/corpus-plain" "$dir/san" || return 1
  awk -F'\t' -v dir="$dir" -v stamp="$stamp" -v raiser="${raiser:-0}" '
    function put(kind, cells, row,   f) { f = dir "/" kind "/" $1; printf "result-v1\n%s\n%s\n%s\n%s\n", stamp, pk[$1], cells, row > f; close(f) }
    FILENAME == ARGV[1] { n = index($0, " "); pk[substr($0, 1, n - 1)] = substr($0, n + 1); next }
    ($1 in pk) && $4 == "0" && $5 > 0 {
      put("san", "san", $2 "\t" $4 "\t" $5)
      put("corpus", "parity raiser=" raiser, $2 "\t" $3 "\t" $4 "\t" $5)
      put("corpus-plain", "parity raiser=0", $2 "\t" $3 "\t" $4 "\t" $5)
    }' "$EMIT/pkeys" "$EMIT/cand.sig" || return 1
  for kind in corpus corpus-plain san; do
    (cd "$dir/$kind" && find . -type f -print0 | xargs -0 -r bash -c 'hash_files "$@"' _) \
      | awk '{ p = $2; sub(/^\*/, "", p); sub(/^\.\//, "", p); print p "\t" $1 }' >"$EMIT/keys.$kind" || return 1
  done
}

result_keys() {
  local stamp raiser="" cand
  [ -x "$CAND" ] || return 1
  prepare_emit_workspace && stamp=$(support_stamp "$EMIT_WORK") || return 1
  [ "$raiser_on" -eq 0 ] || raiser=$(raiser_stamp "$EMIT_WORK") || return 1
  cand=$(stage_emit_compiler "$CAND") || return 1
  rm -rf "$EMIT" && mkdir -p "$EMIT" || return 1
  stable_programs >"$EMIT/programs"
  reusable_programs >"$EMIT/pkeys" || return 1
  emit_side "$cand" "$EMIT_WORK/e/cand" <"$EMIT/programs" | sort >"$EMIT/cand.sig" || return 1
  [ "$(grep -c . "$EMIT/cand.sig")" -eq "$(grep -c . "$EMIT/programs")" ] || return 1
  write_keys "$stamp" "$raiser" || return 1
  rm -rf "$EMIT_WORK/e"
  : >"$EMIT/keys.ok"
}

unrecorded() {
  local lane=$1 kind=${2:-$1} name key
  local -A key_of
  while IFS=$'\t' read -r name key; do key_of[$name]=$key; done <"$EMIT/keys.$kind"
  : >"$EMIT/hits.$lane"
  while read -r name _; do
    key=${key_of[$name]:-}
    if [ -n "$key" ] && [ -f "$RESULTS/$lane/$key" ]; then printf '%s\0' "$RESULTS/$lane/$key" >>"$EMIT/hits.$lane"
    else printf '%s\n' "$name"; fi
  done
  [ ! -s "$EMIT/hits.$lane" ] || xargs -0 -r touch <"$EMIT/hits.$lane"
}

lane_env_narrows() {
  [ -n "${MSCORPUS_FILTER:-}${MSCORPUS_LANES:-}${MSCORPUS_ONLY:-}${MSCORPUS_SELFTEST:-}${MSCORPUS_ATOMICS_RECORD:-}${MSCORPUS_SAN:-}${MSCORPUS_TSAN:-}" ]
}

passed_programs() {
  local lane=$1 log=$2 rc=$3
  { [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; } && ! grep -q '^TIMEOUT after ' "$log" || return 1
  sed $'s/\x1b\\[[0-9;]*m//g' "$log" | awk -v red="$OUT/$lane.redprogs" '
    /^ *✗ / { s = $0; sub(/^ *✗ (FAIL )?/, "", s); split(s, a, " "); print a[1] > red; n++ }
    /^[0-9]+ pass · [0-9]+ fail/ { done = 1; fails = $4 }
    END { close(red); exit !(done && n >= fails) }' || return 1
  [ -e "$OUT/$lane.redprogs" ] || : >"$OUT/$lane.redprogs"
  if [ -n "$only_csv" ]; then printf '%s\n' "$only_csv" | tr ',' '\n'; else cut -f1 "$EMIT/keys.$lane"; fi | sort -u >"$OUT/$lane.ran"
  [ -z "$(sort -u "$OUT/$lane.redprogs" | comm -13 "$OUT/$lane.ran" -)" ] || return 1
  { cat "$OUT/$lane.redprogs"; known_of "$lane" | sed 's/ \[.*$//'; sed 's/ \[.*$//' "$OUT/flaky.ids"; } | sort -u >"$OUT/$lane.skip"
  comm -23 "$OUT/$lane.ran" "$OUT/$lane.skip"
}

record_keys() {
  local kind=$1 lane=$2 passed=$3 name key
  mkdir -p "$RESULTS/$lane" || return 1
  while IFS=$'\t' read -r name key; do
    printf '%s\n' "$name" >"$RESULTS/$lane/.tmp.$BASHPID.$key" && mv -f "$RESULTS/$lane/.tmp.$BASHPID.$key" "$RESULTS/$lane/$key" || return 1
  done < <(awk -F'\t' 'NR == FNR { ok[$0] = 1; next } $1 in ok' "$passed" "$EMIT/keys.$kind")
}

trim_results() {
  find "$RESULTS" -type f -mmin +10080 -exec rm -f {} + 2>/dev/null
  find "${HOME:-$USERPROFILE}/.metascript/cache/gate-ctl/v1" -mindepth 2 -maxdepth 2 -mtime +1 -exec rm -rf {} + 2>/dev/null
  return 0
}

record_passes() {
  local lane=$1 rc=$2 kind
  case "$lane" in corpus|san) ;; *) return 0 ;; esac
  { [ -e "$EMIT/keys.ok" ] && ! lane_env_narrows; } || return 0
  rm -f "$OUT/$lane.redprogs"
  passed_programs "$lane" "$OUT/$lane.log" "$rc" >"$OUT/$lane.passed" || return 0
  for kind in $lane $([ "$lane" = corpus ] && [ "$raiser_on" -eq 1 ] && printf corpus-plain); do
    record_keys "$kind" "$lane" "$OUT/$lane.passed" || say "gate: $lane passes not recorded, cannot write $RESULTS"
  done
  trim_results
}

select_whole() {
  select=0; say "gate: select gave up, no narrowing for $select_label ($1)"
  select_ledger select-whole "$((SECONDS - ${t0:-$SECONDS}))" "" "" "" "" ""
}

# corpus programs the diff adds or edits, and those the owner names with --programs, by name, among those the tree has
touched_programs() {
  local names
  names=$({ printf '%s\n' "$paths" | sed -n 's#^src/test/corpus/programs/\([^/]*\).*#\1#p' | sed 's/\.ms$//'; printf '%s\n' "$programs_arg" | tr ',' '\n'; } | sed '/^$/d' | sort -u)
  [ -n "$names" ] || return 0
  list_programs | cut -d' ' -f1 | grep -xF -f <(printf '%s\n' "$names")
}

select_programs() {
  if [ "${land:-0}" -eq 1 ]; then
    mkdir -p "$EMIT" && touched_programs >"$EMIT/only.corpus" && cp "$EMIT/only.corpus" "$EMIT/only.san"
    say "gate: select core only · corpus and san run the $(grep -c . "$EMIT/only.corpus" | tr -d ' ') program(s) the change adds or edits or --programs names"
    selected=1
    return
  fi
  local t0=$SECONDS n_all run_c run_s keyed line
  result_keys || { select_whole "the candidate's emits or their keys could not be made"; return; }
  n_all=$(grep -c . "$EMIT/programs" | tr -d ' ')
  unrecorded corpus "$corpus_key" <"$EMIT/programs" >"$EMIT/only.corpus"
  unrecorded san <"$EMIT/programs" >"$EMIT/only.san"
  run_c=$(grep -c . "$EMIT/only.corpus" | tr -d ' ') run_s=$(grep -c . "$EMIT/only.san" | tr -d ' ')
  keyed=$(grep -c . "$EMIT/keys.corpus" | tr -d ' ')
  line="gate: select $(fmt_secs $((SECONDS - t0))) · $n_all programs · corpus runs $run_c, $((n_all - run_c)) recorded · san runs $run_s, $((n_all - run_s)) recorded · $((n_all - keyed)) unkeyed"
  say "$line"
  select_ledger select-cache "$((SECONDS - t0))" "$run_c" "$n_all" "$((n_all - run_c))" "$((n_all - run_s))" "$((n_all - keyed))"
  selected=1
}

whole_keys() {
  local t0=$SECONDS n
  [ "${GATE_ADOPT:-1}" != 0 ] || { say "gate: pass keys skipped · GATE_ADOPT=0"; return 0; }
  result_keys || { say "gate: pass keys failed after $(fmt_secs $((SECONDS - t0))) · this run records no passes"; return 0; }
  n=$(grep -c . "$EMIT/programs" | tr -d ' ')
  say "gate: keys $(fmt_secs $((SECONDS - t0))) · $n programs keyed for their pass records"
  select_ledger keys "$((SECONDS - t0))" "" "$n" "" "" ""
}


stable_emit_self_test() (
  local original=$TOP compiler d side name entry got bin key prior="" bad=0 c_ok=0 js_ok=0
  compiler="$TOP/msc"
  [ ! -x "$TOP/msc.exe" ] || compiler="$TOP/msc.exe"
  [ -x "$compiler" ] || compiler=$(command -v msc) || return 1
  d=$(mktemp -d) || return 1
  local TOP="$d/a" EMIT_WORK="$d/work" EMIT="$d/result"
  mkdir -p "$TOP/src/test/corpus/programs/nested" "$TOP/runtime" "$TOP/vendor" "$EMIT"
  cp -a "$original/std" "$TOP/std" || { rm -rf "$d"; return 1; }
  printf 'export const answer: int32 = 41;\n' >"$TOP/std/gateCacheProbe.ms"
  printf 'import { answer } from "std/gateCacheProbe";\nconsole.log("std=" + answer.toString());\n' >"$TOP/src/test/corpus/programs/plain.ms"
  printf 'export function identity<T>(value: T): T { return value; }\n' >"$TOP/src/test/corpus/programs/nested/helper.ms"
  printf 'import { identity } from "./helper";\nimport { answer } from "std/gateCacheProbe";\nconsole.log("std=" + identity(answer).toString());\n' >"$TOP/src/test/corpus/programs/nested/main.ms"
  (cd "$TOP" && git init -q && git -c user.name=t -c user.email=t@t add src std \
    && git -c user.name=t -c user.email=t@t commit -qm probe) >"$d/git.log" 2>&1 || { rm -rf "$d"; return 1; }
  cp -a "$TOP" "$d/b"
  for side in a b changed; do
    if [ "$side" = changed ]; then
      printf 'export const answer: int32 = 99;\n' >"$d/b/std/gateCacheProbe.ms"
    else TOP="$d/$side"; fi
    prepare_emit_workspace || { bad=1; break; }
    bin=$(stage_emit_compiler "$compiler") || { bad=1; break; }
    stable_programs >"$EMIT/programs"
    while read -r name entry; do
      got=$(GATE_EMIT_DIR="$EMIT_WORK/e" emit_one "$bin" "$name" "$name" "$entry")
      printf '%s\n' "$got" >>"$EMIT/$side"
      if ! awk -F'\t' 'NF == 5 && $4 == 0 && $5 > 0 { ok = 1 } END { exit !ok }' <<<"$got"; then
        printf 'FAIL stable emits: %s/%s C emission failed\n' "$side" "$name"; bad=1
      fi
      if [ "$bad" -eq 0 ]; then c_ok=$((c_ok + 1)); fi
      got=$(node "$EMIT_WORK/e/$name/out.js" 2>&1)
      if [ "$side" = changed ]; then key=99; else key=41; fi
      if [ "$got" = "std=$key" ]; then js_ok=$((js_ok + 1))
      else printf 'FAIL stable emits: %s/%s read another std (%s)\n' "$side" "$name" "$got"; bad=1; fi
    done <"$EMIT/programs"
  done
  cmp -s "$EMIT/a" "$EMIT/b" || { printf 'FAIL stable emits: identical source/std from another checkout changed raw signatures\n'; bad=1; }
  while read -r name entry; do
    prior=$(grep "^$name"$'\t' "$EMIT/b")
    got=$(grep "^$name"$'\t' "$EMIT/changed")
    if ! awk -F'\t' 'NR == 1 { c = $2; j = $3; next } $2 == c || $3 == j { exit 1 }' <<<"$prior"$'\n'"$got"; then
      printf 'FAIL stable emits: %s hid a real std change in C or JS\n' "$name"; bad=1
    fi
  done <"$EMIT/programs"
  [ "$bad" -ne 0 ] || printf 'gate: stable emits A/A equal; real std change differs in C and JS; %d C emits, %d own-std executions\n' "$c_ok" "$js_ok"
  rm -rf "$d"
  return $bad
)

support_cache_self_test() (
  local d old new copied bad=0 TOP EMIT_WORK platform expected fail_copy=0 has_mode=0 has_link=0 change
  unset MSC_NATIVE_TOOLCHAIN
  local real_os=$OSTYPE OSTYPE=$OSTYPE
  d=$(mktemp -d) || return 1
  TOP="$d/a" EMIT_WORK="$d/b"
  mkdir -p "$TOP/src/empty dir" "$TOP/src/compiler" "$TOP/src/checker" "$TOP/src/test/corpus/programs" "$TOP/std/core/system" "$TOP/runtime" "$TOP/vendor/lib"
  printf 'source\n' >"$TOP/src/a.ms"; printf 'std\n' >"$TOP/std/a.ms"; printf 'native\n' >"$TOP/std/native.h"
  printf 'checker\n' >"$TOP/src/checker/x.ms"; printf 'flags\n' >"$TOP/src/compiler/cc.ms"; printf 'runner\n' >"$TOP/src/test/corpus/run.ms"
  printf 'program\n' >"$TOP/src/test/corpus/programs/p.ms"
  printf 'system\n' >"$TOP/std/core/system/index.ms"
  chmod +x "$TOP/src/a.ms"
  printf '#define RUNTIME_VALUE 1\n' >"$TOP/runtime/core.h"
  printf '#define VENDOR_VALUE 1\n' >"$d/shared.h"
  ln -s "$d/shared.h" "$TOP/vendor/lib/shared.h"
  [ ! -x "$TOP/src/a.ms" ] || has_mode=1
  [ ! -L "$TOP/vendor/lib/shared.h" ] || has_link=1
  cp() {
    printf 'portable\n' >>"$d/copies"
    [ "$fail_copy" -eq 0 ] && command cp "$@"
  }
  function /bin/cp() {
    printf 'native\n' >>"$d/copies"
    [ "$fail_copy" -eq 0 ] && [ "$1" = -caL ] || return 1
    if [[ "$real_os" == darwin* ]]; then command /bin/cp "$@"; else shift; command cp -aL "$@"; fi
  }
  for platform in linux-gnu msys darwin-test; do
    OSTYPE=$platform; expected=portable
    [[ "$platform" != darwin* ]] || expected=native
    : >"$d/copies"
    prepare_emit_workspace || { printf 'FAIL support stamp: %s snapshot failed\n' "$platform"; bad=1; break; }
    [ "$(grep -c "^$expected$" "$d/copies")" = 4 ] \
      || { printf 'FAIL support stamp: %s used the wrong copy route\n' "$platform"; bad=1; }
    cmp -s "$TOP/src/a.ms" "$EMIT_WORK/src/a.ms" && { [ "$has_mode" = 0 ] || [ -x "$EMIT_WORK/src/a.ms" ]; } \
      && [ -d "$EMIT_WORK/src/empty dir" ] && { [ "$has_link" = 0 ] || [ ! -L "$EMIT_WORK/vendor/lib/shared.h" ]; } \
      || { printf 'FAIL support stamp: %s changed source bytes/mode or retained a link\n' "$platform"; bad=1; }
  done
  old=$(support_stamp "$d/a") || { printf 'FAIL support stamp: the fixture has no stamp\n'; bad=1; }
  copied=$(support_stamp "$d/b")
  [ "$old" = "$copied" ] || { printf 'FAIL support stamp: same files at another root changed identity\n'; bad=1; }
  printf '#define VENDOR_VALUE 2\n' >"$d/a/vendor/lib/shared.h"
  new=$(support_stamp "$d/a")
  copied=$(support_stamp "$d/b")
  [ "$new" != "$old" ] && [ "$copied" = "$old" ] \
    || { printf 'FAIL support stamp: mutable vendor link changed the snapshot or evaded invalidation\n'; bad=1; }
  while IFS='|' read -r change file; do
    printf '%s\n' "$change" >>"$d/a/$file"
    [ "$(support_stamp "$d/a")" != "$new" ] || { printf 'FAIL support stamp: a change to %s kept the stamp\n' "$file"; bad=1; }
    new=$(support_stamp "$d/a")
  done <<'CHANGES'
x|runtime/core.h
x|std/native.h
x|src/test/corpus/run.ms
x|src/compiler/cc.ms
CHANGES
  while read -r file; do
    printf 'x\n' >>"$d/a/$file"
    [ "$(support_stamp "$d/a")" = "$new" ] || { printf 'FAIL support stamp: a change to %s, which its emit shows, moved the stamp\n' "$file"; bad=1; }
  done <<'CHANGES'
std/a.ms
src/checker/x.ms
src/test/corpus/programs/p.ms
CHANGES
  (tool_ids() { echo clang-99; }; [ "$(support_stamp "$d/a")" != "$new" ]) \
    || { printf 'FAIL support stamp: another host C compiler kept the stamp\n'; bad=1; }
  mkdir -p "$d/bin" "$d/home-bundle/.metascript"
  cat >"$d/bin/msc" <<'FAKE'
#!/bin/sh
if [ -n "$MSC_NATIVE_TOOLCHAIN" ]; then echo "$MSC_NATIVE_TOOLCHAIN/lib/clang/23"; exit 0; fi
pinned=$(cat "$PIN" 2>/dev/null)
for dir in "$TOP_FIXTURE/msc-toolchain" "$HOME/.metascript/toolchains/$pinned" "$HOME/.metascript/msc-toolchain"; do
  [ -n "$pinned" ] && [ "$(cat "$dir/IDENTITY" 2>/dev/null)" = "$pinned" ] && { echo "$dir/lib/clang/23"; exit 0; }
done
echo "native toolchain: no bundle" >&2; exit 1
FAKE
  chmod +x "$d/bin/msc"; printf 'pp\n' >"$d/pin"
  local CAND="$d/bin/msc"; export PIN="$d/pin" TOP_FIXTURE="$TOP"
  new=$(HOME="$d/home-bundle" support_stamp "$d/a")
  mkdir -p "$TOP/msc-toolchain"; printf 'pp\n' >"$TOP/msc-toolchain/IDENTITY"
  [ "$(HOME="$d/home-bundle" support_stamp "$d/a")" != "$new" ] || { printf 'FAIL support stamp: a native toolchain bundle beside the candidate kept the stamp\n'; bad=1; }
  rm -r "$TOP/msc-toolchain"; mkdir -p "$d/home-bundle/.metascript/toolchains/pp"; printf 'pp\n' >"$d/home-bundle/.metascript/toolchains/pp/IDENTITY"
  old=$(HOME="$d/home-bundle" support_stamp "$d/a")
  [ "$old" != "$new" ] || { printf 'FAIL support stamp: a bundle installed under its identity in the MetaScript home kept the stamp\n'; bad=1; }
  mkdir -p "$TOP/msc-toolchain"; printf 'aa\n' >"$TOP/msc-toolchain/IDENTITY"
  [ "$(HOME="$d/home-bundle" support_stamp "$d/a")" = "$old" ] || { printf 'FAIL support stamp: a bundle of another identity beside the candidate, which msc does not select, changed the stamp\n'; bad=1; }
  rm -r "$TOP/msc-toolchain"; printf 'qq\n' >"$d/pin"
  [ "$(HOME="$d/home-bundle" support_stamp "$d/a")" = "$new" ] || { printf 'FAIL support stamp: a pinned identity no bundle carries was not recorded as absent\n'; bad=1; }
  printf 'pp\n' >"$d/pin"
  mkdir -p "$d/env-bundle"; printf 'cc\n' >"$d/env-bundle/IDENTITY"
  [ "$(MSC_NATIVE_TOOLCHAIN="$d/env-bundle" support_stamp "$d/a")" != "$new" ] || { printf 'FAIL support stamp: a bundle named by MSC_NATIVE_TOOLCHAIN kept the stamp\n'; bad=1; }
  old=$(MSC_NATIVE_TOOLCHAIN="$d/env-bundle" support_stamp "$d/a"); printf 'dd\n' >"$d/env-bundle/IDENTITY"
  [ "$(MSC_NATIVE_TOOLCHAIN="$d/env-bundle" support_stamp "$d/a")" != "$old" ] || { printf 'FAIL support stamp: another env-selected bundle kept the stamp\n'; bad=1; }
  mkdir -p "$d/h1/.metascript/zig" "$d/h2/.metascript/zig"
  printf '#!/bin/sh\necho 9.9.9\n' >"$d/h1/.metascript/zig/zig"; chmod +x "$d/h1/.metascript/zig/zig"
  cp "$d/h1/.metascript/zig/zig" "$d/h2/.metascript/zig/zig"
  old=$(HOME="$d/h1" support_stamp "$d/a")
  [ "$old" != "$new" ] || { printf 'FAIL support stamp: a managed zig beside a different PATH zig kept the stamp\n'; bad=1; }
  [ "$(HOME="$d/h2" support_stamp "$d/a")" = "$old" ] || { printf 'FAIL support stamp: the same managed zig version at another path changed the stamp\n'; bad=1; }
  printf '#!/bin/sh\necho 9.9.8\n' >"$d/h2/.metascript/zig/zig"
  [ "$(HOME="$d/h2" support_stamp "$d/a")" != "$old" ] || { printf 'FAIL support stamp: another managed zig version kept the stamp\n'; bad=1; }
  printf 'export default {};\n' >"$d/build.ms"
  [ "$(support_stamp "$d/a")" != "$new" ] || { printf 'FAIL support stamp: an ambient build.ms above the workspace kept the stamp\n'; bad=1; }
  mkdir -p "$d/b/src/raiser" "$d/b/src/codegen/raiser"; printf 'v1\n' >"$d/b/src/raiser/vm.ms"
  old=$(raiser_stamp "$d/b"); printf 'v2\n' >"$d/b/src/raiser/vm.ms"
  [ "$(raiser_stamp "$d/b")" != "$old" ] || { printf 'FAIL support stamp: a change to the Raiser VM kept the raiser stamp\n'; bad=1; }
  fail_copy=1
  if prepare_emit_workspace; then printf 'FAIL support stamp: a failed copy was accepted\n'; bad=1; fi
  rm -rf "$d"
  return $bad
)

program_key_self_test() (
  local d got before bad=0 EMIT_WORK
  d=$(mktemp -d) || return 1
  EMIT_WORK=$d
  mkdir -p "$d/src/test/corpus/programs/dir" "$d/src/test/corpus/programs/escape"
  printf 'console.log(1);\n' >"$d/src/test/corpus/programs/plain.ms"
  printf 'export const v = 1;\n' >"$d/src/test/corpus/programs/dir/helper.ms"
  printf 'import { v } from "./helper";\n' >"$d/src/test/corpus/programs/dir/main.ms"
  printf "import { v } from '../plain';\n" >"$d/src/test/corpus/programs/escape/main.ms"
  mkdir -p "$d/flat/src/test/corpus/programs"
  printf 'console.log(1);\n' >"$d/flat/src/test/corpus/programs/only.ms"
  got=$(EMIT_WORK="$d/flat"; reusable_programs) || { printf 'FAIL program keys: programs without relative imports failed the scan\n'; bad=1; }
  [ "${got%% *}" = only ] || { printf 'FAIL program keys: a lone program without relative imports was not reusable\n'; bad=1; }
  rm -rf "$d/flat"
  got=$(reusable_programs | sort)
  printf '%s\n' "$got" | grep -q '^plain ' && printf '%s\n' "$got" | grep -q '^dir ' \
    || { printf 'FAIL program keys: a self-contained program was not reusable\n'; bad=1; }
  ! printf '%s\n' "$got" | grep -q '^escape ' || { printf 'FAIL program keys: a single-quoted import outside the program was reused\n'; bad=1; }
  before=$got
  printf 'console.log(1);\r\n' >"$d/src/test/corpus/programs/plain.ms"
  got=$(reusable_programs | sort)
  [ "$(grep '^plain ' <<<"$got")" != "$(grep '^plain ' <<<"$before")" ] || { printf 'FAIL program keys: changed program bytes kept the key\n'; bad=1; }
  printf 'export const v = 2;\n' >"$d/src/test/corpus/programs/dir/helper.ms"
  got=$(reusable_programs | sort)
  [ "$(grep '^dir ' <<<"$got")" != "$(grep '^dir ' <<<"$before")" ] || { printf 'FAIL program keys: changed helper bytes kept the directory key\n'; bad=1; }
  rm -rf "$d"
  return $bad
)

concurrent_gates_self_test() (
  local d bad=0 g i pid
  d=$(mktemp -d) || return 1
  gate_flow() {
    local g=$1 o=$2 i n TOP="$d/$1/repo" OUT="$d/$1/out" EMIT_WORK
    EMIT_WORK=$(emit_work_of "$OUT") || return 1
    cd "$TOP" || return 1
    for i in 1 2 3; do
      prepare_emit_workspace || { printf 'FAIL concurrent gates: %s could not prepare its emit workspace\n' "$g"; return 1; }
      : >"$d/ready.$g.$i"
      for n in $(seq 50); do [ ! -e "$d/ready.$o.$i" ] || break; sleep 0.1; done
      [ -z "$(grep -rLx "$g" "$EMIT_WORK/src" "$EMIT_WORK/std" "$EMIT_WORK/runtime" "$EMIT_WORK/vendor")" ] \
        || { printf 'FAIL concurrent gates: %s read a tree that is not its own\n' "$g"; return 1; }
    done
  }
  for g in a b; do
    mkdir -p "$d/$g/repo/src" "$d/$g/repo/std/core/system" "$d/$g/repo/runtime" "$d/$g/repo/vendor"
    for i in src/f std/core/system/index.ms runtime/f vendor/f; do printf '%s\n' "$g" >"$d/$g/repo/$i"; done
  done
  gate_flow a b >"$d/a.log" 2>&1 & pid=$!
  gate_flow b a >"$d/b.log" 2>&1 || bad=1
  wait "$pid" || bad=1
  [ "$bad" -eq 0 ] || cat "$d/a.log" "$d/b.log"
  rm -rf "$d"
  return $bad
)

result_cache_self_test() (
  local d bad=0 EMIT RESULTS OUT KNOWN KNOWN_LOCAL HOME raiser_on=0 only_csv="" got w pid i; local -a writers=()
  d=$(mktemp -d) || return 1
  EMIT="$d/emit" RESULTS="$d/results" OUT="$d/out" KNOWN="$d/known.json" KNOWN_LOCAL="$d/none.json" HOME="$d/home"
  mkdir -p "$EMIT" "$OUT" "$HOME"
  printf '{"corpus":{"p3 [c]":{"note":"n"}}}\n' >"$KNOWN"
  printf 'p5\n' >"$OUT/flaky.ids"
  printf '%s\n' "p1 h1@a/p1.ms;" "p2 h2@a/p2.ms;" "p3 h3@a/p3.ms;" "p4 h4@a/p4.ms;" "p5 h5@a/p5.ms;" >"$EMIT/pkeys"
  printf '%s a/%s.ms\n' p1 p1 p2 p2 p3 p3 p4 p4 p5 p5 >"$EMIT/programs"
  emits() { printf 'p1\tc1\t%s\t0\t3\np2\tc2\tj2\t0\t3\np3\tc3\tj3\t0\t3\np4\t\tj4\t1\t0\np5\tc5\tj5\t0\t3\n' "${1:-j1}" >"$EMIT/cand.sig"; }
  key_of() { awk -F'\t' -v n="$1" '$1 == n { print $2 }' "$EMIT/keys.corpus"; }
  todo() { unrecorded "$1" <"$EMIT/programs" | paste -sd, -; }
  lane_log() {
    printf '  ✓ p1 [c] — ok\n  ✗ FAIL p2 [c] — red\n  ✓ p3 [c] — ok\n  ✓ p5 [c] — ok\n  4 pass · 1 fail · 0 xfail · 0 xpass\n4 pass · 1 fail · 0 xfail · 0 xpass\n' >"$OUT/$1.log"
  }
  emits; write_keys stamp1 ""; : >"$EMIT/keys.ok"
  got=$(todo corpus)
  [ "$got" = p1,p2,p3,p4,p5 ] || { printf 'FAIL result cache: a cold cache must run every program, got "%s"\n' "$got"; bad=1; }
  lane_log corpus; record_passes corpus 1
  got=$(todo corpus)
  [ "$got" = p2,p3,p4,p5 ] || { printf 'FAIL result cache: only the program that passed may be recorded (not a red, a known red, a flaky or an unkeyed one), run "%s"\n' "$got"; bad=1; }
  [ "$(todo san)" = p1,p2,p3,p4,p5 ] || { printf 'FAIL result cache: a corpus pass skipped the san lane\n'; bad=1; }
  emits j1x; write_keys stamp1 ""
  [ "$(todo corpus)" = p1,p2,p3,p4,p5 ] || { printf 'FAIL result cache: a changed JS emit must run its program\n'; bad=1; }
  emits; write_keys stamp2 ""
  [ "$(todo corpus)" = p1,p2,p3,p4,p5 ] || { printf 'FAIL result cache: a changed support stamp must run every program\n'; bad=1; }
  write_keys stamp1 ""
  [ "$(todo corpus)" = p2,p3,p4,p5 ] || { printf 'FAIL result cache: the record did not survive an unrelated stamp change and back\n'; bad=1; }
  printf 'p1 h1x@a/p1.ms;\n' >"$EMIT/pkeys.new"; sed 1d "$EMIT/pkeys" >>"$EMIT/pkeys.new"; mv "$EMIT/pkeys.new" "$EMIT/pkeys"; write_keys stamp1 ""
  [ "$(todo corpus)" = p1,p2,p3,p4,p5 ] || { printf 'FAIL result cache: a changed program file must run its program\n'; bad=1; }
  printf '%s\n' "p1 h1@a/p1.ms;" "p2 h2@a/p2.ms;" "p3 h3@a/p3.ms;" "p4 h4@a/p4.ms;" "p5 h5@a/p5.ms;" >"$EMIT/pkeys"
  emits j1x; write_keys stamp1 ""; lane_log san; record_passes san 1
  emits; write_keys stamp1 ""
  [ "$(todo san)" = p2,p4,p5 ] || { printf 'FAIL result cache: a JS-only emit change must not run the san lane, run "%s"\n' "$(todo san)"; bad=1; }
  [ "$(todo corpus)" = p2,p3,p4,p5 ] || { printf 'FAIL result cache: the earlier corpus record was lost, run "%s"\n' "$(todo corpus)"; bad=1; }
  raiser_on=1; write_keys stamp1 raiser1
  [ "$(todo corpus)" = p1,p2,p3,p4,p5 ] || { printf 'FAIL result cache: a pass without the raiser cell satisfied a raiser run\n'; bad=1; }
  rm -rf "$RESULTS/corpus"
  lane_log corpus; record_passes corpus 1
  raiser_on=0; write_keys stamp1 ""
  [ "$(todo corpus)" = p2,p3,p4,p5 ] || { printf 'FAIL result cache: a raiser pass did not satisfy a run without the raiser cell\n'; bad=1; }
  rm -rf "$RESULTS"; emits; write_keys stamp1 ""
  printf '  ✓ p1 [c] — ok\n  ✗ FAIL p2 [c] — red\n' >"$OUT/corpus.log"; record_passes corpus 1
  printf '  ✓ p1 [c] — ok\n3 pass · 0 fail · 0 xfail · 0 xpass\n\nTIMEOUT after 5400s, process tree killed: x\n' >"$OUT/corpus.log"; record_passes corpus 1
  printf '  ✓ p1 [c] — ok\n3 pass · 1 fail · 0 xfail · 0 xpass\n' >"$OUT/corpus.log"; record_passes corpus 1
  printf '3 pass · 0 fail · 0 xfail · 0 xpass\n' >"$OUT/corpus.log"; record_passes corpus 77
  (MSCORPUS_FILTER=p; lane_log corpus; record_passes corpus 1)
  printf '  ✓ p1 [c] — ok\n  ✗ FAIL q9 [c] — red\n4 pass · 1 fail · 0 xfail · 0 xpass\n' >"$OUT/corpus.log"; record_passes corpus 1
  [ ! -e "$RESULTS/corpus" ] || [ -z "$(find "$RESULTS/corpus" -type f)" ] \
    || { printf 'FAIL result cache: a lane that did not finish, a timeout, an uncounted red, a red the select never ran, a blocked host or a narrowed environment recorded a pass\n'; bad=1; }
  printf '  ✓ p1 [c] — ok\n3 pass · 0 fail · 0 xfail · 0 xpass\n' >"$OUT/corpus.log"; only_csv=p1; : >"$OUT/corpus.scope"
  record_passes corpus 0
  [ "$(todo corpus)" = p2,p3,p4,p5 ] || { printf 'FAIL result cache: a program the narrowed run did not run was recorded, run "%s"\n' "$(todo corpus)"; bad=1; }
  only_csv=""
  rm -rf "$RESULTS"; mkdir -p "$RESULTS/corpus"; printf 'p1\n' >"$d/passed"
  for w in 1 2 3; do (for i in $(seq 25); do record_keys corpus corpus "$d/passed" || exit 1; done) & writers+=($!); done
  while [ -n "$(jobs -r)" ]; do
    [ -z "$(find "$RESULTS/corpus" -type f ! -name '.tmp.*' -empty)" ] || { printf 'FAIL result cache: a reader saw a half-written record\n'; bad=1; break; }
  done
  for pid in "${writers[@]}"; do wait "$pid" || { printf "FAIL result cache: a concurrent writer failed\n"; bad=1; }; done
  [ "$(find "$RESULTS/corpus" -type f | wc -l | tr -d ' ')" = 1 ] && [ "$(cat "$RESULTS/corpus/$(key_of p1)")" = p1 ] \
    || { printf 'FAIL result cache: three gates writing one record left %s files\n' "$(find "$RESULTS/corpus" -type f | wc -l)"; bad=1; }
  touch -t "$(perl -e '@t = localtime(time - 8 * 86400); printf "%04d%02d%02d%02d%02d", $t[5] + 1900, $t[4] + 1, @t[3, 2, 1]')" "$RESULTS/corpus/$(key_of p1)"
  printf 'p2\n' >"$RESULTS/corpus/old"; touch -t 200001010000 "$RESULTS/corpus/old"
  mkdir -p "$HOME/.metascript/cache/gate-ctl/v1/entries/ctl-old" "$HOME/.metascript/cache/gate-ctl/v1/entries/ctl-live"
  touch -t 200001010000 "$HOME/.metascript/cache/gate-ctl/v1/entries/ctl-old"
  [ "$(todo corpus)" = p2,p3,p4,p5 ] || { printf 'FAIL result cache: the refresh test needs the recorded program skipped\n'; bad=1; }
  trim_results
  [ -f "$RESULTS/corpus/$(key_of p1)" ] || { printf 'FAIL result cache: a record read today was trimmed\n'; bad=1; }
  [ ! -e "$RESULTS/corpus/old" ] || { printf 'FAIL result cache: a record untouched for years was kept\n'; bad=1; }
  { [ ! -e "$HOME/.metascript/cache/gate-ctl/v1/entries/ctl-old" ] && [ -d "$HOME/.metascript/cache/gate-ctl/v1/entries/ctl-live" ]; } \
    || { printf 'FAIL result cache: the sweep of the retired control cache kept an old entry or removed a recent one\n'; bad=1; }
  rm -rf "$d"
  return $bad
)

result_flow_self_test() (
  local d bad=0 TOP OUT EMIT EMIT_WORK CAND RESULTS HOME GATE_SELECT_LEDGER KNOWN KNOWN_LOCAL EXE_SUFFIX="" select=1 selected=0 select_label=corpus raiser_on=0 corpus_key=corpus only_csv=""
  d=$(mktemp -d) || return 1
  TOP="$d/repo" OUT="$d/out" EMIT="$d/out/emit" EMIT_WORK="$d/out/emit-work" CAND="$d/out/msc" RESULTS="$d/results" HOME="$d/home"
  GATE_SELECT_LEDGER="$d/select.tsv" KNOWN="$d/known.json" KNOWN_LOCAL="$d/none.json"
  mkdir -p "$TOP/src/test/corpus/programs" "$TOP/std/core/system" "$TOP/runtime" "$TOP/vendor" "$OUT" "$HOME"
  printf 'x\n' >"$TOP/std/core/system/index.ms"; printf '{}\n' >"$KNOWN"; : >"$OUT/flaky.ids"
  printf 'one\n' >"$TOP/src/test/corpus/programs/a.ms"; printf 'two\n' >"$TOP/src/test/corpus/programs/b.ms"
  cat >"$CAND" <<'FAKE'
#!/usr/bin/env bash
case " $* " in *" --emit=c "*) mkdir -p out/debug && cp "$2" out/debug/p.c ;; esac
for a; do case $a in --output=*) cp "$2" "${a#--output=}" ;; esac; done
FAKE
  chmod +x "$CAND"
  pass_log() { printf '  ✓ a [c] — ok\n  ✓ b [c] — ok\n2 pass · 0 fail · 0 xfail · 0 xpass\n' >"$OUT/corpus.log"; }
  select_programs >/dev/null
  [ "$(paste -sd, "$EMIT/only.corpus")" = a,b ] || { printf 'FAIL result flow: a cold select did not keep both programs\n'; bad=1; }
  only_csv=a,b; pass_log; record_passes corpus 0; only_csv=""
  select_programs >/dev/null
  [ ! -s "$EMIT/only.corpus" ] || { printf 'FAIL result flow: recorded programs were selected again: %s\n' "$(paste -sd, "$EMIT/only.corpus")"; bad=1; }
  printf 'one changed\n' >"$TOP/src/test/corpus/programs/a.ms"
  select_programs >/dev/null
  [ "$(paste -sd, "$EMIT/only.corpus")" = a ] || { printf 'FAIL result flow: an edited program was not the only one selected: %s\n' "$(paste -sd, "$EMIT/only.corpus")"; bad=1; }
  [ "$(grep -c '	select-cache	' "$GATE_SELECT_LEDGER")" = 3 ] || { printf 'FAIL result flow: select wrote no ledger row\n'; bad=1; }
  rm -rf "$RESULTS" "$EMIT"
  whole_keys >/dev/null; pass_log; record_passes corpus 0
  rm -rf "$EMIT"; select_programs >/dev/null
  [ ! -s "$EMIT/only.corpus" ] || { printf 'FAIL result flow: a whole run recorded no pass for the next narrowed gate\n'; bad=1; }
  rm -rf "$EMIT"; GATE_ADOPT=0 whole_keys >/dev/null
  [ ! -e "$EMIT/keys.ok" ] || { printf 'FAIL result flow: GATE_ADOPT=0 still keyed the run\n'; bad=1; }
  mkdir -p "$TOP/src/raiser" "$TOP/src/codegen/raiser" "$TOP/src/transform" "$TOP/src/compiler/meta"
  printf 'vm\n' >"$TOP/src/raiser/vm.ms"; printf 'rl\n' >"$TOP/src/transform/raiserLowering.ms"; printf 'ht\n' >"$TOP/src/compiler/meta/hostTable.ms"
  rm -rf "$RESULTS" "$EMIT"; select_programs >/dev/null; only_csv=a,b; pass_log; record_passes corpus 0; only_csv=""
  printf 'one edited\n' >"$TOP/src/test/corpus/programs/a.ms"
  ran() { if [ -e "$EMIT/keys.ok" ]; then paste -sd, "$EMIT/only.corpus"; else printf 'nothing, select gave up'; fi; }
  raiser_scope $'src/test/corpus/programs/a.ms\ndocs/TESTING.md'; rm -rf "$EMIT"; select_programs >/dev/null
  { [ "$raiser_on" = 1 ] && [ "$(ran)" = a ]; } \
    || { printf 'FAIL result flow: a raiser run reached only by corpus programs ran a program with a plain pass, raiser %s, ran %s\n' "$raiser_on" "$(ran)"; bad=1; }
  raiser_scope $'src/test/corpus/programs/a.ms\nsrc/raiser/vm.ms'; rm -rf "$EMIT"; select_programs >/dev/null
  { [ "$raiser_on" = 1 ] && [ "$(ran)" = a,b ]; } \
    || { printf 'FAIL result flow: a plain pass satisfied a raiser run reached by a raiser source, raiser %s, ran %s\n' "$raiser_on" "$(ran)"; bad=1; }
  rm -rf "$d"
  return $bad
)

emit_root_self_test() (
  local d bad=0 r got1 got2
  d=$(mktemp -d) || return 1
  cat >"$d/fake" <<'FAKE'
#!/usr/bin/env bash
case " $* " in *" --emit=c "*) mkdir -p out/debug && { printf '#line 1 "%s"\n' "$2"; cat "$2"; } >out/debug/p.c ;; esac
for a; do case $a in --output=*) { printf '%s\n' "$2"; cat "$2"; } >"${a#--output=}" ;; esac; done
FAKE
  chmod +x "$d/fake"
  for r in r1 r2 r3; do
    mkdir -p "$d/$r/work/src"
    printf '%s\n' "$([ "$r" = r3 ] && echo b || echo a)" >"$d/$r/work/src/p.ms"
  done
  got1=$(printf 'p %s\n' "$d/r1/work/src/p.ms" | EMIT_WORK="$d/r1/work" emit_side "$d/fake" "$d/r1/work/e")
  got2=$(printf 'p %s\n' "$d/r2/work/src/p.ms" | EMIT_WORK="$d/r2/work" emit_side "$d/fake" "$d/r2/work/e")
  [ "$got1" = "$got2" ] || { printf 'FAIL emit root: the same program under two work roots signed differently\n'; bad=1; }
  got2=$(printf 'p %s\n' "$d/r3/work/src/p.ms" | EMIT_WORK="$d/r3/work" emit_side "$d/fake" "$d/r3/work/e")
  [ "$got1" != "$got2" ] || { printf 'FAIL emit root: a changed program kept its signature\n'; bad=1; }
  rm -rf "$d"
  return $bad
)

emit_env_self_test() (
  local d got bad=0 EMIT_WORK=""
  d=$(mktemp -d) || return 1
  printf '#!/usr/bin/env bash\nfor a; do case $a in --output=*) env | grep "^MSC" | sort >"${a#--output=}" ;; esac; done\nexit 0\n' >"$d/fake"
  chmod +x "$d/fake"
  printf 'p %s/p.ms\n' "$d" | MSC_GATE_PROBE=leak MSC_NATIVE_TOOLCHAIN=/bundle emit_side "$d/fake" "$d/e" >/dev/null
  got=$(cat "$d/e/1/out.js" 2>/dev/null)
  [ -f "$d/e/1/out.js" ] || { printf 'FAIL emit env: probe emit did not run\n'; bad=1; }
  [ "$got" = MSC_NATIVE_TOOLCHAIN=/bundle ] || { printf 'FAIL emit env: emits saw %s, want only the toolchain the lanes use\n' "$got"; bad=1; }
  rm -rf "$d"
  return $bad
)

emit_many_self_test() (
  local d bad=0 both one GATE_EMIT_DIR
  d=$(mktemp -d) || return 1
  GATE_EMIT_DIR="$d/e"
  cat >"$d/fake" <<'FAKE'
#!/usr/bin/env bash
case "$2" in */broken.ms) echo "error in $2"; exit 1 ;; esac
case " $* " in *" --emit=c "*) mkdir -p out/debug && cp "$2" out/debug/p.c && cp "$2" out/q.c ;; esac
for a; do case $a in --output=*) cp "$2" "${a#--output=}" ;; esac; done
FAKE
  chmod +x "$d/fake"
  printf 'a\n' >"$d/a.ms"; printf 'b\n' >"$d/b.ms"; printf 'x\n' >"$d/broken.ms"
  both=$(emit_one "$d/fake" 1 a "$d/a.ms" 2 b "$d/b.ms" 3 broken "$d/broken.ms")
  one=$(emit_one "$d/fake" 9 a "$d/a.ms")
  [ "$(sed -n 1p <<<"$both")" = "$one" ] || { printf 'FAIL emit batch: a program signed differently beside others\n'; bad=1; }
  awk -F'\t' 'NR == 1 { c = $2; j = $3 } NR == 2 && ($2 == c || $3 == j) { bad = 1 } END { exit bad }' <<<"$both" \
    || { printf 'FAIL emit batch: two programs shared a signature\n'; bad=1; }
  [ "$(cut -f1,4,5 <<<"$both" | tr '\t\n' ' |')" = "a 0 2|b 0 2|broken 1 0|" ] \
    || { printf 'FAIL emit batch: names, exit codes or C file counts are off: %s\n' "$(cut -f1,4,5 <<<"$both" | tr '\t\n' ' |')"; bad=1; }
  mkdir "$d/other"; printf 'x\n' >"$d/other/broken.ms"
  [ "$(emit_one "$d/fake" 3 broken "$d/other/broken.ms" | cut -f2)" != "$(sed -n 3p <<<"$both" | cut -f2)" ] \
    || { printf 'FAIL emit batch: two different failures shared a signature\n'; bad=1; }
  [ "$(uname -s)" != Linux ] || [ "$(cap_emit_memory_on_linux; ulimit -v)" = "$EMIT_VMEM_KB" ] \
    || { printf 'FAIL emit batch: a program emit runs without the %s KB address-space cap\n' "$EMIT_VMEM_KB"; bad=1; }
  rm -rf "$d"
  return $bad
)

slow_starts_self_test() {
  [ "$(slow_starts 2 sleep 0.6)" = 2 ] || { printf 'FAIL slow starts: two 0.6 s starts were not counted\n'; return 1; }
  [ "$(slow_starts 2 :)" = 0 ] || { printf 'FAIL slow starts: an instant start was counted\n'; return 1; }
}

runner_src() {
  case "$1" in
    corpus|san|tsan) printf 'src/test/corpus/run.ms' ;;
    fmt) printf 'src/test/fmt/run.ms' ;;
  esac
}
runner_path() {
  local src
  src=$(runner_src "$1")
  printf '%s/%s-runner%s' "$OUT" "$(basename "$(dirname "$src")")" "$EXE_SUFFIX"
}
runner_compiler() {
  case "$1" in
    fmt) printf '%s' "$CAND" ;;
    *) printf '%s' "$BUILDER" ;;
  esac
}
build_runner() {
  local src out
  src=$(runner_src "$1")
  [ -n "$src" ] || return 0
  case " $runners_built " in *" $src "*) return 0 ;; esac
  runners_built="$runners_built $src"
  out=$(runner_path "$1")
  rm -f "$out"
  env -u NO_COLOR -u FORCE_COLOR "$(runner_compiler "$1")" build "$src" --output="$out" >"${out%"$EXE_SUFFIX"}.log" 2>&1 \
    || say "gate: FAIL could not build $src to $out, see ${out%"$EXE_SUFFIX"}.log"
}

lane_cmd() {
  case "$1" in
    build) printf '%s build src/index.ms --danger %s --output=%s' "$BUILDER" "$CC_FLAG" "$CAND" ;;
    boundary) printf '%s run --target=raiser src/test/nativeBuildBoundary.ms %s; r=$?; %s run --target=raiser src/test/projectConfigCommands.ms %s || r=1; %s run --target=raiser src/test/preludePackKey.ms %s || r=1; %s run --target=raiser src/test/packageGitDeps.ms %s || r=1; exit $r' "$CAND" "$CAND" "$CAND" "$CAND" "$CAND" "$CAND" "$CAND" "$CAND" ;;
    cache) printf '%s run --target=raiser src/test/cache/run.ms %s' "$CAND" "$CAND" ;;
    corpus) printf '%s%sMSC=%s %s' "$narrow" "$([ "$raiser_on" -eq 1 ] && printf 'MSCORPUS_RAISER=1 ')" "$CAND" "$(runner_path corpus)" ;;
    san) printf '%sMSCORPUS_SAN=1 MSC=%s %s' "$narrow" "$CAND" "$(runner_path san)" ;;
    tsan) printf '%sMSCORPUS_TSAN=1 MSC=%s %s' "$narrow" "$CAND" "$(runner_path tsan)" ;;
    fmt) r=$(fmt_roots); printf '%s%s' "${r:+MSFMT_ROOTS=$r }" "$(runner_path fmt)" ;;
    lsp) printf 'MSC=%s %s run --target=raiser src/test/lsp/run.ms' "$CAND" "$CAND" ;;
  esac
}

GRAPH_RUN="$(date +%s).$$"
GRAPH_LANES="boundary build cache corpus crypto fmt guard hcr lsp san solana suite tests toolchain tools tsan wasmmix"
GRAPH_LANES_WINDOWS="boundary build cache corpus crypto fmt guard lsp san solana suite tests toolchain tools"
graph_lanes_default() {
  [ "$3" -eq 0 ] || return 0
  case "$1" in Linux) printf '%s' "$GRAPH_LANES" ;; Darwin) printf '%s' "${GRAPH_LANES/ tsan/}" ;; MINGW*|MSYS*|CYGWIN*) printf '%s' "$GRAPH_LANES_WINDOWS" ;; esac
}
through_graph() { case " ${GATE_GRAPH_LANES:-} " in *" $1 "*) return 0 ;; esac; return 1; }
# A part the host's memory pressure killed runs again; one its time limit killed exits 137 too, prints TIMEOUT after, and would
# only time out again: the c tier did, to the lane limit, on d87 and on iter-fusion's Mac land (2026-12-14).
killed_for_memory() { case "$(cat "$1.rc" 2>/dev/null)" in 137|143) ! grep -q '^TIMEOUT after ' "$1" ;; *) return 1 ;; esac; }

graph_lane_log() {
  local dir=$1 lane=$2 f prc rc=0 seen=0 shard
  for f in "$dir/$lane.log" "$dir/$lane".*.log; do
    [ -f "$f" ] || continue
    seen=$((seen + 1))
  done
  for f in "$dir/$lane.log" "$dir/$lane".*.log; do
    [ -f "$f" ] || continue
    awk '{ l[NR] = $0 } END { n = NR; if (n >= 3 && l[n] == "END" && l[n-1] ~ /^RC=[0-9]+$/ && l[n-2] ~ /^SECS=[0-9]+$/) n -= 3; for (i = 1; i <= n; i++) print l[i] }' "$f"
    prc=$(tail -3 "$f" | sed -n 's/^RC=\([0-9][0-9]*\)$/\1/p')
    [ -n "$prc" ] || { printf 'graph: %s ends without its SECS, RC and END lines\n' "${f##*/}"; prc=1; }
    [ "$prc" -eq 0 ] || rc=$prc
    shard=${f##*/}; shard=${shard#"$lane".}; shard=${shard%.log}
    case "$lane" in guard|hcr)
      [ "$prc" -eq 0 ] || grep -q '^FAIL ' "$f" || printf 'FAIL %s shard %s/%s: exit %s with no named failure\n' "$lane" "$shard" "$seen" "$prc" ;;
    esac
  done
  [ "$seen" -gt 0 ] || { printf 'graph: the build wrote no log of lane %s in %s\n' "$lane" "$dir"; return 1; }
  return $rc
}

tool_node() { printf 'tools.%s\n' "$(printf '%s' "$1" | sed 's|/|_|g; s|: |.|g; s| |_|g')"; }

tools_nodes() {
  local p queue=0 release=0 native=0 graph=0
  while IFS=$'\t' read -r _ p; do
    case "$p" in build.ms) graph=1; continue ;; tools/build/*.ms) graph=1 ;; esac
    case "$p" in tools/bundler-plugin/* | src/test/js/declarationBundlers/*) native=1 ;; esac
    [ -f "$p" ] || continue
    case "$p" in
      *.sh)
        tool_node "$p: bash -n"
        # gateTest holds gate.ms to what gate.sh does, so a change to either side runs it (the RAM rule of a test moved in gate.sh
        # alone on 2026-11-30 and gateTest stayed red on main until a slice touching gate.ms ran it)
        [ "$p" != tools/gate.sh ] || { tool_node "$p: self-test"; tool_node "tools/gateTest.ms: run"; }
        case "$p" in tools/wt.sh | tools/landQueue.sh | tools/landQueueTest.sh) queue=1 ;; esac
        case "$p" in tools/release.sh | tools/releaseToolchainTest.sh) release=1 ;; esac ;;
      *.ms)
        tool_node "$p: check"
        case "$p" in
          tools/managedToolchain/archiveBatchContractTest.ms | tools/managedToolchain/windowsEngineProducerTest.ms) ;;
          tools/managedToolchain/*Test.ms) tool_node "$p: run" ;;
          tools/gate.ms | tools/gateTest.ms | tools/gate/*.ms) tool_node "tools/gateTest.ms: run" ;;
        esac ;;
    esac
  done < <(awk -F'\t' '$1=="tools"' "$OUT/why")
  [ "$graph" -eq 0 ] || printf '%s\n' tools.buildGraph
  [ "$release" -eq 0 ] || tool_node "tools/releaseToolchainTest.sh: self-test"
  [ "$queue" -eq 0 ] || tool_node "tools/landQueueTest.sh: self-test"
  [ "$native" -eq 0 ] || { tool_node "tools/bundler-plugin/test.test.mjs: self-test"; tool_node "tools/bundler-plugin/test.mjs: check"; }
}

# a lane node that fails prints its whole log, then `error: lane <name>: ...`, and makes no `lanes` directory: failed_lane_logs
# OUTPUT DIR writes each such log to DIR/<name>.log, the file graph_lane_log reads
failed_lane_logs() {
  awk -v dir="$2" '
    index($0, "error: lane ") == 1 {
      rest = substr($0, 13); c = index(rest, ": ")
      if (c > 1) { f = dir "/" substr(rest, 1, c - 1) ".log"; printf "%s", held > f; close(f) }
      held = ""; next
    }
    { held = held $0 "\n" }
  ' <<<"$1"
}

# lane_nodes_in OUTPUT STATE...: the lane nodes a build's --summary=all shows in one of the states, comma-joined
lane_nodes_in() {
  local out=$1; shift
  printf '%s\n' "$out" | awk -v states=" $* " '{ i = index($0, "- lane "); if (i == 0) next; split(substr($0, i + 7), w, " "); if (w[2] != "" && index(states, " " w[2] " ")) s = s (s == "" ? "" : ",") w[1] } END { print s }'
}

failure_tail() {
  sed $'s/\x1b\\[[0-9;]*m//g' | awk -v count="$1" -v shown=20 '
    { l[NR] = $0 }
    END {
      n = NR; while (n > 0 && l[n] == "") n--
      from = n > count ? n - count : 0
      for (i = 1; i <= from; i++) {
        if (index(l[i], "error") != 1) continue
        if (++errors > shown) continue
        kept[++k] = l[i]
        if (i < from && l[i + 1] ~ /^[ \t]*-->/) kept[++k] = l[i + 1]
      }
      if (k) printf "---- error lines above the last %d lines\n", count
      for (i = 1; i <= k; i++) print kept[i]
      if (errors > shown) printf "---- %d more error line(s) not shown\n", errors - shown
      for (i = from + 1; i <= n; i++) print l[i]
    }'
}

# graph_build NODES: the build of the lanes' nodes with the caller's `more` options
graph_build() {
  env -u NO_COLOR -u FORCE_COLOR "$BUILDER" build --colors=off "-Dlanes=$1" "-Dsubject=$CAND" "-DlaneLimit=$LANE_LIMIT" "-DtestMode=$(test_mode)" ${more[@]+"${more[@]}"} lanes 2>&1
}

run_lane_through_graph() {
  local lane=$1 out dir nodes=$1 red f seen rc green again ran note=""
  local -a more=()
  case "$lane" in
    build) more=("-DcandidateLto=1") ;;
    tools)
      nodes=$(tools_nodes | sort -u | paste -sd, -)
      [ -n "$nodes" ] || return 0 ;;
    tests.core) more=("-DtestShards=$TEST_SHARDS"); [ -z "$joined_csv" ] || more+=("-DjoinedTiers=$joined_csv") ;;
    tests.*) more=("-DtestShards=$TEST_SHARDS") ;;
    suite) [ -z "$suite_skip" ] || more=("-DsuiteSkip=$suite_skip") ;;
    corpus|san|tsan)
      [ "$lane" != corpus ] || more=("-DcorpusRaiser=$raiser_on")
      [ -z "$only_csv" ] || more+=("-DcorpusOnly=$only_csv") ;;
    guard) more=("-DguardShards=${GATE_GUARD_SHARDS:-$PAR}") ;;
    hcr) more=("-DhcrShards=${GATE_HCR_SHARDS:-$PAR}"); hcr_wants_ic_oracle || more+=("-DhcrIcOracle=0") ;;
    solana) solana_wants_replays || more=("-DsolanaReplays=0"); r=$(solana_jobs); [ -z "$r" ] || more+=("-j$r") ;;
    fmt) r=$(fmt_roots); [ -z "$r" ] || more=("-DfmtRoots=$r") ;;
    crypto) [ "$release" -eq 0 ] || more=("-DcryptoSlow=1") ;;
    wasmmix) more=("-DwasmmixModes=$(wasmmix_modes)") ;;
  esac
  more+=("--summary=all")
  out=$(graph_build "$nodes") || {
    red=$(mktemp -d) || return 1
    failed_lane_logs "$out" "$red"
    seen=0
    for f in "$red/$lane.log" "$red/$lane".*.log; do [ ! -f "$f" ] || seen=1; done
    if [ "$seen" -eq 1 ]; then
      # the nodes that passed are stored: building them alone makes their logs readable, and runs nothing
      green=$(lane_nodes_in "$out" success reused)
      if [ -n "$green" ]; then
        again=$(graph_build "$green"); rc=$?
        dir=$(printf '%s\n' "$again" | sed -n 's/^.*Built lanes → //p' | tail -1)
        if [ "$rc" -eq 0 ] && [ -n "$dir" ] && [ -d "$dir" ]; then
          for f in "$dir"/*.log; do [ -f "$red/${f##*/}" ] || cp "$f" "$red/"; done
          ran=$(lane_nodes_in "$again" success)
          [ -z "$ran" ] || note=$(printf 'graph: the second build of lane %s ran %s again: stored by no earlier build' "$lane" "${ran//,/, }")
        else note=$(printf 'graph: the second build of the green nodes of lane %s failed' "$lane"); fi
      fi
      graph_lane_log "$red" "$lane"; rc=$?
      rm -rf "$red"
      [ -z "$note" ] || printf '%s\n' "$note"
      [ "$rc" -eq 0 ] || return "$rc"
    else rm -rf "$red"; fi
    printf '%s\n' "$out" | failure_tail 40; printf 'graph: the build of lane %s failed\n' "$lane"; return 1
  }
  dir=$(printf '%s\n' "$out" | sed -n 's/^.*Built lanes → //p' | tail -1)
  [ -n "$dir" ] && [ -d "$dir" ] || { printf '%s\n' "$out" | failure_tail 40; printf 'graph: the build of lane %s named no log directory\n' "$lane"; return 1; }
  graph_dir=$dir
  case "$lane" in suite|tests.*) record_test_peak "$lane" "$out" ;; esac
  graph_lane_log "$dir" "$lane"
}

test_node() {
  local f=$1 shard=${3:-} name
  [ "$f" != src/index.ms ] || { printf 'suite'; return; }
  name=${f#src/test/}; case $name in */core.ms) name=${name%/core.ms}Core ;; esac; name=${name%/index.ms}; name=${name%.ms}
  shard=${shard#--tests-shard=}
  printf 'tests.%s%s' "$name" "${shard%/*}"
}

test_one_through_graph() {
  local f=$2 part=$3 node rc; shift 3
  node=$(test_node "$f" "$@")
  printf 'gate: test job=%s %s node=%s\n' "${part##*/}" "$*" "$node" >"$part"
  run_lane_through_graph "$node" >>"$part" 2>&1
  rc=$?
  case $rc in 137|143) echo "(exit $rc)" >>"$part" ;; esac
  echo $rc >"$part.rc"
}

graph_lane_self_test() (
  local d got rc bad=0 GATE_GRAPH_LANES="lsp boundary"
  d=$(mktemp -d) || return 1
  got="$(test_node src/index.ms) $(test_node src/test/helpers.ms --tests-in-dir) $(test_node src/test/js/index.ms --tests-in-dir) $(test_node src/test/c/index.ms --tests-in-dir --tests-shard=2/3)"
  [ "$got" = "suite tests.helpers tests.js tests.c2" ] || { printf 'FAIL graph lanes: the node of a test job: %s\n' "$got"; bad=1; }
  got="$(graph_lanes_default Linux 0 0)|$(graph_lanes_default Darwin 0 0)|$(graph_lanes_default MINGW64_NT-10.0 0 0)|$(graph_lanes_default Linux 1 0)|$(graph_lanes_default Linux 0 1)|$(graph_lanes_default Darwin 1 1)"
  [ "$got" = "$GRAPH_LANES|boundary build cache corpus crypto fmt guard hcr lsp san solana suite tests toolchain tools wasmmix|boundary build cache corpus crypto fmt guard lsp san solana suite tests toolchain tools|$GRAPH_LANES||" ] || { printf 'FAIL graph lanes: the default by platform and mode: %s\n' "$got"; bad=1; }
  OUT=$d
  printf 'tools\ttools/gate.sh\ntools\ttools/gate.ms\nbuild\ttools/release.sh\ntools\ttools/wt.sh\ntools\ttools/managedToolchain/archiveTest.ms\ntools\ttools/managedToolchain/archiveBatchContractTest.ms\ntools\ttools/gone.sh\ntools\tsrc/test/js/declarationBundlers/run.mjs\n' >"$d/why"
  got=$(tools_nodes | tr '\n' ' ')
  [ "$got" = "tools.tools_gate.sh.bash_-n tools.tools_gate.sh.self-test tools.tools_gateTest.ms.run tools.tools_gate.ms.check tools.tools_gateTest.ms.run tools.tools_wt.sh.bash_-n tools.tools_managedToolchain_archiveTest.ms.check tools.tools_managedToolchain_archiveTest.ms.run tools.tools_managedToolchain_archiveBatchContractTest.ms.check tools.tools_landQueueTest.sh.self-test tools.tools_bundler-plugin_test.test.mjs.self-test tools.tools_bundler-plugin_test.mjs.check " ] \
    || { printf 'FAIL graph lanes: the tool nodes of the paths a change touches: %s\n' "$got"; bad=1; }
  printf 'tools\tbuild.ms\ntools\ttools/build/removed.ms\n' >"$d/why"
  got=$(tools_nodes)
  [ "$got" = tools.buildGraph ] || { printf 'FAIL graph lanes: graph edits select its contract tests once: %s\n' "$got"; bad=1; }
  run_lane_through_graph() { printf 'ran %s with %s argument(s)\n' "$1" "$#"; return 143; }
  test_one_through_graph cand src/test/c/index.ms "$d/c.part" --tests-in-dir --tests-shard=0/3
  got=$(cat "$d/c.part" "$d/c.part.rc" | tr '\n' '|')
  [ "$got" = "gate: test job=c.part --tests-in-dir --tests-shard=0/3 node=tests.c0|ran tests.c0 with 1 argument(s)|(exit 143)|143|" ] \
    || { printf 'FAIL graph lanes: a test job killed through the graph: %s\n' "$got"; bad=1; }
  test_one_through_graph cand src/test/c/index.ms "$d/c.part" --tests-in-dir --tests-shard=0/3
  grep -qx 'ran tests.c0 with 1 argument(s)' "$d/c.part" || { printf 'FAIL graph lanes: the second run of a killed test job is a plain run of its node: %s\n' "$(sed -n 2p "$d/c.part")"; bad=1; }
  printf 'gate: test job=c.part\nok\n\nTIMEOUT after 5400s, process tree killed\n(exit 137)\n' >"$d/t.part"; echo 137 >"$d/t.part.rc"
  printf 'gate: test job=m.part\n(exit 137)\n' >"$d/m.part"; echo 137 >"$d/m.part.rc"
  printf 'gate: test job=f.part\nFAIL x\n' >"$d/f.part"; echo 1 >"$d/f.part.rc"
  ! killed_for_memory "$d/t.part" && killed_for_memory "$d/m.part" && ! killed_for_memory "$d/f.part" \
    || { printf 'FAIL graph lanes: only a 137 with no TIMEOUT after line is a memory kill that runs again\n'; bad=1; }
  rm -f "$d"/c.part* "$d"/[tmf].part*
  through_graph lsp && through_graph boundary && ! through_graph ls && ! through_graph suite \
    || { printf 'FAIL graph lanes: lsp and boundary are named, ls and suite are not\n'; bad=1; }
  printf 'one\nEND\nFAIL first: broke\n\nSECS=3\nRC=0\nEND\n' >"$d/boundary.a.log"
  printf 'two\n\nTIMEOUT after 5s, process tree killed\n\nSECS=5\nRC=137\nEND\n' >"$d/boundary.b.log"
  printf 'other lane\n\nSECS=1\nRC=1\nEND\n' >"$d/boundaryx.log"
  got=$(graph_lane_log "$d" boundary); rc=$?
  [ "$rc" -eq 137 ] && [ "$got" = "$(printf 'one\nEND\nFAIL first: broke\n\ntwo\n\nTIMEOUT after 5s, process tree killed\n')" ] \
    || { printf 'FAIL graph lanes: two node logs, the second killed: rc=%s out "%s"\n' "$rc" "$got"; bad=1; }
  printf 'whole\n\nSECS=2\nRC=0\nEND\n' >"$d/lsp.log"
  got=$(graph_lane_log "$d" lsp); rc=$?
  [ "$rc" -eq 0 ] && [ "$got" = "$(printf 'whole\n')" ] || { printf 'FAIL graph lanes: one green log: rc=%s out "%s"\n' "$rc" "$got"; bad=1; }
  printf 'cut short\n' >"$d/fmt.log"
  got=$(graph_lane_log "$d" fmt); rc=$?
  [ "$rc" -eq 1 ] && [ "$got" = "$(printf 'cut short\ngraph: fmt.log ends without its SECS, RC and END lines')" ] \
    || { printf 'FAIL graph lanes: a log without its trailer: rc=%s out "%s"\n' "$rc" "$got"; bad=1; }
  printf 'FAIL hcrOne: broke\n\nSECS=4\nRC=1\nEND\n' >"$d/hcr.0.log"
  printf 'crashed without a word\n\nSECS=4\nRC=139\nEND\n' >"$d/hcr.1.log"
  got=$(graph_lane_log "$d" hcr); rc=$?
  [ "$rc" -eq 139 ] && [ "$got" = "$(printf 'FAIL hcrOne: broke\n\ncrashed without a word\n\nFAIL hcr shard 1/2: exit 139 with no named failure')" ] \
    || { printf 'FAIL graph lanes: a shard that dies without naming a failure: rc=%s out "%s"\n' "$rc" "$got"; bad=1; }
  got=$(graph_lane_log "$d" cache); rc=$?
  [ "$rc" -eq 1 ] && [ "$got" = "graph: the build wrote no log of lane cache in $d" ] \
    || { printf 'FAIL graph lanes: no log at all: rc=%s out "%s"\n' "$rc" "$got"; bad=1; }
  mkdir "$d/red"
  failed_lane_logs "$(printf 'noise\nFAIL one: broke\n\nSECS=2\nRC=2\nEND\nerror: lane guard.1: bash -c x exited with 2, expected 0\nboom\n\nSECS=4\nRC=139\nEND\nerror: lane guard.2: bash -c y exited with 139, expected 0\nBuild Summary: 1/3')" "$d/red"
  got=$(graph_lane_log "$d/red" guard); rc=$?
  [ "$rc" -eq 139 ] && [ "$got" = "$(printf 'noise\nFAIL one: broke\n\nboom\n\nFAIL guard shard 2/2: exit 139 with no named failure')" ] \
    || { printf 'FAIL graph lanes: the logs of two failed nodes in a build output: rc=%s out "%s"\n' "$rc" "$got"; bad=1; }
  [ ! -e "$d/red/guard.3.log" ] && [ "$(ls "$d/red" | wc -l)" -eq 2 ] || { printf 'FAIL graph lanes: a failed node log is written per node name and the build summary after the last is no log\n'; bad=1; }
  rm -rf "$d"
  return $bad
)

runner_self_test() {
  local BUILDER=msc CAND=cand CC_FLAG="" narrow="" raiser_on=0 lane cmd bad=0
  for lane in build boundary cache corpus san tsan fmt lsp; do
    cmd=$(lane_cmd "$lane")
    case "$cmd" in *" run src/"*) printf 'FAIL %s links the shared out/debug runner beside other lanes: %s\n' "$lane" "$cmd"; bad=1 ;; esac
  done
  [ "$(runner_compiler fmt)" = "$CAND" ] && [ "$(runner_compiler corpus)" = "$BUILDER" ] \
    || { printf 'FAIL runner compiler: the fmt runner is the formatter under test, so the candidate builds it; fmt %s corpus %s\n' "$(runner_compiler fmt)" "$(runner_compiler corpus)"; bad=1; }
  [ "$(runner_path corpus)" = "$(runner_path san)" ] && [ "$(runner_path corpus)" != "$(runner_path fmt)" ] \
    || { printf 'FAIL runner paths: corpus %s san %s fmt %s\n' "$(runner_path corpus)" "$(runner_path san)" "$(runner_path fmt)"; bad=1; }
  return $bad
}

copy_vendor_self_test() {
  local t bad=0
  t=$(mktemp -d) || return 1
  mkdir -p "$t/src/lib/sub" "$t/dst/lib"
  printf 'x\n' >"$t/src/lib/sub/a.h"; printf 'gitdir: elsewhere\n' >"$t/src/lib/.git"; printf 'old\n' >"$t/dst/lib/keep.h"
  copy_vendor "$t/src" "$t/dst" || { printf 'FAIL copy_vendor: the copy failed\n'; bad=1; }
  [ "$(cat "$t/dst/lib/sub/a.h" 2>/dev/null)" = x ] && [ ! -e "$t/dst/lib/.git" ] && [ -e "$t/dst/lib/keep.h" ] \
    || { printf 'FAIL copy_vendor: the copy must carry files, leave .git behind and keep what the checkout holds\n'; bad=1; }
  rm -rf "$t"
  return $bad
}

emit_width_self_test() (
  local d bad=0 SLOTS_DIR GATES_DIR GATE_PAR="" corpus_build_limit="" full half
  d=$(mktemp -d) || return 1
  SLOTS_DIR="$d/slots" GATES_DIR="$d/gates"
  mkdir -p "$SLOTS_DIR/0" "$GATES_DIR"
  full=$(emit_width)
  mkdir "$SLOTS_DIR/1"
  half=$(emit_width)
  [ "$full" -eq "$(cores)" ] || { printf 'FAIL emit width: a selector alone got %s of %s cores\n' "$full" "$(cores)"; bad=1; }
  [ "$(cores)" -lt 2 ] || [ "$half" -lt "$full" ] || { printf 'FAIL emit width: a selector beside another lane kept %s cores\n' "$half"; bad=1; }
  GATE_PAR=2; [ "$(emit_width)" -le 2 ] || { printf 'FAIL emit width: GATE_PAR did not cap the selector\n'; bad=1; }
  corpus_build_limit=5
  [ "$(cores)" -lt 6 ] || [ "$(build_width 2)" -gt 2 ] || { printf 'FAIL emit width: an explicit build width did not replace the GATE_PAR cap\n'; bad=1; }
  rm -rf "$d"
  return $bad
)

reread_share_self_test() (
  local d bad=0 GATE_PAR=6 PAR=6 corpus_build_limit=6 GATE_PAR_FILE GATE_WORKERS_FILE
  d=$(mktemp -d) || return 1
  GATE_PAR_FILE="$d/par" GATE_WORKERS_FILE="$d/workers"
  reread_share >/dev/null; [ "$GATE_PAR $PAR $corpus_build_limit" = "6 6 6" ] || { printf 'FAIL reread share: absent files changed the share\n'; bad=1; }
  echo 2 >"$GATE_PAR_FILE"; echo 11 >"$GATE_WORKERS_FILE"
  reread_share >/dev/null; [ "$GATE_PAR $corpus_build_limit" = "2 11" ] && [ "$PAR" -le 2 ] || { printf 'FAIL reread share: a written share of 2 lanes and 11 workers gave %s %s %s\n' "$GATE_PAR" "$PAR" "$corpus_build_limit"; bad=1; }
  echo 0 >"$GATE_PAR_FILE"; reread_share >/dev/null; [ "$GATE_PAR" = 2 ] || { printf 'FAIL reread share: a share of 0 lanes was taken\n'; bad=1; }
  rm -rf "$d"
  return $bad
)

# the IC oracle's twelve slices set the hcr lane's wall at 15-22 min each (rtx, 2026-12-10), so a land runs them only for a slice
# that changes the incremental-compilation machinery they compare, and the release ladder always does (tools/gate/lanes.ms)
hcr_wants_ic_oracle() {
  [ "$release" -eq 1 ] || awk -F'\t' '$1=="hcr" && $2 ~ /^src\/(test\/ic|compiler\/transam)\//{f=1} END{exit !f}' "$OUT/why"
}

hcr_oracle_self_test() {
  local d bad=0 got="" paths OUT release
  d=$(mktemp -d) && OUT=$d || return 1
  for paths in "src/compiler/transam/query.ms" "src/compiler/cache.ms" "src/test/ic/cases/a.txt" "std/fs/index.ms" "src/compiler/cacheKey.ms" "src/test/hcr/run.ms"; do
    printf 'hcr\t%s\n' "$paths" >"$d/why"
    release=0; hcr_wants_ic_oracle && got="$got 1" || got="$got 0"
  done
  release=1; : >"$d/why"; hcr_wants_ic_oracle && got="$got 1" || got="$got 0"
  rm -rf "$d"
  [ "$got" = " 1 0 1 0 0 0 1" ] || { printf 'FAIL hcr oracle: which slices run the IC oracle in a land, got%s\n' "$got"; bad=1; }
  return $bad
}

# a land whose diff changes no formatter path formats only its own .ms files, because formatting all 8253 files of src, std and
# neon took 5 min a gate and named no new red in 483 gates (2026-11-26..12-10); --full and --release format every root
FMT_OWN='^src/(compiler/fmt|parser|lexer|ast)/|^src/test/fmt/'
fmt_roots() {
  [ "${land:-0}" -eq 1 ] || return 0
  ! printf '%s\n' "$paths" | grep -qE "$FMT_OWN" || return 0
  printf '%s\n' "$paths" | grep -E '^(src|std)/.*\.ms$' | while IFS= read -r p; do [ ! -f "$p" ] || printf '%s\n' "$p"; done | paste -sd, -
}

fmt_roots_self_test() {
  local d got land paths
  d=$(mktemp -d) || return 1
  mkdir -p "$d/src/utils" "$d/std/x" && touch "$d/src/utils/a.ms" "$d/std/x/b.ms"
  got=$(cd "$d" && land=1 paths=$'src/utils/a.ms\nstd/x/b.ms\nsrc/utils/gone.ms\nruntime/drc.h' fmt_roots)
  got="$got|$(cd "$d" && land=1 paths=$'src/utils/a.ms\nsrc/parser/x.ms' fmt_roots)|$(cd "$d" && land=0 paths=src/utils/a.ms fmt_roots)"
  rm -rf "$d"
  [ "$got" = 'src/utils/a.ms,std/x/b.ms||' ] || { printf 'FAIL fmt roots: a land formats its existing .ms files, a formatter path or a full gate every root: %s\n' "$got"; return 1; }
}

self_test() {
  local bad=0 cases got want log
  cases=$(cat <<'CASES'
src/checker/checkPass.ms|build corpus fmt lsp solana suite tests wasmmix
src/checker/bindNames.ms|build corpus fmt guard lsp solana suite tests wasmmix
src/parser/parser.ms|build corpus fmt suite tests wasmmix
src/lexer/lexer.ms|build corpus fmt suite tests wasmmix
std/meta/node.ms|build corpus fmt guard hcr solana suite tests wasmmix
std/fs/index.ms|boundary build corpus fmt hcr suite tests wasmmix
vendor/miniz/miniz.c|boundary build corpus suite tests wasmmix
src/module/loader.ms|build corpus fmt suite tests wasmmix
src/monomorphize/index.ms|build corpus fmt solana suite tests wasmmix
src/utils/path.ms|build corpus fmt suite tests wasmmix
src/index.ms|boundary build corpus fmt suite tests wasmmix
src/analyzer/inject.ms|build corpus fmt guard san suite tests wasmmix
runtime/drc.h|boundary build corpus guard hcr san suite tests wasmmix
runtime/promise/future.h|boundary build corpus guard hcr san suite tests wasmmix
runtime/actor/actor.h|boundary build corpus guard hcr san suite tests wasmmix
runtime/hcr.c|boundary build corpus hcr suite tests wasmmix
src/codegen/c/expressions.ms|build corpus fmt solana suite tests wasmmix
src/transform/lowering/deferLower.ms|build corpus fmt guard san suite tests wasmmix
src/compiler/cc.ms|boundary build cache corpus fmt solana suite tests toolchain wasmmix
src/compiler/compile.ms|boundary build cache corpus fmt hcr solana suite tests wasmmix
src/compiler/meta/comptime.ms|build corpus fmt guard solana suite tests wasmmix
src/compiler/lsp/server.ms|build fmt lsp suite
src/compiler/transam/query.ms|build fmt hcr lsp suite
src/test/lsp/run.ms|build fmt lsp suite
src/compiler/wasmBoundary/jsSide.ms|build fmt suite wasmmix
src/test/wasmmix/run.ms|build fmt suite wasmmix
src/test/wasmmix/programs/scalars/main.ms|build fmt suite wasmmix
std/process/child.cms|boundary build corpus hcr lsp suite tests wasmmix
runtime/process.h|boundary build corpus hcr lsp suite tests wasmmix
src/compiler/package/install.ms|boundary build fmt suite
src/compiler/meta/hostTable.ms|boundary build corpus fmt guard solana suite tests wasmmix
src/raiser/hostTable.ms|boundary build corpus fmt guard solana suite tests wasmmix
src/test/nativeBuildBoundary.ms|boundary build fmt suite
src/test/cache/run.ms|build cache fmt suite
src/compiler/cache.ms|boundary build cache corpus fmt hcr suite tests wasmmix
src/compiler/fmt/printer.ms|build fmt suite
src/test/c/json.ms|build fmt suite tests
src/test/helpers.ms|build fmt suite tests
src/test/fmt/run.ms|build fmt suite tests
src/test/corpus/programs/804-enumNegativeValue.ms|build corpus fmt san suite
src/test/corpus/run.ms|build corpus fmt san suite
src/test/corpus/hammerAsan.sh|build corpus san suite
src/test/guard/run.ms|build fmt guard suite
src/test/hcr/run.ms|build fmt hcr suite
src/test/ic/run.ms|build fmt hcr suite
src/test/native/programs/x.ms|build fmt suite
examples/hcrProbe/main.ms|build hcr suite
tools/gate.sh|tools
tools/bundler-plugin/vite.js|build tools
tools/bundler-plugin/package.json|build tools
tools/bundler-plugin/test.mjs|build tools
src/test/js/declarationBundlers/run.mjs|build suite tests tools
src/test/js/declarationBundlers/fixtures/primary.ms|build fmt suite tests tools
tools/syncLocalBinary.ms|build tools
tools/crypto/genPcurveTables.ms|build tests tools
tools/solana/escrow.mjs|solana tools
tools/solana/heapProbe.ms|build solana tools
examples/escrow/program.ms|build solana suite
examples/anchorBench/helloworld/program.ms|build solana suite
examples/anchorBench/vault/program.ms|build solana suite
src/test/c/solanaVaultHost.ms|build fmt solana suite tests
src/test/guard/solanaCpiFrame.ms|build fmt guard suite
src/codegen/js/expressions.ms|build corpus fmt suite tests wasmmix
std/crypto/sha256.ms|build corpus fmt hcr solana suite tests wasmmix
std/crypto/pure/sha512.ms|build corpus crypto fmt hcr solana suite tests wasmmix
src/test/crypto/suite.sh|build crypto suite tests
runtime/manual.h|boundary build corpus guard hcr san solana suite tests wasmmix
runtime/manualMm.h|boundary build corpus guard hcr san solana suite tests wasmmix
runtime/mm.h|boundary build corpus guard hcr san solana suite tests wasmmix
runtime/core/system.h|boundary build corpus guard hcr san solana suite tests wasmmix
std/solana/hostMemory.cms|build corpus guard hcr solana suite tests wasmmix
std/solana/core.ms|build corpus fmt guard hcr solana suite tests wasmmix
std/solana/test.ms|build corpus fmt guard hcr solana suite tests wasmmix
runtime/solana/solana.h|boundary build corpus guard hcr solana suite tests wasmmix
runtime/freestanding/musl/pow.c|boundary build corpus hcr solana suite tests wasmmix
docs/TESTING.md|
src/test/known-red.json|
CASES
)
  got=$(printf '%s\n' "$cases" | cut -d'|' -f1 | route_paths | sort -u \
    | awk -F'\t' '{ a[$2] = ($2 in a) ? a[$2] " " $1 : $1 } END { for (p in a) print p "|" a[p] }')
  GOT=$got awk -F'|' '
    BEGIN { n = split(ENVIRON["GOT"], g, "\n"); for (i = 1; i <= n; i++) { k = index(g[i], "|"); m[substr(g[i], 1, k - 1)] = substr(g[i], k + 1) } }
    m[$1] != $2 { printf "FAIL route %s: want \"%s\", got \"%s\"\n", $1, $2, m[$1]; bad = 1 }
    END { exit bad }' <<<"$cases" || bad=1
  INERT_RE=$INERT STD_RE=$SELECT_STD BLIND_RE=$SELECT_BLIND awk -F'|' '
    { got = ($1 !~ ENVIRON["INERT_RE"] && $1 !~ ENVIRON["STD_RE"] && $1 ~ ENVIRON["BLIND_RE"]) ? "blind" : "" }
    got != $2 { printf "FAIL tier-select blind path %s: want \"%s\", got \"%s\"\n", $1, $2, got; bad = 1 }
    END { exit bad }' <<'CASES' || bad=1
src/checker/checkPass.ms|
src/codegen/c/expressions.ms|
src/compiler/cc.ms|blind
src/compiler/compile.ms|blind
src/compiler/toolchain.ms|blind
std/fs/index.ms|
std/core/system/index.rms|blind
std/build/template.txt|blind
runtime/drc.h|blind
src/test/corpus/run.ms|blind
src/test/corpus/programs/804-enumNegativeValue.ms|
CASES
  INERT_RE=$INERT SCAN_RE=$RC_SCAN_PATHS awk -F'|' '
    { got = ($1 !~ ENVIRON["INERT_RE"] && $1 ~ ENVIRON["SCAN_RE"]) ? "rcscan" : "" }
    got != $2 { printf "FAIL emit rc scan %s: want \"%s\", got \"%s\"\n", $1, $2, got; bad = 1 }
    END { exit bad }' <<'CASES' || bad=1
src/codegen/c/statements.ms|rcscan
src/analyzer/inject.ms|rcscan
std/core/string/index.ms|rcscan
runtime/drc.h|rcscan
docs/TESTING.md|
paper/ULTRALOCK.md|
tools/gate.sh|
CASES
  INERT_RE=$INERT RAISER_RE=$RAISER_PATHS awk -F'|' '
    { got = ($1 !~ ENVIRON["INERT_RE"] && $1 ~ ENVIRON["RAISER_RE"]) ? "raiser" : "" }
    got != $2 { printf "FAIL raiser lane %s: want \"%s\", got \"%s\"\n", $1, $2, got; bad = 1 }
    END { exit bad }' <<'CASES' || bad=1
src/raiser/vm.ms|raiser
src/codegen/raiser/emit.ms|raiser
src/transform/raiserLowering.ms|raiser
std/core/date/index.rms|raiser
src/test/corpus/run.ms|raiser
src/compiler/meta/hostTable.ms|raiser
src/test/corpus/programs/1054-comptimeCallFolds.ms|raiser
src/checker/checkPass.ms|raiser
src/analyzer/inject.ms|raiser
src/transform/lowering/destructorLifting.ms|raiser
src/compiler/compile.ms|raiser
std/core/string/index.ms|raiser
src/codegen/c/expressions.ms|
src/codegen/js/emit.ms|
src/compiler/cc.ms|
runtime/drc.h|
std/core/date/index.cms|
std/core/date/index.jms|
CASES
  log=$(mktemp) || return 1
  printf '%s\n' " FAIL  $TOP/src/test/c/json.ms" "  × parses numbers" \
    "NORESULT src/test/handoff/index.ms > no result" "error: 3 type error(s) found" >"$log"
  got=$(reds_of tests "$log" 1 | paste -sd'|' -)
  want="src/test/c/json.ms > parses numbers|src/test/handoff/index.ms > no result"
  [ "$got" = "$want" ] || { printf 'FAIL reds tests: want "%s", got "%s"\n' "$want" "$got"; bad=1; }
  got=$(printf '%s\n' "warning: circular import" "Error: unhandled exception: internal: custody walk" \
    "/r/src/test/lang/valueStorage.ms:579:15: error: call to undeclared function 'incl'" | noresult_cause | paste -sd'|' -)
  want="Error: unhandled exception: internal: custody walk|/r/src/test/lang/valueStorage.ms:579:15: error: call to undeclared function 'incl'"
  [ "$got" = "$want" ] || { printf 'FAIL noresult cause: want "%s", got "%s"\n' "$want" "$got"; bad=1; }
  printf ' FAIL  %s/src/test/c/json.ms\n  × parses numbers\n\342\234[LSP-OPEN] /a.ms parse=1ms\n\223 %s/src/test/c/ok.ms\n FAIL  %s/src/test/c/bigint.ms\n  × unary plus\n' \
    "$TOP" "$TOP" "$TOP" >"$log"
  got=$(reds_of tests "$log" 1 | paste -sd'|' -)
  want="src/test/c/bigint.ms > unary plus|src/test/c/json.ms > parses numbers"
  [ "$got" = "$want" ] || { printf 'FAIL reds tests across a split character: want "%s", got "%s"\n' "$want" "$got"; bad=1; }
  printf '%s\n' " FAIL  C:/Users/p/.metascript/gate-main/b2/src/test/c/json.ms" "  × parses numbers" >"$log"
  got=$(TOP=/c/Users/p/.metascript/gate-main/b2 reds_of tests "$log" 1)
  [ "$got" = "src/test/c/json.ms > parses numbers" ] || { printf 'FAIL reds tests of a Git Bash tree printed as C:/: got "%s"\n' "$got"; bad=1; }
  printf '%s\n' "FAIL  when branch after a -d: value change  expected=two actual=other" \
    "boundary: setup step failed: source baseline (root C:/tmp/msc-native-boundary-1)" "pass  argv  expected=1 actual=1" >"$log"
  got=$(reds_of boundary "$log" 1 | paste -sd'|' -)
  want="setup: source baseline|when branch after a -d: value change"
  [ "$got" = "$want" ] || { printf 'FAIL reds boundary: want "%s", got "%s"\n' "$want" "$got"; bad=1; }
  printf '%s\n' 'LOSSY src/test/handoff/x.ms: fmt changes `await` at 84:10 into `(` at 81:11 of the output' \
    'UNSTABLE src/test/lang/a.ms: second pass differs' '1648 files · 1 lossy · 1 unstable · 0 no-fmt' >"$log"
  got=$(reds_of fmt "$log" 1 | paste -sd'|' -)
  want="src/test/handoff/x.ms|src/test/lang/a.ms"
  [ "$got" = "$want" ] || { printf 'FAIL reds fmt: want "%s", got "%s"\n' "$want" "$got"; bad=1; }
  printf '%s\n' 'FAIL tools/gate.sh: self-test' 'FAIL tools/wt.sh: bash -n' 'FAIL tools/bundler-plugin/test.mjs: check' 'FAIL tools/y.ms: run' 'ok   tools/x.sh: check' >"$log"
  got=$(reds_of tools "$log" 1 | paste -sd'|' -)
  want="tools/bundler-plugin/test.mjs|tools/gate.sh|tools/wt.sh|tools/y.ms"
  [ "$got" = "$want" ] || { printf 'FAIL reds tools: want "%s", got "%s"\n' "$want" "$got"; bad=1; }
  printf '%s\n' 'FAIL solana escrow-build: exit 1' 'FAIL solana heap-replay: exit 1' \
    'FAIL solana std/solana/test.ms: no test result' >"$log"
  got=$(reds_of solana "$log" 1 | paste -sd'|' -)
  want="escrow-build|heap-replay|std/solana/test.ms"
  [ "$got" = "$want" ] || { printf 'FAIL reds: want "%s", got "%s"\n' "$want" "$got"; bad=1; }
  printf '%s\n' 'ok   c std/crypto/pure/portTests.ms 400/400 51s' 'RED  js std/crypto/pure/portTests.ms 398/400 exit 1 40s' \
    '     FAIL x' 'suite: 1/2 cells green, 798/800 tests passed' >"$log"
  got=$(reds_of crypto "$log" 1 | paste -sd'|' -)
  want="js std/crypto/pure/portTests.ms"
  [ "$got" = "$want" ] || { printf 'FAIL reds crypto: want "%s", got "%s"\n' "$want" "$got"; bad=1; }
  printf '%s\n' 'suite: /x/msc is outside /y, so it would test its own std/, not this tree'"'"'s' >"$log"
  got=$(reds_of crypto "$log" 2)
  [ "$got" = "crypto setup" ] || { printf 'FAIL reds crypto setup: want "crypto setup", got "%s"\n' "$got"; bad=1; }
  printf '%s\n' 'unit src/compiler/wasmBoundary/jsSideTest.ms: Tests  1 failed | 5 passed (6)' 'unit src/test/wasmmix/spec.ms: Tests  4 passed (4)' \
    'unit src/test/js/wasmRefusals.ms: ' '  PASS scalars' '  FAIL handleForeign' '    [mixed] stdout differs' 'wasmmix: 122/124 pass' >"$log"
  got=$(reds_of wasmmix "$log" 1 | paste -sd'|' -)
  want="handleForeign|src/compiler/wasmBoundary/jsSideTest.ms|src/test/js/wasmRefusals.ms"
  [ "$got" = "$want" ] || { printf 'FAIL reds wasmmix: want "%s", got "%s"\n' "$want" "$got"; bad=1; }
  printf '%s\n' 'wasmmix setup: emsdk not found at ~/projects/emsdk' >"$log"
  got=$(reds_of wasmmix "$log" 2)
  [ "$got" = "wasmmix setup: emsdk not found at ~/projects/emsdk" ] || { printf 'FAIL reds wasmmix setup: got "%s"\n' "$got"; bad=1; }
  printf '%s\n' 'nothing named' >"$log"
  got=$(reds_of wasmmix "$log" 1)
  [ "$got" = "wasmmix setup: exit 1 with no named failure" ] || { printf 'FAIL reds wasmmix unnamed: got "%s"\n' "$got"; bad=1; }
  rm -f "$log"
  got=$(printf 'key\t%s\tsrc/test/corpus/programs/%s\n' o1 100-file.ms o2 200-dir o3 630-escapes.ms o4 802-nested o5 803-up o6 804-dirty \
    | cat - <(printf 'ref\t\tsrc/test/corpus/programs/%s\n' '630-escapes.ms:"../../../' '802-nested/app/direct.ms:"../' '802-nested/main.ms:"./' '803-up/main.ms:"../') \
      <(printf 'dirty\t\tsrc/test/corpus/programs/%s\n' 804-dirty/main.ms 900-new/main.ms) \
    | program_keys | sort | paste -sd'|' -)
  want="100-file o1;|200-dir o2;|802-nested o4;"
  [ "$got" = "$want" ] || { printf 'FAIL program keys: want "%s", got "%s"\n' "$want" "$got"; bad=1; }
  log=$(mktemp) || return 1
  printf 'x\ny\n' >"$log"
  got=$({ bounded cat; } <"$log" | paste -sd'|' -)
  rm -f "$log"
  [ "$got" = "x|y" ] || { printf 'FAIL bounded inside a pipeline: want "x|y", got "%s"\n' "$got"; bad=1; }
  got=$(TEST_SHARDS=3; test_jobs | awk '{ n++; if ($2 != "-") s++ } NR == 1 { first = $0 } END { printf "%d %d %s", n, s, first }')
  [ "$got" = "20 9 src/test/c/index.ms 0/3" ] || { printf 'FAIL test jobs with 3 shards: got "%s"\n' "$got"; bad=1; }
  got=$(TEST_SHARDS=1; test_jobs | awk '$2 != "-" { s++ } END { printf "%d %d", NR, s }')
  [ "$got" = "14 0" ] || { printf 'FAIL test jobs unsharded: got "%s"\n' "$got"; bad=1; }
  log=$(mktemp -d) || return 1
  mkdir -p "$log/done"
  guard_probe_names | sed 1d | while read -r got; do : >"$log/done/$got"; done
  want=$(guard_probe_names | head -1)
  got=$(unrun_claims "$log"; printf 'rc=%s' "$?")
  rm -rf "$log"
  [ -n "$want" ] && [ "$got" = "FAIL $want: no shard ran it
rc=1" ] || { printf 'FAIL guard claims: an unclaimed probe must be named, got "%s"\n' "$got"; bad=1; }
  got=$(ledger_fmt "2026-09-26 21:00:00" recompiler suite 553 0 2 2 0 0 30 | tr '\t' '|')
  want='2026-09-26 21:00:00|recompiler|suite|553|0|2|2|0|0|30'
  [ "$got" = "$want" ] || { printf 'FAIL ledger fmt: want "%s", got "%s"\n' "$want" "$got"; bad=1; }
  local keep_sl=${GATE_SELECT_LEDGER:-}; GATE_SELECT_LEDGER=$(mktemp); : >"$GATE_SELECT_LEDGER"
  select_ledger tier-select 18 2 8 "" "" ""
  select_ledger select-cache 540 14 442 428 440 3
  local select_why="--lanes runs a lane whole" select_label="corpus and san"
  record_select_off
  select_label=san
  record_select_off
  select_label=""
  record_select_off
  select_label=corpus select_why=""
  record_select_off
  got=$(cut -f3- "$GATE_SELECT_LEDGER" | tr '\t' '|' | paste -sd'#' -)
  want='step|secs|kept|total|cached_corpus|cached_san|unkeyed#tier-select|18|2|8|||#select-cache|540|14|442|428|440|3#select-off|0|||||#select-off|0|||||'
  [ "$got" = "$want" ] || { printf 'FAIL select ledger: want "%s", got "%s"\n' "$want" "$got"; bad=1; }
  rm -f "$GATE_SELECT_LEDGER"; GATE_SELECT_LEDGER=$keep_sl
  if ! printf 'src/checker/a.ms\n' | compiler_changed; then printf 'FAIL compiler changed: checker\n'; bad=1; fi
  if printf 'src/test/c/x.ms\ndocs/a.md\n' | compiler_changed; then printf 'FAIL compiler changed: tests only\n'; bad=1; fi
  local progs; progs=$(mktemp -d)
  mkdir -p "$progs/010-numbered" "$progs/unnumberedDir" "$progs/noMain"
  : >"$progs/010-numbered/main.ms"; : >"$progs/unnumberedDir/main.ms"; : >"$progs/plain.ms"; : >"$progs/notes.txt"
  got=$(list_programs "$progs" | cut -d' ' -f1 | sort | paste -sd'|' -)
  rm -rf "$progs"
  [ "$got" = "010-numbered|plain|unnumberedDir" ] || { printf 'FAIL programs as the corpus runner finds them: want "010-numbered|plain|unnumberedDir", got "%s"\n' "$got"; bad=1; }
  local depsf; depsf=$(mktemp)
  printf 'C:/w/src/test/c/index.ms\nC:/w/src/test/helpers.ms\n' >"$depsf"
  if ! printf 'src/test/helpers.ms\n' | tier_touched "$depsf" C:/w; then printf 'FAIL tier touched: its helper\n'; bad=1; fi
  if printf 'src/test/lang/x.ms\n' | tier_touched "$depsf" C:/w; then printf 'FAIL tier touched: another tier\n'; bad=1; fi
  if printf 'test/helpers.ms\n' | tier_touched "$depsf" C:/w; then printf 'FAIL tier touched: partial segment\n'; bad=1; fi
  rm -f "$depsf"
  local saved_out=$OUT keptf got_slow lanes_arg="" release=0 record=0 full=0 with_arg="" paths=""
  local cores="src/test/c/core.ms src/test/js/core.ms src/test/handoff/core.ms" rest="src/test/checker3pass/index.ms src/test/lang/core.ms src/test/fmt/index.ms src/test/helpers.ms src/test/crypto/index.ms"
  OUT=$(mktemp -d); mkdir -p "$OUT/tier"; keptf="$OUT/tier/keep"
  tier_scope
  got_slow=$(paste -sd' ' "$keptf")
  [ "$got_slow" = "$cores $rest" ] || { printf 'FAIL tier scope: a whole run without a reason keeps the cores and the small tiers, got "%s"\n' "$got_slow"; bad=1; }
  printf 'src/test/c/core.ms\nsrc/test/cSlow/index.ms\nsrc/test/c/index.ms\n' >"$keptf"; tier_scope
  [ "$(paste -sd' ' "$keptf")" = "src/test/c/core.ms" ] || { printf 'FAIL tier scope: a selected tier that runs whole only for a reason is dropped without one\n'; bad=1; }
  paths="src/test/c/a.ms"; printf 'src/test/c/core.ms\nsrc/test/js/core.ms\n' >"$keptf"; tier_scope
  [ "$(paste -sd' ' "$keptf")" = "src/test/c/index.ms src/test/js/core.ms" ] || { printf 'FAIL tier scope: an edit under a tier runs it whole in place of its core: %s\n' "$(paste -sd' ' "$keptf")"; bad=1; }
  paths=""; with_arg=tests; printf 'src/test/c/core.ms\n' >"$keptf"; tier_scope
  [ "$(paste -sd' ' "$keptf")" = "src/test/c/index.ms src/test/cSlow/index.ms src/test/js/index.ms src/test/handoff/index.ms src/test/handoffSlow/index.ms src/test/lang/index.ms" ] || { printf 'FAIL tier scope: --with tests runs every whole tier and none of the cores, over a keep list of one core: %s\n' "$(paste -sd' ' "$keptf")"; bad=1; }
  rm -f "$keptf"; tier_scope
  [ "$(paste -sd' ' "$keptf")" = "src/test/c/index.ms src/test/cSlow/index.ms src/test/js/index.ms src/test/handoff/index.ms src/test/handoffSlow/index.ms src/test/checker3pass/index.ms src/test/lang/index.ms src/test/fmt/index.ms src/test/helpers.ms src/test/crypto/index.ms" ] || { printf 'FAIL tier scope: a reason on a whole run keeps every full tier and the small ones: %s\n' "$(paste -sd' ' "$keptf")"; bad=1; }
  rm -rf "$OUT"; OUT=$saved_out; with_arg=""
  paths=$'src/checker/flow.ms\nsrc/test/c/core.ms\nsrc/test/cSlow/notes.md\nsrc/test/helpers.ms'
  [ -z "$(tier_reason src/test/c/index.ms)$(tier_reason src/test/cSlow/index.ms)" ] || { printf 'FAIL tier reason: a compiler edit, a core edit and a note beside the slow tier name none\n'; bad=1; }
  paths=$'src/test/handoffSlow/a.ms'
  [ "$(tier_reason src/test/handoffSlow/index.ms)" = "src/test/handoffSlow/a.ms" ] && [ -z "$(tier_reason src/test/handoff/index.ms)$(tier_reason src/test/cSlow/index.ms)" ] || { printf 'FAIL tier reason: an edit under handoffSlow names that tier only\n'; bad=1; }
  paths="src/test/c/a.ms"
  [ "$(tier_reason src/test/c/index.ms)" = "src/test/c/a.ms" ] && [ -z "$(tier_reason src/test/cSlow/index.ms)" ] || { printf 'FAIL tier reason: an edit under c names c, and cSlow is a sibling directory with the same prefix\n'; bad=1; }
  with_arg="cache,tests"; [ "$(tier_reason src/test/js/index.ms)" = "--with tests" ] || { printf 'FAIL tier reason: --with tests\n'; bad=1; }
  with_arg="testsx"; [ -z "$(tier_reason src/test/js/index.ms)" ] || { printf 'FAIL tier reason: --with testsx is not tests\n'; bad=1; }
  with_arg=""; full=1; [ "$(tier_reason src/test/js/index.ms)" = "the full gate" ] || { printf 'FAIL tier reason: --full\n'; bad=1; }
  full=0; release=1; [ "$(tier_reason src/test/js/index.ms)" = "the full ladder" ] || { printf 'FAIL tier reason: --release\n'; bad=1; }
  release=0; lanes_arg=tests; [ "$(tier_reason src/test/js/index.ms)" = "--lanes" ] || { printf 'FAIL tier reason: --lanes\n'; bad=1; }
  lanes_arg=""; paths="src/test/js/a.ms"
  got_slow=$(tier_lines | paste -sd'|' -)
  [ "$got_slow" = "gate: tests runs src/test/js whole <- src/test/js/a.ms" ] || { printf 'FAIL tier lines: one tier whole: %s\n' "$got_slow"; bad=1; }
  paths=""; got_slow=$(tier_lines | paste -sd'|' -)
  [ "$got_slow" = "gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate" ] || { printf 'FAIL tier lines: the core line: %s\n' "$got_slow"; bad=1; }
  full=1; got_slow=$(tier_lines); full=0
  [ "$got_slow" = "gate: tests runs every tier whole <- the full gate" ] || { printf 'FAIL tier lines: every tier: %s\n' "$got_slow"; bad=1; }
  local saved_top=$TOP got_suite suite_option=1 skip_line="gate: suite skips its %s slow tests (tools/gate/suiteSlow.txt); a module's run when the change edits it, with --with suite or in the full gate"
  TOP=$(mktemp -d); OUT=$TOP/out; mkdir -p "$TOP/tools/gate" "$OUT"
  printf '# a comment\n\nsrc/a.ms > one\n  src/a.ms > two > three  \nsrc/b.ms > slow\r\n' >"$TOP/$SUITE_SLOW"
  paths=$'src/checker/flow.ms\nsrc/b.md\nsrc/b.ms.md'
  got_suite="$(suite_skips | paste -sd'|' -)#$(suite_lines | paste -sd'|' -)"
  [ "$got_suite" = "src/a.ms > one|src/a.ms > two > three|src/b.ms > slow#$(printf "$skip_line" 3)" ] || { printf 'FAIL suite rule: a change that edits no listed module leaves every entry out: %s\n' "$got_suite"; bad=1; }
  paths=$'src/a.ms\nsrc/checker/flow.ms'
  got_suite="$(suite_lines | paste -sd'|' -)#$(suite_skip_file)#$(cat "$OUT/suite.skip")"
  [ "$got_suite" = "$(printf "$skip_line" 1)|gate: suite runs the slow tests of src/a.ms <- src/a.ms#$OUT/suite.skip#src/b.ms > slow" ] || { printf 'FAIL suite rule: an edited module runs its entries and the list keeps the others: %s\n' "$got_suite"; bad=1; }
  paths=$'src/b.ms\nsrc/a.ms'
  got_suite="$(suite_lines | paste -sd'|' -)#$(suite_skip_file)"
  [ "$got_suite" = "gate: suite runs the slow tests of src/a.ms <- src/a.ms|gate: suite runs the slow tests of src/b.ms <- src/b.ms#" ] && [ ! -e "$OUT/suite.skip" ] || { printf 'FAIL suite rule: every listed module edited leaves no list: %s\n' "$got_suite"; bad=1; }
  paths=""; with_arg="cache,suite"; got_suite="$(suite_skips)$(suite_lines)"
  [ "$got_suite" = "gate: suite runs whole <- --with suite" ] || { printf 'FAIL suite rule: --with suite: %s\n' "$got_suite"; bad=1; }
  with_arg=tests; [ "$(suite_lines)" = "$(printf "$skip_line" 3)" ] || { printf 'FAIL suite rule: --with tests is not suite\n'; bad=1; }
  with_arg=""; full=1; [ "$(suite_skips)$(suite_lines)" = "gate: suite runs whole <- the full gate" ] || { printf 'FAIL suite rule: --full\n'; bad=1; }
  full=0; release=1; [ "$(suite_skips)$(suite_lines)" = "gate: suite runs whole <- the full ladder" ] || { printf 'FAIL suite rule: --release\n'; bad=1; }
  release=0; record=1; [ "$(suite_skips)$(suite_lines)" = "gate: suite runs whole <- the full ladder" ] || { printf 'FAIL suite rule: --record\n'; bad=1; }
  record=0; lanes_arg=suite; [ "$(suite_skips)$(suite_lines)" = "gate: suite runs whole <- --lanes" ] || { printf 'FAIL suite rule: --lanes\n'; bad=1; }
  lanes_arg=""; [ -z "$(suite_malformed)" ] || { printf 'FAIL suite rule: a well-formed list names no malformed entry\n'; bad=1; }
  printf 'src/a.ms > one\nsrc/a.ms two\n' >"$TOP/$SUITE_SLOW"
  [ "$(suite_malformed)" = "src/a.ms two" ] || { printf 'FAIL suite rule: an entry without its separator is named\n'; bad=1; }
  printf ' > one\n' >"$TOP/$SUITE_SLOW"
  [ "$(suite_malformed)" = "> one" ] || { printf 'FAIL suite rule: an entry without its module is named\n'; bad=1; }
  printf 'src/a.ms > one\n' >"$TOP/$SUITE_SLOW"
  printf '#!/bin/sh\necho "Options:"; echo "  --tests-in-dir   test: only"; echo "  \033[36m--tests-skip-from\033[0m=<file>  test: without"\n' >"$TOP/msc"
  printf '#!/bin/sh\necho "Options:"; echo "  --tests-in-dir   test: only"; exit 1\n' >"$TOP/old"
  chmod +x "$TOP/msc" "$TOP/old"
  [ "$(standing_builder)" = "$TOP/msc" ] && builder_skips_tests "$TOP/msc" && ! builder_skips_tests "$TOP/old" && ! builder_skips_tests "$TOP/none" \
    || { printf 'FAIL suite rule: the builder is ./msc, and it leaves tests out only when its --help names --tests-skip-from\n'; bad=1; }
  suite_option=0; got_suite="$(suite_skips)#$(suite_lines)#$(suite_skip_file)"
  [ "$got_suite" = "#gate: suite runs whole <- the builder predates --tests-skip-from#" ] || { printf 'FAIL suite rule: a builder without the option runs the suite whole: %s\n' "$got_suite"; bad=1; }
  full=1; [ "$(suite_lines)" = "gate: suite runs whole <- the full gate" ] || { printf 'FAIL suite rule: a flag is named before the builder\n'; bad=1; }
  full=0; suite_option=1; [ "$(suite_skips)" = "src/a.ms > one" ] || { printf 'FAIL suite rule: a builder with the option leaves the list out\n'; bad=1; }
  rm -f "$TOP/$SUITE_SLOW"
  [ -z "$(suite_skips)$(suite_lines)$(suite_skip_file)$(suite_malformed)" ] || { printf 'FAIL suite rule: a tree without the list runs the suite whole and says nothing\n'; bad=1; }
  rm -rf "$TOP"; TOP=$saved_top; OUT=$saved_out
  local keep_select=${select:-0} keep_emit=${EMIT:-} raiser_on=0 only_csv="" narrow=""
  select=1 EMIT=$(mktemp -d)
  narrow_for tests
  [ -z "$only_csv" ] || { printf 'FAIL tests narrowed by program: got "%s"\n' "$only_csv"; bad=1; }
  if select_leaves_nothing tests; then printf 'FAIL tests skipped when select keeps no program\n'; bad=1; fi
  printf 'p1\np2\n' >"$EMIT/only.corpus"
  narrow_for corpus
  [ "$only_csv" = "p1,p2" ] || { printf 'FAIL corpus narrowed by program: want "p1,p2", got "%s"\n' "$only_csv"; bad=1; }
  : >"$EMIT/only.san"
  narrow_for san
  if ! select_leaves_nothing san; then printf 'FAIL san runs when select keeps no program\n'; bad=1; fi
  printf 'p3\n' >"$EMIT/only.san"
  narrow_for tsan
  [ "$only_csv" = p3 ] || { printf 'FAIL tsan narrowed like san: want "p3", got "%s"\n' "$only_csv"; bad=1; }
  rm -rf "$EMIT"
  select=$keep_select EMIT=$keep_emit
  local jobs cap1 cap2 invalid rc
  while IFS='|' read -r jobs cap1 cap2 want; do
    got=$(cap_jobs "$jobs" "$cap1" "$cap2")
    [ "$got" = "$want" ] || { printf 'FAIL worker caps %s/%s/%s: want "%s", got "%s"\n' "$jobs" "$cap1" "$cap2" "$want" "$got"; bad=1; }
  done <<'CASES'
32|||32
32|3||3
32|3|2|2
32|3|64|3
1|3|2|1
32||2|2
32|03|02|2
CASES
  for invalid in 0 -1 three 9223372036854775808; do
    got=$(cap_jobs 32 "$invalid" 2>/dev/null); rc=$?
    [ "$rc" -eq 2 ] && [ -z "$got" ] || { printf 'FAIL invalid worker cap %s: rc=%s, jobs="%s"\n' "$invalid" "$rc" "$got"; bad=1; }
  done
  got=$(printf 'tsan\nbuild\n' | tsan_pulls_san | sort | paste -sd' ' -)
  [ "$got" = "build san tsan" ] || { printf 'FAIL tsan brings san: got "%s"\n' "$got"; bad=1; }
  got=$(printf 'san\ntsan\n' | tsan_pulls_san | paste -sd' ' -)
  [ "$got" = "san tsan" ] || { printf 'FAIL tsan with san adds nothing: got "%s"\n' "$got"; bad=1; }
  for rule in "${RULES[@]}"; do
    case ",${rule%%|*}," in *,tsan,*) case ",${rule%%|*}," in *,san,*) ;; *) printf 'FAIL rule selects tsan without san: %s\n' "$rule"; bad=1 ;; esac ;; esac
  done
  local phase_san=-1 phase_tsan=-1 i
  for i in "${!PHASES[@]}"; do
    case " ${PHASES[$i]} " in *" san "*) phase_san=$i ;; esac
    case " ${PHASES[$i]} " in *" tsan "*) phase_tsan=$i ;; esac
  done
  [ "$phase_san" -ge 0 ] && [ "$phase_tsan" -gt "$phase_san" ] || { printf 'FAIL san phase %s must run before tsan phase %s\n' "$phase_san" "$phase_tsan"; bad=1; }
  concurrent_gates_self_test || bad=1
  emit_root_self_test || bad=1
  result_cache_self_test || bad=1
  result_flow_self_test || bad=1
  known_local_self_test || bad=1
  stale_known_self_test || bad=1
  support_cache_self_test || bad=1
  program_key_self_test || bad=1
  emit_env_self_test || bad=1
  emit_many_self_test || bad=1
  emit_width_self_test || bad=1
  reread_share_self_test || bad=1
  slow_starts_self_test || bad=1
  runner_self_test || bad=1
  graph_lane_self_test || bad=1
  hcr_oracle_self_test || bad=1
  fmt_roots_self_test || bad=1
  copy_vendor_self_test || bad=1
  resume_self_test || bad=1
  stable_emit_self_test || bad=1
  queue_self_test || bad=1
  adopt_self_test || bad=1
  boot_self_test || bad=1
  test_one_self_test || bad=1
  test_ram_self_test || bad=1
  triage_self_test || bad=1
  bash "$TOP/tools/gateFailureFilterTest.sh" || bad=1
  bash "$TOP/tools/gateBuildReuseTest.sh" || bad=1
  bash "$TOP/tools/gateKnownApprovalTest.sh" || bad=1
  [ "$bad" -ne 0 ] || say "gate: self-test ok"
  return $bad
}

base=main release=0 dry=0 record=0 record_local=0 reuse=0 lanes_arg="" with_arg="" programs_arg="" full=0 select_only=0
while [ $# -gt 0 ]; do
  case "$1" in
    --base) base=${2:?--base needs a rev}; shift ;;
    --release) release=1 ;;
    --lanes) lanes_arg=${2:?--lanes needs a list}; shift ;;
    --full) full=1 ;;
    --with) with_arg=${2:?--with needs a list}; shift ;;
    --programs) programs_arg=${2:?--programs needs a list}; shift ;;
    --dry-run) dry=1 ;;
    --select) select_only=1 ;;
    --record) record=1 ;;
    --local) record_local=1 ;;
    --reuse) reuse=1 ;;
    --reds) reds_of "${2:?--reds needs a lane}" "${3:?--reds needs a log}" 1; exit 0 ;;
    --route) route_paths; exit 0 ;;
    --self-test) self_test; exit $? ;;
    -h|--help|help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
  shift
done

changed_paths() {
  {
    git diff --name-only --no-renames "$base...HEAD" 2>/dev/null
    git diff --name-only --no-renames HEAD
    git ls-files --others --exclude-standard
  } | sort -u
}

mkdir -p "$OUT" || die "cannot create $OUT"
: >"$OUT/why"
paths=$(changed_paths)
bad=$(suite_malformed)
[ -z "$bad" ] || die "$SUITE_SLOW: '$bad' is not '<module> > <test name>'"
standing=$(standing_builder)
[ -z "$standing" ] || ! builder_skips_tests "$standing" || suite_option=1
suite_said=$suite_option

land=0
if [ -n "$lanes_arg" ]; then
  chosen=$(printf '%s\n' "$lanes_arg" | tr ',' '\n')
  for l in $chosen; do
    case " $ORDER " in *" $l "*) ;; *) die "unknown lane '$l'" ;; esac
    printf '%s\t%s\n' "$l" "--lanes" >>"$OUT/why"
  done
elif [ "$release" -eq 1 ] || [ "$record" -eq 1 ]; then
  chosen=$LADDER
  for l in $chosen; do printf '%s\t%s\n' "$l" "the full ladder" >>"$OUT/why"; done
else
  printf '%s\n' "$paths" | route_paths | sort -u >"$OUT/why"
  chosen=$(cut -f1 "$OUT/why" | sort -u)
fi
if [ -z "$lanes_arg" ] && [ "$release" -eq 0 ] && [ "$record" -eq 0 ] && [ "$full" -eq 0 ]; then
  land=1
  full_only=$(printf '%s\n' $chosen | grep -vxF -f <(printf '%s\n' $LAND_LANES) | paste -sd' ' -)
  chosen=$(printf '%s\n' $chosen | grep -xF -f <(printf '%s\n' $LAND_LANES))
  for own in "wasmmix|$WASMMIX_OWN" "hcr|$HCR_OWN" "lsp|$LSP_OWN" "solana|$SOLANA_OWN" "guard|$GUARD_OWN"; do
    printf '%s\n' "$paths" | grep -vE "$INERT" | grep -qE "${own#*|}" || continue
    chosen=$(printf '%s\n' $chosen "${own%%|*}")
    full_only=$(printf '%s\n' $full_only | grep -vx "${own%%|*}" | paste -sd' ' -)
  done
  # corpus and san run only the programs the change adds or edits; the owner proves the programs it reaches (LANDING.md)
  [ -n "$(touched_programs)" ] || chosen=$(printf '%s\n' $chosen | grep -vx 'corpus\|san')
  for n in $(printf '%s\n' "$programs_arg" | tr ',' ' '); do
    list_programs | cut -d' ' -f1 | grep -xF "$n" >/dev/null || die "--programs names '$n', which is not a corpus program"
  done
  if [ -n "$programs_arg" ] && [ -n "$(touched_programs)" ]; then
    chosen=$(printf '%s\n' $chosen corpus san | sort -u)
    printf 'corpus\t--programs\nsan\t--programs\n' >>"$OUT/why"
  fi
  for l in $(printf '%s\n' "$with_arg" | tr ',' ' '); do
    case " $ORDER " in *" $l "*) ;; *) die "unknown lane '$l' in --with" ;; esac
    chosen=$(printf '%s\n' $chosen "$l")
    printf '%s\t%s\n' "$l" "--with (the owner pays for it)" >>"$OUT/why"
    full_only=$(printf '%s\n' $full_only | grep -vx "$l" | paste -sd' ' -)
    # a corpus or san the owner asks for runs what its pass records leave, not only the touched programs
    case $l in corpus|san) land=0 ;; esac
  done
  [ -z "$full_only" ] || say "gate: core only; $full_only run in the full gate (--full or --release; gate-queue submit --full)"
fi
if printf '%s\n' $chosen | grep -x tsan >/dev/null && ! printf '%s\n' $chosen | grep -x san >/dev/null; then
  printf 'san\t%s\n' "tsan reads the program list the san run writes" >>"$OUT/why"
fi
chosen=$(printf '%s\n' $chosen | tsan_pulls_san)
if [ -z "$lanes_arg" ] && printf '%s\n' $chosen | grep -vx 'tools\|build' | grep -q . && ! printf '%s\n' $chosen | grep -qx build; then
  printf 'build\t%s\n' "the other lanes test the candidate; out/gate holds an earlier gate's" >>"$OUT/why"
  chosen=$(printf '%s\n' $chosen build)
fi

lanes=""
for l in $ORDER; do
  if printf '%s\n' $chosen | grep -x "$l" >/dev/null; then lanes="$lanes $l"; fi
done
lanes=${lanes# }

select=0 select_why="" select_label=""
for l in corpus san; do
  case " $lanes " in *" $l "*) select_label="${select_label:+$select_label and }$l" ;; esac
done
case " $lanes " in *" corpus "*|*" san "*)
  if [ -n "$lanes_arg" ]; then select_why="--lanes runs a lane whole"
  elif [ "$release" -eq 1 ] || [ "$record" -eq 1 ]; then select_why="the full ladder"
  elif [ "$land" -eq 0 ]; then select_why="the full gate runs them whole"
  else
    select=1
  fi ;;
esac

rcscan_on=0 rcscan_why=""
if [ "$release" -eq 1 ] || [ "$record" -eq 1 ]; then rcscan_on=1 rcscan_why="the full ladder"
else
  rcscan_why=$(printf '%s\n' "$paths" | grep -Ev "$INERT" | grep -E "$RC_SCAN_PATHS" | head -1)
  [ -z "$rcscan_why" ] || rcscan_on=1
fi

raiser_on=0 raiser_why="" corpus_key=corpus
if [ "$release" -eq 1 ] || [ "$record" -eq 1 ]; then raiser_on=1 raiser_why="the full ladder"
else raiser_scope "$paths"
fi

explain() {
  local l n
  for l in $lanes; do
    n=$(awk -F'\t' -v l="$l" '$1==l' "$OUT/why" | wc -l | tr -d ' ')
    say "gate: $l <- $(awk -F'\t' -v l="$l" '$1==l{print $2}' "$OUT/why" | head -3 | paste -sd, - | sed 's/,/, /g')$([ "$n" -gt 3 ] && printf ' (+%d more)' $((n - 3)))"
  done
  if [ "$select" -eq 1 ] && [ "$land" -eq 1 ]; then
    say "gate: $select_label narrowed to the corpus programs the change adds or edits and those --programs names: $(touched_programs | paste -sd' ' -)"
  elif [ "$select" -eq 1 ]; then
    say "gate: $select_label narrowed to the programs with no recorded pass for their emits"
  elif [ -n "$select_why" ]; then
    say "gate: no narrowing for $select_label ($select_why)"
  fi
  case " $lanes " in *" suite "*)
    suite_lines ;;
  esac
  case " $lanes " in *" tests "*)
    tier_lines ;;
  esac
  case " $lanes " in *" build "*)
    if [ "$rcscan_on" -eq 1 ]; then say "gate: build runs the emit rc scan <- $rcscan_why"; else say "gate: build without the emit rc scan (no change under src/, std/ or runtime/)"; fi ;;
  esac
  case " $lanes " in *" corpus "*)
    if [ "$corpus_key" = corpus-plain ]; then say "gate: corpus runs the raiser lane <- $raiser_why; only corpus programs reach it, so a pass recorded without the raiser lane skips its program"
    elif [ "$raiser_on" -eq 1 ]; then say "gate: corpus runs the raiser lane <- $raiser_why"; else say "gate: corpus without the raiser lane (no change reaches the Raiser VM)"; fi ;;
  esac
}

if [ "$record" -eq 0 ] && [ -f "$KNOWN" ]; then
  unapproved=$(known_unapproved "$base") || die "cannot compare src/test/known-red.json with its copy at the merge base with $base"
  if [ -n "$unapproved" ]; then
    printf '%s\n' "$unapproved"
    say "gate: RED (known red(s) added without the person's yes: record it in \"approved\" as the date and their words)"
    exit 1
  fi
fi
if [ -z "$lanes" ]; then
  say "gate: GREEN (no lane: $(printf '%s\n' "$paths" | grep -c . | tr -d ' ') changed path(s), none reach the compiler or a tool)"
  exit 0
fi
explain | tee "$OUT/explained"
[ "$dry" -eq 0 ] || exit 0
corpus_build_limit=${MSCORPUS_BUILD_JOBS:-}
cap_jobs 1 "${GATE_PAR:-}" "$corpus_build_limit" >/dev/null

[ "$record_local" -eq 0 ] || [ "$record" -eq 1 ] || die "--local only modifies --record"
if [ "$record" -eq 1 ] && [ "$record_local" -eq 0 ] && [ "$(uname -s)" != Darwin ]; then
  die "--record rewrites the tracked set, which runs on macOS on a clean main; a red only one platform or host shows is not recorded: it gets a compiler inbox card (~/metascript/.inbox/compiler/)"
fi
if [ "$record" -eq 1 ]; then
  base=main
  off_main=$(changed_paths | route_paths | awk -F'\t' '$1 != "tools" { print $2 }' | sort -u)
  [ -z "$off_main" ] || die "--record: this checkout differs from main on paths the lanes test:
$(printf '%s\n' "$off_main" | head -5 | sed 's/^/  /')"
fi

promote_builder
BUILDER=$(standing_builder) || die "no ./msc and no msc on PATH"
if [ "$suite_option" -eq 1 ] && ! builder_skips_tests "$BUILDER"; then
  case " $lanes " in *" suite "*) [ -z "$(suite_skips)" ] || say "gate: suite runs whole <- the builder predates --tests-skip-from" ;; esac
  suite_option=0
fi
[ -n "${GATE_GRAPH_LANES+set}" ] || GATE_GRAPH_LANES=$(graph_lanes_default "$(uname -s)" "$release" "$record")
[ -z "$GATE_GRAPH_LANES" ] || say "gate: lanes run through the build graph (GATE_GRAPH_LANES= runs them directly): $GATE_GRAPH_LANES"
for graph_lane in ${GATE_GRAPH_LANES:-}; do
  case " $GRAPH_LANES " in *" $graph_lane "*) ;; *) die "GATE_GRAPH_LANES: lane '$graph_lane' has no run through the build graph" ;; esac
done
cand_key=""
[ -n "$(git status --porcelain -- src std runtime)" ] || cand_key=$(tree_key HEAD)
CC_FLAG=""
[ "$(uname -s)" = Darwin ] && [ -z "${MSC_NATIVE_TOOLCHAIN:-}" ] && command -v clang >/dev/null 2>&1 && CC_FLAG="--cc=clang"

run_tool_test() {
  local p=$1 dir
  case "$p" in
    tools/managedToolchain/archiveBatchContractTest.ms | tools/managedToolchain/windowsEngineProducerTest.ms)
      echo "tools: $p drives real Windows LLVM tools; it runs in the Windows toolchain proof, not here"; return 0 ;;
    tools/managedToolchain/processContractTest.ms) dir=$(mktemp -u "${TMPDIR:-/tmp}/msc-tools.XXXXXX"); "$CAND" run "$p" parent "$dir" ;;
    tools/managedToolchain/nativePathTest.ms) dir=$(mktemp -u "${TMPDIR:-/tmp}/msc-tools.XXXXXX"); "$CAND" run "$p" "$dir" ;;
    tools/managedToolchain/windowsRuntimeTest.ms) dir=$(mktemp -u "${TMPDIR:-/tmp}/msc-tools.XXXXXX"); "$CAND" run --target=raiser "$p" "$dir" ;;
    tools/managedToolchain/*Test.ms) "$CAND" run "$p" ;;
    tools/gate.ms | tools/gateTest.ms | tools/gate/*.ms) "$CAND" run tools/gateTest.ms "$CAND" ;;
    *) return 0 ;;
  esac
}

run_tools_lane() {
  local p rc=0 queue=0 release=0 native=0 graph=0
  while IFS=$'\t' read -r _ p; do
    case "$p" in build.ms | tools/build/*.ms) graph=1 ;; esac
    case "$p" in tools/bundler-plugin/* | src/test/js/declarationBundlers/*) native=1 ;; esac
    [ -f "$p" ] || continue
    case "$p" in
      *.sh)
        if ! bash -n "$p"; then printf 'FAIL %s: bash -n\n' "$p"; rc=1
        elif [ "$p" = tools/gate.sh ] && ! bash "$p" --self-test; then printf 'FAIL %s: self-test\n' "$p"; rc=1
        fi
        case "$p" in tools/wt.sh | tools/landQueue.sh | tools/landQueueTest.sh) queue=1 ;; esac
        case "$p" in tools/release.sh | tools/releaseToolchainTest.sh) release=1 ;; esac ;;
      *.ms)
        if [ ! -x "$CAND" ]; then echo "tools: $p is checked by the candidate compiler; include the build lane"; printf 'FAIL %s: check\n' "$p"; rc=1
        elif ! "$CAND" check $(case "$p" in src/test/js/*) echo --target=js ;; tools/syncLocalBinary.ms) echo --target=raiser ;; esac) "$p"; then printf 'FAIL %s: check\n' "$p"; rc=1
        elif ! run_tool_test "$p"; then printf 'FAIL %s: run\n' "$p"; rc=1
        fi ;;
    esac
  done < <(awk -F'\t' '$1=="tools"' "$OUT/why")
  if [ "$graph" -eq 1 ] && ! MSC="$CAND" "$CAND" test tools/build/graphTest.ms --tests-in-dir; then printf 'FAIL %s: run\n' tools/build/graphTest.ms; rc=1; fi
  if [ "$release" -eq 1 ] && ! bash tools/releaseToolchainTest.sh; then printf 'FAIL %s: self-test\n' tools/releaseToolchainTest.sh; rc=1; fi
  if [ "$queue" -eq 1 ] && ! bash tools/landQueueTest.sh; then printf 'FAIL %s: self-test\n' tools/landQueueTest.sh; rc=1; fi
  if [ "$native" -eq 1 ]; then
    if ! command -v node >/dev/null 2>&1 || ! node -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 24 ? 0 : 1)'; then
      echo 'native-adapters: Node >=24 test tooling is required; provision Node 24+ on PATH before the gate'
      printf 'FAIL %s: check\n' tools/bundler-plugin/test.mjs; rc=1
    else
      if ! node --test --test-concurrency=1 tools/bundler-plugin/test.test.mjs; then printf 'FAIL %s: self-test\n' tools/bundler-plugin/test.test.mjs; rc=1; fi
      if ! npm ci --prefix tools/bundler-plugin/harness --ignore-scripts --prefer-offline --no-audit --no-fund \
        || ! { rm -rf tools/bundler-plugin/node_modules && ln -s harness/node_modules tools/bundler-plugin/node_modules; }; then
        echo 'native-adapters: dependency provisioning failed; wrapper was not run'
        printf 'FAIL %s: check\n' tools/bundler-plugin/test.mjs; rc=1
      elif ! MSC="$CAND" VITE_MODULE="$TOP/tools/bundler-plugin/harness/node_modules/vite/dist/node/index.js" \
        ROLLUP_MODULE="$TOP/tools/bundler-plugin/harness/node_modules/rollup/dist/es/rollup.js" \
        WEBPACK_MODULE="$TOP/tools/bundler-plugin/harness/node_modules/webpack/lib/index.js" \
        TS_ORACLE_MODULE="$TOP/tools/bundler-plugin/harness/node_modules/typescript/lib/typescript.js" \
        node tools/bundler-plugin/test.mjs; then printf 'FAIL %s: check\n' tools/bundler-plugin/test.mjs; rc=1; fi
    fi
  fi
  return $rc
}

solana_check() {
  local name=$1 rc
  shift
  "$@"; rc=$?
  [ "$rc" -eq 0 ] || printf 'FAIL solana %s: exit %s\n' "$name" "$rc"
  return "$rc"
}

solana_host_test() {
  local entry=$1 name part rc
  shift
  name=$entry${1:+ $1}
  part="$OUT/solana/$(printf '%s' "$name" | tr '/. =' '____').log"
  env -u FORCE_COLOR NO_COLOR=1 "$CAND" test "$entry" "$@" >"$part" 2>&1; rc=$?
  cat "$part"
  if [ "$rc" -ne 0 ]; then
    printf 'FAIL solana %s: exit %s\n' "$name" "$rc"
    return 1
  fi
  if ! sed $'s/\x1b\\[[0-9;]*m//g' "$part" | grep -E '^ *Test Files +[0-9]' >/dev/null; then
    printf 'FAIL solana %s: no test result\n' "$name"
    return 1
  fi
}

solana_replays() {
  local dir=$1 rc=0
  if ! command -v node >/dev/null 2>&1 || [ ! -d tools/solana/node_modules/litesvm ]; then
    printf 'FAIL solana replay-deps: node or tools/solana/node_modules/litesvm missing; run (cd tools/solana && npm ci)\n'
    return 1
  fi
  solana_check fields-build "$CAND" build tools/solana/accountValuesProbe.ms --os=solana --release --output="$dir/accountValues.so" \
    && { solana_check fields-replay node tools/solana/accountValues.mjs "$dir/accountValues.so" || rc=1; } || rc=1
  if solana_check escrow-build "$CAND" build examples/escrow/program.ms --os=solana --output="$dir/escrow.so" \
    && solana_check idl-build "$CAND" build examples/escrow/idl.cms --output="$dir/escrow-idl" \
    && solana_check idl-run "$dir/escrow-idl" >"$dir/escrow-idl.json"; then
    solana_check escrow-replay node tools/solana/escrow.mjs "$dir/escrow.so" "$dir/escrow-idl.json" || rc=1
    solana_check escrow-release-build "$CAND" build examples/escrow/program.ms --os=solana --release --output="$dir/escrowRelease.so" \
      && { solana_check escrow-release-replay node tools/solana/escrow.mjs "$dir/escrowRelease.so" "$dir/escrow-idl.json" || rc=1; } || rc=1
  else
    rc=1
  fi
  solana_check multisig-build "$CAND" build examples/anchorBench/multisig/program.ms --os=solana --release --output="$dir/multisig.so" \
    && { solana_check multisig-oncurve-replay env BENCH_REFUSALS=1 node tools/solana/anchorBench.mjs "multisig:std:anchor:$dir/multisig.so" || rc=1; } || rc=1
  if solana_check heap-build "$CAND" build tools/solana/heapProbe.ms --os=solana --output="$dir/heapProbe.so"; then
    solana_check heap-replay node tools/solana/heapExhausted.mjs "$dir/heapProbe.so" || rc=1
  else
    rc=1
  fi
  solana_check resize-build "$CAND" build tools/solana/resizeProbe.ms --os=solana --output="$dir/resizeProbe.so" \
    && { solana_check resize-replay node tools/solana/resizeAfterCpi.mjs "$dir/resizeProbe.so" || rc=1; } || rc=1
  solana_check fidelity-build "$CAND" build tools/solana/hostFidelityProbe.ms --os=solana --release --output="$dir/hostFidelityProbe.so" \
    && { solana_check fidelity-replay node tools/solana/hostFidelity.mjs "$dir/hostFidelityProbe.so" || rc=1; } || rc=1
  solana_check token-build "$CAND" build tools/solana/tokenOpsProbe.ms --os=solana --release --output="$dir/tokenOpsProbe.so" \
    && { solana_check token-replay node tools/solana/tokenOps.mjs "$dir/tokenOpsProbe.so" || rc=1; } || rc=1
  local pin
  for pin in logText:logTextProbe createAccountPrefund:createAccountPrefundProbe failFirst:failFirstProbe arrayCount:arrayCountProbe tokenInterface:tokenInterfaceProbe pow:powProbe; do
    solana_check "${pin%%:*}-build" "$CAND" build "tools/solana/${pin#*:}.ms" --os=solana --release --output="$dir/${pin#*:}.so" \
      && { solana_check "${pin%%:*}-replay" node "tools/solana/${pin%%:*}.mjs" "$dir/${pin#*:}.so" || rc=1; } || rc=1
  done
  solana_check accountLimit-build "$CAND" build tools/solana/accountLimitProbe.ms --os=solana --release --passC=-DMS_SOL_MAX_ACCOUNTS=2 --output="$dir/accountLimit2.so" \
    && solana_check accountLimit-default-build "$CAND" build tools/solana/accountLimitProbe.ms --os=solana --release --output="$dir/accountLimit.so" \
    && { solana_check accountLimit-replay node tools/solana/accountLimit.mjs "$dir/accountLimit2.so" "$dir/accountLimit.so" || rc=1; } || rc=1
  return $rc
}

solana_wants_replays() {
  [ "$release" -eq 1 ] || awk -F'\t' '$1=="solana" && $2 ~ /^(tools\/solana|runtime\/freestanding)\//{f=1} END{exit !f}' "$OUT/why"
}

run_solana_lane() {
  local dir="$OUT/solana" rc=0 entry
  mkdir -p "$dir" || { printf 'FAIL setup: cannot create %s\n' "$dir"; return 1; }
  for entry in std/solana/test.ms std/solana/hostTest.ms std/solana/token.ms std/solana/index.ms std/solana/vrf.ms \
    std/solana/idlTest.ms std/solana/accountCodecTest.ms std/solana/memoryTest.ms std/solana/simulatorContextTest.ms \
    std/solana/simulatorSeedsTest.ms std/solana/simulatorMetasTest.ms std/solana/simulatorLogTest.ms \
    std/solana/simulatorProgramsTest.ms std/solana/simulatorTokenTest.ms std/solana/simulatorInvokeTest.ms \
    std/solana/simulatorHostTest.ms examples/escrow/program.ms examples/escrow/idl.cms examples/anchorBench/helloworld/program.ms; do
    solana_host_test "$entry" || rc=1
  done
  for entry in std/solana/accountCodecTest.ms std/solana/memoryTest.ms std/solana/memoryMachineTest.jms std/solana/kernelTest.jms \
    std/solana/simulatorContextTest.ms std/solana/simulatorSeedsTest.ms std/solana/simulatorMetasTest.ms std/solana/simulatorLogTest.ms \
    std/solana/simulatorHostTest.ms; do
    solana_host_test "$entry" --target=js || rc=1
  done
  ! solana_wants_replays || solana_replays "$dir" || rc=1
  return $rc
}

# the crypto assurance suite (src/test/crypto/suite.sh): its 3 default cells take about 2 min, so only --with crypto, --full
# or a path hint the owner follows runs them; --release adds the --slow cells (about 6.5 min on rtx, 2026-11-06)
run_crypto_lane() {
  [ -f src/test/crypto/suite.sh ] || { printf 'crypto: src/test/crypto/suite.sh is missing\n'; return 2; }
  MSC="$CAND" bash src/test/crypto/suite.sh $([ "$release" -eq 1 ] && echo --slow)
}

# the wasm boundary's units and programs (tools/gate/wasmmixLane.sh): the 124 programs alone take about 16 min on rtx (2026-12-01), so only
# --with wasmmix, --full or a path hint the owner follows runs them; --release runs the dev, release and danger columns
wasmmix_modes() { if [ "$release" -eq 1 ]; then echo "dev release danger"; else echo dev; fi; }
run_wasmmix_lane() {
  [ -f tools/gate/wasmmixLane.sh ] || { printf 'wasmmix setup: tools/gate/wasmmixLane.sh is missing\n'; return 2; }
  MSC="$CAND" WASMMIX_MODES="$(wasmmix_modes)" bash tools/gate/wasmmixLane.sh
}

part_of() { printf '%s/%s.%s.part' "$OUT" "$1" "$(printf '%s' "$2" | tr '/.' '__')"; }

run_test_lane() {
  local rc=0 f shard part jobs="src/index.ms -" noresult=" "
  local one=test_one
  ! through_graph "$1" || one=test_one_through_graph
  case "$1" in
    suite)
      part=$(part_of suite src/index.ms)
      suite_skip=$(suite_skip_file)
      with_test_binary ticketed_test suite with_slot "$one" "$BUILDER" src/index.ms "$part" ${suite_skip:+"--tests-skip-from=$suite_skip"}
      if killed_for_memory "$part"; then
        printf 'gate: %s was killed under host memory pressure; running it again once the RAM holds it\n' "${part##*/}"
        with_test_binary ticketed_test suite with_slot "$one" "$BUILDER" src/index.ms "$part" ${suite_skip:+"--tests-skip-from=$suite_skip"}
      fi ;;
    tests)
      jobs=$(test_jobs)
      if [ -z "$lanes_arg" ] && [ "$release" -eq 0 ] && [ "$record" -eq 0 ] && tier_select; then :
      else
        rm -f "$OUT/tier/keep"
      fi
      tier_scope
      [ ! -f "$OUT/tier/keep" ] || jobs=$(awk -v k="$OUT/tier/keep" 'BEGIN { while ((getline l < k) > 0) w[l] = 1 } w[$1] { print }' <<<"$jobs")
      joined_csv=$(joined_tiers "$OUT/tier/keep")
      jobs=$(joined_jobs <<<"$jobs")
      local ticket
      local -a extra=()
      while read -r f shard; do
        [ -n "$f" ] || continue
        if [ "$shard" = - ]; then
          ticket=$(test_ticket "$(test_node "$f")")
          extra=(); [ "$f" != "$JOINED_TIER" ] || [ "$one" != test_one ] || mapfile -t extra < <(joined_filter_args)
          { with_slot "$one" "$CAND" "$f" "$(part_of tests "$f")" --tests-in-dir ${extra[@]+"${extra[@]}"}; rm -f "$ticket"; } &
        else
          ticket=$(test_ticket "$(test_node "$f" - "--tests-shard=$shard")")
          { with_slot "$one" "$CAND" "$f" "$(part_of tests "$f.$shard")" --tests-in-dir "--tests-shard=$shard"; rm -f "$ticket"; } &
        fi
      done <<<"$jobs"
      wait
      while read -r f shard; do
        [ -n "$f" ] || continue
        if [ "$shard" = - ]; then part=$(part_of tests "$f"); else part=$(part_of tests "$f.$shard"); fi
        killed_for_memory "$part" || continue
        printf 'gate: %s was killed under host memory pressure; running it again once the RAM holds it\n' "${part##*/}"
        if [ "$shard" = - ]; then
          extra=(); [ "$f" != "$JOINED_TIER" ] || [ "$one" != test_one ] || mapfile -t extra < <(joined_filter_args)
          ticketed_test "$(test_node "$f")" with_slot "$one" "$CAND" "$f" "$part" --tests-in-dir ${extra[@]+"${extra[@]}"}
        else
          ticketed_test "$(test_node "$f" - "--tests-shard=$shard")" with_slot "$one" "$CAND" "$f" "$part" --tests-in-dir "--tests-shard=$shard"
        fi
      done <<<"$jobs" ;;
  esac
  while read -r f shard; do
    [ -n "$f" ] || continue
    if [ "$shard" = - ]; then part=$(part_of "$1" "$f"); else part=$(part_of "$1" "$f.$shard"); fi
    cat "$part"
    [ "$(cat "$part.rc" 2>/dev/null)" = 0 ] || rc=1
    if ! sed $'s/\x1b\\[[0-9;]*m//g' "$part" | grep -E '^ *Test Files +[0-9]' >/dev/null; then
      case "$noresult" in *" $f "*) ;; *) printf 'NORESULT %s > no result\n' "$f"; noresult="$noresult$f " ;; esac
      noresult_cause <"$part"
      rc=1
    fi
    rm -f "$part" "$part.rc"
  done <<<"$jobs"
  return $rc
}

split_flaky() {
  awk -v want="$1" '
    FILENAME == ARGV[1] { f[$0] = 1; next }
    { id = $0; sub(/ \[[^]]*\]$/, "", id)
      hit = (id in f) || ($0 in f)
      if ((want == "keep") == (hit != 0)) print }' "$OUT/flaky.ids" -
}

totals_of() {
  local lane=$1 log=$2
  [ -f "$log" ] || return 0
  case "$lane" in
    corpus|san|tsan)
      sed $'s/\x1b\\[[0-9;]*m//g' "$log" | awk '
        /^[0-9]+ pass · [0-9]+ fail/ { p = $1; f = $4 }
        END { if (p != "") printf "%d/%d", p, p + f }' ;;
    crypto) sed -n 's/^suite: .* cells green, \([0-9]*\)\/\([0-9]*\) tests passed$/\1\/\2/p' "$log" | tail -1 ;;
    wasmmix) sed -n 's/^wasmmix: \([0-9]*\)\/\([0-9]*\) pass$/\1\/\2/p' "$log" | tail -1 ;;
    suite|tests)
      sed $'s/\x1b\\[[0-9;]*m//g' "$log" | awk '
        /^ *Tests +[0-9]/ {
          for (i = 2; i <= NF; i++) if ($i == "passed") p += $(i - 1)
          if (match($0, /\([0-9]+\)$/)) t += substr($0, RSTART + 1, RLENGTH - 2)
        }
        END { if (t) printf "%d/%d", p, t }' ;;
  esac
}






scope_known() {
  local tierkeep=""
  [ "$1" = tests ] && [ -f "$OUT/tier/keep" ] && tierkeep="$OUT/tier/keep"
  awk -v only="$only_csv" -v tierkeep="$tierkeep" -v drop_raiser="$([ "$1" = corpus ] && [ "$raiser_on" -eq 0 ] && echo 1)" '
    BEGIN { n = split(only, a, ","); for (i = 1; i <= n; i++) keep[a[i]] = 1
            scoped = 0
            if (tierkeep != "") { while ((getline t < tierkeep) > 0) { tier[t] = 1; td[t] = t; if (sub(/\/index\.ms$/, "/", td[t])) dirscope[t] = td[t]; else dirscope[t] = "\001none" } scoped = 1 } }
    { prog = $0; sub(/ \[.*$/, "", prog); lane = $0; sub(/^.*\[/, "", lane); sub(/\].*$/, "", lane)
      if (drop_raiser == 1 && lane == "raiser") next
      if (scoped == 1) { file = $0; sub(/ > .*$/, "", file); hit = 0
        for (t in tier) { if (file == t) { hit = 1; break } if (dirscope[t] != "\001none" && index(file, dirscope[t]) == 1) { hit = 1; break } }
        if (hit == 0) next }
      if (n > 0 && !(prog in keep)) next
      print }'
}




need_cand() {
  [ -x "$CAND" ] || die "lane '$1' tests the candidate compiler; include the build lane"
}


if [ "$select_only" -eq 1 ]; then
  need_cand select
  trap queue_release EXIT
  [ "${GATE_QUEUE:-1}" = 0 ] || queue_acquire
  select=1 selected=0 select_label=corpus
  select_programs
  [ "$selected" -eq 0 ] || cat "$EMIT/only.corpus"
  exit 0
fi

if [ "$record" -eq 0 ] && [ -f "$KNOWN" ]; then
  unnoted=$(for f in "$KNOWN" "$KNOWN_LOCAL"; do
    [ -f "$f" ] && jq -r --arg f "$f" 'to_entries[] | .key as $l | .value | to_entries[]
                   | select((.value.note // "") == "") | "  no reason: \($l) · \(.key) (\($f))"' "$f"
  done)
  if [ -n "$unnoted" ]; then
    printf '%s\n' "$unnoted" >&2
    die "known red(s) without a note: each one names why it is still red, or the card that owns it"
  fi
fi
record_select_off

mkdir -p "$OUT"
flaky_ids >"$OUT/flaky.ids"
rm -rf "$EMIT"
rm -f "$OUT/stale" "$OUT/known-red.pruned.json"

SLOTS_DIR="$OUT/slots"

take_slot() {
  local i
  while :; do
    for ((i = 0; i < PAR; i++)); do mkdir "$SLOTS_DIR/$i" 2>/dev/null && { echo "$i"; return; }; done
    sleep 1
  done
}

with_slot() {
  local s rc
  s=$(take_slot)
  "$@"; rc=$?
  rmdir "$SLOTS_DIR/$s" 2>/dev/null
  return $rc
}

with_test_binary() {
  until mkdir "$SLOTS_DIR/test-binary" 2>/dev/null; do sleep 1; done
  "$@"; local rc=$?
  rmdir "$SLOTS_DIR/test-binary" 2>/dev/null
  return $rc
}

run_sharded_lane() {
  local lane=$1 var=$2 runner=$3 n=$4 i rc=0 part prc claims=""
  if [ "$lane" = guard ]; then
    claims="$OUT/guard.claims"
    rm -rf "$claims" && mkdir -p "$claims/done" "$claims/taken"
  fi
  for ((i = 0; i < n; i++)); do
    part="$OUT/$lane.$i.part"
    (with_slot env -u FORCE_COLOR NO_COLOR=1 "$var=$i/$n" GUARD_CLAIMS="$claims" MSC="$CAND" "$CAND" run --target=raiser "$runner" >"$part" 2>&1; echo $? >"$part.rc") &
  done
  wait
  [ -z "$claims" ] || unrun_claims "$claims" || rc=1
  for ((i = 0; i < n; i++)); do
    part="$OUT/$lane.$i.part"
    cat "$part"
    prc=$(cat "$part.rc" 2>/dev/null)
    if [ "$prc" != 0 ]; then
      rc=1
      grep -q '^FAIL ' "$part" || printf 'FAIL %s shard %s/%s: exit %s with no named failure\n' "$lane" "$i" "$n" "${prc:-none}"
    fi
    rm -f "$part" "$part.rc"
  done
  return $rc
}

emit_rc_scan() {
  local checked current
  [ "$rcscan_on" -eq 1 ] || return 0
  checked=$(file_digest "$CAND") || return 1
  env -u NO_COLOR -u FORCE_COLOR "$CAND" run $CC_FLAG src/test/emitRcScan.ms "$CAND" $CC_FLAG || return $?
  current=$(file_digest "$CAND") || return 1
  [ "$current" = "$checked" ] || { say "FAIL self-host: candidate changed during the emit rc scan"; return 1; }
}

build_lane() {
  local producer="" current="" candidate="" graph_dir=""
  if through_graph build; then
    run_lane_through_graph build || return $?
    rm -f "$CAND" && cp "$graph_dir/candidate" "$CAND" && chmod +x "$CAND" || { say "FAIL self-host: the build graph left no candidate in $graph_dir"; return 1; }
    emit_rc_scan; return $?
  fi
  if [ "$release" -eq 0 ] && [ "$record" -eq 0 ] \
    && [ -n "$(printf '%s\n' "$paths" | grep -Ev "$INERT")" ] \
    && ! printf '%s\n' "$paths" | grep -Ev "$INERT|^src/test/" | grep -q . \
    && same_bootstrap_root; then
    producer=$(file_digest "$BUILDER") || producer=""
  fi
  env -u NO_COLOR -u FORCE_COLOR bash -c "$(lane_cmd build)" || return $?
  if [ -n "$producer" ] && [ "$producer" != none ]; then
    current=$(file_digest "$BUILDER") || return 1
    [ "$current" = "$producer" ] || { say "FAIL self-host: builder changed during gen1"; return 1; }
    if [ -x "$CAND" ] && same_bootstrap_root; then
      candidate=$(file_digest "$CAND") || candidate=""
    fi
  fi
  if [ -n "$candidate" ] && [ "$candidate" = "$producer" ]; then
    say "gate: self-host gen1 = builder (byte-identical fixed point; native inputs checked)"
  else
    if [ ! -f "${CAND}_link.rsp" ]; then
      say "gate: gen1's link was cached and wrote no link response file, linking it again"
      rm -f "$CAND" "${CAND%.exe}.pdb"
      env -u NO_COLOR -u FORCE_COLOR bash -c "$(lane_cmd build)" || return $?
    fi
    self_host_boot "$CAND" "$CC_FLAG" || return $?
  fi
  emit_rc_scan
}

lane_body() {
  local lane=$1 log="$OUT/$1.log" rc t0=$SECONDS
  [ "$lane" != build ] || rm -f "$CAND.key" "${CAND}_link.rsp"
  local via=$lane
  case "$lane" in tests|suite|build) ;; *) ! through_graph "$lane" || via=graph ;; esac
  case "$via" in
    graph) with_slot bounded run_lane_through_graph "$lane" >"$log" 2>&1; rc=$? ;;
    build) with_slot bounded build_lane >"$log" 2>&1; rc=$? ;;
    tools) bounded run_tools_lane >"$log" 2>&1; rc=$? ;;
    tests|suite) bounded run_test_lane "$lane" >"$log" 2>&1; rc=$? ;;
    guard) bounded run_sharded_lane guard GUARD_SHARD src/test/guard/run.ms "${GATE_GUARD_SHARDS:-$PAR}" >"$log" 2>&1; rc=$? ;;
    hcr) HCR_IC_ORACLE=$(hcr_wants_ic_oracle && echo 1 || echo 0) bounded run_sharded_lane hcr HCR_SHARD src/test/hcr/run.ms "${GATE_HCR_SHARDS:-$PAR}" >"$log" 2>&1; rc=$? ;;
    solana) with_slot bounded run_solana_lane >"$log" 2>&1; rc=$? ;;
    crypto) with_slot bounded run_crypto_lane >"$log" 2>&1; rc=$? ;;
    toolchain) MSC="$CAND" with_slot bounded "$CAND" run tools/managedToolchain/platformMatrix.ms gate >"$log" 2>&1; rc=$? ;;
    wasmmix) with_slot bounded run_wasmmix_lane >"$log" 2>&1; rc=$? ;;
    boundary|corpus|san|tsan|lsp) with_slot bounded env -u FORCE_COLOR NO_COLOR=1 bash -c "$(lane_cmd "$lane")" >"$log" 2>&1; rc=$? ;;
    *) with_slot bounded env -u NO_COLOR -u FORCE_COLOR bash -c "$(lane_cmd "$lane")" >"$log" 2>&1; rc=$? ;;
  esac
  # a failed cell's build log sits in this checkout's out/, which the next gate overwrites; carry its tail in the lane log
  case $lane in corpus|san|tsan)
    sed -n 's/.* build failed — \(out\/[^ ]*\)$/\1/p' "$log" | head -5 | while read -r f; do
      [ -f "$f" ] && { echo "---- $f (last 40 lines)"; tail -40 "$f" | sed 's/^/    | /'; }
    done >>"$log" ;;
  esac
  if [ "$lane" = build ] && [ "$rc" -eq 0 ] && [ -n "$cand_key" ] && [ -z "$(git status --porcelain -- src std runtime)" ] \
    && [ "$(tree_key HEAD)" = "$cand_key" ]; then
    printf '%s\n' "$cand_key" >"$CAND.key"
  fi
  printf '\nSECS=%d\nRC=%d\nEND\n' "$((SECONDS - t0))" "$rc" >>"$log"
}

start=$SECONDS
ran="" blocked="" verdict=GREEN stopped="" selected=0 keys_started=0 runners_built="" narrow="" only_csv="" ADMIT_WAITED=0 red_sum=0 new_sum=0 flaky_sum=0 stale_local=0
trap queue_release EXIT
[ "$lanes" = tools ] || { [ "${GATE_QUEUE:-1}" = 0 ] || queue_acquire; warn_slow_starts; }
PAR=$(cap_jobs "${GATE_PAR:-$(share_of_cores 5)}") || exit $?
rm -rf "$SLOTS_DIR" && mkdir -p "$SLOTS_DIR"
resume_open

for phase in "${PHASES[@]}"; do
  reread_share || exit $?
  todo=""
  for lane in $phase; do case " $lanes " in *" $lane "*) todo="$todo $lane" ;; esac; done
  [ -n "$todo" ] || continue
  if [ -n "$stopped" ]; then
    for lane in $todo; do say "gate: $lane skipped, $stopped has a new red"; done
    continue
  fi
  fresh=""
  for lane in $todo; do skip_lane "$lane" || fresh="$fresh $lane"; done
  [ "$todo" = " tools" ] || [ -z "$fresh" ] || admit
  heavy=0
  for lane in $todo; do case "$lane" in corpus|san|tsan) heavy=$((heavy + 1)) ;; esac; done
  [ "$heavy" -ge 1 ] || heavy=1
  export MSCORPUS_BUILD_JOBS
  MSCORPUS_BUILD_JOBS=$(build_width "$heavy") || exit $?
  select_pid="" keys_pid=""
  case " $todo " in *" suite "*|*" tests "*|*" corpus "*|*" san "*)
    if [ "$select" -eq 1 ] && [ "$selected" -eq 0 ] && [ -x "$CAND" ]; then
      (with_slot select_programs; printf '%s %s\n' "$select" "$selected" >"$OUT/select.state") & select_pid=$!
    fi ;;
  esac
  pids="" launched=""
  for lane in $todo; do
    log="$OUT/$lane.log"
    : >"$OUT/$lane.scope"
    case "$lane" in build|tools) ;; *) need_cand "$lane" ;; esac
    if [ "$lane" = tsan ]; then case " $blocked " in *" san "*)
      say "gate: tsan BLOCKED, the san run that writes its program list was blocked on this host"; blocked="$blocked tsan"; continue ;;
    esac; fi
    case "$lane" in corpus|san|tsan)
      if [ -n "$select_pid" ]; then wait "$select_pid"; select_pid=""; read -r select selected <"$OUT/select.state"; fi
      [ "$select" -eq 0 ] || [ "$selected" -eq 1 ] || select_programs
      narrow="" only_csv=""
      narrow_for "$lane"
      if select_leaves_nothing "$lane"; then say "gate: $lane skipped, every program has a recorded pass"; continue; fi
      printf '%s\n' "$only_csv" >"$OUT/$lane.scope" ;;
    esac
    launched="$launched $lane"
    if skip_lane "$lane"; then continue; fi
    through_graph "$lane" || build_runner "$lane"
    lane_body "$lane" & pids="$pids $!"
  done
  [ -z "$pids" ] || wait $pids
  if [ -n "$select_pid" ]; then wait "$select_pid"; read -r select selected <"$OUT/select.state"; fi
  [ -z "$keys_pid" ] || wait "$keys_pid"
  for lane in $launched; do
  log="$OUT/$lane.log"
  rc=$(sed -n 's/^RC=\([0-9][0-9]*\)$/\1/p' "$log" | tail -1); rc=${rc:-1}
  secs=$(sed -n 's/^SECS=\([0-9][0-9]*\)$/\1/p' "$log" | tail -1)
  if [ "$lane" = san ] && [ "$rc" = 77 ] && grep -q '!! SAN BLOCKED' "$log"; then
    say "gate: san $(fmt_secs "${secs:-0}") · BLOCKED on this host, $(sed -n 's/^ *!! SAN BLOCKED — //p' "$log" | head -1)"
    blocked="$blocked san"
    ledger san "${secs:-0}" "$rc" 0 0 0 0 "$ADMIT_WAITED"
    continue
  fi
  read -r only_csv <"$OUT/$lane.scope" || only_csv=""
  reused=""
  if [ "$reuse" -eq 1 ]; then reused=" (reused log)"; elif resume_kept "$lane"; then reused=" (kept from the BUSY run)"; else record_passes "$lane" "$rc"; fi
  { reds_of "$lane" "$log" "$rc"; grep -q '^TIMEOUT after ' "$log" && echo "timed out"; } | sort -u >"$OUT/$lane.red.all"
  split_flaky keep <"$OUT/$lane.red.all" >"$OUT/$lane.flaky"
  split_flaky drop <"$OUT/$lane.red.all" >"$OUT/$lane.red"
  if [ "$rc" -ne 0 ] && [ ! -s "$OUT/$lane.red.all" ]; then echo "$lane: exit $rc with no named failure" >"$OUT/$lane.red"; fi
  known_of "$lane" | scope_known "$lane" | split_flaky drop >"$OUT/$lane.known"
  comm -23 "$OUT/$lane.red" "$OUT/$lane.known" >"$OUT/$lane.new"
  triage_lane "$lane"
  comm -13 "$OUT/$lane.red" "$OUT/$lane.known" >"$OUT/$lane.fixed"
  n_red=$(grep -c . "$OUT/$lane.red" | tr -d ' ')
  n_new=$(grep -c . "$OUT/$lane.new" | tr -d ' ')
  if [ "$rc" -ne 0 ] && [ "$n_red" -eq 0 ] && [ ! -s "$OUT/$lane.flaky" ]; then
    n_red=1; n_new=1
    say "  new: $lane: exit $rc with no named failure, and its red file could not be written"
  fi
  n_fixed=$(grep -c . "$OUT/$lane.fixed" | tr -d ' ')
  n_flaky=$(grep -c . "$OUT/$lane.flaky" | tr -d ' ')
  n_mine=$(grep -c . "$OUT/$lane.notyours" | tr -d ' ')
  [ -z "$only_csv" ] || reused="$reused on $(printf '%s' "$only_csv" | tr ',' '\n' | grep -c . | tr -d ' ') program(s)"
  line="gate: $lane$reused $(fmt_secs "${secs:-0}") · $n_red red · $((n_red - n_new - n_mine)) known · $n_new new"
  [ "$n_mine" -eq 0 ] || line="$line · $n_mine not the slice's"
  [ "$n_fixed" -eq 0 ] || line="$line · $n_fixed known-now-green ($(head -3 "$OUT/$lane.fixed" | paste -sd, - | sed 's/,/, /g'))"
  xp=$(sed -n 's/^.* \([0-9][0-9]*\) xpass$/\1/p' "$log" | tail -1)
  [ -z "$xp" ] || [ "$xp" = 0 ] || line="$line · $xp xpass"
  [ "$n_flaky" -eq 0 ] || line="$line · $n_flaky flaky ($(head -3 "$OUT/$lane.flaky" | paste -sd, - | sed 's/,/, /g'))"
  totals=$(totals_of "$lane" "$log")
  [ -z "$totals" ] || line="$line · $totals case"
  say "$line"
  red_sum=$((red_sum + n_red)); new_sum=$((new_sum + n_new)); flaky_sum=$((flaky_sum + n_flaky + n_mine)); ledger "$lane" "${secs:-0}" "$rc" "$n_red" "$((n_red - n_new - n_mine))" "$n_new" "$((n_flaky + n_mine))" "$ADMIT_WAITED"
  while IFS=$'\t' read -r name why; do say "  not the slice's: $name ($why; $OUT/$lane.triage.log)"; done <"$OUT/$lane.notyours"
  ran="$ran $lane"
  [ "$n_new" -gt 0 ] || resume_green "$lane"
  if [ "$n_fixed" -gt 0 ] && [ "$record" -eq 0 ]; then
    while IFS= read -r name; do
      file=$(known_file_of "$lane" "$name")
      say "  known-now-green: $name ($file)"
      [ "$file" != "$KNOWN_LOCAL" ] || stale_local=1
      printf '%s\t%s\n' "$lane" "$name" >>"$OUT/stale"
    done <"$OUT/$lane.fixed"
  fi
  if [ "$n_new" -gt 0 ] && [ "$record" -eq 0 ]; then
    verdict=RED; stopped=$lane
    while IFS= read -r name; do
      say "  new: $name"
      grep -F -A3 -- "$name" "$log" | sed -n '2,4p' | sed 's/^/       /'
    done <"$OUT/$lane.new"
    say "  log: $log"
  fi
  done
done

resume_close
if [ "$record" -eq 1 ]; then
  sha=$(git rev-parse --short HEAD)
  target="$KNOWN"
  [ "$record_local" -eq 0 ] || { target="$KNOWN_LOCAL"; mkdir -p "$(dirname "$KNOWN_LOCAL")" || die "--record --local: cannot create the directory of $KNOWN_LOCAL"; }
  [ -f "$target" ] || echo '{}' >"$target.prev"
  [ -f "$target" ] && cp "$target" "$target.prev"
  merged="$OUT/known.merged"
  jq --arg lanes "$KNOWN_LANES flaky" 'with_entries(select(.key as $k | $lanes | split(" ") | index($k)))' "$target.prev" >"$merged" \
    || die "--record: cannot read $target.prev"
  for lane in $ran; do
    case " $KNOWN_LANES " in *" $lane "*) ;; *) continue ;; esac
    if [ "$record_local" -eq 1 ]; then
      jq -r --arg l "$lane" '.[$l] // {} | keys[]' "$KNOWN" | tr -d '\r' | sort -u | comm -23 "$OUT/$lane.red" - >"$OUT/$lane.record"
    else
      cp "$OUT/$lane.red" "$OUT/$lane.record"
    fi
    jq --arg l "$lane" --arg sha "$sha" --rawfile reds "$OUT/$lane.record" '
      . as $prev
      | ($reds | split("\n") | map(select(length > 0))) as $names
      | $prev + {($l): ($names | map({key: ., value: (($prev[$l] // {})[.] // {since: $sha, note: ""})}) | from_entries)}' "$merged" >"$merged.next" \
      && mv "$merged.next" "$merged" || die "--record: merging the $lane reds failed"
  done
  known_format <"$merged" >"$target" || die "--record: writing $target failed"
  diff -u "$target.prev" "$target" | sed -n '3,$p'
  rm -f "$target.prev"
  say "gate: RECORDED $(jq '[.[] | length] | add // 0' "$target") known red(s) at $sha ($(fmt_secs $((SECONDS - start)))) -> ${target#"$TOP"/}"
  ledger total $((SECONDS - start)) 0 "$red_sum" "$((red_sum - new_sum))" "$new_sum" "$flaky_sum" "$ADMIT_WAITED"
  exit 0
fi

if [ -s "$OUT/stale" ] && [ "$verdict" = GREEN ]; then
  say "gate: $(grep -c . "$OUT/stale" | tr -d ' ') known red(s) pass now; each one masks a regression until it is dropped"
  prune_known "$OUT/stale" "$OUT/known-red.pruned.json" || die "writing $OUT/known-red.pruned.json failed"
  [ ! -f "$OUT/known-red.pruned.json" ] \
    || say "  src/test/known-red.json without them: ${OUT#"$TOP"/}/known-red.pruned.json; tools/wt.sh land commits it as \"test: drop known-red entries that are green\""
  [ "$stale_local" -eq 0 ] || say "  $KNOWN_LOCAL: a gate host replaces this file every gate; a red only one platform or host shows gets a compiler inbox card (~/metascript/.inbox/compiler/), and --record runs on macOS on a clean main"
fi
shadow_lanes() {
  local d=$1 args=(lanes "--base=$base" "--paths=$d/changed.paths")
  [ "$release" -eq 0 ] || args+=(--release)
  [ "$record" -eq 0 ] || args+=(--record)
  [ "$full" -eq 0 ] || args+=(--full)
  [ -z "$lanes_arg" ] || args+=("--lanes=$lanes_arg")
  [ -z "$with_arg" ] || args+=("--with=$with_arg")
  [ -z "$programs_arg" ] || args+=("--programs=$programs_arg")
  args+=("--builder-skips=$suite_said")
  "$d/verdict$EXE_SUFFIX" "${args[@]}" 2>&1 | grep -v '^gate: core only; ' >"$d/lanes.txt"
  if cmp -s "$OUT/explained" "$d/lanes.txt"; then say "gate: shadow lanes: tools/gate.ms picks the same lanes for the same reasons"
  else say "gate: shadow lanes differ ($d/lanes.txt against $OUT/explained)"; fi
}
shadow_verdict() {
  local d="$OUT/shadow" lane sh ms differs="" n=0 known=("$KNOWN")
  [ "${GATE_SHADOW:-1}" != 0 ] && [ -x "$CAND" ] && [ ! -s "$OUT/build.new" ] && [ -f tools/gate.ms ] && [ -n "$ran" ] || return 0
  [ ! -f "$KNOWN_LOCAL" ] || known+=("$KNOWN_LOCAL")
  rm -rf "$d"; mkdir -p "$d" || return 0
  printf '%s\n' "$paths" >"$d/changed.paths"
  for lane in $ran; do
    cp "$OUT/$lane.log" "$d/" 2>/dev/null
    [ ! -f "$OUT/$lane.judged" ] || { cp "$OUT/$lane.tri.main" "$d/$lane.reruns.main"; cp "$OUT/$lane.tri.slice" "$d/$lane.reruns.slice"; } 2>/dev/null
    [ ! -s "$OUT/$lane.notyours.cached" ] || cut -f1 "$OUT/$lane.notyours.cached" >"$d/$lane.reruns.cached"
    [ ! -f "$OUT/$lane.judged" ] || { cp "$OUT/$lane.tri.main.finished" "$d/$lane.reruns.main.finished"; cp "$OUT/$lane.tri.slice.finished" "$d/$lane.reruns.slice.finished"; } 2>/dev/null
  done
  env -u NO_COLOR -u FORCE_COLOR "$CAND" build tools/gate.ms --output="$d/verdict$EXE_SUFFIX" >"$d/build.txt" 2>&1 \
    || { say "gate: shadow verdict: tools/gate.ms did not build ($d/build.txt)"; return 0; }
  "$d/verdict$EXE_SUFFIX" "$d" "${known[@]}" >"$d/verdict.txt" 2>&1
  sed -n 's/^  slow: /gate: slow: /p' "$d/verdict.txt"
  for lane in $ran; do
    n=$((n + 1))
    sh="$(grep -c . "$OUT/$lane.red" | tr -d ' ') red · $(grep -c . "$OUT/$lane.new" | tr -d ' ') new · $(grep -c . "$OUT/$lane.notyours" | tr -d ' ') not the slice's"
    ms=$(sed -n "s/^gate: $lane [0-9]*s · \\([0-9]* red\\) · [0-9]* known · \\([0-9]* new\\).*$/\\1 · \\2/p" "$d/verdict.txt")
    sh="$sh · $(totals_of "$lane" "$OUT/$lane.log" | grep . || echo no) case"
    ms="$ms · $(sed -n "s/^gate: $lane [0-9]*s · .* · \\([0-9]*\\) not the slice's.*$/\\1/p" "$d/verdict.txt" | grep . || echo 0) not the slice's"
    ms="$ms · $(sed -n "s/^gate: $lane [0-9]*s · .* · \\([0-9]*\\/[0-9]*\\) case$/\\1/p" "$d/verdict.txt" | grep . || echo no) case"
    [ "$sh" = "$ms" ] || differs="$differs $lane (gate.sh $sh; gate.ms ${ms:-no line})"
  done
  if [ -z "$differs" ]; then say "gate: shadow verdict: tools/gate.ms counts the same reds in $n lane(s)"
  else say "gate: shadow verdict differs:$differs ($d/verdict.txt)"; fi
  shadow_lanes "$d"
}
shadow_verdict
say "gate: $verdict ($(printf '%s' "$ran" | sed 's/^ //; s/ /, /g')) $(fmt_secs $((SECONDS - start)))${blocked:+ · not run on this host:$blocked}"
ledger total $((SECONDS - start)) "$([ "$verdict" = GREEN ] && echo 0 || echo 1)" "$red_sum" "$((red_sum - new_sum))" "$new_sum" "$flaky_sum" "$ADMIT_WAITED"
if [ "$verdict" = GREEN ]; then adopt_builder GREEN "$ran"; exit 0; fi
exit 1
