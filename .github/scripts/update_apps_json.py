#!/usr/bin/env python3
"""Update BariStore / AltStore apps.json after a new AfterShock iOS release."""

import argparse
import hashlib
import json
import os
import re
import sys
from typing import Any, Dict, List, Tuple


def parse_version_key(entry: Dict[str, Any]) -> Tuple[Tuple[int, ...], int, str]:
    """Return a sort key ordering highest semantic version, buildVersion, and date first."""
    raw_version = str(entry.get("version", "0"))
    parts = [int(p) for p in re.findall(r"\d+", raw_version)]
    if not parts:
        parts = [0]
    # Pad to at least 4 components so e.g. 1.6 and 1.6.0 compare cleanly
    while len(parts) < 4:
        parts.append(0)

    raw_build = str(entry.get("buildVersion", "0"))
    build_nums = re.findall(r"\d+", raw_build)
    build_int = int(build_nums[0]) if build_nums else 0

    date_str = str(entry.get("date", ""))
    return (tuple(parts), build_int, date_str)


def compute_file_metadata(ipa_path: str) -> Tuple[int, str]:
    """Compute file size in bytes and SHA-256 hex digest for the IPA file."""
    sha256 = hashlib.sha256()
    size = 0
    with open(ipa_path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            size += len(chunk)
            sha256.update(chunk)
    return size, sha256.hexdigest()


def build_news_caption(version: str, build_version: str, release_notes: str) -> str:
    """Build a concise BariStore news caption from GitHub release notes."""
    highlights: List[str] = []
    in_changes = False
    for raw_line in release_notes.splitlines():
        line = raw_line.strip()
        if line.lower().startswith("## what's changed"):
            in_changes = True
            continue
        if in_changes and line.startswith("## "):
            break
        if in_changes and (line.startswith("* ") or line.startswith("- ")):
            item = line[2:].strip()
            # Remove trailing " by @user in https://..." attribution from GitHub auto-notes
            item = re.sub(r"\s+by\s+@\S+\s+in\s+https?://\S+\s*$", "", item)
            # Remove redundant leading version prefix like "v1.6: " or "1.6: "
            item = re.sub(r"^v?\d+(?:\.\d+)*\s*[:\-–—]\s*", "", item, flags=re.IGNORECASE)
            if item and "apps.json news" not in item.lower():
                highlights.append(item)

    if highlights:
        caption = "; ".join(highlights)
        if len(caption) > 260:
            caption = caption[:257].rstrip(" ;,.") + "..."
        return caption

    return f"AfterShock iOS {version} (build {build_version}) is now available on GitHub Releases."


def update_apps_json(
    apps_json_path: str,
    version: str,
    build_version: str,
    download_url: str,
    ipa_size: int,
    ipa_sha256: str,
    now_iso: str,
    release_notes: str,
    min_os_version: str = "12.0",
) -> bool:
    """Update apps.json in place. Returns True if file contents changed."""
    with open(apps_json_path, "r", encoding="utf-8") as fh:
        original_text = fh.read()

    data = json.loads(original_text)
    if not data.get("apps"):
        raise ValueError("apps.json has no entries in 'apps'")

    entry = {
        "version": version,
        "buildVersion": build_version or "1",
        "date": now_iso,
        "localizedDescription": release_notes.strip() or f"AfterShock iOS {version}",
        "downloadURL": download_url,
        "size": int(ipa_size),
        "sha256": ipa_sha256,
        "minOSVersion": min_os_version or "12.0",
    }

    app = data["apps"][0]
    existing_versions = [
        v for v in app.get("versions", []) if str(v.get("version")) != version
    ]
    existing_versions.append(entry)
    existing_versions.sort(key=parse_version_key, reverse=True)

    app["versions"] = existing_versions

    other_channels = [
        ch
        for ch in app.get("releaseChannels", [])
        if isinstance(ch, dict) and ch.get("track") != "stable"
    ]
    app["releaseChannels"] = [{"track": "stable", "releases": existing_versions}] + other_channels

    # Ensure a BariStore news item exists for this version without overwriting custom announcements
    news = data.get("news")
    if not isinstance(news, list):
        news = []
    news_identifier = f"aftershock-ios-{version}"
    if not any(
        isinstance(item, dict) and str(item.get("identifier", "")).lower() == news_identifier.lower()
        for item in news
    ):
        news.insert(
            0,
            {
                "title": f"AfterShock iOS {version} Released",
                "identifier": news_identifier,
                "caption": build_news_caption(version, build_version, release_notes),
                "date": now_iso,
                "tintColor": app.get("tintColor", "15337F"),
                "appID": app.get("bundleIdentifier", "com.asvcorp.Aftershock"),
                "notify": True,
            },
        )
        data["news"] = news

    updated_text = json.dumps(data, indent=2, ensure_ascii=False) + "\n"
    if updated_text == original_text:
        return False

    with open(apps_json_path, "w", encoding="utf-8") as fh:
        fh.write(updated_text)
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description="Update apps.json with the latest release metadata.")
    parser.add_argument("--apps-json", default="apps.json", help="Path to apps.json")
    parser.add_argument("--version", required=True, help="CFBundleShortVersionString (e.g. 1.6)")
    parser.add_argument("--build-version", default="1", help="CFBundleVersion (e.g. 8)")
    parser.add_argument("--download-url", required=True, help="Direct download URL to the .ipa")
    parser.add_argument("--ipa-path", help="Optional path to .ipa file to compute size and sha256")
    parser.add_argument("--size", type=int, help="IPA size in bytes (optional if --ipa-path is set)")
    parser.add_argument("--sha256", help="IPA SHA-256 hex digest (optional if --ipa-path is set)")
    parser.add_argument("--date", required=True, help="ISO-8601 UTC timestamp")
    parser.add_argument("--min-os-version", default="12.0", help="Minimum iOS version")
    parser.add_argument("--release-notes-file", help="Path to file containing release notes")
    parser.add_argument("--release-notes", default="", help="Release notes text")
    args = parser.parse_args()

    ipa_size = args.size
    ipa_sha256 = args.sha256
    if args.ipa_path:
        computed_size, computed_sha256 = compute_file_metadata(args.ipa_path)
        ipa_size = ipa_size if ipa_size is not None else computed_size
        ipa_sha256 = ipa_sha256 or computed_sha256

    if ipa_size is None or not ipa_sha256:
        parser.error("Provide either --ipa-path or both --size and --sha256")

    release_notes = args.release_notes
    if args.release_notes_file and os.path.exists(args.release_notes_file):
        with open(args.release_notes_file, "r", encoding="utf-8") as fh:
            release_notes = fh.read()

    changed = update_apps_json(
        apps_json_path=args.apps_json,
        version=args.version,
        build_version=args.build_version,
        download_url=args.download_url,
        ipa_size=ipa_size,
        ipa_sha256=ipa_sha256,
        now_iso=args.date,
        release_notes=release_notes,
        min_os_version=args.min_os_version,
    )
    print(f"apps.json {'updated' if changed else 'unchanged'} for v{args.version} (build {args.build_version})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
