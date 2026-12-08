#!/usr/bin/env python3
"""Publish only observed results for the compact native inspection package."""
import json
from pathlib import Path
import plistlib
import shutil

repo = Path(__file__).resolve().parent.parent
base = Path("/private/tmp/clipslots-cinemap-20261117")
out = repo / "deliverables/cinemap-original-21711601"
module = repo / "Sources/ClipSlotsKit/Resources/CinemapOriginal"
info = plistlib.loads((repo / "Info.plist").read_bytes())
package = json.loads((out / "native-package.json").read_text())
binary_hash = next(r["signedSHA256"] for r in package["products"] if r["target"].endswith("/ClipSlots"))
rows = [r for r in json.loads((base / "scene-regression-summary.json").read_text())
        if r.get("binarySHA256") == binary_hash]
assert {r["template"] for r in rows} == {
    "in_building_haveli", "in_room_cafe", "western_backlot", "farm_plain", "city_newyork"}
assert all(r["exitCode"] == 0 and r["failed"] == 0 for r in rows)
reports = []
for row in rows:
    report = json.loads(Path(row["report"]).read_text())
    reports.append({"template": row["template"], "result": report})
(out / "scene-regression-summary.json").write_text(json.dumps(rows, indent=2) + "\n")
(out / "native-scene-regression.json").write_text(json.dumps(reports, ensure_ascii=False, indent=2) + "\n")
catalog = json.loads((module / "www/_responses/api/templates.json").read_text())
by_id = {r["template"]: r for r in rows}
baseline = json.loads((repo / "deliverables/cinemap-original-21711501/scene-regression-summary.json").read_text())
old_by_id = {r["template"]: r for r in baseline}
(out / "previous-version-scene-summary.json").write_text(json.dumps(baseline, indent=2) + "\n")
lines = ["# 本版本模板检查", "", "本版复测改动涉及的失败项与代表场景，结果来自本包签名后的同一 GUI 二进制。"
         "其余项目保留上一版本的检查状态，明确区分本版复测与历史结果。原版客户端代码解压后逐项哈希核对。", "",
         "| 模板 | 名称 | 状态 | 断言 |", "| --- | --- | --- | ---: |"]
for template in catalog:
    row = by_id.get(template["id"])
    old = old_by_id.get(template["id"])
    status = ("上一版通过；本版未重跑" if old and old["exitCode"] == 0 and old["failed"] == 0 else "本版未运行") \
        if row is None else ("本版通过" if row["exitCode"] == 0 and row["failed"] == 0 else "本版失败／未完成")
    lines.append(f'| {template["id"]} | {template.get("name_zh") or template.get("name","")} | {status} | {row.get("assertions",0) if row else 0} |')
(out / "模板覆盖表.md").write_text("\n".join(lines) + "\n")
evidence = out / "evidence"
evidence.mkdir(exist_ok=True)
for row in rows:
    if row["template"] in {"in_building_haveli", "western_backlot", "in_room_cafe", "farm_plain", "city_newyork"}:
        source = Path(row["report"]).parent
        for png in source.glob("*.png"):
            shutil.copy2(png, evidence / (row["template"] + "-" + png.name))
            if png.name in {"western-handcar.png", "western-ferry.png"}:
                shutil.copy2(png, out / png.name)
        shutil.copy2(row["report"], evidence / (row["template"] + "-native.json"))
media = json.loads((repo / "deliverables/cinemap-original-21711501/media-coverage.json").read_text())
media["compactPreviewAliases"] = 145
media["formerlyMissingWesternModels"] = "Both explicit original procedural cover variants are bundled; missing private GLBs are not claimed as recovered."
(out / "media-coverage.json").write_text(json.dumps(media, indent=2) + "\n")
(out / "native-ui-validation.json").write_text(json.dumps({
    "manualSavePanelVerified": False, "manualCancelPanelVerified": False,
    "desktopTargetingLimitationPreviouslyObserved": True,
    "automatedPointerDrag": True,
    "automatedSaveExportRestore": "See per-template native evidence",
    "installed": False, "published": False
}, indent=2) + "\n")
models = json.loads((module / "local-models.json").read_text())
(out / "来源证据.json").write_text(json.dumps({
    "clientVersion": "8cf146fc4a", "clientCodeModified": False,
    "losslessStorage": "Original client bodies are gzip stored and decoded at request time; host tests validate each effective body hash.",
    "previewChange": "145 original full previews are replaced by their official small preview bodies in the base app. Optional offline HD pack restores the originals.",
    "models": models, "originalPrivateModelFilesRecovered": False,
    "hostImplementation": "Local ClipSlots adapter", "originalServerCompilerRecovered": False,
    "onlineAIAndCommercialServicesReproduced": False, "pixelEquivalenceVerified": False
}, ensure_ascii=False, indent=2) + "\n")
by_report = {r["template"]: r["result"] for r in reports}
haveli = by_report["in_building_haveli"]
movement = next(c["evidence"] for c in haveli["checks"] if c["name"] == "Original pointer move evidence")
(out / "haveli-position-validation.json").write_text(json.dumps({
    "binarySHA256": binary_hash, "movement": movement,
    "autosaveMatchesCompleteXYZ": next(c["passed"] for c in haveli["checks"]
        if c["name"] == "An edited object is saved by the original autosave flow"),
    "restoredXYZRotationLiftMatch": next(c["passed"] for c in haveli["checks"]
        if c["name"] == "Reopening the saved scene preserves the actual object move"),
    "toleranceMetres": .001, "originalGroundAndSaveAlgorithmsChanged": False,
    "diagnosis": "Earlier coordinate mutation bypassed pointer release and ground settling; regression now exits the immersive interior and invokes original edit-mode pointer handlers."
}, ensure_ascii=False, indent=2) + "\n")
western = by_report["western_backlot"]
restore = next(c["evidence"] for c in western["checks"] if c["name"] == "Original restore evidence")
initial = next(c["evidence"] for c in western["checks"] if c["name"] == "Original editor evidence")
(out / "catalog-restore-validation.json").write_text(json.dumps({
    "binarySHA256": binary_hash, "scene": "western_backlot",
    "initialObjects": initial["runtime"]["objects"],
    "restoredObjects": restore["editorInit"]["objects"],
    "restoredPlaceholders": restore["readiness"]["detail"]["kinds"]["ph"],
    "priorAdapterRestoredObjects": 732,
    "diagnosis": "Mixed partial catalog batches rejected already verified metadata whenever any uncached key occurred, preventing 16 known kinds / 29 objects from being reconstructed.",
    "change": "partial=1 returns recorded items with relocated verified meshes and explicitly lists unrecovered keys; strict batches and wholly uncached requests still fail.",
    "originalClientCodeChanged": False,
    "verification": "Full object count assertion retained; native reopen passed and mixed/strict host cases passed."
}, ensure_ascii=False, indent=2) + "\n")
executables = {k: v["bytes"] for k, v in package["inventory"].items()
               if k.startswith("Contents/MacOS/")}
(out / "体积优化说明.md").write_text(f"""# 体积优化说明

App：881,633,107 → {package["appBytes"]:,} 字节，减少 {(1-package["appBytes"]/881633107)*100:.1f}%。
这里是展开的应用体积，下载 ZIP 的实测值见 `native-archive-validation.json`。

| 已实施措施 | 实际影响 |
| --- | --- |
| 145 个高清预览改为原版小预览，高清单独打包 | 主应用减少 263,545,873 字节；预览 1200×800 → 720×480 |
| 1,872 个 JS/CSS/GLB/WASM 文件 gzip 无损存储 | 资源减少 52,320,303 字节；请求时解压，无完整磁盘缓存 |
| Release 优化、去除不需要的符号 | GUI / CLI / MCP / Node 体积见下表 |

| 当前二进制 | 字节 |
| --- | ---: |
""" + "\n".join(f"| {k.split('/')[-1]} | {v:,} |" for k, v in executables.items()) + """

当前 Cinemap 资源约 333 MB，内置 Node 约 89 MB。若继续缩小，需要把模板媒体拆为按需安装的资源包，
或用原生宿主替代 Node。两者需要另外实现资源管理或宿主协议并验证；本包没有把尚未实施的预计收益计入结果。
保持模型几何和原版客户端响应字节不变；高清预览独立包是本轮清晰度上的取舍。
""")
passed = sum(r["exitCode"] == 0 and r["failed"] == 0 for r in rows)
failed = [r["template"] for r in rows if r["exitCode"] != 0 or r["failed"] != 0]
host = json.loads((out / "host-regression.json").read_text())
prior_bytes = 881633107
version = info["CFBundleShortVersionString"]
build = info["CFBundleVersion"]
readme = f"""# ClipSlots {version} · Cinemap 精简检查包

原生 macOS arm64 App，Build {build}。仅打包供检查，未安装到正式应用，未发布。

App 从 {prior_bytes:,} 字节降到 {package["appBytes"]:,} 字节。Cinemap 资源模块由约 647 MB 降到约 333 MB。
采用 Release 优化、去除调试符号、资源无损压缩，以及复用原版 720×480 小预览。场景、模型几何和编辑功能保留；
145 个 1200×800 高清预览在可选 `Cinemap-HD-Previews-8cf146fc4a.zip` 中。小预览降低预览清晰度，不降低 3D 模型质量。
资源在请求时解压到内存，不创建完整解压缓存。安装高清包会额外占用约 264 MB。

西部片场的铁路泵杆手摇车和缆索木渡驳由原版客户端明确对应的程序化构件补齐。
原 GLB 文件仍无法从官方存储取得；本包不把这些程序化导出误称为原 GLB 恢复。

哈维利之前的位置检查直接修改对象坐标，绕过原版松手后的贴地流程，导致高度比较失败。
本版检查先退出默认室内视角并开启对象编辑态，再触发原版 pointerdown/move/up，完整处理落地、历史、自动保存和重开后同一对象的 XYZ／旋转／抬升比较。
未修改原版地面适配或保存算法。是否通过以本版本验证报告为准。

另修复宿主的混合目录批次错误：部分查询中遇到未收录条目时，仍返回已核验条目；西部片场重开恢复全部 761 个对象，
此前宿主整批拒绝会漏载 16 类、29 个对象。该修复没有降低对象数量断言。

本版针对改动复测 {len(rows)} 个模板，{passed} 个通过，共 {sum(r["assertions"] for r in rows)} 项场景断言；宿主 {host["passed"]} 项通过。
上一版本已检查全部 {len(catalog)} 个模板，161 个通过；本版重点复测当时未通过的西部片场与哈维利。
{("仍失败或未完成：" + "、".join(failed)) if failed else "已运行项无失败。"}
人工保存／取消面板、严格稳定 60fps、在线 AI 和商业服务仍未验收。
此前记录的 WebKit 内容进程恢复崩溃尚未定位或修复，本版通过复测也不代表该稳定性问题已消除。

完整证据见 `验证报告.md`、`模板覆盖表.md` 和 `evidence/`。
"""
(out / "README.md").write_text(readme)
(out / "检查指南.md").write_text("""# 检查指南

解压主包后，将 ClipSlots.app 放在任意检查目录运行。包内有 Node.js，无需另外安装；这是本机 ad-hoc 签名包，未公证。

1. 打开 Cinemap，在全部模板中搜索“西部片场”，核对手摇车和渡船可见并可以选中、编辑、保存。
2. 打开哈维利，拖动可选对象，等待自动保存；返回首页后重开，检查位置、高度和旋转。
3. 核对浅／深色主题、预览透明遮罩、进入世界和工作区切换。
4. 检查导出文件的原生保存及取消面板。

高清预览可选：解压单独的高清包，将 previews-hd 文件夹放在应用数据目录的 cinemap-original 下。
默认目录：~/.local/share/clipslots/cinemap-original/previews-hd。自定义数据目录按实际路径处理。
宿主逐个核对完整视频的哈希，自动启用高清；缺失或损坏文件使用内置小预览。
本次没有将检查包安装到 /Applications，也没有操作正式业务数据。
""")
details = [f"# 本版本验证报告\n\n{version} / Build {build}\n", readme,
           f"\nRelease 构建与签名记录见 build-validation.json / native-package.json。\n"
           f"签名后二进制 SHA-256：{binary_hash}。\n",
           "资源完整性逐项检查覆盖原版清单 3,694 条响应；145 项预览别名只指向原版声明的小预览。",
           "高清包以原始字节逐项核验。损坏高清文件的回退及 HTTP Range 在宿主回归中覆盖。",
           "哈维利完整坐标／旋转／抬升恢复见 haveli-position-validation.json；西部片场 761 个对象恢复见 catalog-restore-validation.json。",
           "\n## 原生场景结果\n\n| 模板 | 断言 | 失败 | 退出码 |\n| --- | ---: | ---: | ---: |"]
details += [f'| {r["template"]} | {r["assertions"]} | {r.get("failed")} | {r["exitCode"]} |' for r in rows]
(out / "验证报告.md").write_text("\n".join(details) + "\n")
print(json.dumps({"passed": passed, "total": len(catalog), "run": len(rows), "failed": failed}))
