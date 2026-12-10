#!/usr/bin/env python3
"""Look up an iOS build in App Store Connect (.github/workflows/ios-testflight.yml).

    asc-build.py app-id --bundle-id ID
        Print the App Store Connect app id of exactly that bundle id.
    asc-build.py absent --bundle-id ID --version 1.1.1 --build 145
        Exit 1 if that version and build number were already uploaded, or if
        the version's TestFlight train is closed: App Store Connect refuses new
        builds of a version once that version, or a higher one, was approved
        for the App Store.
    asc-build.py wait --bundle-id ID --version 1.1.1 --build 145 [--timeout 1200]
        Wait until the build shows up and print its processing state; exit 1 on
        timeout or if Apple marks it INVALID. Transient API errors are retried.
        altool's exit code is not trusted on its own (Xcode 26).

Credentials come from the environment: ASC_KEY_ID, ASC_ISSUER_ID and
ASC_API_KEY_P8 (base64 of AuthKey_<ASC_KEY_ID>.p8). Needs PyJWT with
cryptography. `--version` is CFBundleShortVersionString and `--build` is
CFBundleVersion, i.e. the two halves of the app/pubspec.yaml version.
"""

import argparse
import base64
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt

API = "https://api.appstoreconnect.apple.com"


def token():
    key = base64.b64decode(os.environ["ASC_API_KEY_P8"]).decode()
    now = int(time.time())
    return jwt.encode(
        {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"},
        key,
        algorithm="ES256",
        headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"},
    )


class TransientError(Exception):
    """A network error or 5xx/429 from App Store Connect: worth retrying."""


def get(path, **query):
    url = f"{API}{path}?{urllib.parse.urlencode(query)}"
    req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token()}"})
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return json.load(resp)
    except urllib.error.HTTPError as err:
        detail = f"App Store Connect API {err.code} for {path}: {err.read().decode(errors='replace')[:300]}"
        if err.code >= 500 or err.code == 429:
            raise TransientError(detail) from err
        sys.exit(detail)
    except (urllib.error.URLError, TimeoutError) as err:
        raise TransientError(f"App Store Connect API unreachable for {path}: {err}") from err


def app_id(bundle_id):
    apps = get("/v1/apps", **{"filter[bundleId]": bundle_id, "fields[apps]": "bundleId"})["data"]
    # The filter is not guaranteed to be an exact match: check it ourselves.
    exact = [a for a in apps if a["attributes"]["bundleId"] == bundle_id]
    if len(exact) != 1:
        sys.exit(f"Expected one App Store Connect app with bundle id {bundle_id}, found {len(exact)}")
    return exact[0]["id"]


def find_build(app, version, build):
    data = get(
        "/v1/builds",
        **{
            "filter[app]": app,
            "filter[version]": build,
            "filter[preReleaseVersion.version]": version,
            "fields[builds]": "version,processingState,uploadedDate",
            "limit": 1,
        },
    )["data"]
    return data[0]["attributes"] if data else None


# appVersionState values of an App Store version that Apple has approved.
APPROVED = {
    "ACCEPTED",
    "PENDING_APPLE_RELEASE",
    "PENDING_DEVELOPER_RELEASE",
    "PROCESSING_FOR_DISTRIBUTION",
    "READY_FOR_DISTRIBUTION",
    "REPLACED_WITH_NEW_VERSION",
}


def version_key(text):
    """1.0 -> (1, 0, 0); missing parts count as 0, as Apple compares them."""
    parts = [int(p) for p in text.split(".")]
    return tuple(parts + [0] * (3 - len(parts)))


def highest_approved(app):
    """The highest App Store version string Apple has approved, or None."""
    data = get(
        f"/v1/apps/{app}/appStoreVersions",
        **{"filter[platform]": "IOS", "fields[appStoreVersions]": "versionString,appVersionState", "limit": 200},
    )["data"]
    approved = [v["attributes"]["versionString"] for v in data if v["attributes"].get("appVersionState") in APPROVED]
    return max(approved, key=version_key, default=None)


def main():
    try:
        run()
    except TransientError as err:
        sys.exit(str(err))


def run():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["app-id", "absent", "wait"])
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--version")
    parser.add_argument("--build")
    parser.add_argument("--timeout", type=int, default=1200)
    args = parser.parse_args()

    app = app_id(args.bundle_id)
    if args.command == "app-id":
        print(app)
        return
    if not (args.version and args.build):
        parser.error("--version and --build are required")
    label = f"{args.bundle_id} {args.version} ({args.build})"

    if args.command == "absent":
        if find_build(app, args.version, args.build):
            sys.exit(f"{label} is already in App Store Connect. Raise the +N in app/pubspec.yaml through a PR, then run again.")
        approved = highest_approved(app)
        if approved and version_key(approved) >= version_key(args.version):
            sys.exit(
                f"Version {args.version} is closed for new builds: the App Store already approved {approved}. "
                "Raise the version in app/pubspec.yaml (e.g. the patch number) through a PR, then run again."
            )
        print(f"OK: {label} has not been uploaded yet")
        return

    deadline = time.time() + args.timeout
    while True:
        try:
            found = find_build(app, args.version, args.build)
        except TransientError as err:
            print(f"retrying: {err}", file=sys.stderr)
            found = None
        if found:
            state = found["processingState"]
            if state == "INVALID":
                sys.exit(f"{label} reached App Store Connect but Apple marked it INVALID: check the email from App Store Connect")
            print(f"OK: {label} is in App Store Connect, processing state {state}")
            return
        if time.time() > deadline:
            sys.exit(f"{label} did not appear in App Store Connect within {args.timeout}s: the upload most likely failed")
        time.sleep(30)


if __name__ == "__main__":
    main()
