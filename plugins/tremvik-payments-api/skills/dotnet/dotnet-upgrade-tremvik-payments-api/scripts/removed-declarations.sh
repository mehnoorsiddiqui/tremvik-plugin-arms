#!/usr/bin/env bash
# removed-declarations.sh - print every declaration and test that a change removed from your own code.
#
# Use it at the end of an SDK upgrade or migration, to check that nothing other code calls was dropped on the
# way. It compares each project's working tree with the commit you began from, and prints every removed line
# that declares a public, internal or protected member or carries a test attribute. Committed and uncommitted
# changes both count. It reads only: it changes no file.
#
# Usage:
#   removed-declarations.sh --start <commit> --project <dir>... [--ext cs]
#
#   --start    The commit you began from (git rev-parse HEAD, taken before the first edit).
#   --project  Folder of the code you changed. Repeatable: give the test project too. Each must be inside a git
#              checkout that has --start.
#   --ext      Extension of the source files. Default: cs.
#
# Prints "<project folder>/<file>: <removed line>", then one line with the count.
#
# Runs on Windows, macOS and Linux. Needs bash 3.2 or later, git and awk. On Windows, run it with Git's bash, not
# WSL's. One launch line that picks the right bash on every OS:
#   git -c "alias.removed-declarations=! bash '<path>/removed-declarations.sh'" removed-declarations --start ... --project ...
# Exit codes: 0 done, 2 bad arguments, 3 git failed.
set -euo pipefail

die() { echo "removed-declarations: $*" >&2; exit 2; }

start= ext=cs
projects=()

while [ $# -gt 0 ]; do
  case "$1" in
    --start) start=${2:?}; shift 2 ;;
    --project) projects+=("${2:?}"); shift 2 ;;
    --ext) ext=${2:?}; shift 2 ;;
    -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
done

[ -n "$start" ] && [ ${#projects[@]} -gt 0 ] || die "--start and --project are required (see --help)"
for p in "${projects[@]}"; do
  [ -d "$p" ] || die "--project is not a folder: $p"
  git -C "$p" rev-parse --git-dir >/dev/null 2>&1 \
    || die "--project is not inside a git checkout: $p. There is no commit to compare with: list by hand the declarations and tests you removed from it"
  git -C "$p" rev-parse --verify --quiet "$start^{commit}" >/dev/null || die "no commit '$start' in the checkout of $p"
done

for p in "${projects[@]}"; do
  b=${p//\\//}; b=${b%/}; echo "project ${b##*/}"
  # --relative: only this folder, with paths from it. --no-renames: a moved file shows what its old path lost.
  git -C "$p" diff -U0 --no-renames --relative "$start" -- "*.$ext" \
    || { echo "removed-declarations: git diff $start failed in $p" >&2; exit 3; }
done | awk '
  # Header lines ("--- a/<file>") come between "diff --git" and the first "@@"; a removed line that starts with
  # "-- " reads the same, so only the header ones name a file.
  # A "project <folder>" line is the one this script writes before each diff: with -U0, every line of a diff
  # starts with "diff", "index", "@@", "+", "-" or "\".
  /^project / { proj = substr($0, 9) "/"; next }
  /^diff --git / { hdr = 1; next }
  /^@@/ { hdr = 0; next }
  hdr { if ($0 ~ /^--- /) { f = $0; sub(/^--- (a\/)?/, "", f) } next }
  /^-/ { l = substr($0, 2); sub(/\r$/, "", l)
    if (l ~ /(^|[^A-Za-z0-9_])(public|internal|protected)([^A-Za-z0-9_]|$)/ \
        || l ~ /^[ \t]*\[(Fact|Theory|Test|TestMethod|DataTestMethod|TestCase)([^A-Za-z0-9_]|$)/) {
      sub(/^[ \t]+/, "", l); print proj f ": " l; n++ } }
  END { print "removed-declarations: " n + 0 " removed lines declare a public, internal or protected member or a test" }'
