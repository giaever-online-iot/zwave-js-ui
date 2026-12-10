#!/usr/bin/env bash
# Unit tests for pr-comment.sh. Pure: no network. Asserts the three renderings.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PC="$HERE/pr-comment.sh"
export SNAP_NAME=zwave-js-ui
fail=0
has()  { if printf '%s' "$2" | grep -qF -- "$3"; then printf 'ok   - %s\n' "$1"; else printf 'FAIL - %s\n       missing: [%s]\n       in:      [%s]\n' "$1" "$3" "$2"; fail=1; fi; }
hasnt(){ if printf '%s' "$2" | grep -qF -- "$3"; then printf 'FAIL - %s\n       unexpected: [%s]\n' "$1" "$3"; fail=1; else printf 'ok   - %s\n' "$1"; fi; }

CH="v11.21/edge/210"

all="$("$PC" "$CH" "amd64,arm64,armhf" "amd64,arm64,armhf")"
has   "all: success header"      "$all" "✅ Published to \`$CH\`"
has   "all: lists every arch"    "$all" "Architectures: amd64, arm64, armhf"
has   "all: install command"     "$all" "sudo snap install zwave-js-ui --channel=$CH"
has   "all: auto-selects note"   "$all" "auto-selects your arch"
hasnt "all: no failed line"      "$all" "❌ Failed:"

part="$("$PC" "$CH" "amd64,arm64,armhf" "amd64,arm64")"
has   "partial: warn header"     "$part" "⚠️ Partial publish to \`$CH\` — 2 of 3"
has   "partial: available list"  "$part" "Available for: amd64, arm64"
has   "partial: works-on note"   "$part" "works on: amd64, arm64"
has   "partial: failed arch"     "$part" "❌ Failed: armhf"
hasnt "partial: armhf not avail" "$part" "Available for: amd64, arm64, armhf"

none="$("$PC" "$CH" "amd64,arm64,armhf" "")"
has   "none: nothing published"  "$none" "❌ No architectures were published"
hasnt "none: no install command" "$none" "sudo snap install"

dflt="$(env -u SNAP_NAME "$PC" "$CH" "amd64" "amd64")"
has "default snap name when SNAP_NAME unset" "$dflt" "sudo snap install zwave-js-ui --channel=$CH"

single="$("$PC" "$CH" "amd64" "amd64")"
has   "single: success header"   "$single" "✅ Published to \`$CH\`"
has   "single: architectures"    "$single" "Architectures: amd64"
hasnt "single: no failed line"   "$single" "❌ Failed:"

G="$HERE/fixtures/pr-comment"; CH2=v11.21/edge/pr-210
W='https://launchpad.net/~giaever-online/giaever-online-craft-remote-build/+snap/snapcraft-zwave-js-ui-8a4e5d0572bee0bdc458a81c1211063f/+build/3381508'
same() { if cmp -s "$2" <(cat); then printf 'ok   - %s\n' "$1"; else printf 'FAIL - %s\n' "$1"; fail=1; fi; }
"$PC" "$CH2" amd64,arm64,armhf amd64,arm64,armhf    | same "golden: all, 3 args"        "$G/all.md"
"$PC" "$CH2" amd64,arm64,armhf amd64,arm64,armhf "" | same "golden: all, empty 4th arg" "$G/all.md"
"$PC" "$CH2" amd64,arm64,armhf amd64,arm64          | same "golden: partial, 3 args"        "$G/partial.md"
"$PC" "$CH2" amd64,arm64,armhf amd64,arm64 ""       | same "golden: partial, empty 4th arg" "$G/partial.md"
"$PC" "$CH2" amd64,arm64,armhf ""                   | same "golden: none, 3 args"        "$G/none.md"
"$PC" "$CH2" amd64,arm64,armhf "" ""                | same "golden: none, empty 4th arg" "$G/none.md"
"$PC" "$CH2" amd64 amd64                            | same "golden: single, 3 args"        "$G/single.md"
"$PC" "$CH2" amd64 amd64 ""                         | same "golden: single, empty 4th arg" "$G/single.md"
q="$("$PC" "$CH2" amd64,arm64,armhf "" "amd64=$W,arm64=$W,armhf=$W")"
has   "queued all: waiting header"      "$q" "⏳ Waiting on Launchpad — nothing is published to \`$CH2\` yet."
has   "queued all: amd64 line"          "$q" "  ⏳ amd64: queued on Launchpad — not a build failure; re-runs by itself when the build finishes: $W"
hasnt "queued all: no 'none published'" "$q" "❌ No architectures were published"
hasnt "queued all: no failed line"      "$q" "❌ Failed:"
hasnt "queued all: no install command"  "$q" "sudo snap install"
m="$("$PC" "$CH2" amd64,arm64,armhf amd64 "arm64=$W")"
has   "mixed: partial header 1 of 3"    "$m" "⚠️ Partial publish to \`$CH2\` — 1 of 3"
has   "mixed: arm64 queued"             "$m" "⏳ arm64: queued on Launchpad"
has   "mixed: armhf failed"             "$m" "❌ Failed: armhf —"
hasnt "mixed: arm64 not failed"         "$m" "❌ Failed: arm64"
r="$("$PC" "$CH2" amd64,arm64,armhf amd64 "arm64=$W,armhf=$W")"
hasnt "rest queued: no failed line"     "$r" "❌ Failed:"
wf="$("$PC" "$CH2" amd64,arm64,armhf "" "arm64=$W")"
has   "waiting+failed: waiting header"  "$wf" "⏳ Waiting on Launchpad — nothing is published to \`$CH2\` yet."
has   "waiting+failed: failed line"     "$wf" '  ❌ Failed: amd64, armhf — use "Re-run failed jobs" to retry just that arch.'
hasnt "waiting+failed: no published-archs note" "$wf" "(no rebuild of the published archs)"
hasnt "waiting+failed: arm64 not failed" "$wf" "❌ Failed: amd64, arm64"
has   "mixed: published-archs note kept" "$m" "❌ Failed: armhf — use \"Re-run failed jobs\" to retry just that arch (no rebuild of the published archs)."

[ "$fail" -eq 0 ] && echo "All pr-comment tests passed." || echo "Some pr-comment tests FAILED."
exit "$fail"
