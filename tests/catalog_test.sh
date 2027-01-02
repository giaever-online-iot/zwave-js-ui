#!/usr/bin/env bash
# Unit tests for src/helper/catalog: the six-column catalog, field helpers,
# validate_config and the daemon config digest.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
source "$HERE/lib/assert.sh"

export SNAP="$HERE/fixtures"
SNAP_COMMON="$(mktemp -d)"; export SNAP_COMMON
snapctl() { case "$1 ${2:-}" in "get -d") [ $# -gt 2 ] || return 1; printf '%s' "${SNAPCTL_D:-{}}" ;; get*) local k="${2//[.-]/_}"; eval "printf '%s' \"\${SNAPCTL_${k}:-}\"" ;; *) : ;; esac; }

# shellcheck source=/dev/null
source "$ROOT/src/helper/functions"   # validate_config shows a refused target through redact_url
# shellcheck source=/dev/null
source "$ROOT/src/helper/catalog"

settings_catalog | awk -F'\t' 'NF != 6 { exit 1 }';                       assert_status "$?" 0 "every row has 6 fields"
settings_catalog | awk -F'\t' '{ for (i=1;i<=NF;i++) if ($i=="") exit 1 }'; assert_status "$?" 0 "no empty field in any row"
settings_catalog | awk -F'\t' '$6!="daemon" && $6!="backup" { exit 1 }';   assert_status "$?" 0 "applies is daemon|backup"
assert_eq "$(catalog_field server.port 2)" "int"      "catalog_field: type"
assert_eq "$(catalog_field server.port 6)" "daemon"   "catalog_field: server.port applies daemon"
assert_eq "$(catalog_field backup.target 6)" "backup" "catalog_field: backup.target applies backup"
assert_eq "$(catalog_field backup.dir 6)" "daemon"    "catalog_field: backup.dir applies daemon (BACKUPS_DIR)"
assert_eq "$(catalog_field zwave.serial-port 5)" "advanced" "catalog_field: scope survives (A6)"
_rc=0; [ -n "$(catalog_field zwave.serial-port 4)" ] || _rc=1; assert_status "$_rc" 0 "zwave.serial-port has a description (A6)"
assert_eq "$(catalog_field nope 2)" "" "catalog_field: unknown key -> empty"
assert_eq "$(catalog_keys_for backup)" "$(printf 'backup.target\nbackup.encrypt\nbackup.encrypt-key\nbackup.full-if-older-than\nbackup.retention\nbackup.gdrive-credentials')" "keys_for backup"
assert_eq "$(catalog_keys_for backup | grep -c .)" "6" "keys_for backup: 6 keys"
# K1: every key the code reads names a catalog row (D1 rejects/sanitizes anything else)
_used="$( { grep -oE 'cfg [a-z][a-z-]*' "$ROOT/src/bin/backup" | awk '{print "backup."$2}'
            grep -ohE 'snapctl get [a-z][a-z.-]*' "$ROOT/src/helper/env-wrapper" "$ROOT/src/helper/functions" "$ROOT/src/bin/help" "$ROOT/src/bin/ui" | awk '{print $3}'
            grep -oE '^export_or_unset [a-z][a-z.0-9-]*' "$ROOT/src/helper/env-wrapper" | awk '{print $2}'; } | sort -u)"
_rc=0; [ "$(grep -c . <<<"$_used")" -ge 10 ] || _rc=1; assert_status "$_rc" 0 "K1: grep found the code's keys"
assert_eq "$(grep -c '^export_or_unset ' "$ROOT/src/helper/env-wrapper")" "10" "K1: the wrapper's ten export-when-set keys are checked too"
for _k in $_used; do
	_rc=0; catalog_keys | grep -qxF -- "$_k" || _rc=1; assert_status "$_rc" 0 "K1: $_k (read by the code) is in the catalog"
done
assert_eq "$(catalog_keys_for daemon | grep -c .)" "16" "keys_for daemon: 8 common + backup.dir + 7 zwave"
v() { validate_config "$1" "$2" 2>"$SNAP_COMMON/err"; echo "$?"; }   # prints rc; message in err
assert_eq "$(v server.port 8091)" 0 "port ok";   assert_eq "$(v server.port 65535)" 0 "port max ok"
assert_eq "$(v server.port abc)" 1 "port abc";   assert_contains "$(cat "$SNAP_COMMON/err")" "!! server.port must be a whole number, got abc" "port abc message"
assert_eq "$(v server.port 0)" 1 "port 0";       assert_contains "$(cat "$SNAP_COMMON/err")" "a port number 1-65535" "port range message"
assert_eq "$(v server.port 70000)" 1 "port 70000"
assert_eq "$(v server.port 99999999999999999999)" 1 "port too long for [ -ge ]"
assert_eq "$(cat "$SNAP_COMMON/err")" "!! server.port must be a port number 1-65535, got 99999999999999999999" "long port: stderr is exactly the !! line (no bash [: error)"
assert_eq "$(v server.port 000080)" 1 "port with 6 digits rejected (length guard)"
assert_eq "$(v server.ssl yes)" 1 "bool yes";    assert_contains "$(cat "$SNAP_COMMON/err")" "!! server.ssl must be true or false, got yes" "bool message"
assert_eq "$(v server.ssl false)" 0 "bool ok";   assert_eq "$(v backup.encrypt false)" 0 "backup.encrypt bool ok"
assert_eq "$(v backup.retention 3)" 0 "retention ok"; assert_eq "$(v backup.retention x)" 1 "retention x"
assert_eq "$(v backup.dir relative/x)" 1 "dir rel"; assert_contains "$(cat "$SNAP_COMMON/err")" "!! backup.dir must be an absolute path, got relative/x" "dir message"
assert_eq "$(v backup.dir /srv/x)" 0 "dir abs ok"; assert_eq "$(v server.port '')" 0 "empty = default";  assert_eq "$(v timezone 'Any/Thing')" 0 "string ok"; assert_eq "$(v not.a.key 1)" 0 "unknown key passes"
assert_eq "$(validate_config server.port abc 2>&1 >/dev/null | wc -l)" 1 "message on stderr"
assert_eq "$(validate_config server.port abc 2>/dev/null)" "" "nothing on stdout"
d1="$(SNAPCTL_server_host=10.0.0.7 daemon_config_digest)"
_rc=0; [[ "$d1" =~ ^[0-9a-f]{64}$ ]] || _rc=1; assert_status "$_rc" 0 "digest is sha256 hex"
assert_eq "$(SNAPCTL_server_host=10.0.0.7 daemon_config_digest)" "$d1" "digest deterministic"
_rc=0; [ "$(SNAPCTL_server_host=10.0.0.8 daemon_config_digest)" != "$d1" ] || _rc=1; assert_status "$_rc" 0 "digest changes with a daemon key"
assert_eq "$(SNAPCTL_server_host=10.0.0.7 SNAPCTL_backup_target=file:///x daemon_config_digest)" "$d1" "digest ignores backup-only keys"
assert_eq "$(daemon_digest_file)" "$SNAP_COMMON/.daemon-config.sha256" "digest file path"
assert_eq "$(catalog_field session.secret 3)" "(unset)" "session.secret default is unset (D4)"
assert_eq "$(v backup.target sftp://user@nas/zui)" 0 "D7: sftp URL ok"; assert_eq "$(v backup.target file:///mnt/usb/zui)" 0 "D7: file URL ok"
assert_eq "$(v backup.target S3://bucket/x)" 0 "D7: upper-case scheme ok (duplicity accepts)"
assert_eq "$(v backup.target sftp:/nas/zui)" 1 "D7: missing slash rejected"; assert_contains "$(cat "$SNAP_COMMON/err")" "!! backup.target must be a duplicity URL like sftp://user@nas/zui, s3://bucket/path or file:///mnt/usb/zui, got sftp:/nas/zui" "D7: message"
assert_eq "$(v backup.target /mnt/usb/zui)" 1 "D7: bare path rejected"; assert_eq "$(v backup.full-if-older-than 1D12h)" 0 "D7: full-if-older-than unchecked"
_rc=0; [ "$(catalog_field session.secret 4 | wc -c)" -le 64 ] || _rc=1; assert_status "$_rc" 0 "polish: session.secret description ≤ 63 chars"
SNAPCTL_D='{"server":{"host":"x","prot":"1"},"mqtt":{"host":"y","name":"a.b=c d"},"timezone":"Europe/Oslo"}'
assert_eq "$(unknown_config_keys | sort | tr '\n' ' ')" "mqtt.host server.prot " "U1: unknown leaf paths only"
_rc=0; snapctl get -d >/dev/null 2>&1 || _rc=1; assert_status "$_rc" 1 "U8: stub refuses get -d without keys, like snapd"
assert_eq "$(SNAPCTL_D='{}' unknown_config_keys)" "" "U4: empty config -> nothing"; assert_eq "$(SNAPCTL_D='not json' unknown_config_keys 2>/dev/null; echo "rc=$?")" "rc=0" "U4: garbage -> nothing, rc 0"
assert_eq "$(SNAPCTL_D='{"mqtt":{"name":"a.b=c d"}}' unknown_config_keys)" "" "U5: dotted VALUE is not a key"
# U9: arrays are leaves (snapd cannot unset a numeric path segment like server.l.0); an empty map holds no setting
_u9="$(SNAPCTL_D='{"server":{"l":[1,2],"e":{},"ea":[],"host":"x"}}' unknown_config_keys | sort | tr '\n' ' ')"
assert_eq "$_u9" "server.ea server.l " "U9: array leaves reported by their own key, the empty map not at all"
# W-2 D7: no sort in unknown_config_keys (the base's sort reads the cgroup CPU limit; AppArmor denies it at each refresh)
( sort() { echo called >> "$SNAP_COMMON/sort.calls"; command sort "$@"; }; SNAPCTL_D='{"server":{"prot":"1"}}' unknown_config_keys >/dev/null )
_rc=0; [ ! -e "$SNAP_COMMON/sort.calls" ] || _rc=1; assert_status "$_rc" 0 "U10: unknown_config_keys does not run sort"
( snapctl() { [ "$1 $2" = "get -d" ] && { shift 2; printf '%s\n' "$*" > "$SNAP_COMMON/getd.args"; }; printf '{}'; }; unknown_config_keys )
assert_eq "$(cat "$SNAP_COMMON/getd.args")" "server session mqtt timezone backup zwave" "U11: each namespace is asked for once"
# W-14: snapd leaves "session":{} after its last key is unset; that is no setting
assert_eq "$(SNAPCTL_D='{"session":{}}' unknown_config_keys)" "" "W14-U1: empty group reports nothing"
assert_eq "$(SNAPCTL_D='{"session":{"bogus":1}}' unknown_config_keys)" "session.bogus" "W14-U2: stray key in the group still reported"
assert_eq "$(SNAPCTL_D='{"server":{"foo":{}}}' unknown_config_keys)" "" "W14-U3: empty map under a known namespace reports nothing"
assert_eq "$(SNAPCTL_D='{"server":{"foo":{"bar":{}}}}' unknown_config_keys)" "" "W14-U4: nested empty maps report nothing"
assert_not_contains "$_u9" "server.l.0" "U9: no numeric path segment"
assert_eq "$(SNAPCTL_server_ssl=false SNAPCTL_session_cookie_secure=true validate_cross_config 2>"$SNAP_COMMON/err"; echo $?)" 1 "X1: cookie true + ssl false rejected"
assert_contains "$(cat "$SNAP_COMMON/err")" "!! session.cookie-secure=true needs server.ssl=true (secure cookies only work over HTTPS) — or unset it: sudo snap unset zwave-js-ui session.cookie-secure" "X1: message"
assert_eq "$(SNAPCTL_server_ssl=true SNAPCTL_session_cookie_secure=true validate_cross_config; echo $?)" 0 "X1: both true ok"
assert_eq "$(SNAPCTL_server_ssl=false validate_cross_config session.cookie-secure true 2>/dev/null; echo $?)" 1 "X1: pending pair overrides"
assert_eq "$(SNAPCTL_server_ssl=true SNAPCTL_session_cookie_secure=true validate_cross_config server.ssl false 2>/dev/null; echo $?)" 1 "X1: pending server.ssl overrides the stored one"
assert_eq "$(SNAPCTL_server_ssl=false SNAPCTL_session_cookie_secure=false validate_cross_config; echo $?)" 0 "X1: cookie false + ssl false ok"
assert_eq "$(SNAPCTL_server_ssl=false validate_cross_config; echo $?)" 0 "X1: cookie unset ok"
assert_eq "$(catalog_field timezone 3)" "(host time)" "D5 row"
assert_eq "$(catalog_field session.cookie-secure 3)" "(follows server.ssl)" "D6 row"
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
# T11 (W-2 D9, the controller's decision after the Task 5 review): an empty "port" and then # or ? is a password that starts with it; host:/path is a usable target
for _t in 'sftp://u:#SENT@h/x' 'sftp://u:?SENT@h/x' 'sftp://u:#a/b@h/x' 'sftp://joe@nas:#pw@h/x'; do
    assert_eq "$(k "$_t")" "cut" "T11: $_t is a password that starts with # or ?"
    out="$(validate_config backup.target "$_t" 2>&1)"; assert_status "$?" 1 "T11: $_t rejected"
    assert_not_contains "$out" "SENT" "T11: $_t not echoed"
done
for _t in 'sftp://joe@nas:/volume1/@home/zui' 'sftp://[fd00::1]:/x@y' 'sftp://u:/SENT@h/x'; do
    assert_eq "$(k "$_t")" "" "T11: $_t is host:/path, no password"
    validate_config backup.target "$_t" 2>/dev/null; assert_status "$?" 0 "T11: $_t accepted"
done
assert_not_contains "$(redact_url 'sftp://u:/SENT@h/x')" "SENT" "T11: a password starting with / is shown redacted"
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
finish
