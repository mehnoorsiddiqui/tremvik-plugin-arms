#!/usr/bin/env bash
# wire-check.sh - before you finish a move onto the SDK: is every decision sdk-wire-map.sh listed taken, and written
# down?
#
# sdk-wire-map.sh lists what the move makes you decide (wire-decisions.txt): a call with no operation, an error
# answer that can carry the result, a new enum value with no branch, a field that is gone and still read. This
# script reads that list and the table you wrote, and prints each decision that is still open:
#   - it has no row in the table, or its row still says "FILL IN", or its Action cell is empty;
#   - for a new enum value: the Action does not start with "own branch" or "default:", or it says "own branch" and
#     your code names the value nowhere (neither as <Enum>.<Member> nor as the string).
# It knows nothing about any one API, and it changes no file.
#
# Usage:
#   wire-check.sh --out <dir> --project <consumer-code-dir>... [--table <file>] [--ext cs]
#
#   --out      The folder sdk-wire-map.sh wrote to. wire-pending.tsv is read from it.
#   --project  Folder of the code you moved onto the SDK. Repeatable. Not the test projects: a value that only a
#              test names has no branch in your code. --test-project is accepted and not read.
#   --table    The table. Default: <out>/step1-table.md. It needs a column named "Action".
#
# Needs bash 3.2 or later, awk, find and xargs. One launch line that picks the right bash on every OS:
#   git -c "alias.wire-check=! bash '<path>/wire-check.sh'" wire-check --out ... --project ...
# Exit codes: 0 nothing is open, 1 something is open (it is listed), 2 bad arguments or files.
set -euo pipefail

die() { echo "wire-check: $*" >&2; exit 2; }

out= table= ext=cs
projects=()

while [ $# -gt 0 ]; do
  case "$1" in
    --out) out=${2:?}; shift 2 ;;
    --project) projects+=("${2:?}"); shift 2 ;;
    --test-project) shift 2 ;;
    --table) table=${2:?}; shift 2 ;;
    --ext) ext=${2:?}; shift 2 ;;
    -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
done

[ -n "$out" ] && [ ${#projects[@]} -gt 0 ] || die "--out and --project are required (see --help)"
out=${out//\\//}; out=${out%/}
for p in "${projects[@]}"; do [ -d "$p" ] || die "--project is not a folder: $p"; done
for t in awk find xargs; do command -v "$t" >/dev/null 2>&1 || die "needs $t"; done
[ -f "$out/wire-pending.tsv" ] || die "no wire-pending.tsv in $out: run sdk-wire-map.sh with the same --out first (skill step 1B)"
table=${table:-$out/step1-table.md}
table=${table//\\//}
[ -f "$table" ] || die "no table at $table: write it first (skill step 3)"

wd="$out/.check"
rm -rf "$wd"; mkdir -p "$wd"

# The enum values your code names: <Enum>.<Member>, or the value as a string. Comment lines do not count.
cat > "$wd/names.awk" <<'AWK'
BEGIN { FS = "\t"; QT = sprintf("%c", 34) }
FILENAME == ARGV[1] { sub(/\r$/, ""); if ($1 == "enum") { if ($3 != "") need[$3] = 1; if ($4 != "") need[QT $4 QT] = 1 } next }
/^[ \t]*\/\// { next }
{ for (n in need) if (!(n in got) && index($0, n)) { got[n] = 1; print n } }
AWK
: > "$wd/named.txt"
for p in "${projects[@]}"; do
  p=${p//\\//}; p=${p%/}
  ( cd "$p" && find . \( -name bin -o -name obj -o -name .git -o -name node_modules \) -prune -o -type f -name "*.$ext" -print0 \
    | xargs -0 awk -f "$wd/names.awk" "$out/wire-pending.tsv" ) >> "$wd/named.txt"
done

cat > "$wd/check.awk" <<'AWK'
function trim(s) { gsub(/`/, "", s); sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function open(key, why) { nopen++; list = list "  " key "\n      " why "\n" }
BEGIN { FS = "\t"; QT = sprintf("%c", 34) }
FILENAME == ARGV[1] { sub(/\r$/, ""); named[$0] = 1; next }
FILENAME == ARGV[2] {
  sub(/\r$/, ""); if ($2 == "") next
  n++; kind[n] = $1; key[n] = $2; x1[n] = $3; x2[n] = $4
  next
}
{
  sub(/\r$/, "")
  if ($0 !~ /^[ \t]*\|/) next
  nc = split($0, c, "|")
  if (!acol) { for (i = 2; i <= nc; i++) if (trim(c[i]) == "Action") acol = i; if (acol) next }
  if ($0 ~ /^[ \t]*\|[ \t]*:?-+/) next
  nr++; first[nr] = trim(c[2]); act[nr] = acol ? trim(c[acol]) : ""; fill[nr] = (index($0, "FILL IN") > 0)
}
END {
  if (!acol) { print "wire-check: the table has no column named \"Action\". Add it (skill step 3), then run this line again."; exit 1 }
  for (k = 1; k <= n; k++) {
    found = 0; done = 0; why = ""
    for (r = 1; r <= nr; r++) {
      if (index(first[r], key[k]) != 1) continue
      found++
      if (fill[r]) { why = "its row still says \"FILL IN\""; continue }
      if (act[r] == "") { why = "its row has no Action"; continue }
      if (kind[k] == "enum") {
        a = tolower(act[r]); gsub(/["'*]/, "", a); sub(/^[ \t]+/, "", a)
        if (index(a, "own branch") == 1) {
          if ((x1[k] in named) || ((QT x2[k] QT) in named)) done = 1
          else why = "its row says \"own branch\", but your code names neither " x1[k] " nor " QT x2[k] QT
        }
        else if (a ~ /^default[ \t]*:[ \t]*[^ \t]/) done = 1
        else why = "its Action must start with \"own branch\", or with \"default:\" and why the default result is right for this value"
      }
      else done = 1
    }
    if (!done) open(key[k], found ? why : "no row of the table starts with it (wire-table-rows.md has the row started)")
  }
  print "wire-check: " n + 0 " decisions listed by sdk-wire-map.sh, " nopen + 0 " open."
  if (nopen) {
    print "Open: finish the row of each one in the table, and the code where the row promises a branch. Then run this line again."
    printf "%s", list
    exit 1
  }
}
AWK
awk -f "$wd/check.awk" "$wd/named.txt" "$out/wire-pending.tsv" "$table"
