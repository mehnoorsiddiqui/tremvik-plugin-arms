#!/usr/bin/env bash
# sdk-wire-map.sh - map code that calls an API without this SDK onto the SDK, by what goes over the wire.
#
# Use it when the code you move onto the SDK names none of the SDK's types yet: it calls the API through its own
# HTTP client. (sdk-upgrade-diff.sh finds SDK files by type name, so it finds nothing in
# such code.) It knows nothing about any one API. It reads the routes and JSON field names your code uses, finds
# the SDK operations and records with the same routes and wire names, and writes what your code has to meet at
# that SDK version, to read before editing. It assumes the APIMatic C# SDK layout: a folder <Name>/ with Core/ and
# Api/, operations that pass their route as a string that starts with "/", models with [JsonPropertyName("...")]
# on each member, and enums declared as "public static readonly T Name = new(value)".
#
# Usage:
#   sdk-wire-map.sh --sdk <source> --new <version> --project <consumer-code-dir>...
#                   [--out <dir>] [--src <path-in-sdk>] [--api <path-in-sdk>] [--ext cs]
#
#   --sdk      Where the SDK's source comes from:
#                a git URL (cloned into <out>/sdk-src, the clone sdk-upgrade-diff.sh also uses), or a git
#                  checkout: --new is a tag or commit; a tag "v<version>" is tried too.
#                a folder that holds the SDK's source at the version you move to: leave --new out.
#   --new      The SDK version you move to (a tag or commit). Not needed when --sdk is a plain folder.
#   --project  Folder of the code you move onto the SDK. Repeatable. bin/, obj/, .git/ and node_modules/ are skipped.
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
#   wire-routes.txt   every API route your code calls, and the SDK operation with that route and method; or the
#                     operations under the same first path segment when none has it. A route marked "~~" is a
#                     string your code joins with others: it may be one piece of a longer route.
#   wire-records.txt  every SDK record those operations send or return that your code reaches by its field names:
#                     the members your code uses (with their type, required-ness and limits, beside your own
#                     declaration), the required members your code has no field for, and the rest by name
#   wire-moved.txt    every field name your code uses that is on none of those records: where the SDK has it at
#                     --new, or that no member has it any more
#   wire-enums.txt    every enum those operations reach, when your code has one of its values as a string: the
#                     values your code has, and the values it does not have
#   wire-optional.txt every member your code uses that the SDK does NOT mark required at --new: on a record you
#                     receive, the API may leave it out and your code gets null with no error. First the ones your
#                     code compares with a value (with ==, != or Equals, or an enum value it has as a string), then
#                     the rest
#   wire-docs.txt     what the SDK says, in its doc comments, about each of those operations and records and each
#                     member your code uses: where a change with no build error is often the only place it is written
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

while [ $# -gt 0 ]; do
  case "$1" in
    --sdk) sdk=${2:?}; shift 2 ;;
    --new) new=${2:?}; shift 2 ;;
    --project) projects+=("${2:?}"); shift 2 ;;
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

# --- 1. The SDK: every operation (class, name, method, route, the types it names), every member of every record
#        (wire name, name, type, required, limits), the parts of every union, and every enum value. ---
cat > "$wd/sdk.awk" <<'AWK'
function captoks(s,   t, n, w, k, r) {
  t = s; gsub(/"[^"]*"/, " ", t); gsub(/[^A-Za-z0-9_]+/, " ", t); n = split(t, w, " "); r = ""
  for (k = 1; k <= n; k++) if (w[k] ~ /^[A-Z]/) r = r " " w[k]
  return r
}
function emit_op() {
  if (op != "" && route != "") print "OP\t" rel "\t" cls "\t" op "\t" (verb == "" ? "?" : verb) "\t" route "\t" toks
  op = ""; route = ""; verb = ""; toks = ""
}
BEGIN { pfx = ENVIRON["PFX"]; api = ENVIRON["API"] sprintf("%c", 47); QT = sprintf("%c", 34) }
FNR == 1 {
  emit_op(); rel = FILENAME; gsub(/\\/, "/", rel); if (index(rel, pfx) == 1) rel = substr(rel, length(pfx) + 1)
  cls = rel; sub(/.*\//, "", cls); sub(/\.[^.]*$/, "", cls); isapi = (index(rel, api) == 1)
  wire = "-"; attrs = ""; skip = 0
  print "FILE\t" rel "\t" cls "\t" (isapi ? "api" : "type")
}
{ sub(/\r$/, "") }
# An operation: its declaration, then every line up to the next doc comment or declaration. The first string that
# starts with "/" is its route; HttpMethod.X is its method. The ...AsResult twin of an operation is left out.
isapi {
  if ($0 ~ /^[ \t]*\/\/\//) { emit_op(); next }
  if ($0 ~ /^[ \t]*public[ \t]/ && $0 !~ /[ \t](class|record|struct|interface|enum)[ \t]/ && match($0, /[A-Za-z_][A-Za-z0-9_]*[ \t]*(<[^<>()]*>)?[ \t]*\(/)) {
    emit_op(); n = substr($0, RSTART, RLENGTH); sub(/[ \t]*(<[^<>()]*>)?[ \t]*\($/, "", n)
    if (n != "public" && n !~ /AsResult$/) { op = n; toks = captoks($0) }
    next
  }
  if (op != "") {
    toks = toks captoks($0)
    if (route == "" && match($0, /"\/[^"]*"/)) route = substr($0, RSTART + 1, RLENGTH - 2)
    if (verb == "" && match($0, /HttpMethod\.[A-Za-z]+/)) verb = toupper(substr($0, RSTART + 11, RLENGTH - 11))
    # new HttpMethod("PATCH"): a method .NET has no static member for on every target
    if (verb == "" && (hm = index($0, "new HttpMethod(" QT)) > 0) { v = substr($0, hm + 16); sub(/[^A-Za-z].*$/, "", v); verb = toupper(v) }
  }
  next
}
{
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
    wire = "-"; attrs = ""; skip = 0; next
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
    if (!st && !skip) print "PROP\t" rel "\t" cls "\t" wire "\t" name "\t" type "\t" req "\t" attrs
    wire = "-"; attrs = ""; skip = 0; next
  }
  if (match($0, /private[ \t]+readonly[ \t]+[^;=]*/)) { t = captoks(substr($0, RSTART, RLENGTH)); if (t != "") print "FIELD\t" rel "\t" cls "\t" t }
  if ($0 !~ /^[ \t]*$/) { wire = "-"; attrs = "" }
}
END { emit_op() }
AWK
# Paths relative to the SDK's top folder: short arguments, and the paths used-files.txt needs.
if [ "$src" = . ]; then core=./Core; else core="${pre}Core"; fi
( cd "$tree" && find "${src}" \( -path "$core" -o -name bin -o -name obj \) -prune -o -type f -name "*.$ext" -print0 \
  | PFX="./" API="$api" xargs -0 awk -f "$wd/sdk.awk" ) > "$wd/sdk.tsv"
[ "$(grep -c '^OP' "$wd/sdk.tsv" || true)" -gt 0 ] || die "found no operation with a route in $api: this script reads APIMatic C# SDKs (see --help); pass --api if the operation classes are elsewhere"

# --- 2. Your code: every string (for enum values), every string that looks like a path with the HTTP method on
#        its line, and every JSON field name with the property declared under it. ---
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
# is "" or, when it has text, "s") and without its // comment.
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
      L[++nl] = s; J[nl] = (prevc(line, i) == "+" || nextc(line, j, len) == "+"); CODE = CODE (s == "" ? "\"\"" : "\"s\""); i = j + 1; continue
    }
    CODE = CODE c; i++
  }
}
# The name of the member an operand reads: PaymentMethodId for "p.Source?.PaymentMethodId". "" when it is a call.
function member(s) { gsub(/[ \t!?()]/, "", s); sub(/.*\./, "", s); return (s ~ /^[A-Za-z_][A-Za-z0-9_]*$/) ? s : "" }
function isempty(s) { gsub(/[ \t()]/, "", s); return s ~ /^(null|default|""|[Ss]tring\.Empty)$/ }
function cmp(name) { if (name != "") print "CMP\t" name "\t" rel ":" FNR }
# The members a line compares with something, by ==, != or Equals. A check that only asks whether the member is
# empty (== null, == "", == string.Empty) is not one: that code already handles a missing value.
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
}
BEGIN {
  pfx = ENVIRON["PFX"]; base = ENVIRON["BASE"]; QT = sprintf("%c", 34)
  # [JsonProperty("x")], [JsonPropertyName("x")], [JsonProperty(PropertyName = "x")], [DataMember(Name = "x")]
  attr_re = "(JsonProperty|JsonPropertyName|DataMember)[ \t]*\\([ \t]*((PropertyName|Name)[ \t]*=[ \t]*)?" QT "[^" QT "]*" QT
}
FNR == 1 {
  if (pend != "") print "WIRE\t" pend "\t" pendloc "\t?"
  rel = FILENAME; gsub(/\\/, "/", rel); if (index(rel, pfx) == 1) rel = base substr(rel, length(pfx) + 1)
  pend = ""; pendn = 0
}
{ sub(/\r$/, "") }
{
  line = $0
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
  if (line ~ /[=!]=|Equals[ \t]*\(/) { scan(line); compares(CODE) }
  if (index(line, "\"") == 0) next
  scan(line)
  verb = "?"
  if (match(line, /HttpMethod\.(Get|Post|Put|Patch|Delete|Head|Options)/)) verb = toupper(substr(line, RSTART + 11, RLENGTH - 11))
  else if (match(line, /\.(Get|Post|Put|Patch|Delete)(AsJson|FromJson|String|Stream|ByteArray)?Async[ \t]*(<[^<>()]*>)?[ \t]*\(/)) {
    v = substr(line, RSTART + 1, RLENGTH - 1); sub(/(AsJson|FromJson|String|Stream|ByteArray)?Async.*$/, "", v); verb = toupper(v)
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
  }
}
END { if (pend != "") print "WIRE\t" pend "\t" pendloc "\t?" }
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
BEGIN { FS = "\t"; newv = ENVIRON["NEWV"]; O = ENVIRON["OUT"]; WD = ENVIRON["WD"]; SL = sprintf("%c", 47) }
FILENAME == ARGV[1] {
  if ($1 == "FILE") { if ($4 != "api") byname[$3] = byname[$3] SUBSEP $2 }
  else if ($1 == "OP") {
    nop++; ofile[nop] = $2; ocls[nop] = $3; oname[nop] = $4; overb[nop] = $5; oroute[nop] = $6; otoks[nop] = $7
    k = norm($6); byroute[k] = byroute[k] " " nop; ns = split(k, sg, "/"); first = ""
    for (i = 1; i <= ns; i++) if (sg[i] != "{}") { seg[sg[i]] = 1; if (first == "") first = sg[i] }
    ofirst[nop] = first
  }
  else if ($1 == "PROP") {
    i = ++np[$2]; pw[$2, i] = $4; pn[$2, i] = $5; pt[$2, i] = $6; pr[$2, i] = $7; pa[$2, i] = $8
    if ($4 != "-") wown[$4] = wown[$4] SUBSEP $2 SUBSEP i
  }
  else if ($1 == "FIELD") ftok[$2] = ftok[$2] " " $4
  else if ($1 == "ENUM") { i = ++ne[$2]; ev[$2, i] = $5; if (!($2 in etype)) { etype[$2] = $3; eorder[++nenum] = $2 } }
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
}
END {
  # Routes.
  f = O SL "wire-routes.txt"; printf "" > f
  for (r = 1; r <= nrt; r++) {
    k = rnorm[r]; k2 = k; sub(/^\{\}\//, "", k2)
    hit = (k in byroute) ? k : ((k2 in byroute) ? k2 : "")
    split(k2, sg, "/"); fs = (sg[1] == "{}") ? sg[2] : sg[1]
    if (hit == "" && !(fs in seg)) continue
    if ((rraw[r] in ign) || (rloc[r] in ign)) { nign++; continue }
    nshown++
    print "=== " rverb[r] " " rraw[r] "   (" rloc[r] ")" > f
    if (rjoin[r]) {
      njoin++
      print "  ~~ your code joins this string with others, or it ends with \"/\": it may be one piece of a longer route." > f
      print "     If it is, write the whole route in wire-routes-in.txt and this piece in wire-routes-ignore.txt, and run again." > f
    }
    if (hit != "") {
      n = split(substr(byroute[hit], 2), os, " "); same = 0
      for (j = 1; j <= n; j++) if (overb[os[j]] == rverb[r]) same++
      for (j = 1; j <= n; j++) {
        o = os[j]; if (same && overb[o] != rverb[r]) continue
        print "  -> " ocls[o] "." oname[o] "   " overb[o] " " oroute[o] "   (" ofile[o] ")" > f
        if (!(o in mop)) { mop[o] = 1; morder[++nm] = o }
      }
      if (!same && rverb[r] != "?") print "  !! no operation on this route uses " rverb[r] " at " newv ": the ones above are the candidates" > f
      if (!same && rverb[r] == "?") print "  (the script could not tell your HTTP method on that line: pick the operation by its method)" > f
      matched++
    } else {
      print "  -> NO operation at " newv " has this route. That alone does not say the API dropped it: the string may be" > f
      print "     a piece of a longer route, the SDK may not cover this endpoint, or the new API version removed it" > f
      print "     (skill step 2, check B1 says how to tell). Operations under \"" fs "\":" > f
      c = 0
      for (o = 1; o <= nop; o++) if (ofirst[o] == fs) { if (c++ < 15) print "       " ocls[o] "." oname[o] "   " overb[o] " " oroute[o] > f }
      if (c > 15) print "       ... and " c - 15 " more: see the controller table in sdk-map.md" > f
      if (c == 0) print "       (none starts with it; it appears inside other routes: search sdk-map.md for \"" fs "\")" > f
      unmatched++
    }
    print "" > f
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
  print "#   +  an input that is not in the JSON body (a path, query or header value): your code must give each one" > f
  print "#   !  REQUIRED at " newv ", and your code has no field with this wire name: on a record you send, you must set" > f
  print "#      it; on a record you receive, it is always there and your code does not read it yet (a page's items)" > f
  print "#   .  the other members, by wire name" > f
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
      if (w == "-") print "  + " l > f
      else if (w in pwire) {
        print "  = " l "   | yours: " pwdecl[w] > f
        print "P\t" fl "\t" pn[fl, i] "\t" w > (WD SL "docwant.tsv")
      }
      else if (pr[fl, i] != "") rq = rq "  ! " l "\n"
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
  print "--- 1. Optional, and your code compares it with a value (" nopt1 + 0 "). When the API leaves it out the comparison" > f
  print "---    is false, and a fallback (?? the first item, a default) silently picks something else. For each one, read" > f
  print "---    the doc comment of every operation that returns this record, in the SDK source: it may say the field is" > f
  print "---    left out there and how to get the value another way (another operation, a filter, a read of one item)." > f
  print "" > f
  if (hi != "") printf "%s", hi > f; else print "  (none)\n" > f
  print "--- 2. Optional, and your code reads or sends it (" nopt2 + 0 "). Check what your code does when it is null." > f
  if (lo != "") printf "%s", lo > f; else print "  (none)" > f
  # Field names your code uses that are on none of the records above.
  f = O SL "wire-moved.txt"; printf "" > f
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
  f = WD SL "used.tsv"; printf "" > f
  for (x = 1; x <= nused; x++) print usedorder[x] "\t" usedwhy[usedorder[x]] > f
  f = WD SL "counts.txt"
  print nshown + 0, matched + 0, unmatched + 0, nm + 0, nrec + 0, nw + 0, nmoved + 0, nen + 0, njoin + 0, nign + 0, ndyn + 0, nopt1 + 0, nopt2 + 0 > f
}
AWK
: > "$wd/docwant.tsv"
NEWV="$shown" OUT="$out" WD="$wd" awk -f "$wd/report.awk" "$wd/sdk.tsv" "$wd/proj.tsv"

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
    else { l = $0; sub(/[ \t]*(\{.*)?$/, "", l); sub(/.*[ \t]/, "", l); if ((rel, l) in wp) put("--- " cls "." l " (\"" wp[rel, l] "\")", doc) }
  }
  doc = ""
}
AWK
{
  echo "# What the SDK at $shown says about each operation your code calls (===), each record it sends or returns (===)"
  echo "# and each member of those your code uses (---). A change with no build error is often written only here: a"
  echo "# member left out of a list, a call to make in place of an old one, a limit, how a list is paged. A text that"
  echo "# several members share is printed once."
  echo
  ( cd "$tree" && cut -f2 "$wd/docwant.tsv" | awk '!s[$0]++' | tr '\n' '\0' | xargs -0 awk -f "$wd/docs.awk" "$wd/docwant.tsv" )
} > "$out/wire-docs.txt"

# The SDK files found, into used-files.txt. Lines already there (yours, and their '#' notes) are kept.
touch "$out/used-files.txt"
awk -F '\t' 'FILENAME == ARGV[1] { sub(/\r$/, ""); have[$0]; next }
  NF && !($1 in have) { have[$1]; print "# " $2; print $1 }' "$out/used-files.txt" "$wd/used.tsv" >> "$out/used-files.txt"

read -r n_routes n_matched n_unmatched n_ops n_rec n_wire n_moved n_enums n_join n_ign n_dyn n_opt1 n_opt2 < "$wd/counts.txt"
n_used=$(awk '{ sub(/\r$/, "") } NF && !/^#/ && !seen[$0]++ { n++ } END { print n + 0 }' "$out/used-files.txt")
cat <<EOF
sdk-wire-map: your code against $shown, read from $src; files in $out
SDK source at $shown, to read as files (sdk-map.md is at its top): $(native "$tree")

Read each of these to the end, in parts if it is long. Never cut one short with head, tail or a filter:
  1. wire-routes.txt    $n_routes API routes in your code: $n_matched have an operation at $shown ($n_ops operations), $n_unmatched have none.
                        $n_join may be one piece of a longer route (marked ~~); $n_ign left out by wire-routes-ignore.txt
  2. wire-records.txt   $n_rec records those operations send or return that your code reaches: the members your code
                        uses, the required members it has no field for ('!'), and the rest by name
  3. wire-moved.txt     $n_moved of the $n_wire field names in your code are on none of those records: where each one is at
                        $shown, or that it is gone
  4. wire-enums.txt     $n_enums enums those operations reach whose values your code has as strings: the values it has,
                        and the values it does NOT have. Each one it does not have is a row of the table (skill step 3)
  5. wire-optional.txt  $n_opt1 members your code compares with a value, and $n_opt2 more it uses, that are NOT required at
                        $shown: the API may leave them out and your code gets null with no error. For each in part 1,
                        read the doc comment of the operations that return it, and make it a row of the table
  6. wire-docs.txt      $(lines "$out/wire-docs.txt") lines: the SDK's doc comments on those operations, records and members. Each
                        one that says something your code does not do today is a row of the table
Check, then act:
  used-files.txt        $n_used SDK files. Add any file your code reaches that is missing, with a '#' reason line above it
  wire-dynamic.txt      $n_dyn lines of your code build or read JSON with no attribute to read a field name from (JObject,
                        JsonNode, an anonymous object). Write each field name they use in wire-names.txt and run again
EOF
if [ "$n_routes" = 0 ]; then
  echo "WARNING: found no API route in your code. If it builds routes another way, write"
  echo "  \"<METHOD> <route>\" lines in $out/wire-routes-in.txt and run the same line again."
fi
if [ "$n_wire" = 0 ]; then
  echo "WARNING: found no JSON field name in your code ([JsonProperty(\"...\")], [JsonPropertyName(\"...\")], [DataMember(Name = \"...\")])."
  echo "  Write the field names it sends and reads in $out/wire-names.txt, one per line, and run the same line again."
fi
