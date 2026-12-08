#!/usr/bin/env python3
"""Check source archives and run the extracted original filesystem host.

Original resource bytes are streamed from both ZIPs and verified individually.
To remain within the task disk quota, the extracted host uses a read-only
symlink to the already verified, identical original www tree.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import subprocess
import tempfile
import zipfile
import disk_guard

repo = Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser()
parser.add_argument("--output", type=Path,
                    default=repo / "deliverables/cinemap-original-21711401")
parser.add_argument("--temp", type=Path, required=True)
args = parser.parse_args()
out = args.output.resolve()
disk_guard.check_space("Verify original Cinemap archives", reserve_gib=0.01, volume=args.temp)
module = repo / "Sources/ClipSlotsKit/Resources/CinemapOriginal"
checks = []


def check(label, condition):
    if not condition:
        raise SystemExit("FAIL: " + label)
    checks.append(label)


def digest(stream):
    result = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        result.update(chunk)
    return result.hexdigest()


def sha_file(path):
    with path.open("rb") as stream:
        return digest(stream)


manifest = json.loads((out / "source-manifest.json").read_text())
original = json.loads((module / "manifest.json").read_text())
archives = ["ClipSlots-Cinemap-Original-Source.zip", "Cinemap-Original-Standalone.zip"]
required_docs = ["README.md", "功能逻辑说明.md", "模板覆盖表.md", "验证报告.md",
                 "模块索引.json", "来源证据.json", "host-regression.json",
                 "native-regression.json"]
for name in archives:
    path = out / name
    check(name + " SHA256", path.with_suffix(".zip.sha256").read_text().split()[0] == sha_file(path))
    with zipfile.ZipFile(path) as archive:
        check(name + " CRC", archive.testzip() is None)
        names = archive.namelist()
        check(name + " unique safe paths", len(names) == len(set(names)) and all(
            not PurePosixPath(n).is_absolute() and ".." not in PurePosixPath(n).parts for n in names))
        forbidden = {".git", ".build", "node_modules", "__pycache__", ".local-data",
                     "credentials.json", "token.json", "secrets.json", "projects.json", "Rejected-DIY"}
        check(name + " excludes private/runtime/DIY files", all(
            not any(p in forbidden or p.startswith(".env") for p in PurePosixPath(n).parts)
            for n in names))
        is_source = name.startswith("ClipSlots")
        docs_prefix = ("ClipSlots-Cinemap/deliverables/" + out.name + "/"
                       if is_source else "Cinemap-Original/docs/")
        check(name + " required documentation", all(docs_prefix + n in names for n in required_docs))
        prefix = ("ClipSlots-Cinemap/Sources/ClipSlotsKit/Resources/CinemapOriginal/"
                  if is_source else "Cinemap-Original/")
        for item in original:
            resource = prefix + "www/" + item["relative"]
            with archive.open(resource) as stream:
                check(name + " original " + item["path"],
                      archive.getinfo(resource).file_size == item["bytes"] and digest(stream) == item["sha256"])
        if is_source:
            for item in manifest:
                entry = "ClipSlots-Cinemap/" + item["path"]
                with archive.open(entry) as stream:
                    check("source archive " + item["path"],
                          archive.getinfo(entry).file_size == item["bytes"] and digest(stream) == item["sha256"])
                check("current source " + item["path"], sha_file(repo / item["path"]) == item["sha256"])
            info = plistlib.loads(archive.read("ClipSlots-Cinemap/Info.plist"))
            check("visible source version", all(
                info[k] == plistlib.loads((repo / "Info.plist").read_bytes())[k]
                for k in ["CFBundleShortVersionString", "CFBundleVersion"]))

with tempfile.TemporaryDirectory(prefix="original-package-check-", dir=args.temp) as directory:
    with zipfile.ZipFile(out / archives[1]) as archive:
        for entry in archive.namelist():
            if not entry.startswith("Cinemap-Original/www/") and not entry.startswith("Cinemap-Original/docs/"):
                archive.extract(entry, directory)
    extracted = Path(directory) / "Cinemap-Original"
    (extracted / "www").symlink_to(module / "www", target_is_directory=True)
    result = subprocess.run(["node", "tests/host.test.mjs"], cwd=extracted, check=True,
                            capture_output=True, text=True,
                            env={**os.environ, "CLIPSLOTS_TEST_DIR": str(args.temp)})
    host_result = json.loads(result.stdout)
    check("extracted host tests", host_result["failed"] == 0 and host_result["originalFiles"] == len(original))

report = {
    "checks_passed": len(checks), "checks_failed": 0, "source_manifest_files": len(manifest),
    "original_files_per_archive": len(original), "extracted_host": host_result,
    "verification_method": "ZIP bytes streamed and hashed; extracted host/tests reuse identical read-only www tree",
    "full_source_rebuild_from_archive": False,
    "archive_sha256": {name: sha_file(out / name) for name in archives},
    "original_backend_reproduced": False, "pixel_equivalence_verified": False,
    "production_installation": False,
}
(out / "packaging-regression.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
print(json.dumps(report, ensure_ascii=False, indent=2))
