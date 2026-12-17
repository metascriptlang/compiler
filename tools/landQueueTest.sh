#!/usr/bin/env bash
set -u
SRC=${LQ_SRC:-$(cd "$(dirname "$0")" && pwd)}
RUNNER=$SRC/landQueue.sh
ADAPTER=$SRC/wt.sh
WT=${MSC_WT_TOOL:-$HOME/nerdtools/claude/tools/wt.sh}
[ -f "$WT" ] || { printf 'landQueueTest: the shared entrypoint %s is missing; set MSC_WT_TOOL\n' "$WT"; exit 1; }
WAITER=${1:-}
[ -x "$WAITER" ] || { printf 'landQueueTest: pass the built tools/landWait.ms; the build graph does: msc build -Dlanes=tools.tools_landQueueTest.sh.self-test lanes\n'; exit 1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/landQueueTest.XXXXXX") || exit 1
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad() {
  FAIL=$((FAIL + 1))
  printf 'FAIL %s\n' "$1"
  mkdir -p "$T/kept/${1%% *}"
  cp -R "$T/ws/queue" "$T/ctl" "$T/kept/${1%% *}/" 2>/dev/null
  git -C "$R" log --format='%h %s' main >"$T/kept/${1%% *}/main.log" 2>/dev/null
}
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

bounded() {
  local s=$1 pid i
  shift
  "$@" &
  pid=$!
  for ((i = 0; i < s * 4; i++)); do
    kill -0 "$pid" 2>/dev/null || { wait "$pid"; return; }
    sleep 0.25
  done
  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  return 124
}

stop_runner() {
  [ -d "$T/ctl" ] && touch "$T/ctl/release"
  runner_down 40 || kill "$(cat "$T/ws/queue/runner.lock/pid" 2>/dev/null)" 2>/dev/null
  runner_down 10
}
trap 'stop_runner; if [ "$FAIL" -eq 0 ]; then rm -rf "$T"; else printf "landQueueTest: logs kept in %s\\n" "$T"; fi' EXIT

setup() {
  stop_runner
  rm -rf "$T/ws" "$T/ctl" "$T/fakebin" "$T/decoy" "$T/decoy-wt"; mkdir -p "$T/ws/.wt" "$T/ctl" "$T/fakebin"
  export MSC_LAND_MAC=1 MSC_LAND_GATE=tools/fakeGate.sh LQ_TEST=$T/ctl MSC_LAND_QUEUE=$T/ws/queue MSC_WT_TOOL=$WT MSC_REMOTE_VERDICTS=$T/ws/verdicts
  export MSC_LAND_WAITER=$WAITER
  unset MSC_WT_ROOT WT_CARD_ROOT WT_WORKTREE_ROOT WT_BASE CLAUDE_PROJECT_DIR GATE_PAR MSCORPUS_BUILD_JOBS
  R=$T/ws/repo
  git init -q -b main "$R"
  git -C "$R" config user.email t@t; git -C "$R" config user.name t
  mkdir -p "$R/tools"
  cp "$ADAPTER" "$R/tools/wt.sh"; cp "$RUNNER" "$R/tools/landQueue.sh"
  cat >"$R/tools/fakeGate.sh" <<'EOF'
#!/usr/bin/env bash
name=$(git symbolic-ref --short HEAD)
printf '%s head=%s files=%s par=%s jobs=%s\n' "$name" "$(git rev-parse --short HEAD)" "$(git ls-tree --name-only HEAD | grep -v '^tools$' | paste -sd, -)" "${GATE_PAR:-}" "${MSCORPUS_BUILD_JOBS:-}" >>"$LQ_TEST/gates.log"
v=$(cat verdict 2>/dev/null || echo green)
n=$(( $(cat "$LQ_TEST/count.${name#wt/}" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$LQ_TEST/count.${name#wt/}"
case "$v" in
  busy3) [ "$n" -gt 3 ] || { echo "gate: BUSY 3 free cores < 14 after 1800s"; exit 75; }; exit 0 ;;
  busyred) [ "$n" -gt 1 ] || { echo "gate: BUSY 3 free cores < 14 after 1800s"; exit 75; }; echo "gate: RED (tests) 0m01s"; exit 1 ;;
  green) exit 0 ;;
  prune) mkdir -p out/gate; printf '{"kept":{}}\n' >out/gate/known-red.pruned.json; exit 0 ;;
  red) echo "gate: RED (tests) 0m01s"; exit 1 ;;
  hold) touch "$LQ_TEST/holding.${name#wt/}"; while [ ! -e "$LQ_TEST/release" ]; do sleep 0.2; done; exit 0 ;;
esac
EOF
  chmod +x "$R/tools/fakeGate.sh"
  echo base >"$R/base.txt"
  git -C "$R" add -A; git -C "$R" commit -qm init
}

mkwt() {
  local n=$1 verdict=${2:-green} w=$T/ws/.wt/wt-$1
  git -C "$R" worktree add -q -b "wt/$n" "$w" main
  echo "$n" >"$w/$n.txt"; printf '%s\n' "$verdict" >"$w/verdict"
  git -C "$w" add -A; git -C "$w" commit -qm "add $n"
}

remotegreen() {
  mkdir -p "$MSC_REMOTE_VERDICTS"
  printf 'patch=%s\npatch_verbatim=%s\nbase=%s\nhost=test-host\nresult=GREEN\n' \
    "$(git -C "$R" diff -U0 --no-renames main "wt/$1" | git patch-id --stable | cut -d' ' -f1)" \
    "$(git -C "$R" diff -U0 --no-renames main "wt/$1" | git patch-id --verbatim | cut -d' ' -f1)" "$(git -C "$R" rev-parse main)" >"$MSC_REMOTE_VERDICTS/$1"
}
setverdict() { printf '%s\n' "$2" >"$T/ws/.wt/wt-$1/verdict"; git -C "$T/ws/.wt/wt-$1" commit -qam "verdict $2"; }
sbwt() { env -u WT_CWD -u CLAUDE_PROJECT_DIR bash "$WT" "$@"; }
enqueue() { (cd "$T/ws/.wt/wt-$1" && sbwt land "$1" --async) >"$T/ctl/enq.$1" 2>&1; }
waitfor() { (cd "$T/ws/.wt/wt-$1" && bounded "${2:-60}" sbwt land "$1" --wait) >"$T/ctl/wait.$1" 2>&1; echo $?; }
runner_down() { local i; for i in $(seq 1 ${1:-30}); do [ -d "$T/ws/queue/runner.lock" ] || return 0; sleep 0.5; done; return 1; }
onmain() { git -C "$R" ls-tree --name-only main | grep -qx "$1"; }

echo "== S1 single green land, --wait reports it"
setup; mkwt a
enqueue a
rc=$(waitfor a)
check "S1 wait rc 0" '[ "$rc" = 0 ]'
check "S1 a.txt on main" 'onmain a.txt'
check "S1 .done written" '[ -e "$MSC_LAND_QUEUE/a.done" ]'
check "S1 main checkout file synced" '[ -e "$R/a.txt" ]'
check "S1 runner exits once the queue is empty" 'runner_down 20'
check "S1 gate runs at the bounded width when the caller set none" 'grep -q "^wt/a .* par=3 jobs=8$" "$T/ctl/gates.log"'

echo "== S2 two queued lands: the second is gated on a tree that contains the first"
setup; mkwt a; mkwt b
enqueue a; enqueue b
ra=$(waitfor a); rb=$(waitfor b)
check "S2 both landed" '[ "$ra" = 0 ] && [ "$rb" = 0 ] && onmain a.txt && onmain b.txt'
check "S2 b gated with a.txt in its tree" 'grep -q "^wt/b .*files=.*a\.txt" "$T/ctl/gates.log"'
check "S2 main is linear a then b" '[ "$(git -C "$R" log --format=%s main | grep -c "^add ")" = 2 ]'

echo "== S3 red item: main untouched, wait rc 1, next item still lands"
setup; mkwt r red; mkwt c
enqueue r; enqueue c
rr=$(waitfor r); rc2=$(waitfor c)
check "S3 red wait rc 1" '[ "$rr" = 1 ]'
check "S3 r not on main" '! onmain r.txt'
check "S3 .red holds the gate line" 'grep -q "gate: RED" "$MSC_LAND_QUEUE/r.red"'
check "S3 c landed after the red" '[ "$rc2" = 0 ] && onmain c.txt'

echo "== S4 dirty worktree when its turn comes"
setup; mkwt h hold; mkwt d
enqueue h; enqueue d
for i in $(seq 1 40); do [ -e "$LQ_TEST/holding.h" ] && break; sleep 0.25; done
echo dirt >>"$T/ws/.wt/wt-d/d.txt"
touch "$LQ_TEST/release"
rh=$(waitfor h); rd=$(waitfor d)
check "S4 h landed" '[ "$rh" = 0 ] && onmain h.txt'
check "S4 dirty d reported red, not dropped silently" '[ "$rd" = 1 ] && grep -q "uncommitted" "$MSC_LAND_QUEUE/d.red"'

echo "== S5 main moves during the gate through a file the slice changes, the rebase is clean: one gate, landed"
setup; printf '1\n2\n3\n4\n5\n' >"$R/shared.txt"; git -C "$R" add shared.txt; git -C "$R" commit -qm "add shared"
mkwt m hold
sed -i.bak 's/^1$/one/' "$T/ws/.wt/wt-m/shared.txt"; rm -f "$T/ws/.wt/wt-m/shared.txt.bak"; git -C "$T/ws/.wt/wt-m" commit -qam "edit shared top"
enqueue m
for i in $(seq 1 40); do [ -e "$LQ_TEST/holding.m" ] && break; sleep 0.25; done
sed -i.bak 's/^3$/three/' "$R/shared.txt"; rm -f "$R/shared.txt.bak"; git -C "$R" commit -qam "edit shared next line on main"
touch "$LQ_TEST/release"
rm=$(waitfor m 60)
check "S5 landed" '[ "$rm" = 0 ] && onmain m.txt && [ "$(git -C "$R" show main:shared.txt | paste -sd, -)" = one,2,three,4,5 ]'
check "S5 gated once" '[ "$(grep -c "^wt/m " "$T/ctl/gates.log")" = 1 ]'

echo "== S5b main moves during the gate by files the slice leaves alone: one gate, landed"
setup; mkwt m2 hold
enqueue m2
for i in $(seq 1 40); do [ -e "$LQ_TEST/holding.m2" ] && break; sleep 0.25; done
echo other >"$R/other.txt"; git -C "$R" add other.txt; git -C "$R" commit -qm "add other on main"
touch "$LQ_TEST/release"
rm2=$(waitfor m2 60)
check "S5b landed beside other.txt" '[ "$rm2" = 0 ] && onmain m2.txt && onmain other.txt'
check "S5b gated once" '[ "$(grep -c "^wt/m2 " "$T/ctl/gates.log")" = 1 ]'

echo "== S6 gate BUSY is queued again without counting a try, past the try limit, and lands"
setup; mkwt y busy3
enqueue y
ry=$(waitfor y 60)
check "S6 four BUSY-then-green gates land" '[ "$ry" = 0 ] && onmain y.txt && [ "$(grep -c "^wt/y " "$T/ctl/gates.log")" = 4 ]'
check "S6 no BUSY counted a try" '[ "$(grep -c "y: land, try 1$" "$MSC_LAND_QUEUE/runner.log")" = 4 ] && [ "$(grep -c "y: machine busy" "$MSC_LAND_QUEUE/runner.log")" = 3 ]'

echo "== S6b a red after a BUSY try is red, not mistaken for the earlier BUSY"
setup; mkwt b2 busyred
enqueue b2
rb2=$(waitfor b2 60)
check "S6b red after one BUSY" '[ "$rb2" = 1 ] && ! onmain b2.txt && [ "$(grep -c "^wt/b2 " "$T/ctl/gates.log")" = 2 ] && grep -q "gate: RED" "$MSC_LAND_QUEUE/b2.red"'

echo "== S7 enqueue with no name from inside the worktree; hyphen names do not collide"
setup; mkwt alias; mkwt fix-alias
(cd "$T/ws/.wt/wt-fix-alias" && sbwt land --async) >"$T/ctl/enq.fix-alias" 2>&1
(cd "$T/ws/.wt/wt-alias" && sbwt land alias --async) >"$T/ctl/enq.alias" 2>&1
r1=$(waitfor fix-alias); r2=$(waitfor alias)
check "S7 both landed" '[ "$r1" = 0 ] && [ "$r2" = 0 ] && onmain alias.txt && onmain fix-alias.txt'

echo "== S8 stale lock from a dead runner is taken over"
setup; mkwt s
mkdir -p "$MSC_LAND_QUEUE/runner.lock"; echo 999999 >"$MSC_LAND_QUEUE/runner.lock/pid"
enqueue s
rs=$(waitfor s)
check "S8 landed despite stale lock" '[ "$rs" = 0 ] && grep -q "stale lock" "$MSC_LAND_QUEUE/runner.log"'

echo "== S9 a second runner exits while one holds the lock"
setup; mkwt k hold
enqueue k
for i in $(seq 1 40); do [ -e "$LQ_TEST/holding.k" ] && break; sleep 0.25; done
bash "$R/tools/landQueue.sh"; second=$?
check "S9 second runner exits 0 immediately" '[ "$second" = 0 ] && [ "$(grep -c "runner up" "$MSC_LAND_QUEUE/runner.log")" = 1 ]'
touch "$LQ_TEST/release"; waitfor k >/dev/null

echo "== S10 enqueue right as the runner exits on an empty queue: nothing stranded"
setup
stranded=0
for n in 1 2 3 4 5 6; do
  mkwt "e$n"; enqueue "e$n"
  r=$(waitfor "e$n" 30); [ "$r" = 0 ] || stranded=$((stranded + 1))
done
check "S10 six lands across runner exits, none stranded" '[ "$stranded" = 0 ]'

echo "== S11 --wait on a name that was never queued fails loud"
setup; mkwt n
rn=$(waitfor n 10)
check "S11 wait rc nonzero with a reason" '[ "$rn" != 0 ] && grep -q "nothing queued" "$T/ctl/wait.n"'

echo "== S12 an idle msc.exe on the box (an editor's language server) does not hold the land"
setup; export MSC_LAND_QUEUE_BUSY_MAX=600
printf '#!/usr/bin/env bash\necho "Image Name   PID"\necho "=========== ===="\necho "msc.exe      1234"\n' >"$T/fakebin/tasklist"; chmod +x "$T/fakebin/tasklist"
mkwt w
(export PATH=$T/fakebin:$PATH; cd "$T/ws/.wt/wt-w" && sbwt land w --async) >/dev/null 2>&1
rw=$(waitfor w 30)
check "S12 gated at once beside msc.exe" '[ "$rw" = 0 ] && onmain w.txt && ! grep -q "machine busy" "$MSC_LAND_QUEUE/runner.log"'
unset MSC_LAND_QUEUE_BUSY_MAX

echo "== S13 a commit made during the gate, main moved by a file the slice leaves alone: nothing ungated lands"
setup; mkwt g hold
enqueue g
for i in $(seq 1 40); do [ -e "$LQ_TEST/holding.g" ] && break; sleep 0.25; done
echo late >"$T/ws/.wt/wt-g/late.txt"; git -C "$T/ws/.wt/wt-g" add late.txt; git -C "$T/ws/.wt/wt-g" commit -qm "add late"
echo other >"$R/other.txt"; git -C "$R" add other.txt; git -C "$R" commit -qm "add other on main"
touch "$LQ_TEST/release"
rg=$(waitfor g 60)
check "S13 late commit not on main" '! onmain late.txt'
check "S13 red names the moved worktree" '[ "$rg" = 1 ] && grep -q "worktree moved during the gate" "$MSC_LAND_QUEUE/g.red"'

echo "== S14 a commit made during the gate, main still: red, nothing lands"
setup; mkwt q hold
enqueue q
for i in $(seq 1 40); do [ -e "$LQ_TEST/holding.q" ] && break; sleep 0.25; done
echo late >"$T/ws/.wt/wt-q/late.txt"; git -C "$T/ws/.wt/wt-q" add late.txt; git -C "$T/ws/.wt/wt-q" commit -qm "add late"
touch "$LQ_TEST/release"
rq=$(waitfor q 60)
check "S14 neither commit on main" '! onmain late.txt && ! onmain q.txt'
check "S14 red names the moved worktree" '[ "$rq" = 1 ] && grep -q "worktree moved during the gate" "$MSC_LAND_QUEUE/q.red"'

echo "== S15 a caller's WT_CWD and CLAUDE_PROJECT_DIR do not steer the sandbox"
setup; mkwt o
D=$T/decoy
git init -q -b main "$D"; git -C "$D" config user.email t@t; git -C "$D" config user.name t
echo d >"$D/d.txt"; git -C "$D" add -A; git -C "$D" commit -qm decoy
git -C "$D" worktree add -q -b wt/o "$T/decoy-wt" main
echo o >"$T/decoy-wt/o.txt"; git -C "$T/decoy-wt" add -A; git -C "$T/decoy-wt" commit -qm "add o in decoy"
decoy_main=$(git -C "$D" rev-parse main)
(export WT_CWD=$T/decoy-wt CLAUDE_PROJECT_DIR=$T/decoy-wt; enqueue o; waitfor o >"$T/ctl/ro")
check "S15 sandbox o landed" '[ "$(cat "$T/ctl/ro")" = 0 ] && onmain o.txt'
check "S15 decoy main untouched" '[ "$(git -C "$D" rev-parse main)" = "$decoy_main" ] && [ ! -e "$D/o.txt" ]'

echo "== S16 a run a dead runner left is queued again by the next runner and lands"
setup; mkwt s; mkwt u
mkdir -p "$MSC_LAND_QUEUE"
printf 'name=s\nworktree=%s\n' "$T/ws/.wt/wt-s" >"$MSC_LAND_QUEUE/1-1.run"
enqueue u
ru=$(waitfor u 60); rs=$(waitfor s 60)
check "S16 the stranded land and the new one both land" '[ "$rs" = 0 ] && [ "$ru" = 0 ] && onmain s.txt && onmain u.txt'
check "S16 the runner log names the recovery" 'grep -q "s: queued again, a dead runner left it running" "$MSC_LAND_QUEUE/runner.log"'

echo "== S17 --async and --wait on a land a dead runner left start a runner instead of refusing or hanging"
setup; mkwt v
mkdir -p "$MSC_LAND_QUEUE"
printf 'name=v\nworktree=%s\n' "$T/ws/.wt/wt-v" >"$MSC_LAND_QUEUE/1-1.run"
enqueue v; ea=$?
rv=$(waitfor v 60)
check "S17 v landed" '[ "$ea" = 0 ] && [ "$rv" = 0 ] && onmain v.txt'

echo "== S18 a runner started without MSC_WT_ROOT beside a stray .wt in the main checkout still finds the queued worktree"
setup; mkwt x
mkdir -p "$R/.wt" "$MSC_LAND_QUEUE"
printf 'name=x\nworktree=%s\n' "$T/ws/.wt/wt-x" >"$MSC_LAND_QUEUE/1-1.item"
(cd "$T/ws" && env -u MSC_WT_ROOT nohup bash "$R/tools/landQueue.sh" >/dev/null 2>&1 &)
for i in $(seq 1 40); do [ -d "$MSC_LAND_QUEUE/runner.lock" ] || [ -e "$MSC_LAND_QUEUE/x.done" ] && break; sleep 0.25; done
(export MSC_WT_ROOT=$T/ws/.wt; waitfor x 60 >"$T/ctl/rx")
check "S18 x landed" '[ "$(cat "$T/ctl/rx")" = 0 ] && onmain x.txt'

echo "== S19 --wait by name answers while the worktree's HEAD is detached, as during a rebase"
setup; mkwt z
enqueue z
rz=$(waitfor z 60)
git -C "$T/ws/.wt/wt-z" checkout -q --detach
rz2=$(waitfor z 20)
check "S19 wait by name ignores a detached HEAD" '[ "$rz" = 0 ] && [ "$rz2" = 0 ] && grep -q "z landed" "$T/ctl/wait.z"'

echo "== S20 a green gate that pruned the known-red set: the land commits the pruned set and lands it"
setup; mkwt k
mkdir -p "$T/ws/.wt/wt-k/src/test"; printf '{"kept":{},"stale":{}}\n' >"$T/ws/.wt/wt-k/src/test/known-red.json"
git -C "$T/ws/.wt/wt-k" add -A; git -C "$T/ws/.wt/wt-k" commit -qm "add known"; setverdict k prune
enqueue k
rk=$(waitfor k 60)
check "S20 k landed with the pruned set" '[ "$rk" = 0 ] && onmain k.txt && [ "$(git -C "$R" show main:src/test/known-red.json)" = "{\"kept\":{}}" ]'
check "S20 the pruned set is its own commit on main" '[ "$(git -C "$R" log -1 --format=%s main)" = "test: drop known-red entries that are green" ] && [ "$(git -C "$R" diff --name-only main~1 main)" = src/test/known-red.json ]'
check "S20 the gate's pruned file is consumed" '[ ! -e "$T/ws/.wt/wt-k/out/gate/known-red.pruned.json" ]'

echo "== S21 a worktree builder that cannot check the caught-up tree is replaced before the gate"
setup; mkwt s
printf '#!/usr/bin/env bash\n# stale\nexit 1\n' >"$T/ws/.wt/wt-s/msc"; chmod +x "$T/ws/.wt/wt-s/msc"
printf '#!/usr/bin/env bash\n# main builder\nexit 0\n' >"$R/msc"; chmod +x "$R/msc"
enqueue s
rs=$(waitfor s 60)
check "S21 s landed" '[ "$rs" = 0 ] && onmain s.txt'
check "S21 the worktree builder is main's" 'grep -q "main builder" "$T/ws/.wt/wt-s/msc" && grep -q "picking a builder again" "$MSC_LAND_QUEUE/s.land.log"'

echo "== S22 a remote GREEN for the same patch on the current main lands without a local gate"
setup; mkwt rv red
remotegreen rv
enqueue rv
rr=$(waitfor rv 60)
check "S22 rv landed" '[ "$rr" = 0 ] && onmain rv.txt'
check "S22 no local gate ran" '! grep -q "^wt/rv " "$T/ctl/gates.log" 2>/dev/null'
check "S22 the land names the remote gate" 'grep -q "reusing the green remote gate of test-host" "$MSC_LAND_QUEUE/rv.land.log"'

echo "== S22d a remote GREEN lands even when no builder can check the tree, since a reused verdict runs none"
setup; mkwt rb red
printf '#!/usr/bin/env bash\n# stale\nexit 1\n' >"$T/ws/.wt/wt-rb/msc"; chmod +x "$T/ws/.wt/wt-rb/msc"
printf '#!/usr/bin/env bash\n# stale main builder\nexit 1\n' >"$R/msc"; chmod +x "$R/msc"
remotegreen rb
enqueue rb
rb=$(waitfor rb 60)
check "S22d rb landed on the remote verdict" '[ "$rb" = 0 ] && onmain rb.txt && grep -q "reusing the green remote gate of test-host" "$MSC_LAND_QUEUE/rb.land.log"'
check "S22d no builder was checked" '! grep -q "picking a builder again" "$MSC_LAND_QUEUE/rb.land.log"'

echo "== S22b a remote GREEN that needs macOS lands only beside a macOS check of the same patch"
setup; mkwt pv red
remotegreen pv; echo needs=macos >>"$MSC_REMOTE_VERDICTS/pv"
enqueue pv
rr=$(waitfor pv 60)
check "S22b without the macOS check the land is red and names it" '[ "$rr" = 1 ] && ! onmain pv.txt && grep -q "platform-check.sh pv macos" "$MSC_LAND_QUEUE/pv.red"'
check "S22b no local gate ran in its place" '! grep -q "^wt/pv " "$T/ctl/gates.log" 2>/dev/null'
printf 'patch_verbatim=0000\nresult=GREEN\n' >"$MSC_REMOTE_VERDICTS/pv.macos"
enqueue pv
rr=$(waitfor pv 60)
check "S22b a macOS check of another patch does not count" '[ "$rr" = 1 ] && ! onmain pv.txt'
sed -n 's/^patch_verbatim=/&/p; s/^result=.*/result=GREEN/p' "$MSC_REMOTE_VERDICTS/pv" >"$MSC_REMOTE_VERDICTS/pv.macos"
enqueue pv
rr=$(waitfor pv 60)
check "S22b with the macOS check of the same patch it lands" '[ "$rr" = 0 ] && onmain pv.txt'

echo "== S22c on the Mac, a remote GREEN whose macOS-only lines sit outside a .ms module gates on the Mac"
if [ "$(uname -s)" = Darwin ]; then
  setup; mkwt pc
  remotegreen pc; printf 'needs=macos\nmacos_files=runtime/io/engine.c\n' >>"$MSC_REMOTE_VERDICTS/pc"
  enqueue pc
  rr=$(waitfor pc 60)
  check "S22c the Mac gate ran and the land is green" '[ "$rr" = 0 ] && onmain pc.txt && grep -q "^wt/pc " "$T/ctl/gates.log"'
  check "S22c the land names why the Mac gate runs" 'grep -q "no targeted check reaches, so the Mac gate runs" "$MSC_LAND_QUEUE/pc.land.log"'
fi

echo "== S23 main moved after the remote gate by files the slice leaves alone: still no local gate"
setup; mkwt rm red
remotegreen rm
echo other >"$R/other.txt"; git -C "$R" add other.txt; git -C "$R" commit -qm "add other on main"
enqueue rm
rr=$(waitfor rm 60)
check "S23 rm landed beside other.txt" '[ "$rr" = 0 ] && onmain rm.txt && onmain other.txt'
check "S23 no local gate ran" '! grep -q "^wt/rm " "$T/ctl/gates.log" 2>/dev/null'

echo "== S24 main moved after the remote gate through a file the slice changes, the rebase is clean: still no local gate"
setup; printf '1\n2\n3\n4\n5\n' >"$R/shared.txt"; git -C "$R" add shared.txt; git -C "$R" commit -qm "add shared"
mkwt ro
sed -i.bak 's/^1$/one/' "$T/ws/.wt/wt-ro/shared.txt"; rm -f "$T/ws/.wt/wt-ro/shared.txt.bak"; git -C "$T/ws/.wt/wt-ro" commit -qam "edit shared top"
remotegreen ro
sed -i.bak 's/^3$/three/' "$R/shared.txt"; rm -f "$R/shared.txt.bak"; git -C "$R" commit -qam "edit shared next line on main"
enqueue ro
rr=$(waitfor ro 60)
check "S24 ro landed beside main's edit" '[ "$rr" = 0 ] && onmain ro.txt && [ "$(git -C "$R" show main:shared.txt | paste -sd, -)" = one,2,three,4,5 ]'
check "S24 no local gate ran" '! grep -q "^wt/ro " "$T/ctl/gates.log" 2>/dev/null'

echo "== S24b main edited the slice's own line after the remote gate: the rebase conflicts, nothing lands"
setup; printf '1\n2\n3\n4\n5\n' >"$R/shared.txt"; git -C "$R" add shared.txt; git -C "$R" commit -qm "add shared"
mkwt rc
sed -i.bak 's/^1$/one/' "$T/ws/.wt/wt-rc/shared.txt"; rm -f "$T/ws/.wt/wt-rc/shared.txt.bak"; git -C "$T/ws/.wt/wt-rc" commit -qam "edit shared top"
remotegreen rc
sed -i.bak 's/^1$/uno/' "$R/shared.txt"; rm -f "$R/shared.txt.bak"; git -C "$R" commit -qam "edit the same line on main"
enqueue rc
rr=$(waitfor rc 60)
check "S24b refused at the conflict, main keeps its own line" '[ "$rr" = 1 ] && grep -q conflicts "$T/ctl/enq.rc" && ! onmain rc.txt && [ "$(git -C "$R" show main:shared.txt | head -1)" = uno ]'
check "S24b no local gate ran" '! grep -q "^wt/rc " "$T/ctl/gates.log" 2>/dev/null'

echo "== S25 the slice gained a commit after the remote gate: the land gates"
setup; mkwt rp
remotegreen rp
echo more >"$T/ws/.wt/wt-rp/more.txt"; git -C "$T/ws/.wt/wt-rp" add more.txt; git -C "$T/ws/.wt/wt-rp" commit -qm "add more"
enqueue rp
rr=$(waitfor rp 60)
check "S25 rp landed after a local gate" '[ "$rr" = 0 ] && onmain more.txt && grep -q "^wt/rp " "$T/ctl/gates.log"'

for variant in same other shared changed whitespace conflict dirty; do
  echo "== S26 local GREEN survives a refused land ($variant)"
  setup
  printf '1\n2\n3\n4\n5\n' >"$R/shared.txt"; git -C "$R" add shared.txt; git -C "$R" commit -qm "add shared"
  mkwt lr hold
  printf 'one\n2\n3\n4\n5\n' >"$T/ws/.wt/wt-lr/shared.txt"; git -C "$T/ws/.wt/wt-lr" commit -qam "edit shared top"
  enqueue lr
  for i in $(seq 1 40); do [ -e "$LQ_TEST/holding.lr" ] && break; sleep 0.25; done
  printf 'held\n' >"$R/lr.txt"
  touch "$LQ_TEST/release"
  rr=$(waitfor lr 60)
  check "S26 $variant GREEN recorded before main checkout refused land" '[ "$rr" = 1 ] && ! onmain lr.txt && grep -q "the green gate is recorded" "$MSC_LAND_QUEUE/lr.land.log" && [ -s "$(git -C "$T/ws/.wt/wt-lr" rev-parse --absolute-git-dir)/wt-land-verdict" ]'
  rm -f "$R/lr.txt"
  case "$variant" in
    other) printf 'other\n' >"$R/other.txt"; git -C "$R" add other.txt; git -C "$R" commit -qm "add other on main" ;;
    shared) printf '1\n2\nthree\n4\n5\n' >"$R/shared.txt"; git -C "$R" commit -qam "edit shared next line on main" ;;
    changed) printf 'more\n' >>"$T/ws/.wt/wt-lr/lr.txt"; git -C "$T/ws/.wt/wt-lr" commit -qam "change patch" ;;
    whitespace) printf 'l r\n' >"$T/ws/.wt/wt-lr/lr.txt"; git -C "$T/ws/.wt/wt-lr" commit -qam "change patch whitespace" ;;
    conflict) printf 'uno\n2\n3\n4\n5\n' >"$R/shared.txt"; git -C "$R" commit -qam "edit the same line on main" ;;
    dirty) printf 'dirty\n' >>"$T/ws/.wt/wt-lr/lr.txt" ;;
  esac
  enqueue lr; enq=$?
  case "$variant" in
    conflict|dirty)
      check "S26 $variant refused without another gate" '[ "$enq" = 1 ] && ! onmain lr.txt && grep -Eq "conflicts|uncommitted" "$T/ctl/enq.lr" && [ "$(grep -c "^wt/lr " "$T/ctl/gates.log")" = 1 ]' ;;
    *)
      rr=$(waitfor lr 60)
      check "S26 $variant landed" '[ "$rr" = 0 ] && onmain lr.txt'
      case "$variant" in
        changed|whitespace) check "S26 $variant invalidates the old GREEN" '[ "$(grep -c "^wt/lr " "$T/ctl/gates.log")" = 2 ]' ;;
        *) check "S26 $variant reuses the old GREEN" '[ "$(grep -c "^wt/lr " "$T/ctl/gates.log")" = 1 ]' ;;
      esac ;;
  esac
done

echo "== S27 manual re-enqueue preserves history without replaying old BUSY"
setup; mkwt history busyred
enqueue history
rr=$(waitfor history)
check "S27 initial BUSY then RED" '[ "$rr" = 1 ] && [ "$(cat "$T/ctl/count.history")" = 2 ]'
enqueue history
rr=$(waitfor history)
check "S27 old BUSY cannot retry the new RED" '[ "$rr" = 1 ] && [ "$(cat "$T/ctl/count.history")" = 3 ]'
check "S27 prior BUSY evidence survives" 'grep -q "^gate: BUSY " "$MSC_LAND_QUEUE/history.land.log"'
check "S27 both RED attempts survive" '[ "$(grep -c "^gate: RED" "$MSC_LAND_QUEUE/history.land.log")" = 2 ]'
setverdict history green
enqueue history
rr=$(waitfor history)
check "S27 fixed slice lands" '[ "$rr" = 0 ] && onmain history.txt'
check "S27 GREEN preserves all four attempts" '[ "$(grep -c "^===== " "$MSC_LAND_QUEUE/history.land.log")" = 4 ]'
check "S27 result state is current, not historical" '[ -e "$MSC_LAND_QUEUE/history.done" ] && [ ! -e "$MSC_LAND_QUEUE/history.red" ] && [ "$(cat "$T/ctl/count.history")" = 4 ]'

for variant in legacy empty verbatim-only space tab space-red; do
  echo "== S28 remote verdict keeps significant whitespace ($variant)"
  setup; verdict=green; [ "$variant" != space-red ] || verdict=red
  mkwt rv "$verdict"
  printf 'console.log("ab")\n' >"$T/ws/.wt/wt-rv/value.ms"
  git -C "$T/ws/.wt/wt-rv" add value.ms; git -C "$T/ws/.wt/wt-rv" commit -qm "add literal"
  remotegreen rv
  case "$variant" in
    legacy|verbatim-only)
      field=patch_verbatim; [ "$variant" != verbatim-only ] || field=patch
      grep -v "^$field=" "$MSC_REMOTE_VERDICTS/rv" >"$MSC_REMOTE_VERDICTS/rv.tmp"
      mv "$MSC_REMOTE_VERDICTS/rv.tmp" "$MSC_REMOTE_VERDICTS/rv" ;;
    empty)
      sed -i.bak 's/^patch_verbatim=.*/patch_verbatim=/' "$MSC_REMOTE_VERDICTS/rv"
      rm -f "$MSC_REMOTE_VERDICTS/rv.bak" ;;
    space|tab|space-red)
      whitespace=' '; [ "$variant" != tab ] || whitespace=$'\t'
      printf 'console.log("a%sb")\n' "$whitespace" >"$T/ws/.wt/wt-rv/value.ms"
      git -C "$T/ws/.wt/wt-rv" commit -qam "change literal whitespace" ;;
  esac
  enqueue rv
  rr=$(waitfor rv 60)
  if [ "$variant" = space-red ]; then
    check "S28 changed whitespace cannot bypass a RED gate" '[ "$rr" = 1 ] && ! onmain value.ms'
  else
    check "S28 $variant landed" '[ "$rr" = 0 ] && onmain value.ms'
  fi
  if [ "$variant" = verbatim-only ]; then
    check "S28 verbatim alone is sufficient" '! grep -q "^wt/rv " "$T/ctl/gates.log" 2>/dev/null'
  else
    check "S28 $variant cannot reuse the remote GREEN" '[ "$(grep -c "^wt/rv " "$T/ctl/gates.log" 2>/dev/null)" = 1 ]'
  fi
done

echo "== S29 a land that exits 0 without landing (its tree was killed) is red, not done"
setup; mkwt k
cat >"$T/fakebin/killedLand.sh" <<EOF
#!/usr/bin/env bash
case "\$1 \${2:-}" in land*/wt-k) echo "gate: select 0m01s"; exit 0 ;; esac
exec bash "$WT" "\$@"
EOF
MSC_WT_TOOL=$T/fakebin/killedLand.sh enqueue k
rk=$(waitfor k)
check "S29 wait rc 1" '[ "$rk" = 1 ]'
check "S29 no .done and k not on main" '[ ! -e "$MSC_LAND_QUEUE/k.done" ] && ! onmain k.txt'
check "S29 .red says it stopped before landing" 'grep -q "no landed line" "$MSC_LAND_QUEUE/k.red"'
check "S29 a real land's .done holds its landed line" 'mkwt g && enqueue g && [ "$(waitfor g)" = 0 ] && grep -q "^landed " "$MSC_LAND_QUEUE/g.done"'

echo "== S30 the worktree that started the runner is retired while it runs: later lands still land"
setup; mkwt x red; mkwt h hold; mkwt z hold
echo edited >"$T/ws/.wt/wt-z/base.txt"; git -C "$T/ws/.wt/wt-z" commit -qam "z edits a file main holds"
enqueue x; enqueue h; enqueue z
for i in $(seq 1 80); do [ -e "$LQ_TEST/holding.h" ] && break; sleep 0.25; done
git -C "$R" worktree remove --force "$T/ws/.wt/wt-x"
touch "$LQ_TEST/release"
rh=$(waitfor h); rz=$(waitfor z)
check "S30 the starting worktree is gone" '[ ! -d "$T/ws/.wt/wt-x" ]'
check "S30 both lands after the retirement landed" '[ "$rh" = 0 ] && [ "$rz" = 0 ] && onmain h.txt && [ "$(git -C "$R" show main:base.txt)" = edited ]'

echo "== S31 rm retires a clean worktree whose branch main already holds"
setup; mkwt done
git -C "$R" merge -q --ff-only wt/done
rmout=$(cd "$R" && sbwt rm done 2>&1); rrm=$?
check "S31 rm of a clean landed worktree exits 0 and removes it" '[ "$rrm" = 0 ] && [ ! -d "$T/ws/.wt/wt-done" ] || { printf "%s\n" "$rmout" | tail -3; false; }'

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
