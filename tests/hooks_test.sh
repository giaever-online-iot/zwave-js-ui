#!/usr/bin/env bash
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
source "$HERE/lib/assert.sh"
export SNAP="$ROOT/src" SNAP_NAME=zwave-js-ui
T="$(mktemp -d "$ROOT/tests/.tmp.XXXXXX")"; trap 'rm -rf "$T"' EXIT     # under the checkout: the yq snap cannot read /tmp
export SNAP_DATA="$T/data" SNAP_COMMON="$T/common" SNAPCTL_STATE="$T/state" SNAPCTL_LOG="$T/snapctl.log" LOGGER_LOG="$T/logger.log"
mkdir -p "$SNAP_DATA" "$SNAP_COMMON" "$SNAPCTL_STATE" "$T/bin"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$LOGGER_LOG"\n' > "$T/bin/logger"; chmod +x "$T/bin/logger"   # hooks run DAEMONIZED: lprint -> logger
export PATH="$T/bin:$HERE/fixtures/bin:$PATH"
reset_state() { rm -rf "$SNAPCTL_STATE"; mkdir -p "$SNAPCTL_STATE"; : > "$SNAPCTL_LOG"; : > "$LOGGER_LOG"; rm -f "$SNAP_COMMON/.daemon-config.sha256"
                for kv in "$@"; do printf '%s' "${kv#*=}" > "$SNAPCTL_STATE/${kv%%=*}"; done; }
run_hook()   { bash "$ROOT/src/hooks/$1" >"$T/stdout" 2>"$T/stderr"; }
digest_now() { ( source "$ROOT/src/helper/catalog"; daemon_config_digest ); }
VALID=(server.port=8091 server.ssl=false session.cookie-secure=false)

reset_state "${VALID[@]}"; run_hook configure; assert_status "$?" 0 "C1: valid config -> rc 0"
assert_contains "$(cat "$SNAPCTL_LOG")" "restart zwave-js-ui.zwave-js-ui" "C1: active + no digest file -> restart (timer line is inactive)"
assert_contains "$(cat "$LOGGER_LOG")" "Restarting zwave-js-ui.zwave-js-ui" "C1: restart notice goes to syslog"; assert_eq "$(cat "$T/stdout")" "" "C1: configure prints nothing on stdout (DAEMONIZED)"
reset_state "${VALID[@]}"; SNAPCTL_MAIN_STATE=inactive run_hook configure
assert_not_contains "$(cat "$SNAPCTL_LOG")" "restart" "C2: inactive daemon -> no restart"
reset_state "${VALID[@]}"; run_hook configure; digest_now > "$SNAP_COMMON/.daemon-config.sha256"; : > "$SNAPCTL_LOG"
run_hook configure; assert_not_contains "$(cat "$SNAPCTL_LOG")" "restart" "C3: equal digest (refresh case) -> no restart"
printf 'file:///x' > "$SNAPCTL_STATE/backup.target"; run_hook configure; assert_not_contains "$(cat "$SNAPCTL_LOG")" "restart" "C3: backup-only change -> no restart"
printf '10.0.0.9' > "$SNAPCTL_STATE/server.host"; run_hook configure; assert_contains "$(cat "$SNAPCTL_LOG")" "restart zwave-js-ui.zwave-js-ui" "C3: daemon key change -> restart"
reset_state server.ssl=false session.cookie-secure=false; run_hook configure; assert_status "$?" 0 "C4: unset server.port -> rc 0 (seeded, A3)"
assert_eq "$(cat "$SNAPCTL_STATE/server.port")" "8091" "C4: server.port seeded to 8091"
for bad in "server.port=abc|!! server.port must be a whole number, got abc" "server.port=70000|a port number 1-65535" "server.ssl=yes|!! server.ssl must be true or false, got yes" "backup.dir=relative|an absolute path" "backup.retention=x|a whole number"; do
    kv="${bad%%|*}"; msg="${bad#*|}"; reset_state "${VALID[@]}" "$kv"; run_hook configure; rc=$?
    assert_status "$rc" 1 "C5: $kv rejected"; assert_contains "$(cat "$T/stderr")" "$msg" "C5: $kv message"
    assert_not_contains "$(cat "$SNAPCTL_LOG")" "restart" "C5: $kv -> no restart"
    assert_eq "$(cat "$T/stdout")" "" "C5: $kv -> nothing on stdout"; assert_eq "$(grep -vc '^!! ' "$T/stderr")" "0" "C5: $kv -> stderr holds only the !! line"
done
reset_state "${VALID[@]}" session.secret=SUPERSECRETVALUE; run_hook configure
assert_not_contains "$(cat "$LOGGER_LOG")$(cat "$T/stdout")$(cat "$T/stderr")" "SUPERSECRETVALUE" "C6: secret never logged"
reset_state "${VALID[@]}" "mqtt.name=my client=1"; run_hook configure; assert_status "$?" 0 "C7: value with space and = passes"
assert_eq "$(cat "$SNAPCTL_STATE/mqtt.name")" "my client=1" "C7: value untouched"
reset_state "${VALID[@]}"; SNAPCTL_SERVICES_FAIL=1 run_hook configure; assert_status "$?" 0 "C8: services unknown -> rc 0"
assert_not_contains "$(cat "$SNAPCTL_LOG")" "restart" "C8: services unknown -> no restart"
reset_state "${VALID[@]}"; printf 'garbage\n' > "$SNAP_COMMON/.daemon-config.sha256"; run_hook configure
assert_contains "$(cat "$SNAPCTL_LOG")" "restart zwave-js-ui.zwave-js-ui" "C9: corrupt digest file reads as changed -> restart"
reset_state "${VALID[@]}" session.secret=6ba7b810-9dad-11d1-80b4-00c04fd430c8; run_hook post-refresh
assert_contains "$(cat "$SNAPCTL_LOG")" "unset session.secret" "P1: post-refresh removes the seeded v1 UUID"
assert_eq "$(grep -c "^set session.secret" "$SNAPCTL_LOG")" "0" "P1: nothing re-seeds it"
assert_not_contains "$(cat "$LOGGER_LOG")" "6ba7b810" "P1: value not in syslog"
_rc=0; [ -e "$SNAP_COMMON/.session-secret-migrated" ] || _rc=1; assert_status "$_rc" 0 "P1: migration marker written"
V1=6ba7b810-9dad-11d1-80b4-00c04fd430c8
reset_state "${VALID[@]}" session.secret=$V1; run_hook post-refresh   # marker from P1 present
assert_not_contains "$(cat "$SNAPCTL_LOG")" "unset session.secret" "P3: marker present -> a deliberately set v1 UUID is kept"
assert_eq "$(cat "$SNAPCTL_STATE/session.secret")" "$V1" "P3: value untouched"
rm -f "$SNAP_COMMON/.session-secret-migrated"; reset_state "${VALID[@]}" session.secret=$V1; SNAPCTL_UNSET_FAIL=1 run_hook post-refresh
assert_not_contains "$(cat "$LOGGER_LOG")" "removed the generated" "P4: failed unset -> no 'removed' line"
# P2: values the old hook accepted but validate_config now rejects must not fail the refresh
reset_state "${VALID[@]}" server.force-disable-ssl=YESPLEASE backup.retention=-5; run_hook post-refresh; assert_status "$?" 0 "P2: post-refresh with invalid stored values -> rc 0"
assert_eq "$(cat "$SNAPCTL_STATE/server.force-disable-ssl" 2>/dev/null)" "false" "P2: invalid server.force-disable-ssl unset, then re-seeded to its default"
_rc=0; [ ! -e "$SNAPCTL_STATE/backup.retention" ] || _rc=1; assert_status "$_rc" 0 "P2: invalid backup.retention unset (run-time default applies)"
assert_contains "$(cat "$LOGGER_LOG")" "server.force-disable-ssl: removed invalid value; the default applies" "P2: notice for server.force-disable-ssl"
assert_contains "$(cat "$LOGGER_LOG")" "backup.retention: removed invalid value; the default applies" "P2: notice for backup.retention"
p2all="$(cat "$LOGGER_LOG" "$T/stdout" "$T/stderr")"; assert_not_contains "$p2all" "YESPLEASE" "P2: bool value never printed"; assert_not_contains "$p2all" "-5" "P2: int value never printed"
run_hook configure; assert_status "$?" 0 "P2: the configure run that follows passes"
reset_state "${VALID[@]}"; mkdir -p "$SNAP_DATA/.ext-config/devices"; : > "$SNAP_DATA/.ext-config/devices/index.json"
_rc=0; run_hook post-refresh; [ ! -e "$SNAP_DATA/.ext-config/devices/index.json" ] || _rc=1; assert_status "$_rc" 0 "A9: index.json removed"
assert_not_contains "$(cat "$T/stderr")" "null byte" "A9: no bash warning"
printf '{"mqtt":{"host":"x"}}' > "$SNAP_DATA/settings.json"; cp "$SNAP_DATA/settings.json" "$T/ref.json"; : > "$LOGGER_LOG"
run_hook post-refresh; cmp -s "$SNAP_DATA/settings.json" "$T/ref.json"; assert_status "$?" 0 "A8: settings.json without the key is untouched"
assert_not_contains "$(cat "$LOGGER_LOG")" "not writable" "A8: no misleading log line"
mkdir -p "$T/x43/prio"; printf '{"zwave":{"deviceConfigPriorityDir":"%s/x42/prio"}}' "$T" > "$T/x43/settings.json"
SNAP_DATA="$T/x43" run_hook post-refresh; assert_eq "$(yq -r '.zwave.deviceConfigPriorityDir' "$T/x43/settings.json")" "$T/x43/prio" "A8: stale revision path still rewritten"
reset_state "${VALID[@]}" server.prot=SEKRIT; run_hook configure; assert_status "$?" 1 "U2: unknown key rejected"
assert_contains "$(cat "$T/stderr")" '!! unknown setting "server.prot" — remove it with: sudo snap unset zwave-js-ui server.prot. Known settings: zwave-js-ui.help (common) or sudo zwave-js-ui.ui → Settings (all)' "U2: message"
assert_not_contains "$(cat "$T/stderr")$(cat "$LOGGER_LOG")" "SEKRIT" "U2: value never shown"; assert_not_contains "$(cat "$SNAPCTL_LOG")" "restart" "U2: no restart"
reset_state "${VALID[@]}" mqtt.host=broker; run_hook configure; assert_contains "$(cat "$T/stderr")" "MQTT broker settings live in settings.json — sudo zwave-js-ui.ui → MQTT broker" "U3: mqtt hint"
reset_state "${VALID[@]}" server.prot=SEKRIT; run_hook post-refresh; assert_status "$?" 0 "U6: post-refresh rc 0"
assert_contains "$(cat "$SNAPCTL_LOG")" "unset server.prot" "U6: stray key unset at refresh"; assert_contains "$(cat "$LOGGER_LOG")" "server.prot: removed unknown setting" "U6: notice"; assert_not_contains "$(cat "$LOGGER_LOG")" "SEKRIT" "U6: value not logged"
: > "$SNAPCTL_LOG"; run_hook configure; assert_status "$?" 0 "U6: configure passes after the refresh cleaned up"
reset_state "${VALID[@]}"; SNAPCTL_GET_D_RAW='garbage' run_hook configure; assert_status "$?" 0 "U4: unreadable get -d does not fail the hook"
reset_state "${VALID[@]}" foo.bar=1; run_hook configure; assert_status "$?" 0 "U7: key under an unknown namespace is undetectable by design"
run_hook post-refresh; assert_not_contains "$(cat "$SNAPCTL_LOG")" "unset foo.bar" "U7: sanitizer leaves it alone"
reset_state server.port=8091 server.ssl=false session.cookie-secure=true; run_hook configure; assert_status "$?" 1 "P5: cookie-secure=true without HTTPS rejected"
assert_contains "$(cat "$T/stderr")" "!! session.cookie-secure=true needs server.ssl=true (secure cookies only work over HTTPS) — or unset it: sudo snap unset zwave-js-ui session.cookie-secure" "P5: message"
assert_not_contains "$(cat "$SNAPCTL_LOG")" "restart" "P5: no restart"
CMIG="$SNAP_COMMON/.cookie-secure-migrated"
rm -f "$CMIG"; reset_state server.port=8091 server.ssl=false session.cookie-secure=false; run_hook post-refresh; assert_status "$?" 0 "P6a: rc 0"
assert_contains "$(cat "$SNAPCTL_LOG")" "unset session.cookie-secure" "P6a: install-time copy unset"
assert_contains "$(cat "$LOGGER_LOG")" "session.cookie-secure: now follows server.ssl (was the install-time copy)" "P6a: notice"
_rc=0; [ -e "$CMIG" ] || _rc=1; assert_status "$_rc" 0 "P6a: marker written"
_rc=0; [ ! -e "$SNAPCTL_STATE/session.cookie-secure" ] || _rc=1; assert_status "$_rc" 0 "P6a: not re-seeded"
rm -f "$CMIG"; reset_state server.port=8091 server.ssl=false session.cookie-secure=true; run_hook post-refresh; assert_status "$?" 0 "P6b: rc 0"
assert_contains "$(cat "$SNAPCTL_LOG")" "unset session.cookie-secure" "P6b: sanitizer unsets it"
assert_contains "$(cat "$LOGGER_LOG")" "session.cookie-secure: removed (needs server.ssl=true)" "P6b: notice"
run_hook configure; assert_status "$?" 0 "P6b: the configure run that follows passes"
reset_state server.port=8091 server.ssl=false session.cookie-secure=false; run_hook post-refresh   # marker from P6b present
assert_not_contains "$(cat "$SNAPCTL_LOG")" "unset session.cookie-secure" "P6c: marker present -> a deliberate false is kept"
# W-14: snapd keeps a group whose last setting was unset as an empty map ("session":{}); the cabin Pi's
# refresh (server.ssl=false, session.cookie-secure=false) failed configure on it and snapd rolled back.
reset_state server.port=8091 server.ssl=false; snapctl set session.cookie-secure=false; snapctl unset session.cookie-secure
assert_eq "$(snapctl get -d session)" '{"session":{}}' "W14-F: fake snapctl keeps the emptied group, like snapd"
snapctl unset session; assert_eq "$(snapctl get -d session)" '{}' "W14-F: unsetting the group itself removes it"
rm -f "$CMIG"; reset_state server.port=8091 server.ssl=false session.cookie-secure=false; run_hook post-refresh; assert_status "$?" 0 "W14-1: post-refresh rc 0"
assert_contains "$(snapctl get -d session)" '"session":{}' "W14-1: the migration leaves session as an empty map"
run_hook configure; assert_status "$?" 0 "W14-1: the refresh's configure passes on the empty session group"
assert_not_contains "$(cat "$T/stderr")" "unknown setting" "W14-1: no unknown-setting error"
reset_state "${VALID[@]}"; snapctl unset session.cookie-secure; run_hook configure; assert_status "$?" 0 "W14-2: snap unset session.cookie-secure (its own hint) passes configure"
reset_state "${VALID[@]}" session.bogus=1; snapctl unset session.cookie-secure; run_hook configure; assert_status "$?" 1 "W14-3: a stray key in the group is still refused"
assert_contains "$(cat "$T/stderr")" 'unknown setting "session.bogus"' "W14-3: names the stray key"
reset_state "${VALID[@]}" backup.gdrive-credentials=/x.json; run_hook configure; assert_status "$?" 0 "G1: backup.gdrive-credentials is a known key (configure rc 0)"
run_hook post-refresh; assert_not_contains "$(cat "$SNAPCTL_LOG")" "unset backup.gdrive-credentials" "G1: post-refresh leaves it alone"
assert_eq "$(cat "$SNAPCTL_STATE/backup.gdrive-credentials" 2>/dev/null)" "/x.json" "G1: value kept"
reset_state server.port=8091; run_hook configure; run_hook post-refresh
assert_not_contains "$(cat "$SNAPCTL_LOG")" "set timezone" "P7: timezone never seeded"
assert_not_contains "$(cat "$SNAPCTL_LOG")" "set session.cookie-secure" "P7: cookie-secure never seeded"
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
# D2: snap confinement denies chmod on SNAP_DATA and SNAP_COMMON themselves (cabin Pi, rev 1129: «operation="chmod"
# profile="snap.zwave-js-ui.hook.post-refresh" ... denied_mask="w"»), so the hooks make their DIRECT children owner-only:
# never the two dirs, never recursive, never through a symlink, never failing the hook.
D2_DATA="$SNAP_DATA" D2_COMMON="$SNAP_COMMON"; export SNAP_DATA="$T/d2/data" SNAP_COMMON="$T/d2/common"   # own dirs: exact counts
OUT="$T/d2/outside"; CHMOD_LOG="$T/d2/chmod.log"; export CHMOD_LOG
loosen() {   # fresh dirs: a 644 file, a 755 dir (with a 755 dir and a 644 file below), a 600 file, a link out. /usr/bin/chmod: M5 fakes chmod
    local d
    rm -rf "$T/d2"; mkdir -p "$OUT"; : > "$OUT/target"; /usr/bin/chmod 644 "$OUT/target"
    for d in "$SNAP_DATA" "$SNAP_COMMON"; do
        mkdir -p "$d/sub/deep"; : > "$d/loose.json"; : > "$d/private"; : > "$d/sub/deep/f"; ln -s "$OUT/target" "$d/link"
        /usr/bin/chmod 644 "$d/loose.json" "$d/sub/deep/f"; /usr/bin/chmod 600 "$d/private"; /usr/bin/chmod 755 "$d" "$d/sub" "$d/sub/deep"
    done
}
modes() { stat -c '%a' "$1" "$1/loose.json" "$1/sub" "$1/private" "$1/sub/deep" "$1/sub/deep/f" | paste -sd' '; }
#                 dir loose sub private deep deep/f
D2_AFTER="755 600 700 600 755 644"   # the dir itself untouched; deep entries untouched (unreachable once sub is 700)
for h in install post-refresh configure; do
    reset_state "${VALID[@]}"; loosen; run_hook "$h"; assert_status "$?" 0 "M1: $h rc 0"
    assert_eq "$(modes "$SNAP_DATA")" "$D2_AFTER" "M1: $h -> SNAP_DATA's direct children owner-only, nothing else"
    assert_eq "$(modes "$SNAP_COMMON")" "$D2_AFTER" "M1: $h -> SNAP_COMMON's direct children owner-only, nothing else"
    assert_contains "$(cat "$LOGGER_LOG")" "$SNAP_DATA: 2 item(s) made owner-only" "M1: $h logs SNAP_DATA's count"
    assert_contains "$(cat "$LOGGER_LOG")" "$SNAP_COMMON: 2 item(s) made owner-only" "M1: $h logs SNAP_COMMON's count"
    assert_eq "$(stat -c %a "$OUT/target")" "644" "M4: $h -> a symlink's target outside keeps its mode"
    assert_eq "$(readlink "$SNAP_DATA/link")" "$OUT/target" "M4: $h -> the symlink itself is left as it is"
done
reset_state "${VALID[@]}" server.port=abc; loosen; run_hook configure; assert_status "$?" 1 "M2: rejected snap set still fails"
assert_eq "$(modes "$SNAP_DATA") / $(modes "$SNAP_COMMON")" "$D2_AFTER / $D2_AFTER" "M2: a rejected snap set still tightens the children"
reset_state "${VALID[@]}"; run_hook configure   # everything already private after M2
assert_not_contains "$(cat "$LOGGER_LOG")" "owner-only" "M3: nothing to change -> no log line"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" >> "$CHMOD_LOG"\nexec /usr/bin/chmod "$@"\n' > "$T/bin/chmod"; /usr/bin/chmod +x "$T/bin/chmod"
for h in install post-refresh configure; do reset_state "${VALID[@]}"; loosen; : > "$CHMOD_LOG"; run_hook "$h"
    assert_contains "$(cat "$CHMOD_LOG")" "$SNAP_DATA/loose.json" "M7: $h -> the chmod fixture saw the hook's chmod"
    assert_eq "$(grep -cxE "($SNAP_DATA|$SNAP_COMMON)/?" "$CHMOD_LOG")" "0" "M7: $h -> no chmod is attempted on the two dirs themselves"
done
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/bin/chmod"; /usr/bin/chmod +x "$T/bin/chmod"
reset_state "${VALID[@]}"; loosen; run_hook post-refresh; assert_status "$?" 0 "M5: chmod fails -> post-refresh rc 0"
assert_contains "$(cat "$LOGGER_LOG")" "$SNAP_DATA: 2 item(s) could not be made owner-only" "M5: failure logged with its count"
assert_eq "$(grep -c 'item(s) made owner-only' "$LOGGER_LOG")" "0" "M5: nothing is reported as made owner-only"
reset_state "${VALID[@]}"; loosen; run_hook install; assert_status "$?" 0 "M5: chmod fails -> install rc 0 (set -e hook)"
reset_state "${VALID[@]}"; loosen; run_hook configure; assert_status "$?" 0 "M5: chmod fails -> configure rc 0"
# W-2 D8 (F6): one entry cannot be changed (not owned by root); the rest is tightened and the log says both
printf '#!/usr/bin/env bash\nrc=0; a=()\nfor x in "$@"; do case "$x" in */loose.json) rc=1 ;; *) a+=("$x") ;; esac; done\n/usr/bin/chmod "${a[@]}" || rc=1\nexit "$rc"\n' > "$T/bin/chmod"; /usr/bin/chmod +x "$T/bin/chmod"
for h in install post-refresh configure; do
    reset_state "${VALID[@]}"; loosen; run_hook "$h"; assert_status "$?" 0 "M8: $h rc 0 when one entry cannot be changed"
    assert_eq "$(stat -c %a "$SNAP_DATA/sub" "$SNAP_DATA/loose.json" | paste -sd' ')" "700 644" "M8: $h -> the rest is tightened, the one entry is not"
    assert_contains "$(cat "$LOGGER_LOG")" "$SNAP_DATA: 1 item(s) made owner-only" "M8: $h logs what it changed"
    assert_contains "$(cat "$LOGGER_LOG")" "$SNAP_DATA: 1 item(s) could not be made owner-only" "M8: $h logs what it could not change"
    assert_not_contains "$(cat "$LOGGER_LOG")" "may read settings.json" "M8: $h -> no claim that others may read settings.json"
done
rm -f "$T/bin/chmod"
( source "$ROOT/src/helper/functions"; SNAP_DATA="$T/missing" SNAP_COMMON="" secure_data_dirs ); assert_status "$?" 0 "M6: missing/unset dir -> rc 0"
export SNAP_DATA="$D2_DATA" SNAP_COMMON="$D2_COMMON"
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
# D8 end to end (branch review): post-refresh then configure, as one refresh runs them.
# D8E2/D8E3 need the snapctl fixture to leave an emptied group as {} (like snapd) and unknown_config_keys
# to ignore an empty map: both come with the W-14 fix (#276); red until that is on this branch.
rm -f "$BE"; reset_state "${VALID[@]}" 'backup.target=sftp://u:p%40x@127.0.0.1/x'; SNAP="$FS" run_hook post-refresh; assert_status "$?" 0 "D8E1: post-refresh rc 0"
assert_eq "$(cat "$SNAPCTL_STATE/backup.target")" "sftp://u@127.0.0.1/x" "D8E1: target without the password"
assert_eq "$(cat "$BE")" "BACKEND_PASSWORD=p@x" "D8E1: decoded password stored"
SNAP="$FS" run_hook configure; assert_status "$?" 0 "D8E1: the configure that follows exits 0"
rm -f "$BE"; reset_state "${VALID[@]}" 'backup.target=sftp://u:x%0Ay@127.0.0.1/x'; SNAP="$FS" run_hook post-refresh; assert_status "$?" 0 "D8E2: post-refresh rc 0"
_rc=0; [ ! -e "$SNAPCTL_STATE/backup.target" ] || _rc=1; assert_status "$_rc" 0 "D8E2: unmovable target sanitized away"
assert_eq "$(snapctl get -d backup)" '{"backup":{}}' "D8E2: snapd keeps the emptied group"
SNAP="$FS" run_hook configure; assert_status "$?" 0 "D8E2: the configure that follows exits 0"
reset_state "${VALID[@]}" 'backup.target=sftp://u@127.0.0.1/x'; snapctl unset backup.target
assert_eq "$(snapctl get -d backup)" '{"backup":{}}' "D8E3: unset leaves the emptied group"
SNAP="$FS" run_hook configure; assert_status "$?" 0 "D8E3: configure after snap unset backup.target exits 0"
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

# L14: the functions themselves return 0 (post-refresh's own exit code is its last rm, so L1-L13 would not see a return 1)
w15_fn() { ( export DAEMONIZED=1; source "$ROOT/src/helper/functions"; SNAP_DATA="$R" "$1" ); }
if [ "$(id -u)" -eq 0 ]; then echo "SKIP: L14 audit needs a non-root run (chmod 555 does not stop root)"; else
w15_reset; audit "$T/959" zwavejs_logrotate.json; chmod 555 "$LG"
w15_fn drop_stale_log_audits; assert_status "$?" 0 "L14: drop_stale_log_audits -> rc 0 when the audit file cannot be removed"; chmod 755 "$LG"
fi
if [ "$(id -u)" -eq 0 ]; then echo "SKIP: L14 prune needs a non-root run (chmod 555 does not stop root)"; else
w15_reset; agedd "zwavejs_$D10.log.gz" 10; chmod 555 "$LG"
w15_fn prune_driver_logs; assert_status "$?" 0 "L14: prune_driver_logs -> rc 0 on a failed delete"; chmod 755 "$LG"
fi
w15_reset; rm -f "$R/settings.json"; agedd "zwavejs_$D10.log.gz" 10
w15_fn prune_driver_logs; assert_status "$?" 0 "L14: prune_driver_logs -> rc 0 with no settings.json"
w15_reset 'not json{'; agedd "zwavejs_$D10.log.gz" 10
w15_fn prune_driver_logs; assert_status "$?" 0 "L14: prune_driver_logs -> rc 0 with unparseable settings.json"
w15_reset; rm -rf "$R/logs"
w15_fn drop_stale_log_audits; assert_status "$?" 0 "L14: drop_stale_log_audits -> rc 0 with no logs folder"
w15_fn prune_driver_logs; assert_status "$?" 0 "L14: prune_driver_logs -> rc 0 with no logs folder"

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
finish
