# Security hardening wave (W-4) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Close the audit's open security findings: owner-only data dirs (audit D10), backup credentials out of the URL (audit D9), no `${{ }}` in CI shell (audit D12), a package-scoped gateway credential (audit D13), commit-pinned actions and gum (audit D15), and a 3-day Renovate cooldown (audit D4).

**Architecture:** Snap side: three hooks call a new `secure_data_dirs`; `env-wrapper` sets `umask 077`; backend credentials move to a root-only `$SNAP_COMMON/backup.env` that `backup` parses (never sources) and exports to duplicity, with `set-credential`/`unset-credential` subcommands, a validator that refuses a password in `backup.target`, and a `post-refresh` migration that runs before `sanitize_config`. CI side: every `${{ }}` in `run:` moves to `env:`, `meta` validates PR-derived values, actions and gum are pinned to commits, and Renovate keeps them current.

**Tech Stack:** bash (snap hooks, helpers, tests with `tests/lib/assert.sh`), yq v4, GitHub Actions YAML, Python 3 (craft-store 3.4.0, httpx, unittest), Renovate JSON.

**Spec:** `docs/superpowers/specs/2026-12-09-security-hardening-wave-design.md` (approved; Q1 → option 1, Q2 → option 1, recorded 2026-12-10). Decisions are cited as «spec D<n>»; audit findings as «audit D<n>».

**Dry run (2026-12-10, plan writer):** the code and tests of Tasks 2, 3, 5–9 and 11 were applied to a throwaway copy of #260's head (b3a8c4b) and run there: every new test fails on the old code, passes on the new code, and every mutation listed in those tasks makes its named assertion fail. Existing suites (`help`, `ui_nav`, `functions`) stayed green. The copy was then deleted; nothing of it is committed. Line numbers and helper names still get re-read on the merged main (Task 1).

## Global Constraints

- One PR, branch `feat/w4-security-hardening` from `origin/main` **after #260 (W-1, `feat/audit-wave2-ux`) has merged**; one commit per spec decision, each with its test (spec D1). Joachim merges.
- No hook may fail because of this wave: every new hook step logs and carries on; `secure_data_dirs` and `migrate_backup_password` always return 0 (spec Anti-goals).
- No secret value in any log, message, argv or test output, ever (spec Anti-goals).
- No new snap config key; the credentials file is fixed at `$SNAP_COMMON/backup.env` (spec D5).
- No `chmod -R`: only the two directories (spec D2, Anti-goals).
- `backup.env` is **parsed, never sourced**; allowed names exactly: `BACKEND_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_DEFAULT_REGION AWS_ENDPOINT_URL` (spec D5).
- No `${{` inside any workflow step's `run:` or github-script `with.script:` (spec D10).
- Every `uses:` is `owner/repo@<40-hex> # vX.Y.Z` (spec D12); gum uses `source-commit`, never `source-tag` (spec D13).
- `minimumReleaseAge: "3 days"` on the node and `zwave-js/zwave-js-ui` rules; automerge unchanged (spec D15, his Q1 answer).
- Run repo tests from this `$HOME`-side worktree, never from `/tmp` (snap yq cannot read the host's `/tmp`). Whole-suite runs go under `flock -w 3600 /tmp/claude-1000/chim-suites.lock`.
- Every new test is mutation-checked: break the code, see it FAIL, restore, see it PASS.
- S5, S6, S7 (his) and S8 (on his direct go) are acceptance steps, not tasks in this plan. S6 is the first confined check of D2 (Task 4 dropped, W-4 decision 3); its `stat` lines run first. Change no GitHub setting, no secret, nothing on his device.

## Review Focus

1. **A `backup.env` line that is not `NAME=value`** (a bare password pasted on its own line, or a name with odd characters): it is skipped and logged **without its content**, because the whole line may be the secret. Test in Task 5.
2. **A malformed `backup.target` that also holds a password** (e.g. `sftp:/u:secret@h/x`, which fails the URL-shape check before the password check is reached): the shape message must not echo the userinfo. Test in Task 7.
3. **A URL password that decodes to something `backup.env` cannot hold** (`%0A`, `%0D`, empty) during the `post-refresh` migration: no half-written file; the target stays, the hook logs and returns 0. And a password that contains `:` (`sftp://u:p:q@h/x` → `p:q`). Test in Task 8.
4. **`set-credential` with nothing to read** (empty line, closed stdin): refused, `backup.env` unchanged. Test in Task 6.
5. **A hook run where `$SNAP_COMMON` or `$SNAP_DATA` is unset or missing**: `secure_data_dirs` skips it silently with rc 0. Test in Task 2.

---

## File map

| File | Change | Task |
|---|---|---|
| `src/helper/functions` | `secure_data_dirs`; `BACKUP_CRED_NAMES`, `backup_env_file`, `backup_cred_allowed`, `_backup_env_rewrite`, `backup_env_set`, `backup_env_unset`, `backup_env_names` | 2, 5, 6 |
| `src/hooks/install`, `post-refresh`, `configure` | call `secure_data_dirs`; `post-refresh` calls `migrate_backup_password` | 2, 8 |
| `src/helper/env-wrapper` | `umask 077` before the final `exec` | 3 |
| `src/bin/backup` | `load_backup_credentials`, `cmd_set_credential`, `cmd_unset_credential`, `credentials` status row, redacted target row + restore hint | 5, 6, 9 |
| `src/helper/catalog` | `BACKUP_TARGET_PW_RE`, `backup.target` password rule + description; `BACKUP_PW_SPLIT_PY`, `migrate_backup_password` | 7, 8 |
| `.github/workflows/pr-build-snap.yml`, `release-on-merge.yml` | `${{ }}` → `env:`; `meta` validation | 10 |
| all six `.github/workflows/*.yml` | SHA-pinned `uses:` | 12 |
| `.github/scripts/snap-release.sh` (+ `.test.sh`) | `is-release-version`, `is-arch-list` | 10 |
| `.github/scripts/workflows.test.sh` | no `${{` in `run:`/`script:`; every `uses:` pinned | 10, 12 |
| `.github/scripts/store-gateway-login.py` (+ `.test.py`) | `packages=`, `--unscoped` | 11 |
| `.github/scripts/snap-create-track.py` (+ `.test.py`) | scope line from whoami | 11 |
| `renovate.json` | narrowed version regex; pin preset + grouped actions rule; gum digest manager; 3-day cooldown | 10, 12, 13, 14 |
| `snap/snapcraft.yaml` | gum `source-commit` | 13 |
| `tests/hooks_test.sh`, `env_wrapper_test.sh`, `backup_test.sh`, `catalog_test.sh`, `packaging_test.sh` | new assertions | 2–9, 12–15 |
| `README.md`, `CLAUDE.md` | Security paragraph, new rules | 15 |

**Placement deviations from the spec (for the reviewer):**
1. Spec D5 says the allowed-name list «sits in one place in `src/bin/backup`». The `post-refresh` migration (spec D8) must call the same writer, and hooks do not source `src/bin/backup`, so the list and the writer live in `src/helper/functions` (which `backup` sources). It is still one place.
2. Spec D8 puts `migrate_backup_password` in `src/helper/functions`. The plan puts it in `src/helper/catalog`, beside `sanitize_config` and the password regex it shares with the validator (spec D7), so the regex lives in one file; `catalog_test.sh` sources `catalog` alone, so the regex cannot sit in `functions`. `post-refresh` sources both files.

---

### Task 1: Branch from merged main and re-read the citations

**Files:** none changed (worktree setup only).

- [ ] **Step 1: Check the gate**

Run: `gh pr view 260 --repo giaever-online-iot/zwave-js-ui --json state,mergeCommit -q '.state+" "+(.mergeCommit.oid//"")'`
Expected: `MERGED <sha>`. If `OPEN`, stop here and report «blocked on #260» on W-4 (status `blocked`); do not build on the #260 branch.

- [ ] **Step 2: Make the build worktree**

From the main checkout (`/home/joachimmgg/Development/giaever-online-iot/zwave-js-ui`):
```bash
git fetch origin
git worktree add -b feat/w4-security-hardening .worktrees/w4-build origin/main
```
(`.worktrees/` is already ignored; check with `git check-ignore -q .worktrees/x && echo ignored`.)

- [ ] **Step 3: Re-read every #260 citation on the merged main**

In the new worktree, confirm each of these still exists and note its current line (the spec cites #260 head b3a8c4b):
```bash
grep -n '^redact_url\|^record_last_run\|^last_run_file\|^cmd_status\|"target" \|^setup_gdrive_env\|duplicity restore \$(cfg target)\|^parse_sub\|^main()' src/bin/backup
grep -n 'backup.target)\|^sanitize_config\|^validate_config\|^backup.target' src/helper/catalog
grep -n 'sanitize_config\|test_default_config\|migrate_' src/hooks/post-refresh
grep -rn 'chmod\|umask' src/
grep -c 'uses:' .github/workflows/*.yml          # spec: 15 in total
for f in .github/workflows/*.yml; do printf '%s %s\n' "$f" "$(yq '.jobs[].steps[] | select(has("run")) | .run' "$f" | grep -o '\${{' | wc -l)"; done   # spec: 26 + 4
```
Expected: every name is found; the counts are 15 and 26/4. Write any line shifts or count changes into the PR description under «Spec citations re-read on main». If a helper is gone or renamed, stop and ask the controller on W-4's Q&A before going on.

- [ ] **Step 4: Baseline run**

```bash
flock -w 3600 /tmp/claude-1000/chim-suites.lock bash -c 'for t in tests/*_test.sh; do echo "== $t"; bash "$t" || exit 1; done; for t in .github/scripts/*.test.sh; do echo "== $t"; bash "$t" || exit 1; done'
shellcheck --severity=warning -x src/bin/* src/hooks/* src/helper/* tests/*.sh tests/lib/*.sh && shellcheck .github/scripts/*.sh
```
Expected: every suite ends `… passed, 0 failed` / `All … passed`; shellcheck prints nothing. Python suites need the store venv:
```bash
python3 -m venv .venv-store && .venv-store/bin/pip install -q --require-hashes -r .github/scripts/requirements-store.txt
for t in .github/scripts/*.test.py; do .venv-store/bin/python "$t" || exit 1; done
```
Expected: `OK` from each. (`.venv-store` is gitignored; check with `git check-ignore .venv-store`.)

---

### Task 2: `secure_data_dirs` in the hooks (spec D2)

**Files:**
- Modify: `src/helper/functions` (new function, appended after the existing helpers)
- Modify: `src/hooks/install`, `src/hooks/post-refresh`, `src/hooks/configure`
- Test: `tests/hooks_test.sh`

**Interfaces:**
- Produces: `secure_data_dirs` (no args, always rc 0), used by the three hooks.

- [ ] **Step 1: Write the failing tests** (in `tests/hooks_test.sh`, before its final `finish`)

```bash
# D2: the hooks make SNAP_DATA and SNAP_COMMON owner-only (never recursive; never fail)
loosen() { /usr/bin/chmod 755 "$SNAP_DATA" "$SNAP_COMMON"; }   # absolute: M5 puts a failing chmod on PATH
modes()  { stat -c '%a' "$SNAP_DATA" "$SNAP_COMMON" | paste -sd' '; }
for h in install post-refresh configure; do
    reset_state "${VALID[@]}"; loosen; run_hook "$h"; assert_status "$?" 0 "M1: $h rc 0"
    assert_eq "$(modes)" "700 700" "M1: $h -> both dirs 700"
    assert_contains "$(cat "$LOGGER_LOG")" "$SNAP_DATA: now owner-only" "M1: $h logs the change"
done
reset_state "${VALID[@]}" server.port=abc; loosen; run_hook configure; assert_status "$?" 1 "M2: rejected snap set still fails"
assert_eq "$(modes)" "700 700" "M2: a rejected snap set still tightens the modes"
reset_state "${VALID[@]}"; run_hook configure   # already 700 from M2
assert_not_contains "$(cat "$LOGGER_LOG")" "owner-only" "M3: already 700 -> no log line"
mkdir -p "$SNAP_DATA/sub"; /usr/bin/chmod 755 "$SNAP_DATA/sub"; reset_state "${VALID[@]}"; loosen; run_hook configure
assert_eq "$(stat -c %a "$SNAP_DATA/sub")" "755" "M4: not recursive"
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/bin/chmod"; /usr/bin/chmod +x "$T/bin/chmod"
reset_state "${VALID[@]}"; loosen; run_hook post-refresh; assert_status "$?" 0 "M5: chmod fails -> post-refresh rc 0"
assert_contains "$(cat "$LOGGER_LOG")" "could not make $SNAP_DATA owner-only — other local accounts may read settings.json" "M5: failure logged"
reset_state "${VALID[@]}"; loosen; run_hook install; assert_status "$?" 0 "M5: chmod fails -> install rc 0 (set -e hook)"
rm -f "$T/bin/chmod"
( source "$ROOT/src/helper/functions"; SNAP_DATA="$T/missing" SNAP_COMMON="" secure_data_dirs ); assert_status "$?" 0 "M6: missing/unset dir -> rc 0"
```

- [ ] **Step 2: Run to see it fail**

Run: `bash tests/hooks_test.sh 2>&1 | grep -E 'FAIL|passed'`
Expected (dry run on #260 b3a8c4b): `FAIL` for M1 (×6), M2, M5, M6 (`secure_data_dirs: command not found`). M3 and M4 already hold today; they guard the change.

- [ ] **Step 3: Implement** — append to `src/helper/functions`:

```bash
# W-4 D2 (audit D10): make the two data directories owner-only. Directories only, never
# recursive; never fails (a failing hook makes snapd undo the refresh): a denied chmod logs.
function secure_data_dirs {
    local d
    for d in "${SNAP_DATA:-}" "${SNAP_COMMON:-}"; do
        [ -n "${d}" ] && [ -d "${d}" ] || continue
        [ "$(stat -c %a "${d}" 2>/dev/null)" = 700 ] && continue
        if chmod 700 "${d}" 2>/dev/null; then
            lprint "${d}: now owner-only"
        else
            lprint "could not make ${d} owner-only — other local accounts may read settings.json"
        fi
    done
    return 0
}
```
and call it:
- `src/hooks/install`: a new line `secure_data_dirs` right after `test_default_config`.
- `src/hooks/post-refresh`: `secure_data_dirs` as the first command after the two `source` lines (before the first `test_default_config`).
- `src/hooks/configure`: right after `source $SNAP/helper/catalog`:
  `secure_data_dirs   # before validation: a rejected snap set still tightens the modes (W-4 D2)`.
  The hook runs under `set -e`; the function returns 0 by construction (every test in it sits in an `&&`/`||` list or an `if`).

- [ ] **Step 4: Run to see it pass** — `bash tests/hooks_test.sh | tail -1` → `… passed, 0 failed` (dry run: 128 passed, with Task 8's tests present).

- [ ] **Step 5: Mutation check** (restore after each; the suite passes again):

| Mutation | Fails |
|---|---|
| replace the `secure_data_dirs` call in `configure` with `true` | M2 (and M1 configure) |
| add `; return 1` after the «could not make» `lprint` | M5 install (the `set -e` hook dies) |
| `chmod 700` → `chmod -R 700` | M4 |
| replace the `= 700 ] && continue` line with `:` | M3 |

- [ ] **Step 6: Commit**

```bash
git add src/helper/functions src/hooks/install src/hooks/post-refresh src/hooks/configure tests/hooks_test.sh
git commit -m "fix(hooks): make SNAP_DATA and SNAP_COMMON owner-only (W-4 D2, audit D10)"
```

---

### Task 3: `umask 077` for the daemon and `exec` (spec D3)

**Files:**
- Modify: `src/helper/env-wrapper` (before the final `exec "${@}"`, after the `npm` `cd` block)
- Test: `tests/env_wrapper_test.sh`

- [ ] **Step 1: Write the failing test** (before `finish`)

```bash
# D3: the daemon and exec write owner-only files
out="$( umask 022; bash "$ROOT/src/helper/env-wrapper" bash -c umask 2>/dev/null )"
assert_eq "$out" "0077" "U1: exec'd command runs under umask 077"
```

- [ ] **Step 2: Run to see it fail** — `bash tests/env_wrapper_test.sh 2>&1 | grep -E 'U1|passed'` → `FAIL … U1`, actual `0022`.

- [ ] **Step 3: Implement** — immediately before `exec "${@}"`:
```bash
# W-4 D3: files ZUI writes outside the data dirs (backup.dir may be removable media) hold
# the same secrets as settings.json.
umask 077
```

- [ ] **Step 4: Run to see it pass** — `… 0 failed` (dry run: 24 passed).

- [ ] **Step 5: Mutation check** — delete the `umask 077` line → U1 FAILs; restore.

- [ ] **Step 6: Commit**

```bash
git add src/helper/env-wrapper tests/env_wrapper_test.sh
git commit -m "fix(env-wrapper): run the daemon and exec under umask 077 (W-4 D3, audit D10)"
```

---

### Task 4: (dropped) Confinement check of D2 on a non-live machine

Dropped by the controller's ruling (W-4 decision 3, 2026-12-10): no non-live snapd host is available to agents (the laptop's LXD needs a group change, a laptop settings change not worth his go for one check; the other snapd hosts are live controllers). **S6 on Joachim's device is the first confined check of D2**, and its `stat` lines run before anything else there. D2 keeps the hooks never-fail, so a denied `chmod` only logs («could not make … owner-only») and the refresh still goes through. The task number is kept so the later task numbers stay as cited.

---

### Task 5: `backup.env` loader (spec D5)

**Files:**
- Modify: `src/helper/functions` (credential constants and helpers, appended)
- Modify: `src/bin/backup` (`load_backup_credentials` beside `setup_gdrive_env`; call in `main`)
- Test: `tests/backup_test.sh`

**Interfaces:**
- Produces (in `src/helper/functions`): `BACKUP_CRED_NAMES`, `backup_env_file`, `backup_cred_allowed <NAME>` (Task 6 and Task 8 use them).
- Produces (in `src/bin/backup`): `load_backup_credentials` → rc 0 after exporting every allowed entry (or when the file is absent); rc 1 on a foreign owner.

- [ ] **Step 1: Write the failing tests** (in `tests/backup_test.sh`, before its final `finish`)

```bash
# D5: backend credentials from $SNAP_COMMON/backup.env, parsed, never sourced
BE="$SNAP_COMMON/backup.env"
PW="p=w #x \"q\" \$(touch $SNAP_DATA/pwn) "
printf '%s\n' '# comment' '' "BACKEND_PASSWORD=$PW" 'AWS_ACCESS_KEY_ID=AKIA' \
  'NOT_ALLOWED=zzz' 'hunter2-bare-line' 'lower=SECRETLOWER' > "$BE"; chmod 600 "$BE"
printf '%s' 'AWS_DEFAULT_REGION=eu-north-1' >> "$BE"     # last line without newline
out="$( load_backup_credentials 2>&1; printf '\n[%s][%s][%s]' "$BACKEND_PASSWORD" "$AWS_ACCESS_KEY_ID" "$AWS_DEFAULT_REGION" )"
assert_contains "$out" "[$PW][AKIA][eu-north-1]" "K1: values literal (=, #, quotes, \$(), trailing space), last line without newline"
_rc=0; [ ! -e "$SNAP_DATA/pwn" ] || _rc=1; assert_status "$_rc" 0 "K1: value never executed"
assert_contains "$out" "skipped unknown name NOT_ALLOWED" "K2: unknown name logged by name"
assert_contains "$out" "skipped a line that is not NAME=value" "K3: bare line skipped"
assert_contains "$out" "skipped a line with an invalid name" "K3: odd name skipped"
assert_not_contains "$out" "hunter2" "K3: bare line content never printed"; assert_not_contains "$out" "SECRETLOWER" "K3: odd-name value never printed"
assert_not_contains "$out" "zzz" "K2: unknown value never printed"
out="$( unset NOT_ALLOWED; load_backup_credentials >/dev/null 2>&1; printf '[%s]' "${NOT_ALLOWED:-}" )"; assert_eq "$out" "[]" "K2: unknown name not exported"
chmod 644 "$BE"; out="$(load_backup_credentials 2>&1)"; assert_status "$?" 0 "K4: loose mode -> still loads"
assert_eq "$(stat -c %a "$BE")" "600" "K4: mode tightened to 600"; assert_contains "$out" "tightened its mode to 600" "K4: logged"
FOREIGN='stat() { case "$*" in *%u*) echo 4242 ;; *) command stat "$@" ;; esac; }'
out="$( eval "$FOREIGN"; load_backup_credentials 2>&1 )"; assert_status "$?" 1 "K5: foreign owner -> refuse"
rm -f "$BE"; load_backup_credentials >/dev/null 2>&1; assert_status "$?" 0 "K6: no file -> rc 0"
STUBPY="$SNAP_DATA/py"; DUPLOG="$SNAP_DATA/dup.log"
printf '#!/usr/bin/env bash\nprintf "ARGV %%s\\n" "$*" >> "%s"; printf "ENV %%s\\n" "${BACKEND_PASSWORD:-}" >> "%s"\n' "$DUPLOG" "$DUPLOG" > "$STUBPY"; chmod +x "$STUBPY"
mkdir -p "$SNAP_DATA/backups"; : > "$SNAP_DATA/backups/a.zip"
printf 'BACKEND_PASSWORD=SENTINEL-PW\n' > "$BE"; chmod 600 "$BE"
for sub in backup list; do
    : > "$DUPLOG"; ( DUP_PY="$STUBPY" SNAPCTL_backup_target='sftp://u@h/x' SNAPCTL_backup_encrypt=false main $sub ) >/dev/null 2>&1
    assert_contains "$(cat "$DUPLOG")" "ENV SENTINEL-PW" "K7: $sub exports BACKEND_PASSWORD"
    assert_not_contains "$(grep '^ARGV' "$DUPLOG")" "SENTINEL-PW" "K7: $sub keeps it out of argv"
done
( eval "$FOREIGN"; SNAPCTL_backup_target='sftp://u@h/x' main status ) >/dev/null 2>&1; assert_status "$?" 0 "K7: status does not load (or refuse) credentials"
( eval "$FOREIGN"; DUP_PY="$STUBPY" SNAPCTL_backup_target='sftp://u@h/x' SNAPCTL_backup_encrypt=false main backup ) >/dev/null 2>&1
assert_status "$?" 1 "K8: foreign owner -> backup exits 1"; assert_contains "$(cat "$(last_run_file)")" "failed" "K8: backup.last records failed"
rm -rf "$SNAP_DATA/backups" "$STUBPY" "$DUPLOG"
```
(`DUP_PY` is a global set when `backup` is sourced; a prefix assignment on the `main` call overrides it for that call, as the file's existing `SNAPCTL_*` prefixes do.)

- [ ] **Step 2: Run to see it fail** — `bash tests/backup_test.sh 2>&1 | grep -E 'FAIL|passed'` → K1–K8 FAIL (`load_backup_credentials: command not found`; K7 finds no `ENV SENTINEL-PW`).

- [ ] **Step 3: Implement**

Append to `src/helper/functions`:
```bash
# W-4 D5/D6 (audit D9): duplicity backend credentials live in a root-only file, one
# NAME=value per line, parsed (never sourced). The value never travels in argv: writers
# take it on stdin.
BACKUP_CRED_NAMES="BACKEND_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_DEFAULT_REGION AWS_ENDPOINT_URL"
function backup_env_file { printf '%s' "${SNAP_COMMON}/backup.env"; }
function backup_cred_allowed {   # <NAME> -> rc 0 iff NAME is one of BACKUP_CRED_NAMES
    [ -n "${1:-}" ] || return 1
    case " ${BACKUP_CRED_NAMES} " in *" ${1} "*) return 0 ;; esac
    return 1
}
```
In `src/bin/backup`, after `setup_gdrive_env`:
```bash
# W-4 D5: export the backend credentials in backup.env for duplicity. Parsed line by line,
# never sourced or eval'd. Never prints a value: a malformed line may be the secret itself.
load_backup_credentials() {
    local f line name mode
    f="$(backup_env_file)"
    [ -e "$f" ] || return 0
    if [ "$(stat -c %u "$f" 2>/dev/null)" != "$(id -u)" ]; then
        ui_err "$f is not owned by $(id -un) — refusing to use it (fix: sudo chown root:root $f)."
        return 1
    fi
    mode="$(stat -c %a "$f" 2>/dev/null)"
    if [[ "$mode" =~ ^[0-7]+$ ]] && (( 8#$mode & 8#077 )); then
        chmod 600 "$f" && ui_warn "backup.env: tightened its mode to 600"
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|'#'*) continue ;; esac
        case "$line" in *=*) ;; *) ui_warn "backup.env: skipped a line that is not NAME=value"; continue ;; esac
        name="${line%%=*}"
        if ! [[ "$name" =~ ^[A-Z][A-Z0-9_]*$ ]]; then ui_warn "backup.env: skipped a line with an invalid name"; continue; fi
        if ! backup_cred_allowed "$name"; then ui_warn "backup.env: skipped unknown name $name"; continue; fi
        export "$name=${line#*=}"
    done < "$f"
    return 0
}
```
In `main`, the line `case "$sub" in backup|restore|list) setup_gdrive_env || exit 1 ;; esac` becomes:
```bash
    case "$sub" in backup|restore|list)
        setup_gdrive_env || exit 1
        load_backup_credentials || { [ "$sub" = backup ] && record_last_run failed 1; exit 1; } ;;
    esac
```
`status` is deliberately not in the list: it must stay inspectable (it reads names only, Task 6).

- [ ] **Step 4: Run to see it pass** — `bash tests/backup_test.sh | tail -1` → `… 0 failed`.

- [ ] **Step 5: Mutation check** (restore after each):

| Mutation | Fails |
|---|---|
| replace the `while` loop with `set -a; source "$f"; set +a` | K1, K3 |
| `if [ "$(stat -c %u …)" != "$(id -u)" ]` → `if false` | K5, K8 |
| `if ! backup_cred_allowed "$name"` → `if false` | K2 |
| `chmod 600 "$f" && ui_warn` → `true && ui_warn` | K4 (mode stays 644) |
| `[ -e "$f" ] \|\| return 0` → `\|\| return 1` | K6 |
| add `status` to the `backup\|restore\|list` case | K7 «status does not load» |

- [ ] **Step 6: Commit**

```bash
git add src/helper/functions src/bin/backup tests/backup_test.sh
git commit -m "feat(backup): load backend credentials from a root-only backup.env (W-4 D5, audit D9)"
```

---

### Task 6: `set-credential` / `unset-credential` and the status row (spec D6)

**Files:**
- Modify: `src/helper/functions` (writer, appended after Task 5's constants)
- Modify: `src/bin/backup` (`usage`, `parse_sub`, `main`, `cmd_status`, two new commands)
- Test: `tests/backup_test.sh`

**Interfaces:**
- Consumes: `BACKUP_CRED_NAMES`, `backup_env_file`, `backup_cred_allowed` (Task 5).
- Produces: `backup_env_set <NAME>` (value = one line on stdin), `backup_env_unset <NAME>`, `backup_env_names`. Task 8's migration calls `backup_env_set BACKEND_PASSWORD`.

- [ ] **Step 1: Write the failing tests** (after Task 5's block)

```bash
# D6: set-credential / unset-credential write backup.env atomically; status lists names only
rm -f "$BE"
printf '%s\n' 'pw with = and #' | ( main set-credential BACKEND_PASSWORD ) >/dev/null 2>&1; assert_status "$?" 0 "W1: set via stdin"
assert_eq "$(cat "$BE")" "BACKEND_PASSWORD=pw with = and #" "W1: line written literally"; assert_eq "$(stat -c %a "$BE")" "600" "W1: 0600"
printf 'AKIA\n' | ( main set-credential AWS_ACCESS_KEY_ID ) >/dev/null 2>&1
printf 'NEWSENTINEL\n' | ( main set-credential BACKEND_PASSWORD ) >/dev/null 2>&1
assert_eq "$(cat "$BE")" $'AWS_ACCESS_KEY_ID=AKIA\nBACKEND_PASSWORD=NEWSENTINEL' "W2: replace keeps other lines"
out="$(printf 'x\n' | ( main set-credential FTP_PASSWORD ) 2>&1)"; assert_status "$?" 1 "W3: FTP_PASSWORD refused"; assert_contains "$out" "Use BACKEND_PASSWORD" "W3: hint"
out="$(printf 'x\n' | ( main set-credential EVIL ) 2>&1)"; assert_status "$?" 1 "W3: unknown name refused"; assert_contains "$out" "Allowed: BACKEND_PASSWORD" "W3: lists names"
assert_not_contains "$out" "EVIL" "W3: the refused name is not echoed (it may be a misplaced password)"
before="$(cat "$BE")"
printf '\n' | ( main set-credential BACKEND_PASSWORD ) >/dev/null 2>&1; assert_status "$?" 1 "W4: empty value refused"
( main set-credential BACKEND_PASSWORD ) </dev/null >/dev/null 2>&1; assert_status "$?" 1 "W4: closed stdin refused"
printf '\n' | backup_env_set BACKEND_PASSWORD; assert_status "$?" 1 "W4: the writer itself refuses an empty value (post-refresh calls it directly)"
assert_eq "$(cat "$BE")" "$before" "W4: file unchanged after refusals"
( main unset-credential AWS_ACCESS_KEY_ID ) >/dev/null 2>&1; assert_eq "$(cat "$BE")" "BACKEND_PASSWORD=NEWSENTINEL" "W5: unset removes one line"
( main unset-credential AWS_ACCESS_KEY_ID ) >/dev/null 2>&1; assert_status "$?" 0 "W5: unset of an absent name -> rc 0"
out="$(cmd_status 2>&1)"; assert_contains "$out" "BACKEND_PASSWORD" "W6: status lists the name"; assert_not_contains "$out" "NEWSENTINEL" "W6: never the value"
( mv() { return 1; }; printf 'x\n' | backup_env_set AWS_ACCESS_KEY_ID ); assert_status "$?" 1 "W7: failed rename -> rc 1"
assert_eq "$(cat "$BE")" "BACKEND_PASSWORD=NEWSENTINEL" "W7: file unchanged after a failed rename"
assert_eq "$(find "$SNAP_COMMON" -maxdepth 1 -name '.backup.env.*' | wc -l)" "0" "W7: no temp files left behind"
rm -f "$BE"; assert_contains "$(cmd_status 2>&1)" "(none)" "W6: no file -> (none)"
```
(The file's default `snapctl` stub answers nothing for `services`, so `cmd_status`'s timer row reads `unknown`; that is fine here.)

- [ ] **Step 2: Run to see it fail** — `main` prints usage (`parse_sub` rc 2) → W1–W7 FAIL.

- [ ] **Step 3: Implement**

Append to `src/helper/functions`:
```bash
function _backup_env_rewrite {   # <NAME> <set|unset>; set reads the value as one line on stdin
    local name="${1:-}" op="${2:-}" value="" f tmp
    backup_cred_allowed "${name}" || return 1
    if [ "${op}" = set ]; then
        IFS= read -r value || [ -n "${value}" ] || return 1
        [ -n "${value}" ] || return 1
        case "${value}" in *$'\r'*) return 1 ;; esac
    fi
    f="$(backup_env_file)"
    if [ "${op}" = unset ] && [ ! -e "${f}" ]; then return 0; fi
    tmp="$(mktemp "${SNAP_COMMON}/.backup.env.XXXXXX" 2>/dev/null)" || return 1
    # Subshell: its `exit 1` ends only the copy. printf is a builtin, so the value is in no argv.
    if ( if [ -e "${f}" ]; then awk -v p="${name}=" 'index($0, p) != 1' "${f}" || exit 1; fi
         if [ "${op}" = set ]; then printf '%s=%s\n' "${name}" "${value}"; fi ) > "${tmp}" 2>/dev/null \
       && chmod 600 "${tmp}" && mv -f "${tmp}" "${f}"; then
        return 0
    fi
    rm -f "${tmp}"
    return 1
}
function backup_env_set   { _backup_env_rewrite "${1:-}" set; }
function backup_env_unset { _backup_env_rewrite "${1:-}" unset; }

function backup_env_names {   # the allowed names present in backup.env, space-separated, in file order
    local f line out=""
    f="$(backup_env_file)"
    [ -r "${f}" ] || return 0
    while IFS= read -r line || [ -n "${line}" ]; do
        case "${line}" in *=*) backup_cred_allowed "${line%%=*}" && out="${out:+${out} }${line%%=*}" ;; esac
    done < "${f}"
    printf '%s' "${out}"
}
```
(`mktemp` creates the file 0600; awk copies every line not starting `NAME=`, so a replaced name moves to the end.)

In `src/bin/backup`, after `load_backup_credentials`:
```bash
# W-4 D6: the value is prompted (or one line of stdin), never an argument. The name is not
# echoed back on a refusal: a mistyped command may carry the password in its place.
cmd_set_credential() {
    local name="${1:-}" value
    if [ "$name" = FTP_PASSWORD ]; then ui_err "Use BACKEND_PASSWORD: duplicity reads it first and deprecates FTP_PASSWORD."; return 1; fi
    backup_cred_allowed "$name" || { ui_err "Unknown credential name. Allowed: $BACKUP_CRED_NAMES"; return 1; }
    if ! value="$(ui_input --password "Value for $name")" || [ -z "$value" ]; then
        ui_err "No value read — type it at the prompt or pipe it: printf '%s\n' \"\$pw\" | sudo ${SNAP_NAME}.backup set-credential $name"
        return 1
    fi
    printf '%s\n' "$value" | backup_env_set "$name" || { ui_err "Could not store $name in $(backup_env_file) (a value is one line)."; return 1; }
    ui_ok "$name stored in \$SNAP_COMMON/backup.env (root only)."
}

cmd_unset_credential() {
    local name="${1:-}"
    backup_cred_allowed "$name" || { ui_err "Unknown credential name. Allowed: $BACKUP_CRED_NAMES"; return 1; }
    backup_env_unset "$name" || { ui_err "Could not rewrite $(backup_env_file)."; return 1; }
    ui_ok "$name removed."
}
```
(`ui_input --password` reads one line of piped stdin when there is no terminal, and gum's prompt otherwise; neither puts the value in argv.)

Dispatch and usage, in `src/bin/backup`:
- `usage`: the first line's list gains ` | set-credential <NAME> | unset-credential <NAME>` before `]`; after the `export-key` line add
  ```
    set-credential <NAME>    store a backend credential (prompted, or one line on stdin) in a root-only file (sudo)
    unset-credential <NAME>  remove it (sudo)
  ```
- `parse_sub`: after `export-key) echo export-key ;;` add `set-credential)   echo set-credential ;;` and `unset-credential) echo unset-credential ;;`.
- `main`'s final `case`: after `export-key) cmd_export_key ;;` add `set-credential)   cmd_set_credential "${2:-}" ;;` and `unset-credential) cmd_unset_credential "${2:-}" ;;` (both run after `require_root`).
- `cmd_status`: after the `"target"` row add
  `        "credentials"                "$(n="$(backup_env_names)"; printf '%s' "${n:-(none)}")" \`

- [ ] **Step 4: Run to see it pass** — `… 0 failed` (dry run: backup 205 passed with Tasks 5, 6, 9).

- [ ] **Step 5: Mutation check** (restore after each):

| Mutation | Fails |
|---|---|
| write with `>> "${f}"` instead of the temp-file copy + `mv` | W2 |
| delete `[ -n "${value}" ] \|\| return 1` in the writer | W4 «the writer itself refuses» (the command's own check still passes the `main` cases) |
| status row prints `$(cat "$(backup_env_file)")` | W6 «never the value» |
| awk filter `'index($0, p) != 1'` → `'1'` (unset removes nothing) | W5 |
| delete the `rm -f "${tmp}"` before the final `return 1` | W7 «no temp files» |
| the unknown-name message says `Unknown credential $name` | W3 «not echoed» |

- [ ] **Step 6: Commit**

```bash
git add src/helper/functions src/bin/backup tests/backup_test.sh
git commit -m "feat(backup): set-credential/unset-credential and a credentials status row (W-4 D6, audit D9)"
```

---

### Task 7: `backup.target` refuses a password (spec D7)

**Files:**
- Modify: `src/helper/catalog` (a regex constant, `validate_config`'s `backup.target` branch, the row's description)
- Test: `tests/catalog_test.sh`

**Interfaces:**
- Produces: `BACKUP_TARGET_PW_RE` in `src/helper/catalog` (Task 8's migration uses it).

- [ ] **Step 1: Write the failing tests** (before `finish`)

```bash
# D7: a password in backup.target is refused, and never echoed
for v in 'sftp://u:SENTINEL@h/x' 'b2://id:SENTINEL@bucket' 'sftp://u:SENT%40INEL@h/x' 'sftp://u:SENTINEL@x@h/x'; do
    out="$(validate_config backup.target "$v" 2>&1)"; assert_status "$?" 1 "T1: $v rejected"
    assert_contains "$out" "must not contain a password" "T1: $v message"; assert_not_contains "$out" "SENT" "T1: $v not echoed"
done
for v in 'sftp://u@h:22/x' 'sftp://u@[::1]/x' 'file:///x' 's3://b/p' 'gdrive://svc@proj.iam.gserviceaccount.com/f?myDriveFolderID=root'; do
    validate_config backup.target "$v" 2>/dev/null; assert_status "$?" 0 "T2: $v accepted"
done
out="$(validate_config backup.target 'sftp:/u:SENTINEL@h/x' 2>&1)"; assert_status "$?" 1 "T3: malformed URL with a password rejected"
assert_not_contains "$out" "SENTINEL" "T3: malformed URL's userinfo not echoed"
assert_eq "$(catalog_field backup.target 4)" "Duplicity target URL, no password (see backup set-credential)" "T4: description"
```

- [ ] **Step 2: Run to see it fail** — `bash tests/catalog_test.sh 2>&1 | grep -E 'T[0-9]|passed'` → T1 (×8), T3, T4 FAIL; T2 holds today and guards the change.

- [ ] **Step 3: Implement** in `src/helper/catalog`:

Above `validate_config`:
```bash
# A password in a URL's authority (scheme://user:PASSWORD@host…). W-4 D7/D8.
BACKUP_TARGET_PW_RE='^[A-Za-z][A-Za-z0-9+.-]*://[^/@]*:[^/@]+@'
```
The `backup.target)` branch becomes:
```bash
		backup.target)
			# W-4 D7: a password in the authority is refused, and the value is never echoed
			# (snap set errors stay in snapd's change log).
			if [[ "$val" =~ $BACKUP_TARGET_PW_RE ]]; then
				echo "!! $key must not contain a password — set the URL without it and store the password with: sudo ${SNAP_NAME:-zwave-js-ui}.backup set-credential BACKEND_PASSWORD" >&2
				return 1
			fi
			local shown="$val"
			case "$val" in *@*) shown="<redacted>@${val##*@}" ;; esac
			[[ "$val" =~ ^[A-Za-z][A-Za-z0-9+.-]*://.+ ]] || { echo "!! $key must be a duplicity URL like sftp://user@nas/zui, s3://bucket/path or file:///mnt/usb/zui, got $shown" >&2; return 1; }
			;;
```
The catalog row's description becomes `Duplicity target URL, no password (see backup set-credential)`.

- [ ] **Step 4: Run to see it pass**, plus `bash tests/help_test.sh && bash tests/ui_nav_test.sh` (they render the catalog; both passed unchanged in the dry run) → `… 0 failed`.

- [ ] **Step 5: Mutation check** (restore after each):

| Mutation | Fails |
|---|---|
| `if [[ "$val" =~ $BACKUP_TARGET_PW_RE ]]` → `if false` | T1 |
| revert the shape message to `got $val` | T3 |
| `BACKUP_TARGET_PW_RE='^[A-Za-z][A-Za-z0-9+.-]*://[^/]*@'` (any userinfo) | T2 (`sftp://u@h:22/x` refused) |

- [ ] **Step 6: Commit**

```bash
git add src/helper/catalog tests/catalog_test.sh
git commit -m "fix(catalog): refuse a password in backup.target, never echo it (W-4 D7, audit D9)"
```

---

### Task 8: `post-refresh` moves an existing URL password (spec D8)

**Files:**
- Modify: `src/helper/catalog` (`BACKUP_PW_SPLIT_PY`, `migrate_backup_password`, beside `sanitize_config`)
- Modify: `src/hooks/post-refresh`
- Test: `tests/hooks_test.sh`

**Interfaces:**
- Consumes: `BACKUP_TARGET_PW_RE` (Task 7, same file), `backup_env_set` (Task 6), `lprint`.
- Produces: `migrate_backup_password` (no args, always rc 0).

**Placement:** spec D8 names `src/helper/functions`; the plan puts the function in `src/helper/catalog`, beside `sanitize_config` and the regex it shares with the validator, so that regex lives in one file. `catalog_test.sh` sources `catalog` alone, so the regex cannot live in `functions`. `post-refresh` sources both files, as it does for `sanitize_config`.

- [ ] **Step 1: Write the failing tests** (in `tests/hooks_test.sh`, after Task 2's block)

The hooks run with `SNAP=$ROOT/src`, which has no `usr/bin/python3`; these runs get a SNAP that does:
```bash
# D8: post-refresh moves a URL password into backup.env before sanitize_config
FS="$T/snap"; mkdir -p "$FS/usr/bin"; ln -sfn "$ROOT/src/helper" "$FS/helper"; ln -sf "$(command -v python3)" "$FS/usr/bin/python3"
BE="$SNAP_COMMON/backup.env"
rm -f "$BE"; reset_state "${VALID[@]}" 'backup.target=sftp://u:p%40SENT:x@h/x'; SNAP="$FS" run_hook post-refresh; assert_status "$?" 0 "B1: rc 0"
assert_eq "$(cat "$SNAPCTL_STATE/backup.target")" "sftp://u@h/x" "B1: target without the password, kept (not sanitized away)"
assert_eq "$(cat "$BE")" "BACKEND_PASSWORD=p@SENT:x" "B1: decoded password (with :) stored"; assert_eq "$(stat -c %a "$BE")" "600" "B1: 0600"
assert_not_contains "$(cat "$LOGGER_LOG" "$SNAPCTL_LOG" "$T/stdout" "$T/stderr")" "SENT" "B1: never in syslog, snapctl argv or output"
assert_contains "$(cat "$LOGGER_LOG")" "moved its password into" "B1: logged"
: > "$SNAPCTL_LOG"; : > "$LOGGER_LOG"; SNAP="$FS" run_hook post-refresh
assert_not_contains "$(cat "$LOGGER_LOG")" "backup.target:" "B2: second run is a no-op (no moved/could-not line)"; assert_eq "$(cat "$BE")" "BACKEND_PASSWORD=p@SENT:x" "B2: file unchanged"
printf 'BACKEND_PASSWORD=old\nAWS_DEFAULT_REGION=eu\n' > "$BE"; chmod 600 "$BE"
reset_state "${VALID[@]}" 'backup.target=sftp://u:new@h/x'; SNAP="$FS" run_hook post-refresh
assert_eq "$(cat "$BE")" $'AWS_DEFAULT_REGION=eu\nBACKEND_PASSWORD=new' "B3: existing BACKEND_PASSWORD replaced, other lines kept"
rm -f "$BE"; reset_state "${VALID[@]}" 'backup.target=sftp://u:SENT%0Aline@h/x'; SNAP="$FS" run_hook post-refresh; assert_status "$?" 0 "B4: newline password -> rc 0"
_rc=0; [ ! -e "$BE" ] || _rc=1; assert_status "$_rc" 0 "B4: no backup.env written"
assert_contains "$(cat "$LOGGER_LOG")" "could not move its password" "B4: logged"; assert_contains "$(cat "$LOGGER_LOG")" "backup.target: removed invalid value" "B4: sanitize_config then removes the target"
assert_not_contains "$(cat "$LOGGER_LOG" "$SNAPCTL_LOG")" "SENT" "B4: never logged"
rm -f "$BE"; printf '#!/usr/bin/env bash\nexit 1\n' > "$T/bin/mktemp"; chmod +x "$T/bin/mktemp"   # the writer's temp file cannot be made
reset_state "${VALID[@]}" 'backup.target=sftp://u:SENT@h/x'; SNAP="$FS" run_hook post-refresh; assert_status "$?" 0 "B5: write failure -> rc 0"
rm -f "$T/bin/mktemp"; assert_contains "$(cat "$LOGGER_LOG")" "could not move its password" "B5: logged"
assert_eq "$(grep -c '^set backup.target' "$SNAPCTL_LOG")" "0" "B5: target not rewritten when the password was not stored"
reset_state "${VALID[@]}" 'backup.target=sftp://u@h/x'; SNAP="$FS" run_hook post-refresh; assert_eq "$(cat "$SNAPCTL_STATE/backup.target")" "sftp://u@h/x" "B6: no password -> untouched"
assert_not_contains "$(cat "$LOGGER_LOG")" "backup.target:" "B6: and nothing logged"
```
(B5 injects the write failure with a failing `mktemp` on `PATH`. A failed `chmod` cannot do it: `secure_data_dirs` runs first and would re-open the directory. No other post-refresh step calls `mktemp`; checked on #260's `functions`/`catalog`. B5's `grep -c '^set backup.target'`: the fixture logs `unset backup.target` when `sanitize_config` removes the target, which a substring check would match.)

- [ ] **Step 2: Run to see it fail** — `bash tests/hooks_test.sh 2>&1 | grep -E 'B[0-9]|passed'` → B1 (×4), B2, B3, B4 (×2), B5 FAIL (the target is removed by `sanitize_config`, no file). B6 holds today.

- [ ] **Step 3: Implement** in `src/helper/catalog`, after `sanitize_config`:
```bash
# W-4 D8: split a URL read on stdin into "<URL without the password>\n<decoded password>".
# rc 3: no password; rc 4: a password backup.env cannot hold (empty, CR or LF). urllib.parse
# is what duplicity parses the URL with.
BACKUP_PW_SPLIT_PY='import sys, urllib.parse as u
p = u.urlsplit(sys.stdin.readline().rstrip("\n"))
if p.password is None: sys.exit(3)
pw = u.unquote(p.password)
if not pw or "\n" in pw or "\r" in pw: sys.exit(4)
userinfo, _, host = p.netloc.rpartition("@")
user = userinfo.partition(":")[0]
print(u.urlunsplit((p.scheme, (user + "@" if user else "") + host, p.path, p.query, p.fragment)))
print(pw)'

migrate_backup_password() {   # post-refresh, BEFORE sanitize_config (D7 would make it delete the target)
	# Moves a backup.target password into backup.env as BACKEND_PASSWORD. Never fails the hook;
	# the password is never in argv or a log: the URL reaches python on stdin, the password
	# comes back on stdout and reaches backup_env_set on stdin (printf is a builtin). Python's
	# stderr goes to /dev/null: a traceback could quote the input line.
	local target out rc
	target="$(snapctl get backup.target 2>/dev/null)"
	[[ "$target" =~ $BACKUP_TARGET_PW_RE ]] || return 0
	out="$(printf '%s\n' "$target" | "$SNAP/usr/bin/python3" -I -c "$BACKUP_PW_SPLIT_PY" 2>/dev/null)"
	rc=$?
	if [ "$rc" -eq 0 ] && [ "$out" != "${out#*$'\n'}" ] \
		&& printf '%s\n' "${out#*$'\n'}" | backup_env_set BACKEND_PASSWORD \
		&& snapctl set "backup.target=${out%%$'\n'*}"; then
		lprint "backup.target: moved its password into \$SNAP_COMMON/backup.env (BACKEND_PASSWORD)"
	else
		lprint "backup.target: could not move its password into backup.env; the target is left as it is"
	fi
	return 0
}
```
How the pieces keep the secret out of argv: `printf` is a bash builtin (no process, no argv); python's argv holds only `-I -c <the script>`; `$(…)` captures stdout into a local; line 1 (`${out%%$'\n'*}`) is the URL without the password, the only value that reaches `snapctl`'s argv; line 2 (`${out#*$'\n'}`) is the password, piped by the builtin into `backup_env_set`. `$rc` is the pipeline's last command, python. The password is stored **before** the target is rewritten, so a failed write leaves the target as it was.

`src/hooks/post-refresh` becomes, from the top: `secure_data_dirs`, `test_default_config`, `migrate_backup_password`, then the existing comment, `sanitize_config`, `test_default_config`, … (rest unchanged).

- [ ] **Step 4: Run to see it pass** — `… 0 failed` (dry run: hooks 128 passed with Task 2's tests).

- [ ] **Step 5: Mutation check** (restore after each):

| Mutation | Fails |
|---|---|
| move the call after `sanitize_config` | B1 (target gone) |
| Python: `if not pw: sys.exit(4)` (drop the CR/LF refusal) | B4 |
| `snapctl set` before `backup_env_set` | B5 (target rewritten though the password was not stored) |
| guard `[[ … =~ $BACKUP_TARGET_PW_RE ]]` → `[ -n "$target" ]` | B2, B6 (a «could not move» line on a target without a password) |
| awk filter in `_backup_env_rewrite` → `'0'` (drops the other lines) | B3 |

- [ ] **Step 6: Commit**

```bash
git add src/helper/catalog src/hooks/post-refresh tests/hooks_test.sh
git commit -m "feat(post-refresh): move a backup.target password into backup.env before sanitize_config (W-4 D8, audit D9)"
```

---

### Task 9: Every printed target goes through `redact_url` (spec D9)

**Files:**
- Modify: `src/bin/backup` (`cmd_status`'s `target` row; the restore hint in `main`)
- Test: `tests/backup_test.sh`

- [ ] **Step 1: Write the failing tests** (after Task 6's block)

```bash
# D9: status and the restore hint print the target redacted
out="$(SNAPCTL_backup_target='sftp://u:SENTINEL@h/x' cmd_status 2>&1)"
assert_contains "$out" "sftp://<redacted>@h/x" "R1: status target redacted"; assert_not_contains "$out" "SENTINEL" "R1: no password"
out="$( ensure_agent() { return 1; }; SNAPCTL_backup_target='sftp://u:SENTINEL@h/x' SNAPCTL_backup_encrypt_key=F0F0 main restore --into "$SNAP_DATA/r1" 2>&1 )"
assert_contains "$out" "duplicity restore sftp://<redacted>@h/x <dest-dir>" "R2: restore hint redacted"; assert_not_contains "$out" "SENTINEL" "R2: no password"
```

- [ ] **Step 2: Run to see it fail** → R1, R2 FAIL (raw target printed).

- [ ] **Step 3: Implement**
- `cmd_status`: `"target" "${target:-(unset)}" \` becomes
  `        "target"                     "$(if [ -n "$target" ]; then redact_url "$target"; else printf '(unset)'; fi)" \`
- restore hint: `ui_print "  duplicity restore $(cfg target) <dest-dir> …"` becomes `ui_print "  duplicity restore $(redact_url "$(cfg target)") <dest-dir> …"` (the rest of the line unchanged).

- [ ] **Step 4: Run to see it pass** — `… 0 failed`.

- [ ] **Step 5: Mutation check** — revert the status row → R1 FAILs; revert the hint → R2 FAILs. Restore.

- [ ] **Step 6: Commit**

```bash
git add src/bin/backup tests/backup_test.sh
git commit -m "fix(backup): redact the target in status and the restore hint (W-4 D9, audit D9)"
```

---

### Task 10: No `${{ }}` in `run:`; `meta` validates PR values (spec D10, audit D12)

**Files:**
- Modify: `.github/scripts/snap-release.sh`, `.github/scripts/snap-release.test.sh`
- Modify: `.github/workflows/pr-build-snap.yml`, `.github/workflows/release-on-merge.yml`
- Modify: `.github/scripts/workflows.test.sh`
- Modify: `renovate.json` (customManagers[0] matchStrings)

**Interfaces:**
- Produces: `snap-release.sh is-release-version <v>` → `yes` iff `^v[0-9]+\.[0-9]+\.[0-9]+$`, else `no`; `snap-release.sh is-arch-list <csv>` → `yes` iff non-empty and every comma-separated item matches `^[a-z0-9]+$`, else `no`. Both exit 0.

- [ ] **Step 1: Write the failing tests**

`snap-release.test.sh` (before `exit "$fail"`):
```bash
for v in v11.26.1 v0.0.0 v12.10.300; do check "is-release-version $v" yes "$("$SR" is-release-version "$v")"; done
for v in v11.26 11.26.1 'v11.26.1;id' 'v11.26.1-$(x)' 'v11.26.1 ' '' $'v1.2.3\nv1.2.4'; do check "is-release-version [$v]" no "$("$SR" is-release-version "$v")"; done
check "is-arch-list ok"     yes "$("$SR" is-arch-list amd64,arm64,armhf)"
for a in '' 'amd64,' 'amd64,ARM64' 'amd64;id' 'amd64,arm 64' '$(x)'; do check "is-arch-list [$a]" no "$("$SR" is-arch-list "$a")"; done
```
`workflows.test.sh` (before the final summary; a `${{` in `name:`, `if:`, `with:` (other than `script`) and `env:` stays allowed):
```bash
# 3. No ${{ }} expression inside shell or github-script code: values reach scripts via env: (W-4 D10, audit D12).
offenders=""
for f in "$WF"/*.yml "$WF"/*.yaml; do
  [ -e "$f" ] || continue
  n="$( { yq '.jobs[].steps[] | select(has("run")) | .run' "$f"; yq '.jobs[].steps[] | select(.with.script != null) | .with.script' "$f"; } | grep -c '\${{' )"
  [ "$n" = 0 ] || offenders="$offenders $(basename "$f"):$n"
done
check "no \${{ }} inside run: or with.script:" "" "${offenders# }"
```

- [ ] **Step 2: Run to see it fail**

Run: `bash .github/scripts/snap-release.test.sh | grep -c FAIL; bash .github/scripts/workflows.test.sh | grep FAIL`
Expected: the new snap-release checks FAIL (`unknown subcommand`); workflows: `FAIL - no ${{ }} inside run: …` with `actual: [pr-build-snap.yml:26 release-on-merge.yml:4]`.

- [ ] **Step 3: Implement the two subcommands** in `snap-release.sh` (two `case` arms; `[[ =~ ]]` with the patterns above; reject any value containing a newline).

- [ ] **Step 4: Move every expression to `env:`**

Step-level `env:` names (the script then reads `"$NAME"`; delete the `X="${{ … }}"` assignment lines and use the env var directly):

| Workflow / job / step | env: entries |
|---|---|
| pr-build `changes` / Detect build-affecting changes | `EVENT_NAME: ${{ github.event_name }}`, `BASE_SHA: ${{ github.event.pull_request.base.sha }}` |
| `ensure-track` / Ensure version track exists | `TRACK: ${{ needs.meta.outputs.track }}` |
| `build-publish` / Configure Launchpad credentials | `LAUNCHPAD_CREDENTIALS: ${{ secrets.LAUNCHPAD_CREDENTIALS }}` → `printf '%s\n' "$LAUNCHPAD_CREDENTIALS" > …` |
| `build-publish` / Remote-build | `ARCH: ${{ matrix.arch }}` → `run: .github/scripts/remote-build.sh "$ARCH"` |
| `build-publish` / Publish | `TRACK`, `PR: ${{ github.event.pull_request.number }}`, `ARCH` |
| `build-publish` / Mark published | `ARCH` |
| `build-publish` / Capture snapcraft log on failure | `ARCH` |
| `build-publish` / Require this arch to have published | `ARCH`, `SNAPS: ${{ steps.build.outputs.snaps }}`, `PUBLISH_OUTCOME: ${{ steps.publish.outcome }}` |
| `report` / Render comment + completeness | `TRACK`, `PR`, `WANTED: ${{ needs.meta.outputs.archs_csv }}`, `ENSURE_TRACK_RESULT: ${{ needs.ensure-track.result }}` |
| `report` / Fail if any wanted arch is unpublished | `MISSING: ${{ steps.r.outputs.missing }}`, `WANTED` |
| `gate` / Require a published build | `EVENT_NAME`, `BUILD: ${{ needs.changes.outputs.build }}`, `REPORT_RESULT: ${{ needs.report.result }}` |
| release-on-merge `promote` / Resolve version / track | `PR_NUMBER: ${{ github.event.pull_request.number }}` |
| release-on-merge `promote` / Promote PR revisions | `V: ${{ steps.meta.outputs.version }}`, `TRACK: ${{ steps.meta.outputs.track }}`, `PR: ${{ steps.meta.outputs.pr }}` |

That is all 30. `name:`, `if:` and `with:` expressions stay.

- [ ] **Step 5: Validate in both `meta` steps**

In pr-build `meta`, after `ARCHS_CSV=…` and before the `>> "$GITHUB_OUTPUT"` block:
```bash
SR=.github/scripts/snap-release.sh
[ "$("$SR" is-release-version "$V")" = yes ] || { echo "::error::snap/snapcraft.yaml version must look like v1.2.3 (refusing to build)."; exit 1; }
[ "$("$SR" is-arch-list "$ARCHS_CSV")" = yes ] || { echo "::error::snap/snapcraft.yaml platforms must be lower-case architecture names (refusing to build)."; exit 1; }
```
In release-on-merge `meta`, the same version check, plus `[[ "$PR_NUMBER" =~ ^[0-9]+$ ]] || { echo "::error::the PR number is not a number."; exit 1; }`. The messages never echo the value (it could carry a workflow command).

- [ ] **Step 6: Narrow Renovate's version regex** — `renovate.json` customManagers[0] `matchStrings[0]` becomes `"version: +?['\"]?(?<currentValue>v\\d+\\.\\d+\\.\\d+)['\"]?"`.

- [ ] **Step 7: Run to see it pass**

```bash
bash .github/scripts/snap-release.test.sh | grep -c FAIL     # 0
bash .github/scripts/workflows.test.sh | tail -1             # All workflow tests passed.
for f in .github/workflows/*.yml; do yq '.' "$f" >/dev/null || echo "BROKEN $f"; done   # nothing
shellcheck .github/scripts/*.sh                              # nothing
```
A missed rename (a script reading `$TRACK` in a step without `TRACK:` in its `env:`) is only caught by the PR run itself (S1): before committing, re-read each changed step and tick its env names against the table.

- [ ] **Step 8: Mutation check** — put `TRACK="${{ needs.meta.outputs.track }}"` back into one `run:` → workflows check 3 FAILs; make `is-release-version` accept `v[0-9.]+` → the `v11.26` row FAILs. Restore.

- [ ] **Step 9: Commit**

```bash
git add .github/scripts/snap-release.sh .github/scripts/snap-release.test.sh .github/scripts/workflows.test.sh .github/workflows/pr-build-snap.yml .github/workflows/release-on-merge.yml renovate.json
git commit -m "ci: no \${{ }} in run:, validate PR-derived version/archs in meta (W-4 D10, audit D12)"
```

---

### Task 11: Package-scoped gateway credential and a scope line in `--check` (spec D11, audit D13)

**Files:**
- Modify: `.github/scripts/store-gateway-login.py`, `.github/scripts/store-gateway-login.test.py`
- Modify: `.github/scripts/snap-create-track.py`, `.github/scripts/snap-create-track.test.py`

**Interfaces:**
- `store-gateway-login.py`: `login(unscoped: bool = False) -> str`; CLI `store-gateway-login.py [--unscoped] <out-file>`.
- `snap-create-track.py`: `scope_status(payload: object) -> tuple[str, str]`; `whoami(token) -> list[tuple[str, str]]` (was one tuple); `check` reports each entry. `report` already sends every non-`ok` level through `annotate`, so `notice` needs no new code there.

- [ ] **Step 1: Write the failing tests**

`store-gateway-login.test.py`: in `test_login_reproduces_verified_parameters_and_writes_0600`, the expected `calls["login"]` dict gains
`"packages": [sgl.endpoints.Package(package_name="zwave-js-ui", package_type="snap")],` after `"ttl": 31536000,` (craft-store 3.4.0's `Package` compares by value; checked). New tests in `LoginHelperTest`:
```python
    def test_unscoped_flag_drops_packages(self):
        calls = {}
        with tempfile.TemporaryDirectory() as d:
            out, err = io.StringIO(), io.StringIO()
            with mock.patch.object(sgl, "StoreClient", fake_client(calls)), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                code = sgl.main(["store-gateway-login.py", "--unscoped", os.path.join(d, "g.creds")])
        self.assertEqual(code, 0)
        self.assertNotIn("packages", calls["login"])
        self.assertEqual(calls["login"]["permissions"], ["package-manage", "package-view"])

    def test_usage_names_the_flag(self):
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            self.assertEqual(sgl.main(["store-gateway-login.py", "--bogus", "x"]), 2)
            self.assertEqual(sgl.main(["store-gateway-login.py", "--unscopd"]), 2)  # a typo is not a file name
        self.assertIn("usage: store-gateway-login.py [--unscoped] <out-file>", err.getvalue())
```
`snap-create-track.test.py`, in `CheckTest`:
```python
    def test_check_scope_lines(self):
        cases = [
            ({"account": {"username": "g"}, "packages": [{"type": "snap", "name": "zwave-js-ui"}]}, "credential scoped to zwave-js-ui"),
            ({"account": {"username": "g"}, "packages": None}, "::notice::credential is not limited to zwave-js-ui"),
            ({"account": {"username": "g"}, "packages": []}, "::notice::credential is not limited to zwave-js-ui"),
            ({"account": {"username": "g"}, "packages": [{"type": "snap", "name": "other"}]}, "::warning::credential is scoped to packages other than zwave-js-ui"),
            ({"account": {"username": "g"}, "packages": [{"type": "snap", "name": "zwave-js-ui"}, {"type": "charm", "name": "x"}]}, "::warning::credential is scoped to packages other than zwave-js-ui"),
            ({"account": {"username": "g"}}, "::notice::the gateway did not report the credential's scope"),
        ]
        for body, line in cases:
            rc, out, _ = run(argv=check_argv, whoami_resp=httpx.Response(200, json=body))
            self.assertEqual(rc, 0, out)
            self.assertIn(line, out)
            self.assertNotIn("::error::", out)
        rc, out, _ = run(argv=check_argv, whoami_resp=httpx.Response(200, json=cases[0][0]))
        self.assertNotIn("::", out)  # a scoped credential is all plain lines
```
Existing test changed on purpose (say so in the commit body): `test_check_whoami_without_username_still_ok` asserted `self.assertNotIn("::", out)`; those bodies carry no scope, which is now a notice, so it asserts:
```python
            # No scope in these bodies: a notice (W-4 D11), never a warning or an error.
            self.assertNotIn("::warning::", out)
            self.assertNotIn("::error::", out)
```
`test_check_ok_prints_plain_lines` keeps its assertions (its whoami body has no `packages` → a notice, not a warning or error).

- [ ] **Step 2: Run to see it fail**

```bash
.venv-store/bin/python .github/scripts/store-gateway-login.test.py
.venv-store/bin/python .github/scripts/snap-create-track.test.py
```
Expected: FAIL (`packages` missing; usage text; no scope lines).

- [ ] **Step 3: Implement**

`store-gateway-login.py`:
- After `TTL_SECONDS = …`: `PACKAGES = [endpoints.Package(package_name="zwave-js-ui", package_type="snap")]`
- `login`:
```python
def login(unscoped: bool = False) -> str:
    """Run the interactive Candid login; returns the base64 credential blob."""
    client = StoreClient(...)  # unchanged
    kwargs = {"permissions": PERMISSIONS, "description": DESCRIPTION, "ttl": TTL_SECONDS}
    if not unscoped:
        kwargs["packages"] = PACKAGES
    return client.login(**kwargs)
```
- `main`'s argument check becomes:
```python
    args = argv[1:]
    unscoped = args[:1] == ["--unscoped"]
    if unscoped:
        args = args[1:]
    if len(args) != 1 or args[0].startswith("-"):
        print("usage: store-gateway-login.py [--unscoped] <out-file>", file=sys.stderr)
        return 2
    path = args[0]
```
  and the write becomes `out.write(login(unscoped=unscoped))`.
- The docstring paragraph «The login parameters below reproduce … unverified against the tracks endpoint.» becomes:
```
The credential is scoped to the zwave-js-ui snap (W-4 D11): a leaked copy can manage only this
package. `--unscoped` mints the form verified against the live gateway on 2026-10-25 (same
permissions, no package scope): the fallback if the gateway refuses the scoped one for track
creation (an ensure-track that fails with 401/403 after a rotation).
```

`snap-create-track.py`: `whoami` is replaced by (the 401/403 and other-status branches keep their messages, each returned as a one-element list):
```python
SCOPE_HINT = "re-mint it with store-gateway-login.py"


def scope_status(payload: object) -> tuple[str, str]:
    """Classify the credential's package scope from the whoami reply ("ok" | "notice" | "warning", message).

    Whether Charmhub's whoami carries `packages` is unverified, so an absent field is only a notice.
    """
    if not isinstance(payload, dict) or "packages" not in payload:
        return "notice", "the gateway did not report the credential's scope"
    packages = payload["packages"]
    if not packages:
        return "notice", f"credential is not limited to zwave-js-ui; {SCOPE_HINT}"
    if isinstance(packages, list) and all(
        isinstance(p, dict) and p.get("name") == "zwave-js-ui" and p.get("type") == "snap" for p in packages
    ):
        return "ok", "credential scoped to zwave-js-ui"
    return "warning", f"credential is scoped to packages other than zwave-js-ui; {SCOPE_HINT}"


def whoami(token: str) -> list[tuple[str, str]]:
    """Ask the gateway whose credential this is and what it may touch: a list of (level, message)."""
    try:
        with httpx.Client(timeout=TIMEOUT_S) as client:
            resp = client.get(f"{GATEWAY}/v1/tokens/whoami", auth=MacaroonAuth(token))
    except httpx.HTTPError as exc:
        return [("warning", f"gateway whoami failed ({type(exc).__name__}); {NOT_VERIFIED}")]
    status = resp.status_code
    if status == 200:
        try:
            payload = resp.json()
        except ValueError:
            payload = None
        try:
            username = payload["account"]["username"]
        except (KeyError, TypeError):
            username = "?"
        # Printed as a plain line, so it must be one non-empty line of text.
        if not isinstance(username, str) or not username or "\r" in username or "\n" in username:
            username = "?"
        return [("ok", f"gateway accepts the credential (account {username})"), scope_status(payload)]
    detail = f"HTTP {status}: {error_messages(resp)}"
    if status in (401, 403):
        return [("error", f"gateway rejected {ENV_VAR} ({detail}) — {RENEW}")]
    return [("warning", f"gateway whoami failed ({detail}); {NOT_VERIFIED}")]
```
and in `check`, `report(*whoami(credential.token))` becomes
```python
    for level, message in whoami(credential.token):
        report(level, message)
```

- [ ] **Step 4: Run to see it pass** — both print `OK` (dry run: 8 and 64 tests).

- [ ] **Step 5: Mutation check** (restore after each; all caught in the dry run):

| Mutation | Fails |
|---|---|
| drop `kwargs["packages"] = PACKAGES` | `test_login_reproduces_verified_parameters_and_writes_0600` |
| `if not packages:` → `if packages == []:` (null) | `test_check_scope_lines` (null case) |
| `if not packages:` → `if packages is None:` (empty) | `test_check_scope_lines` (empty case) |
| drop `p.get("name") == "zwave-js-ui" and` (other package) | `test_check_scope_lines` (other-package cases) |
| drop `or "packages" not in payload` (absent) | the absent case and every check test whose body has no `packages` (KeyError) |
| drop `or args[0].startswith("-")` | `test_usage_names_the_flag` (`--unscopd` taken as a file name) |

- [ ] **Step 6: Commit**

```bash
git add .github/scripts/store-gateway-login.py .github/scripts/store-gateway-login.test.py .github/scripts/snap-create-track.py .github/scripts/snap-create-track.test.py
git commit -m "ci(store): mint the gateway credential for zwave-js-ui only; --check reports its scope (W-4 D11, audit D13)"
```

---

### Task 12: Actions pinned to commit SHAs; Renovate keeps them current (spec D12, audit D15)

**Files:**
- Modify: all `.github/workflows/*.yml` with a `uses:` line (15 lines on main 2026-12-10)
- Modify: `renovate.json`, `.github/scripts/workflows.test.sh`, `tests/packaging_test.sh`

- [ ] **Step 1: Write the failing tests**

`workflows.test.sh`:
```bash
# 4. Every action is pinned to a commit and names its version for Renovate (W-4 D12, audit D15).
unpinned="$(grep -hE '^\s*(- )?uses:' "$WF"/*.yml | grep -vE 'uses: [A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+$' | sed 's/^ *//' | paste -sd'|' -)"
check "every uses: is @<40-hex> # vX.Y.Z" "" "$unpinned"
```
`tests/packaging_test.sh` (before `finish`):
```bash
RJ="$ROOT/renovate.json"
assert_contains "$(yq -p json '.extends[]' "$RJ")" "helpers:pinGitHubActionDigests" "D12: pin preset"
ga="$(yq -p json -o json -I0 '.packageRules[] | select(.matchManagers[0] == "github-actions")' "$RJ")"
assert_contains "$ga" '"groupName":"GitHub Actions"' "D12: grouped actions rule"; assert_contains "$ga" '"schedule":["before 6am on monday"]' "D12: weekly"
assert_not_contains "$ga" "automerge" "D12: actions stay manual"
```

- [ ] **Step 2: Run to see it fail** — check 4 lists all 15 lines; packaging D12 asserts FAIL.

- [ ] **Step 3: Resolve the SHAs** (read-only `gh api`)

For each action and its major (`actions/checkout` v7, `actions/upload-artifact` v7, `actions/download-artifact` v8, `actions/github-script` v9 — re-read the list in Task 1 Step 3):
```bash
a=actions/checkout; m=v7
full="$(gh api "repos/$a/releases" --paginate --jq '.[].tag_name' | grep -E "^$m\.[0-9]+\.[0-9]+$" | sort -V | tail -1)"
sha_full="$(gh api "repos/$a/commits/$full" --jq .sha)"; sha_major="$(gh api "repos/$a/commits/$m" --jq .sha)"
echo "$a $m -> $full $sha_full (major tag at $sha_major)"
```
Use `$sha_full # $full`. If `sha_major` differs from `sha_full`, note it in the commit body (the major tag moved past the newest release) and still pin the release.

- [ ] **Step 4: Pin** — every `uses: actions/x@vN` → `uses: actions/x@<sha_full> # <full>`.

- [ ] **Step 5: Renovate** — `extends` becomes `["config:recommended", "helpers:pinGitHubActionDigests"]`; add the rule:
```json
{
  "description": "GitHub Actions are pinned to commit SHAs (W-4 D12). Minor, patch and digest moves come as one weekly PR, merged by hand; majors stay separate PRs, also manual.",
  "matchManagers": ["github-actions"],
  "matchUpdateTypes": ["minor", "patch", "digest"],
  "groupName": "GitHub Actions",
  "schedule": ["before 6am on monday"]
}
```

- [ ] **Step 6: Run to see it pass**

```bash
bash .github/scripts/workflows.test.sh | tail -1     # All workflow tests passed.
bash tests/packaging_test.sh | tail -1               # … 0 failed
npx --yes --package renovate -- renovate-config-validator renovate.json   # "Config validated successfully"
```

- [ ] **Step 7: Mutation check** (restore after each):

| Mutation | Fails |
|---|---|
| one `uses:` back to `@v7` | workflows check 4 |
| drop the `# vX.Y.Z` comment from one `uses:` | workflows check 4 |
| add `"automerge": true` to the github-actions rule | packaging «D12: actions stay manual» |
| delete the rule's `groupName` | packaging «D12: grouped actions rule» |
| `schedule` → `["before 6am on sunday"]` | packaging «D12: weekly» |
| drop `helpers:pinGitHubActionDigests` from `extends` | packaging «D12: pin preset» |

- [ ] **Step 8: Commit**

```bash
git add .github/workflows renovate.json .github/scripts/workflows.test.sh tests/packaging_test.sh
git commit -m "ci: pin every action to a commit SHA; Renovate groups non-major updates weekly (W-4 D12, audit D15)"
```

---

### Task 13: gum built from a commit (spec D13, audit D15)

**Files:**
- Modify: `snap/snapcraft.yaml` (gum part), `renovate.json` (customManagers[1]), `tests/packaging_test.sh`

- [ ] **Step 1: Write the failing tests**

```bash
# D13: gum pinned to a commit; every Renovate regex manager still matches snapcraft.yaml
assert_eq "$(yq '.parts.gum.source-tag // "none"' "$Y")" "none" "D13: no source-tag"
[[ "$(yq '.parts.gum.source-commit' "$Y")" =~ ^[0-9a-f]{40}$ ]]; assert_status "$?" 0 "D13: 40-hex source-commit"
out="$(python3 -I - "$RJ" "$Y" <<'PY'
import json, re, sys
cfg = json.load(open(sys.argv[1])); text = open(sys.argv[2]).read()
for m in cfg["customManagers"]:
    for s in m["matchStrings"]:
        hits = list(re.finditer(s.replace("(?<", "(?P<"), text))
        print(len(hits), sorted(hits[0].groupdict().items()) if hits else "-")
PY
)"
assert_contains "$out" "('currentValue', 'v0.17.0'), ('depName', 'charmbracelet/gum')" "D13: gum manager matches with depName/tag"
assert_contains "$out" "currentDigest" "D13: gum manager captures the digest"
assert_eq "$(printf '%s\n' "$out" | grep -c '^1 ')" "3" "D13: each of the three managers matches exactly once"
```

- [ ] **Step 2: Run to see it fail** — source-tag present; gum match lacks `currentDigest`.

- [ ] **Step 3: Implement**

`gh api repos/charmbracelet/gum/commits/v0.17.0 --jq .sha` → `<sha>`. The gum part becomes:
```yaml
    # renovate: depName=charmbracelet/gum tag=v0.17.0
    source-commit: <sha>
```
`renovate.json` customManagers[1].matchStrings[0] becomes
`"# renovate: depName=(?<depName>\\S+) tag=(?<currentValue>v[\\d.]+)\\n\\s+source-commit: (?<currentDigest>[0-9a-f]{40})"` (datasource `github-releases` unchanged).

- [ ] **Step 4: Run to see it pass** — `bash tests/packaging_test.sh | tail -1`; `npx --yes --package renovate -- renovate-config-validator renovate.json`.

- [ ] **Step 5: Mutation check** — put `source-tag: v0.17.0` back beside the commit → «no source-tag» FAILs (and craft-parts would refuse it); change `source-commit:` to `source_commit:` in the regex → «exactly once» FAILs. Restore.

- [ ] **Step 6: Commit**

```bash
git add snap/snapcraft.yaml renovate.json tests/packaging_test.sh
git commit -m "build: pin gum to a commit, tag kept for Renovate (W-4 D13, audit D15)"
```

---

### Task 14: 3-day Renovate cooldown (spec D15, his Q1 answer)

**Files:** Modify `renovate.json`, `tests/packaging_test.sh`.

- [ ] **Step 1: Write the failing tests**

```bash
# D15: 3-day cooldown on the rules that reach users; automerge unchanged (Joachim, 2026-12-10)
for p in node zwave-js/zwave-js-ui; do
    r="$(P="$p" yq -p json -o json -I0 '.packageRules[] | select(.matchPackageNames[0] == strenv(P))' "$RJ")"
    assert_contains "$r" '"minimumReleaseAge":"3 days"' "D15: $p waits 3 days"
    assert_contains "$r" '"automerge":true' "D15: $p still automerges"
done
assert_contains "$(yq -p json '.packageRules[] | select(.matchPackageNames[0] == "zwave-js/zwave-js-ui") | .matchUpdateTypes | join(",")' "$RJ")" "major,minor,patch" "D15: majors still included"
```

- [ ] **Step 2: Run to see it fail** — both `3 days` asserts FAIL.

- [ ] **Step 3: Implement** — add to each of the two rules `"minimumReleaseAge": "3 days"` and a `description`: node: `"Node 22.x bumps automerge on a green build once 3 days old (cooldown chosen by Joachim 2026-12-10, W-4 D15)."`; zwave-js-ui: `"Upstream releases (majors too) automerge on a green build once 3 days old, so a bad or poisoned release has time to be pulled first (Joachim 2026-12-10, W-4 D15)."`

- [ ] **Step 4: Run to see it pass**, plus the Renovate validator.

- [ ] **Step 5: Mutation check** — `"3 days"` → `"7 days"` on one rule → its assert FAILs; restore.

- [ ] **Step 6: Commit**

```bash
git add renovate.json tests/packaging_test.sh
git commit -m "chore(renovate): 3-day cooldown on zwave-js-ui and Node automerge (W-4 D15, audit D4)"
```

---

### Task 15: Docs follow the code (spec D16, incl. D4's host command)

**Files:** Modify `README.md`, `CLAUDE.md`, `tests/packaging_test.sh`.

- [ ] **Step 1: Write the failing tests**

```bash
# D16: docs
for _p in "owner-only" "sudo chmod 700 /var/snap/zwave-js-ui/[0-9]*/" "set-credential BACKEND_PASSWORD" "unset-credential" "never in the URL"; do
    assert_contains "$(cat "$R")" "$_p" "D16: README has: $_p"; done
for _p in secure_data_dirs "umask 077" backup.env migrate_backup_password "before \`sanitize_config\`" source-commit pinGitHubActionDigests "sudo tail -f" "no \`\${{ }}\` inside \`run:\`" "minimumReleaseAge"; do
    assert_contains "$(cat "$C")" "$_p" "D16: CLAUDE.md has: $_p"; done
assert_not_contains "$(cat "$C")" $'\ntail -f $SNAP_DATA' "D16: unprivileged tail fallback gone"
```

- [ ] **Step 2: Run to see it fail.**

- [ ] **Step 3: Write the docs**

README: a `## Security` section after `## Configuration`: the data directories are owner-only (root); reading logs or backups on the host needs `sudo`; a backup written to removable media is root-only (copy it with `sudo`); after the first refresh to this version run once `sudo chmod 700 /var/snap/zwave-js-ui/[0-9]*/` to close the previous revision's copy (spec D4); backend passwords and keys go in with `sudo zwave-js-ui.backup set-credential BACKEND_PASSWORD` (or the AWS names), are removed with `unset-credential`, and are never in the URL — `snap set` refuses a URL with a password, and an existing one is moved at refresh. The Commands section's `backup` line gains `set-credential`/`unset-credential`.

CLAUDE.md: in «Snap lifecycle hooks», `install`/`post-refresh`/`configure` call `secure_data_dirs` (0700 on the two dirs, never fails, never recursive; `configure` before validation); `post-refresh` runs `migrate_backup_password` before `sanitize_config` (must stay before it, or a password target is deleted). In «Config translation layer», env-wrapper sets `umask 077` before `exec`. In «User commands», `backup.env` (`$SNAP_COMMON/backup.env`, 0600, parsed not sourced, allowed names), `set-credential`/`unset-credential`, `status`'s `credentials` row, `backup.target` refuses a password. In «Version flow», gum is `source-commit` + `# renovate: depName=charmbracelet/gum tag=vX` (craft-parts refuses `source-tag` beside it); actions are SHA-pinned via `helpers:pinGitHubActionDigests`, grouped weekly and merged by hand; node and zwave-js-ui automerge after `minimumReleaseAge` 3 days. In «CI», no `${{ }}` inside `run:` (values via `env:`; enforced by `workflows.test.sh`), and `meta` validates version/archs. The `tail -f $SNAP_DATA/*.log` line becomes `sudo tail -f $SNAP_DATA/*.log`.

- [ ] **Step 4: Run to see it pass** — `bash tests/packaging_test.sh | tail -1`.

- [ ] **Step 5: Mutation check** (restore after each): delete the README `sudo chmod 700 …` line → «README has: sudo chmod 700 …» FAILs; delete CLAUDE.md's `migrate_backup_password` sentence → «CLAUDE.md has: migrate_backup_password» and «before `sanitize_config`» FAIL; put back the unprivileged `tail -f $SNAP_DATA/*.log` line → «unprivileged tail fallback gone» FAILs. The loop asserts each CLAUDE.md phrase separately, so each missing phrase names itself.

- [ ] **Step 6: Commit**

```bash
git add README.md CLAUDE.md tests/packaging_test.sh
git commit -m "docs: security paragraph and the W-4 rules in CLAUDE.md (W-4 D16, D4)"
```

---

### Task 16: Whole branch green, PR ready, hand off

- [ ] **Step 1: Full local run**

```bash
flock -w 3600 /tmp/claude-1000/chim-suites.lock bash -c '
  shellcheck --severity=warning -x src/bin/* src/hooks/* src/helper/* tests/*.sh tests/lib/*.sh && shellcheck .github/scripts/*.sh &&
  for t in tests/*_test.sh .github/scripts/*.test.sh; do echo "== $t"; bash "$t" || exit 1; done &&
  for t in .github/scripts/*.test.py; do .venv-store/bin/python "$t" || exit 1; done'
npx --yes --package renovate -- renovate-config-validator renovate.json
```
Expected: shellcheck silent; every suite `0 failed` / `All … passed` / `OK`; validator «Config validated successfully». Paste the summary lines into the PR description.

- [ ] **Step 2: Bring main in** — `git fetch origin && git merge origin/main`; resolve by adapting this branch to main's shape; rerun Step 1.

- [ ] **Step 3: Push, mark ready** — `git push -u origin feat/w4-security-hardening`; `gh pr create --base main --title "W-4: security hardening wave"`. The PR body lists the commits by decision, the «Spec citations re-read on main» deltas, the mutation-check summary, and the acceptance steps S1–S9 with who does each.

- [ ] **Step 4: Evidence for S1 and S4** — when the run finishes: `gh pr checks <N>` (all four required checks pass), the sticky comment's channel line for all three arches, and the `ensure-track` «Credential health» step's scope line (`gh run view <run-id> --log | grep -E 'credential (is not limited|scoped)|did not report'`). Put them on W-4 as report notes (not marks: the wish is not at acceptance yet).

- [ ] **Step 5: Hand off** — `wishlist_report` on W-4: `commit` = head, `branch` = `feat/w4-security-hardening`, status `handed_off`, a note with the PR number and what S5–S8 need. Do not merge; Joachim merges.

---

## Acceptance (from the spec; not plan tasks)

S1–S4 and S9 are agents' (S1/S4 evidence gathered in Task 16); S5, S6, S7 are Joachim's (credential rotation right after the merge — his Q2 answer; the device refresh and checks); S8 runs D14's settings steps only on his direct go to the session that runs it, after S2. S9: the first `zwave-js-ui` or Node release after the merge gets its Renovate PR no earlier than 3 days after the release's timestamp.
