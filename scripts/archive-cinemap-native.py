#!/usr/bin/env python3
"""Archive and stream-verify the signed native inspection app within disk_guard."""
import argparse
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import stat
import subprocess
import zipfile
import hashlib
import disk_guard
from package_inventory import inventory, sha

parser = argparse.ArgumentParser()
parser.add_argument("--output", type=Path, required=True)
args = parser.parse_args()
out = args.output.resolve()
app = out / "ClipSlots.app"
package = json.loads((out / "native-package.json").read_text())
assert inventory(app) == package["inventory"], "Signed app changed after verified assembly"
info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
archive_path = out / ("ClipSlots-" + info["CFBundleShortVersionString"] + "-Cinemap-macOS-arm64.zip")
assert not archive_path.exists(), "Preserve previous archive evidence"
documents = [
    "README.md", "检查指南.md", "验证报告.md",
    "native-package.json", "host-regression.json",
    "scene-regression-summary.json", "native-scene-regression.json",
    "media-coverage.json", "native-ui-validation.json",
    "build-validation.json", "来源证据.json", "模板覆盖表.md",
    "resource-optimization.json", "previous-version-scene-summary.json",
    "preview-timing-validation.json",
    "haveli-position-validation.json", "catalog-restore-validation.json", "体积优化说明.md",
]
assert all((out / name).is_file() for name in documents), "Include completed inspection evidence"
evidence_files = sorted(p for p in (out / "evidence").rglob("*") if p.is_file()) if (out / "evidence").exists() else []
assert all(not p.is_symlink() for p in evidence_files)
document_inventory = {name: {"bytes": (out / name).stat().st_size, "sha256": sha(out / name)}
                      for name in documents}
document_inventory.update({p.relative_to(out).as_posix(): {"bytes": p.stat().st_size, "sha256": sha(p)}
                           for p in evidence_files})
disk_guard.check_space("Archive native Cinemap inspection", reserve_gib=package["appBytes"]/1024**3, volume=out)
subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
with zipfile.ZipFile(archive_path, "x", zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
    for relative, row in package["inventory"].items():
        assert row["kind"] == "file", "Native bundle must have regular files"
        archive.write(app / relative, "ClipSlots.app/" + relative)
    for name in document_inventory:
        archive.write(out / name, name)
checks = []
with zipfile.ZipFile(archive_path) as archive:
    entries = archive.namelist()
    assert len(entries) == len(set(entries))
    assert all(not PurePosixPath(n).is_absolute() and ".." not in PurePosixPath(n).parts for n in entries)
    checks.append("Unique relative archive paths")
    assert set(entries) == set(document_inventory) | {"ClipSlots.app/" + n for n in package["inventory"]}
    checks.append("Complete signed app inventory, with no runtime project data")
    for relative, row in package["inventory"].items():
        name = "ClipSlots.app/" + relative
        metadata = archive.getinfo(name)
        digest = hashlib.sha256()
        with archive.open(name) as stream:
            for block in iter(lambda: stream.read(4*1024*1024), b""):
                digest.update(block)
        assert metadata.file_size == row["bytes"] and digest.hexdigest() == row["sha256"], name
        if os.access(app / relative, os.X_OK):
            assert stat.S_IMODE(metadata.external_attr >> 16) & 0o111, name
    checks.append("Every archived app file matches the signed source bundle byte for byte")
    checks.append("Native executable permissions retained")
    for name, row in document_inventory.items():
        digest = hashlib.sha256()
        with archive.open(name) as stream:
            for block in iter(lambda: stream.read(4*1024*1024), b""):
                digest.update(block)
        assert archive.getinfo(name).file_size == row["bytes"] and digest.hexdigest() == row["sha256"], name
    checks.append("Inspection instructions and observed validation evidence are complete")
    assert plistlib.loads(archive.read("ClipSlots.app/Contents/Info.plist")) == info
    checks.append("Archived version and build match the app")
digest = sha(archive_path)
archive_path.with_suffix(".zip.sha256").write_text(digest + "  " + archive_path.name + "\n")
report = {"version": package["version"], "build": package["build"], "archive": archive_path.name,
          "bytes": archive_path.stat().st_size, "sha256": digest, "checks": checks,
          "failed": 0, "signedBundleVerified": True, "appFilesVerified": len(package["inventory"]),
          "inspectionFilesVerified": len(document_inventory),
          "method": "Archive streamed and hashed without a second large app extraction",
          "installed": False, "published": False}
(out / "native-archive-validation.json").write_text(json.dumps(report, indent=2) + "\n")
print(json.dumps(report, indent=2))
