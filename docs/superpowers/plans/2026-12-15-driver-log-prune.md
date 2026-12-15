# Driver-log prune survives a snap refresh (W-15) — implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** After a snap refresh, Z-Wave JS prunes its driver and Zniffer logs again, and the
refresh that brings the fix removes the pile that has built up.

**Architecture:** `env-wrapper` spells the log folder through `/var/snap/zwave-js-ui/current`
when `current` is this revision, so the absolute paths the rotate library stores never go
stale again. Two new `post-refresh` steps in `src/helper/functions` repair what is already
broken: `drop_stale_log_audits` deletes audit files that name a revision folder, and
`prune_driver_logs` deletes dated `zwavejs_`/`zniffer_` logs older than the user's retention.
Both always return 0.

**Tech stack:** bash, `yq` v4 (snap), GNU `find`. Tests: `tests/lib/assert.sh` harness.

**Spec:** `docs/superpowers/specs/2026-12-15-driver-log-prune-design.md` (Joachim approved it
at 0cd6041; the slot-4 review amendments are at 4e46152, D3/D7 amended, D13–D15). Read
§Design, the decisions record and §Tests before Task 1.

## Global constraints

- Engine: every task is tagged **«claude»**. This repo's builds run on Claude.
- Build in its own worktree on a **new** branch from `origin/main`: `.worktrees/w15-log-prune-build`,
  branch `fix/w15-log-prune`. Never build on `docs/w15-log-prune-spec`; never touch `main`.
- Hook rule (CLAUDE.md, spec §Hook rules): every new `post-refresh` step logs with `lprint`,
  carries on, and **always returns 0**. A failing `post-refresh` makes snapd undo the refresh.
- Never log a `settings.json` value other than the retention number (spec anti-goals). Never
  print `settings.json` while working.
- Tests put `SNAP_DATA` under the checkout (`$ROOT/tests/.tmp.XXXXXX`), never `/tmp`: the
  `yq` snap cannot read the host `/tmp`.
- Retention (D13): a JSON number `v` with `1 ≤ v ≤ 365` gives `floor(v)` days; anything
  else gives 7.
- Gate (D7 amended): `zwavejs` needs `.zwave.logEnabled` missing or `true` **and**
  `.zwave.logToFile == true`. `zniffer` needs `.zniffer.enabled == true`, `.zniffer.logEnabled`
  missing or `true`, **and** `.zniffer.logToFile == true`.
- Names pruned: exactly `<prefix>_YYYY-MM-DD.log` and `<prefix>_YYYY-MM-DD.log.gz`, top level
  of `$SNAP_DATA/logs/zwavejs` only, regular files only, age `-mmin +$((days*1440))` (D14).
- Stale audit files (D5): `zwavejs_logrotate.json`, `zniffer_logrotate.json`,
  `zui-logs.audit.json` whose text contains `<dirname $SNAP_DATA>/` + `x?[0-9]+` + `/`.
- `shellcheck --severity=warning -x src/bin/* src/hooks/* src/helper/* tests/*.sh tests/lib/*.sh`
  stays clean (CI's `lint-test`).

## Review focus

The spec does not pin these inputs and no task's tests cover them yet. Each line's test is
added in the task named.

1. **`.zwave` is not an object** (`{"zwave":"x"}`, a hand-edited file). yq v4.49.2 reads the
   gate as `false` (rc 0), so the prefix is skipped. Expect rc 0 and nothing deleted. Only
   invalid JSON logs «Could not read the zwave log settings». Test: the `{"zwave":"x"}` row of
   L7, Task 3.
2. **A dated log name with no date-shaped middle** (`zwavejs_latest.log.gz`,
   `zwavejs_2026-12.log.gz`): expect it kept, because only Z-Wave JS's own names are pruned.
   Test **L3b**, Task 3.
3. **A file with a future mtime** (clock skew, a restored backup): expect it kept. Test
   **L3c**, Task 3.
4. **An audit file that names `current/` and also an old revision** (half old, half new
   entries): expect it dropped. Any revision path makes it stale. Test **L2b**, Task 2.
5. **Tests run as root**: `chmod 555` does not stop root, so L9 would fail falsely. Expect L9
   to skip, with a line saying so, when `id -u` is 0. CI and the laptop run as a user. Task 3.

---

## Setup (before Task 1)

- [ ] From the main checkout:

```bash
cd /home/joachimmgg/Development/giaever-online-iot/zwave-js-ui
git fetch origin
git worktree add -b fix/w15-log-prune .worktrees/w15-log-prune-build origin/main
cd .worktrees/w15-log-prune-build
git checkout origin/docs/w15-log-prune-spec -- \
  docs/superpowers/specs/2026-12-15-driver-log-prune-design.md \
  docs/superpowers/plans/2026-12-15-driver-log-prune.md
git commit -m "docs: W-15 spec and plan (driver-log prune)"
```

- [ ] Baseline: `for t in tests/*_test.sh; do echo "== $t"; bash "$t" || exit 1; done`.
  Every file ends `N passed, 0 failed`. If one does not, stop and report it: it is not this
  wish's to fix.

---

### Task 1: Log folder through `current` (env-wrapper) — «claude»

**Files:**
- Modify: `src/helper/env-wrapper:68`
- Modify: `src/bin/logs:69-71` (comment only)
- Test: `tests/env_wrapper_test.sh`

**Interfaces:**
- Consumes: `SNAP_DATA`, `SNAP_REVISION`, `STORE_DIR` (snapd and the app's `environment:`).
- Produces: `ZWAVEJS_LOGS_DIR` = `<dirname SNAP_DATA>/current/logs/zwavejs` when
  `basename SNAP_DATA == SNAP_REVISION` and `realpath -e <parent>/current` is non-empty and
  equals `realpath -e SNAP_DATA`; otherwise `${STORE_DIR}/logs/zwavejs`, as today.

- [ ] **Step 1: Write the failing tests.** In `tests/env_wrapper_test.sh`, replace line 9's
  trap with:

```bash
LD="$(mktemp -d "$ROOT/tests/.tmp.XXXXXX")"     # W-15 layout under the checkout, not /tmp
trap 'rm -rf "$SNAP_DATA" "$SNAP_COMMON" "$LD"' EXIT
```

  and insert before the final `finish`:

```bash
# W-15 D3: the driver logs go through <parent>/current only when current IS this revision.
mkdir -p "$LD/1144/logs/zwavejs" "$LD/1138"; ln -s 1144 "$LD/current"
ld_dir() { SNAP_DATA="$LD/1144" STORE_DIR="$LD/1144" SNAP_REVISION="${1:-1144}" run_wrapper | sed -n 's/^ZWAVEJS_LOGS_DIR=//p'; }
assert_eq "$(ld_dir)" "$LD/current/logs/zwavejs" "LD1: current -> this revision: logs through current"
rm "$LD/current"
assert_eq "$(ld_dir)" "$LD/1144/logs/zwavejs" "LD2: no current -> today's path"
ln -s 1144 "$LD/current"
assert_eq "$(ld_dir 1145)" "$LD/1144/logs/zwavejs" "LD3: SNAP_REVISION is not SNAP_DATA's last component -> today's path"
ln -sfn 1138 "$LD/current"
assert_eq "$(ld_dir)" "$LD/1144/logs/zwavejs" "LD4: current -> another revision -> today's path"
ln -sfn 1144 "$LD/current"
assert_eq "$(realpath "$(ld_dir)")" "$(realpath "$LD/1144/logs/zwavejs")" "LD5: same folder the logs command reads"
```

  `STORE_DIR` must be set (spec Tests): the daemon app's environment sets it, but this harness
  does not, and without it the fallback would read `/logs/zwavejs`.

- [ ] **Step 2: Run, see it fail.** `bash tests/env_wrapper_test.sh`
  Expected: `FAIL: LD1: current -> this revision: logs through current`, `28 passed, 1 failed`.
  LD2–LD5 already pass: they pin today's behaviour.

- [ ] **Step 3: Implement.** Replace `src/helper/env-wrapper` line 68 with this. Mutation
  checks M9 and M10 in Task 5 match these lines exactly, so keep them as written:

```bash
# W-15 D3: write the logs through <parent>/current, so the absolute paths the rotate library
# stores in its audit file stay valid in the next revision. Only when current IS this revision.
LOGS_BASE="${STORE_DIR}"
if [ -n "${SNAP_REVISION:-}" ] && [ "$(basename "${SNAP_DATA}")" = "${SNAP_REVISION}" ]; then
    CUR="$(realpath -e "$(dirname "${SNAP_DATA}")/current" 2>/dev/null)"
    if [ -n "${CUR}" ] && [ "${CUR}" = "$(realpath -e "${SNAP_DATA}" 2>/dev/null)" ]; then
        LOGS_BASE="$(dirname "${SNAP_DATA}")/current"
    fi
fi
export ZWAVEJS_LOGS_DIR="${LOGS_BASE}/logs/zwavejs"
unset LOGS_BASE CUR
```

  In `src/bin/logs`, the comment at lines 69-71 says env-wrapper sets
  `ZWAVEJS_LOGS_DIR=$SNAP_DATA/logs/zwavejs`. Change it to say that env-wrapper spells the same
  folder `/var/snap/zwave-js-ui/current/logs/zwavejs` (W-15), and that the default here names
  that folder through `$SNAP_DATA`. No code change in `logs`.

- [ ] **Step 4: Run, see it pass.** `bash tests/env_wrapper_test.sh` → `29 passed, 0 failed`.
  `bash tests/logs_test.sh` → `0 failed`.

- [ ] **Step 5: Commit.**

```bash
git add src/helper/env-wrapper src/bin/logs tests/env_wrapper_test.sh
git commit -m "fix(env-wrapper): W-15 write the driver logs through current (D3)"
```

---

### Task 2: Drop stale audit files (`post-refresh`) — «claude»

**Files:**
- Modify: `src/helper/functions` (new function just above `function test_default_config {`)
- Modify: `src/hooks/post-refresh` (one line after `test_device_priority_dir`)
- Test: `tests/hooks_test.sh` (append before the final `finish`)

**Interfaces:**
- Consumes: `lprint`, `SNAP_DATA`.
- Produces: `drop_stale_log_audits` (no arguments, always returns 0). Log lines, exact:
  `Dropped stale log audit file <path> (it named an old revision folder)` and
  `Could not drop stale log audit file <path>`. Also the test helpers `R LG w15_reset w15_hook
  day aged agedd gone kept audit`, which Task 3 reuses.

- [ ] **Step 1: Write the failing tests.** Append before the final `finish` in
  `tests/hooks_test.sh`:

```bash
# W-15: post-refresh drops stale rotate-library audit files and prunes dated driver logs.
# SNAP_DATA is revision-shaped ($T/1144), its parent $T plays /var/snap/zwave-js-ui.
R="$T/1144"; LG="$R/logs/zwavejs"
w15_reset() {   # $1 settings.json text (default: file logging on, nothing else set)
    chmod -R u+w "$R" 2>/dev/null; rm -rf "$R"; mkdir -p "$LG"; reset_state "${VALID[@]}"
    local s='{"zwave":{"logToFile":true}}'; [ $# -eq 0 ] || s="$1"; printf '%s' "$s" > "$R/settings.json"; }
w15_hook() { SNAP_DATA="$R" run_hook post-refresh; }
day()   { date -d "@$(( $(date +%s) - $1 * 86400 ))" +%F; }                      # $1 days ago -> YYYY-MM-DD
aged()  { touch -d "@$(( $(date +%s) - $2 ))" "$LG/$1"; }                      # $1 name, $2 age in seconds (creates it)
agedd() { aged "$1" $(( $2 * 86400 )); }                                        # $1 name, $2 age in days
gone()  { _rc=0; [ ! -e "$LG/$1" ] || _rc=1; assert_status "$_rc" 0 "$2"; }
kept()  { _rc=0; [ -e "$LG/$1" ] || _rc=1; assert_status "$_rc" 0 "$2"; }
audit() { printf '{"keep":{"days":true,"amount":7},"auditLog":"%s/logs/zwavejs/%s","files":[{"date":1788078498057,"name":"%s/logs/zwavejs/zwavejs_2026-08-30.log","hash":"e1a032b9"}],"hashType":"sha256"}' "$1" "$2" "$1" > "$LG/$2"; }

w15_reset; for f in zwavejs_logrotate.json zniffer_logrotate.json zui-logs.audit.json; do audit "$T/959" "$f"; done
w15_hook; assert_status "$?" 0 "L1: stale audit files -> rc 0"
for f in zwavejs_logrotate.json zniffer_logrotate.json zui-logs.audit.json; do
    gone "$f" "L1: stale $f dropped"
    assert_contains "$(cat "$LOGGER_LOG")" "Dropped stale log audit file $LG/$f" "L1: drop of $f logged"
done
assert_not_contains "$(cat "$LOGGER_LOG")" "e1a032b9" "L1: the audit content is never logged"
w15_reset; audit "$T/current" zwavejs_logrotate.json; cp "$LG/zwavejs_logrotate.json" "$T/ref-audit.json"
w15_hook; cmp -s "$LG/zwavejs_logrotate.json" "$T/ref-audit.json"; assert_status "$?" 0 "L2: an audit naming current/ is left byte-identical"
w15_reset; audit "$T/current" zwavejs_logrotate.json; sed -i "s#\"name\":\"$T/current/#\"name\":\"$T/x959/#" "$LG/zwavejs_logrotate.json"
w15_hook; gone zwavejs_logrotate.json "L2b: current/ auditLog plus one old-revision entry -> dropped"
```

  The audit file copies the cabin Pi's shape (spec §On the cabin Pi). L2b uses `x959`, which
  also covers the `x?` of a `snap try` revision.

- [ ] **Step 2: Run, see it fail.** `bash tests/hooks_test.sh 2>&1 | grep -E '^FAIL|passed'`
  Expected: FAIL lines for `L1: stale … dropped`, `L1: drop of … logged` (six) and `L2b`.
  L2 and `L1: … rc 0` pass.

- [ ] **Step 3: Implement.** Insert this into `src/helper/functions`, just above
  `function test_default_config {`. Mutation M1 (Task 5) matches the `rm` line exactly.

```bash
# W-15: file-stream-rotator 0.6.1 saves its audit file to the absolute path stored inside it
# and deletes by the absolute names it stored. After a refresh those name the old revision
# folder, so nothing is ever pruned. Drop such a file; Z-Wave JS writes a fresh one at start.
function drop_stale_log_audits {
    local dir="${SNAP_DATA}/logs/zwavejs" parent f
    [ -d "${dir}" ] || return 0
    # ERE-escape the parent path, as test_device_priority_dir does ('#' left out: grep warns on '\#')
    parent=$(dirname "${SNAP_DATA}" | sed 's/[][\.*^$+?(){}|]/\\&/g')
    for f in zwavejs_logrotate.json zniffer_logrotate.json zui-logs.audit.json; do
        [ -f "${dir}/${f}" ] && [ ! -L "${dir}/${f}" ] || continue
        grep -qE "${parent}/x?[0-9]+/" "${dir}/${f}" 2>/dev/null || continue
        if rm -f -- "${dir}/${f}" 2>/dev/null; then
            lprint "Dropped stale log audit file ${dir}/${f} (it named an old revision folder)"
        else
            lprint "Could not drop stale log audit file ${dir}/${f}"
        fi
    done
    return 0
}
```

  The escape leaves out `#`, unlike `test_device_priority_dir`'s: GNU grep 3.8 and later warn
  «stray \ before #», and that escape is there only for sed's `#` delimiter. The file's
  content is never logged. In `src/hooks/post-refresh`, add `drop_stale_log_audits` on its own
  line, right after `test_device_priority_dir`.

- [ ] **Step 4: Run, see it pass.** `bash tests/hooks_test.sh` → `0 failed`.

- [ ] **Step 5: Commit.**

```bash
git add src/helper/functions src/hooks/post-refresh tests/hooks_test.sh
git commit -m "fix(post-refresh): W-15 drop rotate audit files that name an old revision (D4, D5)"
```

---

### Task 3: Prune dated logs to the retention (`post-refresh`) — «claude»

**Files:**
- Modify: `src/helper/functions` (two functions right after `drop_stale_log_audits`)
- Modify: `src/hooks/post-refresh` (one line after `drop_stale_log_audits`)
- Test: `tests/hooks_test.sh` (append after Task 2's cases, before `finish`)

**Interfaces:**
- Consumes: `zui_settings_file`, `lprint`, the Task 2 test helpers.
- Produces:
  - `log_prune_settings <settings.json> <key>`, where key is `zwave` or `zniffer`. It prints
    one TSV row: `<on>` (`true`/`false`), a tab, then `<max>`, which is empty unless
    `maxFiles` is a number from 1 to 365. It returns non-zero when `yq` fails.
  - `prune_driver_logs` takes no arguments and always returns 0. Its log lines, exact:
    `No readable settings.json; skipping the driver-log prune.`,
    `Could not read the <key> log settings; skipping the <prefix> logs.`,
    `Pruned <n> <prefix> log file(s) older than <days> day(s)` (one per prefix whose gate is
    on), and `Could not delete <n> <prefix> log file(s) older than <days> day(s)`.

- [ ] **Step 1: Write the failing tests.** Append after Task 2's cases:

```bash
w15_reset; D10="$(day 10)"; D2="$(day 2)"
agedd "zwavejs_$D10.log.gz" 10; agedd "zwavejs_$D10.log" 10; agedd "zwavejs_$D2.log.gz" 2
agedd "z-ui_$D10.log" 10; agedd notes.txt 10; agedd "zwavejs_$D10.log.1" 10
agedd zwavejs_latest.log.gz 10; agedd zwavejs_2026-12.log.gz 10
touch -d "@$(( $(date +%s) + 86400 ))" "$LG/zwavejs_$(day -1).log"
ln -s "zwavejs_$D2.log.gz" "$LG/zwavejs_current.log"; touch -h -d "@$(( $(date +%s) - 864000 ))" "$LG/zwavejs_current.log"
w15_hook; assert_status "$?" 0 "L3: prune -> rc 0"
gone "zwavejs_$D10.log.gz" "L3: 10-day-old .log.gz deleted"; gone "zwavejs_$D10.log" "L3: 10-day-old .log deleted"
kept "zwavejs_$D2.log.gz" "L3: 2-day-old file kept"; kept zwavejs_current.log "L3: the _current.log symlink kept"
kept "z-ui_$D10.log" "L3: ZUI's own log kept"; kept notes.txt "L3: unrelated file kept"; kept "zwavejs_$D10.log.1" "L3: other suffix kept"
kept zwavejs_latest.log.gz "L3b: no date in the name -> kept"; kept zwavejs_2026-12.log.gz "L3b: partial date -> kept"
kept "zwavejs_$(day -1).log" "L3c: future mtime -> kept"
assert_contains "$(cat "$LOGGER_LOG")" "Pruned 2 zwavejs log file(s) older than 7 day(s)" "L3: summary line"

w15_reset '{"zwave":{"logToFile":true,"maxFiles":3}}'; agedd "zwavejs_$(day 5).log.gz" 5; agedd "zwavejs_$D2.log.gz" 2
w15_hook; gone "zwavejs_$(day 5).log.gz" "L4: maxFiles 3 -> 5-day-old file deleted"; kept "zwavejs_$D2.log.gz" "L4: maxFiles 3 -> 2-day-old file kept"
for mf in 0 400 '"abc"'; do
    w15_reset "{\"zwave\":{\"logToFile\":true,\"maxFiles\":$mf}}"; agedd "zwavejs_$(day 5).log.gz" 5; agedd "zwavejs_$(day 8).log.gz" 8
    w15_hook; kept "zwavejs_$(day 5).log.gz" "L4: maxFiles $mf -> 7 (5-day-old kept)"; gone "zwavejs_$(day 8).log.gz" "L4: maxFiles $mf -> 7 (8-day-old deleted)"
done

for s in '{"zwave":{"logToFile":false}}' '{"zwave":{}}'; do
    w15_reset "$s"; agedd "zwavejs_$D10.log.gz" 10
    w15_hook; kept "zwavejs_$D10.log.gz" "L5: $s -> nothing deleted"
done

w15_reset '{"zwave":{"logToFile":false},"zniffer":{"enabled":true,"logToFile":true,"maxFiles":2}}'
agedd "zniffer_$(day 4).log.gz" 4; agedd "zwavejs_$D10.log.gz" 10
w15_hook; gone "zniffer_$(day 4).log.gz" "L6: zniffer follows .zniffer.maxFiles"; kept "zwavejs_$D10.log.gz" "L6: zwavejs follows .zwave.logToFile"
assert_contains "$(cat "$LOGGER_LOG")" "Pruned 1 zniffer log file(s) older than 2 day(s)" "L6: zniffer summary"

w15_reset; rm -rf "$R/logs"; w15_hook; assert_status "$?" 0 "L7: no logs folder -> rc 0"
w15_reset; rm -f "$R/settings.json"; agedd "zwavejs_$D10.log.gz" 10
w15_hook; assert_status "$?" 0 "L7: no settings.json -> rc 0"; kept "zwavejs_$D10.log.gz" "L7: no settings.json -> nothing deleted"
for s in '{"zwave":"x"}' 'not json{'; do
    w15_reset "$s"; agedd "zwavejs_$D10.log.gz" 10
    w15_hook; assert_status "$?" 0 "L7: $s -> rc 0"; kept "zwavejs_$D10.log.gz" "L7: $s -> nothing deleted"
done
assert_contains "$(cat "$LOGGER_LOG")" "Could not read the zwave log settings; skipping the zwavejs logs." "L7: unparseable settings.json logged"

w15_reset '{"zwave":{"logToFile":true,"networkKey":"SENTINEL-W15"},"mqtt":{"password":"SENTINEL-W15"}}'
audit "$T/959" zwavejs_logrotate.json; agedd "zwavejs_$D10.log.gz" 10; w15_hook
assert_not_contains "$(cat "$LOGGER_LOG" "$T/stdout" "$T/stderr")" "SENTINEL-W15" "L8: no settings.json value reaches the log"

if [ "$(id -u)" -eq 0 ]; then echo "SKIP: L9 needs a non-root run (chmod 555 does not stop root)"; else
w15_reset; agedd "zwavejs_$D10.log.gz" 10; mkdir -p "$R/.ext-config/devices"; : > "$R/.ext-config/devices/index.json"; chmod 555 "$LG"
w15_hook; assert_status "$?" 0 "L9: failed delete -> rc 0"; chmod 755 "$LG"
kept "zwavejs_$D10.log.gz" "L9: the file is still there"
assert_contains "$(cat "$LOGGER_LOG")" "Could not delete 1 zwavejs log file(s) older than 7 day(s)" "L9: failure logged"
_rc=0; [ ! -e "$R/.ext-config/devices/index.json" ] || _rc=1; assert_status "$_rc" 0 "L9: the next step still runs"
fi

w15_reset '{"zwave":{"logToFile":true,"maxFiles":3}}'
aged "zwavejs_$(day 3).log.gz" $(( 3 * 86400 - 3600 )); aged "zwavejs_$(day 4).log.gz" $(( 3 * 86400 + 3600 ))
w15_hook; kept "zwavejs_$(day 3).log.gz" "L10: 3x24h-1h old -> kept"; gone "zwavejs_$(day 4).log.gz" "L10: 3x24h+1h old -> deleted"

w15_reset; mkdir -p "$LG/old"; agedd "old/zwavejs_$D10.log.gz" 10
w15_hook; kept "old/zwavejs_$D10.log.gz" "L11: a dated file in a subfolder survives (no recursion)"

for s in '{"zwave":{"logEnabled":false,"logToFile":true}}' '{"zwave":{"logEnabled":null,"logToFile":true}}'; do
    w15_reset "$s"; agedd "zwavejs_$D10.log.gz" 10; w15_hook; kept "zwavejs_$D10.log.gz" "L12: $s -> nothing deleted"
done
w15_reset '{"zwave":{"logEnabled":true,"logToFile":true}}'; agedd "zwavejs_$D10.log.gz" 10
w15_hook; gone "zwavejs_$D10.log.gz" "L12: logEnabled true -> pruned"
for s in '{"zniffer":{"enabled":false,"logToFile":true}}' '{"zniffer":{"logToFile":true}}' '{"zniffer":{"enabled":true,"logEnabled":false,"logToFile":true}}'; do
    w15_reset "$s"; agedd "zniffer_$D10.log.gz" 10; w15_hook; kept "zniffer_$D10.log.gz" "L12: $s -> zniffer logs kept"
done

w15_reset '{"zwave":{"logToFile":true,"maxFiles":3.5}}'; agedd "zwavejs_$(day 4).log.gz" 4; agedd "zwavejs_$D2.log.gz" 2
w15_hook; gone "zwavejs_$(day 4).log.gz" "L13: maxFiles 3.5 -> 3 days (4-day-old deleted)"; kept "zwavejs_$D2.log.gz" "L13: 3.5 -> 2-day-old kept"
assert_contains "$(cat "$LOGGER_LOG")" "older than 3 day(s)" "L13: 3.5 logged as 3"
for mf in '"5"' true 0.5 365.5; do
    w15_reset "{\"zwave\":{\"logToFile\":true,\"maxFiles\":$mf}}"; w15_hook
    assert_contains "$(cat "$LOGGER_LOG")" "Pruned 0 zwavejs log file(s) older than 7 day(s)" "L13: maxFiles $mf -> 7"
done
```

  L3 has no `logEnabled` key, so it also shows that a missing `logEnabled` means on (L12's
  other half).

- [ ] **Step 2: Run, see it fail.** `bash tests/hooks_test.sh 2>&1 | grep -E '^FAIL|passed'`
  Expected: 19 FAIL lines across L3, L4, L6, L7 (`unparseable … logged`), L9 (`failure logged`),
  L10 (`+1h … deleted`), L12 (`logEnabled true -> pruned`) and L13. The «kept» and rc-0 cases
  pass already.

- [ ] **Step 3: Implement both functions in `src/helper/functions`**, right after
  `drop_stale_log_audits`. Mutations M2–M8 (Task 5) match lines in these bodies exactly, so
  paste them as written. First `log_prune_settings`:

```bash
# W-15 D7/D13: "<on>\t<max>" for one logger's settings key (zwave | zniffer). <on> is true only
# when Z-Wave JS has a file transport (logEnabled missing or true, logToFile true, and for the
# Zniffer enabled true); <max> is maxFiles when it is a number from 1 to 365, else empty (= 7).
function log_prune_settings {   # $1 settings.json, $2 key
    K="${2}" yq -p=json -o=tsv '
        (.[strenv(K)] // {}) as $z
        | [ ((($z | has("logEnabled") | not) or $z.logEnabled == true)
             and $z.logToFile == true
             and (strenv(K) != "zniffer" or $z.enabled == true)),
            ($z.maxFiles | select(tag == "!!int" or tag == "!!float") | select(. >= 1 and . <= 365)) ]' \
        "${1}" 2>/dev/null
}
```

  Then `prune_driver_logs`, right below it:

```bash
# W-15 D6/D11/D14: delete dated driver/Zniffer logs older than the configured retention, as
# Z-Wave JS itself would. Top level of logs/zwavejs only; regular files only; age in minutes.
function prune_driver_logs {
    local dir="${SNAP_DATA}/logs/zwavejs" settings key prefix row on max days n fail f
    [ -d "${dir}" ] || return 0
    if ! settings=$(zui_settings_file "r"); then
        lprint "No readable settings.json; skipping the driver-log prune."
        return 0
    fi
    for key in zwave zniffer; do
        prefix=zwavejs; [ "${key}" = zniffer ] && prefix=zniffer
        if ! row=$(log_prune_settings "${settings}" "${key}"); then
            lprint "Could not read the ${key} log settings; skipping the ${prefix} logs."
            continue
        fi
        IFS=$'\t' read -r on max <<< "${row}"
        [ "${on}" = true ] || continue
        days=7; [ -n "${max}" ] && days="${max%%.*}"
        n=0; fail=0
        while IFS= read -r -d '' f; do
            if rm -f -- "${f}" 2>/dev/null; then n=$((n + 1)); else fail=$((fail + 1)); fi
        done < <(find -P "${dir}" -maxdepth 1 -type f \
                    \( -name "${prefix}_[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].log" \
                    -o -name "${prefix}_[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].log.gz" \) \
                    -mmin +$((days * 1440)) -print0 2>/dev/null)
        lprint "Pruned ${n} ${prefix} log file(s) older than ${days} day(s)"
        [ "${fail}" -eq 0 ] || lprint "Could not delete ${fail} ${prefix} log file(s) older than ${days} day(s)"
    done
    return 0
}
```

  In `src/hooks/post-refresh`, add `prune_driver_logs` on its own line, right after
  `drop_stale_log_audits`.

  Why `yq` reads everything in one call: one parse, and a malformed file fails the whole
  prefix (skip) rather than half of it. The `yq` probe (v4.49.2) showed:
  `{"zwave":{"maxFiles":3.5,"logToFile":true}}` → `true\t3.5`; `1e2` → tag `!!int`, value
  `100`; invalid JSON → non-zero exit; `{"zwave":"x"}` → `false` (gate off, rc 0).

- [ ] **Step 4: Run, see it pass.** `bash tests/hooks_test.sh` → `0 failed`. This file now
  takes about 85 s (it was about 55 s; each case runs the whole `post-refresh`).

- [ ] **Step 5: Commit.**

```bash
git add src/helper/functions src/hooks/post-refresh tests/hooks_test.sh
git commit -m "fix(post-refresh): W-15 prune dated driver/Zniffer logs to the configured retention (D6, D7, D11, D13, D14)"
```

---

### Task 4: Docs: the `tail -F` glob (D12) and the new hook steps — «claude»

**Files:**
- Modify: `README.md:127` (two edits in that line), `CLAUDE.md:53`, `CLAUDE.md:84`, and the
  `env-wrapper` bullet in CLAUDE.md's «Config translation layer»

- [ ] **Step 1: Check the current state (red).**
  `grep -c "tail -F /var/snap/zwave-js-ui/current/logs/zwavejs/\*_current.log" README.md CLAUDE.md`
  Expected: `README.md:0`, `CLAUDE.md:0`. Also `grep -c "older than the Z-Wave" README.md`
  → `0`.

- [ ] **Step 2: Edit.**
  - In `README.md:127` and `CLAUDE.md:53`, replace
    `sudo sh -c 'tail -f /var/snap/zwave-js-ui/current/*.log'` with
    `sudo sh -c 'tail -F /var/snap/zwave-js-ui/current/logs/zwavejs/*_current.log'`.
    Keep CLAUDE.md's trailing comment, and add to it: «`-F`: the `*_current.log` links move at
    local midnight».
  - In `README.md:127`, right after the sentence that ends with that `tail -F` command, add
    (D11): «Every refresh of the snap deletes Z-Wave JS driver and Zniffer logs in
    `logs/zwavejs` that are older than the Z-Wave «max files» setting, in days (7 by default),
    while that log is written to file; Z-Wave JS itself does the same at each midnight.»
  - In `CLAUDE.md:84` (`post-refresh`), after «runs `test_device_priority_dir` (…)», add:
    «runs `drop_stale_log_audits` (W-15: deletes a `zwavejs_logrotate.json`,
    `zniffer_logrotate.json` or `zui-logs.audit.json` in `logs/zwavejs` that names a revision
    folder; file-stream-rotator 0.6.1 saves to and prunes by the absolute paths stored in it),
    runs `prune_driver_logs` (deletes dated `zwavejs_`/`zniffer_` logs older than the
    configured `maxFiles` days, only while that logger's file transport is on; every refresh,
    no marker)».
  - In CLAUDE.md's `env-wrapper` bullet, after the `timezone`→`TZ` mapping, add:
    «`ZWAVEJS_LOGS_DIR` is spelled through `/var/snap/zwave-js-ui/current/logs/zwavejs` when
    `current` resolves to this revision (W-15), so the rotate library's stored paths survive a
    refresh».

- [ ] **Step 3: Check (green).** Run the same grep. Expected: `README.md:1`, `CLAUDE.md:1`.
  `grep -c "older than the Z-Wave" README.md` → `1`.
  `grep -n "tail -f /var/snap" README.md CLAUDE.md` prints nothing.

- [ ] **Step 4: Commit.**

```bash
git add README.md CLAUDE.md
git commit -m "docs: W-15 tail -F the logs/zwavejs glob (D12), README states the refresh prune (D11); CLAUDE.md names the new post-refresh steps"
```

---

### Task 5: Whole suite, shellcheck, mutation checks — «claude»

**Files:** none changed. The outputs go into the wishlist report note and the PR body.

- [ ] **Step 1: Whole suite.**
  `for t in tests/*_test.sh; do echo "== $t"; bash "$t" || exit 1; done 2>&1 | grep -E '^==|passed'`
  Expected: every file ends `N passed, 0 failed`.

- [ ] **Step 2: Shellcheck.**
  `shellcheck --severity=warning -x src/bin/* src/hooks/* src/helper/* tests/*.sh tests/lib/*.sh && echo SHELLCHECK-CLEAN`
  Expected: `SHELLCHECK-CLEAN`. The laptop has shellcheck 0.9.0. CI's ubuntu-26.04 runner has
  a newer one that flags more (it has flagged SC2319 once before). So the PR's `lint-test`
  check is the real gate: if it flags a line this run passed, fix it on the branch.

- [ ] **Step 3: Mutation checks.** Each mutation must turn its named case red. Save this as
  `$SCRATCH/w15-mutate.sh`, where `$SCRATCH` is the session scratchpad (never the repo), and
  run it from the worktree root on a clean tree: `bash "$SCRATCH/w15-mutate.sh"`.

```bash
#!/usr/bin/env bash
# W-15 mutation checks: each mutation must turn its named case red; the file is restored after.
set -u
mut() { python3 -c 'import sys;p,o,n=sys.argv[1:];s=open(p).read();assert s.count(o)==1,"pattern not found once: "+o;open(p,"w").write(s.replace(o,n))' "$@"; }
check() {   # $1 label, $2 file, $3 old, $4 new, $5 test file, $6 case label that must FAIL
    cp "$2" "$2.orig"; mut "$2" "$3" "$4" || { mv "$2.orig" "$2"; echo "MUTATION $1: NOT APPLIED"; return; }
    if bash "$5" 2>&1 | grep -q "^FAIL: $6"; then echo "MUTATION $1: caught ($6 red)"; else echo "MUTATION $1: SURVIVED"; fi
    mv "$2.orig" "$2"
}
F=src/helper/functions; W=src/helper/env-wrapper; H=tests/hooks_test.sh; E=tests/env_wrapper_test.sh
check M1-no-drop  $F 'if rm -f -- "${dir}/${f}" 2>/dev/null; then' 'if true; then' $H 'L1: stale'
check M2-widen    $F '-name "${prefix}_[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].log" \' '-name "*" \' $H 'L3:'
check M3-logToFile $F 'and $z.logToFile == true' 'and true' $H 'L5:'
check M4-logEnabled $F '(($z | has("logEnabled") | not) or $z.logEnabled == true)' 'true' $H 'L12:'
check M5-zniffer-enabled $F 'and (strenv(K) != "zniffer" or $z.enabled == true)' 'and true' $H 'L12:'
check M6-mtime    $F '-mmin +$((days * 1440))' '-mtime +${days}' $H 'L10:'
check M7-recurse  $F 'find -P "${dir}" -maxdepth 1 -type f' 'find -P "${dir}" -type f' $H 'L11:'
check M8-integer-only $F '[ -n "${max}" ] && days="${max%%.*}"' '[[ "${max}" =~ ^[0-9]+$ ]] && days="${max}"' $H 'L13:'
check M9-line68   $W 'export ZWAVEJS_LOGS_DIR="${LOGS_BASE}/logs/zwavejs"' 'export ZWAVEJS_LOGS_DIR="${STORE_DIR}/logs/zwavejs"' $E 'LD1:'
check M10-no-realpath $W 'if [ -n "${CUR}" ] && [ "${CUR}" = "$(realpath -e "${SNAP_DATA}" 2>/dev/null)" ]; then' 'if [ -n "${CUR}" ]; then' $E 'LD4:'
git diff --quiet -- src && echo "src restored (no diff vs HEAD)" || echo "src DIFFERS from HEAD"
```

  Expected: ten `MUTATION Mn-…: caught (… red)` lines, then `src restored (no diff vs HEAD)`.
  A `SURVIVED` or `NOT APPLIED` line is a failure. Do not hand off until it is fixed. M1–M8
  run the hooks suite (about 85 s each), so the script takes about 13 minutes.

  The spec maps to the mutations like this. «Removing the drop» is M1. «Widening the name
  pattern» is M2, «dropping the logToFile gate» M3, «dropping the logEnabled gate» M4 (and
  M5 for `zniffer.enabled`). «-mtime in place of -mmin» is M6, «removing -maxdepth 1» M7,
  «reverting line 68» M9 and «dropping the realpath comparison» M10. M8 brings back the old
  «integer only» retention rule that D13 replaced.

- [ ] **Step 4: Record.** Put the Step 1–3 outputs verbatim in a `wishlist_report` note on
  W-15. Push `fix/w15-log-prune`. The PR, its channel build and acceptance step S5 (the
  confined host, D15) are the controller's next steps. This plan stops before them.

---

## Acceptance (from the spec, for the record)

S1 (Agent, on the branch): Tasks 1–5. S5 (Agent, before merge, on a confined test host the
controller names): spec D15. S2–S4 run on the cabin Pi after it refreshes, read-only.
Nothing in this plan runs on the cabin Pi.
