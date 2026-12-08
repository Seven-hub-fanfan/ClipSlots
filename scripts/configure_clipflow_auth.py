#!/usr/bin/env python3
"""Install optional public Auth connection settings into an unsigned app plist."""

import argparse
import os
import plistlib
import re
import uuid
from pathlib import Path
from urllib.parse import urlsplit


def is_https_origin(url):
    try:
        parsed = urlsplit(url)
        return bool(
            re.fullmatch(r"https://[A-Za-z0-9.-]+/?", url)
            and parsed.hostname
            and "." in parsed.hostname
        )
    except ValueError:
        return False


def account_settings():
    url = os.environ.get("CLIPFLOW_AUTH_URL", "")
    key = os.environ.get("CLIPFLOW_AUTH_PUBLISHABLE_KEY", "")
    website = os.environ.get("CLIPFLOW_AUTH_WEBSITE_URL", "")
    client = os.environ.get("CLIPFLOW_AUTH_DESKTOP_CLIENT_ID", "")
    if not any((url, key, website, client)):
        return {}
    try:
        client_id = str(uuid.UUID(client))
    except ValueError:
        client_id = ""
    if not is_https_origin(url) or not is_https_origin(website) or not client_id or not re.fullmatch(
        r"sb_publishable_[A-Za-z0-9_-]+", key
    ):
        raise SystemExit(
            "Set CLIPFLOW_AUTH_URL and CLIPFLOW_AUTH_WEBSITE_URL to HTTPS origins, "
            "CLIPFLOW_AUTH_PUBLISHABLE_KEY to the public key and CLIPFLOW_AUTH_DESKTOP_CLIENT_ID to the public OAuth client UUID."
        )
    return {"ClipFlowAuthURL": url.rstrip("/"), "ClipFlowAuthPublishableKey": key,
            "ClipFlowAuthWebsiteURL": website.rstrip("/"), "ClipFlowAuthDesktopClientID": client_id}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("--check", action="store_true")
    target.add_argument("--plist", type=Path)
    args = parser.parse_args()
    values = account_settings()
    if args.plist and values:
        plist = plistlib.loads(args.plist.read_bytes())
        plist.update(values)
        args.plist.write_bytes(plistlib.dumps(plist, sort_keys=False))


if __name__ == "__main__":
    main()
