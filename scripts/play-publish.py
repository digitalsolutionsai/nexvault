#!/usr/bin/env python3
"""Uploads a NexVault build to Google Play through the Play Developer API.

Auth is keyless: log in with `gcloud auth login`, and the script asks IAM for a one-hour token of the
publishing service account. Your account needs roles/iam.serviceAccountTokenCreator on it, and the
service account needs app permissions in Play Console → Users and permissions. The service account
can't release to production: promote a tested internal release to Production in Play Console.

Usage: scripts/play-publish.py --status        # show the tracks and releases on Play now
       scripts/build-android.sh appbundle
       scripts/play-publish.py --bundle app/build/app/outputs/bundle/release/app-release.aab \\
           --notes-en "Bug fixes." --notes-vi "Sửa lỗi."    # upload and roll out to the internal track
       add --validate to upload into an edit and validate it, then discard it (nothing is published)

The store listing (text, screenshots, graphics) is edited in Play Console from docs/play/.
"""
import argparse
import json
import os
import pathlib
import shutil
import subprocess
import sys
import urllib.error
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
API = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications"
UPLOAD = "https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications"
PACKAGE = "vn.dsai.nexvault"
DEFAULT_SA = "mockgps-publisher@dsai-play-publisher.iam.gserviceaccount.com"  # shared DSAI publisher
MAPPING = ROOT / "app/build/app/outputs/mapping/release/mapping.txt"  # only exists when R8 is on
NOTES_MAX = 500


class ApiError(Exception):
    pass


def call(method, url, token, body=None, data=None, content_type="application/json", timeout=120):
    if body is not None:
        data = json.dumps(body).encode()
    req = urllib.request.Request(url, method=method, data=data,
                                 headers={"Authorization": f"Bearer {token}", "Content-Type": content_type})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        try:
            msg = json.loads(e.read())["error"]["message"]
        except Exception:
            msg = e.reason
        raise ApiError(f"{method} {url.split('/applications/')[-1]} → {e.code}: {msg}") from None


def access_token(service_account):
    gcloud = shutil.which("gcloud") or os.path.expanduser("~/google-cloud-sdk/bin/gcloud")
    try:
        user = subprocess.check_output([gcloud, "auth", "print-access-token"], text=True).strip()
    except subprocess.CalledProcessError:
        sys.exit("gcloud needs a fresh login: run `gcloud auth login`, then try again")
    r = call("POST", f"https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/{service_account}:generateAccessToken",
             user, {"scope": ["https://www.googleapis.com/auth/androidpublisher"], "lifetime": "3600s"})
    return r["accessToken"]


def status(base, token):
    for t in call("GET", f"{base}/tracks", token).get("tracks", []):
        releases = [(r.get("name"), r.get("versionCodes"), r.get("status")) for r in t.get("releases", [])]
        print(f"{t['track']:11}", releases or "-")


def release_bundle(base, token, path, track, notes, mapping):
    print(f"uploading {path} ({path.stat().st_size // 1_000_000} MB)…")
    bundle = call("POST", f"{base.replace(API, UPLOAD)}/bundles?uploadType=media", token,
                  data=path.read_bytes(), content_type="application/octet-stream", timeout=900)
    code = str(bundle["versionCode"])
    if mapping:
        call("POST", f"{base.replace(API, UPLOAD)}/apks/{code}/deobfuscationFiles/proguard?uploadType=media", token,
             data=mapping.read_bytes(), content_type="application/octet-stream", timeout=300)
        print(f"ok  R8 mapping for versionCode {code}")
    release = {"versionCodes": [code], "status": "completed",
               "releaseNotes": [{"language": lang, "text": text} for lang, text in notes.items()]}
    call("PUT", f"{base}/tracks/{track}", token, {"track": track, "releases": [release]})
    print(f"ok  versionCode {code} → {track}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--service-account", default=os.environ.get("PLAY_SERVICE_ACCOUNT", DEFAULT_SA))
    ap.add_argument("--status", action="store_true", help="print the tracks on Play and exit")
    ap.add_argument("--bundle", type=pathlib.Path, help="AAB to upload")
    ap.add_argument("--track", default="internal", choices=["internal", "alpha", "beta"],
                    help="track for --bundle (production is promoted in Play Console)")
    ap.add_argument("--notes-en", default="Bug fixes and improvements.", help="en-US release notes")
    ap.add_argument("--notes-vi", default="Sửa lỗi và cải thiện.", help="vi release notes")
    ap.add_argument("--validate", action="store_true", help="validate the edit, then discard it instead of committing")
    ap.add_argument("--no-review", action="store_true", help="commit with changesNotSentForReview (send from Console later)")
    args = ap.parse_args()

    if not args.status and not args.bundle:
        ap.error("pass --status or --bundle")
    notes = {"en-US": args.notes_en.strip(), "vi": args.notes_vi.strip()}  # listing language codes, not vi-VN
    if args.bundle:
        if not args.bundle.is_file():
            sys.exit(f"no such file: {args.bundle}")
        for lang, text in notes.items():
            if not text or len(text) > NOTES_MAX:
                sys.exit(f"{lang} release notes must be 1–{NOTES_MAX} characters (now {len(text)})")
    mapping = MAPPING if MAPPING.is_file() and args.bundle else None
    if mapping and MAPPING.stat().st_mtime < args.bundle.stat().st_mtime - 3600:
        sys.exit(f"{MAPPING} is older than the bundle; rebuild so the mapping matches")

    token = access_token(args.service_account)
    edit = call("POST", f"{API}/{PACKAGE}/edits", token, {})["id"]
    base = f"{API}/{PACKAGE}/edits/{edit}"
    try:
        if args.status:
            status(base, token)
            return
        release_bundle(base, token, args.bundle, args.track, notes, mapping)
        call("POST", f"{base}:validate", token)
        if args.validate:
            print("edit is valid (discarded, nothing published)")
            return
        query = "?changesNotSentForReview=true" if args.no_review else ""
        call("POST", f"{base}:commit{query}", token)
        print("committed")
        edit = None
    except ApiError as e:
        sys.exit(f"error: {e}")
    finally:
        if edit:
            try:
                call("DELETE", base, token)
            except ApiError:
                pass


if __name__ == "__main__":
    main()
