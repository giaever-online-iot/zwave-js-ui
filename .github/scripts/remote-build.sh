#!/usr/bin/env bash
# remote-build.sh — `snapcraft remote-build` for the given archs, fetching the
# artifacts with retry so a TRANSIENT network failure during the download does
# not fail an otherwise-green build.
#
# Why: the Launchpad build can SUCCEED while snapcraft's download of the artifact
# breaks mid-stream ("Connection broken: IncompleteRead"). That leaves a
# truncated .snap on disk which later fails to unsquash at upload — a passing
# build turned red by a network blip. We validate every fetched snap, drop any
# that are truncated/corrupt, and retry with a FRESH `snapcraft remote-build`
# until every requested arch has a VALID snap or the attempts are exhausted.
#
# We do NOT use `--recover`: snapcraft deletes the temporary Launchpad repo after
# each run, so `--recover` finds nothing ("Could not find repository") and re-
# fetches nothing — a proven no-op (see PR #213's log). The truncation is
# intermittent ACROSS runs, so a fresh remote-build is what actually clears it.
# A retry therefore costs a full rebuild; the default cap is one retry.
#
# A genuine single-arch BUILD failure stays tolerated: we keep whatever valid
# snaps exist and let the caller's completeness gate decide. So this never makes
# a previously-passing build fail; it only rescues transient download breakage.
#
# W-12 (one arch per call, the matrix shape; a multi-arch call keeps the path
# above unchanged): Launchpad's queue can outlast GitHub's 6 h job limit, so a
# leg waits at most T minutes and then HANDS THE BUILD OVER — it writes a state
# record (lp-build.sh record-write), outputs queued=1, and a later re-run of the
# leg RESUMES from that record (spec 6.1).
#  - D2: snapcraft gets --launchpad-timeout=T*60. Its timeout exits 75 and skips
#    cleanup, so the Launchpad build survives; letting GitHub cancel the job
#    instead sends SIGINT, and snapcraft then cancels AND deletes the builds.
#  - D3: whether a build is still queued is Launchpad's answer (lp-build.sh
#    state on the recipe named in snapcraft's newest log), not snapcraft's exit
#    code: a timeout during requestBuilds exits non-75 while the build exists.
#    A build Launchpad reports queued (or unreadable, P4) is never resubmitted.
#  - D4: a resumed leg collects the finished snap through the anonymous
#    Launchpad API (lp-build.sh collect), not `--recover`: the build id hashes
#    the whole checkout, .git included, so no later job can reproduce it.
#  - P11/P12: every other incomplete result keeps today's one fresh retry, all
#    bounded by one leg budget (LP_LEG_BUDGET_MINUTES from the script's start).
#
# Usage:  remote-build.sh <comma-separated-archs>        # e.g. amd64,arm64,armhf
# Env:    MAX_ATTEMPTS (default 2 = one retry), RETRY_DELAY seconds (default 15)
#         GITHUB_OUTPUT (optional) — receives "snaps=<valid-count>", and with one
#           arch also "queued=<0|1>" and "lp_build=<link; empty unless queued>"
#         One arch only: LAUNCHPAD_WAIT_MINUTES (T, default 90), LP_POLL_SECONDS
#           (default 60), LP_LEG_BUDGET_MINUTES (default 330), STATE_IN/STATE_OUT
#           (record paths; either may be unset), SNAP_VERSION, HEAD_SHA,
#           GITHUB_RUN_ATTEMPT, SNAPCRAFT_LOG_DIRS (space-separated), LP_BUILD
# Exit:   0 always (partial-tolerant).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ARCHS="${1:?usage: remote-build.sh <archs>, e.g. amd64,arm64,armhf}"
MAX_ATTEMPTS="${MAX_ATTEMPTS:-2}"
RETRY_DELAY="${RETRY_DELAY:-15}"
T="${LAUNCHPAD_WAIT_MINUTES:-90}"
LP_POLL_SECONDS="${LP_POLL_SECONDS:-60}"
LP_LEG_BUDGET_MINUTES="${LP_LEG_BUDGET_MINUTES:-330}"
LP_BUILD="${LP_BUILD:-$HERE/lp-build.sh}"
SNAPCRAFT_LOG_DIRS="${SNAPCRAFT_LOG_DIRS:-$HOME/.local/state/snapcraft/log $HOME/.cache/snapcraft/log}"
LP_SNAP_WEB='https://launchpad.net/~giaever-online/giaever-online-craft-remote-build/+snap'
COLLECT_FLOOR=$((35 * 60))   # P3/P12: never start a collect with less left

IFS=',' read -ra WANT <<< "$ARCHS"
want="${#WANT[@]}"
single=0; [ "$want" -eq 1 ] && single=1   # P2: hand-over only for one arch

now() { date +%s; }
start="$(now)"
left() { echo $((start + LP_LEG_BUDGET_MINUTES * 60 - $(now))); }

queued=0 lp_build=""
last_recipe="" last_state="" last_build="" last_web=""   # the last Launchpad read
first_action=1   # 0 once the leg has done something (a resume or a submit)
done_ok=0        # 1 once a valid snap is in place

# 0 iff $1 is a complete, readable squashfs. `unsquashfs -l` reads the inode and
# directory tables (near the END of the archive), so a truncated download fails
# here — unlike a superblock-only check, which a tail-truncated file would pass.
snap_ok() { unsquashfs -l "$1" >/dev/null 2>&1; }

# Drop truncated/corrupt artifacts so the next attempt re-fetches them and a bad
# file never reaches `snapcraft upload`.
prune_corrupt() {
    local f
    for f in ./*.snap; do
        [ -e "$f" ] || continue
        if ! snap_ok "$f"; then
            echo "discarding corrupt/truncated artifact: $f"
            rm -f "$f"
        fi
    done
}

valid_count() {                # number of *.snap files in the current directory
    local n=0 f
    for f in ./*.snap; do [ -e "$f" ] && n=$((n + 1)); done
    printf '%s\n' "$n"
}

# Ask Launchpad for <recipe>'s build of the arch; sets last_*. A failing helper
# reads as `error` (P4: not knowing the state never resubmits, never reads built).
lp_state() { # <recipe>
    local row st="" b="" w=""
    row="$("$LP_BUILD" state "$1" "$ARCHS")" || row=$'error\t\t'
    IFS=$'\t' read -r st b w <<< "$row"
    case "$st" in queued|built|failed|none|error) ;; *) st=error b="" w="" ;; esac
    last_recipe="$1" last_state="$st" last_build="$b" last_web="$w"
    echo "Launchpad: $1 ($ARCHS) is $st"
}

# Hand the build over to a later re-run (spec 6.1 QUEUED).
hand_over() { # <recipe> <build-api-url> <web-url>; either URL may be empty
    local link="$3"
    [ -n "$link" ] || link="$LP_SNAP_WEB/$1"
    if [ -n "${STATE_OUT:-}" ]; then
        "$LP_BUILD" record-write "$STATE_OUT" "$1" "$2" "$3" "$ARCHS" "${HEAD_SHA:-}" \
            "${GITHUB_RUN_ATTEMPT:-1}" "${SNAP_VERSION:-}" \
            || echo "::warning::could not write the Launchpad state record for $ARCHS"
    fi
    queued=1 lp_build="$link"
    echo "handed over to Launchpad: $ARCHS $link"
}

# Collect a finished build into the current directory; 0 iff a valid snap landed.
lp_collect() { # <build-api-url>
    if "$LP_BUILD" collect "$1" "$ARCHS" "${SNAP_VERSION:-}" .; then
        done_ok=1
        return 0
    fi
    echo "collect failed for $1 — submitting a fresh build"
    return 1
}

# P12: 0 iff this submit may go ahead. The leg's first action always may, as may
# any multi-arch call (P2). Otherwise there must be T+20 minutes left; if not,
# hand over a build Launchpad still has (queued/error), else say why and stop.
may_submit() {
    local l
    [ "$single" -eq 1 ] && [ "$first_action" -eq 0 ] || return 0
    l="$(left)"
    [ "$l" -lt $(((T + 20) * 60)) ] || return 0
    if [ -n "$last_recipe" ] && { [ "$last_state" = queued ] || [ "$last_state" = error ]; }; then
        hand_over "$last_recipe" "$last_build" "$last_web"
    else
        echo "leg budget: no time for another Launchpad build (${l}s left)"
    fi
    return 1
}

# The newest snapcraft log across SNAPCRAFT_LOG_DIRS (by mtime), or nothing.
newest_log() {
    local dirs=() line
    read -ra dirs <<< "$SNAPCRAFT_LOG_DIRS"
    [ "${#dirs[@]}" -gt 0 ] || return 0
    line="$(find "${dirs[@]}" -type f -name '*.log' -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1)"
    [ -n "$line" ] && printf '%s\n' "${line#* }"
}

# --- RESUME (spec 6.1 re-run): a record from an earlier attempt of this leg ---
if [ "$single" -eq 1 ] && [ -n "${STATE_IN:-}" ] && [ -f "$STATE_IN" ] \
   && row="$("$LP_BUILD" record-check "$STATE_IN" "$ARCHS" "${HEAD_SHA:-}" --version "${SNAP_VERSION:-}")"; then
    first_action=0
    IFS=$'\t' read -r rec_recipe rec_build rec_web <<< "$row"
    wait_s=$(($(left) - COLLECT_FLOOR))                    # P12: keep the collect floor
    [ "$wait_s" -le $((T * 60)) ] || wait_s=$((T * 60))
    [ "$wait_s" -ge 0 ] || wait_s=0
    deadline=$(($(now) + wait_s))
    echo "resuming Launchpad build $rec_recipe ($ARCHS), waiting up to ${wait_s}s"
    while :; do
        lp_state "$rec_recipe"
        case "$last_state" in
            built)
                lp_collect "$last_build"
                break ;;
            queued|error)   # resume: wait up to the deadline, then hand over again
                if [ "$(now)" -ge "$deadline" ]; then
                    if [ "$last_state" = error ]; then
                        hand_over "$rec_recipe" "$rec_build" "$rec_web"
                    else
                        hand_over "$rec_recipe" "$last_build" "$last_web"
                    fi
                    break
                fi
                sleep "$LP_POLL_SECONDS" ;;
            *)              # failed / none: a fresh build (P11, RF3)
                break ;;
        esac
    done
fi

# --- SUBMIT ---
timeout_args=()
[ "$single" -eq 1 ] && timeout_args=(--launchpad-timeout=$((T * 60)))   # D2

attempt=1
# Resume already collected or handed over: no submit at all. Checked once, here,
# so inside the loop the marked D3 `break` alone stops a resubmit.
{ [ "$done_ok" -eq 1 ] || [ "$queued" -eq 1 ]; } && attempt=$((MAX_ATTEMPTS + 1))
while [ "$attempt" -le "$MAX_ATTEMPTS" ]; do
    may_submit || break   # P12 leg budget
    first_action=0
    echo "::group::remote-build attempt ${attempt}/${MAX_ATTEMPTS} (${ARCHS})"
    # A FRESH build every attempt (no `--recover`: it's a no-op — see the header).
    # `|| true`: a partial-arch failure must not abort, and a transient fetch
    # error is handled by the validate+retry below.
    snapcraft remote-build -v --launchpad-accept-public-upload --build-for="$ARCHS" "${timeout_args[@]}" || true
    echo "::endgroup::"

    prune_corrupt
    count="$(valid_count)"
    echo "valid snaps after attempt ${attempt}: ${count}/${want}"
    [ "$count" -ge "$want" ] && break

    if [ "$single" -eq 1 ]; then
        log="$(newest_log)"
        recipe=""
        [ -n "$log" ] && recipe="$("$LP_BUILD" recipe-from-log "$log")"
        if [ -z "$recipe" ]; then
            echo "no Launchpad recipe in the snapcraft log — retrying as today"
        else
            lp_state "$recipe"
            case "$last_state" in
                queued|error)
                    hand_over "$recipe" "$last_build" "$last_web"
                    break   # D3: queued is never resubmitted
                    ;;
                built)   # P3: finished at the timeout edge; collect, don't rebuild
                    if [ "$(left)" -lt "$COLLECT_FLOOR" ]; then
                        hand_over "$recipe" "$last_build" "$last_web"
                        break
                    fi
                    lp_collect "$last_build" && break ;;
            esac   # failed / none / a failed collect: today's retry (P11)
        fi
    fi

    if [ "$attempt" -lt "$MAX_ATTEMPTS" ]; then
        echo "incomplete (${count}/${want}) — rebuilding in ${RETRY_DELAY}s"
        sleep "$RETRY_DELAY"
    fi
    attempt=$((attempt + 1))
done

count="$(valid_count)"
ls -1 ./*.snap 2>/dev/null || echo "(no .snap files produced)"
echo "snaps=${count}"
if [ -n "${GITHUB_OUTPUT:-}" ]; then
    echo "snaps=${count}" >> "$GITHUB_OUTPUT"
    if [ "$single" -eq 1 ]; then
        echo "queued=${queued}" >> "$GITHUB_OUTPUT"
        echo "lp_build=${lp_build}" >> "$GITHUB_OUTPUT"
    fi
fi
exit 0
