#!/usr/bin/env bash
# lp-collect.sh — scheduled collector for handed-over Launchpad builds (W-12).
# For each open PR whose latest run of the head failed and left lp-queued-<arch> records, ask
# Launchpad (anonymously, via lp-build.sh state) whether every recorded build is final; if so,
# re-run the failed jobs so the legs collect and publish. Prints one line per PR:
#   #<N>: <rerun|skip|cap> (<reason>)
# Env: REPO (owner/name, required), GH_TOKEN (for gh), LP_COLLECT_MAX_ATTEMPTS (10),
#      WORKFLOW_FILE (pr-build-snap.yml), LP_BUILD (path of lp-build.sh),
#      LP_COLLECT_BUDGET_SECONDS (420; overall deadline, checked before each PR, each state call and the re-run POST;
#      past it the tick prints "deadline: skip remaining PRs" and ends green).
# P7: never fails the job — an API error for one PR is a ::warning:: and the next PR goes on.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
LP_BUILD="${LP_BUILD:-$HERE/lp-build.sh}"
MAX_ATTEMPTS="${LP_COLLECT_MAX_ATTEMPTS:-10}"
BUDGET="${LP_COLLECT_BUDGET_SECONDS:-420}"
WORKFLOW_FILE="${WORKFLOW_FILE:-pr-build-snap.yml}"
POS_INT='^[1-9][0-9]*$'
SHA_RE='^[0-9a-f]{40}$'

if [ -z "${REPO-}" ]; then echo "lp-collect.sh: REPO is required" >&2; exit 2; fi
[[ $MAX_ATTEMPTS =~ $POS_INT ]] || MAX_ATTEMPTS=10
[[ $BUDGET =~ $POS_INT ]] || BUDGET=420
deadline=$(( $(date +%s) + BUDGET ))
# P7: past the deadline the tick ends green; the next tick picks up the rest.
out_of_time() { [ "$(date +%s)" -ge "$deadline" ] && { echo "deadline: skip remaining PRs"; return 0; }; return 1; }

base="${RUNNER_TEMP:-$(mktemp -d)}"
tmp="$(mktemp -d "$base/lp-collect.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

say() { printf '#%s: %s (%s)\n' "$1" "$2" "$3"; }
warn() { printf '::warning::#%s: %s\n' "$1" "$2"; }
ghx() { gh "$@" </dev/null; }

archs=()
while IFS= read -r a; do [ -n "$a" ] && archs+=("$a"); done < <(yq '.platforms | keys | .[]' < "$REPO_ROOT/snap/snapcraft.yaml")
if [ "${#archs[@]}" -eq 0 ]; then echo "::warning::lp-collect.sh: no platforms in snap/snapcraft.yaml"; exit 0; fi
name_re="^lp-queued-($(IFS='|'; echo "${archs[*]}"))\$"

pulls="$tmp/pulls.json"
if ! ghx api "repos/$REPO/pulls?state=open&base=main&per_page=100" > "$pulls"; then
  echo "::warning::could not list open pull requests"; exit 0
fi
rows="$(jq -r '.[]? | [.number, .head.sha, (.head.repo.full_name // "null")] | map(tostring) | join("\u001f")' < "$pulls" 2>/dev/null)" || {
  echo "::warning::could not read the pull request list"; exit 0; }

while IFS=$'\037' read -r n pr_head pr_repo; do
  out_of_time && exit 0   # deadline
  [ -n "$n" ] || continue
  [[ $n =~ $POS_INT ]] || { warn "$n" "skipped: PR number is not a positive integer"; continue; }
  [ "$pr_repo" = "$REPO" ] || { say "$n" skip "fork"; continue; }
  [[ $pr_head =~ $SHA_RE ]] || { warn "$n" "skipped: PR head is not a 40-hex sha"; continue; }

  runs="$tmp/runs-$n.json"
  ghx api "repos/$REPO/actions/workflows/$WORKFLOW_FILE/runs?head_sha=$pr_head&event=pull_request&per_page=10" > "$runs" \
    || { warn "$n" "could not list workflow runs"; continue; }
  run_row="$(jq -r '[.workflow_runs[]?] | max_by(.run_number) // empty | [.id, .run_attempt, .head_sha, .status, (.conclusion // "-")] | map(tostring) | join("\u001f")' < "$runs" 2>/dev/null)" \
    || { warn "$n" "could not read the workflow runs"; continue; }
  [ -n "$run_row" ] || { say "$n" skip "no run"; continue; }
  IFS=$'\037' read -r run_id run_attempt run_head run_status run_conclusion <<< "$run_row"
  [[ $run_id =~ $POS_INT && $run_attempt =~ $POS_INT && $run_head =~ $SHA_RE ]] \
    || { warn "$n" "skipped: run fields failed validation"; continue; }
  [ "$run_head" = "$pr_head" ] || { say "$n" skip "run head is not the PR head"; continue; }   # D12 head sha
  if [ "$run_status" != completed ] || [ "$run_conclusion" != failure ]; then say "$n" skip "run not failed"; continue; fi

  arts="$tmp/arts-$n.json"
  ghx api "repos/$REPO/actions/runs/$run_id/artifacts?per_page=100" > "$arts" \
    || { warn "$n" "could not list artifacts of run $run_id"; continue; }
  art_rows="$(jq -r '.artifacts[]? | select(.expired == false and (.size_in_bytes // 0) <= 4096) | [.id, .name] | map(tostring) | join("\u001f")' < "$arts" 2>/dev/null)" \
    || { warn "$n" "could not read the artifact list"; continue; }

  declare -A best=()   # arch -> highest artifact id
  while IFS=$'\037' read -r aid aname; do
    [ -n "$aid" ] || continue
    [[ $aid =~ $POS_INT ]] || continue
    [[ $aname =~ $name_re ]] || continue
    arch="${aname#lp-queued-}"
    if [ -z "${best[$arch]:-}" ] || [ "$aid" -gt "${best[$arch]}" ]; then best[$arch]="$aid"; fi
  done <<< "$art_rows"
  if [ "${#best[@]}" -eq 0 ]; then unset best; say "$n" skip "no records"; continue; fi

  kept=()   # "<arch>\t<recipe>"
  dl_failed=0
  for arch in $(printf '%s\n' "${!best[@]}" | LC_ALL=C sort); do
    aid="${best[$arch]}"
    zip="$tmp/lp-queued-$arch.zip"; rec="$tmp/lp-queued-$arch.json"
    if ! ghx api "repos/$REPO/actions/artifacts/$aid/zip" > "$zip"; then dl_failed=1; break; fi
    unzip -p "$zip" "lp-queued-$arch.json" > "$rec" 2>/dev/null || continue
    row="$("$LP_BUILD" record-check "$rec" "$arch" "$run_head" --attempt "$run_attempt")" || continue
    kept+=("$arch"$'\t'"${row%%$'\t'*}")
  done
  unset best
  [ "$dl_failed" -eq 0 ] || { warn "$n" "could not download a record of run $run_id"; continue; }
  [ "${#kept[@]}" -gt 0 ] || { say "$n" skip "no valid record for attempt $run_attempt"; continue; }

  all_final=1; summary=()
  for item in "${kept[@]}"; do
    arch="${item%%$'\t'*}"; recipe="${item#*$'\t'}"
    out_of_time && exit 0   # deadline
    st="$("$LP_BUILD" state "$recipe" "$arch" 2>/dev/null | cut -f1)"
    [ -n "$st" ] || st=error
    case "$st" in built|failed|none) ;; *) all_final=0 ;; esac
    summary+=("$arch=$st")
  done
  list="$(IFS=,; echo "${summary[*]}")"
  if [ "$all_final" -ne 1 ]; then say "$n" skip "waiting: $list"; continue; fi
  if [ "$run_attempt" -ge "$MAX_ATTEMPTS" ]; then
    echo "::warning::#$n: run $run_id reached attempt $run_attempt; the collector stops re-running it — re-run by hand if Launchpad has finished."
    say "$n" cap "attempt $run_attempt"; continue
  fi
  # F5: the head may have moved since the list read; a re-run of a stale head would publish it.
  pull="$tmp/pull-$n.json"
  ghx api "repos/$REPO/pulls/$n" > "$pull" || { warn "$n" "could not re-read the pull request before re-running run $run_id"; continue; }
  now_head="$(jq -r '.head.sha // empty' < "$pull" 2>/dev/null)" || { warn "$n" "could not read the pull request before re-running run $run_id"; continue; }
  [ "$now_head" = "$run_head" ] || { say "$n" skip "head moved"; continue; }
  out_of_time && exit 0   # deadline
  if ghx api -X POST "repos/$REPO/actions/runs/$run_id/rerun-failed-jobs" > /dev/null; then
    say "$n" rerun "$list"
  else
    warn "$n" "could not re-run failed jobs of run $run_id"
  fi
done <<< "$rows"
exit 0
