#!/usr/bin/env bash
set -uo pipefail

MSC=${MSC:-$([ -x ./msc ] && echo ./msc || echo msc)}
HARNESS=${HARNESS:-msc}
command -v emcc >/dev/null || command -v emcc.bat >/dev/null || { echo "check.sh: neither emcc nor emcc.bat is on PATH; put emsdk's upstream/emscripten on PATH first" >&2; exit 2; }

UNITS=(
	src/compiler/wasmBoundary/jsSideTest.ms
	src/compiler/wasmBoundary/manifestTest.ms
	src/compiler/wasmBoundary/wasmSideTest.ms
	src/compiler/wasmBoundary/wireKindsTest.ms
	src/compiler/wasmBoundary/placementBuild.ms
	src/compiler/wasmBoundary/jsCalls.ms
	src/test/js/wasmPlacement.ms
	src/test/js/wasmRefusals.ms
	src/test/wasmmix/spec.ms
)

OUT=out/wasmmix
mkdir -p "$OUT"
if [ -n "${WASMMIX_ONLY:-}" ]; then
	programs=$(tr ',' '\n' <<< "$WASMMIX_ONLY" | grep -c .)
else
	programs=$(find src/test/wasmmix/programs -mindepth 1 -maxdepth 1 -type d | wc -l)
fi
SHARDS=${WASMMIX_SHARDS:-8}
read -ra MODES <<< "${WASMMIX_MODES:-${WASMMIX_MODE:-dev}}"
[ ${#MODES[@]} -ge 1 ] || { echo "wasmmix setup: WASMMIX_MODES names no mode"; exit 2; }
for mode in "${MODES[@]}"; do
	case "$mode" in dev | release | danger) ;; *) echo "wasmmix setup: WASMMIX_MODES names '$mode'; a mode is dev, release or danger"; exit 2 ;; esac
done
[ "${WASMMIX_BROWSER:-}" != safari ] || SHARDS=1
[ "$SHARDS" -le "$programs" ] || SHARDS=$programs
[ "$SHARDS" -ge 1 ] || { echo "wasmmix setup: no program selected"; exit 2; }

runner=$OUT/runner
"$HARNESS" build src/test/wasmmix/run.ms --output="$runner" >"$OUT/runner.log" 2>&1 \
	|| { tail -20 "$OUT/runner.log"; echo "wasmmix setup: the runner did not build"; exit 2; }
[ -f "$runner.exe" ] && runner=$runner.exe

units() {
	local unit out rc red=0
	for unit in "${UNITS[@]}"; do
		out=$("$MSC" test "$unit" --tests-in-dir 2>&1)
		rc=$?
		echo "unit $unit: $(grep -E 'Tests ' <<< "$out" | tail -1 | sed 's/^ *//')"
		[ $rc -eq 0 ] || { red=1; grep -E '×|FAIL|^error' <<< "$out" | head -10; }
	done
	return $red
}

shards() {
	local mode=$1 i pids=()
	for ((i = 0; i < SHARDS; i++)); do
		(MSC="$MSC" WASMMIX_MODE="${mode#dev}" WASMMIX_SHARD="$i/$SHARDS" "$runner" >"$OUT/$mode.shard.$i.log" 2>&1
			echo $? >"$OUT/$mode.shard.$i.rc") &
		pids+=($!)
	done
	wait "${pids[@]}"
}

(units >"$OUT/units.log" 2>&1; echo $? >"$OUT/units.rc") &
units_pid=$!
# one mode after another, because msc run --release and --danger of one program share out/release/_run_<entry>_js
for mode in "${MODES[@]}"; do shards "$mode"; done
wait "$units_pid"

red=0
cat "$OUT/units.log"
[ "$(cat "$OUT/units.rc")" = 0 ] || red=1
pass=0 total=0 skipped=0
for mode in "${MODES[@]}"; do
	mpass=0 mtotal=0 mskipped=0
	for ((i = 0; i < SHARDS; i++)); do
		log=$OUT/$mode.shard.$i.log
		[ $i -eq 0 ] && grep -m1 '^wasmmix: compiler ' "$log"
		grep -vE '^wasmmix: (compiler |[0-9]+/[0-9]+ pass)' "$log"
		result=$(sed -nE 's/^wasmmix: ([0-9]+)\/([0-9]+) pass( \(([0-9]+) skipped by @modes\))?$/\1 \2 \4/p' "$log")
		if [ -z "$result" ]; then
			echo "wasmmix setup: $mode shard $i/$SHARDS exit $(cat "$OUT/$mode.shard.$i.rc") with no result"
			red=1
			continue
		fi
		read -r p t s <<< "$result"
		mpass=$((mpass + p)) mtotal=$((mtotal + t)) mskipped=$((mskipped + ${s:-0}))
		[ "$(cat "$OUT/$mode.shard.$i.rc")" = 0 ] || red=1
	done
	[ ${#MODES[@]} -eq 1 ] || echo "wasmmix $mode: $mpass/$mtotal pass$([ $mskipped -eq 0 ] || echo " ($mskipped skipped by @modes)")"
	pass=$((pass + mpass)) total=$((total + mtotal)) skipped=$((skipped + mskipped))
done
[ $skipped -gt 0 ] && skips=" ($skipped skipped by @modes)" || skips=""
echo "wasmmix: $pass/$total pass$skips"

[ $red -eq 0 ] && echo "js-wasm check: GREEN" || echo "js-wasm check: RED"
exit $red
