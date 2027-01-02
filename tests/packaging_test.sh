#!/usr/bin/env bash
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
source "$HERE/lib/assert.sh"
Y="$ROOT/snap/snapcraft.yaml"
assert_not_contains "$(yq '.apps.zwave-js-ui.plugs[]' "$Y")" "log-observe" "D8: daemon app has no log-observe"
assert_contains "$(yq '.apps.ui.plugs[]' "$Y")" "log-observe" "ui keeps log-observe"; assert_contains "$(yq '.apps.logs.plugs[]' "$Y")" "log-observe" "logs keeps log-observe"
assert_not_contains "$(yq '.parts.local.stage-packages[]' "$Y")" "uuid" "uuid stage package removed (sole consumer gone)"
assert_eq "$(grep -rl '\buuid\b' "$ROOT/src" | wc -l)" "0" "nothing in src/ calls uuid"
assert_contains "$(yq '.description' "$Y")" "sudo zwave-js-ui.enable" "C1: store text has getting started"
assert_contains "$(yq '.description' "$Y")" "required" "C3: store text says plugs are required"
assert_not_contains "$(yq '.description' "$Y")" "None of these connections are necessary" "C3: contradiction gone"
assert_contains "$(yq '.description' "$Y")" '`http://<host>:8091`' "store text: URL in a code span so markdown keeps <host>"
assert_eq "$(yq '.permissions.contents' "$ROOT/.github/workflows/lint-test.yml")" "read" "D7: lint-test token is read-only"
R="$ROOT/README.md"; C="$ROOT/CLAUDE.md"
assert_not_contains "$(cat "$R")" "edge/dev" "B2: no latest/edge/dev"
assert_contains "$(cat "$R")" "sudo zwave-js-ui.enable" "C1: README getting started"; assert_contains "$(cat "$R")" "http://<host>:8091" "C1: README URL"
assert_not_contains "$(cat "$R")" "not strictly required" "C3: README no longer calls plugs optional"; assert_contains "$(cat "$R")" "refuses to start" "C3: README says required"
assert_not_contains "$(cat "$C")" "22.20.0" "B2: no stale Node literal"
assert_not_contains "$(cat "$C")" '`pre-refresh` — runs `test_device_priority_dir`' "B2: hooks attributed correctly"
_rc=0; [ ! -e "$ROOT/src/hooks/pre-refresh" ] || _rc=1; assert_status "$_rc" 0 "W-2 D1: no pre-refresh hook"
assert_not_contains "$(cat "$C")" '`pre-refresh` —' "W-2 D1: CLAUDE.md lists no pre-refresh hook"
assert_contains "$(cat "$C")" "daemon_config_digest" "CLAUDE.md documents the digest gate"
assert_eq "$(yq '.apps.backup-timer.timer' "$Y")" "03:00" "D8: backup timer at 03:00"
assert_eq "$(grep -c "runs daily at $(yq '.apps.backup-timer.timer' "$Y") " "$ROOT/src/bin/backup")" "1" "W-2 D11: backup status names the time the timer in snapcraft.yaml has"
for _c in enable disable restart exec ui logs backup help; do assert_contains "$(cat "$R")" "zwave-js-ui.$_c" "C23: README lists zwave-js-ui.$_c"; done
assert_contains "$(cat "$R")" "gpg-public-keys" "D15: README documents gpg-public-keys"
assert_contains "$(cat "$R")" 'snap unset zwave-js-ui <key>' "C23: README explains unset"
assert_eq "$(yq '.title' "$Y")" "Z-Wave JS UI" "store title"
for _t in integation "full-fledge " "MQTT apis" "«" "Z-wave"; do assert_not_contains "$(yq '.description' "$Y")" "$_t" "store text typo gone: $_t"; done
assert_contains "$(cat "$C")" "03:00" "CLAUDE.md: timer time"
assert_contains "$(cat "$C")" "restored/" "CLAUDE.md: restore destination"
assert_contains "$(cat "$C")" "unknown_config_keys" "CLAUDE.md: unknown keys"
# W-2 K15: no commented-out code, no unused build variable in snapcraft.yaml
assert_eq "$(grep -cE 'DEBUG_BUILD|\.yarn|#cat |Add extra debugging|exclusions below' "$Y")" "0" "K15: dead lines gone from snapcraft.yaml"
assert_eq "$(yq '.parts.zwave-js-ui.build-environment // "none"' "$Y")" "none" "K15: the zwave-js-ui part sets no build variable"
assert_eq "$(yq '.parts.zwave-js-ui.override-build' "$Y" | grep -c '^ *#')" "0" "K15: its build script holds no comment lines"
assert_eq "$(yq '.parts.zwave-js-ui.override-build' "$Y" | grep -c 'craftctl default')" "1" "K15: and still runs the npm plugin"
assert_eq "$(yq '.layout | keys | join(" ")' "$Y")" "/usr/local/share/.cache/npm /usr/share/iproute2" "K15: the two layouts are unchanged"
# W-2 docs: CLAUDE.md names the shared helpers and no removed one
for _p in export_or_unset https_on backup_target_pw_kind redact_url nav_edit_value; do assert_contains "$(cat "$C")" "$_p" "W-2: CLAUDE.md names $_p"; done
for _p in ZWAVE_JS_CONF BACKUP_TARGET_PW_RE "seeds again"; do assert_not_contains "$(cat "$C")" "$_p" "W-2: CLAUDE.md no longer names $_p"; done
RJ="$ROOT/renovate.json"
assert_contains "$(yq -p json '.extends[]' "$RJ")" "helpers:pinGitHubActionDigests" "D12: pin preset"
ga="$(yq -p json -o json -I0 '.packageRules[] | select(.matchManagers[0] == "github-actions")' "$RJ")"
assert_contains "$ga" '"groupName":"GitHub Actions"' "D12: grouped actions rule"; assert_contains "$ga" '"schedule":["before 6am on monday"]' "D12: weekly"
assert_not_contains "$ga" "automerge" "D12: actions stay manual"
# D13: gum pinned to a commit; every Renovate regex manager still matches snapcraft.yaml
assert_eq "$(yq '.parts.gum.source-tag // "none"' "$Y")" "none" "D13: no source-tag"
_rc=0; [[ "$(yq '.parts.gum.source-commit' "$Y")" =~ ^[0-9a-f]{40}$ ]] || _rc=1; assert_status "$_rc" 0 "D13: 40-hex source-commit"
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
# D15: 3-day cooldown on the rules that reach users; automerge unchanged (Joachim, 2026-12-10)
for p in node zwave-js/zwave-js-ui; do
    r="$(P="$p" yq -p json -o json -I0 '.packageRules[] | select(.matchPackageNames[0] == strenv(P))' "$RJ")"
    assert_contains "$r" '"minimumReleaseAge":"3 days"' "D15: $p waits 3 days"
    assert_contains "$r" '"automerge":true' "D15: $p still automerges"
done
assert_contains "$(yq -p json '.packageRules[] | select(.matchPackageNames[0] == "zwave-js/zwave-js-ui") | .matchUpdateTypes | join(",")' "$RJ")" "major,minor,patch" "D15: majors still included"
# D16: docs
for _p in "owner-only" "sudo chmod 700 /var/snap/zwave-js-ui/[0-9]*/" "set-credential BACKEND_PASSWORD" "unset-credential" "never in the URL"; do
    assert_contains "$(cat "$R")" "$_p" "D16: README has: $_p"; done
for _p in secure_data_dirs "umask 077" backup.env migrate_backup_password "before \`sanitize_config\`" source-commit pinGitHubActionDigests "sudo sh -c 'tail -F /var/snap/zwave-js-ui/current/logs/zwavejs/*_current.log'" "no \`\${{ }}\` inside \`run:\`" "minimumReleaseAge"; do
    assert_contains "$(cat "$C")" "$_p" "D16: CLAUDE.md has: $_p"; done
assert_contains "$(cat "$R")" "sudo sh -c 'tail -F /var/snap/zwave-js-ui/current/logs/zwavejs/*_current.log'" "D16: README has the host-shell tail"
assert_not_contains "$(cat "$C")" $'\ntail -f $SNAP_DATA' "D16: unprivileged tail fallback gone"
finish
