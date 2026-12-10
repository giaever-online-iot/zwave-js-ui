#!/usr/bin/env bash
# Stub-driven unit tests for remote-build.sh. No network: fake `snapcraft` and
# `unsquashfs` on PATH simulate a truncated amd64 fetch.
#
# remote-build.sh recovers a truncated FETCH by re-running a FRESH `snapcraft
# remote-build` — NOT `--recover`, which is a proven no-op (snapcraft deletes the
# temporary Launchpad repo after each run, so --recover finds nothing to re-fetch).
# The truncation is intermittent ACROSS runs, so a fresh build clears it.
set -uo pipefail  # no -e: keep all tests running even if one fails

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RB="$HERE/remote-build.sh"
# An empty log dir, so the existing cases never read the real ~/.local/state.
export SNAPCRAFT_LOG_DIRS; SNAPCRAFT_LOG_DIRS="$(mktemp -d)"
fail=0
check() { # desc expected actual
  if [ "$2" = "$3" ]; then
    printf 'ok   - %s\n' "$1"
  else
    printf 'FAIL - %s\n       expected: [%s]\n       actual:   [%s]\n' "$1" "$2" "$3"
    fail=1
  fi
}

# Build a throwaway workspace with stub snapcraft + unsquashfs on PATH.
# mode=flaky:   amd64 truncated on attempt 1, intact from attempt 2 (a fresh build clears it)
# mode=always:  amd64 truncated on EVERY attempt (exercises the retry cap)
# mode=partial: amd64 never produces an artifact (a genuine build failure)
# Any `--recover` in the snapcraft args is recorded to $work/recover_used so a test
# can assert the script never uses it.
setup() { # $1 = mode -> echoes workdir
  local mode="$1" work bin
  work="$(mktemp -d)"; bin="$work/bin"; mkdir -p "$bin"
  cat > "$bin/unsquashfs" <<'EOF'
#!/usr/bin/env bash
# stub: `unsquashfs -l <file>` succeeds unless the file is marked CORRUPT
f=""; for f; do :; done
grep -q CORRUPT "$f" 2>/dev/null && exit 1
exit 0
EOF
  cat > "$bin/snapcraft" <<EOF
#!/usr/bin/env bash
state="$work/attempts"; n=0; [ -f "\$state" ] && n="\$(cat "\$state")"; n=\$((n+1)); echo "\$n" > "\$state"
printf '%s\n' "\$*" >> "$work/snapcraft_args"
archs=""
for a in "\$@"; do
  [ "\$a" = "--recover" ] && touch "$work/recover_used"
  case "\$a" in --build-for=*) archs="\${a#--build-for=}" ;; esac
done
case ",\$archs," in *,arm64,*) printf 'OK' > zwave-js-ui_v1_arm64.snap ;; esac
case ",\$archs," in *,armhf,*) printf 'OK' > zwave-js-ui_v1_armhf.snap ;; esac
case ",\$archs," in *,amd64,*)
  case "$mode" in
    flaky)   if [ "\$n" -le 1 ]; then printf 'CORRUPT' > zwave-js-ui_v1_amd64.snap; exit 1; else printf 'OK' > zwave-js-ui_v1_amd64.snap; fi ;;
    always)  printf 'CORRUPT' > zwave-js-ui_v1_amd64.snap; exit 1 ;;
    partial) exit 1 ;;
  esac ;;
esac
EOF
  chmod +x "$bin/unsquashfs" "$bin/snapcraft"
  echo "$work"
}

snaps_line() { printf '%s\n' "$1" | grep -oE 'snaps=[0-9]+' | tail -1; }
recover_used() { [ -e "$1/recover_used" ] && echo yes || echo no; }

# --- flaky fetch: a fresh rebuild recovers it; 3 valid, retried ONCE, no --recover ---
work="$(setup flaky)"
out="$( cd "$work" && PATH="$work/bin:$PATH" RETRY_DELAY=0 bash "$RB" amd64,arm64,armhf )"
check "flaky: reports 3 valid snaps"    "snaps=3" "$(snaps_line "$out")"
check "flaky: 3 snap files on disk"     "3"       "$(find "$work" -maxdepth 1 -name '*.snap' | wc -l | tr -d ' ')"
check "flaky: no corrupt file remains"  "0"       "$(grep -l CORRUPT "$work"/*.snap 2>/dev/null | wc -l | tr -d ' ')"
check "flaky: retried once (2 builds)"  "2"       "$(cat "$work/attempts")"
check "flaky: never used --recover"     "no"      "$(recover_used "$work")"
rm -rf "$work"

# --- single arch (the matrix's real call shape): same fresh-rebuild recovery ---
work="$(setup flaky)"
out="$( cd "$work" && PATH="$work/bin:$PATH" RETRY_DELAY=0 bash "$RB" amd64 )"
check "single: reports 1 valid snap"    "snaps=1" "$(snaps_line "$out")"
check "single: retried once (2 builds)" "2"       "$(cat "$work/attempts")"
rm -rf "$work"

# --- perpetual truncation: retry is CAPPED at the default (2 attempts), then yields ---
work="$(setup always)"
out="$( cd "$work" && PATH="$work/bin:$PATH" RETRY_DELAY=0 bash "$RB" amd64,arm64,armhf )"
check "always: reports 2 valid snaps"   "snaps=2" "$(snaps_line "$out")"
check "always: capped at 2 attempts"    "2"       "$(cat "$work/attempts")"
rm -rf "$work"

# --- genuine partial failure: tolerated, returns the 2 that built, exit 0 ---
work="$(setup partial)"
out="$( cd "$work" && PATH="$work/bin:$PATH" RETRY_DELAY=0 bash "$RB" amd64,arm64,armhf )"
check "partial: reports 2 valid snaps"  "snaps=2" "$(snaps_line "$out")"
( cd "$work" && PATH="$work/bin:$PATH" RETRY_DELAY=0 bash "$RB" amd64,arm64,armhf ) >/dev/null 2>&1
check "partial: exit 0 (tolerant)"      "0"       "$?"
rm -rf "$work"

# --- GITHUB_OUTPUT receives the count ---
work="$(setup flaky)"; gho="$work/gho"
( cd "$work" && PATH="$work/bin:$PATH" RETRY_DELAY=0 GITHUB_OUTPUT="$gho" bash "$RB" amd64,arm64,armhf ) >/dev/null 2>&1
check "writes snaps= to GITHUB_OUTPUT"  "snaps=3" "$(grep -oE 'snaps=[0-9]+' "$gho" | tail -1)"
rm -rf "$work"

# --- multi-arch keeps today's path (P2): no --launchpad-timeout ---
work="$(setup flaky)"
( cd "$work" && PATH="$work/bin:$PATH" RETRY_DELAY=0 bash "$RB" amd64,arm64,armhf ) >/dev/null 2>&1
check "multi-arch keeps today's path: no timeout flag" "no" \
  "$(grep -q -- '--launchpad-timeout' "$work/snapcraft_args" && echo yes || echo no)"
rm -rf "$work"

# ===== W-12: single-arch hand-over / resume (spec 6.1, P2-P4, P11, P12) =====
SHA=0123456789abcdef0123456789abcdef01234567
LP_API='https://api.launchpad.net/devel/~giaever-online/giaever-online-craft-remote-build/+snap'
LP_WEB='https://launchpad.net/~giaever-online/giaever-online-craft-remote-build/+snap'
recipe_n() { printf 'snapcraft-zwave-js-ui-%032x' "$1"; }
REC_IN="$(recipe_n 99)"   # the recipe a previous attempt handed over

# setup_lp <mode> -> echoes workdir. mode: timeout (exit 75) | fail1 (exit 1) |
# norecipe (exit 1, no recipe line in the log). The stub snapcraft never makes a snap.
# Knobs: $work/states (one state per `state` call), $work/collect_rc,
# $work/snap_secs (seconds each submit adds to the clock).
setup_lp() {
  local mode="$1" work bin
  work="$(mktemp -d)"; bin="$work/bin"; mkdir -p "$bin" "$work/logs" "$work/out"
  echo 0 > "$work/clock"; : > "$work/states"; : > "$work/lp.log"
  cat > "$bin/unsquashfs" <<'EOF'
#!/usr/bin/env bash
f=""; for f; do :; done
grep -q CORRUPT "$f" 2>/dev/null && exit 1
exit 0
EOF
  cat > "$bin/sleep" <<EOF
#!/usr/bin/env bash
c="\$(cat "$work/clock")"; echo "\$((c + \${1%%[!0-9]*}))" > "$work/clock"
EOF
  cat > "$bin/date" <<EOF
#!/usr/bin/env bash
cat "$work/clock"
EOF
  cat > "$bin/snapcraft" <<EOF
#!/usr/bin/env bash
n=0; [ -f "$work/attempts" ] && n="\$(cat "$work/attempts")"; n=\$((n+1)); echo "\$n" > "$work/attempts"
printf '%s\n' "\$*" >> "$work/snapcraft_args"
log="$work/logs/\$n.log"
echo "Starting remote build" > "\$log"
if [ "$mode" != norecipe ]; then
  printf "Trying to create snap recipe 'snapcraft-zwave-js-ui-%032x' (attempt 1/6)\n" "\$n" >> "\$log"
fi
touch -d "@\$((1700000000+n))" "\$log"
if [ -f "$work/snap_secs" ]; then
  c="\$(cat "$work/clock")"; echo "\$((c + \$(cat "$work/snap_secs")))" > "$work/clock"
fi
[ "$mode" = timeout ] && exit 75
exit 1
EOF
  cat > "$bin/lp-build" <<EOF
#!/usr/bin/env bash
sub="\$1"; shift
case "\$sub" in
  state)
    echo "state \$1" >> "$work/lp.log"
    st="\$(head -n 1 "$work/states")"; sed -i '1d' "$work/states"
    [ -n "\$st" ] || st=none
    case "\$st" in
      none|error) printf '%s\t\t\n' "\$st" ;;
      *) printf '%s\t%s\t%s\n' "\$st" "$LP_API/\$1/+build/9" "$LP_WEB/\$1/+build/9" ;;
    esac ;;
  collect)
    echo "collect \$*" >> "$work/lp.log"
    if [ "\$(cat "$work/collect_rc" 2>/dev/null)" = 0 ]; then
      printf 'OK' > "\$4/zwave-js-ui_v1_\$2.snap"; echo "\$4/zwave-js-ui_v1_\$2.snap"; exit 0
    fi
    exit 1 ;;
  *) exec bash "$HERE/lp-build.sh" "\$sub" "\$@" ;;
esac
EOF
  chmod +x "$bin"/*
  echo "$work"
}
states() { printf '%s\n' "${@:2}" > "$1/states"; }
# run_lp <work> [VAR=value ...] — the matrix call shape; output in $work/out.txt
run_lp() {
  local w="$1"; shift
  ( cd "$w" && env PATH="$w/bin:$PATH" LP_BUILD="$w/bin/lp-build" SNAPCRAFT_LOG_DIRS="$w/logs" \
      GITHUB_OUTPUT="$w/gho" GITHUB_RUN_ATTEMPT=1 HEAD_SHA=$SHA SNAP_VERSION=v1 \
      STATE_OUT="$w/out/lp-queued-amd64.json" RETRY_DELAY=0 "$@" bash "$RB" amd64 ) > "$w/out.txt" 2>&1
}
gho() { grep -E "^$2=" "$1/gho" 2>/dev/null | tail -1 | cut -d= -f2-; }
rec() { jq -r ".$2" "$1/out/lp-queued-amd64.json" 2>/dev/null; }
attempts() { cat "$1/attempts" 2>/dev/null || echo absent; }
state_calls() { grep -c '^state ' "$1/lp.log"; }
has_out() { grep -qF -- "$2" "$1/out.txt" && echo yes || echo no; }
# write_in <work> [sha] [build-no] — a record handed over by attempt 1
write_in() {
  local sha="${2:-$SHA}" b="${3:-9}"
  bash "$HERE/lp-build.sh" record-write "$1/in.json" "$REC_IN" "$LP_API/$REC_IN/+build/$b" \
    "$LP_WEB/$REC_IN/+build/$b" amd64 "$sha" 1 v1
}

t="handover: exit 75 + queued → queued=1, record, one submit"
work="$(setup_lp timeout)"; states "$work" queued; run_lp "$work"
check "$t: queued=1"          "1" "$(gho "$work" queued)"
check "$t: snaps=0"           "0" "$(gho "$work" snaps)"
check "$t: one submit"        "1" "$(attempts "$work")"
check "$t: record recipe"     "$(recipe_n 1)" "$(rec "$work" recipe)"
check "$t: record run_attempt" "1" "$(rec "$work" run_attempt)"
check "$t: lp_build set"      "$LP_WEB/$(recipe_n 1)/+build/9" "$(gho "$work" lp_build)"
check "$t: log line"          "yes" "$(has_out "$work" "handed over to Launchpad: amd64 $LP_WEB/$(recipe_n 1)/+build/9")"
rm -rf "$work"

t="D3: exit 1 + queued → same"
work="$(setup_lp fail1)"; states "$work" queued; run_lp "$work"
check "$t: queued=1"          "1" "$(gho "$work" queued)"
check "$t: snaps=0"           "0" "$(gho "$work" snaps)"
check "$t: one submit"        "1" "$(attempts "$work")"
check "$t: record recipe"     "$(recipe_n 1)" "$(rec "$work" recipe)"
check "$t: record run_attempt" "1" "$(rec "$work" run_attempt)"
check "$t: lp_build non-empty" "yes" "$([ -n "$(gho "$work" lp_build)" ] && echo yes || echo no)"
rm -rf "$work"

t="submit + error → handover, one submit"
work="$(setup_lp timeout)"; states "$work" error; run_lp "$work"
check "$t: queued=1"          "1" "$(gho "$work" queued)"
check "$t: one submit"        "1" "$(attempts "$work")"
check "$t: record build empty" "" "$(rec "$work" build)"
check "$t: record recipe"     "$(recipe_n 1)" "$(rec "$work" recipe)"
check "$t: lp_build = recipe page" "$LP_WEB/$(recipe_n 1)" "$(gho "$work" lp_build)"
rm -rf "$work"

t="no recipe in log → today's retry, no record"
work="$(setup_lp norecipe)"; run_lp "$work"
check "$t: two submits"       "2" "$(attempts "$work")"
check "$t: queued=0"          "0" "$(gho "$work" queued)"
check "$t: lp_build empty"    "" "$(gho "$work" lp_build)"
check "$t: no record"         "no" "$([ -e "$work/out/lp-queued-amd64.json" ] && echo yes || echo no)"
rm -rf "$work"

t="submit + LP failed → fresh build retry"
work="$(setup_lp fail1)"; states "$work" failed failed; run_lp "$work"
check "$t: two submits"       "2" "$(attempts "$work")"
check "$t: queued=0"          "0" "$(gho "$work" queued)"
rm -rf "$work"

t="submit + built → collect, no second submit (P3)"
work="$(setup_lp fail1)"; states "$work" built; echo 0 > "$work/collect_rc"; run_lp "$work"
check "$t: one submit"        "1" "$(attempts "$work")"
check "$t: snaps=1"           "1" "$(gho "$work" snaps)"
check "$t: queued=0"          "0" "$(gho "$work" queued)"
check "$t: collect args"      "collect $LP_API/$(recipe_n 1)/+build/9 amd64 v1 ." "$(grep '^collect ' "$work/lp.log")"
rm -rf "$work"

t="two submits: record names the second recipe"
work="$(setup_lp fail1)"; states "$work" failed queued; run_lp "$work"
check "$t: two submits"       "2" "$(attempts "$work")"
check "$t: record recipe"     "$(recipe_n 2)" "$(rec "$work" recipe)"
check "$t: queued=1"          "1" "$(gho "$work" queued)"
rm -rf "$work"

t="timeout flag: 5400 by default"
work="$(setup_lp timeout)"; states "$work" queued; run_lp "$work"
check "$t" "yes" "$(grep -q -- '--launchpad-timeout=5400' "$work/snapcraft_args" && echo yes || echo no)"
rm -rf "$work"

t="timeout flag: follows LAUNCHPAD_WAIT_MINUTES=2"
work="$(setup_lp timeout)"; states "$work" queued; run_lp "$work" LAUNCHPAD_WAIT_MINUTES=2
check "$t" "yes" "$(grep -q -- '--launchpad-timeout=120' "$work/snapcraft_args" && echo yes || echo no)"
rm -rf "$work"

t="resume: record + built → collect, no snapcraft"
work="$(setup_lp timeout)"; write_in "$work"; states "$work" built; echo 0 > "$work/collect_rc"
run_lp "$work" STATE_IN="$work/in.json" GITHUB_RUN_ATTEMPT=2
check "$t: no snapcraft"      "absent" "$(attempts "$work")"
check "$t: snaps=1"           "1" "$(gho "$work" snaps)"
check "$t: queued=0"          "0" "$(gho "$work" queued)"
check "$t: asked for the record's recipe" "state $REC_IN" "$(grep -m1 '^state ' "$work/lp.log")"
rm -rf "$work"

t="resume: queued until T → re-handover stamped with the new attempt"
work="$(setup_lp timeout)"; write_in "$work"; states "$work" queued queued queued queued
run_lp "$work" STATE_IN="$work/in.json" GITHUB_RUN_ATTEMPT=2 LAUNCHPAD_WAIT_MINUTES=3
check "$t: 4 state calls"     "4" "$(state_calls "$work")"
check "$t: clock 180"         "180" "$(cat "$work/clock")"
check "$t: no snapcraft"      "absent" "$(attempts "$work")"
check "$t: queued=1"          "1" "$(gho "$work" queued)"
check "$t: new run_attempt"   "2" "$(rec "$work" run_attempt)"
check "$t: same recipe"       "$REC_IN" "$(rec "$work" recipe)"
rm -rf "$work"

t="resume: queued then built → collects"
work="$(setup_lp timeout)"; write_in "$work"; states "$work" queued built; echo 0 > "$work/collect_rc"
run_lp "$work" STATE_IN="$work/in.json" GITHUB_RUN_ATTEMPT=2
check "$t: clock 60"          "60" "$(cat "$work/clock")"
check "$t: snaps=1"           "1" "$(gho "$work" snaps)"
check "$t: no snapcraft"      "absent" "$(attempts "$work")"
rm -rf "$work"

t="resume: error until T → handover keeps record build"
work="$(setup_lp timeout)"; write_in "$work" "$SHA" 7; states "$work" error error error error
run_lp "$work" STATE_IN="$work/in.json" GITHUB_RUN_ATTEMPT=2 LAUNCHPAD_WAIT_MINUTES=3
check "$t: build kept"        "$LP_API/$REC_IN/+build/7" "$(rec "$work" build)"
check "$t: web kept"          "$LP_WEB/$REC_IN/+build/7" "$(rec "$work" web_link)"
check "$t: no snapcraft"      "absent" "$(attempts "$work")"
check "$t: queued=1"          "1" "$(gho "$work" queued)"
rm -rf "$work"

t="resume: record + failed → fresh submit"
work="$(setup_lp timeout)"; write_in "$work"; states "$work" failed queued
run_lp "$work" STATE_IN="$work/in.json" GITHUB_RUN_ATTEMPT=2
check "$t: one submit"        "1" "$(attempts "$work")"
check "$t: record recipe"     "$(recipe_n 1)" "$(rec "$work" recipe)"
check "$t: queued=1"          "1" "$(gho "$work" queued)"
rm -rf "$work"

t="resume: record + none → fresh submit"
work="$(setup_lp timeout)"; write_in "$work"; states "$work" none queued
run_lp "$work" STATE_IN="$work/in.json" GITHUB_RUN_ATTEMPT=2
check "$t: one submit"        "1" "$(attempts "$work")"
check "$t: record recipe"     "$(recipe_n 1)" "$(rec "$work" recipe)"
rm -rf "$work"

t="resume: collect fails → fresh submit"
work="$(setup_lp timeout)"; write_in "$work"; states "$work" built queued; echo 1 > "$work/collect_rc"
run_lp "$work" STATE_IN="$work/in.json" GITHUB_RUN_ATTEMPT=2
check "$t: one submit"        "1" "$(attempts "$work")"
check "$t: queued=1"          "1" "$(gho "$work" queued)"
check "$t: collect tried"     "1" "$(grep -c '^collect ' "$work/lp.log")"
rm -rf "$work"

t="resume: record for another head → ignored"
work="$(setup_lp timeout)"; write_in "$work" fedcba9876543210fedcba9876543210fedcba98; states "$work" queued
run_lp "$work" STATE_IN="$work/in.json" GITHUB_RUN_ATTEMPT=2
check "$t: first state call is the submit's recipe" "state $(recipe_n 1)" "$(grep -m1 '^state ' "$work/lp.log")"
check "$t: one submit"        "1" "$(attempts "$work")"
rm -rf "$work"

t="budget: no second submit with less than T+20 left"
work="$(setup_lp fail1)"; states "$work" failed; echo 5400 > "$work/snap_secs"
run_lp "$work" LP_LEG_BUDGET_MINUTES=150
check "$t: one submit"        "1" "$(attempts "$work")"
check "$t: queued=0"          "0" "$(gho "$work" queued)"
check "$t: logs why"          "yes" "$(has_out "$work" 'leg budget: no time for another Launchpad build')"
rm -rf "$work"

t="budget: room for a second submit"
work="$(setup_lp fail1)"; states "$work" failed failed; echo 5400 > "$work/snap_secs"
run_lp "$work" LP_LEG_BUDGET_MINUTES=200
check "$t: two submits"       "2" "$(attempts "$work")"
check "$t: queued=0"          "0" "$(gho "$work" queued)"
rm -rf "$work"

t="budget: resume then failed, too little left → no submit"
work="$(setup_lp fail1)"; write_in "$work"; states "$work" queued queued failed
run_lp "$work" STATE_IN="$work/in.json" GITHUB_RUN_ATTEMPT=2 LAUNCHPAD_WAIT_MINUTES=16 LP_LEG_BUDGET_MINUTES=37
check "$t: no snapcraft"      "absent" "$(attempts "$work")"
check "$t: clock 120"         "120" "$(cat "$work/clock")"
check "$t: queued=0"          "0" "$(gho "$work" queued)"
check "$t: logs why"          "yes" "$(has_out "$work" 'leg budget: no time for another Launchpad build')"
rm -rf "$work"

t="budget: built after submit with < 35 min left → hand over, no collect"
work="$(setup_lp fail1)"; states "$work" built; echo 0 > "$work/collect_rc"; echo 5400 > "$work/snap_secs"
run_lp "$work" LP_LEG_BUDGET_MINUTES=120
check "$t: no collect"        "0" "$(grep -c '^collect ' "$work/lp.log")"
check "$t: queued=1"          "1" "$(gho "$work" queued)"
check "$t: record recipe"     "$(recipe_n 1)" "$(rec "$work" recipe)"
check "$t: one submit"        "1" "$(attempts "$work")"
rm -rf "$work"

[ "$fail" -eq 0 ] && echo "All remote-build tests passed." || echo "Some remote-build tests FAILED."
exit "$fail"
