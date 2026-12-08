#!/usr/bin/env python3
"""Store original resources losslessly, reusing official smaller previews."""
import base64
import gzip
import hashlib
import json
from pathlib import Path
import struct
import zipfile

repo = Path(__file__).resolve().parent.parent
module = repo / "Sources/ClipSlotsKit/Resources/CinemapOriginal"
out = repo / "deliverables/cinemap-original-21711601"
base = Path("/private/tmp/clipslots-cinemap-20261117")
manifest = json.loads((module / "manifest.json").read_text())
archive = repo / "deliverables/cinemap-original-21711501/ClipSlots-2.17.115-Cinemap-macOS-arm64.zip"
sha = lambda data: hashlib.sha256(data).hexdigest()
prefix = "ClipSlots.app/Contents/Resources/ClipSlots_ClipSlotsKit.bundle/Resources/CinemapOriginal/www/"
models = {}
for line in (base / "scene-in_room_cafe-native-model-probe/original-host.log").read_text().splitlines():
    try:
        row = json.loads(line).get("nativePageTrace", {})
    except ValueError:
        continue
    if row.get("type") != "native-cover-glb" or row["id"] in models:
        continue
    body = base64.b64decode(row.pop("base64"), validate=True)
    assert len(body) == row["bytes"] and body[:4] == b"glTF"
    assert struct.unpack_from("<II", body, 4) == (2, len(body))
    digest = sha(body)
    relative = "kit-files/" + digest[:32] + ".glb"
    (module / "www" / relative).write_bytes(body)
    models[row["id"]] = {**row, "path": "/" + relative, "relative": relative,
        "sha256": digest, "contentType": "model/gltf-binary",
        "originalKitFile": "kit-v5-western-backlot/" + row["id"] + "/model.glb",
        "source": "Original client's explicitly covered procedural preset, exported in its own renderer",
        "originalMissingGLBRecovered": False,
        "sourceModule": "www/v/8cf146fc4a/app/procgen/kinds/packs/fam-14.js",
        "sourceModuleSHA256": sha((module / "www/v/8cf146fc4a/app/procgen/kinds/packs/fam-14.js").read_bytes())}
assert set(models) == {"wb_rail_handcar", "wb_cable_ferry"}
(module / "local-models.json").write_text(json.dumps(list(models.values()), ensure_ascii=False, indent=2) + "\n")
records = {r["path"]: r for r in manifest if r["bytes"]}
aliases = {}
hd = []
with zipfile.ZipFile(archive) as z:
    for row in manifest:
        if not row["bytes"] or not row["path"].endswith("/media/preview"):
            continue
        small = records[row["path"] + "-sm"]
        full_path = module / "www" / row["relative"]
        body = full_path.read_bytes()
        assert sha(body) == row["sha256"] and len(body) == row["bytes"]
        assert sha(z.read(prefix + row["relative"])) == row["sha256"]
        aliases[row["relative"]] = small["relative"]
        hd.append({"path": row["path"], "relative": "media/" + row["sha256"] + ".mp4",
                   "bytes": row["bytes"], "sha256": row["sha256"]})
        full_path.unlink()
stored = {}
saved = 0
for file in sorted((module / "www").rglob("*")):
    if not file.is_file() or file.suffix not in {".js", ".css", ".wasm", ".glb"}:
        continue
    original = file.read_bytes()
    compressed = gzip.compress(original, compresslevel=9, mtime=0)
    if len(original) - len(compressed) < 1024:
        continue
    assert gzip.decompress(compressed) == original
    target = file.with_name(file.name + ".cm.gz")
    target.write_bytes(compressed)
    relative = file.relative_to(module / "www").as_posix()
    stored[relative] = {"relative": target.relative_to(module / "www").as_posix(),
        "encoding": "gzip", "bytes": len(original), "sha256": sha(original),
        "storedBytes": len(compressed), "storedSHA256": sha(compressed)}
    saved += len(original) - len(compressed)
    file.unlink()
storage = {"version": 1, "stored": stored, "previewAliases": aliases, "hdPreviews": hd}
(module / "storage-manifest.json").write_text(json.dumps(storage, indent=2) + "\n")
(out / "resource-optimization.json").write_text(json.dumps({
    "officialPreviewAliases": len(aliases),
    "removedFullPreviewBytes": sum(r["bytes"] for r in hd),
    "compactPreviews": "Original official 720x480 bodies; source alpha/color packing retained",
    "geometryQualityReduced": False, "losslesslyStoredFiles": len(stored),
    "losslessStorageSavedBytes": saved, "originalFullPreviewsPreservedIn": str(archive),
    "runtimeExtractionCache": False, "localCoverModels": list(models.values())
}, ensure_ascii=False, indent=2) + "\n")
print(json.dumps({"removedFullPreviewBytes": sum(r["bytes"] for r in hd),
                 "losslessStorageSavedBytes": saved, "losslesslyStoredFiles": len(stored)}))
