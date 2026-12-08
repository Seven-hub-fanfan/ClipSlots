#!/usr/bin/env python3
"""Stream original high resolution previews into an optional offline media pack."""
import hashlib
import json
from pathlib import Path
import zipfile

repo = Path(__file__).resolve().parent.parent
out = repo / "deliverables/cinemap-original-21711601"
module = repo / "Sources/ClipSlotsKit/Resources/CinemapOriginal"
storage = json.loads((module / "storage-manifest.json").read_text())
manifest = {r["path"]: r for r in json.loads((module / "manifest.json").read_text())}
source = repo / "deliverables/cinemap-original-21711501/ClipSlots-2.17.115-Cinemap-macOS-arm64.zip"
target = out / "Cinemap-HD-Previews-8cf146fc4a.zip"
assert not target.exists()
prefix = "ClipSlots.app/Contents/Resources/ClipSlots_ClipSlotsKit.bundle/Resources/CinemapOriginal/www/"
with zipfile.ZipFile(source) as original, zipfile.ZipFile(target, "x", zipfile.ZIP_DEFLATED, compresslevel=6) as result:
    for row in storage["hdPreviews"]:
        digest = hashlib.sha256()
        with original.open(prefix + manifest[row["path"]]["relative"]) as reader, \
                result.open("previews-hd/" + row["relative"], "w") as writer:
            for body in iter(lambda: reader.read(1024**2), b""):
                writer.write(body)
                digest.update(body)
        assert digest.hexdigest() == row["sha256"]
    result.writestr("previews-hd/manifest.json", json.dumps(storage["hdPreviews"], indent=2))
    result.writestr("高清预览安装说明.md",
        "# 可选高清预览\n\n仅包含 145 个原版高清预览视频，不含程序、登录信息或项目数据。\n\n"
        "解压后把 `previews-hd` 文件夹放到 ClipSlots 数据目录下的 `cinemap-original` 文件夹。"
        "默认完整路径为 `~/.local/share/clipslots/cinemap-original/previews-hd`。"
        "若使用自定义数据目录，以该目录为准。\n\n"
        "Cinemap 会逐个核对视频哈希，完整文件自动启用高清预览；缺失或损坏时使用内置小预览。\n"
        "所有视频均来自此前验证的原版资源，保持 1200×800 编码、帧和透明遮罩。\n")
with zipfile.ZipFile(target) as archive:
    for row in storage["hdPreviews"]:
        name = "previews-hd/" + row["relative"]
        digest = hashlib.sha256()
        with archive.open(name) as reader:
            for body in iter(lambda: reader.read(1024**2), b""):
                digest.update(body)
        assert digest.hexdigest() == row["sha256"] and archive.getinfo(name).file_size == row["bytes"]
digest = hashlib.sha256()
with target.open("rb") as reader:
    for body in iter(lambda: reader.read(4*1024**2), b""):
        digest.update(body)
target.with_suffix(".zip.sha256").write_text(digest.hexdigest() + "  " + target.name + "\n")
(out / "hd-pack-validation.json").write_text(json.dumps({
    "archive": target.name, "bytes": target.stat().st_size, "sha256": digest.hexdigest(),
    "videos": len(storage["hdPreviews"]), "originalVideoBytes": sum(r["bytes"] for r in storage["hdPreviews"]),
    "everyVideoVerified": True, "automaticDownloads": False, "installed": False
}, indent=2) + "\n")
print(json.dumps({"archive": target.name, "bytes": target.stat().st_size, "videos": len(storage["hdPreviews"])}))
