#!/usr/bin/env bash
# Unit tests for gate.sh (the PR gate's decision). Runs the script as a child
# process under `env -i`, so nothing leaks in from the caller, and asserts both
# the exit code and the exact output lines.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATE="$HERE/gate.sh"
fail=0
check() { if [ "$2" = "$3" ]; then printf 'ok   - %s\n' "$1"; else printf 'FAIL - %s\n       expected: [%s]\n       actual:   [%s]\n' "$1" "$2" "$3"; fail=1; fi; }

# run_gate VAR=value... -> "rc=<code>" then the output lines
run_gate() {
  local out rc
  out="$(env -i PATH="$PATH" "$@" bash "$GATE" 2>&1)"; rc=$?
  printf 'rc=%s\n%s' "$rc" "$out"
}

Q_LINE() { printf '::error::Queued on Launchpad: %s — not a build failure. This check re-runs by itself when Launchpad finishes; auto-merge stays armed.' "$1"; }
F_LINE() { printf '::error::Failed on Launchpad: %s — a real build failure; it is retried by the same re-run.' "$1"; }
R_LINE() { printf "::error::This PR changes build inputs but the snap build/publish did not succeed (report=%s). Don't merge until the build is green and published." "$1"; }

check "not a pull_request event passes" \
  "$(printf 'rc=0\nNot a pull_request event — gate not applicable.')" \
  "$(run_gate EVENT_NAME=push BUILD=true REPORT=failure QUEUED= MISSING=)"
check "no build inputs passes" \
  "$(printf 'rc=0\nNo snap/src/requirements changes — no build required; gate passes.')" \
  "$(run_gate EVENT_NAME=pull_request BUILD=false REPORT=failure QUEUED= MISSING=)"
check "report success passes" \
  "$(printf 'rc=0\nBuild published successfully; gate passes.')" \
  "$(run_gate EVENT_NAME=pull_request BUILD=true REPORT=success QUEUED= MISSING=)"
check "queued only: red, names the queue, no failed line" \
  "$(printf 'rc=1\n%s' "$(Q_LINE amd64)")" \
  "$(run_gate EVENT_NAME=pull_request BUILD=true REPORT=failure QUEUED=amd64 MISSING=amd64)"
check "two queued render as a list" \
  "$(printf 'rc=1\n%s' "$(Q_LINE 'amd64, arm64')")" \
  "$(run_gate EVENT_NAME=pull_request BUILD=true REPORT=failure QUEUED=amd64,arm64 MISSING=amd64,arm64)"
check "queued plus failed: red, both lines" \
  "$(printf 'rc=1\n%s\n%s' "$(Q_LINE amd64)" "$(F_LINE armhf)")" \
  "$(run_gate EVENT_NAME=pull_request BUILD=true REPORT=failure QUEUED=amd64 MISSING=amd64,armhf)"
check "report failed, nothing queued: red" \
  "$(printf 'rc=1\n%s' "$(R_LINE failure)")" \
  "$(run_gate EVENT_NAME=pull_request BUILD=true REPORT=failure QUEUED= MISSING=amd64)"
check "report skipped, nothing queued: red" \
  "$(printf 'rc=1\n%s' "$(R_LINE skipped)")" \
  "$(run_gate EVENT_NAME=pull_request BUILD=true REPORT=skipped QUEUED= MISSING=)"
# env unset: the step always sets all five, but unset must behave like empty (no unbound variable)
out="$(env -i PATH="$PATH" EVENT_NAME=pull_request BUILD=true bash "$GATE" 2>&1)"; rc=$?
check "REPORT/QUEUED/MISSING unset: red, plain line, no unbound variable" \
  "$(printf 'rc=1\n%s' "$(R_LINE '')")" "$(printf 'rc=%s\n%s' "$rc" "$out")"

if [ "$fail" -eq 0 ]; then echo "All gate tests passed."; else echo "Some gate tests FAILED."; fi
exit "$fail"
