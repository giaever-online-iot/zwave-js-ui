#!/usr/bin/env bash
# lp-build.sh — helpers for handing a Launchpad build over (W-12).
#   recipe-from-log <log-file>   print the last snap recipe name in a snapcraft log (exit 1: none)
#   state <recipe> <arch>        print "<state>\t<build-api-url>\t<build-web-url>"
#                                state: queued|built|failed|none|error
#   collect <build-api-url> <arch> <version> <dir>   download + validate the snap; print its path
#   record-write <out> <recipe> <build> <web> <arch> <head-sha> <run-attempt> <version>
#   record-check <file> <arch> <head-sha> [--attempt N] [--version V]   print recipe/build/web
#   queued-archs <dir> <head-sha> <run-attempt> <published-csv>         print arch=web,…
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LP_SNAP_API='https://api.launchpad.net/devel/~giaever-online/giaever-online-craft-remote-build/+snap'
LP_SNAP_WEB='https://launchpad.net/~giaever-online/giaever-online-craft-remote-build/+snap'
RECIPE_RE='^snapcraft-zwave-js-ui-[0-9a-f]{32}$'
BUILD_RE='^https://api\.launchpad\.net/devel/~giaever-online/giaever-online-craft-remote-build/\+snap/snapcraft-zwave-js-ui-[0-9a-f]{32}/\+build/[0-9]+$'
WEB_RE='^https://launchpad\.net/~giaever-online/giaever-online-craft-remote-build/\+snap/snapcraft-zwave-js-ui-[0-9a-f]{32}/\+build/[0-9]+$'
ARCH_RE='^[a-z0-9]+$'

lp_get() { # <url> <out-file>; prints the HTTP code (000 on curl failure)
  local code
  code="$(curl -4 -sS --connect-timeout 30 --max-time 120 -o "$2" -w '%{http_code}' "$1")" || code=000
  printf '%s' "$code"
}

allowed_archs() { yq '.platforms | keys | .[]' < "$REPO_ROOT/snap/snapcraft.yaml"; }

map_state() {
  case "$1" in
    'Needs building'|'Dispatching build'|'Currently building'|'Gathering build output'|'Uploading build') echo queued ;;
    'Successfully built') echo built ;;
    *) echo failed ;;   # D6: unknown must never read as success or keep anyone waiting
  esac
}

recipe_from_log() {
  local log="$1" last
  [ -r "$log" ] || return 1
  last="$(grep -oE "Trying to (get|create) snap recipe 'snapcraft-zwave-js-ui-[0-9a-f]{32}'" "$log" | tail -n 1)" || true
  [ -n "$last" ] || return 1
  last="${last#*\'}"; last="${last%\'}"
  [[ $last =~ $RECIPE_RE ]] || return 1
  printf '%s\n' "$last"
}

state_cmd() {
  local recipe="${1-}" arch="${2-}" a ok=0 tmp code row bs self web
  if ! [[ $recipe =~ $RECIPE_RE ]]; then echo "lp-build.sh: invalid recipe" >&2; return 2; fi
  if ! [[ $arch =~ $ARCH_RE ]]; then echo "lp-build.sh: invalid arch" >&2; return 2; fi
  while IFS= read -r a; do [ "$a" = "$arch" ] && ok=1; done < <(allowed_archs)
  if [ "$ok" -ne 1 ]; then echo "lp-build.sh: arch not in snapcraft.yaml: $arch" >&2; return 2; fi

  tmp="$(mktemp)"
  code="$(lp_get "$LP_SNAP_API/$recipe/builds" "$tmp")"
  if [ "$code" = 404 ]; then rm -f "$tmp"; printf 'none\t\t\n'; return 0; fi
  if [ "$code" != 200 ]; then rm -f "$tmp"; printf 'error\t\t\n'; return 0; fi
  local jrc=0
  row="$(jq -r --arg a "$arch" '[.entries[]? | select(.arch_tag==$a)] | max_by(.datecreated) // empty | [.buildstate, .self_link, .web_link] | @tsv' < "$tmp" 2>/dev/null)" || jrc=$?
  rm -f "$tmp"
  if [ "$jrc" -ne 0 ]; then printf 'error\t\t\n'; return 0; fi
  if [ -z "$row" ]; then printf 'none\t\t\n'; return 0; fi
  IFS=$'\t' read -r bs self web <<< "$row"
  # @tsv escapes newlines/tabs, so a value with them will not match the regexes.
  if ! [[ $self =~ $BUILD_RE ]] || ! [[ $web =~ $WEB_RE ]]; then printf 'error\t\t\n'; return 0; fi
  printf '%s\t%s\t%s\n' "$(map_state "$bs")" "$self" "$web"
}

arch_allowed() { # <arch> — shape check plus snapcraft.yaml allow-list
  local arch="$1" a
  [[ $arch =~ $ARCH_RE ]] || return 1
  while IFS= read -r a; do [ "$a" = "$arch" ] && return 0; done < <(allowed_archs)
  return 1
}

# web URL of a build API URL (prefix swapped)
web_of() { printf '%s' "$LP_SNAP_WEB${1#"$LP_SNAP_API"}"; }

collect_fetch() { # <url> <part> <arch> <version>
  local url="$1" part="$2" arch="$3" version="$4" have_ver have_arch
  "$HERE/retry.sh" 3 "${LP_RETRY_DELAY:-15}" -- curl -4 -fL --proto =https --proto-redir =https --connect-timeout 30 --max-time 600 -o "$part" "$url" || return 1
  unsquashfs -l "$part" >/dev/null 2>&1 || return 1
  have_ver="$(unsquashfs -cat "$part" meta/snap.yaml 2>/dev/null | yq '.version')" || return 1
  [ "$have_ver" = "$version" ] || return 1
  have_arch="$(unsquashfs -cat "$part" meta/snap.yaml 2>/dev/null | yq '.architectures[]')" || return 1
  printf '%s\n' "$have_arch" | grep -qxF -- "$arch" || return 1
}

collect_cmd() {
  local build="${1-}" arch="${2-}" version="${3-}" dir="${4-}" web tmp code urls u name part final re
  if ! [[ $build =~ $BUILD_RE ]]; then echo "lp-build.sh: invalid build URL" >&2; return 2; fi
  if ! arch_allowed "$arch"; then echo "lp-build.sh: invalid arch" >&2; return 2; fi
  web="$(web_of "$build")"
  re="^https://launchpad\.net/~giaever-online/giaever-online-craft-remote-build/\\+snap/snapcraft-zwave-js-ui-[0-9a-f]{32}/\\+build/[0-9]+/\\+files/zwave-js-ui_[A-Za-z0-9.+~-]+_${arch}\\.snap\$"
  tmp="$(mktemp)"
  code="$(lp_get "$build?ws.op=getFileUrls" "$tmp")"
  if [ "$code" != 200 ]; then rm -f "$tmp"; echo "lp-build.sh: getFileUrls HTTP $code" >&2; return 1; fi
  urls="$(jq -r '.[] | select(type=="string" and (contains("\n")|not))' < "$tmp" 2>/dev/null)" || { rm -f "$tmp"; return 1; }
  rm -f "$tmp"
  local matches=() 
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    if [[ $u =~ $re ]] && [[ $u == "$web"/* ]]; then matches+=("$u"); fi
  done <<< "$urls"
  if [ "${#matches[@]}" -ne 1 ]; then echo "lp-build.sh: expected exactly one snap URL, got ${#matches[@]}" >&2; return 1; fi
  u="${matches[0]}"; name="${u##*/}"
  mkdir -p "$dir" || return 1
  part="$dir/$name.part"; final="$dir/$name"
  if ! collect_fetch "$u" "$part" "$arch" "$version"; then rm -f "$part" "$final"; return 1; fi
  mv "$part" "$final" || { rm -f "$part" "$final"; return 1; }
  printf '%s\n' "$final"
}

# One set of rules for a record's own fields (record-write and record-check).
record_fields_valid() { # recipe build web arch sha attempt
  local recipe="$1" build="$2" web="$3" arch="$4" sha="$5" attempt="$6" brecipe
  [[ $recipe =~ $RECIPE_RE ]] || return 1
  if [ -n "$build" ] || [ -n "$web" ]; then
    [[ $build =~ $BUILD_RE ]] || return 1
    brecipe="${build#"$LP_SNAP_API/"}"; brecipe="${brecipe%%/*}"
    [ "$brecipe" = "$recipe" ] || return 1
    [ "$web" = "$(web_of "$build")" ] || return 1
  fi
  arch_allowed "$arch" || return 1
  [[ $sha =~ ^[0-9a-f]{40}$ ]] || return 1
  [[ $attempt =~ ^[1-9][0-9]*$ ]] || return 1
}

record_write() {
  local out="${1-}" recipe="${2-}" build="${3-}" web="${4-}" arch="${5-}" sha="${6-}" attempt="${7-}" version="${8-}"
  if [ -z "$out" ] || ! record_fields_valid "$recipe" "$build" "$web" "$arch" "$sha" "$attempt"; then
    echo "lp-build.sh: invalid record field" >&2; return 2
  fi
  mkdir -p "$(dirname "$out")" || return 1
  jq -n --arg recipe "$recipe" --arg arch "$arch" --arg build "$build" --arg web "$web" \
    --arg sha "$sha" --argjson attempt "$attempt" --arg version "$version" \
    '{recipe:$recipe, arch:$arch, build:$build, web_link:$web, head_sha:$sha, run_attempt:$attempt, version:$version}' > "$out"
}

record_check() {
  local file="${1-}" arch="${2-}" sha="${3-}" want_attempt="" want_version="" row
  local rec_recipe rec_arch rec_build rec_web rec_sha rec_attempt rec_version
  shift 3 2>/dev/null || return 1
  while [ $# -gt 0 ]; do
    case "$1" in
      --attempt) want_attempt="${2-}"; shift 2 || return 1 ;;
      --version) want_version="${2-}"; shift 2 || return 1 ;;
      *) return 1 ;;
    esac
  done
  [ -f "$file" ] || return 1
  # @tsv escapes newlines and tabs, so an injected one stays a literal backslash and fails the regexes.
  row="$(jq -r 'select(type=="object" and (.recipe|type=="string") and (.arch|type=="string") and (.build|type=="string") and (.web_link|type=="string") and (.head_sha|type=="string") and (.run_attempt|type=="number") and (.version|type=="string")) | [.recipe,.arch,.build,.web_link,.head_sha,.run_attempt,.version] | @tsv' < "$file" 2>/dev/null)" || return 1
  [ -n "$row" ] || return 1
  row="${row//$'\t'/$'\037'}"
  IFS=$'\037' read -r rec_recipe rec_arch rec_build rec_web rec_sha rec_attempt rec_version <<< "$row"
  record_fields_valid "$rec_recipe" "$rec_build" "$rec_web" "$rec_arch" "$rec_sha" "$rec_attempt" || return 1
  [ "$rec_arch" = "$arch" ] || return 1
  [ "$rec_sha" = "$sha" ] || return 1
  [ -z "$want_attempt" ] || [ "$rec_attempt" = "$want_attempt" ] || return 1   # D10 attempt stamp
  [ -z "$want_version" ] || [ "$rec_version" = "$want_version" ] || return 1
  printf '%s\t%s\t%s\n' "$rec_recipe" "$rec_build" "$rec_web"
}

queued_archs() {
  local dir="${1-}" sha="${2-}" attempt="${3-}" published="${4-}" f arch row recipe build web item items=()
  if [ -d "$dir" ]; then
    for f in "$dir"/lp-queued-*.json; do
      [ -f "$f" ] || continue
      arch="${f##*/lp-queued-}"; arch="${arch%.json}"
      [[ $arch =~ $ARCH_RE ]] || continue
      case ",$published," in *",$arch,"*) continue ;; esac
      row="$(record_check "$f" "$arch" "$sha" --attempt "$attempt")" || continue
      IFS=$'\t' read -r recipe build web <<< "$row"
      [ -n "$web" ] || web="$LP_SNAP_WEB/$recipe"
      items+=("$arch=$web")
    done
  fi
  item=""
  if [ "${#items[@]}" -gt 0 ]; then
    item="$(printf '%s\n' "${items[@]}" | LC_ALL=C sort | paste -sd, -)"
  fi
  printf '%s\n' "$item"
}

main() {
  local sub="${1-}"
  [ $# -gt 0 ] && shift
  case "$sub" in
    recipe-from-log) recipe_from_log "${1-}" ;;
    state) state_cmd "$@" ;;
    collect) collect_cmd "$@" ;;
    record-write) record_write "$@" ;;
    record-check) record_check "$@" ;;
    queued-archs) queued_archs "$@" ;;
    *) echo "lp-build.sh: unknown subcommand $sub" >&2; return 64 ;;
  esac
}
main "$@"
