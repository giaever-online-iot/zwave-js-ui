# Package audit, wave 3: KISS/DRY (W-2) — design

Date: 2027-01-01. Status: draft for review, revised after the first spec review. Wave 3 of 3 from the 2026-10-31 package audit
(wave 1: defects, #257; wave 2: UX, #260; security wave W-4, #277; W-15, #279).
Baseline: `main` at d025b33. 11 suites, 993 tests, all green (run 2027-01-01, see Evidence).

Classification: **bounded**. Every item is a small change with a known cause. No new
abstraction beyond three small shared helpers.

## Intent

Make the snap's own code smaller and say each rule once. Remove what never runs. Stop
noise the snap writes to the journal. Close the follow-ups that share one cause.

The audit's own list (B1–B17 and about 25 minors) is lost. This spec derives the list
again from today's code. Findings are numbered K1…; each says which known item it covers.

## Goals

- No dead code in the hooks, `env-wrapper`, `functions` and `snapcraft.yaml`.
- One rule each for: "HTTPS is on", "export this setting when it is set, remove it when
  not", "this backup target holds a password", "hide the credentials of a target".
- No command shows a backup target with its credentials, `help` (no sudo) included.
- A refresh writes no routine lines to the journal and no AppArmor denial from a hook.
- Every part of `env-wrapper`'s mapping is guarded by a test before it is rewritten.

## Non-goals

- New settings, new commands, new stage packages.
- Restructuring `backup`, `logs` or `helper/ui` (see «Looked at, left alone»).
- The `/run/netns` denials from the daemon's `ip` (K14: not a small packaging change).
- Follow-ups F4 and F5 (see D13).

## Anti-goals

- A change that only moves lines around.
- A second table of keys, defaults or env names next to the catalog.
- Any refresh that can fail, or any restart of the Z-Wave driver, because of this wave.
- A behaviour change without a decision below and a test that fails on the old code.

## Constraints (verified)

- snapd at a refresh runs, in this order: `pre-refresh` (the **old** revision, services
  still running) → stop services → unlink → copy data → set up profiles → link the new
  revision → auto-connect → `post-refresh` (the **new** revision) → start services →
  `configure` → health check. Source: snapd `overlord/snapstate/snap.go` (master
  d0b0555, lines 178–554).
- `pre-refresh` and `post-refresh` are optional hooks (`Optional: true`,
  `overlord/hookstate/hooks.go:114-136`). A snap without the hook: the task does nothing
  (`hookmgr.go:436-440`).
- The core26 base ships `sort` from the Rust coreutils
  (`/snap/core26/848/usr/lib/cargo/bin/coreutils/sort`) and its own `ip`
  (`/usr/sbin/ip`). The default AppArmor template lets a snap run neither the base's
  `ip` nor read `/sys/fs/cgroup/system.slice/cpu.max` (`interfaces/apparmor/template.go`).
- A layout cannot be placed under `/run` (`snap/validate.go:1211-1236`).
- Tests run from the checkout, never from `/tmp` (the snap `yq` cannot read it).

## Findings in scope

| # | Where | What is needless or duplicated | Change | Risk | Gain | Covers |
|---|---|---|---|---|---|---|
| K1 | `src/hooks/pre-refresh:1-5`, `CLAUDE.md:83` | The hook only seeds defaults. `post-refresh` seeds the same keys in the new revision before the services start. | Delete the hook and its doc line. | None: see D1. | One hook less that can fail a refresh; 6 journal lines less per refresh. | B2d |
| K2 | `src/helper/env-wrapper:100-105` | The `npm` branch never runs: the only two apps that use the wrapper run `…/.bin/zwave-js-ui` (`snapcraft.yaml:87,101`). Its `cd` target `$SNAP/lib/node_modules/zwave-js-ui` does not exist; the app is at `lib/node_modules/zui-snap/node_modules/zwave-js-ui`. | Delete the branch. | None. | 6 lines, one wrong path. | «npm branch», «stale module path» |
| K3 | `src/helper/functions:3` | `ZWAVE_JS_CONF` is exported into every hook, command and the daemon. It points at the same wrong path. Nothing in this repo reads it, and a code search of the `zwave-js` GitHub organisation finds no reader. | Delete the line. | Low: an env var leaves the app's environment (D2). | One wrong path less. | new |
| K4 | `src/helper/env-wrapper:11-66` | Three shapes for one job. `zwave_env` (7 keys), hand-written blocks for `mqtt.name` and `session.secret`, and `timezone`, which asks snapd twice (64–65). `SERVER_SSL` is exported to the app, which never reads it. | One helper `export_or_unset <key> <VAR>` for the 10 keys that are exported only when set. `SERVER_SSL` becomes a local. | Low, after K5's tests. One behaviour change (D3). | About 20 lines; one `snapctl` call less per start. | «table-driven env mapping» |
| K5 | `tests/env_wrapper_test.sh` | Four exports have no test. Mutations that stop exporting `TZ`, `MQTT_NAME`, `HTTPS` or `FORCE_DISABLE_SSL` pass all 29 tests (Evidence, M4a/b/e/f). The tests also hand the whole `env` output to `assert_contains`, which prints all of it when it fails. | Add the missing tests first. Read one variable at a time with a helper. | None (tests only). | The rewrite in K4 is guarded. A failing test prints one line, not the environment. | «asserting on the full env output» |
| K6 | `src/helper/functions:257`, `src/helper/env-wrapper:26`, `src/bin/help:17` | «HTTPS is on» (ssl is true and not force-disabled) is written twice, and `help` gets it by parsing the URL that `web_ui_url` prints. | One function `https_on` in `functions`; the three places call it. | Low. | One rule, one place. | new |
| K7 | `src/helper/functions:63-80,197-208`, `src/hooks/post-refresh:8,13` | Seeding writes 6 journal lines per call, also when nothing changes. It sets `mqtt.name` to an empty value again on every call. `post-refresh` seeds twice; the first is not needed. With `mqtt.name` unset (the default), one refresh: 24 lines and 4 needless writes; every `snap set`: 6 lines and 1 write. | Log only when a key is set. Do not seed an empty default. Drop the first seed in `post-refresh`. | Low (D5, D6). | 0 lines when nothing changes. | new |
| K8 | `src/helper/catalog:161` | `sort -u` only removes repeated namespace names. At each refresh the base's Rust `sort` tries to read the cgroup CPU limit and is denied (F7). | Remove duplicates with `awk`. | None. | No DENIED line per refresh. | F7 |
| K9 | `src/helper/catalog:46,68,73,136`, `src/bin/backup:96`, `src/bin/help:13-19`, `src/bin/ui:17-25,63` | Four recognisers for «credentials in a target»: a regex (validate, migration gate), an inline redaction in `validate_config`, a `sed` in `redact_url`, and Python's `urllib` in the migration. They disagree (F1–F3). `help` (no sudo) and the navigator print `backup.target` as stored. | One rule in bash for «has a password», one `redact_url` for every display. Python stays only to decode the password. | Medium: it decides what `snap set` refuses. Parity test against `urllib` (D9). | F1–F3 closed in one place; no command shows a stored password. | F1, F2, F3 |
| K10 | `src/bin/backup:673-690` | A restore that fails leaves the empty folder it made (`restored/<stamp>`): when duplicity fails, and when the gpg agent cannot start. | Make the folder after the agent check; remove it when duplicity fails and it is still empty. | Low. | No empty folders in ZUI's store browser. | «empty restored/<stamp>» |
| K11 | `snap/snapcraft.yaml:136`, `src/bin/backup:140` | 03:00 is written in both. Changing the status text alone fails one backup test; nothing ties it to the timer (Evidence, M7). | A packaging test that fails when the two differ. | None. | The two cannot drift. | «03:00 written twice» |
| K12 | `src/bin/ui:29-37,191-193,85-88,197-201` | The edit widget and the restart offer are written twice. The MQTT copy lost the pre-fill that Settings has. | One `nav_edit_value` and one `nav_offer_restart`; both sections use them. MQTT edits start from the current value (never for the password). | Low. | About 15 lines; MQTT edits behave like Settings edits. | «nav_mqtt edits not pre-filled» |
| K13 | `src/bin/help:37,39`, `src/bin/backup:151` | `help` asks for the service state twice. `backup status` has its own `:-3` for retention next to `retention()` (479). | Ask once; call `retention`. | None. | One `snapctl` call less; one default less. | «help calling service_state twice» |
| K14 | `src/helper/functions:279-292` | F6: when one entry cannot be changed, the log says other accounts may read `settings.json`. That is wrong: the rest was tightened. | Count what is still loose after the `chmod` and say that. | Low (log text only). | A true log line. | F6 |
| K15 | `snap/snapcraft.yaml:153-154,166-167,181,185-189,278` | Commented-out code, a `DEBUG_BUILD` variable only that code used, and a note that says «below» about lines above it. | Delete them. | None (comments and an unused build variable). | 11 lines. | new |

## Known items that no longer apply

- **Restore hint prints the target unredacted.** Fixed by W-4: `src/bin/backup:682` prints
  `$(redact_url "$(cfg target)")`. Test R2 (`tests/backup_test.sh:474`) guards it.
- **Catalog-driven help rows.** Done in wave 2: `src/bin/help:8-21` builds the table from
  `settings_catalog`.
- **Catalog-driven README rows.** README no longer has a settings table. It lists the six
  namespaces and sends the reader to `help` (`README.md:111-123`). Nothing to generate.
- **B2 docs part.** Shipped in wave 1 (`tests/packaging_test.sh:20`).

## Looked at, left alone

- `npm_config_cache` and the npm cache layout (`snapcraft.yaml:86,100,146-147`), and the
  staged `npm`. Probably unused, but only a device can show that nothing calls npm.
- `test_default_config` driven by the catalog. It would need a «seeded» column; two
  defaults (`7D`, `3`) must stay unseeded. A test already guards the drift.
- `testnset_config`'s `exit 1` and its secret redaction. Changing when a hook fails is not
  tidy-up work; the redaction is a cheap safety net with its own tests.
- `parse_sub` in `backup` (11 identity arms), the three service commands, `ui_cols` and
  `ui_lines`: the rewrite saves a few lines and only moves them.
- Three names for `settings.json` (`zui_settings_file`, `settings_file`, `mqtt_file`):
  each checks something different.
- `catalog_field` forks per call in the navigator. Not measured as slow.
- The `exec` and daemon apps repeat `environment:` and `plugs:`. YAML anchors would hide
  what each app gets.
- The command table in `help` and in README. A test already checks README names each command.
- The staged `iproute2`. The base has `ip`, but AppArmor does not let the snap run it.

## Follow-ups F1–F8

| F | Decision | Why |
|---|---|---|
| F1, F2, F3 | In this wave, as K9 (D9). | One cause: four recognisers. |
| F4 | Not in this wave. Stays open. | Seven unrelated hardening nits. None is duplicate or needless code. |
| F5 | Not in this wave. Stays open. | The 17 denials need a device to trace. The `mkdir` of `/959/` was seen before W-15; W-15 removes audit files that name an old revision, the likely cause. S5 checks the journal for it. |
| F6 | In this wave, as K14 (D8). | Five lines in a function this wave already tests. |
| F7 | In this wave, as K8 (D7). | One line. |
| F8 | Not in this wave. Stays open (D13). | Not a small packaging change. |

### F8: what runs `ip`, and why the snap cannot stop it cleanly

- The caller is `@homebridge/ciao` (mDNS). Z-Wave JS UI 11.29.0 depends on
  `@zwave-js/server` (`^3.13.0`), which depends on ciao (`^1.4.2`). ciao's `NetworkManager` runs
  `ip -o link show` every 15 seconds (`POLLING_TIME`, `src/NetworkManager.ts:102,227,695`).
  That is 5,760 runs a day; the cabin Pi's ~4,500 denials a day fit one denial per run.
- `ip` looks up a name for each link that has a `link-netnsid`, and for that it opens
  `/run/netns/` (from memory of iproute2's source, not re-read; it fits the Pi, which
  has one such link, a container interface).
- What the snap could do, and why not:
  - A layout for `/run/netns`: snapd forbids layouts under `/run`.
  - The `network-control` interface allows `/run/netns/`. It is a privileged interface,
    connected by hand, and far wider than this needs.
  - Not staging `ip`: the base has its own, which AppArmor denies. One denial per run stays.
  - A fake `ip` in the snap: it would tie the snap to ciao's parsing and error texts.
- Clean ways, both outside this repo:
  1. Upstream: ciao can list links without `ip` (it already has a fallback that uses
     Node's `os.networkInterfaces()`, used when `ip` is missing: `NetworkManager.ts:697-699`).
     That needs an issue or PR at `homebridge/ciao`, with Joachim's go.
  2. On the Pi: switch off DNS service discovery in Z-Wave JS UI's settings if Home
     Assistant does not need it. ciao then never starts.

## Decisions

**D1. The `pre-refresh` hook is deleted.**
It runs in the old revision and only seeds defaults. Config is not per revision, and
`post-refresh` seeds the same keys in the new revision before the services start. A
refresh from a revision that has the hook still runs that revision's own copy. A refresh
from a revision without it skips the task (the hook is optional). Nothing reads the
seeded values between the two hooks. The hook can only add a way for a refresh to fail.
Guard: all 11 suites pass without the file (Evidence, M2). A packaging test asserts the
file is gone and CLAUDE.md no longer lists it.

**D2. Dead code goes: the `npm` branch, `ZWAVE_JS_CONF`, the `SERVER_SSL` export, the
commented blocks in `snapcraft.yaml`.**
Each is proven unused by reading (K2, K3, K4, K15). Behaviour change: `ZWAVE_JS_CONF` and
`SERVER_SSL` leave the app's environment. Upstream reads neither. Test (fails on old
code): the wrapper's output has no `ZWAVE_JS_CONF=` and no `SERVER_SSL=` line.

**D3. The env mapping uses one local helper, not a catalog column.**
Ten keys are «export when set» and get one line each: `export_or_unset <key> <VAR>`.
When the snap key is empty the helper removes the variable, also one the wrapper
inherited. Today the ten differ: an unset key removes an inherited `MQTT_NAME` or
`SESSION_SECRET`, but keeps an inherited `ZWAVE_PORT`, `KEY_*` or `TZ`. Behaviour
change: those eight are now removed too. Why this way: the snap config is the one place
these are set (CLAUDE.md: the wrapper «unsets vars that should be absent»), and «timezone
unset = host time» then also holds for `exec` started from a shell that has `TZ`. Who
could notice: someone who passes one of the eight to `exec` by hand or through a systemd
override while the snap key is unset; they set the snap key instead. Tests: with all ten
inherited and no snap key set, none reaches the app (fails on old code for the eight;
a guard for the two).
`HOST` and `PORT` stay always exported. The SSL and cookie block, the logs folder and the
digest keep their own code: each has a rule of its own. A catalog column was the
alternative. It was dropped: five keys could not use it, so a reader would have to look
in two places instead of one.

**D4. «HTTPS is on» is one function, `https_on`, in `functions`.**
True when `server.ssl` is true and `server.force-disable-ssl` is not. `env-wrapper`,
`web_ui_url` and `help` call it. Today `help` finds it out by parsing a URL.

**D5. Tests come before the rewrite of `env-wrapper`.**
New tests for `TZ`, `MQTT_NAME`, `HTTPS` and `FORCE_DISABLE_SSL` (set and unset). They
must fail under mutations M4a, M4b, M4e, M4f, which pass today. All wrapper tests read
one variable through a helper, so a failure never prints the environment.

**D6. Seeding is quiet and writes only real defaults.**
`testnset_config` logs only when it sets a key. `mqtt.name` is no longer seeded: its
default is «unset», and seeding an empty value is a write with no effect. `post-refresh`
seeds once, after `sanitize_config`. Proof that the first seed is not needed: the hook
suite passes without it (M1a, 235 passed) and fails without the second (M1b, 1 failed).
Behaviour changes: the «Testing …» lines leave the journal; on a **new** install
`snap get zwave-js-ui mqtt.name` says the option is not set, as `timezone` and
`session.secret` already do. Existing installs keep their stored empty value. `help`,
the navigator and the daemon treat both the same. Tests (fail on old code): a hook run
with nothing to seed logs no line; no `set mqtt.name` in the snapctl log.

**D7. `unknown_config_keys` removes duplicates with `awk`, not `sort`.**
Same output, and `awk` does not read the cgroup file. Guard: catalog U1–U9 and the hook suite pass with the
change (M5a); asking for the wrong namespaces fails 3 hook tests (M5b).

**D8. `secure_data_dirs` says what it could not change (F6).**
After the `chmod` it counts the entries that are still loose. Log: how many were made
owner-only, and how many could not be changed. The line about `settings.json` goes. The
function still never fails. Test: a `chmod` stub that fails for one entry.

**D9. One rule decides whether a backup target holds a password (F1–F3).**
The rule is in bash, in `catalog`, and has two parts. The authority is the text between
`://` and the first `/`, `?` or `#`.
- **Part 1, a password in the user info.** If the authority has an `@`, the part before
  its last `@` is the user info. A `:` followed by at least one character in the user
  info is a password. This is what `urllib` does, and duplicity parses targets with it.
- **Part 2, a password cut short by an unencoded `/`, `?` or `#`.** It applies when an
  `@` comes after the authority. Take the host part: the authority after its last `@`,
  or all of it, without a leading `[…]` (IPv6). If a `:` follows and the text after the
  first `:` is not all digits, the target is refused. An empty text counts too when the
  authority ends at `?` or `#` (`sftp://u:#pw@h/x`: a password that starts with it;
  refused today as well), and not when it ends at `/`: `sftp://joe@nas:/volume1/@home/zui`
  is a usable target with no password in it (`@home` is a real Synology folder). Why: after the host
  only a port number can follow, so this is a typed password, and duplicity itself
  refuses such a target: `urllib`'s `.port` raises, and duplicity's `ParsedUrl`
  (`backend.py`) turns that into `InvalidBackendURL`. For the empty text before `#` or
  `?`, `urllib` does not raise (`.port` is `None`), but the host would be the user name
  and there is no path, so that target can never work either.
- **The rsync exception, the same as duplicity's.** `ParsedUrl` lets a failing `.port`
  pass in two cases: the scheme is `rclone`, or the scheme contains `rsync` and the
  target matches `::[^:]*$`. Part 2 skips exactly those targets. This keeps
  `rsync://host::module/dir` and `rsync://host:22::module/x@y`.
- `rclone://` never holds a password: what follows is `remote:path`, not a host.
- Nothing that `snap set` refuses today for a password becomes accepted, except the two
  false positives F1 and F3 and the limit below.
- **Known limit:** a password whose part before the first unencoded `/`, `?` or `#` is
  digits only reads as host and port, exactly like F1's `s3://h:1?a=b@c`. It is accepted
  (`sftp://u:1234#x@h`, refused today; `sftp://u:12/pw@h/x`, accepted today as well) and
  stays in the config. It is always shown redacted. A password that starts with `/`
  (`sftp://u:/pw@h`) reads as host and path; it is accepted as today and always shown
  redacted. The rsync exception has the same cost: a typed password cut short in a target
  that ends in `::module` (`rsync://u:pa/ss@h::mod`, accepted today;
  `rsync://u:pa#ss@h::mod`, refused today) is accepted, stays stored and is shown
  redacted.
- `validate_config` uses both parts; the message is today's (no value, points to
  `set-credential`). The gate of `migrate_backup_password` uses part 1 only: those are
  the passwords Python can decode. The regex `BACKUP_TARGET_PW_RE` goes.
- **At a refresh**, a stored target that part 2 refuses is removed by `sanitize_config`,
  as the `#` and `?` forms are today; the F2 form is new here. The password cannot be
  moved: nobody can tell where it ends. The backup then reads «not configured» instead
  of failing each night, so the hook logs why, without the value: «backup.target:
  removed. Its password held an unencoded /, ? or #, so it never worked. Set the target
  again without the password and store the password with: sudo zwave-js-ui.backup
  set-credential BACKEND_PASSWORD». One with only digits before the cut (the limit)
  stays stored.
- `redact_url` moves to `functions` and is the only redaction. Rule: a target without
  `@` is printed as it is. With an `@`: the scheme and `://` when it has them, then
  `<redacted>@`, then what follows the **last** `@`. So `u:pw@host/x` (no scheme, as
  `validate_config` may get) prints `<redacted>@host/x`, as today. It hides more than
  needed in rare cases (an `@` in a path or query); it never shows a password.
- Every place that shows `backup.target` uses `redact_url`: `backup status`, the restore
  hint, the «Shipped» line, `validate_config`'s error, and new: `help`'s settings table
  (it runs without sudo, so any local user sees it today), the navigator's list, its
  «current» row and its «set to» line. The navigator's edit pre-fill keeps the stored
  value: it is root only and needed to edit.
- Why bash and not Python for the rule: `validate_config` runs in `configure` at every
  `snap set`; a Python start per run costs more than twenty lines of bash.

| Target | Today | After | Note |
|---|---|---|---|
| `sftp://u:pw@nas/zui`, `s3://KEY:SECRET@bucket/x` | refused | refused | part 1; moved at refresh |
| `ftp://joe@example.com:pw@host/x` | accepted | refused | part 1; today's regex stops at the first `@` |
| `s3://h:1?a=b@c` | refused | accepted | F1 |
| `rclone://remote:path@x` | refused, rewritten at refresh | accepted, never rewritten | F3 |
| `sftp://u:pa#ss@h/x`, `sftp://u:pa?ss@h/x` | refused, removed at refresh | the same | part 2 |
| `sftp://u:#pw@h/x`, `sftp://u:?pw@h/x` | refused | refused | part 2, an empty port before `#` or `?` |
| `sftp://joe@nas:/volume1/@home/zui` | accepted | accepted | an empty port before `/`: a usable target |
| `sftp://u:pa/ss@h/x`, `sftp://u:pa:ss/x@h` | accepted, shown raw | refused, removed at refresh | F2, part 2 |
| `sftp://u:1234#x@h` | refused | accepted, shown redacted | the known limit |
| `rsync://host::module/dir`, also with `@x` at the end | accepted | accepted | rsync exception |
| `rsync://host:22::module/x@y`, `rsync://u@host:22::/module/x@y` | accepted | accepted | rsync exception; duplicity accepts them |
| `rsync://u:pw@h::mod` | refused | refused | part 1 |
| `rsync://u:pa/ss@h::mod` | accepted | accepted, shown redacted | the known limit |
| `sftp://host::x/y@z` | accepted | refused, removed at refresh | part 2; duplicity refuses it |
| `sftp://[::1]:22/x@y`, `sftp://u:@nas/zui` | accepted | accepted | |

- Tests (fail on old code): each changed row above; the refresh log line for the F2
  form, without the value; `help`'s table and the navigator's list show a stored
  `sftp://u:1234#x@h` redacted; `redact_url 'u:pw@host/x'`. A parity table compares part 1
  with `urllib`'s `.password` for about 20 targets that `urllib` can use; a second list
  holds the refused, unusable targets (part 2), where `urllib` sees no password at all.

**D10. A failed restore leaves no empty folder.**
Two exits leave one today: duplicity fails, and the gpg agent cannot start
(`ensure_agent`). The folder is now made after the agent check, so that exit makes
none. When duplicity fails, the folder is removed only when the snap created it in this
run and it is still empty. A folder given with `--into` that existed before is never
removed (it is still checked for being empty first). A folder with partial files stays
for inspection. When the default destination was used and this run made the folder, its
parent `restored/` is removed too if it is then empty; the parent of an `--into` folder
is never touched. Tests (fail on old code): a failing agent stub and a failing duplicity
stub each leave no `restored/<stamp>`; an `--into` folder that existed stays; the empty
`restored/` goes, one with an older restore in it stays, and so does the parent of a
failed `--into` folder.

**D11. 03:00 stays in two places, tied by a test.**
Reading the time from `meta/snap.yaml` at run time was the alternative. It adds a code
path and a fallback text for a constant that has moved once. The test costs two lines.

**D12. The navigator has one edit widget and one restart offer.**
`nav_edit_value <label> <type> <current>` and `nav_offer_restart`. MQTT edits of text and
true/false fields start from the current value. The password field is never pre-filled.
Tests (fail on old code): the gum log shows `--value old` for `mqtt.host` and
`--selected` for `mqtt.auth`, and no `--value` for `mqtt.password`. Guard for the shared
code: N8, N10–N12 and the two restart tests in `tests/ui_nav_test.sh` (Evidence, N2–N4).

**D13. F4, F5 and F8 stay out.**
F4 and F5: see the table. F8: the clean fix is upstream or a setting on the device; the
packaging options are a privileged interface or a fake `ip`. The brief says to leave it
out in that case. The findings are recorded above for the follow-up.

**D14. One PR, eight tasks, one commit per finding.**
One PR because the tasks share files (`functions`, `catalog`, `env-wrapper`) and each PR
costs one multi-arch build. Tasks:
1. Wrapper tests first (K5).
2. `env-wrapper` and `functions`: dead code, `export_or_unset`, `https_on` (K2, K3, K4, K6).
3. Hooks: delete `pre-refresh`, quiet seeding, one seed, `awk` (K1, K7, K8).
4. `secure_data_dirs` message (K14).
5. Backup target: one password rule, one redaction, used by `help` and the navigator too (K9).
6. Backup: restore clean-up, retention, the 03:00 test (K10, K11, K13).
7. Navigator and `help` (K12, K13).
8. `snapcraft.yaml` comments and docs (K15; CLAUDE.md and README follow the code).
Then the whole-branch review, with the mutation table run again.

**D15. No other behaviour changes.**
Same config keys, same commands, same output, except what D2, D3, D6, D8, D9, D10 and
D12 name. Every one of those has a test that fails on the old code.

## Evidence (2027-01-01, on d025b33, run from the worktree)

Baseline: backup 222, catalog 107, env_wrapper 29, functions 43, help 40, hooks 235,
logs 71, packaging 69, service_cmds 12, ui_nav 66, ui 99. Total 993 passed, 0 failed.

| Id | Mutation | Result |
|---|---|---|
| M1a | `post-refresh` without its first seed | hooks 235 passed: the seed is redundant |
| M1b | `post-refresh` without its second seed | hooks 1 failed: guarded |
| M2 | no `pre-refresh` file | all 11 suites pass |
| M3 | no `npm` branch, no `ZWAVE_JS_CONF` | all 11 suites pass |
| M4a | `TZ` never exported | env_wrapper 29 passed: **gap** |
| M4b | `MQTT_NAME` never exported | env_wrapper 29 passed: **gap** |
| M4c | `HOST`, `PORT` never exported | env_wrapper 2 failed: guarded |
| M4d | `zwave_env` exports empty values | env_wrapper 1 failed: guarded |
| M4e | `FORCE_DISABLE_SSL` never exported | env_wrapper 29 passed: **gap** |
| M4f | `HTTPS` never exported | env_wrapper 29 passed: **gap** |
| M5a | `awk` instead of `sort -u` | catalog 107, hooks 235 passed |
| M5b | only one namespace asked | hooks 3 failed: guarded |
| M6 | `help` asks the state once | help 40 passed |
| M7 | status says 04:00 | backup 1 failed; packaging 69 passed: no tie to the timer |
| M8 | no «Testing …» line | functions 43, hooks 235 passed: no test needs the line |
| M9 | `mqtt.name` not seeded | all 11 suites pass: no test needs the seed |
| N1 | `help` treats the state as unknown | help 3 failed (D13 tests): guards K13 |
| N2 | Settings never offers a restart | ui_nav 2 failed (N4): guards K12 |
| N3 | MQTT never offers a restart | ui_nav 1 failed (N15): guards K12 |
| N4 | Settings text edit loses its pre-fill | ui_nav 1 failed (N10): guards K12 |
| N5 | `backup status` retention falls back to 9 | backup 1 failed: guards K13 |
| N6 | `redact_url` does nothing | backup 8 failed (B1, R1, R2): guards K9 |
| N7 | the password rule never matches | catalog 8 failed, hooks 13 failed: guards K9 |
| N8 | `web_ui_url` ignores force-disable | functions 1 failed, help 1 failed: guards K6 |

Each mutation was applied alone and undone; the tree was clean afterwards.

Added in the revision (no suite run; by reading and one prototype script):

| Id | Check | Result |
|---|---|---|
| P1 | D9's rule as a bash prototype, today's regex and `urllib`, on 36 targets (the two `host:22::module` rsync rows included) | every row of D9's table as written; of the 22 targets whose `.port` does not raise, part 1 agrees with `urllib`'s `.password` on 21; the other is `rclone://remote:path@x` (F3, exempt) |
| P2 | `env-wrapper:37-66` read | `MQTT_NAME` and `SESSION_SECRET` are assigned, then unset when empty; `zwave_env` and the `timezone` block never unset: **no test with inherited values** |
| P3 | `help:13-19`, `ui:17-25,63` read | only `type = secret` is hidden; `backup.target` is printed as stored: **gap** |
| P4 | `backup:673-684` read | `mkdir` runs before `ensure_agent`; its `exit 1` leaves the folder: **gap** |

New mutations for S2, each must fail a test on the PR head: `export_or_unset` never
unsets; part 2 of the rule never matches; `help` prints `backup.target` raw; the
navigator's list prints it raw; the folder is made before the agent check; the clean-up
after a failed duplicity is gone.

## Acceptance steps

- **S1.** Agent: run all suites and shellcheck on the PR head. All pass; report the
  numbers next to the baseline (993).
- **S2.** Agent: run the mutation table on the PR head. M4a, M4b, M4e and M4f now fail a
  test; every mutation named in D3 and D5–D12 fails its test. Report the table.
- **S3.** Agent: the PR's build is green on all three architectures. On a device that
  runs the snap from the PR's channel (the cabin Pi only with Joachim's go), refresh from
  the current release. The refresh completes and the service is active afterwards.
- **S4.** Agent: on that device, after the refresh, the journal has no «Testing …, or
  setting» line from the hooks and no DENIED line for `sort` on `cpu.max`. The running
  daemon's environment has `HOST` and `PORT` and no `ZWAVE_JS_CONF` (names only, never values).
- **S5.** Agent: on that device, the journal since the refresh has no `mkdir` of an old
  revision folder (F5). (The failed restore and the redacted target are not tested on
  the device: the cabin Pi has no backup target. The tests of D9 and D10 cover them.)

No step needs Joachim's own eyes or hands: the navigator change is covered by tests
against the gum call, and Settings already uses the same pre-fill on devices.

## Left to the plan

- The exact code of `export_or_unset`, `https_on`, the password rule and `redact_url`.
- The list of targets in the parity table (it must hold every row of D9's table, an
  IPv6 host, an empty password, and an `@` in a password).
- How `sanitize_config` tells the part 2 case apart for its log line.
- Whether `nav_edit_value` lives in `bin/ui` or `helper/ui` (it calls only `ui_*`).
