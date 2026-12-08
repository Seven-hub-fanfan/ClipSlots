#!/usr/bin/env python3
"""Set the stable release identity in a copied bundle before code signing."""
import argparse
import plistlib
import re
from pathlib import Path


def stable_identity(owner, version, build):
    if not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?", owner):
        raise ValueError("A valid GitHub owner is required.")
    if not re.fullmatch(r"[0-9]+\.[0-9]+(?:\.[0-9]+)?", version):
        raise ValueError("Provide a numeric app version, without the GitHub tag's v prefix.")
    if not re.fullmatch(r"[1-9][0-9]*", build):
        raise ValueError("Provide a positive numeric build number.")
    return {
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "ClipFlowReleaseChannel": "stable",
        "ClipFlowUpdateRepository": owner + "/ClipFlow",
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--owner", required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--plist", type=Path, required=True)
    args = parser.parse_args()
    source = Path(__file__).resolve().parent.parent / "Info.plist"
    target = args.plist.resolve(strict=True)
    if target == source or Path("/Applications") in target.parents or target.name != "Info.plist" or target.parent.name != "Contents":
        parser.error("Use the pre-signing App bundle's Contents/Info.plist.")
    try:
        identity = stable_identity(args.owner, args.version, args.build)
        info = plistlib.loads(target.read_bytes())
        if info.get("CFBundleIdentifier") != "com.clipslots.app":
            raise ValueError("The input must belong to ClipFlow.")
        info.update(identity)
        target.write_bytes(plistlib.dumps(info, sort_keys=False))
    except ValueError as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
