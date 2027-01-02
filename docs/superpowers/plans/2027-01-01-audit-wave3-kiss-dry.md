# Package audit, wave 3: KISS/DRY (W-2) — implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The snap's own code says each rule once, holds no dead code, writes no routine
lines to the journal at a refresh, and never shows a backup target with its credentials.

**Architecture:** Three small shared helpers replace eight copies: `export_or_unset` (local to
`env-wrapper`), `https_on` and `redact_url` (in `helper/functions`), and one password rule,
`backup_target_pw_kind` (in `helper/catalog`). The navigator gets `nav_edit_value`,
`nav_offer_restart` and `nav_shown`. Everything else is deletion, or a test that ties two
places together. Tests come first in every task; Task 1 guards the wrapper before it changes.

**Tech stack:** bash, `yq` v4 (snap), `awk`, GNU `find`; `python3` only in tests (the parity
table) and in the existing migration. Tests: `tests/lib/assert.sh` harness.

**Spec:** `docs/superpowers/specs/2027-01-01-audit-wave3-kiss-dry-design.md` (Joachim approved
it at d267d9f). It is binding: read §Findings in scope, D1–D15 and §Evidence before Task 1.

**Tried before writing:** every code block below ran in a scratch copy of d267d9f. The pass
counts in the steps are the measured ones (baseline 993, end state 1,265). The mutation
script in the Appendix ran there too: 51 mutations, all caught.

## Global constraints

- Engine: every task is tagged **«claude»**. Reason: this repo's builds run on Claude Code;
  there is no Chim runner for it.
- Build in a **new** worktree `.worktrees/w2-audit-wave3-build`, branch
  `refactor/w2-audit-wave3`, cut from `origin/docs/w2-audit-wave3-spec`, so the spec and this
  plan travel with the PR. Never build on the spec branch; never touch `main`.
- Suites run under the lock: `flock -w 1500 /tmp/claude-1000/chim-suites.lock bash tests/<name>_test.sh`.
  All suites: `flock -w 1500 /tmp/claude-1000/chim-suites.lock bash -c 'for t in tests/*_test.sh; do printf "%s: " "$t"; bash "$t" 2>&1 | tail -1; done'`.
- `shellcheck --severity=warning -x src/bin/* src/hooks/* src/helper/* tests/*.sh tests/lib/*.sh`
  stays clean after every task (CI's `lint-test`; no lock needed).
- Never print `settings.json`. Never log or echo a stored value of `backup.target`, a secret
  or a password; tests use the sentinel `SENT…` and assert it is absent.
- **One commit per finding** (K1…K15). A task with several findings has one test-code-commit
  cycle per finding, in the order given.
- Hook rule (CLAUDE.md): nothing added here may fail a hook. `install` and `configure` run
  with `set -e`: inside a function they call, a command that may fail stands in an `if`, or
  ends in `|| true`. `post-refresh` logs and carries on.
- New tests that need a data folder make it under the checkout:
  `mktemp -d "$ROOT/tests/.tmp.XXXXXX"` (ignored by git), never `/tmp`: the `yq` snap cannot
  read the host `/tmp`.
- `tests/fixtures/helper/functions` is a **stub** of `src/helper/functions`. `env-wrapper`,
  `help`, `ui` and `backup` run against it in their suites. A new function in
  `src/helper/functions` that one of them calls is loaded into the stub with the `sed … | eval`
  line at its end (Tasks 2 and 5). Such a function is written `name() {` at column 0 and
  ends with `}` at column 0.
- Same keys, same commands, same output, except what D2, D3, D6, D8, D9, D10 and D12 name (D15).
- The PR targets `main`. No agent merges it.

## What the spec left to the plan, settled here

| Question | Answer | Why |
|---|---|---|
| `export_or_unset` | Task 2, K4. Local to `env-wrapper`; one `snapctl get`, then `export "$2=$v"` or `unset "$2"`. | Only the wrapper needs it (D3). |
| `https_on` | Task 2, K6. Two `snapctl get` in one `[ … ] && [ … ]`; rc only, no output. | Callers use it in `if`; safe under `set -e`. |
| The password rule | Task 5: `backup_target_pw_kind <target>` prints `userinfo`, `cut` or nothing. | One function answers all three callers: `validate_config` (any kind), the migration gate (`userinfo`), `sanitize_config`'s log line (`cut`). |
| How `sanitize_config` tells the cut-short case apart | It asks the same rule: kind `cut` gets the long line, everything else the generic one. | No second recogniser. |
| `redact_url` | Task 5, in `helper/functions`: no `@` → as is; else scheme`://` (when present) + `<redacted>@` + what follows the last `@`. Pure bash, no `sed`. | `backup` sources `functions` but not `catalog`. |
| The parity table | Task 5, test T5: 25 targets `urllib` can use (12 hold a password), with an IPv6 host, an empty password and an `@` in a password; T6–T8 hold every other row of D9's table. | `rsync://…::module` and the cut-short forms make `urllib`'s `.port` raise, so they cannot be in a parity table; they are row tests. |
| Where `nav_edit_value` lives | `src/bin/ui`. | It is navigator policy (what is pre-filled, a secret never); `helper/ui` stays the gum wrapper (spec non-goal: no restructuring of `helper/ui`). |

Two things the trial showed that the spec does not say:

- The wrapper's start costs the same number of `snapctl` calls as today, not one less:
  `timezone` saves one, `https_on` adds one (it reads `server.force-disable-ssl` again). The
  wrapper calls `https_on`, as D4 says.
- The test behind N5 (`assert_contains "$out" "3"`) passes or fails by chance: the output
  holds random folder names. Task 6 replaces it with a test of the row itself.

## Review focus

Where a mistake would hurt, most likely first. Each line names its test and the task that adds it.

1. **The password rule decides what `snap set` refuses and what a refresh removes.** A
   target with a password in the user info *and* a port that is no number
   (`sftp://u:SENT@h:x/y@z`): the refresh moves the password, then removes the target (it
   can never work). The password stays in `backup.env`; the value is never logged. The log
   line says the password «held an unencoded /, ? or #», which is not exact here; accepted.
   Test **B10**, Task 5.
2. **The refresh path must never fail or claim too much.** snapd refuses the `unset` of a
   cut-short target: the hook still exits 0 and logs no «removed» line. Test **B11**, Task 5.
3. **The wrapper's SSL and cookie block.** `HTTPS`, `USE_SECURE_COOKIE` and
   `FORCE_DISABLE_SSL` inherited from the caller while HTTPS is off: none reaches the app.
   Test **X5**, Task 1 (it passes on today's code; mutation X7 proves it).
4. **`configure` runs with `set -e` and now calls three new functions.** A refused target
   prints the one `!!` line and nothing else: no bash error, no value. Test **C10**, Task 5.
5. **A failed restore to the default destination removes the empty parent `restored/`
   too.** The controller's addition at the plan review; an `--into` folder's parent is never
   touched. Tests **R8**, **R13**, **R14**. Two restores in the same second still share one
   stamp folder, as today; that is not pinned by a test.

## Crew

The class defaults: build — a fresh worker; branch review — the controller; fix — the build
worker, kept; acceptance — a fresh worker.

## Acceptance steps (from the spec; none is Joachim's)

| Step | Who | What |
|---|---|---|
| S1 | Agent | All suites and shellcheck on the PR head; numbers next to the baseline (993). Task 9 gives 1,265. |
| S2 | Agent | The mutation table on the PR head (Appendix): every row caught. |
| S3 | Agent | The PR's build is green on three architectures; a device on the PR's channel refreshes and the service is active (the cabin Pi only with Joachim's go). |
| S4 | Agent | On that device: no «Testing …, or setting» line, no DENIED line for `sort` on `cpu.max`; the daemon has `HOST` and `PORT` and no `ZWAVE_JS_CONF` (names only). |
| S5 | Agent | On that device: no `mkdir` of an old revision folder in the journal since the refresh. |

---

## Setup (before Task 1)

- [ ] From the main checkout:

```bash
cd /home/joachimmgg/Development/giaever-online-iot/zwave-js-ui
git fetch origin
git worktree add -b refactor/w2-audit-wave3 .worktrees/w2-audit-wave3-build origin/docs/w2-audit-wave3-spec
cd .worktrees/w2-audit-wave3-build
```

- [ ] Baseline: run all suites (the command in Global constraints). Expected: backup 222,
  catalog 107, env_wrapper 29, functions 43, help 40, hooks 235, logs 71, packaging 69,
  service_cmds 12, ui_nav 66, ui 99; each `0 failed`. If one differs, stop and report it.

---

### Task 1: Wrapper tests first (K5) — «claude»

**Files:**
- Test: `tests/env_wrapper_test.sh`

**Interfaces:**
- Produces: `wvar <VAR>` (the variable's value in the app's environment, empty when absent)
  and `whas <VAR>` (`1` when exported, `0` when not). Every later wrapper test uses them.

These tests pass on today's code. They are proven by mutation, not by a failing run.

- [ ] **Step 1: Replace the first block.** In `tests/env_wrapper_test.sh`, replace lines
  13–24 (from `# env-wrapper sets env from snapctl` to the `case "$out" in …` line) with:

```bash
# env-wrapper sets env from snapctl then exec's its argument; run `env` to observe.
run_wrapper() { bash "$ROOT/src/helper/env-wrapper" env 2>/dev/null; }
# Read ONE variable of the app's environment, so a failing test prints one line, never the
# whole environment (it can hold a secret).
wvar() { run_wrapper | sed -n "s/^$1=//p"; }        # its value; empty when it is not exported
whas() { run_wrapper | grep -c "^$1="; }            # 1 when exported, 0 when not

assert_eq "$(SNAPCTL_zwave_serial_port=/dev/ttyACM0 wvar ZWAVE_PORT)" "/dev/ttyACM0" "serial-port -> ZWAVE_PORT"
assert_eq "$(SNAPCTL_zwave_s2_unauthenticated=DEADBEEF wvar KEY_S2_Unauthenticated)" "DEADBEEF" "s2-unauthenticated -> KEY_S2_Unauthenticated"
assert_eq "$(unset ZWAVE_PORT; whas ZWAVE_PORT)" "0" "empty serial-port -> ZWAVE_PORT not exported (no blank override)"
# K5: the four exports no test read (mutations M4a, M4b, M4e, M4f passed all 29 tests)
assert_eq "$(SNAPCTL_timezone=Europe/Oslo wvar TZ)" "Europe/Oslo" "V1: timezone -> TZ"
assert_eq "$(unset TZ; whas TZ)" "0" "V1: timezone unset -> no TZ (host time)"
assert_eq "$(SNAPCTL_mqtt_name=zwave wvar MQTT_NAME)" "zwave" "V2: mqtt.name -> MQTT_NAME"
assert_eq "$(whas MQTT_NAME)" "0" "V2: mqtt.name unset -> no MQTT_NAME"
assert_eq "$(SNAPCTL_server_ssl=true wvar HTTPS)" "true" "V3: server.ssl=true -> HTTPS=true"
assert_eq "$(SNAPCTL_server_ssl=false whas HTTPS)" "0" "V3: server.ssl=false -> no HTTPS"
assert_eq "$(SNAPCTL_server_ssl=true SNAPCTL_server_force_disable_ssl=true whas HTTPS)" "0" "V3: force-disabled -> no HTTPS"
assert_eq "$(SNAPCTL_server_force_disable_ssl=true wvar FORCE_DISABLE_SSL)" "true" "V4: force-disable-ssl=true -> FORCE_DISABLE_SSL=true"
assert_eq "$(SNAPCTL_server_ssl=true SNAPCTL_server_force_disable_ssl=false whas FORCE_DISABLE_SSL)" "0" "V4: force-disable-ssl=false -> no FORCE_DISABLE_SSL"
assert_eq "$(SNAPCTL_server_host=10.0.0.7 wvar HOST)" "10.0.0.7" "V5: server.host -> HOST"
assert_eq "$(SNAPCTL_server_port=8092 wvar PORT)" "8092" "V5: server.port -> PORT"

```

- [ ] **Step 2: E4 through the helper.** Replace the two lines
  `out="$(SNAP_COMMON=/nonexistent/no-such-dir run_wrapper)"` and
  `assert_contains "$out" "HOST=" "E4: …"` with:

```bash
assert_eq "$(SNAP_COMMON=/nonexistent/no-such-dir whas HOST)" "1" "E4: unwritable SNAP_COMMON still execs the app"
```

- [ ] **Step 3: The secret and cookie block through the helper.** Replace the seven lines
  from `assert_not_contains "$(run_wrapper)" "SESSION_SECRET=" …` to the `E9` line with:

```bash
assert_eq "$(whas SESSION_SECRET)" "0" "unset secret -> not exported"
assert_eq "$(SNAPCTL_session_secret=abc wvar SESSION_SECRET)" "abc" "set secret -> exported"
assert_eq "$(SNAPCTL_server_ssl=true wvar USE_SECURE_COOKIE)" "true" "E6: unset cookie-secure follows HTTPS"
assert_eq "$(SNAPCTL_server_ssl=true SNAPCTL_session_cookie_secure=false whas USE_SECURE_COOKIE)" "0" "E7: explicit false opts out"
assert_eq "$(SNAPCTL_server_ssl=true SNAPCTL_session_cookie_secure=true wvar USE_SECURE_COOKIE)" "true" "E7: explicit true kept"
assert_eq "$(SNAPCTL_server_ssl=false whas USE_SECURE_COOKIE)" "0" "E8: no HTTPS -> no secure cookie"
assert_eq "$(SNAPCTL_server_ssl=true SNAPCTL_server_force_disable_ssl=true whas USE_SECURE_COOKIE)" "0" "E9: force-disabled HTTPS -> no secure cookie"
# Review focus 3: the SSL and cookie variables are never taken from the caller's environment
for v in HTTPS USE_SECURE_COOKIE FORCE_DISABLE_SSL; do
    assert_eq "$(export "$v=true"; SNAPCTL_server_ssl=false whas "$v")" "0" "X5: inherited $v=true does not reach the app while HTTPS is off"
done
```

  After this the file has no `assert_contains` on the wrapper's output (E2's
  `assert_not_contains "$(cat "$DF")" …` reads the digest file and stays).

- [ ] **Step 4: Run.** `bash tests/env_wrapper_test.sh` → `43 passed, 0 failed`.

- [ ] **Step 5: Prove each new test with its mutation.** Apply one edit to
  `src/helper/env-wrapper`, run the suite, see the FAIL, then `git checkout -- src/helper/env-wrapper`.

| Id | Edit (today's line numbers) | Must fail |
|---|---|---|
| M4a | line 65: replace `TZ=$(snapctl get timezone); export TZ` with `:` | V1 |
| M4b | line 44: `MQTT_NAME=$(snapctl get mqtt.name); export MQTT_NAME` → `MQTT_NAME=""` | V2 |
| M4e | line 17: drop `; export FORCE_DISABLE_SSL` | V4 |
| M4f | line 15: `export HTTPS="${SERVER_SSL}"` → `HTTPS="${SERVER_SSL}"` | V3 |

  Expected each time: `42 passed, 1 failed`. `git status --short` shows only the test file.

- [ ] **Step 6: Commit.**

```bash
git add tests/env_wrapper_test.sh
git commit -m "test(env-wrapper): K5 guard TZ, MQTT_NAME, HTTPS and FORCE_DISABLE_SSL; read one variable at a time (W-2)"
```

---

### Task 2: `env-wrapper` and `functions`: dead code, `https_on`, `export_or_unset` (K2, K3, K6, K4) — «claude»

**Files:**
- Modify: `src/helper/env-wrapper`, `src/helper/functions:3,255-258`, `src/bin/help:15-18`
- Modify: `tests/fixtures/helper/functions:31-32`, `CLAUDE.md` (§Config translation layer)
- Test: `tests/env_wrapper_test.sh`, `tests/functions_test.sh`, `tests/catalog_test.sh`

**Interfaces:**
- Consumes: `wvar`, `whas` (Task 1).
- Produces: `https_on` (`helper/functions`; rc 0 when `server.ssl` is true and
  `server.force-disable-ssl` is not; prints nothing). `export_or_unset <key> <VAR>` (local
  to `env-wrapper`).

Order: K2, K3, K6, K4. K6 comes before K4 because the rewritten wrapper calls `https_on`.

**K2 — the `npm` branch**

- [ ] **Step 1: Failing test.** In `tests/env_wrapper_test.sh`, insert before the line
  `# D3: the daemon and exec write owner-only files`:

```bash
# W-2 K2: a command named npm is exec'd like any other (the old branch cd'ed to a folder that does not exist)
mkdir -p "$LD/bin"; printf '#!/bin/sh\necho "npm-ran $*"\n' > "$LD/bin/npm"; chmod +x "$LD/bin/npm"
assert_eq "$(bash "$ROOT/src/helper/env-wrapper" "$LD/bin/npm" run x 2>/dev/null)" "npm-ran run x" "X4: a command named npm is exec'd as it is"
```

- [ ] **Step 2: Run, see it fail.** `bash tests/env_wrapper_test.sh` → `FAIL: X4: …`, `43 passed, 1 failed`.
- [ ] **Step 3: Delete** `src/helper/env-wrapper` lines 100–105 (the comment of three lines that starts
  `# When chained ahead of` and the `if … fi` after it). The file then ends with the W-4
  comment, `umask 077` and `exec "${@}"`.
- [ ] **Step 4: Run.** → `44 passed, 0 failed`.
- [ ] **Step 5: Commit.** `git commit -am "refactor(env-wrapper): K2 drop the npm branch that never runs (W-2)"`

**K3 — `ZWAVE_JS_CONF`**

- [ ] **Step 6: Failing test.** In `tests/functions_test.sh`, replace the two lines
  `# shellcheck source=/dev/null` / `source "$ROOT/src/helper/functions"` (lines 17–18) with:

```bash
unset ZWAVE_JS_CONF
# shellcheck source=/dev/null
source "$ROOT/src/helper/functions"
assert_eq "${ZWAVE_JS_CONF-unset}" "unset" "W-2 D2: functions exports no ZWAVE_JS_CONF (nothing reads it; its path never existed)"
```

  (The wrapper's own suite cannot see this variable: it runs against the stub.)

- [ ] **Step 7: Run, see it fail.** `bash tests/functions_test.sh` → `43 passed, 1 failed`.
- [ ] **Step 8: Delete** `src/helper/functions` line 3 (`export ZWAVE_JS_CONF=…`) and the
  empty line after it.
- [ ] **Step 9: Run.** → `44 passed, 0 failed`. `git grep -n ZWAVE_JS_CONF -- src` prints nothing.
- [ ] **Step 10: Commit.** `git commit -am "refactor(functions): K3 drop ZWAVE_JS_CONF, a wrong path nothing reads (W-2)"`

**K6 — `https_on`**

- [ ] **Step 11: Failing tests.** In `tests/functions_test.sh`, insert before the last two
  lines (`rm -f "$PLOG"` / `finish`):

```bash
# W-2 D4: one rule for "HTTPS is on"
https_rc() { https_on; echo "$?"; }
assert_eq "$(SNAPCTL_server_ssl=true https_rc)" "0" "H1: ssl=true -> on"
assert_eq "$(SNAPCTL_server_ssl=true SNAPCTL_server_force_disable_ssl=true https_rc)" "1" "H2: force-disabled -> off"
assert_eq "$(SNAPCTL_server_ssl=false https_rc)" "1" "H3: ssl=false -> off"
assert_eq "$(https_rc)" "1" "H4: nothing set -> off"
assert_eq "$(SNAPCTL_server_ssl=true SNAPCTL_server_force_disable_ssl=false https_rc)" "0" "H5: force-disable=false -> on"
```

- [ ] **Step 12: Run, see it fail.** → `44 passed, 5 failed` (`https_on: command not found`).
- [ ] **Step 13: Implement.** In `src/helper/functions`, replace the first three lines of
  `web_ui_url` (its header, the `local` line and the `[ … ] && … && scheme=https` line) with:

```bash
https_on() {                   # rc 0 when the web UI serves HTTPS: server.ssl is true and it is not force-disabled
    [ "$(snapctl get server.ssl 2>/dev/null)" = true ] && [ "$(snapctl get server.force-disable-ssl 2>/dev/null)" != true ]
}

web_ui_url() {                 # scheme://host:port the web UI answers on
    local scheme=http host port
    if https_on; then scheme=https; fi
```

  In `src/bin/help`, replace lines 16–17 (the comment and the `case "$(web_ui_url)" in …` line) with:

```bash
            # the effective HTTPS, the same rule env-wrapper exports by
            if https_on; then cur="(follows server.ssl: true)"; else cur="(follows server.ssl: false)"; fi
```

  In `tests/fixtures/helper/functions`, replace the last two lines with (the path after
  `p'` stays as it is):

```bash
# https_on and web_ui_url are pure snapctl-get logic: load the REAL definitions so the shim cannot drift.
eval "$(sed -n '/^https_on() {/,/^}/p;/^web_ui_url() {/,/^}/p' "$(dirname "${BASH_SOURCE[0]}")/../../../src/helper/functions")"
```

- [ ] **Step 14: Run.** `bash tests/functions_test.sh` → `49 passed, 0 failed`;
  `bash tests/help_test.sh` → `40 passed, 0 failed`; `bash tests/env_wrapper_test.sh` → `44 passed, 0 failed`.
- [ ] **Step 15: Commit.**

```bash
git add src/helper/functions src/bin/help tests/fixtures/helper/functions tests/functions_test.sh
git commit -m "refactor: K6 one rule for «HTTPS is on» (https_on), used by web_ui_url and help (W-2)"
```

**K4 — `export_or_unset`**

- [ ] **Step 16: Failing tests.** In `tests/env_wrapper_test.sh`, insert before the
  `# W-2 K2: a command named npm` block:

```bash
# W-2 D3: a key with no value removes its variable, also one the caller's environment brought along
for v in ZWAVE_PORT KEY_S2_Unauthenticated KEY_S2_Authenticated KEY_S2_AccessControl KEY_LR_S2_Authenticated KEY_LR_S2_AccessControl KEY_S0_Legacy TZ MQTT_NAME SESSION_SECRET; do
    assert_eq "$(export "$v=inherited"; whas "$v")" "0" "X1: inherited $v does not reach the app while its snap key is unset"
done
assert_eq "$(export TZ=inherited; SNAPCTL_timezone=Europe/Oslo wvar TZ)" "Europe/Oslo" "X2: a set snap key wins over an inherited value"
# W-2 D2: SERVER_SSL was exported next to HTTPS; the app reads only HTTPS
assert_eq "$(SNAPCTL_server_ssl=true whas SERVER_SSL)" "0" "X3: SERVER_SSL is not exported"
assert_eq "$(export SERVER_SSL=inherited; whas SERVER_SSL)" "0" "X3: an inherited SERVER_SSL does not reach the app"
```

  In `tests/catalog_test.sh`, test K1 reads the keys the code asks for. The ten keys move
  into `export_or_unset` lines, so K1 must read those too. Replace line 30 (the
  `grep -ohE 'snapctl get …' … | sort -u)"` line) with:

```bash
            grep -ohE 'snapctl get [a-z][a-z.-]*' "$ROOT/src/helper/env-wrapper" "$ROOT/src/helper/functions" "$ROOT/src/bin/help" "$ROOT/src/bin/ui" | awk '{print $3}'
            grep -oE '^export_or_unset [a-z][a-z.0-9-]*' "$ROOT/src/helper/env-wrapper" | awk '{print $2}'; } | sort -u)"
```

  and insert before its `for _k in $_used; do` line:

```bash
assert_eq "$(grep -c '^export_or_unset ' "$ROOT/src/helper/env-wrapper")" "10" "K1: the wrapper's ten export-when-set keys are checked too"
```

- [ ] **Step 17: Run, see it fail.** `bash tests/env_wrapper_test.sh` → `48 passed, 9 failed`
  (X1 for the eight keys D3 names, and the first X3; X1 for `MQTT_NAME` and
  `SESSION_SECRET` and X2 already pass). `bash tests/catalog_test.sh` → `107 passed, 1 failed`.

- [ ] **Step 18: Implement.** In `src/helper/env-wrapper`, replace everything from
  `HOST=$(snapctl get server.host); export HOST` down to the `fi` that closes the
  `timezone` block (today's lines 11–66) with the block below. The W-15 log-folder block
  that follows stays untouched.

```bash
HOST=$(snapctl get server.host); export HOST
PORT=$(snapctl get server.port); export PORT

# HTTPS, its force-disable switch and the secure cookie. None of the four below is taken from
# the caller's environment. session.cookie-secure unset = follow the effective HTTPS; only an
# explicit false opts out.
unset HTTPS FORCE_DISABLE_SSL USE_SECURE_COOKIE SERVER_SSL
if [ "$(snapctl get server.force-disable-ssl)" = true ]; then
    export FORCE_DISABLE_SSL=true
fi
if https_on; then
    export HTTPS=true
    COOKIE_CFG=$(snapctl get session.cookie-secure)
    if [ "${COOKIE_CFG}" = true ] || [ -z "${COOKIE_CFG}" ]; then
        export USE_SECURE_COOKIE=true
    fi
    unset COOKIE_CFG
fi

# Settings the app takes only when they are set (W-2 D3): exported when the snap key has a
# value, removed when it has none, also a value the caller's environment brought along.
export_or_unset() {            # $1 snap key, $2 env var name
    local v; v="$(snapctl get "$1")"
    if [ -n "$v" ]; then export "$2=$v"; else unset "$2"; fi
}
export_or_unset session.secret              SESSION_SECRET
export_or_unset mqtt.name                   MQTT_NAME
export_or_unset timezone                    TZ
export_or_unset zwave.serial-port           ZWAVE_PORT
export_or_unset zwave.s2-unauthenticated    KEY_S2_Unauthenticated
export_or_unset zwave.s2-authenticated      KEY_S2_Authenticated
export_or_unset zwave.s2-access-control     KEY_S2_AccessControl
export_or_unset zwave.s2-lr-authenticated   KEY_LR_S2_Authenticated
export_or_unset zwave.s2-lr-access-control  KEY_LR_S2_AccessControl
export_or_unset zwave.s0-legacy             KEY_S0_Legacy

```

  Keep these lines as written: the mutation edits in the Appendix match them.

  In `CLAUDE.md`, §Config translation layer, first bullet (docs edits are given as OLD/NEW
  text; each is part of one line):

```text
OLD: ), unsets vars that should be absent, then sets `umask 077` and `exec`s the real binary
NEW: ). Ten keys go through one local helper, `export_or_unset <key> <VAR>` (`session.secret`, `mqtt.name`, `timezone`, `zwave.serial-port` and the six security keys): exported when the key has a value, removed when it has none, also a value the caller's environment brought along. `HOST` and `PORT` are always exported. «HTTPS is on» is one function, `https_on` in `functions` (`server.ssl` true and not force-disabled); the wrapper, `web_ui_url` and `help` call it. The wrapper then sets `umask 077` and `exec`s the real binary
```

- [ ] **Step 19: Run.** `bash tests/env_wrapper_test.sh` → `57 passed, 0 failed`;
  `bash tests/catalog_test.sh` → `115 passed, 0 failed`; `bash tests/hooks_test.sh` → `235 passed, 0 failed`;
  shellcheck clean.
- [ ] **Step 20: Commit.**

```bash
git add src/helper/env-wrapper tests/env_wrapper_test.sh tests/catalog_test.sh CLAUDE.md
git commit -m "refactor(env-wrapper): K4 one export_or_unset for the ten export-when-set keys; SERVER_SSL no longer exported (W-2 D2, D3)"
```

---

### Task 3: Hooks: no `pre-refresh`, quiet seeding, one seed, `awk` (K1, K7, K8) — «claude»

**Files:**
- Delete: `src/hooks/pre-refresh`
- Modify: `src/helper/functions` (`testnset_config`, `test_default_config`), `src/hooks/post-refresh:7-13`, `src/helper/catalog:161`, `CLAUDE.md`
- Test: `tests/packaging_test.sh`, `tests/hooks_test.sh`, `tests/catalog_test.sh`

**Interfaces:**
- Produces: `testnset_config` logs only `Setting <key>=<value>`, and only when it sets.
  `test_default_config` seeds exactly `server.host`, `server.port`, `server.ssl`,
  `server.force-disable-ssl`.

**K1 — delete `pre-refresh`**

- [ ] **Step 1: Failing tests.** In `tests/packaging_test.sh`, insert before the line
  `assert_contains "$(cat "$C")" "daemon_config_digest" …`:

```bash
_rc=0; [ ! -e "$ROOT/src/hooks/pre-refresh" ] || _rc=1; assert_status "$_rc" 0 "W-2 D1: no pre-refresh hook"
assert_not_contains "$(cat "$C")" '`pre-refresh` —' "W-2 D1: CLAUDE.md lists no pre-refresh hook"
```

- [ ] **Step 2: Run, see it fail.** `bash tests/packaging_test.sh` → `69 passed, 2 failed`.
- [ ] **Step 3: Implement.** `git rm src/hooks/pre-refresh`. In `CLAUDE.md`, §Snap lifecycle
  hooks, delete the whole bullet line below (`snap/snapcraft.yaml` names no hook; nothing
  else refers to the file):

```text
- `pre-refresh` — seeds defaults.
```

- [ ] **Step 4: Run.** `bash tests/packaging_test.sh` → `71 passed, 0 failed`; `bash tests/hooks_test.sh` → `235 passed, 0 failed`.
- [ ] **Step 5: Commit.** `git commit -am "refactor(hooks): K1 delete pre-refresh; post-refresh seeds the same keys in the new revision (W-2 D1)"`

**K7 — quiet seeding, real defaults only, one seed at a refresh**

- [ ] **Step 6: Failing tests.** In `tests/hooks_test.sh`, insert before the line
  `# D2: snap confinement denies chmod on SNAP_DATA …` (line 112):

```bash
# W-2 D6: seeding is quiet and writes only real defaults
SEEDED=(server.host=0.0.0.0 server.port=8091 server.ssl=false server.force-disable-ssl=false)
for h in install post-refresh configure; do
    reset_state "${SEEDED[@]}"; run_hook "$h"; assert_status "$?" 0 "Q1: $h rc 0"
    assert_eq "$(grep -cE 'Testing |Setting ' "$LOGGER_LOG")" "0" "Q1: $h with nothing to seed logs no seeding line"
    assert_eq "$(grep -c '^set ' "$SNAPCTL_LOG")" "0" "Q1: $h with nothing to seed writes nothing"
done
reset_state; run_hook install
assert_eq "$(grep -c '^set mqtt.name' "$SNAPCTL_LOG")" "0" "Q2: mqtt.name is not seeded (its default is unset)"
assert_eq "$(grep -c ': Setting ' "$LOGGER_LOG")" "4" "Q2: a new install logs the four keys it sets"
assert_eq "$(grep -c ': Testing ' "$LOGGER_LOG")" "0" "Q2: and no «Testing» line"
reset_state mqtt.name=; run_hook post-refresh; run_hook configure; assert_status "$?" 0 "Q3: an install that holds the old empty mqtt.name still passes configure"
assert_eq "$(awk '/^sanitize_config/ { s = NR } /^test_default_config/ { n++; t = NR } END { print n ":" (t > s) }' "$ROOT/src/hooks/post-refresh")" "1:1" "Q4: post-refresh seeds once, after sanitize_config"
```

- [ ] **Step 7: Run, see it fail.** `bash tests/hooks_test.sh` → `239 passed, 10 failed`
  (Q1 ×6, Q2 ×3, Q4; Q1's three rc lines and Q3 pass).

- [ ] **Step 8: Implement.** In `src/helper/functions`, `testnset_config`: delete the line
  `lprint "Testing ${1}, or setting ${shown}"` and make the comment above `local shown` read:

```bash
    # Hooks run with DAEMONIZED=1, so the lprint lands in syslog — never log
    # secret values (session.secret would end up world-readable in the journal).
    # Quiet when the key already has a value: a refresh with nothing to seed logs nothing.
```

  In `test_default_config`, replace the comment, the empty line and
  `testnset_config "mqtt.name" ""` with:

```bash
    # session.cookie-secure, timezone and mqtt.name are not seeded: unset means "follows
    # server.ssl" (env-wrapper), "the host's zone" and "no client name" (an empty value was
    # a write with no effect).
```

  In `src/hooks/post-refresh`, delete line 8 (the first `test_default_config`) and make the
  comment above `sanitize_config` read:

```bash
# Drop stored values this revision rejects (configure would fail and snapd would undo
# the refresh), then seed, so a dropped key with a default gets it back.
```

  In `CLAUDE.md`, §Config translation layer, second bullet:

```text
OLD: `test_default_config` (seeds defaults via `testnset_config`; it no longer seeds `timezone` or `session.cookie-secure`)
NEW: `test_default_config` (seeds the four `server.*` defaults via `testnset_config`, which logs only when it sets a key; `timezone`, `session.cookie-secure` and `mqtt.name` are never seeded: unset is their default)
```

  and §Snap lifecycle hooks, the `post-refresh` bullet, two places:

```text
OLD: - `post-refresh` — calls `secure_data_dirs`, seeds defaults, runs `migrate_backup_password`
NEW: - `post-refresh` — calls `secure_data_dirs`, runs `migrate_backup_password`
```


```text
OLD: unknown keys are unset the same way) and seeds again, runs `migrate_session_secret`
NEW: unknown keys are unset the same way), then seeds defaults (once, after it, so a dropped key with a default gets it back), runs `migrate_session_secret`
```

- [ ] **Step 9: Run.** `bash tests/hooks_test.sh` → `249 passed, 0 failed`;
  `bash tests/functions_test.sh` → `49 passed, 0 failed`; `bash tests/ui_nav_test.sh` → `66 passed, 0 failed`.
- [ ] **Step 10: Commit.**

```bash
git add src/helper/functions src/hooks/post-refresh tests/hooks_test.sh CLAUDE.md
git commit -m "refactor(hooks): K7 seeding logs only what it sets, no empty mqtt.name, one seed at a refresh (W-2 D6)"
```

**K8 — `awk` instead of `sort -u`**

- [ ] **Step 11: Failing tests.** In `tests/catalog_test.sh`, insert before the line
  `# W-14: snapd leaves "session":{} after its last key is unset; that is no setting`:

```bash
# W-2 D7: no sort in unknown_config_keys (the base's sort reads the cgroup CPU limit; AppArmor denies it at each refresh)
( sort() { echo called >> "$SNAP_COMMON/sort.calls"; command sort "$@"; }; SNAPCTL_D='{"server":{"prot":"1"}}' unknown_config_keys >/dev/null )
_rc=0; [ ! -e "$SNAP_COMMON/sort.calls" ] || _rc=1; assert_status "$_rc" 0 "U10: unknown_config_keys does not run sort"
( snapctl() { [ "$1 $2" = "get -d" ] && { shift 2; printf '%s\n' "$*" > "$SNAP_COMMON/getd.args"; }; printf '{}'; }; unknown_config_keys )
assert_eq "$(cat "$SNAP_COMMON/getd.args")" "server session mqtt timezone backup zwave" "U11: each namespace is asked for once"
```

- [ ] **Step 12: Run, see it fail.** `bash tests/catalog_test.sh` → `115 passed, 2 failed`.
- [ ] **Step 13: Implement.** In `src/helper/catalog`, `unknown_config_keys`, replace
  `$(cut -d. -f1 <<<"$known" | sort -u)` with `$(cut -d. -f1 <<<"$known" | awk '!seen[$0]++')`.
- [ ] **Step 14: Run.** `bash tests/catalog_test.sh` → `117 passed, 0 failed`; `bash tests/hooks_test.sh` → `249 passed, 0 failed`.
- [ ] **Step 15: Commit.** `git commit -am "fix(catalog): K8 unknown_config_keys removes duplicates with awk, not sort (W-2 D7, F7)"`

---

### Task 4: `secure_data_dirs` says what it could not change (K14) — «claude»

**Files:**
- Modify: `src/helper/functions` (`secure_data_dirs`), `CLAUDE.md`
- Test: `tests/hooks_test.sh`

**Interfaces:**
- Produces: log lines `<dir>: N item(s) made owner-only` and
  `<dir>: N item(s) could not be made owner-only`. Still always rc 0.

- [ ] **Step 1: Failing tests.** In `tests/hooks_test.sh`, replace the M5 line
  `assert_contains "$(cat "$LOGGER_LOG")" "could not make the files in $SNAP_DATA owner-only — other local accounts may read settings.json" "M5: failure logged"` with:

```bash
assert_contains "$(cat "$LOGGER_LOG")" "$SNAP_DATA: 2 item(s) could not be made owner-only" "M5: failure logged with its count"
assert_eq "$(grep -c 'item(s) made owner-only' "$LOGGER_LOG")" "0" "M5: nothing is reported as made owner-only"
```

  and insert before the line `rm -f "$T/bin/chmod"` that follows the M5 block:

```bash
# W-2 D8 (F6): one entry cannot be changed (not owned by root); the rest is tightened and the log says both
printf '#!/usr/bin/env bash\nrc=0; a=()\nfor x in "$@"; do case "$x" in */loose.json) rc=1 ;; *) a+=("$x") ;; esac; done\n/usr/bin/chmod "${a[@]}" || rc=1\nexit "$rc"\n' > "$T/bin/chmod"; /usr/bin/chmod +x "$T/bin/chmod"
for h in install post-refresh configure; do
    reset_state "${VALID[@]}"; loosen; run_hook "$h"; assert_status "$?" 0 "M8: $h rc 0 when one entry cannot be changed"
    assert_eq "$(stat -c %a "$SNAP_DATA/sub" "$SNAP_DATA/loose.json" | paste -sd' ')" "700 644" "M8: $h -> the rest is tightened, the one entry is not"
    assert_contains "$(cat "$LOGGER_LOG")" "$SNAP_DATA: 1 item(s) made owner-only" "M8: $h logs what it changed"
    assert_contains "$(cat "$LOGGER_LOG")" "$SNAP_DATA: 1 item(s) could not be made owner-only" "M8: $h logs what it could not change"
    assert_not_contains "$(cat "$LOGGER_LOG")" "may read settings.json" "M8: $h -> no claim that others may read settings.json"
done
```

- [ ] **Step 2: Run, see it fail.** `bash tests/hooks_test.sh` → `255 passed, 10 failed`
  (M5's count line; M8's three log lines for each of the three hooks).

- [ ] **Step 3: Implement.** In `src/helper/functions`, replace the last two comment lines
  above `secure_data_dirs` (from `# Symlinks are skipped` on) and the whole function with:

```bash
# Symlinks are skipped (chmod would follow them out of the directory). Never fails (a failing
# hook makes snapd undo the refresh). It logs how many entries it made owner-only and, when
# some are still loose afterwards (W-2 D8: an entry root does not own), how many it could not.
function secure_data_dirs {
    local d n left
    for d in "${SNAP_DATA:-}" "${SNAP_COMMON:-}"; do
        [ -n "${d}" ] && [ -d "${d}" ] || continue
        n="$(_loose_entries "${d}")"
        [ "${n}" -gt 0 ] 2>/dev/null || continue
        find "${d}" -mindepth 1 -maxdepth 1 ! -type l -perm /077 -exec chmod go-rwx {} + 2>/dev/null || true
        left="$(_loose_entries "${d}")"
        [ "${left}" -le "${n}" ] 2>/dev/null || left="${n}"
        if [ "$((n - left))" -gt 0 ]; then lprint "${d}: $((n - left)) item(s) made owner-only"; fi
        if [ "${left}" -gt 0 ]; then lprint "${d}: ${left} item(s) could not be made owner-only"; fi
    done
    return 0
}
function _loose_entries {   # <dir> -> how many of its direct entries (symlinks aside) others can reach
    find "${1}" -mindepth 1 -maxdepth 1 ! -type l -perm /077 -printf . 2>/dev/null | wc -c
}
```

  The `|| true` after `find` matters: `install` and `configure` run with `set -e`, and the
  `find` is no longer inside an `if`. Tests M5 (install, configure) fail without it.

  In `CLAUDE.md`, §Snap lifecycle hooks, first paragraph:

```text
OLD: and it always returns 0 (a failure is logged, never fails the hook).
NEW: and it always returns 0 (it logs how many entries it made owner-only and how many it could not change, and never fails the hook).
```

- [ ] **Step 4: Run.** `bash tests/hooks_test.sh` → `265 passed, 0 failed`; shellcheck clean.
- [ ] **Step 5: Commit.**

```bash
git add src/helper/functions tests/hooks_test.sh CLAUDE.md
git commit -m "fix(functions): K14 secure_data_dirs logs what it changed and what it could not (W-2 D8, F6)"
```

---

### Task 5: Backup target: one password rule, one redaction (K9) — «claude»

**Files:**
- Modify: `src/helper/catalog` (rule, `validate_config`, `sanitize_config`, `migrate_backup_password`)
- Modify: `src/helper/functions` (`redact_url` moves in), `src/bin/backup:95-96` (it moves out)
- Modify: `src/bin/help:14`, `src/bin/ui` (`nav_shown`), `tests/fixtures/helper/functions`
- Modify: `CLAUDE.md` (§User commands), `README.md:134`
- Test: `tests/catalog_test.sh`, `tests/hooks_test.sh`, `tests/help_test.sh`, `tests/ui_nav_test.sh`, `tests/backup_test.sh`

**Interfaces:**
- Produces (`helper/catalog`): `backup_target_pw_kind <target>` prints `userinfo`, `cut` or
  nothing; always rc 0. `BACKUP_TARGET_PW_RE` is gone.
- Produces (`helper/functions`): `redact_url <target>` prints the target safe to show.
- Produces (`bin/ui`): `nav_shown <key> <value>` prints what the navigator may display.
- `validate_config` now needs `redact_url`: whoever sources `catalog` sources `functions`
  first. Every script in `src/` already does (`env-wrapper`, `configure`, `post-refresh`,
  `help`, `ui`); `tests/catalog_test.sh` does after Step 1.

One finding, one commit. The steps are grouped by file.

- [ ] **Step 1: Failing tests, `tests/catalog_test.sh`.** Replace the two lines
  `# shellcheck source=/dev/null` / `source "$ROOT/src/helper/catalog"` (lines 13–14) with:

```bash
# shellcheck source=/dev/null
source "$ROOT/src/helper/functions"   # validate_config shows a refused target through redact_url
# shellcheck source=/dev/null
source "$ROOT/src/helper/catalog"
```

  Insert before the last line (`finish`):

```bash
# W-2 D9: one rule for "this target holds a password" (F1-F3)
k() { backup_target_pw_kind "$1"; }
# T5 parity: part 1 is urllib's .password, for targets urllib can use (.port does not raise)
PAR="$(cat <<'EOF'
sftp://u:pw@nas/zui
s3://KEY:SECRET@bucket/x
ftp://joe@example.com:pw@host/x
s3://h:1?a=b@c
sftp://u:1234#x@h
sftp://[::1]:22/x@y
sftp://u:@nas/zui
sftp://user@nas/zui
file:///mnt/usb/zui
s3://bucket/path
S3://bucket/x
sftp://u@h:22/x
sftp://u@[::1]/x
sftp://u:pw@[fd00::1]:22/x
gdrive://svc@proj.iam.gserviceaccount.com/f?myDriveFolderID=root
sftp://u:p%40ss@h/x
sftp://u:p@ss@h/x
sftp://:pw@h/x
sftp://a:b:c@h/x
b2://id:KEY@bucket
sftp://u@h/x@y
imaps://u@h/INBOX
sftp://u:%20@h/x
webdavs://u:pw@h:8443/dav?x=1#f
par2+sftp://u:pw@h/x
EOF
)"
PY_PW='import sys, urllib.parse as u
for line in sys.stdin:
    p = u.urlsplit(line.rstrip("\n"))
    try:
        p.port
    except ValueError:
        print("unusable"); continue
    print("userinfo" if p.password else "none")'
paste <(printf '%s\n' "$PAR") <(printf '%s\n' "$PAR" | python3 -I -c "$PY_PW") > "$SNAP_COMMON/par"
while IFS=$'\t' read -r _t _py; do
    _mine="$(k "$_t")"; assert_eq "${_mine:-none}" "$_py" "T5: $_t agrees with urllib"
done < "$SNAP_COMMON/par"
assert_eq "$(grep -c . "$SNAP_COMMON/par")" "25" "T5: the parity table ran"
assert_eq "$(grep -c "$(printf '\t')userinfo$" "$SNAP_COMMON/par")" "12" "T5: 12 of the 25 hold a password"
# T6: a password cut short by an unencoded /, ? or # (part 2): urllib sees none and duplicity refuses the target
for _t in 'sftp://u:pa#SENT@h/x' 'sftp://u:pa?SENT@h/x' 'sftp://u:pa/SENT@h/x' 'sftp://u:pa:SENT/x@h' 'sftp://host::x/y@z'; do
    assert_eq "$(k "$_t")" "cut" "T6: $_t is a cut-short password"
    assert_eq "$(printf '%s\n' "$_t" | python3 -I -c "$PY_PW")" "unusable" "T6: $_t: urllib cannot use it"
    out="$(validate_config backup.target "$_t" 2>&1)"; assert_status "$?" 1 "T6: $_t rejected"
    assert_contains "$out" "must not contain a password" "T6: $_t message"; assert_not_contains "$out" "SENT" "T6: $_t not echoed"
done
# T7: accepted. F1, F3, the known limit (digits only), duplicity's rsync exception, IPv6, an empty password
for _t in 's3://h:1?a=b@c' 'rclone://remote:path@x' 'RCLONE://remote:path@x' 'sftp://u:1234#x@h' 'rsync://host::module/dir' 'rsync://host::module/dir@x' \
          'rsync://host:22::module/x@y' 'rsync://u@host:22::/module/x@y' 'rsync://u:pa/ss@h::mod' 'rsync://u:pa#ss@h::mod' 'sftp://[::1]:22/x@y' 'sftp://u:@nas/zui'; do
    assert_eq "$(k "$_t")" "" "T7: $_t holds no password"
    validate_config backup.target "$_t" 2>/dev/null; assert_status "$?" 0 "T7: $_t accepted"
done
# T8: refused by part 1 where today's regex or urllib's port check looked away
for _t in 'ftp://joe@example.com:SENT@host/x' 'rsync://u:SENT@h::mod' 'sftp://u:SENT@h:x/y@z'; do
    assert_eq "$(k "$_t")" "userinfo" "T8: $_t holds a password"
    out="$(validate_config backup.target "$_t" 2>&1)"; assert_status "$?" 1 "T8: $_t rejected"; assert_not_contains "$out" "SENT" "T8: $_t not echoed"
done
assert_eq "$(k 'u:pw@host/x')$(k 'sftp:/u:pw@h/x')$(k '')" "" "T9: no scheme:// -> the rule says nothing (the URL check refuses it)"
out="$(validate_config backup.target 'u:SENT@host/x' 2>&1)"; assert_contains "$out" "got <redacted>@host/x" "T9: a refused non-URL is shown redacted"
_rc=0; grep -q 'BACKUP_TARGET_PW_RE' "$ROOT/src/helper/catalog" && _rc=1; assert_status "$_rc" 0 "T10: the old regex is gone"
# redact_url: the one redaction (helper/functions)
assert_eq "$(redact_url 'u:pw@host/x')" "<redacted>@host/x" "RD1: no scheme"
assert_eq "$(redact_url 'sftp://u:pa/ss@h/x')" "sftp://<redacted>@h/x" "RD2: the F2 form is hidden (the old sed showed it raw)"
assert_eq "$(redact_url 'sftp://u:1234#x@h')" "sftp://<redacted>@h" "RD3: the known limit is hidden"
assert_eq "$(redact_url 'sftp://u:p@ss@nas/zui')" "sftp://<redacted>@nas/zui" "RD4: the last @ splits"
assert_eq "$(redact_url 'file:///srv/zui')$(redact_url 'sftp://nas/zui')$(redact_url '')" "file:///srv/zuisftp://nas/zui" "RD5: no @ -> unchanged"
assert_eq "$(redact_url 'sftp://u:pw@[fd00::1]:22/x')" "sftp://<redacted>@[fd00::1]:22/x" "RD6: IPv6 host kept"
```

  Together T5–T8 hold every row of D9's table. Rows that `urllib` cannot use (`.port`
  raises) are row tests, not parity rows; `rclone://remote:path@x` is the one target where
  the rule and `urllib` disagree on purpose (F3).

- [ ] **Step 2: Failing tests, `tests/hooks_test.sh`.** Insert before the line
  `# D8 end to end (branch review): post-refresh then configure, as one refresh runs them.`:

```bash
# W-2 D9: the refresh path of the one password rule
CUTMSG="backup.target: removed. Its password held an unencoded /, ? or #, so it never worked. Set the target again without the password and store the password with: sudo zwave-js-ui.backup set-credential BACKEND_PASSWORD"
for t in 'sftp://u:pa/SENT@h/x' 'sftp://u:pa#SENT@h/x' 'sftp://host::SENT/y@z'; do
    rm -f "$BE"; reset_state "${VALID[@]}" "backup.target=$t"; SNAP="$FS" run_hook post-refresh; assert_status "$?" 0 "B7: $t -> rc 0"
    _rc=0; [ ! -e "$SNAPCTL_STATE/backup.target" ] || _rc=1; assert_status "$_rc" 0 "B7: $t -> the target is removed"
    assert_eq "$(grep -cF "$CUTMSG" "$LOGGER_LOG")" "1" "B7: $t -> the log says why, once"
    assert_not_contains "$(cat "$LOGGER_LOG" "$SNAPCTL_LOG" "$T/stdout" "$T/stderr")" "SENT" "B7: $t -> the value is never logged"
    assert_not_contains "$(cat "$LOGGER_LOG")" "could not move" "B7: $t -> the migration does not try (nobody can tell where the password ends)"
    _rc=0; [ ! -e "$BE" ] || _rc=1; assert_status "$_rc" 0 "B7: $t -> no backup.env written"
    SNAP="$FS" run_hook configure; assert_status "$?" 0 "B7: $t -> the configure that follows exits 0"
done
for t in 'rclone://remote:path@x' 'sftp://u:1234#x@h' 's3://h:1?a=b@c' 'rsync://u@host:22::/module/x@y'; do
    rm -f "$BE"; reset_state "${VALID[@]}" "backup.target=$t"; SNAP="$FS" run_hook post-refresh; assert_status "$?" 0 "B8: $t -> rc 0"
    assert_eq "$(cat "$SNAPCTL_STATE/backup.target" 2>/dev/null)" "$t" "B8: $t -> stored as it was"
    assert_not_contains "$(cat "$LOGGER_LOG")" "backup.target:" "B8: $t -> nothing logged"
    _rc=0; [ ! -e "$BE" ] || _rc=1; assert_status "$_rc" 0 "B8: $t -> no backup.env written"
    SNAP="$FS" run_hook configure; assert_status "$?" 0 "B8: $t -> configure accepts it"
done
rm -f "$BE"; reset_state "${VALID[@]}" 'backup.target=ftp://joe@example.com:SENT@host/x'; SNAP="$FS" run_hook post-refresh
assert_eq "$(cat "$SNAPCTL_STATE/backup.target" 2>/dev/null)" "ftp://joe@example.com@host/x" "B9: a user name with @: the password is moved (today's regex stopped at the first @)"
assert_eq "$(cat "$BE" 2>/dev/null)" "BACKEND_PASSWORD=SENT" "B9: and stored"
# Review focus 1: a password in the user info AND a port that is no number. The password is moved, the target can never work and goes.
rm -f "$BE"; reset_state "${VALID[@]}" 'backup.target=sftp://u:SENT@h:x/y@z'; SNAP="$FS" run_hook post-refresh; assert_status "$?" 0 "B10: rc 0"
assert_eq "$(cat "$BE" 2>/dev/null)" "BACKEND_PASSWORD=SENT" "B10: the password is kept in backup.env"
_rc=0; [ ! -e "$SNAPCTL_STATE/backup.target" ] || _rc=1; assert_status "$_rc" 0 "B10: the unusable target is removed"
assert_not_contains "$(cat "$LOGGER_LOG" "$T/stdout" "$T/stderr")" "SENT" "B10: the value is never logged"
# Review focus 2: snapd refuses the unset. The hook still exits 0 and claims nothing.
rm -f "$BE"; reset_state "${VALID[@]}" 'backup.target=sftp://u:pa/SENT@h/x'; SNAPCTL_UNSET_FAIL=1 SNAP="$FS" run_hook post-refresh; assert_status "$?" 0 "B11: failed unset -> rc 0"
assert_not_contains "$(cat "$LOGGER_LOG")" "backup.target: removed" "B11: failed unset -> no «removed» line"
# Review focus 4: configure runs under set -e; a refused target prints the one !! line and nothing else
reset_state "${VALID[@]}" 'backup.target=sftp://u:pa/SENT@h/x'; run_hook configure; assert_status "$?" 1 "C10: a cut-short password is refused at snap set"
assert_eq "$(grep -vc '^!! backup.target must not contain a password' "$T/stderr")" "0" "C10: stderr holds only the !! line (no bash error under set -e)"
assert_not_contains "$(cat "$T/stderr" "$LOGGER_LOG")" "SENT" "C10: the value is not echoed"
```

- [ ] **Step 3: Failing tests, `help`, the navigator, `backup`.**

  `tests/help_test.sh`, before the line `# --- help renders via the width-fit ui_table …`:

```bash
# W-2 D9: help runs without sudo, so a stored target never shows its credentials
row="$(SNAPCTL_backup_target='sftp://u:1234#x@h' settings_rows | grep '^backup.target')"
assert_contains "$row" "$(printf 'backup.target\tsftp://<redacted>@h\t')" "T1: backup.target is shown redacted"
assert_not_contains "$row" "1234" "T1: no credentials in help"
assert_contains "$(SNAPCTL_backup_target='file:///mnt/usb/zui' settings_rows | grep '^backup.target')" "$(printf 'backup.target\tfile:///mnt/usb/zui\t')" "T2: a target without @ is shown as it is"
assert_contains "$(SNAPCTL_backup_target='' settings_rows | grep '^backup.target')" "$(printf 'backup.target\t(unset)\t')" "T2: unset stays (unset)"

```

  `tests/ui_nav_test.sh`, before the line `# session.secret value is masked in the success banner (not leaked)`:

```bash
# W-2 D9: the navigator shows backup.target redacted (list, current row, "set to"); the edit pre-fill keeps the stored value
: > "$GUM_LOG"; : > "$SET_LOG"; printf '%s\n' "backup.target" "Edit" "← Back" > "$CQ"; printf 'sftp://u:5678#x@h2\n' > "$INQ"
out="$(SNAPCTL_backup_target='sftp://u:1234#x@h' UI_ASSUME_TTY=1 GUM_CHOOSE_QUEUE="$CQ" GUM_INPUT_QUEUE="$INQ" nav_settings 2>&1)"
assert_contains "$(head -n1 "$GUM_LOG")" "backup.target = sftp://<redacted>@h " "N19: the settings list shows the target redacted"
assert_not_contains "$(head -n1 "$GUM_LOG")" "1234" "N19: no credentials in the list"
assert_contains "$out" "sftp://<redacted>@h" "N19: the current row is redacted"; assert_not_contains "$out" "1234" "N19: no stored credentials on screen"
assert_contains "$out" "backup.target set to sftp://<redacted>@h2" "N19: the set-to line is redacted"; assert_not_contains "$out" "5678" "N19: no new credentials on screen"
assert_contains "$(grep '^input' "$GUM_LOG")" "input --value sftp://u:1234#x@h --header backup.target = " "N19: the edit starts from the stored value (root only)"
assert_contains "$(cat "$SET_LOG")" "set backup.target=sftp://u:5678#x@h2" "N19: what was typed is what is stored"

```

  `tests/backup_test.sh`, before the line `# D9: status and the restore hint print the target redacted`:

```bash
# W-2 D9: the F2 form (an unencoded / in the password) is hidden too; the old sed showed it raw
out="$(SNAPCTL_backup_target='sftp://u:pa/SENTINEL@h/x' cmd_status 2>&1)"
assert_contains "$out" "sftp://<redacted>@h/x" "R0: status hides a cut-short password"; assert_not_contains "$out" "SENTINEL" "R0: no password"
_rc=0; grep -q 'redact_url()' "$ROOT/src/bin/backup" && _rc=1; assert_status "$_rc" 0 "R0: backup has no redaction of its own"
```

- [ ] **Step 4: Run, see them fail.**

| Suite | Expected |
|---|---|
| `tests/catalog_test.sh` | `171 passed, 40 failed` (`backup_target_pw_kind: command not found` for most) |
| `tests/hooks_test.sh` | `300 passed, 17 failed` (B7, B8, B9, B10, C10) |
| `tests/help_test.sh` | `42 passed, 2 failed` (T1) |
| `tests/ui_nav_test.sh` | `68 passed, 6 failed` (N19) |
| `tests/backup_test.sh` | `222 passed, 3 failed` (R0) |

- [ ] **Step 5: Implement the rule, `src/helper/catalog`.** Replace lines 45–46 (the
  comment and `BACKUP_TARGET_PW_RE=…`) with the block below. The file indents with tabs;
  keep these lines as written (the mutation edits match them).

```bash
# W-2 D9: the one rule for "this backup target holds a password". validate_config refuses both
# kinds; migrate_backup_password moves only "userinfo" (python can decode it); sanitize_config
# names "cut" in its log line. rclone://remote:path is no host and never holds one.
backup_target_pw_kind() {   # <target> -> prints "userinfo" (a password in the user info, as urllib's .password),
	# "cut" (a password cut short by an unencoded /, ? or #: duplicity refuses such a target) or nothing.
	local t="$1" scheme rest auth host port
	[[ "$t" =~ ^([A-Za-z][A-Za-z0-9+.-]*)://(.*)$ ]] || return 0
	scheme="${BASH_REMATCH[1],,}"; rest="${BASH_REMATCH[2]}"
	[ "$scheme" != rclone ] || return 0          # rclone://remote:path is no host (F3)
	auth="${rest%%[/?#]*}"                       # the authority: up to the first /, ? or #
	# Part 1: user info (before the authority's last @) with ":" and at least one character after it.
	if [[ "$auth" == *@* ]] && [[ "${auth%@*}" == *:?* ]]; then echo userinfo; return 0; fi
	# Part 2: an @ after the authority, and a "port" that is not a number.
	[[ "${rest#"$auth"}" == *@* ]] || return 0
	# duplicity's own exception: rsync targets ending in ::module
	if [[ "$scheme" == *rsync* ]] && [[ "$t" =~ ::[^:]*$ ]]; then return 0; fi
	host="${auth##*@}"
	if [[ "$host" == \[*\]* ]]; then host="${host#*\]}"; fi   # a leading [IPv6]
	[[ "$host" == *:* ]] || return 0
	port="${host#*:}"
	if [ -z "$port" ]; then   # «u:» and then # or ?: a password that starts with it. «host:/path» is a usable target
		case "${rest#"$auth"}" in [?#]*) echo cut ;; esac
	elif ! [[ "$port" =~ ^[0-9]+$ ]]; then echo cut; fi
	return 0
}
```

  In `validate_config`:
  - its header comment gets ` (needs redact_url from helper/functions)` at the end;
  - `if [[ "$val" =~ $BACKUP_TARGET_PW_RE ]]; then` becomes
    `if [ -n "$(backup_target_pw_kind "$val")" ]; then` (the message below it is unchanged);
  - delete the two lines `local shown="$val"` and `case "$val" in *@*) shown=… ;; esac`,
    and in the URL check that follows replace `got $shown"` with `got $(redact_url "$val")"`.

  In `sanitize_config`, replace `local key` and the first `for` loop with:

```bash
	local key val
	for key in $(catalog_keys); do
		val="$(snapctl get "$key" 2>/dev/null)"
		validate_config "$key" "$val" 2>/dev/null && continue
		if [ "$key" = backup.target ] && [ "$(backup_target_pw_kind "$val")" = cut ]; then
			# W-2 D9: nobody can tell where this password ends, so it cannot be moved
			snapctl unset "$key" && lprint "$key: removed. Its password held an unencoded /, ? or #, so it never worked. Set the target again without the password and store the password with: sudo ${SNAP_NAME:-zwave-js-ui}.backup set-credential BACKEND_PASSWORD"
		else
			snapctl unset "$key" && lprint "$key: removed invalid value; the default applies"
		fi
	done
```

  In `migrate_backup_password`, replace `[[ "$target" =~ $BACKUP_TARGET_PW_RE ]] || return 0`
  with `[ "$(backup_target_pw_kind "$target")" = userinfo ] || return 0`.

- [ ] **Step 6: Implement the redaction.** In `src/helper/functions`, insert above
  `snap_version() {`:

```bash
# W-2 D9: the only redaction of a backup target. No @: printed as it is. With one: the scheme://
# (when it has one), then <redacted>@, then what follows the LAST @. It may hide more than the
# credentials (an @ in a path or query); it never shows a password.
redact_url() {                 # a backup target safe to show: everything before its LAST @ is hidden (W-2 D9)
    local url="$1" scheme=""
    case "$url" in *@*) ;; *) printf '%s' "$url"; return 0 ;; esac
    if [[ "$url" =~ ^[A-Za-z][A-Za-z0-9+.-]*:// ]]; then scheme="${BASH_REMATCH[0]}"; fi
    printf '%s<redacted>@%s' "$scheme" "${url##*@}"
}

```

  In `src/bin/backup`, delete lines 95–96 (the comment `# Hide user[:pass]@ …` and the
  `redact_url() { … sed … }` line) and the empty line after them. Its three callers
  (`status`, the «Shipped» line, the restore hint) stay as they are.

  In `tests/fixtures/helper/functions`, replace the last two lines with:

```bash
# https_on, web_ui_url and redact_url are pure logic: load the REAL definitions so the shim cannot drift.
eval "$(sed -n '/^https_on() {/,/^}/p;/^web_ui_url() {/,/^}/p;/^redact_url() {/,/^}/p' "$(dirname "${BASH_SOURCE[0]}")/../../../src/helper/functions")"
```

- [ ] **Step 7: Implement the two new displays.** In `src/bin/help`, `settings_rows`, add
  after the line `[ "$type" = secret ] && [ -n "$cur" ] && cur="(hidden)"`:

```bash
        [ "$key" = backup.target ] && cur="$(redact_url "$cur")"     # help needs no sudo: never show credentials
```

  In `src/bin/ui`, replace the stale line `# --- section stubs (replaced in Tasks 2-5) ---` with:

```bash
nav_shown() {                  # $1 key, $2 value -> what the navigator may display: secrets hidden, a backup target redacted
    if catalog_is_secret "$1" && [ -n "$2" ]; then printf '(hidden)'
    elif [ "$1" = backup.target ]; then redact_url "$2"
    else printf '%s' "$2"; fi
}

```

  and use it in the four places that hide a value today:

| Where | Today | Becomes |
|---|---|---|
| `nav_settings`, the list loop | `v="$(snapctl get "$k" 2>/dev/null)"; catalog_is_secret "$k" && [ -n "$v" ] && v="(hidden)"` | `v="$(nav_shown "$k" "$(snapctl get "$k" 2>/dev/null)")"` |
| `nav_settings`, the current row | `cur="$(snapctl get "$key" 2>/dev/null)"; raw="$cur"; catalog_is_secret "$key" && [ -n "$cur" ] && cur="(hidden)"` | `raw="$(snapctl get "$key" 2>/dev/null)"; cur="$(nav_shown "$key" "$raw")"   # raw: the edit pre-fill (root only)` |
| `nav_set_apply`, set | `shown="$val"; catalog_is_secret "$key" && shown="(hidden)"` and `ui_ok "$key set to $shown"` | one line: `ui_ok "$key set to $(nav_shown "$key" "$val")"` |
| `nav_set_apply`, reset | `shown="$(snapctl get "$key" 2>/dev/null)"` and `catalog_is_secret "$key" && [ -n "$shown" ] && shown="(hidden)"` | one line: `shown="$(nav_shown "$key" "$(snapctl get "$key" 2>/dev/null)")"` |

- [ ] **Step 8: Docs.** In `CLAUDE.md`, §User commands, one sentence:

```text
OLD: `backup.target` refuses a URL with a password (`validate_config` says so without echoing the value) and `status` and the restore hint print the target with credentials redacted; `migrate_backup_password` moves an existing password at refresh.
NEW: `backup.target` refuses a URL with a password (`validate_config` says so without echoing the value). One rule decides that, `backup_target_pw_kind` in `src/helper/catalog`: `userinfo` is a password in the user info (what Python's `urllib` and so duplicity read as the password), `cut` is one cut short by an unencoded `/`, `?` or `#` (duplicity refuses such a target), and `rclone://` never holds one. `migrate_backup_password` moves a `userinfo` password at refresh; a `cut` one cannot be moved, so `sanitize_config` removes the target and logs why, without the value. One function shows a target, `redact_url` in `src/helper/functions` (everything before the last `@` becomes `<redacted>`): `backup status`, the restore hint, the `Shipped` line, `validate_config`'s error, `help`'s settings table and the navigator all use it; only the navigator's edit pre-fill holds the stored value.
```

  In `README.md`, §Security, the last bullet (line 134):

```text
OLD: A password is never in the URL: `snap set` refuses a target that has one, and a password already in your target is moved to the credentials file at refresh.
NEW: A password is never in the URL: `snap set` refuses a target that has one, and a password already in your target is moved to the credentials file at refresh. A password that was typed with an unencoded `/`, `?` or `#` cannot be moved (nobody can tell where it ends, and such a target never worked): the refresh removes that target and says so in the journal; set it again without the password. Every command that shows the target, `zwave-js-ui.help` included, hides what stands before its last `@`.
```

- [ ] **Step 9: Run.**

| Suite | Expected |
|---|---|
| `tests/catalog_test.sh` | `211 passed, 0 failed` |
| `tests/hooks_test.sh` | `317 passed, 0 failed` |
| `tests/help_test.sh` | `44 passed, 0 failed` |
| `tests/ui_nav_test.sh` | `74 passed, 0 failed` |
| `tests/backup_test.sh` | `225 passed, 0 failed` |
| `tests/packaging_test.sh` | `71 passed, 0 failed` |

  shellcheck clean. `git grep -n BACKUP_TARGET_PW_RE -- src tests/fixtures` prints nothing.

- [ ] **Step 10: Commit.**

```bash
git add src/helper/catalog src/helper/functions src/bin/backup src/bin/help src/bin/ui \
  tests/fixtures/helper/functions tests/catalog_test.sh tests/hooks_test.sh tests/help_test.sh \
  tests/ui_nav_test.sh tests/backup_test.sh CLAUDE.md README.md
git commit -m "fix(backup): K9 one password rule and one redaction for backup.target; help and the navigator show it redacted (W-2 D9, F1-F3)"
```

---

### Task 6: Backup: restore clean-up, the 03:00 tie, retention (K10, K11, K13) — «claude»

**Files:**
- Modify: `src/bin/backup` (`main`'s `restore` arm; `cmd_status`), `CLAUDE.md`
- Test: `tests/backup_test.sh`, `tests/packaging_test.sh`

**K10 — a failed restore leaves no empty folder**

- [ ] **Step 1: Failing tests.** In `tests/backup_test.sh`, insert before the line
  `# W-4 fix wave 4: the root path (sudo, the 03:00 timer) runs under umask 077 …`:

```bash
# W-2 D10: a failed restore leaves no empty folder
t11="$(mktemp -d "$ROOT/tests/.tmp.XXXXXX")"; t11c="$t11/common"; t11d="$t11/data"; mkdir -p "$t11c" "$t11d"
printf '#!/bin/sh\nfor a; do d="$a"; done\n[ -z "${DUP_PARTIAL:-}" ] || : > "$d/partial"\nexit "${DUP_RC:-0}"\n' > "$t11c/dup.sh"; chmod +x "$t11c/dup.sh"
t11run() { ( SNAP_COMMON="$t11c" SNAP_DATA="$t11d" DUP_PY="$t11c/dup.sh" SNAPCTL_backup_target='sftp://nas/zui' SNAPCTL_backup_encrypt=false main restore "$@" ) 2>&1; }
t11enc() { ( ensure_agent() { return 1; }; SNAP_COMMON="$t11c" SNAP_DATA="$t11d" DUP_PY="$t11c/dup.sh" SNAPCTL_backup_target='sftp://nas/zui' SNAPCTL_backup_encrypt_key=F0F0 main restore "$@" ) 2>&1; }
stamps() { find "$t11d/restored" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l; }
o="$(DUP_RC=1 t11run)"; assert_status "$?" 1 "R8: failed duplicity rc 1"; assert_contains "$o" "Restore failed (duplicity exited non-zero)." "R8: message"
assert_eq "$(stamps)" "0" "R8: failed duplicity leaves no restored/<stamp>"
o="$(t11enc)"; assert_status "$?" 1 "R9: no agent rc 1"; assert_contains "$o" "Cannot decrypt on this device" "R9: message"
assert_eq "$(stamps)" "0" "R9: a device that cannot decrypt leaves no restored/<stamp>"
t11enc --into "$t11/new" >/dev/null; _rc=0; [ ! -e "$t11/new" ] || _rc=1; assert_status "$_rc" 0 "R9: nor the --into folder it would have made"
mkdir "$t11/mine"; DUP_RC=1 t11run --into "$t11/mine" >/dev/null
_rc=0; [ -d "$t11/mine" ] || _rc=1; assert_status "$_rc" 0 "R10: an --into folder that existed before is never removed"
DUP_RC=1 t11run --into "$t11/made" >/dev/null; _rc=0; [ ! -e "$t11/made" ] || _rc=1; assert_status "$_rc" 0 "R10: an --into folder this run made is removed when still empty"
DUP_RC=1 DUP_PARTIAL=1 t11run >/dev/null; assert_eq "$(stamps)" "1" "R11: a folder with partial files stays for inspection"
_rc=0; [ -e "$(find "$t11d/restored" -mindepth 1 -maxdepth 1)/partial" ] || _rc=1; assert_status "$_rc" 0 "R11: with its file"
o="$(t11run --into "$t11/ok")"; assert_status "$?" 0 "R12: a good restore still works"; _rc=0; [ -d "$t11/ok" ] || _rc=1; assert_status "$_rc" 0 "R12: and keeps the folder it made"
rm -rf "$t11"

```

- [ ] **Step 2: Run, see it fail.** `bash tests/backup_test.sh` → 4 failed: R8 (folder
  left), R9 (folder left), R9 (`--into` folder made), R10 (made folder left). The others
  pass; `234 passed, 4 failed`.

- [ ] **Step 3: Implement.** In `src/bin/backup`, `restore` arm, replace everything from
  the line `mkdir -p "$dest" 2>/dev/null || { ui_err "Cannot create $dest"; exit 1; }` down
  to the `fi` that closes `if ! eval "$(build_restore_cmd "$dest" "$rtime")"; then` with:

```bash
            # D10 (W-2): a failed restore leaves no empty folder. The folder is made after the
            # agent check, and removed again when duplicity fails, only if this run made it and
            # it is still empty (rmdir refuses a folder with partial files: they stay to be looked at).
            local made=1 noenc=0
            if [ -d "$dest" ]; then
                made=0
                ra="$(ls -A "$dest" 2>/dev/null)"
                [ -z "$ra" ] || { ui_err "$dest is not empty — choose an empty directory"; exit 1; }
            fi
            if encryption_args 2>/dev/null | grep -q -- '--no-encryption'; then noenc=1; fi
            # Decryption needs the staged gpg-agent (see build_restore_cmd).
            if [ "$noenc" -eq 0 ] && ! ensure_agent; then
                ui_err "Cannot decrypt on this device. Restore on another machine instead:"
                ui_print "  duplicity restore $(redact_url "$(cfg target)") <dest-dir>   # with your private key in that machine's keyring" >&2
                exit 1
            fi
            mkdir -p "$dest" 2>/dev/null || { ui_err "Cannot create $dest"; exit 1; }
            if [ "$noenc" -eq 1 ]; then
                ui_print "Restoring into ${dest} (no encryption)." >&2
            else
                ui_print "Restoring into ${dest}; you may be prompted for your GPG key passphrase." >&2
            fi
            # shellcheck disable=SC2294
            if ! eval "$(build_restore_cmd "$dest" "$rtime")"; then
                if [ "$made" -eq 1 ]; then rmdir "$dest" 2>/dev/null || true; fi
                ui_err "Restore failed (duplicity exited non-zero)."
                exit 1
            fi
```

  The messages and their order for a user are unchanged, except that a device that cannot
  decrypt now hears that before «Cannot create».

  In `CLAUDE.md`, §User commands:

```text
OLD: writes into `$SNAP_DATA/restored/<stamp>`, never the live backup dir.
NEW: writes into `$SNAP_DATA/restored/<stamp>`, never the live backup dir; a restore that fails leaves no empty folder (the folder is made after the gpg-agent check, and removed again when duplicity fails and it is still empty).
```

- [ ] **Step 4: Run.** `bash tests/backup_test.sh` → `238 passed, 0 failed`; shellcheck clean.
- [ ] **Step 5: Commit.**

```bash
git add src/bin/backup tests/backup_test.sh CLAUDE.md
git commit -m "fix(backup): K10 a failed restore leaves no empty folder (W-2 D10)"
```

**K11 — 03:00 in two places, tied by a test**

- [ ] **Step 6: The test.** In `tests/packaging_test.sh`, add after the line
  `assert_eq "$(yq '.apps.backup-timer.timer' "$Y")" "03:00" "D8: backup timer at 03:00"`:

```bash
assert_eq "$(grep -c "runs daily at $(yq '.apps.backup-timer.timer' "$Y") " "$ROOT/src/bin/backup")" "1" "W-2 D11: backup status names the time the timer in snapcraft.yaml has"
```

- [ ] **Step 7: Run.** `bash tests/packaging_test.sh` → `72 passed, 0 failed` (the two agree today).
- [ ] **Step 8: Prove it.** Change `runs daily at 03:00` to `runs daily at 04:00` in
  `src/bin/backup` (M7), run the suite → `FAIL: W-2 D11: …`, `71 passed, 1 failed`; then
  `git checkout -- src/bin/backup`.
- [ ] **Step 9: Commit.** `git commit -am "test(packaging): K11 tie the status text to the timer's time (W-2 D11)"`

**K13 (backup) — `status` calls `retention`**

- [ ] **Step 10: Tests.** In `tests/backup_test.sh`, replace line 133
  (`assert_contains "$out" "3" "status: default retention"`, which any `3` in the output
  satisfies) with:

```bash
_rc=0; printf '%s\n' "$out" | grep -Eq 'retention \(full chains\)[[:space:]]+3$' || _rc=1; assert_status "$_rc" 0 "status: default retention is 3 (the row, not any 3 in the output)"
```

  and add after the `rm -rf "$t11"` line of Step 1:

```bash
_rc=0; SNAPCTL_backup_retention=5 cmd_status | grep -Eq 'retention \(full chains\)[[:space:]]+5$' || _rc=1; assert_status "$_rc" 0 "K13: status shows the configured retention"
```

  Both pass on today's code: this is a refactor. They are proven in Step 12.

- [ ] **Step 11: Implement.** In `src/bin/backup`, `cmd_status`: drop `retention` from the
  `local` line, delete the line `retention="$(cfg retention)"`, and replace
  `"${retention:-3}"` with `"$(retention)"`.
- [ ] **Step 12: Run and prove.** `bash tests/backup_test.sh` → `239 passed, 0 failed`.
  Then, in `retention()`, change `echo "${v:-3}"; }` to `echo "${v:-9}"; }` (N5) and run →
  `FAIL: status: default retention is 3 …`, `238 passed, 1 failed`. Change the `9` back by
  hand (not with `git checkout`: Step 11 is not committed yet) and run again →
  `239 passed, 0 failed`.
- [ ] **Step 13: Commit.** `git commit -am "refactor(backup): K13 status takes the retention default from retention() (W-2)"`

---

### Task 7: Navigator and `help` (K12, K13) — «claude»

**Files:**
- Modify: `src/bin/ui` (`nav_settings`, `nav_set_apply`, `nav_mqtt`), `src/bin/help:37-39`, `CLAUDE.md`
- Test: `tests/ui_nav_test.sh`, `tests/help_test.sh`

**Interfaces:**
- Consumes: `nav_shown` (Task 5).
- Produces (`bin/ui`): `nav_edit_value <label> <type> <current>` prints the new value; rc 2
  when cancelled. `nav_offer_restart` (no arguments).

**K12 — one edit widget, one restart offer**

- [ ] **Step 1: Failing tests.** In `tests/ui_nav_test.sh`, insert before the line
  `# N16: TERM=dumb -> explanation, rc 2`:

```bash
# W-2 D12: MQTT edits start from the current value, like Settings; the password never does (the yq stub reads "old")
: > "$GUM_LOG"; printf '%s\n' "mqtt.host" "← Back" > "$MQ"; printf 'broker.local\n' > "$MI"
UI_ASSUME_TTY=1 GUM_CONFIRM=1 GUM_CHOOSE_QUEUE="$MQ" GUM_INPUT_QUEUE="$MI" nav_mqtt >/dev/null 2>&1
assert_contains "$(cat "$GUM_LOG")" "input --value old --header mqtt.host = " "N20: mqtt.host edit starts from the current value"
: > "$GUM_LOG"; printf '%s\n' "mqtt.auth" "true" "← Back" > "$MQ"
UI_ASSUME_TTY=1 GUM_CONFIRM=1 GUM_CHOOSE_QUEUE="$MQ" nav_mqtt >/dev/null 2>&1
assert_contains "$(cat "$GUM_LOG")" "choose --selected old " "N20: mqtt.auth edit preselects the current value"
: > "$GUM_LOG"; printf '%s\n' "mqtt.password" "← Back" > "$MQ"; printf 'newpw\n' > "$MI"
out="$(UI_ASSUME_TTY=1 GUM_CONFIRM=1 GUM_CHOOSE_QUEUE="$MQ" GUM_INPUT_QUEUE="$MI" nav_mqtt 2>&1)"
assert_contains "$(grep '^input' "$GUM_LOG")" "input --password --header mqtt.password = " "N21: the password is asked for hidden"
assert_not_contains "$(grep '^input' "$GUM_LOG")" "--value" "N21: the password edit never pre-fills"
assert_not_contains "$(grep '^input' "$GUM_LOG")" "old" "N21: the stored password never reaches gum"
assert_contains "$out" "mqtt.password set to (hidden)" "N21: and is not echoed back"

```

- [ ] **Step 2: Run, see it fail.** `bash tests/ui_nav_test.sh` → `78 passed, 2 failed` (N20 ×2; N21 guards).

- [ ] **Step 3: Implement.** In `src/bin/ui`, insert above `nav_settings() {`:

```bash
nav_edit_value() {             # $1 label, $2 type (bool | secret | anything else), $3 current value -> the new value;
                               # rc 2 when cancelled. An edit starts from the current value; a secret is never pre-filled.
    case "$2" in
        bool)   ui_choose --selected "$3" "$1 =" "" "true" "false" ;;
        secret) ui_input --password "$1 = " ;;
        *)      ui_input --value "$3" "$1 = " ;;
    esac
}

nav_offer_restart() {          # after a change the daemon reads at start: offer the restart, or say when it applies
    case "$(service_state)" in
        *" active") if ui_confirm "Restart $SNAP_NAME to apply?"; then "${NAV_BIN:-$SNAP/bin}/restart"; fi ;;
        *) ui_print "Takes effect when the service starts." ;;
    esac
}

```

  In `nav_settings`, the `Edit)` arm (the `if [ "$type" = bool ] … fi` of nine lines and the
  `nav_set_apply` line) becomes:

```bash
            Edit)
                new="$(nav_edit_value "$key" "$type" "$raw")" || continue
                nav_set_apply "$key" "$new" set ;;
```

  In `nav_set_apply`, the `daemon)` arm (five lines, `case "$(service_state)" … esac ;;`) becomes:

```bash
        daemon) nav_offer_restart ;;
```

  In `nav_mqtt`, replace the three edit lines (`if [ "$type" = bool ]; then new=… fi`) and
  the `if mqtt_set …` block down to its `else` with:

```bash
        cur=""; [ "$type" = secret ] || cur="$(mqtt_get "$path")"     # the password is never read for the edit
        new="$(nav_edit_value "$path" "$type" "$cur")" || continue
        if mqtt_set "$path" "$new" "$type"; then
            local shown="$new"; [ "$type" = secret ] && [ -n "$new" ] && shown="(hidden)"
            ui_ok "$path set to $shown"
            nav_offer_restart
        else
```

  (`cur` is already in `nav_mqtt`'s `local` line. `running` stays: the warning at the top
  of the loop uses it.)

  In `CLAUDE.md`, §User commands:

```text
OLD: snapd runs no hook for an app's `snapctl set`, so the navigator validates with the same `validate_config`
NEW: the Settings and MQTT sections share one edit widget and one restart offer (`nav_edit_value`, `nav_offer_restart` in `src/bin/ui`): an edit starts from the current value, a secret or password is never pre-filled; snapd runs no hook for an app's `snapctl set`, so the navigator validates with the same `validate_config`
```

- [ ] **Step 4: Run.** `bash tests/ui_nav_test.sh` → `80 passed, 0 failed`; shellcheck clean.
- [ ] **Step 5: Commit.**

```bash
git add src/bin/ui tests/ui_nav_test.sh CLAUDE.md
git commit -m "refactor(ui): K12 one edit widget and one restart offer; MQTT edits start from the current value (W-2 D12)"
```

**K13 (help) — ask for the service state once**

- [ ] **Step 6: Failing test.** In `tests/help_test.sh`, insert before the line
  `# D13/D14: state-dependent opening block and sudo-marked rows`:

```bash
# W-2 K13: help asks snapd for the service state once
: > "$SNAP_DATA/svc.calls"
( snapctl() { case "$1" in services) echo x >> "$SNAP_DATA/svc.calls"; printf 'Service  Startup  Current  Notes\nzwave-js-ui.zwave-js-ui  enabled  active  -\n' ;; *) : ;; esac; }; plugs_connected() { :; }; main >/dev/null )
assert_eq "$(grep -c x "$SNAP_DATA/svc.calls")" "1" "S1: one service-state call per help run"

```

- [ ] **Step 7: Run, see it fail.** `bash tests/help_test.sh` → `44 passed, 1 failed` (it counts 2).
- [ ] **Step 8: Implement.** In `src/bin/help`, `main`, replace the `ui_header` line, the
  `echo` and the `case "$(service_state)" in` line with:

```bash
    local state; state="$(service_state)"
    ui_header "$SNAP_NAME" "$(snap_version) · $state"
    echo
    case "$state" in
```

- [ ] **Step 9: Run.** `bash tests/help_test.sh` → `45 passed, 0 failed`.
- [ ] **Step 10: Commit.** `git commit -am "refactor(help): K13 ask for the service state once (W-2)"`

---

### Task 8: `snapcraft.yaml` comments, and the docs check (K15) — «claude»

**Files:**
- Modify: `snap/snapcraft.yaml:153-154,166-167,181,184-189,278`
- Test: `tests/packaging_test.sh`

- [ ] **Step 1: Failing tests.** In `tests/packaging_test.sh`, insert before the line
  `RJ="$ROOT/renovate.json"`:

```bash
# W-2 K15: no commented-out code, no unused build variable in snapcraft.yaml
assert_eq "$(grep -cE 'DEBUG_BUILD|\.yarn|#cat |Add extra debugging|exclusions below' "$Y")" "0" "K15: dead lines gone from snapcraft.yaml"
assert_eq "$(yq '.parts.zwave-js-ui.build-environment // "none"' "$Y")" "none" "K15: the zwave-js-ui part sets no build variable"
assert_eq "$(yq '.parts.zwave-js-ui.override-build' "$Y" | grep -c '^ *#')" "0" "K15: its build script holds no comment lines"
assert_eq "$(yq '.parts.zwave-js-ui.override-build' "$Y" | grep -c 'craftctl default')" "1" "K15: and still runs the npm plugin"
assert_eq "$(yq '.layout | keys | join(" ")' "$Y")" "/usr/local/share/.cache/npm /usr/share/iproute2" "K15: the two layouts are unchanged"
# W-2 docs: CLAUDE.md names the shared helpers and no removed one
for _p in export_or_unset https_on backup_target_pw_kind redact_url nav_edit_value; do assert_contains "$(cat "$C")" "$_p" "W-2: CLAUDE.md names $_p"; done
for _p in ZWAVE_JS_CONF BACKUP_TARGET_PW_RE "seeds again"; do assert_not_contains "$(cat "$C")" "$_p" "W-2: CLAUDE.md no longer names $_p"; done
```

- [ ] **Step 2: Run, see it fail.** `bash tests/packaging_test.sh` → `82 passed, 3 failed`
  (the first three K15 lines). The docs lines pass already: Tasks 2–7 wrote those sentences.
  If one of them fails, the sentence of that task is missing: add it as that task says.

- [ ] **Step 3: Implement.** In `snap/snapcraft.yaml` delete, and nothing else:
  - under `layout:`, the two lines `#/usr/local/share/.yarn: ?? …` and `#symlink: $SNAP/lib/node_modules`;
  - in the `zwave-js-ui` part, the two lines `build-environment:` and `- DEBUG_BUILD: "false"`;
  - in its `override-build`, the line `#cat "${CRAFT_PART_BUILD}/package.json"`, and the
    five lines from `#! Add extra debugging` to `# fi` with the empty line above them. The
    script is then the `ZUIV=… yq -i …` line, an empty line, `craftctl default`;
  - in the `backup-deps` part's `stage:`, the comment line that starts
    `# (Dead-weight removal lives in the declarative` and ends `exclusions below.)`.

- [ ] **Step 4: Run.** `bash tests/packaging_test.sh` → `85 passed, 0 failed` (its D13 test
  still finds each Renovate manager exactly once). `git diff --stat snap/snapcraft.yaml` →
  `12 deletions`, no insertion.
- [ ] **Step 5: Commit.**

```bash
git add snap/snapcraft.yaml tests/packaging_test.sh
git commit -m "chore(snap): K15 drop commented-out code and the unused DEBUG_BUILD variable (W-2)"
```

---

### Task 9: Whole-branch check: suites, shellcheck, mutation table, `main` merged in — «claude»

**Files:** none changed, unless `main` moved (Step 4).

- [ ] **Step 1: All suites** (the command in Global constraints). Expected:

| Suite | Baseline | Now |
|---|---|---|
| backup | 222 | 239 |
| catalog | 107 | 211 |
| env_wrapper | 29 | 57 |
| functions | 43 | 49 |
| help | 40 | 45 |
| hooks | 235 | 317 |
| logs | 71 | 71 |
| packaging | 69 | 85 |
| service_cmds | 12 | 12 |
| ui_nav | 66 | 80 |
| ui | 99 | 99 |
| **Total** | **993** | **1,265** |

  Every suite `0 failed`.

- [ ] **Step 2: shellcheck, as CI runs it.**
  `shellcheck --severity=warning -x src/bin/* src/hooks/* src/helper/* tests/*.sh tests/lib/*.sh` → no output, rc 0.

- [ ] **Step 3: The mutation table.** Save the script in the Appendix to your scratchpad as
  `w2-mutations.sh` and run it from the build worktree's root:

```bash
flock -w 1500 /tmp/claude-1000/chim-suites.lock bash <scratchpad>/w2-mutations.sh 12
```

  It copies HEAD once per mutation into `<main checkout>/.worktrees/w2-mut/<id>` (ignored by
  git, removed at the end), applies one edit there, runs the suites named, and prints one
  row per mutation. It runs the copies in parallel: about 9 minutes with 8 jobs on the
  laptop (14 cores), less with 12. Expected last line: `ALL MUTATIONS CAUGHT`. A row with
  `NO EDIT` means the code no longer has the line the edit looks for: fix the edit in the
  script to match the code (say so in the report), never the code to match the edit. A row
  with `(NOT CAUGHT)` is a finding: add the missing test in the task that owns the code.
  One id alone: `bash <scratchpad>/w2-mutations.sh 4 '^N5$'`.

| Id | What is broken | File | Must fail |
|---|---|---|---|
| M1b | `post-refresh` does not seed | `src/hooks/post-refresh` | hooks (P2, Q4) |
| M4a | `TZ` never exported | `src/helper/env-wrapper` | env_wrapper (V1) |
| M4b | `MQTT_NAME` never exported | same | env_wrapper (V2) |
| M4c | `HOST`, `PORT` never exported | same | env_wrapper (V5, E4, E5) |
| M4d | `export_or_unset` exports empty values | same | env_wrapper (X1, V1, V2) |
| M4e | `FORCE_DISABLE_SSL` never exported | same | env_wrapper (V4) |
| M4f | `HTTPS` never exported | same | env_wrapper (V3) |
| M5b | only one namespace asked | `src/helper/catalog` | hooks (U2, U6), catalog (U11) |
| M6 | `help` asks the state twice | `src/bin/help` | help (S1) |
| M7 | status says 04:00 | `src/bin/backup` | backup (B5), packaging (D11) |
| M8 | the «Testing …» line is back | `src/helper/functions` | hooks (Q1, Q2) |
| M9 | `mqtt.name` seeded again | same | hooks (Q1, Q2) |
| N1 | `help` treats the state as unknown | `src/bin/help` | help (D13) |
| N2 | Settings never offers a restart | `src/bin/ui` | ui_nav (N4) |
| N3 | MQTT never offers a restart | same | ui_nav (N15) |
| N4 | a text edit loses its pre-fill | same | ui_nav (N10, N20) |
| N5 | retention falls back to 9 | `src/bin/backup` | backup (status row) |
| N6 | `redact_url` does nothing | `src/helper/functions` | backup, catalog, help, ui_nav |
| N7 | the password rule never matches | `src/helper/catalog` | catalog, hooks |
| N8 | `https_on` ignores force-disable | `src/helper/functions` | functions (H2), help (D6), env_wrapper (V3, E9) |
| X1 | `export_or_unset` never unsets | `src/helper/env-wrapper` | env_wrapper (X1) |
| X3 | `SERVER_SSL` exported again | same | env_wrapper (X3) |
| X5 | `ZWAVE_JS_CONF` exported again | `src/helper/functions` | functions (D2) |
| X6 | the `npm` branch is back | `src/helper/env-wrapper` | env_wrapper (X4) |
| X7 | the SSL variables are not cleared first | same | env_wrapper (X5, X3) |
| E7 | an unset cookie setting no longer follows HTTPS | same | env_wrapper (E6) |
| Q4 | `post-refresh` seeds twice | `src/hooks/post-refresh` | hooks (Q4) |
| U10 | `sort -u` is back | `src/helper/catalog` | catalog (U10, U11) |
| D1 | CLAUDE.md lists `pre-refresh` again | `CLAUDE.md` | packaging (D1) |
| D8a | no «could not be made owner-only» line | `src/helper/functions` | hooks (M5, M8) |
| D8b | what is left is not counted | same | hooks (M5, M8) |
| P2a | part 2 of the rule never matches | `src/helper/catalog` | catalog (T6), hooks (B7, C10) |
| P2b | no rsync exception | same | catalog (T7), hooks (B8) |
| P2c | no `rclone` exemption | same | catalog (T7), hooks (B8) |
| P2d | a leading `[IPv6]` is not skipped | same | catalog (T7) |
| P1a | user info ends at the first `@` | same | catalog (T5, T8), hooks (B9) |
| P1b | an empty password counts | same | catalog (T5, T7) |
| G1 | the migration also tries a cut-short password | same | hooks (B7) |
| S1 | no own log line for a cut-short password | same | hooks (B7) |
| R1 | `help` prints `backup.target` raw | `src/bin/help` | help (T1) |
| R2 | the navigator's list prints it raw | `src/bin/ui` | ui_nav (N19) |
| R3 | `nav_shown` does not redact | same | ui_nav (N19) |
| R4 | `validate_config` echoes a refused non-URL | `src/helper/catalog` | catalog (T9, T3) |
| A1 | the folder is made before the agent check | `src/bin/backup` | backup (R9) |
| A2 | no clean-up after a failed duplicity | same | backup (R8, R10) |
| A3 | the clean-up deletes partial files | same | backup (R11) |
| A4 | an `--into` folder that existed is removed | same | backup (R10) |
| E1 | a true/false edit loses its preselection | `src/bin/ui` | ui_nav (N12, N20) |
| E2 | a secret edit is pre-filled | same | ui_nav (N11) |
| E3 | the MQTT password is read and pre-filled | same | ui_nav (N21) |
| T1 | the timer moves to 04:00 | `snap/snapcraft.yaml` | packaging (D8, D11) |

  The spec's M2, M3 and M5a are not mutations any more: they are what Tasks 2 and 3 did.

- [ ] **Step 4: Merge `main` in** (Joachim's rule: he reviews what will land).

```bash
git fetch origin
git merge origin/main
```

  No conflict expected while `main` is d025b33. If `main` moved: resolve by adapting this
  branch to `main`'s shape, never the other way; then repeat Steps 1–3 and report the new numbers.

- [ ] **Step 5: Push and open the PR against `main`.** The body lists K1–K15 with one line
  each, the behaviour changes (D2, D3, D6, D8, D9, D10, D12), the suite table and the
  mutation table's last line. Do not merge. The build (`gate`) runs on three architectures.

- [ ] **Step 6: Report** on the wish: the suite table, shellcheck's result, the mutation
  table, the PR number. Remove nothing else: the build worktree stays until the PR is merged.

---

## Appendix: the mutation script (Task 9 Step 3, acceptance step S2)

The `run` lines are matched against the code as Tasks 2–8 write it.

```bash
#!/usr/bin/env bash
# W-2 mutation table. Run from the build worktree's root: bash <this file> [jobs] [id-regex]
# Each mutation gets its own copy of HEAD under <main checkout>/.worktrees/w2-mut/<id> (ignored
# by git), is applied there with one perl edit, and the named suites must then FAIL.
set -u
ROOT="$(git rev-parse --show-toplevel)"; JOBS="${1:-8}"; ONLY="${2:-.}"
MUT="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/.worktrees/w2-mut"; rm -rf "$MUT"; mkdir -p "$MUT"

mut() {   # <id> <file> <perl -0 edit> <suite>...   (a suite is tests/<suite>_test.sh)
    local id="$1" file="$2" edit="$3" d="$MUT/$1" s fails=0 out; shift 3
    mkdir -p "$d"; git -C "$ROOT" archive HEAD | tar -x -C "$d"
    cp "$d/$file" "$d/.orig" 2>/dev/null || : > "$d/.orig"
    ( cd "$d" && perl -0pi -e "$edit" "$file" ) 2>/dev/null
    if cmp -s "$d/$file" "$d/.orig"; then echo "$id|$file|NO EDIT: the mutation did not apply|-" > "$MUT/$id.res"; return; fi
    out=""
    for s in "$@"; do
        fails="$(cd "$d" && bash "tests/${s}_test.sh" 2>&1 | grep -c '^FAIL')"
        out="$out $s:$fails"
        [ "$fails" -gt 0 ] || out="$out(NOT CAUGHT)"
    done
    echo "$id|$file|$out" > "$MUT/$id.res"
}
run() { [[ "$1" =~ $ONLY ]] || return 0; while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do wait -n; done; mut "$@" & }

F=src/helper/functions; W=src/helper/env-wrapper; C=src/helper/catalog; B=src/bin/backup; U=src/bin/ui; H=src/bin/help; P=src/hooks/post-refresh

# --- the spec's table, on the new code ---
run M1b  $P 's/\nsanitize_config\ntest_default_config\n/\nsanitize_config\n/'                                hooks
run M4a  $W 's/export_or_unset timezone +TZ\n//'                                                             env_wrapper
run M4b  $W 's/export_or_unset mqtt.name +MQTT_NAME\n//'                                                     env_wrapper
run M4c  $W 's/; export HOST//; s/; export PORT//'                                                           env_wrapper
run M4d  $W 's/if \[ -n "\$v" \]; then export "\$2=\$v"; else unset "\$2"; fi/export "\$2=\$v"/'             env_wrapper
run M4e  $W 's/    export FORCE_DISABLE_SSL=true\n/    :\n/'                                                 env_wrapper
run M4f  $W 's/    export HTTPS=true\n/    :\n/'                                                             env_wrapper
run M5b  $C 's/\| awk \x27!seen\[\$0\]\+\+\x27\)/| head -n1)/'                                               hooks catalog
run M6   $H 's/case "\$state" in/case "\$(service_state)" in/'                                               help
run M7   $B 's/runs daily at 03:00/runs daily at 04:00/'                                                     backup packaging
run M8   $F 's/(    RES=\$\(snapctl get \$\{1\}\)\n)/    lprint "Testing \${1}, or setting \${shown}"\n$1/'  hooks
run M9   $F 's/(    testnset_config "server.force-disable-ssl" false\n)/$1    testnset_config "mqtt.name" ""\n/' hooks
run N1   $H 's/local state; state="\$\(service_state\)"/local state; state=unknown/'                         help
run N2   $U 's/        daemon\) nav_offer_restart ;;/        daemon) : ;;/'                                  ui_nav
run N3   $U 's/            ui_ok "\$path set to \$shown"\n            nav_offer_restart\n/            ui_ok "\$path set to \$shown"\n/' ui_nav
run N4   $U 's/\*\)      ui_input --value "\$3" "\$1 = " ;;/*)      ui_input "\$1 = " ;;/'                   ui_nav
run N5   $B 's/echo "\$\{v:-3\}"; \}/echo "\${v:-9}"; }/'                                                    backup
run N6   $F 's/(redact_url\(\) \{[^\n]*\n)/$1    printf "%s" "\$1"; return 0\n/'                             backup catalog help ui_nav
run N7   $C 's/(backup_target_pw_kind\(\) \{[^\n]*\n)/$1\treturn 0\n/'                                       catalog hooks
run N8   $F 's/ && \[ "\$\(snapctl get server.force-disable-ssl 2>\/dev\/null\)" != true \]\n\}/\n}/'        functions help env_wrapper
# --- new in this wave ---
run X1   $W 's/; else unset "\$2"; fi/; fi/'                                                                 env_wrapper
run X3   $W 's/unset HTTPS FORCE_DISABLE_SSL USE_SECURE_COOKIE SERVER_SSL\n/unset HTTPS FORCE_DISABLE_SSL USE_SECURE_COOKIE\nexport SERVER_SSL="\$(snapctl get server.ssl)"\n/' env_wrapper
run X5   $F 's/(function lprint \{)/export ZWAVE_JS_CONF="\${SNAP}\/x"\n$1/'                                 functions
run X6   $W 's/(\numask 077\nexec )/\nif [ "\$(basename "\${1}")" = "npm" ]; then cd "\${SNAP}\/lib\/node_modules\/zwave-js-ui" || exit 1; fi$1/' env_wrapper
run X7   $W 's/unset HTTPS FORCE_DISABLE_SSL USE_SECURE_COOKIE SERVER_SSL\n//'                                 env_wrapper
run E7   $W 's/ \|\| \[ -z "\$\{COOKIE_CFG\}" \]//'                                                          env_wrapper
run Q4   $P 's/(migrate_backup_password\n)/test_default_config\n$1/'                                         hooks
run U10  $C 's/awk \x27!seen\[\$0\]\+\+\x27/sort -u/'                                                        catalog
run D1   CLAUDE.md 's/(- \x60install\x60 — )/- \x60pre-refresh\x60 — seeds defaults.\n$1/'                            packaging
run D8a  $F 's/        if \[ "\$\{left\}" -gt 0 \]; then lprint [^\n]*\n//'                                  hooks
run D8b  $F 's/        left="\$\(_loose_entries "\$\{d\}"\)"\n/        left=0\n/'                            hooks
run P2a  $C 's/\tif \[ -n "\$port" \] && ! \[\[ "\$port" =~ \^\[0-9\]\+\$ \]\]; then echo cut; fi\n//'       catalog hooks
run P2b  $C 's/\tif \[\[ "\$scheme" == \*rsync\* \]\][^\n]*\n//'                                             catalog hooks
run P2c  $C 's/\t\[ "\$scheme" != rclone \] \|\| return 0[^\n]*\n//'                                         catalog hooks
run P2d  $C 's/\tif \[\[ "\$host" == \\\[\*\\\]\* \]\][^\n]*\n//'                                            catalog
run P1a  $C 's/"\$\{auth%\@\*\}" == \*:\?\*/"\${auth%%\@*}" == *:?*/'                                        catalog hooks
run P1b  $C 's/== \*:\?\* \]\]; then echo userinfo/== *:* ]]; then echo userinfo/'                           catalog
run G1   $C 's/\[ "\$\(backup_target_pw_kind "\$target"\)" = userinfo \] \|\| return 0/[ -n "\$(backup_target_pw_kind "\$target")" ] || return 0/' hooks
run S1   $C 's/if \[ "\$key" = backup.target \] && \[ "\$\(backup_target_pw_kind "\$val"\)" = cut \]; then/if false; then/' hooks
run R1   $H 's/        \[ "\$key" = backup.target \] && cur="\$\(redact_url "\$cur"\)"[^\n]*\n//'            help
run R2   $U 's/v="\$\(nav_shown "\$k" "\$\(snapctl get "\$k" 2>\/dev\/null\)"\)"/v="\$(snapctl get "\$k" 2>\/dev\/null)"/' ui_nav
run R3   $U 's/    elif \[ "\$1" = backup.target \]; then redact_url "\$2"\n//'                              ui_nav
run R4   $C 's/got \$\(redact_url "\$val"\)"/got \$val"/'                                                    catalog
run A1   $B 's/(            if encryption_args 2>\/dev\/null \| grep -q -- \x27--no-encryption\x27; then noenc=1; fi\n)/            mkdir -p "\$dest"\n$1/' backup
run A2   $B 's/                if \[ "\$made" -eq 1 \]; then rmdir "\$dest" 2>\/dev\/null \|\| true; fi\n//'  backup
run A3   $B 's/rmdir "\$dest" 2>\/dev\/null \|\| true/rm -rf "\$dest"/'                                      backup
run A4   $B 's/            if \[ -d "\$dest" \]; then\n                made=0\n/            if [ -d "\$dest" ]; then\n/' backup
run E1   $U 's/bool\)   ui_choose --selected "\$3" /bool)   ui_choose /'                                     ui_nav
run E2   $U 's/secret\) ui_input --password "\$1 = " ;;/secret) ui_input --value "\$3" "\$1 = " ;;/'         ui_nav
run E3   $U 's/cur=""; \[ "\$type" = secret \] \|\| cur=/cur=/; s/secret\) ui_input --password "\$1 = " ;;/secret) ui_input --password --value "\$3" "\$1 = " ;;/' ui_nav
run T1   snap/snapcraft.yaml 's/timer: "03:00"/timer: "04:00"/'                                              packaging
wait

printf '| Id | File | Suites: FAIL lines |\n|---|---|---|\n'
bad=0
for r in $(ls "$MUT"/*.res | sort -V); do
    IFS='|' read -r id file res < "$r"; printf '| %s | %s |%s |\n' "$id" "$file" "$res"
    case "$res" in *"NO EDIT"*) bad=1 ;; esac
    case "$res" in *:[1-9]*) ;; *) bad=1 ;; esac
done
rm -rf "$MUT"
[ "$bad" -eq 0 ] && echo "ALL MUTATIONS CAUGHT" || { echo "A MUTATION WAS NOT CAUGHT OR DID NOT APPLY"; exit 1; }
```
