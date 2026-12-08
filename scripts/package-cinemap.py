#!/usr/bin/env python3
"""Package the recovered original client and the current complete Swift source.

This script creates source archives only. It does not build, install, publish,
or package the rejected DIY client or a production user-data directory.
Run through disk_guard.py with all task output roots registered.
"""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import zipfile
import disk_guard

repo = Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser()
parser.add_argument("--output", type=Path,
                    default=repo / "deliverables/cinemap-original-21711401")
args = parser.parse_args()
out = args.output.resolve()
if not out.is_dir():
    raise SystemExit("Create and review the delivery documentation directory first.")
module = repo / "Sources/ClipSlotsKit/Resources/CinemapOriginal"
original = json.loads((module / "manifest.json").read_text())
disk_guard.check_space("Package original Cinemap source",
                       reserve_gib=2 * sum(r["bytes"] for r in original) / 1024**3 + 0.12,
                       volume=out)
info = plistlib.loads((repo / "Info.plist").read_bytes())
for required in ["README.md", "功能逻辑说明.md", "模板覆盖表.md", "验证报告.md",
                 "模块索引.json", "来源证据.json", "host-regression.json",
                 "native-regression.json"]:
    if not (out / required).is_file():
        raise SystemExit(f"Missing final delivery evidence: {required}")


def sha_file(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def safe_files(root):
    excluded = {".git", ".build", "__pycache__", "node_modules", ".DS_Store", ".local-data"}
    for path in sorted(root.rglob("*")):
        relative = path.relative_to(root)
        if any(part in excluded or part.startswith(".env") for part in relative.parts):
            continue
        if path.is_symlink() or not path.is_file():
            continue
        if path.name in {"credentials.json", "token.json", "secrets.json", "projects.json"}:
            raise SystemExit(f"Refusing potential private/runtime file: {path}")
        # This launcher belongs only to the retired DIY preview app.
        if path == repo / "scripts/cinemap-launcher.c":
            continue
        yield path, relative


def evidence_files():
    return sorted(path for path in out.iterdir()
                  if path.is_file() and path.suffix in {".md", ".png", ".json"}
                  and path.name not in {"package.json", "packaging-regression.json",
                                        "source-manifest.json"})


manifest = []
source_zip = out / "ClipSlots-Cinemap-Original-Source.zip"
with zipfile.ZipFile(source_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
    for folder in ["Sources", "Tests", "scripts", "skills", "assets"]:
        for path, relative in safe_files(repo / folder):
            name = Path(folder) / relative
            archive.write(path, str(Path("ClipSlots-Cinemap") / name))
            manifest.append({"path": str(name), "bytes": path.stat().st_size,
                             "sha256": sha_file(path)})
    for name in ["Package.swift", "Info.plist", "agent.md", "README.md"]:
        path = repo / name
        if path.is_file():
            archive.write(path, "ClipSlots-Cinemap/" + name)
            manifest.append({"path": name, "bytes": path.stat().st_size,
                             "sha256": sha_file(path)})
    for path in evidence_files():
        archive.write(path, "ClipSlots-Cinemap/deliverables/" + out.name + "/" + path.name)
    archive.writestr("ClipSlots-Cinemap/source-manifest.json",
                     json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")

standalone_zip = out / "Cinemap-Original-Standalone.zip"
with zipfile.ZipFile(standalone_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
    for path, relative in safe_files(module):
        archive.write(path, str(Path("Cinemap-Original") / relative))
    archive.write(out / "README.md", "Cinemap-Original/README.md")
    for path in evidence_files():
        archive.write(path, "Cinemap-Original/docs/" + path.name)

for path in [source_zip, standalone_zip]:
    path.with_suffix(path.suffix + ".sha256").write_text(sha_file(path) + "  " + path.name + "\n")
(out / "source-manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")
report = {
    "version": info["CFBundleShortVersionString"], "build": info["CFBundleVersion"],
    "source_files": len(manifest), "original_files": len(original),
    "original_bytes": sum(item["bytes"] for item in original),
    "archives": {path.name: {"bytes": path.stat().st_size, "sha256": sha_file(path)}
                 for path in [source_zip, standalone_zip]},
    "includes_current_working_tree": True,
    "contains_private_development_repository": False,
    "original_backend_reproduced": False, "pixel_equivalence_verified": False,
    "production_installation": False, "remote_publication": False,
}
(out / "package.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
print(json.dumps(report, ensure_ascii=False, indent=2))
