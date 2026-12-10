# W-12: Launchpad builds outlive one GitHub job — implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Launchpad build that outlives one GitHub job is handed over after 90 minutes, recorded, collected by a re-run of the same leg (no second Launchpad build), and published to `v<MM>/edge/pr-<N>`. A 15-minute scheduled collector triggers that re-run. While a build waits in the queue, the PR says "queued on Launchpad, not a build failure".

**Architecture:** Two new scripts. `lp-build.sh` does every anonymous Launchpad read: it finds the recipe name in the snapcraft log, reports the build state, collects and validates the snap, and writes and checks the state record. `lp-collect.sh` is the collector: it holds only `GITHUB_TOKEN` and calls `rerun-failed-jobs`. `remote-build.sh` gets the submit, hand-over and resume state machine (spec §6.1). `pr-build-snap.yml` passes the state record between attempts as the per-arch artifact `lp-queued-<arch>`. `pr-comment.sh` and `gate` report queued architectures honestly. The new `lp-collect.yml` runs the collector every 15 minutes.

**Tech Stack:** bash 5 (5.3 on the runner), GitHub Actions (`ubuntu-latest` = ubuntu-26.04), `gh api`, `curl`, `jq`, `yq` (mikefarah v4), `unsquashfs`/`mksquashfs`, `zip`/`unzip`, snapcraft 9.3 `remote-build`, Launchpad REST API `devel` (read anonymously).

**Spec:** `docs/superpowers/specs/2026-12-10-launchpad-build-outlives-job-design.md` (approved at `9b7261f`; do not edit it). Its D1–D14 bind every task here.

## Binding answers (W-12 decision 1, Joachim, 2026-12-10: "Approve the spec with all three recommendations")

- **Q1 → 1.** While a build is queued, `gate` is **red** with the message "Queued on Launchpad: <archs> — not a build failure. This check re-runs by itself when Launchpad finishes; auto-merge stays armed." Auto-merge stays armed and the collector turns `gate` green. No neutral or pending trick, and no change to branch protection.
- **Q2 → 1.** *T* = **90 minutes** (`LAUNCHPAD_WAIT_MINUTES: '90'`).
- **Q3 → 1.** Leftover Launchpad recipes are **not** cleaned up here. That is a follow-up wish (spec D14), recorded as a `followUp` on W-12 in Task 8.

## Plan-level decisions (builder's choices the spec left open; each with its reason)

- **P1. The spike triggers on `push` to a throwaway branch, not on `workflow_dispatch`.** *Why:* GitHub starts a `workflow_dispatch` run only when the workflow file is on the default branch, so a dispatch spike would mean committing to `main`. No workflow in this repo triggers on `push`, so pushing `spike/w12-rerun` starts the spike workflow and nothing else.
- **P2. Hand-over applies only when `remote-build.sh` gets exactly one arch** (the matrix call shape). A multi-arch call keeps today's path and gets no `--launchpad-timeout`. *Why:* one recipe per leg keeps the record per arch (spec 6.2.3); the existing 3-arch tests stay unchanged.
- **P3. If Launchpad answers `built` right after a submit** (the build finished at the timeout edge, so the recipe still exists), the leg collects it through the API instead of resubmitting. *Why:* spec 6.1 only names queued and failed after a submit. Collecting a finished build saves a full rebuild and uses the same validation as the resume path (D11).
- **P4. A Launchpad transport error (`error`: HTTP 5xx, timeout, unreadable JSON) is never final.** After a submit or on resume, the leg hands over and keeps the record. The collector waits for the next tick. *Why:* on the night of E1 Launchpad answered 503 for hours. Not knowing the state must never resubmit (a second build) and never read as built (D6's "unknown must not read as success").
- **P5. The record carries two extra fields, `build` (API URL) and `web_link`, which may be empty.** *Why:* the comment needs a build link (spec 6.2.4), and an `error` hand-over knows only the recipe. An empty link falls back to the recipe's web page.
- **P6. `report` folds the snapcraft log into the comment only when nothing was published *and* nothing is queued.** *Why:* a queued leg's log is hundreds of `Pending: <arch>` lines, and folding it in would make the comment read as "broken" (S7).
- **P7. The collector never fails its job.** An API error for one PR becomes a `::warning::` and the collector moves on to the next PR, then exits 0. *Why:* a red scheduled job every 15 minutes during a GitHub hiccup is noise. A stuck PR still says "re-run failed jobs" (approach B is the manual fallback).
- **P8. The `.snap` URL regex pins the version part to `[A-Za-z0-9.+~-]+`.** The spec has `[^/]+`. *Why:* `[^/]+` lets `?` and `#` through, and the query-injection test (spec §8) must reject them. Real URL: `…/+build/3381504/+files/zwave-js-ui_v11.27.3_arm64.snap`.
- **P9. The arch allow-list is `snap/snapcraft.yaml` `.platforms | keys`** (today `amd64 arm64 armhf`). *Why:* one source of truth, the same one `meta` uses.
- **P10. Every `run:` block this plan adds or rewrites reads `${{ }}` values through `env:`**, never inline. *Why:* W-4 (`docs/superpowers/plans/2026-12-10-security-hardening-wave.md`, Task 10) makes that a test rule across these files. W-12 lands first, so W-4 then has no W-12 line to rewrite.
- **P11. Today's single fresh-build retry stays for every incomplete result, not only corrupt fetches** (controller's ruling on review finding 2). That means no recipe in the log, a Launchpad `failed` or `none` after a submit, or a corrupt or missing download. *Why:* today's `remote-build.sh` retries any incomplete result once with a fresh build (`MAX_ATTEMPTS=2`), and that is what spec §6.1's "as today" means. On the 503 "Could not find repository" night, such a retry is what got builds through. A build Launchpad reports as `queued` (or `error`, P4) is still **never** resubmitted. The leg budget (P12) bounds the whole thing.
- **P12. One time budget for the whole leg: `LP_LEG_BUDGET_MINUTES` (default `330`), counted from the start of `remote-build.sh`** (review finding 1). Before any submit that is not the leg's first action, and before a collect that follows a submit, the leg checks how much budget is left. With less than *T*+20 minutes left, it does not submit again: it hands over if Launchpad says the last recipe is `queued` or `error`, and otherwise it ends red as today. With less than 35 minutes left, it does not collect: it hands over the `built` recipe so that the re-run collects it. `collect` downloads with `--max-time 600` (the snap is about 115 MB). *Why:* without a budget the worst case is about 9 h (a resume wait *T*, then a collect, then submit 1 *T*, then submit 2 *T*). That runs past GitHub's 6 h cancel, and the cancel's SIGINT is exactly the cancel-and-delete risk that D2 avoids. 330 minutes leaves 30 minutes for checkout, publish and the steps after the build.

## Global Constraints

- Branch `ci/w12-launchpad-handover` from `origin/main`, worktree `.worktrees/w12-build` (`git worktree add -b ci/w12-launchpad-handover .worktrees/w12-build origin/main`; `/.worktrees/` is already in `.gitignore`). Copy the spec and this plan in with `git checkout origin/docs/w12-launchpad-async-spec -- docs/superpowers/specs/2026-12-10-launchpad-build-outlives-job-design.md docs/superpowers/plans/2026-12-10-launchpad-build-outlives-job.md` as the first commit.
- *T* default `90` minutes, from `LAUNCHPAD_WAIT_MINUTES`; poll every `60` s (`LP_POLL_SECONDS`); snapcraft gets `--launchpad-timeout=$((T*60))`.
- Launchpad project, verbatim: `~giaever-online/giaever-online-craft-remote-build`. Recipe `^snapcraft-zwave-js-ui-[0-9a-f]{32}$`. Build API URL `^https://api\.launchpad\.net/devel/~giaever-online/giaever-online-craft-remote-build/\+snap/snapcraft-zwave-js-ui-[0-9a-f]{32}/\+build/[0-9]+$`. Web URL: the same with `https://launchpad\.net/` in place of `https://api\.launchpad\.net/devel/`. File URL `^https://launchpad\.net/~giaever-online/giaever-online-craft-remote-build/\+snap/snapcraft-zwave-js-ui-[0-9a-f]{32}/\+build/[0-9]+/\+files/zwave-js-ui_[A-Za-z0-9.+~-]+_<arch>\.snap$` (P8).
- **Validation matches the whole string with bash `[[ $v =~ $RE ]]`**, never with `grep`, `awk` or `case` globs (review finding 3). `grep -qE '^…$'` tests each line, so it accepts `$'<valid>\nevil'`. A JSON field can carry a newline, and `$(jq -r …)` keeps it.
- Leg budget `LP_LEG_BUDGET_MINUTES` default `330` (P12); `collect` uses `curl --max-time 600`.
- Every mutation check runs `bash -n <file>` straight after its `sed`, and a mutant that fails `bash -n` does not count as killed. Every line a mutation deletes (`# D3 …`, `# D10 …`, `# D12 …`) is one complete statement on its own line, so deleting it leaves valid syntax (review finding 8).
- D6 mapping, verbatim: `Needs building`, `Dispatching build`, `Currently building`, `Gathering build output`, `Uploading build` → `queued`; `Successfully built` → `built`; everything else, including unknown states → `failed`.
- State artifact `lp-queued-<arch>` holds the file `lp-queued-<arch>.json`, uploaded with `overwrite: true` and `retention-days: 14`.
- Collector: cron `*/15 * * * *` + `workflow_dispatch`; `permissions: {actions: write, contents: read, pull-requests: read}`; `concurrency: {group: lp-collect, cancel-in-progress: false}`; no `secrets.`; re-run cap: attempt `10`.
- Copy, verbatim: gate: `Queued on Launchpad: <archs> — not a build failure. This check re-runs by itself when Launchpad finishes; auto-merge stays armed.` Leg: `<arch>: queued on Launchpad (<web link>) — not a build failure. This leg re-runs by itself when Launchpad finishes.` Comment line: `  ⏳ <arch>: queued on Launchpad — not a build failure; re-runs by itself when the build finishes: <web link>`.
- New `uses:` lines keep the file's current `@vN` style (`actions/checkout@v7`, `actions/upload-artifact@v7`, `actions/download-artifact@v8`), so W-4's pinning pass (its Task 12) covers them. Do not pin them here.
- Every `.github/scripts/*.sh` passes `shellcheck` at **default** severity (what `helper-tests` runs) on the laptop's 0.9.0, and avoids the ubuntu-26.04 traps (memory *ci-ubuntu-2604-runner-gotchas*): no `[ … ]; x "$?"` (SC2319) and no prefix-assignment `VAR=x func` that relies on an `export` leaking. New scripts are committed executable (`git add --chmod=+x`).
- The snap `yq` cannot read the host `/tmp` (memory *snap-tools-cannot-read-host-tmp*). Scripts feed `yq` through **stdin** or point it at repo files only. Run the tests from the `$HOME`-side worktree.
- Launchpad calls use `curl -4` (the runners have no IPv6 route; see the existing gai.conf step).
- Do not touch: `release-on-merge.yml`, `auto-merge.yml`, branch protection, any secret, the snap itself (`snap/`, `src/`).
- Test style: the repo's `.github/scripts/*.test.sh` pattern (`check desc expected actual`, `fail=0`, final summary line, `exit "$fail"`). `helper-tests` runs them all.

## Review Focus

1. **Launchpad down (5xx or timeout) right after a hand-over** must neither resubmit nor read as built. The leg hands over with the record it has, and the collector waits. Tests: Task 2 `state: 500 → error`, Task 4 `submit + error → handover, one submit` and `resume: error until T → handover keeps record build`, Task 6 `skip while an arch reads error`.
2. **Two snapcraft submits in one leg** (the first build fails on Launchpad, the retry then hands over): the record must name the **second** recipe, read from the newest log file. Task 4 `two submits: record names the second recipe`.
3. **The recipe is gone or has no build for the arch** on resume (`none`) → fresh submit, not a wait that never ends. Task 4 `resume: record + none → fresh submit`, Task 6 `rerun when a recorded arch reads none`.
4. **A collected snap's file name and version carry the `v` prefix** (`zwave-js-ui_v11.27.3_arm64.snap`, real). The publish step's glob `${SNAP_NAME}*${ARCH}.snap` must still match, and the version check compares like with like (`SNAP_VERSION` = `snapcraft.yaml` `.version`, `v`-prefixed). Task 3 `collect: real-shaped file name lands in dir and matches the publish glob`.
5. **A human presses "Re-run failed jobs" before Launchpad finishes.** The leg polls up to *T*, hands over again and writes a record for the **new** attempt. The collector and `report` then follow that attempt, and the cap counts it. Task 4 `resume: queued until T → re-handover stamped with the new attempt`, Task 3 `queued-archs ignores an older attempt`.

## File structure

| File | Responsibility | Task |
|---|---|---|
| `.github/workflows/w12-spike.yml` (throwaway branch `spike/w12-rerun` only, never merged) | Settles E8 (download) and `rerun-failed-jobs` with `GITHUB_TOKEN` | 1 |
| `docs/superpowers/plans/2026-12-10-launchpad-build-outlives-job-spike.md` | The spike's results, with run ids and outputs | 1 |
| `.github/scripts/fixtures/lp/*` | Real Launchpad JSON + log excerpt + `snap.yaml` | 1, 2 |
| `.github/scripts/lp-build.sh` + `lp-build.test.sh` | Every anonymous Launchpad read; record write/check | 2, 3 |
| `.github/scripts/remote-build.sh` + `remote-build.test.sh` | The §6.1 state machine around the existing retry | 4 |
| `.github/scripts/pr-comment.sh` + `pr-comment.test.sh` + `fixtures/pr-comment/*.md` | Queued lines; byte-identical output without any | 5 |
| `.github/scripts/lp-collect.sh` + `lp-collect.test.sh` | The collector's decision and re-run call | 6 |
| `.github/workflows/pr-build-snap.yml`, `.github/workflows/lp-collect.yml`, `.github/scripts/workflows.test.sh`, `CLAUDE.md` | Wiring, guards, docs | 7 |

---

### Task 1: Spike (spec §11): does a re-run see the previous attempt's artifact, and does `rerun-failed-jobs` accept `GITHUB_TOKEN`?

Nothing in this task lands on `main`. It runs on a throwaway branch of the public repo, uses no secret, opens no PR and starts no Launchpad build.

**Files:**
- Create (throwaway branch only): `.github/workflows/w12-spike.yml`, `spike/rerun-target`
- Create (feature branch): `docs/superpowers/plans/2026-12-10-launchpad-build-outlives-job-spike.md`, `.github/scripts/fixtures/lp/snap-yaml-arm64.yaml`

**Interfaces:**
- Produces: answers **A1** (does a re-run attempt download the previous attempt's artifact by name, through the default `actions/download-artifact@v8`?), **A2** (does `POST /repos/{o}/{r}/actions/runs/{id}/rerun-failed-jobs` return 201 with `GITHUB_TOKEN` holding exactly `actions: write, contents: read, pull-requests: read`, and does the re-run attempt actually run?), **A3** (can a dependent job read the outputs of a job that failed? `gate` relies on this to read `report.outputs.queued`), **A4** (the real `meta/snap.yaml` `version` and `architectures` of a Launchpad-built snap). Tasks 2–7 assume all four are **yes**. A **no** stops the plan at Step 9. The spike re-runs a `push`-event run, while production re-runs `pull_request` runs, so **S4 is the real test of A2** (review finding 6). If in S4 the collector's POST is refused, or attempt N+1 never starts, apply the A2 = no fallback of Step 9 then.

- [ ] **Step 1: Write the spike workflow on a throwaway branch**

The spike gets its own worktree, so the feature branch checked out in `.worktrees/w12-build` is never switched away (review finding 5). Run from the main checkout:

```bash
git fetch origin && git worktree add -b spike/w12-rerun .worktrees/w12-spike origin/main
cd .worktrees/w12-spike && mkdir -p spike
```

`.github/workflows/w12-spike.yml`:

```yaml
name: W12 spike (throwaway; delete after)
on:
  push:
    branches: [spike/w12-rerun]     # P1: workflow_dispatch needs the file on main
permissions:
  contents: read
jobs:
  leg:
    if: ${{ !contains(github.event.head_commit.message, '[caller]') }}
    runs-on: ubuntu-latest
    outputs:
      note: ${{ steps.n.outputs.note }}
    steps:
      - name: Record from an earlier attempt (default token path)
        id: dl
        uses: actions/download-artifact@v8
        continue-on-error: true
        with:
          name: w12-spike-record
          path: ${{ runner.temp }}/in
      - id: n
        run: echo "note=set-before-failing" >> "$GITHUB_OUTPUT"
      - name: Show what this attempt found
        env:
          ATTEMPT: ${{ github.run_attempt }}
          DL: ${{ steps.dl.outcome }}
        run: |
          echo "attempt=$ATTEMPT download=$DL"
          cat "$RUNNER_TEMP/in/record.json" 2>/dev/null || echo "(no record)"
      - name: Attempt 1 writes the record
        if: ${{ github.run_attempt == 1 }}
        run: mkdir -p out && echo '{"written_by_attempt":1}' > out/record.json
      - if: ${{ github.run_attempt == 1 }}
        uses: actions/upload-artifact@v7
        with:
          name: w12-spike-record
          path: out/record.json
          retention-days: 1
          overwrite: true
      - name: Fail on attempt 1; require the record later
        env:
          ATTEMPT: ${{ github.run_attempt }}
        run: |
          if [ "$ATTEMPT" = 1 ]; then echo "::error::attempt 1 fails on purpose"; exit 1; fi
          grep -q '"written_by_attempt":1' "$RUNNER_TEMP/in/record.json"
          echo "A1=yes: attempt $ATTEMPT read attempt 1's artifact"
  after:
    needs: leg
    if: ${{ always() && needs.leg.result != 'skipped' }}
    runs-on: ubuntu-latest
    steps:
      - env:
          NOTE: ${{ needs.leg.outputs.note }}
          LEG: ${{ needs.leg.result }}
        run: echo "A3: leg=$LEG note=[$NOTE]"
  caller:
    if: ${{ contains(github.event.head_commit.message, '[caller]') }}
    runs-on: ubuntu-latest
    permissions:                     # exactly lp-collect.yml's (spec D9)
      actions: write
      contents: read
      pull-requests: read
    steps:
      - uses: actions/checkout@v7
        with:
          persist-credentials: false
      - name: List, read, re-run with GITHUB_TOKEN
        env:
          GH_TOKEN: ${{ github.token }}
          REPO: ${{ github.repository }}
        run: |
          set -euo pipefail
          id="$(tr -dc 0-9 < spike/rerun-target)"
          gh api "repos/$REPO/pulls?state=open&base=main&per_page=1" --jq 'length'
          gh api "repos/$REPO/actions/runs/$id" --jq '{run_attempt, head_sha, event, conclusion}'
          aid="$(gh api "repos/$REPO/actions/runs/$id/artifacts" --jq '.artifacts[] | select(.name=="w12-spike-record") | .id')"
          gh api "repos/$REPO/actions/artifacts/$aid/zip" > a.zip && unzip -p a.zip record.json
          resp="$(gh api -X POST "repos/$REPO/actions/runs/$id/rerun-failed-jobs" -i)"
          printf '%s\n' "$resp" | sed -n 1p
```

- [ ] **Step 2: Push the leg run (attempt 1) and watch it fail on purpose**

```bash
git add .github/workflows/w12-spike.yml && git commit -m "spike(w12): throwaway re-run probe — never merge"
git push -u origin spike/w12-rerun
```

Pushing a workflow file needs the `workflow` scope on the laptop's GitHub login. If the push is refused for that reason, ask Joachim to run `gh auth refresh -s workflow` (through Chim `offer_command`) and push again.
Run: `gh run list -R giaever-online-iot/zwave-js-ui -b spike/w12-rerun -L 1 --json databaseId,conclusion`
Expected: one run, `conclusion: failure`. Its `leg` log shows `attempt=1 download=failure` and `::error::attempt 1 fails on purpose`. Its `after` log shows `A3: leg=failure note=[set-before-failing]`, which answers **A3**.

- [ ] **Step 3: Push the caller commit; it re-runs the leg run with `GITHUB_TOKEN`**

```bash
gh run list -b spike/w12-rerun -L 1 --json databaseId --jq '.[0].databaseId' > spike/rerun-target
git add spike/rerun-target && git commit -m "spike(w12): call rerun [caller]" && git push
```

Expected in the caller run's log: the PR count, `{"run_attempt":1,…,"conclusion":"failure"}`, `{"written_by_attempt":1}` (the API artifact zip is readable with these permissions) and `HTTP/2.0 201 Created`, which answers **A2** if the next step shows attempt 2 running.

- [ ] **Step 4: Confirm attempt 2 ran and read attempt 1's artifact**

Run: `gh api repos/giaever-online-iot/zwave-js-ui/actions/runs/<leg-run-id> --jq '{run_attempt, conclusion, triggering_actor: .triggering_actor.login}'` and `gh run view <leg-run-id> --attempt 2 --log | grep -E 'attempt=|A1='`
Expected: `run_attempt: 2`, `conclusion: success`, `triggering_actor: github-actions[bot]`, log lines `attempt=2 download=success` and `A1=yes`. That answers **A1** and the second half of **A2**.

- [ ] **Step 5: A4: a real Launchpad-built snap's `snap.yaml` (anonymous, read-only)**

```bash
D="$(mktemp -d -p "$HOME")"
U="$(curl -4 -fsS 'https://api.launchpad.net/devel/~giaever-online/giaever-online-craft-remote-build/+snap/snapcraft-zwave-js-ui-6894052566200f22be4f1f73cc7e0210/+build/3381504?ws.op=getFileUrls' | jq -r '.[0]')"
curl -4 -fL -o "$D/s.snap" "$U" && unsquashfs -cat "$D/s.snap" meta/snap.yaml | yq '{"name": .name, "version": .version, "architectures": .architectures}'
```

Expected: `version: v11.27.3` and `architectures: [arm64]`. If the recipe is gone by then, use any `Successfully built` build from a newer leftover recipe (`snapcraft-zwave-js-ui-…` in a recent `buildlog-*` artifact). Save the `yq` output (the three keys only) straight into the feature worktree, so that Step 7's `git add` finds it and Step 8 can remove a clean spike worktree: `mkdir -p ../w12-build/.github/scripts/fixtures/lp && unsquashfs -cat "$D/s.snap" meta/snap.yaml | yq '{"name": .name, "version": .version, "architectures": .architectures}' > ../w12-build/.github/scripts/fixtures/lp/snap-yaml-arm64.yaml`, then `rm -rf "$D"`.

- [ ] **Step 6: Save every spike log before anything is deleted** (review finding 5)

```bash
S=<this session's scratchpad>/w12-spike; mkdir -p "$S"
for id in $(gh run list -R giaever-online-iot/zwave-js-ui -b spike/w12-rerun --json databaseId --jq '.[].databaseId'); do
  for a in 1 2; do gh run view "$id" -R giaever-online-iot/zwave-js-ui --attempt "$a" --log > "$S/run-$id-attempt-$a.log" 2>&1 || true; done
done
ls -l "$S"
```

Expected: a non-empty log for the leg run's attempts 1 and 2 and for the caller run's attempt 1. The caller run has no attempt 2, so that file only holds gh's error.

- [ ] **Step 7: Write the results and commit them on the feature branch** (in `.worktrees/w12-build`)

`docs/superpowers/plans/2026-12-10-launchpad-build-outlives-job-spike.md`: one section each for A1–A4 with its answer (yes/no), the run id and attempt, and the log lines quoted from Step 6's files. Then:

```bash
cd ../w12-build
git add docs/superpowers/plans/2026-12-10-launchpad-build-outlives-job-spike.md .github/scripts/fixtures/lp/snap-yaml-arm64.yaml
git commit -m "docs(w12): spike results — artifacts across re-runs, rerun-failed-jobs with GITHUB_TOKEN"
```

Report the four answers on W-12 as a `wishlist_report` note.

- [ ] **Step 8: Clean up the throwaway branch, its runs and its worktree**

```bash
cd ../..   # the main checkout
git push origin --delete spike/w12-rerun
for id in $(gh run list -R giaever-online-iot/zwave-js-ui -b spike/w12-rerun --json databaseId --jq '.[].databaseId'); do gh run delete "$id" -R giaever-online-iot/zwave-js-ui; done
git worktree remove .worktrees/w12-spike
```

Expected: `git ls-remote origin spike/w12-rerun` prints nothing, `gh run list -b spike/w12-rerun` is empty, and `git worktree list` no longer shows `w12-spike`. The artifact expires after 1 day. The local branch `spike/w12-rerun` is **kept**: it is unmerged, so `git branch -d` refuses it, and this plan does not force-delete (review nit). The W-12 close-out removes it, once Joachim says so.

- [ ] **Step 9: Gate: all four yes → Task 2. Otherwise stop and ask.**

- **A1 = no.** Repeat Steps 1–4 with the download step given `github-token: ${{ github.token }}` and `run-id: ${{ github.run_id }}`, and `actions: read` on `leg`. This takes the public REST path, which lists a run's artifacts across attempts. If that works, plan to add `actions: read` to `build-publish` and give its download step those two inputs. Ask the **controller** on the item's Q&A, because it widens a secret-holding job's token. If it does not work, stop and ask **Joachim** on the Q&A: "A re-run cannot read the earlier attempt's state artifact, so a re-run cannot find the queued Launchpad build. 1) (recommended) `report` writes the records into the sticky PR comment as hidden markers, and the re-run leg reads them back with `GITHUB_TOKEN` (`pull-requests: read`, accepting only comments by `github-actions[bot]`): no new secret, but it changes spec D10. 2) Ship hand-over only: legs stop at *T* with an honest "queued" message, and a re-run resubmits a fresh build. 3) Drop W-12."
- **A2 = no** (403/`Resource not accessible by integration`, or attempt 2 never starts; the same applies if S4 shows it later for a `pull_request` run). This is approach B: Task 6 posts a PR comment instead of calling `rerun-failed-jobs` (`gh pr comment` with marker `<!-- lp-collect run=<id> attempt=<n> -->`, one per attempt; the text says "Launchpad finished <archs>: press **Re-run failed jobs**"), and `lp-collect.yml` gets `pull-requests: write` instead of `actions: write`. Ask **Joachim** on the Q&A: "GitHub refuses a re-run with the workflow's own token, so the collector cannot restart a finished build by itself. 1) (recommended) Ship approach B now: the collector comments 'Launchpad finished, press Re-run failed jobs' and you or Renovate's rebase re-runs it. 2) Add a fine-grained PAT secret `LP_COLLECT_TOKEN` (Actions: read and write on this repo only, nothing else), used only by `lp-collect.yml`: fully automatic, one more secret to renew yearly."
- **A3 = no.** `report` passes the queued list to `gate` as a 1-file artifact `lp-queued-summary`, and `gate` downloads it. Tell the controller in a note. No question is needed: it changes no permission.
- **A4 differs** (for example a version without `v`). Change `SNAP_VERSION`'s source in Task 7 to match what `snap.yaml` holds. Note it on the item.

---

### Task 2: `lp-build.sh`: recipe from log, build state (D6)

**Files:**
- Create: `.github/scripts/lp-build.sh` (executable), `.github/scripts/lp-build.test.sh`
- Create: `.github/scripts/fixtures/lp/snapcraft-handover.log`, `builds-amd64.json`, `builds-arm64.json`, `files-arm64.json`

**Interfaces:**
- Produces:
  - `lp-build.sh recipe-from-log <log-file>` prints the **last** name matched by `Trying to (get|create) snap recipe '(snapcraft-zwave-js-ui-[0-9a-f]{32})'` and exits 0. If there is none, it prints nothing and exits 1.
  - `lp-build.sh state <recipe> <arch>` prints one line `<state>\t<build-api-url>\t<build-web-url>` and exits 0. `<state>` is `queued|built|failed` with both URLs validated, or `none` / `error` with both URLs empty. It takes the newest entry for `arch_tag == <arch>` by `datecreated`. A 404 on the recipe or no entry for the arch gives `none`. Any other non-200, a curl failure, unparsable JSON, or an entry whose `self_link`/`web_link` fails its regex gives `error` (P4). An invalid recipe or arch exits 2 with a message on stderr and makes **no** network call. Every check is `[[ $v =~ $RE ]]` on the whole value (Global Constraints).
  - Any other subcommand prints `lp-build.sh: unknown subcommand <x>` on stderr and exits **64**. That code differs from every tested result (0, 1, 2), so each Task 3 case fails until its subcommand exists (review finding 7).
  - Internal helper `lp_get <url> <out-file>` prints the HTTP code: `curl -4 -sS --connect-timeout 30 --max-time 120 -o <out> -w '%{http_code}' <url>`, as `code="$(curl …)" || code=000`, so a failed curl reads `000` whatever it printed.
  - Internal helper `allowed_archs` = `yq '.platforms | keys | .[]' < "$REPO_ROOT/snap/snapcraft.yaml"` (P9; stdin, never a path, for the snap yq).

- [ ] **Step 1: Capture the real fixtures (anonymous GETs, public data)**

```bash
FX=.github/scripts/fixtures/lp; mkdir -p "$FX"
API='https://api.launchpad.net/devel/~giaever-online/giaever-online-craft-remote-build/+snap'
curl -4 -fsS "$API/snapcraft-zwave-js-ui-8a4e5d0572bee0bdc458a81c1211063f/builds" | jq . > "$FX/builds-amd64.json"
curl -4 -fsS "$API/snapcraft-zwave-js-ui-6894052566200f22be4f1f73cc7e0210/builds" | jq . > "$FX/builds-arm64.json"
curl -4 -fsS "$API/snapcraft-zwave-js-ui-6894052566200f22be4f1f73cc7e0210/+build/3381504?ws.op=getFileUrls" | jq . > "$FX/files-arm64.json"
grep -ciE 'oauth|token|secret|password' "$FX"/*.json   # must print 0 for each
```

If a recipe is gone (404), take the same three GETs from any newer leftover recipe and adjust the names in the tests. Copy `snapcraft-handover.log` verbatim from run 48448270017's `buildlog-amd64` lines 253–258 and 353–358 (artifact expires 2026-12-17). These are the real lines:

```text
2026-12-10 01:29:04.441 remote:       https://code.launchpad.net/~giaever-online/giaever-online-craft-remote-build/+git/snapcraft-zwave-js-ui-8a4e5d0572bee0bdc458a81c1211063f/+ref/main/+register-merge
2026-12-10 01:29:04.472 Trying to get snap recipe 'snapcraft-zwave-js-ui-8a4e5d0572bee0bdc458a81c1211063f' (attempt 1/6)
2026-12-10 01:29:04.839 HTTP Error 404: Not Found
2026-12-10 01:30:08.160 Trying to get snap recipe 'snapcraft-zwave-js-ui-8a4e5d0572bee0bdc458a81c1211063f' (attempt 6/6)
2026-12-10 01:30:08.674 Trying to create snap recipe 'snapcraft-zwave-js-ui-8a4e5d0572bee0bdc458a81c1211063f' (attempt 1/6)
2026-12-10 01:30:31.537 Monitoring build
2026-12-10 01:30:31.798 Pending: amd64
2026-12-10 01:31:02.628 Pending: amd64
```

- [ ] **Step 2: Write the failing tests**

`.github/scripts/lp-build.test.sh` harness: the stub `curl` serves routes and logs every URL. Tasks 3, 4 and 6 reuse this stub shape.

```bash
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
```

Test cases (name: assertion):

```bash
# recipe-from-log
check "log: recipe found"          "$R_AMD" "$(bash "$LB" recipe-from-log "$FX/snapcraft-handover.log")"
printf 'Pending: amd64\n' > "${TMPDIR:-/tmp}/nolog.$$"
bash "$LB" recipe-from-log "${TMPDIR:-/tmp}/nolog.$$" >/dev/null; check "log: none → exit 1" "1" "$?"
# (two names in one file → the last one; build the file with printf from the fixture + a second name)

# D6, one line per state, all through the stub
for pair in "Needs building:queued" "Dispatching build:queued" "Currently building:queued" \
  "Gathering build output:queued" "Uploading build:queued" "Successfully built:built" \
  "Failed to build:failed" "Chroot problem:failed" "Build for superseded Source:failed" \
  "Failed to upload:failed" "Cancelling build:failed" "Cancelled build:failed" "Some new state:failed"; do
  w="$(stub)"; with_state "${pair%%:*}" > "$w/b.json"; route "$w" "$API/$R_AMD/builds" "$w/b.json"
  check "D6: ${pair%%:*} → ${pair##*:}" "${pair##*:}" "$(lb "$w" state "$R_AMD" amd64 | cut -f1)"
  rm -rf "$w"
done
```

Further cases, each in its own stub workdir:
- `state: queued prints build + web` — fields 2 and 3 equal `.entries[0].self_link` and `.entries[0].web_link` of `builds-amd64.json`.
- `state: newest per arch wins` — `jq '.entries += [(.entries[0] | .buildstate="Failed to build" | .datecreated="2026-12-09T00:00:00+00:00")]'` gives `queued`. The reverse dates give `failed`.
- `state: no entry for arch → none` — `state $R_AMD arm64` against `builds-amd64.json`.
- `state: 404 → none`, `state: 500 → error`, `state: curl timeout → error` (route `hang`), `state: not JSON → error` (route to a file holding `<html>`).
- `state: entry self_link of another project → error` — rewrite `self_link` to `…/~evil/giaever-online-craft-remote-build/…`.
- `state: invalid recipe → exit 2, no network` — for each of `../x`, `snapcraft-zwave-js-ui-XYZ`, `snapcraft-zwave-js-ui-8a4e5d0572bee0bdc458a81c1211063f?ws.op=x`, `snapcraft-other-8a4e5d0572bee0bdc458a81c1211063f`: exit `2`, and `curl.log` is empty.
- `state: arch not in snapcraft.yaml → exit 2` — `state $R_AMD s390x`.
- `state: newline-injected recipe → exit 2, no network` (review finding 3) — `state "$R_AMD"$'\nevil' amd64` and `state "$R_AMD" $'amd64\nevil'`: each exits `2`, and `curl.log` is empty.
- `state: entry self_link with an embedded newline → error` — rewrite `self_link` to `"<valid self_link>\nhttps://evil"` with jq. That gives `error`.

- [ ] **Step 3: Run the tests and see them fail**

Run: `bash .github/scripts/lp-build.test.sh`
Expected: every case `FAIL` (the script does not exist yet), last line `Some lp-build tests FAILED.`

- [ ] **Step 4: Implement `recipe-from-log` and `state` in `.github/scripts/lp-build.sh`**

Use a `main` that dispatches on `$1`, with `set -uo pipefail`. Put the constants of Global Constraints at the top as `LP_SNAP_API`, `LP_SNAP_WEB`, `RECIPE_RE`, `BUILD_RE`, `WEB_RE`. Write the D6 mapping as **one** `case` on the `buildstate` string, its first pattern line beginning exactly `'Needs building'|` (the Step 6 mutation targets it):

```bash
map_state() {
  case "$1" in
    'Needs building'|'Dispatching build'|'Currently building'|'Gathering build output'|'Uploading build') echo queued ;;
    'Successfully built') echo built ;;
    *) echo failed ;;   # D6: unknown must never read as success or keep anyone waiting
  esac
}
```

The newest entry per arch: `jq -r --arg a "$arch" '[.entries[]? | select(.arch_tag==$a)] | max_by(.datecreated) // empty | [.buildstate, .self_link, .web_link] | @tsv'`.

- [ ] **Step 5: Run the tests and see them pass; shellcheck**

Run: `bash .github/scripts/lp-build.test.sh && shellcheck .github/scripts/lp-build.sh .github/scripts/lp-build.test.sh`
Expected: all `ok`, last line `All lp-build tests passed.`, and shellcheck prints nothing.

- [ ] **Step 6: Mutation check (spec §8: flip D6's `Needs building`)**

```bash
sed -i "s/'Needs building'|//" .github/scripts/lp-build.sh
bash -n .github/scripts/lp-build.sh && echo "syntax ok"
bash .github/scripts/lp-build.test.sh | grep -F 'FAIL - D6: Needs building → queued'
git checkout -- .github/scripts/lp-build.sh
```

Expected: `syntax ok`, then the `grep` prints the line, so the test turned red.

- [ ] **Step 7: Commit**

```bash
git add --chmod=+x .github/scripts/lp-build.sh
git add .github/scripts/lp-build.test.sh .github/scripts/fixtures/lp/
git commit -m "ci(w12): lp-build.sh — recipe from snapcraft log, Launchpad build state (D6)"
```

---

### Task 3: `lp-build.sh`: collect, record write and check, queued archs

**Files:**
- Modify: `.github/scripts/lp-build.sh`, `.github/scripts/lp-build.test.sh`

**Interfaces:**
- Consumes: `lp_get`, `allowed_archs` and the regex constants from Task 2; `.github/scripts/retry.sh <attempts> <delay> -- cmd`.
- Produces:
  - `lp-build.sh collect <build-api-url> <arch> <version> <dir>` prints the path of the validated snap (`<dir>/<basename of the file URL>`) and exits 0. Steps: validate the build URL against `BUILD_RE` and the arch against `allowed_archs` (exit 2 if either fails, no network); GET `<build>?ws.op=getFileUrls`; keep the URLs that match the file regex for `<arch>` **and** begin with the build's web URL; require **exactly one**; download to `<dir>/<name>.part` with `retry.sh 3 "${LP_RETRY_DELAY:-15}" -- curl -4 -fL --connect-timeout 30 --max-time 600 -o …` (P12); `unsquashfs -l` must succeed; `unsquashfs -cat <part> meta/snap.yaml | yq '.version'` must equal `<version>` and `… | yq '.architectures[]'` must contain `<arch>`; then `mv` the `.part` to the final name. Any failure removes the `.part` and the final file and exits 1.
  - `lp-build.sh record-write <out> <recipe> <build> <web> <arch> <head-sha> <run-attempt> <version>` writes `{"recipe","arch","build","web_link","head_sha","run_attempt"(number),"version"}` with `jq -n`, creating the out directory if needed. `build`/`web_link` may both be `""` (P5). It exits 2 and writes nothing if anything fails validation: the recipe regex, `BUILD_RE` with the build's recipe equal to `<recipe>`, the web URL equal to the build URL with its prefix swapped, the arch allow-list, a 40-hex head SHA, or a positive integer attempt.
  - `lp-build.sh record-check <file> <arch> <head-sha> [--attempt N] [--version V]` exits 0 and prints `<recipe>\t<build>\t<web>` only if the file is a JSON object passing every `record-write` rule, with `.arch == <arch>`, `.head_sha == <head-sha>`, and when given `.run_attempt == N` and `.version == V`. Otherwise it exits 1 silently. The attempt comparison is one complete statement on its own line, so the Step 5 mutation can delete it and leave valid syntax: `[ -z "$want_attempt" ] || [ "$rec_attempt" = "$want_attempt" ] || return 1   # D10 attempt stamp`.
  - `lp-build.sh queued-archs <dir> <head-sha> <run-attempt> <published-csv>` takes each `<dir>/lp-queued-<arch>.json` whose `record-check … --attempt <run-attempt>` passes and whose arch is not in `<published-csv>`, and prints `arch=<web>` joined by `,`, sorted by arch, as one line. An empty `web` becomes `$LP_SNAP_WEB/<recipe>`. A missing or empty dir prints an empty line. It always exits 0.

- [ ] **Step 1: Write the failing tests** (append to `lp-build.test.sh`, before the summary line)

Snap fixtures are built for real, so the real `unsquashfs` reads them:

```bash
mksnap() { # out version arch
  local d; d="$(mktemp -d)"; mkdir -p "$d/meta"
  yq ".version = \"$2\" | .architectures = [\"$3\"]" < "$FX/snap-yaml-arm64.yaml" > "$d/meta/snap.yaml"
  head -c 262144 /dev/urandom > "$d/payload"
  mksquashfs "$d" "$1" -noappend -quiet >/dev/null; rm -rf "$d"
}
B_ARM="$API/$R_ARM/+build/3381504"
F_ARM="$(jq -r '.[0]' "$FX/files-arm64.json")"     # …/+files/zwave-js-ui_v11.27.3_arm64.snap
```

Cases:
- `collect: ok` — route `$B_ARM?ws.op=getFileUrls` → `files-arm64.json`, `$F_ARM` → `mksnap good v11.27.3 arm64`. Then `collect "$B_ARM" arm64 v11.27.3 "$w/out"` exits 0 and prints `$w/out/zwave-js-ui_v11.27.3_arm64.snap`, and that file exists.
- `collect: real-shaped file name lands in dir and matches the publish glob` (Review Focus 4) — `( cd "$w/out" && ls -1 zwave-js-ui*arm64.snap )` prints the one file.
- `collect: truncated → exit 1, nothing left` — serve `head -c 100000` of a good snap. Exit 1, and `find "$w/out" -name '*.snap*'` is empty.
- `collect: wrong version → exit 1, nothing left` (`mksnap … v11.27.2 arm64`), `collect: wrong arch → exit 1, nothing left` (`… v11.27.3 amd64`).
- `collect: dropped download retried` — route `fail-once:<good>`. Exit 0, and `grep -c "$F_ARM" curl.log` = `2`.
- `collect: file URL of another owner / project / arch, or with ?query → exit 1, no download` — four `getFileUrls` variants (`~evil`, `other-project`, `_amd64.snap`, `zwave-js-ui_v1?x=y_arm64.snap`). Each exits 1, and `curl.log` holds no line with `+files`.
- `collect: two matching URLs → exit 1`.
- `collect: invalid build URL → exit 2, no network` — `https://api.launchpad.net.evil.com/devel/…`, `…/+build/1/../../x`, `…/+build/1?ws.op=x`.
- `record: round trip` — `record-write` then `record-check f arm64 <sha> --attempt 1 --version v11.27.3` prints `$R_ARM\t$B_ARM\t<web>`.
- `record: empty build/web allowed (P5)`.
- `record-write refuses invalid` — one case per rule (bad recipe, a build of another recipe, a web URL ≠ the build's, arch `s390x`, a 39-hex sha, attempt `0`). Each exits 2 and creates no file.
- `record-check: mismatch → exit 1` — the wrong arch, the wrong head SHA, `--attempt 2` against an attempt-1 record, `--version v0`, a non-JSON file, a missing file, and a hand-edited record whose recipe is `snapcraft-other-<32hex>`.
- `record-write refuses a newline-injected field` (review finding 3) — recipe `"$R_ARM"$'\nevil'`, build `"$B_ARM"$'\nx'`, head SHA `<40hex>`$'\n'`x`: each exits 2 and writes no file.
- `record-check rejects a newline-injected record` — a hand-written JSON record whose `recipe` is `"<valid recipe>\nevil"`, and another whose `web_link` is `"<valid web>\nhttps://evil"`. Each exits 1.
- `collect: newline-injected build URL → exit 2, no network` — `"$B_ARM"$'\nhttps://evil'`.
- `queued-archs ignores an older attempt` (Review Focus 5) — records amd64 (attempt 2), arm64 (attempt 1), armhf (attempt 2), with published `armhf` and attempt `2`. The output is exactly `amd64=<amd64 web>`.
- `queued-archs: empty web falls back to recipe page`; `queued-archs: missing dir → empty line, exit 0`; `queued-archs: invalid record skipped`.

- [ ] **Step 2: Run the tests and see them fail**

Run: `bash .github/scripts/lp-build.test.sh`
Expected: the Task 2 cases `ok`, and every new case `FAIL`: the unknown subcommand exits 64, which no case expects.

- [ ] **Step 3: Implement `collect`, `record-write`, `record-check`, `queued-archs`** as specified in Interfaces. `queued-archs` calls `record-check` (no second copy of the rules).

- [ ] **Step 4: Run the tests and see them pass; shellcheck**

Run: `bash .github/scripts/lp-build.test.sh && shellcheck .github/scripts/lp-build.sh .github/scripts/lp-build.test.sh`
Expected: `All lp-build tests passed.`, and shellcheck prints nothing.

- [ ] **Step 5: Mutation checks**

| Mutation | Command | Must turn red |
|---|---|---|
| Drop the attempt stamp (spec §8) | `sed -i '/# D10 attempt stamp/d' .github/scripts/lp-build.sh` | `record-check: mismatch → exit 1` (attempt case) and `queued-archs ignores an older attempt` |
| Skip the snap version check | change the version comparison to `true` | `collect: wrong version → exit 1, nothing left` |
| Accept `[^/]+` in the file regex | swap the P8 class for `[^/]+` | the `?query` case of `collect: file URL …` |

After each mutation run `bash -n .github/scripts/lp-build.sh` (it must pass; otherwise the mutant is invalid, not killed), then `bash .github/scripts/lp-build.test.sh | grep FAIL`, and expect the named case. Restore each with `git checkout -- .github/scripts/lp-build.sh`.

- [ ] **Step 6: Commit**

```bash
git add .github/scripts/lp-build.sh .github/scripts/lp-build.test.sh
git commit -m "ci(w12): lp-build.sh — collect + validate snaps, state record (D10, D11)"
```

---

### Task 4: `remote-build.sh`: submit, hand over, resume (spec §6.1)

**Files:**
- Modify: `.github/scripts/remote-build.sh`, `.github/scripts/remote-build.test.sh`

**Interfaces:**
- Consumes: `lp-build.sh recipe-from-log | state | collect | record-write | record-check` (Tasks 2–3), through `LP_BUILD` (default `$HERE/lp-build.sh`).
- Produces (the workflow relies on these):
  - Inputs. Arg 1: arch CSV (unchanged). Env: `LAUNCHPAD_WAIT_MINUTES` (default 90), `LP_POLL_SECONDS` (default 60), `LP_LEG_BUDGET_MINUTES` (default 330, P12), `STATE_IN`, `STATE_OUT` (paths; either may be unset), `SNAP_VERSION`, `HEAD_SHA`, `GITHUB_RUN_ATTEMPT`, and `SNAPCRAFT_LOG_DIRS` (space-separated, default `$HOME/.local/state/snapcraft/log $HOME/.cache/snapcraft/log`).
  - Outputs to `GITHUB_OUTPUT`: `snaps=<n>` (unchanged), `queued=<0|1>`, `lp_build=<web link or recipe page; empty unless queued>`.
  - Still exits 0 always (partial-tolerant, unchanged).
- Behaviour with exactly one arch (P2). It never calls `snapcraft` while a build is queued:
  1. **Resume.** If `STATE_IN` exists and `record-check "$STATE_IN" <arch> "$HEAD_SHA" --version "$SNAP_VERSION"` passes, set `deadline = now + wait`, with `wait = max(0, min(T*60, left - 35*60))` (P12: the same 35-minute floor as the P3 collect check), and loop. `state` → `built`: `collect` into `.`. If that succeeds, finish (snaps=1). If not, go to Submit. `failed`/`none` → Submit. `queued`/`error`: if `now ≥ deadline`, hand over (keep the record's build and web when the state is `error`), otherwise `sleep $LP_POLL_SECONDS` and ask again. `now` is `date +%s`.
  2. **Submit.** The existing loop, plus `--launchpad-timeout=$((T*60))`. After an attempt with no valid snap: `recipe-from-log` on the newest `*.log` across `SNAPCRAFT_LOG_DIRS` (by mtime, using `find … -printf '%T@ %p\n' | sort -n | tail -1`, with no `ls` parsing). No recipe → today's retry (P11). Otherwise `state`: `queued`/`error` → hand over and leave the loop (no further submit, D3/P4); `built` → `collect` (P3), and on failure today's retry; `failed`/`none` → today's retry (P11).
  2b. **Leg budget (P12).** `start` = `now` when the script begins; `left` = `start + LP_LEG_BUDGET_MINUTES*60 - now`. Before any submit that is not the leg's first action (a retry, or a submit after Resume), if `left < (T+20)*60`: do not submit. If the last state read was `queued` or `error` with a known recipe, hand over; otherwise log `leg budget: no time for another Launchpad build (<left>s left)` and end with today's result (red, `queued=0`). Before a P3 collect, if `left < 35*60`, hand over the `built` recipe instead. Resume's own wait is `max(0, min(T*60, left - 35*60))` (step 1). The budget check before a retry submit is one complete statement on its own line, ending in `# P12 leg budget`.
  3. **Hand over** = `record-write "$STATE_OUT" … "$GITHUB_RUN_ATTEMPT" "$SNAP_VERSION"` (skipped when `STATE_OUT` is unset), `queued=1`, `lp_build=<web or recipe page>`, plus the log line `handed over to Launchpad: <arch> <web>`.

- [ ] **Step 1: Write the failing tests** (extend `remote-build.test.sh`; every existing case is kept as it is)

At the top, after `RB=…`: `export SNAPCRAFT_LOG_DIRS; SNAPCRAFT_LOG_DIRS="$(mktemp -d)"` (an empty dir, so the existing cases never read the real `~/.local/state`). The existing `setup` stub records its full argument list: add `printf '%s\n' "$*" >> "$work/snapcraft_args"`.

New harness `setup_lp <mode>`. Its stub `snapcraft` counts invocations in `$work/attempts` and writes `$work/logs/<n>.log` (with `touch -d "@$((1700000000+n))"` so mtimes order them), containing `Trying to create snap recipe 'snapcraft-zwave-js-ui-<printf %032x n>' (attempt 1/6)` unless mode is `norecipe`. It exits `75` for mode `timeout`, `1` otherwise, and produces no snap. Its stub `lp-build` (`LP_BUILD=$work/bin/lp-build`) handles each subcommand as follows:
- `state`: pops the next line of `$work/states` (one state per call; it logs `state <recipe>` to `$work/lp.log` and prints `<state>\t<API>/<recipe>/+build/9\t<WEB>/<recipe>/+build/9`, or `<state>\t\t` for none/error).
- `collect`: logs the call; if `$work/collect_rc` holds `0` it writes `zwave-js-ui_v1_<arch>.snap` with `OK` into its `<dir>` and prints the path.
- `recipe-from-log`, `record-write` and `record-check`: `exec` the real `lp-build.sh`.

Stub `sleep` adds its argument to `$work/clock`, and stub `date` prints `$work/clock`. When `$work/snap_secs` exists, the stub `snapcraft` also adds its number to the clock on each invocation, which models a submit that waited on Launchpad.

Every new case runs as `( cd "$work" && PATH="$work/bin:$PATH" LP_BUILD="$work/bin/lp-build" SNAPCRAFT_LOG_DIRS="$work/logs" GITHUB_OUTPUT="$work/gho" GITHUB_RUN_ATTEMPT=1 HEAD_SHA=$SHA SNAP_VERSION=v1 STATE_OUT="$work/out/lp-queued-amd64.json" RETRY_DELAY=0 bash "$RB" amd64 )`, with `SHA=0123456789abcdef0123456789abcdef01234567`.

| Test name | Setup | Assertions |
|---|---|---|
| `handover: exit 75 + queued → queued=1, record, one submit` | `timeout`, states `queued` | `queued=1`, `snaps=0` in gho; attempts `1`; record `.recipe` = `snapcraft-zwave-js-ui-…01`, `.run_attempt` = `1`; `lp_build=` non-empty |
| `D3: exit 1 + queued → same` | `fail1`, states `queued` | as above |
| `submit + error → handover, one submit` (RF1) | `timeout`, states `error` | `queued=1`; attempts `1`; record `.build` = `""` |
| `no recipe in log → today's retry, no record` | `norecipe` | attempts `2`; `queued=0`; no record file |
| `submit + LP failed → fresh build retry` | `fail1`, states `failed`,`failed` | attempts `2`; `queued=0` |
| `submit + built → collect, no second submit (P3)` | `fail1`, states `built`, collect_rc 0 | attempts `1`; `snaps=1`; `queued=0` |
| `two submits: record names the second recipe` (RF2) | `fail1`, states `failed`,`queued` | attempts `2`; record `.recipe` ends `…02` |
| `timeout flag: 5400 by default` | `timeout`, states `queued` | `snapcraft_args` contains `--launchpad-timeout=5400` |
| `timeout flag: follows LAUNCHPAD_WAIT_MINUTES=2` | same, `LAUNCHPAD_WAIT_MINUTES=2` | contains `--launchpad-timeout=120` |
| `multi-arch keeps today's path: no timeout flag` | existing `setup flaky`, `amd64,arm64,armhf` | `snapcraft_args` lacks `--launchpad-timeout` |
| `resume: record + built → collect, no snapcraft` | `STATE_IN` = an attempt-1 record, states `built`, collect_rc 0, `GITHUB_RUN_ATTEMPT=2` | attempts file absent; `snaps=1`; `queued=0` |
| `resume: queued until T → re-handover stamped with the new attempt` (RF5) | record, states `queued`×4, `LAUNCHPAD_WAIT_MINUTES=3`, `GITHUB_RUN_ATTEMPT=2` | `state` calls = `4`; clock = `180`; no snapcraft call; new record `.run_attempt` = `2`, same `.recipe` |
| `resume: queued then built → collects` | states `queued`,`built`, collect_rc 0 | clock `60`; `snaps=1` |
| `resume: error until T → handover keeps record build` (RF1) | record with build `…/+build/7`, states `error`×4, T=3 | new record `.build` ends `/+build/7`; no snapcraft call |
| `resume: record + failed → fresh submit` (S6) | states `failed`,`queued`, mode `timeout` | attempts `1`; new record names `…01` |
| `resume: record + none → fresh submit` (RF3) | states `none`,`queued`, `timeout` | attempts `1` |
| `resume: collect fails → fresh submit` | states `built`,`queued`, collect_rc 1, `timeout` | attempts `1`; `queued=1` |
| `resume: record for another head → ignored` | record with another sha | first `state` call is for recipe `…01` (from the submit), not the record's |
| `budget: no second submit with less than T+20 left` (P12) | `fail1`, states `failed`, `snap_secs` 5400, `LP_LEG_BUDGET_MINUTES=150` | attempts `1`; `queued=0`; output has `leg budget: no time for another Launchpad build` |
| `budget: room for a second submit` (P12 boundary) | `fail1`, states `failed`,`failed`, `snap_secs` 5400, `LP_LEG_BUDGET_MINUTES=200` (110 min = T+20 left after submit 1, so not less) | attempts `2`; `queued=0` |
| `budget: resume then failed, too little left → no submit` (P12) | record, states `queued`,`queued`,`failed`, `LAUNCHPAD_WAIT_MINUTES=16`, `LP_LEG_BUDGET_MINUTES=37` (arithmetic below) | no snapcraft call; clock `120`; `queued=0`; output has `leg budget: no time for another Launchpad build` |
| `budget: built after submit with < 35 min left → hand over, no collect` (P12) | `fail1`, states `built`, `snap_secs` 5400, `LP_LEG_BUDGET_MINUTES=120` | no `collect` in `lp.log`; `queued=1`; the record names `…01` |

The arithmetic for `budget: resume then failed …`. The budget is 37 min = 2220 s, so at t=0 `left` = 2220 s. The resume wait is `max(0, min(16*60, 2220 - 35*60))` = `min(960, 120)` = 120 s, so the deadline is t=120. State reads: t=0 `queued` (0 < 120, sleep 60); t=60 `queued` (60 < 120, sleep 60); t=120 `failed`, which goes to Submit. Before that submit, `left` = 2220 - 120 = 2100 s, which is less than `(T+20)*60` = 36*60 = 2160 s, so there is no submit. The test needs T=16, not 3. With the 35-minute floor, reaching the read at t=120 needs `left - 2100 > 60`, so at least 2160 s are left at t=0 and more than 2100 s at t=120. For the submit to be refused at t=120 as well, `(T+20)*60` must exceed 2100, so T ≥ 16.

- [ ] **Step 2: Run the tests and see them fail**

Run: `bash .github/scripts/remote-build.test.sh`
Expected: the existing cases `ok` and `multi-arch keeps today's path: no timeout flag` `ok` (today's script never passes the flag, so this guard holds before and after). Every other new case `FAIL` (review finding 7).

- [ ] **Step 3: Implement the state machine in `remote-build.sh`** as specified in Interfaces. Extend the header comment with a W-12 paragraph: why `--launchpad-timeout` (D2), why queued never resubmits (D3), and why resume goes through the API rather than `--recover` (D4). Mark the single `break` that leaves the submit loop after a hand-over with the comment `# D3: queued is never resubmitted`.

- [ ] **Step 4: Run the tests and see them pass; shellcheck**

Run: `bash .github/scripts/remote-build.test.sh && shellcheck .github/scripts/remote-build.sh .github/scripts/remote-build.test.sh`
Expected: `All remote-build tests passed.`, and shellcheck prints nothing.

- [ ] **Step 5: Mutation checks**

| Mutation | Must turn red |
|---|---|
| Delete the line marked `# D3: queued is never resubmitted` | `handover: exit 75 + queued → … one submit` (attempts `2`) |
| Make resume's `queued` branch go to Submit | `resume: queued until T …` (a snapcraft call appears) |
| Pick the oldest log (`sort -n \| head -1`) | `two submits: record names the second recipe` |

| Delete the budget check before a retry submit (marked `# P12 leg budget`, one complete statement) | `budget: no second submit with less than T+20 left` |

Run `bash -n .github/scripts/remote-build.sh` after each `sed` (it must pass), then the suite. Restore each with `git checkout -- .github/scripts/remote-build.sh`.

- [ ] **Step 6: Commit**

```bash
git add .github/scripts/remote-build.sh .github/scripts/remote-build.test.sh
git commit -m "ci(w12): remote-build hands a long Launchpad build over and resumes it on re-run (D2, D3, D4)"
```

---

### Task 5: `pr-comment.sh`: queued lines

**Files:**
- Create: `.github/scripts/fixtures/pr-comment/{all,partial,none,single}.md`
- Modify: `.github/scripts/pr-comment.sh`, `.github/scripts/pr-comment.test.sh`

**Interfaces:**
- Consumes: `queued-archs` output shape `arch=<web>,arch=<web>` (Task 3).
- Produces: `pr-comment.sh <channel> <wanted-csv> <published-csv> [<queued-csv>]`. With the 4th arg absent or empty, the output is byte-identical to today's. With queued entries:
  - The failed list = wanted − published − queued.
  - If no arch is published, the first line is `⏳ Waiting on Launchpad — nothing is published to \`<chan>\` yet.` and has no install lines. Otherwise it is today's ✅/⚠️ block (the ⚠️ count is published of wanted).
  - Then one line per queued arch (sorted): `  ⏳ <arch>: queued on Launchpad — not a build failure; re-runs by itself when the build finishes: <web>`, before any `❌ Failed:` line, which is unchanged.

- [ ] **Step 1: Freeze today's output as golden files (before touching the script)**

```bash
P=.github/scripts/pr-comment.sh; G=.github/scripts/fixtures/pr-comment; CH=v11.21/edge/pr-210; mkdir -p "$G"
SNAP_NAME=zwave-js-ui "$P" "$CH" amd64,arm64,armhf amd64,arm64,armhf > "$G/all.md"
SNAP_NAME=zwave-js-ui "$P" "$CH" amd64,arm64,armhf amd64,arm64       > "$G/partial.md"
SNAP_NAME=zwave-js-ui "$P" "$CH" amd64,arm64,armhf ""                > "$G/none.md"
SNAP_NAME=zwave-js-ui "$P" "$CH" amd64 amd64                         > "$G/single.md"
```

- [ ] **Step 2: Write the failing tests** (append to `pr-comment.test.sh`)

```bash
G="$HERE/fixtures/pr-comment"; CH2=v11.21/edge/pr-210
W='https://launchpad.net/~giaever-online/giaever-online-craft-remote-build/+snap/snapcraft-zwave-js-ui-8a4e5d0572bee0bdc458a81c1211063f/+build/3381508'
same() { if cmp -s "$2" <(cat); then printf 'ok   - %s\n' "$1"; else printf 'FAIL - %s\n' "$1"; fail=1; fi; }
"$PC" "$CH2" amd64,arm64,armhf amd64,arm64,armhf    | same "golden: all, 3 args"        "$G/all.md"
"$PC" "$CH2" amd64,arm64,armhf amd64,arm64,armhf "" | same "golden: all, empty 4th arg" "$G/all.md"
# … the same pair for partial, none, single
q="$("$PC" "$CH2" amd64,arm64,armhf "" "amd64=$W,arm64=$W,armhf=$W")"
has   "queued all: waiting header"      "$q" "⏳ Waiting on Launchpad — nothing is published to \`$CH2\` yet."
has   "queued all: amd64 line"          "$q" "  ⏳ amd64: queued on Launchpad — not a build failure; re-runs by itself when the build finishes: $W"
hasnt "queued all: no 'none published'" "$q" "❌ No architectures were published"
hasnt "queued all: no failed line"      "$q" "❌ Failed:"
hasnt "queued all: no install command"  "$q" "sudo snap install"
m="$("$PC" "$CH2" amd64,arm64,armhf amd64 "arm64=$W")"
has   "mixed: partial header 1 of 3"    "$m" "⚠️ Partial publish to \`$CH2\` — 1 of 3"
has   "mixed: arm64 queued"             "$m" "⏳ arm64: queued on Launchpad"
has   "mixed: armhf failed"             "$m" "❌ Failed: armhf —"
hasnt "mixed: arm64 not failed"         "$m" "❌ Failed: arm64"
r="$("$PC" "$CH2" amd64,arm64,armhf amd64 "arm64=$W,armhf=$W")"
hasnt "rest queued: no failed line"     "$r" "❌ Failed:"
```

- [ ] **Step 3: Run the tests and see them fail**

Run: `bash .github/scripts/pr-comment.test.sh`
Expected: the golden cases `ok` (the 4th arg is ignored today), and `queued all: no failed line` and `queued all: no install command` also `ok` (today's no-publish output has neither). Every other queued case `FAIL` (review finding 7).

- [ ] **Step 4: Implement the 4th argument** per Interfaces. Keep today's code path untouched when the queued list is empty.

- [ ] **Step 5: Run the tests and see them pass; shellcheck**

Run: `bash .github/scripts/pr-comment.test.sh && shellcheck .github/scripts/pr-comment.sh .github/scripts/pr-comment.test.sh`
Expected: `All pr-comment tests passed.`, and shellcheck prints nothing.

- [ ] **Step 6: Mutation check** — leave queued archs in the failed list (drop the subtraction). Run `bash -n .github/scripts/pr-comment.sh` (it must pass); then `mixed: arm64 not failed` must turn red. Restore with `git checkout -- .github/scripts/pr-comment.sh`.

- [ ] **Step 7: Commit**

```bash
git add .github/scripts/pr-comment.sh .github/scripts/pr-comment.test.sh .github/scripts/fixtures/pr-comment/
git commit -m "ci(w12): PR comment shows archs queued on Launchpad, unchanged output otherwise"
```

---

### Task 6: `lp-collect.sh`: the collector's decision

**Files:**
- Create: `.github/scripts/lp-collect.sh` (executable), `.github/scripts/lp-collect.test.sh`

**Interfaces:**
- Consumes: `lp-build.sh record-check` and `state` (through `LP_BUILD`, default `$HERE/lp-build.sh`).
- Produces: `lp-collect.sh`, with env `REPO` (owner/name, required), `GH_TOKEN` (used by `gh`), `LP_COLLECT_MAX_ATTEMPTS` (default 10) and `WORKFLOW_FILE` (default `pr-build-snap.yml`). It prints one line per open PR, `#<N>: <rerun|skip|cap> (<reason>)`, and always exits 0 (P7; a `gh` failure for one PR prints `::warning::#<N>: <what failed>` and moves on). For each PR in `gh api "repos/$REPO/pulls?state=open&base=main&per_page=100"`:
  1. Skip unless `.head.repo.full_name == $REPO` (a fork, or `null` for a deleted fork; controller note 1).
  2. Take the newest run (`max_by(.run_number)`) of `gh api "repos/$REPO/actions/workflows/$WORKFLOW_FILE/runs?head_sha=<head.sha>&event=pull_request&per_page=10"`. Skip if there is none.
  3. Skip unless `run.head_sha == pr.head.sha`. This is one complete statement on its own line: `[ "$run_head" = "$pr_head" ] || { say "$n" skip "run head is not the PR head"; continue; }   # D12 head sha`.
  4. Skip unless `status == "completed" && conclusion == "failure"`.
  5. List `gh api "repos/$REPO/actions/runs/<id>/artifacts?per_page=100"` and keep those with `.expired == false`, a name matching `^lp-queued-(<allowed archs>)$` and `size_in_bytes ≤ 4096`; for each name keep the highest `.id`. Download each with `gh api "repos/$REPO/actions/artifacts/<aid>/zip" > <tmp>/<name>.zip` and `unzip -p … <name>.json > <tmp>/<name>.json`.
  6. Keep the records for which `record-check <file> <arch> <run.head_sha> --attempt <run.run_attempt>` passes. If none pass, skip (a genuine failure, or a stale record).
  7. For each kept record run `state <recipe> <arch>`. If every one is `built`, `failed` or `none`, call `gh api -X POST "repos/$REPO/actions/runs/<id>/rerun-failed-jobs"` and print `#<N>: rerun (<arch>=<state>,…)`. Otherwise print `#<N>: skip (waiting: <arch>=<state>,…)`. The cap is checked only at this point (review nit: no warning every 15 min while the build still waits). If every record is final **and** `run_attempt ≥ LP_COLLECT_MAX_ATTEMPTS`, it makes no POST, prints `::warning::#<N>: run <id> reached attempt <n>; the collector stops re-running it — re-run by hand if Launchpad has finished.` and `#<N>: cap (attempt <n>)`.
  Skip reasons, verbatim (the tests match them): `fork`, `no run`, `run head is not the PR head`, `run not failed`, `no records`, `no valid record for attempt <n>`, `waiting: …`.

- [ ] **Step 1: Write the failing tests**

Harness:
- A stub `gh` reads `$work/routes`, lines of the form `<ERE>\t<file>`. A GET path goes to the first route whose ERE matches. Each call is appended to `$work/gh.log` as `GET <path>` or `POST <path>`. A path with no route exits 1. A POST exits 0.
- The stub `LP_BUILD` delegates `record-check` to the real `lp-build.sh` and answers `state <recipe> <arch>` from `$work/states` (lines `<arch> <state>`).
- Records are made with the real `lp-build.sh record-write` and zipped with `zip -j`.

The JSON for pulls, runs and artifacts is built with `jq -n` in a helper `world <pr-head> <run-head> <status> <conclusion> <attempt> <head-repo>`. `REPO=giaever-online-iot/zwave-js-ui`.

| Test name | World / records / states | Assertion |
|---|---|---|
| `rerun when every recorded arch is final` | records amd64+arm64 (attempt 1); `amd64 built`, `arm64 failed` | `gh.log` has exactly one `POST repos/…/runs/111/rerun-failed-jobs`; output `#266: rerun (amd64=built,arm64=failed)` |
| `rerun when a recorded arch reads none` (RF3) | `amd64 none` | one POST |
| `skip while one arch is still queued` | `amd64 built`, `arm64 queued` | no POST; `#266: skip (waiting: …arm64=queued…)` |
| `skip while an arch reads error` (RF1) | `amd64 error` | no POST; `#266: skip (waiting: amd64=error)` |
| `skip: run head ≠ PR head` | run head_sha ≠ PR head; records stamped with the run's head | no POST; `#266: skip (run head is not the PR head)` |
| `skip: record from an older attempt` | run attempt 2, records attempt 1 | no POST; `#266: skip (no valid record for attempt 2)` |
| `skip: invalid record` | record JSON whose recipe is `snapcraft-other-<32hex>` (hand-made, zipped) | no POST; `#266: skip (no valid record for attempt 1)` |
| `skip: no records` | failure run, no `lp-queued-*` artifacts | no POST; `#266: skip (no records)` |
| `skip: run succeeded` / `skip: run in progress` | conclusion `success` / status `in_progress` | no POST; `#266: skip (run not failed)`; no artifact listing in `gh.log` |
| `skip: fork PR` / `skip: deleted fork` | head repo `someone/zwave-js-ui` / `null` | no POST; `#266: skip (fork)`; no runs listing in `gh.log` |
| `cap: attempt 10 → no POST, warning` | attempt 10, final states | no POST; `#266: cap (attempt 10)`; output has `::warning::#266: run 111 reached attempt 10` |
| `cap: no warning while still waiting` (review nit) | attempt 10, `amd64 queued` | no POST; `#266: skip (waiting: amd64=queued)`; no `::warning::` line |
| `two PRs: one rerun, one skip` | #266 final, #270 queued | exactly one POST, for #266's run |
| `runs query asks for head_sha and pull_request` | any | `gh.log` GET line contains `head_sha=<sha>` and `event=pull_request` |
| `gh failure for one PR → warning, others still handled, exit 0` | #266's runs route missing, #270 final | one POST (#270); exit `0`; output has `::warning::#266` |

- [ ] **Step 2: Run the tests and see them fail**

Run: `bash .github/scripts/lp-collect.test.sh`
Expected: every case `FAIL`. Each one asserts a decision line, or a POST, that only the script prints (review finding 7).

- [ ] **Step 3: Implement `.github/scripts/lp-collect.sh`** per Interfaces (`set -uo pipefail`, temp dir under `${RUNNER_TEMP:-$(mktemp -d)}`, removed on exit).

- [ ] **Step 4: Run the tests and see them pass; shellcheck**

Run: `bash .github/scripts/lp-collect.test.sh && shellcheck .github/scripts/lp-collect.sh .github/scripts/lp-collect.test.sh`
Expected: `All lp-collect tests passed.`, and shellcheck prints nothing.

- [ ] **Step 5: Mutation checks (spec §8)**

| Mutation | Command | Must turn red |
|---|---|---|
| Drop the head-SHA check | `sed -i '/# D12 head sha/d' .github/scripts/lp-collect.sh` | `skip: run head ≠ PR head` |
| Drop the attempt stamp | `sed -i '/# D10 attempt stamp/d' .github/scripts/lp-build.sh` | `skip: record from an older attempt` |
| Treat `queued` as final | add `queued` to the final-state test | `skip while one arch is still queued` |
| Drop the fork check | delete step 1's test | `skip: fork PR` |

Run `bash -n` on the mutated file after each `sed` (it must pass). Restore with `git checkout -- .github/scripts/`.

- [ ] **Step 6: Commit**

```bash
git add --chmod=+x .github/scripts/lp-collect.sh
git add .github/scripts/lp-collect.test.sh
git commit -m "ci(w12): lp-collect.sh — re-run a handed-over build once Launchpad has finished (D9, D12, D13)"
```

---

### Task 7: Wire it in: `pr-build-snap.yml`, `lp-collect.yml`, workflow guards, docs

**Files:**
- Modify: `.github/workflows/pr-build-snap.yml` (jobs `build-publish`, `report`, `gate`), `.github/scripts/workflows.test.sh`, `CLAUDE.md` (section "CI / contribution rules")
- Create: `.github/workflows/lp-collect.yml`

**Interfaces:**
- Consumes: `remote-build.sh` outputs `snaps`, `queued`, `lp_build` and env (Task 4); `lp-build.sh queued-archs` (Task 3); `pr-comment.sh` 4th arg (Task 5); `lp-collect.sh` (Task 6).
- Produces: `report.outputs.queued` (arch CSV, names only), read by `gate`.

- [ ] **Step 1: Write the failing workflow guards** (append to `workflows.test.sh`, before the summary)

```bash
# 3. W-12: the collector holds GITHUB_TOKEN (actions: write) and nothing else (spec D9).
LC="$WF/lp-collect.yml"; PB="$WF/pr-build-snap.yml"
check "lp-collect.yml exists" "true" "$([ -f "$LC" ] && echo true || echo false)"
check "lp-collect: no secrets." "0" "$({ grep -c 'secrets\.' "$LC" 2>/dev/null || true; })"
check "lp-collect: permissions exactly D9" '{"actions":"write","contents":"read","pull-requests":"read"}' \
  "$(yq -o=json -I=0 '.permissions | to_entries | sort_by(.key) | from_entries' "$LC")"
check "lp-collect: no job-level permissions" "0" "$(yq '[.jobs[] | select(has("permissions"))] | length' "$LC")"
check "lp-collect: cron every 15 min" "*/15 * * * *" "$(yq '.on.schedule[0].cron' "$LC")"
check "lp-collect: triggers = schedule + workflow_dispatch" "schedule,workflow_dispatch" "$(yq '.on | keys | sort | join(",")' "$LC")"
check "lp-collect: concurrency lp-collect, no cancel" "lp-collect false" "$(yq '.concurrency.group + " " + (.concurrency."cancel-in-progress" | tostring)' "$LC")"
check "lp-collect: checkout never takes a ref, keeps no token" "0 false" \
  "$(yq '([.jobs[].steps[] | select(.uses == "actions/checkout*") | select(.with.ref)] | length) + " " + ([.jobs[].steps[] | select(.uses == "actions/checkout*") | .with."persist-credentials"][0] | tostring)' "$LC")"
check "lp-collect: job times out after 10 min (review finding 10)" "10" "$(yq '.jobs.collect."timeout-minutes"' "$LC")"
check "lp-collect: no \${{ }} inside run:" "0" "$(yq '.jobs[].steps[].run // ""' "$LC" | { grep -cF '${{' || true; })"
# 4. W-12 wiring in pr-build-snap.yml.
check "build-publish waits 90 min before handing over (Q2)" "90" "$(yq '.jobs.build-publish.env.LAUNCHPAD_WAIT_MINUTES' "$PB")"
check "build-publish downloads its state record, only on re-run attempts" "1 \${{ github.run_attempt != '1' }}" \
  "$(yq '[.jobs.build-publish.steps[] | select(.uses == "actions/download-artifact*") | select(.with.name == "lp-queued-${{ matrix.arch }}")] | (length | tostring) + " " + .[0].if' "$PB")"
# Step order: record download < Remote-build < record upload (review finding 9).
dl_i="$(yq '.jobs.build-publish.steps | to_entries | .[] | select(.value.uses == "actions/download-artifact*" and .value.with.name == "lp-queued-${{ matrix.arch }}") | .key' "$PB")"
rb_i="$(yq '.jobs.build-publish.steps | to_entries | .[] | select(.value.id == "build") | .key' "$PB")"
up_i="$(yq '.jobs.build-publish.steps | to_entries | .[] | select(.value.uses == "actions/upload-artifact*" and .value.with.name == "lp-queued-${{ matrix.arch }}") | .key' "$PB")"
order=false
if [ -n "$dl_i" ] && [ -n "$rb_i" ] && [ -n "$up_i" ] && [ "$dl_i" -lt "$rb_i" ] && [ "$rb_i" -lt "$up_i" ]; then order=true; fi
check "record download < Remote-build < record upload" "true" "$order"
# spec §8 timeout guard under P2: --launchpad-timeout is passed only for one arch (review finding 9).
check "Remote-build runs remote-build.sh with exactly one arch" \
  '.github/scripts/remote-build.sh "$ARCH" | ${{ matrix.arch }}' \
  "$(yq '.jobs.build-publish.steps[] | select(.id == "build") | (.run | sub("\n$"; "")) + " | " + .env.ARCH' "$PB")"
check "build-publish uploads the record: overwrite, 14 days" "true 14" \
  "$(yq '.jobs.build-publish.steps[] | select(.with.name == "lp-queued-${{ matrix.arch }}" and .uses == "actions/upload-artifact*") | (.with.overwrite | tostring) + " " + (.with."retention-days" | tostring)' "$PB")"
check "report exposes queued" "true" "$(yq '.jobs.report.outputs | has("queued")' "$PB")"
check "gate job id unchanged, no display name (required context)" "true false" \
  "$(yq '(.jobs | has("gate") | tostring) + " " + (.jobs.gate | has("name") | tostring)' "$PB")"
check "gate names a queue, not a failure (Q1)" "true" \
  "$(yq '[.jobs.gate.steps[].run // "" | select(test("Queued on Launchpad: .* — not a build failure. This check re-runs by itself when Launchpad finishes; auto-merge stays armed."))] | length == 1' "$PB")"
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `bash .github/scripts/workflows.test.sh`
Expected: checks 1–2 `ok`. Two W-12 guards are already `ok`, because they hold on today's files and must stay true: `lp-collect: no ${{ }} inside run:` (with no file, `grep -c` counts 0) and `gate job id unchanged, no display name`. Every other W-12 check `FAIL` (review finding 7).

- [ ] **Step 3: Create `.github/workflows/lp-collect.yml`**

```yaml
name: Launchpad collector

# W-12 (spec D9, D13): a PR build leg that waited LAUNCHPAD_WAIT_MINUTES hands
# its Launchpad build over and ends red "queued on Launchpad". Every 15 minutes
# this asks Launchpad (anonymously) whether those builds have finished and, if
# so, re-runs the PR run's failed jobs: the re-run legs collect and publish.
# It holds only GITHUB_TOKEN and never checks out PR code (schedule = main).
on:
  schedule:
    - cron: '*/15 * * * *'
  workflow_dispatch:

permissions:
  actions: write
  contents: read
  pull-requests: read

concurrency:
  group: lp-collect
  cancel-in-progress: false

jobs:
  collect:
    runs-on: ubuntu-latest
    timeout-minutes: 10      # gh api has no timeout; a hung tick must not hold the next ones (no cancel-in-progress)
    steps:
      - uses: actions/checkout@v7
        with:
          persist-credentials: false
      - name: Re-run handed-over builds that Launchpad has finished
        env:
          GH_TOKEN: ${{ github.token }}
          REPO: ${{ github.repository }}
        run: .github/scripts/lp-collect.sh
```

- [ ] **Step 4: Wire `pr-build-snap.yml`**

`build-publish`:
- Job `env:` gains `LAUNCHPAD_WAIT_MINUTES: '90'   # W-12 D5/Q2: hand over to the collector after 90 min`.
- Before `Remote-build`, a download step: `name: Launchpad state record from an earlier attempt (W-12)`, `if: ${{ github.run_attempt != '1' }}` (attempt 1 never has a record, and downloading by name would put an error annotation on every normal build; review finding 4), `uses: actions/download-artifact@v8`, `continue-on-error: true` (a re-run of a leg that never handed over has none), `with: {name: lp-queued-${{ matrix.arch }}, path: ${{ runner.temp }}/lp-state-in}`.
- The `Remote-build` step gains `env:` `ARCH: ${{ matrix.arch }}`, `SNAP_VERSION: ${{ needs.meta.outputs.version }}`, `HEAD_SHA: ${{ github.event.pull_request.head.sha || github.sha }}`, `STATE_IN: ${{ runner.temp }}/lp-state-in/lp-queued-${{ matrix.arch }}.json`, `STATE_OUT: ${{ runner.temp }}/lp-state-out/lp-queued-${{ matrix.arch }}.json`, and its `run:` becomes `.github/scripts/remote-build.sh "$ARCH"` (P10).
- After `Remote-build`, an upload step: `name: Record the queued Launchpad build (W-12)`, `if: ${{ steps.build.outputs.queued == '1' }}`, `uses: actions/upload-artifact@v7`, `with: {name: lp-queued-${{ matrix.arch }}, path: ${{ runner.temp }}/lp-state-out/lp-queued-${{ matrix.arch }}.json, retention-days: 14, if-no-files-found: error, overwrite: true}`.
- `Require this arch to have published` gets `env:` `ARCH`, `PUBLISH: ${{ steps.publish.outcome }}`, `SNAPS: ${{ steps.build.outputs.snaps }}`, `QUEUED: ${{ steps.build.outputs.queued }}`, `LP_BUILD: ${{ steps.build.outputs.lp_build }}`. The rewritten `run:` prints the Global Constraints leg message when `QUEUED=1`, today's message otherwise, and `exit 1` in both cases (D7).

`report`:
- Add `outputs: {queued: ${{ steps.r.outputs.queued }}}`.
- A download step after `Download build logs`: `pattern: lp-queued-*`, `path: lpstate`, `merge-multiple: true`, `continue-on-error: true`.
- `Render comment + completeness` gains `env:` `HEAD_SHA: ${{ github.event.pull_request.head.sha }}` and `RUN_ATTEMPT: ${{ github.run_attempt }}`. It computes `QUEUED_LINKS="$(.github/scripts/lp-build.sh queued-archs lpstate "$HEAD_SHA" "$RUN_ATTEMPT" "$PUBLISHED")"`, passes it as `pr-comment.sh`'s 4th arg, folds the build log only when `[ -z "$PUBLISHED" ] && [ -z "$QUEUED_LINKS" ]` (P6), and writes `queued=$(printf '%s' "$QUEUED_LINKS" | tr ',' '\n' | cut -d= -f1 | paste -sd, -)` to `GITHUB_OUTPUT`.
- `Fail if any wanted arch is unpublished`: with `QUEUED` (from `steps.r.outputs.queued`, via `env:`) non-empty, the error reads `Incomplete publish: queued on Launchpad=[$QUEUED] (not a build failure), missing=[…]`.

`gate`: the step gains `env: {QUEUED: ${{ needs.report.outputs.queued }}}`. Before today's final error, add: if `QUEUED` is non-empty, print `::error::Queued on Launchpad: ${QUEUED//,/, } — not a build failure. This check re-runs by itself when Launchpad finishes; auto-merge stays armed.` and `exit 1`. The pass/fail logic is otherwise unchanged (D8).

- [ ] **Step 5: Run every helper test and shellcheck exactly as `helper-tests` does, plus actionlint if present**

Run: `shellcheck .github/scripts/*.sh && for t in .github/scripts/*.test.sh; do echo "== $t"; bash "$t" || exit 1; done`
Expected: no shellcheck output; every suite ends with `All … passed.`. Also run `yq '.' .github/workflows/*.yml >/dev/null` (every workflow parses), and `actionlint .github/workflows/pr-build-snap.yml .github/workflows/lp-collect.yml` if `actionlint` is installed (if not, say so in the report).

- [ ] **Step 6: Mutation checks**

| Mutation | Must turn red |
|---|---|
| Add `env: {X: ${{ secrets.SNAPCRAFT_STORE_CREDENTIALS }}}` to `lp-collect.yml`'s step | `lp-collect: no secrets.` |
| Add `pull-requests: write` to `lp-collect.yml` | `lp-collect: permissions exactly D9` |
| Remove `overwrite: true` from the record upload | `build-publish uploads the record: overwrite, 14 days` |
| Change `LAUNCHPAD_WAIT_MINUTES` to `'2'` | `build-publish waits 90 min …` |
| Drop the record download's `if:` | `build-publish downloads its state record, only on re-run attempts` |
| Move the record download below `Remote-build` | `record download < Remote-build < record upload` |
| Change the build step's `run:` to `remote-build.sh "$ARCHS_CSV"` | `Remote-build runs remote-build.sh with exactly one arch` |
| Remove `timeout-minutes: 10` from `lp-collect.yml` | `lp-collect: job times out after 10 min` |

After each edit, `yq '.' <file> >/dev/null` must pass (the YAML still parses), so the mutant is a real one.

Restore with `git checkout -- .github/workflows/`.

- [ ] **Step 7: Docs**: `CLAUDE.md`, "CI / contribution rules". After the `pr-build-snap.yml` bullet, add this bullet:

> - **Long Launchpad queues delay a build, they don't fail it (W-12).** Each `build-publish` leg waits `LAUNCHPAD_WAIT_MINUTES` (90) and then hands its Launchpad build over (`--launchpad-timeout`; the build keeps going on Launchpad). It records the recipe in the artifact `lp-queued-<arch>` and ends red "queued on Launchpad — not a build failure"; `gate` says the same and auto-merge stays armed. A re-run of that leg **collects** the recorded build through the anonymous Launchpad API (`.github/scripts/lp-build.sh`) instead of submitting a new one. `.github/workflows/lp-collect.yml` (every 15 min, `GITHUB_TOKEN` with `actions: write` only, no secrets) runs "Re-run failed jobs" once Launchpad has finished every recorded arch; it stops at attempt 10. Pressing "Re-run failed jobs" by hand does the same. Leftover Launchpad recipes are not deleted (follow-up).

- [ ] **Step 7b: Verify the doc bullet against the code** — `grep -n 'lp-queued-\|LAUNCHPAD_WAIT_MINUTES\|attempt 10\|\*/15' CLAUDE.md .github/workflows/*.yml .github/scripts/lp-collect.sh` shows the same names and values in each place.

- [ ] **Step 8: Commit**

```bash
git add .github/workflows/pr-build-snap.yml .github/workflows/lp-collect.yml .github/scripts/workflows.test.sh CLAUDE.md
git commit -m "ci(w12): hand over long Launchpad builds, record them, collect on re-run; 15-min collector"
```

---

### Task 8: Whole-branch verification (S1), review, PR

**Files:** none new.

- [ ] **Step 1: S1 evidence: the full helper suite + shellcheck, as `helper-tests` runs them**

Run: `shellcheck .github/scripts/*.sh; for t in .github/scripts/*.test.sh; do echo "== $t"; bash "$t" || exit 1; done`
Expected: no shellcheck output, and every suite's last line `All … passed.` Save the output for the S1 mark.

- [ ] **Step 2: S1 evidence: the three spec §8 mutations, run fresh on the branch head**

```bash
for m in "lp-build.sh:s/'Needs building'|//:lp-build.test.sh:D6: Needs building → queued" \
         "lp-build.sh:/# D10 attempt stamp/d:lp-collect.test.sh:skip: record from an older attempt" \
         "lp-collect.sh:/# D12 head sha/d:lp-collect.test.sh:skip: run head ≠ PR head"; do
  IFS=: read -r file expr test name <<<"$m"
  sed -i "$expr" ".github/scripts/$file"
  bash -n ".github/scripts/$file" || echo "MUTANT INVALID (syntax): $name"
  bash ".github/scripts/$test" | grep -F "FAIL - $name" || echo "MUTANT SURVIVED: $name"
  git checkout -- ".github/scripts/$file"
done
git status --short   # must be empty
```

Expected: three `FAIL - …` lines, no `MUTANT SURVIVED` or `MUTANT INVALID`, a clean tree.

- [ ] **Step 3: Whole-branch review** — a fresh reviewer reads `git diff origin/main...HEAD` against the spec and this plan. It checks every anti-goal (spec §3) and every Review Focus line. Then one fix wave and a scoped re-review (the user's default sequence).

- [ ] **Step 4: Merge `main` in, push, open the PR (do not merge)**

```bash
git fetch origin && git merge origin/main     # resolve by adapting W-12's code to main's shape
git push -u origin ci/w12-launchpad-handover
gh pr create --base main --title "ci: Launchpad builds outlive one GitHub job — hand over, collect on re-run (W-12)" --body-file <(printf '%s\n' "Spec: docs/superpowers/specs/2026-12-10-launchpad-build-outlives-job-design.md" "Plan: docs/superpowers/plans/2026-12-10-launchpad-build-outlives-job.md" "" "Not a build PR (only .github/ and docs change), so gate passes without a build. lp-collect.yml starts running on its schedule once merged.")
```

The PR runs `helper-tests` (`test`) and `lint-test`. Paste both runs' ids and conclusions into the report. This PR is not a build PR, so `gate` is green trivially. **Joachim merges** (auto-merge.yml arms it for a collaborator PR; say so on the item, so the merge is his call).

- [ ] **Step 5: Record follow-ups on W-12** (`followUp`): (1) leftover Launchpad recipes and repositories, including run 48448270017's three (D14, Q3 → later); (2) superseded pushes leave their Launchpad builds running; (3) `snap install snapcraft --classic` is unpinned, and W-12 relies on its `Trying to … snap recipe` log line and the exit-75 timeout.

---

## Acceptance (after Joachim merges; the collector runs only from `main`)

**The throwaway build PR (controller note 4).** Branch `test/w12-handover` from `origin/main` after the merge. Commit 1 adds one line to `snap/snapcraft.yaml`, directly under `version:`: `# W-12 acceptance throwaway — never merge`. That makes it a build PR. Open it **as a draft** with the title `[DO NOT MERGE] W-12 acceptance: Launchpad hand-over`. As a draft, `auto-merge.yml` skips it (`!draft`), so it can never merge itself. Its builds publish only to `v<MM>/edge/pr-<N>`, with `<MM>` taken from `main`'s `snap/snapcraft.yaml` version.

- **S2** (normal path). Watch commit 1's run. If Launchpad is quiet, every leg publishes within 90 minutes in **one** attempt and `gate` is green. Evidence: `gh run view <id> --json attempt,jobs --jq '{attempt, legs: [.jobs[] | select(.name|startswith("build-publish")) | {name, conclusion, startedAt, completedAt}]}'`. If Launchpad is queued at that time, the first build PR that finishes within *T* gives the same evidence. The Renovate PRs #266/#270 rebase onto `main` after the merge and qualify.
- **S3** (forced hand-over). After S2's run has finished (`cancel-in-progress` would cancel it otherwise), commit 2 changes **only on this branch** `build-publish`'s `LAUNCHPAD_WAIT_MINUTES: '90'` to `'2'`. Push. Evidence:
  - each leg's red message `<arch>: queued on Launchpad (…)`;
  - the sticky comment shows ⏳ lines with links (`gh pr view <N> --json comments --jq '.comments[] | select(.body | contains("pr-build-snap")) | .body'`);
  - the `gate` log has the Q1 message;
  - for each recorded recipe, the anonymous `curl -4 -fsS "$API/<recipe>/builds" | jq '.total_size, [.entries[].buildstate]'` shows `1` and a state that is not `Cancelled build`.

  If a leg ends with no recipe in its log (the Launchpad push itself outlasted 2 minutes), record a `followUp` and tell the controller on the item before retrying with `'5'`.
- **S4** (the collector, not a human). This is also the real test of A2 on a `pull_request` run, which the spike could not cover (it re-ran a `push` run). If the POST is refused, or attempt N+1 never starts, apply Task 1 Step 9's A2 = no fallback and ask Joachim there. After Launchpad finishes, the next `lp-collect` tick logs `#<N>: rerun (…)`. Evidence:
  - `gh run list -w lp-collect.yml -L 5`, plus that tick's log;
  - `gh api repos/giaever-online-iot/zwave-js-ui/actions/runs/<id> --jq '{run_attempt, triggering_actor: .triggering_actor.login}'` showing attempt ≥ 2 by `github-actions[bot]`;
  - the re-run legs' `collect` lines and no `snapcraft remote-build` call;
  - each recipe's `total_size` still `1`;
  - `report` + `gate` green;
  - the store channel holds all archs (`snapcraft status zwave-js-ui --track v<MM>` if the laptop's snapcraft is logged in; otherwise the green comment's ✅ line).
- **S5** (auto-merge through red → green). Watch it on a real PR, not the throwaway one: the first Renovate build PR with auto-merge armed that hands over after the merge (#266/#270 if Launchpad is still queued when they rebase). Evidence: `gh pr view <N> --json autoMergeRequest,mergedAt,mergedBy` across the red and green attempts, plus the `release-on-merge` run's promote lines. If no PR has handed over within 7 days of the merge, report S5 as not yet observed, and the controller decides.
- **S6.** The unit test `resume: record + failed → fresh submit` (Task 4) is the evidence. Add a live run only if Launchpad offers a failure by itself.
- **S7 (Joachim).** Once S3 is visible, ask him on the item to read the throwaway PR's sticky comment and red `gate` on his phone.
- **Cleanup of the throwaway PR** after S4 and S7:
  - `gh pr close <N> --delete-branch --comment "W-12 acceptance done; never merged."`;
  - close the store branch with `snapcraft close zwave-js-ui v<MM>/edge/pr-<N>` if `snapcraft whoami` succeeds on the laptop; otherwise it expires by itself (store branches last 30 days). Say which in the report;
  - its Launchpad recipes stay (D14 follow-up).

## Execution

Subagent-driven (Joachim's default): one fresh implementer per task and a reviewer between tasks. Task 1's answers gate everything after it. Tasks 2→3→4 and 2→3→6 depend on each other's interfaces, and Task 5 can run beside Task 4.
