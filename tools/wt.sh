MAIN=$WT_MAIN
ROOT=${MSC_WT_ROOT:-$WT_CARD_ROOT}
BASE=$WT_BASE
wt_dir() { printf '%s/%s\n' "$ROOT" "$(printf 'wt/%s' "$1" | tr '/' '-')"; }

card_path() { printf '%s/%s.md\n' "$ROOT" "$(printf '%s' "$1" | tr '/' '-')"; }

card_name_of() {
  local br
  br=$(git -C "$1" symbolic-ref -q --short HEAD 2>/dev/null) || return 1
  case "$br" in
    wt/*) printf '%s\n' "${br#wt/}" ;;
    *) return 1 ;;
  esac
}

card_goal() {
  awk '/^## /{on=($0=="## Goal"); next} on && NF{print; exit}' "$1" 2>/dev/null
}

seed_card() {
  local c
  c=$(card_path "$1")
  [ -e "$c" ] && return 0
  printf '# %s\n\nRepo: `%s` · worktree `%s` · branch `wt/%s`\nLayer:\nKind:\nMechanism:\n\n## Goal\n\n## Done when\n\n## State\n' \
    "$1" "${MAIN/#$HOME/\~}" "$(wt_dir "$1" | sed "s#^$HOME#~#")" "$1" >"$c" || return 1
  say "card: $c"
}

card_is_foreign() {
  local repo
  repo=$(grep -m1 '^Repo:' "$1" 2>/dev/null) || return 1
  case "$repo" in
    *"$(basename "$MAIN")"*) return 1 ;;
    *) return 0 ;;
  esac
}

orphan_cards() {
  local c name
  for c in "$ROOT"/*.md; do
    [ -e "$c" ] || continue
    card_is_foreign "$c" && continue
    name=$(basename "$c" .md)
    git -C "$MAIN" show-ref --verify --quiet "refs/heads/wt/$name" || printf '%s\n' "$c"
  done
}

inbox_tally() {
  local dir=${MSC_INBOX:-$(dirname "$ROOT")/.inbox/compiler} n
  n=$(find "$dir" -maxdepth 1 -name '*.md' 2>/dev/null | wc -l | tr -d ' ')
  [ "$n" -gt 0 ] || return 0
  printf '%s card(s) in %s:' "$n" "$dir"
  grep -h -m1 '^State:' "$dir"/*.md 2>/dev/null \
    | awk -v n="$n" 'BEGIN {split("open claimed landed design", v); for (i in v) ok[v[i]] = 1}
                     {s = tolower($2); gsub(/[^a-z]/, "", s); if (!(s in ok)) s = "off-format"; t[s]++; k++}
                     END {for (i = 1; i <= 4; i++) if (t[v[i]]) printf " %d %s ·", t[v[i]], v[i]
                          if (t["off-format"]) printf " %d off-format ·", t["off-format"]
                          if (n > k) printf " %d without a State line ·", n - k}' \
    | sed 's/ ·$//'
  printf '\n'
  inbox_kinds "$dir" "$n"
  inbox_pins "$dir" "$n"
  inbox_synced "$dir"
}

# Cards whose landed fix the installed msc already carries: only their "Done when" and a pin stand between them and deletion.
inbox_synced() {
  local dir=$1 built f sha names
  built=$(awk '$1 == "binary" {print $2}' "$HOME/.metascript/BUILD" 2>/dev/null)
  [ -n "$built" ] || return 0
  names=$(for f in "$dir"/*.md; do
    sha=$(sed -n '1,/^State:/s/^State:[ \t]*landed \([0-9a-f]\{7,40\}\).*/\1/p' "$f")
    [ -n "$sha" ] && git -C "$MAIN" merge-base --is-ancestor "$sha" "$built" 2>/dev/null && basename "$f" .md
  done)
  [ -n "$names" ] || return 0
  printf 'synced: %d landed card(s) are in the installed msc (%s); run each "Done when", fill its pin, then delete it and answer its Parked at sites; oldest: %s\n' \
    "$(printf '%s\n' "$names" | wc -l | tr -d ' ')" "${built:0:10}" "$(printf '%s\n' "$names" | head -3 | paste -sd, - | sed 's/,/, /g')"
}

inbox_pins() {
  local dir=$1 n=$2 pinned unpinned f
  pinned=$(grep -l -E '^Pinned by:[ \t]*[^ \t]' "$dir"/*.md 2>/dev/null | wc -l | tr -d ' ')
  unpinned=$(grep -l -E '^State:[ \t]*landed' "$dir"/*.md 2>/dev/null | while IFS= read -r f; do
    grep -qE '^Pinned by:[ \t]*[^ \t]' "$f" || basename "$f"
  done)
  printf 'pins: %d of %d card(s) name one' "$pinned" "$n"
  [ -z "$unpinned" ] || printf ' · fixed but unpinned, do not delete: %s' \
    "$(printf '%s\n' "$unpinned" | paste -sd, - | sed 's/,/, /g')"
  printf '\n'
}

inbox_kinds() {
  local dir=$1 n=$2 kinds new
  kinds=$(grep -h -m1 '^Kind:' "$dir"/*.md 2>/dev/null \
    | awk -v n="$n" 'BEGIN {split("type-identity inference narrowing resolution transform-lowering codegen-emit DRC/lifetime runtime-ABI std-API perf", v)}
                     {sub(/^Kind:[ \t]*/, ""); gsub(/`/, ""); if (!NF) next; for (i = 1; i in v; i++) if (index($0, v[i]) == 1) break
                      t[(i in v) ? v[i] : "other"]++; k++}
                     END {if (!k) exit; for (i = 1; i in v; i++) if (t[v[i]]) printf " %d %s ·", t[v[i]], v[i]
                          if (t["other"]) printf " %d other ·", t["other"]; if (n > k) printf " %d unclassified ·", n - k}' \
    | sed 's/ ·$//')
  [ -n "$kinds" ] || return 0
  new=$(grep -lE '^Mechanism:.*NEW MECHANISM' "$dir"/*.md 2>/dev/null | wc -l | tr -d ' ')
  printf 'by kind:%s' "$kinds"
  [ "$new" -gt 0 ] && printf ' · %d NEW MECHANISM' "$new"
  printf '\n'
}

worktrees() { git -C "$MAIN" worktree list --porcelain | awk '/^worktree /{print substr($0,10)}' | tail -n +2; }

norm_dir() { if [ -d "$1" ]; then (cd "$1" && pwd -P); else printf '%s\n' "$1"; fi; }

is_worktree() {
  local w
  while IFS= read -r w; do
    [ "$(norm_dir "$w")" = "$1" ] && return 0
  done < <(worktrees)
  return 1
}

resolve_target() {
  local t=$1 d
  case "$t" in
    /* | ?:/* | ?:\\*) d=$t ;;
    *) d=$(wt_dir "$t") ;;
  esac
  d=$(norm_dir "$d")
  is_worktree "$d" || die "no worktree at $d"
  printf '%s\n' "$d"
}

cwd_table() {
  lsof -nP -d cwd -F pn 2>/dev/null | awk '/^p/{p=substr($0,2)} /^n/{print p "\t" substr($0,2)}'
}

ancestors() {
  local p=$$
  while [ -n "$p" ] && [ "$p" -gt 1 ]; do
    printf '%s\n' "$p"
    p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
  done
}

procs_in() {
  local dir=$1 table=$2 skip
  skip=$(ancestors | tr '\n' ' ')
  printf '%s\n' "$table" | awk -F'\t' -v d="$dir" -v skip=" $skip" 'index(skip, " " $1 " ")==0 && ($2==d || index($2, d "/")==1){print $1}' | sort -u
}

unlanded() {
  git -C "$1" rev-list --cherry-pick --right-only --no-merges "$BASE...HEAD" 2>/dev/null
}

kib_human() {
  awk -v k="$1" 'BEGIN{ split("K M G T",u," "); i=1; while (k>=1024 && i<4) { k/=1024; i++ } printf (k<10 && i>1) ? "%.1f%s" : "%.0f%s", k, u[i] }'
}

provision_vendor() {
  local w=$1 d e b
  for d in $(git -C "$w" ls-files -s -- vendor | awk '$1=="160000"{print $4}'); do
    [ -d "$MAIN/$d" ] || return 1
    rm -rf "${w:?}/$d" && mkdir -p "$w/$d" || return 1
    for e in "$MAIN/$d"/* "$MAIN/$d"/.[!.]*; do
      [ -e "$e" ] || continue
      b=$(basename "$e")
      [ "$b" = .git ] && continue
      ln -s "$e" "$w/$d/$b" || return 1
    done
  done
  [ -e "$w/vendor/mbedtls/tf-psa-crypto" ]
}

tree_key() {
  local t
  t=$({ git ls-tree "$1" src/ | grep -v "$(printf '\tsrc/test')\$"; git ls-tree "$1" std runtime; } 2>/dev/null)
  [ -z "$t" ] || printf '%s\n' "$t" | git hash-object --stdin
}

refresh_main_builder() {
  local w=$1 src="$1/msc" dest="$MAIN/msc" key wk tmp prev
  [ -e "$w/msc.exe" ] && src="$w/msc.exe"
  [ ! -e "$MAIN/msc.exe" ] || dest="$MAIN/msc.exe"
  tmp="$dest.new" prev="${dest%.exe}.prev"
  key=$(cat "$w/msc.key" 2>/dev/null)
  wk=$(cd "$w" && tree_key HEAD)
  if [ -z "$key" ] || [ "$key" != "$wk" ]; then say "land: main builder not refreshed, $w/msc is not the candidate for the landed tree"; return 0; fi
  if [ "$(cat "${dest%.exe}.key" 2>/dev/null)" = "$key" ]; then say "land: main builder already current"; return 0; fi
  if cp "$src" "$tmp" 2>/dev/null && { [ ! -e "$dest" ] || { rm -f "$prev"; mv "$dest" "$prev" 2>/dev/null; }; } \
    && mv "$tmp" "$dest" 2>/dev/null && printf '%s\n' "$key" >"${dest%.exe}.key"; then
    say "land: main builder refreshed from $w (previous kept as ${prev##*/})"
    if [ "$dest" != "$MAIN/msc" ] && [ -n "$(find "$MAIN" -maxdepth 1 -type f -name msc)" ]; then
      cp "$dest" "$MAIN/msc.new" && mv -f "$MAIN/msc.new" "$MAIN/msc" || say "land: $MAIN/msc NOT REFRESHED beside $dest; builders picked from it stay stale"
    fi
  else
    [ -e "$dest" ] || { [ ! -e "$prev" ] || mv "$prev" "$dest" 2>/dev/null; }
    rm -f "$tmp" 2>/dev/null
    say "land: MAIN BUILDER NOT REFRESHED: could not swap $dest; the land stands"
  fi
  return 0
}

pick_builder() {
  local w=$1 c wk
  wk=$(cd "$w" && tree_key HEAD)
  for c in ${MSC_BUILDER:-} "$MAIN/msc" "$(command -v msc 2>/dev/null)"; do
    [ -n "$c" ] && [ -x "$c" ] || continue
    rm -f "$w/msc" "$w/msc.exe" "$w/msc.key"
    cp "$c" "$w/msc" || return 1
    local t0=$SECONDS rc=0
    (cd "$w" && timeout -k 10 300 ./msc check src/index.ms >/dev/null 2>&1) || rc=$?
    if [ "$rc" -eq 0 ]; then
      [ -z "$wk" ] || [ "$(cat "${c%.exe}.key" 2>/dev/null)" != "$wk" ] || printf '%s\n' "$wk" >"$w/msc.key"
      say "builder: $c"
      return 0
    fi
    say "builder: $c cannot check src/index.ms at this rev (rc $rc after $((SECONDS - t0)) s; 124 is the 300 s limit), skipped"
  done
  rm -f "$w/msc" "$w/msc.exe"
  return 1
}

installed_matches() {
  node -e 'const fs = require("fs"), [l, h] = process.argv.slice(1).map((f) => JSON.parse(fs.readFileSync(f, "utf8")).packages);
const k = Object.keys(l).filter(Boolean);
process.exit(k.length === Object.keys(h).length && k.every((p) => h[p] && h[p].version === l[p].version && h[p].integrity === l[p].integrity) ? 0 : 1);' "$1" "$2" 2>/dev/null
}

provision_solana() {
  local dir=$1/tools/solana c src="" hand
  [ -f "$dir/package-lock.json" ] || return 0
  hand="(cd $dir && npm ci)"
  command -v node >/dev/null 2>&1 && command -v npm >/dev/null 2>&1 || { say "solana: node and npm are needed; install them, then run $hand"; return 1; }
  while IFS= read -r c; do
    [ "$c" != "$1" ] && installed_matches "$dir/package-lock.json" "$c/tools/solana/node_modules/.package-lock.json" && { src=$c/tools/solana/node_modules; break; }
  done < <(printf '%s\n' "$MAIN"; worktrees)
  if [ -n "$src" ]; then
    rm -rf "$dir/node_modules"
    if cp -Rc "$src" "$dir/node_modules" 2>/dev/null || { rm -rf "$dir/node_modules"; cp -R "$src" "$dir/node_modules"; }; then
      say "solana: node_modules cloned from $src"
      return 0
    fi
    say "solana: cloning $src failed, falling back to npm ci"
  fi
  (cd "$dir" && npm ci --prefer-offline --no-audit --no-fund >&2) && return 0
  say "solana: npm ci failed in $dir; run $hand"
  return 1
}

cmd_new() {
  local name=${1:-} rev=${2:-$BASE} w branch dirty
  [ -n "$name" ] || die "new: missing <name>"
  branch="wt/$name"
  git check-ref-format --branch "$branch" >/dev/null 2>&1 || die "new: '$name' is not a valid branch name"
  w=$(wt_dir "$name")
  if [ -e "$w" ]; then
    is_worktree "$(cd "$w" && pwd -P)" || die "new: $w exists and is not a worktree of $MAIN"
    say "reusing $w"
    seed_card "$name" || die "step card: cannot write $(card_path "$name")"
    printf '%s\n' "$w"
    return 0
  fi
  mkdir -p "$ROOT" || die "new: cannot create $ROOT"
  if git -C "$MAIN" show-ref --verify --quiet "refs/heads/$branch"; then
    git -C "$MAIN" worktree add "$w" "$branch" >&2 || die "step worktree: git worktree add $w $branch failed"
  else
    git -C "$MAIN" worktree add -b "$branch" "$w" "$rev" >&2 || die "step worktree: git worktree add -b $branch $w $rev failed"
  fi
  provision_vendor "$w" || die "step vendor: vendor/mbedtls/tf-psa-crypto missing in $w"
  if [ -d "$MAIN/paper" ]; then
    ln -s "$MAIN/paper" "$w/paper" || die "step paper: cannot link $w/paper"
  fi
  pick_builder "$w" || die "step builder: no candidate can check src/index.ms (set MSC_BUILDER)"
  dirty=$(git -C "$w" status --porcelain)
  [ -z "$dirty" ] || die "step status: fresh worktree is not clean:
$dirty"
  provision_solana "$w" || die "step solana: tools/solana/node_modules missing in $w"
  seed_card "$name" || die "step card: cannot write $(card_path "$name")"
  printf '%s\n' "$w"
}

cmd_card() {
  local target=${1:-} w name c
  if [ -n "$target" ] && [ ! -d "$target" ] && [ -e "$(card_path "$target")" ]; then
    name=$target
  else
    if [ -n "$target" ]; then w=$(resolve_target "$target") || exit 1; else w=$(git rev-parse --show-toplevel); fi
    name=$(card_name_of "$w") || die "card: $w is not on a wt/<name> branch"
  fi
  c=$(card_path "$name")
  [ -e "$c" ] || die "card: no card at $c"
  printf '%s\n' "$c"
  cat "$c"
}

hook_session() {
  local w name c
  w=$WT_CURRENT
  if name=$(card_name_of "$w"); then
    c=$(card_path "$name")
    if [ -e "$c" ]; then
      printf 'Card of this worktree, %s:\n' "$c"
      cat "$c"
    else
      printf 'This worktree is on wt/%s and has no card at %s; write its Goal and "Done when" before the first commit.\n' "$name" "$c"
    fi
  fi
  inbox_tally
}

ls_row() {
  local i=$1 w=$2 table br dirty ahead pids out name goal=""
  table=$(cat "$WT_CWD_TABLE")
  pids=$(procs_in "$w" "$table" | wc -l | tr -d ' ')
  [ "${WT_STALE:-0}" -eq 1 ] && [ "$pids" -gt 0 ] && return
  if [ ! -d "$w" ]; then
    printf '%s\t%-7s %-5s %-5s %-6s %-40s %s\n' "$i" gone - "$pids" - - "$w"
    return
  fi
  br=$(git -C "$w" symbolic-ref -q --short HEAD || printf 'detached@%s' "$(git -C "$w" rev-parse --short HEAD 2>/dev/null)")
  dirty=$(wt_status "$w" | grep -c . | tr -d ' ')
  ahead=$(unlanded "$w" | wc -l | tr -d ' ')
  out=-
  [ -d "$w/out" ] && out=$(kib_human "$(du -sk "$w/out" 2>/dev/null | awk '{print $1}')")
  name=$(card_name_of "$w") && goal=$(card_goal "$(card_path "$name")" | cut -c1-72)
  printf '%s\t%-7s %-5s %-5s %-6s %-40s %s  · %s\n' "$i" "$dirty" "$ahead" "$pids" "$out" "$br" "$w" "${goal:-NO CARD}"
}

cmd_ls() {
  local table
  WT_STALE=0
  [ "${1:-}" = --stale ] && WT_STALE=1
  table=$(mktemp) || die "ls: mktemp failed"
  cwd_table >"$table"
  printf '%-7s %-5s %-5s %-6s %-40s %s\n' DIRTY AHEAD PROCS OUT BRANCH PATH
  worktrees | awk '{printf "%d\t%s%c", NR, $0, 0}' \
    | WT_CWD_TABLE=$table WT_STALE=$WT_STALE xargs -0 -P 8 -n 1 bash "$0" __ls_row \
    | sort -n | cut -f2-
  rm -f "$table"
  orphan_cards | sed 's/^/card without a wt\/<name> branch: /'
}

wt_status() {
  local w=$1 out
  if out=$(git -C "$w" status --porcelain 2>/dev/null); then
    printf '%s' "$out"
  elif out=$(git -C "$w" diff --name-status --ignore-submodules=all HEAD 2>/dev/null && git -C "$w" ls-files --others --exclude-standard 2>/dev/null | sed 's/^/?? /'); then
    printf '%s' "$out"
  else
    printf '%s' "!! git cannot read the state of this worktree; uncommitted work cannot be ruled out"
  fi
}

live_submodules() {
  local w=$1 d
  git -C "$w" ls-files -s 2>/dev/null | awk '$1 == 160000 { print $4 }' | while IFS= read -r d; do
    [ -e "$w/$d/.git" ] && [ ! -L "$w/$d" ] && printf '%s\n' "$d"
  done
  return 0
}

cmd_rm() {
  local target="" force=0 a w table pids dirty subs ahead br cost=0 removeflag=() e
  for a in "$@"; do
    case "$a" in
      --force) force=1 ;;
      *) target=$a ;;
    esac
  done
  [ -n "$target" ] || die "rm: missing <name|path>"
  w=$(resolve_target "$target") || exit 1
  [ "$w" != "$MAIN" ] || die "rm: refusing to remove the main checkout"
  table=$(cwd_table)
  pids=$(procs_in "$w" "$table")
  dirty=$(wt_status "$w")
  subs=$(live_submodules "$w")
  ahead=$(unlanded "$w")
  br=$(git -C "$w" symbolic-ref -q --short HEAD || true)
  if [ -n "$pids" ]; then
    cost=1; say "live processes in $w:"
    for e in $pids; do say "  $(ps -o pid=,command= -p "$e" 2>/dev/null | cut -c1-120)"; done
  fi
  if [ -n "$dirty" ]; then
    cost=1; say "uncommitted and untracked files:"; printf '%s\n' "$dirty" | sed 's/^/  /' >&2
  fi
  if [ -n "$subs" ]; then
    cost=1; say "initialized submodule checkouts (git removes them only by force):"; printf '%s\n' "$subs" | sed 's/^/  /' >&2
  fi
  if [ -n "$ahead" ]; then
    cost=1; say "commits not on $BASE${br:+ (branch $br is deleted with the worktree)}:"
    for e in $ahead; do say "  $(git -C "$w" log -1 --format='%h %s' "$e")"; done
  fi
  if [ "$cost" -eq 1 ] && [ "$force" -eq 0 ]; then
    die "rm: $w still holds the above; rerun with --force to discard exactly that"
  fi
  [ -d "$w/out" ] && say "out/: $(kib_human "$(du -sk "$w/out" | awk '{print $1}')")"
  local paper_before="" paper_after
  [ -d "$MAIN/paper" ] && paper_before=$(find "$MAIN/paper/" | wc -l | tr -d ' ')
  { [ -n "$dirty" ] || [ -n "$subs" ]; } && removeflag=(--force)
  if ! git -C "$MAIN" worktree remove ${removeflag[@]+"${removeflag[@]}"} "$w"; then
    die "rm: git refused to remove $w for a reason not listed above; nothing else was forced"
  fi
  if [ -n "$paper_before" ]; then
    paper_after=$(find "$MAIN/paper/" | wc -l | tr -d ' ')
    [ "$paper_before" = "$paper_after" ] || die "rm: paper/ changed from $paper_before to $paper_after entries"
  fi
  case "$br" in
    wt/*) git -C "$MAIN" branch -D "$br" >/dev/null ;;
  esac
  say "removed $w"
  case "$br" in
    wt/*) [ -e "$(card_path "${br#wt/}")" ] && say "card: $(card_path "${br#wt/}") stays; delete it once its \"Done when\" holds" ;;
  esac
  return 0
}

main_blob() {
  local f=$MAIN/$1
  if [ -L "$f" ]; then
    printf '%s' "$(readlink "$f")" | git hash-object --stdin
  elif [ -f "$f" ]; then
    git hash-object -- "$f"
  fi
}

# A branch that carries a merge (another line folded in, e.g. origin/main) catches up by
# merging the new base: a rebase would flatten it and replay that line under new ids, so
# the line would stop being an ancestor of what lands.
catch_up() {
  if [ -n "$(git -C "$1" rev-list --merges "$2..HEAD" | head -1)" ]; then
    git -C "$1" merge --no-edit "$2" >&2 && return 0
    git -C "$1" merge --abort >/dev/null 2>&1
    return 1
  fi
  git -C "$1" rebase "$2" >&2 && return 0
  git -C "$1" rebase --abort >/dev/null 2>&1
  return 1
}

main_held() {
  local old=$1 paths=$2 p was blob
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    was=$(git -C "$MAIN" ls-tree "$old" -- "$p")
    [ "$(printf '%s' "$was" | awk '{print $1}')" = 160000 ] && continue
    if ! blob=$(main_blob "$p"); then
      printf '%s (git could not hash it from %s, so its state is unknown)\n' "$p" "$PWD"
    elif [ "$blob" != "$(printf '%s' "$was" | awk '{print $3}')" ]; then
      printf '%s\n' "$p"
    elif [ -n "$(git -C "$MAIN" diff --cached --name-only "$old" -- "$p")" ]; then
      printf '%s (staged)\n' "$p"
    fi
  done <<<"$paths"
}

main_index() {
  local try
  for try in 1 2 3 4 5 6 7 8 9 10; do
    [ -e "$MAIN/.git/index.lock" ] && { sleep 1; continue; }
    git -C "$MAIN" update-index "$@" && return 0
    sleep 1
  done
  say "land: the main checkout index stayed locked; could not record $*"
  return 1
}

sync_main_path() {
  local p=$1 old=$2 new=$3 entry mode blob cur was
  was=$(git -C "$MAIN" ls-tree "$old" -- "$p")
  entry=$(git -C "$MAIN" ls-tree "$new" -- "$p")
  mode=$(printf '%s' "$entry" | awk '{print $1}')
  blob=$(printf '%s' "$entry" | awk '{print $3}')
  if [ "$mode" = 160000 ] || [ "$(printf '%s' "$was" | awk '{print $1}')" = 160000 ]; then
    if [ -n "$entry" ]; then main_index --add --cacheinfo "$mode,$blob,$p"; else main_index --force-remove -- "$p"; fi
    return
  fi
  cur=$(main_blob "$p")
  [ "$cur" = "$(printf '%s' "$was" | awk '{print $3}')" ] || { say "  $p: changed in the main checkout during land, left for a manual merge"; return 1; }
  if [ -z "$entry" ]; then
    main_index --force-remove -- "$p" && rm -f "$MAIN/$p"
    return
  fi
  mkdir -p "$(dirname "$MAIN/$p")"
  if [ "$mode" = 120000 ]; then
    rm -f "$MAIN/$p" && ln -s "$(git -C "$MAIN" cat-file blob "$blob")" "$MAIN/$p" || return 1
    main_index --add --cacheinfo "$mode,$blob,$p"
    return
  fi
  git -C "$MAIN" cat-file blob "$blob" >"$MAIN/$p.wt-land" && mv "$MAIN/$p.wt-land" "$MAIN/$p" || return 1
  case "$mode" in
    100755) chmod 755 "$MAIN/$p" ;;
    *) chmod 644 "$MAIN/$p" ;;
  esac
  main_index --add --cacheinfo "$mode,$blob,$p"
}

queued_for() {
  local qd=$1 name=$2 kinds=${3:-item run} k f
  for k in $kinds; do
    for f in "$qd"/*."$k"; do
      [ -e "$f" ] && grep -qx "name=$name" "$f" && printf '%s\n' "$f"
    done
  done
  return 0
}

runner_alive() { local p; p=$(cat "$1/runner.lock/pid" 2>/dev/null); [ -n "$p" ] && kill -0 "$p" 2>/dev/null; }
start_runner() { (nohup bash "$MAIN/tools/landQueue.sh" >/dev/null 2>&1 &); }

# A land gates on the Mac (the queue, or a direct land with no verdict to reuse) only when Linux cannot verify it:
# while gatedash shows a Linux gate VM up, a change goes through the gate queue, and its macOS-only .ms lines and Mac-budgeted
# corpus cells get platform-check.sh on the Mac; only a macOS-only line outside a .ms module, which no targeted check
# reaches, still gates on the Mac.
mac_gate_allowed() {
  local w=$1 old=$2 new=$3 name=$4 hosts=$HOME/.local/share/gatedash/hosts.tsv f
  [ -z "${MSC_LAND_MAC:-}" ] && [ -f "$hosts" ] && [ -f "$HOME/metascript/.gate-host/mac-only-paths.sh" ] || return 0
  [ $(( $(date +%s) - $(stat -f %m "$hosts" 2>/dev/null || stat -c %Y "$hosts") )) -le 120 ] || return 0
  awk -F'\t' '$3 == "vm" && $4 == "up" { up = 1 } END { exit !up }' "$hosts" || return 0
  for f in $(cd "$w" && bash "$HOME/metascript/.gate-host/mac-only-paths.sh" "$old" "$new"); do
    case $f in (*.ms) ;; (*) return 0 ;; esac
  done
  die "land: a Linux gate host is up and every macOS-only line sits in a .ms module, so this land goes through the gate queue: after its ready check (~/metascript/.gate-host/gate-queue ready-check $name <host>), submit it with ~/metascript/.gate-host/gate-queue submit $name and wait with ~/metascript/.gate-host/gate-queue wait $name (~/metascript/.gate-host/README.md, Ready); the gate's verdict names the platform-check.sh run the Mac adds. When the person approves the Mac for it (a Linux host red, no gate host free), run again with MSC_LAND_MAC=1."
}

# A gate verdict that needs a platform (needs=macos) counts only beside platform-check.sh's verdict for the same patch. On the
# Mac, a verdict whose macOS-only lines include a file outside a .ms module gates on the Mac instead, because platform-check.sh
# has no targeted check for such a file and sends it to the Mac land queue, which then refused on this rule (cw-lane-sm,
# 2026-10-29).
platform_verdicts() {
  local f="${MSC_REMOTE_VERDICTS:-$HOME/metascript/.wt/verdicts}/$1" checked p
  checked=$(sed -n 's/^patch_verbatim=//p' "$f")
  for p in $(sed -n 's/^needs=//p' "$f" | tr ',' ' '); do
    [ -f "$f.$p" ] && [ "$(sed -n 's/^result=//p' "$f.$p")" = GREEN ] && [ "$(sed -n 's/^patch_verbatim=//p' "$f.$p")" = "$checked" ] && continue
    [ "$p" = macos ] && [ "$(uname -s)" = Darwin ] && sed -n 's/^macos_files=//p' "$f" | tr ' ,' '\n\n' | grep '^.' | grep -qv '\.ms$' \
      && { say "land: the gate verdict $f names macOS-only lines outside a .ms module, which no targeted check reaches, so the Mac gate runs"; return 1; }
    die "land: the gate verdict $f needs a $p check of the same patch: from this worktree on a $p host run bash ~/metascript/.gate-host/platform-check.sh $(basename "$f") $p"
  done
}

commit_pruned_known() {
  local w=$1 pruned="$1/out/gate/known-red.pruned.json"
  [ -f "$pruned" ] || return 0
  [ "$(git -C "$w" rev-parse HEAD)" = "$new" ] && [ -z "$(git -C "$w" status --porcelain --untracked-files=no)" ] || return 0
  cp "$pruned" "$w/src/test/known-red.json" \
    && git -C "$w" commit -q -m "test: drop known-red entries that are green" -- src/test/known-red.json \
    || die "land: committing the gate's pruned known-red set failed; $w holds the attempt"
  rm -f "$pruned"
  new=$(git -C "$w" rev-parse HEAD)
  say "land: committed the known-red set without the entries the gate saw green ($(git -C "$w" rev-parse --short "$new"))"
}

local_verdict() {
  local f=$1 w=$2 old=$3 new=$4 tip base checked _
  [ -f "$f" ] && read -r tip base _ <"$f" || return 1
  [ "$tip $base" = "$new $old" ] && return 0
  git -C "$w" merge-base --is-ancestor "$base" "$old" 2>/dev/null || return 1
  checked=$(git -C "$w" diff -U0 --no-renames "$base" "$tip" | git patch-id --verbatim | cut -d' ' -f1)
  [ -n "$checked" ] && [ "$checked" = "$(git -C "$w" diff -U0 --no-renames "$old" "$new" | git patch-id --verbatim | cut -d' ' -f1)" ]
}

remote_verdict() {
  local f="${MSC_REMOTE_VERDICTS:-$HOME/metascript/.wt/verdicts}/$1" w=$2 old=$3 new=$4 base checked
  [ -f "$f" ] && [ "$(sed -n 's/^result=//p' "$f")" = GREEN ] || return 1
  base=$(sed -n 's/^base=//p' "$f")
  git -C "$w" merge-base --is-ancestor "$base" "$old" 2>/dev/null || return 1
  checked=$(sed -n 's/^patch_verbatim=//p' "$f")
  [ -n "$checked" ] && [ "$(git -C "$w" diff -U0 --no-renames "$old" "$new" | git patch-id --verbatim | cut -d' ' -f1)" = "$checked" ] || return 1
  printf '%s on %s' "$(sed -n 's/^host=//p' "$f")" "$(git -C "$w" rev-parse --short "$base")"
}

cmd_land() {
  local target="" also=() w old new moved paths clash p failed=0 cmd gate=1 async=0 wait=0 qd item name verdict remote
  while [ $# -gt 0 ]; do
    case "$1" in
      --also) also+=("${2:?--also needs a command}"); shift ;;
      --no-gate) gate=0 ;;
      --async) async=1 ;;
      --wait) wait=1 ;;
      *) target=$1 ;;
    esac
    shift
  done
  if [ "$wait" -eq 1 ] && [ -n "$target" ] && [[ "$target" != /* && "$target" != ?:/* && "$target" != ?:\\* ]]; then
    name=$target
  else
    if [ -n "$target" ]; then w=$(resolve_target "$target") || exit 1; else w=$(git -C "$WT_CURRENT" rev-parse --show-toplevel); fi
    name=$(git -C "$w" symbolic-ref -q --short HEAD)
    case "$name" in wt/*) name=${name#wt/} ;; *) die "land: $w is not on a wt/<name> branch" ;; esac
  fi
  qd=${MSC_LAND_QUEUE:-$HOME/metascript/.wt/queue}
  if [ "$wait" -eq 1 ]; then
    while [ ! -e "$qd/$name.done" ] && [ ! -e "$qd/$name.red" ]; do
      if [ -z "$(queued_for "$qd" "$name")" ]; then
        [ -e "$qd/$name.done" ] || [ -e "$qd/$name.red" ] || die "land: nothing queued for $name and no result in $qd"
        break
      fi
      runner_alive "$qd" || start_runner
      (cd "$MAIN" && ${MSC_LAND_WAITER:-msc run tools/landWait.ms} "$qd" "$name") >/dev/null || die "land: cannot watch $qd for the result of $name"
    done
    if [ -e "$qd/$name.done" ]; then say "land-queue: $name landed — $(cat "$qd/$name.done")"; exit 0; fi
    say "land-queue: $name RED, $BASE untouched:"; cat "$qd/$name.red" >&2; exit 1
  fi
  [ "$w" != "$MAIN" ] || die "land: run from a worktree, not the main checkout"
  [ "$(git -C "$MAIN" symbolic-ref -q HEAD)" = "refs/heads/$BASE" ] || die "land: the main checkout is not on $BASE"
  [ -z "$(git -C "$w" status --porcelain --untracked-files=no)" ] || die "land: $w has uncommitted changes to tracked files"
  old=$(git -C "$MAIN" rev-parse "$BASE")
  if ! git -C "$w" merge-base --is-ancestor "$old" HEAD && ! catch_up "$w" "$old"; then
    die "land: catching up with $BASE conflicts; merge or rebase by hand in $w"
  fi
  new=$(git -C "$w" rev-parse HEAD)
  [ "$new" != "$old" ] || die "land: nothing to land"
  git -C "$w" merge-base --is-ancestor "$old" "$new" || die "land: HEAD does not descend from $BASE"
  if [ "$async" -eq 1 ]; then
    mac_gate_allowed "$w" "$old" "$new" "$name"
    mkdir -p "$qd"
    if [ -n "$(queued_for "$qd" "$name" run)" ]; then
      runner_alive "$qd" && die "land: $name is landing now; wait with: wt.sh land $name --wait"
      start_runner
      say "land: $name was left running by a dead runner; a new runner queues it again — wait with: wt.sh land $name --wait"
      exit 0
    fi
    queued_for "$qd" "$name" item | while IFS= read -r p; do rm -f "$p"; done
    rm -f "$qd/$name.done" "$qd/$name.red"
    item="$qd/$(date +%s)-$$.item"
    printf 'name=%s\nworktree=%s\n' "$name" "$w" >"$item.tmp" && mv "$item.tmp" "$item"
    start_runner
    say "land: $name queued ($(ls "$qd"/*.item 2>/dev/null | wc -l | tr -d ' ') pending) — the runner rebases, gates and lands it in turn; $BASE moves only on green; log $qd/$name.land.log"
    say "land: wait for the verdict in the background with: ~/nerdtools/claude/tools/wt.sh land $name --wait"
    exit 0
  fi
  clash=$(main_held "$old" "$(git -C "$w" diff --name-only --no-renames "$old" "$new")")
  [ -z "$clash" ] || die "land: the main checkout holds uncommitted work on paths this land writes; clear it, then land again (no gate ran):
$(printf '%s\n' "$clash" | sed 's/^/  /')"
  verdict="$(git -C "$w" rev-parse --absolute-git-dir)/wt-land-verdict"
  if [ "$gate" -eq 1 ] && [ "${#also[@]}" -eq 0 ] && local_verdict "$verdict" "$w" "$old" "$new"; then
    say "land: reusing the green gate of $(awk '{print $3}' "$verdict") for $(git -C "$w" rev-parse --short "$new") on $BASE $(git -C "$MAIN" rev-parse --short "$old")"
  elif [ "$gate" -eq 1 ] && [ "${#also[@]}" -eq 0 ] && remote=$(remote_verdict "$name" "$w" "$old" "$new") && platform_verdicts "$name"; then
    say "land: reusing the green remote gate of $remote for $(git -C "$w" rev-parse --short "$new") on $BASE $(git -C "$MAIN" rev-parse --short "$old")"
  elif [ "$gate" -eq 1 ]; then
    mac_gate_allowed "$w" "$old" "$new" "$name"
    # only the local gate runs a builder; a reused verdict needs none, and checking one first refused a GREEN slice when the
    # check took 401 s on this Mac at load 94 (css-s6f-analyzer, 2026-12-17)
    if [ -x "$w/msc" ] && ! (cd "$w" && timeout -k 10 300 ./msc check src/index.ms >/dev/null 2>&1); then
      say "land: $w/msc cannot check src/index.ms on $BASE $(git -C "$MAIN" rev-parse --short "$old"); picking a builder again"
      pick_builder "$w" || die "land: no builder can check src/index.ms at this rev (set MSC_BUILDER)"
    fi
    rm -f "$verdict"
    # the local gate is the Mac's (macOS-only lines); niced, so the edit loops and land checks it shares the Mac with keep their cores
    (cd "$w" && nice -n 10 ${MSC_LAND_GATE:-./msc run tools/gate.ms run} --base="$old") >&2 || die "land: the gate is not green"
    for cmd in "${also[@]+"${also[@]}"}"; do
      say "gate: $cmd"
      (cd "$w" && bash -c "$cmd") >&2 || die "land: gate '$cmd' failed"
    done
    commit_pruned_known "$w"
    [ "${#also[@]}" -gt 0 ] || printf '%s %s %s\n' "$new" "$old" "$(date +%Y-%m-%dT%H:%M:%S)" >"$verdict"
  else
    say "land: --no-gate, tools/gate.ms did not run"
    for cmd in "${also[@]+"${also[@]}"}"; do
      say "gate: $cmd"
      (cd "$w" && bash -c "$cmd") >&2 || die "land: gate '$cmd' failed"
    done
  fi
  [ "$(git -C "$w" rev-parse HEAD)" = "$new" ] && [ -z "$(git -C "$w" status --porcelain --untracked-files=no)" ] \
    || die "land: the worktree moved during the gate (HEAD was $(git -C "$w" rev-parse --short "$new"), now $(git -C "$w" rev-parse --short HEAD)$([ -z "$(git -C "$w" status --porcelain --untracked-files=no)" ] || printf ', with uncommitted edits')); the verdict covers neither; land again"
  while :; do
    moved=$(git -C "$MAIN" rev-parse "$BASE")
    if [ "$moved" != "$old" ]; then
      say "land: $BASE moved to $(git -C "$MAIN" rev-parse --short "$moved"); rebasing onto it without a second gate"
      catch_up "$w" "$moved" || die "land: catching up with $BASE conflicts; merge or rebase by hand in $w"
      old=$moved
      new=$(git -C "$w" rev-parse HEAD)
    fi
    paths=$(git -C "$w" diff --name-only --no-renames "$old" "$new")
    clash=$(main_held "$old" "$paths")
    [ -z "$clash" ] || die "land: the main checkout holds uncommitted work on paths this land writes; the green gate is recorded, so clear it and land again:
$(printf '%s\n' "$clash" | sed 's/^/  /')"
    git -C "$MAIN" update-ref -m "wt land $(basename "$w")" "refs/heads/$BASE" "$new" "$old" 2>/dev/null && break
  done
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    sync_main_path "$p" "$old" "$new" || failed=1
  done <<<"$paths"
  [ "$failed" -eq 0 ] || die "land: $BASE is at $(git -C "$MAIN" rev-parse --short "$new"); the paths above need a manual merge"
  say "landed $(git -C "$MAIN" rev-list --count "$old..$new") commit(s): $BASE $(git -C "$MAIN" rev-parse --short "$old")..$(git -C "$MAIN" rev-parse --short "$new")"
  refresh_main_builder "$w" || true
}

wt_context_extra() {
  local qd=${MSC_LAND_QUEUE:-$HOME/metascript/.wt/queue} n g r
  [ -d "$qd" ] || return 0
  n=$(ls "$qd"/*.item 2>/dev/null | wc -l | tr -d ' ')
  g=$(cat "$qd"/*.run 2>/dev/null | sed -n 's/^name=//p' | paste -sd, -)
  r=$(cd "$qd" 2>/dev/null && ls -- *.red 2>/dev/null | sed 's/\.red$//' | paste -sd, -)
  if [ "$n" -gt 0 ] || [ -n "$g" ] || [ -n "$r" ]; then say "land-queue: ${g:+landing $g · }$n pending${r:+ · RED: $r}"; fi
}

cmd_context() {
  hook_session
  wt_context_extra
}
