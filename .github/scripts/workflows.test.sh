#!/usr/bin/env bash
# Guards the workflow triggers that branch protection depends on.
#
# GitHub blocks `pull_request_target` in public repositories by default (enforced
# 2026-12-02; https://gh.io/securely-using-pull_request_target). A workflow on that
# event ends in `startup_failure` with no jobs, so its check never reports: when the
# check is required (enforce-pr-policy), every PR's merge is blocked (W-11).
# Needs yq (mikefarah v4), which the GitHub runner image ships.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WF="${WORKFLOWS_DIR:-$HERE/../workflows}"
fail=0
check() { # desc expected actual
  if [ "$2" = "$3" ]; then
    printf 'ok   - %s\n' "$1"
  else
    printf 'FAIL - %s\n       expected: [%s]\n       actual:   [%s]\n' "$1" "$2" "$3"
    fail=1
  fi
}

command -v yq >/dev/null || { echo "FAIL - yq not found"; exit 1; }

# 1. No workflow may trigger on pull_request_target (blocked by GitHub's default policy).
offenders=""
for f in "$WF"/*.yml "$WF"/*.yaml; do
  [ -e "$f" ] || continue
  # `on:` may be a map, a list or a single event name.
  if [ "$(yq '[.on | ((select(tag == "!!map") | keys | .[]), (select(tag == "!!seq") | .[]), select(tag == "!!str"))] | any_c(. == "pull_request_target")' "$f")" = "true" ]; then
    offenders="$offenders $(basename "$f")"
  fi
done
check "no workflow triggers on pull_request_target" "" "${offenders# }"

# 2. The required check enforce-pr-policy (block-fork-prs.yml) still starts on every PR.
BF="$WF/block-fork-prs.yml"
check "enforce-pr-policy job exists (required context name)" "true" \
  "$(yq '.jobs | has("enforce-pr-policy")' "$BF")"
check "block-fork-prs runs on pull_request" "true" \
  "$(yq '.on | has("pull_request")' "$BF")"
check "block-fork-prs reacts to the same PR activity types" \
  "edited,opened,ready_for_review,reopened,synchronize" \
  "$(yq '.on.pull_request.types | sort | join(",")' "$BF")"
# A branches filter would hide exactly the PRs it exists to block (wrong target).
check "block-fork-prs has no branch filter" "false" \
  "$(yq '.on.pull_request | has("branches") or has("branches-ignore")' "$BF")"

[ "$fail" -eq 0 ] && echo "All workflow tests passed." || echo "Some workflow tests FAILED."
exit "$fail"
