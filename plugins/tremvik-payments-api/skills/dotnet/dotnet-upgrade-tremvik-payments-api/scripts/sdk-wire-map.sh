#!/usr/bin/env bash
# sdk-wire-map.sh - map code that calls an API without this SDK onto the SDK, by what goes over the wire.
#
# Use it when the code you move onto the SDK names none of the SDK's types yet: it calls the API through its own
# HTTP client. (sdk-upgrade-diff.sh finds SDK files by type name, so it finds nothing in
# such code.) It knows nothing about any one API. It reads the routes and JSON field names your code uses, finds
# the SDK operations and records with the same routes and wire names, and writes what your code has to meet at
# that SDK version, to read before editing. It assumes the APIMatic C# SDK layout: a folder <Name>/ with Core/ and
# Api/, operations that pass their route as a string that starts with "/", models with [JsonPropertyName("...")]
# on each member, enums declared as "public static readonly T Name = new(value)", and error types that give the
# body of each status as "<status> => response.Json<T>()".
#
# Usage:
#   sdk-wire-map.sh --sdk <source> --new <version> --project <consumer-code-dir>... [--test-project <test-dir>...]
#                   [--out <dir>] [--src <path-in-sdk>] [--api <path-in-sdk>] [--ext cs]
#
#   --sdk      Where the SDK's source comes from:
#                a git URL (cloned into <out>/sdk-src, the clone sdk-upgrade-diff.sh also uses), or a git
#                  checkout: --new is a tag or commit; a tag "v<version>" is tried too.
#                a folder that holds the SDK's source at the version you move to: leave --new out.
#   --new      The SDK version you move to (a tag or commit). Not needed when --sdk is a plain folder.
#   --project  Folder of the code you move onto the SDK. Repeatable. bin/, obj/, .git/ and node_modules/ are skipped.
#   --test-project  Folder of a test project of that code. Repeatable. It is read like --project, and what is found
#              only there is listed apart, as test expectations to update: a route that only a test names, the test
#              lines that read a field. A test folder passed as --project is read as code of yours.
#   --src      SDK folder to read. Default: the one folder that has both a Core/ and an Api/ folder.
#   --api      SDK folder of the operation classes. Default: <src>/Api.
#   --out      Where the files go. Default: ${TMPDIR:-/tmp}/sdk-upgrade-diff-<new>, the folder sdk-upgrade-diff.sh
#              uses by default, so that both scripts share one clone and one used-files.txt.
#
# Reads from --out, when you wrote them (one entry per line, lines that start with '#' are skipped):
#   wire-names.txt      JSON field names your code sends or reads that the script cannot see: code that builds JSON
#                       without [JsonProperty("...")] or [JsonPropertyName("...")] attributes.
#   wire-values.txt     string values your code compares or sends that the script cannot see (written as the
#                       wire value: card-payment).
#   wire-routes-in.txt  "<METHOD> <route>" for calls the script cannot see: POST /payments/{id}/refunds
#   wire-routes-ignore.txt  routes the script found that are not calls of this API, or are only a piece of a
#                       route you wrote whole in wire-routes-in.txt: the route text as wire-routes.txt prints it
#                       (/payments/), or its place (src/Gateway.cs:24).
#
# Writes to --out (the summary it prints says what to do with each file):
#   sdk-new/          the SDK's whole source at --new (not when --sdk is a plain folder): sdk-map.md and the
#                     source files, to read as files
#   wire-decisions.txt  what the move makes you decide, to read first: (1) each call of your code that has no
#                     operation at --new, as your code writes it, with the operations whose doc comment names it
#                     and their inputs; (2) each operation whose error answer can carry the type the call returns
#                     when it succeeds; (3) each SDK enum your code branches on in a switch, with the values that
#                     have no branch and where they go; (4) each field name that is gone from the records and
#                     that your code still reads
#   wire-table-rows.md  one started row of the skill's table for each of those decisions, to copy and finish
#   wire-pending.tsv  the same decisions as a list, for wire-check.sh. Not for you to edit. Once step1-table.md
#                     exists in --out, a later run adds to this list and takes nothing from it.
#   wire-routes.txt   every API route your code calls, one block per method and route with all its places, and
#                     the SDK operation with that route and method; or every operation under the same first path
#                     segment when none has it. An id written out in a route (/payments/pay_1) matches the SDK's
#                     {id}. A route marked "~~" is a string your code joins with others: it may be one piece of a
#                     longer route. Routes that only a --test-project names come last.
#   wire-records.txt  every SDK record those operations send or return that your code reaches by its field names:
#                     the members your code uses (with their type, required-ness and limits, beside your own
#                     declaration), the required members your code has no field for, and the rest by name
#   wire-moved.txt    every field name your code uses that is on none of those records: where the SDK has it at
#                     --new, or that no member has it any more. For one that is gone: the operations whose route
#                     ends in that name, and every line of your code that reads it, views (.cshtml, .razor) too
#   wire-enums.txt    every enum those operations reach, when your code has one of its values as a string: the
#                     values your code has, and the values it does not have
#   wire-optional.txt every member your code uses that the SDK does NOT mark required at --new: on a record you
#                     receive, the API may leave it out and your code gets null with no error. First the ones your
#                     code compares with a value (with ==, !=, Equals, is or a switch, or an enum value it has as
#                     a string), then the rest
#   wire-docs.txt     what the SDK says, in its doc comments, about each of those operations and records, each
#                     member your code uses, and each input and required member of a record you send: where a
#                     change with no build error is often the only place it is written
#   wire-dynamic.txt  the lines of your code that build or read JSON with no attribute to read a field name from
#                     (JObject, JsonNode, JsonElement, an anonymous object): their field names go in wire-names.txt
#   used-files.txt    the SDK files above, each with its reason on a '#' line. Lines already there are kept, so
#                     sdk-upgrade-diff.sh run later with the same --out compares exactly these files.
#
# Runs on Windows, macOS and Linux. Needs bash 3.2 or later, git, awk, find, xargs, sort and tar. On Windows, run
# it with Git's bash, not WSL's. One launch line that picks the right bash on every OS:
#   git -c "alias.sdk-wire-map=! bash '<path>/sdk-wire-map.sh'" sdk-wire-map --sdk ... --new ... --project ...
# Exit codes: 0 done, 2 bad arguments or tools, 3 git failed.
set -euo pipefail

die() { echo "sdk-wire-map: $*" >&2; exit 2; }
gitfail() { echo "sdk-wire-map: $*" >&2; exit 3; }

sdk= new= out= src= api= ext=cs
projects=()
tests=()

while [ $# -gt 0 ]; do
  case "$1" in
    --sdk) sdk=${2:?}; shift 2 ;;
    --new) new=${2:?}; shift 2 ;;
    --project) projects+=("${2:?}"); shift 2 ;;
    --test-project) projects+=("${2:?}"); tests+=("${2:?}"); shift 2 ;;
    --out) out=${2:?}; shift 2 ;;
    --src) src=${2:?}; shift 2 ;;
    --api) api=${2:?}; shift 2 ;;
    --ext) ext=${2:?}; shift 2 ;;
    -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
done

[ -n "$sdk" ] && [ ${#projects[@]} -gt 0 ] || die "--sdk and --project are required (see --help)"
for p in "${projects[@]}"; do [ -d "$p" ] || die "--project is not a folder: $p"; done
for t in git awk find xargs sort tar; do command -v "$t" >/dev/null 2>&1 || die "needs $t"; done

label() {
  local b=${1//\\//}; b=${b%/}; b=${b##*/}
  printf '%s' "${b:-sdk}" | tr -c 'A-Za-z0-9._-' '_'
}
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
lines() { awk 'END { print NR }' "$1"; }

out=${out:-${TMPDIR:-/tmp}/sdk-upgrade-diff-$(label "${new:-$sdk}")}
out=${out//\\//}
mkdir -p "$out"
case "$out" in /*|[A-Za-z]:*) ;; *) out="$(pwd)/$out" ;; esac
wd="$out/.wire"
rm -rf "$wd"; mkdir -p "$wd"

# --- The SDK's source at --new, as a folder ($tree). A git source is exported to <out>/sdk-new. ---
norm_url() { printf '%s' "$1" | tr 'A-Z' 'a-z' | sed -e 's#/*$##' -e 's#\.git$##'; }
repo=
case "$sdk" in
  http://*|https://*|ssh://*|git@*|file://*)
    [ -n "$new" ] || die "--new is required when --sdk is a git URL"
    for d in "$out/sdk-src" "$out/sdk-src-2"; do
      if git -C "$d" rev-parse --git-dir >/dev/null 2>&1; then
        [ "$(norm_url "$(git -C "$d" config --get remote.origin.url || true)")" = "$(norm_url "$sdk")" ] || continue
        git -C "$d" fetch --quiet --tags origin || git -C "$d" fetch --quiet --tags origin || gitfail "git fetch failed in $d"
      else
        # One retry: a dropped connection is common on large clones.
        { rm -rf "$d"; git clone --quiet --no-checkout "$sdk" "$d"; } || { rm -rf "$d"; git clone --quiet --no-checkout "$sdk" "$d"; } \
          || gitfail "git clone of $sdk failed. If you have the SDK's source as a folder, pass it as --sdk <folder> and leave --new out"
      fi
      repo=$d; break
    done
    [ -n "$repo" ] || die "more than two git URLs in $out; pass a new --out" ;;
  *)
    sdk=${sdk//\\//}
    [ -d "$sdk" ] || die "--sdk is not a git URL or a folder: $sdk"
    if [ -n "$new" ]; then
      git -C "$sdk" rev-parse --git-dir >/dev/null 2>&1 || die "--new $new was given, but $sdk is not a git checkout. To read the folder as it is, leave --new out"
      repo=$sdk
    fi ;;
esac
if [ -n "$repo" ]; then
  rev=
  for c in "$new" "v$new" "${new#v}"; do
    if git -C "$repo" rev-parse --verify --quiet "$c^{commit}" >/dev/null; then rev=$c; break; fi
  done
  [ -n "$rev" ] || die "no tag or commit '$new' in $repo (tags: $(git -C "$repo" tag --list | tr '\n' ' ')). To read a folder as it is, pass it as --sdk and leave --new out"
  tree="$out/sdk-new"
  rm -rf "$tree"; mkdir -p "$tree"
  git -C "$repo" archive --format=tar "$rev" | tar -xf - -C "$tree" || gitfail "git archive $rev failed in $repo"
  shown=$rev
else
  tree=${sdk%/}
  shown=${new:-$(label "$sdk")}
fi

# The SDK folder to read: the one folder that has both a Core/ runtime folder and an Api/ folder (APIMatic C#
# SDKs: src/<Name>/), the one under src/ when there are several.
if [ -z "$src" ]; then
  cands=$(cd "$tree" && find . \( -name bin -o -name obj -o -name .git \) -prune -o -type d -name Core -print | while IFS= read -r c; do
            p=${c#./}; p=${p%Core}; p=${p%/}
            if [ -d "$tree/${p:+$p/}Api" ]; then echo "${p:-.}"; fi
          done | sort)
  if [ "$(printf '%s\n' "$cands" | grep -c . || true)" -gt 1 ]; then cands=$(printf '%s\n' "$cands" | grep '^src/' || true); fi
  [ "$(printf '%s\n' "$cands" | grep -c . || true)" = 1 ] || die "cannot tell which SDK folder to read; pass --src (candidates: $(echo ${cands:-none}))"
  src=$cands
else
  src=${src//\\//}; src=${src%/}
fi
if [ "$src" = . ]; then pre=; base=$tree; else pre="$src/"; base="$tree/$src"; fi
[ -d "$base" ] || die "--src is not a folder of the SDK: $src"
api=${api:-${pre}Api}
api=${api//\\//}; api=${api%/}
[ -d "$tree/$api" ] || die "no operation folder $api in the SDK; pass --api"

# --- 1. The SDK: every operation (class, name, method, route, the types it names, its request, result and error
#        types, its doc comment), every member of every record (wire name, name, type, required, limits, and the
#        doc comment of a member with no wire name), the parts of every union, every enum value, the doc comment
#        of every type, and the body type an error type gives each status. ---
cat > "$wd/sdk.awk" <<'AWK'
function captoks(s,   t, n, w, k, r) {
  t = s; gsub(/"[^"]*"/, " ", t); gsub(/[^A-Za-z0-9_]+/, " ", t); n = split(t, w, " "); r = ""
  for (k = 1; k <= n; k++) if (w[k] ~ /^[A-Z]/) r = r " " w[k]
  return r
}
function clean(s) {
  gsub(/<see cref="[^"]*"[ \t]*\/>/, "", s); gsub(/<\/?(c|para|summary|remarks|b|i|code|br|list|item|description)( [^<>]*)?\/?>/, "", s)
  gsub(/&lt;/, "<", s); gsub(/&gt;/, ">", s); gsub(/&amp;/, "\\&", s)
  gsub(/[ \t]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s)
  return s
}
# One line of a doc comment, added to the text kept for the next declaration. D1 separates its lines.
function docline(acc, l) {
  sub(/^[ \t]*\/\/\/ ?/, "", l)
  if (l ~ /<(param|returns|exception|typeparam)[ >]/) return acc
  l = clean(l)
  return (l == "") ? acc : acc (acc == "" ? "" : D1) l
}
function emit_op() {
  if (op != "" && route != "") {
    print "OP\t" rel "\t" cls "\t" op "\t" (verb == "" ? "?" : verb) "\t" route "\t" toks "\t" oreq "\t" ores "\t" oerr
    if (odoc != "") print "ODOC\t" rel "\t" op "\t" odoc
  }
  op = ""; route = ""; verb = ""; toks = ""; oreq = ""; ores = ""; oerr = ""; odoc = ""
}
BEGIN { pfx = ENVIRON["PFX"]; api = ENVIRON["API"] sprintf("%c", 47); QT = sprintf("%c", 34); D1 = sprintf("%c", 1) }
FNR == 1 {
  emit_op(); rel = FILENAME; gsub(/\\/, "/", rel); if (index(rel, pfx) == 1) rel = substr(rel, length(pfx) + 1)
  cls = rel; sub(/.*\//, "", cls); sub(/\.[^.]*$/, "", cls); isapi = (index(rel, api) == 1)
  wire = "-"; attrs = ""; skip = 0; adoc = ""; tdoc = ""; tdone = 0
  print "FILE\t" rel "\t" cls "\t" (isapi ? "api" : "type")
}
{ sub(/\r$/, "") }
# An operation: its doc comment, its declaration, then every line up to the next doc comment or declaration. The
# first string that starts with "/" is its route; HttpMethod.X is its method. Its result is the type it returns,
# its request the type of its first parameter, its error type the one whose ".Response" it passes. The
# ...AsResult twin of an operation is left out.
isapi {
  if ($0 ~ /^[ \t]*\/\/\//) { emit_op(); adoc = docline(adoc, $0); next }
  if ($0 ~ /^[ \t]*public[ \t]/ && $0 !~ /[ \t](class|record|struct|interface|enum)[ \t]/ && match($0, /[A-Za-z_][A-Za-z0-9_]*[ \t]*(<[^<>()]*>)?[ \t]*\(/)) {
    emit_op(); rs = RSTART; rl = RLENGTH; n = substr($0, rs, rl); sub(/[ \t]*(<[^<>()]*>)?[ \t]*\($/, "", n)
    if (n != "public" && n !~ /AsResult$/) {
      op = n; toks = captoks($0); odoc = adoc
      ores = substr($0, 1, rs - 1); sub(/^[ \t]*public[ \t]+/, "", ores); sub(/[ \t]+$/, "", ores)
      while (ores ~ /^(static|virtual|override|async|new|sealed|abstract)[ \t]/) sub(/^[a-z]+[ \t]+/, "", ores)
      if (ores ~ /^(Task|ValueTask)<.*>$/) { sub(/^[A-Za-z]+</, "", ores); sub(/>$/, "", ores) }
      else if (ores ~ /^(Task|ValueTask|void)$/) ores = ""
      oreq = substr($0, rs + rl); oreq = match(oreq, /^[ \t]*[A-Z][A-Za-z0-9_.]*/) ? substr(oreq, RSTART, RLENGTH) : ""; sub(/^[ \t]+/, "", oreq)
    }
    adoc = ""
    next
  }
  if (op != "") {
    toks = toks captoks($0)
    if (route == "" && match($0, /"\/[^"]*"/)) route = substr($0, RSTART + 1, RLENGTH - 2)
    if (verb == "" && match($0, /HttpMethod\.[A-Za-z]+/)) verb = toupper(substr($0, RSTART + 11, RLENGTH - 11))
    # new HttpMethod("PATCH"): a method .NET has no static member for on every target
    if (verb == "" && (hm = index($0, "new HttpMethod(" QT)) > 0) { v = substr($0, hm + 16); sub(/[^A-Za-z].*$/, "", v); verb = toupper(v) }
    if (oerr == "" && match($0, /[A-Za-z_][A-Za-z0-9_]*\.Response[ \t]*[,)]/)) { oerr = substr($0, RSTART, RLENGTH); sub(/\.Response.*$/, "", oerr) }
  }
  if ($0 !~ /^[ \t]*(\[.*)?$/) adoc = ""
  next
}
{
  if ($0 ~ /^[ \t]*\/\/\//) tdoc = docline(tdoc, $0)
  # An error type: the body it reads for each status ("409 => response.Json<T>()").
  if (match($0, /^[ \t]*[0-9]+([ \t]+or[ \t]+[0-9]+)*[ \t]*=>[ \t]*[A-Za-z_.]*Json<.*>\(\)/)) {
    s = substr($0, RSTART, RLENGTH); sub(/^[ \t]+/, "", s); t = s; sub(/[ \t]*=>.*$/, "", s); sub(/^.*Json</, "", t); sub(/>\(\)$/, "", t)
    print "ESTAT\t" rel "\t" cls "\t" s "\t" t
  }
  if ($0 ~ /\[JsonExtensionData\]/) skip = 1
  if (match($0, /\[JsonPropertyName\("[^"]*"\)\]/)) wire = substr($0, RSTART + 19, RLENGTH - 22)
  if ($0 ~ /\[(StringLength|MaxLength|MinLength|Range|RegularExpression|Minimum|Maximum)[^A-Za-z]/) {
    a = $0; sub(/^[ \t]+/, "", a); sub(/[ \t]+$/, "", a); attrs = attrs (attrs == "" ? "" : " ") a
  }
  if ($0 ~ /^[ \t]*(\[|\/\/\/)/ && $0 !~ /public[ \t]/) next
  if (match($0, /public[ \t]+static[ \t]+readonly[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]*=[ \t]*new([ \t]+[A-Za-z_][A-Za-z0-9_.]*)?[ \t]*\(/)) {
    s = $0; sub(/^.*readonly[ \t]+/, "", s); split(s, e, /[ \t=]+/)
    if (e[1] == cls) {
      v = $0; sub(/^.*=[ \t]*new[^(]*\(/, "", v); sub(/\).*$/, "", v); if (substr(v, 1, 1) == QT) v = substr(v, 2); if (substr(v, length(v), 1) == QT) v = substr(v, 1, length(v) - 1)
      print "ENUM\t" rel "\t" cls "\t" e[2] "\t" v
    }
    wire = "-"; attrs = ""; skip = 0; tdoc = ""; next
  }
  d = ""
  if (match($0, /public[ \t][^(=]*[ \t][A-Za-z_][A-Za-z0-9_]*[ \t]*\{[ \t]*get/)) { d = substr($0, RSTART, RLENGTH); sub(/[ \t]*\{[ \t]*get$/, "", d) }
  else if ($0 ~ /^[ \t]*public[ \t][^{;(=]*[ \t][A-Za-z_][A-Za-z0-9_]*[ \t]*$/ && $0 !~ /[ \t](class|record|struct|interface|enum|delegate|event)[ \t]/) { d = $0; sub(/^[ \t]+/, "", d); sub(/[ \t]+$/, "", d) }
  if (d != "") {
    n = split(d, p, /[ \t]+/); name = p[n]; type = d; sub(/[ \t]+[A-Za-z_][A-Za-z0-9_]*$/, "", type); sub(/^public[ \t]+/, "", type)
    req = ""; st = 0
    while (type ~ /^(required|static|virtual|override|new|sealed|abstract)[ \t]/) {
      if (type ~ /^required/) req = "required"
      if (type ~ /^static/) st = 1
      sub(/^[a-z]+[ \t]+/, "", type)
    }
    # The doc comment is kept for a member with no wire name only (a path, query, header or form input): the
    # report prints it beside an operation. The comments of the other members are read by docs.awk.
    if (!st && !skip) print "PROP\t" rel "\t" cls "\t" wire "\t" name "\t" type "\t" req "\t" attrs "\t" (wire == "-" ? tdoc : "")
    wire = "-"; attrs = ""; skip = 0; tdoc = ""; next
  }
  if (!tdone && tdoc != "" && $0 ~ /^[ \t]*public[ \t].*(class|record|struct)[ \t]+[A-Za-z_]/) { print "TDOC\t" rel "\t" tdoc; tdone = 1 }
  if (match($0, /private[ \t]+readonly[ \t]+[^;=]*/)) { t = captoks(substr($0, RSTART, RLENGTH)); if (t != "") print "FIELD\t" rel "\t" cls "\t" t }
  if ($0 !~ /^[ \t]*$/) { wire = "-"; attrs = ""; if ($0 !~ /^[ \t]*\/\/\//) tdoc = "" }
}
END { emit_op() }
AWK
# Paths relative to the SDK's top folder: short arguments, and the paths used-files.txt needs.
if [ "$src" = . ]; then core=./Core; else core="${pre}Core"; fi
( cd "$tree" && find "${src}" \( -path "$core" -o -name bin -o -name obj \) -prune -o -type f -name "*.$ext" -print0 \
  | PFX="./" API="$api" xargs -0 awk -f "$wd/sdk.awk" ) > "$wd/sdk.tsv"
[ "$(grep -c '^OP' "$wd/sdk.tsv" || true)" -gt 0 ] || die "found no operation with a route in $api: this script reads APIMatic C# SDKs (see --help); pass --api if the operation classes are elsewhere"

# --- 2. Your code: every string (for enum values), every string that looks like a path with the HTTP method on
#        its line and the statement it is in, every JSON field name with the property declared under it, every
#        member your code compares with a value, every string constant, and every switch with the values it has
#        a branch for. ---
cat > "$wd/proj.awk" <<'AWK'
function norm(s,   t) {
  t = s; sub(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/[^\/]*/, "", t); sub(/[?#].*$/, "", t); gsub(/\{[^{}]*\}/, "{}", t)
  sub(/^\/+/, "", t); sub(/\/+$/, "", t); t = tolower(t); sub(/^v[0-9]+(\.[0-9]+)*\//, "", t)
  return t
}
# The first character before position i that is not a space or a string prefix, and the first after position i
# that is not a space: a "+" on either side of a string says it is joined with other parts.
function prevc(line, i,   c) { for (i--; i >= 1; i--) { c = substr(line, i, 1); if (c != " " && c != "\t" && c != "@" && c != "$") return c } return "" }
function nextc(line, i, len,   c) { for (i++; i <= len; i++) { c = substr(line, i, 1); if (c != " " && c != "\t") return c } return "" }
# The string literals of one line, into L[1..nl]: "..." with \ escapes, @"..." with "" for a quote. Stops at //.
# J[k] is 1 when string k has a "+" before or after it. CODE is the line without the text of its strings (each one
# is "" or, when it has text, "s") and without its // comment. P[k] is where string k starts in CODE.
function scan(line,   i, len, c, j, s, c2, vb) {
  nl = 0; len = length(line); i = 1; CODE = ""
  while (i <= len) {
    c = substr(line, i, 1)
    if (c == "/" && substr(line, i + 1, 1) == "/") break
    if (c == "'") { i += (substr(line, i + 1, 1) == "\\") ? 4 : 3; CODE = CODE "0"; continue }
    if (c == "\"") {
      vb = (i > 1 && substr(line, i - 1, 1) == "@") || (i > 2 && substr(line, i - 2, 2) == "@$")
      j = i + 1; s = ""
      while (j <= len) {
        c2 = substr(line, j, 1)
        if (vb) { if (c2 == "\"") { if (substr(line, j + 1, 1) == "\"") { s = s "\""; j += 2; continue } break } }
        else { if (c2 == "\\") { s = s substr(line, j + 1, 1); j += 2; continue } if (c2 == "\"") break }
        s = s c2; j++
      }
      L[++nl] = s; P[nl] = length(CODE) + 1; J[nl] = (prevc(line, i) == "+" || nextc(line, j, len) == "+"); CODE = CODE (s == "" ? "\"\"" : "\"s\""); i = j + 1; continue
    }
    CODE = CODE c; i++
  }
}
# The name of the member an operand reads: PaymentMethodId for "p.Source?.PaymentMethodId". "" when it is a call.
function member(s) { gsub(/[ \t!?()]/, "", s); sub(/.*\./, "", s); return (s ~ /^[A-Za-z_][A-Za-z0-9_]*$/) ? s : "" }
function isempty(s) { gsub(/[ \t()]/, "", s); return s ~ /^(null|default|""|[Ss]tring\.Empty)$/ }
function cmp(name) { if (name != "") print "CMP\t" name "\t" rel ":" FNR }
# The members a line compares with something, by ==, !=, Equals or "is". A check that only asks whether the member
# is empty (== null, == "", == string.Empty, is null, is not null) is not one: that code already handles a missing
# value. A switch on a member is found by sw_line().
function compares(code,   s, l, r, a, n, w, k) {
  s = code
  while (match(s, /[=!]=/)) {
    l = substr(s, 1, RSTART - 1); r = substr(s, RSTART + 2); s = r
    a = match(l, /[A-Za-z0-9_"][A-Za-z0-9_"?.!]*[ \t)]*$/) ? substr(l, RSTART) : ""
    r = match(r, /^[ \t(!]*[A-Za-z0-9_"][A-Za-z0-9_"?.!]*\(?/) ? substr(r, 1, RLENGTH) : ""
    if (!isempty(r)) cmp(member(a))
    if (!isempty(a) && r !~ /[A-Za-z0-9_]\($/) cmp(member(r))
  }
  s = code
  while (match(s, /(^|[^A-Za-z0-9_])Equals[ \t]*\(/)) {
    l = substr(s, 1, RSTART); r = substr(s, RSTART + RLENGTH); s = r
    n = split(r, w, ","); sub(/\).*/, "", w[1]); sub(/\).*/, "", w[2])
    if (l ~ /\.$/ && l !~ /([Ss]tring|[Oo]bject|Comparer[A-Za-z.]*)\.$/) {          # x.Member.Equals(y)
      a = match(l, /[A-Za-z0-9_][A-Za-z0-9_?.!]*$/) ? substr(l, RSTART) : ""; sub(/[?!]*\.$/, "", a)
      if (!isempty(w[1])) { cmp(member(a)); cmp(member(w[1])) }
    } else if (n > 1) { if (!isempty(w[2])) cmp(member(w[1])); if (!isempty(w[1])) cmp(member(w[2])) }   # string.Equals(x, y)
  }
  # x.Member is "value", is not "value", is 3, is Statuses.Done. Not "is null", "is { }" or a type test.
  s = code
  while (match(s, /[A-Za-z0-9_?.!]+[ \t]+is[ \t]+(not[ \t]+)?/)) {
    l = substr(s, RSTART, RLENGTH); r = substr(s, RSTART + RLENGTH); s = r
    sub(/[ \t]+is[ \t]+(not[ \t]+)?$/, "", l)
    if (index(l, ".") && r ~ /^("|[0-9]|[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z_])/) cmp(member(l))
  }
}
# --- Switches. A stack of the switches that are open: a switch statement ("switch (x)") or a switch expression
# ("x switch"). For each one: where it is, what it switches on, where its default is, and the values it has a
# branch for, as string literals ("s") and as constants named Class.Name ("c"). One SW row when it closes. ---
function sw_push(kind, subj) {
  nsw++; swloc[nsw] = rel ":" FNR; swkind[nsw] = kind; swsubj[nsw] = subj
  swwait[nsw] = 1; swd[nsw] = 0; swdef[nsw] = "-"; swlab[nsw] = ""; swage[nsw] = 0
}
function sw_pop() { print "SW\t" swloc[nsw] "\t" swkind[nsw] "\t" swsubj[nsw] "\t" swdef[nsw] "\t" swlab[nsw]; nsw-- }
# The braces of a piece of code, for the innermost open switch: its own "{" opens it, the "}" that closes that one
# ends it.
function sw_braces(seg,   i, n, c) {
  n = length(seg)
  for (i = 1; i <= n && nsw > 0; i++) {
    c = substr(seg, i, 1)
    if (c == "{") { if (swwait[nsw]) { swwait[nsw] = 0; swd[nsw] = 1 } else swd[nsw]++ }
    else if (c == "}" && !swwait[nsw]) { if (--swd[nsw] == 0) sw_pop() }
  }
}
# The values a case or an arm names: the strings that start before position upto of CODE, and the constants
# (Class.Name) in pat.
function sw_labels(pat, upto,   k, s, q, n, w) {
  for (k = 1; k <= nl; k++) if (P[k] < upto && L[k] != "" && index(L[k], "\t") == 0) swlab[nsw] = swlab[nsw] D1 "s" D2 L[k]
  s = pat; sub(/[ \t]when[ \t].*$/, "", s)
  while (match(s, /[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)+/)) {
    q = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
    n = split(q, w, "."); swlab[nsw] = swlab[nsw] D1 "c" D2 w[n - 1] "." w[n]
  }
}
function sw_line(code,   t, p, kp, before, after, subj, kind) {
  # A line at the depth of the innermost switch's cases or arms.
  if (nsw > 0 && !swwait[nsw] && swd[nsw] == 1) {
    t = code; sub(/^[ \t]+/, "", t); sub(/[ \t]+$/, "", t)
    if (swkind[nsw] == "stmt") {
      if (t ~ /^default[ \t]*:/) swdef[nsw] = rel ":" FNR
      else if (t ~ /^case[ \t(]/) {
        p = (t ~ /:$/) ? 0 : index(code, ":"); if (p == 0) p = length(code) + 1
        sw_labels(substr(code, 1, p - 1), p)
      }
    } else {
      p = index(code, "=>")
      if (p > 0) {
        t = substr(code, 1, p - 1); gsub(/[ \t]/, "", t)
        if (t == "_") swdef[nsw] = rel ":" FNR
        else sw_labels(substr(code, 1, p - 1), p)
      } else if (t ~ /^("|or[ \t])/ || t ~ /[ \t]or$/) sw_labels(code, length(code) + 1)      # a pattern that goes on over lines
    }
  }
  if (nsw > 0 && swwait[nsw] && ++swage[nsw] > 3) nsw--      # no "{" followed: not a switch block
  kp = match(code, /(^|[^A-Za-z0-9_])switch([^A-Za-z0-9_]|$)/) ? RSTART + (substr(code, RSTART, 6) == "switch" ? 0 : 1) : 0
  if (!kp) { sw_braces(code); return }
  before = substr(code, 1, kp - 1); after = substr(code, kp + 6)
  sw_braces(before)
  t = after; sub(/^[ \t]+/, "", t)
  if (substr(t, 1, 1) == "(") { kind = "stmt"; subj = substr(t, 2); sub(/\)[^)]*$/, "", subj) }
  else { kind = "expr"; subj = match(before, /[A-Za-z0-9_?.!\]\[()]+[ \t]*$/) ? substr(before, RSTART) : "" }
  gsub(/[ \t]+/, " ", subj); sub(/^ /, "", subj); sub(/ $/, "", subj)
  if (index(subj, ".")) cmp(member(subj))
  sw_push(kind, subj)
  sw_braces(after)
}
# --- The statement a route is in: from the line after the last statement end before it, to the line that ends it.
# One STMT row for each place of a route, so the report can show a call as your code writes it. ---
function st_end(l) { sub(/[ \t]+$/, "", l); return l ~ /[;{}]$/ }
function st_start(   s, t) {
  s = FNR
  while (s > 1 && s > FNR - 6 && ((s - 1) in hist)) {
    t = hist[s - 1]
    if (t ~ /^[ \t]*$/ || t ~ /^[ \t]*(\/\/|\[)/ || st_end(t)) break
    s--
  }
  sttext = ""; for (; s <= FNR; s++) sttext = sttext (sttext == "" ? "" : D1) hist[s]
  stlocs = " " rel ":" FNR " "; stopen = 1; stn = 0
}
function st_close(   n, w, k) {
  if (!stopen) return
  gsub(/\t/, "    ", sttext); n = split(stlocs, w, " ")
  for (k = 1; k <= n; k++) if (w[k] != "") print "STMT\t" w[k] "\t" sttext
  stopen = 0
}
BEGIN {
  pfx = ENVIRON["PFX"]; base = ENVIRON["BASE"]; QT = sprintf("%c", 34); D1 = sprintf("%c", 1); D2 = sprintf("%c", 2)
  # [JsonProperty("x")], [JsonPropertyName("x")], [JsonProperty(PropertyName = "x")], [DataMember(Name = "x")]
  attr_re = "(JsonProperty|JsonPropertyName|DataMember)[ \t]*\\([ \t]*((PropertyName|Name)[ \t]*=[ \t]*)?" QT "[^" QT "]*" QT
}
FNR == 1 {
  if (pend != "") print "WIRE\t" pend "\t" pendloc "\t?"
  st_close(); while (nsw > 0) sw_pop()
  rel = FILENAME; gsub(/\\/, "/", rel); if (index(rel, pfx) == 1) rel = base substr(rel, length(pfx) + 1)
  pend = ""; pendn = 0; curcls = ""; split("", hist)
}
{ sub(/\r$/, "") }
{
  line = $0
  hist[FNR] = line; if ((FNR - 8) in hist) delete hist[FNR - 8]
  if (stopen) { sttext = sttext D1 line; if (st_end(line) || ++stn >= 12) st_close() }
  # The class a line is in, by the last class, record or struct declared above it: for the class of a constant.
  if (line !~ /^[ \t]*\/\// && match(line, /(^|[ \t])(class|record|struct)[ \t]+[A-Za-z_][A-Za-z0-9_]*/)) { curcls = substr(line, RSTART, RLENGTH); sub(/^.*[ \t]/, "", curcls) }
  decl = ""
  if (match(line, /public[ \t][^(=]*[ \t][A-Za-z_][A-Za-z0-9_]*[ \t]*\{[ \t]*get/)) {
    decl = substr(line, RSTART, RLENGTH); sub(/[ \t]*\{[ \t]*get$/, "", decl); sub(/^public[ \t]+/, "", decl)
  }
  if (match(line, attr_re)) {
    w = substr(line, RSTART, RLENGTH); w = substr(w, index(w, QT) + 1); w = substr(w, 1, length(w) - 1)
    if (pend != "") print "WIRE\t" pend "\t" pendloc "\t?"
    pend = w; pendloc = rel ":" FNR; pendn = 0
  }
  if (pend != "") {
    if (decl != "") { print "WIRE\t" pend "\t" pendloc "\t" decl; pend = "" }
    else if (++pendn > 4) { print "WIRE\t" pend "\t" pendloc "\t?"; pend = "" }
  }
  # JSON built or read with no attribute on a property: the script cannot read a field name from these lines.
  if (line !~ /^[ \t]*\/\// && (line ~ /(JObject|JArray|JToken|JsonObject|JsonNode|JsonDocument|JsonElement|Utf8JsonWriter|SelectToken|GetProperty[ \t]*\()/ \
      || line ~ /(Serialize|SerializeObject|JsonContent\.Create|AsJsonAsync)[^;]*new[ \t]*(\{|$)/)) {
    t = line; gsub(/\t/, " ", t); sub(/^ +/, "", t); print "DYN\t" rel ":" FNR "\t" t
  }
  scanned = 0
  if (nsw > 0 || line ~ /[=!]=|Equals[ \t]*\(|[ \t]is[ \t]|switch/) {
    scan(line); scanned = 1
    if (line ~ /[=!]=|Equals[ \t]*\(|[ \t]is[ \t]/) compares(CODE)
    if (nsw > 0 || CODE ~ /switch/) sw_line(CODE)
  }
  if (index(line, "\"") == 0) next
  if (!scanned) scan(line)
  # A string constant: its class, its name and its value, for a switch that names the constant.
  if (nl > 0 && L[1] != "" && index(L[1], "\t") == 0 && match(CODE, /(const|static[ \t]+readonly)[ \t]+string[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]*=[ \t]*"/)) {
    t = substr(CODE, RSTART, RLENGTH); sub(/[ \t]*=[ \t]*"$/, "", t); sub(/^.*[ \t]/, "", t)
    print "CONST\t" curcls "\t" t "\t" L[1]
  }
  verb = "?"
  if (match(line, /HttpMethod\.(Get|Post|Put|Patch|Delete|Head|Options)/)) verb = toupper(substr(line, RSTART + 11, RLENGTH - 11))
  # client.GetAsync(...), and a wrapper of your own with no "." before it: GetAsync<List<Thing>>(credentials, ...)
  else if (match(line, /(^|[^A-Za-z0-9_])(Get|Post|Put|Patch|Delete)(AsJson|FromJson|String|Stream|ByteArray)?Async[ \t]*(<[^()]*>)?[ \t]*\(/)) {
    v = substr(line, RSTART, RLENGTH); sub(/^[^A-Za-z]+/, "", v); sub(/(AsJson|FromJson|String|Stream|ByteArray)?Async.*$/, "", v); verb = toupper(v)
  }
  for (k = 1; k <= nl; k++) {
    s = L[k]; if (s == "" || index(s, "\t")) continue
    if (length(s) <= 80) print "STR\t" s
    if (index(s, "/") == 0) {
      # One path segment with no "/", passed as an argument ("payment-methods"): a route only when the SDK has
      # exactly this route. The report checks that, so a word that is not a route of the API is never listed. An
      # attribute line ([JsonPropertyName("cards")]) is a field name, not a call.
      if (s ~ /^[a-z][a-z0-9._-]*$/ && line !~ /^[ \t]*\[/ && index(line, "(\"" s "\"") + index(line, ", \"" s "\"") > 0) print "RT1\t" rel ":" FNR "\t" verb "\t" s
      continue
    }
    n1 = norm(s)
    if (n1 == "" || n1 !~ /[a-z]/ || n1 !~ /^[a-z0-9{}._:-]+(\/[a-z0-9{}._:-]+)*$/) continue
    print "RT\t" rel ":" FNR "\t" verb "\t" s "\t" n1 "\t" ((J[k] || s ~ /\/$/) ? "J" : "")
    if (!stopen) { st_start(); if (st_end(line)) st_close() }
    else if (index(stlocs, " " rel ":" FNR " ") == 0) stlocs = stlocs rel ":" FNR " "
  }
}
END { if (pend != "") print "WIRE\t" pend "\t" pendloc "\t?"; st_close(); while (nsw > 0) sw_pop() }
AWK
: > "$wd/proj.tsv"
for p in "${projects[@]}"; do
  p=${p//\\//}; p=${p%/}
  ( cd "$p" && find . \( -name bin -o -name obj -o -name .git -o -name node_modules \) -prune -o -type f -name "*.$ext" -print0 \
    | PFX="./" BASE="${p##*/}/" xargs -0 awk -f "$wd/proj.awk" ) >> "$wd/proj.tsv"
done
# What you listed yourself, for code the script cannot read.
for f in wire-names.txt wire-values.txt wire-routes-in.txt wire-routes-ignore.txt; do
  [ -f "$out/$f" ] || continue
  awk -v f="$f" '{ sub(/\r$/, ""); sub(/^[ \t]+/, ""); sub(/[ \t]+$/, "") } !NF || /^#/ { next }
    f == "wire-names.txt" { print "WIRE\t" $0 "\t" f "\t?" }
    f == "wire-values.txt" { print "STR\t" $0 }
    f == "wire-routes-ignore.txt" { print "IGN\t" $0 }
    f == "wire-routes-in.txt" { if (NF < 2) { print "sdk-wire-map: " f " line " NR " is not \"<METHOD> <route>\": " $0 | "cat 1>&2"; next }
      print "RT\t" f ":" NR "\t" toupper($1) "\t" $2 "\t" }' "$out/$f" >> "$wd/proj.tsv"
done

# The lines of your code that read a property of yours that carries a JSON field: source files and views
# (.cshtml, .razor). The report lists them for a field that is gone from the records.
cat > "$wd/uses.awk" <<'AWK'
BEGIN { FS = "\t"; pfx = ENVIRON["PFX"]; base = ENVIRON["BASE"] }
FILENAME == ARGV[1] { if ($1 == "WIRE" && $4 != "" && $4 != "?") { n = $4; sub(/.*[ \t]/, "", n); want[n] = 1 } next }
FNR == 1 { rel = FILENAME; gsub(/\\/, "/", rel); if (index(rel, pfx) == 1) rel = base substr(rel, length(pfx) + 1) }
/^[ \t]*(\/\/|@\*)/ { next }
{
  s = $0
  while (match(s, /\.[A-Za-z_][A-Za-z0-9_]*/)) {
    n = substr(s, RSTART + 1, RLENGTH - 1); s = substr(s, RSTART + RLENGTH)
    if ((n in want) && s !~ /^[ \t]*\(/ && last[n] != rel ":" FNR) { last[n] = rel ":" FNR; print "USE\t" n "\t" rel ":" FNR }
  }
}
AWK
: > "$wd/uses.tsv"
for p in "${projects[@]}"; do
  p=${p//\\//}; p=${p%/}
  ( cd "$p" && find . \( -name bin -o -name obj -o -name .git -o -name node_modules \) -prune -o -type f \( -name "*.$ext" -o -name "*.cshtml" -o -name "*.razor" \) -print0 \
    | PFX="./" BASE="${p##*/}/" xargs -0 awk -f "$wd/uses.awk" "$wd/proj.tsv" ) >> "$wd/uses.tsv"
done
# The test projects, by the name their places start with.
tests_env=
for t in ${tests[@]+"${tests[@]}"}; do
  t=${t//\\//}; t=${t%/}
  tests_env="$tests_env${t##*/}/
"
done

# --- 3. Match them, and write the files. ---
cat > "$wd/report.awk" <<'AWK'
function norm(s,   t) {
  t = s; sub(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/[^\/]*/, "", t); sub(/[?#].*$/, "", t); gsub(/\{[^{}]*\}/, "{}", t)
  sub(/^\/+/, "", t); sub(/\/+$/, "", t); t = tolower(t); sub(/^v[0-9]+(\.[0-9]+)*\//, "", t)
  return t
}
function bn(p,   b) { b = p; sub(/.*\//, "", b); sub(/\.[^.]*$/, "", b); return b }
function typetoks(s,   t, n, w, k, r) {
  t = s; gsub(/[^A-Za-z0-9_]+/, " ", t); n = split(t, w, " "); r = ""
  for (k = 1; k <= n; k++) if (w[k] ~ /^[A-Z]/) r = r " " w[k]
  return r
}
function addused(path, why) { if (!(path in usedwhy)) { usedwhy[path] = why; usedorder[++nused] = path } }
# The values of the enum types a member's type names that your code has as strings, quoted and comma-separated.
function enumhave(type,   n, w, k, m, fs, j, fl, i, r) {
  r = ""; n = split(typetoks(type), w, " ")
  for (k = 1; k <= n; k++) if (w[k] in byname) {
    m = split(substr(byname[w[k]], 2), fs, SUBSEP)
    for (j = 1; j <= m; j++) {
      fl = fs[j]; if (!(fl in etype)) continue
      for (i = 1; i <= ne[fl]; i++) if (ev[fl, i] in str) r = r (r == "" ? "" : ", ") "\"" ev[fl, i] "\""
    }
  }
  return r
}
# Where your code compares its own property for this wire name. By the property's name only: another class of yours
# that has a property of the same name counts too.
function comparedat(wire,   n, w, k, r) {
  r = ""; n = split(owns[wire], w, " ")
  for (k = 1; k <= n; k++) if (w[k] in cloc) r = r (r == "" ? "" : "; ") cloc[w[k]]
  return r
}
# Queues the files the tokens name. B: the walk through members your code uses. A: everything the operations reach.
function enq(tokens, why, depth, which,   n, w, k, m, fs, j, fl) {
  n = split(tokens, w, " ")
  for (k = 1; k <= n; k++) if (w[k] in byname) {
    m = split(substr(byname[w[k]], 2), fs, SUBSEP)
    for (j = 1; j <= m; j++) {
      fl = fs[j]
      if (which == "B") { if (!(fl in seenB)) { seenB[fl] = why; qB[++nqB] = fl; dB[fl] = depth } }
      else if (!(fl in seenA)) { seenA[fl] = 1; qA[++nqA] = fl }
    }
  }
}
function istest(loc,   k) { for (k = 1; k <= ntests; k++) if (index(loc, tests[k]) == 1) return 1; return 0 }
function lastseg(k,   n, a, i) { n = split(k, a, "/"); for (i = n; i >= 1; i--) if (a[i] != "{}") return a[i]; return "" }
function flat(s) { s = tolower(s); gsub(/[-_]/, "", s); return s }
# A route of yours that is not the text of any SDK route: a "{}" of an SDK route matches any one segment of yours
# (an id your code or a test wrote out: /payments/pay_1). Of the SDK routes that fit, the one with the most
# segments that are the same text. WILDEX is set to the segment that was read as an id.
function wild(k,   n, a, t, m, b, i, ok, lit, ex, best, bestlit) {
  n = split(k, a, "/"); best = ""; bestlit = 0; WILDEX = ""
  for (t in byroute) {
    m = split(t, b, "/"); if (m != n) continue
    ok = 1; lit = 0; ex = ""
    for (i = 1; i <= n && ok; i++) {
      if (b[i] == a[i]) { if (b[i] != "{}") lit++ }
      else if (b[i] == "{}") ex = a[i]
      else ok = 0
    }
    if (ok && lit > 0 && (lit > bestlit || (lit == bestlit && t < best))) { best = t; bestlit = lit; WILDEX = ex }
  }
  return best
}
# The group of a route of your code with no SDK route, of this method, that the route k fits when a "{}" of that
# group's route matches any one segment of k. 0 when there is none.
function fits(k, v,   n, a, g, m, b, i, ok) {
  n = split(k, a, "/")
  for (g = 1; g <= ng; g++) {
    if (ghit[g] != "" || gverb[g] != v) continue
    m = split(gkey[g], b, "/"); if (m != n) continue
    ok = 1; WILDEX = ""
    for (i = 1; i <= n && ok; i++) { if (b[i] == a[i]) continue; if (b[i] == "{}") WILDEX = a[i]; else ok = 0 }
    if (ok) return g
  }
  return 0
}
# "file:12", "file:40", "other:7"  ->  "file: 12, 40; other: 7"
function locs(list,   n, a, i, p, l, np, order, lines, r) {
  n = split(substr(list, 2), a, SUBSEP); np = 0; r = ""
  for (i = 1; i <= n; i++) {
    p = a[i]; l = a[i]; sub(/:[0-9]+$/, "", p); sub(/^.*:/, "", l)
    if (!(p in lines)) { order[++np] = p; lines[p] = l } else lines[p] = lines[p] ", " l
  }
  for (i = 1; i <= np; i++) r = r (r == "" ? "" : "; ") order[i] ": " lines[order[i]]
  return r
}
# How many of the places are in a view.
function inviews(list,   n, a, i, c) { n = split(substr(list, 2), a, SUBSEP); c = 0; for (i = 1; i <= n; i++) if (a[i] ~ /\.(cshtml|razor):[0-9]+$/) c++; return c }
# A doc comment, one line of it per line.
function putdoc(text, f, ind,   n, a, i) { n = split(text, a, D1); for (i = 1; i <= n; i++) print ind a[i] > f }
# A statement of your code, with the indent its lines share taken off.
function putstmt(text, f, ind,   n, a, i, m, t) {
  n = split(text, a, D1); m = -1
  for (i = 1; i <= n; i++) { if (a[i] ~ /^ *$/) continue; t = a[i]; sub(/[^ ].*$/, "", t); if (m < 0 || length(t) < m) m = length(t) }
  for (i = 1; i <= n; i++) if (a[i] !~ /^ *$/) print ind substr(a[i], m + 1) > f
}
# The inputs of an operation: the members of its request record, each with what the SDK says about it.
function putinputs(o, f,   n, fs, j, fl, i) {
  if (oreq[o] == "" || !(oreq[o] in byname)) return
  n = split(substr(byname[oreq[o]], 2), fs, SUBSEP)
  for (j = 1; j <= n; j++) {
    fl = fs[j]; if (np[fl] == 0) continue
    print "       its inputs (" bn(fl) "):" > f
    for (i = 1; i <= np[fl]; i++) {
      print "         " pn[fl, i] " : " pt[fl, i] (pr[fl, i] != "" ? "   required" : "") (pa[fl, i] != "" ? "   " pa[fl, i] : "") > f
      if (pd[fl, i] != "") putdoc(pd[fl, i], f, "             ")
    }
  }
}
# The record names among the parts of a union, comma-separated.
function parts(toks,   n, w, k, r, seen) {
  n = split(toks, w, " "); r = ""
  for (k = 1; k <= n; k++) if ((w[k] in byname) && !(w[k] in seen)) { seen[w[k]] = 1; r = r (r == "" ? "" : ", ") w[k] }
  return r
}
# One decision: a line for wire-check.sh, and a started row of the skill's table.
function decide(kind, key, x1, x2, old, nw, back, act, src) {
  print kind "\t" key "\t" x1 "\t" x2 > (WD SL "pending.tsv")
  print "| " key (kind == "route" ? ": FILL IN the value (one row for each value the call sends)" : "") " | " old " | " nw " | - | " back " | " act " | " src " |" > (WD SL "rows.md")
  ndec++
}
# One block of wire-routes.txt: a method and a route, every place that has it, and the SDK's operation.
function putgroup(g, f, testonly,   i, n, os, j, o, same, c, hit, v, addops, fs) {
  hit = ghit[g]; v = gverb[g]; fs = gfs[g]
  print "=== " v " /" gkey[g] > f
  for (i = 1; i <= gnc[g]; i++) {
    print "  your code: " gcr[g, i] "   (" gcl[g, i] ")" (((g, i) in gcw) ? "   \"" gcw[g, i] "\" is read as an id" : "") > f
    if (gcj[g, i]) {
      njoin++
      print "  ~~ your code joins this string with others, or it ends with \"/\": it may be one piece of a longer route." > f
      print "     If it is, write the whole route in wire-routes-in.txt and this piece in wire-routes-ignore.txt, and run again." > f
    }
  }
  if (gnt[g] > 0) print "  " (testonly ? "tests" : "tests that expect it") " (" gnt[g] "): " locs(gtl[g]) (gtw[g] != "" ? "   \"" gtw[g] "\" is read as an id" : "") > f
  # A route that only tests name, with no method on its line, names no operation: your code decides what is called.
  addops = !(testonly && v == "?")
  if (hit != "") {
    n = split(substr(byroute[hit], 2), os, " "); same = 0
    for (j = 1; j <= n; j++) if (overb[os[j]] == v) same++
    for (j = 1; j <= n; j++) {
      o = os[j]; if (same && overb[o] != v) continue
      print "  -> " ocls[o] "." oname[o] "   " overb[o] " " oroute[o] "   (" ofile[o] ")" > f
      if (addops && !(o in mop)) { mop[o] = 1; morder[++nm] = o }
    }
    if (!same && v != "?") print "  !! no operation on this route uses " v " at " newv ": the ones above are the candidates" > f
    if (!same && v == "?") print (addops ? "  (the script could not tell your HTTP method on that line: pick the operation by its method)" : "  (no HTTP method on these test lines: they name no operation for the other files)") > f
    if (!testonly) matched++
  } else {
    print "  -> NO operation at " newv " has this route. That alone does not say the API dropped it: the string may be" > f
    print "     a piece of a longer route, the SDK may not cover this endpoint, or the new API version removed it" > f
    print "     (skill step 2, check B1 says how to tell). Operations under \"" fs "\":" > f
    if (fs in listed) print "       (listed above, under " listed[fs] ")" > f
    else {
      listed[fs] = "=== " v " /" gkey[g]; c = 0
      for (o = 1; o <= nop; o++) if (ofirst[o] == fs) { c++; print "       " ocls[o] "." oname[o] "   " overb[o] " " oroute[o] > f }
      if (c == 0) print "       (none starts with it; it appears inside other routes: search sdk-map.md for \"" fs "\")" > f
    }
    if (!testonly) { unmatched++; noopg[++nnoop] = g; print "     wire-decisions.txt, part 1, has this call as your code writes it, and the operations that name it." > f }
  }
  print "" > f
}
BEGIN {
  FS = "\t"; newv = ENVIRON["NEWV"]; O = ENVIRON["OUT"]; WD = ENVIRON["WD"]; SL = sprintf("%c", 47)
  D1 = sprintf("%c", 1); D2 = sprintf("%c", 2)
  ntests = split(ENVIRON["TESTS"], tests, "\n"); while (ntests > 0 && tests[ntests] == "") ntests--
}
FILENAME == ARGV[1] {
  if ($1 == "FILE") { if ($4 != "api") byname[$3] = byname[$3] SUBSEP $2 }
  else if ($1 == "OP") {
    nop++; ofile[nop] = $2; ocls[nop] = $3; oname[nop] = $4; overb[nop] = $5; oroute[nop] = $6; otoks[nop] = $7
    oreq[nop] = $8; ores[nop] = $9; oerr[nop] = $10; opidx[$2, $4] = nop
    k = norm($6); byroute[k] = byroute[k] " " nop; ns = split(k, sg, "/"); first = ""
    for (i = 1; i <= ns; i++) if (sg[i] != "{}") { seg[sg[i]] = 1; if (first == "") first = sg[i] }
    ofirst[nop] = first; olast[nop] = flat(lastseg(k))
  }
  else if ($1 == "ODOC") { if (($2, $3) in opidx) odoc[opidx[$2, $3]] = $4 }
  else if ($1 == "PROP") {
    i = ++np[$2]; pw[$2, i] = $4; pn[$2, i] = $5; pt[$2, i] = $6; pr[$2, i] = $7; pa[$2, i] = $8; pd[$2, i] = $9
    if ($4 != "-") wown[$4] = wown[$4] SUBSEP $2 SUBSEP i
  }
  else if ($1 == "FIELD") ftok[$2] = ftok[$2] " " $4
  else if ($1 == "ENUM") { i = ++ne[$2]; ev[$2, i] = $5; em[$2, i] = $4; if (!($2 in etype)) { etype[$2] = $3; eorder[++nenum] = $2 } }
  else if ($1 == "TDOC") tdoc[$2] = $3
  else if ($1 == "ESTAT") { i = ++nes[$3]; ess[$3, i] = $4; est[$3, i] = $5 }
  next
}
{
  if ($1 == "STR") str[$2] = 1
  else if ($1 == "RT" || ($1 == "RT1" && (norm($4) in byroute))) {
    key = $2 SUBSEP $4
    if (!(key in rtseen)) { rtseen[key] = 1; nrt++; rloc[nrt] = $2; rverb[nrt] = $3; rraw[nrt] = $4; rnorm[nrt] = ($5 != "") ? $5 : norm($4); rjoin[nrt] = ($6 == "J") }
  }
  else if ($1 == "IGN") ign[$2] = 1
  else if ($1 == "DYN") { ndyn++; dloc[ndyn] = $2; dtxt[ndyn] = $3 }
  else if ($1 == "CMP") { if (cn[$2]++ < 3) cloc[$2] = cloc[$2] (cloc[$2] == "" ? "" : "; ") $3; else if (cn[$2] == 4) cloc[$2] = cloc[$2] "; ..." }
  else if ($1 == "WIRE") {
    # The names your own properties have for this wire name: a comparison in your code uses that name.
    if ($4 != "" && $4 != "?") { own = $4; sub(/.*[ \t]/, "", own); if (!(($2, own) in ownseen)) { ownseen[$2, own] = 1; owns[$2] = owns[$2] " " own } }
    if (!($2 in pwire)) { pwire[$2] = 0; worder[++nw] = $2 }
    if (pwire[$2]++ < 3) pwdecl[$2] = pwdecl[$2] (pwdecl[$2] == "" ? "" : "; ") ($4 == "?" ? "" : $4 " ") "(" $3 ")"
    else if (pwire[$2] == 4) pwdecl[$2] = pwdecl[$2] "; ..."
  }
  # A string constant of yours, by Class.Name and by Name alone (D1 when two classes give the name two values).
  else if ($1 == "CONST") { cval[$2 "." $3] = $4; cbyname[$3] = (($3 in cbyname) && cbyname[$3] != $4) ? D1 : $4; cgrp[$2] = cgrp[$2] SUBSEP $4 }
  else if ($1 == "SW") { if (!istest($2)) { nsw++; sloc[nsw] = $2; skind[nsw] = $3; ssubj[nsw] = $4; sdef[nsw] = $5; slab[nsw] = $6 } }
  else if ($1 == "STMT") stmt[$2] = $3
  else if ($1 == "USE") {
    if (istest($3)) { utn[$2]++; utl[$2] = utl[$2] SUBSEP $3 }
    else { ucn[$2]++; ucl[$2] = ucl[$2] SUBSEP $3 }
  }
}
END {
  printf "" > (WD SL "pending.tsv"); printf "" > (WD SL "rows.md")
  # Routes: one group for each method and route. A route of yours takes the SDK route it matches as its name, so
  # that "payments/{Escape(id)}" in your code and "/v1/payments/pay_1" in a test are one group.
  f = O SL "wire-routes.txt"; printf "" > f
  for (pass = 0; pass <= 1; pass++) for (r = 1; r <= nrt; r++) {
    if (istest(rloc[r]) != pass) continue
    k = rnorm[r]; k2 = k; sub(/^\{\}\//, "", k2)
    hit = (k in byroute) ? k : ((k2 in byroute) ? k2 : ""); wex = ""
    if (hit == "") { hit = wild(k); if (hit == "") hit = wild(k2); wex = WILDEX }
    split(k2, sg, "/"); fs = (sg[1] == "{}") ? sg[2] : sg[1]
    if (hit == "" && !(fs in seg)) continue
    if ((rraw[r] in ign) || (rloc[r] in ign)) { nign++; continue }
    nshown++
    gk = rverb[r] SUBSEP (hit != "" ? hit : k2)
    # A route with no SDK route and an id written out (/payments/pay_1/reversals) joins the route above that it fits.
    if (hit == "" && !(gk in gidx)) { g = fits(k2, rverb[r]); if (g) { gk = rverb[r] SUBSEP gkey[g]; wex = WILDEX } }
    if (!(gk in gidx)) { gidx[gk] = ++ng; gverb[ng] = rverb[r]; ghit[ng] = hit; gkey[ng] = (hit != "" ? hit : k2); gfs[ng] = fs }
    g = gidx[gk]
    if (pass) { gnt[g]++; gtl[g] = gtl[g] SUBSEP rloc[r]; if (wex != "" && gtw[g] == "") gtw[g] = wex }
    else { i = ++gnc[g]; gcl[g, i] = rloc[r]; gcr[g, i] = rraw[r]; gcj[g, i] = rjoin[r]; if (wex != "") gcw[g, i] = wex }
  }
  for (g = 1; g <= ng; g++) if (gnc[g] > 0) { ngmain++; putgroup(g, f, 0) }
  for (g = 1; g <= ng; g++) if (!(gnc[g] > 0)) {
    if (!ngtest++) {
      print "--- Test expectations to update. The routes below are named only in your test projects (--test-project)." > f
      print "--- They say what the tests expect your code to send; they are not calls your code makes." > f
      print "" > f
    }
    putgroup(g, f, 1)
  }
  # B: from each matched operation, through the members whose wire name your code uses. A: everything they reach.
  for (q = 1; q <= nm; q++) {
    o = morder[q]
    print "O\t" ofile[o] "\t" oname[o] "\t" ocls[o] > (WD SL "docwant.tsv")
    addused(ofile[o], "operation whose route your code calls: " ocls[o] "." oname[o])
    enq(otoks[o], "request, response or error of " ocls[o] "." oname[o], 1, "B"); enq(otoks[o], "", 1, "A")
  }
  for (h = 1; h <= nqB; h++) {
    fl = qB[h]; d = dB[fl]; addused(fl, seenB[fl])
    if (fl in etype) continue
    for (i = 1; i <= np[fl]; i++) {
      w = pw[fl, i]
      if (w == "-" || (w in pwire)) {
        if (w != "-") seenw[w] = 1
        if (d < 10) enq(typetoks(pt[fl, i]), "reached through " bn(fl) "." pn[fl, i], d + 1, "B")
      }
    }
    if ((fl in ftok) && d < 10) enq(ftok[fl], "a variant or part of " bn(fl), d + 1, "B")
  }
  for (h = 1; h <= nqA; h++) {
    fl = qA[h]
    for (i = 1; i <= np[fl]; i++) enq(typetoks(pt[fl, i]), "", 0, "A")
    if (fl in ftok) enq(ftok[fl], "", 0, "A")
  }
  # Records.
  f = O SL "wire-records.txt"; printf "" > f
  print "# One block per SDK record at " newv " that your code reaches. The mark at the start of a line:" > f
  print "#   =  a member whose wire name your code uses: its type, required-ness and limits, then your own declaration" > f
  print "#   +  an input that is not in the JSON body (a path, query, header or form value): your code must give each one" > f
  print "#   !  REQUIRED at " newv ", and your code has no field with this wire name: on a record you send, you must set" > f
  print "#      it; on a record you receive, it is always there and your code does not read it yet (a page's items)" > f
  print "#   .  the other members, by wire name" > f
  print "# What the SDK says about each =, + and ! member is in wire-docs.txt." > f
  print "" > f
  for (h = 1; h <= nqB; h++) {
    fl = qB[h]; if ((fl in etype) || np[fl] == 0) continue
    nrec++
    print "T\t" fl > (WD SL "docwant.tsv")
    print "=== " bn(fl) " (" fl "): " seenB[fl] > f
    rq = ""; ot = ""; no = 0
    for (i = 1; i <= np[fl]; i++) {
      w = pw[fl, i]
      l = (w == "-" ? "" : "\"" w "\" -> ") pn[fl, i] " : " pt[fl, i] (pr[fl, i] != "" ? "   required" : "") (pa[fl, i] != "" ? "   " pa[fl, i] : "")
      if (w == "-") { print "  + " l > f; print "P\t" fl "\t" pn[fl, i] "\t" w > (WD SL "docwant.tsv") }
      else if (w in pwire) {
        print "  = " l "   | yours: " pwdecl[w] > f
        print "P\t" fl "\t" pn[fl, i] "\t" w > (WD SL "docwant.tsv")
      }
      else if (pr[fl, i] != "") { rq = rq "  ! " l "\n"; print "P\t" fl "\t" pn[fl, i] "\t" w > (WD SL "docwant.tsv") }
      else { ot = ot (ot == "" ? "" : ", ") w; no++ }
    }
    if (rq != "") printf "%s", rq > f
    if (ot != "") print "  . not in your code (" no "): " ot > f
    print "" > f
  }
  # Members your code uses that are not required at the new version. A record you receive may leave each one out,
  # and code that reads it then gets null with no error: a comparison with a value is just false, and a fallback
  # (?? the first item, a default) silently picks something else. Those come first.
  hi = ""; lo = ""
  for (h = 1; h <= nqB; h++) {
    fl = qB[h]; if ((fl in etype) || np[fl] == 0) continue
    for (i = 1; i <= np[fl]; i++) {
      w = pw[fl, i]
      if (w == "-" || !(w in pwire) || pr[fl, i] != "") continue
      vals = enumhave(pt[fl, i]); at = (pt[fl, i] ~ /\?$/) ? comparedat(w) : ""     # no "?": the SDK never gives null
      if (vals == "" && at != "") {     # many records can share the name: one block per name, below
        if (!(w in grp)) { grpo[++ngrp] = w; grpat[w] = at; nopt1++ }
        grp[w] = grp[w] (grp[w] == "" ? "" : ", ") bn(fl) "." pn[fl, i]
      } else if (vals != "") {
        nopt1++
        hi = hi "=== " bn(fl) "." pn[fl, i] " (\"" w "\") : " pt[fl, i] "   (" fl ")\n"
        hi = hi "  your code compares it with: " vals "\n"
        if (at != "") hi = hi "  your code compares a property of this name at: " at "\n"
        hi = hi "  yours: " pwdecl[w] "\n"
        hi = hi "  record: " seenB[fl] "\n\n"
      } else {
        nopt2++
        lo = lo "  " bn(fl) "." pn[fl, i] " (\"" w "\") : " pt[fl, i] "   | yours: " pwdecl[w] "\n"
      }
    }
  }
  for (x = 1; x <= ngrp; x++) {
    w = grpo[x]
    hi = hi "=== \"" w "\"   on: " grp[w] "\n"
    hi = hi "  your code compares a property of this name at: " grpat[w] "\n"
    hi = hi "  yours: " pwdecl[w] "\n\n"
  }
  f = O SL "wire-optional.txt"; printf "" > f
  print "# Members your code uses that the SDK does NOT mark required at " newv ". On a record you send, you may leave" > f
  print "# them out. On a record you RECEIVE, the API may leave them out (a list that returns summaries, a field set" > f
  print "# only in some states), and your code then gets null with no error and no compile break." > f
  print "" > f
  print "--- 1. Optional, and your code compares it with a value (" nopt1 + 0 "): with ==, !=, Equals, is or a switch. When the" > f
  print "---    API leaves it out the comparison is false, and a fallback (?? the first item, a default) silently picks" > f
  print "---    something else. For each one, read the doc comment of every operation that returns this record, in the" > f
  print "---    SDK source: it may say the field is left out there and how to get the value another way (another" > f
  print "---    operation, a filter, a read of one item)." > f
  print "" > f
  if (hi != "") printf "%s", hi > f; else print "  (none)\n" > f
  print "--- 2. Optional, and your code reads or sends it (" nopt2 + 0 "). Check what your code does when it is null." > f
  if (lo != "") printf "%s", lo > f; else print "  (none)" > f
  # Field names your code uses that are on none of the records above. One that is on no record these operations
  # reach is gone from what your code reads: the operations whose route ends in its name, and every line of your
  # code that reads your own property for it.
  f = O SL "wire-moved.txt"; printf "" > f
  f4 = WD SL "dec4.txt"; printf "" > f4
  for (x = 1; x <= nw; x++) {
    w = worder[x]; if (w in seenw) continue
    nmoved++
    print "=== \"" w "\"   yours: " pwdecl[w] > f
    c = 0; e = 0
    if (w in wown) {
      n = split(substr(wown[w], 2), a, SUBSEP)
      for (j = 1; j < n; j += 2) if (a[j] in seenA) { if (c++ < 8) print "  at " newv " it is on " bn(a[j]) "." pn[a[j], a[j + 1]] " : " pt[a[j], a[j + 1]] "   (" a[j] ")" > f }
      if (c > 8) print "  ... and on " c - 8 " more records these operations reach" > f
      if (c == 0) {
        for (j = 1; j < n; j += 2) if (e++ < 5) print "  on no record these operations reach; elsewhere in the SDK: " bn(a[j]) "." pn[a[j], a[j + 1]] "   (" a[j] ")" > f
        if (e > 5) print "  ... and " e - 5 " more" > f
      }
    } else print "  NO member at " newv " has this wire name: removed or renamed. Find what replaced it (skill step 7)." > f
    if (c == 0) {
      fw = flat(w); ol = ""; names = ""
      for (o = 1; o <= nop; o++) if (olast[o] == fw) {
        ol = ol (ol == "" ? "" : "; ") ocls[o] "." oname[o] " " overb[o] " " oroute[o]
        if (!(o in mop) && !(o in dop)) { dop[o] = 1; print "O\t" ofile[o] "\t" oname[o] "\t" ocls[o] > (WD SL "docwant.tsv") }
      }
      if (ol != "") print "  operations at " newv " whose route ends in \"" w "\" (what the SDK says of each is in wire-docs.txt): " ol > f
      nown = split(owns[w], on, " "); rc = 0; rt = 0; cl = ""; tl = ""
      for (k = 1; k <= nown; k++) { names = names (names == "" ? "" : ", ") "." on[k]; rc += ucn[on[k]]; rt += utn[on[k]]; cl = cl ucl[on[k]]; tl = tl utl[on[k]] }
      if (rc) print "  your code reads " names " at (" rc "): " locs(cl) > f
      if (rt) print "  your tests read it at (" rt "): " locs(tl) > f
      if (rc) {
        ngone++; nv = inviews(cl)
        print "=== \"" w "\"   yours: " pwdecl[w] > f4
        print "  gone from the records your code reads at " newv ". Your code still reads " names " at " rc " places" (nv ? ", " nv " of them in views" : "") ": " locs(cl) > f4
        if (ol != "") print "  operations whose route ends in \"" w "\": " ol > f4
        print "  Each of those places must still get its data (skill step 7). wire-moved.txt has the rest." > f4
        print "" > f4
        fdw[ngone] = w; fdold[ngone] = "your " names ", read at " rc " places" (nv ? " (" nv " in views)" : "")
      }
    }
    print "" > f
  }
  # Enums.
  f = O SL "wire-enums.txt"; printf "" > f
  one = ""; zero = ""
  for (x = 1; x <= nenum; x++) {
    fl = eorder[x]; if (!(fl in seenA) && !(fl in seenB)) continue
    have = 0; hl = ""; ml = ""; miss = 0
    for (i = 1; i <= ne[fl]; i++) {
      v = ev[fl, i]
      if (v in str) { have++; hl = hl (hl == "" ? "" : ", ") v } else { miss++; ml = ml (ml == "" ? "" : ", ") v }
    }
    if (have >= 2 || (have == 1 && (fl in seenB))) {
      nen++
      print "=== " etype[fl] " (" fl "): " ne[fl] " values at " newv "; your code has " have " of them as a string" > f
      print "  NOT in your code (" miss "): " (ml == "" ? "none" : ml) > f
      print "  in your code (" have "): " hl > f
      print "" > f
      addused(fl, "enum whose values your code has as strings")
    }
    else if (have == 1) one = one "  " etype[fl] " (" fl "): only \"" hl "\" of its " ne[fl] " values\n"
    else if (fl in seenB) zero = zero "  " etype[fl] " (" fl "): " ne[fl] " values\n"
  }
  if (zero != "") { print "--- Enum types of members your code uses, none of whose values is a string in your code:" > f; printf "%s\n", zero > f }
  if (one != "") { print "--- Enums these operations reach with one value that is a string in your code (it may be chance):" > f; printf "%s\n", one > f }
  f = O SL "wire-dynamic.txt"; printf "" > f
  if (ndyn) {
    print "# Lines of your code that build or read JSON with no attribute to read a field name from. Write each JSON" > f
    print "# field name these lines send or read in wire-names.txt, one per line, and run the same line again." > f
    for (x = 1; x <= ndyn; x++) print dloc[x] ": " dtxt[x] > f
  }
  # --- wire-decisions.txt, part 1: the calls of your code with no operation. For each: the statement, the
  # operations whose doc comment names the last word of the route, and their inputs. ---
  f = WD SL "dec1.txt"; printf "" > f
  for (x = 1; x <= nnoop; x++) {
    g = noopg[x]; key = gverb[g] " /" gkey[g]
    print "=== " key > f
    for (i = 1; i <= gnc[g]; i++) {
      print "  the call, as your code writes it (" gcl[g, i] "):" > f
      if (gcl[g, i] in stmt) putstmt(stmt[gcl[g, i]], f, "      "); else print "      " gcr[g, i] > f
    }
    stem = lastseg(gkey[g]); if (length(stem) > 3) sub(/s$/, "", stem); stem2 = stem; gsub(/[-_]/, " ", stem2)
    nc = 0; na = 0; l = ""
    if (stem != "") for (o = 1; o <= nop; o++) if (o in odoc) { t = tolower(odoc[o]); if (index(t, stem) || index(t, stem2)) { all[++na] = o; if (ofirst[o] == gfs[g]) cand[++nc] = o } }
    # The ones under the same first path segment are the likely ones. With none there, all of them.
    if (nc == 0) for (j = 1; j <= na; j++) cand[++nc] = all[j]
    else for (j = 1; j <= na; j++) if (ofirst[all[j]] != gfs[g]) l = l (l == "" ? "" : ", ") ocls[all[j]] "." oname[all[j]] " " overb[all[j]] " " oroute[all[j]]
    if (nc == 0) {
      print "  No doc comment of an operation at " newv " names \"" stem "\". wire-routes.txt lists the operations under \"" gfs[g] "\":" > f
      print "  read their doc comments in the SDK source for one that gives the result your code relies on." > f
    } else if (nc > 8) {
      l = ""; for (j = 1; j <= nc; j++) l = l (l == "" ? "" : ", ") ocls[cand[j]] "." oname[cand[j]]
      print "  The doc comments of " nc " operations at " newv " name \"" stem "\": " l > f
      print "  Read them in the SDK source for the one that gives the result your code relies on." > f
    } else {
      print "  The doc comments of these operations at " newv " name \"" stem "\". What each says, then its inputs:" > f
      for (j = 1; j <= nc; j++) {
        o = cand[j]
        print "  -> " ocls[o] "." oname[o] "   " overb[o] " " oroute[o] "   (" ofile[o] ")" > f
        putdoc(odoc[o], f, "       ")
        putinputs(o, f)
        rop[o] = 1
        if (!(o in mop) && !(o in dop)) { dop[o] = 1; print "O\t" ofile[o] "\t" oname[o] "\t" ocls[o] > (WD SL "docwant.tsv") }
      }
      if (l != "") print "  Operations under another path whose doc comment names it too: " l > f
    }
    print "  Each value the call above sends is a row of the table: send it, change it, or leave it out (skill step 7)." > f
    print "  A value your method is given is an input to that decision. It is not a reason to send it." > f
    print "" > f
    decide("route", key, "", "", "FILL IN: what your code sends today", "FILL IN: the input of the new request, its type and limits", "FILL IN", "FILL IN: send it, change it, or leave it out, and the sentence of the SDK that says so", "wire-decisions.txt \"" key "\"")
  }
  # --- Part 2: the operations your code calls, or will call in place of one that is gone, whose error type gives a
  # status a body that is, or can be, the type the operation returns when it succeeds. ---
  f = WD SL "dec2.txt"; printf "" > f
  for (o = 1; o <= nop; o++) {
    if (!(o in mop) && !(o in rop)) continue
    e = oerr[o]; if (e == "" || !(e in nes) || ores[o] == "") continue
    ns = split(typetoks(ores[o]), rw, " ")
    for (i = 1; i <= nes[e]; i++) {
      nt = split(typetoks(est[e, i]), tw, " "); how = ""; uf = ""; res = ""
      for (a1 = 1; a1 <= ns && how == ""; a1++) {
        s = rw[a1]; if (!(s in byname)) continue
        for (b1 = 1; b1 <= nt && how == ""; b1++) {
          if (tw[b1] == s) { how = "its body is " s; res = s }
          else if (tw[b1] in byname) {
            m = split(substr(byname[tw[b1]], 2), uf2, SUBSEP)
            for (c1 = 1; c1 <= m && how == ""; c1++) if (index(ftok[uf2[c1]] " ", " " s " ")) { how = "its body is " tw[b1] ", which is one of: " parts(ftok[uf2[c1]]); uf = uf2[c1]; res = s }
          }
        }
      }
      if (how == "") continue
      nrep++; key = ocls[o] "." oname[o] ": " ess[e, i] " answer"
      print "=== " ocls[o] "." oname[o] "   " overb[o] " " oroute[o] "   (" ofile[o] ")" > f
      print "  a " ess[e, i] " answer: " how > f
      print "  " res " is also what this call returns when it succeeds. So an answer the SDK reports as an error (" e ") can" > f
      print "  carry the result of the call." > f
      if (uf != "" && (uf in tdoc)) { print "  the SDK says of " bn(uf) ":" > f; putdoc(tdoc[uf], f, "      ") }
      print "  Read what wire-docs.txt says about that status under \"" ocls[o] "." oname[o] "\". When the body is the result your call" > f
      print "  was meant to create, return it. Do not report a failure (skill step 5)." > f
      print "" > f
      addused(ofile[o], "operation whose error answer can carry its result: " ocls[o] "." oname[o])
      if (uf != "") addused(uf, "body of a " ess[e, i] " answer of " ocls[o] "." oname[o])
      decide("replay", key, "", "", "FILL IN: what your code does with a " ess[e, i] " of this call today", how, "the result of the call (" res ") inside an answer the SDK reports as an error", "FILL IN: return the result or report a failure, and why", "wire-decisions.txt \"" ocls[o] "." oname[o] "\"")
    }
  }
  # --- Part 3: the SDK enums your code branches on in a switch. A switch is of the enum that has the most of its
  # values; when several have as many, of the one named like the class of your constants. ---
  f = WD SL "dec3.txt"; printf "" > f
  amb = ""
  for (s = 1; s <= nsw; s++) {
    split("", V); split("", G); split("", gdone); nv = 0; quals = ""
    n = split(substr(slab[s], 2), lb, D1)
    for (i = 1; i <= n; i++) {
      split(lb[i], kv, D2)
      if (kv[1] == "s") v = kv[2]
      else {
        v = (kv[2] in cval) ? cval[kv[2]] : ""; q = kv[2]; sub(/^.*\./, "", q)
        if (v == "" && (q in cbyname) && cbyname[q] != D1) v = cbyname[q]
        q = kv[2]; sub(/\..*$/, "", q); quals = quals " " flat(q)
        # The other constants of that class: values your code knows of, with or without a case here.
        if ((q in cgrp) && !(q in gdone)) { gdone[q] = 1; m = split(substr(cgrp[q], 2), gv, SUBSEP); for (j = 1; j <= m; j++) G[gv[j]] = 1 }
      }
      if (v != "" && !(v in V)) { V[v] = 1; vord[++nv] = v }
    }
    if (nv < 2) continue
    best = 0; nb = 0
    for (x = 1; x <= nenum; x++) {
      fl = eorder[x]; if (!(fl in seenA) && !(fl in seenB)) continue
      ov = 0; for (i = 1; i <= ne[fl]; i++) if (ev[fl, i] in V) ov++
      if (ov > best) { best = ov; nb = 0 }
      if (ov == best && ov > 0) bl[++nb] = fl
    }
    if (best < 2) continue
    if (nb > 1) {      # several enums have as many: the one named like the class of your constants
      nk = 0; nq = split(quals, qw, " ")
      for (b1 = 1; b1 <= nb; b1++) {
        e = flat(etype[bl[b1]]); ok = 0
        for (i = 1; i <= nq; i++) if (index(qw[i], e) == 1 || index(e, qw[i]) == 1) ok = 1
        if (ok) kl[++nk] = bl[b1]
      }
      if (nk == 1) { nb = 1; bl[1] = kl[1] }
    }
    if (nb > 1) {
      l = ""; for (b1 = 1; b1 <= nb; b1++) l = l (l == "" ? "" : ", ") etype[bl[b1]]
      amb = amb "  the switch at " sloc[s] " (on " (ssubj[s] == "" ? "?" : ssubj[s]) "): its values fit " nb " enums as well: " l "\n"
      continue
    }
    fl = bl[1]
    if (!(fl in esw)) eswo[++nesw] = fl
    esw[fl] = esw[fl] " " s
    l = ""; for (i = 1; i <= nv; i++) { ok = 0; for (j = 1; j <= ne[fl]; j++) if (ev[fl, j] == vord[i]) ok = 1; if (!ok) l = l (l == "" ? "" : ", ") "\"" vord[i] "\"" }
    sextra[s] = l
    l = ""; h = ""; kn = ""; no = 0; nh = 0; nkn = 0
    for (j = 1; j <= ne[fl]; j++) {
      if (ev[fl, j] in V) { nh++; h = h (h == "" ? "" : ", ") ev[fl, j] }
      else if (ev[fl, j] in G) { nkn++; kn = kn (kn == "" ? "" : ", ") ev[fl, j] }
      else { no++; l = l (l == "" ? "" : ", ") ev[fl, j]; emiss[fl, j] = emiss[fl, j] (emiss[fl, j] == "" ? "" : "; ") sloc[s] }
    }
    smiss[s] = l; snm[s] = no; shave[s] = h; snh[s] = nh; sknown[s] = kn; snk[s] = nkn
  }
  for (x = 1; x <= nesw; x++) {
    fl = eswo[x]
    print "=== " etype[fl] "   (" fl "): " ne[fl] " values at " newv > f
    n = split(esw[fl], sw, " ")
    for (k = 1; k <= n; k++) {
      s = sw[k]
      if (sdef[s] != "-") where = "a value with no branch gets the default at " sdef[s]
      else where = (skind[s] == "stmt") ? "it has no default: a value with no branch runs no case, and the code after the switch goes on" : "it has no default: a value with no branch makes the switch throw"
      print "  your code branches on it at " sloc[s] " (a switch on " (ssubj[s] == "" ? "?" : ssubj[s]) "); " where > f
      print "    new to your code, no branch (" snm[s] "): " (smiss[s] == "" ? "none" : smiss[s]) > f
      if (snk[s]) print "    a constant of yours, no branch here (" snk[s] "): " sknown[s] > f
      print "    has a branch (" snh[s] "): " shave[s] > f
      if (sextra[s] != "") print "    it also names " sextra[s] ": not a value of " etype[fl] " at " newv " (removed or renamed, or not of this enum)" > f
    }
    print "" > f
    addused(fl, "enum your code branches on in a switch")
    for (j = 1; j <= ne[fl]; j++) if (emiss[fl, j] != "") {
      nenv++
      decide("enum", etype[fl] ": " ev[fl, j], etype[fl] "." em[fl, j], ev[fl, j], "no branch in your switch at " emiss[fl, j], "a value of " etype[fl] " at " newv, "this value", "FILL IN: \"own branch\", or \"default: \" and why the default result is right for this value", "wire-decisions.txt \"" etype[fl] "\"")
    }
  }
  for (x = 1; x <= ngone; x++) decide("field", "\"" fdw[x] "\"", "", "", fdold[x], "FILL IN: where this data is at " newv, "FILL IN", "FILL IN: what each place that reads it does now, views included", "wire-moved.txt \"" fdw[x] "\"")
  if (amb != "") {
    print "--- Switches the script could not give to one enum. Find in wire-enums.txt which enum each one reads: each value" > f
    print "--- of it with no branch there is a row of the table too." > f
    printf "%s\n", amb > f
  }
  f = WD SL "used.tsv"; printf "" > f
  for (x = 1; x <= nused; x++) print usedorder[x] "\t" usedwhy[usedorder[x]] > f
  f = WD SL "counts.txt"
  print nshown + 0, matched + 0, unmatched + 0, nm + 0, nrec + 0, nw + 0, nmoved + 0, nen + 0, njoin + 0, nign + 0, ndyn + 0, nopt1 + 0, nopt2 + 0, ngmain + 0, ngtest + 0, nnoop + 0, nrep + 0, nesw + 0, nenv + 0, ngone + 0, ndec + 0 > f
}
AWK
: > "$wd/docwant.tsv"
NEWV="$shown" OUT="$out" WD="$wd" TESTS="$tests_env" awk -f "$wd/report.awk" "$wd/sdk.tsv" "$wd/proj.tsv" "$wd/uses.tsv"

# --- 4. The doc comments of the operations, records and members the report found (docwant.tsv), as plain text. ---
cat > "$wd/docs.awk" <<'AWK'
function clean(s) {
  gsub(/<see cref="[^"]*"[ \t]*\/>/, "", s); gsub(/<\/?(c|para|summary|remarks|b|i|code|br|list|item|description)( [^<>]*)?\/?>/, "", s)
  gsub(/&lt;/, "<", s); gsub(/&gt;/, ">", s); gsub(/&amp;/, "\\&", s)
  gsub(/[ \t]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s)
  return s
}
# Prints each text once: many records repeat the same comment on the same member.
function put(head, body) {
  if (body in said) return
  said[body] = 1; print head; print body; print ""
}
BEGIN { FS = "\t" }
FILENAME == ARGV[1] { if ($1 == "O") wo[$2, $3] = $4; else if ($1 == "T") wt[$2] = 1; else wp[$2, $3] = $4; next }
FNR == 1 { doc = ""; rel = FILENAME; gsub(/\\/, "/", rel); cls = rel; sub(/.*\//, "", cls); sub(/\.[^.]*$/, "", cls) }
{ sub(/\r$/, "") }
/^[ \t]*\/\/\// {
  l = $0; sub(/^[ \t]*\/\/\/ ?/, "", l)
  if (l ~ /<(param|returns|exception|typeparam)[ >]/) next
  l = clean(l); if (l != "") doc = doc (doc == "" ? "" : "\n") "    " l
  next
}
/^[ \t]*(\[|$)/ { next }
{
  if (doc != "") {
    if ($0 ~ /[ \t](record|class)[ \t]/) { if (rel in wt) put("=== " cls "   (" rel ")", doc) }
    else if (match($0, /[A-Za-z_][A-Za-z0-9_]*\(/)) {
      n = substr($0, RSTART, RLENGTH - 1); if ((rel, n) in wo) put("=== " wo[rel, n] "." n "   (" rel ")", doc)
    }
    else { l = $0; sub(/[ \t]*(\{.*)?$/, "", l); sub(/.*[ \t]/, "", l); if ((rel, l) in wp) put("--- " cls "." l (wp[rel, l] == "-" ? " (request input)" : " (\"" wp[rel, l] "\")"), doc) }
  }
  doc = ""
}
AWK
{
  echo "# What the SDK at $shown says about each operation your code calls (===), each record it sends or returns (===),"
  echo "# each member of those your code uses, and each input and required member of a record you send (---). A change"
  echo "# with no build error is often written only here: a member left out of a list, a call to make in place of an"
  echo "# old one, a limit, how a list is paged. A text that several members share is printed once."
  echo
  ( cd "$tree" && cut -f2 "$wd/docwant.tsv" | awk '!s[$0]++' | tr '\n' '\0' | xargs -0 awk -f "$wd/docs.awk" "$wd/docwant.tsv" )
} > "$out/wire-docs.txt"

# The SDK files found, into used-files.txt. Lines already there (yours, and their '#' notes) are kept.
touch "$out/used-files.txt"
awk -F '\t' 'FILENAME == ARGV[1] { sub(/\r$/, ""); have[$0]; next }
  NF && !($1 in have) { have[$1]; print "# " $2; print $1 }' "$out/used-files.txt" "$wd/used.tsv" >> "$out/used-files.txt"

read -r n_routes n_matched n_unmatched n_ops n_rec n_wire n_moved n_enums n_join n_ign n_dyn n_opt1 n_opt2 \
  n_gmain n_gtest n_noop n_rep n_esw n_env n_gone n_dec < "$wd/counts.txt"

# --- 5. What the move makes you decide, in one file, with a started row of the table for each decision. ---
{
  echo "# What moving this code onto the SDK at $shown makes you decide. Read this file first. Each entry is a row of"
  echo "# the table (skill step 3): wire-table-rows.md has that row started, for you to copy into the table and finish."
  echo "# This file does not stand in for the others: the detail, and everything that is not a decision, is in them."
  echo
  echo "--- 1. Calls of your code that have no operation at $shown ($n_noop). The call is shown as your code writes it,"
  echo "---    then the operations whose doc comment names the last word of its route, with what the SDK says about"
  echo "---    each and about each of its inputs. Decide for each value the old call sends: send it, change it, or"
  echo "---    leave it out."
  echo
  if [ "$n_noop" = 0 ]; then echo "  (none)"; echo; else cat "$wd/dec1.txt"; fi
  echo "--- 2. Operations whose error answer can carry the result ($n_rep). The SDK reports the answer as an error, and"
  echo "---    its body is, or can be, the type the call returns when it succeeds: the call did what you asked. Code"
  echo "---    that reports every error answer as a failure gets this wrong, and so did the code it replaces if it"
  echo "---    did the same."
  echo
  if [ "$n_rep" = 0 ]; then echo "  (none)"; echo; else cat "$wd/dec2.txt"; fi
  echo "--- 3. Enums of the SDK your code branches on in a switch ($n_esw), and their values that are new to your code and"
  echo "---    have no branch ($n_env). The API can now send each of those values. One row of the table for each value:"
  echo "---    its own branch, or why the result of the default is right for that value. A value your code has as a"
  echo "---    constant beside the ones the switch names is not new: it is listed, with no row. wire-enums.txt has"
  echo "---    every enum, also the ones your code compares another way."
  echo
  if [ -s "$wd/dec3.txt" ]; then cat "$wd/dec3.txt"; else echo "  (none)"; echo; fi
  echo "--- 4. Field names your code still reads that are gone from the records it reads at $shown ($n_gone). Your code"
  echo "---    compiles until you remove your own property, and a view compiles later than that. Every place that"
  echo "---    reads the field must still get its data."
  echo
  if [ "$n_gone" = 0 ]; then echo "  (none)"; else cat "$wd/dec4.txt"; fi
} > "$out/wire-decisions.txt"
{
  echo "Rows of the table that sdk-wire-map.sh started, one for each decision of wire-decisions.txt (skill step 3)."
  echo "Copy each row into step1-table.md and put your answer in place of every \"FILL IN\". Keep the start of the"
  echo "first cell as it is written: wire-check.sh finds the row by it (skill step 8)."
  echo
  echo "| Member | Old: type, attributes, default | New: type, attributes, default | Longest value the code builds | What can now come back that could not before | Action | Source |"
  echo "| --- | --- | --- | --- | --- | --- | --- |"
  cat "$wd/rows.md"
} > "$out/wire-table-rows.md"
# The list wire-check.sh reads. Before the table is written it is this run's list. Once step1-table.md exists,
# the code may already be edited, and a run of this script then finds fewer decisions: it only adds to the list.
if [ -f "$out/step1-table.md" ] && [ -f "$out/wire-pending.tsv" ]; then
  awk 'FILENAME == ARGV[1] { sub(/\r$/, ""); have[$0]; next } !($0 in have)' "$out/wire-pending.tsv" "$wd/pending.tsv" > "$wd/pending.add"
  cat "$wd/pending.add" >> "$out/wire-pending.tsv"
else
  cat "$wd/pending.tsv" > "$out/wire-pending.tsv"
fi

n_used=$(awk '{ sub(/\r$/, "") } NF && !/^#/ && !seen[$0]++ { n++ } END { print n + 0 }' "$out/used-files.txt")
cat <<EOF
sdk-wire-map: your code against $shown, read from $src; files in $out
SDK source at $shown, to read as files (sdk-map.md is at its top): $(native "$tree")

Read each of these to the end, in parts if it is long. Never cut one short with head, tail or a filter:
  1. wire-decisions.txt $n_dec decisions this move makes you take, to read first: $n_noop calls with no operation at $shown,
                        $n_rep error answers that can carry the result of the call, $n_env new values with no branch in the
                        $n_esw enums your code switches on, $n_gone fields your code reads that are gone. Each one is a row of
                        the table (skill step 3); wire-table-rows.md has the rows started
  2. wire-routes.txt    $n_gmain API routes in your code (method and route; $n_routes places with the tests'): $n_matched have an
                        operation at $shown ($n_ops operations), $n_unmatched have none. $n_gtest more are only in your test
                        projects, listed at the end. $n_join may be one piece of a longer route (marked ~~); $n_ign left
                        out by wire-routes-ignore.txt
  3. wire-records.txt   $n_rec records those operations send or return that your code reaches: the members your code
                        uses, the inputs it must give ('+'), the required members it has no field for ('!'), and
                        the rest by name
  4. wire-moved.txt     $n_moved of the $n_wire field names in your code are on none of those records: where each one is at
                        $shown, or that it is gone, with the operations whose route ends in its name and the lines
                        of your code that read it, views too
  5. wire-enums.txt     $n_enums enums those operations reach whose values your code has as strings: the values it has,
                        and the values it does NOT have. Each one it does not have is a row of the table (skill step 3)
  6. wire-optional.txt  $n_opt1 members your code compares with a value, and $n_opt2 more it uses, that are NOT required at
                        $shown: the API may leave them out and your code gets null with no error. For each in part 1,
                        read the doc comment of the operations that return it, and make it a row of the table
  7. wire-docs.txt      $(lines "$out/wire-docs.txt") lines: the SDK's doc comments on those operations and records, on the members
                        your code uses and on each input of a record you send. Each one that says something your
                        code does not do today is a row of the table
Check, then act:
  used-files.txt        $n_used SDK files. Add any file your code reaches that is missing, with a '#' reason line above it
  wire-dynamic.txt      $n_dyn lines of your code build or read JSON with no attribute to read a field name from (JObject,
                        JsonNode, an anonymous object). Write each field name they use in wire-names.txt and run again
Before you finish (skill step 8):
  wire-check.sh         lists each decision of wire-decisions.txt that has no finished row in step1-table.md, and each
                        new enum value the table gives its own branch that the code does not name. Run it with the
                        same --out until it lists nothing
EOF
if [ "$n_routes" = 0 ]; then
  echo "WARNING: found no API route in your code. If it builds routes another way, write"
  echo "  \"<METHOD> <route>\" lines in $out/wire-routes-in.txt and run the same line again."
fi
if [ "$n_wire" = 0 ]; then
  echo "WARNING: found no JSON field name in your code ([JsonProperty(\"...\")], [JsonPropertyName(\"...\")], [DataMember(Name = \"...\")])."
  echo "  Write the field names it sends and reads in $out/wire-names.txt, one per line, and run the same line again."
fi
if [ ${#tests[@]} = 0 ]; then
  echo "NOTE: no --test-project was given. If one of the --project folders holds tests, run the same line again with"
  echo "  --test-project for it: the routes and field reads of the tests are then listed apart from your code's."
fi
