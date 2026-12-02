#!/usr/bin/env bash
# fm-pkg-check.sh - first look at a library before it is added: one package
# from npm or PyPI, checked against free public sources, ending in a verdict.
#
# Usage:
#   fm-pkg-check.sh npm <name>[@<version>]
#   fm-pkg-check.sh pypi <name>[==<version>]
#   fm-pkg-check.sh --help
#
# Run it before adding a new direct dependency or installing a global tool,
# not for a version bump of something already in use.
#
# Which version is judged: the one named, else the one an install would pick
# under this Mac's 7-day age wait (npm min-release-age, uv exclude-newer): the
# latest release when it is at least 7 days old, otherwise the highest earlier
# release that is (npm: highest version up to latest; PyPI: highest version).
# Pre-releases and yanked PyPI releases are never picked.
#
# It prints one "label: value" line per fact, then one verdict line:
#   package           what is judged, and the latest release when that differs
#   age               when the package first appeared and when this version did
#   publisher         npm: the account that published this version, and the
#                     previous version's when it differs; PyPI: owners, else the
#                     stated author
#   source            the source repository, and whether deps.dev ties it to the
#                     package by provenance or only by the package's own claim
#   downloads         last week's downloads (npm API; pypistats.org for PyPI)
#   install script    npm: preinstall/install/postinstall or a native build;
#                     PyPI: no wheel, so installing runs the package's build
#   advisories        OSV advisories that affect this version
#   malware           OSV malicious-package entries for this version, and for
#                     other versions of the package
#   name check        whether the name is one edit (a letter changed, added,
#                     dropped or swapped) from a popular package's name in
#                     bin/fm-pkg-check-popular.tsv; names under 4 letters on the
#                     popular side are not compared, and a package with 100,000
#                     or more downloads a week is noted but not flagged
#   verdict           "ok", or "red flag: <reasons>"
#
# A red flag is any of: a malware entry or advisory for this version; a
# look-alike name; first published under 30 days ago; under 1,000 downloads a
# week; no source repository; an install script; deprecated or yanked; a named
# version under 7 days old (the age wait would refuse it); the package or
# version not on the registry; or any lookup that failed, because a check that
# could not run is never an ok.
#
# Every red flag is appended to the security log (bin/fm-security-log-lib.sh,
# kind malware when this version has a malware entry, else first-look), naming
# FM_TASK_ID and the current project when known.
#
# Sources, all free and read-only: the npm registry and its downloads API, the
# PyPI JSON API, pypistats.org, deps.dev, and OSV (api.osv.dev). Only the
# package name and version leave this Mac. Requires curl and jq.
#
# Exit status: 0 for ok, 1 for a red flag, 2 for a usage error.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_HOME="${FM_HOME:-$(cd "$SCRIPT_DIR/.." && pwd)}"
export FM_HOME
POPULAR="$SCRIPT_DIR/fm-pkg-check-popular.tsv"
# shellcheck source=bin/fm-security-log-lib.sh
. "$SCRIPT_DIR/fm-security-log-lib.sh"

AGE_WAIT_DAYS=7
YOUNG_DAYS=30
FEW_DOWNLOADS=1000
WELL_USED=100000

usage() {
  sed -n '2,/^set -u$/{/^set -u$/d;s/^# \{0,1\}//;p;}' "$0"
}

die_usage() {
  echo "fm-pkg-check: $1" >&2
  echo "usage: fm-pkg-check.sh npm <name>[@<version>] | pypi <name>[==<version>]" >&2
  exit 2
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  npm|pypi) ;;
  '') die_usage "name an ecosystem and a package" ;;
  *) die_usage "unknown ecosystem '$1'" ;;
esac
eco=$1
[ $# -eq 2 ] || die_usage "takes an ecosystem and one package"
spec=$2

if [ "$eco" = npm ]; then
  case "$spec" in
    @*/*@*) name=${spec%@*}; version=${spec##*@} ;;
    @*) name=$spec; version= ;;
    *@*) name=${spec%%@*}; version=${spec#*@} ;;
    *) name=$spec; version= ;;
  esac
  [[ "$name" =~ ^(@[a-z0-9][a-z0-9._~-]*/)?[A-Za-z0-9][A-Za-z0-9._~-]*$ ]] \
    || die_usage "'$name' is not an npm package name"
else
  case "$spec" in
    *==*) name=${spec%%==*}; version=${spec#*==} ;;
    *) name=$spec; version= ;;
  esac
  [[ "$name" =~ ^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?$ ]] \
    || die_usage "'$name' is not a PyPI project name"
fi
if [ -n "$version" ] && ! [[ "$version" =~ ^[A-Za-z0-9][A-Za-z0-9.+_!-]*$ ]]; then
  die_usage "'$version' is not a version"
fi
command -v curl >/dev/null 2>&1 || { echo "fm-pkg-check: curl is required" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "fm-pkg-check: jq is required" >&2; exit 2; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/fm-pkg-check.XXXXXX") || exit 2
trap 'rm -rf "$WORK"' EXIT

# get <url> <out>: prints the HTTP status, "000" when nothing answered.
get() {
  local code
  code=$(curl -sS --compressed --max-time 30 -o "$2" -w '%{http_code}' "$1" 2>/dev/null) || code=000
  printf '%s' "${code:-000}"
}

# post_json <url> <body> <out>: prints the HTTP status, "000" when nothing answered.
post_json() {
  local code
  code=$(curl -sS --max-time 30 -o "$3" -w '%{http_code}' \
    -H 'Content-Type: application/json' --data "$2" "$1" 2>/dev/null) || code=000
  printf '%s' "${code:-000}"
}

uri() { jq -rn --arg s "$1" '$s | @uri'; }

# one_object <file>: the file holds exactly one JSON object.
one_object() { jq -e -s 'length == 1 and (.[0] | type == "object")' "$1" >/dev/null 2>&1; }

# one_page <file>: an OSV answer with no further page to fetch.
one_page() { jq -e '(.next_page_token // "") == ""' "$1" >/dev/null 2>&1; }

# Every string the package supplies is shown and logged only as clean: control
# characters (C0, DEL and C1) become spaces, and it is cut to 200 characters.
CLEAN='def clean: tostring | explode | map(if . < 32 or (. >= 127 and . <= 159) then 32 else . end) | implode
  | if length > 200 then .[:200] + "..." else . end;'

flags=()
flag() { flags+=("$1"); }
line() { printf '%-15s %s\n' "$1:" "$2"; }

now=$(date +%s)
cutoff=$((now - AGE_WAIT_DAYS * 86400))

# days_since <iso-time>: whole days from then to now, empty when unreadable.
days_since() {
  jq -rn --arg t "$1" --argjson now "$now" \
    '$t | sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | (try fromdateiso8601 catch null)
     | if . == null then "" else (($now - .) / 86400 | floor) end'
}

# when <iso-time>: "YYYY-MM-DD (N days ago)".
when() {
  local d
  d=$(days_since "$1")
  if [ -z "$d" ]; then printf 'unknown'; else printf '%s (%s days ago)' "${1%%T*}" "$d"; fi
}

meta="$WORK/meta.json"
failed_lookup=0
if [ "$eco" = npm ]; then
  code=$(get "https://registry.npmjs.org/$(uri "$name")" "$meta")
else
  code=$(get "https://pypi.org/pypi/$(uri "$name")/json" "$meta")
fi
if [ "$code" = 404 ]; then
  line package "$eco $name"
  flag "not on the registry (a misspelled or invented name?)"
elif [ "$code" != 200 ] || ! one_object "$meta"; then
  line package "$eco $name"
  flag "could not read the registry (HTTP $code)"
  failed_lookup=1
fi

latest='' pick='' picked_time='' created='' installs='' publisher='' repo='' deprecated='' downloads=''
if [ ${#flags[@]} -eq 0 ] && [ "$eco" = npm ]; then
  latest=$(jq -r '."dist-tags".latest // empty' "$meta")
  # shellcheck disable=SC2016  # jq program.
  pick=$(jq -r --arg want "$version" --arg latest "$latest" --argjson cutoff "$cutoff" '
    . as $doc
    | def key: split("+")[0] | split(".") | map(tonumber? // 0);
      def at($v): ($doc.time[$v] // "") | sub("\\.[0-9]+"; "") | (try fromdateiso8601 catch null);
      if $want != "" then (if $doc.versions[$want] then $want else empty end)
      elif $latest == "" then empty
      elif ((at($latest) // 9e18) <= $cutoff) then $latest
      else
        [$doc.versions | keys[] | select(test("-") | not)
         | select((at(.) // 9e18) <= $cutoff and key <= ($latest | key))]
        | max_by(key) // empty
      end' "$meta")
  created=$(jq -r '.time.created // empty' "$meta")
  if [ -z "$pick" ]; then
    line package "npm $name (latest $latest)"
    if [ -n "$version" ]; then flag "version $version is not on the registry"; else flag "no release older than $AGE_WAIT_DAYS days"; fi
  else
    picked_time=$(jq -r --arg v "$pick" '.time[$v] // empty' "$meta")
    # shellcheck disable=SC2016
    v=$(jq -c --arg v "$pick" '.versions[$v]' "$meta")
    installs=$(printf '%s' "$v" | jq -r "$CLEAN"'[(.scripts // {} | to_entries[] | select(.key | test("^(preinstall|install|postinstall)$"))
        | "\(.key): \(.value | clean)"),
      (if .gypfile == true then "native build (binding.gyp)" else empty end)] | join("; ")')
    if [ -z "$installs" ] && [ "$(printf '%s' "$v" | jq -r '.hasInstallScript // false')" = true ]; then
      installs="install script declared"
    fi
    publisher=$(printf '%s' "$v" | jq -r "$CLEAN"'._npmUser.name // empty | clean')
    # shellcheck disable=SC2016  # jq program.
    previous_publisher=$(jq -r --arg v "$pick" "$CLEAN"'
      def key: split("+")[0] | split("-")[0] | split(".") | map(tonumber? // 0);
      ([.versions | keys[] | select(test("-") | not) | select(key < ($v | key))] | max_by(key)) as $p
      | if $p == null then empty else (.versions[$p]._npmUser.name // empty | clean) end' "$meta")
    maintainers=$(jq -r '.maintainers // [] | length' "$meta")
    repo=$(printf '%s' "$v" | jq -r "$CLEAN"'(.repository | if type == "object" then .url elif type == "string" then . else empty end) // empty | clean')
    deprecated=$(printf '%s' "$v" | jq -r "$CLEAN"'.deprecated // empty | clean')
    provenance=$(printf '%s' "$v" | jq -r 'if .dist.attestations then "yes" else "no" end')
  fi
elif [ ${#flags[@]} -eq 0 ]; then
  latest=$(jq -r '.info.version // empty' "$meta")
  # shellcheck disable=SC2016  # jq program.
  pick=$(jq -r --arg want "$version" --arg latest "$latest" --argjson cutoff "$cutoff" '
    . as $doc
    | def up($v): [$doc.releases[$v][]? | .upload_time_iso_8601 | sub("\\.[0-9]+"; "") | (try fromdateiso8601 catch null)] | min;
      def usable($v): ($doc.releases[$v] // []) as $f | ($f | length) > 0 and ($f | all(.yanked | not));
      # A final or post release; every other spelling is a pre- or dev release.
      def final: test("^([0-9]+!)?v?[0-9]+(\\.[0-9]+)*(([-_.]?(post|rev|r)[-_.]?[0-9]*)|-[0-9]+)?(\\+.*)?$"; "i");
      # PEP 440 order of a final or post release: epoch, release numbers
      # without trailing zeros, post number (-1 for none); local labels ignored.
      def key: ascii_downcase | split("+")[0]
        | (if test("^[0-9]+!") then (split("!")[0] | tonumber) else 0 end) as $epoch
        | sub("^[0-9]+!"; "") | sub("^v"; "")
        | (capture("^(?<rel>[0-9]+(\\.[0-9]+)*)(?<rest>.*)$") // {rel: "0", rest: ""}) as $m
        | ([$m.rest | capture("(post|rev|r|-)[._-]?(?<n>[0-9]*)") | .n] | first) as $post
        | [$epoch,
           ($m.rel | split(".") | map(tonumber) | until(length <= 1 or .[-1] != 0; .[:-1])),
           (if $post == null then -1 elif $post == "" then 0 else ($post | tonumber) end)];
      if $want != "" then (if $doc.releases[$want] then $want else empty end)
      elif $latest != "" and ($latest | final) and usable($latest) and ((up($latest) // 9e18) <= $cutoff) then $latest
      else
        [$doc.releases | keys[] | select(final and usable(.)) | select((up(.) // 9e18) <= $cutoff)]
        | max_by(key) // empty
      end' "$meta")
  created=$(jq -r '[.releases[][]?.upload_time_iso_8601] | min // empty' "$meta")
  if [ -z "$pick" ]; then
    line package "pypi $name (latest $latest)"
    if [ -n "$version" ]; then flag "version $version is not on PyPI"; else flag "no release older than $AGE_WAIT_DAYS days"; fi
  else
    picked_time=$(jq -r --arg v "$pick" '[.releases[$v][]?.upload_time_iso_8601] | min // empty' "$meta")
    if [ "$(jq -r --arg v "$pick" '[.releases[$v][]? | select(.packagetype == "bdist_wheel")] | length' "$meta")" = 0 ]; then
      installs="no wheel: installing builds from source and runs its setup code"
    fi
    if [ "$(jq -r --arg v "$pick" '[.releases[$v][]? | .yanked] | any' "$meta")" = true ]; then
      deprecated="yanked: $(jq -r --arg v "$pick" "$CLEAN"'[.releases[$v][]? | .yanked_reason // empty] | first // "no reason given" | clean' "$meta")"
    fi
    publisher=$(jq -r "$CLEAN"'
      ([.ownership.roles[]? | "\(.user | clean) (\(.role | clean | ascii_downcase))"] | join(", ")) as $own
      | if $own != "" then $own
        else ([.info.author, .info.author_email, .info.maintainer, .info.maintainer_email] | map(select(. != null and . != "") | clean) | join(", "))
        end' "$meta")
    repo=$(jq -r "$CLEAN"'[(.info.project_urls // {} | to_entries[] | select(.key | test("^(source|source code|repository|code|github|homepage)$"; "i")) | .value),
      .info.home_page] | map(select(type == "string" and test("github\\.com|gitlab\\.com|codeberg\\.org|bitbucket\\.org"; "i"))) | first // empty | clean' "$meta")
  fi
fi

if [ -n "$pick" ]; then
  if [ "$pick" = "$latest" ]; then
    line package "$eco $name@$pick"
  else
    line package "$eco $name@$pick (latest $latest)"
  fi
  created_days=$(days_since "$created")
  line age "first published $(when "$created"); this version $(when "$picked_time")"
  if [ -n "$created_days" ] && [ "$created_days" -lt "$YOUNG_DAYS" ]; then
    flag "first published $created_days days ago"
  fi
  if [ -n "$version" ]; then
    picked_days=$(days_since "$picked_time")
    if [ -n "$picked_days" ] && [ "$picked_days" -lt "$AGE_WAIT_DAYS" ]; then
      flag "version $pick is $picked_days days old; the $AGE_WAIT_DAYS-day age wait refuses it"
    fi
  fi

  # Publisher.
  if [ "$eco" = npm ]; then
    p=${publisher:-unknown}
    if [ -n "${previous_publisher:-}" ] && [ -n "$publisher" ] && [ "$previous_publisher" != "$publisher" ]; then
      p="$p (the previous version was published by $previous_publisher)"
    fi
    line publisher "$p; $maintainers maintainers; provenance $provenance"
  else
    line publisher "${publisher:-unknown}"
  fi

  # Source repository: deps.dev's relation when it has one, else the claim.
  dd="$WORK/depsdev.json"
  dd_system=npm
  [ "$eco" = pypi ] && dd_system=pypi
  code=$(get "https://api.deps.dev/v3/systems/$dd_system/packages/$(uri "$name")/versions/$(uri "$pick")" "$dd")
  dd_repo='' dd_how=''
  if [ "$code" = 200 ]; then
    # Prefer a relation proven by provenance over one the package only states.
    dd_pair=$(jq -r "$CLEAN"'[.relatedProjects[]? | select(.relationType == "SOURCE_REPO")]
      | sort_by(if .relationProvenance == "UNVERIFIED_METADATA" then 1 else 0 end) | first
      | if . == null then empty else "\(.projectKey.id | clean)\t\(.relationProvenance // "" | clean)" end' "$dd")
    dd_repo=${dd_pair%%$'\t'*}
    dd_how=${dd_pair#*$'\t'}
  elif [ "$code" != 404 ]; then
    flag "could not read deps.dev (HTTP $code)"
    failed_lookup=1
  fi
  stated=$(printf '%s' "$repo" | sed -E 's#^git\+##; s#^(https?|git|ssh)://(git@)?##; s#^git@##; s#:#/#; s#\.git$##; s#/+$##')
  if [ -n "$dd_repo" ]; then
    case "$dd_how" in
      UNVERIFIED_METADATA|'') how="stated by the package, not verified" ;;
      *) how="tied to the package by provenance, $dd_how" ;;
    esac
    line source "$dd_repo ($how)"
  elif [ -n "$stated" ]; then
    line source "$stated (stated by the package, not verified)"
  else
    line source "none"
    flag "no source repository"
  fi

  # Downloads.
  dl="$WORK/downloads.json"
  if [ "$eco" = npm ]; then
    code=$(get "https://api.npmjs.org/downloads/point/last-week/$name" "$dl")
    downloads=$(jq -r '.downloads // empty' "$dl" 2>/dev/null)
  else
    code=$(get "https://pypistats.org/api/packages/$(jq -rn --arg s "$name" '$s | ascii_downcase | gsub("[-_.]+"; "-")')/recent" "$dl")
    downloads=$(jq -r '.data.last_week // empty' "$dl" 2>/dev/null)
  fi
  if [ "$code" = 200 ] && [[ "$downloads" =~ ^[0-9]+$ ]]; then
    line downloads "$(awk -v n="$downloads" 'BEGIN { s = ""; while (length(n) > 3) { s = "," substr(n, length(n) - 2) s; n = substr(n, 1, length(n) - 3) } print n s }') last week"
    [ "$downloads" -ge "$FEW_DOWNLOADS" ] || flag "only $downloads downloads last week"
  elif [ "$code" = 404 ]; then
    line downloads "none recorded"
    flag "no downloads recorded"
  else
    line downloads "unknown"
    flag "could not read the download count (HTTP $code)"
    failed_lookup=1
  fi

  if [ -n "$installs" ]; then
    line "install script" "yes: $installs"
    flag "install script ($installs)"
  else
    line "install script" "no"
  fi
  if [ -n "$deprecated" ]; then
    line deprecated "$deprecated"
    flag "deprecated or yanked"
  fi

  # OSV: this version, then the package as a whole for malware elsewhere.
  osv_eco=npm
  [ "$eco" = pypi ] && osv_eco=PyPI
  ov="$WORK/osv-version.json"
  op="$WORK/osv-package.json"
  body_v=$(jq -cn --arg n "$name" --arg e "$osv_eco" --arg v "$pick" '{package: {name: $n, ecosystem: $e}, version: $v}')
  body_p=$(jq -cn --arg n "$name" --arg e "$osv_eco" '{package: {name: $n, ecosystem: $e}}')
  code_v=$(post_json https://api.osv.dev/v1/query "$body_v" "$ov")
  code_p=$(post_json https://api.osv.dev/v1/query "$body_p" "$op")
  osv_problem="could not read OSV (HTTP $code_v/$code_p)"
  # shellcheck disable=SC2016  # jq program.
  if [ "$code_v" = 200 ] && [ "$code_p" = 200 ] && one_object "$ov" && one_object "$op" \
    && { one_page "$ov" && one_page "$op" || { osv_problem="could not read all of OSV's answer (it came in more than one page)"; false; }; } \
    && advisories=$(jq -r '[.vulns[]?.id | select(startswith("MAL-") | not)] | join(", ")' "$ov" 2>/dev/null) \
    && mal_here=$(jq -r '[.vulns[]?.id | select(startswith("MAL-"))] | join(", ")' "$ov" 2>/dev/null) \
    && mal_elsewhere=$(jq -r --slurpfile here "$ov" '[.vulns[]?.id | select(startswith("MAL-"))] - [$here[0].vulns[]?.id] | join(", ")' "$op" 2>/dev/null); then
    if [ -n "$advisories" ]; then
      line advisories "$advisories"
      flag "known advisories for this version ($advisories)"
    else
      line advisories "none"
    fi
    if [ -n "$mal_here" ]; then
      line malware "THIS VERSION: $mal_here"
      flag "MALWARE: $mal_here"
    elif [ -n "$mal_elsewhere" ]; then
      line malware "none for this version; other versions: $mal_elsewhere"
    else
      line malware "none"
    fi
  else
    line advisories "unknown"
    line malware "unknown"
    flag "$osv_problem"
    failed_lookup=1
  fi
fi

# Name check: one edit away from a popular name of the same ecosystem.
norm=$name
[ "$eco" = pypi ] && norm=$(jq -rn --arg s "$name" '$s | ascii_downcase | gsub("[-_.]+"; "-")')
if [ ! -r "$POPULAR" ]; then
  line "name check" "unknown"
  flag "the popular-name list is missing ($POPULAR)"
else
  near=$(awk -F'\t' -v eco="$eco" -v n="$norm" '
    function one_edit(a, b,   la, lb, i, j, d, d1, d2, t, skipped) {
      la = length(a); lb = length(b)
      if (a == b) return 0
      if (la == lb) {
        d = 0
        for (i = 1; i <= la; i++) if (substr(a, i, 1) != substr(b, i, 1)) {
          d++; if (d == 1) d1 = i; else if (d == 2) d2 = i; else return 0
        }
        if (d == 1) return 1
        return (d == 2 && d2 == d1 + 1 && substr(a, d1, 1) == substr(b, d2, 1) && substr(a, d2, 1) == substr(b, d1, 1))
      }
      if (la - lb != 1 && lb - la != 1) return 0
      if (la < lb) { t = a; a = b; b = t; t = la; la = lb; lb = t }
      i = 1; j = 1; skipped = 0
      while (i <= la && j <= lb) {
        if (substr(a, i, 1) == substr(b, j, 1)) { i++; j++ }
        else { if (skipped) return 0; skipped = 1; i++ }
      }
      return 1
    }
    /^#/ || $1 != eco { next }
    $2 == n { self = 1; next }
    length($2) >= 4 && one_edit(n, $2) { hits = hits (hits == "" ? "" : ", ") $2 }
    END { if (self) print "SELF"; else print hits }' "$POPULAR")
  if [ "$near" = SELF ]; then
    line "name check" "is itself a popular package"
  elif [ -n "$near" ] && [[ "${downloads:-}" =~ ^[0-9]+$ ]] && [ "$downloads" -ge "$WELL_USED" ]; then
    line "name check" "one letter from $near, but widely used itself"
  elif [ -n "$near" ]; then
    line "name check" "one letter from $near"
    flag "name is one letter from $near"
  else
    line "name check" "not one letter from a popular package"
  fi
fi

if [ ${#flags[@]} -eq 0 ]; then
  echo "verdict: ok"
  exit 0
fi
reasons=$(printf '%s; ' "${flags[@]}")
reasons=${reasons%; }
echo "verdict: red flag: $reasons"

where="${pick:+$eco $name@$pick}"
[ -n "$where" ] || where="$eco $name${version:+ $version}"
context=
[ -n "${FM_TASK_ID:-}" ] && context="task $FM_TASK_ID"
project=$(git rev-parse --show-toplevel 2>/dev/null) && project=${project##*/} || project=
if [ -n "$project" ]; then context="${context:+$context, }project $project"; fi
[ -n "$context" ] && where="$where ($context)"
done_text="open: the worker stops and asks firstmate"
[ "$failed_lookup" = 1 ] && done_text="open: lookup failed; run the check again"
kind=first-look
[ -z "${mal_here:-}" ] || kind=malware
if ! fm_security_log_append "$kind" "$where" "first-look check: $reasons" "$done_text"; then
  echo "fm-pkg-check: could not write the security log ($(fm_security_log_path))" >&2
fi
exit 1
