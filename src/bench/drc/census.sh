#!/usr/bin/env bash
# src/bench/drc/census.sh   (from anywhere in recompiler; WS=<workspace root> overrides ~/metascript)
# Counts the lifetime code an author writes in tracked .ms, per form and repo, then three sample lines per form.
# A match is a candidate, not a verdict: the samples let a reader judge lifetime code from a word that merely matches.
set -euo pipefail

WS=${WS:-$HOME/metascript}
ROOT=$(git rev-parse --show-toplevel)
APPS="void neon ion pulse yoga alloium terminator photon sqlite dashboard"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

FORMS=(
	'Owned<|\bOwned<'
	'Unowned<|\bUnowned<'
	'move x|\bmove [A-Za-z_(]'
	'sink param|\bsink [A-Za-z_]+[?]?[[:space:]]*:'
	'collectCycles(|\bcollectCycles\('
	'onDestroy/onMove/onCopy|\b(onDestroy|onMove|onCopy)[[:space:]]*\('
	'Ptr<|\bPtr<'
	'free(/destroy(|\b(free|destroy)\('
	'@acyclic|@acyclic'
)

: > "$TMP/files.tsv"
scope() { # <label> <git root> <pathspec...>
	local label=$1 root=$2; shift 2
	git -C "$root" ls-files -z -- "$@" | tr '\0' '\n' | grep '\.ms$' | awk -v r="$label" -v root="$root" '{ print r "\t" root "/" $0 "\t" $0 }' >> "$TMP/files.tsv" || true
	echo "$label $(git -C "$root" rev-parse --short=12 HEAD)$(git -C "$root" status --porcelain -- "$@" | grep -q . && echo ' (dirty)')"
}

echo "census $(date +%F) · tracked .ms · comment-only lines skipped"
for app in $APPS; do
	[ -e "$WS/$app/.git" ] && scope "$app" "$WS/$app" . || echo "$app absent"
done
scope "recompiler/src" "$ROOT" 'src/*.ms' ':!src/test' ':!src/bench'
scope "recompiler/std" "$ROOT" 'std/*.ms'
echo "files $(wc -l < "$TMP/files.tsv" | tr -d ' ')"
echo

i=0
for form in "${FORMS[@]}"; do
	i=$((i + 1)); pat=${form#*|}
	cut -f2 "$TMP/files.tsv" | tr '\n' '\0' | { xargs -0 grep -HnE "$pat" 2>/dev/null || true; } |
		{ grep -vE '^[^:]+:[0-9]+:[[:space:]]*(//|\*|/\*)' || true; } |
		awk -F'\t' 'NR == FNR { label[$2] = $1; rel[$2] = $3; next }
			{ p = index($0, ":"); abs = substr($0, 1, p - 1); rest = substr($0, p + 1); q = index(rest, ":")
			  line = substr(rest, 1, q - 1); text = substr(rest, q + 1); sub(/^[[:space:]]+/, "", text)
			  print label[abs] "\t" rel[abs] ":" line "\t" substr(text, 1, 100) }' "$TMP/files.tsv" - > "$TMP/m$i.tsv"
done

labels=$(cut -f1 "$TMP/files.tsv" | awk '!s[$0]++' | tr '\n' ' ')
printf '%-26s' form; for l in $labels; do printf ' %9s' "${l#recompiler/}"; done; printf ' %9s\n' total
i=0
for form in "${FORMS[@]}"; do
	i=$((i + 1))
	printf '%-26s' "${form%%|*}"
	for l in $labels; do printf ' %9s' "$(awk -F'\t' -v l="$l" '$1 == l' "$TMP/m$i.tsv" | wc -l | tr -d ' ')"; done
	printf ' %9s\n' "$(wc -l < "$TMP/m$i.tsv" | tr -d ' ')"
done
printf '%-26s' ".ms files"; for l in $labels; do printf ' %9s' "$(awk -F'\t' -v l="$l" '$1 == l' "$TMP/files.tsv" | wc -l | tr -d ' ')"; done; echo

echo
i=0
for form in "${FORMS[@]}"; do
	i=$((i + 1)); n=$(wc -l < "$TMP/m$i.tsv" | tr -d ' ')
	[ "$n" -gt 0 ] || continue
	echo "samples ${form%%|*} ($n)"
	for at in 1 $(((n + 1) / 2)) "$n"; do sed -n "${at}p" "$TMP/m$i.tsv" | awk -F'\t' '{ printf "  [%s] %s: %s\n", $1, $2, $3 }'; done | awk '!s[$0]++'
done
