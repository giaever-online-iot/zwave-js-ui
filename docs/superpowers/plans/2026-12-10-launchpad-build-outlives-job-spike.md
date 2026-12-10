# W-12 spike results (plan Task 1)

Run on 2026-12-10 on the throwaway branch `spike/w12-rerun` (from `origin/main` `ef09aea`), workflow
`.github/workflows/w12-spike.yml` exactly as in the plan's Task 1 Step 1, with one fix: the `after`
job's `run: echo "A3: leg=$LEG note=[$NOTE]"` is not valid YAML (a plain scalar may not contain
`: `), so the spike quoted it as `run: 'echo "A3: leg=$LEG note=[$NOTE]"'`. Behaviour is unchanged.
No secret was used, no PR was opened, no Launchpad build was started.

Runs:
- **Leg run** `48583195776` (event `push`, head `d097d852`): attempt 1 by the push, attempt 2 by the
  caller's `rerun-failed-jobs`.
- **Caller run** `48583352430` (event `push`, commit message contains `[caller]`): one attempt.

All four answers are **yes**, so Tasks 2–7 go ahead as planned.

## A1: does a re-run attempt download the previous attempt's artifact by name? — yes

The default `actions/download-artifact@v8` (no `github-token`, no `run-id`) in attempt 2 found the
artifact `w12-spike-record` that attempt 1 uploaded.

Leg run `48583195776`, attempt 1:

```text
leg	Show what this attempt found	2026-12-10T15:40:10.1119552Z attempt=1 download=failure
leg	Fail on attempt 1; require the record later	2026-12-10T15:40:11.0711992Z ##[error]attempt 1 fails on purpose
```

Leg run `48583195776`, attempt 2:

```text
leg	Show what this attempt found	2026-12-10T15:41:07.5871655Z attempt=2 download=success
leg	Fail on attempt 1; require the record later	2026-12-10T15:41:07.6098089Z A1=yes: attempt 2 read attempt 1's artifact
```

## A2: does `rerun-failed-jobs` accept `GITHUB_TOKEN` with exactly `actions: write, contents: read, pull-requests: read`, and does the re-run run? — yes (for a `push` run)

Caller run `48583352430`, attempt 1 (job permissions exactly `lp-collect.yml`'s, spec D9). It
listed open PRs, read the leg run, downloaded the artifact zip through the REST API, and POSTed the
re-run:

```text
caller	List, read, re-run with GITHUB_TOKEN	2026-12-10T15:40:56.2429037Z 1
caller	List, read, re-run with GITHUB_TOKEN	2026-12-10T15:40:56.5115508Z {"conclusion":"failure","event":"push","head_sha":"d097d852610a8dbb6538089135ba9380527cd4e4","run_attempt":1}
caller	List, read, re-run with GITHUB_TOKEN	2026-12-10T15:40:57.1439165Z {"written_by_attempt":1}
caller	List, read, re-run with GITHUB_TOKEN	2026-12-10T15:40:57.5016934Z HTTP/2.0 201 Created
```

Attempt 2 then ran and succeeded:

```console
$ gh api repos/giaever-online-iot/zwave-js-ui/actions/runs/48583195776 --jq '{run_attempt, conclusion, triggering_actor: .triggering_actor.login}'
{"conclusion":"success","run_attempt":2,"triggering_actor":"github-actions[bot]"}
```

Caveat (plan Task 1, review finding 6): the spike re-ran a `push` run. Production re-runs
`pull_request` runs, so acceptance step **S4** is the real test of A2.

## A3: can a dependent job read the outputs of a job that failed? — yes

Leg run `48583195776`, attempt 1, job `after` (`needs: leg`, `if: always() && …`):

```text
after	Run echo "A3: leg=$LEG note=[$NOTE]"	2026-12-10T15:40:17.2689705Z A3: leg=failure note=[set-before-failing]
```

## A4: the real `meta/snap.yaml` of a Launchpad-built snap — `version: v11.27.3`, `architectures: [arm64]`

Anonymous download of build 3381504 (recipe `snapcraft-zwave-js-ui-6894052566200f22be4f1f73cc7e0210`):

```text
https://launchpad.net/~giaever-online/giaever-online-craft-remote-build/+snap/snapcraft-zwave-js-ui-6894052566200f22be4f1f73cc7e0210/+build/3381504/+files/zwave-js-ui_v11.27.3_arm64.snap
-rw-rw-r-- 1 joachimmgg joachimmgg 114077696 Dec 10 16:40 …/s.snap
name: zwave-js-ui
version: v11.27.3
architectures:
  - arm64
```

The version keeps its `v` prefix, as `snapcraft.yaml` `version:` does, so `SNAP_VERSION` =
`needs.meta.outputs.version` compares like with like. Saved as
`.github/scripts/fixtures/lp/snap-yaml-arm64.yaml`.
