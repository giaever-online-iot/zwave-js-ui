# W-12: Launchpad builds outlive one GitHub job (submit, then collect)

- **Wish:** W-12 · **Classification:** bounded (one CI pipeline: `pr-build-snap.yml`, its scripts, one new scheduled workflow; no snap, hook or app change)
- **Status:** draft for review · 2026-12-10
- **Scope of this document:** design only. No workflow, setting or secret is changed by it, and no build was started to write it.

## 1. Why

On 2026-12-10 Launchpad's shared build farm had a 7–16 h queue. Every build PR
(#266 ZUI 11.27.3, run 48448270017; #270 Node, run 48448257267; the duplicity bump,
run 48448247212) sat at `Pending: <arch>` inside `build-publish` until GitHub's hard
6-hour job limit cancelled it at 07:27Z. `report` and `gate` then went red, and the
only way out was a manual re-run, which submits a **fresh** Launchpad build and goes
to the back of the same queue.

A long Launchpad queue should **delay** a release, not fail it.

## 2. What the evidence shows

All of this was checked in this session; commands and outputs are in the W-12 report.

**E1 · A cancelled GitHub job does not cancel the Launchpad build.** Run 48448270017's
three legs started recipes `snapcraft-zwave-js-ui-8a4e5d05…` (amd64), `…68940525…`
(arm64) and `…a33340fe…` (armhf). The snapcraft logs end at `Pending: <arch>` with no
`Cancel builds?`/`Cleaning up` line. Read anonymously from the Launchpad API at
~15:00Z, 7.5 h after the cancel, the git repositories and recipes **still exist**
(HTTP 200), arm64 and armhf show `Successfully built` (dispatched 10:21Z, three hours
after GitHub gave up), and amd64 is still `Needs building`.

**E2 · Why they survived, and why we must not rely on it.** In snapcraft 9.3.0
(`craft_application/commands/remote.py`, `RemoteBuild._run`):
- a `KeyboardInterrupt` (SIGINT) runs `emit.confirm("Cancel builds?", default=True)`;
  with no TTY, `craft_cli` returns the default, so snapcraft **cancels the builds and
  deletes the recipe and repository**. In our run the signal evidently never reached
  snapcraft (it runs as a child of the step's bash), but that is accidental.
- a `TimeoutError` from `--launchpad-timeout=<s>` prints `Timed out waiting for build`,
  **returns 75 and skips `cleanup()`**: the recipe, repository and builds stay on
  Launchpad and keep building. This is the deliberate, documented handover
  (the command's own help: "The timeout is local, so the build on launchpad will
  continue even if the local instance of snapcraft is interrupted or times out").
- a normal finish fetches the artifacts, then `cleanup()` deletes recipe and repository.

**E3 · `--recover` cannot be used by a later job.** `--recover` takes no build id
(dropped for core24, per the snapcraft docs); it recomputes the id as
`snapcraft-<project>-md5(all files under the project dir)`, and that includes `.git`.
The three legs of one commit got three **different** ids, because each runner's
`.git` (index, packs) differs. A later job's fresh checkout would compute yet another
id and find nothing — the same failure as the `Could not find repository` cases in
memory notes *snap-remote-build-recover-gap* and *snap-remote-build-resume-flake*.

**E4 · Collecting needs no credentials.** The remote-build project
(`~giaever-online/giaever-online-craft-remote-build`) is public
(`--launchpad-accept-public-upload`). Anonymous `GET` on
`…/+snap/<recipe>/builds` gives each build's `arch_tag`, `buildstate` and
`self_link`; `GET <build>?ws.op=getFileUrls` gives the `.snap` URL; that URL
redirects to `launchpadlibrarian.net` and serves the file anonymously
(arm64: 114,077,696 bytes, HTTP 200).

**E5 · The recipe name is in snapcraft's own log**, early (before monitoring starts):
`Trying to get snap recipe 'snapcraft-zwave-js-ui-<32 hex>'`. The logs checked hold no
credentialed URL.

**E6 · A red `gate` does not disarm auto-merge.** #266 and #270 still have
`autoMergeRequest` set 7.5 h after `gate` went `FAILURE`. Branch protection requires
`gate` from app 15368 (GitHub Actions), `strict: true`. GitHub counts `success`,
`skipped` and `neutral` as passing, so a "neutral while queued" gate would let a PR
merge unbuilt; and a commit status named `gate` would not satisfy the app-pinned check.

**E7 · Normal build times.** Green `build-publish` legs in the last 12 runs took 19–70
min; queue-hit runs took 98–282 min.

**E8 · Earlier attempts' artifacts are visible to a re-run.** The workflow already
needs `overwrite: true` on `buildlog-*` because "Re-run failed jobs re-runs this leg;
replace the prior attempt's log": a re-run sees the run's earlier artifacts by name.
(The plan's first task confirms download, not just name clash.)

## 3. Goals, non-goals, anti-goals

**Goals**
- G1. A Launchpad build that takes longer than one GitHub job still finishes, is
  collected and is published to `v<MM>/edge/pr-<N>` without a second Launchpad build.
- G2. While queued, the PR says so honestly: per arch, "queued on Launchpad" with a
  link, not "build failed".
- G3. Merge waits rather than fails: auto-merge (Renovate's platform auto-merge and
  `auto-merge.yml`'s) stays armed and fires when the collected build goes green.
- G4. The normal path (build done within the wait) behaves exactly as today: one run,
  one attempt.

**Non-goals**
- Cancelling or deleting Launchpad builds/recipes left behind (superseded pushes,
  collected-by-API recipes). That needs Launchpad credentials in a new place; follow-up.
- Shortening Launchpad's queue, or building anywhere other than Launchpad.
- Rescuing builds started before this change (e.g. #266's finished arm64/armhf): they
  have no state record; those PRs are re-run by hand once as today.
- Changing branch protection (`strict: true` stays: if `main` moves while a PR is
  queued, its rebase starts a new build; that cost is accepted).

**Anti-goals** (would make this a failure even if it "works")
- A PR merging with an arch unpublished, or `gate` passing while anything is queued.
- A Launchpad or store credential in a job that does not hold it today.
- A merge or promotion that `release-on-merge` would not have done before.

## 4. Constraints (from the brief)

`gate` stays the release gate (required check, app-pinned); the PR channel
`v<MM>/edge/pr-<N>` and `release-on-merge.yml` stay as they are; partial-arch rules stay
(each arch's leg independent, `report` decides completeness); credentials stay in the
jobs that hold them today (`SNAPCRAFT_STORE_CREDENTIALS` + `LAUNCHPAD_CREDENTIALS` in
`build-publish`; store + gateway in `ensure-track`; store in `release-on-merge`).

## 5. Approaches considered

| | How | Cost | Credentials | `gate`/automerge while queued |
|---|---|---|---|---|
| **A. Hand over + resume on re-run + scheduled collector (recommended)** | Leg waits up to *T*, then hands over (`--launchpad-timeout`), records the recipe. A re-run of the leg **collects** that build instead of submitting a new one. A small cron workflow re-runs the failed jobs when Launchpad has finished. | ~15 s job every 15 min (free on a public repo); legs hold runners ≤ *T* instead of 6 h. | Collector: `GITHUB_TOKEN` (`actions: write`) only, reads Launchpad anonymously. Leg: unchanged. | Red with "queued, not failed"; auto-merge stays armed (E6); goes green by itself. |
| B. Hand over + resume on re-run, no collector | As A, minus the cron. Someone presses "Re-run failed jobs" after Launchpad finishes. | Nothing extra. | Unchanged. | Red until a human re-runs; a too-early re-run just waits *T* again. |
| C. Self-hosted runner (no 6 h limit) | Run `build-publish` on our own machine; snapcraft waits as long as needed. | A machine to keep up; jobs block the runner for the whole queue. | Store + Launchpad secrets on that machine; self-hosted runners on a public repo run PR-supplied code. | Pending (job still running), then green; but a runner restart loses the wait (E2: SIGINT may then cancel and delete the build). |
| D. Launchpad uploads to the store itself (`store_upload`) | Recipe publishes on success, no collector. | — | Each recipe needs an interactive store authorisation; recipes here are ephemeral. Not workable. | — |

Pick: **A**. It is B plus automation, so B is its fallback for free (a human re-run
does the right thing too). C trades a cloud limit for a machine and a wider secret
exposure; D cannot be automated.

## 6. Design

### 6.1 States of one arch's leg

```
            ┌──────── no state record, or record's build Failed/Cancelled/Superseded ───────┐
            ▼                                                                                │
  SUBMIT: snapcraft remote-build --build-for=<arch> --launchpad-timeout=T                     │
     ├─ exit 0, valid snap ─────────────────────────────► PUBLISH (as today) ─► green leg     │
     └─ otherwise: recipe name from log, ask Launchpad (anonymous):                           │
          build Needs building / Dispatching / Currently building / Gathering / Uploading      │
             └─► QUEUED: write state record (attempt N), leg red "queued on Launchpad"         │
          anything else / no recipe ─► FAILED: leg red as today ───────────────────────────────┘
  (re-run) state record present:
          Successfully built ─► COLLECT (getFileUrls, download, validate) ─► PUBLISH ─► green
          still queued/building ─► WAIT up to T (poll 60 s), then COLLECT or stay QUEUED
```

### 6.2 Pieces

1. **`.github/scripts/lp-build.sh`** (new): every anonymous Launchpad read, nothing else.
   - `recipe-from-log <file>` → the `snapcraft-zwave-js-ui-<32 hex>` name (E5).
   - `state <recipe> <arch>` → one of `queued | built | failed | none` for the newest
     build of that arch (mapping in D6).
   - `collect <recipe> <arch> <dir>` → download the `.snap` (curl with retry), validate
     with `unsquashfs -l`, check `meta/snap.yaml`'s `version` equals `snapcraft.yaml`'s
     and its `architectures` holds `<arch>`; on any mismatch, delete and fail.
   - Every recipe/URL it touches must match
     `^https://api\.launchpad\.net/devel/~giaever-online/giaever-online-craft-remote-build/\+snap/snapcraft-zwave-js-ui-[0-9a-f]{32}(/\+build/[0-9]+)?$`
     and every file URL `^https://launchpad\.net/~giaever-online/…/\+files/zwave-js-ui_[^/]+_<arch>\.snap$`.
2. **`remote-build.sh`** gains the state machine of 6.1 around the existing fresh-build
   retry. The existing truncation retry stays for exit-0-but-corrupt fetches only; a
   queued build is **never** resubmitted. New output `queued=<0|1>`; `snaps=` as today.
   Environment: `LAUNCHPAD_WAIT_MINUTES` (default *T*), `STATE_IN`/`STATE_OUT` paths.
3. **State record** `lp-queued-<arch>` artifact (JSON: `recipe`, `arch`, `head_sha`,
   `run_attempt`, `version`), uploaded with `overwrite: true`, retention 14 days.
   `build-publish` downloads its own arch's record first (`continue-on-error`).
4. **`report`** downloads `lp-queued-*`, counts an arch as queued only if its record's
   `run_attempt` equals the current `github.run_attempt` and the arch is not
   published. `pr-comment.sh` gets a 4th argument (queued archs with build links) and
   renders them as "⏳ queued on Launchpad" lines. Output `queued=<csv>`.
5. **`gate`**: unchanged pass/fail logic. When `report` failed **and** `queued` is
   non-empty, its error reads: "Queued on Launchpad: amd64 — not a build failure. This
   check re-runs by itself when Launchpad finishes; auto-merge stays armed."
6. **`.github/workflows/lp-collect.yml`** (new): `schedule: '*/15 * * * *'` +
   `workflow_dispatch`; `permissions: {actions: write, contents: read, pull-requests: read}`;
   no secrets; `concurrency: lp-collect` (no overlap); never checks out PR code.
   Logic in **`.github/scripts/lp-collect.sh`**: for each open PR into `main`, take the
   newest `pr-build-snap` run for the PR's **current** head SHA; skip unless it
   concluded `failure`; read its `lp-queued-*` records of the latest attempt
   (validated as in 6.2.1); if there are none, skip; if every recorded arch is
   `built` or `failed`, `POST …/runs/<id>/rerun-failed-jobs`; otherwise skip until the
   next tick. Stop re-running a run at attempt 10 and leave an annotation.

### 6.3 What happens on the day of E1 under this design

01:27Z legs submit; 02:57Z (*T* = 90 min) each leg hands over, red "queued";
comment shows three ⏳ lines; `gate` red "queued, not failed"; auto-merge armed.
10:22Z arm64+armhf `Successfully built`; amd64 still queued → collector waits.
amd64 builds at, say, 16:00Z; the next tick (≤ 16:15Z) re-runs the three failed legs;
each finds its record, collects, publishes; `report` and `gate` go green; auto-merge
merges; `release-on-merge` promotes as today. No second Launchpad build anywhere.

## 7. Decisions record

- **D1. Approach A** (hand over, resume on re-run, scheduled collector). *Why:* the only
  option that heals by itself while keeping every secret where it is; B comes free as
  its manual fallback; C widens secret exposure to a machine running PR code; D cannot
  be automated (§5).
- **D2. Hand over with `--launchpad-timeout`, never by letting GitHub cancel.**
  *Why:* timeout exits 75 and skips cleanup by design (E2); a cancel's SIGINT, if it
  reaches snapcraft, cancels **and deletes** the builds (non-TTY default `True`). The
  survival seen in E1 is accidental.
- **D3. Queued is decided by Launchpad's build state, not by snapcraft's exit code.**
  *Why:* a timeout during `requestBuilds` (before monitoring) raises outside
  snapcraft's `try` and exits non-75 while the build exists; asking Launchpad covers
  both paths, and "no recipe in the log" degrades to today's behaviour (red, fresh
  build on re-run).
- **D4. Collect through the anonymous Launchpad API, not `--recover`.** *Why:* the
  build id is a hash of the whole checkout including `.git`, so no later job can
  reproduce it (E3); the API needs no credential at all (E4).
- **D5. *T* = 90 minutes, from `LAUNCHPAD_WAIT_MINUTES`.** *Why:* every normal leg
  observed took ≤ 70 min (E7), so G4 holds; queue-hit legs (≥ 98 min) hand over long
  before 6 h. (Open question Q2.)
- **D6. Launchpad `buildstate` mapping.** `Needs building`, `Dispatching build`,
  `Currently building`, `Gathering build output`, `Uploading build` → `queued`;
  `Successfully built` → `built`; `Failed to build`, `Chroot problem`,
  `Build for superseded Source`, `Failed to upload`, `Cancelling build`,
  `Cancelled build` → `failed`; anything unknown → `failed` (safe: re-run resubmits).
  *Why:* unknown must never read as success or keep the collector waiting forever.
- **D7. A queued leg ends red.** *Why:* "Re-run failed jobs" re-runs only red legs
  and their dependants (`report`, `gate`); a green-but-queued leg would never be
  re-run and could not be distinguished by the required check. The error text says
  "queued, not failed" (G2).
- **D8. `gate` stays red while queued; no neutral/pending trick.** *Why:* `neutral` and
  `skipped` count as passing (E6), so they would let an unbuilt PR merge (anti-goal);
  a commit status cannot satisfy the app-pinned required check; a job cannot stay
  pending past 6 h. A red gate keeps auto-merge armed (E6, #266/#270), so merge waits.
- **D9. The collector re-runs; it does not publish.** It holds only `GITHUB_TOKEN`
  (`actions: write`) and reads Launchpad anonymously. *Why:* keeps the store
  credential in `build-publish` (constraint) and keeps one publish path, so the PR
  channel and `release-on-merge` see exactly what they see today.
- **D10. State is a per-arch artifact stamped with `run_attempt` and `head_sha`.**
  *Why:* artifacts survive into re-run attempts (E8) and carry no secret (Launchpad
  URLs are public); the attempt stamp stops a stale record from an earlier attempt
  from reading as queued after it was collected or superseded.
- **D11. Everything read from an artifact or Launchpad is validated** (recipe/URL
  regexes, arch allow-list, snap version + arch check). *Why:* the collector runs with
  a write token on data a PR run produced; the publish path must never upload a snap
  for the wrong version or arch.
- **D12. Only the PR's current head is collected.** *Why:* `cancel-in-progress` and
  `strict: true` mean older heads are superseded; collecting them would publish a stale
  version (which `release-on-merge`'s version guard would then refuse).
- **D13. Collector cadence 15 min, re-run cap 10 attempts.** *Why:* 15 min is noise next
  to a multi-hour queue and costs ~96 short free jobs a day; the cap bounds a loop if
  Launchpad keeps failing (GitHub's own cap is 50 re-runs, 30 days).
- **D14. Leftover recipes are not cleaned up in this wish.** *Why:* deleting needs
  `LAUNCHPAD_CREDENTIALS` outside `build-publish` or a new dependency inside it; the
  leftovers are public, inert (`auto_build: false`) and rare (only handed-over builds).
  Recorded as a follow-up.

## 8. Tests to be written (repo pattern: `.github/scripts/*.test.sh`, run by `helper-tests`)

- **`lp-build.test.sh`** (new; stub `curl` serving fixtures under `.github/scripts/fixtures/lp/`):
  every D6 state maps right, unknown → `failed`; newest build per arch wins;
  `recipe-from-log` finds the name in a real-log fixture and returns empty without one;
  URL validation rejects another owner, another project, `..`, query injection;
  `collect` rejects a truncated file, a wrong-version and a wrong-arch `snap.yaml`
  (stub `unsquashfs`), and retries a dropped download.
- **`remote-build.test.sh`** (extended; existing cases kept): stub `snapcraft` exits 75
  with a log naming a recipe + Launchpad says queued → `queued=1`, record written,
  **no second submit**; exit 1 + Launchpad queued (D3) → same; no recipe → today's red,
  no record; record + `built` → collect, no `snapcraft` call; record + `queued` → poll
  until *T* (stub clock) then queued, no submit; record + `failed` → fresh submit.
- **`pr-comment.test.sh`** (extended): queued archs render with build links; none →
  output byte-identical to today's.
- **`lp-collect.test.sh`** (new; stub `gh`/`curl`): re-runs only when every recorded
  arch is final; skips a run whose head ≠ PR head, a successful run, a record from an
  older attempt, an invalid record; stops at attempt 10.
- **`workflows.test.sh`** (extended): `lp-collect.yml` has no `secrets.` reference and
  exactly the permissions of D9; `build-publish` passes `--launchpad-timeout`;
  `gate` job name and app-pinned context unchanged.
- **Mutation checks** (per the user's rule): flip the D6 mapping of `Needs building`,
  drop the attempt-stamp comparison, and drop the head-SHA check — each must turn a test red.

## 9. Acceptance steps

- **S1. Agent:** `helper-tests` green on the branch, including the new/extended tests
  above; the three mutations each turn a named test red (commands + output).
- **S2. Agent:** a normal build PR (Launchpad quiet) publishes all archs in **one**
  attempt within *T*; `gate` green on attempt 1 (run id, leg durations).
- **S3. Agent:** forced handover on a throw-away build PR with
  `LAUNCHPAD_WAIT_MINUTES=2`: every leg ends red "queued on Launchpad"; sticky comment
  shows ⏳ lines with build links; `gate` error says "queued, not failed"; the
  Launchpad recipe still exists and its build is not cancelled (anonymous API output).
- **S4. Agent:** for that PR, after Launchpad finishes, the scheduled `lp-collect` run
  (not a human) calls `rerun-failed-jobs` with `GITHUB_TOKEN`; the re-run legs collect
  without a new Launchpad build (recipe build count stays 1 per arch), publish to
  `v<MM>/edge/pr-<N>`, and `report` + `gate` go green (run attempts, `snapcraft status`).
- **S5. Agent:** a PR with auto-merge armed stays armed through red-queued → green and
  merges by itself; `release-on-merge` promotes as before (PR, merge actor, promote log).
- **S6. Agent:** a re-run against a recorded build that Launchpad failed submits a fresh
  build (unit test at minimum; live if Launchpad offers a failure).
- **S7. Him (yours):** on S3's PR, read the sticky comment and the red `gate` on your
  phone and confirm they read as "waiting on Launchpad", not "broken".

## 10. Open questions for Joachim (recommendation first)

- **Q1. While a build is queued, what should `gate` show?**
  1. *(recommended)* Red, with "queued on Launchpad — not a build failure; re-runs by
     itself" — merge waits (auto-merge stays armed, seen on #266/#270), heals itself.
  2. Keep each leg waiting close to the 6 h limit before handing over — fewer red
     moments, but runners held for hours and the same red after 6 h.
  3. Change branch protection to a separate, app-pinned check that the collector
     completes — a settings change, more moving parts.
- **Q2. How long should a leg wait before handing over (*T*)?**
  1. *(recommended)* 90 min — covers every normal build seen (≤ 70 min).
  2. 60 min — earlier "queued" signal; some slow-but-normal builds hand over.
  3. 5 h 30 min — as close to today as possible; the collector is only for extreme queues.
- **Q3. Clean up leftover Launchpad recipes now or later?**
  1. *(recommended)* Later, as a follow-up wish (D14).
  2. Now: `build-publish` deletes a collected recipe with `LAUNCHPAD_CREDENTIALS`
     via a hash-locked `launchpadlib` (new dependency, same job, no new secret holder).

## 11. Left to the builder (plan)

Exact step layout in `pr-build-snap.yml`; JSON shape of the record; the poll interval
inside *T* (60 s suggested); fixture contents; how `lp-collect.sh` lists runs
(`gh api …/actions/workflows/pr-build-snap.yml/runs?head_sha=`). The plan's first task
is a spike confirming E8 by download (not only by name clash) and that
`rerun-failed-jobs` accepts `GITHUB_TOKEN` with `actions: write`; if it does not, the
collector falls back to an annotation + PR comment asking for a manual re-run
(approach B), and the question of a different token goes to Joachim.

## 12. Follow-ups noticed

- Leftover recipes/repositories on Launchpad (D14), including run 48448270017's three.
- Superseded pushes leave their Launchpad builds running (cancelling needs credentials).
- `snap install snapcraft --classic` is unpinned; this design depends on snapcraft only
  for the recipe-name log line and the timeout exit (both covered by fixtures/tests).
