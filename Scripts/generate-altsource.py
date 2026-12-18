#!/usr/bin/env python3
"""Generate a single clean AltStore-compatible source JSON for Vela.ipa."""

import argparse
import datetime
import hashlib
import json
import pathlib
import plistlib
import sys
import zipfile


def read_ipa_metadata(ipa_path: pathlib.Path) -> tuple[str, str, str, int, str]:
    if not ipa_path.exists() or ipa_path.stat().st_size == 0:
        raise FileNotFoundError(f"IPA missing or empty: {ipa_path}")
    size = ipa_path.stat().st_size
    digest = hashlib.sha256()
    with ipa_path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(chunk)
    with zipfile.ZipFile(ipa_path, "r") as zf:
        info = plistlib.loads(zf.read("Payload/Vela.app/Info.plist"))
    bundle_id = str(info["CFBundleIdentifier"])
    short_version = str(info["CFBundleShortVersionString"])
    build_version = str(info["CFBundleVersion"])
    return bundle_id, short_version, build_version, size, digest.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--ipa", required=True)
    parser.add_argument("--download-url", required=True)
    parser.add_argument("--icon-url", required=True)
    parser.add_argument("--channel", choices=("nightly", "stable"), default="nightly")
    parser.add_argument("--notes", default="Automated Vela release build.")
    parser.add_argument("--output", required=True)
    args = parser.parse_args()

    ipa_path = pathlib.Path(args.ipa)
    bundle_id, short_version, build_version, size, sha256 = read_ipa_metadata(ipa_path)
    now_iso = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    feed = {
        "name": "Vela" if args.channel == "stable" else "Vela Nightly",
        "identifier": "app.vela.source.stable" if args.channel == "stable" else "app.vela.source.nightly",
        "subtitle": "Universal iOS & iPadOS 27 signing and app management.",
        "apps": [
            {
                "name": "Vela",
                "bundleIdentifier": bundle_id,
                "developerName": "Vela Contributors",
                "subtitle": "Install, run in Vela, or sign & export with clarity.",
                "localizedDescription": (
                    "Vela is a native iOS and iPadOS 27 signing and app management app "
                    "with smart certificate diagnostics, atomic slot planning, multi-account "
                    "storefront browsing, named guest containers, and offline-first contextual help."
                ),
                "iconURL": args.icon_url,
                "tintColor": "#333338",
                "versions": [
                    {
                        "version": short_version,
                        "buildVersion": build_version,
                        "date": now_iso,
                        "localizedDescription": args.notes,
                        "downloadURL": args.download_url,
                        "size": size,
                        "sha256": sha256,
                        "minOSVersion": "27.0",
                    }
                ],
                "appPermissions": {
                    "entitlements": [
                        "com.apple.developer.kernel.increased-memory-limit",
                        "com.apple.security.application-groups",
                        "get-task-allow",
                        "keychain-access-groups",
                    ],
                    "privacy": {},
                },
            }
        ],
        "news": [],
    }

    out_path = pathlib.Path(args.output)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(feed, indent=2) + "\n", encoding="utf-8")
    print(f"GENERATED: {out_path} ({bundle_id} {short_version} build {build_version}, {size} bytes, sha256={sha256[:12]}...)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
