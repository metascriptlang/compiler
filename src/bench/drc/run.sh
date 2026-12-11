#!/usr/bin/env bash
# src/bench/drc/run.sh [runs]   (from the repo root; SMOKE=smoke for a size check, MSC and NIM name the compilers)
# One process per arm and variant: wall, max RSS and instructions retired per run, then the runtime's own counts once.
set -euo pipefail

RUNS=${1:-${RUNS:-7}}
SMOKE=${SMOKE:-}
HERE=src/bench/drc
OUT=out/bench/drc
MSC=${MSC:-$([ -x ./msc ] && echo ./msc || echo msc)}
NIM=${NIM:-nim}
mkdir -p "$OUT"

ms_arms() { awk 'NF { print $1 }' "$HERE/arms"; }
has_arc() { awk -v a="$1" '$1 == a && $2 == "arc" { f = 1 } END { exit !f }' "$HERE/arms"; }

"$MSC" build "$HERE/bench.ms" --danger --output="$OUT/ms" >/dev/null
"$MSC" build "$HERE/bench.ms" --danger --passC=-DMS_DRC_STAT --output="$OUT/ms_stat" >/dev/null
nim_build() { "$NIM" c -d:danger --hints:off --nimcache:"$OUT/nimcache_$1" -o:"$PWD/$OUT/$1" "${@:2}" "$HERE/bench.nim" >/dev/null; }
nim_build nim_orc --mm:orc
nim_build nim_arc --mm:arc
nim_build nim_stat --mm:orc -d:nimAllocStats

cpu=$( (sysctl -n machdep.cpu.brand_string 2>/dev/null || grep -m1 'model name' /proc/cpuinfo | cut -d: -f2) | sed 's/^ *//')
echo "host $(hostname -s) · $cpu · $(uname -sm)"
echo "commit ${MSBENCH_COMMIT:-$(git rev-parse --short HEAD 2>/dev/null || echo unknown)} · msc $("$MSC" --version 2>/dev/null | head -1 | sed 's/\x1b\[[0-9;]*m//g')"
echo "installed $(grep '^binary' ~/.metascript/BUILD 2>/dev/null || echo 'no ~/.metascript/BUILD')"
echo "nim $("$NIM" --version | head -1) · cc $(${CC:-cc} --version | head -1)"
echo "flags ms: build --danger · nim-orc: -d:danger --mm:orc · nim-arc: -d:danger --mm:arc (acyclic arms only) · runs $RUNS ${SMOKE:+($SMOKE size)}"
echo "load before $(uptime | sed 's/.*load averages*: //')"

timed() { # <binary> <arm> [smoke]  ->  "wall rssKB instructions checksum"
	local t="$OUT/time.txt"
	if [ "$(uname)" = Darwin ]; then
		/usr/bin/time -l -o "$t" "$@" >"$OUT/stdout.txt" 2>/dev/null
		awk -v sum="$(tail -1 "$OUT/stdout.txt" | cut -d' ' -f2)" '/ real /{w=$1} /maximum resident/{r=int($1/1024)} /instructions retired/{i=$1} END{print w, r, i, sum}' "$t"
	else
		/usr/bin/time -f "%e %M" -o "$t" "$@" >"$OUT/stdout.txt" 2>/dev/null
		awk -v sum="$(tail -1 "$OUT/stdout.txt" | cut -d' ' -f2)" '{print $1, $2, "-", sum}' "$t"
	fi
}

: > "$OUT/runs.tsv"
for arm in $(ms_arms); do
	variants="ms nim_orc"
	has_arc "$arm" && variants="$variants nim_arc"
	for v in $variants; do
		for ((r = 1; r <= RUNS; r++)); do
			printf '%s\t%s\t%s\n' "$arm" "$v" "$(timed "$OUT/$v" "$arm" $SMOKE)" >> "$OUT/runs.tsv"
		done
	done
done
echo "load after $(uptime | sed 's/.*load averages*: //')"

awk -F'\t' '
	function med(list,   n, v, i, j, t) {
		n = split(list, v, " ")
		for (i = 2; i <= n; i++) for (j = i; j > 1 && v[j - 1] + 0 > v[j] + 0; j--) { t = v[j]; v[j] = v[j - 1]; v[j - 1] = t }
		lo = v[1]; hi = v[n]
		return n % 2 ? v[(n + 1) / 2] : (v[n / 2] + v[n / 2 + 1]) / 2
	}
	{ split($3, f, " "); key = $1 SUBSEP $2
	  if (!(key in seen)) { seen[key] = 1; order[++rows] = key; arm[key] = $1; var[key] = $2 }
	  w[key] = w[key] " " f[1]; rss[key] = rss[key] " " f[2]; ins[key] = ins[key] " " f[3]; sums[key] = sums[key] " " f[4]
	  if (!($1 in ref)) ref[$1] = f[4]
	  if (f[4] != ref[$1]) bad[$1] = 1 }
	END {
		printf "%-14s %-8s %9s %9s %9s %8s %10s  %s\n", "arm", "variant", "wall_s", "min", "max", "rss_mb", "Ginstr", "checksum"
		for (r = 1; r <= rows; r++) {
			k = order[r]
			m = med(w[k]); mn = lo; mx = hi
			rs = med(rss[k]) / 1024
			ig = ins[k] ~ /-/ ? "-" : sprintf("%.2f", med(ins[k]) / 1e9)
			split(sums[k], s, " ")
			printf "%-14s %-8s %9.3f %9.3f %9.3f %8.1f %10s  %s%s\n", arm[k], var[k], m, mn, mx, rs, ig, s[1], bad[arm[k]] ? "  CHECKSUM MISMATCH" : ""
		}
	}' "$OUT/runs.tsv"

echo
echo "counts (one run; ms: -DMS_DRC_STAT runtime flows, nim: -d:nimAllocStats allocator calls; not the same unit)"
printf '%-14s %-5s %10s %10s %10s %10s %9s %10s %9s\n' arm side alloc free rc.inc rc.dec collect traced register
for arm in $(ms_arms); do
	rm -f "$OUT/stat.tsv"
	MS_DRC_STAT="$PWD/$OUT/stat.tsv" "$OUT/ms_stat" "$arm" $SMOKE >/dev/null
	awk -F'\t' -v arm="$arm" '$1 == "drc" { c[$2 "." $3] = $4 }
		END { printf "%-14s %-5s %10s %10s %10s %10s %9s %10s %9s\n", arm, "ms", c["alloc.count"], c["free.count"], c["rc.inc.count"], c["rc.dec.count"], c["collect.count"], c["collect.traced.count"], c["cycle.register.count"] }' "$OUT/stat.tsv"
	"$OUT/nim_stat" "$arm" $SMOKE 2>&1 >/dev/null |
		awk -F'\t' -v arm="$arm" '$1 == "nimAlloc" { printf "%-14s %-5s %10s %10s %10s %10s %9s %10s %9s\n", arm, "nim", $3, $5, "-", "-", "-", "-", "-" }'
done
