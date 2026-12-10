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
printf '%s\n' "\$all" >> "$w/curl.args"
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

mksnap() { # out version arch
  local d; d="$(mktemp -d)"; mkdir -p "$d/meta"
  yq ".version = \"$2\" | .architectures = [\"$3\"]" < "$FX/snap-yaml-arm64.yaml" > "$d/meta/snap.yaml"
  head -c 262144 /dev/urandom > "$d/payload"
  mksquashfs "$d" "$1" -noappend -quiet >/dev/null; rm -rf "$d"
}
WEB='https://launchpad.net/~giaever-online/giaever-online-craft-remote-build/+snap'
B_ARM="$API/$R_ARM/+build/3381504"; W_ARM="$WEB/$R_ARM/+build/3381504"
B_AMD="$API/$R_AMD/+build/3381400"; W_AMD="$WEB/$R_AMD/+build/3381400"
F_ARM="$(jq -r '.[0]' "$FX/files-arm64.json")"     # …/+files/zwave-js-ui_v11.27.3_arm64.snap
SHA="$(printf 'a%.0s' {1..40})"
nlines() { wc -l < "$1/curl.log" | tr -d ' '; }

# collect: set up a stub with a good (or given) snap served for F_ARM
collect_stub() { # <snap-version> <snap-arch> -> prints workdir
  local w; w="$(stub)"
  mksnap "$w/good" "$1" "$2"
  route "$w" "$B_ARM?ws.op=getFileUrls" "$FX/files-arm64.json"
  route "$w" "$F_ARM" "$w/good"
  echo "$w"
}
w="$(collect_stub v11.27.3 arm64)"
out="$(lb "$w" collect "$B_ARM" arm64 v11.27.3 "$w/out")"; rc=$?
check "collect: ok exit" "0" "$rc"
check "collect: ok prints the path" "$w/out/zwave-js-ui_v11.27.3_arm64.snap" "$out"
check "collect: ok file exists" "yes" "$([ -f "$w/out/zwave-js-ui_v11.27.3_arm64.snap" ] && echo yes || echo no)"
check "collect: real-shaped file name lands in dir and matches the publish glob" "zwave-js-ui_v11.27.3_arm64.snap" "$( cd "$w/out" && ls -1 zwave-js-ui*arm64.snap )"
check "collect: ok leaves no .part" "" "$(find "$w/out" -name '*.part')"
dl_args="$(grep -F -- "$F_ARM" "$w/curl.args")"; seen=""
for a in ' -4 ' ' --proto =https ' ' --proto-redir =https '; do
  case "$dl_args" in *"$a"*) seen="$seen ${a# }";; *) seen="$seen MISSING:${a# }";; esac
done
check "collect: download is IPv4 and https-only, redirects too (F4)" " -4  --proto =https  --proto-redir =https " "$seen"
rm -rf "$w"

w="$(collect_stub v11.27.3 arm64)"; head -c 100000 "$w/good" > "$w/trunc"; : > "$w/routes"
route "$w" "$B_ARM?ws.op=getFileUrls" "$FX/files-arm64.json"; route "$w" "$F_ARM" "$w/trunc"
lb "$w" collect "$B_ARM" arm64 v11.27.3 "$w/out" >/dev/null 2>&1; rc=$?
check "collect: truncated → exit 1, nothing left" "1:" "$rc:$(find "$w/out" -name '*.snap*')"; rm -rf "$w"

w="$(collect_stub v11.27.2 arm64)"
lb "$w" collect "$B_ARM" arm64 v11.27.3 "$w/out" >/dev/null 2>&1; rc=$?
check "collect: wrong version → exit 1, nothing left" "1:" "$rc:$(find "$w/out" -name '*.snap*')"; rm -rf "$w"
w="$(collect_stub v11.27.3 amd64)"
lb "$w" collect "$B_ARM" arm64 v11.27.3 "$w/out" >/dev/null 2>&1; rc=$?
check "collect: wrong arch → exit 1, nothing left" "1:" "$rc:$(find "$w/out" -name '*.snap*')"; rm -rf "$w"

w="$(collect_stub v11.27.3 arm64)"; : > "$w/routes"
route "$w" "$B_ARM?ws.op=getFileUrls" "$FX/files-arm64.json"; route "$w" "$F_ARM" "fail-once:$w/good"
lb "$w" collect "$B_ARM" arm64 v11.27.3 "$w/out" >/dev/null 2>&1; rc=$?
check "collect: dropped download retried → exit 0" "0" "$rc"
check "collect: dropped download retried → fetched twice" "2" "$(grep -c "$F_ARM" "$w/curl.log")"; rm -rf "$w"

for variant in 's/~giaever-online/~evil/:another owner' 's/giaever-online-craft-remote-build/other-project/:another project' \
  's/_arm64\.snap/_amd64.snap/:another arch' 's/_v11\.27\.3_/_v1?x=y_/:a query'; do
  w="$(stub)"
  sedexp="${variant%%:*}"
  jq -n --arg u "$(printf '%s' "$F_ARM" | sed -E "$sedexp")" '[$u]' > "$w/f.json"
  route "$w" "$B_ARM?ws.op=getFileUrls" "$w/f.json"
  lb "$w" collect "$B_ARM" arm64 v11.27.3 "$w/out" >/dev/null 2>&1; rc=$?
  check "collect: file URL of ${variant##*:} → exit 1" "1" "$rc"
  check "collect: file URL of ${variant##*:} → no download" "0" "$(grep -c '+files' "$w/curl.log")"; rm -rf "$w"
done

w="$(collect_stub v11.27.3 arm64)"; : > "$w/routes"
jq -n --arg u "$F_ARM" --arg v "${F_ARM/v11.27.3/v11.27.4}" '[$u,$v]' > "$w/f2.json"
route "$w" "$B_ARM?ws.op=getFileUrls" "$w/f2.json"; route "$w" "${F_ARM/v11.27.3/v11.27.4}" "$w/good"
lb "$w" collect "$B_ARM" arm64 v11.27.3 "$w/out" >/dev/null 2>&1; rc=$?
check "collect: two matching URLs → exit 1" "1" "$rc"
check "collect: two matching URLs → no download" "0" "$(grep -c '+files' "$w/curl.log")"; rm -rf "$w"

for bad in 'https://api.launchpad.net.evil.com/devel/~giaever-online/giaever-online-craft-remote-build/+snap/'"$R_ARM"'/+build/1' \
  "$API/$R_ARM/+build/1/../../x" "$API/$R_ARM/+build/1?ws.op=x" "$B_ARM"$'\nhttps://evil'; do
  w="$(stub)"; lb "$w" collect "$bad" arm64 v11.27.3 "$w/out" >/dev/null 2>&1; rc=$?
  check "collect: invalid build URL [${bad: -24}] → exit 2, no network" "2:0" "$rc:$(nlines "$w")"; rm -rf "$w"
done

# record-write / record-check
w="$(mktemp -d)"
out="$(lb "$w" record-write "$w/d/rec.json" "$R_ARM" "$B_ARM" "$W_ARM" arm64 "$SHA" 1 v11.27.3; echo "rc=$?")"
check "record: write exits 0" "rc=0" "$out"
printf '%s\t%s\t%s\n' "$R_ARM" "$B_ARM" "$W_ARM" > "$w/want"
lb "$w" record-check "$w/d/rec.json" arm64 "$SHA" --attempt 1 --version v11.27.3 > "$w/got"; rc=$?
check "record: round trip exit" "0" "$rc"
check "record: round trip output" "$(cat "$w/want")" "$(cat "$w/got")"
check "record: run_attempt is a number" "number" "$(jq -r '.run_attempt|type' "$w/d/rec.json")"
check "record: keys" "arch,build,head_sha,recipe,run_attempt,version,web_link" "$(jq -r 'keys|join(",")' "$w/d/rec.json")"
lb "$w" record-check "$w/d/rec.json" arm64 "$SHA" >/dev/null; check "record-check: no flags is fine" "0" "$?"
rm -rf "$w"

w="$(mktemp -d)"
lb "$w" record-write "$w/e.json" "$R_ARM" "" "" arm64 "$SHA" 3 v11.27.3; rc=$?
check "record: empty build/web allowed (P5) exit" "0" "$rc"
check "record: empty build/web round trip" "$(printf '%s\t\t' "$R_ARM")" "$(lb "$w" record-check "$w/e.json" arm64 "$SHA" --attempt 3)"
rm -rf "$w"

w="$(mktemp -d)"
rw() { lb "$w" record-write "$w/x.json" "$@" >/dev/null 2>&1; echo "$?:$([ -e "$w/x.json" ] && echo file || echo none)"; }
check "record-write refuses a bad recipe" "2:none" "$(rw 'snapcraft-zwave-js-ui-XYZ' "$B_ARM" "$W_ARM" arm64 "$SHA" 1 v1)"
check "record-write refuses a build of another recipe" "2:none" "$(rw "$R_ARM" "$B_AMD" "$W_AMD" arm64 "$SHA" 1 v1)"
check "record-write refuses a web URL that is not the build's" "2:none" "$(rw "$R_ARM" "$B_ARM" "$W_AMD" arm64 "$SHA" 1 v1)"
check "record-write refuses a build without its web URL" "2:none" "$(rw "$R_ARM" "$B_ARM" "" arm64 "$SHA" 1 v1)"
check "record-write refuses arch s390x" "2:none" "$(rw "$R_ARM" "$B_ARM" "$W_ARM" s390x "$SHA" 1 v1)"
check "record-write refuses a 39-hex sha" "2:none" "$(rw "$R_ARM" "$B_ARM" "$W_ARM" arm64 "${SHA%a}" 1 v1)"
check "record-write refuses attempt 0" "2:none" "$(rw "$R_ARM" "$B_ARM" "$W_ARM" arm64 "$SHA" 0 v1)"
check "record-write refuses a newline-injected recipe" "2:none" "$(rw "$R_ARM"$'\nevil' "$B_ARM" "$W_ARM" arm64 "$SHA" 1 v1)"
check "record-write refuses a newline-injected build" "2:none" "$(rw "$R_ARM" "$B_ARM"$'\nx' "$W_ARM" arm64 "$SHA" 1 v1)"
check "record-write refuses a newline-injected sha" "2:none" "$(rw "$R_ARM" "$B_ARM" "$W_ARM" arm64 "$SHA"$'\nx' 1 v1)"
rm -rf "$w"

w="$(mktemp -d)"
lb "$w" record-write "$w/rec.json" "$R_ARM" "$B_ARM" "$W_ARM" arm64 "$SHA" 1 v11.27.3
rc_() { lb "$w" record-check "$@" > "$w/o" 2>&1; echo "$?:$(cat "$w/o")"; }
check "record-check: wrong arch → exit 1" "1:" "$(rc_ "$w/rec.json" amd64 "$SHA")"
check "record-check: wrong head sha → exit 1" "1:" "$(rc_ "$w/rec.json" arm64 "$(printf 'b%.0s' {1..40})")"
check "record-check: --attempt 2 against attempt 1 → exit 1" "1:" "$(rc_ "$w/rec.json" arm64 "$SHA" --attempt 2)"
check "record-check: --version v0 → exit 1" "1:" "$(rc_ "$w/rec.json" arm64 "$SHA" --version v0)"
echo 'not json' > "$w/bad.json"
check "record-check: non-JSON → exit 1" "1:" "$(rc_ "$w/bad.json" arm64 "$SHA")"
check "record-check: missing file → exit 1" "1:" "$(rc_ "$w/none.json" arm64 "$SHA")"
jq '.recipe="snapcraft-other-8a4e5d0572bee0bdc458a81c1211063f"' "$w/rec.json" > "$w/edit.json"
check "record-check: hand-edited recipe → exit 1" "1:" "$(rc_ "$w/edit.json" arm64 "$SHA")"
jq --arg r "$R_ARM"$'\nevil' '.recipe=$r' "$w/rec.json" > "$w/nl1.json"
check "record-check rejects a newline-injected recipe" "1:" "$(rc_ "$w/nl1.json" arm64 "$SHA")"
jq --arg u "$W_ARM"$'\nhttps://evil' '.web_link=$u' "$w/rec.json" > "$w/nl2.json"
check "record-check rejects a newline-injected web_link" "1:" "$(rc_ "$w/nl2.json" arm64 "$SHA")"
jq '.run_attempt="1"' "$w/rec.json" > "$w/str.json"
check "record-check: run_attempt as a string → exit 1" "1:" "$(rc_ "$w/str.json" arm64 "$SHA")"
rm -rf "$w"

w="$(stub)"; lb "$w" collect "$B_ARM"$'\nhttps://evil' arm64 v11.27.3 "$w/out" >/dev/null 2>&1; rc=$?
check "collect: newline-injected build URL → exit 2, no network" "2:0" "$rc:$(nlines "$w")"; rm -rf "$w"

# queued-archs
w="$(mktemp -d)"
lb "$w" record-write "$w/lp-queued-amd64.json" "$R_AMD" "$B_AMD" "$W_AMD" amd64 "$SHA" 2 v1
lb "$w" record-write "$w/lp-queued-arm64.json" "$R_ARM" "$B_ARM" "$W_ARM" arm64 "$SHA" 1 v1
lb "$w" record-write "$w/lp-queued-armhf.json" "$R_ARM" "" "" armhf "$SHA" 2 v1
out="$(lb "$w" queued-archs "$w" "$SHA" 2 armhf)"; rc=$?
check "queued-archs ignores an older attempt" "amd64=$W_AMD" "$out"
check "queued-archs exits 0" "0" "$rc"
out="$(lb "$w" queued-archs "$w" "$SHA" 2 '')"
check "queued-archs: empty web falls back to recipe page, sorted, comma-joined" "amd64=$W_AMD,armhf=$WEB/$R_ARM" "$out"
out="$(lb "$w" queued-archs "$w" "$(printf 'b%.0s' {1..40})" 2 '')"
check "queued-archs: other head sha → empty line" "" "$out"
echo 'junk' > "$w/lp-queued-amd64.json"
check "queued-archs: invalid record skipped" "armhf=$WEB/$R_ARM" "$(lb "$w" queued-archs "$w" "$SHA" 2 '')"
rm -rf "$w"
out="$(lb "$SCR" queued-archs "$SCR/nodir" "$SHA" 1 ''; echo "rc=$?")"
check "queued-archs: missing dir → empty line, exit 0" "$(printf '\nrc=0')" "$out"

# unknown subcommand
bash "$LB" bogus >/dev/null 2>&1; rc=$?; check "unknown subcommand → exit 64" "64" "$rc"

if [ "$fail" -eq 0 ]; then echo "All lp-build tests passed."; else echo "Some lp-build tests FAILED."; fi
exit "$fail"
