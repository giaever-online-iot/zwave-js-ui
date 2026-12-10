#!/usr/bin/env bash
# gate.sh — the PR gate's decision (pr-build-snap.yml, job `gate`), kept in a script so
# gate.test.sh can exercise it. Env (the step always sets all five; unset = empty):
#   EVENT_NAME  github.event_name
#   BUILD       "true" when the PR changes build inputs
#   REPORT      result of the `report` job
#   QUEUED      CSV of archs still queued on Launchpad (W-12)
#   MISSING     CSV of archs not published (W-12 F1)
# Exit 0: gate passes. Exit 1: red (queued, failed or unpublished build).
set -euo pipefail
EVENT_NAME="${EVENT_NAME-}"; BUILD="${BUILD-}"; REPORT="${REPORT-}"
QUEUED="${QUEUED-}"; MISSING="${MISSING-}"

if [ "$EVENT_NAME" != "pull_request" ]; then
  echo "Not a pull_request event — gate not applicable."; exit 0
fi
if [ "$BUILD" != "true" ]; then
  echo "No snap/src/requirements changes — no build required; gate passes."; exit 0
fi
if [ "$REPORT" = "success" ]; then
  echo "Build published successfully; gate passes."; exit 0
fi
# W-12 D8: red while queued, but named as a queue; the collector re-runs it.
if [ -n "$QUEUED" ]; then
  echo "::error::Queued on Launchpad: ${QUEUED//,/, } — not a build failure. This check re-runs by itself when Launchpad finishes; auto-merge stays armed."
  # F1: an arch that is missing but not queued really failed; never hide it behind the queue.
  failed="$(comm -23 <(printf '%s' "$MISSING" | tr ',' '\n' | sed '/^$/d' | sort -u) \
                     <(printf '%s' "$QUEUED"  | tr ',' '\n' | sed '/^$/d' | sort -u) | paste -sd, - || true)"
  if [ -n "$failed" ]; then
    echo "::error::Failed on Launchpad: ${failed//,/, } — a real build failure; it is retried by the same re-run."
  fi
  exit 1
fi
echo "::error::This PR changes build inputs but the snap build/publish did not succeed (report=$REPORT). Don't merge until the build is green and published."
exit 1
