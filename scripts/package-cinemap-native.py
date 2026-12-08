#!/usr/bin/env python3
"""Assemble the current native local-inspection app without installing it.

Run through disk_guard with every retained task output root. Relocate verified
SwiftPM products/resources instead of retaining another large duplicate.
"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess

import disk_guard
from package_inventory import inventory, sha, validate_tree

repo = Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser()
parser.add_argument("--output", type=Path, required=True)
parser.add_argument("--node", type=Path, required=True)
parser.add_argument("--configuration", choices=["debug", "release"], default="debug")
parser.add_argument("--relocated-gui-sha256", help="Verify the retained GUI before resuming an interrupted relocation")
parser.add_argument("--resume-relocated", action="store_true",
                    help="Continue only the verified stage before copying auxiliary resources or stripping")
parser.add_argument("--resume-stripped", action="store_true",
                    help="Finish signing the retained app after an interrupted stripping stage")
args = parser.parse_args()
out = args.output.resolve()
products = repo / (".build/arm64-apple-macosx/" + args.configuration)
node = args.node.resolve(strict=True)
assert out.is_dir() and node.is_file() and os.access(node, os.X_OK)
app = out / "ClipSlots.app"
assert not (args.resume_relocated and args.resume_stripped)
resumed = args.resume_relocated or args.resume_stripped
tested_gui_hash = args.relocated_gui_sha256 or "461cd0f913e13817aebac5d13fabcb2f5772fbb16f7505bfed4b9313acad4860"
if resumed:
    assert app.is_dir() and not (out / "native-package.json").exists()
    assert set(p.name for p in (app / "Contents").iterdir()) == {"MacOS", "Resources", "Info.plist"}
    expected_executables = {"ClipSlots", "clipslots-cli", "clipslots-mcp"}
    expected_resources = {"ClipSlots_ClipSlotsKit.bundle"}
    if args.resume_stripped:
        expected_executables.add("cinemap-node")
        expected_resources.update({"AppIcon.icns", "skills"})
    assert set(p.name for p in (app / "Contents/MacOS").iterdir()) == expected_executables
    assert set(p.name for p in (app / "Contents/Resources").iterdir()) == expected_resources
    assert not any((products / n).exists() for n in [
        "ClipSlots", "ClipSlotsCLI", "ClipSlotsMCP", "ClipSlots_ClipSlotsKit.bundle"])
    if args.resume_relocated:
        assert sha(app / "Contents/MacOS/ClipSlots") == tested_gui_hash
    assert (app / "Contents/Info.plist").read_bytes() == (repo / "Info.plist").read_bytes()
else:
    assert not app.exists(), "Preserve existing app evidence."
info = plistlib.loads((repo / "Info.plist").read_bytes())
assert info["CFBundleExecutable"] == "ClipSlots"
disk_guard.check_space("Assemble native Cinemap inspection", reserve_gib=0.12, volume=out)
resources = (app / "Contents/Resources/ClipSlots_ClipSlotsKit.bundle"
             if resumed else products / "ClipSlots_ClipSlotsKit.bundle")
validate_tree(resources)
resource_inventory = inventory(resources)
source_inventory = inventory(repo / "Sources/ClipSlotsKit/Resources")
assert resource_inventory == {"Resources/" + k: v for k, v in source_inventory.items()}
assert subprocess.check_output([str(node), "--version"], text=True).strip().startswith("v22.")
assert subprocess.check_output(["lipo", "-archs", str(node)], text=True).strip() == "arm64"
node_dependencies = subprocess.check_output(["otool", "-L", str(node)], text=True)
assert all(p.startswith(("/usr/lib/", "/System/Library/")) for p in [
    line.strip().split(" (")[0] for line in node_dependencies.splitlines()[1:]])
names = {"ClipSlots": "ClipSlots", "ClipSlotsCLI": "clipslots-cli", "ClipSlotsMCP": "clipslots-mcp"}
records = []
for source, target in names.items():
    binary = app / ("Contents/MacOS/" + target) if resumed else products / source
    assert binary.is_file() and not binary.is_symlink()
    assert subprocess.check_output(["lipo", "-archs", str(binary)], text=True).strip() == "arm64"
    dependencies = subprocess.check_output(["otool", "-L", str(binary)], text=True)
    assert all(p.startswith(("/usr/lib/", "/System/Library/")) for p in [
        line.strip().split(" (")[0] for line in dependencies.splitlines()[1:]]), \
        "Inspection products must not depend on build-directory libraries"
    occupied = subprocess.run(["lsof", "-nP", "--", str(binary)], capture_output=True)
    assert occupied.returncode == 1 and not occupied.stdout
    records.append({"source": str(products / source), "target": "Contents/MacOS/" + target,
                    "bytes": binary.stat().st_size, "unsignedSHA256": sha(binary),
                    "dependencies": dependencies})
    if source == "ClipSlots":
        records[-1]["assemblyBuildSHA256"] = tested_gui_hash if resumed else sha(binary)
occupied = subprocess.run(["lsof", "-nP", "+D", str(resources)], capture_output=True)
assert occupied.returncode == 1 and not occupied.stdout
macos = app / "Contents/MacOS"
res = app / "Contents/Resources"
if not resumed:
    macos.mkdir(parents=True)
    res.mkdir()
    shutil.copy2(repo / "Info.plist", app / "Contents/Info.plist")
    for row in records:
        shutil.move(row["source"], app / row["target"])
        assert sha(app / row["target"]) == row["unsignedSHA256"]
    shutil.move(resources, res / resources.name)
assert inventory(res / resources.name) == resource_inventory
node_record = {"originalSHA256": sha(node), "version": "22", "dependencies": node_dependencies}
if not args.resume_stripped:
    shutil.copy2(repo / "assets/AppIcon.icns", res / "AppIcon.icns")
    shutil.copytree(repo / "skills/clipslots-manager", res / "skills/clipslots-manager")
    shutil.copy2(node, macos / "cinemap-node")
    os.chmod(macos / "cinemap-node", 0o755)
    assert sha(macos / "cinemap-node") == node_record["originalSHA256"]
stripped = []
for binary in [macos / row["target"].split("/")[-1] for row in records] + [macos / "cinemap-node"]:
    before = None if args.resume_stripped else binary.stat().st_size
    if not args.resume_stripped:
        subprocess.run(["/usr/bin/strip", "-u", "-r", str(binary)], check=True)
    stripped.append({"binary": binary.name, "before": before, "after": binary.stat().st_size,
                     "method": "Remove symbols unused by the dynamic linker",
                     "recoveredCompletedStrippingStage": args.resume_stripped})
subprocess.run(["python3", str(repo / "scripts/sign_app_bundle.py"), str(app)],
               env={**os.environ, "ALLOW_ADHOC": "1"}, check=True)
assert subprocess.check_output([str(macos / "cinemap-node"), "--version"], text=True).strip().startswith("v22.")
for row in records:
    row["signedSHA256"] = sha(app / row["target"])
node_record["signedSHA256"] = sha(macos / "cinemap-node")
assert inventory(res / resources.name) == resource_inventory
manifest = {"version": info["CFBundleShortVersionString"], "build": info["CFBundleVersion"],
            "configuration": args.configuration,
            "app": str(app), "architecture": "arm64", "minimumSystem": info["LSMinimumSystemVersion"],
            "signature": "local ad-hoc", "notarized": False, "products": records, "node": node_record,
            "resourceFiles": len(resource_inventory), "bundledResourcesMatchSource": True,
            "assembly": "Verified build products and resource bundle relocated within the same task budget",
            "resumedVerifiedRelocationStage": args.resume_relocated,
            "resumedCompletedStrippingStage": args.resume_stripped,
            "requiresExternalNode": False, "installed": False, "published": False,
            "symbolStripping": stripped,
            "appBytes": disk_guard.bytes_used(app), "inventory": inventory(app)}
(out / "native-package.json").write_text(json.dumps(manifest, indent=2) + "\n")
print(json.dumps({k: v for k, v in manifest.items() if k != "inventory"}, indent=2))
