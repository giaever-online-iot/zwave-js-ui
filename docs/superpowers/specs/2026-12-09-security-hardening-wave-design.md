# Security hardening wave (W-4) — design

- **Wish:** W-4 (Chim wishlist, zwave-js-ui), feature «Package audit».
- **Classification:** bounded. One PR of code and repo config; plus one credential rotation
  that only Joachim can do (his phone tap).
- **Origin:** the 2026-10-31 package audit (security reviewer findings audit D4, D9, D10,
  D12, D13, D15), left out of waves 1–3 by the wave-1 spec's non-goals
  (`docs/superpowers/specs/2026-11-01-audit-wave1-defects-design.md`, «Non-goals»).
- **Naming:** audit findings are written «audit D9»; this spec's own decisions are D1, D2, ….
- **Base read for this spec:** `origin/main` 8f2e3d7, plus PR #260 (audit wave 2, branch
  `feat/audit-wave2-ux`, head b3a8c4b, **open**) and PR #271 (W-11, **merged** 2026-12-09
  as e89b5a0, after the first read). Line numbers below are on main unless marked «#260».
- **Status:** spec. Nothing built.

## Intent

The audit found that the snap leaves secrets where other local accounts and other
processes can read them, and that CI runs values and code it never pins down. Each fix
is small; together they close the findings no wave covers. The one that matters most:
`settings.json` (MQTT password, S2/S0 network keys, web-UI user hashes) and the ZUI
backups beside it can be read by every local account on the host today.

Success: after this wave, on an installed snap, a non-root account can read nothing under
`/var/snap/zwave-js-ui/<current revision>/` or `/var/snap/zwave-js-ui/common/`; no backup
password lives in snap config or a process's argv; no CI `run:` script expands a
`${{ }}` expression; every action and the gum source are pinned to a commit; and the
gateway credential can manage only `zwave-js-ui`.

## Findings, verified against main + #260

| Audit | Still open? | Where (verified 2026-12-09) |
|---|---|---|
| D10 data dirs world-readable | **open** | No `chmod`/`umask` for the data dirs anywhere: `grep -rn 'chmod\|umask' src/` finds only the keyring (`src/bin/backup:227,266`) and the digest file (`src/helper/env-wrapper:77-78`). Hooks `src/hooks/install`, `post-refresh`, `configure` (main and #260) never touch modes. `snap/snapcraft.yaml` (#260) :83 `STORE_DIR: $SNAP_DATA`, :157-161 `store-dir` slot writes `$SNAP_DATA`. |
| D9 backup creds in `backup.target` | **open**; #260 only redacts one line | #260 `src/bin/backup`: :91 `redact_url` exists and is used only at :591 («Shipped … to»). The target goes into duplicity's argv at :509-510, :518-519, :530-531 and :592; printed raw in `status` (:140 `"target" "${target:-(unset)}"`) and in the restore hint (:621). #260 `src/helper/catalog`:19 types `backup.target` as plain `string`; its validator (:62) accepts `sftp://u:p@host/…`. |
| D12 `${{ }}` in `run:` | **open** | 30 expressions inside `run:` blocks (counted with a YAML walk of every step's `run`): 26 in `pr-build-snap.yml` (jobs `changes`, `ensure-track`, `build-publish`, `report`, `gate`), 4 in `release-on-merge.yml` (job `promote`). The PR-controlled ones: `needs.meta.outputs.track` (:106, :162, :249), `…archs_csv` (:252, :304), `matrix.arch` (:155, :166, …), `steps.meta.outputs.version` (release-on-merge :57); `meta` takes `version` and `platforms` from the PR's `snap/snapcraft.yaml` with no format check (pr-build-snap :65-68, release-on-merge :44-45). The Launchpad secret is inlined into script text (pr-build-snap :144). None inside a github-script `script:` (checked: 0 in both). #260 and #271 do not touch these files' `run:` blocks. |
| D13 unattenuated Candid credential | **open** | `.github/scripts/store-gateway-login.py`:33 `PERMISSIONS = [PACKAGE_MANAGE, PACKAGE_VIEW]`, :50 `client.login(permissions=…, description=…, ttl=…)`, no `packages=`. craft-store 3.4.0 (the pinned `.in`) `BaseClient.login(…, packages: Sequence[endpoints.Package] \| None = None, channels=…)` (read from the 3.4.0 sdist). |
| D15 actions by tag; gum by tag | **open** | 15 `uses:` lines, all by tag: `actions/checkout@v7` ×8, `upload-artifact@v7` ×3, `download-artifact@v8` ×2, `github-script@v9` ×2 (block-fork-prs :21, pr-build-snap :285) — #271 keeps `github-script@v9` in `block-fork-prs.yml`. gum: #260 `snap/snapcraft.yaml`:283-284 `# renovate: depName=charmbracelet/gum` / `source-tag: v0.17.0`. |
| D4 automerge with no cooldown | **open** (his call) | `renovate.json`:49-62 (node, `automerge: true`), :63-81 (`zwave-js/zwave-js-ui` major/minor/patch, `automerge: true`); neither has `minimumReleaseAge`; the pip-compile, duplicity and gum rules have `7 days`. |
| D11 passphrase on gpg argv | **fixed** (wave 1), dropped | #260 `src/bin/backup`:363, :374, :427 feed it with `--passphrase-fd 0`. |

One correction to the audit's own fix for D15: it says to add `source-commit:` **beside**
gum's `source-tag:`. craft-parts refuses that combination
(`craft_parts/sources/git_source.py` `_validate_mutually_exclusive_fields`:
`source-tag` + `source-commit` → `IncompatibleSourceOptions`), so the build would fail.
D13 below pins the commit instead of the tag.

## Goals

- Everything `$SNAP_DATA` and `$SNAP_COMMON` hold is owner-only after install, after every
  refresh and after every `snap set` (their direct children are 0700/0600; the two
  directories themselves stay as snapd made them, see D2), and files the daemon creates are
  owner-only.
- No backup password in snap config, in a process's argv, or in any printed output;
  existing installs are migrated at refresh without the user doing anything.
- No `${{ }}` inside any workflow's `run:`; values that come from the PR are validated
  before any job uses them.
- The gateway credential is limited to the `zwave-js-ui` package, and CI says whether it is.
- Every action and gum are pinned to a commit, and Renovate keeps them current.

## Non-goals

- Repository and organisation **settings** other than audit D15's two (default token,
  rulesets, secret scanning, secret visibility): W-5 owns them. W-4 owns only
  `allowed_actions` and `sha_pinning_required`, as its last step (D14).
- Audit D1's remainder: snap-config secrets (`zwave.s2-*`, `zwave.s0-legacy`, a set
  `session.secret`) stay readable by every local account through `snapctl get`. Not in
  this wish's list; recorded as a follow-up.
- `npm audit signatures` for the upstream app (audit D4's second half), the backend
  extension interface (`2026-06-12-backup-backend-extension-interface.md`) and its
  `backup.env-file` key, a navigator page for credentials.
- Revoking the old gateway credential at the store (whether Charmhub can revoke a Candid
  macaroon was not verified; see D11).

## Anti-goals

- No hook may fail because of this wave: a failing `post-refresh` or `configure` makes
  snapd undo the refresh. Every new step logs and carries on.
- No secret value in any log, message, argv or test output, ever.
- No new snap config key. The credentials file has a fixed path.
- No `chmod -R`: the wave tightens the direct children of the two directories, nothing
  deeper, and never follows a symlink.

## Constraints

- Hooks and every root command run confined. snapd's AppArmor template
  (`interfaces/apparmor/template.go` :369-375) grants write (`wl`) only to
  `/var/snap/<snap>/<current revision>/**` and `/var/snap/<snap>/common/**`; the
  `/var/snap/<snap>/` directory and **older revision directories are read-only**.
- snapd copies `$SNAP_DATA` forward on refresh; the old revision directory stays until
  snapd's retention drops it (by default after the next refresh).
- `snapctl get` is allowed for non-root callers (audit D1, verified then): anything in snap
  config is readable by every local account.
- duplicity 3.1.0 (`backend.py:435-463`, read from the sdist) takes a backend password from
  the URL first, then `BACKEND_PASSWORD`, then `FTP_PASSWORD` (deprecated; 3.2.2 warns),
  then a prompt. It URL-decodes the URL's password (`backend.py:275-276`). sftp/scp
  (`ssh_paramiko_backend.py:281`) and b2 (`b2backend.py:128`) use it; s3 (boto3) reads
  `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY` from the environment.
- `/proc/<pid>/cmdline` is readable by every local account; `/proc/<pid>/environ` is not.
- Tests: `tests/*_test.sh` run in `lint-test` (shellcheck + suites); `.github/scripts/*.test.sh`
  and `*.test.py` run in `helper-tests`. Both are required checks.

## Dependencies on other open work

- **#260 (wave 2) must merge first.** This wave edits the files #260 rewrites and calls
  its code: `redact_url` (#260 `src/bin/backup`:91), `record_last_run`/`backup.last`
  (:88-93), `validate_config`'s `backup.target` branch (#260 `src/helper/catalog`:62),
  `sanitize_config` (catalog :88-103) and its place in `post-refresh` (#260 hook :11),
  `setup_gdrive_env` (backup :493) as the model for loading credentials, and the
  `restored/<stamp>` restore hint (:621). Building on main alone would conflict with all of it.
- **#271 (W-11): merged** (e89b5a0, 2026-12-09). It added `.github/scripts/workflows.test.sh`,
  which D10 and D12 extend, and rewrote `block-fork-prs.yml`, whose `uses:` line D12 pins.
- **W-5** owns every other setting; its approved spec leaves audit D15's two settings out
  (its D9), so W-4 runs them (D14).

## Approaches considered

**Data directories (audit D10).**
(a) the hooks make what the two directories hold owner-only; (b) `umask 077` for the
daemon only; (c) both. (b) alone leaves every file that exists today as it is, and the
previous revision's copy too. (a) alone protects everything under the two directories at
once but not files the daemon writes elsewhere (`backup.dir` may point at a USB stick).
**Chosen: (c)**, (a) as the fix and (b) as one line of defence in depth (D2, D3). (a) first
meant `chmod 700` on the two directories; the device check showed confinement forbids that
(D2), so it tightens their direct children instead.

**Where backup credentials live (audit D9).**
(a) A root-only file at a fixed path, loaded by the backup command; (b) a new
`backup.env-file=<path>` key as the 2026-06-12 extension spec proposed; (c) keep the
password in the URL but hide it from argv (duplicity has no URL-from-file option).
(c) leaves it in snap config, which any local account reads. (b) adds a key and a path
check for no gain: there is one right place. **Chosen: (a)** (D5).

**gum pin (audit D15).**
(a) `source-commit` replaces `source-tag`, the tag kept in the Renovate comment;
(b) keep `source-tag` and check `git rev-parse HEAD` in an `override-pull`. (b) adds a
script to the part and still fetches by a mutable tag first. **Chosen: (a)**, enforced
by snapcraft itself (D13).

## Decisions

### D1. One PR, built on main after #260 merges; one commit per decision
Branch `feat/w4-security-hardening` from `origin/main` once #260 has merged (#271 already
has); one commit per decision below, each with its test. The plan's first task re-reads the
#260 helpers and line numbers this spec cites on the merged main, since #260 may change
before it lands. Joachim merges.
**Why:** the snap-side decisions edit #260's files and call its helpers; the CI side
extends #271's test. One PR gives one per-PR snap to check on a device; commit-per-decision
keeps the review readable and any one decision revertable.

### D2. The hooks make what `$SNAP_DATA` and `$SNAP_COMMON` hold owner-only (audit D10)
New helper `secure_data_dirs` in `src/helper/functions`: for each of `$SNAP_DATA` and
`$SNAP_COMMON` that exists, it removes group and other permissions from every **direct
child** that has any and is not a symlink:
`find "$d" -mindepth 1 -maxdepth 1 ! -type l -perm /077 -exec chmod go-rwx {} +`.
It never changes the two directories themselves. When it changed something it logs
`<dir>: <n> item(s) made owner-only` (the count only, never names); when nothing needed
changing it logs nothing; if `chmod` fails it logs `could not make the files in <dir>
owner-only — other local accounts may read settings.json` and carries on; it always
returns 0. Called:
- `install`, right after `test_default_config`;
- `post-refresh`, first, before anything else;
- `configure`, right after sourcing the libraries, **before** validation, so a rejected
  `snap set` still tightens the modes.
Direct children only, never recursive, never through a symlink.
**Why:** the first version ran `chmod 700` on the two directories, and the device check
(cabin Pi, rev 1129, 2026-12-11) showed strict confinement forbids it: AppArmor denied
every call, «operation="chmod" profile="snap.zwave-js-ui.hook.post-refresh"
name="/var/snap/zwave-js-ui/1129/" denied_mask="w"», the same for `common/` and under
`hook.configure`. A snap may write `@{SNAP_DATA}/**` and `@{SNAP_COMMON}/**` but not the
two directories, so they stay 0755 and their children were readable (`config/`, `logs/`,
`.ext-config/` 0755; `nodes.json`, the `*.jsonl` stores and `settings.json` 0644). The
children are inside the allowed paths. A child directory at 0700 makes everything below it
unreachable to other accounts, so one level is enough and nothing deeper is rewritten; a
child file at 0600 cannot be read. The protection is the same as a 0700 directory except
that other accounts can still list the top-level names (e.g. that `settings.json` exists),
not open them. Symlinks are skipped because `chmod` follows them and could change a file
outside the snap's directories. `post-refresh` runs before snapd starts the services, so
the daemon never runs a new revision with readable children; `install` covers fresh
installs before the first start; `configure` runs on every `snap set` and after every
install and refresh, so it heals a mode changed by hand. New files are private anyway for
what runs under `umask 077`: the daemon and `exec` (D3) and the root `backup` command
(sudo and the 03:00 timer; it sets the umask right after `require_root`, so
`restored/<stamp>` and `duplicity-cache` are created 0700), so this is a one-time
tightening plus healing. Every process that reads
these trees runs as root: the daemon, every hook, the `backup` timer and the root `backup`
subcommands, `logs`, `ui`. The non-root commands (`help`, `backup list-keys`/`pick-key`)
read nothing there (checked on #260: no `SNAP_DATA`/`SNAP_COMMON` use in `src/bin/help`,
and the two backup subcommands use the user's `~/.gnupg`). The one consumer of the
`store-dir` content slot, the org's `code-server` snap, says in its own description that
the plug works «only for the daemon or root user»; its daemon runs as root. Never failing
keeps the refresh safe: a denied `chmod` must not undo a refresh.

### D3. The daemon and `exec` run with `umask 077` (audit D10)
`src/helper/env-wrapper` sets `umask 077` just before its final `exec`.
**Why:** files ZUI writes outside the two directories (`backup.dir` may be any absolute
path, e.g. removable media) hold the same secrets as `settings.json`. Upstream writes its
store with Node's default mode, which the umask turns into 0600. Cost: a backup written to
a USB stick is root-only, so copying it off as a normal user needs `sudo`; the README says so.

### D4. The previous revision's copy is a documented one-time host command
The hooks cannot change `/var/snap/zwave-js-ui/<older revision>/` (read-only under
confinement, see Constraints). After the first refresh to this wave, that directory,
still 0755, holds a copy of `settings.json` until snapd removes it at the next refresh.
README («Security») gives the host command that closes it at once:
`sudo chmod 700 /var/snap/zwave-js-ui/[0-9]*/`, and the device acceptance runs it.
**Why:** this is the only exposure the snap cannot close by itself; saying so is honest,
and the host command is one line and safe to repeat.

### D5. Backend credentials live in `$SNAP_COMMON/backup.env` (audit D9)
- Path: fixed, `$SNAP_COMMON/backup.env`, owner root, mode 0600.
- Format: one `NAME=value` per line, the value is everything after the first `=` up to the
  end of the line, taken literally (no quotes, no escapes, no shell expansion); blank lines
  and lines starting with `#` are ignored. The file is **parsed, never sourced**.
- Allowed names: `BACKEND_PASSWORD`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`,
  `AWS_SESSION_TOKEN`, `AWS_DEFAULT_REGION`, `AWS_ENDPOINT_URL`. The list sits in one
  place in `src/bin/backup`. A line with another name is skipped with a log line naming the
  key (never the value).
- Loading: a new `load_backup_credentials`, beside `setup_gdrive_env`, exports the entries
  for `backup`, `restore` and `list` only (the subcommands that run duplicity), before the
  duplicity command is evaluated. If the file is not owned by the running user (root), it
  refuses to run: `ui_err`, and the timer records `failed` in `backup.last`. If its mode
  allows group or other, it `chmod 600`s it first and logs that it did.
**Why:** environment variables never reach argv, and `/proc/<pid>/environ` is root-only,
so the password leaves both snap config and the process list. Parsing rather than
sourcing means a value is never executed as root. `BACKEND_PASSWORD` rather than
`FTP_PASSWORD` because duplicity reads it first and deprecates the other. Tightening a
wrong mode (rather than refusing) keeps the 03:00 timer working; a wrong owner is not a
mistake a user makes, so it stops.

### D6. `backup set-credential <NAME>` and `unset-credential <NAME>`; `status` lists names
- `sudo zwave-js-ui.backup set-credential <NAME>`: refuses a name outside D5's list (with
  the list; `FTP_PASSWORD` gets «use BACKEND_PASSWORD»). On a terminal it asks for the value
  with `ui_input --password`; without one it reads one line from stdin, so
  `printf '%s\n' "$pw" | sudo zwave-js-ui.backup set-credential BACKEND_PASSWORD` works.
  It writes the file atomically: `mktemp` in `$SNAP_COMMON` under `umask 077`, the other
  lines copied, the name replaced or added, then `mv`.
- `sudo zwave-js-ui.backup unset-credential <NAME>`: removes that line the same way.
- `backup status` gains a row `credentials`: the names set, or `(none)`. Never values.
- Both are root subcommands (`require_root`), listed in `backup`'s usage and the README.
**Why:** without a command, users would write the file with `sudo sh -c 'echo …'`, which
puts the password in argv, the very leak this fixes. The value is prompted, as the
key-management commands already do for passphrases.

### D7. `backup.target` refuses a password
`validate_config`'s `backup.target` branch (#260 catalog :62) adds: a value matching
`^[A-Za-z][A-Za-z0-9+.-]*://[^/@]*:[^/@]+@` (a password in the authority) is rejected with
`!! backup.target must not contain a password — set the URL without it and store the
password with: sudo zwave-js-ui.backup set-credential BACKEND_PASSWORD`. This message does
**not** echo the value (the other branches' `got <value>` must not be reused here).
The catalog description becomes «Duplicity target URL, no password (see
backup set-credential)».
**Why:** the only way to keep a password out of snap config is to refuse it at `snap set`
(and in the navigator, which uses the same validator). The value is not echoed because
`snap set` errors are also kept in snapd's change log.

### D8. `post-refresh` moves an existing URL password into `backup.env`, before `sanitize_config`
New `migrate_backup_password` in `src/helper/functions`, called in `post-refresh` after
the first `test_default_config` and **before** `sanitize_config`. When `backup.target`
has a password: the snap's Python (`$SNAP/usr/bin/python3 -I`, URL read on **stdin**)
splits it with `urllib.parse` (the library duplicity parses with) into the URL without the
password and the URL-decoded password; the password is written as `BACKEND_PASSWORD` with
D6's writer; then `snapctl set backup.target=<URL without password>`; log
`backup.target: moved its password into $SNAP_COMMON/backup.env (BACKEND_PASSWORD)`.
An existing `BACKEND_PASSWORD` is replaced. If any step fails, the target is left as it
is and the failure is logged; `sanitize_config` then removes the target (D7 rejects it) and
logs that. Never returns non-zero. Idempotent: with no password in the URL it does nothing.
**Why:** after D7, `sanitize_config` would delete a target that holds a password, so the
move must come first or existing users silently lose their backups. Python and stdin
keep the password out of argv during the move. Replacing `BACKEND_PASSWORD` keeps today's
behaviour: duplicity uses the URL's password over the environment's. A failed move
leaving the target to be removed is the rare-case cost of a hook that must not fail; the
log says what happened.

### D9. Every printed target goes through `redact_url`
`backup status`'s `target` row (#260 :140) and the restore hint (#260 :621) print
`redact_url "$target"`, as the «Shipped» line already does.
**Why:** after D7 and D8 no stored target holds a password, but these are the lines users
paste into bug reports; the helper exists and costs nothing here.

### D10. No `${{ }}` in `run:`; PR-derived values validated in `meta` (audit D12)
- Every `${{ … }}` inside a `run:` block in `pr-build-snap.yml` and `release-on-merge.yml`
  (all 30, not only the PR-controlled ones) moves into the step's `env:` and the script
  reads `"$NAME"`. The Launchpad secret becomes `env: LAUNCHPAD_CREDENTIALS: ${{ secrets.… }}`
  and `printf '%s\n' "$LAUNCHPAD_CREDENTIALS" > …`. Expressions in `name:`, `if:` and
  `with:` stay (they are not shell).
- `snap-release.sh` gains `is-release-version <v>` (`yes` for `^v[0-9]+\.[0-9]+\.[0-9]+$`)
  and `is-arch-list <csv>` (`yes` when every item matches `^[a-z0-9]+$`). Both `meta`
  steps fail with `::error::` before writing `$GITHUB_OUTPUT` when either says `no`;
  `release-on-merge`'s `meta` also checks that the PR number is all digits.
- Renovate's `zwave-js-ui` regex manager (`renovate.json`:21) narrows from
  `v[^'"\n]*` to `v\d+\.\d+\.\d+`.
- `.github/scripts/workflows.test.sh` (#271) gains: no workflow has `${{` inside a step's
  `run:` or a github-script `with.script:`.
**Why:** moving all of them, not just the risky ones, gives a rule a test can enforce
(«none»), where «only safe ones» would need judgement on every future edit. Validation
in `meta` stops a malformed version before any job holding the store, gateway and
Launchpad credentials sees it; the Renovate regex stops it at the source. The checks live
in `snap-release.sh` because it is already unit-tested (`snap-release.test.sh`).

### D11. The gateway credential is minted for `zwave-js-ui` only, and CI reports its scope (audit D13)
- `store-gateway-login.py`: `client.login(permissions=PERMISSIONS, description=…,
  ttl=…, packages=[endpoints.Package("zwave-js-ui", "snap")])`. No `channels`: creating a
  track is not a channel operation. The docstring's «a scoped … token is unverified»
  becomes the verification in step S5. craft-store's `endpoints.CHARMHUB` accepts only
  `charm`/`bundle` package types and refuses `snap` locally, before any request (found in
  the build, W-4 decision 5), so the helper passes `endpoints=` a
  `dataclasses.replace` copy of `CHARMHUB` with `snap` added to `valid_package_types` — same
  URLs, `CHARMHUB` itself untouched — and an offline test runs that copy's real
  `get_token_request` with the helper's package list.
- `snap-create-track.py --check` also reads `packages` from the gateway's
  `/v1/tokens/whoami` reply: `zwave-js-ui (snap)` only → ok line `credential scoped to
  zwave-js-ui`; null or empty → a `::notice::` `credential is not limited to zwave-js-ui;
  re-mint it with store-gateway-login.py`; another package listed → `::warning::`; field
  absent → `::notice::` that the gateway did not report a scope. Annotations only, as today.
- `store-gateway-login.py --unscoped` mints today's verified, unscoped credential (no
  `packages=`), with its own test. It is the fallback if the scoped one is refused, so a
  failure needs a re-mint, not a code change.
- The rotation itself is Joachim's (step S5), **right after the PR merges** (decided by
  Joachim, 2026-12-10, W-4 decision 2: Q2 option 1).
**Why:** a leaked unscoped credential manages every snap and charm of his account for a
year; scoped, only this one. The whoami field is how CI can show the rotation happened
without printing anything secret. It is unverified that the Charmhub reply carries
`packages` (charmcraft's `whoami` prints a token's packages, which suggests it does), so
an absent field is a notice, not a failure. Unscoped is a notice, not a warning, so it does
not cry wolf on every PR if Joachim picks Q2's later option. The `--unscoped` fallback
exists because nobody has created a track with a scoped credential yet: S5 can only show
that the gateway accepts it (an existing track answers 409, and whether the gateway checks
scope before conflict is not known); the first real proof is the next PR that needs a new
track, often a Renovate minor bump. If that `ensure-track` fails with 401/403, the recovery
is S5 again with `--unscoped`.

### D12. Actions pinned to commit SHAs, kept current by Renovate (audit D15)
- Every `uses:` becomes `owner/repo@<40-hex> # vX.Y.Z`, the SHA resolved from the tag
  at build time (`gh api repos/<owner>/<repo>/commits/<tag> --jq .sha`, which dereferences
  annotated tags).
- `renovate.json` `extends` gains `helpers:pinGitHubActionDigests` (checked current in
  Renovate's docs, 2026-12-09), so Renovate updates the SHA and the comment together.
  Once pinned, Renovate proposes every minor, patch and digest move, not only majors as
  today. A `packageRule` for the `github-actions` manager groups all non-major action
  updates into one PR («GitHub Actions») on a weekly schedule (`before 6am on monday`),
  still merged by hand; majors stay separate PRs, also manual.
- `workflows.test.sh` gains: every `uses:` in every workflow is pinned to 40 hex and
  carries a `# v…` comment.
**Why:** a moved tag changes what runs next to the store credentials with no diff here.
CLAUDE.md records that Actions bumps stay manual; grouping keeps that policy without one
PR per action release, and the weekly batch keeps the pins from going stale under D14's
«SHA pinning required».
Pinning in the PR (rather than waiting for Renovate's «pin» PR) puts the change under the
same review as the rest; the preset keeps it from going stale. The comment is what lets
Renovate map the SHA back to a version.

### D13. gum is built from a commit, the tag kept for Renovate (audit D15)
`snap/snapcraft.yaml` gum part:
```yaml
    # renovate: depName=charmbracelet/gum tag=v0.17.0
    source-commit: <40-hex commit of v0.17.0>
```
(no `source-tag`). The `renovate.json` regex manager for it becomes
`# renovate: depName=(?<depName>\S+) tag=(?<currentValue>v[\d.]+)\n\s+source-commit: (?<currentDigest>[0-9a-f]{40})`
with `datasourceTemplate: github-releases` (that datasource supports digests).
`tests/packaging_test.sh` gains: gum has a 40-hex `source-commit` and no `source-tag`,
and both regex managers in `renovate.json` still match `snap/snapcraft.yaml` (the test
converts `(?<` to `(?P<` and runs the pattern with Python's `re`).
**Why:** craft-parts refuses `source-tag` with `source-commit`, so the commit must replace
the tag. A commit cannot move. The gum patch automerge rule (7 days) keeps working,
now as a value+digest update. The regex test catches a manager that silently stops
matching, the failure Renovate only logs.

### D14. W-4's last step: only GitHub-owned actions, SHA pinning required (controller's ruling)
After this PR is on main, and only on Joachim's direct go to the session that runs it,
the repository's Actions policy is tightened. Every command runs as `jmgiaever`;
`R=giaever-online-iot/zwave-js-ui`.

| # | Step | Command | Verify | Rollback |
|---|---|---|---|---|
| 0 | Read the state first; stop if it differs | `gh api repos/$R/actions/permissions` | `enabled: true, allowed_actions: all, sha_pinning_required: false` (as read 2026-12-09 by W-5); and `grep -rhoE 'uses: *[^ ]+' .github/workflows/` on main shows only `actions/…@<40 hex>` | — |
| 1 | Allow selected actions, require SHA pins | `gh api -X PUT repos/$R/actions/permissions -F enabled=true -f allowed_actions=selected -F sha_pinning_required=true` | GET → `allowed_actions: selected, sha_pinning_required: true` | `gh api -X PUT repos/$R/actions/permissions -F enabled=true -f allowed_actions=all -F sha_pinning_required=false` |
| 2 | Selected = GitHub-owned only | `gh api -X PUT repos/$R/actions/permissions/selected-actions -F github_owned_allowed=true -F verified_allowed=false` | `gh api repos/$R/actions/permissions/selected-actions` → `github_owned_allowed: true, verified_allowed: false`, no patterns | step 1's rollback (it makes the list irrelevant) |
| 3 | Live check | — | the next PR's checks (`lint-test`, `test`, `enforce-pr-policy`, and `gate` when it builds) all start and pass; a run that fails at start-up with «not allowed» or «must be pinned» means roll back step 1 at once | step 1's rollback |

Steps 1 and 2 run back to back: the selected-actions list applies only once
`allowed_actions` is `selected`.
**Why:** this is the controller's ruling (2026-12-10): W-5's spec, which Joachim has
approved, lists these two settings as out of scope (its D9 «allowed_actions /
sha_pinning_required … W-4's D15 half»), and changing an approved spec would need his
approval again; W-4's spec is not approved yet, so W-4 takes them. They run after the
merge because the setting enforces what this PR does: with it on, any unpinned `uses:`
fails at start-up. They need his direct go because they are an outward-facing settings
change. Every action used is `actions/*` (GitHub-owned), so no pattern list is needed;
Renovate is an app, not an action, so it is unaffected.

### D15. Renovate cooldown (audit D4): 3 days on the zwave-js-ui and Node rules (Q1 → option 1)
**Decided by Joachim, 2026-12-10 (W-4 decision 1: Q1 option 1).** The PR adds
`"minimumReleaseAge": "3 days"` to the node rule and to the `zwave-js/zwave-js-ui` rule in
`renovate.json`, for all update types; `automerge` and `matchUpdateTypes` stay as they are
(majors keep automerging). Each rule gets a `description` naming the cooldown and his
choice with its date. Acceptance step S9 joins.
**Why:** he chose automerge without a cooldown in #236; changing release policy is his
call, and he made it here. It is in this PR only because it is one JSON edit next to
D12/D13's.

### D16. Docs follow the code
README: a «Security» paragraph (data dirs owner-only; `sudo` to read logs/backups on the
host; D4's one-time command; credentials via `set-credential`, never in the URL). CLAUDE.md:
`secure_data_dirs`, the umask, `backup.env` and its subcommands, `migrate_backup_password`
before `sanitize_config`, the gum pin form, SHA-pinned actions, the `run:` rule; its
«`tail -f $SNAP_DATA/*.log`» fallback becomes `sudo tail -f`. `packaging_test.sh` asserts
the new README/CLAUDE.md phrases, as wave 2 does.
**Why:** CLAUDE.md is how the next session learns the rules (e.g. that the migration must
precede the sanitizer); a user who used to `tail` logs as themselves needs to know why it
now says «Permission denied».

## Testing (which suite each decision extends)

All new tests must fail on the code before the change (the plan mutation-checks each).

| Decision | Suite | What it asserts |
|---|---|---|
| D2 | `tests/hooks_test.sh` | after `install`, `post-refresh`, `configure` (and a `configure` whose validation fails): in both dirs a 644 file and a 755 dir lose group/other bits, an entry already private is untouched, entries below a child dir are untouched, the count is logged; nothing to change → nothing logged; a symlink to a file outside is not followed (its target keeps its mode); no `chmod` is attempted on the two dirs themselves (logging fixture `chmod`); a `chmod` that fails (fixture `chmod` on `PATH` exiting 1) → hook rc 0 and the «could not» line in syslog |
| D3 | `tests/env_wrapper_test.sh` | the exec'd fixture command sees `umask` `0077` |
| D5, D6, D9 | `tests/backup_test.sh` | parse: literal values incl. `=`, `#`, spaces, quotes; comments/blank lines skipped; unknown name skipped and logged by name; exported only for backup/restore/list; mode 0644 → tightened to 600 and logged; foreign owner (fixture `stat`) → refuse + `backup.last` `failed`; `set-credential` via stdin writes 0600, replaces, keeps other lines, refuses `FTP_PASSWORD` and unknown names; `unset-credential`; `status` shows names only; status row and restore hint redacted; a sentinel password never appears in stdout/stderr/syslog or in the logged duplicity command |
| D7 | `tests/catalog_test.sh` | `sftp://u:p@h/x`, `b2://id:key@bucket`, `sftp://u:p%40x@h/x` rejected, message has no value; `sftp://u@h:22/x`, `sftp://u@[::1]/x`, `file:///x`, `s3://b/p` accepted |
| D8 | `tests/hooks_test.sh` | post-refresh with `sftp://u:p%40ss@h/x` → target `sftp://u@h/x`, `backup.env` holds `BACKEND_PASSWORD=p@ss`, 0600; target **not** removed by `sanitize_config`; value absent from syslog and from the snapctl log's argv; second run no-op; write failure → rc 0, logged |
| D10 | `.github/scripts/snap-release.test.sh`, `workflows.test.sh` | `is-release-version` yes/no table (`v11.26.1` yes; `v11.26`, `11.26.1`, `v11.26.1;id`, `v11.26.1-$(x)` no); `is-arch-list`; no `${{` in any `run:`/`script:` (mutation: re-insert one) |
| D11 | `store-gateway-login.test.py`, `snap-create-track.test.py` | `login` called with `packages=[Package("zwave-js-ui","snap")]`, and without `packages` under `--unscoped`; `--check` scope lines for scoped / null / other package / absent, with the faked whoami |
| D12 | `workflows.test.sh`, `tests/packaging_test.sh` | every `uses:` 40-hex + `# v` comment (mutation: one back to `@v7`); `renovate.json` extends `helpers:pinGitHubActionDigests` and has the grouped `github-actions` rule without `automerge` |
| D13 | `tests/packaging_test.sh` | gum `source-commit` 40-hex, no `source-tag`; both Renovate regex managers match `snapcraft.yaml` |
| D15 | `tests/packaging_test.sh` | `minimumReleaseAge` `"3 days"` on both rules; `automerge` true; majors still in zwave-js-ui's `matchUpdateTypes` |
| D16 | `tests/packaging_test.sh` | README/CLAUDE.md phrases |

The plan also runs Renovate's own validator (`npx --yes --package renovate -- renovate-config-validator`)
on `renovate.json` before committing D12/D13/D15.

## Acceptance steps

- **S1 — Agent:** On the PR head, every check is green (`lint-test`, `test`,
  `enforce-pr-policy`, `gate`), and all three arches are published to
  `v<MM>/edge/pr-<N>`; quote the run and the sticky comment.
- **S2 — Agent:** On main after the merge: `bash .github/scripts/workflows.test.sh`,
  `bash tests/packaging_test.sh` and `bash tests/hooks_test.sh` pass; quote their output.
- **S3 — Agent:** Within two days of the merge, Renovate's Dependency Dashboard issue lists
  the github-actions dependencies with pinned digests and `charmbracelet/gum v0.17.0` with
  its digest, and Renovate has opened no «config error» issue; quote the issue lines.
- **S4 — Agent:** The PR's `ensure-track` «Credential health» step prints a scope line for
  the current credential (expected: the «not limited to zwave-js-ui» notice, or «did not
  report a scope»); quote it. This records what the gateway returns before S5.
- **S5 — Him (yours: his Ubuntu One sign-in on his phone):** rotate the gateway
  credential, from a checkout of main after the merge (exact commands below). Pass when
  the local `--check` prints `credential scoped to zwave-js-ui`, the existing-track create
  reports that the track exists, and the next PR's `ensure-track` shows the same scope line.
- **S6 — Him (yours: refreshes the live Z-Wave controller on his device):** on the device,
  `sudo snap refresh zwave-js-ui --channel=v<MM>/edge/pr-<N>`, then:
  `sudo find /var/snap/zwave-js-ui/current/ /var/snap/zwave-js-ui/common/ -mindepth 1
  -maxdepth 1 ! -type l -perm /077` → empty output (dotfiles included); as his normal user
  `cat /var/snap/zwave-js-ui/current/settings.json` → «Permission denied»; `sudo chmod 700 /var/snap/zwave-js-ui/[0-9]*/` (D4) and
  `stat -c '%a %n' /var/snap/zwave-js-ui/[0-9]*/` → all `700`; in the web UI: the
  page loads, the Store browser lists files, a settings change saves, «Backup now» writes a
  backup; `sudo zwave-js-ui.backup status` shows a `credentials` row.
- **S7 — Him (yours: same device session as S6):** `sudo snap set zwave-js-ui
  backup.target='sftp://u:p@127.0.0.1/x'` is refused with the `set-credential` hint and
  the message does not show `p`; if the device ships backups to a password target, after
  the refresh `snap get zwave-js-ui backup.target` has no password, `status` lists
  `BACKEND_PASSWORD`, and `sudo zwave-js-ui.backup` ships.
- **S8 — Agent (on Joachim's direct go):** after S2, run D14's steps 0–3 and quote each
  verify output; the first PR after the change starts all its checks.

S5 commands (run in a checkout of `main` after the merge; nothing here prints the credential):
```bash
python3 -m venv .venv-store
.venv-store/bin/pip install --require-hashes -r .github/scripts/requirements-store.txt
.venv-store/bin/python .github/scripts/store-gateway-login.py gateway.creds
SNAPCRAFT_GATEWAY_CREDENTIALS="$(cat gateway.creds)" .venv-store/bin/python .github/scripts/snap-create-track.py --check
TRACK="$(.github/scripts/snap-release.sh version-to-track "$(yq .version snap/snapcraft.yaml)")"
SNAPCRAFT_GATEWAY_CREDENTIALS="$(cat gateway.creds)" .venv-store/bin/python .github/scripts/snap-create-track.py zwave-js-ui "$TRACK"
gh secret set SNAPCRAFT_GATEWAY_CREDENTIALS --repo giaever-online-iot/zwave-js-ui < gateway.creds
shred -u gateway.creds
```
The third command prints a Candid link: tap it on the phone and sign in with Ubuntu One.
The sixth runs against an **existing** track, so it creates nothing; «already exists» shows
the gateway accepted the credential, though not for certain that it may create tracks (a 409
may be answered before the scope is checked). If it reports a 401/403 instead, stop before
`gh secret set`: the old secret is still in place and nothing has changed. The first PR that
needs a new track is the real test: if its `ensure-track` fails with 401/403, run these
commands again with `store-gateway-login.py --unscoped gateway.creds` and re-run that PR.
Rotation moves the credential's expiry to about a year from the day it is run, which
moves W-8's renewal reminder date with it.

Joachim picked a cooldown in Q1 (option 1), so one more step joins: **S9 — Agent:** the
first `zwave-js-ui` or Node release after the merge gets its Renovate PR no earlier than
3 days after the release's timestamp; quote both times.

## Open questions (answered by Joachim, 2026-12-10)

Both answered «Approve the spec with both recommendations»: **Q1 → option 1** (W-4
decision 1; built as D15) and **Q2 → option 1** (W-4 decision 2; S5 runs right after the
merge). The questions as asked:

**Q1. Renovate cooldown on the automerge rules that reach users (audit D4)?**
1. **(Recommended)** 3 days on the `zwave-js-ui` and Node rules, all update types;
   automerge otherwise unchanged. Every upstream release reaches users 3 days later
   (security fixes too); a poisoned release has 3 days to be noticed and pulled first.
2. 3 days, and `zwave-js-ui` majors no longer automerge (a major also moves
   `latest/stable`); majors wait for his merge.
3. 7 days, the same as the duplicity, gum and store-client rules.
4. No cooldown: keep his #236 choice; D15 builds nothing.

**Q2. When to rotate the gateway credential to the scoped one (S5)?**
1. **(Recommended)** Right after this PR merges: one phone tap; the unscoped credential
   stops being the live secret now; its expiry moves to late 2027-12.
2. At the scheduled renewal before 2027-10-25: no extra tap now; the unscoped credential
   stays live until then, and `--check` shows the notice on every PR meanwhile.

## Calls made by the spec writer (for review)

- Fixed `backup.env` path instead of a config key (D5); allowed-name list, not «any name».
- New `set-credential`/`unset-credential` subcommands (D6) rather than documenting a
  `sudo tee` recipe.
- `umask 077` for the daemon in addition to the directory modes (D3).
- All 30 `${{ }}` in `run:` move to `env:`, not only the PR-controlled ones (D10).
- Actions pinned in this PR, not by Renovate's own pin PR; non-major action updates grouped
  into one weekly PR, merged by hand, per CLAUDE.md's «Actions bumps stay manual» (D12).
  Automerging that group after 7 days on green checks, like gum's patches, is the
  alternative if he wants less to merge.
- `store-gateway-login.py --unscoped` as the fallback for a refused scoped credential (D11).
- An unscoped credential is a notice, not a warning (D11).
- A failed migration lets `sanitize_config` remove the target rather than failing the
  refresh (D8).

## Follow-ups noticed (not in this wish)

- Audit D1's remainder: `zwave.s2-*`, `zwave.s0-legacy` and a set `session.secret` stay
  readable by every local account via `snapctl get`; the help text does not say so.
- Anything that reads `/var/snap/zwave-js-ui/current/…` as a normal user on a device (e.g.
  agents' log checks on the cabin host) needs `sudo` after D2.
