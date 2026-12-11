# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repository is

This is a **snap packaging wrapper** for [Z-Wave JS UI](https://github.com/zwave-js/zwave-js-ui), not the application itself. The upstream app is downloaded from npm at build time. This repo contributes:

- The snap build recipe (`snap/snapcraft.yaml`)
- Snap lifecycle hooks and user-facing commands (`src/`)
- A config-translation layer that maps snap configuration to the env vars the upstream app expects
- CI that auto-tracks upstream releases and publishes to the Snap Store

The published snap lives at `snapcraft.io/zwave-js-ui`; issues for *this packaging* go to `github.com/giaever-online-iot/zwave-js-ui`.

## Build & development commands

There is no `npm`/test toolchain at the repo root — everything is built by snapcraft.

```bash
# Build the snap locally (run from repo root, needs snapcraft + LXD/multipass)
snapcraft

# Remote build for multiple architectures (what CI uses, via Launchpad)
snapcraft remote-build -v --launchpad-accept-public-upload --build-for=amd64,arm64,armhf

# Clean a part to force a rebuild
snapcraft clean zwave-js-ui

# Install a locally built snap for testing (interfaces won't auto-connect)
sudo snap install --dangerous ./zwave-js-ui_*_amd64.snap
sudo snap connect zwave-js-ui:raw-usb
sudo snap connect zwave-js-ui:hardware-observe
```

`yq` is used pervasively (build step, CI, helper scripts). The build pins Node 22.x (`npm-node-version`, Renovate-tracked with `allowedVersions <23`; see the comment in `snapcraft.yaml`) and `core26` as the snap base.

### Inspecting / running the installed snap

The daemon is **disabled by default** after install — the user must enable it explicitly. The `apps` block in `snapcraft.yaml` exposes these commands:

```bash
zwave-js-ui.help       # full usage + current config; START HERE
zwave-js-ui.enable     # daemonize (snapctl start --enable)
zwave-js-ui.disable    # de-daemonize
zwave-js-ui.restart
zwave-js-ui.exec       # run the app in the foreground (debug boot issues before enabling)
zwave-js-ui.logs       # unified live log view (scrollable via less on a TTY: Ctrl-C to scroll,
                       # F to resume follow, q to quit); append zui|zwjs to filter; raw when piped
                       # dies (exit 1) if a followed stream logs to journald w/o log-observe connected
zwave-js-ui.backup     # ship ZUI's backups off-box via duplicity (restore|list|status|pick-key|import-key|create-key|export-key)
snap logs zwave-js-ui -f                  # manual fallback when "log to file" is OFF (syslog/journal)
tail -f $SNAP_DATA/*.log                  # manual fallback when "log to file" is ON
```

## Architecture

### Version flow (how the upstream app gets in)

1. `snap/snapcraft.yaml` has `version: vX.Y.Z` matching an upstream GitHub release tag.
2. `src/node/package.json` is a stub package named `zui-snap` with **no** `zwave-js-ui` dependency in the file.
3. The `zwave-js-ui` part's `override-build` strips the leading `v` and uses `yq` to write the version into both `.version` and `.dependencies.zwave-js-ui` of `package.json` before `craftctl default` runs the npm plugin — so the correct upstream release is pulled at build time.
4. Renovate (`renovate.json`) watches `zwave-js/zwave-js-ui` GitHub releases and opens PRs bumping `version:` in `snapcraft.yaml`. **When changing the packaged app version, edit `snapcraft.yaml` `version:` only** — do not hand-edit `package.json`. The zwave-js-ui and Node rules have `automerge: true`: those bump PRs merge themselves once the required checks pass — i.e. a green multi-arch build (`gate`) is the release gate, and the merge promotes per `release-on-merge` as usual (`latest/stable` still only moves on a major). Renovate's `pip_requirements` manager also opens bump PRs for `requirements-duplicity.txt` (which triggers a full build: `pr-build-snap`'s `changes` filter and `release-on-merge`'s `paths:` include it) and refreshes its `--hash` lines itself. **Patch** bumps of duplicity/python-gettext and of gum (the `# renovate: depName=charmbracelet/gum` pin) automerge on a green build once the release is 7 days old; minor and major bumps stay manual, because the build only installs or compiles them and never runs them (and duplicity's runtime deps come from debs that pip doesn't check). The store client lock (`.github/scripts/requirements-store.txt`, used by `snap-create-track.py` and `store-gateway-login.py` next to the live store credentials) belongs to Renovate's `pip-compile` manager instead (`pip_requirements` is disabled for it: its hash refresher mangled names uv spells differently from PyPI, #251). Renovate re-runs the `uv pip compile` command in the lock's header, so uv writes every name, hash and marker. A craft-store release (the `.in` pin) is taken once it is 7 days old; minor/patch automerge, majors stay manual. Every other package moves through the weekly lock-file maintenance PR (a craft-store PR re-runs uv too, so it can move what craft-store needs; before 04:00 UTC on Mondays), which re-resolves the whole lock and automerges, majors included (transitive packages and the unpinned httpx and pymacaroons), once the required `test` check passes (`helper-tests`: `--require-hashes` install + unit tests). The header's `--exclude-newer=P7D` makes uv ignore anything uploaded in the last 7 days, in Renovate's runs and manual ones alike, so a fix younger than that needs a per-package override: add `--exclude-newer-package=<name>=<RFC 3339 time just after the fix was uploaded>` to the recipe in `requirements-store.in`, re-run it so the header matches, and remove the override once the fix is 7 days old. Never hand-edit the lock: the weekly refresh deletes and re-resolves it, so a hand edit is silently undone. Keep the header in the form Renovate parses (long options, `--opt=value`, no `-o`): `requirements-store.test.sh` fails otherwise, because Renovate would stop updating the lock and only log why. GitHub Actions bumps stay manual (Renovate only proposes majors for the `@vN` pins). To bump the store client on purpose, edit `requirements-store.in` and re-run the command in the lock's header (the same recipe as in the `.in`).

### Config translation layer (the core abstraction)

Snap users set config with `snap set zwave-js-ui server.host=0.0.0.0` (namespaces: `server.*`, `session.*`, `mqtt.name` (the broker lives in settings.json), `timezone`, `backup.*`, `zwave.*`; unknown keys in these namespaces are rejected). The upstream app reads plain env vars instead. The bridge:

- `src/helper/env-wrapper` is the snap `command-chain` for the `zwave-js-ui` and `exec` apps. It reads config via `snapctl get`, maps it to env vars (`server.host`→`HOST`, `server.ssl`→`HTTPS`, `session.secret`→`SESSION_SECRET` *(only when set; unset lets the app keep its own 256-bit secret in `$STORE_DIR/.session-secret`)*, `mqtt.name`→`MQTT_NAME`, `timezone`→`TZ` (unset = host time), etc.; `USE_SECURE_COOKIE` follows `session.cookie-secure`, and when that is unset it is derived from the effective `HTTPS`), unsets vars that should be absent, then `exec`s the real binary. SSL/secure-cookie logic has interdependencies — read this file before touching auth/SSL behavior. At every daemon start (`DAEMONIZED=1`, which only the daemon app sets — `exec` never records it) it atomically writes the sha256 of the daemon-relevant config (catalog `applies=daemon`) to `$SNAP_COMMON/.daemon-config.sha256`; the `configure` hook restarts the service only when that digest changes.
- `src/helper/functions` is a shared bash library sourced by every hook and bin script. Key helpers: `test_default_config` (seeds defaults via `testnset_config`; it no longer seeds `timezone` or `session.cookie-secure`), `plugs_connected` (requires `hardware-observe` AND one of `raw-usb`/`serial-port`), `require_root`, `lprint`, `web_ui_url` (the address `help` and `enable` print), and `migrate_session_secret` (post-refresh: drops a seeded v1 UUID once, tracked by the marker file `$SNAP_COMMON/.session-secret-migrated`).
- `src/helper/ui` is the gum-backed UI library — the ONLY place gum is invoked. Every `ui_*` call resolves a context: `syslog` (`DAEMONIZED=1` → `lprint`), `plain` (no TTY / `TERM=dumb` / no gum → zero ANSI bytes), or `styled` (TTY + gum). Interactive widgets (`ui_choose`/`ui_input`/`ui_confirm`) return 2 without a TTY (Ctrl-C is normalized 130→2) — commands always keep an argument-driven path. `src/helper/catalog` is the settings catalog (key/type/default/description/scope/**applies**) driving the `help` settings table **and the shared validator `validate_config` (used by the `configure` hook and the navigator) and `daemon_config_digest`**; a test guards its defaults against drifting from `test_default_config`. `help`'s tables are width-aware: `ui_cols` (terminal width, read off a fd command-substitution does not rebind) reflows the gum tables into a stacked layout when the terminal is too narrow for them. `ui_table` auto-stacks into a generic record form (col-1 title + indented `header: value` lines) whenever a table is wider than `ui_cols`, so every caller (`help`, `backup status`/`list`) fits a narrow terminal; `ui_lines` (terminal height, same fd discipline as `ui_cols`) and `ui_pager` give bounded commands a scrollable viewport when output is taller than the screen (styled TTY only — plain/syslog pass straight through). The live-log scrollable viewer is tracked separately (`docs/superpowers/specs/2026-06-21-responsive-ui-design.md`). gum itself is built from a pinned tag by the `gum` part in `snapcraft.yaml` (Renovate tracks it via the `# renovate: depName=charmbracelet/gum` comment).

### `DAEMONIZED` logging convention

`lprint` (in `functions`) routes output to `logger`/syslog when `DAEMONIZED` is set, otherwise to stdout. Hooks export `DAEMONIZED=1`; the daemon app sets it via `environment:` in `snapcraft.yaml`. Interactive bin commands leave it unset so messages reach the terminal. Honor this when adding user-facing output.

### Snap lifecycle hooks (`src/hooks/`, organized into `snap/hooks` at build)

- `configure` — seeds defaults first (so `snap unset` means "back to the default"), then validates every catalog key with `validate_config`, then the cookie-secure/ssl cross rule (`validate_cross_config`), then rejects unknown keys in the known namespaces (`unknown_config_keys`; an empty group such as the `"session":{}` snapd leaves after `snap unset session.cookie-secure` is not a key, W-14), then restarts the daemon **only if it is active and `daemon_config_digest` differs from the digest `env-wrapper` recorded at its last start**. Runs on every `snap set` and, courtesy of snapd, after the services start on install/refresh — the digest keeps that from being a second restart.
- `install` — seeds defaults, then disables the daemon (the user enables it explicitly with `zwave-js-ui.enable`).
- `pre-refresh` — seeds defaults.
- `post-refresh` — seeds defaults, runs `sanitize_config` (catalog: unsets any stored value `validate_config` now rejects, logging the key but never the value, so the refresh's `configure` cannot fail and undo it; unknown keys are unset the same way) and seeds again, runs `migrate_session_secret`, runs `migrate_cookie_secure` (once, marker `$SNAP_COMMON/.cookie-secure-migrated`: drops a previously seeded `session.cookie-secure` — a value equal to `server.ssl`, or `false` while `server.ssl=true` — so the cookie follows `server.ssl`; a value set after it is honoured), runs `test_device_priority_dir` (rewrites a stale `deviceConfigPriorityDir` that embedded the old revision number; a missing key is left alone) and removes the external-config `devices/index.json` so it rebuilds.

### User commands (`src/bin/`)

All bin commands render through `src/helper/ui` (uniform headers/tables/status lines; widgets degrade per the context rules above). `help` lives in `src/bin/help` (opens with the running state and web UI address via `web_ui_url`; the command table marks `sudo` commands; catalog-driven settings table; `env-wrapper` no longer has a `--help` branch — it is pure env translation). `daemonize`/`de-daemonize`/`restart` wrap `snapctl` service control and require root + connected plugs. `logs` is the unified, terminal-friendly log follower; run bare on a TTY it offers an all/zui/zwjs picker, with args/pipes unchanged, and on an interactive terminal it follows in a `less +F -R` viewer (scroll back with Ctrl-C, resume with F, quit with q) while pipes keep the raw stream. `ui` is a root-only interactive navigator (menu → Settings / Service / Plugs / Live logs / Help) that orchestrates the catalog and existing bins; snapd runs no hook for an app's `snapctl set`, so the navigator validates with the same `validate_config`, re-seeds via `test_default_config` on reset, and offers a restart for `applies=daemon` keys. Phase 2b added `zwave.serial-port` + the S2/S0 security keys as snap config (advanced; `help` shows common keys only, the navigator shows all; secrets masked), and a `MQTT broker` navigator section that edits `settings.json` `mqtt.*` via `yq` (atomic write + restart offer); see `docs/superpowers/specs/2026-06-29-cli-navigator-phase2b-design.md`. `backup` ships ZUI's backup directory (`$BACKUPS_DIR`, default `$SNAP_DATA/backups`) off-box via **duplicity** — encrypted (asymmetric GPG), incremental, optional daily timer — and restores it back for ZUI's in-app recovery: `restore [<time>] [--into <dir>]` writes into `$SNAP_DATA/restored/<stamp>`, never the live backup dir. Each run records `$SNAP_COMMON/backup.last` (shown as `last run` by `status`) and ends with `Shipped <dir> to <target>` (credentials redacted); `backup.target` must be a duplicity URL. `NO_COLOR` no longer disables the navigator's widgets (`TERM=dumb` still does). It does **not** create backups itself: it requires ZUI's own scheduled backups to be enabled (off by default) and is configured via `snap set zwave-js-ui backup.*` (`backup.target`, `backup.dir`, `backup.encrypt-key`, …). duplicity itself is pip-installed at build time from `requirements-duplicity.txt` (pinned + hash-locked, `--no-deps` — bump version AND hashes together) and runs on the snap-staged Python (`$SNAP/usr/bin/python3 -m duplicity`); its runtime deps are archive debs in the `backup-deps` part (except pure-Python `python-gettext`, which has no resolute deb and rides in the requirements file). A fixed daily timer (03:00) runs it once `backup.target` is set. See `docs/superpowers/specs/2026-06-10-backup-design.md`.
  Key management for the encryption key lives in `backup` subcommands: `list-keys` and `pick-key` (both run **without** sudo — they read the *user's* `~/.gnupg`, which root can't; `list-keys` lists, `pick-key` exports for a pipe and interactively asks which key when no `<fpr>` is given, refusing bare/unpiped runs), `pick-key` piped into `import-key` (root: store the public key in the snap keyring at `$SNAP_COMMON/.gnupg` and set `backup.encrypt-key`); `create-key` (root: generate an ed25519/cv25519 keypair in the snap keyring); and `export-key` (root: export the private key to move it to the host/offline, with an opt-in delete) — pipe-only: stdout must be redirected to a file, the passphrase is prompted on the terminal and passed to gpg over a descriptor (loopback; the snap has no pinentry). Only `gpg-public-keys` is needed (on the `backup` app, for `pick-key`); `gpg-keys` and the timer's `gpg-public-keys` were removed as unused. See `docs/superpowers/specs/2026-06-10-backup-key-management-design.md`.

### Paths & layout

`STORE_DIR=$SNAP_DATA`, external config at `$SNAP_DATA/.ext-config`. The npm cache is redirected via a `layout:` bind to `$SNAP/.cache/npm` to keep it out of the writable store dir; a second `layout:` bind maps `/usr/share/iproute2` to the staged copy so the bundled `ip` (compiled-in host path) doesn't spam AppArmor denials into the journal. The `store-dir` content slot exposes `$SNAP_DATA` for the optional `code-server` integration.

## CI / contribution rules

- **PRs must target `main` and originate from a branch in this repo. PRs from forks are auto-closed and labeled** by `.github/workflows/block-fork-prs.yml`.
- `pr-build-snap.yml` builds the snap via Launchpad remote-build on PRs (skips doc/config-only changes), then **publishes each arch to the per-PR channel `v<major.minor>/edge/pr-<PR#>`** in the Snap Store, creating the `v<MM>` track first if missing (publisher-gateway tracks API, authenticated with the Candid credential in the `SNAPCRAFT_GATEWAY_CREDENTIALS` secret — see `.github/scripts/snap-create-track.py`; it is separate from `SNAPCRAFT_STORE_CREDENTIALS`, which the snapcraft CLI needs and which cannot create tracks). The branch is `pr-<PR#>` because store branch names must be ≥ 2 characters — a bare single-digit PR number is rejected. Partial-arch builds upload what succeeded and mark the check failed. A sticky PR comment shows the channel + install command. **Renewing the gateway credential** (yearly; `helper-tests` and `ensure-track` warn 30 days ahead on every PR): `python3 -m venv .venv-store && .venv-store/bin/pip install --require-hashes -r .github/scripts/requirements-store.txt && .venv-store/bin/python .github/scripts/store-gateway-login.py gateway.creds`, tap the printed Candid link on any device and sign in with Ubuntu One, then `gh secret set SNAPCRAFT_GATEWAY_CREDENTIALS < gateway.creds` and `shred -u gateway.creds`; the old session-cookie route is gone.
- **Long Launchpad queues delay a build, they don't fail it (W-12).** Each `build-publish` leg waits `LAUNCHPAD_WAIT_MINUTES` (90) and then hands its Launchpad build over (`--launchpad-timeout`; the build keeps going on Launchpad). It records the recipe in the artifact `lp-queued-<arch>` and ends red "queued on Launchpad — not a build failure"; `gate` says the same and auto-merge stays armed (an arch that really failed next to a queued one gets its own "Failed on Launchpad" line). A re-run of that leg **collects** the recorded build through the anonymous Launchpad API (`.github/scripts/lp-build.sh`) instead of submitting a new one. `.github/workflows/lp-collect.yml` (every 15 min, only `GITHUB_TOKEN` (`actions: write`, `contents`/`pull-requests: read`), no secrets) runs "Re-run failed jobs" once Launchpad has finished every recorded arch; it stops at attempt 10. Pressing "Re-run failed jobs" by hand does the same. Leftover Launchpad recipes are not deleted (follow-up).
- `release-on-merge.yml` runs when a PR merges: it **promotes the PR's revisions** from `v<MM>/edge/pr-<PR#>` to `v<MM>/stable` and `latest/candidate` + `latest/edge` (and bumps the previous major's final to `latest/stable` on a major release), closes the PR branch, and sets the newest `v<MM>` as the default track. All version/channel math lives in `.github/scripts/snap-release.sh` (unit-tested via `snap-release.test.sh`).
- Release channels (`latest/stable`, `latest/candidate`, `latest/edge`) and version tracks (e.g. `v9.11`) are documented in `README.md`.
- **Collaborator PRs auto-merge on green CI**: `auto-merge.yml` arms GitHub's native auto-merge (squash) on PRs from human collaborators, authenticated with the `AUTOMERGE_TOKEN` secret (a maintainer's fine-grained PAT, Contents R/W + Pull requests R/W — never `GITHUB_TOKEN`, whose merges don't trigger workflows and would silently skip `release-on-merge`). While that secret is unset, `arm` passes with a notice and the PR waits for a manual merge. `main`'s required checks are `gate`, `enforce-pr-policy`, `lint-test`, `test`; the latter two run on every PR precisely so they can be required without deadlocking path-untouched PRs. Renovate PRs are excluded — they automerge selectively via `renovate.json`.
