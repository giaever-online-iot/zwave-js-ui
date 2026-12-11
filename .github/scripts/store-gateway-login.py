#!/usr/bin/env python3
"""Mint the Candid credential CI uses to create Snap Store tracks.

The credential is a long-lived (365 days) Candid macaroon for the Charmhub publisher gateway. It
feeds the SNAPCRAFT_GATEWAY_CREDENTIALS repo secret, which snap-create-track.py presents to the
gateway.

Renewal, about once a year (snap-create-track.py --check warns 30 days ahead):
  1. Make a venv with the store client:
       python3 -m venv .venv-store && .venv-store/bin/pip install --require-hashes -r .github/scripts/requirements-store.txt
  2. Run:  .venv-store/bin/python .github/scripts/store-gateway-login.py [--unscoped] gateway.creds   (*.creds is gitignored)
  3. Tap the Candid link it prints, on any device, and sign in with Ubuntu One.
  4. Run the `gh secret set` command it then prints, then delete the local copy (`shred -u`).

craft-store prints the login URL itself and also tries to open it through Python's `webbrowser`,
which honours $BROWSER; point $BROWSER at a stand-in script to capture the URL instead of opening
a tab. The helper never prints the credential: it writes it to <out-file> with mode 0600. The file
is opened before the login, so an unwritable path fails before you tap the link.

The credential is scoped to the zwave-js-ui snap (W-4 D11): a leaked copy can manage only this
package. `--unscoped` mints the form verified against the live gateway on 2026-10-25 (same
permissions, no package scope): the fallback if the gateway refuses the scoped one for track
creation: if ensure-track fails with 401/403 after a rotation, re-mint with
`store-gateway-login.py --unscoped <out-file>` and set the secret again.
"""

import dataclasses
import os
import shlex
import sys

from craft_store import StoreClient, attenuations, endpoints

GATEWAY = "https://api.charmhub.io"
STORAGE = "https://storage.snapcraftcontent.com"
PERMISSIONS = [attenuations.PACKAGE_MANAGE, attenuations.PACKAGE_VIEW]
DESCRIPTION = "zwave-js-ui CI: create version tracks"
TTL_SECONDS = 365 * 24 * 3600
# craft-store's CHARMHUB endpoints accept only charm/bundle package types and refuse "snap" locally,
# before any request (W-4 decision 5). Widen a copy: same URLs, CHARMHUB itself untouched.
ENDPOINTS = dataclasses.replace(
    endpoints.CHARMHUB, valid_package_types=[*endpoints.CHARMHUB.valid_package_types, "snap"]
)
PACKAGES = [endpoints.Package(package_name="zwave-js-ui", package_type="snap")]
SECRET = "SNAPCRAFT_GATEWAY_CREDENTIALS"
REPO = "giaever-online-iot/zwave-js-ui"


def login(unscoped: bool = False) -> str:
    """Run the interactive Candid login; returns the base64 credential blob."""
    client = StoreClient(
        base_url=GATEWAY,
        storage_base_url=STORAGE,
        endpoints=ENDPOINTS,
        application_name="zwave-js-ui-ci",
        user_agent="zwave-js-ui-ci/1.0",
        ephemeral=True,  # nothing goes to the system keyring
    )
    kwargs = {"permissions": PERMISSIONS, "description": DESCRIPTION, "ttl": TTL_SECONDS}
    if not unscoped:
        kwargs["packages"] = PACKAGES
    return client.login(**kwargs)


def open_credential(path: str):
    """Open the credential file for writing, owner-only and truncated; the caller writes the blob."""
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.fchmod(fd, 0o600)  # the mode above only applies when the file is created
    except OSError:
        os.close(fd)
        raise
    return os.fdopen(fd, "w")


def main(argv: list[str]) -> int:
    args = argv[1:]
    unscoped = args[:1] == ["--unscoped"]
    if unscoped:
        args = args[1:]
    if len(args) != 1 or args[0].startswith("-"):
        print("usage: store-gateway-login.py [--unscoped] <out-file>", file=sys.stderr)
        return 2
    path = args[0]
    try:
        out = open_credential(path)  # before the login: a bad path must not cost a tap
    except OSError as exc:
        print(f"store-gateway-login.py: cannot write {path}: {exc.strerror}", file=sys.stderr)
        return 1
    with out:  # a failed login leaves this file empty, which is harmless
        print("Starting the Candid login; craft-store prints the URL to open (tap it on your phone and sign in with Ubuntu One).", flush=True)
        out.write(login(unscoped=unscoped))
    print(f"Credential written to {path} (0600; valid 365 days). Set the repo secret with:")
    print(f"  gh secret set {SECRET} --repo {REPO} < {shlex.quote(path)}")
    print(f"Then delete the local copy: shred -u {shlex.quote(path)}")
    if not unscoped:
        print(
            "If ensure-track later fails with 401/403 (the gateway refused the snap scope), re-mint with: "
            f"store-gateway-login.py --unscoped {shlex.quote(path)} and set the secret again"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
