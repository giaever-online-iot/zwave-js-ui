#!/usr/bin/env bash
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
source "$HERE/lib/assert.sh"

export SNAP="$HERE/fixtures"
SNAP_DATA="$(mktemp -d)"; export SNAP_DATA
SNAP_COMMON="$(mktemp -d)"; export SNAP_COMMON
trap 'rm -rf "$SNAP_DATA" "$SNAP_COMMON"' EXIT

# Test stub for snapctl: `snapctl get backup.foo-bar` reads $SNAPCTL_backup_foo_bar.
snapctl() { case "$1" in get) local k="${2//[.-]/_}"; eval "printf '%s' \"\${SNAPCTL_${k}:-}\"" ;; *) : ;; esac; }

# shellcheck source=/dev/null
source "$ROOT/src/bin/backup"          # backup's own helpers (+ stub functions via $SNAP); main is guarded
# shellcheck source=/dev/null
source "$ROOT/src/helper/functions"    # REAL shared helpers (e.g. backup_dir), resolved against the snapctl stub above

# Re-stub require_root: the real helper exits when not root, but main is invocable
# under test because the integration tests run as an unprivileged user and only test
# the rendering path, not the root check.
require_root() { :; }

# --- tests appended by later tasks ---

assert_eq "$(backup_dir)" "$SNAP_DATA/backups" "default backup dir"
assert_eq "$(SNAPCTL_backup_dir=/srv/zui-backups backup_dir)" "/srv/zui-backups" "configured backup dir"

assert_eq "$(parse_sub '')"        "backup"  "no arg -> backup"
assert_eq "$(parse_sub 'backup')"  "backup"  "backup"
assert_eq "$(parse_sub 'restore')" "restore" "restore"
assert_eq "$(parse_sub 'list')"    "list"    "list"
assert_eq "$(parse_sub 'status')"  "status"  "status"
assert_eq "$(parse_sub 'import-key')" "import-key" "import-key"
parse_sub bogus >/dev/null 2>&1; assert_status "$?" "2" "unknown -> 2"

assert_eq "$(SNAPCTL_backup_encrypt_key=ABC123 encryption_args)" "--encrypt-key ABC123" "enc key"
assert_eq "$(SNAPCTL_backup_encrypt_key='KEY;touch /tmp/pwn' encryption_args)" \
    "--encrypt-key $(printf '%q' 'KEY;touch /tmp/pwn')" "enc key %q-escaped (hostile value)"
assert_eq "$(SNAPCTL_backup_encrypt=false encryption_args)"      "--no-encryption"       "no-encryption opt-out"
encryption_args >/dev/null 2>&1; assert_status "$?" "2" "neither set -> refuse"
assert_eq "$(SNAPCTL_backup_target=file:///b cfg target)" "file:///b" "cfg reads target"

src="$SNAP_DATA/backups"
b="$(SNAPCTL_backup_encrypt_key=KEY SNAPCTL_backup_target=file:///tgt SNAPCTL_backup_full_if_older_than=7D build_backup_cmd "$src")"
assert_contains "$b" "$(printf '%q' "$SNAP/usr/bin/python3") -m duplicity backup " "backup: staged python -m, explicit action"
assert_contains "$b" "--encrypt-key KEY"       "backup: enc key"
assert_contains "$b" "--full-if-older-than 7D" "backup: full-if-older"
assert_contains "$b" "--archive-dir"           "backup: archive-dir"
assert_contains "$b" "file:///tgt"             "backup: target"
assert_contains "$b" "--allow-source-mismatch" "backup: allow-source-mismatch (revision path)"
r="$(SNAPCTL_backup_encrypt_key=KEY SNAPCTL_backup_target=file:///tgt build_restore_cmd "$SNAP_DATA/restore")"
assert_contains "$r" "$(printf '%q' "$SNAP/usr/bin/python3") -m duplicity restore " "restore: staged python -m, restore verb"
assert_contains "$r" "file:///tgt"             "restore: target"
assert_contains "$r" "--gpg-options=--no-autostart" "restore: no-autostart gpg-option"
l="$(SNAPCTL_backup_encrypt_key=KEY SNAPCTL_backup_target=file:///tgt build_list_cmd)"
assert_contains "$l" "$(printf '%q' "$SNAP/usr/bin/python3") -m duplicity collection-status " "list: staged python -m, collection-status verb"
# shellcheck disable=SC2034  # DUP_PY is consumed inside build_backup_cmd (sourced)
hb="$( (DUP_PY='/tmp/evil path/python3'; SNAPCTL_backup_encrypt_key=KEY SNAPCTL_backup_target=file:///tgt build_backup_cmd "$src") )"
assert_contains "$hb" "/tmp/evil\\ path/python3 -m duplicity backup " "backup: interpreter %q-escaped (hostile path)"
hf="$(SNAPCTL_backup_encrypt_key=KEY SNAPCTL_backup_target=file:///tgt SNAPCTL_backup_full_if_older_than='7D;id' build_backup_cmd "$src")"
assert_contains "$hf" "--full-if-older-than $(printf '%q' '7D;id')" "backup: full-if-older %q-escaped (hostile value)"

rm -rf "$SNAP_DATA/backups"
has_backups; assert_status "$?" "1" "absent dir -> no backups"
mkdir -p "$SNAP_DATA/backups"
has_backups; assert_status "$?" "1" "empty dir -> no backups"
: > "$SNAP_DATA/backups/x"
has_backups; assert_status "$?" "0" "non-empty -> has backups"

rt="$(SNAPCTL_backup_encrypt_key=KEY SNAPCTL_backup_target=file:///tgt build_restore_cmd "$SNAP_DATA/restore" 2026-01-02)"
assert_contains "$rt" "--time 2026-01-02" "restore: time arg quoted"

# --- key-management: parse_sub + usage ---
assert_eq "$(parse_sub 'pick-key')"   "pick-key"   "pick-key"
assert_eq "$(parse_sub 'list-keys')"  "list-keys"  "list-keys"
assert_eq "$(parse_sub 'create-key')" "create-key" "create-key"
assert_eq "$(parse_sub 'export-key')" "export-key" "export-key"
parse_sub 'pick-key'   >/dev/null; assert_status "$?" "0" "pick-key -> status 0"
parse_sub 'create-key' >/dev/null; assert_status "$?" "0" "create-key -> status 0"
parse_sub 'export-key' >/dev/null; assert_status "$?" "0" "export-key -> status 0"

SNAP_NAME="${SNAP_NAME:-zwave-js-ui}"   # usage heredoc references ${SNAP_NAME}; set under `set -u`
_u="$(usage)"
assert_contains "$_u" "pick-key"   "usage lists pick-key"
assert_contains "$_u" "list-keys"  "usage lists list-keys"
assert_contains "$_u" "create-key" "usage lists create-key"
assert_contains "$_u" "export-key" "usage lists export-key"

# --- key-management: host keyring path ---
assert_eq "$(SNAP_REAL_HOME=/home/u gpg_host_homedir)" "/home/u/.gnupg" "host homedir from SNAP_REAL_HOME"
assert_eq "$(unset SNAP_REAL_HOME; HOME=/home/fallback gpg_host_homedir)" "/home/fallback/.gnupg" "host homedir fallback to HOME"

# --- key-management: pubkey list parser ---
_colons='pub:u:255:22:KEYID:1730000000:::-:::scESC::::::ed25519:::0:
fpr:::::::::0E32DAF912C2645073A3DFFA8956E92F1A70C779:
uid:u::::1730000000::HASH::Joachim <joachim@giaever.no>::::::::::0:
sub:u:255:18:SUBID:1730000000:::::e::::::cv25519::
fpr:::::::::AAAA1111BBBB2222CCCC3333DDDD4444EEEE5555:'
_want="$(printf '0E32DAF912C2645073A3DFFA8956E92F1A70C779\tJoachim <joachim@giaever.no>')"
assert_eq "$(printf '%s\n' "$_colons" | parse_pubkey_list)" "$_want" "pubkey list: primary fpr+uid only (skips subkey fpr)"
_colons2='pub:u:255:22:KEYID1:1730000000:::-:::scESC::::::ed25519:::0:
fpr:::::::::1111111111111111111111111111111111111111:
uid:u::::1730000000::HASH1::Alice <alice@example.com>::::::::::0:
sub:u:255:18:SUBID1:1730000000:::::e::::::cv25519::
fpr:::::::::9999999999999999999999999999999999999999:
pub:u:255:22:KEYID2:1730000000:::-:::scESC::::::ed25519:::0:
fpr:::::::::2222222222222222222222222222222222222222:
uid:u::::1730000000::HASH2::Bob <bob@example.com>::::::::::0:'
_want2="$(printf '1111111111111111111111111111111111111111\tAlice <alice@example.com>\n2222222222222222222222222222222222222222\tBob <bob@example.com>')"
assert_eq "$(printf '%s\n' "$_colons2" | parse_pubkey_list)" "$_want2" "pubkey list: two keys, primary fpr+uid each (subkey fpr skipped)"

# --- key-management: first fingerprint ---
assert_eq "$(printf '%s\n' "$_colons" | first_fpr)" "0E32DAF912C2645073A3DFFA8956E92F1A70C779" "first_fpr"
assert_eq "$(printf 'tru::1:9:\n' | first_fpr)" "" "first_fpr: no fpr line -> empty"

# parse_collection_status: duplicity output -> TSV rows (awk collapses runs of spaces)
raw=' Type of backup set:                            Time:      Num volumes:
                Full         Mon Jun  9 00:00:01 2026                 2
         Incremental         Tue Jun 10 00:00:01 2026                 1'
assert_eq "$(printf '%s\n' "$raw" | parse_collection_status)" \
    "$(printf 'Full\tMon Jun 9 00:00:01 2026\t2\nIncremental\tTue Jun 10 00:00:01 2026\t1')" \
    "collection-status rows parsed"
assert_eq "$(printf 'No backup chains found\n' | parse_collection_status)" "" "no sets -> empty"

# cmd_status renders a table (plain ctx in CI); gpg absent -> private key "no"
out="$(SNAPCTL_backup_target="sftp://nas/zui" GNUPGHOME="$SNAP_COMMON/.gnupg" cmd_status)"
assert_contains "$out" "target" "status: target row"
assert_contains "$out" "sftp://nas/zui" "status: target value"
assert_contains "$out" "(unset)" "status: unset encrypt-key"
assert_contains "$out" "$SNAP_DATA/backups" "status: dir row"
_rc=0; printf '%s\n' "$out" | grep -Eq 'retention \(full chains\)[[:space:]]+3$' || _rc=1; assert_status "$_rc" 0 "status: default retention is 3 (the row, not any 3 in the output)"

# --- create-key blocked (no agent): must suggest the interactive pick-key pipe ---
_ck="$( (ensure_agent() { return 1; }; cmd_create_key 2>&1) )"; _ckrc=$?
assert_status "$_ckrc" "1" "create-key blocked -> status 1"
assert_contains "$_ck" "pick-key | sudo ${SNAP_NAME}.backup import-key" "create-key blocked: suggests pick-key | import-key (interactive picker)"

# --- gdrive credentials env (setup_gdrive_env) ---
unset GOOGLE_SERVICE_JSON_FILE
setup_gdrive_env; assert_status "$?" "0" "gdrive: unconfigured -> ok"
assert_eq "${GOOGLE_SERVICE_JSON_FILE:-}" "" "gdrive: no env exported when unconfigured"
_gj="$(mktemp)"; echo '{}' > "$_gj"
(SNAPCTL_backup_gdrive_credentials="$_gj" setup_gdrive_env && [ "${GOOGLE_SERVICE_JSON_FILE:-}" = "$_gj" ])
assert_status "$?" "0" "gdrive: readable credentials file -> env exported"
SNAPCTL_backup_gdrive_credentials=/nonexistent/sa.json setup_gdrive_env 2>/dev/null
assert_status "$?" "1" "gdrive: unreadable credentials -> refuse"
rm -f "$_gj"

# --- multi-uid keys: parse appends the EXTRA-uid count; menu renders it ---
_colons3='pub:u:255:22:KEYID:1730000000:::-:::scESC::::::ed25519:::0:
fpr:::::::::3333333333333333333333333333333333333333:
uid:u::::1730000000::H1::Joachim (Private) <j@priv.no>::::::::::0:
uid:u::::1730000000::H2::Joachim (Vertskap) <j@vert.no>::::::::::0:
uid:u::::1730000000::H3::Joachim (Online) <j@onl.no>::::::::::0:
sub:u:255:18:SUBID:1730000000:::::e::::::cv25519::'
_want3="$(printf '3333333333333333333333333333333333333333\tJoachim (Private) <j@priv.no>\t2')"
assert_eq "$(printf '%s\n' "$_colons3" | parse_pubkey_list)" "$_want3" "multi-uid: primary uid + extra-uid count"
assert_eq "$(printf '%s\n' "$_want3" | number_pubkey_list)" " 1) Joachim (Private) <j@priv.no>  [3333333333333333333333333333333333333333]  (+2 more identities)" "menu: plural extra-identities suffix"
assert_eq "$(printf 'F\tU\t1' | number_pubkey_list)" " 1) U  [F]  (+1 more identity)" "menu: singular extra-identity suffix"

# --- pick-key interactive helpers (menu render + selection resolve) ---
_two="$(printf '1111111111111111111111111111111111111111\tAlice <alice@example.com>\n2222222222222222222222222222222222222222\tBob <bob@example.com>')"
_menu="$(printf ' 1) Alice <alice@example.com>  [1111111111111111111111111111111111111111]\n 2) Bob <bob@example.com>  [2222222222222222222222222222222222222222]')"
assert_eq "$(printf '%s\n' "$_two" | number_pubkey_list)" "$_menu" "menu: numbered 'N) uid  [fpr]' lines"
assert_eq "$(printf '%s\n' "$_two" | nth_fpr 1)" "1111111111111111111111111111111111111111" "nth_fpr: first"
assert_eq "$(printf '%s\n' "$_two" | nth_fpr 2)" "2222222222222222222222222222222222222222" "nth_fpr: second"
printf '%s\n' "$_two" | nth_fpr 3 >/dev/null 2>&1; assert_status "$?" "1" "nth_fpr: out of range -> 1"
printf '%s\n' "$_two" | nth_fpr x >/dev/null 2>&1; assert_status "$?" "1" "nth_fpr: non-numeric -> 1"
printf '%s\n' "$_two" | nth_fpr '' >/dev/null 2>&1; assert_status "$?" "1" "nth_fpr: empty -> 1"

# --- status routes through ui_pager (less) on a tiny styled screen --------------
# ui_pager pages with `less -R` (see helper/ui). Stub less on PATH so it's invoked
# (and doesn't block). TERM must be non-dumb: ui_ctx returns plain on TERM=dumb
# BEFORE the UI_ASSUME_TTY check, and GitHub runners export no TERM — so pin it.
PATH="$HERE/fixtures/bin:$PATH"
LESS_LOG="$SNAP_DATA/less.log"; export LESS_LOG; : > "$LESS_LOG"
SNAPCTL_backup_target="sftp://nas/zui" GNUPGHOME="$SNAP_COMMON/.gnupg" \
     TERM=xterm-256color UI_ASSUME_TTY=1 UI_COLS=999 UI_LINES=2 main status >/dev/null 2>&1
assert_contains "$(cat "$LESS_LOG")" "-R" "main status: pages via less on a tiny styled screen"
# plain ctx: no pager, content intact, less NOT invoked
: > "$LESS_LOG"
spp="$(SNAPCTL_backup_target="sftp://nas/zui" GNUPGHOME="$SNAP_COMMON/.gnupg" \
      NO_COLOR=1 UI_LINES=2 main status 2>/dev/null)"
assert_contains "$spp" "sftp://nas/zui" "main status: plain ctx keeps content"
assert_eq "$(cat "$LESS_LOG")" "" "main status: plain ctx -> less NOT invoked"

# --- create-key: confirmed passphrase, delivered on fd 0 (C8, D11) ------------------
# cmd_* expect main's `export GNUPGHOME` (snap keyring). Set it here: under bash <=5.2 the
# GNUPGHOME=… prefix on `main status` above leaked out of main and hid this; bash 5.3 does not.
export GNUPGHOME="$SNAP_COMMON/.gnupg"
GPG_LOG="$SNAP_COMMON/gpg.log"; GPG_IN="$SNAP_COMMON/gpg.stdin"
gpg() { printf '%s\n' "$*" >> "$GPG_LOG"; case "$*" in *--passphrase-fd*) cat > "$GPG_IN" ;; esac
        case "$*" in *--list-keys*) printf 'fpr:::::::::ABCDEF0123456789ABCDEF0123456789ABCDEF01:\n' ;; esac; }
: > "$GPG_LOG"; : > "$GPG_IN"
ck="$( (ensure_agent() { :; }; printf 'correct-horse-7\ncorrect-horse-7\n' | cmd_create_key Name mail@example.com) 2>&1 )"; rc=$?
assert_status "$rc" 0 "K1: confirmed passphrase -> created"; assert_contains "$ck" "needed to restore" "K1: explains irrecoverability"
assert_contains "$(cat "$GPG_LOG")" "--passphrase-fd 0" "K1: passphrase on fd 0"; assert_not_contains "$(cat "$GPG_LOG")" "correct-horse-7" "K1: passphrase never on argv (D11)"
assert_eq "$(cat "$GPG_IN")" "correct-horse-7" "K1: passphrase delivered on stdin"
: > "$GPG_LOG"; ck="$( (ensure_agent() { :; }; printf 'correct-horse-7\nwrong-horse-8\n' | cmd_create_key Name mail@example.com) 2>&1 )"; rc=$?
assert_status "$rc" 1 "K2: mismatch -> rc 1"; assert_contains "$ck" "Passphrases do not match — nothing created." "K2: message"; assert_eq "$(cat "$GPG_LOG")" "" "K2: gpg never called"

# --- export-key: pipe-only, terminal passphrase prompt, loopback export (A4, C6) ---
# X1: terminal on stdout is refused before anything else (pty via script, as logs_test does)
if command -v script >/dev/null 2>&1; then
  cat > "$SNAP_COMMON/export_tty.sh" <<EOF
export SNAP="$SNAP" SNAP_COMMON="$SNAP_COMMON"
snapctl() { case "\$1" in get) printf 'F0F0' ;; *) : ;; esac; }
source "$ROOT/src/bin/backup"; require_root() { :; }; ensure_agent() { echo AGENT_CALLED; }
( cmd_export_key ); echo "rc=\$?"
EOF
  pty="$(timeout 10 script -qec "bash $SNAP_COMMON/export_tty.sh" /dev/null 2>&1 </dev/null)"
  assert_contains "$pty" "redirect it" "X1: TTY stdout refused with the redirect hint"; assert_contains "$pty" "rc=1" "X1: rc 1"; assert_not_contains "$pty" "AGENT_CALLED" "X1: refused before the agent is touched"
fi
gpg() { printf '%s\n' "$*" >> "$GPG_LOG"; case "$*" in
    *--list-secret-keys*) return "${GPG_NO_SECRET:-0}" ;;
    *--export-secret-keys*) cat > "$GPG_IN"; printf -- '-----BEGIN PGP PRIVATE KEY BLOCK-----\nabc\n-----END PGP PRIVATE KEY BLOCK-----\n' ;;
    esac; }
: > "$GPG_LOG"; : > "$GPG_IN"
xo="$( (ensure_agent() { :; }; SNAPCTL_backup_encrypt_key=F0F0 cmd_export_key < <(printf 'hunter2-xyz\nn\n')) 2>"$SNAP_COMMON/xerr" )"; rc=$?
assert_status "$rc" 0 "X2: export ok"; assert_contains "$xo" "BEGIN PGP PRIVATE KEY BLOCK" "X2: key on stdout only"
assert_contains "$(cat "$GPG_LOG")" "--pinentry-mode loopback" "X2: loopback (no pinentry in the snap, A4)"; assert_contains "$(cat "$GPG_LOG")" "--passphrase-fd 0" "X2: passphrase on fd 0"
assert_not_contains "$(cat "$GPG_LOG")" "hunter2-xyz" "X2: passphrase not on argv"; assert_eq "$(cat "$GPG_IN")" "hunter2-xyz" "X2: passphrase delivered"
assert_contains "$(cat "$SNAP_COMMON/xerr")" "Passphrase of the backup private key" "X2: prompt on stderr"; assert_not_contains "$(cat "$GPG_LOG")" "--delete-secret-keys" "X2: 'n' keeps the key"
# X3: 'y' typed on a terminal deletes (spec D6: deletion only when stdin is a terminal).
# script(1) forwards the piped lines into the pty, so stdin is a terminal and stdout the key file.
if command -v script >/dev/null 2>&1; then
  cat > "$SNAP_COMMON/export_pty.sh" <<EOF
export SNAP="$SNAP" SNAP_COMMON="$SNAP_COMMON"
snapctl() { case "\$1" in get) printf 'F0F0' ;; *) : ;; esac; }
source "$ROOT/src/bin/backup"; require_root() { :; }; ensure_agent() { :; }
gpg() { printf '%s\n' "\$*" >> "$GPG_LOG"; case "\$*" in
    *--export-secret-keys*) cat >/dev/null; printf -- '-----BEGIN PGP PRIVATE KEY BLOCK-----\nabc\n-----END PGP PRIVATE KEY BLOCK-----\n' ;;
    esac; }
( cmd_export_key ); echo "rc=\$?" >&2
EOF
  : > "$GPG_LOG"; printf 'hunter2-xyz\ny\n' | timeout 10 script -qec "bash $SNAP_COMMON/export_pty.sh > $SNAP_COMMON/xpty.out" /dev/null >/dev/null 2>&1
  assert_contains "$(cat "$GPG_LOG")" "--delete-secret-keys" "X3: 'y' on a terminal deletes after a verified export"
  assert_contains "$(cat "$SNAP_COMMON/xpty.out")" "BEGIN PGP PRIVATE KEY BLOCK" "X3: key written to the redirected stdout"
fi
# X3b: a piped 'y' (no terminal on stdin) never deletes
: > "$GPG_LOG"; (ensure_agent() { :; }; SNAPCTL_backup_encrypt_key=F0F0 cmd_export_key < <(printf 'hunter2-xyz\ny\n')) >/dev/null 2>"$SNAP_COMMON/xerr"; assert_status "$?" 0 "X3b: piped y -> rc 0"
assert_not_contains "$(cat "$GPG_LOG")" "--delete-secret-keys" "X3b: piped y -> no delete call"
assert_contains "$(cat "$SNAP_COMMON/xerr")" "Kept the private key in the snap keyring." "X3b: says the key was kept"
# X6: a failed write of the exported key (disk full) must stop before the delete prompt
if [ -w /dev/full ]; then
  : > "$GPG_LOG"; (ensure_agent() { :; }; SNAPCTL_backup_encrypt_key=F0F0 cmd_export_key < <(printf 'hunter2-xyz\ny\n')) >/dev/full 2>"$SNAP_COMMON/xerr"; assert_status "$?" 1 "X6: failed key write -> rc 1"
  assert_contains "$(cat "$SNAP_COMMON/xerr")" "Writing the key failed — the private key has NOT been deleted." "X6: says the key was kept"
  assert_not_contains "$(cat "$GPG_LOG")" "--delete-secret-keys" "X6: no delete after a failed write"
fi
(ensure_agent() { :; }; SNAPCTL_backup_encrypt_key=F0F0 cmd_export_key </dev/null) >/dev/null 2>"$SNAP_COMMON/xerr"; assert_status "$?" 1 "X4: no passphrase -> rc 1"
assert_contains "$(cat "$SNAP_COMMON/xerr")" "passphrase" "X4: says what is missing"
: > "$GPG_LOG"; (ensure_agent() { :; }; GPG_NO_SECRET=1 SNAPCTL_backup_encrypt_key=F0F0 cmd_export_key < <(printf 'hunter2-xyz\n')) >/dev/null 2>"$SNAP_COMMON/xerr"; assert_status "$?" 0 "X5: public-only key -> rc 0"
assert_contains "$(cat "$SNAP_COMMON/xerr")" "nothing to export" "X5: explains"; assert_not_contains "$(cat "$SNAP_COMMON/xerr")" "Passphrase of" "X5: no passphrase prompt"

# --- status reads the keyring on disk; import-key says what it waits for (A5, C7) ---
export GNUPGHOME="$SNAP_COMMON/.gnupg"; mkdir -p "$GNUPGHOME/private-keys-v1.d"
gpg() { case "$*" in *--with-keygrip*) printf 'grp:::::::::1234GRIP:\n' ;; esac; }
: > "$GNUPGHOME/private-keys-v1.d/1234GRIP.key"; secret_key_on_disk F0F0; assert_status "$?" 0 "S1: keygrip file present -> secret key on disk"
printf '%s\n' "$(SNAPCTL_backup_encrypt_key=F0F0 cmd_status)" | grep -Eq 'private key in snap keyring[[:space:]]+yes'; assert_status "$?" 0 "S1: status says yes without an agent (A5)"
rm "$GNUPGHOME/private-keys-v1.d/1234GRIP.key"; secret_key_on_disk F0F0; assert_status "$?" 1 "S2: no keygrip file -> no"
printf '%s\n' "$(SNAPCTL_backup_encrypt_key=F0F0 cmd_status)" | grep -Eq 'private key in snap keyring[[:space:]]+no'; assert_status "$?" 0 "S2: status says no"
gpg() { :; }; secret_key_on_disk F0F0; assert_status "$?" 1 "S3: key not in the keyring -> no"
ih="$( (gpg() { return 1; }; printf 'junk' | cmd_import_key) 2>&1 )"; assert_not_contains "$ih" "Paste the ARMORED" "I1: piped stdin -> no paste hint"
if command -v script >/dev/null 2>&1; then
  cat > "$SNAP_COMMON/import_tty.sh" <<EOT
export SNAP="$SNAP" SNAP_COMMON="$SNAP_COMMON" GNUPGHOME="$GNUPGHOME"
snapctl() { :; }; source "$ROOT/src/bin/backup"; require_root() { :; }; gpg() { return 1; }
cmd_import_key
EOT
  ip="$(timeout 10 script -qec "bash $SNAP_COMMON/import_tty.sh" /dev/null 2>&1 </dev/null)"
  assert_contains "$ip" "Paste the ARMORED PUBLIC key" "I2: terminal stdin -> paste hint before reading (C7)"
fi
unset GNUPGHOME

# --- Task 8: last-run record, status rows, Shipped line (D8, C22) ---
t8c="$SNAP_COMMON"; t8b="$(mktemp -d)"; echo x > "$t8b/f"
printf '#!/bin/sh\necho "Errors 0"\nexit "${DUP_RC:-0}"\n' > "$t8c/dup.sh"; chmod +x "$t8c/dup.sh"
t8run() { ( DUP_PY="$t8c/dup.sh" SNAPCTL_backup_target='sftp://u:p@nas/zui' SNAPCTL_backup_encrypt=false SNAPCTL_backup_dir="$1" main backup ) 2>&1; }
rm -f "$t8c/backup.last"
o="$(DUP_RC=0 t8run "$t8b")"; rc=$?
_rc=0; grep -Eq '^[0-9T:-]+Z ok 0$' "$t8c/backup.last" || _rc=1; assert_status "$_rc" 0 "B1: ok recorded"
assert_eq "$(stat -c %a "$t8c/backup.last")" "600" "B1: mode 600"
assert_contains "$o" "Shipped $t8b to sftp://<redacted>@nas/zui" "B1: Shipped line"
assert_not_contains "$o" "u:p@" "B1: credentials redacted"
assert_eq "$(redact_url 'sftp://u:p@ss@nas/zui')" "sftp://<redacted>@nas/zui" "B1: last @ splits userinfo"
assert_eq "$(redact_url 'file:///srv/zui')" "file:///srv/zui" "B1: file url unchanged"
assert_eq "$(redact_url 'sftp://nas/zui')" "sftp://nas/zui" "B1: no userinfo unchanged"
assert_eq "$(redact_url 's3://KEY:SECRET@bucket/x')" "s3://<redacted>@bucket/x" "B1: s3 keys redacted"
DUP_RC=23 t8run "$t8b" >/dev/null; assert_status "$?" 1 "B2: failed run rc 1"
_rc=0; grep -Eq '^[0-9T:-]+Z failed 23$' "$t8c/backup.last" || _rc=1; assert_status "$_rc" 0 "B2: failed recorded"
t8e="$(mktemp -d)"; t8run "$t8e" >/dev/null; assert_status "$?" 0 "B3: nothing to back up rc 0"
_rc=0; grep -Eq '^[0-9T:-]+Z skipped nothing-to-back-up$' "$t8c/backup.last" || _rc=1; assert_status "$_rc" 0 "B3: skipped recorded"
t8st() { SNAPCTL_backup_dir="$t8b" SNAPCTL_backup_target="${T8T-sftp://x/y}" cmd_status; }
printf '2026-11-02T03:00:04Z ok 0\n' > "$t8c/backup.last"
assert_contains "$(t8st)" "2026-11-02 03:00 UTC  OK" "B4: ok row"
printf '2026-11-02T03:00:04Z failed 23\n' > "$t8c/backup.last"
assert_contains "$(t8st)" "FAILED (rc 23) — see: sudo snap logs" "B4: failed row"
printf '2026-11-02T03:00:04Z skipped nothing-to-back-up\n' > "$t8c/backup.last"
assert_contains "$(t8st)" "skipped (nothing in $t8b — enable ZUI's scheduled backups)" "B4: skipped row"
rm -f "$t8c/backup.last"
_rc=0; t8st | grep -Eq 'last run[[:space:]]+never' || _rc=1; assert_status "$_rc" 0 "B4: never"
_rc=0; T8T='' t8st | grep -Eq 'last run[[:space:]]+not configured' || _rc=1; assert_status "$_rc" 0 "B4: not configured"
snapctl() { case "$1" in get) local k="${2//[.-]/_}"; eval "printf '%s' \"\${SNAPCTL_${k}:-}\"" ;; services) printf 'Service Startup Current Notes\nzwave-js-ui.backup-timer enabled inactive -\n' ;; *) : ;; esac; }
assert_contains "$(t8st)" "enabled — runs daily at 03:00 (idle between runs)" "B5: timer row"
snapctl() { case "$1" in get) local k="${2//[.-]/_}"; eval "printf '%s' \"\${SNAPCTL_${k}:-}\"" ;; services) printf 'Service Startup Current Notes\nzwave-js-ui.backup-timer disabled inactive -\n' ;; *) : ;; esac; }
_rc=0; t8st | grep -Eq 'timer[[:space:]]+disabled' || _rc=1; assert_status "$_rc" 0 "B5: timer disabled"
snapctl() { case "$1" in get) local k="${2//[.-]/_}"; eval "printf '%s' \"\${SNAPCTL_${k}:-}\"" ;; *) : ;; esac; }
_rc=0; ( export GNUPGHOME="$t8c/.gnupg"; gpg() { :; }; SNAPCTL_backup_encrypt_key=F0F0 t8st ) | grep -Fq 'no (public key only — restore needs the private key)' || _rc=1; assert_status "$_rc" 0 "B5: key row public only"
_rc=0; t8st | grep -Eq 'private key in snap keyring[[:space:]]+-' || _rc=1; assert_status "$_rc" 0 "B5: key row none"
( SNAP_COMMON=/nonexistent DUP_PY="$t8c/dup.sh" SNAPCTL_backup_target='sftp://u:p@nas/zui' SNAPCTL_backup_encrypt=false SNAPCTL_backup_dir="$t8b" main backup ) >/dev/null 2>&1
assert_status "$?" 0 "B6: unwritable SNAP_COMMON never fails the backup"
rm -rf "$t8b" "$t8e"

# ---- Task 9: restore into a fresh folder ----
t9c="$(mktemp -d)"; t9d="$(mktemp -d)"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "$SNAP_COMMON/dup.argv"\nexit "${DUP_RC:-0}"\n' > "$t9c/dup.sh"; chmod +x "$t9c/dup.sh"
t9run() { ( SNAP_COMMON="$t9c" SNAP_DATA="${T9D:-$t9d}" DUP_PY="$t9c/dup.sh" SNAPCTL_backup_target='sftp://nas/zui' SNAPCTL_backup_encrypt=false SNAPCTL_backup_dir="${T9BD-}" main restore "$@" ) 2>&1; }
rm -f "$t9c/dup.argv"; o="$(t9run)"; rc=$?
assert_status "$rc" 0 "R1: restore rc 0"
last="$(awk '{print $NF}' "$t9c/dup.argv")"
_rc=0; [[ "$last" =~ ^$t9d/restored/[0-9]{8}-[0-9]{6}$ ]] || _rc=1; assert_status "$_rc" 0 "R1: dest under SNAP_DATA/restored/<stamp>"
_rc=0; [ -d "$last" ] || _rc=1; assert_status "$_rc" 0 "R1: dest exists"
assert_contains "$o" "Restored into $last — the files are in ZUI's store browser under restored/" "R1: success text"
t9run 3D >/dev/null; assert_contains "$(cat "$t9c/dup.argv")" "--time 3D" "R2: time passed"
mkdir "$t9c/empty"; o="$(t9run --into "$t9c/empty")"
assert_eq "$(awk '{print $NF}' "$t9c/dup.argv")" "$t9c/empty" "R3: --into dest"
assert_contains "$o" "Restored into $t9c/empty." "R3: into message"
t9run 2026-10-30 --into "$t9c/empty" >/dev/null; assert_contains "$(cat "$t9c/dup.argv")" "--time 2026-10-30" "R3: time with --into after"
mkdir "$t9c/full"; : > "$t9c/full/x"; rm -f "$t9c/dup.argv"
o="$(t9run --into "$t9c/full")"; rc=$?
assert_status "$rc" 1 "R4: non-empty rc 1"
assert_contains "$o" "$t9c/full is not empty — choose an empty directory" "R4: message"
_rc=0; [ ! -e "$t9c/dup.argv" ] || _rc=1; assert_status "$_rc" 0 "R4: duplicity not invoked"
o="$(T9D=/proc/none t9run)"; rc=$?
assert_status "$rc" 1 "R5: cannot create rc 1"
assert_contains "$o" "Cannot create /proc/none/restored/" "R5: message"
_rc=0; [ ! -e "$t9c/dup.argv" ] || _rc=1; assert_status "$_rc" 0 "R5: duplicity not invoked"
o="$(T9BD="$t9d" t9run)"; rc=$?
assert_status "$rc" 0 "R6: fallback rc 0"
_rc=0; [[ "$(awk '{print $NF}' "$t9c/dup.argv")" == "$t9c/restored/"* ]] || _rc=1; assert_status "$_rc" 0 "R6: under SNAP_COMMON/restored"
assert_contains "$o" "Restored into $t9c/restored/" "R6: message"
_rc=0; [[ "$o" != *"store browser"* ]] || _rc=1; assert_status "$_rc" 0 "R6: no store-browser claim"
assert_contains "$(usage)" "3D (three days ago)" "R7: usage documents <time>"
rm -rf "$t9c" "$t9d"

# W-2 D10: a failed restore leaves no empty folder
t11="$(mktemp -d "$ROOT/tests/.tmp.XXXXXX")"; t11c="$t11/common"; t11d="$t11/data"; mkdir -p "$t11c" "$t11d"
printf '#!/bin/sh\nfor a; do d="$a"; done\n[ -z "${DUP_PARTIAL:-}" ] || : > "$d/partial"\nexit "${DUP_RC:-0}"\n' > "$t11c/dup.sh"; chmod +x "$t11c/dup.sh"
t11run() { ( SNAP_COMMON="$t11c" SNAP_DATA="$t11d" DUP_PY="$t11c/dup.sh" SNAPCTL_backup_target='sftp://nas/zui' SNAPCTL_backup_encrypt=false main restore "$@" ) 2>&1; }
t11enc() { ( ensure_agent() { return 1; }; SNAP_COMMON="$t11c" SNAP_DATA="$t11d" DUP_PY="$t11c/dup.sh" SNAPCTL_backup_target='sftp://nas/zui' SNAPCTL_backup_encrypt_key=F0F0 main restore "$@" ) 2>&1; }
stamps() { find "$t11d/restored" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l; }
o="$(DUP_RC=1 t11run)"; assert_status "$?" 1 "R8: failed duplicity rc 1"; assert_contains "$o" "Restore failed (duplicity exited non-zero)." "R8: message"
assert_eq "$(stamps)" "0" "R8: failed duplicity leaves no restored/<stamp>"
_rc=0; [ ! -e "$t11d/restored" ] || _rc=1; assert_status "$_rc" 0 "R8: nor the empty restored/ above it"
o="$(t11enc)"; assert_status "$?" 1 "R9: no agent rc 1"; assert_contains "$o" "Cannot decrypt on this device" "R9: message"
assert_eq "$(stamps)" "0" "R9: a device that cannot decrypt leaves no restored/<stamp>"
t11enc --into "$t11/new" >/dev/null; _rc=0; [ ! -e "$t11/new" ] || _rc=1; assert_status "$_rc" 0 "R9: nor the --into folder it would have made"
mkdir "$t11/mine"; DUP_RC=1 t11run --into "$t11/mine" >/dev/null
_rc=0; [ -d "$t11/mine" ] || _rc=1; assert_status "$_rc" 0 "R10: an --into folder that existed before is never removed"
DUP_RC=1 t11run --into "$t11/made" >/dev/null; _rc=0; [ ! -e "$t11/made" ] || _rc=1; assert_status "$_rc" 0 "R10: an --into folder this run made is removed when still empty"
mkdir -p "$t11d/restored/old"; : > "$t11d/restored/old/f"; DUP_RC=1 t11run >/dev/null
_rc=0; [ -e "$t11d/restored/old/f" ] || _rc=1; assert_status "$_rc" 0 "R13: restored/ stays when an older restore is in it"
assert_eq "$(stamps)" "1" "R13: and only the new empty folder is removed"
rm -rf "$t11d/restored"
mkdir "$t11/par"; DUP_RC=1 t11run --into "$t11/par/x" >/dev/null
_rc=0; [ -d "$t11/par" ] || _rc=1; assert_status "$_rc" 0 "R14: the parent of a failed --into folder is never removed"
_rc=0; [ ! -e "$t11/par/x" ] || _rc=1; assert_status "$_rc" 0 "R14: the --into folder this run made is"
DUP_RC=1 DUP_PARTIAL=1 t11run >/dev/null; assert_eq "$(stamps)" "1" "R11: a folder with partial files stays for inspection"
_rc=0; [ -e "$(find "$t11d/restored" -mindepth 1 -maxdepth 1)/partial" ] || _rc=1; assert_status "$_rc" 0 "R11: with its file"
o="$(t11run --into "$t11/ok")"; assert_status "$?" 0 "R12: a good restore still works"; _rc=0; [ -d "$t11/ok" ] || _rc=1; assert_status "$_rc" 0 "R12: and keeps the folder it made"
rm -rf "$t11"
_rc=0; SNAPCTL_backup_retention=5 cmd_status | grep -Eq 'retention \(full chains\)[[:space:]]+5$' || _rc=1; assert_status "$_rc" 0 "K13: status shows the configured retention"

# W-4 fix wave 4: the root path (sudo, the 03:00 timer) runs under umask 077, so what backup creates is private
t9u="$(mktemp -d)"; t9ud="$(mktemp -d)"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "$SNAP_COMMON/dup.argv"\n' > "$t9u/dup.sh"; chmod +x "$t9u/dup.sh"
( umask 022; export ARCHIVE_DIR="$t9u/duplicity-cache"; SNAP_COMMON="$t9u" SNAP_DATA="$t9ud" DUP_PY="$t9u/dup.sh" SNAPCTL_backup_target='sftp://nas/zui' SNAPCTL_backup_encrypt=false main restore ) >/dev/null 2>&1
assert_status "$?" 0 "U1: restore under a 022 caller umask rc 0"
ulast="$(awk '{print $NF}' "$t9u/dup.argv")"
assert_eq "$(stat -c %a "$t9ud/restored" 2>&1)" "700" "U1: restored/ is created 700"
assert_eq "$(stat -c %a "$ulast" 2>&1)" "700" "U1: the restored/<stamp> dir is created 700"
assert_eq "$(stat -c %a "$t9u/duplicity-cache" 2>&1)" "700" "U1: a new duplicity-cache is created 700"
rm -rf "$t9u" "$t9ud"

# ---- Task 10: name the missing gpg-public-keys interface; honest agent error (D10, D15) ----
t10c="$(mktemp -d)"
# Opt-in stub variant (local to each subshell): is-connected follows SNAPCTL_CONNECTED
# (space-separated plug names) when that variable is set, else succeeds.
t10_stub='snapctl() { case "$1" in is-connected) [ -z "${SNAPCTL_CONNECTED+x}" ] || case " $SNAPCTL_CONNECTED " in *" $2 "*) return 0;; *) return 1;; esac ;; *) : ;; esac; }'
# G1: interface not connected -> named error, rc 1, no "No host GPG keyring" claim
( eval "$t10_stub"; export SNAPCTL_CONNECTED='' SNAP_REAL_HOME="$t10c/nohome"; require_host_keyring list-keys ) >"$t10c/g1.out" 2>&1
_rc=$?; assert_status "$_rc" 1 "G1: not connected -> rc 1"
assert_contains "$(cat "$t10c/g1.out")" "The gpg-public-keys interface is not connected, so your ~/.gnupg is not visible to the snap. Run: sudo snap connect zwave-js-ui:gpg-public-keys" "G1: names the interface and the connect command"
assert_not_contains "$(cat "$t10c/g1.out")" "No host GPG keyring" "G1: no misleading keyring message"
# G2: interface connected but no ~/.gnupg -> the existing keyring message
mkdir -p "$t10c/home"
( eval "$t10_stub"; export SNAPCTL_CONNECTED='gpg-public-keys' SNAP_REAL_HOME="$t10c/home"; require_host_keyring list-keys ) >"$t10c/g2.out" 2>&1
_rc=$?; assert_status "$_rc" 1 "G2: connected, no keyring -> rc 1"
assert_contains "$(cat "$t10c/g2.out")" "No host GPG keyring at $t10c/home/.gnupg." "G2: existing keyring message"
# G3: gpg-agent cannot start -> honest message naming the likely causes
( GNUPGHOME="$t10c/gnupg"; export GNUPGHOME SNAP_COMMON="$t10c"
  gpg-agent() { return 1; }; gpg-connect-agent() { :; }; ensure_agent ) >"$t10c/g3.out" 2>&1
_rc=$?; assert_status "$_rc" 1 "G3: agent failure -> rc 1"
assert_contains "$(cat "$t10c/g3.out")" "could not start gpg-agent — on kernel 6.17+ this is snap confinement's AF_UNIX mediation; otherwise see: sudo snap logs zwave-js-ui" "G3: honest agent error"
# G4: usage names the interface needed by list-keys/pick-key
assert_contains "$(usage)" "(needs: sudo snap connect zwave-js-ui:gpg-public-keys)" "G4: usage names gpg-public-keys"
rm -rf "$t10c"

# D5: backend credentials from $SNAP_COMMON/backup.env, parsed, never sourced
BE="$SNAP_COMMON/backup.env"
PW="\$(touch $SNAP_DATA/pwn) p=w #x \"q\" "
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
printf 'BACKEND_PASSWORD=crlf-pw\r\nAWS_DEFAULT_REGION=eu-north-1\r\n' > "$BE"; chmod 600 "$BE"
out="$( unset BACKEND_PASSWORD AWS_DEFAULT_REGION; load_backup_credentials >/dev/null 2>&1; printf '[%s][%s]' "$BACKEND_PASSWORD" "$AWS_DEFAULT_REGION" )"
assert_eq "$out" "[crlf-pw][eu-north-1]" "K9: CRLF line ends are stripped"; rm -f "$BE"

# D8 (branch review): an imap(s) target's BACKEND_PASSWORD is also given to duplicity as IMAP_PASSWORD
printf 'BACKEND_PASSWORD=imap-sentinel\n' > "$BE"; chmod 600 "$BE"
imap_probe() {   # $1 target -> yes/no/unset for IMAP_PASSWORD == BACKEND_PASSWORD, never the value
    ( unset IMAP_PASSWORD; export SNAPCTL_backup_target="$1"; load_backup_credentials >/dev/null 2>&1
      if [ -z "${IMAP_PASSWORD+x}" ]; then printf unset; elif [ "$IMAP_PASSWORD" = "$BACKEND_PASSWORD" ]; then printf yes; else printf no; fi )
}
assert_eq "$(imap_probe 'imaps://u@h/INBOX')" "yes" "I1: imaps target -> IMAP_PASSWORD = BACKEND_PASSWORD"
assert_eq "$(imap_probe 'imap://u@h/INBOX')" "yes" "I1: imap target -> IMAP_PASSWORD = BACKEND_PASSWORD"
assert_eq "$(imap_probe 'IMAP://u@h/INBOX')" "yes" "I2: upper-case scheme"
assert_eq "$(imap_probe 'ImapS://u@h/INBOX')" "yes" "I2: mixed-case scheme"
assert_eq "$(imap_probe 'sftp://u@h/x')" "unset" "I3: sftp target -> IMAP_PASSWORD stays unset"
out="$( export IMAP_PASSWORD=preset SNAPCTL_backup_target='imaps://u@h/INBOX'; load_backup_credentials >/dev/null 2>&1; [ "$IMAP_PASSWORD" = preset ] && printf kept || printf overwritten )"
assert_eq "$out" "kept" "I4: an IMAP_PASSWORD already set is kept"
out="$( export IMAP_PASSWORD='' SNAPCTL_backup_target='imaps://u@h/INBOX'; load_backup_credentials >/dev/null 2>&1; [ "$IMAP_PASSWORD" = "$BACKEND_PASSWORD" ] && printf filled || printf empty )"
assert_eq "$out" "filled" "I4: an empty IMAP_PASSWORD is filled"
printf 'AWS_DEFAULT_REGION=eu-north-1\n' > "$BE"; chmod 600 "$BE"
assert_eq "$(imap_probe 'imaps://u@h/INBOX')" "unset" "I5: no BACKEND_PASSWORD -> IMAP_PASSWORD stays unset"
printf 'BACKEND_PASSWORD=SENTINEL-IMAP\n' > "$BE"; chmod 600 "$BE"
STUBPY="$SNAP_DATA/py"; DUPLOG="$SNAP_DATA/dup.log"
printf '#!/usr/bin/env bash\nprintf "ARGV %%s\\n" "$*" >> "%s"; printf "ENV %%s\\n" "${IMAP_PASSWORD:-}" >> "%s"\n' "$DUPLOG" "$DUPLOG" > "$STUBPY"; chmod +x "$STUBPY"
mkdir -p "$SNAP_DATA/backups"; : > "$SNAP_DATA/backups/a.zip"; : > "$DUPLOG"
out="$( unset IMAP_PASSWORD; DUP_PY="$STUBPY" SNAPCTL_backup_target='imaps://u@h/INBOX' SNAPCTL_backup_encrypt=false main backup 2>&1 )"
assert_contains "$(cat "$DUPLOG")" "ENV SENTINEL-IMAP" "I6: duplicity sees IMAP_PASSWORD in its environment"
assert_not_contains "$(grep '^ARGV' "$DUPLOG")" "SENTINEL-IMAP" "I6: kept out of argv"
assert_not_contains "$out" "SENTINEL-IMAP" "I6: kept out of output"
rm -rf "$SNAP_DATA/backups" "$STUBPY" "$DUPLOG" "$BE"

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

# W-2 D9: the F2 form (an unencoded / in the password) is hidden too; the old sed showed it raw
out="$(SNAPCTL_backup_target='sftp://u:pa/SENTINEL@h/x' cmd_status 2>&1)"
assert_contains "$out" "sftp://<redacted>@h/x" "R0: status hides a cut-short password"; assert_not_contains "$out" "SENTINEL" "R0: no password"
_rc=0; grep -q 'redact_url()' "$ROOT/src/bin/backup" && _rc=1; assert_status "$_rc" 0 "R0: backup has no redaction of its own"
# D9: status and the restore hint print the target redacted
out="$(SNAPCTL_backup_target='sftp://u:SENTINEL@h/x' cmd_status 2>&1)"
assert_contains "$out" "sftp://<redacted>@h/x" "R1: status target redacted"; assert_not_contains "$out" "SENTINEL" "R1: no password"
out="$( ensure_agent() { return 1; }; SNAPCTL_backup_target='sftp://u:SENTINEL@h/x' SNAPCTL_backup_encrypt_key=F0F0 main restore --into "$SNAP_DATA/r1" 2>&1 )"
assert_contains "$out" "duplicity restore sftp://<redacted>@h/x <dest-dir>" "R2: restore hint redacted"; assert_not_contains "$out" "SENTINEL" "R2: no password"

finish
