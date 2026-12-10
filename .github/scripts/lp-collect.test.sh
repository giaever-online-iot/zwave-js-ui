#!/usr/bin/env bash
# Unit tests for lp-collect.sh. No network: a stub gh serves JSON/zip files from $w/routes,
# a stub LP_BUILD answers `state` from $w/states and delegates record-check to the real script.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LC="$HERE/lp-collect.sh"; LB="$HERE/lp-build.sh"
REPO=giaever-online-iot/zwave-js-ui
R_AMD='snapcraft-zwave-js-ui-8a4e5d0572bee0bdc458a81c1211063f'
R_ARM='snapcraft-zwave-js-ui-6894052566200f22be4f1f73cc7e0210'
SHA1=1111111111111111111111111111111111111111
SHA2=2222222222222222222222222222222222222222
SHA3=3333333333333333333333333333333333333333
fail=0
check() { if [ "$2" = "$3" ]; then printf 'ok   - %s\n' "$1"; else printf 'FAIL - %s\n       expected: [%s]\n       actual:   [%s]\n' "$1" "$2" "$3"; fail=1; fi; }

SCR="$(mktemp -d)"; trap 'rm -rf "$SCR"' EXIT

# New world: stub gh + stub lp-build in a fresh dir; prints its path.
stub() {
  local w; w="$(mktemp -d "$SCR/w.XXXXXX")"; mkdir -p "$w/bin" "$w/zips" "$w/tmp"
  : > "$w/routes"; : > "$w/gh.log"; : > "$w/states"; : > "$w/pulls.jsonl"; echo 100 > "$w/aid"
  cat > "$w/bin/gh" <<EOS
#!/usr/bin/env bash
[ "\$1" = api ] || exit 2
shift; method=GET
if [ "\$1" = -X ]; then method="\$2"; shift 2; fi
path="\$1"
echo "\$method \$path" >> "$w/gh.log"
[ "\$method" = POST ] && exit 0
f="\$(awk -F'\t' -v p="\$path" 'p ~ \$1 {print \$2; exit}' "$w/routes")"
[ -n "\$f" ] || exit 1
cat "\$f"
EOS
  cat > "$w/lpb" <<EOS
#!/usr/bin/env bash
case "\$1" in
  record-check) exec bash "$LB" "\$@" ;;
  state) st="\$(awk -v a="\$3" '\$1==a {print \$2; exit}' "$w/states")"; printf '%s\t\t\n' "\${st:-none}" ;;
  *) exit 64 ;;
esac
EOS
  chmod +x "$w/bin/gh" "$w/lpb"; echo "$w"
}
route() { printf '%s\t%s\n' "$2" "$3" >> "$1/routes"; }

# add_pr <w> <n> <pr-head> <run-id> <run-head> <status> <conclusion> <attempt> <head-repo|null>
add_pr() {
  local w="$1" n="$2" prh="$3" rid="$4" runh="$5" st="$6" con="$7" att="$8" hr="$9"
  jq -nc --argjson n "$n" --arg sha "$prh" --arg hr "$hr" \
    '{number:$n, head:{sha:$sha, repo:(if $hr=="null" then null else {full_name:$hr} end)}}' >> "$w/pulls.jsonl"
  jq -s '.' "$w/pulls.jsonl" > "$w/pulls.json"
  jq -n --argjson rid "$rid" --arg h "$runh" --arg st "$st" --arg con "$con" --argjson att "$att" \
    '{workflow_runs:[{id:($rid-1), run_number:1, run_attempt:1, head_sha:$h, status:"completed", conclusion:"failure"},
                     {id:$rid, run_number:2, run_attempt:$att, head_sha:$h, status:$st, conclusion:(if $con=="null" then null else $con end)}]}' > "$w/runs-$n.json"
  echo '{"artifacts":[]}' > "$w/arts-$rid.json"; : > "$w/arts-$rid.lines"
  route "$w" '^repos/[^/]+/[^/]+/pulls\?' "$w/pulls.json"
  jq -n --argjson n "$n" --arg sha "$prh" '{number:$n, head:{sha:$sha}}' > "$w/pull-$n.json"   # F5 re-read before the POST
  route "$w" "^repos/[^/]+/[^/]+/pulls/$n\$" "$w/pull-$n.json"
  route "$w" "workflows/pr-build-snap\\.yml/runs\\?head_sha=$prh&event=pull_request&per_page=10\$" "$w/runs-$n.json"
  route "$w" "actions/runs/$rid/artifacts\\?per_page=100\$" "$w/arts-$rid.json"
}
# add_art <w> <run-id> <arch> <json-file>: zip a record file into an artifact and list it
add_art() {
  local w="$1" rid="$2" arch="$3" rec="$4" aid d
  aid="$(cat "$w/aid")"; echo $((aid + 1)) > "$w/aid"
  d="$w/zips/$aid"; mkdir -p "$d"; cp "$rec" "$d/lp-queued-$arch.json"
  (cd "$d" && zip -q -j "$w/zips/$aid.zip" "lp-queued-$arch.json")
  jq -nc --argjson id "$aid" --arg name "lp-queued-$arch" --argjson sz "$(stat -c %s "$w/zips/$aid.zip")" \
    '{id:$id, name:$name, expired:false, size_in_bytes:$sz}' >> "$w/arts-$rid.lines"
  jq -s '{artifacts:.}' "$w/arts-$rid.lines" > "$w/arts-$rid.json"
  route "$w" "actions/artifacts/$aid/zip\$" "$w/zips/$aid.zip"
}
# add_rec <w> <run-id> <arch> <attempt> <head-sha>: a real record via lp-build.sh record-write
add_rec() {
  local w="$1" rid="$2" arch="$3" att="$4" sha="$5" r="$R_AMD"
  [ "$arch" = arm64 ] && r="$R_ARM"
  bash "$LB" record-write "$w/rec-$rid-$arch.json" "$r" "" "" "$arch" "$sha" "$att" v1.2.3 || echo "record-write failed" >&2
  add_art "$w" "$rid" "$arch" "$w/rec-$rid-$arch.json"
}
states() { local w="$1"; shift; printf '%s\n' "$@" > "$w/states"; }   # "amd64 built" …
# run the collector in world $1 (extra env as further args); sets OUT and RC
run() {
  local w="$1"; shift
  OUT="$(env REPO="$REPO" GH_TOKEN=x PATH="$w/bin:$PATH" LP_BUILD="$w/lpb" RUNNER_TEMP="$w/tmp" "$@" bash "$LC" 2>&1)"; RC=$?
}
posts() { grep -c '^POST ' "$1/gh.log"; }
line() { printf '%s\n' "$OUT" | grep "^#$1:"; }

# standard failed-run world, run 111, head $SHA1, attempt $1
std() { local w; w="$(stub)"; add_pr "$w" 266 "$SHA1" 111 "$SHA1" completed failure "${1:-1}" "$REPO"; echo "$w"; }

w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; add_rec "$w" 111 arm64 1 "$SHA1"; states "$w" "amd64 built" "arm64 failed"
run "$w"
check "rerun when every recorded arch is final: one POST" "POST repos/$REPO/actions/runs/111/rerun-failed-jobs" "$(grep '^POST ' "$w/gh.log")"
check "rerun when every recorded arch is final: line" "#266: rerun (amd64=built,arm64=failed)" "$(line 266)"
check "rerun: exit 0" "0" "$RC"

w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; add_rec "$w" 111 arm64 1 "$SHA1"; states "$w" "amd64 none" "arm64 built"
run "$w"; check "rerun when a recorded arch reads none (RF3)" "1" "$(posts "$w")"

w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; add_rec "$w" 111 arm64 1 "$SHA1"; states "$w" "amd64 built" "arm64 queued"
run "$w"
check "skip while one arch is still queued: no POST" "0" "$(posts "$w")"
check "skip while one arch is still queued: line" "#266: skip (waiting: amd64=built,arm64=queued)" "$(line 266)"

w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 error"
run "$w"
check "skip while an arch reads error (RF1): no POST" "0" "$(posts "$w")"
check "skip while an arch reads error (RF1): line" "#266: skip (waiting: amd64=error)" "$(line 266)"

w="$(stub)"; add_pr "$w" 266 "$SHA1" 111 "$SHA2" completed failure 1 "$REPO"; add_rec "$w" 111 amd64 1 "$SHA2"; states "$w" "amd64 built"
run "$w"
check "skip: run head ≠ PR head: no POST" "0" "$(posts "$w")"
check "skip: run head ≠ PR head: line" "#266: skip (run head is not the PR head)" "$(line 266)"

w="$(std 2)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"
run "$w"
check "skip: record from an older attempt: no POST" "0" "$(posts "$w")"
check "skip: record from an older attempt: line" "#266: skip (no valid record for attempt 2)" "$(line 266)"

w="$(std)"
jq -n --arg sha "$SHA1" '{recipe:"snapcraft-other-8a4e5d0572bee0bdc458a81c1211063f", arch:"amd64", build:"", web_link:"", head_sha:$sha, run_attempt:1, version:"v1"}' > "$w/bad.json"
add_art "$w" 111 amd64 "$w/bad.json"; states "$w" "amd64 built"
run "$w"
check "skip: invalid record: no POST" "0" "$(posts "$w")"
check "skip: invalid record: line" "#266: skip (no valid record for attempt 1)" "$(line 266)"

w="$(std)"; run "$w"
check "skip: no records: no POST" "0" "$(posts "$w")"
check "skip: no records: line" "#266: skip (no records)" "$(line 266)"

w="$(stub)"; add_pr "$w" 266 "$SHA1" 111 "$SHA1" completed success 1 "$REPO"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"
run "$w"
check "skip: run succeeded: no POST" "0" "$(posts "$w")"
check "skip: run succeeded: line" "#266: skip (run not failed)" "$(line 266)"
check "skip: run succeeded: no artifact listing" "0" "$(grep -c 'artifacts' "$w/gh.log")"

w="$(stub)"; add_pr "$w" 266 "$SHA1" 111 "$SHA1" in_progress null 1 "$REPO"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"
run "$w"
check "skip: run in progress: no POST" "0" "$(posts "$w")"
check "skip: run in progress: line" "#266: skip (run not failed)" "$(line 266)"
check "skip: run in progress: no artifact listing" "0" "$(grep -c 'artifacts' "$w/gh.log")"

w="$(stub)"; add_pr "$w" 266 "$SHA1" 111 "$SHA1" completed failure 1 someone/zwave-js-ui; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"
run "$w"
check "skip: fork PR: no POST" "0" "$(posts "$w")"
check "skip: fork PR: line" "#266: skip (fork)" "$(line 266)"
check "skip: fork PR: no runs listing" "0" "$(grep -c '/runs?' "$w/gh.log")"

w="$(stub)"; add_pr "$w" 266 "$SHA1" 111 "$SHA1" completed failure 1 null; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"
run "$w"
check "skip: deleted fork: no POST" "0" "$(posts "$w")"
check "skip: deleted fork: line" "#266: skip (fork)" "$(line 266)"
check "skip: deleted fork: no runs listing" "0" "$(grep -c '/runs?' "$w/gh.log")"

w="$(std 10)"; add_rec "$w" 111 amd64 10 "$SHA1"; states "$w" "amd64 built"
run "$w"
check "cap: attempt 10: no POST" "0" "$(posts "$w")"
check "cap: attempt 10: line" "#266: cap (attempt 10)" "$(line 266)"
check "cap: attempt 10: warning" "1" "$(printf '%s\n' "$OUT" | grep -c '^::warning::#266: run 111 reached attempt 10; the collector stops re-running it')"

w="$(std 10)"; add_rec "$w" 111 amd64 10 "$SHA1"; states "$w" "amd64 queued"
run "$w"
check "cap: no warning while still waiting: no POST" "0" "$(posts "$w")"
check "cap: no warning while still waiting: line" "#266: skip (waiting: amd64=queued)" "$(line 266)"
check "cap: no warning while still waiting: no warning" "0" "$(printf '%s\n' "$OUT" | grep -c '^::warning::')"

w="$(std 9)"; add_rec "$w" 111 amd64 9 "$SHA1"; states "$w" "amd64 built"
run "$w"; check "cap: attempt 9 still re-runs" "1" "$(posts "$w")"

w="$(std 3)"; add_rec "$w" 111 amd64 3 "$SHA1"; states "$w" "amd64 built"
run "$w" LP_COLLECT_MAX_ATTEMPTS=3
check "cap: LP_COLLECT_MAX_ATTEMPTS is honoured" "#266: cap (attempt 3)" "$(line 266)"

w="$(std)"; add_pr "$w" 270 "$SHA3" 222 "$SHA3" completed failure 1 "$REPO"
add_rec "$w" 111 amd64 1 "$SHA1"; add_rec "$w" 222 amd64 1 "$SHA3"
states "$w" "amd64 built"
# distinct states per PR are not possible with one table, so make #270 wait through its own recipe: arm64
rm -f "$w/arts-222.lines" "$w/rec-222-amd64.json"; echo '{"artifacts":[]}' > "$w/arts-222.json"; add_rec "$w" 222 arm64 1 "$SHA3"
states "$w" "amd64 built" "arm64 queued"
run "$w"
check "two PRs: exactly one POST" "1" "$(posts "$w")"
check "two PRs: the POST is for #266's run" "POST repos/$REPO/actions/runs/111/rerun-failed-jobs" "$(grep '^POST ' "$w/gh.log")"
check "two PRs: #270 waits" "#270: skip (waiting: arm64=queued)" "$(line 270)"

w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"
run "$w"
check "runs query asks for head_sha" "1" "$(grep -c "^GET .*runs?head_sha=$SHA1&" "$w/gh.log")"
check "runs query asks for event=pull_request" "1" "$(grep -c 'event=pull_request' "$w/gh.log")"

w="$(std)"; add_pr "$w" 270 "$SHA3" 222 "$SHA3" completed failure 1 "$REPO"
add_rec "$w" 111 amd64 1 "$SHA1"; add_rec "$w" 222 amd64 1 "$SHA3"; states "$w" "amd64 built"
grep -v "head_sha=$SHA1" "$w/routes" > "$w/routes.new"; mv "$w/routes.new" "$w/routes"
run "$w"
check "gh failure for one PR: one POST (#270)" "POST repos/$REPO/actions/runs/222/rerun-failed-jobs" "$(grep '^POST ' "$w/gh.log")"
check "gh failure for one PR: exit 0" "0" "$RC"
check "gh failure for one PR: warning" "1" "$(printf '%s\n' "$OUT" | grep -c '^::warning::#266')"
check "gh failure for one PR: #270 handled" "#270: rerun (amd64=built)" "$(line 270)"

# F5: the PR head may move between the tick's list read and the POST; re-read it right before.
w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"
jq -n --arg sha "$SHA2" '{number:266, head:{sha:$sha}}' > "$w/pull-266.json"
run "$w"
check "head moved before the POST: no POST" "0" "$(posts "$w")"
check "head moved before the POST: line" "#266: skip (head moved)" "$(line 266)"
check "head moved before the POST: re-read the PR" "1" "$(grep -c "^GET repos/$REPO/pulls/266\$" "$w/gh.log")"
check "head moved before the POST: exit 0" "0" "$RC"
w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"
grep -v 'pulls/266' "$w/routes" > "$w/routes.new"; mv "$w/routes.new" "$w/routes"
run "$w"
check "PR re-read fails: no POST" "0" "$(posts "$w")"
check "PR re-read fails: warning" "1" "$(printf '%s\n' "$OUT" | grep -c '^::warning::#266: ')"
check "PR re-read fails: exit 0" "0" "$RC"
w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"
jq -n '{number:266, head:{sha:"not-a-sha"}}' > "$w/pull-266.json"
run "$w"; check "PR re-read returns no valid sha: no POST" "0" "$(posts "$w")"

# extra hardening: the artifact name is matched as a whole string, size and expiry are honoured
w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"
jq '.artifacts[0].name="lp-queued-amd64x"' "$w/arts-111.json" > "$w/a.json" && mv "$w/a.json" "$w/arts-111.json"
run "$w"; check "artifact name must match whole string" "#266: skip (no records)" "$(line 266)"
w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"
jq '.artifacts[0].size_in_bytes=5000' "$w/arts-111.json" > "$w/a.json" && mv "$w/a.json" "$w/arts-111.json"
run "$w"; check "oversized artifact is ignored" "#266: skip (no records)" "$(line 266)"
w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"
jq '.artifacts[0].expired=true' "$w/arts-111.json" > "$w/a.json" && mv "$w/a.json" "$w/arts-111.json"
run "$w"; check "expired artifact is ignored" "#266: skip (no records)" "$(line 266)"
w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"
jq '.[0].number="266/../x"' "$w/pulls.json" > "$w/p.json" && mv "$w/p.json" "$w/pulls.json"
run "$w"; check "non-integer PR number: no POST" "0" "$(posts "$w")"

# overall deadline (G2): a stub `date` on PATH serves `+%s` from a per-world clock file, one
# line per call (the last line repeats), so the script itself has no test hook.
clock() { # <w> <t1> <t2> ...
  local w="$1"; shift; printf '%s\n' "$@" > "$w/clock"; echo 0 > "$w/clock.n"
  cat > "$w/bin/date" <<EOS
#!/usr/bin/env bash
if [ "\$*" != "+%s" ]; then exec /usr/bin/date "\$@"; fi
n=\$(( \$(cat "$w/clock.n") + 1 )); echo "\$n" > "$w/clock.n"
v="\$(sed -n "\${n}p" "$w/clock")"; [ -n "\$v" ] || v="\$(tail -n 1 "$w/clock")"
echo "\$v"
EOS
  chmod +x "$w/bin/date"
}

# (a) the deadline has passed at the first PR: nothing is asked, nothing is POSTed
w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"; clock "$w" 0 1000
run "$w"
check "deadline passed at the first PR: line" "deadline: skip remaining PRs" "$(printf '%s\n' "$OUT" | grep '^deadline')"
check "deadline passed at the first PR: no POST" "0" "$(posts "$w")"
check "deadline passed at the first PR: no PR line" "0" "$(printf '%s\n' "$OUT" | grep -c '^#')"
check "deadline passed at the first PR: exit 0" "0" "$RC"

# (a2) it passes between the PR check and the state call: still no state call, no POST
w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"; clock "$w" 0 0 1000
run "$w"
check "deadline passed before a state call: line" "deadline: skip remaining PRs" "$(printf '%s\n' "$OUT" | grep '^deadline')"
check "deadline passed before a state call: no POST" "0" "$(posts "$w")"
check "deadline passed before a state call: exit 0" "0" "$RC"

# (b) it passes between the first and second PR: the first is handled, the second untouched
w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"
add_pr "$w" 267 "$SHA3" 222 "$SHA3" completed failure 1 "$REPO"
clock "$w" 0 0 0 0 1000
run "$w"
check "deadline between two PRs: first PR re-run" "#266: rerun (amd64=built)" "$(line 266)"
check "deadline between two PRs: one POST" "1" "$(posts "$w")"
check "deadline between two PRs: line" "deadline: skip remaining PRs" "$(printf '%s\n' "$OUT" | grep '^deadline')"
check "deadline between two PRs: second PR untouched" "0" "$(printf '%s\n' "$OUT" | grep -c '^#267:')"
check "deadline between two PRs: second PR never queried" "0" "$(grep -c 'head_sha=3333' "$w/gh.log")"
check "deadline between two PRs: exit 0" "0" "$RC"

# (a3) the deadline passes during the last state call: the PR is ready, but no POST follows
w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"; clock "$w" 0 0 0 1000
run "$w"
check "deadline passed during the last state call: no POST" "0" "$(posts "$w")"
check "deadline passed during the last state call: line" "deadline: skip remaining PRs" "$(printf '%s\n' "$OUT" | grep '^deadline')"
check "deadline passed during the last state call: exit 0" "0" "$RC"

# (c) budget not reached: unchanged
w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"; clock "$w" 0 419
run "$w"
check "budget not reached: re-run as before" "#266: rerun (amd64=built)" "$(line 266)"
check "budget not reached: no deadline line" "0" "$(printf '%s\n' "$OUT" | grep -c '^deadline')"

# (d) a bad budget falls back to 420 (clock 419 proceeds), a valid one is honoured
for bad in abc 0 -5 "1 2" 4.5 ""; do
  w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"; clock "$w" 0 419
  run "$w" LP_COLLECT_BUDGET_SECONDS="$bad"
  check "bad budget [$bad] falls back to 420" "#266: rerun (amd64=built)" "$(line 266)"
done
w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"; clock "$w" 0 420
run "$w"
check "default budget is 420: 420 s elapsed is past it" "deadline: skip remaining PRs" "$(printf '%s\n' "$OUT" | grep '^deadline')"
w="$(std)"; add_rec "$w" 111 amd64 1 "$SHA1"; states "$w" "amd64 built"; clock "$w" 0 100
run "$w" LP_COLLECT_BUDGET_SECONDS=60
check "LP_COLLECT_BUDGET_SECONDS=60 is honoured" "deadline: skip remaining PRs" "$(printf '%s\n' "$OUT" | grep '^deadline')"

if [ "$fail" -eq 0 ]; then echo "All lp-collect tests passed."; fi
exit "$fail"
