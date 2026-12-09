# GitHub admin hardening: the rest of W-5 — design

- **Wish:** W-5 (Chim wishlist, zwave-js-ui), feature «Package audit»
- **Classification:** bounded. Settings only: no code in this repository changes.
- **Origin:** the 2026-10-31 package audit, appendix of
  `docs/superpowers/specs/2026-11-01-audit-wave1-defects-design.md` (D3, D5, D6, D7, D14, D15 there).
- **Status:** approved; his answers to Q1–Q3 recorded 2026-12-10 (W-5 decisions 3, 4, 5).
  Nothing in it has been run. Every write below needs Joachim's own go first. Everything in
  §1 and §2 was read on 2026-12-09 with `gh api` GETs only, and re-read unchanged on
  2026-12-10. The plan is `docs/superpowers/plans/2026-12-10-github-admin-hardening.md`.

## Already done, not repeated here

- Repo secrets `REPO_WRITE_TOKEN` and `ZUI_PAT_TOKEN`: deleted 2026-11-10 22:24 CET.
- Org secret `SNAPCRAFT_SESSION`: deleted 2026-11-10 22:30 CET.
- Org secret `SNAPCRAFT_SESSION_COOKIE`: was kept by W-5 decision 2 (2026-11-11); W-5
  decision 4 (2026-12-10) supersedes that: delete it. See D8.

## 1. Current state (verified 2026-12-09)

`R=giaever-online-iot/zwave-js-ui`, `O=giaever-online-iot`. The gh account is `jmgiaever`
(org owner), with token scopes `admin:org, gist, repo, write:packages`.

| What | Command | Result |
|---|---|---|
| Default workflow token, repo | `gh api repos/$R/actions/permissions/workflow` | `{"default_workflow_permissions":"write","can_approve_pull_request_reviews":true}` |
| Default workflow token, org | `gh api orgs/$O/actions/permissions/workflow` | `{"default_workflow_permissions":"write","can_approve_pull_request_reviews":true}` |
| Secret scanning | `gh api repos/$R --jq .security_and_analysis` | `secret_scanning`, `secret_scanning_push_protection`, `…_non_provider_patterns`, `…_validity_checks`, `dependabot_security_updates`: all `disabled` |
| Branch protection on `main` | `gh api repos/$R/branches/main/protection` | required checks `enforce-pr-policy`, `gate`, `test`, `lint-test` (all `app_id 15368`, GitHub Actions), `strict: true`; **no** `required_pull_request_reviews`; `enforce_admins: false`; force-push, deletion, linear history, signatures, conversation resolution all off; `restrictions: null` |
| Repo rulesets | `gh api repos/$R/rulesets` | `[]` (HTTP 200: available, none defined; the repo is public) |
| Org rulesets | `gh api orgs/$O/rulesets` | HTTP 403 «Upgrade to GitHub Team to enable this feature.» (org plan: `free`) |
| Actions policy | `gh api repos/$R/actions/permissions` | `enabled: true, allowed_actions: all, sha_pinning_required: false` (same at org) |
| Repo secrets | `gh secret list -R $R` | `SNAPCRAFT_GATEWAY_CREDENTIALS` only |
| Org secrets (names, visibility) | `gh api orgs/$O/actions/secrets --jq '.secrets[]\|"\(.name) \(.visibility)"'` | `LAUNCHPAD_CREDENTIALS all`, `SNAPCRAFT_STORE_CREDENTIALS all`, `SNAPCRAFT_SESSION_COOKIE private` |
| Collaborators | `gh api repos/$R/collaborators --jq '.[]\|"\(.login) \(.role_name)"'` | `jmgiaever admin`, `robertsLando maintain` |
| App installations | `gh api orgs/$O/installations --jq '.installations[]\|{app_slug,repository_selection}'` | `renovate selected`; `greptile-apps all` (installed 2026-04-06; permissions include `contents: write`, `pull_requests: write`, `issues: write`, `secret_scanning_alerts: read`) |
| Greptile activity | `gh api "search/issues?q=org:$O+commenter:greptile-apps%5Bbot%5D" --jq .total_count`; check runs on the last 5 `main` commits; `greptile.json` / `.greptile/` in the six active repos | `0`; none; none |
| Who merges | `gh pr list -R $R --state merged --limit 15 --json author,mergedBy` | Renovate PRs: `merged_by renovate[bot]`, native auto-merge armed by `renovate[bot]` (platformAutomerge); human PRs: `jmgiaever` by hand |
| Open PRs | `gh pr list -R $R` | Renovate #270, #269, #266, #256 `BLOCKED` (required check `enforce-pr-policy` no longer starts: W-11, fix in #271) |

## 2. Who relies on the default token having write

GitHub's rule (Actions settings docs, org and repo pages): when a job declares
`permissions:` (at workflow or job level) the default does not apply to it at all; only
jobs with no declaration get the default. And «if you select a restrictive option as the
default in your organization settings, the same option is selected in the settings for
repositories within your organization, and the permissive option is disabled». So an
org-level `read` forces every repo to `read`.

The setting `can_approve_pull_request_reviews` is the UI's «Allow GitHub Actions to
**create** and approve pull requests»: turning it off also stops `GITHUB_TOKEN` from
**opening** PRs. The docs do not say whether an org-level *off* greys out the repo-level
toggle (the token default is documented to do so); this spec assumes it does.

Every workflow on every repo's default branch was read
(`gh api repos/$O/<repo>/contents/.github/workflows?ref=<default>` then each file,
parsed with PyYAML). Repos with no `.github/workflows`: go-core, jellyfin-sunset-theme,
code-server, ddclient-snap, lets-nginx-rproxy, hacs-home-assistant-minrenovasjon,
zwavejs2mqtt, home-assistant-toolbox, home-assistant-hacs, ha-snap-updates,
home-assistant-configurator, ozwdaemon (archived), ozwadmin (archived).
go-core already has `read` / `false` at repo level.

| Repo | Workflow · job without a `permissions:` declaration | Needs write? | Last run |
|---|---|---|---|
| **zwave-js-ui** | none: all six declare (`auto-merge` `{}`, `block-fork-prs` issues+PRs write, `helper-tests`/`lint-test`/`release-on-merge` contents read, `pr-build-snap` contents read + PRs write) | — | today |
| frigate | none: all six declare | — | today |
| home-assistant | none: all five declare | — | 2026-11-14 |
| music-assistant-server | none: all five declare | — | 2026-07-14 |
| nanomq | `lint-test.yml` · `lint-test` | **no** (checkout only) | 2026-09-15 |
| **home-assistant-snap** | `auto-update.yml` · `check-and-create-pr` | **yes**: pushes a branch and opens a PR with `secrets.GITHUB_TOKEN` via `peter-evans/create-pull-request@v8`; uses `gh pr list` | weekly (scheduled); opened #89, #90, #92, #98, #101 (last 2026-11-28); 2026-12-05 run failed |
| home-assistant-snap | `test-snap-can-build.yml` · `build`, `test-integration` | no (checkout, upload/download-artifact) | 2026-12-06 |
| core (fork of home-assistant/core) | all six workflows, every job | some would (publish, translations, lock, stale) | **never run** (`total_count 0`) |
| nextcloud-snap (fork of nextcloud-snap/nextcloud-snap) | `daily`, `launchpad`, `release-pr-snap`, `test-daily`, `test` (`stale` declares) | some would (push, release) | **never run** (`total_count 0`) |

No workflow in any org repo approves a PR (`grep -i approve` over all files: no hits).
Renovate (its own app token) and `auto-merge.yml` (`AUTOMERGE_TOKEN`, unset) do not use
`GITHUB_TOKEN`, so neither depends on the default or on the approve toggle.

**Conclusion:** at repo level the switch changes nothing for zwave-js-ui: every job
declares. At org level it breaks exactly one live job, home-assistant-snap's weekly
auto-update PR, twice: no write (contents and PRs) and, if the org's create/approve
toggle goes off, no PR creation at all. The two forks have never run.

## Decisions

### D1. Scope: settings on zwave-js-ui and the org; no workflow edits in other repos
This wish changes repository and organisation settings only. A `permissions:` block
needed in another repo (home-assistant-snap) is that repo's change, made there, not here.
**Why:** the other repos are other projects with their own branches and reviews; W-5 is
an audit item for this package. Putting their edits here would mix two review scopes.

### D2. Default workflow token: zwave-js-ui to `read` / no PR create-approve now; the org only after home-assistant-snap declares its permissions
Step A (now): `gh api -X PUT repos/$R/actions/permissions/workflow -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false`.
Step B (later, once home-assistant-snap's `auto-update.yml` declares
`permissions: {contents: write, pull-requests: write}`): `gh api -X PUT orgs/$O/actions/permissions/workflow -f default_workflow_permissions=read -F can_approve_pull_request_reviews=true`.
The org keeps *create and approve* **on**, because home-assistant-snap opens its update PRs
with `GITHUB_TOKEN`; after Step B, the repos where no workflow opens a PR can each be set
to `false` like zwave-js-ui (one PUT each), not the org.
**Decided:** Joachim chose this (Q2 option 1; W-5 decision 5, 2026-12-10). Step B stays a
dated follow-up, waiting on home-assistant-snap's own change.
**Why:** §2 shows Step A is a no-op for today's workflows and only guards future ones;
an org-level flip today would stop home-assistant-snap's weekly update PRs. Keeping the
org toggle on is the cost of that repo's design; `read` as the default still removes the
silent write grant from every undeclared job, including in the two forks if they are ever
enabled.

### D3. Secret scanning and push protection on for zwave-js-ui
`gh api -X PATCH repos/$R -f 'security_and_analysis[secret_scanning][status]=enabled' -f 'security_and_analysis[secret_scanning_push_protection][status]=enabled'`.
Not enabled: non-provider patterns and validity checks (noise, and not checked to be on
the free plan). Not enabled: Dependabot security updates (Renovate owns dependencies).
What changes: GitHub scans the full history once and keeps scanning; alerts appear under
Security → Secret scanning, visible to admins (jmgiaever) only. A push (git or the
contents API) that adds a recognised provider secret is refused with a link to bypass it
with a reason; this applies to robertsLando and to Renovate's commits alike. Renovate's
commits (versions, `--hash=sha256:` lines) are not secret-shaped, so no change is
expected for automerge.
**Why:** public repo, so it is free; the repo's CI handles three store/Launchpad
credentials, and a leaked one in a commit would be caught at push, not after.

### D4. Review requirement on `main`: required review in the existing branch protection, Renovate bypasses (decided: B)
Three options were offered (Q1); Joachim chose **B** (Q1 option 1; W-5 decision 3,
2026-12-10):

| | What | Renovate automerge | His own PRs | robertsLando's PRs |
|---|---|---|---|---|
| **B (recommended)** | Add `required_pull_request_reviews` to the classic protection: 1 approval, dismiss stale approvals, bypass allowance = the `renovate` app. Required checks unchanged. | Unchanged, by Renovate's documented route («Allow specified actors to bypass required pull requests»). | Unchanged in practice: `enforce_admins` stays `false`, so as admin he can still merge (GitHub shows «merge without waiting for requirements»). GitHub never lets an author approve their own PR. | Need his approval before merging. |
| A | Keep protection as it is. | Unchanged. | Unchanged. | Merge on green checks alone (maintain role). |
| C | Replace the classic protection with a repo ruleset (rulesets are available on this public repo; org rulesets are not, 403). | Bypass list = Renovate app + Repository admin role; native auto-merge with a ruleset bypass is not verified. | Bypass role. | Need approval. |

B as a command (re-read the protection first and abort if it differs from §1):
```bash
gh api -X PUT repos/giaever-online-iot/zwave-js-ui/branches/main/protection --input - <<'EOF'
{
  "required_status_checks": {"strict": true, "checks": [
    {"context": "enforce-pr-policy", "app_id": 15368},
    {"context": "gate", "app_id": 15368},
    {"context": "test", "app_id": 15368},
    {"context": "lint-test", "app_id": 15368}]},
  "enforce_admins": false,
  "required_pull_request_reviews": {
    "dismiss_stale_reviews": true,
    "require_code_owner_reviews": false,
    "required_approving_review_count": 1,
    "require_last_push_approval": false,
    "bypass_pull_request_allowances": {"users": [], "teams": [], "apps": ["renovate"]}},
  "restrictions": null,
  "required_linear_history": false,
  "allow_force_pushes": false,
  "allow_deletions": false,
  "block_creations": false,
  "required_conversation_resolution": false,
  "lock_branch": false,
  "allow_fork_syncing": false
}
EOF
```
**Why B:** it is the audit's goal (the outside collaborator's merges get a second human)
by the route Renovate documents, it is one scriptable call with a one-call rollback, and
it keeps the required checks in the one place they live today. C would mean two
protection layers (rulesets stack on classic protection) or a migration of the checks, for
no gain on a solo-maintainer repo. jmgiaever is deliberately **not** in the bypass list:
he does not need it (`enforce_admins: false`), and keeping him out means a future
`AUTOMERGE_TOKEN` minted from his account (W-8) cannot carry a review bypass into
`auto-merge.yml`.
Interactions: (1) W-11: while `enforce-pr-policy` did not start, every PR was blocked
already; B was to be applied **after #271 merges**, so the Renovate bypass can be seen
working on a real Renovate PR (step 6 in §3). #271 merged 2026-12-09 21:52 UTC (main
`e89b5a0`), so B no longer waits on it. B must not touch the required checks, and W-11's fix must
keep the check's name. (2) `auto-merge.yml` (W-8): with B, an auto-merge it arms on
robertsLando's PR waits for the approval as well as the checks, which is the intent.

### D5. Store and Launchpad org secrets to selected repositories (web UI)
`SNAPCRAFT_STORE_CREDENTIALS` and `LAUNCHPAD_CREDENTIALS` → *Selected repositories*:
zwave-js-ui, frigate, home-assistant, nanomq, music-assistant-server (the five repos whose
workflows read them, §2's sweep; code search missed frigate and home-assistant). nextcloud-snap
references the store secret too but is a never-run fork: left out.
Click path: github.com/organizations/giaever-online-iot/settings/secrets/actions →
the secret → *Repository access*: **Selected repositories** → tick the five → *Save*.
Twice.
**Why:** today all 21 repos (including the two never-run forks, whose upstream workflows
would get the store credential if enabled) can read both. The API cannot change
visibility without re-sending the secret's value (`encrypted_value` is required by
«Create or update an organization secret»), so this is a web-UI step.

### D6. Greptile: uninstall
Click path: github.com/organizations/giaever-online-iot/settings/installations →
greptile-apps → *Configure* → bottom of the page: **Uninstall**.
(If he still wants it somewhere: *Repository access* → **Only select repositories** → pick
them → *Save*.)
**Why:** installed on all repos with write access to contents, PRs and issues and read
access to secret-scanning alerts, and it has left no trace: zero comments, zero check
runs, no config file. An unused app with write access is pure exposure.

### D7. Expired personal token `ZUI_REPO_WRITE_TOKEN`: delete it
Click path: github.com/settings/tokens (and the *Fine-grained tokens* tab:
github.com/settings/personal-access-tokens) → `ZUI_REPO_WRITE_TOKEN` → **Delete**.
**Why:** expired tokens cannot be used, but the entry keeps the scope list around and
invites a «regenerate». The REST API cannot list a user's PATs, so an agent cannot verify
this step.

### D8. `SNAPCRAFT_SESSION_COOKIE`: delete it (decided; supersedes decision 2)
Decision 2 kept the cookie because nanomq and music-assistant-server pass it to their
`ensure-track` job. Its visibility is **private** (`gh api orgs/$O/actions/secrets`), and
in GitHub's model a *Private repositories* org secret reaches private (and internal) repos
only. Both consumers are **public**, so they already receive an empty value. The two
private repos (go-core, ha-snap-updates) have no workflows. If that is right,
deleting it changes nothing for any workflow. That reading of the visibility value comes
from the web UI's wording; the REST docs do not define `private`. A run was not used
to prove it.
**Decided:** delete it now (Q3 option 1; W-5 decision 4, 2026-12-10, superseding decision
2). It is irreversible (the value cannot be read back), so it runs on its own go.
Command: `gh secret delete SNAPCRAFT_SESSION_COOKIE --org giaever-online-iot`.

### D9. Out of scope
`allowed_actions` / `sha_pinning_required` and SHA-pinning (W-4's D15 half), Dependabot,
org rulesets (Free plan), moving nanomq/music-assistant-server to the Candid credential,
W-11's fix itself, and the `AUTOMERGE_TOKEN` decision (W-8).

## 3. Order, commands, verification, rollback

Each step only on his go for that step. All commands run as `jmgiaever` from any
directory. `R=giaever-online-iot/zwave-js-ui; O=giaever-online-iot`.

| # | Step | Command | Verify | Rollback |
|---|---|---|---|---|
| 1 | D3 scanning | `gh api -X PATCH repos/$R -f 'security_and_analysis[secret_scanning][status]=enabled' -f 'security_and_analysis[secret_scanning_push_protection][status]=enabled'` | `gh api repos/$R --jq '.security_and_analysis\|{s:.secret_scanning.status,p:.secret_scanning_push_protection.status}'` → `enabled`, `enabled`; `gh api repos/$R/secret-scanning/alerts --jq length` (count only, never the alert bodies) | same PATCH with `disabled` |
| 2 | D2-A repo token | `gh api -X PUT repos/$R/actions/permissions/workflow -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false` | GET → `{"default_workflow_permissions":"read","can_approve_pull_request_reviews":false}`; next build-triggering PR: `lint-test`, `test`, `gate` green and the sticky build comment posted | `… -f default_workflow_permissions=write -F can_approve_pull_request_reviews=true` |
| 3 | D5 org secrets (web) | his clicks, §D5 | `gh api orgs/$O/actions/secrets/SNAPCRAFT_STORE_CREDENTIALS --jq .visibility` → `selected`; `gh api orgs/$O/actions/secrets/SNAPCRAFT_STORE_CREDENTIALS/repositories --jq '[.repositories[].name]\|sort'` → the five; same for `LAUNCHPAD_CREDENTIALS`; the next zwave-js-ui PR build publishes | web UI: *All repositories* |
| 4 | D6 Greptile (web) | his clicks, §D6 | `gh api orgs/$O/installations --jq '[.installations[].app_slug]'` has no `greptile-apps` | reinstall from the Greptile site |
| 5 | D7 expired PAT (web) | his clicks, §D7 | his eyes only (no API) | none needed |
| 6 | D4 review rule | after #271 has merged: re-GET protection, compare with §1, then the PUT in §D4 | GET `…/protection --jq '.required_pull_request_reviews\|{n:.required_approving_review_count,d:.dismiss_stale_reviews,b:[.bypass_pull_request_allowances.apps[].slug]}'` → `1`, `true`, `["renovate"]`; `required_status_checks` unchanged; the next automerge Renovate PR is merged by `renovate[bot]` with no review | `gh api -X DELETE repos/$R/branches/main/protection/required_pull_request_reviews` (also the fix if Renovate's PRs stay blocked on the review) |
| 7 | D8 cookie (decided: delete) | `gh secret delete SNAPCRAFT_SESSION_COOKIE --org $O` | `gh secret list --org $O` lacks it | cannot be restored (the value is gone); the route it served stopped working in October |
| 8 | D2-B org token | only after home-assistant-snap declares permissions in `auto-update.yml` (its own change) | `gh api -X PUT orgs/$O/actions/permissions/workflow -f default_workflow_permissions=read -F can_approve_pull_request_reviews=true` | GET → `read`, `true`; every repo's GET shows `read`; home-assistant-snap's next scheduled auto-update run opens its PR | `… -f default_workflow_permissions=write` |

Order rationale: harmless and immediately verifiable first (1, 2); his web clicks can be
batched in one sitting (3–5); the review rule waited for W-11 (6; #271 has merged); the
irreversible delete on its own go (7); the org-wide change last and gated on another repo
(8).

## Acceptance steps

- S1. Agent: `gh api repos/giaever-online-iot/zwave-js-ui --jq .security_and_analysis` shows `secret_scanning` and `secret_scanning_push_protection` `enabled`.
- S2. Agent: `gh api repos/giaever-online-iot/zwave-js-ui/actions/permissions/workflow` returns `read` and `false`, and the first zwave-js-ui PR after it that triggers a snap build has `lint-test`, `test` and `gate` green and its sticky build comment posted.
- S3. Him: in the org's Actions secrets, sets `SNAPCRAFT_STORE_CREDENTIALS` and `LAUNCHPAD_CREDENTIALS` to Selected repositories (zwave-js-ui, frigate, home-assistant, nanomq, music-assistant-server).
- S4. Agent: both secrets report `visibility: selected` with exactly those five repositories.
- S5. Him: uninstalls greptile-apps from the org (or limits it to the repos he names).
- S6. Agent: `gh api orgs/giaever-online-iot/installations` no longer lists `greptile-apps` (or lists it with `repository_selection: selected`).
- S7. Him: deletes the expired `ZUI_REPO_WRITE_TOKEN` entry at github.com/settings/tokens.
- S8. Agent: after #271 merged, main's protection shows 1 required approving review, stale-dismissal on, bypass app `renovate`, and the four required checks unchanged with `strict: true`.
- S9. Agent: the first automerge Renovate PR after S8 merges with `merged_by renovate[bot]` and no review.
- S10. Agent: `SNAPCRAFT_SESSION_COOKIE` is in the state Q3 decided (deleted, or still present with its decision recorded).
- S11. Agent: the org default token is `read` once home-assistant-snap declares its permissions, and that repo's next scheduled auto-update run opens its PR; until then this step is recorded as waiting on that repo.

## Open questions: answered 2026-12-10

Joachim answered all three with option 1 (W-5 decisions 3, 4 and 5). The offered options
are kept here for the record.

**Q1. The review rule on `main`** → **1 (B)**, W-5 decision 3. Recorded in D4.
1. B: required review (1 approval, stale dismissed) in the existing protection, Renovate bypasses, required checks unchanged; applied after #271 merges *(recommended; chosen)*.
2. A: keep main as it is (checks only); robertsLando can merge on green checks alone.
3. C: move protection to a repo ruleset with Renovate + admin bypass.

**Q2. The default workflow token** → **1**, W-5 decision 5. Recorded in D2.
1. zwave-js-ui `read` / no PR create-approve now; the org `read` (create toggle kept on) once home-assistant-snap's `auto-update.yml` declares `contents: write, pull-requests: write` *(recommended; chosen)*.
2. zwave-js-ui only; leave the org at `write`.
3. Both now, accepting that home-assistant-snap's weekly update PR stops until it declares its permissions.

**Q3. `SNAPCRAFT_SESSION_COOKIE`** → **1 (delete)**, W-5 decision 4, superseding decision 2.
Recorded in D8. The fact behind it: its visibility is *private repositories*, and the two
repos that pass it (nanomq, music-assistant-server) are public, so they already get an
empty value; decision 2 assumed they received it.
1. Delete it now: no workflow can read it *(recommended; chosen)*.
2. Keep it as decision 2 says until both repos move to the Candid credential.
