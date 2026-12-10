#!/usr/bin/env bash
# Unit tests for lp-build.sh. No network: a stub curl serves fixtures/lp/*.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LB="$HERE/lp-build.sh"; FX="$HERE/fixtures/lp"
API='https://api.launchpad.net/devel/~giaever-online/giaever-online-craft-remote-build/+snap'
R_AMD='snapcraft-zwave-js-ui-8a4e5d0572bee0bdc458a81c1211063f'
R_ARM='snapcraft-zwave-js-ui-6894052566200f22be4f1f73cc7e0210'
fail=0
check() { if [ "$2" = "$3" ]; then printf 'ok   - %s\n' "$1"; else printf 'FAIL - %s\n       expected: [%s]\n       actual:   [%s]\n' "$1" "$2" "$3"; fail=1; fi; }

# stub curl. routes: "<exact url>\t<file | 404 | 500 | hang | fail-once:<file>>"
stub() {
  local w; w="$(mktemp -d)"; mkdir -p "$w/bin"; : > "$w/routes"; : > "$w/curl.log"
  cat > "$w/bin/curl" <<EOF
#!/usr/bin/env bash
out=""; url=""; wfmt=""; all=" \$* "
while [ \$# -gt 0 ]; do case "\$1" in -o) out="\$2"; shift 2;; -w) wfmt="\$2"; shift 2;; https://*) url="\$1"; shift;; *) shift;; esac; done
echo "\$url" >> "$w/curl.log"
r="\$(awk -F'\t' -v u="\$url" '\$1==u {print \$2; exit}' "$w/routes")"
code=200
case "\$r" in
  "")   code=404; : > "\${out:-/dev/null}" ;;
  404|500) code="\$r"; echo '{}' > "\${out:-/dev/null}" ;;
  hang) [ -n "\$wfmt" ] && printf 000; exit 28 ;;
  fail-once:*) f="\${r#fail-once:}"; m="$w/once.\$(printf '%s' "\$url" | md5sum | cut -c1-8)"
        if [ ! -e "\$m" ]; then : > "\$m"; head -c 100 "\$f" > "\${out:-/dev/stdout}"; exit 56; fi
        cat "\$f" > "\${out:-/dev/stdout}" ;;
  *) cat "\$r" > "\${out:-/dev/stdout}" ;;
esac
[ -n "\$wfmt" ] && printf '%s' "\$code"
case "\$code" in 200) exit 0;; *) case "\$all" in *" -f "*|*" -fL "*|*" -fsS "*) exit 22;; esac; exit 0;; esac
EOF
  chmod +x "$w/bin/curl"; echo "$w"
}
route() { printf '%s\t%s\n' "$2" "$3" >> "$1/routes"; }
lb() { local w="$1"; shift; PATH="$w/bin:$PATH" LP_RETRY_DELAY=0 bash "$LB" "$@"; }
# Fixture variant: amd64's single entry with another buildstate.
with_state() { jq --arg s "$1" '.entries[0].buildstate=$s' "$FX/builds-amd64.json"; }
# state helper: serve JSON text $2 for amd64 builds, run `state $R_AMD amd64`, print stdout.
state_with() { local w; w="$(stub)"; printf '%s' "$1" > "$w/b.json"; route "$w" "$API/$R_AMD/builds" "$w/b.json"; lb "$w" state "$R_AMD" amd64; rm -rf "$w"; }

SCR="$(mktemp -d)"; trap 'rm -rf "$SCR"' EXIT

# recipe-from-log
check "log: recipe found"          "$R_AMD" "$(bash "$LB" recipe-from-log "$FX/snapcraft-handover.log")"
printf 'Pending: amd64\n' > "$SCR/nolog"
bash "$LB" recipe-from-log "$SCR/nolog" >/dev/null; rc=$?; check "log: none → exit 1" "1" "$rc"
check "log: none prints nothing" "" "$(bash "$LB" recipe-from-log "$SCR/nolog")"
{ cat "$FX/snapcraft-handover.log"; printf "2026-12-10 02:00:00.000 Trying to create snap recipe '%s' (attempt 1/6)\n" "$R_ARM"; } > "$SCR/two"
check "log: two names → the last one" "$R_ARM" "$(bash "$LB" recipe-from-log "$SCR/two")"

# D6, one line per state, all through the stub
for pair in "Needs building:queued" "Dispatching build:queued" "Currently building:queued" \
  "Gathering build output:queued" "Uploading build:queued" "Successfully built:built" \
  "Failed to build:failed" "Chroot problem:failed" "Build for superseded Source:failed" \
  "Failed to upload:failed" "Cancelling build:failed" "Cancelled build:failed" "Some new state:failed"; do
  w="$(stub)"; with_state "${pair%%:*}" > "$w/b.json"; route "$w" "$API/$R_AMD/builds" "$w/b.json"
  check "D6: ${pair%%:*} → ${pair##*:}" "${pair##*:}" "$(lb "$w" state "$R_AMD" amd64 | cut -f1)"
  rm -rf "$w"
done

# queued prints build + web
out="$(state_with "$(cat "$FX/builds-amd64.json")")"
check "state: queued prints build" "$(jq -r '.entries[0].self_link' "$FX/builds-amd64.json")" "$(printf '%s' "$out" | cut -f2)"
check "state: queued prints web"   "$(jq -r '.entries[0].web_link' "$FX/builds-amd64.json")" "$(printf '%s' "$out" | cut -f3)"

# newest per arch wins
check "state: newest per arch wins (queued newest)" "queued" "$(state_with "$(jq '.entries += [(.entries[0] | .buildstate="Failed to build" | .datecreated="2026-12-09T00:00:00+00:00")]' "$FX/builds-amd64.json")" | cut -f1)"
check "state: newest per arch wins (failed newest)" "failed" "$(state_with "$(jq '.entries += [(.entries[0] | .buildstate="Failed to build" | .datecreated="2026-12-11T00:00:00+00:00")]' "$FX/builds-amd64.json")" | cut -f1)"

# no entry for arch
w="$(stub)"; route "$w" "$API/$R_AMD/builds" "$FX/builds-amd64.json"
out="$(lb "$w" state "$R_AMD" arm64)"
check "state: no entry for arch → none" "none" "$(printf '%s' "$out" | cut -f1)"
check "state: none has empty urls" "none		" "$out"
rm -rf "$w"

# 404 / 500 / hang / not JSON
w="$(stub)"; route "$w" "$API/$R_AMD/builds" 404
check "state: 404 → none" "none" "$(lb "$w" state "$R_AMD" amd64 | cut -f1)"; rm -rf "$w"
w="$(stub)"; route "$w" "$API/$R_AMD/builds" 500
out="$(lb "$w" state "$R_AMD" amd64)"
check "state: 500 → error" "error" "$(printf '%s' "$out" | cut -f1)"
check "state: error has empty urls" "error		" "$out"; rm -rf "$w"
w="$(stub)"; route "$w" "$API/$R_AMD/builds" hang
check "state: curl timeout → error" "error" "$(lb "$w" state "$R_AMD" amd64 | cut -f1)"; rm -rf "$w"
w="$(stub)"; echo '<html>' > "$w/h.html"; route "$w" "$API/$R_AMD/builds" "$w/h.html"
check "state: not JSON → error" "error" "$(lb "$w" state "$R_AMD" amd64 | cut -f1)"; rm -rf "$w"

# foreign self_link
check "state: entry self_link of another project → error" "error" \
  "$(state_with "$(jq '.entries[0].self_link |= sub("~giaever-online";"~evil")' "$FX/builds-amd64.json")" | cut -f1)"
check "state: entry web_link of another project → error" "error" \
  "$(state_with "$(jq '.entries[0].web_link |= sub("~giaever-online";"~evil")' "$FX/builds-amd64.json")" | cut -f1)"
check "state: entry self_link with an embedded newline → error" "error" \
  "$(state_with "$(jq '.entries[0].self_link |= . + "\nhttps://evil"' "$FX/builds-amd64.json")" | cut -f1)"

# invalid input: exit 2, no network
for bad in '../x' 'snapcraft-zwave-js-ui-XYZ' "${R_AMD}?ws.op=x" 'snapcraft-other-8a4e5d0572bee0bdc458a81c1211063f'; do
  w="$(stub)"; lb "$w" state "$bad" amd64 >/dev/null 2>&1; rc=$?
  check "state: invalid recipe [$bad] → exit 2" "2" "$rc"
  check "state: invalid recipe [$bad] → no network" "0" "$(wc -l < "$w/curl.log" | tr -d ' ')"; rm -rf "$w"
done
w="$(stub)"; lb "$w" state "$R_AMD" s390x >/dev/null 2>&1; rc=$?
check "state: arch not in snapcraft.yaml → exit 2" "2" "$rc"
check "state: arch not in snapcraft.yaml → no network" "0" "$(wc -l < "$w/curl.log" | tr -d ' ')"; rm -rf "$w"
w="$(stub)"; lb "$w" state "$R_AMD"$'\nevil' amd64 >/dev/null 2>&1; rc=$?
check "state: newline-injected recipe → exit 2" "2" "$rc"
check "state: newline-injected recipe → no network" "0" "$(wc -l < "$w/curl.log" | tr -d ' ')"; rm -rf "$w"
w="$(stub)"; lb "$w" state "$R_AMD" $'amd64\nevil' >/dev/null 2>&1; rc=$?
check "state: newline-injected arch → exit 2" "2" "$rc"
check "state: newline-injected arch → no network" "0" "$(wc -l < "$w/curl.log" | tr -d ' ')"; rm -rf "$w"

# unknown subcommand
bash "$LB" bogus >/dev/null 2>&1; rc=$?; check "unknown subcommand → exit 64" "64" "$rc"

if [ "$fail" -eq 0 ]; then echo "All lp-build tests passed."; else echo "Some lp-build tests FAILED."; fi
exit "$fail"
