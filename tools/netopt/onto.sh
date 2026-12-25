#!/bin/bash
# onto.sh CARD_REF NEW_BRANCH [TOOLS_REF]: one commit on top of CARD_REF that adds the netlist route (tools/netopt and
# its hooks in scripts/build_ds.sh) from TOOLS_REF (default: the commit of the checkout this script is in) and changes
# nothing else: no RTL, no constraints. Works in a temporary index, touches no work tree; prints the new SHA and
# moves NEW_BRANCH to it. Queue or gate the result with a seed that has the letter Z (and Y for the optional step).
# A second branch name gives a second commit of the same tree (the gate's receipt is per commit and per seed string
# only by commit, so the Z and the ZY receipt need one each).
set -euo pipefail
[ $# -ge 2 ] || { echo "usage: onto.sh CARD_REF NEW_BRANCH [TOOLS_REF]" >&2; exit 2; }
card=$(git rev-parse --verify "$1^{commit}"); br=$2
tools=$(git rev-parse --verify "${3:-$(git -C "$(dirname "$0")" rev-parse HEAD)}^{commit}")
base=$(git merge-base "$card" "$tools")
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
git show "$card:scripts/build_ds.sh" > "$tmp/ours"
git show "$base:scripts/build_ds.sh" > "$tmp/base"
git show "$tools:scripts/build_ds.sh" > "$tmp/theirs"
git merge-file -q "$tmp/ours" "$tmp/base" "$tmp/theirs" || { echo "scripts/build_ds.sh does not merge cleanly onto $1" >&2; exit 1; }
bash -n "$tmp/ours"
mode=$(git ls-tree "$card" scripts/build_ds.sh | cut -d' ' -f1)
export GIT_INDEX_FILE="$tmp/index"
git read-tree "$card"
git rm -r -q --cached --ignore-unmatch tools/netopt > /dev/null
git read-tree --prefix=tools/netopt/ "$tools:tools/netopt"
git update-index --cacheinfo "$mode,$(git hash-object -w "$tmp/ours"),scripts/build_ds.sh"
tree=$(git write-tree)
c=$(git commit-tree "$tree" -p "$card" -F - <<MSG
$br: $(git log -1 --format=%h "$card") + the netlist route's tools (seed letters Z, Y)

The tree of $(git log -1 --format=%h "$card") ($(git log -1 --format=%s "$card" | cut -c1-80)) with tools/netopt and the
route's hooks in scripts/build_ds.sh from $(git log -1 --format=%h "$tools"). No RTL or constraint changes.

Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>
MSG
)
git branch -f "$br" "$c" > /dev/null
echo "$c"
