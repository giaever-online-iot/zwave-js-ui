# Driver-log prune survives a snap refresh (W-15) — design

- **Wish:** W-15 (Chim wishlist, zwave-js-ui), feature «Logs». Found as W-10 follow-up F1.
- **Classification:** bounded. One packaging bug, fixed in `src/helper/env-wrapper`, one new
  pair of `post-refresh` steps in `src/helper/functions`, and tests. No upstream change needed.
- **Base read:** `origin/main` 66a1dc8, packaging Z-Wave JS UI **v11.28.0**
  (`snap/snapcraft.yaml:4`). Upstream sources read at the exact versions that build pulls:
  zwave-js-ui tag `v11.28.0`, zwave-js tag `v15.34.1` (zwave-js-ui's `package.json` pin),
  winston-daily-rotate-file 5.0.0 and file-stream-rotator 0.6.1 (zwave-js-ui's
  `package-lock.json`; 0.6.1 is also the newest 0.6.x on npm, and winston-daily-rotate-file
  5.0.0, its newest release, still depends on `^0.6.1`).
- **Status:** spec, approved by Joachim at 0cd6041; amended for the slot-4 review findings
  (D3 and D7 amended, D13–D15 new). Nothing built.

## Intent

A user who turns on «log to file» expects Z-Wave JS to keep the driver logs for the number
of days set in the Z-Wave settings (`maxFiles`, default 7) and delete the rest. In the snap,
that stops after the first refresh: the logs are kept forever and disk use grows without
limit (1–2 MB gzipped a day at debug level on the cabin Pi). Success: on every refresh and
every day after it, the driver-log folder holds no dated log older than the configured
retention, without the user doing anything, and nothing outside the log folder changes.

## How it breaks (evidence)

### The writer

- zwave-js-ui gives the driver `logConfig.filename = <logsDir>/zwavejs_%DATE%.log`,
  `maxFiles = zwave.maxFiles || 7` (`api/lib/utils.ts` `buildLogConfig`, v11.28.0).
  `logsDir = ZWAVEJS_LOGS_DIR || <STORE_DIR>/logs` (`api/config/app.ts:15`).
- The snap sets `STORE_DIR=$SNAP_DATA` (`snap/snapcraft.yaml:83,98`) and
  `ZWAVEJS_LOGS_DIR="${STORE_DIR}/logs/zwavejs"` (`src/helper/env-wrapper:68`). So every
  path the logger sees is `/var/snap/zwave-js-ui/<revision>/logs/zwavejs/…`.
- Z-Wave JS 15.34.1 builds a `winston-daily-rotate-file` transport
  (`packages/core/src/bindings/log/node.ts:308-322`): `filename` as above,
  `auditFile: <logsDir>/zwavejs_logrotate.json`, `datePattern: YYYY-MM-DD`,
  `zippedArchive: true`, `maxFiles: "<maxFiles>d"`, `createSymlink` (`zwavejs_current.log`).
  The transport exists only when logging is enabled and `logToFile` is on (`node.ts:257-266`).
- The Zniffer uses the same Z-Wave JS transport with `zniffer_%DATE%.log`, so it keeps a
  `zniffer_logrotate.json` with the same flaw (`api/lib/ZnifferManager.ts:42,90-100`;
  settings `zniffer.logToFile`, `zniffer.maxFiles`).
- winston-daily-rotate-file 5.0.0 hands this to file-stream-rotator 0.6.1 with
  `max_logs: "7d"`, `audit_file`, `audit_hash_type: "sha256"`, `verbose: false`
  (`daily-rotate-file.js:81-98`).

### The flaw in file-stream-rotator 0.6.1

1. **It trusts the path stored inside the audit file.** `setAuditLog` reads the file named by
   `audit_file` and keeps its whole content, including the stored `auditLog` field; only `keep`
   is overwritten (`FileStreamRotator.js:210-247`). Every later save goes to
   `audit.auditLog` (`writeAuditLog`, :262-264) — after a refresh, the **old revision's**
   path. snapd copies `$SNAP_DATA` into the new revision folder on refresh, so the copy still
   says `/var/snap/zwave-js-ui/<old>/…`. Strict confinement lets the snap write only its own
   revision's data folder, so the save fails, and the failure is swallowed (`verbose: false`).
   The audit file in the current folder is therefore frozen at the last pre-refresh save.
2. **It deletes by the absolute name it stored.** Pruning (`addLogToAudit`, :386-397) runs
   when a new log file starts (daily). An expired entry's `name` is the old revision's path,
   so `removeFile` finds nothing there; winston-daily-rotate-file then deletes
   `name + ".gz"`, again at the old path (`daily-rotate-file.js:109-125`). The files in the
   current folder are never touched.
3. New files are added in memory only (the save fails), and a restart reloads the frozen
   file, so a file is pruned only if one process lives past the retention window. Each
   refresh restarts the daemon, so in practice nothing is ever deleted.

The hash in each entry is `sha256(name + "LOG_FILE" + date)` (`:282-283`, :380-384):
checked against the cabin Pi's first entry, it matches
(`e1a032b9…93777` for `/var/snap/zwave-js-ui/959/logs/zwavejs/zwavejs_2026-08-30.log` +
`LOG_FILE` + `1788078498057`). It ties each entry to its old absolute path, so an entry
cannot be «fixed» by editing the name alone.

file-stream-rotator 1.0.0 rewrote the audit code and saves to the configured file name
(`src/AuditManager.ts:39-46`), which fixes point 1 only; entries still hold absolute names.
No released winston-daily-rotate-file uses it.

### ZUI's own logs are not affected

ZUI's own file log (`z-ui_%DATE%.log`, `api/lib/logger.ts:144-160`) has the same stale
`zui-logs.audit.json`, but ZUI also runs its own hourly clean job (`setupCleanJob`,
`logger.ts:237-375`) that lists the log folder and deletes by file mtime against
`ZUI_LOG_MAXFILES` (default `7d`). That job uses no audit file and the current folder, so
ZUI's own logs keep being pruned. (Read from source; the cabin Pi has ZUI's own file log off,
so it could not be seen there.)

### On the cabin Pi (read-only, 2026-12-15 ~00:30 UTC)

- Installed: v11.28.0 **rev 1144** (current), revisions 1129 and 1138 kept (disabled). The
  W-10 finding saw rev 1090 / v11.26.2; the Pi has refreshed twice since. Its other facts hold.
- `current/logs/zwavejs/`: 30 dated driver logs from **2026-08-30 to 2026-12-15**, 33 MB
  (27 `.log.gz`, 3 uncompressed `.log` left by restarts across midnight); 21 of them,
  23.4 MB, are older than 7 days. No `z-ui_*` or `zniffer_*` files.
- `zwavejs_logrotate.json`: mtime **2026-09-04 11:25:34 UTC**, byte-identical in revs 1129,
  1138 and 1144; `keep: {days: true, amount: 7}`, `auditLog` and all six entries under
  `/var/snap/zwave-js-ui/959/` — a folder that no longer exists. New log files have been
  created daily since, none recorded.
- The kernel log shows no AppArmor denial for the `959` path, but it is flooded by another
  snap's ptrace denials and rate-limited (14,399 «callbacks suppressed» lines), so the
  denial on the save cannot be seen; the frozen mtime and the missing `959` folder show the
  save fails either way.
- The two kept older revisions each hold their own copy of the pile: 45 MB (1129) and
  52 MB (1138). The snap cannot delete them (other revisions are read-only to it); they go
  when snapd drops those revisions.
- Rotation runs at local midnight (Europe/Oslo): 22:00 UTC in summer, 23:00 UTC in winter.

## Goals

1. After a refresh, the driver and Zniffer logs are pruned to the configured retention again,
   by Z-Wave JS itself, with no further snap help.
2. The pile that has already built up is removed once, safely, at the refresh that brings the
   fix.
3. A later refresh, and a revert, never make the prune stop again.

## Non-goals

- Upstream changes (see D8).
- Any other user-facing path change: only the doc glob in D12 is touched.
- Old revision folders (`/var/snap/zwave-js-ui/<older>/`): the snap cannot write there.
- The pre-`ef5c80e` log folder `$SNAP_DATA/logs/` (no longer written to; does not grow).
- ZUI's own `z-ui_*` logs (pruned by ZUI's clean job).
- Moving `STORE_DIR` (see D2).

## Anti-goals

- Deleting anything a running Z-Wave JS would keep: the snap never prunes harder than the
  configured retention.
- Failing a refresh: snapd undoes a refresh whose `post-refresh` hook fails.
- Printing anything from `settings.json` other than the two logging values it reads.

## Approaches

| | Approach | Fixes future refreshes? | Fixes the existing stale audit? | Removes the pile? | Cost / risk |
|---|---|---|---|---|---|
| a | Log folder through `/var/snap/zwave-js-ui/current` (logs only) | yes, at the root: the paths never name a revision | no | no | one env line; must be seen working under confinement |
| a′ | `STORE_DIR` through `current` | yes | no | no | moves every path ZUI stores (`deviceConfigPriorityDir`, backups, the `store-dir` content slot); far beyond this bug |
| b | Reset stale audit files in `post-refresh` | only if it runs every refresh | yes | no | small; format-agnostic if it drops instead of rewriting |
| c | Snap prunes old dated logs (post-refresh) | as a safety net | — | yes | small; must mirror upstream's retention exactly |
| d | Report upstream | eventually | no | no | slow; 1.0.0 still keeps absolute names |

**Chosen: a + b + c**, with d left as a follow-up note. (a) removes the cause, so after the
first fixed refresh Z-Wave JS prunes on its own again (goal 1, 3). (b) is needed once anyway,
because (a) does not repair an audit file that already names an old revision. (c) removes the
pile, and keeps a bound on the logs even if a future library version finds a new way to lose
track. (b) and (c) alone would also bound the logs, but only to «retention + time since the
last refresh» and would rely on a refresh to prune at all; (a) alone would leave the pile and
the stale file.

## Design

### 1. Log folder through `current` (`src/helper/env-wrapper`)

Replace line 68 with: when `$SNAP_DATA`'s last component equals `$SNAP_REVISION` and
`realpath -e "$(dirname "$SNAP_DATA")/current"` is non-empty and equals
`realpath -e "$SNAP_DATA"`, export
`ZWAVEJS_LOGS_DIR="$(dirname "$SNAP_DATA")/current/logs/zwavejs"`; otherwise keep
`"${STORE_DIR}/logs/zwavejs"` (D3). Same physical folder; only the spelling changes, so every
path Z-Wave JS (and ZUI's logger, and the Zniffer) writes into an audit file reads
`/var/snap/zwave-js-ui/current/…` and stays valid in every revision.

The `logs` command does not run through env-wrapper (its app has no `command-chain`, `snap/snapcraft.yaml:122-125`), so it
never sees this variable and keeps its own default `$SNAP_DATA/logs/zwavejs`
(`src/bin/logs:69-74`). That is the same folder. While the snap runs, `current` points at
`$SNAP_DATA`'s revision, so `<parent>/current/logs/zwavejs` and `$SNAP_DATA/logs/zwavejs` are
two names for one directory. The `logs` command needs no change. The plan adds a test (E3)
that shows both names resolve to the same directory (`realpath`).

### 2. Reset stale audit files (`post-refresh`)

A new function in `src/helper/functions`, called from `src/hooks/post-refresh` after
`test_device_priority_dir`. For each of `zwavejs_logrotate.json`, `zniffer_logrotate.json`,
`zui-logs.audit.json` in `$SNAP_DATA/logs/zwavejs/`: if the file's text names a revision
folder of this snap — `<dirname $SNAP_DATA>/<revision>/` where `<revision>` is `x?[0-9]+`,
the same pattern `test_device_priority_dir` uses, with the parent path ERE-escaped the same
way — delete it and log one line naming the file (never its content). Z-Wave JS starts a fresh
audit file at the next start, now with `current` paths. A file that names only `current`
paths is left alone, so the step is a no-op on every later refresh.

### 3. Prune dated logs to the configured retention (`post-refresh`)

A second function, called right after step 2. For each prefix with its settings:

| Prefix | Enabled when (D7) | Retention |
|---|---|---|
| `zwavejs` | `.zwave.logEnabled` missing or `true`, and `.zwave.logToFile == true` | `.zwave.maxFiles` |
| `zniffer` | `.zniffer.enabled == true`, `.zniffer.logEnabled` missing or `true`, and `.zniffer.logToFile == true` | `.zniffer.maxFiles` |

- The gate mirrors when Z-Wave JS has a file transport at all: it creates one only when
  `logConfig.enabled` and `logConfig.logToFile` are both on (`node.ts:253-266`,
  `getInternalTransports`). ZUI passes `enabled: config.logEnabled` (`utils.ts:652`,
  `ZnifferManager.ts:91`); an undefined `enabled` is dropped (`nonUndefinedLogConfigKeys`,
  `log/shared.ts:146-154`, applied at `node.ts:138-142`) and the default `enabled: true`
  stays, so a missing `logEnabled` means on. A present `logEnabled` that is not `true` (false,
  null) counts as off: pruning less than upstream is always safe. The Zniffer builds no
  driver, and so no transport, unless `zniffer.enabled` is set (`ZnifferManager.ts:82-85`).
- Retention mirrors upstream exactly (D13): a JSON number `v` with `1 ≤ v ≤ 365` gives
  `floor(v)` days; anything else (missing, `null`, `0`, a string, a boolean, `0.5`, `365.5`,
  `400`, negative) gives 7. ZUI passes `config.maxFiles || 7` (`utils.ts:655`,
  `ZnifferManager.ts:96`); Z-Wave JS drops any value that is not a number from 1 to 365,
  non-integers included, and keeps its default 7 (`node.ts:165-172`); it hands
  `"<v>d"` to winston-daily-rotate-file, and file-stream-rotator reads the leading digits
  only (`/^(\d+)/`, `FileStreamRotator.js:213-243`): `3.5` keeps 3 days.
- Read with `yq` from `settings.json` (`zui_settings_file r`); only the gate keys and
  `maxFiles` of that prefix are read, and only the resulting number is logged. No readable
  `settings.json`, an unparseable one, or the gate off: skip that prefix.
- Delete, in `$SNAP_DATA/logs/zwavejs/` only (no recursion, no symlinks:
  `find -P <dir> -maxdepth 1 -type f`), files named exactly
  `<prefix>_YYYY-MM-DD.log` or `<prefix>_YYYY-MM-DD.log.gz` whose mtime is more than
  `retention × 24 h` old, measured in minutes (`-mmin +$((retention*1440))`, D14). No
  size-suffix form (`.log.N`, `.log.N.gz`) exists: Z-Wave JS sets no `maxSize`
  (`node.ts:308-322`), so winston-daily-rotate-file passes no `size` and file-stream-rotator
  never adds a count (`daily-rotate-file.js:86`). mtime, not the date in the name:
  a day's file is last written at the end of that day, so this is never stricter than
  Z-Wave JS (which counts from the file's creation).
- **A `.gz` file's mtime is never earlier than the day it covers.** winston-daily-rotate-file
  writes the `.gz` as a new file when it rotates, at local midnight after the day ends or later
  (`daily-rotate-file.js:128-160`: on `rotate` it streams the old file through `zlib.createGzip()` into a new `fs.createWriteStream(oldFile + ".gz")` and sets no utimes). So the mtime is
  the time of the rotation, not the log's first line. The cabin Pi shows both cases:
  `zwavejs_2026-12-14.log.gz` has mtime 2026-12-14 23:00 UTC (local midnight), and
  `zwavejs_2026-11-24.log.gz` has 2026-11-30 20:03 (gzipped at the next rotation after a gap).
  An uncompressed `.log` left by a restart has its last-write time. In every case, mtime is at
  least the end of the dated day, so `mtime older than N days` keeps every file Z-Wave JS would
  keep.
- Log one summary line per prefix: how many files were deleted and the retention used.

Runs on every refresh (no marker): with step 1 in place it usually finds nothing, and when it
does find something it is exactly what Z-Wave JS would have deleted.

### Hook rules

Both functions follow the `post-refresh` rule: log and carry on. Each always returns 0; a
`yq` failure or a failed delete is logged with `lprint` and skipped. A missing `logs/zwavejs`
is skipped silently: an install that never logged to file has none, so a line on every
refresh would be noise.
`DAEMONIZED=1` sends the lines to syslog. The daemon is stopped while `post-refresh` runs,
so nothing races the library for the audit file: snapd queues `stop-snap-services`,
`copy-snap-data`, `link-snap` (which moves `current`), then the `post-refresh` hook, then
`start-snap-services` (snapd master, `overlord/snapstate/snap.go` :184-256, :266 →
:548-549, :426-428).

### Revert, and the README's host command

- `snap revert` to a fixed revision: `current` then points at that revision's folder, which
  holds its own pre-refresh copy of the logs and audit file, also spelled with `current`.
  Correct.
- Revert to a revision from before this fix: that revision's folder is untouched (we only
  write the new revision's folder); it behaves as today. Refreshing forward again runs
  steps 2 and 3 again. No worse than today.
- The pile in an older revision's folder reappears after a revert to it; it is that
  revision's own copy and goes when snapd drops the revision.
- The README's Security host command changes modes on the revision folders; this design
  changes no modes and deletes only regular files inside `logs/zwavejs/`, so the two do not
  interact. `secure_data_dirs` (first step of `post-refresh`) is unaffected.

## Decisions record

- **D1 — Fix in the snap, now.** The bug lives in file-stream-rotator 0.6.1, but the trigger
  (a data folder whose path changes on every refresh) is the snap's. An upstream fix would
  take an unknown time, and file-stream-rotator 1.0.0 already shows the likely shape: it would
  still store absolute names, so an existing audit file would still be stale.
- **D2 — Only the log folder goes through `current`; `STORE_DIR` stays `$SNAP_DATA`.** Moving
  `STORE_DIR` would change every stored path (device-config priority folder, backups, the
  `store-dir` content slot) to cure one logger bug. `ZWAVEJS_LOGS_DIR` already exists for this
  and is read only by the loggers and the Zniffer.
- **D3 — Use `current` only when `$SNAP_DATA` really is `<parent>/$SNAP_REVISION` and
  `<parent>/current` exists**; otherwise keep today's path. Keeps tests, `snap try` and any
  unusual layout working exactly as now.
  *Amended (slot-4 review):* «exists» is not enough; `realpath -e <parent>/current` must be
  non-empty and equal `realpath -e $SNAP_DATA`. Reason: if `current` ever pointed at another
  revision (a half-done refresh, a hand-made link), the logs would be written into that
  revision's folder, which strict confinement forbids and which is not the folder the hooks
  prune. The check costs two `realpath` calls.
- **D4 — Drop a stale audit file instead of rewriting it.** Rewriting would mean recomputing
  each entry's `sha256(name + "LOG_FILE" + date)`, i.e. depending on file-stream-rotator's
  internal format, which 1.0.0 already changed. Dropping is format-agnostic. Cost: entries for
  the last few days are forgotten, so Z-Wave JS will not delete those files itself; step 3
  catches them at a later refresh. Bounded by the retention, once.
- **D5 — Staleness = the file names a revision folder of this snap.** Plain text match, so it
  holds whatever the audit format; with D2 in place a fresh audit never matches, making the
  step idempotent.
- **D6 — The snap prunes to the configured retention, on every refresh, by mtime.** Mirrors
  upstream's value rules (D7); mtime is never stricter than upstream's creation-date count;
  running every refresh costs one `find` and keeps a bound if the library ever loses track
  again.
- **D7 — Prune a prefix only while its `logToFile` is on.** Z-Wave JS prunes only while its
  file transport exists; a user who turned file logging off keeps what is there, and with
  logging off the folder does not grow.
  *Amended (slot-4 review):* the gate is the whole condition under which the transport
  exists: `logEnabled` (missing = on) and `logToFile`, plus `zniffer.enabled` for the Zniffer
  (§3 gives the sources). Same reason: a user whose transport is off keeps what is there.
  `zniffer.enabled` was not in the review finding; it follows from the same rule, since a
  disabled Zniffer builds no logger at all.
- **D8 — No upstream issue in this wish.** Filing one is an outward-facing act and does not
  change the snap fix; recorded as a follow-up for Joachim to decide.
- **D9 — Only the current revision's folder is cleaned.** Strict confinement forbids writing
  other revisions; their copies age out with them.
- **D10 — ZUI's own logs are left to ZUI's clean job**, but its stale `zui-logs.audit.json`
  is dropped too, so its file-stream-rotator stops writing to a dead path.
- **D11 — The pile is deleted automatically at the refresh that brings the fix, for every
  user, down to their own retention setting.** Joachim's choice: W-15 Q1.a1, «1 Delete them
  automatically at that refresh» (decision 1 on the card). Step 3 therefore runs with no date
  floor: on the first fixed refresh it removes every dated `zwavejs_`/`zniffer_` log older than
  the configured retention. Reason: the retention setting is the user's own statement of what
  to keep, and the pile exists only because of this bug. On the cabin Pi this deletes the
  21 files (23 MB, 2026-08-30 to 2026-12-07) that include the Heatit debug days W-10 read.
  Those are already safe: the controller copied every cabin driver log (2026-08-30 to
  2026-12-14) to the laptop, with matching checksums, into the W-10 worktree's `evidence/raw`.
  Rejected alternative: fix only future pruning and leave the pile for users to delete by hand.
- **D12 — The doc glob is fixed in this wish.** `README.md:127` and `CLAUDE.md:53` give
  `sudo sh -c 'tail -f /var/snap/zwave-js-ui/current/*.log'`. Since `ef5c80e` the logs live in
  `current/logs/zwavejs/`, so that glob matches nothing. Both become
  `sudo sh -c 'tail -F /var/snap/zwave-js-ui/current/logs/zwavejs/*_current.log'`. Capital
  `-F`: `*_current.log` are symlinks that the rotate library moves to the new day's file at
  local midnight. `tail -f` keeps reading the file the link pointed to when it started, so it
  goes silent after the first rotation. `tail -F` follows the name and reopens it. This is the
  same folder this wish works on, and a one-line doc change is cheaper than a separate wish.

- **D13 — Retention is `floor(maxFiles)` for a number from 1 to 365, else 7.** (Slot-4
  review.) Z-Wave JS accepts any number in that range, non-integers included, and
  file-stream-rotator keeps the integer part. The earlier rule («an integer 1–365, else 7»)
  turned `3.5` into 7: never harmful, but not exact. Mirroring it exactly keeps the snap from
  keeping logs Z-Wave JS itself would have deleted.
- **D14 — Age is compared in minutes, not days.** (Slot-4 review.) `find -mtime +N` drops the
  fraction of a day, so it matches only files at least `(N+1) × 24 h` old: a day laxer than
  «more than N × 24 h». `-mmin +$((N*1440))` is precise to the minute. The tests pin both
  edges (L10).
- **D15 — Writing through `current` is proven under strict confinement before merge.**
  (Slot-4 review.) Unit tests cannot show what AppArmor allows. Acceptance step S5 installs the
  PR-channel build on a confined host with «log to file» on, before the PR merges. The host is
  one the controller names; never the laptop, and never the cabin Pi without Joachim's go.

## Tests

Following `tests/hooks_test.sh` (bash, `tests/lib/assert.sh`, `SNAP_DATA` under the
checkout because the `yq` snap cannot read `/tmp`, `logger` stub capturing syslog lines;
the A8 case already runs `post-refresh` with `SNAP_DATA="$T/x43"` for a revision-pinned path).

New `post-refresh` cases (`SNAP_DATA="$T/1144"`, logs in `$T/1144/logs/zwavejs`):

- **L1** stale `zwavejs_logrotate.json` (`auditLog` and entries under `$T/959/…`, copied
  from the cabin Pi's shape) → rc 0, file gone, a syslog line names it.
- **L2** the same file with `$T/current/…` paths → byte-identical afterwards.
- **L3** dated files with `touch -d`: `zwavejs_<10 days ago>.log.gz` and `.log` deleted;
  `zwavejs_<2 days ago>.log.gz` kept; `zwavejs_current.log` symlink kept; an old
  `z-ui_<date>.log` and an unrelated old file kept; summary line logged.
- **L4** `.zwave.maxFiles: 3` → a 5-day-old file deleted; `maxFiles` `0`, `400`, `"abc"`
  → 7 used.
- **L5** `.zwave.logToFile: false` → nothing deleted.
- **L6** Zniffer prefix follows `.zniffer.*`, independent of `.zwave.*`.
- **L7** no logs folder, no `settings.json`, unparseable `settings.json` → rc 0.
- **L8** a sentinel value elsewhere in `settings.json` never appears in the syslog capture.
- **L9** a delete that fails (folder made read-only) → rc 0, logged, the next steps still run.
- **L10** retention boundary (D14), `maxFiles: 3`: a file aged `3 × 24 h − 1 h` is kept, a
  file aged `3 × 24 h + 1 h` is deleted. The second fails under `-mtime +3`.
- **L11** no recursion: an old dated `zwavejs_<date>.log.gz` in a subfolder of
  `logs/zwavejs` survives.
- **L12** the `logEnabled` gate: `.zwave.logEnabled: false` with `logToFile: true` → nothing
  deleted; `logEnabled` missing → pruned. `.zniffer.enabled: false` (or missing) → no
  `zniffer_` file deleted.
- **L13** retention values (D13): `maxFiles: 3.5` → 3 days; `"5"`, `true`, `0.5`, `365.5` → 7.

New `tests/env_wrapper_test.sh` cases (labels `LD…`; `E0`–`E9` are taken). Each sets
`STORE_DIR=$SNAP_DATA` (the daemon app's environment does; the test harness does not, and
without it the fallback reads `/logs/zwavejs`): **LD1** `SNAP_DATA=<tmp>/1144`,
`SNAP_REVISION=1144`, `<tmp>/current → 1144` → `ZWAVEJS_LOGS_DIR=<tmp>/current/logs/zwavejs`;
**LD2** no `current` → `$SNAP_DATA/logs/zwavejs` as today; **LD3** `SNAP_REVISION` ≠ the last
component of `SNAP_DATA` → today's path; **LD4** `current → 1138` (another revision) → today's
path (D3 amendment); **LD5** in the LD1 layout, `realpath` of the exported `ZWAVEJS_LOGS_DIR`
equals `realpath "$SNAP_DATA/logs/zwavejs"` (the `logs` command reads the same folder).

Mutation checks: removing the drop makes L1 fail; widening the name pattern or dropping the
`logToFile` gate makes L3/L5 fail; dropping the `logEnabled` gate makes L12 fail; `-mtime`
in place of `-mmin` makes L10 fail; removing `-maxdepth 1` makes L11 fail; reverting
env-wrapper line 68 makes LD1 fail; dropping the `realpath` comparison makes LD4 fail.

## Acceptance steps

S1–S4 keep their numbers; S5 is new (D15) and runs **before merge**, after S1.

- **S1** Agent: on the branch, `tests/hooks_test.sh` and `tests/env_wrapper_test.sh` pass
  with the new cases, the whole `tests/` suite passes, and each mutation above turns its test
  red. `README.md` and `CLAUDE.md` give `tail -F` on the `current/logs/zwavejs/*_current.log` glob (D12).
- **S2** Agent: after the cabin Pi refreshes to a revision with the fix (read-only, `sudo -n`):
  the journal holds the `post-refresh` lines (stale audit dropped, N files pruned at 7 days);
  `current/logs/zwavejs/` holds no dated `zwavejs_` file with mtime older than 7 days; nothing
  else in `current/` changed (`settings.json` mtime unchanged).
- **S3** Agent: after the first local midnight following S2: `zwavejs_logrotate.json` exists
  with a fresh mtime and names only `/var/snap/zwave-js-ui/current/…` paths;
  `zwave-js-ui.logs zwjs` shows live driver lines; no AppArmor denial for `current/logs` in
  the kernel log.
- **S4** Agent: eight or more days after S2, the oldest dated `zwavejs_` file in
  `current/logs/zwavejs/` is at most 8 days old, and `zwavejs_logrotate.json` still has a mtime
  from the last midnight (Z-Wave JS writes and prunes on its own).
- **S5** Agent, before merge (D15): on a confined test host the controller names (not the
  laptop, and not the cabin Pi without Joachim's go), install the PR channel build
  (`v<MM>/edge/pr-<N>`), turn «log to file» on and start the daemon. Then:
  `zwavejs_logrotate.json` in `current/logs/zwavejs/` names `/var/snap/zwave-js-ui/current/…`
  paths and no revision path; `zwavejs_current.log` grows; the kernel log (`journalctl -k`)
  shows no AppArmor `DENIED` for `zwave-js-ui` since the start.

## Left to the plan

- Exact function names and the place in `functions`; the `find` name pattern as a regex.
- Whether `yq` reads both keys in one call.
- The README/CLAUDE.md line for the new `post-refresh` steps.
