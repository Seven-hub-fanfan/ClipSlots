#!/usr/bin/env python3
"""Pixel-test the production SwiftUI pile renderer while it is still moving.

Run inside disk_guard.py run. Uses current release Kit objects, isolated prefs,
and generated colored cards. Optional --legacy-source extracts the unmodified
old member view to demonstrate that this test detects the recorded defect.
"""
from pathlib import Path
import argparse
import hashlib
import json
import os
import plistlib
import subprocess
import numpy as np
from PIL import Image

parser = argparse.ArgumentParser()
parser.add_argument("--output", type=Path, required=True)
parser.add_argument("--legacy-source", type=Path)
args = parser.parse_args()
repo = Path(__file__).resolve().parents[1]
root = args.output.resolve()
root.mkdir(parents=True, exist_ok=True)
products = repo / ".build/arm64-apple-macosx/release"
desc = json.loads((products / "description.json").read_text())
kit = next(v for v in desc["swiftCommands"].values() if v.get("moduleName") == "ClipSlotsKit")
objects = kit["objects"]
assert all(Path(p).is_file() for p in objects)
renderer = repo / "Sources/ClipSlots/CanvasPilePreview.swift"
source_hash = hashlib.sha256(renderer.read_bytes()).hexdigest()
if args.legacy_source:
    old = args.legacy_source.read_text()
    member = old[old.index("private struct CanvasPilePreviewMember"):old.index("struct CanvasPileLanding")]
    member = member.replace("CanvasSkin.cardRadius * CanvasZoomLayout.layoutBaseScale", "8")
    renderer = root / "Legacy.swift"
    # The member's animation modifiers remain byte-for-byte identical to the old
    # source. Only its card-radius dependency and the workspace wrapper change.
    wrapper = (repo / "Sources/ClipSlots/CanvasPilePreview.swift").read_text()
    header = wrapper[:wrapper.index("    var body: some View")]
    renderer.write_text(header + """
    var body: some View {
        let poses = CanvasPileGalleryMotion.pilePoses(members, screenFrame: screenFrame,
            zoom: zoom, expansion: expanded ? 2 : 1)
        ZStack(alignment: .topLeading) {
            ForEach(Array(members.enumerated()), id: \\.element.id) { index, member in
                let pose = poses[member.id]!
                CanvasPilePreviewMember(destination: CGPoint(x: pose.frame.midX, y: pose.frame.midY),
                    origin: entryFrames[member.id].map { CGPoint(x: $0.midX, y: $0.midY) },
                    rotation: pose.rotation, scale: pose.frame.width / max(member.width * layoutScale, 1),
                    shade: pose.shade, delay: Double(index) * 0.018) { content(member) }
                    .zIndex(Double(index))
            }
            Text("\\(memberCount)").font(.system(size: 10, weight: .semibold)).foregroundColor(ink)
                .padding(.horizontal, 7).padding(.vertical, 3).background(Capsule().fill(fill))
                .position(x: screenFrame.maxX - 12, y: screenFrame.maxY - 12).zIndex(6)
        }
    }
}
""" + member)
    source_hash = hashlib.sha256(args.legacy_source.read_bytes()).hexdigest()
bundle = root / "Pile Render Test.app"
contents = bundle / "Contents"
(contents / "MacOS").mkdir(parents=True, exist_ok=True)
(contents / "Resources").mkdir(exist_ok=True)
info = dict(CFBundleIdentifier="com.clipslots.pile-render." + ("legacy" if args.legacy_source else "fixed"),
            CFBundleExecutable="PileRender", CFBundleName="Pile Render Test",
            CFBundlePackageType="APPL", CFBundleVersion="1")
(contents / "Info.plist").write_bytes(plistlib.dumps(info))
sdk = subprocess.check_output(["xcrun", "--show-sdk-path"], text=True).strip()
binary = contents / "MacOS/PileRender"
command = ["swiftc", "-module-name", "PileRender", "-target", "arm64-apple-macosx13.0",
           "-I", str(products / "Modules"), "-I", str(repo / "Sources/CArchive"),
           "-Onone", "-parse-as-library", "-module-cache-path", str(root / "ModuleCache"),
           "-sdk", sdk, str(renderer), str(repo / "Tests/PileDragRegression/Fixture.swift"),
           *objects, "-larchive", "-lsqlite3", "-o", str(binary)]
with (root / "compile.log").open("w") as log:
    result = subprocess.run(command, stdout=log, stderr=log)
if result.returncode:
    raise SystemExit((root / "compile.log").read_text()[-12000:])
subprocess.run(["codesign", "--force", "--sign", "-", str(bundle)], check=True)
env = {k: v for k, v in os.environ.items() if not k.startswith(("CLIPSLOTS_", "CANVAS_", "DEBUG_"))}
env.update(CLIPSLOTS_DATA_DIR=str(root / "data"), CLIPSLOTS_CONFIG_PATH=str(root / "config.toml"))
with (root / "run.log").open("w") as log:
    subprocess.run([str(binary), str(root)], env=env, stdout=log, stderr=log, check=True, timeout=40)
samples = json.loads((root / "samples.json").read_text())
failures, measurements = [], []
for sample in samples:
    data = np.asarray(Image.open(root / (sample["name"] + ".png")).convert("RGB"))
    ratio = data.shape[1] / 800
    # cacheDisplay converts the sRGB card into the display profile. The top
    # unshaded card remains well separated from the darker cards beneath it.
    red = (data[:, :, 0] > 215) & (data[:, :, 1] < 75) & (data[:, :, 2] < 75)
    blue = (data[:, :, 2] > 230) & (data[:, :, 0] < 25) & (data[:, :, 1] < 25)
    def bounds(mask):
        y, x = np.where(mask)
        assert len(x) > 0, "Expected rendered color missing"
        return np.array([x.min(), y.min(), x.max() + 1, y.max() + 1]) / ratio
    r, b = bounds(red), bounds(blue)
    x, y, w, h = sample["frame"]
    expected = np.array([x + w / 2, y + h / 2 - (8 * sample["zoom"] if sample["expanded"] else 0)])
    center = (r[:2] + r[2:]) / 2
    error = float(np.linalg.norm(center - expected))
    badge = (b[:2] + b[2:]) / 2
    badge_error = float(np.linalg.norm(badge - [x + w - 12, y + h - 12]))
    if sample["checkPosition"] and error > 2:
        failures.append(sample["name"] + f": card center drift {error:.2f}pt")
    if badge_error > 2:
        failures.append(sample["name"] + f": badge drift {badge_error:.2f}pt")
    if sample["settled"] and abs((r[2] - r[0]) / (r[3] - r[1]) - 16 / 9) > .1:
        failures.append(sample["name"] + ": media aspect ratio changed")
    measurements.append(dict(name=sample["name"], card_center=list(center), expected_center=list(expected),
                             card_error_pt=error, badge_error_pt=badge_error,
                             checked_position=sample["checkPosition"], settled=sample["settled"]))
value = dict(passed=not failures, failures=failures, samples=len(samples),
             measurements=measurements, renderer_sha256=source_hash,
             legacy_control=bool(args.legacy_source),
             capture="NSHostingView cacheDisplay; SwiftUI presentation pixels, not model poses",
             performance_benchmark=False)
(root / "render-regression.json").write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")
print(json.dumps({k: value[k] for k in ("passed", "samples", "failures", "legacy_control")}, indent=2))
raise SystemExit(0 if value["passed"] or args.legacy_source else 1)
