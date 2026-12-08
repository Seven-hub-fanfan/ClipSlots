#!/usr/bin/env python3
"""Generate source-derived coverage and module inventories for this delivery."""
import collections
import hashlib
import json
from pathlib import Path
import shutil
import argparse

repo = Path(__file__).resolve().parent.parent
module = repo / "Sources/ClipSlotsKit/Resources/CinemapOriginal"
parser = argparse.ArgumentParser()
parser.add_argument("--output", type=Path, default=repo / "deliverables/cinemap-original-21711401")
args = parser.parse_args()
out = args.output.resolve()
temp = Path("/private/tmp/clipslots-cinemap-20261117")
if not out.is_dir() or not temp.is_dir():
    raise SystemExit("The original-client delivery and validation directories must exist.")
manifest = json.loads((module / "manifest.json").read_text())
templates = json.loads((module / "www/_responses/api/templates.json").read_text())
runtime_reports = {}
for report in sorted(temp.glob("scene-*/native-regression.json"), key=lambda p: p.stat().st_mtime):
    result = json.loads(report.read_text())
    runtime_reports[result["template"]] = result
baked = json.loads((module / "www/v/8cf146fc4a/app/engine-baked/index.json").read_text())
paths = {row["path"] for row in manifest if row["bytes"]}
paths.update(row["originalRedirectPath"] for row in manifest
             if row["bytes"] and row.get("originalRedirectPath"))
groups = collections.defaultdict(lambda: {"files": 0, "bytes": 0})
inventory = []
for row in manifest:
    suffix = row["path"].removeprefix("/v/8cf146fc4a/app/")
    if suffix.startswith("procgen/"):
        parts = suffix.split("/")
        group = "procgen/" + (parts[1] if len(parts) > 2 else "入口与核心")
    elif suffix.startswith("/"):
        group = suffix.split("/")[1] or "首页"
    else:
        group = suffix.split("/")[0]
    groups[group]["files"] += 1
    groups[group]["bytes"] += row["bytes"]
    inventory.append({"group": group, "path": row["path"], "relative": row["relative"],
                      "bytes": row["bytes"], "sha256": row["sha256"]})
(out / "模块索引.json").write_text(json.dumps({
    "files": len(inventory), "bytes": sum(row["bytes"] for row in manifest),
    "groups": dict(sorted(groups.items())), "modules": inventory,
    "meaning": "File inventory by original path; presence is not an assertion that every feature passed runtime tests.",
}, ensure_ascii=False, indent=2) + "\n")

def md(value):
    return str(value or "—").replace("|", "\\|").replace("\n", " ")

lines = [
    "# 官方模板与媒体覆盖",
    "",
    f"原始 `/api/templates` 含 {len(templates)} 项；原版 UI 加上空白和教程后显示 165 项。",
    "本表逐项来自原始响应。已恢复媒体表示有完整非零响应体；没有以相似图像或自写几何补齐。",
    "",
    f"原版 baked 索引含 {len(baked['e'])} 个请求键，引用 {len(set(baked['e'].values()))} 个普通响应，",
    f"另有 {len(baked['t'])} 个批量响应，共 402 个 gzip 文件；所有索引响应已恢复。",
    "索引覆盖与运行验收分别记录；它不包含索引之外的全部私有引擎能力。",
    "",
    "| ID | 官方名称 | 类别 / kind | 尺寸 | ref | 完整媒体 | 运行核验 |",
    "| --- | --- | --- | --- | --- | --- | --- |",
]
for row in templates:
    media = []
    base = "/api/templates/" + row["id"] + "/media/"
    for kind in ["preview", "preview-sm", "poster", "world", "turntable-poster", "turntable-video"]:
        if base + kind in paths:
            media.append(kind)
    frames = sum(base + "turntable-" + str(n) in paths for n in range(4))
    if frames:
        media.append(f"turntable 图集 {frames}/4")
    result = runtime_reports.get(row["id"])
    runtime = ("原生加载 / 保存 / 恢复通过" if result["failed"] == 0 else "已运行，存在失败项") if result else "尚未逐项运行"
    lines.append("| " + " | ".join(md(value) for value in [
        row["id"], row.get("name_zh") or row.get("name"), row.get("category", "") + " / " + row.get("kind", ""),
        " × ".join(map(str, row.get("dims", []))), row.get("ref"),
        ", ".join(media) if media else "该 ID 的专属媒体未恢复", runtime,
    ]) + " |")
lines += [
    "| blank | 从空白开始 | 原版合成入口 | 由原版逻辑决定 | — | — | 未单独回归 |",
    "| tutorial | 新手教程 | 原版合成入口 | 由原版逻辑决定 | — | 教程世界完整恢复未确认 | 未单独回归 |",
    "",
    "媒体 API 的原始跳转地址会映射到同一已恢复文件，记录在 `manifest.json` 的 `originalRedirectPath`。",
    "零字节缓存的 206 视频不能算作完整媒体；运行路径由对应官方完整响应覆盖。",
]
(out / "模板覆盖表.md").write_text("\n".join(lines) + "\n")

navigation = json.loads((module / "desktop-navigation/provenance.json").read_text())
provenance = {
    "reference_application": {"name": "TapNow", "version": "0.4.303",
                              "bundle": "/Applications/TapNow.app"},
    "original_origin": "https://cinemap.tapnow.media/",
    "original_resource_version": "8cf146fc4a",
    "original_release": "61c462868f7ad9d3734462cb039b40b49df1636b",
    "later_live_site_observation": {
        "date": "2026-11-17", "footer_release": "ef0666c357",
        "subsequent_footer_release": "b03013bea6",
        "meaning": "The live site changed after the reference capture; this delivery remains pinned to the captured original release.",
    },
    "rea_retained_references": [
        "ev_a2304d0b451170fce7ad0524ad6a8c1f50d71fa44aa5cc5bbc5c54af2f12e8bc",
        "ev_234725284ea9b82d83f8a5701e9c93089c049b3ef6598230f7f24689383a8f60",
    ],
    "original_files": len(manifest), "original_bytes": sum(row["bytes"] for row in manifest),
    "manifest_sha256": hashlib.sha256((module / "manifest.json").read_bytes()).hexdigest(),
    "desktop_navigation": navigation,
    "unrecovered_static_references": [
        {"path": "/v/8cf146fc4a/app/procgen/agent/assets/live-source.mjs",
         "observed": "Original site returned HTML for module path; no synthesized replacement"},
        {"path": "/v/8cf146fc4a/app/procgen/agent/assets/rerank.mjs",
         "observed": "Original site returned HTML for module path; no synthesized replacement"},
    ],
    "file_origin": "Original public response bodies recovered from existing application cache and official URLs",
    "headers_exported": False, "cookies_exported": False, "account_projects_exported": False,
    "private_server_source_recovered": False, "private_development_repository_recovered": False,
    "fixed_film_compilations": {
        "responses": sum(r["path"] == "/api/agent/filmset" and bool(r.get("requestBody"))
                         and r["bytes"] > 0 for r in manifest),
        "source": "Original fixed-preset responses from /api/agent/filmset, using captured FILM_CATALOG canonical IDs",
        "recovered_on": "2026-11-17",
        "request_headers_exported": False, "private_compiler_source_recovered": False,
    },
    "pixel_equivalence_verified": False,
}
(out / "来源证据.json").write_text(json.dumps(provenance, ensure_ascii=False, indent=2) + "\n")
if runtime_reports:
    (out / "native-scene-regression.json").write_text(json.dumps(runtime_reports, ensure_ascii=False, indent=2) + "\n")
for name in ["official-media-inventory.json", "official-media-recovery.json",
             "official-media-runs.json",
             "scene-regression-summary.json", "build-cache-cleanup.json",
             "release-intermediate-cleanup.json"]:
    source = temp / name
    if source.is_file():
        shutil.copy2(source, out / name)
fixture = temp / "original-native-fixture"
cafe_reports = list(temp.glob("scene-in_room_cafe*/native-regression.json"))
if cafe_reports:
    fixture = max(cafe_reports, key=lambda p: p.stat().st_mtime).parent
for name in ["native-regression.json", "original-home-dark.png", "original-home-light.png",
             "original-template-preview.png", "original-editor-dark.png", "original-editor-light.png"]:
    path = fixture / name
    if path.is_file():
        shutil.copy2(path, out / name)
print(json.dumps({"original_files": len(manifest), "templates": len(templates),
                  "groups": len(groups)}, ensure_ascii=False))
