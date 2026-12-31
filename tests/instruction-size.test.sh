#!/bin/sh
# instruction-size.test.sh -- checks that no instruction file here passes
# 40,000 bytes: the root CLAUDE.md, the two under tests/, and every file in
# docs/agents/ and .claude/rules/. Add a CLAUDE.md made in another folder to
# the list below.
#
# In a session with a 200K context window, Claude Code warns about a file
# past 40,000, and cuts it if it is one that loads on demand. When a file is
# over, move text to a file that loads when it is needed, or shorten it; do
# not raise the limit.
#
# Usage: sh tests/instruction-size.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
limit=40000

pass=0 fail=0
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}

# oversize <folder> <file>... -- one line for each file, named relative to
# the folder, that is missing or passes the limit, with its size.
oversize() {
    _dir=$1
    shift
    for _f; do
        if [ ! -f "$_dir/$_f" ]; then
            echo "$_f: missing"
            continue
        fi
        _size=$(($(wc -c <"$_dir/$_f")))
        [ "$_size" -le "$limit" ] || echo "$_f: $_size bytes, over $limit"
    done
}

# The check itself must find a file over the size, or a clean run proves
# nothing.
scratch=$(mktemp -d) || exit 1
trap 'rm -rf "$scratch"' EXIT
head -c 40000 /dev/zero >"$scratch/at.md"
head -c 40001 /dev/zero >"$scratch/over.md"
check "a file at the limit passes" "" "$(oversize "$scratch" at.md)"
check "a file over the limit is named with its size" "over.md: 40001 bytes, over 40000" \
    "$(oversize "$scratch" at.md over.md)"
check "a missing file is named" "gone.md: missing" "$(oversize "$scratch" gone.md)"

# A glob that matches nothing stays as written, and reads as missing.
check "no instruction file over the limit" "" "$(cd "$root" && oversize . \
    CLAUDE.md tests/CLAUDE.md tests/live/CLAUDE.md docs/agents/*.md .claude/rules/*.md)"

echo "instruction-size: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
