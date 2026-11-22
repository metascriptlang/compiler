#!/usr/bin/env bash
# The Raiser bench table with the Raiser running as wasm under node, from the worktree root:
#   ~/metascript/.gate-host/run-remote.sh --mac --cores 8 --job "<session>: wasm bench" -- src/bench/raiser/wasm/run.sh [rounds]
# Needs a host with emsdk (~/projects/emsdk: emcc and node); of the gate hosts that is the Macs and rtx, not oci-u.
# Arms: raiser-wasm = this tree's compiler built `--os=emcc --danger`, run as `run --target=raiser`; c-wasm = the same programs
# built to wasm by emcc `--danger`; raiser-native = the candidate msc built natively, `run --target=raiser` (NATIVE=0 skips it).
# The row `user C sqrt call 1k` has no raiser-wasm value: the Raiser builds a native bridge by spawning a C compiler, and a
# wasm process cannot spawn ("process spawning is not supported on this target"), so that row is cut from its copy of bench.ms.
# Env: MSC (builder, default ./msc or msc), NODE_FLAGS, SKIP_BUILD=1 reuses out/bench/raiser/wasm, NATIVE.
set -euo pipefail

ROUNDS=${1:-3}
ROOT=$(cd "$(dirname "$0")/../../../.." && pwd)
cd "$ROOT"
OUT=$ROOT/out/bench/raiser/wasm
HERE=$ROOT/src/bench/raiser
MSC=${MSC:-$([ -x ./msc ] && echo "$ROOT/msc" || command -v msc)}
NATIVE=${NATIVE:-1}
NODE_FLAGS=${NODE_FLAGS---experimental-wasm-jspi}
CC_FLAGS=()
[ "$(uname)" = Darwin ] && CC_FLAGS=(--cc=clang)
command -v emcc >/dev/null || . "$HOME/projects/emsdk/emsdk_env.sh" >/dev/null 2>&1
command -v emcc >/dev/null || { echo "run.sh: no emcc (emsdk_env.sh not found under ~/projects/emsdk)" >&2; exit 2; }
mkdir -p "$OUT"

LINK="-sSTACK_SIZE=8MB -sMODULARIZE=1 -sEXPORT_NAME=createMsc -sINVOKE_RUN=0 -sEXPORTED_RUNTIME_METHODS=FS,callMain -sNODERAWFS=1 -sENVIRONMENT=node -sMAXIMUM_MEMORY=4GB"
if [ -z "${SKIP_BUILD:-}" ]; then
	"$MSC" build src/index.ms --os=emcc --danger --passL="$LINK" --output="$OUT/msc.js" --no-color >"$OUT/build-wasm.log" 2>&1 &
	wasmPid=$!
	if [ "$NATIVE" = 1 ]; then
		"$MSC" build src/index.ms --danger ${CC_FLAGS[@]+"${CC_FLAGS[@]}"} --output="$OUT/msc-native" --no-color >"$OUT/build-native.log" 2>&1 &
		nativePid=$!
	fi
	wait $wasmPid || { tail -20 "$OUT/build-wasm.log" >&2; exit 1; }
	[ -z "${nativePid:-}" ] || wait $nativePid || { tail -20 "$OUT/build-native.log" >&2; exit 1; }
fi

# The wasm compiler finds std/ in the working directory (NODERAWFS, no preload), so it always runs from the tree root.
wmsc() { node $NODE_FLAGS "$HERE/wasm/mscNode.mjs" "$OUT/msc.js" "$@"; }
cwasm() { node $NODE_FLAGS "$OUT/$1.js"; }

# bench.ms without the native-bridge row, beside the harness by relative path.
sed -e '/^import { benchNativeSqrt }/d' -e '/^bench("user C sqrt call 1k"/,/^});/d' -e 's#"\.\./harness"#"../../../../src/bench/harness"#' "$HERE/bench.ms" > "$OUT/benchNoBridge.ms"
"$MSC" build "$HERE/bench.ms" --os=emcc --danger --output="$OUT/bench-c.js" --no-color >"$OUT/build-bench-c.log" 2>&1 || { tail -20 "$OUT/build-bench-c.log" >&2; exit 1; }
for app in rowsEl haro; do
	( cd "$HERE/apps" && "$MSC" build "$app.ms" --os=emcc --danger --output="$OUT/$app-c.js" --no-color ) >"$OUT/build-$app-c.log" 2>&1 || { tail -20 "$OUT/build-$app-c.log" >&2; exit 1; }
done

cpu=$( (sysctl -n machdep.cpu.brand_string 2>/dev/null || grep -m1 'model name' /proc/cpuinfo | cut -d: -f2) | sed 's/^ *//')
echo "host $(hostname -s) · $cpu · $(uname -sm)"
echo "commit $(git rev-parse --short HEAD) · node $(node --version) $NODE_FLAGS · emcc $(emcc --version | head -1 | sed 's/.*) \([0-9.]*\) (.*/\1/') · builder $("$MSC" --version | head -1 | sed 's/\x1b\[[0-9;]*m//g')"
echo "load before $(uptime | sed 's/.*load averages*: //')"

nativeRun() { "$OUT/msc-native" "$@"; }
[ "$NATIVE" = 1 ] || nativeRun() { :; }
: > "$OUT/runs.tsv"
for ((r = 1; r <= ROUNDS; r++)); do
	for arm in raiser-wasm c-wasm raiser-native; do
		case $arm in
			raiser-wasm) out=$(wmsc run --target=raiser "$OUT/benchNoBridge.ms") ;;
			c-wasm) out=$(cwasm bench-c) ;;
			raiser-native) [ "$NATIVE" = 1 ] || continue; out=$(nativeRun run --target=raiser "$HERE/bench.ms") ;;
		esac
		echo "$out" | awk -v arm="$arm" '{ name = substr($0, 1, 28); sub(/ +$/, "", name); split(substr($0, 29), f, " "); print arm "\t" name "\t" f[1] "\t" f[2] }' >> "$OUT/runs.tsv"
	done
done
echo "load after micro $(uptime | sed 's/.*load averages*: //')"

median() { sort -n | awk '{ v[NR] = $1 } END { print (NR % 2) ? v[(NR + 1) / 2] : (v[NR / 2] + v[NR / 2 + 1]) / 2 }'; }
field() { sed -n "s/.* $1=\([0-9]*\).*/\1/p"; }
: > "$OUT/apps.tsv"
for app in rowsEl haro; do
	rw=() cw=() rn=() failed=""
	for ((i = 0; i < ROUNDS; i++)); do
		c=$(cwasm "$app-c")
		cw+=("$(echo "$c" | field ms)")
		# A wasm Raiser that fails (rowsEl: "host refused 99907776 bytes of VM memory", wasm32 address space) leaves its cell "-".
		if [ -z "$failed" ]; then
			if a=$(wmsc run --target=raiser --danger "$HERE/apps/$app.ms" 2>"$OUT/$app-raiser-wasm.err"); then
				[ "$(echo "$a" | field check)" = "$(echo "$c" | field check)" ] || { echo "run.sh: $app checksums differ: raiser-wasm '$a', c-wasm '$c'" >&2; exit 1; }
				rw+=("$(echo "$a" | field ms)")
			else failed=1; sed 's/\x1b\[[0-9;]*m//g' "$OUT/$app-raiser-wasm.err" | tail -1 >&2; fi
		fi
		if [ "$NATIVE" = 1 ]; then rn+=("$(nativeRun run --target=raiser --danger "$HERE/apps/$app.ms" | field ms)"); fi
	done
	printf '%s\t%s\t%s\t%s\n' "$app" "$([ -z "$failed" ] && printf '%s\n' "${rw[@]}" | median || echo -)" "$(printf '%s\n' "${cw[@]}" | median)" \
		"$([ "$NATIVE" = 1 ] && printf '%s\n' "${rn[@]}" | median || echo -)" >> "$OUT/apps.tsv"
done
echo "load after $(uptime | sed 's/.*load averages*: //')"

# slow = how many times slower the wasm Raiser is: us/op rows divide, throughput rows (any other unit) invert.
awk -F'\t' -v rounds="$ROUNDS" '
	function median(list,   n, v, i, j, t) {
		n = split(list, v, " ")
		for (i = 2; i <= n; i++) for (j = i; j > 1 && v[j - 1] + 0 > v[j] + 0; j--) { t = v[j]; v[j] = v[j - 1]; v[j - 1] = t }
		return n % 2 ? v[(n + 1) / 2] : (v[n / 2] + v[n / 2 + 1]) / 2
	}
	function ratio(a, b, u) { return (a == "-" || b == "-" || a == 0 || b == 0) ? "-" : sprintf("%.1fx", u == "us/op" ? a / b : b / a) }
	!($2 in seen) { seen[$2] = 1; order[++rows] = $2; unit[$2] = $4 }
	{ values[$1, $2] = values[$1, $2] " " $3 }
	END {
		printf "%-28s %-6s %12s %12s %12s %9s %9s\n", "row (median of " rounds ")", "unit", "raiser-wasm", "c-wasm", "raiser-nat", "rw/rn", "rw/cw"
		for (r = 1; r <= rows; r++) {
			n = order[r]; u = unit[n]
			rw = ((("raiser-wasm", n) in values) ? median(values["raiser-wasm", n]) : "-")
			cw = ((("c-wasm", n) in values) ? median(values["c-wasm", n]) : "-")
			rn = ((("raiser-native", n) in values) ? median(values["raiser-native", n]) : "-")
			printf "%-28s %-6s %12s %12s %12s %9s %9s\n", n, u, rw, cw, rn, ratio(rw, rn, u), ratio(rw, cw, u)
		}
	}' "$OUT/runs.tsv"
echo
printf '%-8s %12s %12s %12s %9s %9s\n' "app (ms)" raiser-wasm c-wasm raiser-nat rw/rn rw/cw
awk -F'\t' '{ printf "%-8s %12s %12s %12s %9s %9s\n", $1, $2, $3, $4, ($4 == "-" || $2 == "-" ? "-" : sprintf("%.1fx", $2 / $4)), ($2 == "-" ? "-" : sprintf("%.1fx", $2 / $3)) }' "$OUT/apps.tsv"
