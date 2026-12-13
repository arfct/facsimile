#!/usr/bin/env python3
"""Prints the highest build number App Store Connect holds for an app.

    scripts/asc-latest-build.py <bundle id>

App Store Connect takes a build only when its number is higher than every
earlier upload of the same version. This reads every version's builds, not
only the current one (the first TestFlight builds, 1 to 3, are version 1.0;
the project now says 0.1), so the numbers rise across versions as Play's do.
scripts/release.sh stops unless the new build is higher than what this
prints. Prints 0 when the app has no builds. Each part of a number is
compared as a number (22.3 is above 22, below 23).

Reads the App Store Connect API key from ASC_KEY_JSON, default
~/.appstoreconnect/fastlane_api_key.json (fastlane's format: key_id,
issuer_id, key). Standard library and the openssl command only.
"""
import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com"


def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def der_to_raw(der: bytes) -> bytes:
    """ES256 wants r||s, 32 bytes each; openssl signs in DER."""
    assert der[0] == 0x30
    i = 2 if der[1] < 0x80 else 2 + (der[1] & 0x7F)
    out = b""
    for _ in range(2):
        assert der[i] == 0x02
        n = der[i + 1]
        out += der[i + 2:i + 2 + n].lstrip(b"\0").rjust(32, b"\0")
        i += 2 + n
    return out


def token(key: dict) -> str:
    header = {"alg": "ES256", "kid": key["key_id"], "typ": "JWT"}
    now = int(time.time())
    claims = {"iss": key["issuer_id"], "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}
    signing = f"{b64(json.dumps(header).encode())}.{b64(json.dumps(claims).encode())}"
    with tempfile.NamedTemporaryFile("w", suffix=".p8") as f:
        os.chmod(f.name, 0o600)
        f.write(key["key"])
        f.flush()
        der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", f.name],
                             input=signing.encode(), capture_output=True, check=True).stdout
    return f"{signing}.{b64(der_to_raw(der))}"


def get(url: str, auth: str) -> dict:
    req = urllib.request.Request(url, headers={"Authorization": f"Bearer {auth}"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def parts(number: str) -> tuple:
    return tuple(int(p) for p in number.split("."))


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit("usage: asc-latest-build.py <bundle id>")
    bundle_id = sys.argv[1]
    path = os.environ.get("ASC_KEY_JSON", os.path.expanduser("~/.appstoreconnect/fastlane_api_key.json"))
    with open(path) as f:
        auth = token(json.load(f))
    apps = get(f"{API}/v1/apps?" + urllib.parse.urlencode({"filter[bundleId]": bundle_id}), auth)["data"]
    app = next((a for a in apps if a["attributes"]["bundleId"] == bundle_id), None)
    if app is None:
        sys.exit(f"error: no app with bundle id {bundle_id} in App Store Connect")
    url = f"{API}/v1/builds?" + urllib.parse.urlencode({
        "filter[app]": app["id"],
        "fields[builds]": "version",
        "limit": "200",
    })
    numbers = []
    while url:
        page = get(url, auth)
        numbers += [b["attributes"]["version"] for b in page["data"]]
        url = page.get("links", {}).get("next")
    print(max(numbers, key=parts) if numbers else "0")


if __name__ == "__main__":
    main()
