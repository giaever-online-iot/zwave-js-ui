# GitHub admin hardening (rest of W-5): implementation plan

- **Wish:** W-5, feature «Package audit», class bounded.
- **Spec:** `docs/superpowers/specs/2026-12-09-github-admin-hardening-design.md` (approved;
  Q1–Q3 answered 2026-12-10 with option 1 each: W-5 decisions 3, 4, 5).
- **Goal:** apply the remaining repository and organisation settings of the 2026-10-31
  audit, one verified step at a time, each with a rollback.
- **No code, no TDD.** Nothing in the repository changes. Each task's **verify GET is its
  test**: it must show the expected output, or the task has failed and its rollback runs.
- **Every write runs only on Joachim's own direct go for its group** (§Go groups). A go
  relayed by another agent is not his. Writing this plan changed nothing: only GETs ran.
- **Out of scope:** `allowed_actions` and `sha_pinning_required` belong to **W-4**
  (controller's ruling, W-4 D14); also Dependabot, org rulesets (Free plan), moving
  nanomq / music-assistant-server to the Candid credential, W-11's fix, `AUTOMERGE_TOKEN`
  (W-8), and the `permissions:` edit in home-assistant-snap (spec D1: that repo's change).

## Conventions

All commands run as `jmgiaever` (org owner; token scopes `admin:org, repo` needed) from any
directory, in one shell where:

```bash
R=giaever-online-iot/zwave-js-ui; O=giaever-online-iot
```

**Stop rule.** If a read-first GET differs from its expected state, stop that task and
every later task of its group, write nothing, and report the difference on the item.
If a verify GET differs, run the task's rollback, re-run the verify GET to confirm the
rollback, stop the group, and report.

**Secrets rule.** No command prints a secret value or a secret-scanning alert body; only
names, visibilities and counts.

**Baseline, re-read 2026-12-10 (GETs only):** scanning `disabled`/`disabled`; repo and org
workflow token `write`/`true`; main protection: checks `enforce-pr-policy`, `gate`, `test`,
`lint-test` (app 15368), `strict: true`, no reviews, `enforce_admins: false`, every other
flag off, `restrictions: null`; org secrets `LAUNCHPAD_CREDENTIALS all`,
`SNAPCRAFT_SESSION_COOKIE private`, `SNAPCRAFT_STORE_CREDENTIALS all`; installations
`renovate selected`, `greptile-apps all`; #271 merged 2026-12-09 21:52 UTC (`e89b5a0`);
home-assistant-snap `auto-update.yml` declares no `permissions:` (top or job).

## Go groups

| Group | Tasks | Who | Reversible | Go |
|---|---|---|---|---|
| **A** | 1 scanning, 2 repo token, 3 review rule | agent | yes, each one call | one go for all three, now |
| **B** | 4 org secrets, 5 Greptile, 6 expired PAT | **him, web UI**; agent verifies 4 and 5 | 4 and 5 yes; 6 n/a | his own sitting, any time; tell the agent when done |
| **C** | 7 delete `SNAPCRAFT_SESSION_COOKIE` | agent | **NO, irreversible** | its own go, never bundled |
| **D** | 8 org token | agent | yes | its own go, only after home-assistant-snap declares its permissions (dated follow-up) |

Group A's three tasks run in order 1 → 2 → 3; a stop in one stops the rest of A.
Task 3 comes last in A because it changes who may merge; 1 and 2 change nothing
for today's workflows.

Acceptance map: S1 ← T1 · S2 ← T2 (+ next build PR) · S3, S4 ← T4 · S5, S6 ← T5 ·
S7 ← T6 · S8 ← T3 · S9 ← T3 (next Renovate automerge) · S10 ← T7 · S11 ← T8.

---

## Group A (agent, one go)

### Task 1: secret scanning and push protection on (spec D3) · closes S1 · agent

1. **Read first**

   ```bash
   gh api repos/$R --jq '.security_and_analysis|{s:.secret_scanning.status,p:.secret_scanning_push_protection.status}'
   ```

   Expected: `{"p":"disabled","s":"disabled"}`. (Already `enabled`/`enabled`: skip the
   write, go to verify.)

2. **Write**

   ```bash
   gh api -X PATCH repos/$R \
     -f 'security_and_analysis[secret_scanning][status]=enabled' \
     -f 'security_and_analysis[secret_scanning_push_protection][status]=enabled' \
     --jq '.security_and_analysis|{s:.secret_scanning.status,p:.secret_scanning_push_protection.status}'
   ```

3. **Verify**

   ```bash
   gh api repos/$R --jq '.security_and_analysis|{s:.secret_scanning.status,p:.secret_scanning_push_protection.status}'
   gh api repos/$R/secret-scanning/alerts --jq length
   ```

   Expected: `{"p":"enabled","s":"enabled"}`. The alert count is a number (the history
   scan may take minutes; re-read once after ~10 min). **Count only, never the bodies.**
   A count above 0 is not a rollback reason: report the count to him on the item; the
   alerts are his to read under Security → Secret scanning.

4. **Rollback**

   ```bash
   gh api -X PATCH repos/$R \
     -f 'security_and_analysis[secret_scanning_push_protection][status]=disabled' \
     -f 'security_and_analysis[secret_scanning][status]=disabled'
   ```

5. **Closes:** S1 (mark with the verify output).

### Task 2: repo default workflow token read, PR create/approve off (spec D2 step A) · closes S2 · agent

1. **Read first**

   ```bash
   gh api repos/$R/actions/permissions/workflow
   ```

   Expected: `{"default_workflow_permissions":"write","can_approve_pull_request_reviews":true}`.
   Also confirm no workflow lost its `permissions:` since the spec's sweep (all six must
   print a non-`None` value on every line):

   ```bash
   for f in $(gh api repos/$R/contents/.github/workflows --jq '.[].name'); do
     gh api repos/$R/contents/.github/workflows/$f --jq .content | base64 -d |
       python3 -c 'import sys,yaml;d=yaml.safe_load(sys.stdin);t=d.get("permissions");[print(sys.argv[1],k,t if t is not None else v.get("permissions")) for k,v in d["jobs"].items()]' "$f"
   done
   ```

   Expected: every job line shows a declaration (`{}` counts: it is a declaration).
   A `None` line: stop (that job relies on the default).

2. **Write**

   ```bash
   gh api -X PUT repos/$R/actions/permissions/workflow \
     -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false
   ```

3. **Verify**

   ```bash
   gh api repos/$R/actions/permissions/workflow
   ```

   Expected: `{"default_workflow_permissions":"read","can_approve_pull_request_reviews":false}`.
   Second half (S2), later: the first PR after this that triggers a snap build (likely a
   Renovate bump, #270 or #266 once rebased) shows `lint-test`, `test`, `gate` green and the
   sticky build comment posted:

   ```bash
   gh pr checks <PR> -R $R
   gh api repos/$R/issues/<PR>/comments --jq '[.[]|select(.user.login=="github-actions[bot]")]|length'
   ```

   Expected: the three checks `pass`; comment count ≥ 1.

4. **Rollback**

   ```bash
   gh api -X PUT repos/$R/actions/permissions/workflow \
     -f default_workflow_permissions=write -F can_approve_pull_request_reviews=true
   ```

   Also the fix if that build PR fails on a `403`/`Resource not accessible by integration`
   from `GITHUB_TOKEN`.

5. **Closes:** S2 (first half at once; mark only after the build PR's half).

### Task 3: required review on main, Renovate bypass (spec D4, option B) · closes S8, then S9 · agent

#271 has merged (`e89b5a0`), so this no longer waits.

1. **Read first**

   ```bash
   gh api repos/$R/branches/main/protection --jq '{checks:[.required_status_checks.checks[]|"\(.context):\(.app_id)"],strict:.required_status_checks.strict,reviews:.required_pull_request_reviews,ea:.enforce_admins.enabled,lin:.required_linear_history.enabled,fp:.allow_force_pushes.enabled,del:.allow_deletions.enabled,bc:.block_creations.enabled,conv:.required_conversation_resolution.enabled,lock:.lock_branch.enabled,fork:.allow_fork_syncing.enabled,restr:.restrictions,sig:.required_signatures.enabled}'
   gh api orgs/$O/installations --jq '.installations[]|select(.app_slug=="renovate")|.app_slug'
   ```

   Expected, exactly:
   `{"bc":false,"checks":["enforce-pr-policy:15368","gate:15368","test:15368","lint-test:15368"],"conv":false,"del":false,"ea":false,"fork":false,"fp":false,"lin":false,"lock":false,"restr":null,"reviews":null,"sig":false,"strict":true}`
   and `renovate`. Anything else: stop (the PUT below replaces the whole protection, so it
   must match what is there).

2. **Write**

   ```bash
   gh api -X PUT repos/$R/branches/main/protection --input - <<'EOF'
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

3. **Verify (S8)**

   ```bash
   gh api repos/$R/branches/main/protection --jq '{n:.required_pull_request_reviews.required_approving_review_count,d:.required_pull_request_reviews.dismiss_stale_reviews,b:[.required_pull_request_reviews.bypass_pull_request_allowances.apps[].slug],checks:[.required_status_checks.checks[]|"\(.context):\(.app_id)"],strict:.required_status_checks.strict,ea:.enforce_admins.enabled}'
   ```

   Expected:
   `{"b":["renovate"],"checks":["enforce-pr-policy:15368","gate:15368","test:15368","lint-test:15368"],"d":true,"ea":false,"n":1,"strict":true}`.

   **Verify (S9), later:** the first automerge Renovate PR merged after this (#270 or #266
   are armed now):

   ```bash
   gh pr view <PR> -R $R --json state,mergedBy,reviews --jq '{state,by:.mergedBy.login,reviews:(.reviews|length)}'
   ```

   Expected: `{"by":"renovate[bot]"… "reviews":0,"state":"MERGED"}` (gh may print the bot
   as `app/renovate` or `renovate`; any of these forms is Renovate). If an armed Renovate PR has every required
   check green but stays `BLOCKED` with `reviewDecision: REVIEW_REQUIRED` for more than an
   hour, the bypass is not honoured: run the rollback and report.

4. **Rollback** (removes only the review rule; checks stay):

   ```bash
   gh api -X DELETE repos/$R/branches/main/protection/required_pull_request_reviews
   ```

   Then re-run the read-first GET: expected back to the baseline.

5. **Closes:** S8 at once; S9 on the first Renovate automerge.

---

## Group B (his, web UI; the agent verifies)

He does 4–6 in one sitting whenever he likes and says so on the item; then the agent runs
the verify GETs for 4 and 5.

### Task 4: store and Launchpad org secrets to selected repositories (spec D5) · closes S3 (his), S4 (agent)

1. **Read first (agent)**

   ```bash
   gh api orgs/$O/actions/secrets --jq '.secrets[]|select(.name=="SNAPCRAFT_STORE_CREDENTIALS" or .name=="LAUNCHPAD_CREDENTIALS")|"\(.name) \(.visibility)"'
   ```

   Expected: both `all`.

2. **His clicks** (the API needs the secret value to change visibility):
   github.com/organizations/giaever-online-iot/settings/secrets/actions →
   `SNAPCRAFT_STORE_CREDENTIALS` → *Repository access* → **Selected repositories** → tick
   **zwave-js-ui, frigate, home-assistant, nanomq, music-assistant-server** → *Save*.
   Then the same for `LAUNCHPAD_CREDENTIALS`.

3. **Verify (agent)**

   ```bash
   for s in SNAPCRAFT_STORE_CREDENTIALS LAUNCHPAD_CREDENTIALS; do
     gh api orgs/$O/actions/secrets/$s --jq '"\(.name) \(.visibility)"'
     gh api orgs/$O/actions/secrets/$s/repositories --jq '[.repositories[].name]|sort|join(",")'
   done
   ```

   Expected, per secret: `selected` and
   `frigate,home-assistant,music-assistant-server,nanomq,zwave-js-ui`. Then the next
   zwave-js-ui PR build publishes to its `pr-<n>` channel (the build reads both secrets).

4. **Rollback (his):** same page → *Repository access* → **All repositories** → *Save*.
   Or, per missing repo, the agent can add it back without the value:
   `gh api -X PUT orgs/$O/actions/secrets/<SECRET>/repositories/<repo_id>`.

5. **Closes:** S3 (his), S4 (agent, with the verify output).

### Task 5: Greptile uninstall (spec D6) · closes S5 (his), S6 (agent)

1. **Read first (agent)**

   ```bash
   gh api orgs/$O/installations --jq '.installations[]|"\(.app_slug) \(.repository_selection)"'
   ```

   Expected: includes `greptile-apps all`.

2. **His clicks:** github.com/organizations/giaever-online-iot/settings/installations →
   greptile-apps → *Configure* → bottom: **Uninstall**. (Or *Repository access* → **Only
   select repositories** → the repos he names → *Save*.)

3. **Verify (agent)**

   ```bash
   gh api orgs/$O/installations --jq '[.installations[]|"\(.app_slug) \(.repository_selection)"]'
   ```

   Expected: `["renovate selected"]` (or `greptile-apps selected` if he limited it).

4. **Rollback (his):** reinstall from Greptile's site / the GitHub Marketplace page.

5. **Closes:** S5 (his), S6 (agent).

### Task 6: delete the expired `ZUI_REPO_WRITE_TOKEN` (spec D7) · closes S7 (his)

1. **Read first:** none possible (the REST API cannot list a user's PATs).
2. **His clicks:** github.com/settings/tokens, and the *Fine-grained tokens* tab
   (github.com/settings/personal-access-tokens) → `ZUI_REPO_WRITE_TOKEN` → **Delete**.
3. **Verify:** his eyes only: the entry is gone from both lists.
4. **Rollback:** none needed (the token had expired).
5. **Closes:** S7 (his).

---

## Group C (agent, its own go) · IRREVERSIBLE

### Task 7: delete org secret `SNAPCRAFT_SESSION_COOKIE` (spec D8, decision 4) · closes S10 · agent

**Irreversible:** the value cannot be read back or restored. The login route it served
stopped working in October 2026, and its `private` visibility already withholds it from
the two public repos that pass it.

1. **Read first**

   ```bash
   gh api orgs/$O/actions/secrets/SNAPCRAFT_SESSION_COOKIE --jq '"\(.name) \(.visibility)"'
   for r in $(gh api orgs/$O/repos --paginate --jq '.[]|select(.private)|.name'); do
     if gh api "repos/$O/$r/contents/.github/workflows" --silent 2>/dev/null
     then echo "$r HAS workflows"; else echo "$r none"; fi
   done
   ```

   Expected: `SNAPCRAFT_SESSION_COOKIE private`; `go-core none` and `ha-snap-updates none`
   (spec D8), in either order, and no other repo. A private repo with workflows: grep
   them for `SNAPCRAFT_SESSION_COOKIE`; any hit: stop and report.

2. **Write**

   ```bash
   gh secret delete SNAPCRAFT_SESSION_COOKIE --org $O
   ```

3. **Verify**

   ```bash
   gh secret list --org $O
   gh api orgs/$O/actions/secrets/SNAPCRAFT_SESSION_COOKIE --silent; echo "exit $?"
   ```

   Expected: the list holds `LAUNCHPAD_CREDENTIALS` and `SNAPCRAFT_STORE_CREDENTIALS`
   only; the GET fails with `HTTP 404` (non-zero exit).

4. **Rollback:** none. (A new value would need a cookie from a login route that no longer
   exists.)

5. **Closes:** S10.

---

## Group D (agent, its own go, later)

### Task 8: org default token read, create/approve kept on (spec D2 step B) · closes S11 · agent

**Dated follow-up.** Waits on home-assistant-snap's own change: its `auto-update.yml` must
declare `permissions: {contents: write, pull-requests: write}`. On 2026-12-10 it declares
nothing. Until then S11 is recorded as waiting on that repo; re-check monthly (first:
2027-01-10) and on any note that the repo changed.

1. **Read first**

   ```bash
   gh api orgs/$O/actions/permissions/workflow
   gh api repos/$O/home-assistant-snap/contents/.github/workflows/auto-update.yml --jq .content | base64 -d |
     python3 -c 'import sys,yaml;d=yaml.safe_load(sys.stdin);print("top",d.get("permissions"));[print(k,v.get("permissions")) for k,v in d["jobs"].items()]'
   ```

   Expected: org `write`/`true`; `auto-update.yml` shows `contents: write` and
   `pull-requests: write` at top level or on `check-and-create-pr`. Also re-run spec §2's
   sweep over every non-archived repo with workflows (the Task 2 loop, per repo, default
   branch): every job that has no declaration must need only read; a new undeclared job
   that writes: stop and report.

2. **Write**

   ```bash
   gh api -X PUT orgs/$O/actions/permissions/workflow \
     -f default_workflow_permissions=read -F can_approve_pull_request_reviews=true
   ```

3. **Verify**

   ```bash
   gh api orgs/$O/actions/permissions/workflow
   for r in $(gh api orgs/$O/repos --paginate --jq '.[]|select(.archived|not)|.name'); do
     gh api repos/$O/$r/actions/permissions/workflow --jq "\"$r \(.default_workflow_permissions) \(.can_approve_pull_request_reviews)\""
   done
   ```

   Expected: org `{"default_workflow_permissions":"read","can_approve_pull_request_reviews":true}`;
   every repo `read`; zwave-js-ui and go-core still `read false`. Then home-assistant-snap's
   next scheduled auto-update run (weekly) succeeds and, when there is an update, opens its
   PR:

   ```bash
   gh run list -R $O/home-assistant-snap --workflow auto-update.yml --limit 1 --json conclusion,createdAt
   ```

4. **Rollback**

   ```bash
   gh api -X PUT orgs/$O/actions/permissions/workflow \
     -f default_workflow_permissions=write -F can_approve_pull_request_reviews=true
   ```

   Note: the org rollback does not flip repos back; repos keep `read` until set per repo,
   which is the intended direction.

5. **Closes:** S11.

---

## Reporting

After each group: one `wishlist_report` on W-5 with the marks for the steps it closed
(evidence = the verify command and its output), and a note for anything that differed.
Deferred halves (S2's build PR, S9's Renovate merge, S11's scheduled run) are marked when
they happen, not before.
