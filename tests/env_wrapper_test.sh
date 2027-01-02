#!/usr/bin/env bash
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
source "$HERE/lib/assert.sh"
export SNAP="$HERE/fixtures"
SNAP_DATA="$(mktemp -d)"; export SNAP_DATA
SNAP_COMMON="$(mktemp -d)"; export SNAP_COMMON
LD="$(mktemp -d "$ROOT/tests/.tmp.XXXXXX")"     # W-15 layout under the checkout, not /tmp
trap 'rm -rf "$SNAP_DATA" "$SNAP_COMMON" "$LD"' EXIT
export PATH="$HERE/fixtures/bin:$PATH"     # snapctl exec-stub on PATH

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


# config digest: recorded at every daemon start, 0600, no config values, daemon keys only
DF="$SNAP_COMMON/.daemon-config.sha256"
# E0: `exec` (DAEMONIZED unset) must not record config the running daemon does not have
(unset DAEMONIZED; SNAPCTL_server_host=10.0.0.7 run_wrapper >/dev/null)
_rc=0; [ ! -e "$DF" ] || _rc=1; assert_status "$_rc" 0 "E0: no digest written outside the daemon (exec app)"
export DAEMONIZED=1   # only the daemon app sets it (snapcraft.yaml environment:)
SNAPCTL_server_host=10.0.0.7 run_wrapper >/dev/null
_rc=0; [ -f "$DF" ] || _rc=1; assert_status "$_rc" 0 "E1: digest file written at start"
assert_eq "$(stat -c %a "$DF")" "600" "E2: digest file is 0600"
chmod 644 "$DF"; SNAPCTL_server_host=10.0.0.7 run_wrapper >/dev/null
assert_eq "$(stat -c %a "$DF")" "600" "E2: loose pre-existing digest file is re-tightened to 0600"
_rc=0; [[ "$(cat "$DF")" =~ ^[0-9a-f]{64}$ ]] || _rc=1; assert_status "$_rc" 0 "E2: digest is sha256 hex"
assert_not_contains "$(cat "$DF")" "10.0.0.7" "E2: no config value in the file"
d7="$(cat "$DF")"; SNAPCTL_server_host=10.0.0.8 run_wrapper >/dev/null
_rc=0; [ "$(cat "$DF")" != "$d7" ] || _rc=1; assert_status "$_rc" 0 "E3: daemon key change -> new digest"
SNAPCTL_server_host=10.0.0.7 SNAPCTL_backup_target=file:///x run_wrapper >/dev/null
assert_eq "$(cat "$DF")" "$d7" "E3: backup-only key does not change the digest"
assert_eq "$(SNAP_COMMON=/nonexistent/no-such-dir whas HOST)" "1" "E4: unwritable SNAP_COMMON still execs the app"
# E5: a digest computation that yields nothing must not clobber the recorded digest
mkdir -p "$SNAP_DATA/nosha"; printf '#!/bin/sh\ncat >/dev/null; exit 1\n' > "$SNAP_DATA/nosha/sha256sum"; chmod +x "$SNAP_DATA/nosha/sha256sum"
SNAPCTL_server_host=10.0.0.7 run_wrapper >/dev/null; before="$(cat "$DF")"
out="$(PATH="$SNAP_DATA/nosha:$PATH" SNAPCTL_server_host=10.0.0.9 run_wrapper)"
assert_eq "$(cat "$DF")" "$before" "E5: failed digest computation leaves the existing digest file untouched"
assert_eq "$(grep -cxF "Could not record the config digest in $DF" <<<"$out")" "1" "E5: failure is reported"   # grep, not assert_contains: never echo the whole env on failure
assert_eq "$(grep -cx 'HOST=10.0.0.9' <<<"$out")" "1" "E5: still execs the app"
_rc=0; [ ! -e "$DF.tmp" ] || _rc=1; assert_status "$_rc" 0 "E5: no temp file left behind"
unset DAEMONIZED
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
assert_eq "$(export USE_SECURE_COOKIE=true; SNAPCTL_server_ssl=true SNAPCTL_session_cookie_secure=false whas USE_SECURE_COOKIE)" "0" "X5: inherited USE_SECURE_COOKIE=true is dropped while HTTPS is on and cookie-secure is false"
assert_eq "$(export FORCE_DISABLE_SSL=true; SNAPCTL_server_ssl=true whas FORCE_DISABLE_SSL)" "0" "X5: inherited FORCE_DISABLE_SSL=true is dropped while HTTPS is on"
# W-2 D3: a key with no value removes its variable, also one the caller's environment brought along
for v in ZWAVE_PORT KEY_S2_Unauthenticated KEY_S2_Authenticated KEY_S2_AccessControl KEY_LR_S2_Authenticated KEY_LR_S2_AccessControl KEY_S0_Legacy TZ MQTT_NAME SESSION_SECRET; do
    assert_eq "$(export "$v=inherited"; whas "$v")" "0" "X1: inherited $v does not reach the app while its snap key is unset"
done
assert_eq "$(export TZ=inherited; SNAPCTL_timezone=Europe/Oslo wvar TZ)" "Europe/Oslo" "X2: a set snap key wins over an inherited value"
# W-2 D2: SERVER_SSL was exported next to HTTPS; the app reads only HTTPS
assert_eq "$(SNAPCTL_server_ssl=true whas SERVER_SSL)" "0" "X3: SERVER_SSL is not exported"
assert_eq "$(export SERVER_SSL=inherited; whas SERVER_SSL)" "0" "X3: an inherited SERVER_SSL does not reach the app"
# W-2 K2: a command named npm is exec'd like any other (the old branch cd'ed to a folder that does not exist)
mkdir -p "$LD/bin"; printf '#!/bin/sh\necho "npm-ran $*"\n' > "$LD/bin/npm"; chmod +x "$LD/bin/npm"
assert_eq "$(bash "$ROOT/src/helper/env-wrapper" "$LD/bin/npm" run x 2>/dev/null)" "npm-ran run x" "X4: a command named npm is exec'd as it is"
# D3: the daemon and exec write owner-only files
out="$( umask 022; bash "$ROOT/src/helper/env-wrapper" bash -c umask 2>/dev/null )"
assert_eq "$out" "0077" "U1: exec'd command runs under umask 077"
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
finish
