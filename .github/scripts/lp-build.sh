#!/usr/bin/env bash
# lp-build.sh — helpers for handing a Launchpad build over (W-12).
#   recipe-from-log <log-file>   print the last snap recipe name in a snapcraft log (exit 1: none)
#   state <recipe> <arch>        print "<state>\t<build-api-url>\t<build-web-url>"
#                                state: queued|built|failed|none|error
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LP_SNAP_API='https://api.launchpad.net/devel/~giaever-online/giaever-online-craft-remote-build/+snap'
# shellcheck disable=SC2034  # used by later subcommands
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

main() {
  local sub="${1-}"
  [ $# -gt 0 ] && shift
  case "$sub" in
    recipe-from-log) recipe_from_log "${1-}" ;;
    state) state_cmd "$@" ;;
    *) echo "lp-build.sh: unknown subcommand $sub" >&2; return 64 ;;
  esac
}
main "$@"
