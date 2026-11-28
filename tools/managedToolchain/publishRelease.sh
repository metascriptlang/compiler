#!/usr/bin/env bash
# publishRelease.sh <staging dir> <tag> <title> <notes>: uploads the archives of <staging dir> and its SHA256SUMS as a new
# release <tag> of github.com/metascriptlang/msc-toolchain, then downloads each asset back and checks it against SHA256SUMS.
# An existing tag is refused: every released msc pins the sha256 of the archive it downloads, so an uploaded archive is
# never replaced or deleted, and a changed bundle is a new revision tag. docs/TOOLCHAIN-RELEASE.md is the procedure.
set -euo pipefail
[ $# -eq 4 ] || { sed -n 2,3p "$0" | sed 's/^# *//' >&2; exit 2; }
dir=$1 tag=$2 title=$3 notes=$4
repo=${MSC_TOOLCHAIN_REPO:-metascriptlang/msc-toolchain}
case $tag in llvm-*-[0-9]*) ;; *) echo "publishRelease: tag $tag is not llvm-<llvm version>-<revision>" >&2; exit 2 ;; esac
cd "$dir"
archives=(msc-toolchain-*.tar.xz)
[ -e "${archives[0]}" ] || { echo "publishRelease: no msc-toolchain-*.tar.xz in $dir" >&2; exit 1; }
[ "$(wc -l < SHA256SUMS | tr -d ' ')" = "${#archives[@]}" ] || { echo "publishRelease: SHA256SUMS does not list exactly the ${#archives[@]} archives of $dir" >&2; exit 1; }
shasum -a 256 -c SHA256SUMS
if gh release view "$tag" -R "$repo" >/dev/null 2>&1; then
	echo "publishRelease: release $tag exists on $repo; an uploaded archive is never replaced, so publish a new revision tag" >&2
	exit 1
fi
gh release create "$tag" -R "$repo" --title "$title" --notes "$notes" "${archives[@]}" SHA256SUMS
back=$(mktemp -d)
trap 'rm -rf "$back"' EXIT
gh release download "$tag" -R "$repo" -D "$back"
(cd "$back" && shasum -a 256 -c "$OLDPWD/SHA256SUMS")
for archive in "${archives[@]}"; do
	echo "row: url https://github.com/$repo/releases/download/$tag/$archive sha256 $(grep " $archive\$" SHA256SUMS | cut -d' ' -f1)"
done
