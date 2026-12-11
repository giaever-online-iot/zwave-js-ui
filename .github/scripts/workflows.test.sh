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

# 3. W-12: the collector holds GITHUB_TOKEN (actions: write) and nothing else (spec D9).
LC="$WF/lp-collect.yml"; PB="$WF/pr-build-snap.yml"
GS="$HERE/gate.sh"
check "lp-collect.yml exists" "true" "$([ -f "$LC" ] && echo true || echo false)"
check "lp-collect: no secrets." "0" "$({ grep -c 'secrets\.' "$LC" 2>/dev/null || true; })"
check "lp-collect: permissions exactly D9" '{"actions":"write","contents":"read","pull-requests":"read"}' \
  "$(yq -o=json -I=0 '.permissions | to_entries | sort_by(.key) | from_entries' "$LC")"
check "lp-collect: no job-level permissions" "0" "$(yq '[.jobs[] | select(has("permissions"))] | length' "$LC")"
check "lp-collect: cron every 15 min, off the busy :00/:15/:30/:45 (W-12 decision 3)" "7,22,37,52 * * * *" "$(yq '.on.schedule[0].cron' "$LC")"
check "lp-collect: triggers = schedule + workflow_dispatch" "schedule,workflow_dispatch" "$(yq '.on | keys | sort | join(",")' "$LC")"
check "lp-collect: concurrency lp-collect, no cancel" "lp-collect false" "$(yq '.concurrency.group + " " + (.concurrency."cancel-in-progress" | tostring)' "$LC")"
check "lp-collect: checkout never takes a ref, keeps no token" "0 false" \
  "$(yq '([.jobs[].steps[] | select(.uses == "actions/checkout*") | select(.with.ref)] | length) + " " + ([.jobs[].steps[] | select(.uses == "actions/checkout*") | .with."persist-credentials"][0] | tostring)' "$LC")"
check "lp-collect: job times out after 10 min (review finding 10)" "10" "$(yq '.jobs.collect."timeout-minutes"' "$LC")"
# shellcheck disable=SC2016  # literal ${{ }} / $ARCH workflow text, matched as written
check "lp-collect: no \${{ }} inside run:" "0" "$(yq '.jobs[].steps[].run // ""' "$LC" | { grep -cF '${{' || true; })"
# 4. W-12 wiring in pr-build-snap.yml.
check "build-publish waits 90 min before handing over (Q2)" "90" "$(yq '.jobs.build-publish.env.LAUNCHPAD_WAIT_MINUTES' "$PB")"
# shellcheck disable=SC2016  # literal ${{ }} / $ARCH workflow text, matched as written
check "build-publish downloads its state record, only on re-run attempts" "1 \${{ github.run_attempt != '1' }}" \
  "$(yq '[.jobs.build-publish.steps[] | select(.uses == "actions/download-artifact*") | select(.with.name == "lp-queued-${{ matrix.arch }}")] | (length | tostring) + " " + .[0].if' "$PB")"
# Step order: record download < Remote-build < record upload (review finding 9).
# shellcheck disable=SC2016  # literal ${{ }} / $ARCH workflow text, matched as written
dl_i="$(yq '.jobs.build-publish.steps | to_entries | .[] | select(.value.uses == "actions/download-artifact*" and .value.with.name == "lp-queued-${{ matrix.arch }}") | .key' "$PB")"
rb_i="$(yq '.jobs.build-publish.steps | to_entries | .[] | select(.value.id == "build") | .key' "$PB")"
# shellcheck disable=SC2016  # literal ${{ }} / $ARCH workflow text, matched as written
up_i="$(yq '.jobs.build-publish.steps | to_entries | .[] | select(.value.uses == "actions/upload-artifact*" and .value.with.name == "lp-queued-${{ matrix.arch }}") | .key' "$PB")"
order=false
if [ -n "$dl_i" ] && [ -n "$rb_i" ] && [ -n "$up_i" ] && [ "$dl_i" -lt "$rb_i" ] && [ "$rb_i" -lt "$up_i" ]; then order=true; fi
check "record download < Remote-build < record upload" "true" "$order"
# spec §8 timeout guard under P2: --launchpad-timeout is passed only for one arch (review finding 9).
# shellcheck disable=SC2016  # literal ${{ }} / $ARCH workflow text, matched as written
check "Remote-build runs remote-build.sh with exactly one arch" \
  '.github/scripts/remote-build.sh "$ARCH" | ${{ matrix.arch }}' \
  "$(yq '.jobs.build-publish.steps[] | select(.id == "build") | (.run | sub("\n$"; "")) + " | " + .env.ARCH' "$PB")"
# shellcheck disable=SC2016  # literal ${{ }} / $ARCH workflow text, matched as written
check "build-publish uploads the record: overwrite, 14 days" "true 14" \
  "$(yq '.jobs.build-publish.steps[] | select(.with.name == "lp-queued-${{ matrix.arch }}" and .uses == "actions/upload-artifact*") | (.with.overwrite | tostring) + " " + (.with."retention-days" | tostring)' "$PB")"
check "report exposes queued" "true" "$(yq '.jobs.report.outputs | has("queued")' "$PB")"
check "gate job id unchanged, no display name (required context)" "true false" \
  "$(yq '(.jobs | has("gate") | tostring) + " " + (.jobs.gate | has("name") | tostring)' "$PB")"
# shellcheck disable=SC2016  # literal ${...} text of gate.sh, matched as written
check "gate.sh names a queue, not a failure (Q1)" "1" \
  "$({ grep -cF 'Queued on Launchpad: ${QUEUED//,/, } — not a build failure. This check re-runs by itself when Launchpad finishes; auto-merge stays armed.' "$GS" || true; })"
check "report exposes missing" "true" "$(yq '.jobs.report.outputs | has("missing")' "$PB")"
# shellcheck disable=SC2016  # literal ${{ }} / $ARCH workflow text, matched as written
check "gate reads report's missing through env" '${{ needs.report.outputs.missing }}' \
  "$(yq '.jobs.gate.steps[] | select(.run) | .env.MISSING' "$PB")"
# shellcheck disable=SC2016  # literal ${...} text of gate.sh, matched as written
check "gate.sh names a real failure next to a queue (F1)" "1" \
  "$({ grep -cF 'Failed on Launchpad: ${failed//,/, } — a real build failure; it is retried by the same re-run.' "$GS" || true; })"
check "gate.sh is executable in git (the step runs it directly)" "100755" \
  "$(git -C "$HERE" ls-files -s -- gate.sh | cut -d' ' -f1)"
check "gate step runs exactly gate.sh" ".github/scripts/gate.sh" \
  "$(yq '.jobs.gate.steps[] | select(.name == "Require a published build for build-affecting PRs") | .run' "$PB")"
check "gate step env: five vars, today's values" "EVENT_NAME,BUILD,REPORT,QUEUED,MISSING" \
  "$(yq '.jobs.gate.steps[] | select(.run) | .env | keys | join(",")' "$PB")"
# shellcheck disable=SC2016  # literal ${{ }} workflow text, matched as written
check "gate step env values" '${{ github.event_name }}|${{ needs.changes.outputs.build }}|${{ needs.report.result }}|${{ needs.report.outputs.queued }}|${{ needs.report.outputs.missing }}' \
  "$(yq '.jobs.gate.steps[] | select(.run) | .env | [.EVENT_NAME, .BUILD, .REPORT, .QUEUED, .MISSING] | join("|")' "$PB")"
check "gate job's first step is a SHA-pinned checkout" "true" "$(yq '.jobs.gate.steps[0].uses | test("^actions/checkout@[0-9a-f]{40}$")' "$PB")"
# shellcheck disable=SC2016  # literal ${{ }} workflow text, matched as written
check "gate needs [changes, report], if always()" 'changes,report ${{ always() }}' \
  "$(yq '(.jobs.gate.needs | join(",")) + " " + .jobs.gate.if' "$PB")"
# shellcheck disable=SC2016  # literal ${{ }} workflow text, matched as written
check "gate: no \${{ }} inside run:" "0" "$(yq '.jobs.gate.steps[].run // ""' "$PB" | { grep -cF '${{' || true; })"

# Fix wave F6: remote-build.sh reads LP_BUILD as a script path; the web link must not use that name.
check "build-publish: no step sets LP_BUILD (F6)" "0" "$(yq '[.jobs.build-publish.steps[] | select(.env | has("LP_BUILD"))] | length' "$PB")"
# shellcheck disable=SC2016  # literal ${{ }} / $ARCH workflow text, matched as written
check "Require-published step takes the web link as LP_LINK (F6)" "true" \
  "$(yq '[.jobs.build-publish.steps[] | select(.env | has("LP_LINK")) | select(.run | test("\\(\\$LP_LINK\\)"))] | length == 1' "$PB")"

# 5. No ${{ }} expression inside shell or github-script code: values reach scripts via env: (W-4 D10, audit D12).
offenders=""
for f in "$WF"/*.yml "$WF"/*.yaml; do
  [ -e "$f" ] || continue
  # shellcheck disable=SC2016  # literal ${{ is the grep pattern
  n="$( { yq '.jobs[].steps[] | select(has("run")) | .run' "$f"; yq '.jobs[].steps[] | select(.with.script != null) | .with.script' "$f"; } | grep -c '\${{' )"
  [ "$n" = 0 ] || offenders="$offenders $(basename "$f"):$n"
done
check "no \${{ }} inside run: or with.script:" "" "${offenders# }"

# 6. Every action is pinned to a commit and names its version for Renovate (W-4 D12, audit D15).
unpinned="$(grep -hE '^\s*(- )?uses:' "$WF"/*.yml | grep -vE 'uses: [A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+$' | sed 's/^ *//' | paste -sd'|' -)"
check "every uses: is @<40-hex> # vX.Y.Z" "" "$unpinned"

[ "$fail" -eq 0 ] && echo "All workflow tests passed." || echo "Some workflow tests FAILED."
# F2: the meta step validates the version before it derives the track from it.
meta_run="$(yq '.jobs[].steps[] | select(.id == "meta") | .run' "$PB")"
v_ln="$(printf '%s\n' "$meta_run" | grep -n 'is-release-version' | head -1 | cut -d: -f1)"
t_ln="$(printf '%s\n' "$meta_run" | grep -n 'version-to-track' | head -1 | cut -d: -f1)"
check "pr-build-snap meta: is-release-version precedes version-to-track" "true" \
  "$([ -n "$v_ln" ] && [ -n "$t_ln" ] && [ "$v_ln" -lt "$t_ln" ] && echo true || echo false)"

exit "$fail"
