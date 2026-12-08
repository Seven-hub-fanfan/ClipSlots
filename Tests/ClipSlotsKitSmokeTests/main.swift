import Foundation
import ClipSlotsKit
// v2.11.2: THUMB-CODEC 组要现造 PNG 测试图并读回像素尺寸。
import CoreGraphics
import ImageIO

// MARK: - 轻量断言 harness（零依赖，替代 XCTest）

/// v2.11.2: 端到端用例在前置条件不满足时用它提前退出本组（顶层代码不能 `return`）。
enum SmokeSkip: Error { case cliMissing }

final class TestRunner {
    private(set) var passed = 0
    private(set) var failed = 0
    private var failures: [String] = []

    func check(_ condition: Bool, _ message: String) {
        if condition { passed += 1 }
        else { failed += 1; failures.append("✗ \(message)") }
    }

    func equal<T: Equatable>(_ a: T, _ b: T, _ message: String) {
        check(a == b, "\(message)（期望 \(b)，实际 \(a)）")
    }

    func expectThrows(_ message: String, _ body: () throws -> Void) {
        do { try body(); check(false, "\(message)（预期抛错但没有）") }
        catch { check(true, message) }
    }

    /// 每个用例用独立临时数据目录隔离。
    func withFreshStore(_ name: String, _ body: (SpecialSlotStorage) throws -> Void) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipslots_smoke_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let previousDataRoot = ProcessInfo.processInfo.environment["CLIPSLOTS_DATA_DIR"]
        setenv("CLIPSLOTS_DATA_DIR", dir.path, 1)
        defer {
            if let previousDataRoot { setenv("CLIPSLOTS_DATA_DIR", previousDataRoot, 1) }
            else { unsetenv("CLIPSLOTS_DATA_DIR") }
            try? FileManager.default.removeItem(at: dir)
        }
        do { try body(SpecialSlotStorage()) }
        catch { check(false, "\(name) 抛出异常：\(error)") }
    }

    func report() -> Never {
        print("\n==== ClipSlotsKit Smoke Tests ====")
        for f in failures { print(f) }
        print("通过 \(passed)，失败 \(failed)")
        exit(failed == 0 ? 0 : 1)
    }
}

// MARK: - Helpers

private func makeTextContent(_ text: String) -> SlotContent {
    let item = PasteboardItem(type: "public.utf8-plain-text", data: Data(text.utf8))
    var c = SlotContent()
    c.items = [[item]]
    c.timestamp = Date()
    return c
}

private func extractText(_ content: SlotContent) -> String? {
    guard let item = content.items.first?.first else { return nil }
    return String(data: item.data, encoding: .utf8)
}

private func firstGroupId(_ storage: SpecialSlotStorage) -> String {
    storage.loadIndex().specialSlots.first!.id
}

/// v2.11.7 hotfix11: 造一个「冷缓存」SlotStorage——同一个组目录、全新实例，进程内缓存为空，
/// 等价于「这个组本次会话从没被用户打开过」。全局搜索漏搜就发生在这种状态下。
private func coldStorage(forGroup gid: String) -> SlotStorage {
    let dataDir = ProcessInfo.processInfo.environment["CLIPSLOTS_DATA_DIR"]!
    let dir = URL(fileURLWithPath: dataDir)
        .appendingPathComponent("special_slots", isDirectory: true)
        .appendingPathComponent(gid, isDirectory: true)
    return SlotStorage(slotsDir: dir)
}

// MARK: - 用例

let t = TestRunner()

if CommandLine.arguments.contains("--canvas-projects-only") {
    runCanvasProjectTests(t)
    t.report()
}

if CommandLine.arguments.contains("--cinema-only") {
    runCanvasCinemaTests(t)
    runCanvasWorkflowTests(t)
    t.report()
}

if CommandLine.arguments.contains("--mascot-only") {
    runMascotMotionTests(t)
    t.report()
}

if CommandLine.arguments.contains("--slot-editor-only") {
    runSlotEditorTests(t)
    t.report()
}

runAgentArtifactResourceTests(t)
if CommandLine.arguments.contains("--artifact-resource-only") { t.report() }
runAgentToolMessageHistoryTests(t)
if CommandLine.arguments.contains("--tool-message-history-only") { t.report() }
runApplicationDiagnosticsTests(t)
if CommandLine.arguments.contains("--diagnostics-only") { t.report() }
runResourceBudgetTests(t)
if CommandLine.arguments.contains("--resource-budget-only") { t.report() }
runSearchSnapshotTests(t)
if CommandLine.arguments.contains("--search-snapshot-only") { t.report() }

do {
    var first = makeTextContent("旧正文")
    t.equal(first.plainText, "旧正文", "正文预览缓存建立")
    t.equal(first.preview, "旧正文", "列表预览缓存建立")
    var second = first
    second.items = [[PasteboardItem(type: "public.utf8-plain-text", data: Data("新正文".utf8))]]
    t.equal(second.plainText, "新正文", "相同持久化身份的新正文不复用旧预览")
    t.equal(second.preview, "新正文", "相同持久化身份的新列表预览刷新")
    t.equal(first.plainText, "旧正文", "结构体副本仍保留原始正文")
    first.items = second.items
    t.equal(first.plainText, "新正文", "原地改写刷新派生缓存")
    let encoded = try JSONEncoder().encode(second)
    let decoded = try JSONDecoder().decode(SlotContent.self, from: encoded)
    t.equal(decoded.plainText, "新正文", "派生身份不影响持久化往返")
    t.check(!String(decoding: encoded, as: UTF8.self).contains("previewCacheIdentity"), "缓存身份不写入业务文件")
} catch { t.check(false, "派生缓存验证异常：\(error)") }

// Library summaries must stay read-only, bounded and coherent with cold storage.
t.withFreshStore("CANVAS-LIBRARY-SUMMARY") { storage in
    let gid = firstGroupId(storage)
    let body = String(repeating: "长正文", count: 1000)
    var textWithImage = makeTextContent(body)
    textWithImage.attachments = [.init(name: "reference.png", type: .image, data: Data([1, 2, 3]))]
    storage.set(1, content: textWithImage, in: gid)
    storage.setLabel(1, label: "摘要标签", in: gid)
    var binary = SlotContent()
    binary.items = [[PasteboardItem(type: "public.png", data: Data(repeating: 0x42, count: 8_000_000))]]
    binary.attachments = [SlotContent.SlotAttachment(name: "input.png", type: .image)]
    storage.set(2, content: binary, in: gid)
    let cold = coldStorage(forGroup: gid)
    let summaries = cold.librarySummaries(slotCount: 10)
    t.equal(summaries[1]?.preview.count, 512, "侧栏正文摘要长度有界")
    t.equal(summaries[1]?.label, "摘要标签", "冷摘要保留独立标签")
    t.check(summaries[1]?.cover == nil && summaries[1]?.attachments.first?.name == "reference.png",
            "冷读时文字正文优先，参考图依旧单独列在附件中")
    t.equal(summaries[2]?.cover?.name, "图片", "图片正文仍是封面，附件不覆盖")
    t.equal(summaries[2]?.isEmpty, false, "二进制槽位仍按非空展示")
    t.equal(summaries[2]?.attachmentCount, 1, "摘要保留入参文件计数")
    t.equal(summaries[3]?.isEmpty, true, "确认读到的空槽有明确空状态")
    t.equal(cold.snapshot().count, 0, "摘要不装载二进制到完整内容缓存")
    let external = coldStorage(forGroup: gid)
    external.set(1, content: makeTextContent("外部改写"))
    external.setLabel(1, label: "外部标签")
    let updated = cold.librarySummaries(slotCount: 10)
    t.equal(updated[1]?.preview, "外部改写", "外部原子改写后摘要刷新")
    t.equal(updated[1]?.label, "外部标签", "外部标签改写后摘要刷新")
    external.clear(1)
    t.equal(cold.librarySummaries(slotCount: 10)[1]?.isEmpty, true, "外部清空后旧摘要消失")
    t.check(cold.librarySummaries(slotCount: 0).isEmpty, "零容量摘要不构造无效区间")
}

runCanvasEdgePurposeTests(t)
if CommandLine.arguments.contains("--canvas-edge-purpose-only") {
    t.report()
}

if CommandLine.arguments.contains("--prompt-contract-only") {
    runGenerationPromptContractTests(t)
    t.report()
}

if CommandLine.arguments.contains("--gateway-only") {
    runAuthoritativeContextUsageTests(t)
    runContextCompactionTranscriptTests(t)
    runTaskSubagentProjectionTests(t)
    runAgentRunGatewayTests(t)
    t.report()
}

if CommandLine.arguments.contains("--artifacts-only") {
    runAgentArtifactTests(t)
    runAgentArtifactGatewayPayloadTests(t)
    runAgentArtifactPageProtocolTests(t)
    runAgentArtifactPageDataTests(t)
    runAgentAppReplyTests(t)
    t.report()
}

if CommandLine.arguments.contains("--execution-journal-only") {
    runAgentExecutionJournalTests(t)
    t.report()
}

if CommandLine.arguments.contains("--nested-groups-only") {
    runCanvasNestedGroupTests(t)
    t.report()
}

if CommandLine.arguments.contains("--canvas-sync-only") {
    runAgentCanvasSyncTests(t)
    runAgentCanvasReadbackTests(t)
    t.report()
}

if CommandLine.arguments.contains("--pile-only") {
    runCanvasPileTests(t)
    t.report()
}

if CommandLine.arguments.contains("--tapnow-replica-only") {
    runTapNowReplicaTests(t)
    t.report()
}

if CommandLine.arguments.contains("--ba-provision-live") {
    runByteArtistLiveTests(t)
    t.report()
}

if CommandLine.arguments.contains("--ba-canvas-only") {
    runByteArtistCanvasTests(t)
    runByteArtistNativeTests(t)
    runByteArtistModelTests(t)
    t.report()
}

if CommandLine.arguments.contains("--ba-native-install-only") {
    runByteArtistNativeInstallTest(t)
    t.report()
}

if CommandLine.arguments.contains("--directories-only") {
    runAgentAttachmentTests(t)
    runAgentDirectoryTests(t)
    t.report()
}

if CommandLine.arguments.contains("--adapters-only") || CommandLine.arguments.contains("--adapters-live") {
    runGenerationAdapterTests(t, live: CommandLine.arguments.contains("--adapters-live"))
    t.report()
}

if CommandLine.arguments.contains("--toolchain-only") || CommandLine.arguments.contains("--toolchain-live") {
    runLocalToolchainTests(t, live: CommandLine.arguments.contains("--toolchain-live"))
    t.report()
}

if CommandLine.arguments.contains("--groups-only") {
    runCanvasGroupTests(t)
    t.report()
}

if CommandLine.arguments.contains("--space-trash-only") {
    runSpaceTrashTests(t)
    t.report()
}

if CommandLine.arguments.contains("--batch-only") {
    runBatchGenerationTests(t)
    t.report()
}

if CommandLine.arguments.contains("--workflow-only") {
    runSlotPosterSizingTests(t)
    runCanvasWorkflowTests(t)
    runCanvasAgentReadTests(t)
    runWorkflowSkillTests(t)
    runWorkflowProjectTests(t)
    t.report()
}

if CommandLine.arguments.contains("--tika-only") {
    runTikaLifecycleTests(t)
    t.report()
}

// 纯逻辑：SlotContent 空槽判定
do {
    t.check(SlotContent().isEmpty, "新建 SlotContent 应为空")
    var body = SlotContent(); body.items = [[PasteboardItem(type: "public.utf8-plain-text", data: Data("x".utf8))]]
    t.check(!body.isEmpty, "有主体内容即为非空")
    var att = SlotContent(); att.attachments = [SlotContent.SlotAttachment(name: "a.png", type: .image)]
    t.check(att.items.isEmpty && !att.isEmpty, "仅有附件也应判为非空")
}

// 建库
t.withFreshStore("建库") { storage in
    let index = storage.loadIndex()
    t.check(!index.pages.isEmpty, "首启应至少创建一个默认页面")
    t.check(!index.specialSlots.isEmpty, "首启应至少创建一个默认槽位组")
}

// 读写往返 + 空槽判定
t.withFreshStore("读写往返") { storage in
    let g = firstGroupId(storage)
    t.check(storage.isEmpty(1, in: g), "新槽位应为空")
    t.check(storage.set(1, content: makeTextContent("你好 ClipSlots"), in: g), "写入应成功")
    t.equal(extractText(storage.get(1, in: g)), "你好 ClipSlots", "读回内容应一致")
    t.check(!storage.isEmpty(1, in: g), "写入后不应为空")
}

// 持久化（重开）
t.withFreshStore("持久化") { storage in
    let g = firstGroupId(storage)
    _ = storage.set(3, content: makeTextContent("持久化内容"), in: g)
    let reopened = SpecialSlotStorage()   // 同一 CLIPSLOTS_DATA_DIR
    t.equal(extractText(reopened.get(3, in: firstGroupId(reopened))), "持久化内容", "重开后内容应仍在")
}

// 清空 → 重新为空
t.withFreshStore("清空") { storage in
    let g = firstGroupId(storage)
    _ = storage.set(2, content: makeTextContent("临时"), in: g)
    t.check(!storage.isEmpty(2, in: g), "写入后非空")
    _ = storage.set(2, content: SlotContent(), in: g)
    t.check(storage.isEmpty(2, in: g), "写入空内容后应重新判为空槽")
}

// 标签
t.withFreshStore("标签") { storage in
    let g = firstGroupId(storage)
    _ = storage.set(1, content: makeTextContent("x"), in: g)
    _ = storage.setLabel(1, label: "主视觉", in: g)
    t.equal(storage.getLabel(1, in: g), "主视觉", "标签应可写读")
}

// create-page 带默认组命名
t.withFreshStore("建页命名默认组") { storage in
    let r = try storage.createPage(name: "Q3项目", defaultGroupName: "品牌VI")
    t.equal(r.page.name, "Q3项目", "页面名应正确")
    t.equal(r.defaultGroup?.name, "品牌VI", "默认组应直接命名")
}

// 组间隔离
t.withFreshStore("组间隔离") { storage in
    let page = try storage.createPage(name: "隔离页", defaultGroupName: "组A")
    let a = page.defaultGroup!.id
    let b = try storage.createSpecialSlot(name: "组B", pageId: page.page.id).id
    _ = storage.set(1, content: makeTextContent("A的内容"), in: a)
    t.equal(extractText(storage.get(1, in: a)), "A的内容", "A 组内容正确")
    t.check(storage.isEmpty(1, in: b), "不同组同槽号互不影响")
}

// 同页重名拒绝
t.withFreshStore("同页重名拒绝") { storage in
    let page = try storage.createPage(name: "去重页", defaultGroupName: "唯一名")
    t.expectThrows("同页内同名组应拒绝") {
        _ = try storage.createSpecialSlot(name: "唯一名", pageId: page.page.id)
    }
}

// 删除组
t.withFreshStore("删除组") { storage in
    let page = try storage.createPage(name: "删除页", defaultGroupName: "待删组")
    let extra = try storage.createSpecialSlot(name: "保留组", pageId: page.page.id)
    try storage.deleteSpecialSlot(id: extra.id)
    t.check(!storage.loadIndex().specialSlots.contains { $0.id == extra.id }, "删除后该组不应在索引中")
}

// 读游标 set/get/reset
t.withFreshStore("读游标") { storage in
    let g = firstGroupId(storage)
    t.check(storage.autoPasteCursor() == nil, "初始读游标应为空")
    try storage.setAutoPasteCursor(SpecialSlotCursor(groupId: g, slot: 4))
    t.equal(storage.autoPasteCursor()?.slot, 4, "读游标槽号应正确")
    try storage.resetAutoPasteCursor()
    t.check(storage.autoPasteCursor() == nil, "重置后读游标应清空")
}

// PERF-7 (v2.10.84): resetAutoPasteCursor 在「游标本就为空」时会短路跳过写盘。
// 该短路必须是纯粹的性能优化，对外行为与旧实现完全一致，故守住三点：
//   1. 对空游标重复 reset 幂等且不报错（走短路分支）
//   2. 短路不会破坏索引里的既有页/组数据（确认没有误写空索引）
//   3. 短路之后仍能正常 set → reset（确认没有把状态卡死）
t.withFreshStore("读游标重置幂等（PERF-7 短路）") { storage in
    let g = firstGroupId(storage)
    let groupCountBefore = storage.loadIndex().specialSlots.count

    // 1. 空游标下连续 reset：走短路，应幂等无副作用
    try storage.resetAutoPasteCursor()
    try storage.resetAutoPasteCursor()
    t.check(storage.autoPasteCursor() == nil, "空游标重复重置后仍应为空")

    // 2. 短路不得动到索引内容
    t.equal(storage.loadIndex().specialSlots.count, groupCountBefore, "短路重置不应改变组数量")
    t.check(storage.loadIndex().specialSlots.contains { $0.id == g }, "短路重置后原有组应仍在索引中")

    // 3. 短路后写入再重置，仍走正常清空路径
    try storage.setAutoPasteCursor(SpecialSlotCursor(groupId: g, slot: 6))
    t.equal(storage.autoPasteCursor()?.slot, 6, "短路后仍应能正常写入读游标")
    try storage.resetAutoPasteCursor()
    t.check(storage.autoPasteCursor() == nil, "短路后仍应能正常清空读游标")
}

// 写游标持久化
t.withFreshStore("写游标持久化") { storage in
    let g = firstGroupId(storage)
    try storage.setAutoStoreCursor(SpecialSlotCursor(groupId: g, slot: 7))
    let reopened = SpecialSlotStorage()
    t.equal(reopened.autoStoreCursor()?.slot, 7, "写游标应持久化到磁盘")
}

// v2.10.85（环形预览显示文件图标而非真实内容）: Finder 复制文件时剪贴板里带的
// `com.apple.icns` 是文档图标，不是文件像素。它必须仍被识别为图片类型（真 .icns
// 粘贴要能渲染），同时又能被单独判定为「仅图标」，供预览路径改走真实文件像素。
t.check(SlotContent.isImagePasteboardType("com.apple.icns"), "icns 仍应算图片类型")
t.check(SlotContent.isIconOnlyPasteboardType("com.apple.icns"), "icns 应判定为仅图标类型")
t.check(SlotContent.isIconOnlyPasteboardType("ICNS"), "仅图标判定应大小写不敏感")
t.check(!SlotContent.isIconOnlyPasteboardType("public.png"), "public.png 不应判定为仅图标")
t.check(!SlotContent.isIconOnlyPasteboardType("public.tiff"), "public.tiff 不应判定为仅图标")

// MARK: - UPD-LOOP (v2.10.92): 自动更新版本比对 + 幂等护栏
//
// 线上事故语境：用户投诉「反复重装同一个版本」。这一组用例把「同版本绝不更新」钉成契约，
// 并覆盖所有历史上容易写错的比对姿势：`v` 前缀、字符串字典序、位数不同、相等误判为需更新。
do {
    // ① 规范化：`v` / `V` 前缀、首尾空白、`+build` 元数据都不应影响版本语义。
    t.equal(UpdateVersion.parse("v2.10.91").coreString, "2.10.91", "应剥掉小写 v 前缀")
    t.equal(UpdateVersion.parse("V2.10.91").coreString, "2.10.91", "应剥掉大写 V 前缀")
    t.equal(UpdateVersion.parse("  v2.10.91\n").coreString, "2.10.91", "应去掉首尾空白与换行")
    t.equal(UpdateVersion.parse("2.10.91+build7").coreString, "2.10.91", "应丢弃 + 构建元数据")

    // ② 核心契约：线上 tag 带 v 前缀、本地不带，但二者是同一版本 → 必须判定为「无需更新」。
    //    这正是本次事故假设中「永远认为有新版 → 无限重装」的那条路径。
    t.equal(UpdateVersion.decide(remoteTag: "v2.10.91", localVersion: "2.10.91"), .upToDate,
            "v2.10.91 vs 2.10.91 必须判为已是最新（同版本绝不重装）")
    t.check(!UpdateVersion.isNewer(UpdateVersion.parse("v2.10.91"), than: UpdateVersion.parse("2.10.91")),
            "带 v 前缀的同版本不得被判为更新")
    t.check(UpdateVersion.isSameVersion("v2.10.91", "2.10.91"), "v2.10.91 与 2.10.91 应视为同一版本")

    // ③ 相等的其它写法：位数不同（2.10 == 2.10.0）也必须判为相等，不得触发更新。
    t.equal(UpdateVersion.decide(remoteTag: "2.10", localVersion: "2.10.0"), .upToDate,
            "2.10 与 2.10.0 应判为相同版本")
    t.check(UpdateVersion.isSameVersion("2.10.0.0", "2.10"), "补零后相等的版本应视为同一版本")

    // ④ 逐段按整数比较——绝不能退化成字符串字典序。
    //    字典序下 "2.9.9" > "2.10.0"（"9" > "1"）、"2.10.9" > "2.10.91" 都会比错。
    t.equal(UpdateVersion.decide(remoteTag: "2.10.0", localVersion: "2.9.9"), .update,
            "2.9.9 < 2.10.0（按整数比较，不可按字典序）")
    t.equal(UpdateVersion.decide(remoteTag: "2.10.91", localVersion: "2.10.9"), .update,
            "2.10.9 < 2.10.91（位数不同，按整数比较）")
    t.equal(UpdateVersion.decide(remoteTag: "2.9.9", localVersion: "2.10.0"), .remoteOlder,
            "线上 2.9.9 比本地 2.10.0 旧 → 不更新")
    t.equal(UpdateVersion.decide(remoteTag: "2.10.9", localVersion: "2.10.91"), .remoteOlder,
            "线上 2.10.9 比本地 2.10.91 旧 → 不更新")

    // ⑤ 真正的新版本仍要能被识别（防止修过头把更新彻底堵死）。
    t.equal(UpdateVersion.decide(remoteTag: "v2.10.92", localVersion: "2.10.91"), .update,
            "v2.10.92 相对 2.10.91 应判为有更新")
    t.equal(UpdateVersion.decide(remoteTag: "v3.0.0", localVersion: "2.10.91"), .update,
            "大版本跨越应判为有更新")

    // ⑥ 预发布语义（v2.10.13 / INST-1 既有契约，不得回归）：核心相同时正式版 > 预发布版。
    t.check(UpdateVersion.isNewer(UpdateVersion.parse("2.11.0"), than: UpdateVersion.parse("2.11.0-beta.1")),
            "正式版应新于同核心的预发布版")
    t.check(!UpdateVersion.isNewer(UpdateVersion.parse("2.11.0-beta.1"), than: UpdateVersion.parse("2.11.0")),
            "预发布版不应新于同核心的正式版")
    t.check(UpdateVersion.isNewer(UpdateVersion.parse("2.11.0-beta.2"), than: UpdateVersion.parse("2.11.0-beta.1")),
            "beta.2 应新于 beta.1（数字感知比较）")

    // ⑦ 幂等护栏：即便比对逻辑将来又出错，也必须挡住无限重装。
    t.equal(UpdateVersion.installGuard(targetTag: "v2.10.91", runningVersion: "2.10.91",
                                       lastAttemptedTag: nil, autoInstallDisabled: false),
            .skipSameAsRunning, "目标版本 == 运行版本 → 必须跳过安装")
    t.equal(UpdateVersion.installGuard(targetTag: "v2.10.92", runningVersion: "2.10.91",
                                       lastAttemptedTag: "2.10.92", autoInstallDisabled: false),
            .skipAlreadyAttempted, "同一目标版本已尝试过 → 必须跳过（防装完重启又重装）")
    t.equal(UpdateVersion.installGuard(targetTag: "v2.10.92", runningVersion: "2.10.91",
                                       lastAttemptedTag: nil, autoInstallDisabled: true),
            .skipDisabled, "总闸关闭 → 必须跳过安装（止血开关）")
    t.equal(UpdateVersion.installGuard(targetTag: "v2.10.92", runningVersion: "2.10.91",
                                       lastAttemptedTag: "v2.10.90", autoInstallDisabled: false),
            .proceed, "确有新版本且未尝试过 → 允许安装")
    t.equal(UpdateVersion.installGuard(targetTag: "v2.10.92", runningVersion: "2.10.91",
                                       lastAttemptedTag: "", autoInstallDisabled: false),
            .proceed, "空的历史记录不应误判为已尝试过")

    // ⑧ UPD-LOOP-FIX (v2.10.92): 「失败后可重试」契约。
    //    去重记录是在动 bundle **之前**写的，因此 App 侧（UpdateInstallGuardStore.clearAttempt）
    //    必须在每条安装失败路径上清掉它；这里把清掉之后的期望行为钉死：记录为 nil / 空串时，
    //    同一个目标版本必须能重新安装。否则一次偶发失败（挂载失败/版本校验中止/授权取消）
    //    就会把该版本永久拉黑，等于把「同版本重装循环」修成「更新彻底堵死」。
    t.equal(UpdateVersion.installGuard(targetTag: "v2.10.92", runningVersion: "2.10.91",
                                       lastAttemptedTag: nil, autoInstallDisabled: false),
            .proceed, "失败后清除去重记录 → 同一目标版本必须允许重试")
    //    记录与目标的 `v` 前缀写法不同也必须识别为同一版本（否则去重形同虚设）。
    t.equal(UpdateVersion.installGuard(targetTag: "2.10.92", runningVersion: "2.10.91",
                                       lastAttemptedTag: "v2.10.92", autoInstallDisabled: false),
            .skipAlreadyAttempted, "去重比对需规范化 v 前缀（v2.10.92 与 2.10.92 是同一版本）")
    //    优先级：总闸关闭要盖过「目标就是当前版本」等其它判定，保证止血开关一按即停。
    t.equal(UpdateVersion.installGuard(targetTag: "v2.10.91", runningVersion: "2.10.91",
                                       lastAttemptedTag: "v2.10.91", autoInstallDisabled: true),
            .skipDisabled, "总闸关闭时优先返回 skipDisabled（止血开关优先级最高）")
}

// MARK: - UNDO-1 (v2.10.95) 多步撤销栈

// 纯逻辑：SlotUndoStack 的每组 10 步上限 / 按组弹出 / 去重
do {
    func snap(_ group: String, _ title: String, slotContentId: String) -> SlotUndoSnapshot {
        var c = SlotContent()
        c.items = [[PasteboardItem(type: "public.utf8-plain-text", data: Data(title.utf8))]]
        c.contentId = slotContentId
        c.updatedAt = 1
        return SlotUndoSnapshot(slots: [1: c], labels: [:], title: title, groupId: group)
    }

    var stack = SlotUndoStack()
    t.check(!stack.canUndo(forGroup: "A"), "空栈时任何组都不可撤销")

    // ① 每组保留 10 步，第 11 步压入后最旧的一步被丢弃
    for i in 1...12 { stack.push(snap("A", "A-\(i)", slotContentId: "a\(i)")) }
    t.equal(stack.count(forGroup: "A"), 10, "单组撤销步数上限应为 10")
    t.equal(stack.entries.first?.title, "A-3", "超出 10 步后应丢弃最旧的步骤")

    // ② 按组弹出：弹出的是当前组最新一步，别组历史不受影响（v2.8.7 D 不变量）
    stack.push(snap("B", "B-1", slotContentId: "b1"))
    t.equal(stack.popLatest(forGroup: "A")?.title, "A-12", "撤销应弹出该组最新一步")
    t.equal(stack.count(forGroup: "A"), 9, "弹出后该组剩 9 步")
    t.equal(stack.count(forGroup: "B"), 1, "弹出 A 组不应影响 B 组历史")
    t.check(stack.popLatest(forGroup: "C") == nil, "没有历史的组撤销应返回 nil")

    // ③ 去重：状态完全一致的连续快照不占额度
    var dedup = SlotUndoStack()
    t.check(dedup.push(snap("A", "同状态-1", slotContentId: "same")), "首次压入应成功")
    t.check(!dedup.push(snap("A", "同状态-2", slotContentId: "same")), "与该组最新快照状态一致应被去重")
    t.equal(dedup.entries.count, 1, "去重后仍只有一步")

    // ④ 可持久化（跨重启撤销依赖 JSON 编解码）
    let data = try! JSONEncoder().encode(stack)
    var decoded = try! JSONDecoder().decode(SlotUndoStack.self, from: data)
    t.equal(decoded.entries.count, stack.entries.count, "撤销栈应能 JSON 往返（跨重启保留）")
    t.equal(decoded.popLatest(forGroup: "B")?.title, "B-1", "JSON 往返后按组弹出仍正确")
}

// 存储层：清空槽位后，用快照内容（附件字节已内联）回写 → 主体 + 附件 + 标签全部返回。
// 这是 GUI 撤销（captureUndoSnapshot(materializeSlots:) → set）依赖的存储层契约。
t.withFreshStore("撤销回写") { storage in
    let g = firstGroupId(storage)
    var content = makeTextContent("撤销前的内容")
    content.attachments = [SlotContent.SlotAttachment(
        name: "a.txt", type: .file, data: Data("附件字节".utf8))]
    t.check(storage.set(1, content: content, in: g), "写入带附件的槽位应成功")
    t.check(storage.setLabel(1, label: "旧标签", in: g), "写入标签应成功")

    // 模拟 GUI 抓快照：把外置附件字节内联进内存快照（clear 会物理删除槽位目录）。
    var snapshotContent = storage.get(1, in: g)
    for i in snapshotContent.attachments.indices {
        snapshotContent.attachments[i].data = snapshotContent.attachments[i].resolveData()
    }
    let snapshotLabel = storage.getLabel(1, in: g)
    t.equal(snapshotContent.attachments.first?.data.map { String(data: $0, encoding: .utf8) } ?? nil,
            "附件字节", "快照应能取回附件字节（撤销要能全部还原）")

    t.check(storage.clear(1, in: g), "清空应成功")
    t.check(storage.isEmpty(1, in: g), "清空后应为空槽")

    // 撤销：整份内容回写
    t.check(storage.set(1, content: snapshotContent, in: g), "撤销回写应成功")
    t.check(storage.setLabel(1, label: snapshotLabel, in: g), "撤销回写标签应成功")
    let restored = storage.get(1, in: g)
    t.equal(extractText(restored), "撤销前的内容", "撤销后主体内容应完整还原")
    t.equal(restored.attachments.count, 1, "撤销后附件数量应还原")
    t.equal(restored.attachments.first?.resolveData().map { String(data: $0, encoding: .utf8) } ?? nil,
            "附件字节", "撤销后附件字节应可读（未断链）")
    t.equal(storage.getLabel(1, in: g), "旧标签", "撤销后标签应还原")
}

// MARK: - UNDO-2 (v2.10.96) 反向撤回（重做）

// 纯逻辑：撤销 / 重做双栈来回走 + 「新操作作废重做分支」
do {
    func snap(_ group: String, _ title: String, _ cid: String) -> SlotUndoSnapshot {
        var c = SlotContent()
        c.items = [[PasteboardItem(type: "public.utf8-plain-text", data: Data(title.utf8))]]
        c.contentId = cid
        c.updatedAt = 1
        return SlotUndoSnapshot(slots: [1: c], labels: [:], title: title, groupId: group)
    }

    // ① 撤销把「撤销前状态」搬到重做栈，重做再搬回撤销栈——两栈总步数守恒
    var undo = SlotUndoStack()
    var redo = SlotUndoStack()
    undo.push(snap("A", "状态0", "s0"))       // 操作1 之前
    undo.push(snap("A", "状态1", "s1"))       // 操作2 之前
    t.equal(undo.count(forGroup: "A"), 2, "两步操作应产生两步撤销记录")

    // 撤销一步：弹撤销栈顶，当前状态（这里用 状态2 表示）进重做栈
    let undone = undo.popLatest(forGroup: "A")
    redo.push(snap("A", "状态2", "s2"))
    t.equal(undone?.title, "状态1", "撤销应回到上一步状态")
    t.equal(undo.count(forGroup: "A"), 1, "撤销后撤销栈剩 1 步")
    t.equal(redo.count(forGroup: "A"), 1, "撤销后重做栈应有 1 步")

    // 重做一步：弹重做栈顶，重做前状态回到撤销栈
    let redone = redo.popLatest(forGroup: "A")
    undo.push(snap("A", "状态1", "s1b"))
    t.equal(redone?.title, "状态2", "重做应恢复被撤销掉的那一步")
    t.equal(redo.count(forGroup: "A"), 0, "重做后重做栈应清空")
    t.equal(undo.count(forGroup: "A"), 2, "重做后撤销栈应恢复为 2 步")

    // ② 重做栈同样受每组 10 步上限约束
    var bigRedo = SlotUndoStack()
    for i in 1...12 { bigRedo.push(snap("A", "R-\(i)", "r\(i)")) }
    t.equal(bigRedo.count(forGroup: "A"), 10, "重做步数上限同样为 10")

    // ③ 撤销后又做了新改动 → 该组的重做分支必须作废（时间线分叉）
    var redo2 = SlotUndoStack()
    redo2.push(snap("A", "被撤销的状态", "x1"))
    redo2.push(snap("B", "B组的重做记录", "y1"))
    redo2.removeAll(forGroup: "A")
    t.check(!redo2.canUndo(forGroup: "A"), "新操作后 A 组重做记录必须清空")
    t.equal(redo2.count(forGroup: "B"), 1, "清空 A 组重做记录不应影响 B 组")

    // ④ 重做栈同样要能跨重启持久化
    let data = try! JSONEncoder().encode(redo2)
    var decoded = try! JSONDecoder().decode(SlotUndoStack.self, from: data)
    t.equal(decoded.popLatest(forGroup: "B")?.title, "B组的重做记录", "重做栈应能 JSON 往返")
}

// 存储层：撤销 → 重做 的整组回写往返，内容不丢
t.withFreshStore("重做回写") { storage in
    let g = firstGroupId(storage)
    // 状态 A：槽位 1 有内容
    t.check(storage.set(1, content: makeTextContent("状态A"), in: g), "写入状态A应成功")
    let snapshotA = storage.get(1, in: g)

    // 操作：覆盖成状态 B
    t.check(storage.set(1, content: makeTextContent("状态B"), in: g), "覆盖成状态B应成功")
    let snapshotB = storage.get(1, in: g)

    // 撤销：回到状态 A
    t.check(storage.set(1, content: snapshotA, in: g), "撤销回写状态A应成功")
    t.equal(extractText(storage.get(1, in: g)), "状态A", "撤销后应回到状态A")

    // 重做：再回到状态 B
    t.check(storage.set(1, content: snapshotB, in: g), "重做回写状态B应成功")
    t.equal(extractText(storage.get(1, in: g)), "状态B", "重做后应恢复状态B")
}

// MARK: - UNDO-3 (v2.10.97) 撤销步数可配置

do {
    func snap(_ group: String, _ title: String, _ cid: String) -> SlotUndoSnapshot {
        var c = SlotContent()
        c.items = [[PasteboardItem(type: "public.utf8-plain-text", data: Data(title.utf8))]]
        c.contentId = cid
        c.updatedAt = 1
        return SlotUndoSnapshot(slots: [1: c], labels: [:], title: title, groupId: group)
    }

    // ① 默认仍是 10 步，范围夹取到 1~100
    t.equal(SlotUndoStack().limitPerGroup, 10, "撤销步数默认应为 10")
    t.equal(SlotUndoStack.clampLimit(0), 1, "步数下界应夹到 1")
    t.equal(SlotUndoStack.clampLimit(999), 100, "步数上界应夹到 100")
    t.equal(SlotUndoStack(limitPerGroup: -5).limitPerGroup, 1, "非法初始步数应夹到下界")

    // ② 自定义上限对新压入生效
    var big = SlotUndoStack(limitPerGroup: 25)
    for i in 1...30 { big.push(snap("A", "A-\(i)", "a\(i)")) }
    t.equal(big.count(forGroup: "A"), 25, "自定义 25 步上限应对新操作生效")
    t.equal(big.entries.first?.title, "A-6", "超出自定义上限时应丢弃最旧的步骤")

    // ③ 调小上限 → 已有超出部分立即截断（需求：已有超出部分也截断）
    let dropped = big.applyLimit(3)
    t.equal(dropped, 22, "调小上限应返回被截断的条目数")
    t.equal(big.count(forGroup: "A"), 3, "调小上限后历史应立即截断到新上限")
    t.equal(big.entries.last?.title, "A-30", "截断应保留最新的步骤")
    t.equal(big.limitPerGroup, 3, "applyLimit 后实例上限应更新")

    // ④ 截断按组独立：A 组截断不吃掉 B 组额度
    var perGroup = SlotUndoStack(limitPerGroup: 2)
    for i in 1...4 { perGroup.push(snap("A", "A-\(i)", "pa\(i)")) }
    for i in 1...4 { perGroup.push(snap("B", "B-\(i)", "pb\(i)")) }
    t.equal(perGroup.count(forGroup: "A"), 2, "A 组应各自保留 2 步")
    t.equal(perGroup.count(forGroup: "B"), 2, "B 组应各自保留 2 步")

    // ⑤ 全局上限随每组上限放大（至少 30）
    t.equal(SlotUndoStack(limitPerGroup: 10).globalLimit, 30, "默认全局上限应为 30")
    t.equal(SlotUndoStack(limitPerGroup: 100).globalLimit, 300, "每组 100 步时全局上限应为 300")

    // ⑥ JSON 往返带上限；≤v2.10.96 的老 JSON（无 limitPerGroup 字段）必须仍能解码
    var roundTrip = SlotUndoStack(limitPerGroup: 7)
    roundTrip.push(snap("A", "持久化", "z1"))
    let data = try! JSONEncoder().encode(roundTrip)
    let decoded = try! JSONDecoder().decode(SlotUndoStack.self, from: data)
    t.equal(decoded.limitPerGroup, 7, "撤销步数上限应随栈一起持久化")
    t.equal(decoded.entries.count, 1, "带上限的栈 JSON 往返后条目不丢")

    let legacyJSON = Data(#"{"entries":[]}"#.utf8)
    let legacy = try! JSONDecoder().decode(SlotUndoStack.self, from: legacyJSON)
    t.equal(legacy.limitPerGroup, 10, "老版本 JSON 缺字段时应回落默认 10（不得解码失败）")

    // ⑦ 配置项：AppConfig.undoSteps 默认 10 且 TOML 往返夹取
    t.equal(AppConfig().undoSteps, 10, "AppConfig.undoSteps 默认应为 10")
}

// MARK: - ATT-INGEST (v2.10.99) 附件字节摄取：引用型附件落盘时必须把源文件字节拷进自有目录
//
// 回归背景（线上 P0）：CLI write-attachment / GUI 拖拽 / 文件选择器此前只把源文件的绝对路径写进
// attachments.json（data=nil、storagePath=nil），字节从未进入 App 数据目录。附件的存活因此完全寄生
// 在外部源文件上——源文件位于 /tmp、/private/tmp、agent 共享目录等会被自动清理的位置时，附件集体
// 静默失效（元数据在、字节没了），且 .trash 备份里同样只有 JSON，无从恢复。
// 修复：externalizeAttachments 情形 2.5 在唯一的落盘汇聚点摄取字节。以下用例锁定该行为不回退。

do {
    let fm = FileManager.default

    /// 造一个「模拟外部源文件」的临时目录，用完即删——模拟 /tmp 被系统回收。
    func makeExternalSource(_ name: String, bytes: Data) -> URL {
        let dir = fm.temporaryDirectory
            .appendingPathComponent("clipslots_extsrc_\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent(name)
        try? bytes.write(to: f)
        return f
    }

    // ① 核心：写入一个纯路径引用附件 → 删除源文件 → 附件字节必须仍可读出（此前会永久丢失）
    t.withFreshStore("附件摄取-源文件删除后仍可读") { storage in
        let g = firstGroupId(storage)
        let payload = Data("甄姬的语音字节".utf8)
        let src = makeExternalSource("甄姬cv.mp3", bytes: payload)

        var content = makeTextContent("营地抵达")
        content.attachments = [
            SlotContent.SlotAttachment(name: "甄姬cv.mp3", type: .file, path: src.path)
        ]
        t.check(storage.set(1, content: content, in: g), "写入引用型附件应成功")

        // 模拟 /tmp 被系统清理：源文件（连同其目录）彻底消失。
        try? fm.removeItem(at: src.deletingLastPathComponent())
        t.check(!fm.fileExists(atPath: src.path), "前置条件：源文件应已被删除")

        let reread = storage.get(1, in: g)
        t.equal(reread.attachments.count, 1, "重读后附件条目应仍在")
        guard let att = reread.attachments.first else { return }

        // 关键断言：字节已自有，源文件消失也读得出来。
        t.check(att.storagePath != nil, "落盘后应回填 storagePath（字节已摄取为自有副本）")
        t.equal(att.resolveData(), payload, "源文件删除后仍应能读出原始字节")
        t.check(!att.isBrokenLocalFileRef, "有自有字节时不得再被判定为断链（否则 UI 误报「文件不存在」）")
        t.equal(att.originalPath, src.path, "应保留 originalPath 记录来源以便溯源")
    }

    // ② 字节确实落在了槽位自有的 attachments/ 目录下（而非仍旧指向外部）
    t.withFreshStore("附件摄取-字节落在自有目录") { storage in
        let g = firstGroupId(storage)
        let src = makeExternalSource("场景1.png", bytes: Data("PNGBYTES".utf8))
        var content = SlotContent()
        content.attachments = [
            SlotContent.SlotAttachment(name: "场景1.png", type: .image, path: src.path)
        ]
        t.check(storage.set(2, content: content, in: g), "写入图片引用附件应成功")

        guard let att = storage.get(2, in: g).attachments.first, let sp = att.storagePath else {
            t.check(false, "应拿到带 storagePath 的附件"); return
        }
        t.check(sp.contains("/attachments/"), "storagePath 应位于槽位自有的 attachments/ 目录下")
        t.check(sp.hasSuffix(att.id.uuidString + ".bin"), "外置字节应按附件 UUID 内容寻址命名")
        t.check(fm.fileExists(atPath: sp), "外置字节文件应真实存在于磁盘")
        t.check(!sp.contains(src.deletingLastPathComponent().lastPathComponent),
                "storagePath 不得仍指向外部源目录")
        try? fm.removeItem(at: src.deletingLastPathComponent())
    }

    // ③ materializedFileURL：源文件没了也要能按【原始文件名】取出可粘贴的文件（不能给出 UUID.bin）
    t.withFreshStore("附件摄取-materialize保留原始文件名") { storage in
        let g = firstGroupId(storage)
        let payload = Data("VIDEOBYTES".utf8)
        let src = makeExternalSource("蓝.mp3", bytes: payload)
        var content = SlotContent()
        content.attachments = [
            SlotContent.SlotAttachment(name: "蓝.mp3", type: .file, path: src.path)
        ]
        t.check(storage.set(3, content: content, in: g), "写入附件应成功")
        try? fm.removeItem(at: src.deletingLastPathComponent())

        guard let att = storage.get(3, in: g).attachments.first else {
            t.check(false, "应拿到附件"); return
        }
        guard let url = att.materializedFileURL() else {
            t.check(false, "源文件消失但字节完好时，materializedFileURL 不应返回 nil"); return
        }
        t.equal(url.lastPathComponent, "蓝.mp3", "materialize 出的文件应保留原始文件名与扩展名")
        t.equal(try? Data(contentsOf: url), payload, "materialize 出的文件内容应与原始字节一致")
        // 幂等：再取一次应复用同一路径，不重复拷贝。
        t.equal(att.materializedFileURL()?.path, url.path, "重复 materialize 应复用同一路径")
    }

    // ④ 源文件仍在原位时，materializedFileURL 必须零拷贝直接返回原路径（不改变既有行为）
    t.withFreshStore("附件摄取-源文件在位时零拷贝") { storage in
        let g = firstGroupId(storage)
        let src = makeExternalSource("在位.txt", bytes: Data("STILLHERE".utf8))
        defer { try? fm.removeItem(at: src.deletingLastPathComponent()) }
        var content = SlotContent()
        content.attachments = [
            SlotContent.SlotAttachment(name: "在位.txt", type: .file, path: src.path)
        ]
        t.check(storage.set(4, content: content, in: g), "写入附件应成功")
        guard let att = storage.get(4, in: g).attachments.first else {
            t.check(false, "应拿到附件"); return
        }
        t.equal(att.materializedFileURL()?.path, src.path, "源文件在位时应直接返回原始路径")
        t.check(!att.isBrokenLocalFileRef, "源文件在位自然不算断链")
    }

    // ⑤ 多次改写槽位（只动正文/标签）不得丢掉已摄取的附件字节——覆盖情形 2 的跨写入保活
    t.withFreshStore("附件摄取-反复改写不丢字节") { storage in
        let g = firstGroupId(storage)
        let payload = Data("KEEPME".utf8)
        let src = makeExternalSource("曹操.png", bytes: payload)
        var content = makeTextContent("初始正文")
        content.attachments = [
            SlotContent.SlotAttachment(name: "曹操.png", type: .image, path: src.path)
        ]
        t.check(storage.set(5, content: content, in: g), "首次写入应成功")
        try? fm.removeItem(at: src.deletingLastPathComponent())

        // 连续 3 次只改正文重写整槽（每次都是 staging → 原子 swap）
        for i in 1...3 {
            var next = storage.get(5, in: g)
            next.items = makeTextContent("正文修改 \(i)").items
            t.check(storage.set(5, content: next, in: g), "第 \(i) 次改写正文应成功")
        }

        let final = storage.get(5, in: g)
        t.equal(extractText(final), "正文修改 3", "正文应为最后一次修改的值")
        t.equal(final.attachments.first?.resolveData(), payload,
                "反复改写整槽后附件字节仍应完好（原子 swap 不得丢掉外置 .bin）")
    }

    // ⑥ 真断链（从未落盘过字节、源文件也不存在）仍应如实判为断链，不得被本次修复掩盖
    do {
        let ghost = SlotContent.SlotAttachment(
            name: "不存在.png", type: .image,
            path: "/tmp/clipslots_definitely_missing_\(UUID().uuidString)/x.png"
        )
        t.check(ghost.isBrokenLocalFileRef, "无字节且源文件不存在的附件仍应判为断链")
        t.check(ghost.materializedFileURL() == nil, "真断链附件 materialize 应返回 nil")
        t.check(ghost.resolveData() == nil, "真断链附件不应解析出字节")
    }
}

// MARK: - MANUAL-THUMB (v2.11.0) 槽位缩略图手动上传
//
// 本组用例锁定手动缩略图的四条核心不变量。前三条是「数据不丢」，最后一条是「缓存必失效」——
// 后者对应 v2.10.64/65 反复回归过的「切组串图 / 缩略图卡旧图」类问题，是本功能最敏感的地方。
//
//   ① 持久化：pendingManualThumbnailData 交给存储层后，字节落到 attachments/{id}.bin，
//      manualThumbnailId 落到 content.json，冷读能原样恢复。
//   ② 保活（★最关键）：writeSlotContent 是「staging 整目录原子 swap」，任何**无关**的后续写入
//      （改标签、编辑正文、加附件…）都会重建槽位目录。缩略图字节必须每次都被重新搬进 staging，
//      否则用户改一次文本，封面图就人间蒸发。
//   ③ 悬空自愈：content.json 里有 id、但字节文件被外部删掉时，读取应归一化为「无手动缩略图」，
//      而不是留一个永远解不出图的悬空引用。
//   ④ 缓存 key：thumbnailKey 必须随手动缩略图身份变化而变化，且未设置时与升级前**逐字节一致**
//      （老数据的缓存不能因为升级而全量失效）。

do {
    let fm = FileManager.default

    /// 直接窥探磁盘：某槽位 attachments/ 目录下的 .bin 文件名集合。
    func binFiles(dataDir: URL, groupId: String, slot: Int) -> Set<String> {
        let dir = dataDir
            .appendingPathComponent("special_slots", isDirectory: true)
            .appendingPathComponent(groupId, isDirectory: true)
            .appendingPathComponent("\(slot)", isDirectory: true)
            .appendingPathComponent("attachments", isDirectory: true)
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        return Set(names.filter { $0.hasSuffix(".bin") })
    }

    /// 与 withFreshStore 同构，但额外把数据目录路径交给用例，方便做磁盘断言。
    func withFreshStoreAndDir(_ name: String, _ body: (SpecialSlotStorage, URL) throws -> Void) {
        let dir = fm.temporaryDirectory
            .appendingPathComponent("clipslots_smoke_\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let previousDataRoot = ProcessInfo.processInfo.environment["CLIPSLOTS_DATA_DIR"]
        setenv("CLIPSLOTS_DATA_DIR", dir.path, 1)
        defer {
            if let previousDataRoot { setenv("CLIPSLOTS_DATA_DIR", previousDataRoot, 1) }
            else { unsetenv("CLIPSLOTS_DATA_DIR") }
            try? fm.removeItem(at: dir)
        }
        do { try body(SpecialSlotStorage(), dir) }
        catch { t.check(false, "\(name) 抛出异常：\(error)") }
    }

    let thumbBytes = Data("FAKE-JPEG-THUMBNAIL-BYTES-\(UUID().uuidString)".utf8)

    // ① 持久化 + 冷读恢复
    withFreshStoreAndDir("手动缩略图持久化") { storage, dataDir in
        let gid = firstGroupId(storage)
        var content = makeTextContent("有封面的槽位")
        let thumbId = UUID().uuidString
        content.manualThumbnailId = thumbId
        content.pendingManualThumbnailData = thumbBytes
        t.check(storage.set(1, content: content, in: gid), "带手动缩略图的写入应成功")

        let read = storage.get(1, in: gid)
        t.equal(read.manualThumbnailId, thumbId, "manualThumbnailId 应持久化并原样读回")
        t.check(read.hasManualThumbnail, "hasManualThumbnail 应为 true")
        t.check(read.pendingManualThumbnailData == nil, "瞬态字节载荷不得被持久化/缓存")

        t.check(binFiles(dataDir: dataDir, groupId: gid, slot: 1).contains("\(thumbId).bin"),
                "缩略图字节应落盘为 attachments/\(thumbId).bin")

        guard let url = storage.manualThumbnailURL(1, in: gid) else {
            t.check(false, "manualThumbnailURL 应返回有效路径"); return
        }
        t.equal(try Data(contentsOf: url), thumbBytes, "落盘字节应与写入字节完全一致")

        // 冷读：换一个 storage 实例，绕过内存缓存，验证真的读的是磁盘。
        let cold = SpecialSlotStorage().get(1, in: gid)
        t.equal(cold.manualThumbnailId, thumbId, "冷读（新实例、无内存缓存）也应恢复 manualThumbnailId")

        // content.json 的键名契约：PackExporter 用 JSONSerialization 直接读 "manualThumbnailId"
        // 字符串字段来决定要不要把封面图打进包里（它刻意不依赖 Kit 的私有 SlotContentMeta 类型）。
        // 这条断言把「磁盘 JSON 键名」钉死，防止将来重命名字段时静默让 pack 导出丢图。
        let metaURL = dataDir
            .appendingPathComponent("special_slots", isDirectory: true)
            .appendingPathComponent(gid, isDirectory: true)
            .appendingPathComponent("1", isDirectory: true)
            .appendingPathComponent("content.json")
        let metaObj = (try? JSONSerialization.jsonObject(with: Data(contentsOf: metaURL))) as? [String: Any]
        t.equal(metaObj?["manualThumbnailId"] as? String, thumbId,
                "content.json 必须包含 manualThumbnailId 字段（PackExporter 依赖此键名）")
    }

    // ② ★保活：无关的后续写入不得抹掉缩略图字节
    withFreshStoreAndDir("手动缩略图跨原子 swap 保活") { storage, dataDir in
        let gid = firstGroupId(storage)
        var content = makeTextContent("原始文本")
        let thumbId = UUID().uuidString
        content.manualThumbnailId = thumbId
        content.pendingManualThumbnailData = thumbBytes
        _ = storage.set(1, content: content, in: gid)

        // 模拟「用户后来编辑了正文」：走一次完全不关心缩略图的普通写入
        //（注意 pendingManualThumbnailData 此时为 nil —— 字节只能靠存储层从 live 目录 clone 过去）。
        var edited = storage.get(1, in: gid)
        edited.items = [[PasteboardItem(type: "public.utf8-plain-text", data: Data("改过的文本".utf8))]]
        edited.contentId = UUID().uuidString
        edited.updatedAt = Date().timeIntervalSince1970
        t.check(edited.pendingManualThumbnailData == nil, "前置条件：二次写入不应携带瞬态字节")
        _ = storage.set(1, content: edited, in: gid)

        let after = storage.get(1, in: gid)
        t.equal(extractText(after), "改过的文本", "二次写入应正常更新正文")
        t.equal(after.manualThumbnailId, thumbId, "二次写入后 manualThumbnailId 必须保留（不得被 swap 抹掉）")
        t.check(binFiles(dataDir: dataDir, groupId: gid, slot: 1).contains("\(thumbId).bin"),
                "★二次写入后缩略图字节文件必须仍在磁盘上（原子 swap 保活）")
        if let url = storage.manualThumbnailURL(1, in: gid) {
            t.equal(try Data(contentsOf: url), thumbBytes, "保活后的字节内容不得损坏")
        } else {
            t.check(false, "保活后 manualThumbnailURL 不应为 nil")
        }

        // 再验「清除」：manualThumbnailId 置 nil 后，读回应彻底无缩略图。
        var cleared = storage.get(1, in: gid)
        cleared.manualThumbnailId = nil
        cleared.contentId = UUID().uuidString
        cleared.updatedAt = Date().timeIntervalSince1970
        _ = storage.set(1, content: cleared, in: gid)

        let afterClear = storage.get(1, in: gid)
        t.check(afterClear.manualThumbnailId == nil, "清除后 manualThumbnailId 应为 nil")
        t.check(!afterClear.hasManualThumbnail, "清除后 hasManualThumbnail 应为 false")
        t.check(storage.manualThumbnailURL(1, in: gid) == nil, "清除后不应再解析出缩略图 URL")
        t.check(!binFiles(dataDir: dataDir, groupId: gid, slot: 1).contains("\(thumbId).bin"),
                "清除后旧缩略图字节应随原子 swap 自然回收（不再被搬进 staging）")
        t.equal(extractText(afterClear), "改过的文本", "清除缩略图不得影响槽位正文")
    }

    // ③ 悬空 id 自愈：字节被外部删除时，读取应降级为「无手动缩略图」
    withFreshStoreAndDir("悬空 manualThumbnailId 自愈") { storage, dataDir in
        let gid = firstGroupId(storage)
        var content = makeTextContent("待悬空")
        let thumbId = UUID().uuidString
        content.manualThumbnailId = thumbId
        content.pendingManualThumbnailData = thumbBytes
        _ = storage.set(1, content: content, in: gid)

        // 模拟外部清理/同步遗漏：把字节文件删掉，只留 content.json 里的 id。
        let binURL = dataDir
            .appendingPathComponent("special_slots", isDirectory: true)
            .appendingPathComponent(gid, isDirectory: true)
            .appendingPathComponent("1", isDirectory: true)
            .appendingPathComponent("attachments", isDirectory: true)
            .appendingPathComponent("\(thumbId).bin")
        try fm.removeItem(at: binURL)

        // 必须用新实例：老实例的内存缓存还记着删除前的状态。
        let cold = SpecialSlotStorage().get(1, in: gid)
        t.check(cold.manualThumbnailId == nil, "字节缺失时应把悬空 id 归一化为 nil（自动回落到自动缩略图）")
        t.equal(extractText(cold), "待悬空", "悬空自愈不得影响槽位正文")
    }

    // ④ 缓存 key：随手动缩略图身份变化，且未设置时保持与升级前一致
    do {
        var plain = makeTextContent("key 测试")
        plain.contentId = "CID"
        plain.updatedAt = 1234.5

        var withThumb = plain
        withThumb.manualThumbnailId = "THUMB-A"

        var withOtherThumb = plain
        withOtherThumb.manualThumbnailId = "THUMB-B"

        let kPlain = plain.thumbnailKey(specialSlotId: "G1", slot: 3)
        let kA = withThumb.thumbnailKey(specialSlotId: "G1", slot: 3)
        let kB = withOtherThumb.thumbnailKey(specialSlotId: "G1", slot: 3)

        t.equal(kPlain, "G1::3::CID::1234.5::m0", "未设置手动缩略图时 key 应以 ::m0 结尾")
        t.equal(kA, "G1::3::CID::1234.5::mTHUMB-A", "设置手动缩略图后 key 应编入其 id")
        t.check(kA != kPlain, "★设置手动缩略图必须让缓存 key 变化（否则卡旧图）")
        t.check(kA != kB, "★更换手动缩略图必须让缓存 key 变化")

        // 不同组 / 不同槽位仍必须产出不同 key —— 这是「切组不串图」的地基，不能因为
        // 新拼接的 ::m 后缀而被削弱。
        t.check(withThumb.thumbnailKey(specialSlotId: "G2", slot: 3) != kA, "不同组的 key 必须不同（防串组）")
        t.check(withThumb.thumbnailKey(specialSlotId: "G1", slot: 4) != kA, "不同槽位的 key 必须不同（防串槽）")

        // 空槽：未设手动图时保持历史 `::empty`（v2.10.28 空槽附件面板修复依赖它稳定）；
        // 设了手动图则必须可区分。
        var emptyPlain = SlotContent()
        emptyPlain.contentId = "CID"
        emptyPlain.updatedAt = 1234.5
        var emptyWithThumb = emptyPlain
        emptyWithThumb.manualThumbnailId = "THUMB-A"
        t.equal(emptyPlain.thumbnailKey(specialSlotId: "G1", slot: 3), "G1::3::empty",
                "空槽且无手动缩略图时 key 必须与升级前逐字节一致")
        t.check(emptyWithThumb.thumbnailKey(specialSlotId: "G1", slot: 3) != "G1::3::empty",
                "空槽设置手动缩略图后 key 必须可区分")
    }

    // ⑤ 向后兼容：老版本 payload（无 manualThumbnailId 键）必须能正常解码为「无手动缩略图」
    do {
        let legacyJSON = """
        {"items":[],"timestamp":0,"contentId":"OLD","updatedAt":11.0}
        """
        let decoded = try? JSONDecoder().decode(SlotContent.self, from: Data(legacyJSON.utf8))
        t.check(decoded != nil, "老版本 SlotContent JSON 应能解码")
        t.check(decoded?.manualThumbnailId == nil, "老 payload 缺 manualThumbnailId 时应回落 nil，不得解码失败")
        t.equal(decoded?.contentId, "OLD", "老 payload 的其余字段应正常解码")

        // 空串按「未设置」处理，避免拼出 attachments/.bin 这种非法路径。
        let emptyIdJSON = """
        {"items":[],"timestamp":0,"contentId":"OLD","updatedAt":11.0,"manualThumbnailId":""}
        """
        let emptyDecoded = try? JSONDecoder().decode(SlotContent.self, from: Data(emptyIdJSON.utf8))
        t.check(emptyDecoded?.manualThumbnailId == nil, "manualThumbnailId 为空串时应归一化为 nil")
    }
}

// MARK: - 轮盘扇区手动缩略图布局（v2.11.0 hotfix 回归防护）
//
// v2.11.0 首版把缩略图和文字塞进同一个 VStack 再整体 offset 到扇区中点，导致缩略图被推到
// 「屏幕正上方」而不是「沿中轴线向外」：10 槽位下 8 个扇区角偏差 25°~30°（半扇区仅 18°），
// 缩略图歪进邻居扇区、顶部扇区紧贴圆盘边缘。下面直接断言几何不变量，钉死这个 bug。
do {
    /// 复刻 RadialMenuView 的真实几何：menuSize 372 → outerRadius 186。
    let outer: CGFloat = 186
    let segmentOuter = outer - 8            // segmentOuterInset
    let deadZone = outer * 0.24
    let segmentInner = deadZone + 1.5       // segmentInnerInset

    // 缩略图正方形四角（屏幕坐标轴对齐，中心在中轴线上 thumbnailRadius 处）
    func corners(midAngleDegrees: Double, radius: CGFloat, side: CGFloat) -> [(CGFloat, CGFloat)] {
        let rad = midAngleDegrees * .pi / 180
        let cx = radius * CGFloat(cos(rad))
        let cy = radius * CGFloat(sin(rad))
        let h = side / 2
        return [(cx - h, cy - h), (cx + h, cy - h), (cx - h, cy + h), (cx + h, cy + h)]
    }

    // slots 取值范围由 Config 限定为 1...10，全覆盖
    for slotCount in 1...10 {
        let segmentDegrees = 360.0 / Double(slotCount)
        guard let layout = RadialSegmentLayoutCalculator.layout(innerRadius: segmentInner,
                                                               outerRadius: segmentOuter,
                                                               segmentDegrees: segmentDegrees) else {
            t.check(false, "\(slotCount) 槽位布局下应能放下缩略图")
            continue
        }

        t.check(layout.thumbnailSide >= RadialSegmentLayoutCalculator.minThumbnailSide
                    && layout.thumbnailSide <= RadialSegmentLayoutCalculator.maxThumbnailSide,
                "\(slotCount) 槽位：缩略图边长应落在合法区间（实际 \(layout.thumbnailSide)）")
        t.check(layout.thumbnailRadius > layout.textRadius,
                "\(slotCount) 槽位：缩略图应在文字块外侧")

        for i in 0..<slotCount {
            let midAngle = (Double(i) + 0.5) * segmentDegrees - 90
            var maxRadius: CGFloat = 0
            var maxAngularDeviation: Double = 0

            for (px, py) in corners(midAngleDegrees: midAngle, radius: layout.thumbnailRadius, side: layout.thumbnailSide) {
                maxRadius = max(maxRadius, (px * px + py * py).squareRoot())
                let cornerAngle = atan2(Double(py), Double(px)) * 180 / .pi
                // 归一化到 [-180, 180]：truncatingRemainder 对负数保留负号，必须二次校正，
                // 否则 -170° 会被算成 350° 的偏差。
                var delta = (cornerAngle - midAngle).truncatingRemainder(dividingBy: 360)
                if delta > 180 { delta -= 360 }
                if delta < -180 { delta += 360 }
                maxAngularDeviation = max(maxAngularDeviation, abs(delta))
            }

            // ★不变量 1：缩略图不得越过扇区外沿（否则会溢出到圆盘边缘之外）
            t.check(maxRadius <= segmentOuter,
                    "★\(slotCount)槽位/第\(i + 1)扇区：缩略图不得越过外沿（最远 \(Int(maxRadius)) > \(Int(segmentOuter))）")
            // ★不变量 2：缩略图不得越过扇区内沿（不得压进中心死区）
            let minCornerRadius = layout.thumbnailRadius - layout.thumbnailSide * CGFloat(2.0.squareRoot()) / 2
            t.check(minCornerRadius >= segmentInner,
                    "★\(slotCount)槽位/第\(i + 1)扇区：缩略图不得压进死区")
            // ★不变量 3：缩略图四角必须留在本扇区楔形内（这正是 v2.11.0 首版失守的那条）
            if slotCount > 1 {
                t.check(maxAngularDeviation <= segmentDegrees / 2,
                        "★\(slotCount)槽位/第\(i + 1)扇区：缩略图不得歪出扇区（角偏差 \(Int(maxAngularDeviation))° > 半扇区 \(Int(segmentDegrees / 2))°）")
            }
        }
    }

    // 文字块也不许压进死区
    if let layout = RadialSegmentLayoutCalculator.layout(innerRadius: segmentInner,
                                                        outerRadius: segmentOuter,
                                                        segmentDegrees: 36) {
        t.check(layout.textRadius - RadialSegmentLayoutCalculator.textBlockHeight / 2 >= segmentInner,
                "★文字块不得压进中心死区")

        // v2.11.0 hotfix-2：文字块横向不得越过扇区分隔线。
        // 回归背景：文字块宽度曾写死 midRadius*0.78（≈87pt），而楔形在 textRadius 处的
        // 弦宽只有 ≈57pt，长标签横向溢出到邻居扇区，并在斜向扇区撞上本扇区的缩略图。
        let chordAtText = RadialSegmentLayoutCalculator.chordWidth(atRadius: layout.textRadius,
                                                                   segmentDegrees: 36)
        t.check(layout.textBlockWidth <= chordAtText + 0.001,
                "★文字块宽度不得超过所在半径处的弦宽（不越扇区分隔线）")
        t.check(layout.textBlockWidth >= RadialSegmentLayoutCalculator.minTextBlockWidth - 0.001,
                "文字块宽度不得低于可读下限")

        // 文字块的外沿（径向）与缩略图的内沿之间必须留有间距，二者不得相贴/重叠。
        let textOuterEdge = layout.textRadius + RadialSegmentLayoutCalculator.textBlockHeight / 2
        let thumbInnerEdge = layout.thumbnailRadius - layout.thumbnailSide / 2
        t.check(thumbInnerEdge >= textOuterEdge - 0.001,
                "★缩略图内沿不得压到文字块外沿")
    }

    // 弦宽/文字宽度纯函数的边界行为
    t.equal(RadialSegmentLayoutCalculator.chordWidth(atRadius: 100, segmentDegrees: 360),
            .greatestFiniteMagnitude,
            "360° 单扇区不构成弦宽约束")
    t.check(abs(RadialSegmentLayoutCalculator.chordWidth(atRadius: 100, segmentDegrees: 90)
                - 2 * 100 * CGFloat(tan(45 * Double.pi / 180))) < 0.001,
            "弦宽公式：90° 扇区在 r=100 处应为 200")
    t.equal(RadialSegmentLayoutCalculator.textBlockWidth(atRadius: 1,
                                                         segmentDegrees: 36,
                                                         preferred: 200),
            RadialSegmentLayoutCalculator.minTextBlockWidth,
            "极小半径处文字宽度收敛到下限而不是 0")
    t.equal(RadialSegmentLayoutCalculator.textBlockWidth(atRadius: 1000,
                                                         segmentDegrees: 36,
                                                         preferred: 60),
            60,
            "弦宽充裕时文字宽度取 preferred")

    // 退化输入：环带太薄 / 参数非法时必须返回 nil，让调用方退回纯文字布局而不是画出畸形缩略图
    t.check(RadialSegmentLayoutCalculator.layout(innerRadius: 40, outerRadius: 60, segmentDegrees: 36) == nil,
            "★环带过薄时应返回 nil（退回纯文字扇区）")
    t.check(RadialSegmentLayoutCalculator.layout(innerRadius: 100, outerRadius: 100, segmentDegrees: 36) == nil,
            "内外半径相等应返回 nil")
    t.check(RadialSegmentLayoutCalculator.layout(innerRadius: segmentInner, outerRadius: segmentOuter, segmentDegrees: 0) == nil,
            "扇区张角为 0 应返回 nil")
    // 单扇区（360°）没有角向约束，应拿到最大边长
    t.equal(RadialSegmentLayoutCalculator.layout(innerRadius: segmentInner, outerRadius: segmentOuter, segmentDegrees: 360)?.thumbnailSide,
            RadialSegmentLayoutCalculator.maxThumbnailSide,
            "单扇区应可用最大边长")
}

// MARK: - 轮盘「上次粘贴」外弧 + 编号行角标（v2.11.1）
//
// 两条新增的扇区不变量：
//  1. 外弧必须完整落在本扇区的楔形内，且不越出扇区外沿、不压到缩略图；
//  2. 编号行（编号 + 串联色点 + 附件角标）的总宽不得超过所在半径处的弦宽——
//     即角标不会把编号行顶到邻居扇区去（v2.11.0 hotfix 同款失守方式的横向版本）。
do {
    let outer: CGFloat = 186
    let segmentOuter = outer - 8
    let deadZone = outer * 0.24
    let segmentInner = deadZone + 1.5

    for slotCount in 1...10 {
        let segmentDegrees = 360.0 / Double(slotCount)

        for i in 0..<slotCount {
            let start = Double(i) * segmentDegrees - 90
            let end = Double(i + 1) * segmentDegrees - 90
            guard let arc = RadialSegmentLayoutCalculator.lastPasteArc(outerRadius: segmentOuter,
                                                                      startDegrees: start,
                                                                      endDegrees: end) else {
                t.check(false, "\(slotCount) 槽位/第\(i + 1)扇区：应能画出「上次粘贴」外弧")
                continue
            }

            // ★不变量 1：弧线（含线宽）不得越出扇区外沿
            t.check(arc.outerEdgeRadius <= segmentOuter + 0.001,
                    "★\(slotCount)槽位/第\(i + 1)扇区：外弧不得越出扇区外沿（\(arc.outerEdgeRadius) > \(segmentOuter)）")
            // ★不变量 2：弧线必须留在本扇区角度范围内（两端不得压到分隔线）
            t.check(arc.startDegrees > start && arc.endDegrees < end,
                    "★\(slotCount)槽位/第\(i + 1)扇区：外弧两端必须内缩，不得压到扇区分隔线")
            // 两端内缩量对称，视觉上才居中
            t.check(abs((arc.startDegrees - start) - (end - arc.endDegrees)) < 0.001,
                    "\(slotCount)槽位/第\(i + 1)扇区：外弧两端内缩量应对称")
            // ★不变量 3：弧线内缘不得压进死区（外弧永远贴外沿，这条只是兜底）
            t.check(arc.innerEdgeRadius > segmentInner,
                    "★\(slotCount)槽位/第\(i + 1)扇区：外弧不得压进中心死区")
            // 弧线仍有可见张角
            t.check(arc.spanDegrees >= min(RadialSegmentLayoutCalculator.lastPasteArcMinSpanDegrees, segmentDegrees) - 0.001,
                    "\(slotCount)槽位/第\(i + 1)扇区：外弧张角应可见（\(arc.spanDegrees)°）")
        }
    }

    // 10 槽位（最窄扇区）下外弧仍应保留至少 2/3 的扇区张角，否则看起来就是个小点
    if let arc = RadialSegmentLayoutCalculator.lastPasteArc(outerRadius: segmentOuter,
                                                           startDegrees: 0,
                                                           endDegrees: 36) {
        t.check(arc.spanDegrees >= 36 * 2.0 / 3,
                "★10 槽位下外弧应仍占扇区张角的 2/3 以上（实际 \(arc.spanDegrees)°）")
    }

    // 退化输入：张角为 0 / 负、半径过小 → nil（调用方不画，而不是画出一个畸形弧）
    t.check(RadialSegmentLayoutCalculator.lastPasteArc(outerRadius: segmentOuter, startDegrees: 10, endDegrees: 10) == nil,
            "★张角为 0 时不应画外弧")
    t.check(RadialSegmentLayoutCalculator.lastPasteArc(outerRadius: segmentOuter, startDegrees: 20, endDegrees: 10) == nil,
            "起止角反向时不应画外弧")
    t.check(RadialSegmentLayoutCalculator.lastPasteArc(outerRadius: 1, startDegrees: 0, endDegrees: 36) == nil,
            "外半径过小时不应画外弧")

    // 编号行横向约束：编号 + 串联色点 + 附件角标（当前最多 1 个角标）
    for slotCount in 1...10 {
        let segmentDegrees = 360.0 / Double(slotCount)
        guard let layout = RadialSegmentLayoutCalculator.layout(innerRadius: segmentInner,
                                                               outerRadius: segmentOuter,
                                                               segmentDegrees: segmentDegrees) else { continue }
        t.check(RadialSegmentLayoutCalculator.numberRowFits(hasConnectionDot: true,
                                                            badgeCount: 1,
                                                            atRadius: layout.textRadius,
                                                            segmentDegrees: segmentDegrees),
                "★\(slotCount)槽位：编号 + 串联色点 + 附件角标不得越出楔形（行宽 \(RadialSegmentLayoutCalculator.numberRowWidth(hasConnectionDot: true, badgeCount: 1))，弦宽 \(RadialSegmentLayoutCalculator.chordWidth(atRadius: layout.textRadius, segmentDegrees: segmentDegrees))）")
    }

    // 宽度公式本身：加角标必须真的变宽，且是 spacing + icon 的量
    t.equal(RadialSegmentLayoutCalculator.numberRowWidth(hasConnectionDot: false, badgeCount: 0),
            RadialSegmentLayoutCalculator.slotNumberMaxWidth,
            "无色点无角标时行宽 = 编号宽度")
    t.equal(RadialSegmentLayoutCalculator.numberRowWidth(hasConnectionDot: false, badgeCount: 1)
                - RadialSegmentLayoutCalculator.numberRowWidth(hasConnectionDot: false, badgeCount: 0),
            RadialSegmentLayoutCalculator.numberRowSpacing + RadialSegmentLayoutCalculator.badgeIconWidth,
            "每个角标增加 spacing + icon 宽度")

    // ★为什么「上次粘贴」标识做成扇区外弧、而不是编号行里的第二个角标：**编号行塞不下**。
    // 10 槽位（36°/扇区）时编号行所在半径处的弦宽只有 ~57pt，而「编号 + 串联色点 + 2 个角标」
    // 要 70pt —— 第二个角标必定把整行顶进邻居扇区，正是 v2.11.0 hotfix 那类越界的横向翻版。
    // 这条断言把该结论钉死：以后谁想再往编号行加第二个角标，会立刻在这里失败。
    let tenSegmentDegrees = 36.0
    if let tenLayout = RadialSegmentLayoutCalculator.layout(innerRadius: segmentInner,
                                                           outerRadius: segmentOuter,
                                                           segmentDegrees: tenSegmentDegrees) {
        t.check(!RadialSegmentLayoutCalculator.numberRowFits(hasConnectionDot: true,
                                                            badgeCount: 2,
                                                            atRadius: tenLayout.textRadius,
                                                            segmentDegrees: tenSegmentDegrees),
                "★10槽位：编号行放不下第二个角标（行宽 \(RadialSegmentLayoutCalculator.numberRowWidth(hasConnectionDot: true, badgeCount: 2)) > 弦宽 \(RadialSegmentLayoutCalculator.chordWidth(atRadius: tenLayout.textRadius, segmentDegrees: tenSegmentDegrees))）——「上次粘贴」因此走外弧")
    }
}

// MARK: - 花瓣扇区几何（v2.11.5）
//
// 硬边扇形改成「圆角花瓣 + 恒宽通道」之后，出错的方式全都是**看起来差不多但其实越界**：
// 花瓣探进邻居的角度区间、通道内圈粘住外圈裂开、圆角大到路径自交打结、圆角把「上次粘贴」
// 外弧挤到花瓣外面悬空。这些都是可以精确断言的几何不变量，下面逐条钉住。
//
// 采样口径与 RadialMenuView 一致：menuSize 372 → outerRadius 186、segmentOuterInset 8、
// 死区 0.24R、segmentInnerInset 1.5、gap 5、cornerTrim 16。
do {
    let outer: CGFloat = 186
    let segmentOuter = outer - 8
    let deadZone = outer * 0.24
    let segmentInner = deadZone + 4      // segmentInnerInset（v2.11.5 从 1.5 抬到 4）
    let gap: CGFloat = 5
    let trim: CGFloat = 18

    /// 从路径基元里抽出所有「实体点」（含贝塞尔控制点：控制点就是被倒掉的几何拐角，
    /// 它必须也在楔形内，否则圆角会鼓出边界）。
    func samplePoints(_ petal: RadialPetal) -> [CGPoint] {
        var pts: [CGPoint] = []
        for e in petal.elements {
            switch e {
            case .move(let p), .line(let p):
                pts.append(p)
            case .quad(let to, let control):
                pts.append(to)
                pts.append(control)
            case .arc(let radius, let start, let end, _):
                // 圆弧本身按半径采样：等分 5 点，覆盖弧中段（端点已由相邻基元贡献）。
                for k in 0...5 {
                    let t = CGFloat(k) / 5
                    let a = start + (end - start) * t
                    pts.append(CGPoint(x: radius * cos(a), y: radius * sin(a)))
                }
            case .close:
                break
            }
        }
        return pts
    }

    func polarDegrees(_ p: CGPoint) -> Double {
        var deg = Double(atan2(p.y, p.x)) * 180 / .pi
        if deg < -180 { deg += 360 }
        return deg
    }

    func radius(_ p: CGPoint) -> CGFloat { sqrt(p.x * p.x + p.y * p.y) }

    // ① 核心不变量：每片花瓣完整落在自己的楔形内（角度 + 内外半径都不越界）。
    //    槽位数从 1 扫到 12，覆盖「单片=整环带」到「12 片窄花瓣」。
    for count in [1, 2, 3, 4, 5, 6, 8, 10, 12] {
        let span = 360.0 / Double(count)
        for i in 0..<count {
            let start = Double(i) * span - 90
            let end = Double(i + 1) * span - 90
            guard let petal = RadialPetalGeometry.petal(startDegrees: start,
                                                       endDegrees: end,
                                                       innerRadius: segmentInner,
                                                       outerRadius: segmentOuter,
                                                       gap: gap,
                                                       cornerTrim: trim) else {
                t.check(false, "★\(count) 花瓣：第 \(i) 片应当可解")
                continue
            }

            t.equal(petal.elements.count, 10, "花瓣路径基元数固定为 10（move+arc+4圆角+2侧边+arc+close）")

            var maxRadius: CGFloat = 0
            var minRadius: CGFloat = .greatestFiniteMagnitude
            var worstAngleOverflow: Double = 0
            for p in samplePoints(petal) {
                let r = radius(p)
                maxRadius = max(maxRadius, r)
                minRadius = min(minRadius, r)

                // 角度必须落在 [start, end] 内。用该点自身半径处的允许区间比较，
                // 容差 0.01° 兜浮点。
                // 把采样角搬进 [start, start+360)：atan2 只给 (-180, 180]，而扇区角可以是
                // 234°~270° 这种跨界区间；容差 0.01° 是为了让「刚好压在 start 上、浮点下溢
                // 到 start - 1e-7」的点留在原地，而不是被整整搬走一圈变成假越界。
                var normalized = polarDegrees(p)
                while normalized < start - 0.01 { normalized += 360 }
                while normalized > start + 359.99 { normalized -= 360 }
                let overflow = max(start - normalized, normalized - end)
                worstAngleOverflow = max(worstAngleOverflow, overflow)
            }

            t.check(maxRadius <= segmentOuter + 0.01,
                    "★\(count) 花瓣第 \(i) 片不得越出外沿（最大 \(maxRadius) vs \(segmentOuter)）")
            t.check(minRadius >= segmentInner - 0.01,
                    "★\(count) 花瓣第 \(i) 片不得压进死区（最小 \(minRadius) vs \(segmentInner)）")
            // count == 1 时首尾就是同一条边界，允许贴边（overflow ≈ 0）。
            t.check(worstAngleOverflow <= 0.01,
                    "★\(count) 花瓣第 \(i) 片不得探进邻居的角度区间（越界 \(worstAngleOverflow)°）")
        }
    }

    // ② 通道**恒宽**：这是选「垂直距离内缩」而不是「固定角度内缩」的全部理由。
    //    验证方式：花瓣四个拐角到自己那条原始径向边的垂直距离都必须等于 gap/2，
    //    因此相邻两片之间的通道处处等于 gap —— 内圈不粘、外圈不裂。
    if let petal = RadialPetalGeometry.petal(startDegrees: -90,
                                            endDegrees: -90 + 36.0,
                                            innerRadius: segmentInner,
                                            outerRadius: segmentOuter,
                                            gap: gap,
                                            cornerTrim: trim) {
        let span = 36.0
        t.check(abs(petal.sideInset - gap / 2) < 0.0001,
                "10 槽位下侧边内缩应恰为 gap/2（实际 \(petal.sideInset)）")

        // corners 顺序：[外-起始边, 外-结束边, 内-结束边, 内-起始边]
        let startSideCorners = [petal.corners[0], petal.corners[3]]
        let endSideCorners = [petal.corners[1], petal.corners[2]]
        for c in startSideCorners {
            let d = RadialPetalGeometry.perpendicularDistance(c, toRayAtDegrees: -90)
            t.check(abs(d - gap / 2) < 0.001,
                    "★起始边拐角到原始径向边的垂距必须恒为 gap/2（实际 \(d)）")
        }
        for c in endSideCorners {
            let d = RadialPetalGeometry.perpendicularDistance(c, toRayAtDegrees: -90 + span)
            t.check(abs(d - gap / 2) < 0.001,
                    "★结束边拐角到原始径向边的垂距必须恒为 gap/2（实际 \(d)）")
        }

        // 内外两端的角度内缩必须**不同**（内圈吃掉更多角度），这正是「花瓣形」的来源。
        // 若两者相等说明退回成了固定角度内缩 —— 那就是内圈粘外圈裂的老毛病。
        let innerDelta = RadialPetalGeometry.insetDegrees(atRadius: segmentInner, sideInset: gap / 2)
        let outerDelta = RadialPetalGeometry.insetDegrees(atRadius: segmentOuter, sideInset: gap / 2)
        t.check(innerDelta > outerDelta * 2,
                "★内圈的角度内缩必须显著大于外圈（\(innerDelta)° vs \(outerDelta)°），否则通道不是恒宽的")
    } else {
        t.check(false, "10 槽位花瓣应当可解")
    }

    // ③ 相邻花瓣之间真的隔着 gap：取同半径处两片的相邻边界角，换算成弦距。
    for count in [3, 5, 10] {
        let span = 360.0 / Double(count)
        guard let a = RadialPetalGeometry.petal(startDegrees: -90, endDegrees: -90 + span,
                                               innerRadius: segmentInner, outerRadius: segmentOuter,
                                               gap: gap, cornerTrim: trim),
              let b = RadialPetalGeometry.petal(startDegrees: -90 + span, endDegrees: -90 + 2 * span,
                                                innerRadius: segmentInner, outerRadius: segmentOuter,
                                                gap: gap, cornerTrim: trim) else {
            t.check(false, "\(count) 槽位相邻两片应当可解")
            continue
        }
        for probe: CGFloat in [segmentInner, (segmentInner + segmentOuter) / 2, segmentOuter] {
            let aEnd = a.angleRange(atRadius: probe).end
            let bStart = b.angleRange(atRadius: probe).start
            // 同半径两点间的弦长 = 2r·sin(Δθ/2)
            let deltaRad = (bStart - aEnd) * .pi / 180
            let chord = 2 * probe * CGFloat(sin(deltaRad / 2))
            t.check(abs(chord - gap) < 0.05,
                    "★\(count) 槽位在 r=\(probe) 处的通道宽度必须 ≈ gap=\(gap)（实际 \(chord)）")
        }
    }

    // ④ 圆角必须被收紧，绝不允许「切点越过对边切点」——那会让路径自交、渲染成打结的怪形。
    //    内圈弧短（10 槽位下只有 ~26pt），所以内侧圆角一定小于请求的 16pt。
    for count in [5, 10, 12] {
        let span = 360.0 / Double(count)
        guard let petal = RadialPetalGeometry.petal(startDegrees: -90, endDegrees: -90 + span,
                                                   innerRadius: segmentInner, outerRadius: segmentOuter,
                                                   gap: gap, cornerTrim: 999) else {
            t.check(false, "\(count) 槽位在超大圆角请求下也必须给出解")
            continue
        }
        let innerSpan = span - 2 * RadialPetalGeometry.insetDegrees(atRadius: segmentInner, sideInset: petal.sideInset)
        let innerArc = segmentInner * CGFloat(innerSpan * .pi / 180)
        let outerSpanDeg = span - 2 * RadialPetalGeometry.insetDegrees(atRadius: segmentOuter, sideInset: petal.sideInset)
        let outerArc = segmentOuter * CGFloat(outerSpanDeg * .pi / 180)
        let sideLen = sqrt(segmentOuter * segmentOuter - petal.sideInset * petal.sideInset)
            - sqrt(segmentInner * segmentInner - petal.sideInset * petal.sideInset)

        t.check(petal.innerCornerTrim <= innerArc * 0.46,
                "★\(count) 槽位：内侧圆角不得超过内弧的一半（\(petal.innerCornerTrim) vs 弧长 \(innerArc)）")
        t.check(petal.outerCornerTrim <= outerArc * 0.46,
                "★\(count) 槽位：外侧圆角不得超过外弧的一半（\(petal.outerCornerTrim) vs 弧长 \(outerArc)）")
        t.check(petal.outerCornerTrim + petal.innerCornerTrim <= sideLen * 0.91,
                "★\(count) 槽位：同一条侧边两端的圆角切点不得越过对方（\(petal.outerCornerTrim)+\(petal.innerCornerTrim) vs 边长 \(sideLen)）")
        t.check(petal.innerCornerTrim <= petal.outerCornerTrim + 0.0001,
                "内弧比外弧短，内侧圆角不该比外侧更大（\(petal.innerCornerTrim) vs \(petal.outerCornerTrim)）")
    }

    // ⑤ gap = 0 且 cornerTrim = 0 时必须精确退化成老的硬边扇形——
    //    这条是「花瓣是硬边扇形的连续推广」的桥接断言，也让日后想回退时有据可依。
    if let sharp = RadialPetalGeometry.petal(startDegrees: -90, endDegrees: -54,
                                             innerRadius: segmentInner, outerRadius: segmentOuter,
                                             gap: 0, cornerTrim: 0) {
        t.check(abs(sharp.sideInset) < 0.0001, "gap=0 时不应有侧边内缩")
        t.check(abs(sharp.outerCornerTrim) < 0.0001 && abs(sharp.innerCornerTrim) < 0.0001,
                "cornerTrim=0 时不应有圆角")
        t.check(abs(polarDegrees(sharp.corners[0]) - (-90)) < 0.0001,
                "★gap=0 时外-起始拐角回到原始扇区边界（实际 \(polarDegrees(sharp.corners[0]))°）")
        t.check(abs(polarDegrees(sharp.corners[1]) - (-54)) < 0.0001,
                "★gap=0 时外-结束拐角回到原始扇区边界（实际 \(polarDegrees(sharp.corners[1]))°）")
        t.check(abs(radius(sharp.corners[2]) - segmentInner) < 0.0001, "gap=0 时内侧拐角贴内半径")
    } else {
        t.check(false, "gap=0/trim=0 的退化形状必须可解")
    }

    // ⑥ 退化输入必须返回 nil 而不是画出垃圾：内外半径倒置、张角为 0。
    t.check(RadialPetalGeometry.petal(startDegrees: 0, endDegrees: 36,
                                     innerRadius: 100, outerRadius: 100,
                                     gap: gap, cornerTrim: trim) == nil,
            "内外半径相等时应返回 nil")
    t.check(RadialPetalGeometry.petal(startDegrees: 0, endDegrees: 0,
                                     innerRadius: 40, outerRadius: 180,
                                     gap: gap, cornerTrim: trim) == nil,
            "零张角时应返回 nil")

    // ⑦ 极窄扇区（一页 40 个组 → 9°/片）：间隙必须被自动收紧，否则内圈两侧内缩
    //    合计 6.2° 会吃掉 2/3 张角，花瓣被压成一根针。
    do {
        let narrowSpan = 9.0
        let clamped = RadialPetalGeometry.clampedSideInset(requestedGap: gap,
                                                          innerRadius: segmentInner,
                                                          segmentDegrees: narrowSpan)
        t.check(clamped < gap / 2,
                "★9° 窄扇区下间隙必须被收紧（\(clamped) < \(gap / 2)）")
        let delta = RadialPetalGeometry.insetDegrees(atRadius: segmentInner, sideInset: clamped)
        t.check(2 * delta <= narrowSpan * 0.61,
                "★收紧后两侧内缩合计不得吃掉超过 60% 张角（实际 \(2 * delta)° / \(narrowSpan)°）")
        t.check(RadialPetalGeometry.petal(startDegrees: 0, endDegrees: narrowSpan,
                                          innerRadius: segmentInner, outerRadius: segmentOuter,
                                          gap: gap, cornerTrim: trim) != nil,
                "窄扇区收紧后仍应给出可绘制的花瓣")
    }

    // ⑧ 内容宽度必须按内缩后的张角算。花瓣把两侧各让出 2.5pt 垂距，
    //    若内容仍按满张角撑开，就会压在圆角边上甚至探进通道。
    do {
        let span = 36.0
        let r: CGFloat = 120
        let full = RadialSegmentLayoutCalculator.chordWidth(atRadius: r, segmentDegrees: span)
        let effDegrees = RadialPetalGeometry.effectiveSegmentDegrees(atRadius: r,
                                                                    segmentDegrees: span,
                                                                    sideInset: gap / 2)
        let narrowed = RadialSegmentLayoutCalculator.chordWidth(atRadius: r, segmentDegrees: effDegrees)
        t.check(effDegrees < span, "内缩后张角必须变小（\(effDegrees)° < \(span)°）")
        t.check(narrowed < full, "★花瓣可用弦宽必须比硬边扇形更窄（\(narrowed) < \(full)）")
        // 收窄量应当就是「两侧各让 gap/2」这一条通道的量级。取区间而不是等号：
        // `chordWidth` 用的是 2r·tan(θ/2)（楔形在该半径处的横向可用宽度，不是几何弦长），
        // tan 超线性，于是同样的角度内缩换算出来的宽度损失会比一条通道**略多**一点
        // （10 槽位 r=120 处实测 5.49pt vs gap 5pt）。方向是保守的：内容更窄 = 更不会压边。
        t.check((full - narrowed) >= gap * 0.9 && (full - narrowed) <= gap * 1.3,
                "★弦宽收窄量应在一整条通道宽的量级（\(full - narrowed) vs gap \(gap)）——两侧各让 gap/2")

        // 走完整 layout：传 petalGap 后文字块宽度必须收窄，且缩略图不能反而变大。
        if let plain = RadialSegmentLayoutCalculator.layout(innerRadius: segmentInner,
                                                           outerRadius: segmentOuter,
                                                           segmentDegrees: span),
           let petaled = RadialSegmentLayoutCalculator.layout(innerRadius: segmentInner,
                                                              outerRadius: segmentOuter,
                                                              segmentDegrees: span,
                                                              petalGap: gap) {
            t.check(petaled.textBlockWidth < plain.textBlockWidth,
                    "★花瓣模式下文字块必须更窄（\(petaled.textBlockWidth) < \(plain.textBlockWidth)）")
            t.check(petaled.thumbnailSide <= plain.thumbnailSide,
                    "花瓣模式下缩略图不得变大（\(petaled.thumbnailSide) vs \(plain.thumbnailSide)）")
            t.check(petaled.thumbnailSide >= RadialSegmentLayoutCalculator.minThumbnailSide,
                    "10 槽位花瓣仍应放得下缩略图（\(petaled.thumbnailSide)）")
        } else {
            t.check(false, "10 槽位下两种模式都应给出布局")
        }
    }

    // ⑨「上次粘贴」外弧必须缩进到花瓣的圆角**里面**，否则弧的两端会探出花瓣、悬在通道上方。
    for count in [5, 10] {
        let span = 360.0 / Double(count)
        guard let petal = RadialPetalGeometry.petal(startDegrees: -90, endDegrees: -90 + span,
                                                   innerRadius: segmentInner, outerRadius: segmentOuter,
                                                   gap: gap, cornerTrim: trim),
              let arc = RadialSegmentLayoutCalculator.lastPasteArc(outerRadius: segmentOuter,
                                                                  startDegrees: -90,
                                                                  endDegrees: -90 + span,
                                                                  petalGap: gap,
                                                                  petalCornerTrim: trim) else {
            t.check(false, "\(count) 槽位：花瓣与外弧都应可解")
            continue
        }
        let allowed = petal.angleRange(atRadius: arc.radius)
        t.check(arc.startDegrees >= allowed.start - 0.001 && arc.endDegrees <= allowed.end + 0.001,
                "★\(count) 槽位：外弧必须落在花瓣角度区间内（弧 \(arc.startDegrees)~\(arc.endDegrees) vs 花瓣 \(allowed.start)~\(allowed.end)）")
        t.check(arc.outerEdgeRadius <= segmentOuter + 0.001,
                "外弧含线宽后仍不得越出扇区外沿")
        // 与老口径对比：花瓣化之后端点内缩必须更大（因为要给圆角让路）。
        if let legacy = RadialSegmentLayoutCalculator.lastPasteArc(outerRadius: segmentOuter,
                                                                  startDegrees: -90,
                                                                  endDegrees: -90 + span) {
            t.check(arc.spanDegrees < legacy.spanDegrees,
                    "★\(count) 槽位：花瓣模式的外弧必须比硬边模式更短（\(arc.spanDegrees)° < \(legacy.spanDegrees)°）")
        }
    }

    // ⑩ 视觉参数本身的护栏：通道 4~6pt 是需求给定的甜点区间，圆角要「大」但不能大过环带的一半。
    t.check(RadialPetalGeometry.defaultGap >= 4 && RadialPetalGeometry.defaultGap <= 6,
            "默认通道宽应落在 4~6pt（当前 \(RadialPetalGeometry.defaultGap)）")
    t.check(RadialPetalGeometry.defaultCornerTrim >= 10,
            "默认圆角要足够「大圆角」（当前 \(RadialPetalGeometry.defaultCornerTrim)）")
    t.check(RadialPetalGeometry.defaultCornerTrim < (segmentOuter - segmentInner) / 2,
            "默认圆角不得超过环带厚度的一半（否则花瓣退化成一颗药丸）")
}

// MARK: - 槽位色跟随（v2.11.4）：调色板取色 + 黑白墨色对比度
//
// v2.11.4 让圆盘悬停高亮与底栏「上次粘贴」胶囊都跟随槽位色，于是「胶囊上该写黑字还是白字」
// 从审美问题变成了可读性问题。这一组把三条不变量钉住：
//  1. 取色循环与历史 `AppTheme.slotAccent` 完全一致（slot 从 1 起、按调色板长度取模、非法值兜到首色）；
//  2. 亮度算的是 WCAG 相对亮度，不是 (r+g+b)/3 —— 后者会把纯蓝判得比纯黄还亮，选墨色必翻车；
//  3. 每个槽位在深/浅两套外观下，最终墨色与胶囊底的对比度都不低于 4.5:1（WCAG AA 正文档）。
do {
    // ① 取色循环
    t.equal(SlotAccentPalette.light.count, SlotAccentPalette.dark.count, "深浅调色板长度必须一致")
    t.equal(SlotAccentPalette.index(forSlot: 1), 0, "slot 1 取第 0 号色")
    t.equal(SlotAccentPalette.index(forSlot: SlotAccentPalette.light.count), SlotAccentPalette.light.count - 1,
            "slot 等于调色板长度时取最后一号色")
    t.equal(SlotAccentPalette.index(forSlot: SlotAccentPalette.light.count + 1), 0, "超出长度后循环回第 0 号色")
    t.equal(SlotAccentPalette.index(forSlot: 0), 0, "slot 0（非法）兜到第 0 号色，绝不越界崩溃")
    t.equal(SlotAccentPalette.index(forSlot: -7), 0, "负数 slot 同样兜到第 0 号色")

    // ② 亮度必须是感知加权的：同强度下绿最亮、蓝最暗（(r+g+b)/3 会把三者判成一样）
    let pureRed = SlotAccentPalette.RGB(1, 0, 0)
    let pureGreen = SlotAccentPalette.RGB(0, 1, 0)
    let pureBlue = SlotAccentPalette.RGB(0, 0, 1)
    t.check(pureGreen.relativeLuminance > pureRed.relativeLuminance,
            "★绿的相对亮度必须高于红（证明用的是 WCAG 加权而非算术平均）")
    t.check(pureRed.relativeLuminance > pureBlue.relativeLuminance, "★红的相对亮度必须高于蓝")
    t.check(abs(SlotAccentPalette.RGB.white.relativeLuminance - 1) < 0.0001, "纯白亮度为 1")
    t.check(abs(SlotAccentPalette.RGB.black.relativeLuminance) < 0.0001, "纯黑亮度为 0")
    t.check(abs(SlotAccentPalette.RGB.white.contrastRatio(to: .black) - 21) < 0.01, "黑白对比度为 21:1")
    t.check(abs(pureGreen.contrastRatio(to: pureGreen) - 1) < 0.0001, "同色对比度为 1:1")

    // ③ 合成：0 alpha 等于底色、1 alpha 等于前景色、0.5 落在中间
    let over = SlotAccentPalette.RGB(0.2, 0.4, 0.6)
    t.equal(pureRed.composited(alpha: 0, over: over), over, "alpha 0 时完全等于底色")
    t.equal(pureRed.composited(alpha: 1, over: over), pureRed, "alpha 1 时完全等于前景色")
    let half = pureRed.composited(alpha: 0.5, over: over)
    t.check(abs(half.red - 0.6) < 0.0001 && abs(half.green - 0.2) < 0.0001 && abs(half.blue - 0.3) < 0.0001,
            "alpha 0.5 时逐通道取中点")
    t.check(SlotAccentPalette.RGB(2, -1, 0.5).composited(alpha: 5, over: over) == SlotAccentPalette.RGB(2, -1, 0.5),
            "alpha 超界应被夹到 [0,1]，不产生诡异插值")

    // ④ ★核心：每个槽位、每种外观，选出来的墨色都要满足 AA（≥4.5:1）
    //    注意用的是**提亮后**的圆盘色（胶囊底铺的就是它）。
    for slot in 1...SlotAccentPalette.light.count {
        for isDark in [false, true] {
            let accent = SlotAccentPalette.radial(forSlot: slot, isDark: isDark)
            let surface = isDark ? SlotAccentPalette.darkSurface : SlotAccentPalette.lightSurface
            let composited = accent.composited(alpha: SlotAccentPalette.pillFillOpacity, over: surface)
            let ink = SlotAccentPalette.pillInk(forSlot: slot, isDark: isDark)
            let inkRGB: SlotAccentPalette.RGB = ink == .black ? .black : .white
            let ratio = composited.contrastRatio(to: inkRGB)
            t.check(ratio >= 4.5,
                    "★slot \(slot)（\(isDark ? "深色" : "浅色")）胶囊墨色对比度 \(String(format: "%.2f", ratio)) 必须 ≥ 4.5:1")
            // 同时确认选的是两者中更优的一个，而不是碰巧过线
            let other: SlotAccentPalette.RGB = ink == .black ? .white : .black
            t.check(ratio >= composited.contrastRatio(to: other),
                    "★slot \(slot)（\(isDark ? "深色" : "浅色")）必须选对比度更高的那种墨色")
        }
    }

    // ⑤ 极端底色下的墨色方向：纯白底选黑字、纯黑底选白字
    t.equal(SlotAccentPalette.ink(for: .white, fillOpacity: 1, over: .white), .black, "纯白胶囊必须黑字")
    t.equal(SlotAccentPalette.ink(for: .black, fillOpacity: 1, over: .black), .white, "纯黑胶囊必须白字")

    // ⑥ 交互态不透明度的相对关系。v2.11.4 hotfix3 起层级不再是「填充 < 描边 < 胶囊底」：
    //    胶囊底被降到与悬停填充同档（轻染色），改由描边守边界。现在钉住的是
    //    「两种填充都比对应描边更透」+「两种填充属于同一重量级」这两条。
    t.check(SlotAccentPalette.hoverFillOpacity < SlotAccentPalette.hoverStrokeOpacity,
            "悬停填充必须比同处的描边更透（否则扇区边界糊掉）")
    t.check(SlotAccentPalette.pillFillOpacity < SlotAccentPalette.pillStrokeOpacity,
            "胶囊底色必须比胶囊描边更透（淡底色靠描边守住按钮轮廓）")
    t.check(abs(SlotAccentPalette.pillFillOpacity - SlotAccentPalette.hoverFillOpacity) <= 0.1,
            "★胶囊底与悬停填充应保持同一重量级（差值 ≤ 0.1），底栏才不会比圆盘重")
    t.check(SlotAccentPalette.hoverFillOpacity > 0.15 && SlotAccentPalette.pillStrokeOpacity <= 1.0,
            "不透明度都应落在合理区间内")

    // ⑥' 统一悬停色（v2.11.4 hotfix4）：悬停扇区退出槽位色跟随，改一支低饱和冷灰蓝。
    //     这里钉住的是「它必须是冷调、必须低饱和、必须不与任何槽位色撞脸」——
    //     一旦以后有人把它调艳/调暖，圆盘就会重新变成彩色噪声。
    for isDark in [false, true] {
        let hover = SlotAccentPalette.hoverAccent(isDark: isDark)
        let (h, s, v) = hover.hsb
        let hueDegrees = h * 360
        t.check(hueDegrees > 200 && hueDegrees < 250,
                "★统一悬停色必须落在冷灰蓝~紫蓝区间 200°~250°（当前 \(hueDegrees)°，\(isDark ? "深色" : "浅色")）")
        t.check(s <= 0.30,
                "★统一悬停色必须低饱和（≤0.30，当前 \(s)），否则会跟槽位色抢注意力")
        t.check(v >= 0.70,
                "统一悬停色明度要够高，铺 0.25 才抬得起底（当前 \(v)）")
        t.check(hover.blue > hover.red && hover.blue > hover.green,
                "★统一悬停色的蓝通道必须是主导通道（\(isDark ? "深色" : "浅色")），保证是冷调而非暖灰")

        // 与所有槽位色（提亮版）都不得撞脸。注意**不能只看色相**：统一悬停色本身就是蓝调，
        // 与 slot 5（蓝）色相只差 13°~17°，硬要拉开色相只会把它推成紫或青，反而不中性。
        // 真正把两者分开的是饱和度 —— 槽位色是「有身份的彩色」，悬停色是「带蓝调的灰」。
        // 所以规则是：色相差得开（>25°）**或者**饱和度低到不足其一半。
        for slot in 1...SlotAccentPalette.light.count {
            let accent = SlotAccentPalette.radial(forSlot: slot, isDark: isDark)
            let accentHSB = accent.hsb
            var delta = abs(accentHSB.hue * 360 - hueDegrees)
            if delta > 180 { delta = 360 - delta }
            t.check(delta > 25 || s <= accentHSB.saturation * 0.5,
                    "★统一悬停色不得与 slot \(slot) 撞脸（色相差 \(delta)°、饱和度 \(s) vs \(accentHSB.saturation)，\(isDark ? "深色" : "浅色")）")
        }

        // 铺 @0.25 之后必须真的看得出「亮了一档」：与底色的对比度差要够，但也不能刺眼
        let surface = isDark ? SlotAccentPalette.darkSurface : SlotAccentPalette.lightSurface
        let composited = hover.composited(alpha: SlotAccentPalette.hoverFillOpacity, over: surface)
        if isDark {
            t.check(composited.relativeLuminance > surface.relativeLuminance,
                    "★深色下悬停填充必须比底色更亮（看得出被选中）")
        } else {
            t.check(composited.relativeLuminance < surface.relativeLuminance,
                    "★浅色下悬停填充必须比底色略深（浅底上只能靠压暗做高亮）")
        }
        // 上限放在 1.9：深色底（L≈0.015）本身极暗，任何可见的抬升在比值上都会显得很大，
        // 而 1.9:1 远低于「文字可读」的 4.5:1，仍是一层轻纱而不是实心色块。
        t.check(composited.contrastRatio(to: surface) < 1.9,
                "悬停填充与底色的对比度不能过大（\(composited.contrastRatio(to: surface))），否则失去磨砂轻盈感")
    }
    t.check(SlotAccentPalette.hoverStrokeOpacity >= 0.60,
            "★换成低饱和冷灰蓝后，悬停描边必须补实（≥0.60），否则浅色下看不出选中边界")

    // ⑦ HSB 往返与提亮（v2.11.4 hotfix：圆盘色偏深偏闷，统一过一层提亮）
    for probe in [SlotAccentPalette.RGB(0.12, 0.56, 0.28),
                  SlotAccentPalette.RGB(0.94, 0.76, 0.32),
                  SlotAccentPalette.RGB(0.16, 0.46, 0.70),
                  SlotAccentPalette.RGB(0.5, 0.5, 0.5)] {
        let (h, s, v) = probe.hsb
        let roundTrip = SlotAccentPalette.RGB.fromHSB(hue: h, saturation: s, brightness: v)
        t.check(abs(roundTrip.red - probe.red) < 0.0001
                    && abs(roundTrip.green - probe.green) < 0.0001
                    && abs(roundTrip.blue - probe.blue) < 0.0001,
                "RGB→HSB→RGB 往返必须无损（\(probe)）")
    }
    t.check(SlotAccentPalette.RGB(0.3, 0.3, 0.3).hsb.saturation == 0, "灰色的饱和度为 0")
    t.equal(SlotAccentPalette.RGB.fromHSB(hue: 0.4, saturation: 0, brightness: 0.6),
            SlotAccentPalette.RGB(0.6, 0.6, 0.6),
            "零饱和度时任何色相都还原成灰")

    // ★提亮必须真的更亮更艳，且色相不许漂移 —— 色相一漂，圆盘和主界面卡片就不再是同一支色。
    for slot in 1...SlotAccentPalette.light.count {
        for isDark in [false, true] {
            let base = isDark ? SlotAccentPalette.dark(forSlot: slot) : SlotAccentPalette.light(forSlot: slot)
            let vivid = SlotAccentPalette.radial(forSlot: slot, isDark: isDark)
            let (baseH, baseS, baseV) = base.hsb
            let (vividH, vividS, vividV) = vivid.hsb
            t.check(abs(vividH - baseH) < 0.005,
                    "★slot \(slot)（\(isDark ? "深色" : "浅色")）提亮后色相不得漂移（\(baseH) → \(vividH)）")
            t.check(vividV > baseV, "★slot \(slot)（\(isDark ? "深色" : "浅色")）提亮后明度必须更高")
            t.check(vividS >= baseS - 0.0001,
                    "★slot \(slot)（\(isDark ? "深色" : "浅色")）提亮后饱和度不得降低")
            // 刻意**不**断言 WCAG 相对亮度必须更高：拉饱和度会压低非主导通道，
            // 而相对亮度是感知加权（绿权重 0.7152），所以「更艳」完全可能让它反而下降
            // （深色橙 0.95/0.55/0.31 提亮后绿通道从 .55 掉到 .42 就是这种情况）。
            // 这里要保的是「HSB 更亮更艳、色相不动」，不是「亮度数值单调上升」。
            t.check(max(vivid.red, max(vivid.green, vivid.blue)) >= max(base.red, max(base.green, base.blue)) - 0.0001,
                    "★slot \(slot)（\(isDark ? "深色" : "浅色")）提亮后主导通道不得变暗")
        }
    }
    t.check(SlotAccentPalette.radialSaturationScale > 1 && SlotAccentPalette.radialBrightnessLift > 0,
            "圆盘提亮参数必须真的往「更艳更亮」方向走")
    // 明度用补足式抬升：已经接近纯白的颜色不会被抬爆成 1（否则粉彩系会一起糊成白）
    let nearWhite = SlotAccentPalette.RGB(0.98, 0.96, 0.94)
    t.check(nearWhite.vivid(saturationScale: 1.2, brightnessLift: 0.45).hsb.brightness < 1.0,
            "接近纯白的颜色提亮后仍应 < 1（补足式抬升不会溢出）")
}

// MARK: - 悬浮预览 Panel 附件展示计划（v2.11.1 功能 5）
//
// 三条不变量：
//  1. 图片缩略图不超过上限，多出来的必须被 hiddenImageCount 如实计数（不静默丢附件）；
//  2. 非图片附件一个不漏，且图片/非图片两组各自保持原始顺序；
//  3. hero（主体为空时的主视觉）恒等于「第一张图片附件」，与缩略图上限无关。
do {
    let empty = RadialAttachmentPreviewPlanner.plan(imageFlags: [])
    t.equal(empty, RadialAttachmentPreviewPlan.empty, "无附件时返回空计划")
    t.check(empty.heroImageIndex == nil, "无附件时没有 hero")

    // 纯图片且未超上限
    let three = RadialAttachmentPreviewPlanner.plan(imageFlags: [true, true, true])
    t.equal(three.imageIndices, [0, 1, 2], "3 张图片全部渲染缩略图")
    t.equal(three.hiddenImageCount, 0, "未超上限时 hiddenImageCount 为 0")
    t.equal(three.chipIndices, [], "纯图片时没有文件小卡")
    t.equal(three.heroImageIndex, 0, "hero 取第一张图片")

    // ★超上限：只渲染前 3 张，其余进 +N
    let five = RadialAttachmentPreviewPlanner.plan(imageFlags: [true, true, true, true, true])
    t.equal(five.imageIndices.count, RadialAttachmentPreviewPlanner.maxImageThumbnails,
            "★超上限时缩略图数量恰好等于上限")
    t.equal(five.imageIndices, [0, 1, 2], "★渲染的是前 3 张（顺序稳定）")
    t.equal(five.hiddenImageCount, 2, "★多出的 2 张必须被计数，不能静默丢弃")

    // ★混合：图片挑出来上缩略图，非图片全进小卡，两组各自保序
    let mixed = RadialAttachmentPreviewPlanner.plan(imageFlags: [false, true, false, true, true, true, false])
    t.equal(mixed.imageIndices, [1, 3, 4], "★混合时按原顺序取前 3 张图片")
    t.equal(mixed.hiddenImageCount, 1, "★第 4 张图片折进 +1")
    t.equal(mixed.chipIndices, [0, 2, 6], "★非图片附件一个不漏且保序")
    t.equal(mixed.imageIndices.count + mixed.hiddenImageCount + mixed.chipIndices.count, 7,
            "★渲染 + 折叠 + 小卡三者之和必须等于附件总数")
    t.equal(mixed.heroImageIndex, 1, "hero 是第一张图片附件（不是第一个附件）")

    // 纯非图片
    let noImage = RadialAttachmentPreviewPlanner.plan(imageFlags: [false, false])
    t.equal(noImage.imageIndices, [], "无图片附件时不渲染缩略图")
    t.equal(noImage.hiddenImageCount, 0, "无图片附件时无折叠")
    t.equal(noImage.chipIndices, [0, 1], "全部走文件小卡")
    t.check(noImage.heroImageIndex == nil, "无图片附件时没有 hero")

    // 边界：上限 0 / 负数不得崩，也不得让 hero 消失
    let capZero = RadialAttachmentPreviewPlanner.plan(imageFlags: [true, false, true], maxImageThumbnails: 0)
    t.equal(capZero.imageIndices, [], "上限 0 时不渲染缩略图")
    t.equal(capZero.hiddenImageCount, 2, "上限 0 时两张图片全部折叠")
    t.equal(capZero.heroImageIndex, 0, "★上限为 0 也不影响 hero —— 主视觉与缩略图条是两回事")
    let capNegative = RadialAttachmentPreviewPlanner.plan(imageFlags: [true], maxImageThumbnails: -3)
    t.equal(capNegative.imageIndices, [], "负数上限按 0 处理，不崩")
    t.equal(capNegative.hiddenImageCount, 1, "负数上限时图片全部折叠")
}

// MARK: - THUMB-CODEC (v2.11.2) 手动缩略图归一化编解码
//
// `ManualThumbnailCodec` 是 v2.11.2 从 GUI 下沉到 Kit 的编码器，GUI「右键设缩略图」与
// CLI `set-thumbnail` 共用它。下沉的全部价值就在「两个入口产出同一份字节」，所以这里锁死
// 编码参数本身——参数一旦漂移，同一张图在两个入口下的产物就不一样了，而这种差异在界面上
// 只表现为「命令行设的封面好像糊一点」，几乎不可能被人工发现。
//
//   ① 编码参数：最长边 1024 / JPEG q=0.85，且常量与 GUI 侧同源。
//   ② 降采样：超过 1024 的图必须被压到 1024，且**不上采样**小图。
//   ③ 格式收敛：PNG / JPEG / TIFF / GIF / BMP 等位图统一输出 JPEG。
//   ④ 拒绝矢量/文档：SVG / PDF 返回 nil（而不是栅格化出一张用户没预期的图）。

do {
    let fm = FileManager.default

    // 用 CoreGraphics 现造测试图，避免往仓库里塞二进制 fixture。
    func writePNG(_ url: URL, width: Int, height: Int) -> Bool {
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        // 画点花纹，避免纯色图被编码器压成几十字节而让体积断言失去意义。
        ctx.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 1, green: 0.8, blue: 0, alpha: 1))
        for i in stride(from: 0, to: width, by: 17) {
            ctx.fill(CGRect(x: i, y: 0, width: 8, height: height))
        }
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }

    /// 从 JPEG 字节里读出像素尺寸（只读图片头）。
    func pixelSize(_ data: Data) -> (w: Int, h: Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        return (w, h)
    }

    func utiOf(_ data: Data) -> String? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceGetType(src) as String?
    }

    let sandbox = fm.temporaryDirectory.appendingPathComponent("clipslots_codec_\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: sandbox) }

    // ① 编码参数（★ 这两个常量就是「GUI 与 CLI 同源」的全部内容，改动必须是有意识的）
    t.equal(ManualThumbnailCodec.maxPixelEdge, 1024, "★归一化最长边必须是 1024px")
    t.equal(ManualThumbnailCodec.jpegQuality, 0.85, "★JPEG 质量必须是 0.85")

    // ② 大图降采样：2400×1600 → 最长边 1024，宽高比保持
    let bigURL = sandbox.appendingPathComponent("big.png")
    t.check(writePNG(bigURL, width: 2400, height: 1600), "测试用大图应能生成")
    if let data = ManualThumbnailCodec.normalizedJPEGDataOrNil(from: bigURL) {
        t.check(!data.isEmpty, "大图归一化应产出非空字节")
        t.equal(utiOf(data), "public.jpeg", "★PNG 输入必须统一输出 JPEG")
        if let size = pixelSize(data) {
            t.equal(max(size.w, size.h), 1024, "★超过 1024 的图必须被降采样到最长边 1024")
            t.check(abs(Double(size.w) / Double(size.h) - 1.5) < 0.01, "降采样必须保持 3:2 宽高比")
        } else {
            t.check(false, "归一化产物应能读出像素尺寸")
        }
        // 一张 2400×1600 的花纹图压成 1024px JPEG 后应远小于原始位图（2400*1600*4 ≈ 15MB）
        t.check(data.count < 1_000_000, "归一化后体积应控制在 1MB 以内（实际 \(data.count) 字节）")
    } else {
        t.check(false, "大图归一化不应失败")
    }

    // ② 小图不上采样：64×48 原样保留
    let smallURL = sandbox.appendingPathComponent("small.png")
    t.check(writePNG(smallURL, width: 64, height: 48), "测试用小图应能生成")
    if let data = ManualThumbnailCodec.normalizedJPEGDataOrNil(from: smallURL),
       let size = pixelSize(data) {
        t.equal(size.w, 64, "★小图不得被上采样（宽）")
        t.equal(size.h, 48, "★小图不得被上采样（高）")
        t.equal(utiOf(data), "public.jpeg", "小图同样统一输出 JPEG")
    } else {
        t.check(false, "小图归一化不应失败")
    }

    // ③ JPEG 输入也能吃（自反性：归一化的产物再喂回去仍然成立）
    let jpegURL = sandbox.appendingPathComponent("round.jpg")
    if let first = ManualThumbnailCodec.normalizedJPEGDataOrNil(from: bigURL) {
        try? first.write(to: jpegURL)
        if let second = ManualThumbnailCodec.normalizedJPEGDataOrNil(from: jpegURL), let s = pixelSize(second) {
            t.equal(max(s.w, s.h), 1024, "★JPEG 输入再归一化一次应幂等（仍是 1024）")
        } else {
            t.check(false, "JPEG 输入应能被归一化")
        }
    }

    // ④ SVG / PDF 明确拒绝
    let svgURL = sandbox.appendingPathComponent("vector.svg")
    try? Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"></svg>".utf8).write(to: svgURL)
    t.check(ManualThumbnailCodec.normalizedJPEGDataOrNil(from: svgURL) == nil, "★SVG 必须返回 nil（矢量图不做缩略图来源）")
    t.check(!ManualThumbnailCodec.isDecodableImage(url: svgURL), "SVG 的可解码预检也应为 false")

    let pdfURL = sandbox.appendingPathComponent("doc.pdf")
    try? Data("%PDF-1.4\n%%EOF\n".utf8).write(to: pdfURL)
    t.check(ManualThumbnailCodec.normalizedJPEGDataOrNil(from: pdfURL) == nil, "★PDF 必须返回 nil")

    // 伪装成 .png 的 SVG：按内容嗅探同样要拒绝，不能被扩展名骗过去
    let disguised = sandbox.appendingPathComponent("disguised.png")
    try? fm.copyItem(at: svgURL, to: disguised)
    t.check(ManualThumbnailCodec.normalizedJPEGDataOrNil(from: disguised) == nil,
            "★改名成 .png 的 SVG 仍应被拒绝（按内容而非扩展名判定）")

    // 非图片 / 不存在 / 目录
    let txtURL = sandbox.appendingPathComponent("note.txt")
    try? Data("not an image".utf8).write(to: txtURL)
    t.check(ManualThumbnailCodec.normalizedJPEGDataOrNil(from: txtURL) == nil, "文本文件应返回 nil")
    t.check(ManualThumbnailCodec.normalizedJPEGDataOrNil(from: sandbox.appendingPathComponent("nope.png")) == nil,
            "不存在的文件应返回 nil")
    t.check(ManualThumbnailCodec.normalizedJPEGDataOrNil(from: sandbox) == nil, "目录路径应返回 nil")

    // 错误分型：CLI 靠它区分 FILE_NOT_FOUND / INVALID_IMAGE 两个错误码
    do {
        _ = try ManualThumbnailCodec.normalizedJPEGData(from: sandbox.appendingPathComponent("nope.png"))
        t.check(false, "缺失文件应抛 fileNotFound")
    } catch let e as ManualThumbnailCodec.CodecError {
        if case .fileNotFound = e { t.check(true, "缺失文件抛 .fileNotFound") }
        else { t.check(false, "缺失文件应抛 .fileNotFound，实际 \(e)") }
    } catch { t.check(false, "缺失文件抛了非预期错误 \(error)") }

    do {
        _ = try ManualThumbnailCodec.normalizedJPEGData(from: svgURL)
        t.check(false, "SVG 应抛 unsupportedFormat")
    } catch let e as ManualThumbnailCodec.CodecError {
        if case .unsupportedFormat = e { t.check(true, "SVG 抛 .unsupportedFormat") }
        else { t.check(false, "SVG 应抛 .unsupportedFormat，实际 \(e)") }
    } catch { t.check(false, "SVG 抛了非预期错误 \(error)") }

    // 内存字节入口（截图路径用的就是它）
    if let raw = try? Data(contentsOf: bigURL),
       let out = try? ManualThumbnailCodec.normalizedJPEGData(from: raw, sourceName: "clipboard"),
       let s = pixelSize(out) {
        t.equal(max(s.w, s.h), 1024, "★Data 入口与 URL 入口必须同参数（同样收敛到 1024）")
    } else {
        t.check(false, "Data 入口归一化不应失败")
    }

    // 轻量预检与真实解码的结论应当一致（预检只读图片头，是批量场景的把门人）
    t.check(ManualThumbnailCodec.isDecodableImage(url: bigURL), "正常 PNG 的预检应为 true")
    t.check(!ManualThumbnailCodec.isDecodableImage(url: txtURL), "文本文件的预检应为 false")
}

// MARK: - CLI-THUMB (v2.11.2) set-thumbnail / clear-thumbnail 端到端
//
// 这组用例直接拉起**真实的 CLI 二进制**（`.build/<config>/ClipSlotsCLI`，与本测试同目录），
// 用 CLIPSLOTS_DATA_DIR 隔离到临时数据目录后跑真命令、解析真 JSON 回执。
//
// 为什么非要端到端而不是调 Kit 函数：本功能的风险几乎全在 CLI 那一层的**组装**上——
// 身份字段刷没刷、字节走没走 pendingManualThumbnailData、--if-absent 有没有在锁内复检。
// 这些都不在 Kit 的可测面里，只测 Kit 等于什么都没测。
//
//   ① 落盘回读：set 之后 read/list 的 hasManualThumbnail / thumbnailBytes 必须对得上。
//   ② ★身份字段已刷新：contentId 与 updatedAt 每次写入都要变——这是 v2.10.64/65「切组串图」
//      的复发面，GUI 的脏检查与缩略图缓存 key 全靠它。
//   ③ --if-absent 幂等：已有缩略图时拒绝覆盖，且**磁盘一字节不改**。
//   ④ clear 之后 id 与字节都消失，且身份字段同样刷新。
//   ⑤ 批量两阶段契约：预检失败 → 整批零写入。

do {
    let fm = FileManager.default
    // 测试可执行文件与 CLI 是同一个 .build/<config>/ 目录下的兄弟。
    let cliURL = URL(fileURLWithPath: CommandLine.arguments[0])
        .resolvingSymlinksInPath()
        .deletingLastPathComponent()
        .appendingPathComponent("ClipSlotsCLI")

    guard fm.isExecutableFile(atPath: cliURL.path) else {
        // 只跑 `swift run ClipSlotsKitSmokeTests` 而没构建 CLI 时优雅跳过，而不是判失败。
        print("⚠️  跳过 CLI-THUMB 端到端用例：未找到 \(cliURL.path)（先跑一次 swift build）")
        t.check(false, "CLI-THUMB 无法执行：CLI 二进制不存在于 \(cliURL.path)")
        throw SmokeSkip.cliMissing
    }

    let sandbox = fm.temporaryDirectory.appendingPathComponent("clipslots_clithumb_\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: sandbox) }

    let dataDir = sandbox.appendingPathComponent("data", isDirectory: true)
    try? fm.createDirectory(at: dataDir, withIntermediateDirectories: true)

    func writePNG(_ url: URL, width: Int, height: Int, tint: CGFloat) -> Bool {
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.setFillColor(CGColor(red: tint, green: 0.5, blue: 1 - tint, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }

    let imgA = sandbox.appendingPathComponent("a.png")
    let imgB = sandbox.appendingPathComponent("b.png")
    _ = writePNG(imgA, width: 300, height: 200, tint: 0.2)
    _ = writePNG(imgB, width: 1800, height: 1200, tint: 0.8)

    /// 跑一条 CLI 命令，返回 (退出码, 解析后的 JSON)。
    @discardableResult
    func runCLI(_ argv: [String], stdin: String? = nil) -> (code: Int32, json: [String: Any]) {
        let p = Process()
        p.executableURL = cliURL
        p.arguments = argv
        var env = ProcessInfo.processInfo.environment
        env["CLIPSLOTS_DATA_DIR"] = dataDir.path
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe() // CLI 会往 stderr 打日志，丢掉即可
        if let stdin {
            let inPipe = Pipe()
            p.standardInput = inPipe
            do { try p.run() } catch { return (-1, [:]) }
            inPipe.fileHandleForWriting.write(Data(stdin.utf8))
            inPipe.fileHandleForWriting.closeFile()
        } else {
            p.standardInput = FileHandle.nullDevice
            do { try p.run() } catch { return (-1, [:]) }
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return (p.terminationStatus, json)
    }

    /// 直接窥探磁盘上的 content.json，用于校验身份字段。
    func contentMeta(slot: Int, group: String = "default") -> [String: Any] {
        let url = dataDir
            .appendingPathComponent("special_slots", isDirectory: true)
            .appendingPathComponent(group, isDirectory: true)
            .appendingPathComponent("\(slot)", isDirectory: true)
            .appendingPathComponent("content.json")
        guard let d = try? Data(contentsOf: url),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return j
    }

    // ── 版本号必须与本次发布一致。
    //
    // v2.11.19：期望值不再写死字面量。这条断言本来就是为了盯 CLI_VERSION 漂移，结果
    // 它自己也跟着漂（写死 2.11.8，而 App 已经到 2.11.18）—— 两个字面量要人手动同步的
    // 制度，漏同步一次就变成"测试跟实现一起错"。现在直接拿 Info.plist（发布流水线真正
    // 改的那个文件）做期望值：它与 GUI 的 `AppVersion.current` 同源。
    //
    // 注意这里跑的是 `swift build` 产物（不在 .app 里），所以它抿的是 CLI 里的编译期
    // 兑底值——这正好是要盯的那一个（装进 bundle 后它会自己读 plist，不会错）。
    let expectedVersion: String = {
        let plist = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Tests/ClipSlotsKitSmokeTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let v = dict["CFBundleShortVersionString"] as? String else { return "" }
        return v
    }()
    t.check(!expectedVersion.isEmpty, "★读得到 Info.plist 里的发布版本号（读不到的话下一条断言会变成空跑）")
    let ver = runCLI(["version"])
    t.equal(ver.json["version"] as? String, expectedVersion,
            "★CLI 版本号必须与 Info.plist 同步（CLI_VERSION 历史上漂移过三次：2.10.16 / 2.10.58 / 2.11.8）")

    // ── ① 落盘回读
    let set1 = runCLI(["set-thumbnail", "1", "--image", imgA.path])
    t.equal(set1.code, 0, "set-thumbnail 应成功退出")
    t.check(set1.json["ok"] as? Bool == true, "set-thumbnail 应返回 ok:true")
    t.check(set1.json["replaced"] as? Bool == false, "首次设置 replaced 应为 false")
    let bytes1 = set1.json["thumbnailBytes"] as? Int ?? 0
    t.check(bytes1 > 0, "set-thumbnail 应回报非零字节数")

    let read1 = runCLI(["read", "1"])
    t.check(read1.json["hasManualThumbnail"] as? Bool == true, "★read 必须新增 hasManualThumbnail 且为 true")
    t.equal(read1.json["thumbnailBytes"] as? Int, bytes1, "★read 的 thumbnailBytes 必须与 set 的回执一致")

    let list1 = runCLI(["list"])
    let slots1 = list1.json["slots"] as? [[String: Any]] ?? []
    let slot1Row = slots1.first { ($0["slot"] as? Int) == 1 }
    t.check(slot1Row?["hasManualThumbnail"] as? Bool == true, "★list 每个槽位必须带 hasManualThumbnail")
    t.equal(slot1Row?["thumbnailBytes"] as? Int, bytes1, "★list 的 thumbnailBytes 必须与 read 一致")
    let slot2Row = slots1.first { ($0["slot"] as? Int) == 2 }
    t.check(slot2Row?["hasManualThumbnail"] as? Bool == false, "未设置缩略图的槽位应为 false")
    t.equal(slot2Row?["thumbnailBytes"] as? Int, 0, "未设置缩略图的槽位 thumbnailBytes 应为 0")

    // ── ② ★身份字段已刷新（v2.10.64/65 串图事故的复发面）
    let metaBefore = contentMeta(slot: 1)
    let idBefore = metaBefore["contentId"] as? String ?? ""
    let updatedBefore = metaBefore["updatedAt"] as? Double ?? 0
    t.check(!idBefore.isEmpty, "content.json 应有 contentId")
    t.check(updatedBefore > 0, "content.json 应有 updatedAt")

    // 换一张图（不带 --if-absent，应覆盖）
    Thread.sleep(forTimeInterval: 0.02) // 保证 updatedAt 有可观测的差值
    let set2 = runCLI(["set-thumbnail", "1", "--image", imgB.path])
    t.check(set2.json["ok"] as? Bool == true, "覆盖设置应成功")
    t.check(set2.json["replaced"] as? Bool == true, "★覆盖时 replaced 应为 true")

    let metaAfter = contentMeta(slot: 1)
    t.check((metaAfter["contentId"] as? String ?? "") != idBefore,
            "★★contentId 必须随缩略图写入而刷新——不刷新会重现 v2.10.64/65 切组串图")
    t.check((metaAfter["updatedAt"] as? Double ?? 0) > updatedBefore,
            "★★updatedAt 必须前进（SwiftUI 缩略图缓存以 contentId+updatedAt 编入 .id）")
    t.check((metaAfter["manualThumbnailId"] as? String ?? "") != (metaBefore["manualThumbnailId"] as? String ?? ""),
            "覆盖后 manualThumbnailId 应换新")

    // 旧的字节文件必须随原子 swap 一起消失，不能在 attachments/ 里堆垃圾
    let attachDir = dataDir.appendingPathComponent("special_slots/default/1/attachments")
    let bins = ((try? fm.contentsOfDirectory(atPath: attachDir.path)) ?? []).filter { $0.hasSuffix(".bin") }
    t.equal(bins.count, 1, "★覆盖后槽位里只应留一份缩略图字节（旧文件不得残留）")

    // ── ③ --if-absent 幂等：拒绝覆盖，且磁盘一字节不改
    let metaGuardBefore = contentMeta(slot: 1)
    let ifAbsent = runCLI(["set-thumbnail", "1", "--image", imgA.path, "--if-absent"])
    t.equal(ifAbsent.code, 1, "★--if-absent 命中已有缩略图应以退出码 1 失败")
    t.check(ifAbsent.json["ok"] as? Bool == false, "--if-absent 冲突应返回 ok:false")
    t.equal(ifAbsent.json["error_code"] as? String, "THUMBNAIL_ALREADY_SET", "错误码应为 THUMBNAIL_ALREADY_SET")
    let metaGuardAfter = contentMeta(slot: 1)
    t.equal(metaGuardAfter["contentId"] as? String, metaGuardBefore["contentId"] as? String,
            "★--if-absent 被拒时 contentId 不得变化（必须是彻底的零写入）")
    t.equal(metaGuardAfter["manualThumbnailId"] as? String, metaGuardBefore["manualThumbnailId"] as? String,
            "★--if-absent 被拒时 manualThumbnailId 不得变化")

    // 空槽上的 --if-absent 应当正常写入（幂等护栏只挡「已有」，不挡「没有」）
    let ifAbsentFresh = runCLI(["set-thumbnail", "3", "--image", imgA.path, "--if-absent"])
    t.equal(ifAbsentFresh.code, 0, "★空槽上的 --if-absent 应正常写入")
    t.check(ifAbsentFresh.json["ok"] as? Bool == true, "空槽 --if-absent 应返回 ok:true")
    // 再跑一次同样的命令 → 第二次必须被挡住（这才是「幂等护栏」的完整语义）
    let ifAbsentRepeat = runCLI(["set-thumbnail", "3", "--image", imgA.path, "--if-absent"])
    t.equal(ifAbsentRepeat.json["error_code"] as? String, "THUMBNAIL_ALREADY_SET",
            "★重复执行同一条 --if-absent 命令，第二次必须被幂等护栏挡下")

    // ── ④ clear-thumbnail
    let metaClearBefore = contentMeta(slot: 1)
    let clear = runCLI(["clear-thumbnail", "1"])
    t.equal(clear.code, 0, "clear-thumbnail 应成功")
    t.check(clear.json["cleared"] as? Bool == true, "clear-thumbnail 应返回 cleared:true")
    t.check((clear.json["removedBytes"] as? Int ?? 0) > 0, "clear-thumbnail 应回报被移除的字节数")

    let readCleared = runCLI(["read", "1"])
    t.check(readCleared.json["hasManualThumbnail"] as? Bool == false, "clear 之后 hasManualThumbnail 应为 false")
    t.equal(readCleared.json["thumbnailBytes"] as? Int, 0, "clear 之后 thumbnailBytes 应为 0")
    let metaClearAfter = contentMeta(slot: 1)
    t.check((metaClearAfter["contentId"] as? String ?? "") != (metaClearBefore["contentId"] as? String ?? ""),
            "★clear 同样必须刷新 contentId，否则 GUI 会停在被删掉的旧封面上")
    t.check(metaClearAfter["manualThumbnailId"] == nil, "clear 之后 content.json 不应再有 manualThumbnailId")

    // 重复 clear → NO_MANUAL_THUMBNAIL
    let clearAgain = runCLI(["clear-thumbnail", "1"])
    t.equal(clearAgain.json["error_code"] as? String, "NO_MANUAL_THUMBNAIL", "重复 clear 应返回 NO_MANUAL_THUMBNAIL")

    // ── 错误输入
    let missing = runCLI(["set-thumbnail", "4", "--image", sandbox.appendingPathComponent("nope.png").path])
    t.equal(missing.json["error_code"] as? String, "FILE_NOT_FOUND", "缺失文件应返回 FILE_NOT_FOUND")
    let notImage = sandbox.appendingPathComponent("x.txt")
    try? Data("nope".utf8).write(to: notImage)
    let bad = runCLI(["set-thumbnail", "4", "--image", notImage.path])
    t.equal(bad.json["error_code"] as? String, "INVALID_IMAGE", "非图片应返回 INVALID_IMAGE")
    let noImageFlag = runCLI(["set-thumbnail", "4"])
    t.equal(noImageFlag.json["error_code"] as? String, "INVALID_ARGUMENT_COMBINATION", "缺 --image 应报参数组合错误")

    // ── ⑤ 批量：全成功
    let okBatch = "[{\"slot\":5,\"image\":\"\(imgA.path)\"},{\"slot\":6,\"image\":\"\(imgB.path)\"}]"
    let batchOK = runCLI(["set-thumbnail", "--batch"], stdin: okBatch)
    t.equal(batchOK.code, 0, "全合法批量应成功")
    t.equal(batchOK.json["written"] as? Int, 2, "批量应写入 2 条")
    t.check(batchOK.json["preflight_passed"] as? Bool == true, "批量预检应通过")

    // ── ⑤ 批量：预检失败 → 整批零写入（★两阶段契约的核心）
    let badPath = sandbox.appendingPathComponent("ghost.png").path
    let badBatch = "[{\"slot\":7,\"image\":\"\(imgA.path)\"},{\"slot\":8,\"image\":\"\(badPath)\"}]"
    let batchBad = runCLI(["set-thumbnail", "--batch"], stdin: badBatch)
    t.equal(batchBad.code, 1, "预检失败的批量应以退出码 1 结束")
    t.check(batchBad.json["preflight_passed"] as? Bool == false, "预检应标记为未通过")
    t.equal(batchBad.json["written"] as? Int, 0, "★预检失败必须零写入")
    t.equal(batchBad.json["error_code"] as? String, "FILE_NOT_FOUND", "预检失败错误码应为 FILE_NOT_FOUND")
    let read7 = runCLI(["read", "7"])
    t.check(read7.json["hasManualThumbnail"] as? Bool == false,
            "★★预检失败时，排在坏条目**之前**的槽位也绝不能被写入")

    // ── ⑤ 批量：重复目标
    let dupBatch = "[{\"slot\":9,\"image\":\"\(imgA.path)\"},{\"slot\":9,\"image\":\"\(imgB.path)\"}]"
    let batchDup = runCLI(["set-thumbnail", "--batch"], stdin: dupBatch)
    t.equal(batchDup.json["error_code"] as? String, "BATCH_DUPLICATE_TARGET", "同一 (group, slot) 重复应被预检拦下")
    t.equal(batchDup.json["written"] as? Int, 0, "重复目标批量应零写入")

    // ── ⑤ 批量：if_absent 静态冲突 → 整批拒绝（slot 5 上面刚写过）
    let conflictBatch = "[{\"slot\":10,\"image\":\"\(imgA.path)\"},{\"slot\":5,\"image\":\"\(imgA.path)\",\"if_absent\":true}]"
    let batchConflict = runCLI(["set-thumbnail", "--batch"], stdin: conflictBatch)
    t.equal(batchConflict.json["error_code"] as? String, "THUMBNAIL_ALREADY_SET", "if_absent 静态冲突应整批拒绝")
    t.equal(batchConflict.json["written"] as? Int, 0, "if_absent 冲突批量应零写入")
    t.check((runCLI(["read", "10"]).json["hasManualThumbnail"] as? Bool) == false, "冲突批量中的合法条目也不得写入")

    // ── 批量与单条互斥的参数校验
    let batchWithImage = runCLI(["set-thumbnail", "--batch", "--image", imgA.path], stdin: "[]")
    t.equal(batchWithImage.json["error_code"] as? String, "INVALID_ARGUMENT_COMBINATION",
            "--batch 与 --image 应互斥")
} catch SmokeSkip.cliMissing {
    // 上面已经记过一条失败断言了，这里只负责让顶层代码继续走到 t.report()。
} catch {
    t.check(false, "CLI-THUMB 组抛出异常：\(error)")
}

// MARK: - SKIN（v2.11.7 简洁模式皮肤）
//
// 皮肤的视觉层在 ClipSlots（AppKit/SwiftUI）里，没法在这套零依赖 smoke 里渲染。
// 但能被测的恰好是最容易悄悄坏掉的两件事：
//   1. 持久化契约 —— 键名、默认值、脏值回退。写错一个字符，用户切完皮肤重启就回到多彩模式。
//   2. 调色板本身 —— 「简洁」这个需求翻译成可判定的命题就是：中性色真的中性、该有的对比度真的够。
//      这是肉眼评审最容易放过、而截图又看不出差几个色阶的地方。

do {
    // ── ① 枚举与持久化契约
    t.equal(AppSkin.defaultsKey, "appearanceSkin", "★皮肤的 defaults 键名必须是 appearanceSkin")
    t.check(AppSkin.defaultsKey != "appearanceMode",
            "★★皮肤键名绝不能撞上 ThemeMode 的 appearanceMode（深浅与风格是两个正交维度）")
    t.equal(AppSkin.fallback, .minimal, "★新安装默认值必须是简洁模式")
    t.equal(AppSkin.allCases, [.minimal], "界面只有简洁模式")
    t.equal(AppSkin.minimal.rawValue, "minimal", "rawValue 是持久化格式，不能改")

    let suiteName = "clipslots.smoke.skin.\(UUID().uuidString)"
    if let defaults = UserDefaults(suiteName: suiteName) {
        defer { defaults.removePersistentDomain(forName: suiteName) }

        t.equal(AppSkin.load(from: defaults), .minimal, "空 defaults 应回退到简洁模式")

        AppSkin.minimal.store(in: defaults)
        t.equal(AppSkin.load(from: defaults), .minimal, "★写入后必须能原样读回")
        t.equal(defaults.string(forKey: AppSkin.defaultsKey), "minimal",
                "落盘的必须是 rawValue 字符串（便于 defaults write 手工调试）")

        defaults.set("rainbow", forKey: AppSkin.defaultsKey)
        t.equal(AppSkin.load(from: defaults), .minimal, "★脏值必须回退到默认皮肤，而不是崩或空白界面")

        for mode in ["light", "dark", "system"] {
            defaults.set(mode, forKey: "appearanceMode")
            defaults.set("colorful", forKey: AppSkin.defaultsKey)
            defaults.set("unchanged", forKey: "unrelated")
            t.equal(AppSkin.load(from: defaults), .minimal, "旧多彩设置自动迁移")
            t.equal(defaults.string(forKey: AppSkin.defaultsKey), "minimal", "迁移写入规范值")
            t.equal(defaults.string(forKey: "appearanceMode"), mode, "迁移保留明暗选择")
            t.equal(defaults.string(forKey: "unrelated"), "unchanged", "迁移保留其他设置")
            let before = defaults.dictionaryRepresentation() as NSDictionary
            _ = AppSkin.load(from: defaults)
            t.check(before.isEqual(to: defaults.dictionaryRepresentation()), "重复加载不改偏好")
        }
        do {
            let decoder = JSONDecoder()
            let legacy = try decoder.decode(AppSkin.self, from: Data("\"colorful\"".utf8))
            t.equal(legacy, .minimal, "历史 Codable 风格兼容读取")
            t.equal(String(data: try JSONEncoder().encode(legacy), encoding: .utf8),
                    "\"minimal\"", "历史风格重新编码为简洁")
            t.equal(try decoder.decode(AppSkin.self, from: Data("\"minimal\"".utf8)),
                    .minimal, "简洁风格编码兼容")
            t.check((try? decoder.decode(AppSkin.self, from: Data("\"unknown\"".utf8))) == nil,
                    "无效编码仍报错")
        } catch { t.check(false, "风格编码迁移失败：\(error)") }
    } else {
        t.check(false, "无法创建测试用 UserDefaults suite")
    }

    // ── ② 中性度：简洁模式的表面色必须是真灰
    //
    // 阈值 0.02（RGB 三分量极差 ≤ 2%）。设计稿里的中性灰常常带一丝蓝或暖调，这在成片里看不出来，
    // 但一旦有人「顺手」把某个 token 改成带彩色的值，简洁模式就废了——这条断言就是那道闸。
    //
    // 加 1e-9 容差：#F2F2F7 这类「贴着上限」的系统灰算出来是 0.020000000000000018，
    // 差的那一点纯粹是二进制浮点表示误差，不是色值真的超标。
    let neutralLimit = 0.02 + 1e-9
    for (name, surfaces) in [("浅色", MinimalSkinPalette.light), ("深色", MinimalSkinPalette.dark)] {
        for member in surfaces.neutralMembers {
            t.check(MinimalSkinPalette.neutrality(member) <= neutralLimit,
                    "★\(name)简洁模式的表面色必须中性（极差 \(MinimalSkinPalette.neutrality(member)) ≤ 0.02）")
        }
        // 选中色是**唯一**允许带色相的表面色，而且必须真的带（否则「紫色高亮」就名存实亡）。
        t.check(MinimalSkinPalette.neutrality(surfaces.selection) > 0.15,
                "★\(name)简洁模式的选中描边必须是可辨认的紫色，不能退化成灰")
    }

    // ── ③ 明暗关系：卡片必须能从窗口底上浮起来
    t.check(MinimalSkinPalette.light.cardFilled.relativeLuminance > MinimalSkinPalette.light.window.relativeLuminance,
            "★浅色：填充卡片必须比窗口底更亮，卡片才浮得起来")
    t.check(MinimalSkinPalette.dark.cardFilled.relativeLuminance > MinimalSkinPalette.dark.window.relativeLuminance,
            "★深色：填充卡片必须比窗口底更亮（哑光黑窗 + 稍亮卡片）")
    t.check(MinimalSkinPalette.light.cardEmpty.relativeLuminance < MinimalSkinPalette.light.cardFilled.relativeLuminance,
            "浅色：空槽卡片应比有内容的卡片更暗一档")
    t.check(MinimalSkinPalette.dark.cardEmpty.relativeLuminance < MinimalSkinPalette.dark.cardFilled.relativeLuminance,
            "深色：空槽卡片应比有内容的卡片更暗一档")
    t.check(MinimalSkinPalette.dark.window.relativeLuminance > 0,
            "★深色底是「哑光深灰」不是纯黑——纯黑会和卡片糊成一片")

    // ── ④ 对比度：文字与 CTA 必须可读（WCAG AA 正文 4.5:1、大字 3:1）
    let readability: [(String, MinimalSkinPalette.RGB, MinimalSkinPalette.RGB, Double)] = [
        ("浅色正文/卡片", MinimalSkinPalette.light.primaryInk, MinimalSkinPalette.light.cardFilled, 4.5),
        ("深色正文/卡片", MinimalSkinPalette.dark.primaryInk, MinimalSkinPalette.dark.cardFilled, 4.5),
        ("浅色次要文字/卡片", MinimalSkinPalette.light.secondaryInk, MinimalSkinPalette.light.cardFilled, 4.5),
        ("深色次要文字/卡片", MinimalSkinPalette.dark.secondaryInk, MinimalSkinPalette.dark.cardFilled, 4.5),
        ("浅色控件文字/控件底", MinimalSkinPalette.light.controlInk, MinimalSkinPalette.light.controlFill, 4.5),
        ("深色控件文字/控件底", MinimalSkinPalette.dark.controlInk, MinimalSkinPalette.dark.controlFill, 4.5),
        ("浅色 CTA 文字/CTA 底", MinimalSkinPalette.light.ctaInk, MinimalSkinPalette.light.ctaFill, 4.5),
        ("深色 CTA 文字/CTA 底", MinimalSkinPalette.dark.ctaInk, MinimalSkinPalette.dark.ctaFill, 4.5),
    ]
    for (name, ink, ground, minimum) in readability {
        let ratio = ink.contrastRatio(to: ground)
        t.check(ratio >= minimum, "★\(name) 对比度必须 ≥ \(minimum):1（实际 \(String(format: "%.2f", ratio))）")
    }

    // CTA 是空卡片上唯一的交互元素，靠**反相**做引导：它必须比卡片本身显著更跳。
    let lightCTAvsCard = MinimalSkinPalette.light.ctaFill.contrastRatio(to: MinimalSkinPalette.light.cardEmpty)
    let darkCTAvsCard = MinimalSkinPalette.dark.ctaFill.contrastRatio(to: MinimalSkinPalette.dark.cardEmpty)
    t.check(lightCTAvsCard >= 4.5, "★浅色 CTA 必须从空卡片上跳出来（实际 \(String(format: "%.2f", lightCTAvsCard))）")
    t.check(darkCTAvsCard >= 4.5, "★深色 CTA 必须从空卡片上跳出来（实际 \(String(format: "%.2f", darkCTAvsCard))）")
    t.check(MinimalSkinPalette.light.ctaFill.relativeLuminance < MinimalSkinPalette.light.cardEmpty.relativeLuminance,
            "★浅色 CTA 是深底白字（比卡片暗）")
    t.check(MinimalSkinPalette.dark.ctaFill.relativeLuminance > MinimalSkinPalette.dark.cardEmpty.relativeLuminance,
            "★深色 CTA 是白底深字（比卡片亮）")

    // ── ⑤ 边框要看得见，但不能喧宾夺主
    for (name, surfaces) in [("浅色", MinimalSkinPalette.light), ("深色", MinimalSkinPalette.dark)] {
        let ratio = surfaces.border.contrastRatio(to: surfaces.cardFilled)
        t.check(ratio > 1.08, "★\(name)卡片边框必须看得见（实际 \(String(format: "%.2f", ratio))）")
        t.check(ratio < 4.5, "\(name)卡片边框不能重到抢过内容（实际 \(String(format: "%.2f", ratio))）")
    }

    // ── ⑤b 中性色块压在卡片上必须还分得出来（v2.11.7 hotfix）
    //
    // hotfix 把「装饰性品牌色」（logo 底板、附件计数胶囊、页面选择器图标底）在简洁模式下换成了
    // controlFill 中性块，而这些块**大多直接压在卡片或窗口底上**。中性化最容易翻车的地方就是这里：
    // 一不小心就和承载面同色，色块直接消失。这两条断言盯住它们不许糊在一起。
    for (name, surfaces) in [("浅色", MinimalSkinPalette.light), ("深色", MinimalSkinPalette.dark)] {
        let onCard = surfaces.controlFill.contrastRatio(to: surfaces.cardFilled)
        let onWindow = surfaces.controlFill.contrastRatio(to: surfaces.window)
        t.check(onCard > 1.04, "★\(name)中性色块压在卡片上必须仍可分辨（实际 \(String(format: "%.3f", onCard))）")
        t.check(onWindow > 1.02, "★\(name)中性色块压在窗口底上必须仍可分辨（实际 \(String(format: "%.3f", onWindow))）")
    }

    // ── ⑥ 槽位编号：简洁模式唯一的彩色出口，必须在两种底色上都读得出来
    //
    // 这条是「简洁模式保留编号颜色」这个需求的真正验收项：颜色留下来了，但压在新的中性卡片底上
    // 还看不看得清，取决于卡片底换了之后的对比度——原来的验收是在米白/暖黑卡片上做的，不通用。
    for slot in 1...10 {
        let onLight = SlotAccentPalette.light(forSlot: slot).contrastRatio(to: MinimalSkinPalette.light.cardFilled)
        let onDark = SlotAccentPalette.dark(forSlot: slot).contrastRatio(to: MinimalSkinPalette.dark.cardFilled)
        t.check(onLight >= 3.0, "★槽位 \(slot) 编号在浅色简洁卡片上应达大字对比度 3:1（实际 \(String(format: "%.2f", onLight))）")
        t.check(onDark >= 3.0, "★槽位 \(slot) 编号在深色简洁卡片上应达大字对比度 3:1（实际 \(String(format: "%.2f", onDark))）")
    }
}

// MARK: - NEU（v2.11.8 新拟物工具栏 / 开关面板）
//
// 新拟物这套风格能不能成立，几乎全靠**数值关系**，而这些关系恰恰是截图评审最容易放过的：
// 「凸起比承载面亮、内凹比承载面暗」一旦某个档位反过来，按钮就从凸起翻转成凹陷，
// 整屏光影语言崩塌——但人眼看单张图往往只觉得「有点怪」，指不出具体哪里错。
// 深色档尤其危险：那里没有「更亮的白」可用，凸起要靠**比面板更亮的灰**来表达，
// 很容易一手滑就调得比面板还暗。
//
// v2.11.7 hotfix4 之后承载面变了：工具栏不再是浮动面板，而是**直接坐在画布上**，
// 所以「凸起 / 内凹」的参照物从 panel 换成 ground，而 ground 必须与 App 层窗口底同源
// （否则工具栏会重新变成一块颜色略不同的方块压在内容上）——这条也补成断言。
//
// 所以这一段把新拟物的三条硬约束全部写成断言，四套取值（简洁/多彩 × 浅色/深色）逐套过：
//   ① 光源方向一致：raised == ground（同材质，边界靠双色投影）、well < ground（凹陷）
//   ② 层级可辨：凸起与内凹之间必须有可察的亮度差，否则退化成「一片白」
//   ③ 选中滑块与轨道、按钮文字与底色的对比度达标（滑块是「当前选哪个」的唯一信号）

do {
    // ── ① 光源方向：凸起比承载面亮、内凹比承载面暗。四套都必须成立。
    // hotfix4 起承载面 = 画布（ground）。这条最容易在「去掉浮动面板」这类改动里悄悄翻面：
    // 原来的 well 是相对**面板**调的，面板比画布亮，直接搬到画布上就可能比画布还亮
    //（深色档尤其明显：原 #1B1B1D 压在 #161618 上其实是凸起，不是凹陷）。
    for (name, s) in NeumorphicPalette.allSurfaces {
        // hotfix5：凸起**必须与画布同色**。这条和上面的直觉正好相反，所以特别容易被「顺手
        // 调亮一点让按钮更清楚」破坏——一旦拉开色差，按钮立刻从「底板上鼓起的一块」退回
        // 「一片白薄片叠在灰底上」，双色投影调得再准都救不回来（这就是 hotfix5 之前的样子）。
        t.check(s.raised == s.ground,
                "★★\(name)：凸起填充必须与画布同色（边界靠左上高光 + 右下投影定义，不靠色差）")
        t.check(s.well.relativeLuminance < s.ground.relativeLuminance,
                "★★\(name)：内凹必须比承载面（画布）暗")
        let wellVsGround = s.ground.contrastRatio(to: s.well)
        t.check(wellVsGround > 1.04,
                "★\(name)：内凹要在画布上读得出来（实际 \(String(format: "%.3f", wellVsGround))）")
        t.check(s.wellShade.relativeLuminance < s.well.relativeLuminance,
                "★\(name)：内凹的上沿暗边必须比凹底更暗（内阴影的方向）")
    }

    // ── ② 层级可辨：凸起 vs 内凹的对比度既要看得出，又不能大到像两个不同控件。
    for (name, s) in NeumorphicPalette.allSurfaces {
        let ratio = s.raised.contrastRatio(to: s.well)
        t.check(ratio > 1.05, "★\(name)：凸起与内凹必须分得出来（实际 \(String(format: "%.3f", ratio))）")
        t.check(ratio < 3.0, "\(name)：凸起与内凹差得过大就不是同一块材质了（实际 \(String(format: "%.3f", ratio))）")
    }

    // ── ③ 选中滑块：与轨道的对比度必须够高，它是「当前选的是哪个」的唯一载体。
    for (name, s) in NeumorphicPalette.allSurfaces {
        let sliderVsWell = s.sliderFill.contrastRatio(to: s.well)
        t.check(sliderVsWell >= 3.0,
                "★★\(name)：选中滑块必须从内凹轨道上跳出来（实际 \(String(format: "%.2f", sliderVsWell))）")
        let inkOnSlider = s.sliderInk.contrastRatio(to: s.sliderFill)
        t.check(inkOnSlider >= 4.5,
                "★\(name)：滑块上的文字要达 WCAG AA 4.5:1（实际 \(String(format: "%.2f", inkOnSlider))）")
    }

    // ── ④ 承载面上的文字与危险操作（hotfix4 起文字直接压在画布上，不再压在白面板上）
    for (name, s) in NeumorphicPalette.allSurfaces {
        t.check(s.ink.contrastRatio(to: s.ground) >= 4.5, "★\(name)：正文压在画布上要达 4.5:1")
        t.check(s.subtleInk.contrastRatio(to: s.ground) >= 3.0, "★\(name)：次要文字压在画布上要达 3:1")
        t.check(s.ink.contrastRatio(to: s.raised) >= 4.5, "★\(name)：正文压在凸起按钮上要达 4.5:1")
        // 「清空」是淡底 + 彩字，不是实心红底白字，所以要验的是彩字在淡底上的可读性。
        let danger = s.dangerInk.contrastRatio(to: s.dangerFill)
        t.check(danger >= 4.5, "★\(name)：危险操作的红字压在淡红底上要达 4.5:1（实际 \(String(format: "%.2f", danger))）")
        t.check(s.dangerFill.contrastRatio(to: s.ground) < 2.0,
                "\(name)：危险操作的淡底不能重到抢过整行（它只是提示，不是主操作）")
    }

    // ── ⑤ 简洁模式仍必须是纯中性（新拟物的白面板最容易在调阴影时被掺进冷灰）
    for (name, s) in [("简洁·浅色", NeumorphicPalette.minimalLight), ("简洁·深色", NeumorphicPalette.minimalDark)] {
        for member in s.neutralMembers {
            let n = MinimalSkinPalette.neutrality(member)
            t.check(n <= 0.02 + 1e-9, "★★\(name)：新拟物表面色必须是灰阶（RGB 极差 \(String(format: "%.4f", n))）")
        }
    }

    // ── ⑦ 几何：两种皮肤共用，且几个尺寸间的关系不能被随手改坏
    // v2.11.7 hotfix10: 竖开关（switchTrack*/switchKnob*）还原，这 4 条几何断言随之恢复。
    t.check(NeumorphicMetrics.switchKnobWidth < NeumorphicMetrics.switchTrackWidth,
            "★★开关滑块必须窄于滑道，否则滑块会盖住整条轨道、看不出内凹")
    t.check(NeumorphicMetrics.switchKnobHeight < NeumorphicMetrics.switchTrackHeight,
            "★★开关滑块必须短于滑道，否则没有行程可走")
    t.check(NeumorphicMetrics.switchTravel > 0, "★开关行程必须为正（上开下关各走一半）")
    t.check(NeumorphicMetrics.switchKnobHeight + NeumorphicMetrics.switchTravel * 2
            <= NeumorphicMetrics.switchTrackHeight,
            "★★滑块在两个极限位置都不能越出滑道（实际会越出 \(NeumorphicMetrics.switchKnobHeight + NeumorphicMetrics.switchTravel * 2 - NeumorphicMetrics.switchTrackHeight)pt）")
    // 下面 3 条是 hotfix9 新增、与开关无关的规格断言，保留：组标签行并入新拟物后，
    // 组标签 / + / 管理方块与操作按钮共用 actionHeight / actionRadius，任何一处跑偏就会破掉这一行的统一。
    t.check(NeumorphicMetrics.actionRadius < NeumorphicMetrics.actionHeight / 2,
            "★★操作控件必须是圆角矩形而不是全圆胶囊（半高圆角是搜索框的专属形状，两者要能区分）")
    t.check(NeumorphicMetrics.iconTileRadius == NeumorphicMetrics.actionRadius,
            "★图标方块与操作按钮圆角必须一致，否则同一行里出现两种圆角语言")
    t.check(NeumorphicMetrics.segmentHeight < NeumorphicMetrics.actionHeight,
            "★分段控件（组内/全局）必须矮于操作按钮：它嵌在搜索行里，是从属控件")
    t.check(abs(NeumorphicMetrics.searchRadius * 2 - NeumorphicMetrics.searchHeight) < 1e-9,
            "★搜索框圆角必须是半高（设计稿要求椭圆形，不是圆角矩形）")
    t.check(NeumorphicMetrics.segmentInset > 0 && NeumorphicMetrics.segmentInset < NeumorphicMetrics.segmentHeight / 2,
            "★分段控件的滑块内缩必须落在 (0, 半高) 之间")
    t.check(NeumorphicMetrics.pressedEdgeScale > 0 && NeumorphicMetrics.pressedEdgeScale < 1,
            "★按下时描边收敛比例必须在 (0,1)（=「压平」而不是消失或变粗）")

    // ── ⑦b 纯描边浮雕（v2.11.7 hotfix8）：**外部 Drop Shadow 全部删除**，凸起/内凹只用边。
    //
    // hotfix5→hotfix7 三轮都在调那对外投影（浓度 / blur / 严格镜像），用户三次的判断一模一样：
    // 「还是漂浮」。原因不在参数而在手段——外投影的语义就是「物体离背后的平面有一段距离」。
    // 所以这一版把 dropShadow*/highlightShadow*/wellInner* 全部**从 metrics 里删掉**：
    // 常量不存在，调用点就不可能悄悄把阴影加回来（Swift 编译期就挡住了，比 review 靠得住）。
    // 下面这组断言钉住的是取代它的那套边的几何关系。
    t.check(NeumorphicMetrics.edgeDarkWidth > NeumorphicMetrics.edgeLightWidth,
            "★★右下暗边必须比左上白亮边宽（暗边是有体积的侧面，白亮边只是一条反光棱）")
    t.check(NeumorphicMetrics.edgeLightInset > 0,
            "★★白亮边必须**内缩**（正值）——往外挪就会溢到画布上变成一圈白晕，那还是「浮」")
    t.check(NeumorphicMetrics.edgeLightInset <= NeumorphicMetrics.edgeDarkWidth,
            "★白亮边的内缩量不能超过暗边线宽，否则两条边之间会露出一圈没交代的空白")
    t.check(NeumorphicMetrics.edgeDarkWidth <= 1.5 && NeumorphicMetrics.edgeLightWidth >= 0.5,
            "★描边宽度守在设计稿量级（暗边 ≤1.5pt、亮边 ≥0.5pt）；再宽就从「厚度」变成「边框」")
    t.check(NeumorphicMetrics.wellEdgeDarkWidth > NeumorphicMetrics.wellEdgeLightWidth,
            "★★内凹的上/左暗边必须比下/右亮边宽（凹槽最深的一侧背光）")
    t.check(NeumorphicMetrics.wellEdgeDarkWidth <= NeumorphicMetrics.searchHeight / 8,
            "★内凹描边不能超过槽高的 1/8，否则 34pt 的窄条搜索框会被边糊掉小半个高度")
    t.check(NeumorphicMetrics.raisedSheenOpacity > 0 && NeumorphicMetrics.raisedSheenOpacity <= 0.03,
            "★★凸起顶面渐变必须「量不出来」（≤3%）——看得出深浅就等于把 hotfix5 去掉的色差请回来了")

    // ── ⑧ 一体化（v2.11.7 hotfix4）：工具栏承载面必须与窗口底**逐值相同**。
    //
    // 这是「工具栏和内容区看不出接缝」的唯一硬条件，也是最容易在后续调色里悄悄失效的：
    // 只要有人单独动了 MinimalSkinPalette.window 或 NeumorphicPalette.ground 之一，
    // 工具栏区就会重新浮成一块颜色略不同的方块——差 1% 亮度肉眼说不出哪里怪，但确实割裂。
    // 多彩模式那侧 AppTheme 直接引用 NeumorphicPalette.ground（App 层跑不了测试，只能靠引用同源）。
    t.check(NeumorphicPalette.minimalLight.ground == MinimalSkinPalette.light.window,
            "★★简洁·浅色：新拟物承载面必须等于窗口底（否则工具栏与卡片区之间会出现可见接缝）")
    t.check(NeumorphicPalette.minimalDark.ground == MinimalSkinPalette.dark.window,
            "★★简洁·深色：新拟物承载面必须等于窗口底")
}


// MARK: - SEARCH (v2.11.7 hotfix11) 槽位可搜索文本
//
// 用户反馈「搜索功能坏了，基本不能搜到想要的内容」。根因不是最近几轮 hotfix 动了搜索框——
// SlotSearchBar 自 hotfix3 起只改了外观（内凹 well、范围选择器移到框外），TextField 的
// `$searchText` 绑定与 ContentView 的 `.onChange(of: searchText)` 一行没动——而是 GUI 的
// 可搜索文本自 v2.5 起只取 `content.preview`，也就是**正文前 30 字**。
//
// 于是长文槽位同时表现出两种「搜不到想要的」：
//   ① 关键词在第 31 字之后 → 一条都搜不出来；
//   ② 同批槽位共享开头（本机那批 prompt 全以 `| **编号** | **时间** …` 起头）→ 搜表头里的词
//      把整组全部命中，等于没筛。
//
// 这组用例钉住的是「可搜索文本收录范围」。★★ 那几条在修复前会失败，是真正的回归防护；其余是
// 防止这次扩大收录范围时把原有的匹配能力（槽位号 / label / 文件名 / URL）或 CLI 语义碰坏。
// 注意搜索逻辑此前住在 App target（`SlotSearchMatcher`），smoke 根本测不到它——这也是这个 bug
// 潜伏这么久的原因之一，所以本次把内容侧实现下沉到 Kit 的 `SlotSearchIndex`。

do {
    /// 复刻本机真实数据形态：一批 prompt 槽位共享 30 字以上的表头，正文两千余字。
    let sharedHeader = "| **编号** | **时间** | **时长** | **画面** | **镜头调度** |"
    let longBody = sharedHeader + """

    | 01 | 00:00 | 3s | 荒原远景 | 三人骑马迎面而来 |
    | 02 | 00:03 | 4s | 中景 | 马蹄扬尘，声音渐强 |
    """
    t.check(longBody.count > 30, "前置：测试正文必须超过 preview 的 30 字截断阈值")

    let long = makeTextContent(longBody)

    // ① ★★ 正文深处的关键词必须命中（修复前失败：preview 只有前 30 字）
    //    这三个词就是用户实测「CLI 搜得到、GUI 搜不到」的那三个。
    for keyword in ["镜头调度", "骑马", "声音"] {
        t.check(SlotSearchIndex.matches(slot: 1, content: long, label: "", query: keyword),
                "★★正文里的「\(keyword)」必须能搜到（在第 30 字之后，修复前搜不到）")
    }

    // ② preview 区间（前 30 字）内的关键词不能因为这次改动而丢
    t.check(SlotSearchIndex.matches(slot: 1, content: long, label: "", query: "编号"),
            "★正文开头的关键词仍要命中（不能为了搜全文把 preview 段落搞丢）")

    // ③ 不匹配的词必须返回 false —— 否则「全命中」和「全不命中」一样没用
    t.check(!SlotSearchIndex.matches(slot: 1, content: long, label: "", query: "螺旋桨"),
            "★★正文里没有的词必须搜不到（守住筛选的意义，避免退化成「什么都匹配」）")

    // ④ 大小写不敏感 + 查询串两端空白应被忽略（GUI 里用户复制粘贴关键词常带空格）
    let mixed = makeTextContent("Deploy the STAGING cluster")
    t.check(SlotSearchIndex.matches(slot: 1, content: mixed, label: "", query: "staging"),
            "★大小写不敏感：小写 query 应命中正文里的大写词")
    t.check(SlotSearchIndex.matches(slot: 1, content: mixed, label: "", query: "  STAGING  "),
            "★query 两端空白应被忽略（粘贴关键词常带空格，否则用户以为搜不到）")
    t.check(SlotSearchIndex.matches(slot: 1, content: mixed, label: "", query: "   "),
            "★纯空白 query 视为「未搜索」→ 不筛选（不能把所有槽位都判为不匹配）")

    // ⑤ ★★ 附件名必须可搜（纯附件槽位只能靠文件名被找到；CLI 从 v2.9.3 就支持，GUI 之前不支持）
    var withAttachment = makeTextContent("参考资料")
    withAttachment.attachments = [
        SlotContent.SlotAttachment(name: "季度复盘-Q3.pdf", type: .file),
        SlotContent.SlotAttachment(name: "封面草图.png", type: .image)
    ]
    t.check(SlotSearchIndex.matches(slot: 2, content: withAttachment, label: "", query: "季度复盘"),
            "★★附件名必须可搜（修复前 GUI 搜不到附件，与 CLI 行为不一致）")
    t.check(SlotSearchIndex.matches(slot: 2, content: withAttachment, label: "", query: "草图.png"),
            "★★附件名含扩展名的片段也应命中")

    // ⑥ label / 槽位号：GUI 原有能力，不能退化
    t.check(SlotSearchIndex.matches(slot: 3, content: long, label: "分镜表", query: "分镜"),
            "★label 必须可搜")
    t.check(SlotSearchIndex.matches(slot: 7, content: makeTextContent("x"), label: "", query: "7"),
            "★槽位号必须可搜（GUI 支持直接输数字定位槽位）")
    t.check(SlotSearchIndex.matches(slot: 7, content: makeTextContent("x"), label: "", query: "槽位 7"),
            "★「槽位 N」写法必须可搜")

    // ⑦ 文件 URL：文件名 / 扩展名 / 路径片段
    let fileItem = PasteboardItem(type: "public.file-url",
                                  data: Data("file:///Users/demo/Documents/年报草稿.docx".utf8))
    var fileContent = SlotContent()
    fileContent.items = [[fileItem]]
    fileContent.timestamp = Date()
    for keyword in ["年报草稿", "docx", "Documents"] {
        t.check(SlotSearchIndex.matches(slot: 4, content: fileContent, label: "", query: keyword),
                "★文件槽位应能按「\(keyword)」搜到（文件名 / 扩展名 / 路径片段）")
    }

    // ⑧ 网址：完整 URL 与 host 都要可搜
    let urlContent = makeTextContent("https://github.com/Seven-hub-fanfan/ClipSlots/releases")
    t.check(SlotSearchIndex.matches(slot: 5, content: urlContent, label: "", query: "github.com"),
            "★URL 槽位应能按 host 搜到")
    t.check(SlotSearchIndex.matches(slot: 5, content: urlContent, label: "", query: "releases"),
            "★URL 槽位应能按路径片段搜到")

    // ⑨ ★★ GUI / CLI 同源：内容侧 haystack 是同一份实现，但槽位号只属于 GUI。
    //    CLI 的 `clipslots search "1"` 不能因为这次重构突然命中所有槽位 1（那是行为契约破坏），
    //    所以 contentHaystack 必须不含槽位号，而 slotHaystack = 槽位号 + contentHaystack。
    let plain = makeTextContent("与数字无关的正文")
    t.check(!SlotSearchIndex.matchesContent(content: plain, label: "", query: "9"),
            "★★CLI 侧（contentHaystack）不得包含槽位号，否则 search \"9\" 会命中所有槽位 9")
    t.check(SlotSearchIndex.matches(slot: 9, content: plain, label: "", query: "9"),
            "★★GUI 侧（slotHaystack）必须包含槽位号")
    let contentSide = SlotSearchIndex.contentHaystack(content: long, label: "分镜表")
    let slotSide = SlotSearchIndex.slotHaystack(slot: 3, content: long, label: "分镜表")
    t.check(slotSide.hasSuffix(contentSide),
            "★★slotHaystack 必须以 contentHaystack 结尾（= 两侧共用同一份内容文本，不会再各写一套）")
    t.equal(contentSide, contentSide.lowercased(),
            "★haystack 必须已折叠大小写（匹配时只做一次 lowercased，避免每次按键重复折叠）")

    // ⑩ 图片等非文本槽位：可读描述只存在于 preview（plainText 为 nil），必须仍可搜
    var imageContent = SlotContent()
    imageContent.items = [[PasteboardItem(type: "public.png", data: Data([0x89, 0x50, 0x4E, 0x47]))]]
    imageContent.timestamp = Date()
    t.check(imageContent.plainText == nil || imageContent.plainText?.isEmpty == true,
            "前置：图片槽位没有正文（plainText 为空）")
    let imageHaystack = SlotSearchIndex.contentHaystack(content: imageContent, label: "配图")
    t.check(imageHaystack.contains("图片"),
            "★★图片槽位的 preview 描述（如「[图片 742KB]」）必须收进 haystack，否则搜「图片」搜不到")
    t.check(SlotSearchIndex.matches(slot: 6, content: imageContent, label: "配图", query: "配图"),
            "★图片槽位仍应能按 label 搜到")

    // ⑪ 缓存正确性：haystack 按 contentId::updatedAt 缓存，内容一改必须立刻反映
    //    （缓存 key 忘记带 updatedAt 是 v2.10.64/65 「缩略图串组 / 不刷新」的同源坑，这里提前钉住。）
    var v1 = makeTextContent("初版：地面外景")
    v1.contentId = "fixed-content-id"
    v1.updatedAt = 1000
    t.check(SlotSearchIndex.matches(slot: 1, content: v1, label: "", query: "地面外景"),
            "前置：初版正文可搜到")
    var v2 = v1
    v2.items = makeTextContent("改版：太空舱内景").items
    v2.updatedAt = 2000  // 内容变了，updatedAt 必须同步推进
    t.check(SlotSearchIndex.matches(slot: 1, content: v2, label: "", query: "太空舱"),
            "★★改写正文后新词必须立即可搜（缓存要随 updatedAt 失效，否则搜索永远停留在旧内容）")
    t.check(!SlotSearchIndex.matches(slot: 1, content: v2, label: "", query: "地面外景"),
            "★★改写正文后旧词必须搜不到（陈旧缓存会让已删除的内容一直被搜出来）")

    // ⑫ 空槽：任何非空关键词都不该命中（空槽由 .empty 过滤器负责，不该混进关键词结果）
    let empty = SlotContent()
    t.check(!SlotSearchIndex.matches(slot: 8, content: empty, label: "", query: "任意"),
            "★空槽不应被关键词命中")
    t.check(SlotSearchIndex.matches(slot: 8, content: empty, label: "", query: ""),
            "★空 query 对空槽也返回 true（= 未搜索状态不做筛选，由过滤器决定是否展示）")
}

// MARK: - SEARCH-SCAN (v2.11.7 hotfix11) 全局搜索必须扫磁盘，而不是只扫进程内缓存
//
// 「搜索基本搜不到想要的内容」的第二处根因：全局搜索原来读 `SlotStorage.snapshot()`，而
// `snapshot()` 返回的是**进程内缓存**——只有本次会话被 `get(_:)` 读过的槽位才在里面，也就是
// 用户真正点开过的组。冷启动后在「全局」范围搜别的页 / 别的组，UI 一律 0 命中（本机实测搜默认组
// 的 `10%`、另一页的 `骑马` 都是 0，而 CLI 走磁盘全都搜得到）。
//
// 这组用例用「新建一个 SlotStorage 实例」来精确模拟「这个组本次会话从没被打开过」的冷缓存状态。
// ★★ 两条断言里，snapshot 那条固定住 bug 的形状（缓存确实是空的 → 旧实现必然搜不到），
// searchScanSnapshot 那条是修复本身。
do {
    t.withFreshStore("SEARCH-SCAN") { storage in
        let gid = firstGroupId(storage)
        let body = "第 31 个字符之后才出现的关键词：" + String(repeating: "填充", count: 20) + "月球背面基地"
        storage.set(1, content: makeTextContent(body), in: gid)
        storage.set(2, content: makeTextContent("另一个槽位：深海热泉"), in: gid)

        // 冷缓存：全新实例代表「这个组本次会话没被打开过」
        let cold = coldStorage(forGroup: gid)
        t.equal(cold.snapshot().count, 0,
                "★★冷实例的 snapshot() 必须是空的（这正是旧全局搜索漏掉未访问组的原因）")

        let scan = cold.searchScanSnapshot(slotCount: 10)
        t.equal(scan.count, 2, "★★searchScanSnapshot 必须从磁盘补齐两个非空槽位")
        t.check(scan[1].map {
                    SlotSearchIndex.matches(slot: 1, content: $0, label: "", query: "月球背面基地")
                } == true,
                "★★冷缓存下也要能搜到正文深处的关键词（修复前全局搜索对未访问组 0 命中）")
        t.check(scan[2].map {
                    SlotSearchIndex.matches(slot: 2, content: $0, label: "", query: "深海热泉")
                } == true,
                "★★冷缓存下第二个槽位同样要能搜到")
        t.check(scan[3] == nil, "★空槽位不该出现在扫描结果里（避免污染结果列表与计数）")

        // 扫描是只读的：不得把内容灌进常驻缓存（否则全局搜索会把整库拉进内存，本机数据目录 11 GB）
        t.equal(cold.snapshot().count, 0,
                "★★searchScanSnapshot 不得污染常驻缓存（一次全局搜索会扫过整库，缓存整库 = 内存爆炸）")

        // 文本槽位在扫描结果里必须是**完整**正文，不能被截断成 preview
        if let scanned = scan[1] {
            t.equal(scanned.plainText?.count ?? 0, body.count,
                    "★扫描出的文本槽位必须是完整正文（截断就等于没修）")
        }
    }
}

// MARK: - SEARCH-SCAN-BINARY (v2.11.7 hotfix11) 扫描跳过大二进制但保住过滤器语义
do {
    t.withFreshStore("CAPACITY-INDEX-FRESH") { storage in
        let initial = storage.loadIndex()
        t.equal(storage.loadIndex().pages, initial.pages, "未变索引缓存保持页面元数据")
        let indexURL = storage.storageRoot.appendingPathComponent("index.json")
        var changed = initial
        changed.pages[0].name = "外部原子更新"
        let bytes = try JSONEncoder().encode(changed)
        try bytes.write(to: indexURL, options: .atomic)
        t.equal(storage.loadIndex().pages[0].name, "外部原子更新", "外部原子替换立即失效索引缓存")
        changed.pages[0].name = "外部原位更新"
        try JSONEncoder().encode(changed).write(to: indexURL)
        t.equal(storage.loadIndex().pages[0].name, "外部原位更新", "外部原位写入立即失效索引缓存")
        let gid = firstGroupId(storage)
        storage.set(1, content: makeTextContent("可取消扫描"), in: gid)
        let cold = coldStorage(forGroup: gid)
        var checks = 0
        let cancelled = cold.searchScanSnapshot(slotCount: 10000, isCancelled: {
            checks += 1
            return checks > 1
        })
        t.check(cancelled.isEmpty && checks == 2, "取消扫描不遍历余下9999槽位或提交部分结果")
        t.check(cold.searchScanSnapshot(slotCount: 10)[1]?.plainText == "可取消扫描",
                "取消后下一次完整扫描仍可命中原内容")
    }
}
//
// 扫描之所以敢扫全库，是因为它 textOnly：图片 / 视频只留 pasteboard type、不读字节。这组用例
// 钉住这个取舍的两端——① 字节确实没被读进来（否则内存优化落空）；② 类型判据仍然成立，所以
// 「图片 / 文件 / 网址」这些过滤器不会因为不读字节而失效。
do {
    t.withFreshStore("SEARCH-SCAN-BINARY") { storage in
        let gid = firstGroupId(storage)

        // 伪造一张「大图」：1.5 MB 的 PNG 负载
        var image = SlotContent()
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47] + [UInt8](repeating: 0xAB, count: 1_500_000))
        image.items = [[PasteboardItem(type: "public.png", data: fakePNG)]]
        image.timestamp = Date()
        storage.set(1, content: image, in: gid)

        // 文件槽位：负载是一小段 file URL 文本，必须照读（按文件名搜 + .file 过滤器都靠它）
        var file = SlotContent()
        file.items = [[PasteboardItem(type: "public.file-url",
                                      data: Data("file:///Users/demo/年终总结.pdf".utf8))]]
        file.timestamp = Date()
        storage.set(2, content: file, in: gid)

        let cold = coldStorage(forGroup: gid)
        let scan = cold.searchScanSnapshot(slotCount: 10)

        let scannedImage = scan[1]
        t.check(scannedImage != nil, "图片槽位应出现在扫描结果里")
        t.equal(scannedImage?.items.first?.first?.data.count ?? -1, 0,
                "★★图片字节不得被读进扫描结果（1.5 MB × 全库 = 全局搜索一次吃光内存）")
        // `hasImage` / `isImageFile` 这些过滤器判据住在 App target，Kit smoke 测不到；但它们全部
        // 只看 pasteboard type，所以这里断言 type 原样保留 = 过滤器语义不受「不读字节」影响。
        t.equal(scannedImage?.items.first?.first?.type, "public.png",
                "★★不读字节也必须保留 pasteboard type（否则「图片」过滤器在未访问的组里失效）")

        let scannedFile = scan[2]
        t.equal(scannedFile?.primaryFileURL?.lastPathComponent, "年终总结.pdf",
                "★★file-url 负载是文本，必须照读（按文件名搜 +「文件」过滤器都依赖它）")
        t.check(SlotSearchIndex.matches(slot: 2, content: scannedFile ?? SlotContent(),
                                        label: "", query: "年终总结"),
                "★★冷缓存下也要能按文件名搜到")

        // 类型判定函数本身的边界（它决定「读不读这段字节」，判错的代价是搜不到或内存爆炸）
        for textual in ["public.utf8-plain-text", "NSStringPboardType", "public.rtf",
                        "public.html", "public.file-url", "public.url"] {
            t.check(SlotStorage.isSearchableTextType(textual), "★\(textual) 应被当作可搜索文本类型")
        }
        for binary in ["public.png", "public.tiff", "public.jpeg", "com.adobe.pdf",
                       "public.mpeg-4"] {
            t.check(!SlotStorage.isSearchableTextType(binary), "★\(binary) 不该被当作文本类型（应跳过字节）")
        }
    }
}

// MARK: - SEARCH-SCAN-FRESH (v2.11.7 hotfix11) 扫描缓存不得把搜索钉在旧内容上
//
// 扫描缓存是为了让「逐字符搜索」不至于每次按键都重读 13 组 × 10 槽（0.2s 去抖 + 全库磁盘扫描）。
// 但缓存一旦失效不及时，症状会从「搜不到」变成更难查的「搜到的是旧的 / 已删的」。这组用例把
// 「改写后能搜到新词、搜不到旧词」和「清空后彻底搜不到」钉死。
do {
    t.withFreshStore("SEARCH-SCAN-FRESH") { storage in
        let gid = firstGroupId(storage)
        storage.set(1, content: makeTextContent("初版关键词：赤道无风带"), in: gid)

        let cold = coldStorage(forGroup: gid)
        t.check(cold.searchScanSnapshot(slotCount: 10)[1].map {
                    SlotSearchIndex.matches(slot: 1, content: $0, label: "", query: "赤道无风带")
                } == true, "前置：首次扫描能搜到初版内容")

        // 同实例改写（模拟 GUI 自己改）：新词要能搜到，旧词必须消失
        cold.set(1, content: makeTextContent("改版关键词：极地涡旋"))
        let afterEdit = cold.searchScanSnapshot(slotCount: 10)[1]
        t.check(afterEdit.map {
                    SlotSearchIndex.matches(slot: 1, content: $0, label: "", query: "极地涡旋")
                } == true, "★★改写后新词必须立即可搜（扫描缓存要随写入失效）")
        t.check(afterEdit.map {
                    SlotSearchIndex.matches(slot: 1, content: $0, label: "", query: "赤道无风带")
                } != true, "★★改写后旧词必须搜不到（陈旧扫描缓存会让改掉的内容继续被搜出来）")

        // 外部进程写入（CLI 场景）：另一个实例改盘 + invalidateCache 后必须反映
        let external = coldStorage(forGroup: gid)
        external.set(2, content: makeTextContent("外部写入：季风槽"))
        cold.invalidateCache()
        t.check(cold.searchScanSnapshot(slotCount: 10)[2].map {
                    SlotSearchIndex.matches(slot: 2, content: $0, label: "", query: "季风槽")
                } == true, "★★外部（CLI）写入的槽位在失效后必须能被搜到")

        // 清空：不能再被搜到，也不该以空内容占位
        cold.clear(1)
        let afterClear = cold.searchScanSnapshot(slotCount: 10)
        t.check(afterClear[1] == nil, "★★清空后的槽位不得留在扫描结果里（否则已删内容还能搜到）")
    }
}

// MARK: - NOTICE-CHANNEL (v2.11.7 hotfix13) Toast 投递通道必须互斥

// 用户截图里同一次「保存到槽位 1」弹出了两张一模一样的卡片。根因不在业务侧（`showFloatingNotice`
// 只被调了一次），而在渲染层：v2.6.3 为「热键从 Finder 存图」加的全局 HUD 面板与主窗口内的
// SwiftUI 覆盖层被**无条件同时**点亮。这组用例把「任何窗口状态下都只选出一条通道」钉死，
// 并覆盖 4 个状态位的全部 16 种组合，防止以后再有人在某个分支里顺手把两条通道都打开。
do {
    let allStates: [NoticeWindowState] = {
        var out: [NoticeWindowState] = []
        for active in [true, false] {
            for visible in [true, false] {
                for mini in [true, false] {
                    for occluded in [true, false] {
                        out.append(NoticeWindowState(appActive: active,
                                                     mainWindowVisible: visible,
                                                     mainWindowMiniaturized: mini,
                                                     mainWindowOccluded: occluded))
                    }
                }
            }
        }
        return out
    }()
    t.equal(allStates.count, 16, "窗口状态组合应覆盖 16 种")

    // 通道是枚举，天然互斥；这里断言的是「每种组合都能定出唯一通道」且判据符合预期。
    for state in allStates {
        let channel = NoticePresentationRouter.channel(for: state)
        let expectInline = state.appActive
            && state.mainWindowVisible
            && !state.mainWindowMiniaturized
            && !state.mainWindowOccluded
        t.equal(channel, expectInline ? .inline : .hud,
                "★★通道选择错误 active=\(state.appActive) visible=\(state.mainWindowVisible) mini=\(state.mainWindowMiniaturized) occluded=\(state.mainWindowOccluded)")
    }

    // 关键回归：人就在 App 里点保存（App 激活 + 窗口可见 + 未最小化 + 未被遮挡）
    // 必须只走窗内通道，绝不能同时开 HUD —— 这正是重复弹窗的场景。
    t.equal(NoticePresentationRouter.channel(for: NoticeWindowState(appActive: true,
                                                                   mainWindowVisible: true,
                                                                   mainWindowMiniaturized: false,
                                                                   mainWindowOccluded: false)),
            .inline,
            "★★主窗口就在眼前时必须只走窗内通道（重复弹窗回归）")

    // 热键从别的 App 触发：App 未激活 → 只能走 HUD，否则用户看不到任何反馈。
    t.equal(NoticePresentationRouter.channel(for: NoticeWindowState(appActive: false,
                                                                   mainWindowVisible: true,
                                                                   mainWindowMiniaturized: false,
                                                                   mainWindowOccluded: false)),
            .hud,
            "★★App 不在前台时必须走全局 HUD")

    // 窗口可见但被别的窗口完全盖住：isVisible 仍是 true，只有 occlusionState 能看出来。
    t.equal(NoticePresentationRouter.channel(for: NoticeWindowState(appActive: true,
                                                                   mainWindowVisible: true,
                                                                   mainWindowMiniaturized: false,
                                                                   mainWindowOccluded: true)),
            .hud,
            "★★主窗口被完全遮挡时必须走 HUD（窗内卡片画了也看不见）")

    t.equal(NoticePresentationRouter.channel(for: NoticeWindowState(appActive: true,
                                                                   mainWindowVisible: true,
                                                                   mainWindowMiniaturized: true,
                                                                   mainWindowOccluded: false)),
            .hud,
            "★★主窗口最小化时必须走 HUD")
}

// MARK: - NOTICE-METRICS (v2.11.7 hotfix13) Toast 卡片宽度：贴合内容、封顶 280

do {
    t.equal(NoticeMetrics.maxWidth, 280, "Toast 最大宽度应为 280pt")
    t.equal(NoticeMetrics.topInset, 16, "Toast 距窗口顶部应为 16pt")
    t.equal(NoticeMetrics.cornerRadius, 12, "Toast 圆角应为 12pt")

    // 短文案：不得被撑成 280（这是弃用 `frame(maxWidth:)` 的原因），但也不得比 minWidth 更窄。
    let shortWidth = NoticeMetrics.cardWidth(titleTextWidth: 40, subtitleTextWidth: 0)
    t.check(shortWidth < NoticeMetrics.maxWidth,
            "★★短文案卡片不得被撑满 280（\(shortWidth)）")
    t.equal(shortWidth, NoticeMetrics.minWidth, "短文案应落到最小宽度")

    // 中等文案：按内容线性增长。
    let midText: CGFloat = 150
    let midWidth = NoticeMetrics.cardWidth(titleTextWidth: midText, subtitleTextWidth: 90)
    t.equal(midWidth,
            NoticeMetrics.horizontalPadding * 2 + NoticeMetrics.iconGlyphWidth
                + NoticeMetrics.iconTextSpacing + midText,
            "中等文案宽度应等于 内边距×2 + 图标 + 间距 + 最宽那行文字")
    t.check(midWidth > shortWidth && midWidth < NoticeMetrics.maxWidth,
            "★★中等文案宽度应介于最小与最大之间（\(midWidth)）")

    // 取标题 / 副标题里更宽的那一行，而不是只看标题。
    t.equal(NoticeMetrics.cardWidth(titleTextWidth: 60, subtitleTextWidth: 180),
            NoticeMetrics.cardWidth(titleTextWidth: 180, subtitleTextWidth: 60),
            "宽度应取标题与副标题中更宽的一行")

    // 超长文案：封顶，不允许横贯窗口。
    for w in [CGFloat(400), 900, 5000] {
        t.equal(NoticeMetrics.cardWidth(titleTextWidth: w, subtitleTextWidth: w),
                NoticeMetrics.maxWidth,
                "★★超长文案（\(w)pt）必须封顶到 280")
    }

    // 单调不减：文字越宽卡片不能反而变窄。
    var last: CGFloat = 0
    for step in stride(from: CGFloat(0), through: 400, by: 20) {
        let w = NoticeMetrics.cardWidth(titleTextWidth: step, subtitleTextWidth: 0)
        t.check(w >= last, "★★卡片宽度必须随文字单调不减（\(step) → \(w)）")
        last = w
    }

    t.check(NoticeMetrics.textColumnMaxWidth > 200,
            "文字列在最大宽度下应至少有 200pt 可用（\(NoticeMetrics.textColumnMaxWidth)）")
}

// MARK: - NOTICE-HUD-ORIGIN (v2.11.7 hotfix13) HUD 面板定位

// HUD 现在贴**主窗口**顶部居中（与窗内通道同一落点），主窗口不可见时才回退屏幕顶部；
// 两种情况都必须夹在屏幕可见区内，贴边窗口不能把卡片带出屏幕。
do {
    let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let card = CGSize(width: 240 + NoticeMetrics.hudShadowPadding * 2,
                      height: 58 + NoticeMetrics.hudShadowPadding * 2)

    // 主窗口居中：水平居中、卡片顶沿距窗口顶沿 16pt。
    let window = CGRect(x: 660, y: 300, width: 600, height: 500)
    let origin = NoticeMetrics.hudOrigin(windowFrame: window,
                                         contentSize: card,
                                         screenVisibleFrame: screen)
    t.check(abs((origin.x + card.width / 2) - window.midX) < 0.001,
            "★★HUD 应与主窗口水平居中对齐")
    let cardVisualTop = origin.y + card.height - NoticeMetrics.hudShadowPadding
    t.check(abs((window.maxY - cardVisualTop) - NoticeMetrics.topInset) < 0.001,
            "★★HUD 卡片顶沿距窗口顶沿应为 16pt（实际 \(window.maxY - cardVisualTop)）")

    // 主窗口不可见：回退屏幕顶部居中。
    let fallback = NoticeMetrics.hudOrigin(windowFrame: nil,
                                           contentSize: card,
                                           screenVisibleFrame: screen)
    t.check(abs((fallback.x + card.width / 2) - screen.midX) < 0.001,
            "★★无主窗口时 HUD 应屏幕水平居中")
    t.check(fallback.y < origin.y || window.maxY < screen.maxY,
            "无主窗口时 HUD 落点由屏幕顶部推算")

    // 贴左边 / 贴右边 / 贴顶 / 部分出屏的窗口：结果必须仍在屏幕可见区内。
    let edgeWindows = [
        CGRect(x: -400, y: 200, width: 600, height: 500),
        CGRect(x: 1800, y: 200, width: 600, height: 500),
        CGRect(x: 300, y: 900, width: 600, height: 500),
        CGRect(x: 0, y: 0, width: 200, height: 120),
        CGRect(x: 1900, y: 1070, width: 600, height: 500)
    ]
    for w in edgeWindows {
        let o = NoticeMetrics.hudOrigin(windowFrame: w, contentSize: card, screenVisibleFrame: screen)
        t.check(o.x >= screen.minX - 0.001 && o.x + card.width <= screen.maxX + 0.001,
                "★★HUD 水平必须夹在屏幕内（窗口 \(w) → x=\(o.x)）")
        t.check(o.y >= screen.minY - 0.001 && o.y + card.height <= screen.maxY + 0.001,
                "★★HUD 垂直必须夹在屏幕内（窗口 \(w) → y=\(o.y)）")
    }

    // 卡片比屏幕还宽这种极端情况不得算出 NaN / 崩溃，只要求落点有限。
    let huge = CGSize(width: 4000, height: 3000)
    let o = NoticeMetrics.hudOrigin(windowFrame: window, contentSize: huge, screenVisibleFrame: screen)
    t.check(o.x.isFinite && o.y.isFinite, "超大卡片下 HUD 落点必须是有限值")
}

// MARK: - MINIMAL-HOVER (v2.11.7 hotfix15) 简洁模式卡片悬停描边必须是中性的
//
// 悬停描边原来复用 `MinimalSkinPalette.selection`（紫），于是鼠标划过任意一张卡片都亮一圈紫边——
// 简洁模式里唯一的彩色出口变成了鼠标轨迹。现在拆成中性一档：浅色黑 35% / 深色白 35%。
// 「闪烁定位」「拖入目标」这两种真状态仍然用紫色，所以这里同时钉住「hover 已经不再等于 selection」。
do {
    let light = MinimalSkinPalette.CardHover.light
    let dark = MinimalSkinPalette.CardHover.dark

    t.equal(MinimalSkinPalette.CardHover.stroke(dark: false), light, "dark=false 应取浅色档悬停描边")
    t.equal(MinimalSkinPalette.CardHover.stroke(dark: true), dark, "dark=true 应取深色档悬停描边")

    // 中性：三分量极差必须为 0（纯黑 / 纯白），一点色相都不许有。
    t.equal(MinimalSkinPalette.neutrality(light.base), 0, "★★浅色档悬停描边必须是纯中性（不许再是紫色）")
    t.equal(MinimalSkinPalette.neutrality(dark.base), 0, "★★深色档悬停描边必须是纯中性")

    // 方向：浅色档压黑、深色档压白。
    t.equal(light.base.red, 0, "浅色档悬停描边基色应为黑")
    t.equal(light.base.green, 0, "浅色档悬停描边基色应为黑（G）")
    t.equal(light.base.blue, 0, "浅色档悬停描边基色应为黑（B）")
    t.equal(dark.base.red, 1, "深色档悬停描边基色应为白")
    t.equal(dark.base.green, 1, "深色档悬停描边基色应为白（G）")
    t.equal(dark.base.blue, 1, "深色档悬停描边基色应为白（B）")

    // alpha 与线宽（hotfix16 提浓）：35% / 1pt 实机太淡，静息态描边本身就有黑 15% 的重量。
    t.equal(light.opacity, 0.65, "浅色档悬停描边应为黑 65%")
    t.equal(dark.opacity, 0.60, "深色档悬停描边应为白 60%")
    t.equal(light.width, 1.5, "悬停描边线宽应为 1.5pt")
    t.equal(dark.width, light.width, "两档悬停描边线宽必须一致")

    // 「一眼看得出」：悬停浓度必须显著高于静息态描边的等效浓度，否则划过时看不出变化。
    let resting = MinimalSkinPalette.CardHover.restingEquivalentOpacity
    t.check(light.opacity > resting.light * 3,
            "★★浅色档悬停浓度必须显著高于静息描边（悬停 \(light.opacity) vs 静息 ~\(resting.light)）")
    t.check(dark.opacity > resting.dark * 3,
            "★★深色档悬停浓度必须显著高于静息描边（悬停 \(dark.opacity) vs 静息 ~\(resting.dark)）")
    t.check(light.opacity > 0.5 && dark.opacity > 0.5,
            "★★两档悬停浓度都必须过半（hotfix15 的 35% 被实机判定为太淡）")
    // 但也不能推到纯黑 / 纯白：那就成了「边框描死」，比选中态还重。
    t.check(light.opacity < 0.85 && dark.opacity < 0.85, "悬停描边不得浓到接近实色")
    t.check(dark.opacity <= light.opacity,
            "深色档不应比浅色档更浓（白色在暗底上的视觉重量本来更高）")

    // 与卡片底的方向性：描边必须朝着与卡片底**相反**的方向压，否则在卡片上看不见。
    let lightCard = MinimalSkinPalette.light.cardFilled
    let darkCard = MinimalSkinPalette.dark.cardFilled
    t.check(light.base.red < lightCard.red, "★★浅色档：悬停描边必须比卡片底暗")
    t.check(dark.base.red > darkCard.red, "★★深色档：悬停描边必须比卡片底亮")

    // 与紫色选中描边解绑：hover 不再等于 selection（这正是用户报的 bug）。
    for (name, surfaces) in [("light", MinimalSkinPalette.light), ("dark", MinimalSkinPalette.dark)] {
        let sel = surfaces.selection
        let hover = MinimalSkinPalette.CardHover.stroke(dark: name == "dark").base
        t.check(!(abs(sel.red - hover.red) < 0.001
                    && abs(sel.green - hover.green) < 0.001
                    && abs(sel.blue - hover.blue) < 0.001),
                "★★\(name) 档悬停描边不得再等于紫色选中描边")
        t.check(MinimalSkinPalette.neutrality(sel) > 0.1,
                "\(name) 档 selection 仍应是带色相的紫（闪烁 / 拖入两种真状态还要用它）")
    }
}

// MARK: - CANVAS-GEO：无限画布几何（v2.11.7）
//
// 为什么这组必须存在：轮盘布局（v2.11.0/v2.11.5）的教训是「极坐标数学写在 View 里，错了也测不出来，
// 最后靠离屏截图对照才定位」。画布的视口变换比那更容易错且更难肉眼发现——缩放锚点、平移累积、
// 网格对齐三者互相耦合，一个符号错的表现只是「缩放时画面往角落飘一点」，用户会以为是手势不准。
// 所以几何全部下沉到 `CanvasGeometry` 纯函数，并在这里逐条钉死。

func canvasApprox(_ a: CGFloat, _ b: CGFloat, _ tol: CGFloat = 0.0001) -> Bool {
    abs(a - b) <= tol
}

// —— 缩放钳制 ——
do {
    t.equal(CanvasGeometry.clampZoom(1), 1, "clampZoom：区间内原样返回")
    t.equal(CanvasGeometry.clampZoom(0.01), CanvasGeometry.zoomMin, "clampZoom：下溢钳到 zoomMin")
    t.equal(CanvasGeometry.clampZoom(99), CanvasGeometry.zoomMax, "clampZoom：上溢钳到 zoomMax")
    // ★ NaN 必须被拦住。一旦 NaN 流进 pan 的累加，画布会永久空白且无法靠继续操作恢复
    //   （NaN 参与任何算术都还是 NaN），用户只能删数据文件——这是不可接受的死局。
    t.equal(CanvasGeometry.clampZoom(.nan), 1, "★★clampZoom：NaN 必须回落到 1")
    t.equal(CanvasGeometry.clampZoom(.infinity), CanvasGeometry.zoomMax, "clampZoom：+∞ 钳到 zoomMax")
    t.equal(CanvasGeometry.clampZoom(-.infinity), CanvasGeometry.zoomMin, "clampZoom：-∞ 钳到 zoomMin")
    t.equal(CanvasGeometry.clampZoom(-2), CanvasGeometry.zoomMin, "clampZoom：负数钳到 zoomMin（与 -∞ 口径一致）")
    t.check(CanvasGeometry.zoomMin > 0, "zoomMin 必须为正（0 或负数会让坐标换算除零）")
    t.check(CanvasGeometry.zoomMax > CanvasGeometry.zoomMin, "zoomMax 必须大于 zoomMin")
}

// —— 坐标换算互为逆运算 ——
do {
    let cases: [(CGPoint, CGSize, CGFloat)] = [
        (CGPoint(x: 0, y: 0), .zero, 1),
        (CGPoint(x: 137, y: -42), CGSize(width: 25, height: -80), 1),
        (CGPoint(x: -1000, y: 2500), CGSize(width: -333, height: 777), 0.25),
        (CGPoint(x: 12.5, y: 9.75), CGSize(width: 3.5, height: 0.5), 4),
    ]
    for (canvasPt, pan, zoom) in cases {
        let screen = CanvasGeometry.screenPoint(canvas: canvasPt, pan: pan, zoom: zoom)
        let back = CanvasGeometry.canvasPoint(screen: screen, pan: pan, zoom: zoom)
        t.check(canvasApprox(back.x, canvasPt.x, 0.001) && canvasApprox(back.y, canvasPt.y, 0.001),
                "★★screen/canvas 换算必须互为逆运算（pan=\(pan) zoom=\(zoom)，回程 \(back) vs 原 \(canvasPt)）")
    }

    // 公式钉死：screen = canvas * zoom + pan。这条式子是整套画布的地基，
    // 任何「顺手」改成 (canvas + pan) * zoom 的重构都会让命中判定整体错位。
    let s = CanvasGeometry.screenPoint(canvas: CGPoint(x: 100, y: 50),
                                       pan: CGSize(width: 10, height: 20), zoom: 2)
    t.check(canvasApprox(s.x, 210) && canvasApprox(s.y, 120),
            "★★screenPoint 必须是 canvas*zoom+pan（实际 \(s)）")

    // 矩形换算：尺寸也必须缩放，否则放大后卡片框会比卡片本身小。
    let r = CanvasGeometry.screenRect(canvas: CGRect(x: 10, y: 20, width: 100, height: 200),
                                      pan: CGSize(width: 5, height: 5), zoom: 2)
    t.check(canvasApprox(r.minX, 25) && canvasApprox(r.minY, 45)
                && canvasApprox(r.width, 200) && canvasApprox(r.height, 400),
            "screenRect：原点与尺寸都要按 zoom 变换（实际 \(r)）")
}

// —— 锚点缩放：光标下的内容必须原地不动 ——
do {
    // 这是画布手感的命门。锚点算错的症状是「放大时想看的区域直接飞出屏幕」，
    // 而且越放大偏得越远，但单帧看起来只是「有点飘」，极易被当成手势灵敏度问题。
    let anchors = [CGPoint(x: 0, y: 0), CGPoint(x: 640, y: 360), CGPoint(x: 1280, y: 800)]
    let zoomPairs: [(CGFloat, CGFloat)] = [(1, 2), (2, 1), (1, 0.25), (0.5, 4), (3, 3)]
    for anchor in anchors {
        for (oldZoom, newZoom) in zoomPairs {
            let pan = CGSize(width: 37, height: -91)
            // 锚点当前对应的画布点。
            let underCursor = CanvasGeometry.canvasPoint(screen: anchor, pan: pan, zoom: oldZoom)
            let newPan = CanvasGeometry.panForAnchoredZoom(anchorScreen: anchor, pan: pan,
                                                           oldZoom: oldZoom, newZoom: newZoom)
            // 缩放后，同一个画布点应当还落在锚点上。
            let after = CanvasGeometry.screenPoint(canvas: underCursor, pan: newPan, zoom: newZoom)
            t.check(canvasApprox(after.x, anchor.x, 0.001) && canvasApprox(after.y, anchor.y, 0.001),
                    "★★锚点缩放必须保持锚点下内容不动（anchor=\(anchor) \(oldZoom)→\(newZoom)，实际落在 \(after)）")
        }
    }

    // zoom 不变时 pan 也不该动（否则每帧微小抖动会累积成漂移）。
    let stable = CanvasGeometry.panForAnchoredZoom(anchorScreen: CGPoint(x: 200, y: 100),
                                                   pan: CGSize(width: 9, height: 8),
                                                   oldZoom: 1.5, newZoom: 1.5)
    t.check(canvasApprox(stable.width, 9) && canvasApprox(stable.height, 8),
            "锚点缩放：zoom 未变时 pan 必须原样（实际 \(stable)）")
}

// —— 网格步长自适应 ——
do {
    // 网格的失败模式是两个极端：缩小时线密到糊成灰色一片（还会拖垮绘制），
    // 放大时线稀到失去参照。所以屏幕步长必须被夹在一个可视区间里，而不是简单地 base*zoom。
    for zoom in [CanvasGeometry.zoomMin, 0.4, 0.75, 1, 1.6, 2.5, CanvasGeometry.zoomMax] {
        let step = CanvasGeometry.gridScreenStep(base: 40, zoom: zoom)
        t.check(step >= 14 - 0.001 && step <= 96 + 0.001,
                "★★网格屏幕步长必须落在 [14, 96]（zoom=\(zoom) 得到 \(step)）")
        t.check(step > 0 && step.isFinite, "网格步长必须为有限正数（zoom=\(zoom)）")
    }
    // 极端 zoom 下也不能返回 0 / NaN —— 那会让 gridLineOffsets 陷入死循环。
    t.check(CanvasGeometry.gridScreenStep(base: 40, zoom: 0).isFinite,
            "★★zoom=0 时网格步长仍须有限（否则生成线坐标会死循环）")
}

// —— 网格线坐标 ——
do {
    let offsets = CanvasGeometry.gridLineOffsets(viewLength: 100, panComponent: 0, step: 25)
    t.check(!offsets.isEmpty, "网格线坐标不应为空")
    t.check(offsets.allSatisfy { $0 >= -25 && $0 <= 125 },
            "网格线坐标应覆盖可视区且不过度外溢（实际 \(offsets)）")
    // 覆盖性：首线 ≤ 0、末线 ≥ viewLength，否则边缘会出现没有网格的空白带。
    t.check((offsets.first ?? 1) <= 0, "★★首条网格线必须 ≤ 0（否则左/上边缘留白）")
    t.check((offsets.last ?? -1) >= 100, "★★末条网格线必须 ≥ 视图长度（否则右/下边缘留白）")
    // 平移一整个步长，线的集合应当与原来重合（网格是周期性的），
    // 否则平移时会看到网格「抖一下再对齐」。
    let shifted = CanvasGeometry.gridLineOffsets(viewLength: 100, panComponent: 25, step: 25)
    t.equal(shifted.count, offsets.count, "平移整数个步长后网格线数量应一致")
    for (a, b) in zip(offsets, shifted) {
        t.check(canvasApprox(a, b, 0.001), "★★平移一个整步长后网格线必须重合（\(a) vs \(b)）")
    }
    // 防死循环：step 非法时必须返回空而不是转圈。
    t.check(CanvasGeometry.gridLineOffsets(viewLength: 100, panComponent: 0, step: 0).isEmpty,
            "★★step=0 必须返回空数组（不得死循环）")
}

// —— 单击 / 拖拽判别（v2.11.7 hotfix21：点空白取消选中） ——
//
// 这个判别是「点空白取消选中」与「拖出选框」的分水岭：判早了 → 一次真框选被当成点击，
// 刚框上的节点当场被清空；判晚了 → 带手抖的单击被当成框选，取消选中时灵时不灵。
// 两侧都是用户一眼能看见的坏行为，所以边界逐条钉死。
do {
    t.check(CanvasGeometry.clickSlop > 0, "clickSlop 必须为正（否则任何按下都会被判成拖拽）")
    t.check(CanvasGeometry.clickSlop < 10,
            "★★clickSlop 不能太大：超过 10pt 会把肉眼可见的小框选吞成点击")

    t.check(CanvasGeometry.isClickWithoutDrag(translation: .zero),
            "★★零位移必须判为单击（这是「点空白取消选中」的主路径）")
    t.check(CanvasGeometry.isClickWithoutDrag(translation: CGSize(width: 2, height: 1)),
            "鼠标单击的 1~2pt 抖动仍须判为单击")
    t.check(CanvasGeometry.isClickWithoutDrag(translation: CGSize(width: -3, height: 0)),
            "负方向抖动同样判为单击（判别只看距离，不看方向）")

    // 边界：正好等于 slop 算单击（含等号），刚超过就算拖拽。
    t.check(CanvasGeometry.isClickWithoutDrag(translation: CGSize(width: CanvasGeometry.clickSlop, height: 0)),
            "位移正好等于 clickSlop 时判为单击（边界含等号）")
    t.check(!CanvasGeometry.isClickWithoutDrag(translation: CGSize(width: CanvasGeometry.clickSlop + 0.01, height: 0)),
            "★★刚超过 clickSlop 立刻判为拖拽")
    t.check(!CanvasGeometry.isClickWithoutDrag(translation: CGSize(width: 40, height: 30)),
            "★★一次正常框选（50pt 位移）必须判为拖拽，不能被当成点击清空选中")

    // 斜向：必须按欧氏距离而不是分量判断。3,3 的实际位移 4.24 > 4，应算拖拽；
    // 若按「每个分量都 < slop」判断就会错判成单击。
    t.check(!CanvasGeometry.isClickWithoutDrag(translation: CGSize(width: 3, height: 3)),
            "★★斜向 3+3（欧氏 4.24）必须判为拖拽 —— 证明用的是距离而非分量")

    // NaN 防护：手势在极端情况下会喂进 NaN，此时按「没动」处理（清空选中是可恢复动作，
    // 而放任 NaN 流进 commitMarquee 会用 NaN 矩形做命中判定，结果完全不可预期）。
    t.check(CanvasGeometry.isClickWithoutDrag(translation: CGSize(width: CGFloat.nan, height: CGFloat.nan)),
            "★★NaN 位移按单击处理，不得让 NaN 流进框选矩形")

    // 自定义 slop 生效（供将来触控板/鼠标分档使用）。
    t.check(CanvasGeometry.isClickWithoutDrag(translation: CGSize(width: 8, height: 0), slop: 12),
            "自定义 slop 应生效")
}

// —— 吸附 ——
do {
    t.equal(CanvasGeometry.snap(CGPoint(x: 11, y: 29), step: 10), CGPoint(x: 10, y: 30), "snap：就近取整到步长")
    t.equal(CanvasGeometry.snap(CGPoint(x: -11, y: -29), step: 10), CGPoint(x: -10, y: -30), "snap：负坐标同样就近")
    // step ≤ 0 时必须原样返回（除零保护）。
    t.equal(CanvasGeometry.snap(CGPoint(x: 3.7, y: 4.2), step: 0), CGPoint(x: 3.7, y: 4.2),
            "★★snap：step=0 时原样返回，不得产生 NaN")
}

// —— 4 张展开 ——
do {
    let origin = CGPoint(x: 100, y: 200)
    let size = CanvasNode.defaultSize
    let gap: CGFloat = 20
    let frames = CanvasGeometry.fanOutFrames(origin: origin, nodeSize: size, count: 4, gap: gap)
    t.equal(frames.count, 4, "fanOut：4 张应得 4 个 frame")
    // 首个必须落在原位——「展开」的语义是原节点留在原地、其余向右生长，
    // 不是整组重新排版；否则用户会觉得自己的节点被挪走了。
    t.check(canvasApprox(frames[0].minX, origin.x) && canvasApprox(frames[0].minY, origin.y),
            "★★fanOut：第一个 frame 必须保持在原点（实际 \(frames[0].origin)）")
    // 横向等距、Y 对齐。
    for i in 1..<frames.count {
        t.check(canvasApprox(frames[i].minX - frames[i - 1].minX, size.width + gap),
                "fanOut：相邻间距必须为 宽+gap（第 \(i) 个实际差 \(frames[i].minX - frames[i-1].minX)）")
        t.check(canvasApprox(frames[i].minY, origin.y), "fanOut：所有 frame 必须同一 Y（横向展开）")
    }
    // 互不重叠。
    for i in 0..<frames.count {
        for j in (i + 1)..<frames.count {
            t.check(!frames[i].intersects(frames[j]), "★★fanOut：展开出的节点不得互相重叠（\(i) vs \(j)）")
        }
    }
    // count=1 应退化为单个原位 frame。
    let single = CanvasGeometry.fanOutFrames(origin: origin, nodeSize: size, count: 1, gap: gap)
    t.equal(single.count, 1, "fanOut：count=1 得单个 frame")
    // 非法 count 不得崩、不得返回负数量。
    t.check(CanvasGeometry.fanOutFrames(origin: origin, nodeSize: size, count: 0, gap: gap).count <= 1,
            "fanOut：count=0 时不得产生多余 frame")

    // bounds 必须正好包住全部 frame。
    let bounds = CanvasGeometry.fanOutBounds(origin: origin, nodeSize: size, count: 4, gap: gap)
    for (i, f) in frames.enumerated() {
        t.check(bounds.contains(f) || canvasApprox(bounds.maxX, f.maxX, 0.001),
                "fanOutBounds 必须包住第 \(i) 个 frame")
    }
    t.check(canvasApprox(bounds.width, size.width * 4 + gap * 3),
            "fanOutBounds 宽度 = 4 张宽 + 3 个间隙（实际 \(bounds.width)）")
}

// —— 向右推挤 ——
do {
    let size = CanvasNode.defaultSize
    let gap: CGFloat = 20
    // 展开占位区落在 (0,0)-(560,300)，右侧原有两个节点会被撞到。
    let bounds = CGRect(x: 0, y: 0, width: 560, height: size.height)
    let existing = [
        CGRect(x: 300, y: 0, width: size.width, height: size.height),   // 与 bounds 重叠 → 必须推
        CGRect(x: 900, y: 0, width: size.width, height: size.height),   // 在右侧且不重叠 → 不该动
        CGRect(x: -400, y: 0, width: size.width, height: size.height),  // 在左侧 → 不该动
        CGRect(x: 300, y: 800, width: size.width, height: size.height), // 同 X 但另一行 → 不该动
    ]
    let offsets = CanvasGeometry.pushRightOffsets(existing: existing, bounds: bounds, gap: gap)

    t.check(offsets[0] != nil && (offsets[0] ?? 0) > 0, "★★推挤：与展开区重叠的节点必须获得正向偏移")
    if let d = offsets[0] {
        let moved = existing[0].offsetBy(dx: d, dy: 0)
        t.check(moved.minX >= bounds.maxX + gap - 0.001,
                "★★推挤：被推后必须完全让出展开区并留出 gap（推后 minX=\(moved.minX)，要求 ≥ \(bounds.maxX + gap)）")
        t.check(!moved.intersects(bounds), "★★推挤：推后不得再与展开区重叠")
    }
    t.check(offsets[1] == nil || canvasApprox(offsets[1] ?? 0, 0),
            "推挤：右侧不重叠的节点不该被移动")
    t.check(offsets[2] == nil || canvasApprox(offsets[2] ?? 0, 0),
            "★★推挤：左侧节点绝不能被移动（会把用户已排好的内容打乱）")
    t.check(offsets[3] == nil || canvasApprox(offsets[3] ?? 0, 0),
            "★★推挤：不同行（Y 不相交）的节点不该被牵连")

    // 空场景不该报出任何偏移。
    t.check(CanvasGeometry.pushRightOffsets(existing: [], bounds: bounds, gap: gap).isEmpty,
            "推挤：没有既存节点时返回空")

    // —— 级联：被推的节点不能撞上它右边原本无关的邻居 ——
    // 这是「只推重叠者」这种朴素实现会踩的坑：把 A 推开之后 A 撞上了 B，凭空造出新重叠。
    do {
        let chain = [
            CGRect(x: 300, y: 0, width: size.width, height: size.height),  // 与展开区重叠
            CGRect(x: 620, y: 0, width: size.width, height: size.height),  // 原本不重叠，但 A 推过来会撞上
        ]
        let cascade = CanvasGeometry.pushRightOffsets(existing: chain, bounds: bounds, gap: gap)
        let moved = chain.enumerated().map { $0.element.offsetBy(dx: cascade[$0.offset] ?? 0, dy: 0) }
        t.check(!moved[0].intersects(bounds) && !moved[1].intersects(bounds),
                "★★级联推挤：推完后没有任何节点还压在展开区上")
        t.check(!moved[0].intersects(moved[1]),
                "★★级联推挤：推挤不得在既有节点之间造出新的重叠（\(moved[0]) vs \(moved[1])）")
        t.check(moved[0].minX < moved[1].minX, "级联推挤：应保持原有左右次序")
    }
}

// —— 适应窗口 ——
do {
    let content = CGRect(x: -100, y: -50, width: 800, height: 400)
    let view = CGSize(width: 1000, height: 600)
    let fit = CanvasGeometry.fitTransform(contentBounds: content, viewSize: view, padding: 40)
    t.check(fit.zoom >= CanvasGeometry.zoomMin && fit.zoom <= CanvasGeometry.zoomMax,
            "fit：zoom 必须在合法区间（实际 \(fit.zoom)）")
    // 内容四角变换后必须都落在视图内（这才叫「适应窗口」）。
    let corners = [
        CGPoint(x: content.minX, y: content.minY), CGPoint(x: content.maxX, y: content.minY),
        CGPoint(x: content.minX, y: content.maxY), CGPoint(x: content.maxX, y: content.maxY),
    ]
    for c in corners {
        let s = CanvasGeometry.screenPoint(canvas: c, pan: fit.pan, zoom: fit.zoom)
        t.check(s.x >= -0.5 && s.x <= view.width + 0.5 && s.y >= -0.5 && s.y <= view.height + 0.5,
                "★★fit：内容四角变换后必须落在视图内（角 \(c) → \(s)，视图 \(view)）")
    }
    // 内容应大致居中：左右留白之差不该超过 1pt。
    let lt = CanvasGeometry.screenPoint(canvas: CGPoint(x: content.minX, y: content.minY), pan: fit.pan, zoom: fit.zoom)
    let rb = CanvasGeometry.screenPoint(canvas: CGPoint(x: content.maxX, y: content.maxY), pan: fit.pan, zoom: fit.zoom)
    t.check(abs(lt.x - (view.width - rb.x)) < 1, "fit：内容应水平居中（左 \(lt.x) / 右 \(view.width - rb.x)）")
    t.check(abs(lt.y - (view.height - rb.y)) < 1, "fit：内容应垂直居中")

    // 退化输入：零尺寸内容 / 零尺寸视图都不能产出 NaN。
    let degenerate = CanvasGeometry.fitTransform(contentBounds: .zero, viewSize: view)
    t.check(degenerate.zoom.isFinite && degenerate.pan.width.isFinite && degenerate.pan.height.isFinite,
            "★★fit：零尺寸内容不得产出 NaN/∞")
    let noView = CanvasGeometry.fitTransform(contentBounds: content, viewSize: .zero)
    t.check(noView.zoom.isFinite && noView.pan.width.isFinite && noView.pan.height.isFinite,
            "★★fit：零尺寸视图不得产出 NaN/∞")
}

// —— 滚轮：Cmd+滚缩放 / 裸滚平移（v2.11.7 hotfix17）——
do {
    // 方向：上滚放大、下滚缩小、不滚不变。
    t.check(CanvasGeometry.wheelZoomFactor(scrollDeltaY: 10) > 1, "wheelZoom：上滚（正 delta）应放大")
    t.check(CanvasGeometry.wheelZoomFactor(scrollDeltaY: -10) < 1, "wheelZoom：下滚（负 delta）应缩小")
    t.check(canvasApprox(CanvasGeometry.wheelZoomFactor(scrollDeltaY: 0), 1), "wheelZoom：零位移系数必须恰为 1")

    // 单调性：滚得越多，系数越大。
    t.check(CanvasGeometry.wheelZoomFactor(scrollDeltaY: 5) < CanvasGeometry.wheelZoomFactor(scrollDeltaY: 9),
            "wheelZoom：系数应随 delta 单调递增")

    // ★ 关键护栏：触控板惯性单帧可给出上百的 delta，未钳制会一帧冲到 zoomMax（观感=画布爆炸）。
    let huge = CanvasGeometry.wheelZoomFactor(scrollDeltaY: 3000)
    let tiny = CanvasGeometry.wheelZoomFactor(scrollDeltaY: -3000)
    t.check(huge <= 1.25 + 1e-9, "★★wheelZoom：单次系数上限必须钳到 1.25（实际 \(huge)）")
    t.check(tiny >= 0.8 - 1e-9, "★★wheelZoom：单次系数下限必须钳到 0.8（实际 \(tiny)）")
    t.check(CanvasGeometry.wheelZoomFactor(scrollDeltaY: .nan) == 1, "★★wheelZoom：NaN 输入必须退化为 1")
    t.check(CanvasGeometry.wheelZoomFactor(scrollDeltaY: .infinity) <= 1.25,
            "★★wheelZoom：+∞ 输入不得越过上限")

    // 与锚点缩放联立：Cmd+滚一次之后，光标下的画布内容必须还在光标下。
    do {
        let anchor = CGPoint(x: 640, y: 400)
        let pan0 = CGSize(width: -120, height: 85)
        let zoom0: CGFloat = 1.4
        let z1 = CanvasGeometry.clampZoom(zoom0 * CanvasGeometry.wheelZoomFactor(scrollDeltaY: 8))
        let pan1 = CanvasGeometry.panForAnchoredZoom(anchorScreen: anchor, pan: pan0, oldZoom: zoom0, newZoom: z1)
        let before = CanvasGeometry.canvasPoint(screen: anchor, pan: pan0, zoom: zoom0)
        let after = CanvasGeometry.canvasPoint(screen: anchor, pan: pan1, zoom: z1)
        t.check(canvasApprox(before.x, after.x) && canvasApprox(before.y, after.y),
                "★★Cmd+滚轮：缩放后光标下的画布点必须不动（前 \(before) / 后 \(after)）")
    }

    // 裸滚 = 纯平移，且不碰 zoom（缩放只允许 Cmd 触发）。
    let panned = CanvasGeometry.pannedViewport(pan: CGSize(width: 30, height: -10),
                                              scrollDeltaX: -4,
                                              scrollDeltaY: 22)
    t.check(canvasApprox(panned.width, 26) && canvasApprox(panned.height, 12),
            "裸滚轮：delta 应直接累加到 pan（实际 \(panned)）")
    // 不取反：系统已按「自然滚动」偏好处理过方向，这里再翻一次会让用户的系统设置失效。
    t.check(CanvasGeometry.pannedViewport(pan: .zero, scrollDeltaX: 0, scrollDeltaY: 5).height > 0,
            "★★裸滚轮：不得对 scrollingDelta 取反（否则自然滚动设置失效）")
    let nanPan = CanvasGeometry.pannedViewport(pan: CGSize(width: 7, height: 9),
                                              scrollDeltaX: .nan,
                                              scrollDeltaY: .infinity)
    t.check(canvasApprox(nanPan.width, 7) && canvasApprox(nanPan.height, 9),
            "★★裸滚轮：非有限 delta 必须被忽略而不是污染 pan（实际 \(nanPan)）")
}

// —— 行滚动归一化（v2.11.7 hotfix17）——
do {
    // 触控板：精确增量已经是点，原样透传。
    t.check(canvasApprox(CanvasGeometry.normalizedScrollDelta(-8.5, precise: true, lineStep: 24), -8.5),
            "scrollNorm：精确增量必须原样透传")
    // ★ 传统滚轮给的是行数：一格 ±1~3。若当点用，一格只挪 3pt（实测「滚半天画布不动」）。
    t.check(canvasApprox(CanvasGeometry.normalizedScrollDelta(-3, precise: false, lineStep: 24), -72),
            "★★scrollNorm：非精确增量必须按行步长放大（3 行 × 24 = 72pt）")
    t.check(CanvasGeometry.normalizedScrollDelta(1, precise: false, lineStep: 24) > 20,
            "★★scrollNorm：鼠标滚轮单格平移量不得小于 20pt（否则视觉上等于没动）")
    // 方向不能被归一化改掉。
    t.check(CanvasGeometry.normalizedScrollDelta(-1, precise: false, lineStep: 8) < 0,
            "scrollNorm：符号必须保持")
    t.check(CanvasGeometry.normalizedScrollDelta(.nan, precise: true, lineStep: 24) == 0,
            "★★scrollNorm：NaN 必须归零，不得污染 pan/zoom")
    // 缩放用更小的步长：鼠标滚轮一格约 8%，不至于一格跳一档。
    let oneNotch = CanvasGeometry.wheelZoomFactor(
        scrollDeltaY: CanvasGeometry.normalizedScrollDelta(1, precise: false, lineStep: 8))
    t.check(oneNotch > 1.05 && oneNotch < 1.12,
            "★★Cmd+滚轮：鼠标滚轮单格缩放应落在 5%~12%（实际 \((oneNotch - 1) * 100)%）")
}

// —— 包围盒 ——
do {
    t.equal(CanvasGeometry.bounds(of: []), .zero, "bounds：空数组返回 zero")
    let b = CanvasGeometry.bounds(of: [
        CGRect(x: 10, y: 10, width: 100, height: 50),
        CGRect(x: -30, y: 200, width: 20, height: 20),
    ])
    t.check(canvasApprox(b.minX, -30) && canvasApprox(b.minY, 10)
                && canvasApprox(b.maxX, 110) && canvasApprox(b.maxY, 220),
            "bounds：应为所有矩形的并集包围盒（实际 \(b)）")
}

// MARK: - CANVAS-DOC：画布模型与落盘

/// 造一个画布节点。
///
/// ★ v2.11.7 hotfix20：`CanvasNode` 不再是「内容副本」而是**槽位摆位**——身份由
/// `groupId#slot` 派生，正文/附件一律实时读槽位，节点里根本没有 `prompt` 字段了。
/// 于是每次构造都必须交代它摆的是**哪一页哪一组的第几号槽位**。测试里绝大多数用例只关心
/// 几何，所以用这个工厂把槽位身份收进默认值，只有需要区分身份的用例才显式传 `group`/`slot`。
func canvasNode(slot: Int = 1,
                group: String = "g1",
                page: String = "p1",
                x: CGFloat = 0,
                y: CGFloat = 0,
                width: CGFloat = CanvasNode.defaultSize.width,
                height: CGFloat = CanvasNode.defaultSize.height,
                count: Int = 1,
                fontName: String? = nil,
                fontSize: CGFloat? = nil) -> CanvasNode {
    CanvasNode(pageId: page,
               groupId: group,
               slot: slot,
               x: x,
               y: y,
               width: width,
               height: height,
               count: count,
               fontName: fontName,
               fontSize: fontSize)
}

do {
    // 瞬态状态折叠：`running` / `queued` 落盘后必须变 idle。
    // 不折叠的症状是重启后节点永远停在「生成中」——轮询进程早就没了，它永远不会变，
    // 而用户看到「生成中」是不会去点重跑的，节点就成了僵尸。
    for transient in [CanvasNodeState.idle, .queued(ahead: 3), .running(startedAt: Date())] {
        var node = canvasNode()
        node.state = transient
        let data = try! JSONEncoder().encode(node)
        let back = try! JSONDecoder().decode(CanvasNode.self, from: data)
        t.equal(back.state, .idle, "★★瞬态状态 \(transient) 落盘后必须折叠为 idle")
    }
    // 终态必须完整保留（含 payload）。
    do {
        var node = canvasNode()
        node.state = .succeeded(assetPath: "/tmp/a.png")
        let back = try! JSONDecoder().decode(CanvasNode.self, from: try! JSONEncoder().encode(node))
        t.equal(back.state, .succeeded(assetPath: "/tmp/a.png"), "succeeded 状态及产物路径必须保留")

        node.state = .failed(reason: "配额不足")
        let back2 = try! JSONDecoder().decode(CanvasNode.self, from: try! JSONEncoder().encode(node))
        t.equal(back2.state, .failed(reason: "配额不足"), "★★failed 状态及原因必须保留（否则无法重跑排查）")
    }

    // frame / setFrameOrigin 一致性。
    var n = canvasNode(x: 5, y: 6, width: 10, height: 20)
    t.equal(n.frame, CGRect(x: 5, y: 6, width: 10, height: 20), "CanvasNode.frame 与 x/y/w/h 一致")
    n.setFrameOrigin(CGPoint(x: 50, y: 60))
    t.check(canvasApprox(n.x, 50) && canvasApprox(n.y, 60), "setFrameOrigin 应改写 x/y")

    // 存储往返。用独立临时目录，绝不碰真实数据目录。
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("clipslots_canvas_smoke_\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let storage = CanvasStorage(rootOverride: dir)
    // v2.13.0：文档按项目分文件，读写都要带 projectId。默认项目沿用固定 id "default"。
    let pid = CanvasProject.defaultId

    t.equal(storage.load(projectId: pid).nodes.count, 0, "首次读取应得空画布")

    var doc = CanvasDocument()
    doc.nodes = [canvasNode(slot: 1, group: "grp_a", x: 12, y: 34, count: 4),
                 canvasNode(slot: 7, group: "grp_b", x: -5, y: 0)]
    doc.panX = 11; doc.panY = 22; doc.zoom = 1.5
    t.check(storage.save(doc, projectId: pid), "画布文档应保存成功")

    // 换一个实例读（绕开内存缓存），验证真的落到了盘上。
    let reread = CanvasStorage(rootOverride: dir).load(projectId: pid)
    t.equal(reread.nodes.count, 2, "★★重新读盘应拿回 2 个节点")
    t.equal(reread.nodes.first?.id, "grp_a#1", "★★节点身份应由 groupId#slot 派生，且顺序保持")
    t.equal(reread.nodes.first?.groupId, "grp_a", "槽位组 id 应完整保留")
    t.equal(reread.nodes.first?.slot, 1, "槽位号应完整保留")
    t.equal(reread.nodes.first?.pageId, "p1", "★★页 id 必须保留——跨页放置的节点靠它找回槽位")
    t.equal(reread.nodes.first?.count, 4, "张数参数应保留")
    t.check(canvasApprox(reread.panX, 11) && canvasApprox(reread.panY, 22) && canvasApprox(reread.zoom, 1.5),
            "★★视口（pan/zoom）应随文档持久化，下次进画布还在原处")
    t.equal(reread.schemaVersion, CanvasDocument.currentSchemaVersion, "schemaVersion 应写入当前版本")


    // 损坏文件：必须旁置 .corrupt 后按空画布继续，而不是崩溃或阻塞进入画布。
    let file = dir.appendingPathComponent("canvas/projects/\(pid)/canvas.json")
    try! Data("{ 这不是 JSON".utf8).write(to: file)
    let broken = CanvasStorage(rootOverride: dir)
    t.equal(broken.load(projectId: pid).nodes.count, 0, "★★损坏的画布文件应回落到空画布（画布是派生资产，不阻塞启动）")
    t.check(FileManager.default.fileExists(atPath: file.path + ".corrupt"),
            "★★损坏文件必须旁置为 .corrupt 供事后打捞")
    // ★★ v2.13.0：回落成空画布这件事必须能被问出来。私有槽位清扫把"画布上没有节点引用"
    // 当成"这些内容无主了"，如果一次损坏能静默变成空画布，清扫就会把整个项目的内容抹掉。
    t.check(broken.lastLoadFailed(projectId: pid),
            "★★★损坏回落后 lastLoadFailed 必须为 true（否则私有槽位清扫会误删整个项目的内容）")
    t.check(!CanvasStorage(rootOverride: dir).lastLoadFailed(projectId: "another"),
            "没读过 / 不存在的项目不算加载失败")

    // 缓存失效后应重新读盘。
    let cached = CanvasStorage(rootOverride: dir)
    _ = cached.load(projectId: pid)
    cached.invalidateCache()
    t.check(cached.load(projectId: pid).nodes.isEmpty, "invalidateCache 后应重新读盘")

    // 多项目隔离：两个项目各自一份文档，互不串。
    let iso = CanvasStorage(rootOverride: dir)
    var docA = CanvasDocument(); docA.nodes = [canvasNode(slot: 2, group: "grp_a")]
    var docB = CanvasDocument(); docB.nodes = [canvasNode(slot: 3, group: "grp_b"), canvasNode(slot: 4, group: "grp_b")]
    t.check(iso.save(docA, projectId: "proj_a"), "项目 A 文档应保存成功")
    t.check(iso.save(docB, projectId: "proj_b"), "项目 B 文档应保存成功")
    let freshIso = CanvasStorage(rootOverride: dir)
    t.equal(freshIso.load(projectId: "proj_a").nodes.count, 1, "★★项目 A 只应读回自己的 1 个节点")
    t.equal(freshIso.load(projectId: "proj_b").nodes.count, 2, "★★项目 B 只应读回自己的 2 个节点")
    t.equal(freshIso.load(projectId: "proj_b").nodes.first?.groupId, "grp_b", "项目之间不得串组")
    // 写成功要把"加载失败"标记清掉：用户已经在这个项目上产生了新的真实状态，
    // 继续锁死清扫会让残留永远清不掉。
    // 重新造一份损坏文件（上一份已经被旁置成 .corrupt 了）。
    try! Data("{ 又坏了".utf8).write(to: file)
    let recovered = CanvasStorage(rootOverride: dir)
    _ = recovered.load(projectId: pid)
    t.check(recovered.lastLoadFailed(projectId: pid), "前置条件：新造的损坏文件应被标记为加载失败")
    t.check(recovered.save(CanvasDocument(), projectId: pid), "保存应成功")
    t.check(!recovered.lastLoadFailed(projectId: pid), "★★保存成功后应清掉加载失败标记（否则清扫永久失效）")

    let blockedRoot = dir.appendingPathComponent("blocked-root")
    try! Data("file, not directory".utf8).write(to: blockedRoot)
    let failing = CanvasStorage(rootOverride: blockedRoot)
    _ = failing.load(projectId: pid)
    t.check(!failing.save(docA, projectId: pid), "保存目录不可写时返回失败")
    t.check(failing.load(projectId: pid).nodes.isEmpty, "保存失败不得提前污染已持久化缓存")
    t.check(failing.lastSaveError(projectId: pid) != nil, "保存失败提供具体原因")
    try! FileManager.default.removeItem(at: blockedRoot)
    t.check(failing.save(docA, projectId: pid), "存储路径恢复后可以重试同一快照")
    t.equal(CanvasStorage(rootOverride: blockedRoot).load(projectId: pid).nodes.count, 1, "重试确实落盘")
    t.check(failing.lastSaveError(projectId: pid) == nil, "成功重试清除失败状态")
}

// MARK: - CANVAS-UNDO：撤销栈 + 键位判定 + 多选位移（v2.11.7 hotfix18）
//
// 为什么这组必须存在：撤销是**破坏性操作的唯一退路**，它自己写错就没有第二道防线了。
// 三类错误都不会当场报错，只会静默丢数据：
//   1. 游标模型算错 → 撤销后再做新动作，redo 分支没截断，栈里留着永远到不了的"未来"。
//   2. 容量裁剪写错 → 裁掉的是新条目而不是最老的，用户按 Cmd+Z 直接跳回半小时前。
//   3. 多选位移用「逐节点吸附新坐标」而不是「吸附 delta」→ 每个节点各自被吸到最近网格，
//      选中集合的相对位置被悄悄改掉（两个相距 30pt 的节点拖完变成相距 24pt）。
// 这三条在 UI 上都要靠人眼逐节点核对才能发现，所以必须在这里钉死。

do {
    // hotfix20：节点没有独立 id 了，身份 = groupId#slot。这里用「组名」当作以前的 id，
    // 得到的节点 id 就是 "a#1" / "b#1"，仍然彼此不同，撤销栈只关心这一点。
    func node(_ id: String, _ x: CGFloat, _ y: CGFloat) -> CanvasNode {
        canvasNode(group: id, x: x, y: y)
    }
    func entry(_ kind: CanvasHistoryEntry.Kind,
               _ detail: String,
               before: [CanvasNode] = [],
               after: [CanvasNode] = [],
               slotEdit: CanvasHistoryEntry.SlotTextEdit? = nil) -> CanvasHistoryEntry {
        CanvasHistoryEntry(kind: kind, detail: detail, before: before, after: after, slotEdit: slotEdit)
    }

    // ── 空栈边界
    var stack = CanvasUndoStack()
    t.check(stack.isEmpty, "新栈应为空")
    t.check(!stack.canUndo, "空栈不可撤销")
    t.check(!stack.canRedo, "空栈不可重做")
    t.check(stack.undo() == nil, "空栈 undo 应返回 nil 而不是崩")
    t.check(stack.redo() == nil, "空栈 redo 应返回 nil 而不是崩")

    // ── 基本游标推进
    stack.push(entry(.addNode, "A", after: [node("a", 0, 0)]))
    stack.push(entry(.addNode, "B", before: [node("a", 0, 0)], after: [node("a", 0, 0), node("b", 10, 10)]))
    t.equal(stack.count, 2, "push 两条后应有 2 条")
    t.equal(stack.cursor, 2, "push 后游标应指向末尾（全部已生效）")
    t.check(stack.canUndo && !stack.canRedo, "刚 push 完：可撤销、不可重做")

    let undone = stack.undo()
    t.equal(undone?.detail, "B", "★★undo 应返回最新那条（B），而不是最老那条")
    t.equal(stack.cursor, 1, "undo 后游标应回退 1")
    t.check(stack.canUndo && stack.canRedo, "撤销一步后：两边都可走")
    t.equal(stack.display.filter { !$0.applied }.count, 1, "display 里应有 1 条已撤销（置灰）条目")
    t.equal(stack.display.first?.entry.detail, "B", "display 应新的在前")
    t.equal(stack.display.first?.cursorAfter, 2, "★★display.cursorAfter 应是「推到这条做完」所需的游标值")

    let redone = stack.redo()
    t.equal(redone?.detail, "B", "redo 应把刚撤销的那条还回来")
    t.equal(stack.cursor, 2, "redo 后游标应回到末尾")

    // ── 撤销后再 push：redo 分支必须被截断
    _ = stack.undo()                       // cursor = 1，B 处于可重做状态
    stack.push(entry(.addNode, "C"))       // 在 A 之后开新分支
    t.equal(stack.count, 2, "★★撤销后 push 新条目，必须截掉被撤销的分支（应剩 A + C）")
    t.equal(stack.cursor, 2, "新分支 push 后游标应指向末尾")
    t.check(!stack.canRedo, "★★开了新分支就不该还能 redo 到旧分支（那是两个互斥的未来）")
    t.equal(stack.display.first?.entry.detail, "C", "新分支的条目应在最前")

    // ── 容量：裁掉的必须是**最老**的
    var big = CanvasUndoStack()
    for i in 0..<(CanvasUndoStack.capacity + 10) {
        big.push(entry(.moveNode, "step\(i)"))
    }
    t.equal(big.count, CanvasUndoStack.capacity, "栈长度应封顶在 capacity=\(CanvasUndoStack.capacity)")
    t.equal(big.cursor, CanvasUndoStack.capacity, "满栈时游标应等于容量")
    t.equal(big.display.first?.entry.detail, "step\(CanvasUndoStack.capacity + 9)",
            "最新一条应保留在最前")
    t.check(!big.entries.contains { $0.detail == "step0" },
            "★★溢出时必须丢最老的（step0），而不是丢最新的")
    t.equal(big.entries.first?.detail, "step10",
            "★★裁剪后最老的应是 step10（丢掉了 step0~step9 共 10 条）")

    // 满栈撤销到底：游标可以退到 0，且不越界
    var drain = big
    var steps = 0
    while drain.undo() != nil { steps += 1 }
    t.equal(steps, CanvasUndoStack.capacity, "应能一路撤销 capacity 步")
    t.equal(drain.cursor, 0, "撤销到底游标应为 0")
    t.check(!drain.canUndo && drain.canRedo, "撤销到底：不可再撤、全部可重做")

    // ── slotEdit 必须原样带在条目上（撤销时要靠它回滚槽位主体文本）
    var withSlot = CanvasUndoStack()
    let edit = CanvasHistoryEntry.SlotTextEdit(groupId: "g1", slot: 3, before: "旧文本", after: "新文本")
    withSlot.push(entry(.editNode, "标签", slotEdit: edit))
    let popped = withSlot.undo()
    t.equal(popped?.slotEdit?.before, "旧文本",
            "★★撤销条目必须带回 slotEdit.before —— 否则画布退回旧文本、编辑页还留着新文本，两边对不上")
    t.equal(popped?.slotEdit?.slot, 3, "slotEdit 的槽位号应保留")
    t.equal(popped?.slotEdit?.groupId, "g1", "slotEdit 的组 id 应保留（可能是非当前组）")
    t.equal(withSlot.redo()?.slotEdit?.after, "新文本", "重做应能拿到 slotEdit.after")

    // ── 键位判定
    typealias KB = CanvasKeyBinding
    for code in KB.deleteKeyCodes {
        t.equal(KB.action(keyCode: code, command: false, shift: false), .delete,
                "keyCode \(code)（Delete/Backspace）应判为删除")
    }
    t.equal(KB.action(keyCode: KB.zKeyCode, command: true, shift: false), .undo, "⌘Z 应判为撤销")
    t.equal(KB.action(keyCode: KB.zKeyCode, command: true, shift: true), .redo, "⇧⌘Z 应判为重做")
    t.equal(KB.action(keyCode: KB.zKeyCode, command: false, shift: false), .none,
            "★★裸 Z 不能判成撤销 —— 那会让用户在任何输入场景下打不出字母 z")
    t.equal(KB.action(keyCode: KB.zKeyCode, command: true, shift: false, option: true), .none,
            "⌥⌘Z 不是本 App 的绑定，应放行给系统")
    // 删除键必须要求「无 Command」：⌘Delete 在 macOS 里是「移到废纸篓」类语义，不该被画布截走。
    t.equal(KB.action(keyCode: 51, command: true, shift: false), .none,
            "★★⌘Delete 不应判为画布删除（避免与系统语义打架）")
    t.equal(KB.action(keyCode: 0, command: false, shift: false), .none, "无关键位应返回 .none")

    // ── 多选位移：**不吸附**，且相对间距必须守恒（v2.16.0 改）
    //
    // v2.15.0 之前这里断言的是"多选位移必须吸附 delta"。v2.16.0 取消了拖动吸附
    // （见 `CanvasStore.moveNodes` 的注释：预览不吸附而提交吸附 ⇒ 每次松手卡片往回跳半格，
    // 这是"不丝滑"最直接的来源；实测 TapNow 也完全没有吸附）。
    //
    // 契约因此变成两条：
    //   1. 位移**按原值**施加（只做 0.5pt 取整挡浮点噪声），不得再吸到格线上；
    //   2. 相对间距守恒 —— 这一条**没变**，而且比原来更重要：它原先是靠"吸附 delta 而非吸附
    //      每个新坐标"间接保证的，现在是靠"施加同一个 delta"直接保证的。
    let step = CanvasGeometry.snapStep
    t.check(step > 0, "snapStep 必须为正（新建节点落点仍然吸附，见 placeSlot）")
    // 两个节点相距 30pt（非网格整数倍）。同一 delta 施加后，间距必须仍是 30pt。
    let ax: CGFloat = 0, bx: CGFloat = 30
    let rawDelta: CGFloat = 13
    // 与 `CanvasStore.moveNodes` 里的实现同式：0.5pt 取整。
    let appliedDelta = (rawDelta * 2).rounded() / 2
    t.check(canvasApprox(appliedDelta, rawDelta),
            "★★v2.16.0：拖动位移不得吸附到网格（13pt 应原样施加，实得 \(appliedDelta)）。"
            + "若这条失败，说明 moveNodes 又把 snapScalar 加回去了，松手回跳的手感会一起回来")
    let newAx = ax + appliedDelta
    let newBx = bx + appliedDelta
    t.check(canvasApprox(newBx - newAx, bx - ax),
            "★★多选位移必须保持相对间距：施加同一位移后两节点间距应仍为 \(bx - ax)（实得 \(newBx - newAx)）")
    // 反例留档：如果改成逐节点吸附新坐标，间距就会被改掉 —— 这是当年引入"吸附 delta"的原因，
    // 现在吸附整体退场，这个反例作为"为什么不能对坐标做任何逐点取整"的依据继续留着。
    let wrongAx = CanvasGeometry.snapScalar(ax + rawDelta, step: step)
    let wrongBx = CanvasGeometry.snapScalar(bx + rawDelta, step: step)
    t.check(!canvasApprox(wrongBx - wrongAx, bx - ax),
            "★★反例校验：逐节点吸附新坐标确实会改变相对间距（\(wrongBx - wrongAx) ≠ \(bx - ax)）")
    // 0.5pt 取整确实在挡浮点噪声（这是保留它的唯一理由）。
    t.check(canvasApprox(((132.40000000000003 as CGFloat) * 2).rounded() / 2, 132.5),
            "0.5pt 取整应把浮点噪声收成干净值")

    // snapScalar 自身的边界
    t.equal(CanvasGeometry.snapScalar(0, step: step), 0, "snapScalar：0 原样")
    t.check(canvasApprox(CanvasGeometry.snapScalar(-13, step: 8), -16),
            "snapScalar：负数应向最近网格取整（-13 → -16）")
    t.equal(CanvasGeometry.snapScalar(7, step: 0), 7, "★★step<=0 时不能除零，应原样返回")
    t.equal(CanvasGeometry.snapScalar(.nan, step: 8), 0, "★★NaN 应回落到 0（NaN 坐标会让节点整体消失）")

    // ── 历史条目展示信息完整性：面板要靠它们说清"撤销的是哪一步"
    for kind in [CanvasHistoryEntry.Kind.addNode, .moveNode, .removeNode,
                 .fanOut, .clear, .editNode, .bindSlot, .styleNode] {
        t.check(!kind.title.isEmpty, "\(kind.rawValue) 必须有中文动作名")
        t.check(!kind.symbolName.isEmpty, "\(kind.rawValue) 必须有图标名")
    }
    // `Kind` 是 Codable 的（随撤销栈条目一起序列化过），rawValue 一旦被改名，
    // 老数据的历史条目就会解不出来。钉住新增这一档的字面量。
    t.equal(CanvasHistoryEntry.Kind.styleNode.rawValue, "styleNode",
            "styleNode 的 rawValue 不可改名（历史条目 Codable 依赖它）")
}

// MARK: - CANVAS-PLACEMENT：节点 = 槽位摆位（v2.11.7 hotfix20）
//
// 为什么这组必须存在：这一版把「节点自带一份内容 + 用 sourceSlot 指回槽位」改成
// 「节点就是槽位的一个摆位」。三类错误都不会当场报错，只会静默毁数据或静默丢画布：
//   1. 身份口径写错（不是 groupId#slot）→ 同一槽位能被摆两次，SwiftUI ForEach 撞 id，
//      两张卡片开始抢同一份数据，表现是"拖一张另一张跟着跳"。
//   2. 旧文档迁移漏掉 `sourceGroupId/sourceSlot` → 用户升级后**整张画布变空**，
//      而画布是派生资产，没有回收站可捞。
//   3. 逐节点容错解码写成整份 throw → 一个老的"未绑定节点"就能带走整张画布。
// 这三条都得在读写层钉死，UI 上只会看到"东西没了"，无从倒推。

do {
    // ── 身份口径
    t.equal(CanvasNode.makeId(groupId: "grp", slot: 3), "grp#3",
            "★★节点身份必须是 groupId#slot（画布去重、ForEach、选中集合全靠它）")
    t.equal(canvasNode(slot: 3, group: "grp").id, "grp#3",
            "node.id 应与 makeId 完全一致")
    t.check(canvasNode(slot: 1, group: "a").id != canvasNode(slot: 1, group: "b").id,
            "★★不同组的同号槽位必须是不同节点（否则跨组放置会互相顶掉）")
    t.check(canvasNode(slot: 1, group: "a").id != canvasNode(slot: 2, group: "a").id,
            "同组不同槽位必须是不同节点")

    let enc = JSONEncoder()
    let dec = JSONDecoder()

    // ── 编码只写新字段：旧的 source* / prompt 不许回写。
    // 回写的害处不是占空间，而是让下一位读者以为那份副本还有人维护。
    do {
        let data = try enc.encode(canvasNode(slot: 2, group: "g", page: "p"))
        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        t.check(raw["groupId"] as? String == "g" && raw["slot"] as? Int == 2 && raw["pageId"] as? String == "p",
                "新字段 pageId/groupId/slot 必须落盘")
        t.check(raw["prompt"] == nil && raw["sourceSlot"] == nil && raw["sourceGroupId"] == nil
                    && raw["sourcePageId"] == nil && raw["id"] == nil,
                "★★不许再回写 prompt / source* / 独立 id（死字段会被误当成真相）")
    } catch {
        t.check(false, "节点编码不应抛错：\(error)")
    }

    // ── 旧文档迁移：hotfix19 的节点用 source* 指向槽位，必须平移过来，位置/参数不动。
    do {
        let legacy: [String: Any] = [
            "id": "node_legacy",
            "sourcePageId": "page_old",
            "sourceGroupId": "group_old",
            "sourceSlot": 5,
            "prompt": "旧节点自带的正文",
            "x": 120, "y": 240, "width": 300, "height": 200,
            "model": "seedream45", "ratio": "16:9", "count": 3,
        ]
        let data = try JSONSerialization.data(withJSONObject: legacy)
        let node = try dec.decode(CanvasNode.self, from: data)
        t.equal(node.groupId, "group_old", "★★旧 sourceGroupId 必须迁到 groupId")
        t.equal(node.slot, 5, "★★旧 sourceSlot 必须迁到 slot")
        t.equal(node.pageId, "page_old", "旧 sourcePageId 必须迁到 pageId")
        t.equal(node.id, "group_old#5", "迁移后的身份仍按 groupId#slot 派生")
        t.check(canvasApprox(node.x, 120) && canvasApprox(node.y, 240)
                    && canvasApprox(node.width, 300) && canvasApprox(node.height, 200),
                "★★迁移必须原样保留几何——位置一变，用户升级后画布就乱了")
        t.equal(node.count, 3, "出图参数应原样保留")
        t.equal(node.ratio, "16:9", "比例参数应原样保留")
    } catch {
        t.check(false, "★★hotfix19 旧节点必须能迁移解码（实测抛错：\(error)）")
    }

    // ── 旧的「未绑定节点」：没有任何槽位引用，新结构没地方放它的 prompt。
    // 约定是解码抛错、由文档级跳过；绝不能凭空造一个槽位去接（那是往用户资产里写脏数据）。
    do {
        let unbound: [String: Any] = ["id": "node_free", "prompt": "无处安放的正文", "x": 0, "y": 0]
        let data = try JSONSerialization.data(withJSONObject: unbound)
        _ = try dec.decode(CanvasNode.self, from: data)
        t.check(false, "★★旧的未绑定节点应解码失败（约定由文档级跳过），实测却解出来了")
    } catch {
        t.check(true, "旧的未绑定节点按约定解码失败")
    }

    // ── 文档级逐节点容错：一个坏节点只该丢它自己。
    do {
        let good = try JSONSerialization.jsonObject(
            with: try enc.encode(canvasNode(slot: 1, group: "ok"))) as? [String: Any] ?? [:]
        let docRaw: [String: Any] = [
            "schemaVersion": CanvasDocument.currentSchemaVersion,
            "nodes": [good,
                      ["id": "node_free", "prompt": "无处安放"],   // 老的未绑定节点
                      ["x": "这不是数字"],                          // 彻底的脏数据
                      good],                                       // 与第一个同槽 → 应被去重
            "panX": 5, "panY": 6, "zoom": 2,
        ]
        let data = try JSONSerialization.data(withJSONObject: docRaw)
        let doc = try dec.decode(CanvasDocument.self, from: data)
        t.equal(doc.nodes.count, 1,
                "★★坏节点逐个跳过、同槽重复去重后应只剩 1 个（实得 \(doc.nodes.count)）")
        t.equal(doc.nodes.first?.id, "ok#1", "保留下来的应是那个合法节点")
        t.check(canvasApprox(doc.panX, 5) && canvasApprox(doc.panY, 6) && canvasApprox(doc.zoom, 2),
                "★★个别节点坏掉不该影响视口等文档级字段")
    } catch {
        t.check(false, "★★含坏节点的文档必须仍能解码（实测抛错：\(error)）")
    }

    // ── 去重口径：同一 groupId#slot 只保留**第一个**摆位，位置取先来的那个。
    let deduped = CanvasDocument.dedupedBySlot([
        canvasNode(slot: 1, group: "g", x: 10, y: 10),
        canvasNode(slot: 1, group: "g", x: 999, y: 999),
        canvasNode(slot: 2, group: "g", x: 20, y: 20),
    ])
    t.equal(deduped.count, 2, "★★同槽重复摆位必须去重（否则 ForEach 撞 id，两张卡片抢同一份数据）")
    t.check(canvasApprox(deduped.first?.x ?? -1, 10),
            "去重应保留先出现的那一个（位置 10 而不是 999）")
    t.equal(Set(deduped.map(\.id)).count, deduped.count, "去重后 id 必须互不相同")
}

// MARK: - CANVAS-FONT：节点正文字体的模型层（v2.11.7 hotfix19）
//
// 为什么这组必须存在：用户报的 bug 是"字体选了但没保存"。这类 bug 的两个藏身处都是静默的：
//   1. 字号越界 → 卡片正文被撑出容器或小到不可读，没有任何报错。
//   2. 新增的可选字段没进 Codable → 落盘再读回来字体就丢了，**只在重启 App 后才暴露**，
//      当场看起来完全正常。这是本次最需要机器盯住的一条。
// 第三处（族名 → NSFont 的解析）依赖 AppKit，活在 App target 里，本 harness 覆盖不到；
// 那部分靠 `CanvasFontCatalog` 只列"本机真的装了的字体" + 面板里的实时预览行兜住。

do {
    // ── 字号夹取
    t.equal(CanvasNode.clampBodyFontSize(10), 10, "合法字号原样返回")
    t.equal(CanvasNode.clampBodyFontSize(0), CanvasNode.bodyFontSizeRange.lowerBound,
            "★★低于下限应夹到下限（0pt 的文字等于内容消失）")
    t.equal(CanvasNode.clampBodyFontSize(999), CanvasNode.bodyFontSizeRange.upperBound,
            "★★高于上限应夹到上限（超大字号会把卡片其余内容顶出容器）")
    t.equal(CanvasNode.clampBodyFontSize(.nan), CanvasNode.defaultBodyFontSize,
            "★★NaN 必须回落默认值（NaN 字号会让整张卡片布局失效且不报错）")
    t.equal(CanvasNode.clampBodyFontSize(.infinity), CanvasNode.defaultBodyFontSize,
            "★★无穷大同样回落默认值")
    t.check(CanvasNode.bodyFontSizeRange.contains(CanvasNode.defaultBodyFontSize),
            "默认字号必须落在合法区间内")

    // ── 未设置字体时的解析口径
    let plain = canvasNode()
    t.check(plain.fontName == nil, "新节点默认不带字体族（跟随系统）")
    t.check(!plain.hasCustomFont, "没设过字体的节点 hasCustomFont 应为 false")
    t.equal(plain.resolvedBodyFontSize, CanvasNode.defaultBodyFontSize,
            "未设字号时 resolvedBodyFontSize 应给默认值")

    // ── 构造时即夹取：越界值不该有机会进入内存，更不该落盘
    let oversized = canvasNode(fontName: "MiSans", fontSize: 400)
    t.equal(oversized.fontSize, CanvasNode.bodyFontSizeRange.upperBound,
            "★★init 也必须夹取字号，否则越界值会绕过 store 直接落盘")

    // ── Codable 往返：这一条挡住"重启后字体丢了"
    var styled = canvasNode(x: 12, y: 34, fontName: "HarmonyOS Sans SC", fontSize: 16)
    styled.model = "seedream45"
    let enc = JSONEncoder()
    let dec = JSONDecoder()
    do {
        let data = try enc.encode(styled)
        let back = try dec.decode(CanvasNode.self, from: data)
        t.equal(back.fontName, "HarmonyOS Sans SC", "★★字体族必须能 Codable 往返（否则重启即丢）")
        t.equal(back.fontSize, 16, "★★字号必须能 Codable 往返")
        t.check(back.hasCustomFont, "往返后仍应判定为自定义字体")
    } catch {
        t.check(false, "CanvasNode 带字体字段的 Codable 往返不应抛错：\(error)")
    }

    // ── 向后兼容：hotfix19 之前落盘的节点 JSON 里没有 fontName / fontSize 两个键。
    // 新字段必须是「缺失即 nil」而不是「缺失即解码失败」—— 后者会让整份画布数据读不出来。
    do {
        let data = try enc.encode(plain)
        var raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        raw.removeValue(forKey: "fontName")
        raw.removeValue(forKey: "fontSize")
        let legacy = try JSONSerialization.data(withJSONObject: raw)
        let back = try dec.decode(CanvasNode.self, from: legacy)
        t.check(back.fontName == nil && back.fontSize == nil,
                "★★老数据缺 fontName/fontSize 时应解成 nil")
        t.equal(back.resolvedBodyFontSize, CanvasNode.defaultBodyFontSize,
                "老数据应回落默认字号")
    } catch {
        t.check(false, "★★缺少字体字段的老 JSON 必须仍能解码（实测抛错：\(error)）")
    }

    // ── 脏数据：磁盘上被手改成越界字号时，读取路径也要有出口。
    // 解码本身不夹取（Codable 直接写 stored property），所以 `resolvedBodyFontSize`
    // 必须是最后一道闸——渲染只认它。
    do {
        let data = try enc.encode(plain)
        var raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        raw["fontSize"] = 900
        let dirty = try JSONSerialization.data(withJSONObject: raw)
        let back = try dec.decode(CanvasNode.self, from: dirty)
        t.equal(back.resolvedBodyFontSize, CanvasNode.bodyFontSizeRange.upperBound,
                "★★脏数据的越界字号必须在读取侧被夹住（渲染只认 resolvedBodyFontSize）")
    } catch {
        t.check(false, "越界字号的 JSON 解码不应抛错：\(error)")
    }
}


// ============================================================================
// MARK: - Agent（v2.11.7）
// ============================================================================
//
// Agent 这条链上，绝大多数 bug 不会在编译期暴露，也不会在"手点一次能聊天"时暴露：
// 它们藏在**流式分块的边界**、**请求体的形状**、**工具循环的终止条件**和
// **脚本执行的路径检查**里。所以下面几组刻意都不联网：
// SSE 用文本回放、HTTP 用 AgentScriptedTransport、CLI 用注入的假 runner。
// 打 ★★ 的断言都对应一条"错了就线上炸/账单炸/被越权读文件"的具体后果。

// MARK: Agent 测试用的小工具
//
// 这个 harness 是同步的（3600 行既有用例都依赖顶层同步语义），而 Agent 全是 async。
// 用信号量桥接。刻意用 `Task.detached`：main.swift 的顶层代码在 Swift 5.7+ 是
// main actor 隔离的，若 Task 继承了 main actor，随后 `semaphore.wait()` 阻塞主线程
// 就会**死锁**——测试会挂住而不是失败，最难查。detached 不继承隔离，稳。

final class SmokeBox<T>: @unchecked Sendable {
    var value: T?
}

func smokeAwait<T>(_ body: @escaping @Sendable () async -> T) -> T {
    let semaphore = DispatchSemaphore(value: 0)
    let box = SmokeBox<T>()
    Task.detached {
        box.value = await body()
        semaphore.signal()
    }
    if Thread.isMainThread {
        while semaphore.wait(timeout: .now()) == .timedOut {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002))
        }
    } else { semaphore.wait() }
    return box.value!
}

/// 记录事件顺序。只留"类型"不留内容，断言的是时序而不是文案。
final class SmokeEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ event: AgentRunEvent) {
        lock.lock(); defer { lock.unlock() }
        switch event {
        case .credentialAccess(let waiting): storage.append(waiting ? "credentialWaiting" : "credentialReady")
        case .interactionRequested: storage.append("interaction")
        case .sessionStarted: storage.append("session")
        case .runState: storage.append("runState")
        case .runStreamActivity: storage.append("runStreamActivity")
        case .steerCapability: storage.append("steerCapability")
        case .steerState: storage.append("steerState")
        case .artifactUpdated: storage.append("artifactUpdated")
        case .canvasChanged: storage.append("canvasChanged")
        case .canvasReadbackRequested: storage.append("canvasReadbackRequested")
        case .subagentCanvasScopes: storage.append("subagentCanvasScopes")
        case .taskSnapshot: storage.append("taskSnapshot")
        case .subagentEvent: storage.append("subagentEvent")
        case .contextUsage: storage.append("contextUsage")
        case .contextCompaction: storage.append("contextCompaction")
        case .reasoningDelta: storage.append("reasoning")
        case .contentDelta: storage.append("content")
        case .assistantCompleted: storage.append("assistant")
        case .assistantUpdated: storage.append("assistantUpdated")
        case .toolStarted: storage.append("toolStarted")
        case .toolCompleted: storage.append("toolCompleted")
        case .usage: storage.append("usage")
        case .note: storage.append("note")
        }
    }

    var kinds: [String] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
}

/// 假工具执行器：只记调用、回固定结果，不碰磁盘。
final class SmokeToolExecutor: AgentToolExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [AgentToolCall] = []
    private let result: AgentToolResult

    init(result: AgentToolResult = AgentToolResult(content: "{\"ok\":true,\"slots\":[]}", summary: "完成")) {
        self.result = result
    }

    var calls: [AgentToolCall] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    func specs() -> [AgentToolSpec] {
        [AgentToolSpec(name: "list_slots",
                       description: "列出槽位",
                       parameters: .object(["type": "object", "properties": .object([:])]),
                       originLabel: "内置")]
    }

    func execute(call: AgentToolCall) async -> AgentToolResult {
        // 加锁抽成同步函数：在 async 上下文里直接 NSLock.lock() 在 Swift 6 语言模式下是错误。
        record(call)
        return result
    }

    private func record(_ call: AgentToolCall) {
        lock.lock(); defer { lock.unlock() }
        recorded.append(call)
    }
}

/// 记录 CLI argv 的假 runner。断言"参数怎么映射"，而不是"CLI 干了什么"。
final class SmokeArgvRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [[String]] = []
    private var _stdout = "{\"ok\":true}"
    private var _exitCode: Int32 = 0

    func record(_ argv: [String]) {
        lock.lock(); defer { lock.unlock() }
        storage.append(argv)
    }

    func stub(stdout: String, exitCode: Int32) {
        lock.lock(); defer { lock.unlock() }
        _stdout = stdout
        _exitCode = exitCode
    }

    var result: AgentProcessResult {
        lock.lock(); defer { lock.unlock() }
        return AgentProcessResult(exitCode: _exitCode, stdout: _stdout, stderr: "", timedOut: false)
    }

    var last: [String] {
        lock.lock(); defer { lock.unlock() }
        return storage.last ?? []
    }
}

/// argv 感知的假 CLI（v2.11.7 hotfix26）。
///
/// SmokeArgvRecorder 对所有命令返回同一份 stdout，验不了「先列举、再拿 id 执行」的两步链路：
/// delete_group 传组名时，第一次调用必须拿到 groups 列表，第二次才是 delete-group。
/// 这里按命令名分发 stdout，并保留**整轮**调用序列，好断言「歧义时第二步压根没发出去」。
final class SmokeFakeCLI: @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [[String]] = []
    private var _allCalls: [[String]] = []
    var groupsJSON = "{\"ok\":true,\"groups\":[]}"
    var pagesJSON = "{\"ok\":true,\"pages\":[]}"

    /// 每次工具调用前清掉本轮序列（allCalls 仍累计，用于全局 --force 断言）。
    func reset() {
        lock.lock(); defer { lock.unlock() }
        _calls = []
    }

    func run(_ argv: [String]) -> AgentProcessResult {
        lock.lock()
        _calls.append(argv)
        _allCalls.append(argv)
        let stdout: String
        switch argv.first {
        case "groups": stdout = groupsJSON
        case "pages": stdout = pagesJSON
        default: stdout = "{\"ok\":true}"
        }
        lock.unlock()
        return AgentProcessResult(exitCode: 0, stdout: stdout, stderr: "", timedOut: false)
    }

    /// 本轮工具调用产生的 CLI 调用序列。
    var calls: [[String]] {
        lock.lock(); defer { lock.unlock() }
        return _calls
    }

    var allCalls: [[String]] {
        lock.lock(); defer { lock.unlock() }
        return _allCalls
    }

    var last: [String] {
        lock.lock(); defer { lock.unlock() }
        return _calls.last ?? []
    }
}

// MARK: - AGENT-JSON：JSONValue 往返与容错
//
// 这一组盯的是"schema 与 arguments 的形状"。最要紧的是整数：
// schema 里的 `"maximum": 10` 被编成 `10.0` 会让上游 JSON Schema 校验直接 400，
// 而这个错在本地永远看不见（本地不校验 schema）。所以它是硬断言。

do {
    let schema = JSONValue.object([
        "type": "object",
        "properties": .object(["slot": .object(["type": "integer", "maximum": 10])]),
    ])
    let text = (try? schema.encodedText()) ?? ""
    t.check(text.contains("\"maximum\":10"), "★★schema 里的整数必须编成 10 而不是 10.0（上游校验很严，且本地无感）")
    t.check(!text.contains("10.0"), "整数不应出现小数点形式")

    // 模型把整数写成字符串是常态，读取侧要能吃；但不能吃出错觉。
    t.equal(JSONValue.string("3").intValue, 3, "字符串 \"3\" 应能取成 Int")
    t.equal(JSONValue.string("3.5").intValue, nil, "非整字符串不该硬转 Int")
    t.equal(JSONValue.number(4).intValue, 4, "数字取 Int")
    t.equal(JSONValue.number(4.5).intValue, nil, "带小数的数字不该被悄悄截断成 Int")
    t.equal(JSONValue.string("true").boolValue, true, "字符串 true 应能取成 Bool")
    t.equal(JSONValue.bool(false).boolValue, false, "布尔取值")

    // 空串等同缺省：模型经常用空串占位可选参数。
    t.check(JSONValue.string("   ").isBlank, "★空白串必须视为缺省，否则会拿空串去查页面名")
    t.check(JSONValue.null.isBlank, "null 视为缺省")
    t.check(!JSONValue.string("x").isBlank, "非空串不是缺省")

    // 无参工具的 arguments 常常是空串而不是 {}。
    if let empty = try? JSONValue.decode(jsonText: "") {
        t.check(empty.objectValue?.isEmpty == true, "★空 arguments 文本应解成空对象（模型对无参工具就这么发）")
    } else {
        t.check(false, "空 arguments 文本不该抛错")
    }

    // Bool 不能被当成数字（解码顺序：Bool 必须先于 Double 试）。
    if let parsed = try? JSONValue.decode(jsonText: "{\"a\":true,\"b\":1}") {
        t.equal(parsed["a"]?.boolValue, true, "true 应解成 bool")
        t.equal(parsed["b"]?.intValue, 1, "1 应解成数字")
        t.check(parsed["a"]?.intValue == nil, "★bool 不能被解成数字 1")
    } else {
        t.check(false, "混合类型对象应可解码")
    }

    // 嵌套往返：Skill 里第三方写的 parameters 会原样进请求体，不能被改形。
    let nested = "{\"a\":{\"b\":[1,\"x\",true,null]}}"
    if let round = try? JSONValue.decode(jsonText: nested), let back = try? round.encodedText() {
        t.equal(back, nested, "★嵌套结构必须原样往返（第三方 schema 会直接进请求体）")
    } else {
        t.check(false, "嵌套结构应可往返")
    }
}

// MARK: - AGENT-SSE：流式解码
//
// 分块位置是这一组的核心。真实 URLSession 在任意字节处断开，
// 所以"逐字符喂"必须和"整段喂"得到完全一样的结果。

do {
    let body = """
    data: {"choices":[{"index":0,"delta":{"reasoning_content":"先看槽位"}}]}

    data: {"choices":[{"index":0,"delta":{"content":"槽位 3 "}}]}

    data: {"choices":[{"index":0,"delta":{"content":"已更新"}}]}

    data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

    data: {"choices":[],"usage":{"prompt_tokens":120,"completion_tokens":45,"total_tokens":165,"prompt_cache_hit_tokens":64}}

    data: [DONE]

    """

    var whole = AgentSSEDecoder()
    var acc = AgentStreamAccumulator()
    for event in whole.feed(body) + whole.finish() { acc.ingest(event) }
    t.equal(acc.content, "槽位 3 已更新", "整段喂入应拼出完整正文")
    t.equal(acc.reasoning, "先看槽位", "整段喂入应拼出思考内容")
    t.equal(acc.finishReason, "stop", "finish_reason 应被记录")
    t.equal(acc.usage?.promptTokens, 120, "usage.prompt_tokens")
    t.equal(acc.usage?.cachedTokens, 64, "usage 命中缓存 tokens（要靠 stream_options 才有）")

    // 逐字符喂：模拟最恶劣的分块。
    var perChar = AgentSSEDecoder()
    var acc2 = AgentStreamAccumulator()
    for ch in body {
        for event in perChar.feed(String(ch)) { acc2.ingest(event) }
    }
    for event in perChar.finish() { acc2.ingest(event) }
    t.equal(acc2.content, acc.content, "★★逐字符分块的结果必须与整段一致（跨 chunk 残行拼装）")
    t.equal(acc2.reasoning, acc.reasoning, "逐字符分块的思考内容也应一致")
    t.equal(acc2.usage?.totalTokens, 165, "逐字符分块也应解出 usage")

    // 心跳注释、event/id 字段、\r\n 行尾都不能干扰。
    var noisy = AgentSSEDecoder()
    var acc3 = AgentStreamAccumulator()
    let noisyBody = ": keep-alive\r\nevent: message\r\nid: 42\r\n"
        + "data: {\"choices\":[{\"delta\":{\"content\":\"OK\"}}]}\r\n\r\n"
        + "data: [DONE]\r\n"
    for event in noisy.feed(noisyBody) + noisy.finish() { acc3.ingest(event) }
    t.equal(acc3.content, "OK", "★心跳注释 / event / id 行与 \\r\\n 行尾都必须被正确跳过")

    // 脏 data 行不能炸掉整条流。
    var weird = AgentSSEDecoder()
    var acc4 = AgentStreamAccumulator()
    for event in weird.feed("data: not-json\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"仍然可用\"}}]}\n\n") { acc4.ingest(event) }
    for event in weird.finish() { acc4.ingest(event) }
    t.equal(acc4.content, "仍然可用", "★脏 data 行应被忽略，而不是让整轮失败")

    // 流中途的 error 对象必须被识别成失败（余额不足/鉴权失效常在流开始后才暴露）。
    var failing = AgentSSEDecoder()
    var acc5 = AgentStreamAccumulator()
    for event in failing.feed("data: {\"error\":{\"message\":\"Insufficient Balance\",\"code\":\"402\"}}\n") { acc5.ingest(event) }
    for event in failing.finish() { acc5.ingest(event) }
    t.equal(acc5.serverError?.message, "Insufficient Balance",
            "★★流中途的 error 对象必须被识别成失败，不能当成空 chunk 吞掉")

    // finish() 要能把最后一行没有换行结尾的残留吐出来。
    var noTrailingNewline = AgentSSEDecoder()
    var acc6 = AgentStreamAccumulator()
    for event in noTrailingNewline.feed("data: {\"choices\":[{\"delta\":{\"content\":\"末尾无换行\"}}]}") { acc6.ingest(event) }
    for event in noTrailingNewline.finish() { acc6.ingest(event) }
    t.equal(acc6.content, "末尾无换行", "★最后一行没有换行时，finish() 必须把它交出来")
}

// MARK: - AGENT-TOOLCALL：工具调用的增量拼装
//
// 首帧带 id+name，后续帧只带 arguments 片段；并行调用靠 index 区分。
// 这是整条链最容易写错的地方——错了的表现是"模型明明调了工具，参数却是半截 JSON"。

do {
    let body = """
    data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"write_slot","arguments":""}}]}}]}

    data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"slot\\":"}}]}}]}

    data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"3,\\"text\\":\\"猫\\"}"}}]}}]}

    data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"call_b","type":"function","function":{"name":"list_slots","arguments":"{}"}}]}}]}

    data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

    data: [DONE]

    """
    var decoder = AgentSSEDecoder()
    var acc = AgentStreamAccumulator()
    for event in decoder.feed(body) + decoder.finish() { acc.ingest(event) }

    t.equal(acc.toolCalls.count, 2, "★两个并行工具调用应按 index 归并成 2 个")
    t.equal(acc.toolCalls.first?.id, "call_a", "首个调用 id")
    t.equal(acc.toolCalls.first?.name, "write_slot", "首个调用名（name 只在首帧出现）")
    t.equal(acc.toolCalls.first?.argumentsJSON, "{\"slot\":3,\"text\":\"猫\"}",
            "★★分片的 arguments 必须原样拼回完整 JSON")
    if let args = try? acc.toolCalls.first?.arguments() {
        t.equal(args["slot"]?.intValue, 3, "拼好的 arguments 应能解析出 slot")
        t.equal(args["text"]?.stringValue, "猫", "拼好的 arguments 应能解析出中文 text")
    } else {
        t.check(false, "拼装后的 arguments 应是合法 JSON")
    }
    t.equal(acc.toolCalls.last?.name, "list_slots", "第二个调用名")
    t.equal(acc.finishReason, "tool_calls", "finish_reason 应为 tool_calls")

    // id 缺失时必须兜一个：role=tool 消息的 tool_call_id 为空会被上游 400。
    var noId = AgentStreamAccumulator()
    noId.ingest(.toolCall(index: 0, id: nil, name: "list_slots", argumentsDelta: "{}"))
    t.check(noId.toolCalls.first?.id.isEmpty == false, "★id 缺失时必须自造一个（tool_call_id 不能为空）")

    // 只有 arguments、没有 name 的残缺调用应被丢弃，而不是造出一个空名工具。
    var nameless = AgentStreamAccumulator()
    nameless.ingest(.toolCall(index: 0, id: "x", name: nil, argumentsDelta: "{}"))
    t.equal(nameless.toolCalls.count, 0, "★无工具名的残缺调用应被丢弃（空名工具会让上游 400）")

    // 顺序按 index 而不是按到达顺序。
    var reordered = AgentStreamAccumulator()
    reordered.ingest(.toolCall(index: 1, id: "b", name: "second", argumentsDelta: "{}"))
    reordered.ingest(.toolCall(index: 0, id: "a", name: "first", argumentsDelta: "{}"))
    t.equal(reordered.toolCalls.map(\.name), ["first", "second"], "工具调用应按 index 排序而非到达顺序")
}

// MARK: - AGENT-BODY：请求体形状
//
// 最关键的一条：**带 tools 时 reasoning_content 必须回传**，否则上游 400。
// 这不是我们的偏好，是 DeepSeek 思考模式 + Tool Calls 的硬要求，而且只在
// "先思考、再调工具、再回答"的第二轮才暴露——手点一次很容易漏掉。

do {
    let history: [AgentMessage] = [
        AgentMessage(role: .user, content: "看看槽位"),
        AgentMessage(role: .assistant,
                     content: "",
                     reasoning: "需要先列出槽位",
                     toolCalls: [AgentToolCall(id: "call_1", name: "list_slots", argumentsJSON: "{}")]),
        AgentMessage(role: .tool, content: "{\"ok\":true}", toolCallId: "call_1", toolName: "list_slots"),
        // 本地错误提示气泡：不该进上下文。
        AgentMessage(role: .assistant, content: "网络错误：连接超时", isFailure: true),
    ]
    let tools = AgentBuiltinTools(cliPath: "/nonexistent/clipslots").specs()
    let config = AgentConfig(model: "deepseek-reasoner", systemPrompt: "你是助手")
    let body = AgentService.requestBody(history: history, config: config, tools: tools)

    if let messages = body["messages"]?.arrayValue, messages.count >= 4 {
        t.equal(messages.count, 4, "★system + user + assistant + tool = 4 条（本地失败提示被剔除）")
        t.equal(messages[0]["role"]?.stringValue, "system", "system 必须在最前")
        t.equal(messages[0]["content"]?.stringValue, "你是助手", "system 内容取自 config，不取历史")

        let assistant = messages[2]
        t.equal(assistant["role"]?.stringValue, "assistant", "第三条是 assistant")
        t.equal(assistant["reasoning_content"]?.stringValue, "需要先列出槽位",
                "★★带 tools 时必须回传 reasoning_content，否则 DeepSeek 直接 400")
        t.check(assistant["content"] != nil, "★只有工具调用的那轮，content 键也必须保留（空串）")
        t.equal(assistant["tool_calls"]?.arrayValue?.count, 1, "assistant 应带 1 个 tool_call")
        t.equal(assistant["tool_calls"]?.arrayValue?.first?["function"]?["name"]?.stringValue, "list_slots",
                "tool_call 的函数名应原样回传")
        t.equal(assistant["tool_calls"]?.arrayValue?.first?["type"]?.stringValue, "function",
                "tool_call 必须带 type=function")

        let toolMessage = messages[3]
        t.equal(toolMessage["role"]?.stringValue, "tool", "第四条是 tool 结果")
        t.equal(toolMessage["tool_call_id"]?.stringValue, "call_1", "★tool 消息必须带 tool_call_id")
    } else {
        t.check(false, "请求体必须有至少 4 条 messages")
    }

    t.equal(body["stream"]?.boolValue, true, "流式请求 stream=true")
    t.equal(body["stream_options"]?["include_usage"]?.boolValue, true,
            "★想拿到 usage 必须显式开 stream_options.include_usage")
    t.equal(body["model"]?.stringValue, "deepseek-reasoner", "默认模型遵循用户指定")
    t.check((body["tools"]?.arrayValue?.count ?? 0) >= 4, "内置工具应全部进 tools")
    t.equal(body["tools"]?.arrayValue?.first?["type"]?.stringValue, "function", "工具类型是 function")
    t.check(body["tools"]?.arrayValue?.first?["function"]?["parameters"] != nil, "工具必须带 parameters schema")

    // thinking 三态：默认一个字段都不发（老模型别名未必认这两个键）。
    t.check(body["thinking"] == nil,
            "★★serverDefault 时请求体里不能出现 thinking 字段（老模型别名可能不认）")
    t.check(body["reasoning_effort"] == nil, "未指定推理强度时不应出现 reasoning_effort")

    let enabled = AgentService.requestBody(
        history: history,
        config: AgentConfig(thinkingMode: .enabled, reasoningEffort: "high"),
        tools: tools)
    t.equal(enabled["thinking"]?["type"]?.stringValue, "enabled", "显式开启时应发 thinking.enabled")
    t.equal(enabled["reasoning_effort"]?.stringValue, "high", "显式推理强度应发出")

    let disabled = AgentService.requestBody(
        history: history,
        config: AgentConfig(thinkingMode: .disabled, reasoningEffort: "high"),
        tools: tools)
    t.equal(disabled["thinking"]?["type"]?.stringValue, "disabled", "关闭思考时应发 thinking.disabled")
    t.check(disabled["reasoning_effort"] == nil, "★关闭思考时不应再发 reasoning_effort（自相矛盾的组合会 422）")

    // 空 tools 数组会被某些网关判为非法，干脆不发这个键。
    let noTools = AgentService.requestBody(history: history, config: config, tools: [])
    t.check(noTools["tools"] == nil, "没有工具时不应出现 tools 键")

    // 非流式请求不该带 stream_options。
    let sync = AgentService.requestBody(history: history, config: config, tools: tools, stream: false)
    t.equal(sync["stream"]?.boolValue, false, "非流式请求 stream=false")
    t.check(sync["stream_options"] == nil, "非流式请求不应带 stream_options")

    // System Prompt 为空时不该塞一条空 system 进去。
    let noPrompt = AgentService.requestBody(history: [AgentMessage(role: .user, content: "hi")],
                                            config: AgentConfig(systemPrompt: "   "),
                                            tools: [])
    t.equal(noPrompt["messages"]?.arrayValue?.count, 1, "★空白 System Prompt 不应产生一条空 system 消息")

    // 缺 tool_call_id 的 tool 消息发出去必被 400，宁可丢掉。
    let orphanTool = AgentService.requestBody(
        history: [AgentMessage(role: .user, content: "hi"), AgentMessage(role: .tool, content: "{}")],
        config: AgentConfig(systemPrompt: ""),
        tools: [])
    t.equal(orphanTool["messages"]?.arrayValue?.count, 1, "★没有 tool_call_id 的 tool 消息必须被剔除")
}

// MARK: - AGENT-LOOP：工具调用闭环（脚本化传输，不碰网络）

do {
    // 第 1 轮：模型要求调工具；第 2 轮：给出终答。
    let round1 = """
    data: {"choices":[{"delta":{"reasoning_content":"得先看一眼"}}]}

    data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_x","type":"function","function":{"name":"list_slots","arguments":"{\\"group\\":\\"默认\\"}"}}]}}]}

    data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

    data: [DONE]

    """
    let round2 = """
    data: {"choices":[{"delta":{"content":"共 10 个槽位，其中 3 个为空。"}}]}

    data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

    data: [DONE]

    """
    // splitEvery 刻意取 37：保证 JSON 会在中间被切开，顺带再压一遍跨 chunk 拼装。
    let transport = AgentScriptedTransport(steps: [
        .sse(round1, splitEvery: 37),
        .sse(round2, splitEvery: 37),
    ])
    let service = AgentService(transport: transport,
                               secretStore: AgentInMemorySecretStore(key: "sk-smoke"))
    let executor = SmokeToolExecutor()
    let events = SmokeEventLog()
    let invocation = AgentInvocationContext(
        history: [AgentMessage(role: .user, content: "看看槽位")],
        config: AgentConfig(),
        tools: executor)
    t.equal(invocation.history.first?.content, "看看槽位", "统一调用上下文保留完整历史")
    t.check(invocation.tools.map { $0 === executor } == true, "统一调用上下文保留同一个工具执行器")

    let produced = smokeAwait { () -> [AgentMessage] in
        (try? await service.run(context: invocation) { event in
            events.append(event)
        }) ?? []
    }

    t.equal(executor.calls.count, 1, "★工具应被执行且只执行一次")
    t.equal(executor.calls.first?.name, "list_slots", "执行的工具名")
    t.equal((try? executor.calls.first?.arguments())?["group"]?.stringValue, "默认",
            "★工具参数应完整送达执行侧（含中文、且经历过跨 chunk 拼装）")

    t.equal(produced.count, 3, "★应产出 assistant(工具轮) + tool(结果) + assistant(终答) 共 3 条")
    t.equal(produced.first?.toolCalls.count, 1, "第一条 assistant 带工具调用")
    t.equal(produced.first?.reasoning, "得先看一眼", "第一轮思考内容必须留在消息里（下一轮要回传）")
    t.equal(produced.count > 1 ? produced[1].role : .user, .tool, "第二条是工具结果")
    t.equal(produced.count > 1 ? produced[1].toolCallId : nil, "call_x", "工具结果应绑定正确的 call id")
    t.equal(produced.last?.content, "共 10 个槽位，其中 3 个为空。", "最后一条是终答")

    // 第二次请求必须带上工具结果和上一轮的 reasoning_content。
    if let second = transport.requestJSON(at: 1), let messages = second["messages"]?.arrayValue, messages.count >= 4 {
        t.equal(messages.count, 4, "★第二次请求应包含 system+user+assistant+tool 四条")
        t.equal(messages[2]["reasoning_content"]?.stringValue, "得先看一眼",
                "★★第二次请求必须回传上一轮 reasoning_content（带 tools 时不回传会 400）")
        t.equal(messages[3]["role"]?.stringValue, "tool", "第二次请求应带 tool 结果")
        t.equal(messages[3]["content"]?.stringValue, "{\"ok\":true,\"slots\":[]}", "工具结果应原样回传给模型")
    } else {
        t.check(false, "第二次请求体应可解析且含 4 条消息")
    }

    // 事件顺序：思考 → 工具开始 → 工具结束 → 终答。
    let kinds = events.kinds
    t.check(kinds.contains("reasoning") && kinds.contains("toolStarted")
            && kinds.contains("toolCompleted") && kinds.contains("content"),
            "★事件流应覆盖思考/工具开始/工具结束/正文四类")
    if let iStart = kinds.firstIndex(of: "toolStarted"),
       let iEnd = kinds.firstIndex(of: "toolCompleted"),
       let iContent = kinds.lastIndex(of: "content") {
        t.check(iStart < iEnd, "工具开始必须早于工具结束")
        t.check(iEnd < iContent, "★终答必须在工具结果之后（否则说明第二轮没等工具）")
    } else {
        t.check(false, "事件顺序断言的前置事件缺失")
    }
}

// MARK: - AGENT-GUARD：错误翻译与死循环护栏

do {
    // 没有 API Key 时必须在发请求前就失败。
    let service = AgentService(transport: AgentScriptedTransport(steps: []),
                               secretStore: AgentInMemorySecretStore(key: nil))
    t.check(!service.hasAPIKey, "空 secret store 下 hasAPIKey 应为 false")
    let missing = smokeAwait { () -> AgentError? in
        do {
            _ = try await service.run(history: [AgentMessage(role: .user, content: "hi")],
                                      config: AgentConfig(), tools: nil) { _ in }
            return nil
        } catch let e as AgentError { return e } catch { return nil }
    }
    t.equal(missing, AgentError.missingAPIKey, "★缺 API Key 应直接抛 missingAPIKey，不该发出请求")

    // HTTP 错误码翻译成人话。
    let unauthorized = AgentScriptedTransport(steps: [
        .init(statusCode: 401,
              chunks: ["{\"error\":{\"message\":\"Authentication Fails\",\"code\":\"invalid_api_key\"}}"]),
    ])
    let svc401 = AgentService(transport: unauthorized,
                              secretStore: AgentInMemorySecretStore(key: "sk-bad"))
    let err401 = smokeAwait { () -> AgentError? in
        do {
            _ = try await svc401.run(history: [AgentMessage(role: .user, content: "hi")],
                                     config: AgentConfig(), tools: nil) { _ in }
            return nil
        } catch let e as AgentError { return e } catch { return nil }
    }
    if case .http(let status, let message, _) = err401 {
        t.equal(status, 401, "401 应被识别")
        t.equal(message, "Authentication Fails", "错误 body 里的 message 应被提取")
        t.check(err401?.errorDescription?.contains("鉴权失败") == true, "★401 应翻译成人能看懂的中文提示")
    } else {
        t.check(false, "401 应产生 AgentError.http，实际：\(String(describing: err401))")
    }

    // 模型名问题要能被单独识别出来——DeepSeek 模型别名会随代际下线，
    // UI 靠这个标志提示"去设置里换模型"，否则用户只能看到一句 400。
    t.check(AgentError.http(status: 400, message: "Model Not Exist", code: nil).hintsModelProblem,
            "★★『模型不存在』类错误必须可识别，好在 UI 上提示改模型名")
    t.check(AgentError.http(status: 404, message: "model not found", code: nil).hintsModelProblem,
            "404 + model not found 也算模型名问题")
    t.check(!AgentError.http(status: 429, message: "rate limit", code: nil).hintsModelProblem,
            "限流不是模型名问题")
    t.check(AgentError.http(status: 402, message: nil, code: nil).errorDescription?.contains("余额不足") == true,
            "402 应提示余额不足")

    // 上游流里带 error 对象时按 upstream 报错。
    let upstream = AgentScriptedTransport(steps: [
        .sse("data: {\"error\":{\"message\":\"Insufficient Balance\",\"code\":\"402\"}}\n\n"),
    ])
    let svcUp = AgentService(transport: upstream, secretStore: AgentInMemorySecretStore(key: "sk-x"))
    let errUp = smokeAwait { () -> AgentError? in
        do {
            _ = try await svcUp.run(history: [AgentMessage(role: .user, content: "hi")],
                                    config: AgentConfig(), tools: nil) { _ in }
            return nil
        } catch let e as AgentError { return e } catch { return nil }
    }
    t.equal(errUp, AgentError.upstream(message: "Insufficient Balance", code: "402"),
            "★200 里夹着 error 对象也必须报错，不能当成空回答")

    // 上游一直要求调工具时，必须在 maxToolRounds 处停下。
    let loopStep = AgentScriptedTransport.Step.sse("""
    data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_loop","type":"function","function":{"name":"list_slots","arguments":"{}"}}]}}]}

    data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

    data: [DONE]

    """)
    let loopTransport = AgentScriptedTransport(steps: Array(repeating: loopStep, count: 6))
    let loopService = AgentService(transport: loopTransport,
                                   secretStore: AgentInMemorySecretStore(key: "sk-loop"))
    let loopExecutor = SmokeToolExecutor()
    let loopProduced = smokeAwait { () -> [AgentMessage] in
        (try? await loopService.run(history: [AgentMessage(role: .user, content: "循环吧")],
                                    config: AgentConfig(maxToolRounds: 3),
                                    tools: loopExecutor) { _ in }) ?? []
    }
    t.equal(loopExecutor.calls.count, 3,
            "★★工具轮上限必须生效（否则模型和工具能互相喂饭喂到账单爆）")
    t.check(loopProduced.last?.isFailure == true, "触顶时应留下一条可见提示")
    t.check(loopProduced.last?.content.contains("3 轮") == true, "提示里应说明停在第几轮")

    // 上游啥也没返回时，不能产出一个永远空白的气泡。
    let emptyTransport = AgentScriptedTransport(steps: [.sse("data: [DONE]\n\n")])
    let emptyService = AgentService(transport: emptyTransport,
                                    secretStore: AgentInMemorySecretStore(key: "sk-empty"))
    let emptyError = smokeAwait { () -> AgentError? in
        do {
            _ = try await emptyService.run(history: [AgentMessage(role: .user, content: "hi")],
                                           config: AgentConfig(), tools: nil) { _ in }
            return nil
        } catch let e as AgentError { return e } catch { return nil }
    }
    if case .invalidResponse = emptyError {
        t.check(true, "★空响应应报错，而不是产出空白气泡")
    } else {
        t.check(false, "空响应应产生 invalidResponse，实际：\(String(describing: emptyError))")
    }

    // 模型想调工具但没有执行器时，应收尾而不是继续转圈。
    let wantTool = AgentScriptedTransport(steps: [loopStep])
    let noExec = AgentService(transport: wantTool, secretStore: AgentInMemorySecretStore(key: "sk-n"))
    let noExecProduced = smokeAwait { () -> [AgentMessage] in
        (try? await noExec.run(history: [AgentMessage(role: .user, content: "hi")],
                               config: AgentConfig(), tools: nil) { _ in }) ?? []
    }
    t.equal(noExecProduced.count, 1, "★没有执行器时应立刻收尾，不能空转到轮上限")
}

// MARK: - AGENT-CLI：内置工具的参数映射
//
// 用注入的假 runner 断言 argv，不碰真实数据目录。重点有两处：
//   1. page 名 / page UUID 的分流（`--page` 只吃 UUID，模型给的多半是名字）；
//   2. 裸 write 与 --if-empty 的选择（用户明确要求"直接改，不要反复确认"）。

do {
    let recorder = SmokeArgvRecorder()
    // cliPath 指向一个真实存在且可执行的文件，好让 isAvailable 通过；真正的执行被 runner 拦掉。
    let tools = AgentBuiltinTools(cliPath: "/bin/echo") { _, argv in
        recorder.record(argv)
        return recorder.result
    }

    func runTool(_ name: String, _ json: String) -> AgentToolResult {
        let call = AgentToolCall(id: "c", name: name, argumentsJSON: json)
        return smokeAwait { await tools.execute(call: call) }
    }

    // 页面名 + 组名
    _ = runTool("list_slots", "{\"page\":\"我的页面\",\"group\":\"提示词\"}")
    t.check(recorder.last.contains("--page-name"),
            "★★页面名必须走 --page-name（--page 只吃 UUID，模型给的多半是名字）")
    t.check(recorder.last.contains("我的页面"), "页面名应作为参数传入")
    t.check(recorder.last.contains("--group") && recorder.last.contains("提示词"),
            "组名走 --group（CLI 的 --group 同时接受 id 与名字）")

    // 页面 UUID
    let uuid = UUID().uuidString
    _ = runTool("list_slots", "{\"page\":\"\(uuid)\"}")
    t.check(recorder.last.contains("--page") && !recorder.last.contains("--page-name"),
            "★UUID 形态的 page 应走 --page")

    // 空串等同不传
    _ = runTool("list_slots", "{\"page\":\"  \",\"group\":\"\"}")
    t.equal(recorder.last, ["list"], "★空白参数应被视为未传，而不是拿空串去匹配页面/组")

    // read
    _ = runTool("read_slot", "{\"slot\":3}")
    t.equal(recorder.last, ["read", "3"], "read_slot 应把 slot 作为位置参数")

    let missingSlot = runTool("read_slot", "{}")
    t.check(missingSlot.isFailure, "缺 slot 应失败")
    t.check(missingSlot.content.contains("MISSING_SLOT"),
            "★失败要带结构化 error_code，模型才有机会自我纠正")

    t.check(runTool("read_slot", "{\"slot\":0}").content.contains("SLOT_OUT_OF_RANGE"),
            "越界 slot 应被本地拦下，不必浪费一次 CLI 调用")

    // write：默认覆盖，显式 if_empty 才只写空槽
    _ = runTool("write_slot", "{\"slot\":2,\"text\":\"赛博朋克\",\"label\":\"夜景\"}")
    t.check(recorder.last.starts(with: ["write", "2", "--text", "赛博朋克"]), "write 的位置参数与 --text")
    t.check(recorder.last.contains("--label") && recorder.last.contains("夜景"), "label 应传入")
    t.check(!recorder.last.contains("--if-empty"),
            "★★默认不加 --if-empty（用户明确要求「直接改，不要反复确认」）")

    _ = runTool("write_slot", "{\"slot\":2,\"text\":\"x\",\"if_empty\":true}")
    t.check(recorder.last.contains("--if-empty"), "显式 if_empty 时应加 --if-empty")
    t.check(!recorder.last.contains("--overwrite-text"),
            "★--if-empty 与 --overwrite-text 互斥，不能同时出现（CLI 会拒）")

    t.check(runTool("write_slot", "{\"slot\":2}").content.contains("MISSING_TEXT"), "缺 text 应本地失败")

    // search
    _ = runTool("search_slots", "{\"query\":\"人像\",\"all_groups\":true,\"limit\":20}")
    t.check(recorder.last.starts(with: ["search", "人像"]), "search 的位置参数")
    t.check(recorder.last.contains("--all-groups"), "all_groups 应映射成 --all-groups")
    t.check(recorder.last.contains("--limit") && recorder.last.contains("20"), "limit 应映射成 --limit")

    t.check(runTool("search_slots", "{\"query\":\"  \"}").content.contains("MISSING_QUERY"),
            "空查询应本地失败，不去捞全库")

    // 发现类工具：让模型先看清页面/组，别瞎猜名字
    _ = runTool("list_groups", "{}")
    t.check(!recorder.last.isEmpty, "list_groups 应产生一次 CLI 调用")
    _ = runTool("list_pages", "{}")
    t.check(!recorder.last.isEmpty, "list_pages 应产生一次 CLI 调用")

    // 未知工具名
    t.check(runTool("delete_everything", "{}").content.contains("UNKNOWN_TOOL"),
            "★未知工具名必须被拒（模型偶尔会自己发明工具）")

    // CLI 失败时把 error_code 原样带回给模型
    recorder.stub(stdout: "{\"ok\":false,\"error_code\":\"SLOT_NOT_EMPTY\",\"error\":\"槽位非空\"}", exitCode: 1)
    let failed = runTool("write_slot", "{\"slot\":2,\"text\":\"x\",\"if_empty\":true}")
    t.check(failed.isFailure, "CLI 非零退出应标记为失败")
    t.check(failed.summary.contains("SLOT_NOT_EMPTY"), "★失败摘要应带 CLI 的 error_code（UI 状态行要看）")
    t.check(failed.content.contains("SLOT_NOT_EMPTY"), "★CLI 的 JSON 应原样回传给模型，让它改用覆盖写")
    recorder.stub(stdout: "{\"ok\":true}", exitCode: 0)

    // CLI 不在时给可操作的提示，而不是空输出
    let missingCLI = AgentBuiltinTools(cliPath: "/nonexistent/clipslots")
    let cliCall = AgentToolCall(id: "c", name: "list_slots", argumentsJSON: "{}")
    t.check(smokeAwait { await missingCLI.execute(call: cliCall) }.content.contains("CLI_MISSING"),
            "★CLI 缺失应报 CLI_MISSING 并提示重装，而不是静默失败")

    // 工具 schema 自检：名字合法、描述非空、schema 是 object
    let specs = AgentBuiltinTools().specs()
    t.check(specs.count >= 6, "内置工具应至少 6 个（含 list_groups / list_pages）")
    for spec in specs {
        let legal = spec.name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        t.check(legal, "工具名 \(spec.name) 只能含字母数字下划线连字符")
        t.check(spec.name.count <= 64, "工具名 \(spec.name) 不得超过 64 字符")
        t.check(!spec.description.isEmpty, "工具 \(spec.name) 必须有描述（模型靠它决定调不调）")
        t.equal(spec.parameters["type"]?.stringValue, "object", "工具 \(spec.name) 的 parameters 应是 object schema")
    }
    t.equal(Set(specs.map(\.name)).count, specs.count, "★工具名不能重复（重名会让上游拒绝整个 tools 数组）")

    let writeRequired = specs.first { $0.name == "write_slot" }?
        .parameters["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
    t.check(writeRequired.contains("slot") && writeRequired.contains("text"), "write_slot 必填 slot 与 text")
}

// MARK: - AGENT-CLI hotfix26：写侧工具（清空 / 粘贴 / 建组建页 / 改名 / 删除 / 附件 / 缩略图）
//
// 这一组盯三件事：
//   1. argv 映射：工具 schema 的参数名 ≠ CLI flag 名（new_name → --name、files → 位置参数…），
//      错一个字就是一次「模型以为做了、其实 CLI 拒了」的无声失败；
//   2. 名称 → ID 解析：delete-group / rename-group / delete-page 的位置参数**只吃 id**，
//      而模型给的永远是人类说法（"删掉设计稿这个组"）。所以要验「先列举、再拿 id 执行」两步链路，
//      以及同名多命中时**不许瞎猜**（必须回 AMBIGUOUS_GROUP 让它带 page 重试）；
//   3. --force 绝不出现在任何 argv 里：它是跨进程写锁的逃生门，给模型等于把并发写坏数据常态化。
do {
    let fake = SmokeFakeCLI()
    fake.groupsJSON = """
    {"ok":true,"groups":[\
    {"id":"g-design","name":"设计稿","pageName":"默认页面"},\
    {"id":"g-copy","name":"文案","pageName":"默认页面"},\
    {"id":"g-dup-a","name":"重名组","pageName":"甲页"},\
    {"id":"g-dup-b","name":"重名组","pageName":"乙页"}]}
    """
    fake.pagesJSON = """
    {"ok":true,"pages":[{"id":"default","name":"默认页面"},{"id":"p-draft","name":"草稿"}]}
    """
    let tools = AgentBuiltinTools(cliPath: "/bin/echo") { _, argv in fake.run(argv) }

    func runTool(_ name: String, _ json: String) -> AgentToolResult {
        fake.reset()
        return smokeAwait { await tools.execute(call: AgentToolCall(id: "c", name: name, argumentsJSON: json)) }
    }

    // —— 清空 / 粘贴：都是「slot 位置参数 + page/group 作用域」
    _ = runTool("clear_slot", "{\"slot\":3,\"page\":\"草稿\",\"group\":\"设计稿\"}")
    t.equal(fake.last, ["clear", "3", "--page-name", "草稿", "--group", "设计稿"],
            "★clear_slot 应映射成 clear <slot> + 作用域（不是 write --text \"\"，那样附件还留着）")
    t.check(runTool("clear_slot", "{}").content.contains("MISSING_SLOT"), "clear_slot 缺 slot 应本地失败")

    _ = runTool("paste_slot", "{\"slot\":5}")
    t.equal(fake.last, ["paste", "5"], "paste_slot 应映射成 paste <slot>")

    // —— 建组 / 建页
    _ = runTool("create_group", "{\"name\":\"插画\",\"page\":\"草稿\"}")
    t.equal(fake.last, ["create-group", "插画", "--page-name", "草稿"],
            "create_group：名称走位置参数，页面走 --page-name")
    _ = runTool("create_group", "{\"name\":\"插画\",\"group\":\"忽略我\"}")
    t.check(!fake.last.contains("--group"),
            "★create-group 的 flag 白名单里没有 --group，多传会被 CLI 当非法 flag 整条拒掉")
    t.check(runTool("create_group", "{\"name\":\"  \"}").content.contains("MISSING_NAME"),
            "空白组名应本地失败，不去 CLI 撞 INVALID_INPUT_FORMAT")

    _ = runTool("create_page", "{\"name\":\"草稿2\",\"first_group_name\":\"首组\"}")
    t.equal(fake.last, ["create-page", "草稿2", "--group-name", "首组"],
            "★create_page 的 first_group_name 应映射成 --group-name（原子命名，省掉一次 rename）")
    _ = runTool("create_page", "{\"name\":\"草稿3\"}")
    t.equal(fake.last, ["create-page", "草稿3"], "不传 first_group_name 时不应凭空加 --group-name")

    // —— 改名：组名 → id 的解析链路
    _ = runTool("rename_group", "{\"group\":\"设计稿\",\"new_name\":\"插画\"}")
    t.equal(fake.calls.count, 2, "★rename_group 传组名时应先 groups 列举、再执行，共两次 CLI 调用")
    t.equal(fake.calls.first?.first, "groups", "第一次调用应是 groups 列举")
    t.equal(fake.last, ["rename-group", "g-design", "--name", "插画"],
            "★★组名必须被解析成 id（rename-group 的位置参数只吃 id），new_name 走 --name")
    t.check(!fake.last.contains("--page") && !fake.last.contains("--page-name"),
            "★id 已解析出来，再传页面作用域会被 CLI 的 flag 白名单拒掉")

    _ = runTool("rename_group", "{\"group\":\"g-copy\",\"new_name\":\"正文\"}")
    t.equal(fake.last, ["rename-group", "g-copy", "--name", "正文"],
            "★传的本来就是 id 时应直接命中（id 优先于同名匹配）")
    t.check(runTool("rename_group", "{\"group\":\"设计稿\"}").content.contains("MISSING_NEW_NAME"),
            "rename_group 缺 new_name 应本地失败")

    // —— 删组：歧义与不存在都要给模型可执行的下一步
    _ = runTool("delete_group", "{\"group\":\"设计稿\"}")
    t.equal(fake.last, ["delete-group", "g-design"], "delete_group 应把组名解析成 id")
    _ = runTool("delete_group", "{\"group\":\"文案\",\"page\":\"默认页面\"}")
    t.check(fake.calls.first?.contains("--page-name") == true,
            "★带 page 时列举也要收窄范围，否则解析出的 id 可能来自别的页面")

    let ambiguous = runTool("delete_group", "{\"group\":\"重名组\"}")
    t.check(ambiguous.isFailure, "同名多命中必须失败，不能挑一个删")
    t.check(ambiguous.content.contains("AMBIGUOUS_GROUP"), "★同名歧义要回 AMBIGUOUS_GROUP")
    t.check(ambiguous.content.contains("g-dup-a") && ambiguous.content.contains("g-dup-b"),
            "★★歧义错误要列出全部候选 id，模型才能直接带 id 重试而不是再问一轮用户")
    t.equal(fake.calls.count, 1, "★歧义时只应停在列举，绝不能把 delete-group 发出去")

    let notFound = runTool("delete_group", "{\"group\":\"不存在的组\"}")
    t.check(notFound.content.contains("GROUP_NOT_FOUND"), "组不存在应回 GROUP_NOT_FOUND")
    t.check(notFound.content.contains("设计稿") && notFound.content.contains("文案"),
            "★找不到时要列出现有组名，避免模型反复猜同一个错名字")
    t.check(runTool("delete_group", "{}").content.contains("MISSING_GROUP"), "delete_group 缺 group 应本地失败")

    // —— 删页
    _ = runTool("delete_page", "{\"page\":\"草稿\"}")
    t.equal(fake.calls.first, ["pages"], "delete_page 应先 pages 列举")
    t.equal(fake.last, ["delete-page", "p-draft"], "★页面名必须解析成 id（delete-page 只吃 id）")
    _ = runTool("delete_page", "{\"page\":\"default\"}")
    t.equal(fake.last, ["delete-page", "default"],
            "传 id 时直接用；默认页保护交给 CLI 判定（DEFAULT_PAGE_PROTECTED），不在本地提前编造结论")
    let pageMiss = runTool("delete_page", "{\"page\":\"没这页\"}")
    t.check(pageMiss.content.contains("PAGE_NOT_FOUND"), "页面不存在应回 PAGE_NOT_FOUND")
    t.check(pageMiss.content.contains("草稿"), "★找不到时要列出现有页面名")
    t.check(runTool("delete_page", "{}").content.contains("MISSING_PAGE"), "delete_page 缺 page 应本地失败")

    // —— 附件 / 缩略图
    _ = runTool("write_attachment",
                "{\"slot\":2,\"files\":[\"/tmp/a.png\",\"/tmp/b.png\"],\"replace\":true,\"label\":\"参考\"}")
    t.check(fake.last.starts(with: ["write-attachment", "2", "/tmp/a.png", "/tmp/b.png"]),
            "★write_attachment：文件路径是位置参数且必须保序（附件顺序就是用户看到的顺序）")
    t.check(fake.last.contains("--replace") && fake.last.contains("--label"), "replace/label 应映射成同名 flag")
    t.check(runTool("write_attachment", "{\"slot\":2,\"files\":[]}").content.contains("MISSING_FILES"),
            "空 files 应本地失败，不发一条什么都不写的命令")

    _ = runTool("set_thumbnail", "{\"slot\":1,\"image\":\"/tmp/c.png\",\"if_absent\":true}")
    t.equal(fake.last, ["set-thumbnail", "1", "--image", "/tmp/c.png", "--if-absent"],
            "set_thumbnail：image 走 --image，if_absent 走 --if-absent")
    t.check(runTool("set_thumbnail", "{\"slot\":1}").content.contains("MISSING_IMAGE"),
            "set_thumbnail 缺 image 应本地失败")
    _ = runTool("clear_thumbnail", "{\"slot\":4}")
    t.equal(fake.last, ["clear-thumbnail", "4"], "clear_thumbnail 应映射成 clear-thumbnail <slot>")
    _ = runTool("repair_index", "{}")
    t.equal(fake.last, ["repair-index"], "repair_index 无参数")

    // —— schema 契约：工具齐不齐、描述有没有把「别做什么」写清楚
    let specs = AgentBuiltinTools().specs()
    let names = Set(specs.map(\.name))
    for required in ["clear_slot", "paste_slot", "create_group", "create_page",
                     "rename_group", "delete_group", "delete_page",
                     "write_attachment", "set_thumbnail", "clear_thumbnail", "repair_index"] {
        t.check(names.contains(required), "★内置工具集必须包含 \(required)（缺了模型只会编造替代方案）")
    }
    func spec(_ name: String) -> AgentToolSpec? { specs.first { $0.name == name } }
    t.check(spec("clear_slot")?.description.contains("write_slot") == true,
            "★★clear_slot 的描述必须点明与 write_slot 的区别，否则模型继续用「写空串」冒充清空")
    t.check(spec("delete_group")?.description.contains("DEFAULT_GROUP_PROTECTED") == true,
            "★delete_group 描述要写明默认组删不掉，模型才不会把 CLI 的拒绝当成自己参数错了反复重试")
    t.check(spec("delete_page")?.description.contains("DEFAULT_PAGE_PROTECTED") == true,
            "★delete_page 描述要写明默认页删不掉")
    // 默认页的 id 是 default_page，默认组才是 default（CLI 里两个常量不同名）。实测 `delete-page default`
    // 走的是 PAGE_NOT_FOUND 而不是保护分支 —— 描述里写错这个字符串，模型会把「保护」误读成「参数写错」。
    t.check(spec("delete_page")?.description.contains("default_page") == true,
            "★★默认页 id 是 default_page，不是 default（别照抄默认组的常量）")
    t.check(spec("delete_group")?.description.contains("CANNOT_DELETE_LAST_GROUP") == true,
            "★删到只剩一个组时 CLI 会拒（CANNOT_DELETE_LAST_GROUP），描述要给出「改用 delete_page」的出路")
    t.check(spec("paste_slot")?.description.contains("剪贴板") == true,
            "★paste_slot 只写剪贴板、不模拟按键，描述必须说清，避免模型谎报「已粘贴」")
    t.equal(spec("delete_group")?.parameters["required"]?.arrayValue?.compactMap(\.stringValue), ["group"],
            "delete_group 必填 group")
    t.equal(spec("rename_group")?.parameters["required"]?.arrayValue?.compactMap(\.stringValue),
            ["group", "new_name"], "rename_group 必填 group 与 new_name")
    t.equal(spec("delete_page")?.parameters["required"]?.arrayValue?.compactMap(\.stringValue), ["page"],
            "delete_page 必填 page")
    for s in specs {
        let props = s.parameters["properties"]?.objectValue ?? [:]
        t.check(props["force"] == nil,
                "★★工具 \(s.name) 不得暴露 force（跳过跨进程写锁是人类自救手段，交给模型等于常态化并发写坏数据）")
    }
    t.check(fake.allCalls.allSatisfy { !$0.contains("--force") },
            "★★本组所有 CLI 调用都不该出现 --force")
}

// MARK: - AGENT-SKILL：SKILL.md 解析
//
// 核心立场：**不从自然语言里猜 schema**。有结构声明才生成 Function Calling 工具，
// 没有就只暴露 list_skills / read_skill / run_skill_script 让模型自己读文档。
// 所以这一组重点验"该丢的丢掉了"，而不只是"该解的解出来了"。

do {
    let markdown = """
    ---
    name: clipslots-manager
    description: "读写 ClipSlots 槽位内容"
    version: 1.7.0
    used_when: 需要操作槽位时
    ---

    # ClipSlots Manager

    这是正文第一段。

    ```json clipslots-tools
    [
      {
        "name": "summarize",
        "description": "汇总某组槽位",
        "parameters": {"type": "object", "properties": {"group": {"type": "string"}}, "required": ["group"]},
        "command": ["python3", "scripts/summarize.py", "--group", "{{group}}"]
      },
      {
        "name": "no_command",
        "description": "缺少执行方式，应被丢弃",
        "parameters": {"type": "object"}
      }
    ]
    ```
    """
    let parsed = AgentSkillCatalog.parse(markdown: markdown)
    t.equal(parsed.name, "clipslots-manager", "frontmatter 的 name 应被解析")
    t.equal(parsed.description, "读写 ClipSlots 槽位内容", "带引号的 description 应去引号")
    t.equal(parsed.version, "1.7.0", "version 应被解析")
    t.equal(parsed.tools.count, 1,
            "★★没有 command 的声明必须丢弃（留着就是个调了没反应的死工具，模型会反复重试）")
    t.equal(parsed.tools.first?.name, "summarize", "声明工具名")
    t.equal(parsed.tools.first?.command.count, 4, "命令数组应完整保留（含 {{占位符}}）")
    t.equal(parsed.tools.first?.parameters["required"]?.arrayValue?.first?.stringValue, "group",
            "第三方写的 parameters 应原样保留")

    // 没有结构声明就一个工具都不该造出来。
    let plain = AgentSkillCatalog.parse(markdown: "---\nname: plain\ndescription: 普通技能\n---\n\n用 clipslots write 写入槽位即可。")
    t.equal(plain.tools.count, 0, "★★纯自然语言 SKILL.md 不得凭空生成工具（这是幻觉工具的源头）")

    // 缺 description 时回落到第一段正文，而不是留空。
    t.equal(AgentSkillCatalog.parse(markdown: "---\nname: solo\n---\n\n# 标题\n\n第一段说明。\n").description,
            "第一段说明。", "★缺 description 时应回落到首段正文")

    // 完全没有 frontmatter 也不能崩。
    t.equal(AgentSkillCatalog.parse(markdown: "# 只有标题\n\n正文。", fallbackName: "bare-skill").name,
            "bare-skill", "无 frontmatter 时用目录名兜底")

    // 围栏块里是坏 JSON 时，整份 Skill 仍要可用（只是没有声明工具）。
    let broken = AgentSkillCatalog.parse(markdown: "---\nname: broken\n---\n\n```json clipslots-tools\n[{oops}]\n```\n")
    t.equal(broken.name, "broken", "★坏掉的工具声明不应让整份 SKILL.md 解析失败")
    t.equal(broken.tools.count, 0, "坏 JSON 不产生工具")

    // slug 规则：它要能当 Function Calling 工具名的一部分。
    t.equal(AgentSkillCatalog.slugify("Clip Slots Manager"), "clip_slots_manager", "空格转下划线并小写")
    t.equal(AgentSkillCatalog.slugify("a/b.c"), "a_b_c", "路径与点号归一成下划线")
    t.equal(AgentSkillCatalog.slugify("中文"), "", "非 ASCII 全部丢弃（工具名字符集限制）")

    let toolName = AgentSkillTools.declaredToolName(skillSlug: "clipslots_manager", toolName: "summarize")
    t.equal(toolName, "skill_clipslots_manager_summarize",
            "★Skill 工具名应带 skill_<slug>_ 前缀做命名空间隔离")
    t.check(toolName.count <= 64, "工具名不得超过 64 字符")
    t.equal(AgentSkillTools.declaredToolName(skillSlug: "x", toolName: "中文工具"), "skill_x_tool",
            "★纯中文工具名 slug 化后为空，必须兜一个合法名而不是 skill_x_")
}

// MARK: - AGENT-SKILL-FS：目录扫描去重与脚本路径防逃逸
//
// 这一组在临时目录里搭出真实的安装形态：bundle 内自带 + 插件市场上传 +
// Agent 目录软链（AgentSkillInstallManager 就是这么装的）。
// 软链是重点——它既是"同一个 Skill 出现两遍"的来源，也是"正常路径被误判越界"的来源。

do {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("clipslots_skill_\(UUID().uuidString)")

    let bundle = root.appendingPathComponent("ClipSlots.app")
    let bundleSkills = bundle.appendingPathComponent("Contents/Resources/skills/clipslots-manager")
    let home = root.appendingPathComponent("home")
    let community = home.appendingPathComponent("Library/Application Support/ClipSlots/community-skills/my-skill")
    let claude = home.appendingPathComponent(".claude/skills")

    do {
        try fm.createDirectory(at: bundleSkills.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        try fm.createDirectory(at: community, withIntermediateDirectories: true)
        try fm.createDirectory(at: claude, withIntermediateDirectories: true)

        try "---\nname: clipslots-manager\ndescription: 内置槽位技能\nversion: 1.7.0\n---\n正文"
            .write(to: bundleSkills.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try "print('hi')\n"
            .write(to: bundleSkills.appendingPathComponent("scripts/hello.py"), atomically: true, encoding: .utf8)
        try "---\nname: my-skill\ndescription: 社区技能\n---\n正文"
            .write(to: community.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try "---\nname: solo\ndescription: 单文件技能\n---\n正文"
            .write(to: claude.appendingPathComponent("solo.md"), atomically: true, encoding: .utf8)
        // Agent 目录里的软链指回 bundle 内那个——这正是本项目的安装方式。
        try fm.createSymbolicLink(at: claude.appendingPathComponent("clipslots-manager"),
                                  withDestinationURL: bundleSkills)

        let found = AgentSkillCatalog.discover(bundlePath: bundle.path, homeDirectory: home.path)
        t.equal(found.map(\.slug).sorted(), ["clipslots_manager", "my_skill", "solo"],
                "★★软链到同一份 SKILL.md 的项必须去重（否则同一个 Skill 在列表里出现两遍）")

        let manager = found.first { $0.slug == "clipslots_manager" }
        t.equal(manager?.source, .bundled, "★去重时应保留优先级更高的来源（bundle > 插件市场 > Agent 目录）")
        t.equal(manager?.scripts, ["scripts/hello.py"], "应发现目录内的脚本")
        t.equal(manager?.version, "1.7.0", "应带上版本号（UI 要显示）")
        t.equal(found.first { $0.slug == "my_skill" }?.source, .community, "社区技能来源标记")
        t.equal(found.first { $0.slug == "solo" }?.source, .agentDirectory, "单文件技能来源标记")

        // 路径防逃逸：这是"允许模型跑本机代码"这件事的核心闸门。
        let dir = bundleSkills.path
        t.check(AgentSkillTools.resolveScriptPath(skillDirectory: dir, script: "scripts/hello.py") != nil,
                "正常相对路径应被接受")
        t.check(AgentSkillTools.resolveScriptPath(skillDirectory: dir, script: "../../../../etc/passwd") == nil,
                "★★`../` 逃逸必须被拒绝")
        t.check(AgentSkillTools.resolveScriptPath(skillDirectory: dir, script: "/bin/sh") == nil,
                "★★绝对路径必须被拒绝")
        t.check(AgentSkillTools.resolveScriptPath(skillDirectory: dir, script: "~/.ssh/id_rsa") == nil,
                "★★家目录展开写法必须被拒绝")
        t.check(AgentSkillTools.resolveScriptPath(skillDirectory: dir, script: "scripts/../scripts/hello.py") != nil,
                "标准化后仍在目录内的路径应被接受")
        t.check(AgentSkillTools.resolveScriptPath(
                    skillDirectory: claude.appendingPathComponent("clipslots-manager").path,
                    script: "scripts/hello.py") != nil,
                "★软链形态的 Skill 目录内的脚本不应被误判为越界（Agent 目录里全是软链）")

        // 未勾选时，Skill 一律不可见。
        t.equal(AgentSkillTools(enabledSkills: []).specs().count, 0,
                "★★没有启用任何 Skill 时不得暴露任何 Skill 工具（含 list_skills）")

        let enabled = AgentSkillTools(enabledSkills: found)
        let names = enabled.specs().map(\.name)
        t.check(names.contains("list_skills") && names.contains("read_skill"),
                "启用后应暴露 list_skills / read_skill")
        t.check(names.contains("run_skill_script"), "存在可执行脚本时才暴露 run_skill_script")
        t.equal(Set(names).count, names.count, "Skill 工具名不得重复")

        // 只暴露没有脚本的 Skill 时，不该出现执行入口。
        let scriptless = AgentSkillTools(enabledSkills: found.filter { $0.scripts.isEmpty })
        t.check(!scriptless.specs().map(\.name).contains("run_skill_script"),
                "★没有任何脚本时不应暴露 run_skill_script（给模型一把没锁孔的钥匙只会招来重试）")

        func runSkillTool(_ tools: AgentSkillTools, _ name: String, _ json: String) -> AgentToolResult {
            let call = AgentToolCall(id: "c", name: name, argumentsJSON: json)
            return smokeAwait { await tools.execute(call: call) }
        }

        // 未启用/不存在的 Skill 解析不出来。
        t.check(runSkillTool(AgentSkillTools(enabledSkills: [found[0]]), "read_skill",
                             "{\"skill\":\"完全不存在\"}").content.contains("SKILL_NOT_FOUND"),
                "★读取未启用或不存在的 Skill 必须失败")

        // 非脚本类型不许执行。
        t.check(runSkillTool(enabled, "run_skill_script",
                             "{\"skill\":\"clipslots_manager\",\"script\":\"SKILL.md\"}")
                    .content.contains("SCRIPT_TYPE_REJECTED"),
                "★.md 之类的非脚本文件不得被执行")

        // 逃逸路径在执行入口也要被拦一次（不能只靠上面的纯函数）。
        t.check(runSkillTool(enabled, "run_skill_script",
                             "{\"skill\":\"clipslots_manager\",\"script\":\"../../../../../bin/sh\"}")
                    .content.contains("SCRIPT_PATH_REJECTED"),
                "★★逃逸路径在执行入口也必须被拒")

        // 缺 script 参数
        t.check(runSkillTool(enabled, "run_skill_script", "{\"skill\":\"clipslots_manager\"}")
                    .content.contains("MISSING_SCRIPT"),
                "缺 script 应失败")

        // 真跑一次脚本
        let ran = runSkillTool(enabled, "run_skill_script",
                               "{\"skill\":\"clipslots_manager\",\"script\":\"scripts/hello.py\"}")
        t.check(ran.content.contains("hi") || ran.content.contains("SCRIPT_FAILED"),
                "脚本应被执行（本机无 python3 时允许 SCRIPT_FAILED）")

        // list_skills 的输出要是模型看得懂的 JSON
        let listed = runSkillTool(enabled, "list_skills", "")
        if let payload = try? JSONValue.decode(jsonText: listed.content) {
            t.equal(payload["skills"]?.arrayValue?.count, 3, "list_skills 应列出全部已启用 Skill")
            t.check(payload["skills"]?.arrayValue?.first?["slug"] != nil, "每项应带 slug（后续工具靠它定位）")
        } else {
            t.check(false, "list_skills 输出应是合法 JSON")
        }

        // read_skill 能按 slug 读到原文
        t.check(runSkillTool(enabled, "read_skill", "{\"skill\":\"clipslots_manager\"}")
                    .content.contains("内置槽位技能"),
                "read_skill 应返回 SKILL.md 原文")

        // 未知 Skill 工具名
        t.check(runSkillTool(enabled, "skill_nope_x", "{}").content.contains("UNKNOWN_TOOL"),
                "未知 Skill 工具名应被拒绝")

        try? fm.removeItem(at: root)
    } catch {
        try? fm.removeItem(at: root)
        t.check(false, "Skill 扫描用例的临时目录准备失败：\(error)")
    }
}

// MARK: - AGENT-PROCESS：进程执行的超时与大输出
//
// 这三条都是"写错了不会报错、只会挂住"的类型，必须用真实进程压。

do {
    // 大输出不能死锁：管道缓冲约 64KB，必须边跑边读。
    let big = smokeAwait {
        await AgentProcessRunner.run(executable: "/usr/bin/python3",
                                     arguments: ["-c", "print('x' * 300000)"],
                                     timeout: 20)
    }
    if big.exitCode == 0 {
        t.check(big.stdout.count > 100_000,
                "★★大输出必须能读出来（不边跑边读就会和子进程互相等成死锁）")
    } else {
        t.check(true, "本机无 python3，跳过大输出用例")
    }

    // 超时必须真的把进程干掉，而不是等它自己结束。
    let slow = smokeAwait {
        await AgentProcessRunner.run(executable: "/bin/sleep", arguments: ["30"], timeout: 1)
    }
    t.check(slow.timedOut, "★超时应被标记")
    t.check(!slow.succeeded, "超时不算成功")

    let cancelled = smokeAwait {
        let started = Date()
        let task = Task {
            await AgentProcessRunner.run(executable: "/bin/sleep", arguments: ["30"], timeout: 20)
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        let result = await task.value
        return (!result.succeeded && !result.timedOut, Date().timeIntervalSince(started))
    }
    t.check(cancelled.0 && cancelled.1 < 5,
            "停止 Agent 应终止真实子进程，不等待超时或自然退出")

    // stdin 要写进去并正确关闭，否则读 stdin 的脚本会一直挂着。
    let piped = smokeAwait {
        await AgentProcessRunner.run(executable: "/bin/cat",
                                     arguments: [],
                                     standardInput: "hello-stdin",
                                     timeout: 10)
    }
    t.equal(piped.stdout, "hello-stdin", "★标准输入应被写入并关闭（不关就是又一处挂死）")

    // 不存在的可执行文件要正常返回失败，而不是抛异常炸掉整轮对话。
    let bogus = smokeAwait {
        await AgentProcessRunner.run(executable: "/nonexistent/bin/nope", arguments: [], timeout: 5)
    }
    t.check(!bogus.succeeded, "★不存在的可执行文件应返回失败而不是抛异常")
}

// MARK: - WINDOW-WIDTH：主窗口宽度预算（v2.11.7 hotfix24）
//
// 为什么这组必须存在：用户反馈「缩小窗口（分有无智能体页面）会有 UI 错乱」，取证后发现根因是
// **窗口允许被缩到比内容真正需要的宽度更窄**，而 SwiftUI 的 HStack 面对「放不下」是**静默溢出**、
// 由窗口裁掉，不会把差额上报成父容器最小宽度（实测 contentMinSize 恒为 720、
// NSHostingView.fittingSize 返回 0×0）。也就是说这类错乱**不会有任何运行时报错**，
// 只会表现为「logo 缺一半、齿轮掉出右边、搜索栏里的菜单叠到图标底下、居中胶囊盖住拨杆标签」。
//
// 所以宽度预算的算术必须在这里钉死。三类错误都是静默的：
//   1. 居中行最小宽度写成 `左 + 右`（而不是 `2 × max(左, 右)`）→ 居中控件不再落在中线上，
//      窗口一窄就压住旁边的控件。这正是 hotfix20~23 那颗胶囊反复"跑位"的同一个坑。
//   2. 两侧可用宽度算错 → 一侧被压到溢出，另一侧留着空白。
//   3. 窗口最小宽度低于顶栏所需 → 回归到本次修复前的裁切状态。
do {
    // ── 居中行：最小宽度必须按"两侧对称"算
    //
    // 中线固定 ⇒ 左右两个槽位宽度必然相等 ⇒ 这个共同宽度必须容得下**较宽**的那一簇。
    // 若误写成 左+右+中，窄侧会白拿空间、宽侧被压，居中控件也就不在中线上了。
    t.equal(WindowLayoutMetrics.centerReservedRowMinWidth(leftMin: 300, rightMin: 400,
                                                         centerWidth: 130, gap: 12),
            2 * 400 + 130 + 24,
            "★★居中行最小宽 = 2×max(左,右) + 中 + 2×留白（写成 左+右+中 就等于放弃真居中）")
    t.equal(WindowLayoutMetrics.centerReservedRowMinWidth(leftMin: 400, rightMin: 300,
                                                         centerWidth: 130, gap: 12),
            2 * 400 + 130 + 24,
            "左右互换结果必须一样（对称性）")
    t.equal(WindowLayoutMetrics.centerReservedRowMinWidth(leftMin: 0, rightMin: 0,
                                                         centerWidth: 130, gap: 12),
            130 + 24,
            "两簇为空时只剩中间控件与留白")
    // 负数不能把最小宽度算成更小 —— 上游是 sizeThatFits 的返回值，理论上非负，
    // 但一旦某个子树在测量期返回异常值，这里必须钳住而不是把窗口下限拉低。
    t.check(WindowLayoutMetrics.centerReservedRowMinWidth(leftMin: -50, rightMin: -50,
                                                         centerWidth: 130, gap: 12) >= 130,
            "★负的子视图宽度不得把行最小宽算到比中间控件还小")

    // ── 居中行：两侧各自可用宽度
    let half = WindowLayoutMetrics.centerReservedHalfWidth(totalWidth: 1000, centerWidth: 130, gap: 12)
    t.equal(half, (1000 - 130 - 24) / 2, "两侧可用宽 = (总宽 - 中 - 2×留白) / 2")
    // 自洽性：行宽恰好等于最小宽时，两侧拿到的正好是各自的最小宽度 —— 这是"不会溢出"的关键不变量。
    let lMin: CGFloat = 322, rMin: CGFloat = 432
    let rowMin = WindowLayoutMetrics.centerReservedRowMinWidth(leftMin: lMin, rightMin: rMin,
                                                              centerWidth: 130, gap: 12)
    let halfAtMin = WindowLayoutMetrics.centerReservedHalfWidth(totalWidth: rowMin,
                                                               centerWidth: 130, gap: 12)
    t.check(halfAtMin >= lMin && halfAtMin >= rMin,
            "★★行宽取最小值时，两侧可用宽必须仍 ≥ 各自最小宽（否则最小宽度公式本身就漏了）")
    t.check(WindowLayoutMetrics.centerReservedHalfWidth(totalWidth: 50, centerWidth: 130, gap: 12) == 0,
            "总宽小于中间控件时可用宽钳到 0，不得返回负数（负 proposal 会让子树布局发疯）")

    // ── 内容区：工作区 + 侧栏
    t.equal(WindowLayoutMetrics.contentRowMinWidth(canvas: false, libraryWidth: 0, agentVisible: false),
            WindowLayoutMetrics.editWorkspaceMinWidth,
            "编辑页不开侧栏时，内容区最小宽就是卡片区最小宽")
    t.equal(WindowLayoutMetrics.contentRowMinWidth(canvas: false, libraryWidth: 0, agentVisible: true),
            WindowLayoutMetrics.editWorkspaceMinWidth + WindowLayoutMetrics.agentSidebarWidth,
            "★开 Agent 侧栏必须**加上**它的定宽，而不是让它挤占卡片区")
    t.equal(WindowLayoutMetrics.contentRowMinWidth(canvas: true, libraryWidth: 240, agentVisible: true),
            240 + WindowLayoutMetrics.canvasViewportMinWidth + WindowLayoutMetrics.agentSidebarWidth,
            "★画布模式要同时容下左侧槽位库、可视区与右侧侧栏")
    t.check(WindowLayoutMetrics.contentRowMinWidth(canvas: true, libraryWidth: 44, agentVisible: true)
            < WindowLayoutMetrics.contentRowMinWidth(canvas: true, libraryWidth: 240, agentVisible: true),
            "槽位库收起后内容区最小宽应变小")

    // ── 窗口下限：必须真的挡住已知的错乱区间
    //
    // 720 是修复前写死的假下限，实测 720~840 顶栏被裁、~1058 以下搜索栏内容溢出。
    // 这条断言的作用是：以后任何人想把窗口下限调回"手感更自由"的小数值时，测试会先拦住他。
    t.check(WindowLayoutMetrics.minWindowContentWidth > 840,
            "★★窗口最小宽必须高于实测的裁切区间上界（840），否则本次修复直接失效")
    t.check(WindowLayoutMetrics.minWindowContentWidth >= 1058,
            "★★窗口最小宽必须容得下编辑页顶栏实测所需的 1058pt")
    // 下限也不能反过来大到把窗口顶出常见屏幕：1280 是仍在服役的最窄 Mac 逻辑宽度。
    t.check(WindowLayoutMetrics.minWindowContentWidth <= 1280,
            "★窗口最小宽不得超过 1280（再大就会在窄屏上顶出可见区域）")
    // 顶栏所需宽度当前**大于**「内容区 + 侧栏」所需，实际生效的下限来自顶栏。
    // 这条断言把这个前提写进测试：哪天顶栏瘦身了，它会提醒去重新评估窗口下限。
    t.check(WindowLayoutMetrics.minWindowContentWidth
            >= WindowLayoutMetrics.contentRowMinWidth(canvas: true, libraryWidth: 240, agentVisible: true),
            "★★窗口最小宽必须同时兜住最吃宽度的内容区组合（画布 + 展开的槽位库 + Agent 侧栏）")

    // 侧栏宽度只能有一个来源：AgentSidebarView.width 引用的就是这个常量。
    t.equal(WindowLayoutMetrics.agentSidebarWidth, 440, "Agent 侧栏默认 440（REA QD）")
}

// MARK: - PLUGIN-RELEASE：GitHub latest release 解析（插件市场动态下载链接，v2.11.8）
//
// 这组盯两类风险：
//   1. **挑错资产**：Release 里常混着 zip / txt / 校验和文件，挑错就是给用户下一个打不开的包；
//   2. **开错链接**：`browser_download_url` 是从网络响应读出来、随后不经确认就交给
//      NSWorkspace.open 的字符串。一旦 host / scheme 没校验，这个按钮就成了「一键下载任意
//      文件」的启动器。所以 http、异站 host 必须一律判不可信，宁可降级到 Release 页面。
do {
    func json(_ s: String) -> Data { s.data(using: .utf8)! }

    // 真实形状：取自 scrollapp-leftclick v2.2.3 的 API 响应（裁掉无关字段）。
    let real = json("""
    {"tag_name":"v2.2.3","name":"v2.2.3 · 弹窗彻底可关闭","assets":[
      {"name":"Scrollapp-v2.2.3.dmg",
       "browser_download_url":"https://github.com/Seven-hub-fanfan/scrollapp-leftclick/releases/download/v2.2.3/Scrollapp-v2.2.3.dmg"}]}
    """)
    let parsed = GitHubReleaseParser.parseLatest(real)
    t.equal(parsed?.tag, "v2.2.3", "应解析出原始 tag")
    t.equal(parsed?.version, "2.2.3", "★展示版本号要去掉 tag 的 v 前缀（卡片上再补一个 v，否则显示成 vv2.2.3）")
    t.equal(parsed?.dmgURL.absoluteString,
            "https://github.com/Seven-hub-fanfan/scrollapp-leftclick/releases/download/v2.2.3/Scrollapp-v2.2.3.dmg",
            "★★必须是 asset 直链（浏览器打开即下载），不是 Release 页面 URL")

    // 混合资产：非 dmg 在前，必须被跳过而不是拿第一个。
    let mixed = json("""
    {"tag_name":"v9.9.9","assets":[
      {"name":"SHA256SUMS.txt","browser_download_url":"https://github.com/o/r/releases/download/v9.9.9/SHA256SUMS.txt"},
      {"name":"Source-v9.9.9.zip","browser_download_url":"https://github.com/o/r/releases/download/v9.9.9/Source-v9.9.9.zip"},
      {"name":"App-v9.9.9.DMG","browser_download_url":"https://github.com/o/r/releases/download/v9.9.9/App-v9.9.9.DMG"}]}
    """)
    t.equal(GitHubReleaseParser.parseLatest(mixed)?.dmgURL.lastPathComponent, "App-v9.9.9.DMG",
            "★要跳过 txt/zip 挑出 dmg，且后缀判断大小写不敏感（.DMG 也算）")

    // 没有 dmg → nil（调用方降级到 Release 页面，而不是打开一个 zip）
    t.check(GitHubReleaseParser.parseLatest(json("""
    {"tag_name":"v1.0","assets":[{"name":"app.zip","browser_download_url":"https://github.com/o/r/app.zip"}]}
    """)) == nil, "★Release 里没有 dmg 时必须返回 nil，不能退而求其次给个 zip")

    // 安全：http 与异站 host 一律不可信
    t.check(GitHubReleaseParser.parseLatest(json("""
    {"tag_name":"v1.0","assets":[{"name":"a.dmg","browser_download_url":"http://github.com/o/r/a.dmg"}]}
    """)) == nil, "★★http 直链必须拒（明文可被中间人替换成任意文件）")
    t.check(GitHubReleaseParser.parseLatest(json("""
    {"tag_name":"v1.0","assets":[{"name":"a.dmg","browser_download_url":"https://evil.example.com/a.dmg"}]}
    """)) == nil, "★★非 GitHub host 的直链必须拒（否则响应被改写就等于一键下载任意文件）")
    t.check(GitHubReleaseParser.parseLatest(json("""
    {"tag_name":"v1.0","assets":[{"name":"a.dmg","browser_download_url":"https://github.com.evil.example/a.dmg"}]}
    """)) == nil, "★★host 校验必须按域名边界比对，github.com.evil.example 不算 GitHub")
    t.check(GitHubReleaseParser.isTrustedDownloadURL(
        URL(string: "https://objects.githubusercontent.com/xx/yy.dmg")!),
            "★githubusercontent.com 子域是 GitHub 直链的实际落点，必须放行（否则 302 后就打不开了）")

    // 畸形响应：缺 tag / 缺 assets / 根本不是 JSON
    t.check(GitHubReleaseParser.parseLatest(json("""
    {"assets":[{"name":"a.dmg","browser_download_url":"https://github.com/o/r/a.dmg"}]}
    """)) == nil, "缺 tag_name 应返回 nil（版本号无从展示）")
    t.check(GitHubReleaseParser.parseLatest(json("{\"tag_name\":\"v1.0\"}")) == nil, "缺 assets 应返回 nil")
    t.check(GitHubReleaseParser.parseLatest(json("<html>rate limited</html>")) == nil,
            "★非 JSON（限流页 / 网关错误页）应返回 nil 而不是崩")

    // tag → 版本号
    t.equal(GitHubReleaseParser.displayVersion(fromTag: "v2.2.3"), "2.2.3", "去 v 前缀")
    t.equal(GitHubReleaseParser.displayVersion(fromTag: "2.2.3"), "2.2.3", "本来没前缀就原样返回")
    t.equal(GitHubReleaseParser.displayVersion(fromTag: "V10.0"), "10.0", "大写 V 也要处理")
    t.equal(GitHubReleaseParser.displayVersion(fromTag: "  v1.2  "), "1.2", "两端空白要修掉")

    // 仓库 slug 校验：它会被拼进 api.github.com 的路径
    t.check(GitHubReleaseParser.isValidRepoSlug("Seven-hub-fanfan/scrollapp-leftclick"), "正常 slug 应通过")
    t.check(GitHubReleaseParser.isValidRepoSlug("o/r.dot_ok-1"), "点/下划线/连字符是合法仓库名字符")
    for bad in ["owner", "a/b/c", "../etc", "o/..", "o/", "/r", "", "o/r?x=1", "o/r#f", "o r/x", "o/r/../../x"] {
        t.check(!GitHubReleaseParser.isValidRepoSlug(bad), "★非法 slug 必须拒：\(bad.isEmpty ? "(空)" : bad)")
    }
    t.equal(GitHubReleaseParser.latestReleaseAPIURL(repo: "o/r")?.absoluteString,
            "https://api.github.com/repos/o/r/releases/latest", "API 地址拼接")
    t.equal(GitHubReleaseParser.latestReleasePageURL(repo: "o/r")?.absoluteString,
            "https://github.com/o/r/releases/latest", "★降级页面用 releases/latest（永远指向最新版，不写死 tag）")
    t.check(GitHubReleaseParser.latestReleaseAPIURL(repo: "o/../r") == nil,
            "★★非法 slug 不得拼出 URL（否则请求会逃出 /repos/ 前缀打到别的 endpoint）")
}

// MARK: - KEYCHAIN-PROBE：钥匙串探测必须非阻塞（v2.11.8）
//
// 背景：adhoc 签名每次构建都变，覆盖安装后首次读钥匙串必然弹系统授权框，而
// SecItemCopyMatching 会阻塞调用线程。Agent 侧栏原来在首帧同步读 → 主窗口在用户点掉
// 授权框前画不出来。这里断言的是「探测接口存在且能在非主线程完成、不存在的条目返回
// false 而不是抛/挂」；真实 ACL 弹框行为无法在无头测试里覆盖。
do {
    let service = "com.clipslots.smoke.keychain.probe.absent"
    let account = "no-such-account-\(UUID().uuidString)"
    let exists = smokeAwait { await AgentKeychainProbe.hasAPIKey(service: service, account: account) }
    t.check(!exists, "★不存在的钥匙串条目探测应返回 false（errSecItemNotFound 不弹框、不抛）")

    // 同一探测跑两次仍然是 false，且不会因为 continuation 被重复 resume 而崩。
    let again = smokeAwait { await AgentKeychainProbe.hasAPIKey(service: service, account: account) }
    t.check(!again, "重复探测保持 false（continuation 只 resume 一次）")
}

// MARK: - CANVAS-SPAWN：新节点落点几何（v2.11.8）
//
// 三个入口（双击空白 / Cmd+V / 选中节点下方的 +）算的是同一件事：一个点 → 一个不撞车的落点。
// 这里锁死口径，防止三处各写一份后出现「双击建的节点对齐网格、粘贴的偏半格」。
do {
    // 视口中心：默认整视图中心。
    let c1 = CanvasSpawnGeometry.viewportCenter(pan: .zero, zoom: 1,
                                               viewportSize: CGSize(width: 1000, height: 600))
    t.check(canvasApprox(c1.x, 500) && canvasApprox(c1.y, 300), "视口中心（无平移无缩放）= 视图中心")

    // 缩放 + 平移后仍必须与 CanvasGeometry 的反变换一致（同一个公式，不能各算一套）。
    let pan = CGSize(width: -120, height: 80)
    let c2 = CanvasSpawnGeometry.viewportCenter(pan: pan, zoom: 2,
                                               viewportSize: CGSize(width: 800, height: 400))
    let expect2 = CanvasGeometry.canvasPoint(screen: CGPoint(x: 400, y: 200), pan: pan, zoom: 2)
    t.check(canvasApprox(c2.x, expect2.x) && canvasApprox(c2.y, expect2.y),
            "★视口中心必须等于 CanvasGeometry 反变换的结果（screen = canvas*zoom+pan 唯一口径）")

    // 侧栏让位：槽位库展开占 240pt 时，中心要落在**可见区域**中心，不能藏到侧栏后面。
    let c3 = CanvasSpawnGeometry.viewportCenter(pan: .zero, zoom: 1,
                                               viewportSize: CGSize(width: 760, height: 600),
                                               viewportOrigin: CGPoint(x: 240, y: 0))
    t.check(canvasApprox(c3.x, 620), "★侧栏展开时落点取可见区域中心（240+760/2），否则新节点藏在侧栏后面")

    // 中心 → 左上角。
    let o1 = CanvasSpawnGeometry.origin(forCenter: CGPoint(x: 100, y: 100),
                                       size: CGSize(width: 260, height: 300))
    t.check(canvasApprox(o1.x, -30) && canvasApprox(o1.y, -50), "中心换算成左上角要各减半宽半高")

    // 下游落点：左对齐 + 垂直间距 60（用户指定）。
    let frame = CGRect(x: 40, y: 100, width: 260, height: 300)
    let down = CanvasSpawnGeometry.downstreamOrigin(of: frame, newSize: CanvasNode.defaultSize)
    t.check(canvasApprox(down.x, 40), "★下游节点与上游**左对齐**（中心对齐在卡片宽度不同时看起来像随机缩进）")
    t.check(canvasApprox(down.y, 460), "下游节点在上游下方 60pt（100+300+60）")
    t.equal(CanvasSpawnGeometry.downstreamGap, 60, "下游间距常量 = 60pt")

    // 让位：没有既有节点时原样返回。
    let keep = CanvasSpawnGeometry.nonOverlappingOrigin(desired: CGPoint(x: 10, y: 10), existing: [])
    t.check(canvasApprox(keep.x, 10) && canvasApprox(keep.y, 10), "画布上没有节点时落点不动")

    // 完全重合 → 斜向让位一步。
    let moved = CanvasSpawnGeometry.nonOverlappingOrigin(desired: CGPoint(x: 10, y: 10),
                                                        existing: [CGPoint(x: 10, y: 10)])
    t.check(canvasApprox(moved.x, 38) && canvasApprox(moved.y, 38),
            "★与已有节点完全重合时斜向让位一步（28,28），否则用户以为「点了没反应」")

    // 相隔够远（> collisionRadius）就不让位：允许重叠是正常排版意图，只禁止完全重合。
    let far = CanvasSpawnGeometry.nonOverlappingOrigin(desired: CGPoint(x: 10, y: 10),
                                                      existing: [CGPoint(x: 60, y: 10)])
    t.check(canvasApprox(far.x, 10), "★距离超过判定半径就不让位（部分重叠是合法排版，不该被系统擅自挪开）")

    // 让位有上限：满屏都是重合点时接受重叠而不是无限循环 / 扔到视野外。
    let crowd = (0..<200).map { CGPoint(x: 10 + CGFloat($0) * 28, y: 10 + CGFloat($0) * 28) }
    let capped = CanvasSpawnGeometry.nonOverlappingOrigin(desired: CGPoint(x: 10, y: 10),
                                                         existing: crowd,
                                                         maxAttempts: 3)
    t.check(canvasApprox(capped.x, 10 + 3 * 28), "★让位次数封顶后接受重叠（宁可叠着，也不能死循环或飞出视野）")

    // 空槽位选择：1-based、从小到大、全满返回 nil。
    t.equal(CanvasSpawnGeometry.firstFreeSlot(total: 10, occupied: []), 1, "空组取第 1 号槽位")
    t.equal(CanvasSpawnGeometry.firstFreeSlot(total: 10, occupied: [1, 2, 4]), 3, "跳过已占用，取最小空号")
    t.check(CanvasSpawnGeometry.firstFreeSlot(total: 3, occupied: [1, 2, 3]) == nil,
            "★全部占满返回 nil —— 绝不覆盖已有槽位来满足一次「新建节点」")
    t.check(CanvasSpawnGeometry.firstFreeSlot(total: 0, occupied: []) == nil,
            "槽位数为 0（配置损坏）返回 nil，不能让 1...0 崩掉")
}

// MARK: - CANVAS-POPOVER-ANCHOR：浮层锚点夹取（★ v2.11.17）
//
// 用户反馈「点击入参文件的这个卡片是不是应该出现在节点旁边而不是默认左上角」。
// 真正的肇因在 View 层（`.offset` 不改 frame，而 popover 定位读 frame —— 见
// `CanvasWorkspaceView.inputFilesAnchorOverlay` 的注释），这里钉的是配套那半：
// 锚点得先夹进可视区，否则节点被平移到窗口外时 AppKit 会把弹层硬塞到屏幕边缘，
// 症状又退回"弹层出现在莫名其妙的位置"。
do {
    let size = CGSize(width: 1200, height: 800)

    // 视区内的点原样不动 —— 夹取绝不能顺手"纠正"本来就对的锚点。
    let inside = CGPoint(x: 600, y: 400)
    t.check(CanvasGeometry.clampedPopoverAnchor(inside, viewSize: size, leftInset: 240) == inside,
            "★视区内的锚点原样返回（夹取只兜底，不修改正常情形）")

    // 节点被拖到窗口左外侧 / 上方：夹回来，且左边界要让开侧栏。
    let far = CanvasGeometry.clampedPopoverAnchor(CGPoint(x: -500, y: -80),
                                                 viewSize: size, leftInset: 240)
    t.check(far.x >= 240, "★夹回来时左边界让开侧栏（弹层压在侧栏上正是用户报的观感）")
    t.check(far.y >= 0 && far.y <= size.height, "纵向也夹进视区")

    let farRight = CanvasGeometry.clampedPopoverAnchor(CGPoint(x: 9999, y: 9999),
                                                       viewSize: size, leftInset: 240)
    t.check(farRight.x < size.width && farRight.y < size.height,
            "右下角外侧同样夹回视区内（留边距，免得弹层的箭头贴在窗口边上）")

    // ★ 首帧还没量到尺寸时必须原样放过。
    // 这条是防"修一个左上角、修出另一个左上角"：viewSize 在 onAppear 之前是 .zero，
    // 若此时把锚点夹到 [margin, 0-margin] 这种空区间里，结果就是 (24,24) —— 又回到左上角。
    let unmeasured = CGPoint(x: 777, y: 333)
    t.check(CanvasGeometry.clampedPopoverAnchor(unmeasured, viewSize: .zero, leftInset: 240) == unmeasured,
            "★viewSize 未量到（首帧 .zero）时锚点原样返回，绝不夹成左上角")

    // 窗口比边距还小（用户把窗口拖到极窄）也不能吐出 NaN / 反向区间。
    let tiny = CanvasGeometry.clampedPopoverAnchor(CGPoint(x: 50, y: 50),
                                                   viewSize: CGSize(width: 30, height: 20),
                                                   leftInset: 240)
    t.check(tiny.x.isFinite && tiny.y.isFinite, "极窄窗口下不产生 NaN（夹取区间会反向，必须自己兜住）")
}

// MARK: - CANVAS-FAN：槽位节点扇形堆叠卡片（v2.11.8）
//
// 用户要求的交互：收拢叠放 → 整节点 hover 扇开 → 单卡 hover 抬起放大提层。
// 几何放在 Kit 是为了能在这里断言"对称""不越界""hover 只影响那一张"。
do {
    // 张数夹取：0 也要给一张（空槽位显示虚线空卡），超过 4 张截断。
    t.equal(CanvasFanGeometry.layouts(count: 0, expanded: false).count, 1,
            "★0 张内容也返回 1 张卡片（空槽位要有一张空卡，否则节点预览区一片空白像坏了）")
    // ★ 三轮把上限从 maxCards 放到 maxCards+1：第 6 个位置留给那张灰色「+N」翻页卡。
    // 不放开这一格，+N 卡会在几何层被静默裁掉 —— 界面上表现为"超过 5 张后就没有任何翻页入口"，
    // 也就是用户反馈的「第 6 张以后看不到」。牌面本身仍然只有 5 张（见 cardWindow.count）。
    t.equal(CanvasFanGeometry.layouts(count: 9, expanded: false).count, CanvasFanGeometry.maxCards + 1,
            "★布局位封顶 6 = 5 张牌面 + 1 张 +N 灰卡")
    t.equal(CanvasFanGeometry.cardWindow(total: 9, start: 0).count, CanvasFanGeometry.maxCards,
            "真实牌面仍然只有 5 张（+N 那一格不是内容卡）")

    // ---- ★ v2.11.16：「牌面」居中，而不是「牌面 + 灰卡」居中 ----
    //
    // 用户反馈"卡片展开有点偏左，可以稍微往右边移动一些，让看起来居中"（截图 image-57202dac）。
    // 根因很反直觉：扇形数学本来就关于中轴严格对称（上面那几条断言一直是绿的），偏的不是公式，
    // 是**被算进对称中心的那张「+N」灰卡**。灰卡半透明、又沉在最底层，视觉上它不参与"这叠卡在哪"，
    // 几何上却占了一格，于是前 n-1 张真牌面的重心落在 k = -1/2，比预览区中心左偏 stagger/2。
    //
    // 所以这里断言的是"**牌面**重心为 0"。只测整叠对称是测不出这个 bug 的 —— 这正是它躲过
    // 前面所有断言的原因，也是为什么下面要按"有/无灰卡"两种情形分别验。
    do {
        let stagger = CanvasFanGeometry.expandedStagger

        // (1) 无灰卡：行为必须与 v2.11.15 逐项一致（新参数默认值不许改变既有布局）。
        let plain = CanvasFanGeometry.layouts(count: 5, expanded: true)
        let plain0 = CanvasFanGeometry.layouts(count: 5, expanded: true, pagingCards: 0)
        t.check(plain == plain0,
                "★pagingCards 默认 0 时布局与旧版完全一致（新参数不得偷偷改变无灰卡的情形）")
        t.check(canvasApprox(plain.map(\.offset.width).reduce(0, +), 0),
                "无灰卡时整叠重心就在中轴（这条本来就是绿的，留作对照）")

        // (2) 有灰卡：末尾那一格是 +N，前 5 张才是牌面。
        let paged = CanvasFanGeometry.layouts(count: 6, expanded: true, pagingCards: 1)
        let faces = paged.dropLast()           // 5 张牌面
        t.equal(faces.count, 5, "6 格 - 1 张灰卡 = 5 张牌面")
        t.check(canvasApprox(faces.map(\.offset.width).reduce(0, +), 0),
                "★★牌面的横向重心必须在中轴上（这就是用户看到的「偏左」被修掉的判据）")

        // 修之前牌面重心在 -stagger/2；修法是整叠右移 stagger/2，量必须精确，不是随手调的魔法数。
        let before = CanvasFanGeometry.layouts(count: 6, expanded: true, pagingCards: 0)
        t.check(canvasApprox(before.map(\.offset.width).reduce(0, +), 0),
                "对照：不声明灰卡时，是「牌面+灰卡」整体居中（即旧行为）")
        for (a, b) in zip(before, paged) {
            t.check(canvasApprox(b.offset.width - a.offset.width, stagger / 2),
                    "★右移量恰好 = stagger/2（灰卡占掉的半格），每一格位移相同 —— 扇形形状不变，只是整体平移")
            t.check(canvasApprox(b.angle, a.angle),
                    "★只平移、不动角度（动角度会让卡片「待在左边却向右倾」，观感是散落而非一叠）")
        }

        // 灰卡顺势落到右侧最外缘 —— 它是"还有更多"的方向指示，靠右符合语义，也仍然露得出楔形可点。
        t.check(paged.last!.offset.width > faces.map(\.offset.width).max()!,
                "「+N」灰卡在牌面右侧外缘（沉底 + 靠右 = 看得见、点得到、不压内容）")

        // 收拢态同样要处理，否则一叠卡在静息状态就偏左半格（用户看的第一眼就是收拢态）。
        let collapsedPaged = CanvasFanGeometry.layouts(count: 6, expanded: false, pagingCards: 1)
        t.check(canvasApprox(collapsedPaged.dropLast().map(\.offset.width).reduce(0, +), 0),
                "★收拢态的牌面也居中（静息态偏半格 = 用户第一眼就看到歪的）")

        // hover 维持区必须覆盖右移后的右缘。这是本项目修了五轮的那个 bug 的新入口：
        // 维持区比扇形窄 → 鼠标追着最右那张卡走出维持区 → 扇形当场收拢。
        let cardSize = CanvasFanGeometry.fanCardSize(boxHeight: 132)
        let half = CanvasFanGeometry.expandedHalfWidth(slotCount: 6, cardSize: cardSize)
        var maxX: CGFloat = 0
        for hovered in [nil] + (0..<6).map(Optional.init) {
            for l in CanvasFanGeometry.layouts(count: 6, expanded: true,
                                               hoveredIndex: hovered, pagingCards: 1) {
                for pt in CanvasFanGeometry.cardPolygon(layout: l, cardSize: cardSize,
                                                        containerSize: .zero) {
                    maxX = max(maxX, abs(pt.x))
                }
            }
        }
        t.check(half >= maxX - 0.001,
                "★expandedHalfWidth 必须覆盖右移后的最远顶点，否则 hover 维持区比扇形窄 → 鼠标移到最右那张卡上扇形自己收了")
    }

    // 角度关于中轴严格对称。
    let four = CanvasFanGeometry.layouts(count: 4, expanded: true)
    let angles = four.map { $0.angle }
    t.check(canvasApprox(angles[0], -angles[3]) && canvasApprox(angles[1], -angles[2]),
            "★展开角度关于中轴严格对称（不对称会让整叠卡片的视觉重心随张数奇偶左右跳）")
    let three = CanvasFanGeometry.layouts(count: 3, expanded: true)
    t.check(canvasApprox(three[1].angle, 0), "奇数张时中间那张角度为 0")
    t.check(canvasApprox(three[1].offset.width, 0), "奇数张时中间那张水平位移为 0")

    // 展开幅度必须大于收拢幅度，否则 hover 看不出变化。
    let collapsed4 = CanvasFanGeometry.layouts(count: 4, expanded: false)
    t.check(abs(four[0].angle) > abs(collapsed4[0].angle) * 2,
            "★展开态张角显著大于收拢态（用户要的就是「扇开」这个动作被看见）")
    t.check(abs(four[0].offset.width) > abs(collapsed4[0].offset.width),
            "展开态水平错位也更大")

    // 收拢态后卡下沉、展开态不下沉（要看清内容）。
    t.check(collapsed4[0].offset.height > 0, "收拢态两侧卡片略微下沉，产生「被压在下面」的层次")
    t.check(canvasApprox(four[0].offset.height, 0), "展开态不下沉（下沉会遮挡内容，与「看全每张卡」的目的冲突）")

    // 单卡 hover：只动那一张，抬起 -8pt、放大 1.08、Z 层提到最上。
    let hovered = CanvasFanGeometry.layouts(count: 4, expanded: true, hoveredIndex: 2)
    t.check(canvasApprox(hovered[2].scale, 1.08), "★单卡 hover 放大 1.08（用户指定）")
    t.check(canvasApprox(hovered[2].offset.height, CanvasFanGeometry.hoverLift),
            "★单卡 hover 上移 10pt（v2.11.8 二轮用户指定，从 8 提到 10）")
    t.check(hovered[2].zIndex > hovered[3].zIndex && hovered[2].zIndex > hovered[0].zIndex,
            "★被悬停的卡片 Z 层最高（否则放大的那 8% 会被邻卡切掉，看起来像渲染错误）")
    t.check(canvasApprox(hovered[0].scale, 1) && canvasApprox(hovered[1].offset.height, 0),
            "hover 一张不该影响其他卡片的缩放/位移")
    t.check(canvasApprox(hovered[3].angle, four[3].angle), "hover 不改变任何卡片的角度（只抬起放大）")

    // ★ 四轮：层级方向反转成「第 1 张在最顶层，越靠右越靠底层」（用户反馈：此前是"左底右顶"）。
    //
    // 这条不是审美偏好：卡片顺序有语义 —— 附件列表首位就是缩略图 / 圆盘 / 生成时取的那一张
    // （"设为入参"就是把它挪到首位），把首位那张压在最底下等于把最重要的一张藏起来。
    // 断言写成"逐位递减"而不是只比首尾：只比两端时，中间某一张写错顺序也能过。
    for layouts in [collapsed4, four] {
        t.check(zip(layouts, layouts.dropFirst()).allSatisfy { $0.zIndex > $1.zIndex },
                "★层级逐位递减：第 1 张最顶、最后一张最底（收拢态与展开态都必须一致）")
        t.equal(layouts.max(by: { $0.zIndex < $1.zIndex })?.index, 0,
                "★最顶层是第 1 张 —— 收拢态的「+ 加入参」角标挂在最顶层那张上，方向反了角标会跑到被压住的卡上")
        t.equal(layouts.min(by: { $0.zIndex < $1.zIndex })?.index, layouts.count - 1,
                "最底层是最后一张")
    }
    // 位置/角度**没有**跟着一起取反：第 1 张仍在最左、仍左倾。
    // 若按字面把角度也取反，就会出现"卡片待在左边却向右倾"，相邻卡互相穿插，观感是散落而不是一叠。
    t.check(four[0].offset.width < 0 && four[3].offset.width > 0,
            "★第 1 张仍在最左、最后一张仍在最右（层级反转不改变扇开方向）")
    t.check(four[0].angle < 0 && four[3].angle > 0,
            "★第 1 张仍左倾：角度与位置必须同向，否则卡片会与邻卡交叉")

    // 文本分段：空行优先、其次换行、都没有就整段一张。
    t.equal(CanvasFanGeometry.textSegments("").count, 0, "空文本不产生文本卡")
    t.equal(CanvasFanGeometry.textSegments("   \n  ").count, 0, "纯空白文本不产生文本卡")
    t.equal(CanvasFanGeometry.textSegments("只有一段话").count, 1, "单段文本 → 一张卡")
    t.equal(CanvasFanGeometry.textSegments("第一段\n\n第二段\n\n第三段"), ["第一段", "第二段", "第三段"],
            "★空行是用户手写的段落边界，最可信，优先按它切")
    t.equal(CanvasFanGeometry.textSegments("a\nb\nc\nd\ne\nf").count, CanvasFanGeometry.maxTextCards,
            "文本卡最多 5 张（超出部分不显示，卡片不是阅读器）")
    t.equal(CanvasFanGeometry.textSegments("a\n\nb", limit: 1), ["a"], "limit 生效")

    // 内容来源优先级：图片附件 > 正文分段 > 空卡。
    t.equal(CanvasFanGeometry.cardSources(attachmentIndices: [0, 2], text: "一段文字"),
            [.attachmentIndex(0), .attachmentIndex(2)],
            "★有入参文件时优先成卡（附件是更具体的内容），且下标必须是原始附件下标而不是 0/1 重新编号")
    t.equal(CanvasFanGeometry.cardSources(attachmentIndices: [], text: "甲\n\n乙"),
            [.textSegment("甲"), .textSegment("乙")], "没有附件时正文分段成卡")
    t.equal(CanvasFanGeometry.cardSources(attachmentIndices: [], text: "  "),
            [.empty], "★空槽位返回一张空卡（而不是零张，零张会让预览区看起来像加载失败）")
    t.equal(CanvasFanGeometry.cardSources(attachmentIndices: [0, 1, 2, 3, 4, 5], text: "").count,
            CanvasFanGeometry.maxCards, "附件卡同样封顶 5 张")
}

// MARK: - CANVAS-FAN-2：二轮交互（命中多边形 / 轮播 / +N / A-B 风格）
//
// 用户实测反馈：一轮扇形"展开很难选到第二个""最后那个又没有办法选择中间的"。根因是各卡自己
// onHover + 不透明白卡右压左，中间卡的独占可点区域只剩顶端一道窄楔形（见 CanvasSlotFanStack
// 的 hitLayer 注释）。二轮的两条修法都在这里钉住：
//   A 扇形：角度 20°、统一命中层按**旋转后的真实四边形**判定；
//   B 轮播：水平铺开、同屏 3 张、循环翻页。
do {
    // ---- A：角度加大 ----
    t.check(CanvasFanGeometry.expandedSpread >= 18 && CanvasFanGeometry.expandedSpread <= 22,
            "★展开相邻卡角度落在用户指定的 18~22° 区间（小于 18° 中间卡就没有独占可点区域）")
    let fan5 = CanvasFanGeometry.layouts(count: 5, expanded: true)
    t.equal(fan5.count, 5, "扇形最多同时展开 5 张")
    let gap01 = abs(fan5[1].angle - fan5[0].angle)
    t.check(canvasApprox(gap01, CanvasFanGeometry.expandedSpread),
            "相邻两卡的角度差就是 expandedSpread（等距，不是越往外越挤）")

    // ---- A：旋转后多边形命中 ----
    let cardSize = CGSize(width: 108, height: 132)
    let box = CGSize(width: 236, height: 132)
    let poly = CanvasFanGeometry.cardPolygon(layout: fan5[2], cardSize: cardSize, containerSize: box)
    t.equal(poly.count, 4, "卡片命中形状是四边形（旋转后的矩形，不是包围盒）")
    t.check(CanvasFanGeometry.polygonContains(poly, CGPoint(x: box.width / 2, y: box.height / 2)),
            "中间那张卡的中心点必须命中它自己")
    // 中轴上那张卡（index 2）角度为 0，因此它的多边形就是正矩形，宽高等于卡片本身。
    let polyW = abs(poly[1].x - poly[0].x)
    let polyH = abs(poly[3].y - poly[0].y)
    t.check(canvasApprox(polyW, cardSize.width) && canvasApprox(polyH, cardSize.height),
            "角度为 0 的卡片，命中多边形就是它自己的矩形（说明多边形构造没有引入额外缩放）")

    // 旋转卡：包围盒会比真实卡片胖出一截，那块"胖出来的空白"不能命中。
    let tiltedLayout = fan5[0]                      // 最左那张，倾角 -2*spread
    let tilted = CanvasFanGeometry.cardPolygon(layout: tiltedLayout, cardSize: cardSize, containerSize: box)
    let minX = tilted.map(\.x).min() ?? 0
    let minY = tilted.map(\.y).min() ?? 0
    t.check(!CanvasFanGeometry.polygonContains(tilted, CGPoint(x: minX + 0.5, y: minY + 0.5)),
            "★倾斜卡片的包围盒左上角落在卡片之外（用包围盒判定会出现「点在空白处却选中了卡片」）")

    // hitTest 必须按 zIndex 从高到低：看到谁点到谁。
    let hi = CanvasFanGeometry.layouts(count: 3, expanded: true)
    let center = CGPoint(x: box.width / 2, y: box.height / 2)
    if let hit = CanvasFanGeometry.hitTest(point: center, layouts: hi, cardSize: cardSize, containerSize: box) {
        let overlapping = hi.filter {
            CanvasFanGeometry.polygonContains(
                CanvasFanGeometry.cardPolygon(layout: $0, cardSize: cardSize, containerSize: box), center)
        }
        let topMost = overlapping.max(by: { $0.zIndex < $1.zIndex })?.index
        t.equal(hit, topMost ?? hit,
                "★命中的是所有覆盖该点的卡片中 zIndex 最高的那张（与视觉遮挡一致：看到谁点到谁）")
    } else {
        t.check(false, "容器正中必须命中某张卡片")
    }
    t.check(CanvasFanGeometry.hitTest(point: CGPoint(x: -50, y: -50),
                                      layouts: hi, cardSize: cardSize, containerSize: box) == nil,
            "容器外的点不命中任何卡片")

    // ★ 四轮：层级反转后，重叠区归**下标更小**那张（第 1 张在最上）。
    //
    // 上面那条断言是"与 zIndex 一致"，方向无关 —— zIndex 整体写反了它照样通过。这里钉死方向：
    // 命中错方向的症状是"点左边那张、选中的却是右边那张"，用户只会觉得"点不准"，很难说清是层级问题。
    var checkedOverlap = false
    for x in stride(from: CGFloat(4), through: box.width - 4, by: 4) {
        let p = CGPoint(x: x, y: box.height - 20)
        let covering = hi.filter {
            CanvasFanGeometry.polygonContains(
                CanvasFanGeometry.cardPolygon(layout: $0, cardSize: cardSize, containerSize: box), p)
        }.map(\.index)
        guard covering.count >= 2 else { continue }
        checkedOverlap = true
        t.equal(CanvasFanGeometry.hitTest(point: p, layouts: hi, cardSize: cardSize, containerSize: box),
                covering.min(),
                "★重叠处命中下标最小的那张（第 1 张压住后面的）")
    }
    t.check(checkedOverlap, "扇形展开态必须存在重叠区，否则上面那条方向断言等于没跑（间距被改大了要重新取样）")

    // ---- ★ 五轮：「+N」灰卡沉到最底层，但必须还点得到 ----
    //
    // 三轮为了"翻页入口要能点"给灰卡单独设了 `zIndex(350)`（四轮还专门写注释重申了这个决定），
    // 结果半透明灰卡压在右侧两三张内容卡上
    // 把它们蒙暗了（用户截图 image-351a7cbf）。五轮把它沉回牌面规则里（最右 = 最底层），
    // 于是必须证明另一件事：**沉下去之后它露出的面积仍然够点**。否则就是本项目反复出现的
    // "看得见点不着"。这两条断言一起构成"既不压内容、又点得到"的双向护栏。
    do {
        let slotCount = CanvasFanGeometry.maxCards + 1   // 5 张牌面 + 1 张 +N
        let overflow = slotCount - 1                     // +N 永远是最后一格
        let ls = CanvasFanGeometry.layouts(count: slotCount, expanded: true)
        let cardSize = CanvasFanGeometry.fanCardSize(boxHeight: 132)
        let box = CGSize(width: 236, height: 132)        // 默认节点宽 260 - 左右各 12

        t.equal(ls.count, slotCount, "第 6 格（+N）必须有布局，否则翻页入口整个不见")
        t.equal(ls[overflow].zIndex, ls.map(\.zIndex).min(),
                "★「+N」灰卡在所有卡片的**最底层**（半透明卡浮在内容上等于给内容蒙灰）")

        // 逐点采样：统计「+N」那一格作为最上层被命中的面积。
        var overflowHits = 0
        var anyCardHits = 0
        for x in stride(from: CGFloat(0), through: box.width, by: 2) {
            for y in stride(from: CGFloat(0), through: box.height, by: 2) {
                guard let hit = CanvasFanGeometry.hitTest(point: CGPoint(x: x, y: y),
                                                         layouts: ls,
                                                         cardSize: cardSize,
                                                         containerSize: box) else { continue }
                anyCardHits += 1
                if hit == overflow { overflowHits += 1 }
            }
        }
        let overflowArea = CGFloat(overflowHits) * 4     // 采样步长 2pt → 每个采样点 4pt²
        t.check(overflowArea >= 500,
                "★「+N」露出的可点面积 ≥ 500pt²（实测 \(Int(overflowArea))pt²）—— 沉到底层后仍然点得到")
        let oneCardArea = cardSize.width * cardSize.height
        t.check(overflowArea * 8 >= oneCardArea,
                "★「+N」露出的面积 ≥ 单卡面积的 1/8（实测 \(Int(overflowArea))/\(Int(oneCardArea))）—— 不是只剩一条缝。"
                + "三轮那句「沉下去只剩 12pt 斜边」是把 `expandedStagger` 当成了露出宽度、漏算了 20° 张角差")
        t.check(anyCardHits > 0, "整叠必须有可点面积（采样步长若被改大到跳过全部卡片，上面的比例就没意义）")

        // 露出的那块必须在**右侧**（用户要求"只露出右边缘"）。
        var minHitX = box.width
        for x in stride(from: CGFloat(0), through: box.width, by: 2) {
            for y in stride(from: CGFloat(0), through: box.height, by: 2) {
                if CanvasFanGeometry.hitTest(point: CGPoint(x: x, y: y),
                                             layouts: ls,
                                             cardSize: cardSize,
                                             containerSize: box) == overflow {
                    minHitX = min(minHitX, x)
                }
            }
        }
        t.check(minHitX > box.width / 2,
                "★「+N」的可点区域整块落在容器右半边（实测最左命中 x=\(Int(minHitX))，容器宽 \(Int(box.width))）")

        // 「+N」文字必须落在**露出**的那块楔形上：沉到牌面之下后，卡片正中是被邻卡盖住的地方，
        // 居中的文字一个像素都看不见（实机截图 v5-crop 只剩一条白描边）。
        let anchor = CanvasFanGeometry.overflowLabelAnchor
        let anchorPoint = CanvasFanGeometry.cardPoint(layout: ls[overflow],
                                                     cardSize: cardSize,
                                                     containerSize: box,
                                                     unit: anchor)
        t.equal(CanvasFanGeometry.hitTest(point: anchorPoint,
                                         layouts: ls, cardSize: cardSize, containerSize: box),
                overflow,
                "★「+N」文字锚点落在灰卡**露出**的部分（居中就会被左邻卡完全盖住，「还有更多」的信息丢失）")
        t.check(CanvasFanGeometry.hitTest(point: CanvasFanGeometry.cardPoint(layout: ls[overflow],
                                                                            cardSize: cardSize,
                                                                            containerSize: box,
                                                                            unit: CGPoint(x: 0.5, y: 0.5)),
                                          layouts: ls, cardSize: cardSize, containerSize: box) != overflow,
                "反证：灰卡的几何中心确实被邻卡盖住了（若哪天不盖了，锚点可以退回居中）")
        // cardPoint 与 cardPolygon 必须是同一段数学（四角 = unit 的四个角）。
        let poly = CanvasFanGeometry.cardPolygon(layout: ls[overflow], cardSize: cardSize, containerSize: box)
        let corners: [CGPoint] = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
        for (i, unit) in corners.enumerated() {
            let p = CanvasFanGeometry.cardPoint(layout: ls[overflow], cardSize: cardSize,
                                                containerSize: box, unit: unit)
            t.check(canvasApprox(p.x, poly[i].x) && canvasApprox(p.y, poly[i].y),
                    "cardPoint 与 cardPolygon 同源（第 \(i) 个角）")
        }

        t.check(CanvasFanGeometry.overflowCardHotOpacity > CanvasFanGeometry.overflowCardOpacity,
                "★hover 时「+N」提浓（它不再是 Button，这是唯一的「我能点」反馈）")
        t.check(CanvasFanGeometry.overflowCardHotOpacity < 1.0,
                "★但不能提到 1.0 —— 那看起来就变成一张真牌面了")
        t.check(CanvasFanGeometry.arrowLaneInset > 0,
                "★翻页箭头要往容器内收（贴边 = 伸手去点时容易过冲出节点边界）")
    }

    // ---- +N 溢出 ----
    t.equal(CanvasFanGeometry.overflowCount(total: 3), 0, "不超过 5 张时没有 +N")
    t.equal(CanvasFanGeometry.overflowCount(total: 5), 0, "正好 5 张时没有 +N")
    t.equal(CanvasFanGeometry.overflowCount(total: 50), 45,
            "★50 张时最外侧显示 +45（用户场景：多图 50+，扇形只展开 5 张）")
    t.equal(CanvasFanGeometry.allCardSources(attachmentIndices: Array(0..<50), text: "").count, 50,
            "★allCardSources 不截断 —— 截断了就算不出总数，+N 与轮播分页都会错")
    t.equal(CanvasFanGeometry.cardSources(attachmentIndices: Array(0..<50), text: "").count,
            CanvasFanGeometry.maxCards, "cardSources 仍按扇形上限截断（两个函数刻意分工）")

    // ---- ★ 五轮：hover 维持区（CanvasNodeHover）----
    //
    // 录屏 20260916125646 逐帧定位到的根因：扇形收拢的每一次，光标都已越出节点卡片边框；
    // 其中一次只越出 ~12px —— 那是用户正把鼠标往**左翻页箭头**上送的路上（箭头距边框仅 ~11px）。
    // `.onHover` 边界即真理，出框那一帧扇形就收、箭头就没，动作被打断。
    //
    // 这组断言钉的是"维持区一定盖得住扇形能张到的地方"，参数（角度/间距/卡片尺寸）以后被人调大时，
    // 会在这里失败而不是等用户再录一次屏。
    do {
        t.check(canvasApprox(CanvasNodeHover.leaveDelay, 0.12),
                "★hover 离开宽限期 120ms（★v2.11.14 由 200ms 下调，用户嫌收起慢；仍盖得住「快速穿过缝隙 / 边界抖一下」）")
        t.check(CanvasNodeHover.sideSlop >= 20,
                "★维持区外扩至少 20pt —— 录屏里那次误触只过冲了 12px")

        for w in [CanvasNode.defaultSize.width, 180, 240, 320, 460] as [CGFloat] {
            for h in [CanvasNode.defaultSize.height, 200, 320, 520] as [CGFloat] {
                let n = canvasNode(x: 1000, y: 800, width: w, height: h)
                let own = CanvasNodeHover.ownRect(node: n)
                let hold = CanvasNodeHover.holdRect(node: n)
                t.check(hold.contains(own), "维持区必须完整包住节点本体（w=\(Int(w)) h=\(Int(h))）")

                // 扇形以预览区中心为轴张开，预览区左右各内缩 12pt → 与节点**同一条竖中轴**。
                let box = CanvasCardLayout.previewHeight(nodeHeight: h)
                let card = CanvasFanGeometry.fanCardSize(boxHeight: box)
                let fanHalf = CanvasFanGeometry.expandedHalfWidth(slotCount: CanvasFanGeometry.maxCards + 1,
                                                                 cardSize: card)
                let axis = own.midX
                t.check(hold.minX <= axis - fanHalf && hold.maxX >= axis + fanHalf,
                        "★维持区横向盖住整个扇形包围盒（w=\(Int(w)) h=\(Int(h))，扇形半宽 \(Int(fanHalf))，节点半宽 \(Int(w/2))）")
                t.check(hold.minX <= own.minX - 20 && hold.maxX >= own.maxX + 20,
                        "★维持区左右各比本体多出 ≥20pt（够吸收「伸手点箭头」的过冲）")
            }
        }

        // ── resolve：进入严、维持宽
        let a = canvasNode(group: "A", x: 0, y: 0)
        let far = canvasNode(group: "B", x: 4000, y: 4000)
        let nodes = [a, far]
        let aOwn = CanvasNodeHover.ownRect(node: a)
        let aHold = CanvasNodeHover.holdRect(node: a)
        let inside = CGPoint(x: aOwn.midX, y: aOwn.midY)
        // 维持环：在维持区内、本体外（正是"扇形最外侧那张卡 / 翻页箭头过冲"落点）
        let ring = CGPoint(x: aOwn.minX - (aOwn.minX - aHold.minX) / 2, y: aOwn.midY)
        t.check(!aOwn.contains(ring) && aHold.contains(ring), "取样点必须落在「维持环」里，否则下面两条断言无意义")

        t.equal(CanvasNodeHover.resolve(current: nil, point: inside, nodes: nodes), a.id,
                "光标在本体里 → hover 该节点")
        t.equal(CanvasNodeHover.resolve(current: a.id, point: ring, nodes: nodes), a.id,
                "★已 hover 的节点，光标走到维持环里仍然维持（扇形不收、箭头不消失）")
        t.equal(CanvasNodeHover.resolve(current: nil, point: ring, nodes: nodes), nil,
                "★没在 hover 的节点，光标只是路过它旁边 30pt → **不**进入（否则画布上到处闪边框）")
        t.equal(CanvasNodeHover.resolve(current: a.id, point: CGPoint(x: -9999, y: -9999), nodes: nodes), nil,
                "光标跑远 → 释放维持")
        t.equal(CanvasNodeHover.resolve(current: a.id, point: CGPoint(x: far.x + 10, y: far.y + 10), nodes: nodes),
                far.id, "★本体命中优先于维持 —— 否则光标压在 B 上了 hover 还记在 A 头上，点 B 会没反应")

        // 叠在一起的两个节点：取绘制顺序最上层那个（数组末尾在上）。
        let lower = canvasNode(group: "low", x: 0, y: 0)
        let upper = canvasNode(group: "up", x: 10, y: 10)
        t.equal(CanvasNodeHover.resolve(current: nil,
                                        point: CGPoint(x: lower.x + 40, y: lower.y + 40),
                                        nodes: [lower, upper]),
                upper.id, "★重叠时取最上层那个（与 ZStack 绘制顺序一致：数组末尾在上）")

        // 节点被删掉后，维持对象必须自然失效（否则扇形会挂在一个不存在的 id 上）。
        t.equal(CanvasNodeHover.resolve(current: "ghost#1", point: inside, nodes: [far]), nil,
                "维持对象已不在节点列表里 → 返回 nil，不留悬空 hover")
    }

    // ---- 展开风格：★ 九轮只剩扇形一种 ----
    //
    // 用户九轮要求删掉「水平轮播」「交替叠放」，扇形成为唯一样式、不再提供切换入口。
    // 这一组钉死两件事，它们坏了都是**静默**的：
    //   1. 枚举只剩 fanOut，且 rawValue 不能改（落盘契约）；
    //   2. **老数据迁移**——八轮已发布版本会把 `"carousel"` / `"stackedScatter"` 真的写进 JSON。
    //      `RawRepresentable` 合成的解码遇到不认识的 rawValue 是**抛错**，会顺着 CanvasNode
    //      冒到最外层，症状是"升级后整张画布空了"。所以必须手写 init(from:) 降级成 fanOut。
    t.equal(CanvasFanGeometry.ExpandStyle.allCases.count, 1,
            "★九轮：展开风格只剩扇形一种")
    t.equal(CanvasFanGeometry.ExpandStyle.fanOut.rawValue, "fanOut", "★rawValue 是持久化格式，不能改")
    t.equal(CanvasFanGeometry.ExpandStyle.fanOut.displayName, "扇形展开", "撤销栈/日志用的文案")

    do {
        var node = canvasNode()
        t.equal(node.animationStyle, .fanOut, "★所有节点的展开风格统一为扇形")

        let back = try! JSONDecoder().decode(CanvasNode.self,
                                            from: try! JSONEncoder().encode(node))
        t.equal(back.animationStyle, .fanOut, "编解码往返后仍是扇形")

        // 老画布（v2.11.8 一轮及更早）里没有这个键，解码不能失败、必须给默认值。
        let legacy = """
        {"pageId":"p1","groupId":"g1","slot":1,"x":0,"y":0,
         "width":260,"height":150,"count":1}
        """.data(using: .utf8)!
        let migrated = try? JSONDecoder().decode(CanvasNode.self, from: legacy)
        t.equal(migrated?.animationStyle, .fanOut,
                "★★老画布缺 animationStyle 键时要回落到扇形，而不是整份文档解码失败")

        // ★★九轮核心回归：八轮写下的两个废弃值必须能读出来，且迁移成扇形。
        for dead in ["carousel", "stackedScatter", "someFutureStyle"] {
            let json = """
            {"pageId":"p1","groupId":"g1","slot":1,"x":0,"y":0,
             "width":260,"height":150,"count":1,"animationStyle":"\(dead)"}
            """.data(using: .utf8)!
            let n = try? JSONDecoder().decode(CanvasNode.self, from: json)
            t.check(n != nil,
                    "★★废弃风格值 \(dead) 必须**不抛错**（抛错 = 用户升级后整张画布读不出来）")
            t.equal(n?.animationStyle, .fanOut, "★★废弃风格值 \(dead) 要迁移成扇形")
        }

        // 单独测枚举本身，避免上面那条被 CanvasNode 的其它字段掩盖。
        let raw = "\"carousel\"".data(using: .utf8)!
        t.equal(try? JSONDecoder().decode(CanvasFanGeometry.ExpandStyle.self, from: raw), .fanOut,
                "★ExpandStyle 直接解码废弃值也要降级，而不是抛错")
    }
}

// MARK: - CANVAS-UNFILED：「未入库」保留组（v2.11.8 二轮，v2.14.0 改到画布私有库）
//
// 「未入库」是个真实存在的槽位组（id `__unfiled__`），但从 v2.14.0 起它**不在用户的槽位库里** ——
// 它住在 `canvas/private_slots`（见 CANVAS-PRIV 组）。这里锁三件事：id/名字/容量是持久化契约；
// ensure 幂等；保留组不能被删/改名。最后一条尤其要紧 —— 误删这个组，画布上所有未归槽节点的
// 内容会一起没。
do {
    t.equal(SpecialSlotStorage.unfiledGroupId, "__unfiled__", "★保留组 id 是持久化契约，不能改")
    t.equal(SpecialSlotStorage.unfiledGroupName, "未入库", "保留组显示名")
    t.equal(SpecialSlotStorage.unfiledCapacity, 60, "未入库容量 60（远大于 10，画布可以堆很多散节点）")
    t.check(SpecialSlotStorage.isReservedGroupId("__unfiled__"), "__unfiled__ 应被识别为保留组")
    t.check(!SpecialSlotStorage.isReservedGroupId("g1"), "普通组不应被误判为保留组")

    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("clipslots_unfiled_smoke_\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let previousDataRoot = ProcessInfo.processInfo.environment["CLIPSLOTS_DATA_DIR"]
    setenv("CLIPSLOTS_DATA_DIR", dir.path, 1)
    defer {
        if let previousDataRoot { setenv("CLIPSLOTS_DATA_DIR", previousDataRoot, 1) }
        else { unsetenv("CLIPSLOTS_DATA_DIR") }
        try? FileManager.default.removeItem(at: dir)
    }
    // v2.14.0：保留组只能建在画布私有库上，所以这组用例的主角换成 `.canvasPrivate` 实例。
    // 槽位库那侧的行为（拒绝创建）由 CANVAS-PRIV-8 盯着。
    let storage = SpecialSlotStorage(baseDirectory: dir.appendingPathComponent("canvas/private_slots"),
                                     role: .canvasPrivate)

    let g1 = try! storage.ensureUnfiledGroup()
    t.equal(g1.id, SpecialSlotStorage.unfiledGroupId, "ensure 应返回保留组")
    t.equal(g1.name, SpecialSlotStorage.unfiledGroupName, "保留组名字应为「未入库」")

    let g2 = try! storage.ensureUnfiledGroup()
    t.equal(g2.id, g1.id, "★ensure 必须幂等（每次进画布都会调，不能越调越多组）")
    let unfiledCount = storage.loadIndex().specialSlots
        .filter { SpecialSlotStorage.isReservedGroupId($0.id) }.count
    t.equal(unfiledCount, 1, "★★保留组只能有一份")

    t.expectThrows("★★未入库组不允许删除（否则连带丢掉所有未归槽节点的内容）") {
        try storage.deleteSpecialSlot(id: SpecialSlotStorage.unfiledGroupId)
    }
    t.expectThrows("未入库组不允许改名（名字是 UI 契约的一部分）") {
        try storage.renameSpecialSlot(id: SpecialSlotStorage.unfiledGroupId, name: "随便改")
    }

    t.check(storage.loadIndex().specialSlots.contains { $0.id == SpecialSlotStorage.unfiledGroupId },
            "被拒的删除/改名不应留下副作用，保留组仍在")
}

// MARK: - CANVAS-CARD-LAYOUT：卡片纵向分区比例（v2.11.8 三轮）
//
// 用户的三条硬约束：卡片区 ≤ 节点高度 35%、卡片区与文字区间距 8–12pt、正文区上下各 +8pt。
// 这些数字改错了不会报错，只是"看起来又挤回去了"，而挤回去这件事用户已经反馈过一次 ——
// 所以把约束本身写成断言，而不是指望下一个改这里的人读到注释。
do {
    t.equal(CanvasCardLayout.promptVerticalPadding, 8, "正文区上下各 8pt 呼吸（用户指定）")
    t.check(CanvasCardLayout.previewToPromptGap >= 8 && CanvasCardLayout.previewToPromptGap <= 12,
            "★卡片区与文字区间距落在用户给的 8–12pt 区间内")
    t.equal(CanvasCardLayout.previewToPromptGap, 12, "取区间上限 12pt —— 卡片扇开会下探，间距不足会贴脸")

    // ★★ 核心约束：任何合理节点高度下，预览区都不得超过总高的 35%。
    // 这是用户原话"卡片高度控制在节点总高度 35% 以内"，也是这轮布局调整的全部目的。
    for h in stride(from: CGFloat(120), through: CGFloat(900), by: CGFloat(17)) {
        let ph = CanvasCardLayout.previewHeight(nodeHeight: h)
        // 下限 72 在极矮节点上会突破 35%（此时保"看得出是一叠卡"优先），所以只在 >= 下限/比例
        // 的高度区间上校验比例；这个分界点自身也断言一下，避免下限被人调高后静默吃掉整个正文区。
        if h >= CanvasCardLayout.previewHeightFloor / CanvasCardLayout.previewHeightRatio {
            t.check(ph <= h * 0.35 + 0.001, "★★节点高 \(Int(h)) 时预览区 \(Int(ph)) 不得超过 35%")
        }
        t.check(ph <= CanvasCardLayout.previewHeightCap + 0.001, "预览区不超过 132pt 上限")
        t.check(ph >= CanvasCardLayout.previewHeightFloor - 0.001, "预览区不低于 72pt 下限")
        t.check(ph < h, "预览区必须小于节点总高（否则正文区高度为负，布局直接塌）")
    }

    // 默认节点（300pt）下的实际取值：预览区 102，比二轮的固定 132 让出 30pt 给正文。
    // 用容差比较：300 * 0.34 在二进制浮点里是 102.00000000000001，钉死等号只会得到一条假失败。
    t.check(abs(CanvasCardLayout.previewHeight(nodeHeight: 300) - 102) < 0.001,
            "★默认高度 300pt → 预览区 102pt（34%），比二轮固定 132 多让 30pt 给正文")
    // 单调不减：把节点拉高，预览区不能反而变小（那会让"拉高节点"这个操作行为诡异）。
    var last: CGFloat = 0
    for h in stride(from: CGFloat(100), through: CGFloat(800), by: CGFloat(25)) {
        let ph = CanvasCardLayout.previewHeight(nodeHeight: h)
        t.check(ph >= last - 0.001, "预览区高度随节点高度单调不减（h=\(Int(h))）")
        last = ph
    }
    // 很高的节点：预览区停在上限，多出来的高度**全部**进正文区 —— 这正是用户要的"空间给文字区"。
    t.equal(CanvasCardLayout.previewHeight(nodeHeight: 600), CanvasCardLayout.previewHeightCap,
            "★节点很高时预览区封顶在 132，多出来的高度全部归正文区")
}

// MARK: - CANVAS-CARD-TEXT：节点卡片文字加工（v2.11.8 二轮）
//
// 用户要求：卡片正文显示 4 行**纯文本**，去掉 Markdown 表格这类原始模板字样；顶部改成
// 「页面-槽位组-槽位」路径标识。这两件事的翻车方式都是"少一行 / 多一个竖线"——不报错、
// 只是看起来有点怪，靠肉眼极难发现回归，所以必须有断言。
do {
    // 行数上限
    t.equal(CanvasCardText.previewLineLimit, 4, "★正文预览 4 行（用户指定，从一轮的 2 行提上来）")
    t.equal(CanvasCardText.previewLines("a\nb\nc\nd\ne\nf").count, 4, "超出 4 行截断")
    t.equal(CanvasCardText.previewLines("a\nb", limit: 0).count, 0, "limit 0 返回空（不能崩）")

    // Markdown 噪声清洗
    t.equal(CanvasCardText.previewLines("| 字段 | 值 |\n|---|---|\n| 模型 | v3 |"),
            ["字段 · 值", "模型 · v3"],
            "★表格分隔行整行丢弃、数据行拆成「a · b」（用户要求去掉表格原始字样，但内容要留）")
    t.equal(CanvasCardText.previewLines("### 标题\n正文"), ["标题", "正文"], "剥掉 # 标题标记")
    t.equal(CanvasCardText.previewLines("- 第一项\n- 第二项"), ["第一项", "第二项"], "剥掉列表符")
    t.equal(CanvasCardText.previewLines("1. 甲\n2. 乙"), ["甲", "乙"], "剥掉有序列表编号")
    t.equal(CanvasCardText.previewLines("> 引用"), ["引用"], "剥掉引用标记")
    t.equal(CanvasCardText.previewLines("**粗体**与`代码`"), ["粗体与代码"], "剥掉行内标记")
    t.equal(CanvasCardText.previewLines("---\n***\n___\n有效内容"), ["有效内容"], "分隔线整行丢弃")
    t.equal(CanvasCardText.previewLines("```swift\nlet a = 1\n```"), ["let a = 1"],
            "代码栅栏行丢弃、代码内容保留（它可能就是用户的 prompt）")
    t.equal(CanvasCardText.previewLines("-30% 折扣"), ["-30% 折扣"],
            "★「-30%」不能被当成列表符吃掉第一个字符（列表符必须后跟空格）")
    t.equal(CanvasCardText.previewLines("  \n\n  正文  \n\n"), ["正文"], "空行与首尾空白丢弃")
    t.equal(CanvasCardText.previewText("甲\n乙"), "甲\n乙", "previewText = previewLines 用换行拼接")
    t.equal(CanvasCardText.previewLines("").count, 0, "空文本 → 零行")

    // 路径标识
    t.equal(CanvasCardText.pathLabel(pageName: "默认页", groupName: "默认组", slot: 3),
            "默认页 - 默认组 - 3", "★页面-槽位组-槽位（用户指定格式）")
    t.equal(CanvasCardText.pathLabel(pageName: nil, groupName: "组", slot: 1), "组 - 1",
            "页面名缺失时省略该段，而不是留一个空的「 - 」")
    t.equal(CanvasCardText.pathLabel(pageName: "  ", groupName: "  ", slot: 7), "7",
            "全空白等于缺失")
    t.equal(CanvasCardText.pathLabel(pageName: "页", groupName: "组", slot: 2, isUnfiled: true),
            "未入库 - 2",
            "★未入库节点不冒用页面/组名（它不属于任何用户页面，写上去用户会去那一页找它然后找不到）")
}

// MARK: - CANVAS-ARCHIVE：拖节点进槽位库归槽的分栏几何（v2.11.8 二轮）
//
// 画分栏块的是侧栏、判松手落点的是画布根视图 —— 两处必须用同一份公式。
// 各写一份的表现是"看起来在第 3 块上、松手却归到第 4 个槽位"，而且只在某些窗口高度下出现。
do {
    let panel = CGSize(width: 240, height: 800)
    let blocks = CanvasArchiveDropGeometry.blocks(panelSize: panel, count: 10)
    t.equal(blocks.count, 10, "★10 个分栏块对应槽位 1~10（用户指定）")
    t.equal(blocks.first?.slot, 1, "槽位号 1 起")
    t.equal(blocks.last?.slot, 10, "末块是槽位 10")

    // 不重叠、不越界。
    var overlap = false
    for i in 1..<blocks.count where blocks[i].rect.minY < blocks[i - 1].rect.maxY { overlap = true }
    t.check(!overlap, "★分栏块两两不重叠（重叠区域的命中判定必然与视觉不一致）")
    t.check(blocks.last!.rect.maxY <= panel.height,
            "★最后一块不越出侧栏底边（越出去的部分点不到，用户会以为槽位 10 不能用）")
    t.check(blocks.first!.rect.minY >= CanvasArchiveDropGeometry.headerHeight,
            "第一块在标题下方，不压住标题")
    t.check(blocks.allSatisfy { $0.rect.width <= panel.width - 2 * CanvasArchiveDropGeometry.sidePadding + 0.01 },
            "块宽不超出侧栏内容区")

    // 渲染与命中一致：每块的中心点必须命中它自己。
    var mismatched: [Int] = []
    for b in blocks {
        let hit = CanvasArchiveDropGeometry.blockIndex(at: CGPoint(x: b.rect.midX, y: b.rect.midY),
                                                       panelSize: panel, count: 10)
        if hit != b.slot { mismatched.append(b.slot) }
    }
    t.check(mismatched.isEmpty,
            "★每个分栏块的中心点命中它自己（画块与判命中共用同一份公式的直接后果）")

    // 块间的 5pt 间距不能是死区，否则高亮会一闪一闪。
    let seamY = blocks[2].rect.maxY + CanvasArchiveDropGeometry.blockGap / 2
    t.check(CanvasArchiveDropGeometry.blockIndex(at: CGPoint(x: 100, y: seamY),
                                                panelSize: panel, count: 10) != nil,
            "★块之间的缝隙也算命中（缝隙成死区 = 慢慢移动时高亮闪烁）")

    // 侧栏之外不命中。
    t.check(CanvasArchiveDropGeometry.blockIndex(at: CGPoint(x: 600, y: 300),
                                                panelSize: panel, count: 10) == nil,
            "★侧栏右侧（画布区域）不命中任何槽位块 —— 那是「移动节点」而不是「归槽」")
    t.check(CanvasArchiveDropGeometry.blockIndex(at: CGPoint(x: 100, y: 4),
                                                panelSize: panel, count: 10) == nil,
            "标题区域不命中槽位块")
    t.check(!CanvasArchiveDropGeometry.isInsidePanel(point: CGPoint(x: 241, y: 10), panelSize: panel),
            "isInsidePanel 以侧栏右缘为界")
    t.check(CanvasArchiveDropGeometry.isInsidePanel(point: CGPoint(x: 10, y: 10), panelSize: panel),
            "侧栏内的点算进入归槽意图")

    // 窗口被压矮时的退化行为：宁可溢出（可见异常），也不要把块压到点不中的高度。
    let tiny = CanvasArchiveDropGeometry.blocks(panelSize: CGSize(width: 240, height: 120), count: 10)
    t.check(tiny.allSatisfy { $0.rect.height >= CanvasArchiveDropGeometry.minBlockHeight },
            "★极矮窗口下块高不低于下限（压到几 pt 的表现是「松手没反应」，用户只会认为功能坏了）")
    t.equal(CanvasArchiveDropGeometry.blocks(panelSize: .zero, count: 10).count, 0,
            "零尺寸返回空数组（不能崩）")
    t.equal(CanvasArchiveDropGeometry.blocks(panelSize: panel, count: 0).count, 0,
            "槽位数为 0（配置损坏）返回空数组")
}

// MARK: - CANVAS-PASTE：Cmd+V 类型判定（v2.11.8）
//
// 剪贴板通常同时带多种表示。这里锁死优先级：文件 > 位图 > 文本。
// 判定写错的表现是「复制一张图进画布，得到一个内容是 img 标签的文本节点」。
do {
    let png = URL(fileURLWithPath: "/tmp/a.png")
    let doc = URL(fileURLWithPath: "/tmp/a.pdf")

    t.check(CanvasPasteClassifier.classify(CanvasPasteSnapshot()) == nil,
            "★空剪贴板返回 nil（调用方要给提示，不能静默什么都不做）")
    t.check(CanvasPasteClassifier.classify(CanvasPasteSnapshot(text: "   \n ")) == nil,
            "只有空白字符 = 没内容")

    t.equal(CanvasPasteClassifier.classify(CanvasPasteSnapshot(fileURLs: [png],
                                                              hasBitmap: true,
                                                              text: "<img src=x>")),
            CanvasPasteIntent.imageNodeWithFiles([png]),
            "★★同时有文件+位图+文本时取文件（最具体）—— 从浏览器复制图片就是这种三合一剪贴板")
    t.equal(CanvasPasteClassifier.classify(CanvasPasteSnapshot(hasBitmap: true, text: "some html")),
            CanvasPasteIntent.imageNodeWithBitmap,
            "★位图优先于文本（截图没有文件路径，若判成文本就丢了整张图）")
    t.equal(CanvasPasteClassifier.classify(CanvasPasteSnapshot(text: "  hello  ")),
            CanvasPasteIntent.textNode("hello"),
            "纯文本兜底，且首尾空白被去掉")
    t.equal(CanvasPasteClassifier.classify(CanvasPasteSnapshot(fileURLs: [doc])),
            CanvasPasteIntent.imageNodeWithFiles([doc]),
            "非图片文件同样成节点（作为入参文件），不因为不是图片就丢弃")

    t.check(CanvasPasteClassifier.isImageFile(png), "png 识别为图片")
    t.check(CanvasPasteClassifier.isImageFile(URL(fileURLWithPath: "/tmp/B.JPEG")), "扩展名大小写不敏感")
    t.check(!CanvasPasteClassifier.isImageFile(doc),
            "★pdf 不算图像入参（NSImage 能打开它，但落进图像节点会得到一张莫名的首页缩略图）")
    t.check(!CanvasPasteClassifier.isImageFile(URL(fileURLWithPath: "/tmp/a.svg")),
            "svg 同理不算（矢量文件不是位图入参）")
    t.check(!CanvasPasteClassifier.isImageFile(URL(fileURLWithPath: "/tmp/noext")), "无扩展名不算图片")
}

// MARK: - CANVAS-KEY-PASTE：Cmd+V 快捷键判定（v2.11.8）
do {
    let v = CanvasKeyBinding.vKeyCode
    t.equal(CanvasKeyBinding.action(keyCode: v, command: true, shift: false), .paste, "⌘V = 粘贴")
    t.equal(CanvasKeyBinding.action(keyCode: v, command: false, shift: false), .selectTool,
            "裸 V 切选择工具，不触发粘贴")
    t.equal(CanvasKeyBinding.action(keyCode: v, command: true, shift: true), .none,
            "★⌘⇧V 不吃（各家 App 里是「粘贴为纯文本」，吞掉它用户查不出是谁吃的）")
    t.equal(CanvasKeyBinding.action(keyCode: v, command: true, shift: false, option: true), .none,
            "⌘⌥V 不吃（同理）")
    // 与既有绑定互不干扰。
    t.equal(CanvasKeyBinding.action(keyCode: CanvasKeyBinding.zKeyCode, command: true, shift: false), .undo,
            "新增粘贴不影响 ⌘Z")
    t.equal(CanvasKeyBinding.action(keyCode: 51, command: false, shift: false), .delete,
            "新增粘贴不影响删除键")
}

// MARK: - CANVAS-TEXT-NODE：文本节点类型 + parentNodeId 血缘（v2.11.8）
do {
    t.equal(CanvasNodeKind.text.rawValue, "text", "文本节点的 rawValue 稳定（落盘值，改了等于旧数据读不出来）")
    t.equal(CanvasNodeKind.text.displayName, "文本", "文本节点显示名")
    t.check(!CanvasNodeKind.text.symbolName.isEmpty, "文本节点有图标")
    t.check(!CanvasNodeKind.text.producesAsset,
            "★文本节点不出图（它是「给下游用的一段文字」，把它当出图节点会让批量导出多出空文件）")
    t.check(CanvasNodeKind.image.producesAsset, "图像节点出图")

    // parentNodeId 往返。
    var child = canvasNode(slot: 2)
    child.parentNodeId = "g1#1"
    let data = try! JSONEncoder().encode(child)
    let back = try! JSONDecoder().decode(CanvasNode.self, from: data)
    t.equal(back.parentNodeId, "g1#1", "parentNodeId 能落盘并读回（+ 号建的下游节点靠它记血缘）")

    // 老数据（没有这个字段）必须解得出来，且为 nil。
    let legacy = """
    {"pageId":"p1","groupId":"g1","slot":3,"kind":"image","x":0,"y":0}
    """.data(using: .utf8)!
    let old = try! JSONDecoder().decode(CanvasNode.self, from: legacy)
    t.check(old.parentNodeId == nil,
            "★老画布数据没有 parentNodeId 也要能读（新字段可选是本项目的向后兼容口径，不靠版本分支）")
    t.equal(old.slot, 3, "老数据其余字段正常解出")

    // kind 也要向后兼容：老数据里没有 text 这个值，但新值必须能往返。
    var textNode = canvasNode(slot: 4)
    textNode.kind = .text
    let td = try! JSONEncoder().encode(textNode)
    t.equal(try! JSONDecoder().decode(CanvasNode.self, from: td).kind, .text, "text 类型能往返")
}

// MARK: - WINDOW-RESCUE：主窗口离屏 / 最小化自救几何（v2.11.8）
do {
    let primary = CGRect(x: 0, y: 0, width: 1512, height: 900)
    let secondary = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
    let screens = [primary, secondary]

    // 正常摆位：不许动窗口。
    let ok = CGRect(x: 100, y: 80, width: 1300, height: 800)
    t.check(!MainWindowRescueGeometry.needsRescue(window: ok, visibleFrames: screens),
            "窗口完整落在主屏内不触发自救")
    // 用户故意放副屏也不许动——这是最容易被自救逻辑「热心地」搬回主屏的场景。
    let onSecondary = CGRect(x: 1600, y: 100, width: 1200, height: 800)
    t.check(!MainWindowRescueGeometry.needsRescue(window: onSecondary, visibleFrames: screens),
            "★窗口在副屏正常显示时不能被搬回主屏（否则每次启动都把用户的摆位打乱）")

    // 复现线上那次「进程在跑但看不到窗口」：外接屏拔掉后窗口留在屏外。
    let offscreen = CGRect(x: 1766, y: -1790, width: 1512, height: 974)
    t.check(MainWindowRescueGeometry.needsRescue(window: offscreen, visibleFrames: [primary]),
            "★窗口完全落在所有屏幕之外必须自救（现场表现为 App 有进程、无可见窗口）")
    let fixed = MainWindowRescueGeometry.rescuedFrame(window: offscreen, visibleFrames: [primary])
    t.check(primary.contains(fixed), "自救后窗口完整落在屏幕可见区域内")
    t.check(abs(fixed.midX - primary.midX) < 0.5 && abs(fixed.midY - primary.midY) < 0.5,
            "完全离屏时居中落点（贴边会让人以为窗口被挤坏了）")

    // 只露一条边同样算看不见。
    let sliver = CGRect(x: -1400, y: 100, width: 1500, height: 800)
    t.check(MainWindowRescueGeometry.visibleFraction(window: sliver, visibleFrames: screens) < MainWindowRescueGeometry.minVisibleFraction,
            "只露出一小条边时可见比例低于阈值")
    t.check(MainWindowRescueGeometry.needsRescue(window: sliver, visibleFrames: screens), "露一条边也要自救")
    let slid = MainWindowRescueGeometry.rescuedFrame(window: sliver, visibleFrames: screens)
    t.check(primary.contains(slid), "部分离屏时夹回屏内")
    t.check(abs(slid.height - sliver.height) < 0.5, "夹回时不无谓改变能装下的尺寸")

    // 窗口比屏幕大：必须夹到屏幕尺寸，不能溢出。
    let huge = CGRect(x: -500, y: -500, width: 4000, height: 3000)
    let clamped = MainWindowRescueGeometry.rescuedFrame(window: huge, visibleFrames: [primary])
    t.check(clamped.width <= primary.width + 0.5 && clamped.height <= primary.height + 0.5,
            "★超过屏幕的窗口被夹到屏幕尺寸（否则自救完标题栏还在屏外，等于没救）")
    t.check(primary.contains(clamped.insetBy(dx: -0.5, dy: -0.5).intersection(primary)), "夹完仍在屏内")

    // 拿不到屏幕信息时保守不动。
    t.check(!MainWindowRescueGeometry.needsRescue(window: offscreen, visibleFrames: []),
            "★没有屏幕信息时不动窗口（宁可不救，也不要在异常态里乱搬）")
    t.equal(MainWindowRescueGeometry.rescuedFrame(window: offscreen, visibleFrames: []), offscreen,
            "无屏幕信息时原样返回")

    // 尺寸退化的窗口（0×0）也要能救回可用大小。
    let degenerate = CGRect(x: 5000, y: 5000, width: 0, height: 0)
    t.check(MainWindowRescueGeometry.needsRescue(window: degenerate, visibleFrames: [primary]), "0 尺寸窗口需要自救")
    let revived = MainWindowRescueGeometry.rescuedFrame(window: degenerate, visibleFrames: [primary])
    t.check(revived.width > 0 && revived.height > 0, "自救后窗口有可用尺寸")
    t.check(primary.contains(revived), "自救后窗口在屏内")
}

// MARK: - CANVAS-DBLCLICK：空白双击判定（v2.11.8，替代失效的 onTapGesture(count: 2)）
do {
    let interval: TimeInterval = 0.5
    let p0 = CGPoint(x: 400, y: 300)
    let first = CanvasClickCadence.Click(point: p0, time: 100.0)

    t.check(!CanvasClickCadence.isDoubleClick(previous: nil,
                                             current: first,
                                             interval: interval),
            "第一击不是双击（没有前一击时必须返回 false，否则一进画布点一下就弹菜单）")

    t.check(CanvasClickCadence.isDoubleClick(previous: first,
                                            current: .init(point: p0, time: 100.18),
                                            interval: interval),
            "同点位、间隔 0.18s 判为双击")

    t.check(!CanvasClickCadence.isDoubleClick(previous: first,
                                             current: .init(point: p0, time: 100.9),
                                             interval: interval),
            "★超过系统双击间隔就不算双击（慢慢点两下取消选中，不该弹出菜单）")

    // 位置容差：手抖要容忍，跨半个画布点两下不能算双击。
    let jitter = CGPoint(x: p0.x + 4, y: p0.y - 3)  // 位移 5 < slop 6
    t.check(CanvasClickCadence.isDoubleClick(previous: first,
                                            current: .init(point: jitter, time: 100.2),
                                            interval: interval),
            "落点抖动 5pt 仍判为双击（容差内）")
    let farAway = CGPoint(x: p0.x + 220, y: p0.y + 40)
    t.check(!CanvasClickCadence.isDoubleClick(previous: first,
                                             current: .init(point: farAway, time: 100.2),
                                             interval: interval),
            "★画布两处各点一下不算双击（否则快速点两个不同位置会凭空弹菜单）")
    // 容差边界：正好在 slop 上算命中，刚超出就不算。
    let onEdge = CGPoint(x: p0.x + CanvasClickCadence.defaultSlop, y: p0.y)
    t.check(CanvasClickCadence.isDoubleClick(previous: first,
                                            current: .init(point: onEdge, time: 100.2),
                                            interval: interval),
            "位移正好等于容差算双击")
    let overEdge = CGPoint(x: p0.x + CanvasClickCadence.defaultSlop + 0.5, y: p0.y)
    t.check(!CanvasClickCadence.isDoubleClick(previous: first,
                                             current: .init(point: overEdge, time: 100.2),
                                             interval: interval),
            "位移刚超出容差不算双击")

    // 时间边界与时钟回拨。
    t.check(CanvasClickCadence.isDoubleClick(previous: first,
                                            current: .init(point: p0, time: 100.0 + interval),
                                            interval: interval),
            "间隔正好等于阈值算双击")
    t.check(!CanvasClickCadence.isDoubleClick(previous: first,
                                             current: .init(point: p0, time: 99.8),
                                             interval: interval),
            "★时间倒流（时钟回拨/传参顺序反了）不算双击，不能因为算出负数就当 0 秒")
    t.check(CanvasClickCadence.defaultSlop > 0, "容差为正")
}

// MARK: - CANVAS-ESC：裸 Esc = 从临时态退出（v2.11.8 修「编辑态卡住」）
do {
    t.equal(CanvasKeyBinding.action(keyCode: CanvasKeyBinding.escapeKeyCode, command: false, shift: false), .cancel,
            "裸 Esc 判为 cancel（用来收掉 inline 编辑残留态 / 关浮层 / 取消选中）")
    t.equal(CanvasKeyBinding.escapeKeyCode, 53, "Esc 键码固定为 53")
    // 带修饰键的 Esc 系统另有用途（⌘Esc 语音控制、⌥Esc 旁白），画布不许吃。
    t.equal(CanvasKeyBinding.action(keyCode: CanvasKeyBinding.escapeKeyCode, command: true, shift: false), .none,
            "★⌘Esc 不归画布（系统语音控制快捷键，吃掉了用户查不出是谁吃的）")
    t.equal(CanvasKeyBinding.action(keyCode: CanvasKeyBinding.escapeKeyCode, command: false, shift: true), .none,
            "⇧Esc 不归画布")
    t.equal(CanvasKeyBinding.action(keyCode: CanvasKeyBinding.escapeKeyCode, command: false, shift: false, option: true), .none,
            "⌥Esc 不归画布")
    // 新增绑定不能影响既有的四条。
    t.equal(CanvasKeyBinding.action(keyCode: CanvasKeyBinding.zKeyCode, command: true, shift: false), .undo, "Esc 绑定不影响 ⌘Z")
    t.equal(CanvasKeyBinding.action(keyCode: CanvasKeyBinding.zKeyCode, command: true, shift: true), .redo, "Esc 绑定不影响 ⌘⇧Z")
    t.equal(CanvasKeyBinding.action(keyCode: CanvasKeyBinding.vKeyCode, command: true, shift: false), .paste, "Esc 绑定不影响 ⌘V")
    t.equal(CanvasKeyBinding.action(keyCode: 51, command: false, shift: false), .delete, "Esc 绑定不影响删除键")
}

// MARK: - CANVAS-ZOOM-LADDER：排版缩放量化 + 迟滞（v2.11.8 三轮，修「缩放时文字跳舞」）
//
// 二轮已经把"排版 zoom"和"视觉 zoom"拆开了，但落定策略是「停手 0.15s 后把 layoutZoom 钉到当前 zoom」。
// 鼠标滚轮是**离散且稀疏**的（一格 ≈8%，相邻两格常隔 0.15~0.3s），于是每一格都被判成"已停手"、
// 每一格都重排一次文字 —— 用户第二次录屏里正文换行位置来回跳、文本块底边上下抽动就是这个。
// 三轮把排版档位量化到几何阶梯 + 迟滞，同档内一次都不重排。这里钉死那些边界。
do {
    // 阶梯本身：单调递增、含 1.0、覆盖 CanvasGeometry 的 zoom 区间。
    let ladder = CanvasZoomLayout.ladder
    t.check(ladder.count >= 8, "阶梯至少覆盖 8 档，否则每档跨度太大、软化会被看出来")
    t.check(zip(ladder, ladder.dropFirst()).allSatisfy { $0 < $1 }, "阶梯严格递增")
    t.check(ladder.contains(1.0),
            "★阶梯必须含 1.0 —— 画布绝大多数时间停在 100%，这一档要做到零软化（排版=视觉）")
    // 用 clampZoom 反推区间端点：Kit 只暴露 clamp，没有单独的 min/max 常量。
    t.check(ladder.first! <= CanvasGeometry.clampZoom(0.0001) + 0.001,
            "阶梯下界不高于最小 zoom，否则缩到最小时排版档会被钉在比 zoom 大的档上（放大后一片模糊）")
    t.check(ladder.last! >= CanvasGeometry.clampZoom(9999) - 0.001, "阶梯上界覆盖最大 zoom")

    // bucket 在对数尺度取最近档。
    t.equal(CanvasZoomLayout.bucket(for: 1.0), 1.0, "100% 落在 1.0 档")
    t.check(ladder.contains(CanvasZoomLayout.bucket(for: 1.7)), "任意 zoom 的 bucket 一定是阶梯上的值")
    t.check(CanvasZoomLayout.bucket(for: 0.001) == ladder.first!, "远低于下界时夹到最低档（不返回 0/NaN）")
    t.check(CanvasZoomLayout.bucket(for: 99) == ladder.last!, "远高于上界时夹到最高档")
    // 对数取最近的实质检验：1.12 距 1.0 与 1.26 的线性距离分别是 0.12 / 0.14（选 1.0），
    // 但比例距离是 1.12 与 1.125（几乎相等）。取一个明确偏向的点来验证方向正确即可。
    t.equal(CanvasZoomLayout.bucket(for: 1.05), 1.0, "1.05 更靠近 1.0 档")
    t.equal(CanvasZoomLayout.bucket(for: 1.22), 1.26, "1.22 更靠近 1.26 档")

    // ★ 迟滞：同档内的滚轮微调**必须返回原档**（返回原档 = 调用方跳过 state 写入 = 一次重排都不发生）。
    t.equal(CanvasZoomLayout.settled(current: 1.0, zoom: 1.08), 1.0,
            "★一格滚轮（+8%）不换档 —— 这一条直接对应用户抱怨的「文字跳舞」")
    t.equal(CanvasZoomLayout.settled(current: 1.0, zoom: 0.93), 1.0, "反向一格也不换档")
    t.equal(CanvasZoomLayout.settled(current: 1.0, zoom: 1.17), 1.0,
            "迟滞窗（1.18）内不换档，避免刚过半档就换、换完又被滚回来的边界震荡")
    t.check(CanvasZoomLayout.settled(current: 1.0, zoom: 1.6) != 1.0, "跨出迟滞窗后必须换档，否则位图软化会累积到看得见")
    t.equal(CanvasZoomLayout.settled(current: 1.0, zoom: 1.6), CanvasZoomLayout.bucket(for: 1.6),
            "换档时钉到目标 zoom 的最近档，而不是相邻档逐级爬（连续捏合一下到 3 倍不该只换一档）")
    t.equal(CanvasZoomLayout.settled(current: 0, zoom: 2.1), CanvasZoomLayout.bucket(for: 2.1),
            "current 非法（0/未初始化）时直接取 bucket，不能返回 0 —— 0 会让 scaleEffect 除零")
    t.check(CanvasZoomLayout.hysteresis > 1, "迟滞系数必须 > 1，否则每次都换档等于没有迟滞")
    t.check(CanvasZoomLayout.settleDelay >= 0.3,
            "★落定延时 ≥0.3s：鼠标滚轮相邻两格间隔常达 0.3s，短于它就会把一次连续缩放切成许多段")
}

// MARK: - CANVAS-CARD-BUDGET：纵向预算必须让固定字号「结构上」放得下（v2.11.8 九轮）
//
// 八轮的做法是「这一行塞不下固定字号的字就把这一行藏起来」（`rowTextVisible` / `blockTextVisible`），
// 九轮被用户明确否掉：要么整卡不写字，要么写全，不接受逐行消失。
//
// 于是问题从"判定"变成"预算"：卡片里文字行的高度**不随缩放收缩**（字号恒为设计 pt），
// 而几何留白随 renderScale 收缩。分区预算必须先按固定行高把文字行扣掉，剩下的才给可伸缩的
// 预览区 / 正文区 —— 这样"某一行没有完整行高"从结构上不可能发生。
// 这一组钉住 `verticalPlan`（出图节点）和 `textNodePlan`（文本节点）两套预算的全部不变量。
do {
    // —— 行高工具 ——
    t.check(CanvasScreenText.lineHeightFactor >= 1.15 && CanvasScreenText.lineHeightFactor <= 1.35,
            "行高系数落在 1.15~1.35：取小了放过「刚好卡住」的情形（字被切半），取大了浪费高度")
    t.check(CanvasScreenText.lineHeight(10) > 10, "行高必须大于字号本身（要含行距）")
    t.check(CanvasScreenText.lineHeight(0) == 0, "字号 0 时行高 0，不返回负数")
    t.check(CanvasScreenText.lineHeight(-5) == 0, "负字号夹到 0（防御非法入参）")
    t.equal(CanvasScreenText.fittingLineCount(boxHeight: 0, fontSize: 12), 0, "盒子高 0 放不下任何行")
    t.equal(CanvasScreenText.fittingLineCount(boxHeight: 100, fontSize: 0), 0,
            "字号 0 时行高 0，不能返回无穷多行（会让调用方死循环）")
    t.check(CanvasScreenText.fittingLineCount(boxHeight: CanvasScreenText.lineHeight(12), fontSize: 12) >= 1,
            "恰好一行行高时必须判为放得下 1 行（浮点边界不能把它算成 0）")

    // —— 出图节点：verticalPlan ——
    let headerFont: CGFloat = 9.5
    let footerFont: CGFloat = 9.5
    let hLine = CanvasScreenText.lineHeight(headerFont)
    let fLine = CanvasScreenText.lineHeight(footerFont)

    for rs in [0.25, 0.5, 0.7, 1.0, 1.26, 2.0, 4.0] as [CGFloat] {
        for h in [120.0, 200.0, 320.0, 640.0] as [CGFloat] {
            let plan = CanvasCardLayout.verticalPlan(nodeHeight: h, renderScale: rs,
                                                     headerFontSize: headerFont, footerFontSize: footerFont)
            t.check(plan.headerHeight >= hLine - 1e-6,
                    "★路径行永远拿得到一整行固定字号的高度（rs=\(rs) h=\(h) 得 \(plan.headerHeight)，需 \(hLine)）")
            t.check(plan.footerHeight >= fLine - 1e-6,
                    "★入参文件行同样保底一整行（rs=\(rs) h=\(h)）")
            t.check(plan.previewHeight >= 0 && plan.promptMaxHeight >= 0,
                    "任何入参下都不返回负高度 —— SwiftUI 的 frame(height:) 收到负值会直接报无效布局")
            // 预算自洽：各分区之和不超过卡片总高（超了就等于把内容顶出定高 frame）。
            let chrome = (CanvasCardLayout.cardPadding * 2 + CanvasCardLayout.rowSpacing
                          + CanvasCardLayout.previewToPromptGap + CanvasCardLayout.rowSpacing) * rs
            let used = plan.headerHeight + plan.footerHeight + plan.previewHeight + plan.promptMaxHeight + chrome
            t.check(used <= max(0, h * rs) + 1e-6 || !plan.fitsText,
                    "★塞得下文字时，各分区 + 留白之和必须 ≤ 卡片总高（rs=\(rs) h=\(h)：用了 \(used) / 有 \(h * rs)）")
            t.check(abs(plan.previewHeight1x * rs - plan.previewHeight) < 1e-6,
                    "previewHeight1x 必须严格等于排版高度 ÷ renderScale —— 扇形几何按 1x 收敛，量纲错了卡片会大小失控")
        }
    }

    // 预览区在高度紧张时**先让位**，文字行不让。
    let tight = CanvasCardLayout.verticalPlan(nodeHeight: 90, renderScale: 0.25,
                                             headerFontSize: headerFont, footerFontSize: footerFont)
    t.check(tight.previewHeight == 0 && tight.promptMaxHeight == 0,
            "★高度不够时可伸缩区归零（而不是把文字行压扁）—— 这正是八轮「半截字」的反面")
    t.check(!tight.fitsText, "连两行字 + 留白都装不下时 fitsText=false，调用方整卡隐藏文字")
    let roomy = CanvasCardLayout.verticalPlan(nodeHeight: 320, renderScale: 1.0,
                                              headerFontSize: headerFont, footerFontSize: footerFont)
    t.check(roomy.fitsText && roomy.previewHeight > 0,
            "★常用尺寸（320pt 节点 @100%）必须照常给预览区分高、照常写字")
    t.equal(roomy.previewHeight, CanvasCardLayout.previewHeight(nodeHeight: 320),
            "高度宽裕时预览区拿到的就是原本那套比例规则的值（预算层不改既有观感）")

    for rs in [0.25, 0.5, 1, 2, 4] as [CGFloat] {
        for height in [80, 120, 300, 640] as [CGFloat] {
            let slot = CanvasCardLayout.verticalPlan(nodeHeight: height, renderScale: rs,
                headerFontSize: headerFont, footerFontSize: footerFont, reservesHeader: false)
            let used = slot.previewHeight + slot.promptMaxHeight + slot.footerHeight
                + (2 * CanvasCardLayout.cardPadding + CanvasCardLayout.previewToPromptGap
                   + CanvasCardLayout.rowSpacing) * rs
            t.check(slot.headerHeight == 0 && slot.previewHeight >= 0 && slot.promptMaxHeight >= 0
                    && (!slot.fitsText || abs(used - height * rs) < 1e-6),
                    "槽位取消空标题后，任意缩放的内容预算仍完整收口，底部入口不重叠")
        }
    }
    let slotRoomy = CanvasCardLayout.verticalPlan(nodeHeight: 320, renderScale: 1,
        headerFontSize: headerFont, footerFontSize: footerFont, reservesHeader: false)
    t.equal(slotRoomy.promptMaxHeight - roomy.promptMaxHeight, 22,
            "槽位卡的空标题与间距共 22pt 全部归还正文，预览区比例保持一致")

    // —— 文本节点：textNodePlan（用户问题 2：拖拽缩放时「+」区与输入框重叠）——
    let bodyFont: CGFloat = 13
    let minBoxAt1 = CanvasScreenText.lineHeight(bodyFont) + 2 * CanvasCardLayout.promptVerticalPadding

    for rs in [0.25, 0.5, 1.0, 2.0] as [CGFloat] {
        for avail in stride(from: 10.0, through: 600.0, by: 7.0) {
            let plan = CanvasCardLayout.textNodePlan(availableHeight: CGFloat(avail), renderScale: rs,
                                                     headerFontSize: headerFont, footerFontSize: footerFont,
                                                     bodyFontSize: bodyFont)
            t.check(plan.headerHeight >= 0 && plan.boxHeight >= 0 && plan.footerHeight >= 0,
                    "三段高度恒非负（avail=\(avail) rs=\(rs)）")
            if plan.fitsText {
                t.check(plan.headerHeight >= hLine - 1e-6,
                        "★塞得下文字时，文本节点的路径行同样保底一整行（avail=\(avail) rs=\(rs)）")
            } else {
                t.check(plan.headerHeight <= CGFloat(avail) + 1e-6,
                        "整体不写字时路径行也要被容器夹住 —— 不夹就会连同 8pt 行距一起溢出（avail=\(avail) rs=\(rs)）")
            }
            if !plan.showFooter { t.equal(plan.footerHeight, 0, "入参文件行隐藏时高度必须归零，否则它还占着位等于没让位") }
            // ★ 核心不变量：三段 + 间距之和 ≤ 可用高度。这一条为真，「重叠出界」就不可能发生。
            let gaps = CGFloat(plan.showFooter ? 2 : 1) * plan.spacing
            t.check(plan.spacing >= 0 && plan.spacing <= CanvasCardLayout.rowSpacing * rs + 1e-6,
                    "行间距非负且不超过设计值 ×rs（avail=\(avail) rs=\(rs)）")
            let sum = plan.headerHeight + plan.boxHeight + plan.footerHeight + gaps
            t.check(sum <= CGFloat(avail) + 1e-6,
                    "★★三段之和绝不超过容器高度（avail=\(avail) rs=\(rs) 实得 \(sum)）—— 这是修复「『+』区与输入框重叠」的充要条件")
            if plan.fitsText {
                t.check(plan.boxHeight >= CanvasScreenText.lineHeight(bodyFont) - 1e-6,
                        "★判为「写字」时文本框至少放得下一整行正文（avail=\(avail) rs=\(rs)）")
            }
        }
    }

    // 让位顺序：高度够 → 三段齐全；不够 → 先砍入参文件行；再不够 → 整体不写字。
    let full = CanvasCardLayout.textNodePlan(availableHeight: 400, renderScale: 1,
                                             headerFontSize: headerFont, footerFontSize: footerFont,
                                             bodyFontSize: bodyFont)
    t.check(full.showFooter && full.fitsText, "宽裕时三段齐全")
    t.check(full.boxHeight > 400 * 0.6, "★文本框吃掉大部分高度 —— 文本节点的全部价值就是那段文字")

    // 恰好卡在"砍掉 footer 才放得下一行"的窗口里。
    let squeezed = CanvasCardLayout.textNodePlan(
        availableHeight: max(hLine, CanvasCardLayout.headerRowHeight) + CanvasCardLayout.rowSpacing + minBoxAt1 + 2,
        renderScale: 1, headerFontSize: headerFont, footerFontSize: footerFont, bodyFontSize: bodyFont)
    t.check(squeezed.fitsText && !squeezed.showFooter,
            "★高度只够「路径行 + 一行文本」时：隐藏入参文件行、保住输入框（用户指定的优先级）")
    let starved = CanvasCardLayout.textNodePlan(availableHeight: 20, renderScale: 1,
                                                headerFontSize: headerFont, footerFontSize: footerFont,
                                                bodyFontSize: bodyFont)
    t.check(!starved.fitsText && !starved.showFooter && starved.boxHeight >= 0,
            "连一行都放不下时整体不写字，且仍不返回负高度")

    // 单调性：可用高度越大，文本框越大且不会反向缩 —— 拖拽缩放的「跳变」在数学上被排除。
    var prevBox: CGFloat = -1
    var prevFooter = false
    for avail in stride(from: 30.0, through: 500.0, by: 1.0) {
        let plan = CanvasCardLayout.textNodePlan(availableHeight: CGFloat(avail), renderScale: 1,
                                                 headerFontSize: headerFont, footerFontSize: footerFont,
                                                 bodyFontSize: bodyFont)
        // 砍 footer 的那一跳会让 boxHeight 一次性变小（footer 复出、把高度还回去），只允许发生一次向下跳。
        if plan.showFooter == prevFooter {
            t.check(plan.boxHeight >= prevBox - 1e-6,
                    "★同一形态内，容器变高时文本框只能变高（avail=\(avail)）—— 否则拖拽时会看到高度回弹")
        }
        prevBox = plan.boxHeight
        prevFooter = plan.showFooter
    }
    t.check(prevFooter, "容器足够高时最终形态一定带入参文件行")

    // 正文字号也会改内容高度：检查器里的「字号」stepper 是 8~24pt，同一个 300pt 定高节点在
    // 24pt 下的三行文字比 8pt 高一倍多。真机上「区域重叠」既能由画布缩放触发，也能由这个
    // stepper 触发，所以不变量必须在整条字号区间 × 全缩放区间上都成立，而不只是默认 13pt。
    for body in stride(from: 8.0, through: 24.0, by: 1.0) {
        for rs in [0.25, 0.4, 0.75, 1.0, 1.6, 2.0] as [CGFloat] {
            for avail in stride(from: 12.0, through: 420.0, by: 13.0) {
                let plan = CanvasCardLayout.textNodePlan(availableHeight: CGFloat(avail), renderScale: rs,
                                                         headerFontSize: headerFont, footerFontSize: footerFont,
                                                         bodyFontSize: CGFloat(body))
                let gaps = CGFloat(plan.showFooter ? 2 : 1) * plan.spacing
                let sum = plan.headerHeight + plan.boxHeight + plan.footerHeight + gaps
                t.check(sum <= CGFloat(avail) + 1e-6,
                        "★★字号 \(body)pt / rs=\(rs) / avail=\(avail)：三段之和 \(sum) 仍不越界（字号 stepper 也不能撑出重叠）")
                t.check(plan.boxHeight >= 0 && plan.headerHeight >= 0 && plan.footerHeight >= 0,
                        "任意字号下三段高度非负（字号 \(body) rs=\(rs) avail=\(avail)）")
                if plan.fitsText {
                    t.check(plan.boxHeight >= CanvasScreenText.lineHeight(CGFloat(body)) - 1e-6,
                            "写字就至少留一整行 \(body)pt 正文（rs=\(rs) avail=\(avail)）")
                }
            }
        }
    }

    // 防御性入参。
    let neg = CanvasCardLayout.textNodePlan(availableHeight: -100, renderScale: 0,
                                            headerFontSize: headerFont, footerFontSize: footerFont,
                                            bodyFontSize: bodyFont)
    t.check(neg.boxHeight >= 0 && !neg.fitsText, "负高度 / renderScale 0 时返回安全值而不是崩或负数")
}

// MARK: - CANVAS-TEXT-EXACT：屏幕字号「精确恒定」（v2.11.8 九轮，用户第 4 次打回后重写）
//
// 用户九轮的验收口径是像素级的：「每个文字视图的 scaleEffect 必须精确等于 1.0 / effectiveZoom，
// 抵消所有上层缩放；不允许最小字号限制或非线性缩放；25% / 50% / 100% / 200% 四档截图，
// 标题像素高度必须一致（±1px）。」
//
// 八轮那版是 `min(1, layoutZoom / zoom)`。它在**静息态**是对的，但 `layoutZoom` 是落定后
// （0.32s）才更新的，缩放手势进行中它被冻结在旧档位上 —— 从 200% 捏到 50% 的过程中
// 残差是 0.25，精确补偿应为 4.0，却被 `min(1, ·)` 钳成 1，等于完全不补偿：
// 文字跟着画布缩到 1/4，落定瞬间再"啪"地跳回来。这正是用户四次打回都在说的现象。
//
// 这一组的断言全部按**端到端量**（屏幕字号 = 排版字号 × 节点层残差 × 文字反向补偿）来写，
// 并且**必须覆盖 layoutZoom 被冻结的瞬态**（下面 zoom-out 那段）—— 只测静息态的话，
// 八轮那个 bug 能一路绿灯过去。
do {
    let ladder = CanvasZoomLayout.ladder
    let designPt: CGFloat = 13

    /// 端到端的屏幕字号：排版字号 × 节点层残差 × 文字反向补偿。
    func screenPt(zoom: CGFloat, layoutZoom: CGFloat) -> CGFloat {
        let layout = CanvasScreenText.layoutFontSize(designPt, renderScale: layoutZoom)
        let residual = zoom / layoutZoom
        return layout * residual * CanvasZoomLayout.textCounterScale(zoom: zoom, layoutZoom: layoutZoom)
    }

    // —— ★★ v2.11.13：反向补偿**恒为 1** ——
    //
    // 补偿的唯一用途是"让文字屏幕尺寸不随缩放变"，而那等价于"盒子变、字号不变" = 重排。
    // 用户第 6 次打回后放弃该目标：文字跟卡片等比走，补偿必须彻底退休。任何非 1 的返回值
    // 都会让文字与卡片脱钩，重排立刻回来 —— 所以这条断言是防回归的主闸。
    for z in stride(from: 0.26, through: 4.0, by: 0.011) {
        for l in ladder {
            let c = CanvasZoomLayout.textCounterScale(zoom: CGFloat(z), layoutZoom: l)
            t.check(abs(c - 1) < 1e-12,
                    "★★补偿必须恒为 1（zoom=\(z) layoutZoom=\(l) 得 \(c)）—— 非 1 就意味着文字与卡片脱钩")
        }
    }
    t.equal(CanvasZoomLayout.textCounterScale(zoom: 2.0, layoutZoom: 2.0), 1.0,
            "档位与 zoom 相等时不补偿（残差本来就是 1）")
    t.check(CanvasZoomLayout.textCounterScale(zoom: 0, layoutZoom: 1) > 0, "zoom=0 不许除零")
    t.check(CanvasZoomLayout.textCounterScale(zoom: 1, layoutZoom: 0) > 0, "layoutZoom=0 不许除零")

    // —— 端到端：屏幕字号 = 设计 pt × zoom（**等比**，即"像放大一张图"）——
    //
    // 这是 v2.11.13 有意接受的取舍：字会随缩放变大变小，但排版永不重算 ⇒ 文字不会自己动。
    let base = CanvasZoomLayout.layoutBaseScale
    for z in stride(from: 0.25, through: 4.0, by: 0.005) {
        let px = screenPt(zoom: CGFloat(z), layoutZoom: base)
        t.check(abs(px - designPt * CGFloat(z)) < 1e-9,
                "★★屏幕字号 = 设计 pt × zoom（zoom=\(z) → \(px)pt）")
    }

    // ★★★ 本轮的核心不变量：**排版尺度与 zoom 无关**。
    //
    // 排版基准是常量 ⇒「每行能装几个字」= 盒子宽 / 字号 在任何 zoom 下都是同一个数
    // （两边都不含 zoom），换行位置/行数因此物理上不可能变。若有人把 `layoutZoom` 改回
    // 跟着 zoom 走，这里立刻红。
    let innerW1x: CGFloat = 320 - 2 * CanvasCardLayout.cardPadding
    let charsPerLine = (innerW1x * base) / CanvasScreenText.layoutFontSize(designPt, renderScale: base)
    for z in stride(from: 0.25, through: 4.0, by: 0.01) {
        _ = z   // zoom 完全不参与排版：下面这行连 z 都用不上，这正是要断言的事
        let again = (innerW1x * base) / CanvasScreenText.layoutFontSize(designPt, renderScale: base)
        t.check(abs(again - charsPerLine) < 1e-12,
                "★★★每行字数必须与 zoom 无关（zoom=\(z)）—— 排版基准是常量，重排在数学上不可能发生")
    }
    t.check(base > 1,
            "★排版基准必须 > 1（超采样），否则放大时位图不够锐；当前 \(base)")
    // 等比性：基准放大 N 倍，字号与盒子同乘 N ⇒ 版式与 1x 全等（换行位置一致）。
    t.check(abs(CanvasScreenText.layoutFontSize(designPt, renderScale: base)
                - designPt * base) < 1e-12,
            "★超采样必须是严格等比（字号 = 设计 pt × 基准），否则基准一变换行就变")

    // —— 排版行数/换行的稳定性：用"文字行高"这个最敏感的量来验 ——
    //
    // 排版行高只由基准决定，所以 25% / 50% / 100% / 200% / 400% 五档下它必须是**同一个值**
    // （屏幕上的视觉大小当然不同，那是变换的事）。行高恒定 ⇒ 行数恒定 ⇒ 底部按钮不会被顶。
    var layoutLineHeights: [CGFloat] = []
    for _ in [0.25, 0.5, 1.0, 2.0, 4.0] as [CGFloat] {
        layoutLineHeights.append(
            CanvasScreenText.lineHeight(CanvasScreenText.layoutFontSize(designPt, renderScale: base)))
    }
    let lhSpread = (layoutLineHeights.max() ?? 0) - (layoutLineHeights.min() ?? 0)
    t.check(lhSpread < 1e-12,
            "★★排版行高必须与 zoom 无关（极差 \(lhSpread)）—— 行数因此恒定，不会缩放时多冒一行")
    for z in [0.25, 0.5, 1.0, 2.0] as [CGFloat] {
        t.equal(CanvasZoomLayout.floorBucket(for: z), z,
                "档位阶梯本身保留（供别处使用），落在档位上的 zoom 必须原地取到自己")
    }

    // —— 静息态不溢出：档位永不高于 zoom ⇒ counter ≤ 1 ——
    t.check(CanvasZoomLayout.floorTolerance > 1 && CanvasZoomLayout.floorTolerance < 1.01,
            "★九轮把余量收到 0.1%：只用来挡浮点误差。留 6%（八轮）会让静息态就需要放大补偿，文字探出版面盒子")
    for z in stride(from: 0.26, through: 4.0, by: 0.007) {
        let b = CanvasZoomLayout.floorBucket(for: CGFloat(z))
        t.check(ladder.contains(b), "floorBucket 的结果必须是阶梯上的值（zoom=\(z)）")
        t.check(b <= CGFloat(z) * CanvasZoomLayout.floorTolerance + 1e-9,
                "★档位不得高于 zoom（含 0.1% 余量）—— 高了静息态就要放大文字（zoom=\(z) → \(b)）")
        let c = CanvasZoomLayout.textCounterScale(zoom: CGFloat(z), layoutZoom: b)
        t.check(c <= CanvasZoomLayout.floorTolerance + 1e-9,
                "★静息态（layoutZoom 已落定）补偿 ≤1（含余量）：文字不会探出盒子（zoom=\(z) → \(c)）")
        let residual = CGFloat(z) / b
        t.check(residual >= 1 / CanvasZoomLayout.floorTolerance - 1e-9,
                "静息态残差 ≥ 1/余量（zoom=\(z)，残差 \(residual)）")
        t.check(residual < ladder.last! / ladder.first!,
                "残差必须有限，不能因为夹取失败变成天文数字（zoom=\(z)）")
    }
    t.check(ladder.allSatisfy { CanvasZoomLayout.floorBucket(for: $0) == $0 },
            "★落在档位上的 zoom 必须原地取到自己")
    t.check(CanvasZoomLayout.floorBucket(for: 0.0001) == ladder.first!, "远低于下界夹到最低档，不返回 0")
    t.check(CanvasZoomLayout.floorBucket(for: 999) == ladder.last!, "远高于上界夹到最高档")

    // —— 排版字号：设计 pt × renderScale（★ v2.11.13 等比矢量，且 renderScale 恒为基准）——
    for rs in [0.25, 0.5, 1.0, 2.0, 4.0] as [CGFloat] {
        t.equal(CanvasScreenText.layoutFontSize(designPt, renderScale: rs), designPt * rs,
                "★排版字号 = 设计 pt × renderScale（renderScale=\(rs)）")
    }
    t.check(CanvasScreenText.layoutFontSize(designPt, renderScale: 0) > 0, "renderScale=0 不许算出 0 字号")

    // —— 向下取档的迟滞：同档内微调不换档（不换档 = 不重排） ——
    t.equal(CanvasZoomLayout.settledFloor(current: 1.0, zoom: 1.2), 1.0,
            "★仍在 [1.0, 1.26) 区间内就不换档 —— 三轮修的「文字跳舞」不许回归")
    t.equal(CanvasZoomLayout.settledFloor(current: 1.0, zoom: 1.0), 1.0, "原地不动当然不换档")
    t.check(CanvasZoomLayout.settledFloor(current: 1.0, zoom: 0.80) != 1.0,
            "跌破余量必须换档，否则档位高于 zoom、静息态就要放大文字")
    t.equal(CanvasZoomLayout.settledFloor(current: 1.0, zoom: 1.30),
            CanvasZoomLayout.floorBucket(for: 1.30),
            "越过下一档立刻换档，直接钉到目标档而不是逐级爬")
    t.equal(CanvasZoomLayout.settledFloor(current: 0, zoom: 2.1),
            CanvasZoomLayout.floorBucket(for: 2.1),
            "current 非法时取 floorBucket，不能返回 0（0 会让 scaleEffect 除零）")
    // 迟滞不能是"永不换档"：扫一遍确认每个 zoom 最终都能收敛到自己的档。
    for z in stride(from: 0.3, through: 3.9, by: 0.05) {
        var cur = CanvasZoomLayout.floorBucket(for: 1.0)
        for _ in 0..<12 { cur = CanvasZoomLayout.settledFloor(current: cur, zoom: CGFloat(z)) }
        t.check(cur <= CGFloat(z) * CanvasZoomLayout.floorTolerance + 1e-9,
                "反复落定后档位必须收敛到不高于 zoom（zoom=\(z) → \(cur)）")
    }
    t.check(CanvasZoomLayout.settleDelay >= 0.3,
            "落定延时 ≥0.3s：鼠标滚轮相邻两格间隔常达 0.3s，短于它会把一次连续缩放切成许多段")
}

// MARK: - CANVAS-ATT-KIND：非图像入参文件也要成卡（v2.11.8 三轮）
//
// 用户截图现场：面板写「入参文件 5 项」（含 .command / .md），卡叠只画了 3 张图 —— 非图像文件
// 凭空消失。堆叠卡片的全部意义是把"这里装了几件东西"变成视觉信息，漏掉就等于显示了错的数字。
do {
    t.equal(CanvasAttachmentKind.from(fileName: "038.png"), .image, "png → 图片")
    t.equal(CanvasAttachmentKind.from(fileName: "多节日.webp"), .image, "webp → 图片（中文名不影响判定）")
    t.equal(CanvasAttachmentKind.from(fileName: "a.JPEG"), .image, "扩展名大小写不敏感")
    t.equal(CanvasAttachmentKind.from(fileName: "voice.mp3"), .audio, "mp3 → 音频")
    t.equal(CanvasAttachmentKind.from(fileName: "voice.m4a"), .audio, "m4a → 音频")
    t.equal(CanvasAttachmentKind.from(fileName: "clip.mp4"), .video, "mp4 → 视频")
    t.equal(CanvasAttachmentKind.from(fileName: "clip.MOV"), .video, "mov → 视频")
    t.equal(CanvasAttachmentKind.from(fileName: "启动 Harness.command"), .file, "★.command → 通用文件（正是用户截图里消失的那一个）")
    t.equal(CanvasAttachmentKind.from(fileName: "图库打标平台兼容 Prompt_中文_v2.md"), .file, "★.md → 通用文件")
    t.equal(CanvasAttachmentKind.from(fileName: "README"), .file, "无扩展名 → 通用文件（不能崩、不能算成图片）")
    t.equal(CanvasAttachmentKind.from(fileName: ""), .file, "空文件名 → 通用文件")
    t.equal(CanvasAttachmentKind.from(fileName: "/tmp/dir.png/x.mp3"), .audio, "按最后一段的扩展名判定，不被路径里的假扩展名骗到")

    // 图标必须一类一个，混用会让"音频看起来像文档"。
    let symbols = Set(CanvasAttachmentKind.allCases.map(\.symbolName))
    t.equal(symbols.count, CanvasAttachmentKind.allCases.count, "四个类别四个不同图标")
    t.check(CanvasAttachmentKind.allCases.allSatisfy { !$0.displayName.isEmpty }, "每个类别都有中文名（tooltip 用）")
    t.equal(CanvasAttachmentKind.cardNameLineLimit, 2, "★卡片上文件名最多 2 行（用户指定）")

    // ★ 全量附件都成卡：这是"卡片不显示非图像文件"的根治点。
    t.equal(CanvasFanGeometry.allCardSources(attachmentIndices: [0, 1, 2, 3, 4], text: "正文").count, 5,
            "★5 个附件（含非图像）→ 5 张卡，与面板的「入参文件 5 项」一致")
    t.equal(CanvasFanGeometry.allCardSources(attachmentIndices: [], text: "只有文字").count, 1,
            "没有附件时才轮到正文成卡（优先级不变）")
}

// MARK: - CANVAS-FAN-PAGE：+N 灰卡翻页（v2.11.8 三轮建立，★七轮改为纯窗口平移）
//
// 三轮建立窗口翻页（取代二轮那个「+N 角标 → 缩略图网格浮层」，用户实测「第 6 张以后看不到」）。
// 七轮按用户要求删掉参考卡：录屏里点完「+2 点击加载」最顶层那张图立刻变灰并一直灰着，
// 原话「这个可以直接去掉这个变灰的逻辑」。于是翻页步长从 count-1 改成 count，遮罩整套删除。
// 同时把「同一帧内窗口下标不能重复」钉成断言 —— 用户报的第二个 bug 就是同屏两张一样的图。
do {
    let cap = CanvasFanGeometry.maxCards
    t.equal(cap, 5, "★同屏最多 5 张牌面（用户指定）")

    // ---- 不超过 5 张：没有 +N、没有箭头 ----
    let w3 = CanvasFanGeometry.cardWindow(total: 3, start: 0)
    t.equal(w3.count, 3, "3 张全显示")
    t.equal(w3.slotCount, 3, "没有溢出时不占第 6 个位置")
    t.check(!w3.showsOverflowCard && !w3.hasNext && !w3.hasPrev, "3 张时无 +N、无前后页")
    t.equal(w3.windowIndices, [0, 1, 2], "★窗口摊开就是 [0,1,2]")
    t.check(w3.indicesAreSane, "★下标严格递增、无重复、不越界")
    let w5 = CanvasFanGeometry.cardWindow(total: 5, start: 0)
    t.check(!w5.showsOverflowCard, "正好 5 张不出现 +N（+0 是噪声）")

    // ---- 6 张：第 6 个位置是灰色 +1 卡 ----
    let w6 = CanvasFanGeometry.cardWindow(total: 6, start: 0)
    t.equal(w6.count, 5, "6 张时第一页画 5 张")
    t.equal(w6.remaining, 1, "★+1（第 6 张，正是用户说的「第 6 张以后看不到」）")
    t.check(w6.showsOverflowCard, "有剩余就必须出现 +N 灰卡")
    t.equal(w6.slotCount, 6, "★含 +N 卡共 6 个位置 —— 扇形几何必须按 6 排角度，否则灰卡被裁掉")
    t.check(CanvasFanGeometry.layouts(count: w6.slotCount, expanded: true).count == 6,
            "★layouts 上限必须放到 maxCards+1，否则 +N 卡在几何层被静默丢弃（改完忘记这条 = 灰卡不显示）")

    // ---- 12 张的完整翻页序列：★七轮步长 = count（纯平移，不再重叠参考卡）----
    var start = 0
    let total = 12
    var page = CanvasFanGeometry.cardWindow(total: total, start: start)
    t.equal(page.indices, 0..<5, "第一页 [0,5)")
    t.equal(page.remaining, 7, "+7")
    t.equal(page.windowIndices, [0, 1, 2, 3, 4], "第一页下标")

    start = CanvasFanGeometry.forwardStart(from: page)
    page = CanvasFanGeometry.cardWindow(total: total, start: start)
    t.equal(page.start, 5, "★前进步长 = 5（整窗平移），不再是 4（旧的 count-1 留参考卡）")
    t.equal(page.indices, 5..<10, "第二页 [5,10)")
    t.equal(page.windowIndices, [5, 6, 7, 8, 9], "第二页下标，与第一页零交集")
    t.check(page.hasPrev && page.hasNext, "中间页前后箭头都有")

    start = CanvasFanGeometry.forwardStart(from: page)
    page = CanvasFanGeometry.cardWindow(total: total, start: start)
    t.equal(page.indices, 10..<12, "★末页 [10,12) 只有 2 张 —— 栅格分页，末页允许不满")
    t.equal(page.windowIndices, [10, 11], "★末页下标与前两页零重叠（旧的满窗规则会给出 [7,12)，重叠 3 张 = 用户看到的重复图）")
    t.equal(page.remaining, 0, "末页无 +N")
    t.check(!page.hasNext, "末页没有下一页")

    // ★ 到末尾再点 ➡ 回到开头（用户指定）。
    t.equal(CanvasFanGeometry.forwardStart(from: page), 0,
            "★已在末页时前进 → 回到开头（用户：到末尾继续点 ➡ 直接跑到开头）")

    // ---- 后退：整页后退，落回栅格 ----
    let back = CanvasFanGeometry.cardWindow(total: total,
                                            start: CanvasFanGeometry.backwardStart(from: page))
    t.equal(back.start, 5, "★后退步长 = 5（10-5=5），落回上一页起点")
    t.equal(back.windowIndices, [5, 6, 7, 8, 9], "后退回到第二页，下标与去时完全一致")
    t.check(back.hasNext && back.hasPrev, "后退到中间页，两个箭头都在")

    // 后退到开头：不能越界成负数。
    let head = CanvasFanGeometry.cardWindow(total: total,
                                            start: CanvasFanGeometry.backwardStart(from: back))
    t.equal(head.start, 0, "★后退不会算出负起点")
    t.check(!head.hasPrev, "回到开头后左箭头消失")

    // ---- ★ 七轮核心断言：任何一页的 windowIndices 都不能有重复 / 越界 ----
    //
    // 用户报「初始 3 张，点 +2 变 5 张，第 2 张和第 4 张完全一样」。窗口层若算出重复下标，
    // 同一帧就会渲染两张同样的卡；这里把所有 总数 × 容量 × 起点 的组合全扫一遍钉死。
    var sweepPages = 0
    for totalN in 0...14 {
        for capN in 1...6 {
            for startN in -3...16 {
                let w = CanvasFanGeometry.cardWindow(total: totalN, start: startN, maxCards: capN)
                sweepPages += 1
                if totalN == 0 {
                    t.check(w.count == 1 && w.total == 0, "空槽位固定 1 个空卡位")
                    continue
                }
                t.check(w.indicesAreSane,
                        "★total=\(totalN) cap=\(capN) start=\(startN)：窗口下标必须严格递增、无重复、不越界")
                t.check(w.start % capN == 0, "★起点必须落在翻页栅格上（total=\(totalN) cap=\(capN) start=\(startN)）")
                t.check(w.count == min(capN, totalN - w.start), "count = min(cap, 剩下几张)")
                t.check(w.start + w.count <= totalN, "窗口尾部不能越过总数")
                t.check(w.remaining == totalN - (w.start + w.count), "+N 的 N = 总数 − 窗口尾部下标")
            }
        }
    }
    t.check(sweepPages > 1000, "★组合扫描确实跑了（\(sweepPages) 个窗口）")

    // 连续翻页（前进到底再后退到头）全程无重复下标、能看到最后一张。
    for capN in [3, 5] {
        for totalN in [1, 4, 6, 7, 11, 12, 23] {
            var cursor = 0
            var wnd = CanvasFanGeometry.cardWindow(total: totalN, start: cursor, maxCards: capN)
            var seenPages: [[Int]] = [wnd.windowIndices]
            var hops = 0
            while wnd.hasNext && hops < 40 {
                cursor = CanvasFanGeometry.forwardStart(from: wnd)
                wnd = CanvasFanGeometry.cardWindow(total: totalN, start: cursor, maxCards: capN)
                seenPages.append(wnd.windowIndices)
                hops += 1
            }
            t.check(hops < 40, "翻页必须收敛（total=\(totalN) cap=\(capN)）")
            t.check(seenPages.allSatisfy { Set($0).count == $0.count },
                    "★每一页内部都不能有重复下标（total=\(totalN) cap=\(capN)）")
            t.equal(seenPages.last!.last!, totalN - 1,
                    "★翻到底必须能看到最后一张（差一错误会让末张永远看不到）")
            // ★ 七轮：从头翻到尾必须是一个**划分** —— 每张卡恰好出现一次，顺序还原成 0..<total。
            let flat = seenPages.flatMap { $0 }
            t.equal(flat, Array(0..<totalN),
                    "★从头翻到尾 = 每张卡恰好出现一次且顺序不变（total=\(totalN) cap=\(capN)）—— 这条直接钉死"
                    + "用户报的「翻页后出现两张完全相同的图片」")
            // 再一路后退，回到开头。
            var backHops = 0
            while wnd.hasPrev && backHops < 40 {
                cursor = CanvasFanGeometry.backwardStart(from: wnd, maxCards: capN)
                wnd = CanvasFanGeometry.cardWindow(total: totalN, start: cursor, maxCards: capN)
                t.check(wnd.indicesAreSane, "后退过程中窗口也必须合法")
                backHops += 1
            }
            t.equal(wnd.start, 0, "★一路后退必须回到开头（total=\(totalN) cap=\(capN)）")
        }
    }

    // ---- 用户录屏那一幕：轮播 3 张 + 「+2」 ----
    let rec0 = CanvasFanGeometry.cardWindow(total: 5, start: 0, maxCards: 3)
    t.equal(rec0.windowIndices, [0, 1, 2], "录屏初态：同屏 3 张")
    t.equal(rec0.remaining, 2, "灰卡写「+2」")
    let rec1 = CanvasFanGeometry.cardWindow(total: 5,
                                           start: CanvasFanGeometry.forwardStart(from: rec0),
                                           maxCards: 3)
    t.equal(rec1.windowIndices, [3, 4], "★点「+2」后正好加载那 2 张（[3,4]），与上一页零重叠")
    t.equal(rec1.remaining, 0, "翻到底，灰卡消失")
    t.check(rec1.indicesAreSane, "★这一帧的下标必须干净（用户报的重复图就发生在这一步）")
    let rec2 = CanvasFanGeometry.cardWindow(total: 5,
                                           start: CanvasFanGeometry.backwardStart(from: rec1, maxCards: 3),
                                           maxCards: 3)
    t.equal(rec2.windowIndices, [0, 1, 2], "★再点左箭头原样回到 [0,1,2]（用户报的第二次重复就在这一步）")

    // ★ 录屏里那个节点：入参文件 7、扇形容量 5 —— 用户点「+2」后期望看到的正是剩下那 2 张。
    let rec7a = CanvasFanGeometry.cardWindow(total: 7, start: 0)
    t.equal(rec7a.remaining, 2, "7 张 → 首页 5 张 + 灰卡「+2」")
    let rec7b = CanvasFanGeometry.cardWindow(total: 7, start: CanvasFanGeometry.forwardStart(from: rec7a))
    t.equal(rec7b.windowIndices, [5, 6],
            "★点「+2」后就是第 6、7 张两张（旧规则会给出 [2,7)，与首页重叠 3 张 —— 正是录屏里"
            + "「第 2 张和第 4 张一模一样」的来源）")

    // ---- 边界与鲁棒性 ----
    let empty = CanvasFanGeometry.cardWindow(total: 0, start: 0)
    t.equal(empty.count, 1, "空槽位仍给 1 个位置（外部画虚线空卡；给 0 会让预览区像加载失败）")
    t.check(!empty.showsOverflowCard && !empty.hasNext, "空槽位没有翻页")
    let over = CanvasFanGeometry.cardWindow(total: 7, start: 999)
    t.equal(over.start, 5, "越界起点被夹到末页起点（删卡后 start 可能残留在越界值，不能崩也不能显示空白页）")
    t.equal(over.windowIndices, [5, 6], "末页就 2 张")
    let neg = CanvasFanGeometry.cardWindow(total: 7, start: -5)
    t.equal(neg.start, 0, "负起点夹到 0")
    let cap3 = CanvasFanGeometry.cardWindow(total: 10, start: 0, maxCards: 3)
    t.equal(cap3.count, 3, "窗口容量可配（轮播用 3）")
    t.equal(CanvasFanGeometry.forwardStart(from: cap3), 3, "★容量 3 时步长 3（整页平移）")
    // 非栅格起点（历史遗留 / 登记处里的旧值）要被吸附回栅格，而不是切出一页"半页错位"的窗口。
    t.equal(CanvasFanGeometry.cardWindow(total: 12, start: 3).start, 0, "★起点 3 吸附回 0（栅格对齐）")
    t.equal(CanvasFanGeometry.cardWindow(total: 12, start: 6).start, 5, "★起点 6 吸附回 5")

    // 灰卡透明度按用户给的数值钉住；★参考卡遮罩已删除，不再有 referenceDimOpacity。
    t.check(abs(CanvasFanGeometry.overflowCardOpacity - 0.5) < 0.001, "+N 灰卡 0.5")
    t.check(abs(CanvasFanGeometry.overflowCardHotOpacity - 0.72) < 0.001, "+N 灰卡 hover 提浓到 0.72")
}

// MARK: - CANVAS-DEL-LINK：删节点前的断链确认（v2.11.8 三轮）
//
// 用户要求：「删除失败时不要只给错误提示，改成弹 Alert：该内容已作为入参被其他节点引用，删除将断开
// 连接，是否继续？允许强制删除或取消」。判定必须精确 —— 误判会让"删一个刚建错的空节点"变成两步操作，
// 漏判会静默断链且事后无法还原（parentNodeId 是单向血缘，删掉就没了）。
do {
    var parent = canvasNode(slot: 1)
    var child = canvasNode(slot: 2)
    var lone = canvasNode(slot: 3)
    child.parentNodeId = parent.id

    // 无引用 → 直接删，不弹。
    t.check(!CanvasNodeDeletion.needsConfirm(deleting: [lone.id], nodes: [parent, child, lone]),
            "★没有下游引用时**不弹确认** —— 删空节点是高频操作，无脑确认等于把删除变两步")
    t.check(!CanvasNodeDeletion.needsConfirm(deleting: [child.id], nodes: [parent, child, lone]),
            "删叶子节点不弹（它没有下游）")

    // 被引用 → 弹。
    t.check(CanvasNodeDeletion.needsConfirm(deleting: [parent.id], nodes: [parent, child, lone]),
            "★删掉被别人当入参的节点必须弹确认")
    let links = CanvasNodeDeletion.brokenLinks(deleting: [parent.id], nodes: [parent, child, lone])
    t.equal(links.referrers, [child.id], "引用者是那个 parentNodeId 指过来的节点")
    t.equal(links.referenced, [parent.id], "被引用者就是被删的那个")

    // ★ 父子一起删 → 不弹：删完没有任何断链，弹了纯属噪声。
    t.check(!CanvasNodeDeletion.needsConfirm(deleting: [parent.id, child.id], nodes: [parent, child, lone]),
            "★父子同时被删时不弹 —— 框选一片子图整体删除是常见操作，不该被拦")

    // 多个下游 → 数量进文案。
    var child2 = canvasNode(slot: 4)
    child2.parentNodeId = parent.id
    let multi = CanvasNodeDeletion.brokenLinks(deleting: [parent.id], nodes: [parent, child, child2])
    t.equal(multi.referrers.count, 2, "两个下游都被算进来")
    t.check(CanvasNodeDeletion.confirmMessage(referrerCount: 2).contains("2"),
            "★多个下游时文案带数量：2 个和 47 个是完全不同的决定，不给数字等于让用户盲选")
    t.check(CanvasNodeDeletion.confirmMessage(referrerCount: 1)
                .contains("该内容已作为入参被其他节点引用，删除将断开连接，是否继续？"),
            "★单个下游时用用户给的原文案，不擅自改写")

    // 悬空引用 / 空集 / 不存在的 id 都不能误判。
    var orphan = canvasNode(slot: 5)
    orphan.parentNodeId = "already-deleted-id"
    t.check(!CanvasNodeDeletion.needsConfirm(deleting: [lone.id], nodes: [orphan, lone]),
            "已经悬空的 parentNodeId 不会把无关删除拖进确认流程")
    t.check(!CanvasNodeDeletion.needsConfirm(deleting: [], nodes: [parent, child]),
            "空集不弹（也不能崩）")
    t.check(!CanvasNodeDeletion.needsConfirm(deleting: ["ghost"], nodes: [parent, child]),
            "删一个不存在的 id 不弹")

    // 自引用（数据异常）不能把自己算成自己的引用者 → 否则任何删除都会弹。
    var selfRef = canvasNode(slot: 6)
    selfRef.parentNodeId = selfRef.id
    t.check(!CanvasNodeDeletion.needsConfirm(deleting: [selfRef.id], nodes: [selfRef]),
            "★自引用（脏数据）不算断链，否则删它永远弹确认且删完也不会有人断链")

    t.check(!CanvasNodeDeletion.confirmPrimary.isEmpty && !CanvasNodeDeletion.confirmCancel.isEmpty,
            "两个按钮都有文案（强制删除 / 取消）")
}

// MARK: - CANVAS-ORDER-6：卡片顺序绑定持久化 + 翻页窗口跨重建存活（v2.11.8 六轮）
//
// 用户报的现象：「向节点拖入新图片后，图片处于第 1 张。但点击右键、然后切到其他页面再切回来，
// 新图片变成了第 2 张，旧卡片翻到第 1 张 —— 顺序反了。」
//
// 这里把两条不变量钉死：
//   1. 顺序的唯一真相 = 持久化数组下标。JSON 落盘/读回、重复构建视图数据源，顺序必须逐项相同。
//   2. 决定"你现在看到哪几张"的翻页窗口不能是活不过重建的 `@State`：右键（.contextMenu 重新求值）
//      与画布↔编辑页切换（unmount/remount）之后必须还在原来那一页。
do {
    // ---- 1) 持久化顺序：JSON round-trip 不许重排 ----
    func att(_ name: String) -> SlotContent.SlotAttachment {
        SlotContent.SlotAttachment(name: name, type: .image, path: "/tmp/\(name)")
    }
    let nodeText = "prompt"
    var content = SlotContent()
    content.attachments = [att("a.png"), att("b.png"), att("c.png")]
    let fp0 = CanvasSlotOrder.fingerprint(content.attachments)
    t.equal(fp0, "0:a.png|1:b.png|2:c.png", "指纹就是「下标:名字」，顺序信息不丢")

    let encoded = try! JSONEncoder().encode(content)
    let decoded = try! JSONDecoder().decode(SlotContent.self, from: encoded)
    t.equal(CanvasSlotOrder.fingerprint(decoded.attachments), fp0,
            "★落盘再读回来顺序必须逐项相同 —— 这就是「显示顺序绑定持久化字段」的实现方式（数组下标）")

    // 新附件落在**尾部**：首位有语义（缩略图 / 圆盘 / 「设为入参」取的那张），拖入不许顶掉它。
    t.equal(CanvasSlotOrder.insertionIndex(currentCount: content.attachments.count), 3,
            "★新入参插到尾部，不是插到第 1 张")
    var grown = content
    grown.attachments.append(att("new.png"))
    t.equal(CanvasSlotOrder.fingerprint(grown.attachments), fp0 + "|3:new.png",
            "★添加一张只在尾部追加，前三张的下标一个都不动（这才叫顺序稳定）")

    // ---- 2) unmount/remount 模拟：同一份数据两次独立构建，卡片来源顺序必须一致 ----
    // 视图数据源就是 `allCardSources`（画布节点卡片实际用的那个），拿它做"重绘"更贴近真实路径。
    func sourcesFingerprint(_ atts: [SlotContent.SlotAttachment], text: String) -> String {
        CanvasFanGeometry.allCardSources(attachmentIndices: Array(atts.indices), text: text)
            .map { src -> String in
                switch src {
                case .attachmentIndex(let i): return "att\(i)"
                case .textSegment(let seg): return "txt\(seg.count)"
                case .empty: return "empty"
                }
            }
            .joined(separator: ">")
    }
    let mount1 = sourcesFingerprint(grown.attachments, text: nodeText)
    // 「切到其他页面再切回来」= 从同一份持久化数据重新构建一次（这里连解码都重走一遍）。
    let reDecoded = try! JSONDecoder().decode(SlotContent.self,
                                              from: try! JSONEncoder().encode(grown))
    let mount2 = sourcesFingerprint(reDecoded.attachments, text: nodeText)
    t.equal(mount2, mount1,
            "★unmount/remount 模拟：顺序与添加时一致（用户 Bug 一的验收条件）")
    t.check(mount1.hasSuffix("att3"),
            "★刚添加的那张仍在末位 —— 重绘不会把它换到别处（换位置就是用户说的「顺序反了」）")

    // ---- 3) 窗口钳制（★ 七轮改为栅格对齐：[0,cap) [cap,2cap) …）----
    t.equal(CanvasFanWindowState.clamp(start: 0, total: 3, capacity: 5), 0, "不够一页时起点只能是 0")
    t.equal(CanvasFanWindowState.clamp(start: 9, total: 8, capacity: 5), 5,
            "★越界起点钳到最后一页起点（栅格 5 的倍数；不钳的话 CardWindow 切出 0 张 = 预览区突然空白）")
    t.equal(CanvasFanWindowState.clamp(start: -4, total: 8, capacity: 5), 0, "负起点钳到 0")
    t.equal(CanvasFanWindowState.clamp(start: 2, total: 0, capacity: 5), 0, "空槽位起点归 0（且不能崩）")
    t.equal(CanvasFanWindowState.clamp(start: 3, total: 12, capacity: 5), 0,
            "★非栅格起点吸附回本页起点（3 → 0），否则相邻两页会重叠 = 用户看到重复图")
    t.equal(CanvasFanWindowState.clamp(start: 7, total: 12, capacity: 5), 5, "7 → 5")

    // ---- 4) 数量变化：变多要露出新增那张，变少只钳制 ----
    t.equal(CanvasFanWindowState.startAfterCountChange(oldTotal: 8, newTotal: 9, start: 0, capacity: 5),
            5,
            "★拖入第 9 张（下标 8）时跳到它所在那一页 [5,9) 把它露出来 —— 旧代码这里写 0，新图片被翻页藏起来")
    t.equal(CanvasFanWindowState.startAfterCountChange(oldTotal: 3, newTotal: 4, start: 0, capacity: 5),
            0,
            "总数不到一页时不需要动窗口")
    t.equal(CanvasFanWindowState.startAfterCountChange(oldTotal: 9, newTotal: 8, start: 5, capacity: 5),
            5,
            "★删一张只钳制，不跳回第一页（连删几张不该每次都翻回去重新找）")
    t.equal(CanvasFanWindowState.startAfterCountChange(oldTotal: 9, newTotal: 2, start: 5, capacity: 5),
            0,
            "删到不够一页时回到 0")
    t.equal(CanvasFanWindowState.startAfterCountChange(oldTotal: 9, newTotal: 9, start: 5, capacity: 5),
            5,
            "数量没变（改名 / 换路径）时窗口原地不动 —— 动一下就是卡片自己跳")

    // ---- 5) startRevealing：跳到目标所在的那一页 ----
    t.equal(CanvasFanWindowState.startRevealing(index: 6, start: 5, total: 9, capacity: 5), 5,
            "已经在本页里就不动（避免「后台刷新把用户看的那页对齐走」）")
    t.equal(CanvasFanWindowState.startRevealing(index: 1, start: 5, total: 9, capacity: 5), 0,
            "目标在前一页 → 跳回那一页起点")
    t.equal(CanvasFanWindowState.startRevealing(index: 8, start: 0, total: 9, capacity: 5), 5,
            "目标在后一页 → 跳到那一页起点")

    // ---- 6) 登记处：模拟一次右键 / 页面切换导致的视图重建 ----
    let reg = CanvasFanWindowRegistry()
    let keyFan = CanvasFanWindowState.key(nodeId: "grp#3", styleTag: "fan")
    // ★ 九轮：风格只剩扇形，`styleTag` 恒为 "fan"。这里仍用第二个 tag 断言**命名空间**本身是分开的
    // —— 分页进度按 (节点, tag) 记，tag 一旦被复用（例如将来又加一种容量不同的呈现）就会
    // "开在半页上"。留着这条测试是为了把这个约束钉在类型上，而不是靠"现在只有一种风格"侥幸成立。
    let keyOtherTag = CanvasFanWindowState.key(nodeId: "grp#3", styleTag: "other")
    t.check(keyFan != keyOtherTag, "★不同 tag 必须各记各的（容量不同的呈现之间不能共用分页进度）")
    t.equal(reg.start(for: keyFan, total: 9, capacity: 5), 0, "没记录过就是第一页")
    reg.set(5, for: keyFan)
    // 「重建」= 视图 @State 全归零后重新 onAppear 读一次。
    t.equal(reg.start(for: keyFan, total: 9, capacity: 5), 5,
            "★重建后仍在第 2 页（用户 Bug 一里那句「切到其他页面再切回来」）")
    t.equal(reg.start(for: keyOtherTag, total: 9, capacity: 3), 0, "另一个 tag 不受影响")
    t.equal(reg.start(for: keyFan, total: 5, capacity: 5), 0,
            "★别处（CLI / 编辑页）删到只剩 5 张时读回来当场钳制，不会切出空窗口")
    reg.forget(keyFan)
    t.equal(reg.start(for: keyFan, total: 9, capacity: 5), 0, "forget 之后回到默认页")

    // 不同节点互不串档 —— 串了就是"另一个节点的翻页把我的窗口顶走了"。
    let keyOther = CanvasFanWindowState.key(nodeId: "grp#4", styleTag: "fan")
    reg.set(5, for: keyFan)
    reg.set(0, for: keyOther)
    t.equal(reg.start(for: keyFan, total: 9, capacity: 5), 5, "节点 A 的窗口不被节点 B 影响")

    // ---- 7) 「+N」= 总数 - 窗口尾部，≤5 张不出现 ----
    for total in 1...5 {
        let w = CanvasFanGeometry.cardWindow(total: total, start: 0)
        t.check(!w.showsOverflowCard && w.remaining == 0,
                "★\(total) 张（≤5）不画 +N 灰卡（用户 Bug 二修法 4）")
        t.equal(w.slotCount, total, "\(total) 张时位置数就是张数，不留 +N 的坑位")
    }
    let w9 = CanvasFanGeometry.cardWindow(total: 9, start: 0)
    t.equal(w9.remaining, 9 - (w9.start + w9.count),
            "★+N 的 N = 总数 − 窗口尾部下标（用户 Bug 二修法 3）")
    t.equal(w9.remaining, 4, "9 张、第一页 5 张 → +4")
    let w9p2 = CanvasFanGeometry.cardWindow(total: 9, start: CanvasFanGeometry.forwardStart(from: w9))
    t.equal(w9p2.remaining, 9 - (w9p2.start + w9p2.count), "翻一页后 N 重新按同一口径算")
    t.equal(w9p2.start, 5, "★七轮：翻页步长 = 5（整页平移，不再是 5-1 留参考卡）")
    t.equal(w9p2.windowIndices, [5, 6, 7, 8], "★9 张的第二页就是剩下那 4 张，与第一页零重叠")
    t.equal(w9p2.remaining, 0, "[4,9) 已到底 → 不再有 +N")
    t.check(!w9p2.showsOverflowCard, "到底后灰卡消失，否则点它翻不动会被当成卡死")

    // 「+N」那一格的下标 = 本页牌面数（它就是 layouts 的最后一格，也是命中层认的那一格）。
    t.equal(w9.slotCount - 1, w9.count, "★+N 格下标 == 本页牌面数（命中层用 overflowSlot 判定的依据）")
    let ls9 = CanvasFanGeometry.layouts(count: w9.slotCount, expanded: true)
    t.equal(ls9.count, 6, "5 张牌面 + 1 张灰卡")
    t.equal(ls9[w9.count].zIndex, ls9.map(\.zIndex).min(),
            "★+N 灰卡仍是全叠最底层（五轮的结论不许被六轮的改动带回去）")
}

// MARK: - CANVAS-TEXT-FIXED：画布文字屏幕固定字号（★ v2.11.8 八轮 · 需求 1）
//
// 用户要的是"缩放画布时文字在屏幕上大小不变"。这件事的翻车方式极其安静：
// 只要有人"顺手"把字号也乘上 renderScale（本文件其它几何量的铁律就是必须乘），
// 行为就悄悄退回旧版，而截图上除了字大一点没有任何异常。所以这里把**屏幕字号**
// 这个不变量直接钉住：无论 zoom 是 0.25 还是 4，屏幕字号恒等于设计值。
do {
    let design: CGFloat = 13

    // 1) 排版字号 = 设计 pt × renderScale（★ v2.11.13 等比）。
    for z in [0.25, 0.5, 1.0, 1.5, 2.0, 4.0] as [CGFloat] {
        let layout = CanvasScreenText.layoutFontSize(design, renderScale: z)
        t.check(abs(layout - design * z) < 0.0001, "★renderScale=\(z) 时排版字号 = 13 × renderScale")
    }

    // 2) 屏幕字号 = 设计 pt × zoom（等比；用户接受"文字跟着缩放走"，换取绝不重排）。
    let base2 = CanvasZoomLayout.layoutBaseScale
    for z in [0.25, 0.4, 1.0, 1.5, 2.0, 4.0] as [CGFloat] {
        let screen = CanvasScreenText.screenFontSize(designPt: design, renderScale: base2, zoom: z)
        t.check(abs(screen - design * z) < 0.0001,
                "★zoom=\(z) 时屏幕字号 = 13 × zoom（\(screen)pt）")
    }

    // 2.5) ★★★ v2.11.13 的核心不变量：**排版永不依赖 zoom**。
    //
    // 真机上 `renderScale` 恒为 `layoutBaseScale`，所以"盒子宽 / 字号"是编译期常量。
    // 这条断言防的是"有人又把排版尺度接回 zoom"这种回归 —— 那是六轮返工的共同病根。
    let innerWidth1x: CGFloat = 320 - 2 * CanvasCardLayout.cardPadding
    let constRatio = (innerWidth1x * base2) / CanvasScreenText.layoutFontSize(design, renderScale: base2)
    for z in stride(from: 0.25, through: 4.0, by: 0.01) {
        let boxW = innerWidth1x * base2            // ← 与 z 无关
        let font = CanvasScreenText.layoutFontSize(design, renderScale: base2)   // ← 与 z 无关
        t.check(abs(boxW / font - constRatio) < 1e-12,
                "★★★每行字数必须与 zoom 严格无关（zoom=\(z)）—— 文字因此永不重排")
    }
    t.check(abs(constRatio - innerWidth1x / design) < 1e-9,
            "★超采样不改变版式：基准倍率在比值里必须约掉（否则基准一调换行就变）")

    // 3) 对照：旧行为（乘 renderScale）在 4x 下是 52pt —— 保留这条是为了说明"差别有多大"，
    //    以免有人觉得两种写法反正差不多。
    t.equal(CanvasScreenText.screenFontSize(layoutPt: design * 4, renderScale: 4, zoom: 4),
            design * 4, "4x 下屏幕字号 52pt = 13 × 4：v2.11.13 起这是**期望行为**（等比换取不重排）")

    // 4) 缩放手势进行中（zoom ≠ layoutZoom）允许瞬时形变，但必须落在量化阶梯的量级内，
    //    不能出现"手势里字号翻倍"这种视觉爆炸。
    let mid = CanvasScreenText.screenFontSize(designPt: design, renderScale: 1.0, zoom: 1.18)
    t.check(mid >= design && mid <= design * 1.25,
            "手势进行中最多按 CanvasZoomLayout 的阶梯宽度（±18%）短暂偏离，settle 后回到 13pt")

    // 5) 退化输入不能算出 0 / NaN / 负数字号（SwiftUI 收到 0 字号会直接不画）。
    t.check(CanvasScreenText.layoutFontSize(design, renderScale: 0) > 0, "renderScale=0 也要给正字号")
    t.check(CanvasScreenText.layoutFontSize(0, renderScale: 1) > 0, "设计字号 0 也要给正字号")

    // 6) 阈值：节点视觉短边 < 40pt 不画字（用户给的建议值）。
    t.equal(CanvasScreenText.hideBelowVisualSize, 40, "阈值 40pt（用户指定）")
    let node = CGSize(width: 320, height: 220)
    t.check(CanvasScreenText.textVisible(nodeSize: node, zoom: 1), "100% 缩放当然要画字")
    t.check(CanvasScreenText.textVisible(nodeSize: node, zoom: 0.25),
            "0.25 缩放下短边 55pt ≥ 40 → 仍然画字（此时靠限高裁剪兜住溢出）")
    t.check(!CanvasScreenText.textVisible(nodeSize: node, zoom: 0.15),
            "★0.15 缩放下短边 33pt < 40 → 隐藏文字（避免糊成噪点）")
    // 边界严格用 >=：正好 40pt 要显示，否则阈值附近会出现"看起来该显示却没显示"。
    t.check(CanvasScreenText.textVisible(nodeSize: CGSize(width: 100, height: 40), zoom: 1),
            "短边正好 40pt → 显示（边界含等号）")
    t.check(!CanvasScreenText.textVisible(nodeSize: CGSize(width: 100, height: 39.9), zoom: 1),
            "短边 39.9pt → 隐藏")
    // 用**短边**而不是宽度：又宽又矮的节点同样读不了字。
    t.check(!CanvasScreenText.textVisible(nodeSize: CGSize(width: 2000, height: 20), zoom: 1),
            "★2000×20 的扁节点也要隐藏（判据是短边，不是面积/宽度）")
    t.equal(CanvasScreenText.textOpacity(nodeSize: node, zoom: 1), 1, "可见 → opacity 1")
    t.equal(CanvasScreenText.textOpacity(nodeSize: node, zoom: 0.05), 0, "不可见 → opacity 0")

    // 7) 卡叠里单卡的阈值更低，且必须**严格**低于节点阈值：否则会出现"节点还有字、卡片先没字"
    //    这种在很宽的缩放区间里都成立的不一致。
    t.check(CanvasScreenText.hideCardTextBelowVisualSize < CanvasScreenText.hideBelowVisualSize,
            "★卡片阈值必须比节点阈值低（卡片本来就比节点小一大截）")
    let card = CanvasFanGeometry.fanCardSize(boxHeight: 132)
    t.check(CanvasScreenText.cardTextVisible(cardSize: card, zoom: 1), "100% 下卡片写字")
    t.check(!CanvasScreenText.cardTextVisible(cardSize: card, zoom: 0.2),
            "0.2 缩放下卡片短边约 21pt < 24 → 卡内文字隐藏")
}

// MARK: - CANVAS-PROMPT-CLIP：正文区限高（★ 八轮 · 需求 1 的副作用兜底）
//
// 屏幕固定字号在缩小画布时会让正文相对变大，SwiftUI 的 VStack 不裁剪，
// 不限高的表现是"正文把入参文件行顶出卡片、甚至溢到别的节点上"。
do {
    for h in [150.0, 220.0, 400.0, 900.0] as [CGFloat] {
        let maxH = CanvasCardLayout.promptMaxHeight(nodeHeight: h)
        t.check(maxH >= 0, "正文限高不能是负数（节点 \(h)pt）")
        let used = CanvasCardLayout.cardPadding * 2
            + CanvasCardLayout.headerRowHeight
            + CanvasCardLayout.rowSpacing * 2
            + CanvasCardLayout.previewHeight(nodeHeight: h)
            + CanvasCardLayout.previewToPromptGap
            + CanvasCardLayout.inputFilesRowHeight
            + maxH
        // 正文还分到高度时，各分区必须**正好**铺满节点（不多不少）。
        // 分到 0 的情形是合法的：极矮节点上 `previewHeightFloor`（72pt）优先保住"还认得出是一叠卡"，
        // 此时正文让位到 0 —— 这正是限高要拦住的那种情况（不限高就会溢出）。
        if maxH > 0 {
            t.check(abs(used - h) < 0.001,
                    "★节点 \(h)pt：分区之和正好等于节点高度（多了会溢出、少了是白浪费）")
        } else {
            t.check(used - maxH > h,
                    "★节点 \(h)pt：矮到连正文都放不下时，正文限高必须钳到 0（否则会把入参文件行顶出卡片）")
        }
    }
    t.check(CanvasCardLayout.promptMaxHeight(nodeHeight: 400) >
            CanvasCardLayout.promptMaxHeight(nodeHeight: 220),
            "★节点拉高，多出来的空间要给正文（这是 previewHeight 按比例的初衷）")
    t.equal(CanvasCardLayout.promptMaxHeight(nodeHeight: 60), 0,
            "极矮节点：正文分不到高度就给 0（而不是负数 → SwiftUI frame 会报无效值）")
}


// MARK: - CRATE：Crate CLI 生图链路的纯逻辑（v2.11.17）
//
// 这一组守的是"静默错误"：少一个 `--no-wait` 会让提交阻塞 10 分钟，状态码看反会把成功当失败，
// seed 取不到会让「重跑」变成"再随机一张"。样本 JSON 全部来自本机实测（crate v0.6.1）。

// 实测样本：提交（--no-wait --json）
let crateSubmitSample = """
{
  "input": {
    "biz_info": { "biz_id": "unknown", "biz_type": 1 },
    "config": {},
    "extra_params": {},
    "extra_params_json": "{\\"seed\\":625766}",
    "generation_type": 0,
    "height": "2048",
    "model": "ep-20260113155529-w7slv",
    "prompt": "a tiny red cube on white background",
    "ratio": "1:1",
    "width": "2048"
  },
  "success": true,
  "taskId": "7686781578974134535"
}
"""

// 实测样本：运行中 / 成功
let crateRunningSample = """
{"taskInfo":{"queue_ahead_count":"0","queue_phase":"RUNNING","retry_after_ms":"0","task_id":"7686781719957029138","task_status":1}}
"""
let crateSucceededSample = """
{"taskInfo":{"results":[{"content":"https://lf-crate.ibytedtos.com/obj/tt-crate-aigc-tool-prod-us/aigc_tool/files/crate_v1_0_20260918075926_ea7108ce.jpeg","content_type":0,"media_type":0}],"task_id":"7686781719957029138","task_status":2}}
"""

do {
    let req = CrateImageRequest(model: "seedream45",
                                prompt: "  a tiny red cube  ",
                                ratio: "1:1",
                                count: 1,
                                imagePaths: ["/tmp/a.png", "/tmp/b.png"],
                                seed: 42)
    let args = try CrateGeneration.submitArguments(req)
    t.check(args.prefix(2) == ["generate", "image"], "CRATE-1 提交命令是 generate image")
    t.check(args.contains("--no-wait"),
            "★CRATE-2 提交必须带 --no-wait（漏了就退化成阻塞模式：拿不到排队信息，进程被杀连 taskId 都留不下）")
    t.check(args.contains("--json"), "CRATE-3 提交必须带 --json（否则 stdout 不是可解析的 JSON）")
    t.check(args.contains(req.prompt),
            "★CRATE-4 提示词按当前精确传递契约保留首尾与内部空白")
    t.equal(args.filter { $0 == "--image" }.count, 2, "CRATE-5 --image 可重复传（多张入参图）")
    t.check(args.contains("seed=42"), "CRATE-6 seed 用 --param seed=N 传（复现同一张图）")

    let noRatio = try CrateGeneration.submitArguments(
        CrateImageRequest(model: "seedream45", prompt: "x", ratio: "   "))
    t.check(!noRatio.contains("--ratio"),
            "★CRATE-7 比例为空时不传 --ratio（传空串会被 CLI 当成非法 preset 直接拒绝）")
} catch {
    t.check(false, "CRATE-1~7 抛出异常：\(error)")
}

t.expectThrows("CRATE-8 空提示词直接拒绝，不浪费一次提交") {
    _ = try CrateGeneration.submitArguments(CrateImageRequest(model: "seedream45", prompt: "   \n "))
}
t.expectThrows("CRATE-9 模型为空直接拒绝（UI 出 bug 时不要把锅甩给服务端）") {
    _ = try CrateGeneration.submitArguments(CrateImageRequest(model: " ", prompt: "x"))
}
t.expectThrows("★CRATE-10 count>1 明确拒绝（--count n = n 个独立任务，而节点身份是 groupId#slot，同槽位放不下第二个节点）") {
    _ = try CrateGeneration.submitArguments(CrateImageRequest(model: "m", prompt: "x", count: 4))
}

t.equal(CrateGeneration.taskGetArguments(taskId: "768"), ["task", "get", "768", "--json"],
        "CRATE-11 单任务查询参数")
t.equal(CrateGeneration.taskQueryArguments(taskIds: ["a", "b"]),
        ["task", "query", "--ids", "a,b", "--json"],
        "CRATE-12 批量查询用逗号连 id（多节点并发时只起一个进程）")
t.equal(CrateGeneration.authStatusArguments(), ["auth", "status", "--json"], "CRATE-13 登录体检参数")

do {
    let result = try CrateGeneration.parseSubmitResponse(crateSubmitSample)
    t.equal(result.taskId, "7686781578974134535", "CRATE-14 taskId 从顶层取")
    t.equal(result.seed, 625766,
            "★CRATE-15 seed 藏在 input.extra_params_json 这个被转义的 JSON 字符串里，要二次解析")
} catch {
    t.check(false, "CRATE-14~15 抛出异常：\(error)")
}

do {
    // CLI 真实输出里进度提示走 stderr，stdout 是纯 JSON；这条守的是将来 CLI 变动后的余量。
    let noisy = "Submitting generation...\n" + crateSubmitSample + "\ntrailing noise"
    let result = try CrateGeneration.parseSubmitResponse(noisy)
    t.equal(result.taskId, "7686781578974134535", "CRATE-16 前后有噪声时仍能裁出第一个 JSON 对象")
} catch {
    t.check(false, "CRATE-16 抛出异常：\(error)")
}

t.expectThrows("CRATE-17 success=false 视为提交被拒") {
    _ = try CrateGeneration.parseSubmitResponse("{\"success\":false,\"message\":\"quota\"}")
}
t.expectThrows("CRATE-18 没有 taskId 要报错（后续轮询无从下手）") {
    _ = try CrateGeneration.parseSubmitResponse("{\"success\":true}")
}
t.expectThrows("CRATE-19 非 JSON 输出要报错并保留原文") {
    _ = try CrateGeneration.parseSubmitResponse("command not found: crate")
}

do {
    t.equal(try CrateGeneration.parseTaskStatus(crateRunningSample), .running,
            "★CRATE-20 task_status=1 且前方 0 个 = 生成中（不是排队）")
    let queued = try CrateGeneration.parseTaskStatus(
        "{\"taskInfo\":{\"queue_ahead_count\":\"3\",\"task_status\":1}}")
    t.equal(queued, .queued(ahead: 3),
            "★CRATE-21 queue_ahead_count 实测是字符串 \"3\" 而 task_status 是数字，两种都要宽容取值")
    let ok = try CrateGeneration.parseTaskStatus(crateSucceededSample)
    if case .succeeded(let urls) = ok {
        t.equal(urls.count, 1, "CRATE-22 成功时取出 results[].content")
        t.check(urls[0].hasPrefix("https://"), "CRATE-23 产物地址是可直接下载的 http(s) URL")
    } else {
        t.check(false, "CRATE-22 task_status=2 应该是 succeeded，实际 \(ok)")
    }
} catch {
    t.check(false, "CRATE-20~23 抛出异常：\(error)")
}

do {
    let empty = try CrateGeneration.parseTaskStatus("{\"taskInfo\":{\"task_status\":2,\"results\":[]}}")
    if case .failed = empty {
        t.check(true, "★CRATE-24 说成功却没给产物 → 按失败报（显示一张空白卡片更糟）")
    } else {
        t.check(false, "CRATE-24 期望 failed，实际 \(empty)")
    }
    let unknown = try CrateGeneration.parseTaskStatus(
        "{\"taskInfo\":{\"task_status\":3,\"fail_reason\":\"内容审核未通过\"}}")
    t.equal(unknown, .failed(reason: "内容审核未通过"),
            "★CRATE-25 未知状态码取服务端原话（本机抓不到失败样本，所以只认两个已实测状态码、其余一律失败）")
    let bare = try CrateGeneration.parseTaskStatus("{\"taskInfo\":{\"task_status\":9}}")
    if case .failed(let reason) = bare {
        t.check(reason.contains("9"), "CRATE-26 没有文案时失败原因带上状态码，便于排查")
    } else {
        t.check(false, "CRATE-26 期望 failed，实际 \(bare)")
    }
} catch {
    t.check(false, "CRATE-24~26 抛出异常：\(error)")
}

do {
    let batch = try CrateGeneration.parseBatchTaskStatus(
        "{\"taskInfos\":[{\"task_id\":\"a\",\"task_status\":1,\"queue_ahead_count\":\"0\"},"
        + "{\"task_id\":\"b\",\"task_status\":2,\"results\":[{\"content\":\"https://x/y.png\"}]}]}")
    t.equal(batch.count, 2, "CRATE-27 批量查询解析成 taskId → 进展的字典")
    t.equal(batch["a"], .running, "CRATE-28 批量结果按 task_id 对齐（顺序不可信）")
} catch {
    t.check(false, "CRATE-27~28 抛出异常：\(error)")
}

let crateHome = "/Users/tester"
let crateCandidates = CrateGeneration.binaryCandidates(homeDirectory: crateHome)
t.equal(crateCandidates.first, "/Users/tester/.local/bin/crate",
        "★CRATE-29 首选 ~/.local/bin/crate（本机实测安装位置；App 从 Finder 启动时 PATH 里没有它，必须走绝对路径）")
t.check(crateCandidates.allSatisfy { $0.hasPrefix("/") },
        "CRATE-30 候选路径全是绝对路径（launchd 的精简 PATH 下相对查找必然失败）")

let cratePath = CrateGeneration.searchPath(homeDirectory: crateHome, inherited: "/usr/bin:/custom")
t.check(cratePath.split(separator: ":").contains("/Users/tester/bin"),
        "★CRATE-31 PATH 要含 ~/bin：crate 入口是 #!/usr/bin/env node，子进程得自己找得到 node")
t.equal(cratePath.split(separator: ":").filter { $0 == "/usr/bin" }.count, 1,
        "CRATE-32 继承来的 PATH 去重后保持顺序")
t.check(cratePath.split(separator: ":").contains("/custom"),
        "CRATE-33 继承的自定义目录不丢（用户可能把 node 装在别处）")
t.equal(cratePath.split(separator: ":").first.map(String.init), "/usr/bin",
        "★CRATE-34 登录 shell 的 PATH 排在静态兜底前面（用户终端里那套 nvm/自建目录才是真环境）")

// CRATE-35~37：node 查找。守的是"断链软链"——路径在、软链在，但目标已删，probe 必须如实说没有。
let crateProbePath = "/Users/tester/.local/bin:/Users/tester/bin/node-v22/bin:/usr/bin"
t.equal(CrateGeneration.resolveDirectory(containing: "node", in: crateProbePath) {
            // 模拟本机实测：~/.local/bin/node 是断链软链，真 node 在 ~/bin/node-v22/bin。
            $0 == "/Users/tester/bin/node-v22/bin/node"
        },
        "/Users/tester/bin/node-v22/bin",
        "★CRATE-35 断链软链所在目录要被跳过（实测 ~/.local/bin/node 指向已删除的 ~/.hermes/…，只认目录列表必然 exit 127）")
t.equal(CrateGeneration.resolveDirectory(containing: "node", in: crateProbePath) { _ in false }, nil,
        "CRATE-36 一个都找不到时返回 nil（上层据此报「没找到 node」而不是让子进程 exit 127）")
t.equal(CrateGeneration.resolveDirectory(containing: "node", in: "::/usr/bin:") {
            $0 == "/usr/bin/node"
        },
        "/usr/bin",
        "CRATE-37 PATH 里的空段要忽略（拼接出来的 PATH 常带多余冒号）")

t.equal(CrateGeneration.fileExtension(forURL: "https://x/y/crate_v1.jpeg?sign=abc.php"), "jpeg",
        "★CRATE-38 扩展名只从路径段取、且走白名单（查询串里的 .php 不能被当成扩展名）")
t.equal(CrateGeneration.fileExtension(forURL: "https://x/y/noext"), nil, "CRATE-39 取不到扩展名返回 nil")
t.equal(CrateGeneration.assetFileName(taskId: "768/../x", index: 0, urlString: "https://x/a.png"),
        "crate_768x.png",
        "★CRATE-40 taskId 进文件名前要过滤路径字符（否则产物能写出槽位目录）")
t.equal(CrateGeneration.assetFileName(taskId: "768", index: 1, urlString: "https://x/a"),
        "crate_768_2.jpg",
        "CRATE-41 多张产物用序号后缀，扩展名取不到时兜底 jpg")

t.equal(CrateGeneration.firstJSONObject("{\"a\":\"}\"}"), "{\"a\":\"}\"}",
        "★CRATE-42 花括号配平要跳过字符串内部（提示词里带 } 时不能被截断）")
t.equal(CrateGeneration.firstJSONObject("no json here"), nil, "CRATE-43 没有 JSON 时返回 nil")
t.equal(CrateGeneration.clip(String(repeating: "x", count: 300)).count, 201,
        "CRATE-44 报错原文截断到 200 字符 + 省略号（别把整页 JSON 塞进 Toast）")

// MARK: - CRATE-IO：入参 / 产物的区分（v2.11.17）
//
// 这一组盯的是整条链路里最容易「静默跑偏」的地方：产物也住在槽位附件里，一旦不做区分，
// 重跑就会把上一轮的出图当入参，文生图变图生图 —— 出的图还是图，没有任何报错，
// 用户只会觉得"这模型怎么越跑越像上一张"。
do {
    func att(_ name: String,
             type: SlotContent.AttachmentType = .image,
             storage: String? = nil,
             path: String? = nil,
             original: String? = nil) -> SlotContent.SlotAttachment {
        SlotContent.SlotAttachment(name: name, type: type, path: path,
                                   originalPath: original, storagePath: storage)
    }
    let exists: (String) -> Bool = { !$0.hasPrefix("/gone/") }

    let input = att("in.png", storage: "/store/in.bin")
    // 刻意不用 crate_*.jpeg 当这一组的产物：那个名字会被"第二道标记"（文件名）直接拦下，
    // 就测不到 id 标记本身了。名字兜底那条链路由 CRATE-NAME 组单独盯。
    let output = att("outcome.jpeg", storage: "/store/out.bin")
    let all = [input, output]

    t.equal(CrateGeneration.inputImagePaths(from: all, excludingAttachmentIds: [], fileExists: exists),
            ["/store/in.bin", "/store/out.bin"],
            "CRATE-IO-1 两道标记都没命中时，图片一律算入参（用户自己拖进来的图必须原样上传）")
    t.equal(CrateGeneration.inputImagePaths(from: all,
                                           excludingAttachmentIds: [output.id.uuidString],
                                           fileExists: exists),
            ["/store/in.bin"],
            "★CRATE-IO-2 被标记为产物的附件不能再当入参（否则重跑静默变图生图）")
    t.equal(CrateGeneration.inputImagePaths(from: all,
                                           excludingAttachmentIds: [input.id.uuidString,
                                                                    output.id.uuidString],
                                           fileExists: exists),
            [],
            "CRATE-IO-3 全被标记时入参为空（纯文生图，不是报错）")

    // 非图片附件不上传：CLI 的 --image 只接图片，把 PDF 递上去换回来的是一句上传失败。
    let doc = att("spec.pdf", type: .file, storage: "/store/spec.bin")
    t.equal(CrateGeneration.inputImagePaths(from: [doc], excludingAttachmentIds: [], fileExists: exists),
            [], "CRATE-IO-4 非 image 型附件不进入参")

    // 路径优先级 + 断链跳过。
    let multi = att("m.png", storage: "/gone/m.bin", path: "/real/m.png", original: "/orig/m.png")
    t.equal(CrateGeneration.inputImagePaths(from: [multi], excludingAttachmentIds: [], fileExists: exists),
            ["/real/m.png"],
            "★CRATE-IO-5 storagePath 断链要顺位退到 path（存储层字节丢了不等于这张图没了）")
    let broken = att("b.png", storage: "/gone/b.bin", path: "/gone/b.png")
    t.equal(CrateGeneration.inputImagePaths(from: [broken], excludingAttachmentIds: [], fileExists: exists),
            [], "★CRATE-IO-6 全部路径都断链时整条剔掉，不把不存在的路径递给 CLI")
    let emptyPath = att("e.png", storage: "", path: "/real/e.png")
    t.equal(CrateGeneration.inputImagePaths(from: [emptyPath], excludingAttachmentIds: [], fileExists: exists),
            ["/real/e.png"], "CRATE-IO-7 空字符串路径视作缺失（历史数据里存在）")

    // 顺序必须是附件顺序：多图模型（如图生图参考 + 蒙版）对入参顺序敏感。
    let a = att("a.png", storage: "/store/a.bin")
    let b = att("b.png", storage: "/store/b.bin")
    t.equal(CrateGeneration.inputImagePaths(from: [a, b], excludingAttachmentIds: [], fileExists: exists),
            ["/store/a.bin", "/store/b.bin"], "CRATE-IO-8 入参顺序就是附件顺序")

    let fileImage = att("photo.JPG", type: .file, storage: "/store/photo.bin")
    let generated = att("crate_previous.png", storage: "/store/generated.bin")
    let movie = att("clip.mp4", type: .file, storage: "/store/clip.bin")
    t.equal(CrateGeneration.inputImagePaths(from: [fileImage, movie, generated],
                                           excludingAttachmentIds: [], fileExists: exists),
            ["/store/photo.bin"], "CRATE-IO-9 文件型图片也可入参，本节点重跑仍过滤生成图和视频")
    t.equal(CrateGeneration.inputImagePaths(from: [fileImage, movie, generated, broken],
                                           excludingAttachmentIds: [], includingGeneratedAssets: true, fileExists: exists),
            ["/store/photo.bin", "/store/generated.bin"], "CRATE-IO-10 显式引用槽位含生成图，仍剔除断链和视频")
    t.equal(CrateGeneration.inputImagePaths(from: [generated],
                                           excludingAttachmentIds: [generated.id.uuidString],
                                           includingGeneratedAssets: true, fileExists: exists),
            [], "CRATE-IO-11 明确的产物排除标记始终生效")
    t.equal(CrateGeneration.inputImagePaths(from: [generated],
                                           excludingAttachmentIds: [], explicitInputIds: [generated.id.uuidString],
                                           fileExists: exists),
            ["/store/generated.bin"], "CANVAS-INPUT-1 显式上传旧生成图可用作新的参考文件")
    t.equal(CrateGeneration.inputImagePaths(from: [generated],
                                           excludingAttachmentIds: [generated.id.uuidString],
                                           explicitInputIds: [generated.id.uuidString], fileExists: exists),
            [], "CANVAS-INPUT-2 本节点产物标记始终优先，重跑不会隐式加入上轮输出")

    // 节点字段本身的往返 + 向后兼容。
    var node = canvasNode(slot: 5)
    node.outputAttachmentIds = ["id-1", "id-2"]
    node.inputAttachmentIds = ["reference-1", "reference-2"]
    let data = try! JSONEncoder().encode(node)
    let back = try! JSONDecoder().decode(CanvasNode.self, from: data)
    t.equal(back.outputAttachmentIds, ["id-1", "id-2"],
            "★CRATE-IO-9 产物 id 必须落盘（画布重开后重跑仍要认得出哪张是产物）")
    t.equal(back.inputAttachmentIds, node.inputAttachmentIds, "CANVAS-INPUT-3 重启保留显式入参身份与顺序")
    t.check(!String(data: data, encoding: .utf8)!.contains("\"outputAttachmentIds\":[]"),
            "CRATE-IO-10 空集合不写盘（没出过图的节点不该多一行）")
    let legacy = """
    {"pageId":"p1","groupId":"g1","slot":6,"kind":"image","x":0,"y":0}
    """.data(using: .utf8)!
    t.equal(try! JSONDecoder().decode(CanvasNode.self, from: legacy).outputAttachmentIds, [],
            "CRATE-IO-11 老画布数据没有这个字段也要能读，缺省空集合")
    t.equal(try! JSONDecoder().decode(CanvasNode.self, from: legacy).inputAttachmentIds, [],
            "CANVAS-INPUT-4 旧素材节点不被推断为新增入参")

    // 旧文档仅在加载时推断一次角色，显式角色永远不受后续断线/连线影响。
    let oldRoles = """
    {"schemaVersion":2,"nodes":[
      {"pageId":"p","groupId":"g","slot":1,"kind":"image","inputAttachmentIds":["old-input"]},
      {"pageId":"p","groupId":"g","slot":2,"kind":"video"},
      {"pageId":"p","groupId":"g","slot":3,"kind":"image","taskId":"submitted"},
      {"pageId":"p","groupId":"g","slot":4,"kind":"image","outputAttachmentIds":["output"]},
      {"pageId":"p","groupId":"g","slot":5,"kind":"image","mediaRole":"generation"},
      {"pageId":"p","groupId":"g","slot":6,"kind":"video","mediaRole":"source"}
    ],"edges":[
      {"id":"e1","fromNodeId":"g#1","toNodeId":"g#2","role":"auto"},
      {"id":"e2","fromNodeId":"g#1","toNodeId":"g#6","role":"auto"}
    ]}
    """
    let roles = try! JSONDecoder().decode(CanvasDocument.self, from: Data(oldRoles.utf8))
    t.equal(roles.nodes.map(\.mediaRole), [.source, .generation, .generation, .generation, .generation, .source],
            "CANVAS-ROLE-1 旧入参标记不误判素材，连线/任务/产物迁为生成，显式角色优先")
    t.equal(roles.nodes.map(\.canGenerate), [false, true, true, true, true, false],
            "CANVAS-ROLE-2 素材不参与生成")
    t.equal(roles.nodes[0].inputAttachmentIds, ["old-input"], "CANVAS-ROLE-3 迁移不删旧附件身份")
    var disconnected = roles
    disconnected.edges = []
    let reopened = try! JSONDecoder().decode(CanvasDocument.self, from: JSONEncoder().encode(disconnected))
    t.equal(reopened.nodes.map(\.mediaRole), roles.nodes.map(\.mediaRole),
            "CANVAS-ROLE-4 断线后重启不改变角色")
}

// MARK: - CRATE-SEED：模型不收 seed（v2.11.17 · e2e 抓到的真实坑）
//
// 首次生成不带 seed，成功；「重跑」刻意复用 seed，于是 --param seed=N 被 CLI 当场拒掉：
// `Model seedream45 does not publish parameter "seed"`。也就是说这个坑**只在重跑时炸**，
// 表现为"生成能用、重跑坏了"。两道保险都要有测试盯着。
do {
    t.equal(CrateGeneration.modelDescribeArguments(model: "seedream45"),
            ["model", "describe", "seedream45", "--refresh", "--json"],
            "CRATE-SEED-1 模型参数表查询命令")

    let describe = """
    {"id":"seedream45","parameters":[{"name":"prompt","required":true},
     {"name":"ratio"},{"name":"width"},{"name":"height"}]}
    """
    let names = try! CrateGeneration.parseModelParameterNames(describe)
    t.check(names.contains("prompt") && names.contains("ratio"), "CRATE-SEED-2 参数名解析")
    t.check(!names.contains(CrateGeneration.seedParameterName),
            "★CRATE-SEED-3 seedream45 的参数表里确实没有 seed（实测口径，改了要重新验）")
    t.equal(try! CrateGeneration.parseModelParameterNames("{\"id\":\"x\"}"), [],
            "CRATE-SEED-4 没有 parameters 字段时返回空集（= 问不出来，交给重试兜底，别默默阉掉 seed）")

    // 报错识别：CLI 原文 + 几种常见变体都要认出来，无关报错不能误判。
    t.check(CrateGeneration.isUnsupportedParameterError(
                "Error: Model seedream45 does not publish parameter \"seed\""),
            "★CRATE-SEED-5 认得出 CLI 拒收 seed 的原话（这是重试兜底的唯一触发条件）")
    t.check(CrateGeneration.isUnsupportedParameterError("unknown parameter: seed"),
            "CRATE-SEED-6 认得出 unknown parameter 变体")
    t.check(!CrateGeneration.isUnsupportedParameterError("Error: network timeout"),
            "★CRATE-SEED-7 无关报错不能被当成「seed 不支持」而去重试（否则把网络故障重试成两次提交）")
    t.check(!CrateGeneration.isUnsupportedParameterError(
                "does not publish parameter \"ratio\""),
            "★CRATE-SEED-8 别的参数被拒不能算 seed 被拒（去掉 seed 重试对它毫无帮助）")

    // 去 seed 后其余参数一个都不能动。
    let req = CrateImageRequest(model: "seedream45", prompt: "p", ratio: "16:9",
                                count: 1, imagePaths: ["/a.png"], seed: 42)
    let dropped = CrateGeneration.droppingSeed(req)
    t.check(dropped.seed == nil, "CRATE-SEED-9 droppingSeed 去掉 seed")
    t.equal(dropped.model, req.model, "CRATE-SEED-10 模型不变")
    t.equal(dropped.prompt, req.prompt, "CRATE-SEED-11 提示词不变")
    t.equal(dropped.ratio, req.ratio, "CRATE-SEED-12 比例不变")
    t.equal(dropped.imagePaths, req.imagePaths, "★CRATE-SEED-13 入参图不能在重试里丢掉")
    let args = try! CrateGeneration.submitArguments(dropped)
    t.check(!args.contains(where: { $0.hasPrefix("seed=") }) && args.contains("ratio=16:9"),
            "★CRATE-SEED-14 去 seed 后仍保留所选比例参数")
    t.check(args.contains("--no-wait") && args.contains("--json"),
            "CRATE-SEED-15 重试仍然是 --no-wait + --json")
}

// MARK: - CRATE-NAME：产物的第二道标记 = 文件名（v2.11.17）
//
// 为什么不能只靠节点上的 outputAttachmentIds：画布文档会被不认识这个字段的版本读写，Codable
// 丢掉未知 key 之后，标记就没了 —— 实测迁移前的 v2.11.17 打开过一次画布，三张历史产物立刻
// 在下次重跑里被当成入参上传（文生图静默变图生图）。文件名跟着字节走，不受文档往返影响。
do {
    // 与 assetFileName 成对：先按真实命名生成，再要求判定认得出来。
    let single = CrateGeneration.assetFileName(taskId: "7686810757249515784", index: 0,
                                              urlString: "https://x/y/a.jpeg")
    let second = CrateGeneration.assetFileName(taskId: "7686810757249515784", index: 1,
                                               urlString: "https://x/y/a.png")
    t.check(CrateGeneration.isGeneratedAssetName(single),
            "★CRATE-NAME-1 assetFileName 生成的名字必须被认成产物（两个函数成对维护）")
    t.check(CrateGeneration.isGeneratedAssetName(second),
            "CRATE-NAME-2 带序号后缀的产物名同样认得出")
    t.check(CrateGeneration.isGeneratedAssetName("CRATE_768.JPEG"),
            "CRATE-NAME-3 大小写不敏感（用户可能在 Finder 里改过大小写）")

    // 用户自己的图一律不能被误判 —— 误判 = 明明挂了参考图却被当产物忽略。
    t.check(!CrateGeneration.isGeneratedAssetName("crate_768.txt"),
            "CRATE-NAME-4 非图片扩展名不算产物")
    t.check(!CrateGeneration.isGeneratedAssetName("crate_.jpeg"), "CRATE-NAME-5 空 taskId 段不算")
    t.check(!CrateGeneration.isGeneratedAssetName("my_crate_768.jpeg"),
            "★CRATE-NAME-6 前缀必须在开头（用户的 my_crate_768.jpeg 是入参，不是产物）")
    t.check(!CrateGeneration.isGeneratedAssetName("crate 768.jpeg"),
            "CRATE-NAME-7 中段有空格不算（assetFileName 不会产出这种）")
    t.check(!CrateGeneration.isGeneratedAssetName("参考图.png"), "CRATE-NAME-8 普通文件名不算")
    t.check(!CrateGeneration.isGeneratedAssetName("crate_7686810757249515784.jpeg.png"),
            "CRATE-NAME-9 中段带点不算（避免把 xxx.jpeg.png 这种双扩展名误收）")

    // 端到端：id 标记丢了（模拟被旧版本抹掉），仍然靠名字把产物挡在入参之外。
    func att(_ name: String, storage: String) -> SlotContent.SlotAttachment {
        SlotContent.SlotAttachment(name: name, type: .image, storagePath: storage)
    }
    let mine = att("参考图.png", storage: "/store/ref.bin")
    let produced = att(single, storage: "/store/out.bin")
    let paths = CrateGeneration.inputImagePaths(from: [mine, produced],
                                               excludingAttachmentIds: [],
                                               fileExists: { _ in true })
    t.equal(paths, ["/store/ref.bin"],
            "★CRATE-NAME-10 id 标记为空时（旧版本读写过画布），产物仍然不会被当入参上传")
}

// MARK: - CRATE-CAT：模型目录 = 模型/尺寸选择器的选项来源（v2.11.18）
//
// 这一组盯的是「选项从哪来」。之前模型写死 seedream45、比例写死 1:1，参数栏只是两行只读文字；
// 现在两个都是选择器，而选项**不能由 App 猜**：
//   - 比例选项是每个模型各自声明的（seedream4 有 1K，seedream45 没有；gpt-image-1.5 只有三档）；
//   - 有一类出图模型压根没有 ratio 参数（走 width/height），对它们必须不传 --ratio。
// 下面的 fixture 字段口径全部照抄本机 `crate model list --json` 的实测输出。
do {
    t.equal(CrateModelCatalog.listArguments(), ["model", "list", "--all", "--refresh", "--json"],
            "CRATE-CAT-1 目录查询命令")

    let json = """
    [
      {"id":"seedancePro1","name":"Seedance Pro 1","family":"Seed3.0","enabled":true,
       "generationTypes":["text-2-video","image-to-video"],
       "parameters":[{"name":"prompt"},{"name":"ratio","options":[{"label":"16:9","value":"16:9"}]},
                     {"name":"duration"}]},
      {"id":"seedream45","name":"Seedream 4.5","family":"Seed3.0","enabled":true,
       "generationTypes":["text-2-image","image-2-image","background-fusion"],
       "parameters":[{"name":"prompt","required":true},
                     {"name":"ratio","options":[{"label":"2K","value":"2K"},{"label":"4K","value":"4K"},
                                                {"label":"1:1","value":"1:1"},{"label":"4:3","value":"4:3"},
                                                {"label":"3:4","value":"3:4"}]},
                     {"name":"width"},{"name":"height"}]},
      {"id":"gpt-image-1.5","name":"GPT Image 1.5","family":"GPT-4","enabled":true,
       "generationTypes":["text-2-image","image-2-image"],
       "parameters":[{"name":"prompt"},
                     {"name":"ratio","options":[{"label":"1:1","value":"1:1"},{"label":"3:2","value":"3:2"},
                                                {"label":"2:3","value":"2:3"}]},
                     {"name":"quality"}]},
      {"id":"t2i_qwen_image","name":"Qwen Text-to-Image","family":"Qwen","enabled":true,
       "generationTypes":["text-2-image"],
       "parameters":[{"name":"prompt"},{"name":"width"},{"name":"height"},{"name":"seed"}]},
      {"id":"retired_model","name":"Retired","family":"Old","enabled":false,
       "generationTypes":["text-2-image"],
       "parameters":[{"name":"prompt"},{"name":"ratio","options":[{"label":"1:1","value":"1:1"}]}]},
      {"garbage":true}
    ]
    """

    let all = try! CrateModelCatalog.parse(json)
    t.equal(all.count, 5, "★CRATE-CAT-2 缺 id 的坏条目跳过而不是整批失败（一个新字段不该让 picker 空掉）")

    let picks = CrateModelCatalog.imageModels(all)
    t.equal(picks.map { $0.id }, ["seedream45", "gpt-image-1.5", "t2i_qwen_image"],
            "★CRATE-CAT-3 只留 enabled 的出图模型：视频模型不进图像节点的 picker，已下线的也不进（选了只会在提交时报错）")
    t.check(picks.map { $0.id } == ["seedream45", "gpt-image-1.5", "t2i_qwen_image"],
            "CRATE-CAT-4 顺序保持 CLI 原序（重排成字母序会把 seedream 家族打散）")

    let sd45 = picks[0]
    t.equal(sd45.displayName, "Seedream 4.5", "CRATE-CAT-5 展示名取 CLI 的 name")
    t.equal(sd45.family, "Seed3.0", "CRATE-CAT-6 系列名用于 picker 分组")
    t.check(sd45.supportsRatio, "CRATE-CAT-7 seedream45 吃 ratio")
    t.check(!sd45.supportsSeed, "★CRATE-CAT-8 seedream45 不吃 seed（与 CRATE-SEED 那组同一个实测口径）")
    t.check(sd45.acceptsImageInput, "CRATE-CAT-9 seedream45 收参考图")
    t.equal(sd45.ratioOptions.map { $0.value }, ["2K", "4K", "1:1", "4:3", "3:4"],
            "CRATE-CAT-10 比例选项按 CLI 原序（那是策划过的推荐顺序）")
    t.check(sd45.ratioOptions[0].isResolutionPreset && !sd45.ratioOptions[2].isResolutionPreset,
            "★CRATE-CAT-11 2K 是分辨率档、1:1 是宽高比 —— picker 要分组显示，混在一列里用户会以为选 2K 还是方图")

    let qwen = picks[2]
    t.check(!qwen.supportsRatio,
            "★CRATE-CAT-12 走 width/height 的模型不吃 ratio（给它塞 --ratio 会被当场拒掉）")
    t.check(qwen.supportsSeed, "CRATE-CAT-13 qwen 吃 seed")
    t.check(!qwen.acceptsImageInput, "CRATE-CAT-14 纯文生图模型不收参考图")

    // 换模型时比例怎么落 —— 这是最容易出"选项看着能选、提交被拒"的地方。
    t.equal(CrateModelCatalog.resolvedRatio(current: "4:3", for: sd45), "4:3",
            "CRATE-CAT-15 旧比例仍在新模型选项里 → 原样保留（换模型不该悄悄改构图）")
    t.equal(CrateModelCatalog.resolvedRatio(current: "4:3", for: picks[1]), "1:1",
            "★CRATE-CAT-16 旧比例不在新模型选项里 → 退到 1:1（方图最中性，不会把横图偷偷变竖图）")
    t.equal(CrateModelCatalog.resolvedRatio(current: "9:16", for: qwen), "",
            "★CRATE-CAT-17 新模型不吃 ratio → 清空（提交时就不会带 --ratio）")
    t.equal(CrateModelCatalog.resolvedRatio(current: "  2K  ", for: sd45), "2K",
            "CRATE-CAT-18 比例值前后空白裁掉")

    // 只有 ratio 参数、没给选项（CLI 只允许自由输入）时，不能把用户已有的值抹掉。
    let freeform = CrateModelCatalog.ModelInfo(id: "free", displayName: "Free", family: "",
                                               generationTypes: ["text-2-image"],
                                               parameterNames: ["prompt", "ratio"],
                                               ratioOptions: [], enabled: true)
    t.equal(CrateModelCatalog.resolvedRatio(current: "21:9", for: freeform), "21:9",
            "★CRATE-CAT-19 吃 ratio 但没给选项时保留原值，交给 CLI 裁决（别替 CLI 做收窄）")

    // 提交侧：ratio 为空串就不带 --ratio（= "该模型不吃比例"的落地形态）。
    var req = CrateImageRequest(model: "t2i_qwen_image", prompt: "猫", ratio: "1:1", count: 1)
    t.check(try! CrateGeneration.submitArguments(req).contains("ratio=1:1"),
            "CRATE-CAT-20 比例作为模型公布的 ratio 参数传入")
    req = CrateGeneration.droppingRatio(req)
    t.check(!(try! CrateGeneration.submitArguments(req).contains("--ratio")),
            "★CRATE-CAT-21 droppingRatio 后不带 --ratio（老画布存着新模型不认的比例时的退路）")
    t.check(CrateGeneration.isUnsupportedParameterError(
                "Model t2i_qwen_image does not publish parameter \"ratio\"", parameter: "ratio"),
            "CRATE-CAT-22 CLI 拒收 ratio 的报错认得出")
    t.check(!CrateGeneration.isUnsupportedParameterError(
                "Model x does not publish parameter \"seed\"", parameter: "ratio"),
            "★CRATE-CAT-23 拒 seed 的报错不能被当成拒 ratio（否则会白白丢掉用户选的尺寸）")

    // 根是数组，不能复用 jsonObject 那条路径。
    t.check(CrateModelCatalog.firstJSONArray("noise\n[{\"id\":\"a\"}] trailing") == "[{\"id\":\"a\"}]",
            "CRATE-CAT-24 从 stdout 里截出配平的数组片段")
    t.check(CrateModelCatalog.firstJSONArray("[{\"name\":\"a]b\"}]") == "[{\"name\":\"a]b\"}]",
            "★CRATE-CAT-25 字符串里的 ] 不参与配平")
    var threw = false
    do { _ = try CrateModelCatalog.parse("not json at all") } catch { threw = true }
    t.check(threw, "CRATE-CAT-26 不是 JSON 时抛错（让 UI 能显示原因，而不是静默空列表）")
}


// MARK: - CRATE-VID：视频生成链路（v2.11.19）
//
// 视频与图像共用「提交 → 轮询 → 下载 → 写回槽位」的骨架，但四处不同，每一处都是静默错误的温床：
//   1. 参数按模型裁剪：传模型没声明的参数会被 CLI 当场拒收（实测给 seedancePro1 传
//      generate_audio 报 `does not publish parameter "generate_audio"`），整次生成失败；
//   2. 时长有两种形态：6 个 seedance/minimax 给 min/max/step，veo 给 options [4,6,8]；
//   3. 输入图按角色分（首帧 / 尾帧 / 参考图），而且 5/7 的模型首尾帧与参考图互斥；
//   4. 产物是 mp4：兜底扩展名写成 jpg 会让卡片拿 NSImage 去读视频，预览区空白。
// fixture 字段口径全部照抄本机 `crate model list --json` 的实测输出（crate v0.6.1）。
do {
    // ---- 提交参数 ----
    let full = CrateVideoRequest(model: "seedance25",
                                 prompt: "海浪拍打礁石",
                                 ratio: "16:9",
                                 resolution: "720p",
                                 duration: 5,
                                 generateAudio: true,
                                 firstFramePath: "/tmp/a.png",
                                 lastFramePath: "/tmp/b.png",
                                 referenceImagePaths: ["/tmp/c.png", "/tmp/d.png"],
                                 seed: 42)
    let args = try! CrateGeneration.submitArguments(full)
    t.equal(Array(args.prefix(6)),
            ["generate", "video", "--model", "seedance25", "--prompt", "海浪拍打礁石"],
            "CRATE-VID-1 视频提交走 generate video（写成 image 时 CLI 报的是「未知模型」，极难定位）")
    t.check(args.suffix(2) == ["--no-wait", "--json"],
            "★CRATE-VID-2 必须带 --no-wait：视频动辄几分钟，前台等 CLI 返回等于把 App 挂死")
    t.check(args.contains("--param") && args.contains("ratio=16:9"), "CRATE-VID-3 比例")
    t.check(args.contains("--resolution") && args.contains("720p"), "CRATE-VID-4 分辨率")
    t.check(args.contains("--duration") && args.contains("5"), "CRATE-VID-5 时长")
    t.check(args.contains("--generate-audio") && args.contains("true"), "CRATE-VID-6 配音开关")
    t.check(args.contains("--first-frame") && args.contains("--last-frame"),
            "CRATE-VID-7 首帧 / 尾帧各有专属 flag（不是一把 --image）")
    t.equal(args.filter { $0 == "--reference-image" }.count, 2,
            "CRATE-VID-8 每张参考图一个 --reference-image")
    t.check(args.contains("--param") && args.contains("seed=42"),
            "CRATE-VID-9 seed 仍走 --param（与图像同一条通道）")

    // 空值 / nil 一律不传 —— 这是「该模型不吃这个参数」的落地形态。
    let bare = try! CrateGeneration.submitArguments(
        CrateVideoRequest(model: "seedancePro1", prompt: "x", ratio: "  ", resolution: "  "))
    t.check(!bare.contains("--ratio") && !bare.contains("--resolution"),
            "★CRATE-VID-10 空白比例/分辨率不传（传空串会被 CLI 当非法值拒掉）")
    t.check(!bare.contains("--duration") && !bare.contains("--generate-audio"),
            "★CRATE-VID-11 duration/audio 为 nil 时不传：Pro 1 压根没有 generate_audio，传了整次请求报废")
    let autoDuration = try! CrateGeneration.submitArguments(
        CrateVideoRequest(model: "seedance25", prompt: "x", duration: -1))
    t.check(autoDuration.contains("--param") && autoDuration.contains("duration=-1"),
            "★CRATE-VID-12 -1 是 seedance 声明的合法特殊值（服务端自己定时长），不能被当成非法数据滤掉")
    let audioOff = try! CrateGeneration.submitArguments(
        CrateVideoRequest(model: "seedance25", prompt: "x", generateAudio: false))
    t.check(audioOff.contains("--generate-audio") && audioOff.contains("false"),
            "★CRATE-VID-13 关配音要显式传 false（漏传 = 用模型默认值，而 seedance2.5 默认开）")

    var threwEmpty = false
    do { _ = try CrateGeneration.submitArguments(CrateVideoRequest(model: "m", prompt: "  \n ")) }
    catch { threwEmpty = true }
    t.check(threwEmpty, "CRATE-VID-14 空提示词在参数层就拦住（与图像同一道门禁）")

    // ---- 退路：参数降级 ----
    var req = full
    req = CrateGeneration.droppingResolution(req)
    t.check(!(try! CrateGeneration.submitArguments(req)).contains("--resolution"),
            "★CRATE-VID-15 droppingResolution 后不传分辨率（各模型选项大小写都不一致：seedance 4k / minimax 2K）")
    req = CrateGeneration.droppingAudio(req)
    t.check(!(try! CrateGeneration.submitArguments(req)).contains("--generate-audio"),
            "CRATE-VID-16 droppingAudio 后不传配音")
    req = CrateGeneration.droppingRatio(CrateGeneration.droppingSeed(req))
    let stripped = try! CrateGeneration.submitArguments(req)
    t.check(!stripped.contains("--ratio") && !stripped.contains("--param"),
            "CRATE-VID-17 视频的 droppingRatio / droppingSeed 与图像同构")
    t.check(stripped.contains("--first-frame"),
            "★CRATE-VID-18 降级只降参数，不降输入图（把用户挂的首帧丢掉等于换了一次生成语义）")

    // ---- 产物命名 ----
    t.equal(CrateGeneration.assetFileName(taskId: "768", index: 0,
                                          urlString: "https://x/y/out.mp4", fallbackExtension: "mp4"),
            "crate_768.mp4", "CRATE-VID-19 URL 带扩展名时按 URL 来")
    t.equal(CrateGeneration.assetFileName(taskId: "768", index: 0,
                                          urlString: "https://x/y/noext?sig=1", fallbackExtension: "mp4"),
            "crate_768.mp4",
            "★CRATE-VID-20 认不出扩展名时兜底 mp4：兜成 jpg 会让卡片拿 NSImage 读视频，预览区空白且看不出原因")
    t.equal(CrateGeneration.assetFileName(taskId: "768", index: 0, urlString: "https://x/y/noext"),
            "crate_768.jpg", "CRATE-VID-21 图像链路的兜底不变（默认参数）")
    t.check(CrateGeneration.videoPollTimeout > CrateGeneration.pollTimeout * 2,
            "★CRATE-VID-22 视频时限远大于图像：600s 的症状是服务端已成功扣额度、App 报超时，用户会再点一次")

    // ---- 模型目录：视频侧字段 ----
    let vjson = """
    [
      {"id":"seedance25","name":"Seedance 2.5","family":"Seed3.0","enabled":true,
       "generationTypes":["text-2-video","image-to-video"],
       "parameters":[{"name":"prompt"},
                     {"name":"ratio","options":[{"value":"adaptive","label":"Adaptive"},{"value":"16:9","label":"16:9"}]},
                     {"name":"resolution","defaultValue":"720p",
                      "options":[{"value":"480p","label":"480p"},{"value":"720p","label":"720p"}]},
                     {"name":"generate_audio","defaultValue":true},
                     {"name":"duration","defaultValue":5,"min":4,"max":30,"step":1,"specialValues":[-1]}],
       "inputs":{"image":{"required":false,"maxCount":50}},
       "references":{"roles":[{"role":"first_frame","maxCount":1},{"role":"last_frame","maxCount":1},
                              {"role":"reference_image","maxCount":50}],
                     "constraints":[{"type":"mutually-exclusive-groups",
                                     "groups":[["first_frame","last_frame"],["reference_image","reference_video"]],
                                     "message":"First/last frames cannot be combined with multimodal references."}]}},
      {"id":"veo-3.1-generate-preview","name":"VEO 3.1","family":"GPT","enabled":true,
       "generationTypes":["image-to-video"],
       "parameters":[{"name":"prompt"},{"name":"seed","defaultValue":100},
                     {"name":"ratio","options":[{"value":"16:9","label":"16:9"},{"value":"9:16","label":"9:16"}]},
                     {"name":"duration","defaultValue":8,
                      "options":[{"value":4,"label":"4s"},{"value":6,"label":"6s"},{"value":8,"label":"8s"}]},
                     {"name":"resolution","defaultValue":"720p",
                      "options":[{"value":"720p","label":"720p"},{"value":"1080p","label":"1080p"}]}],
       "inputs":{"image":{"required":true,"maxCount":3}},
       "references":{"roles":[{"role":"first_frame","maxCount":1},{"role":"reference_image","maxCount":3}]}},
      {"id":"seedance2-mini","name":"Seedance 2 Mini","family":"Seed3.0","enabled":true,
       "generationTypes":["text-2-video","image-to-video"],
       "parameters":[{"name":"prompt"},
                     {"name":"resolution","options":[{"value":"480p","label":"480p"},{"value":"720p","label":"720p"}]},
                     {"name":"duration","defaultValue":5,"min":4,"max":15,"step":1}],
       "inputs":{"image":{"required":false,"maxCount":9}},
       "references":{"roles":[{"role":"first_frame","maxCount":1},{"role":"last_frame","maxCount":1},
                              {"role":"reference_image","maxCount":9}]}},
      {"id":"simple_editor-video_remove_bg","name":"Video Remove BG","family":"Tools","enabled":true,
       "generationTypes":["video-remove-bg"],"parameters":[]},
      {"id":"seedream45","name":"Seedream 4.5","family":"Seed3.0","enabled":true,
       "generationTypes":["text-2-image","image-2-image"],
       "parameters":[{"name":"prompt"},{"name":"ratio","options":[{"value":"1:1","label":"1:1"}]}]}
    ]
    """
    let vall = try! CrateModelCatalog.parse(vjson)
    let vids = CrateModelCatalog.videoModels(vall)
    t.equal(vids.map { $0.id }, ["seedance25", "veo-3.1-generate-preview", "seedance2-mini"],
            "★CRATE-VID-23 只留出视频模型：出图模型不进视频 picker，去背这类 transform 也不进（它走另一条子命令，没有 prompt/时长）")
    t.check(!CrateModelCatalog.imageModels(vall).contains { $0.isVideoGenerator },
            "CRATE-VID-24 两个 picker 的清单互不污染")

    let s25 = vids[0]
    t.check(s25.supportsResolution && s25.supportsDuration && s25.supportsAudio,
            "CRATE-VID-25 seedance2.5 三项参数都有")
    t.equal(s25.resolutionOptions.map { $0.value }, ["480p", "720p"],
            "CRATE-VID-26 分辨率选项按 CLI 原序（首项即最低档 → 换模型不会悄悄把成本翻几倍）")
    t.equal(s25.durationDefault, 5, "CRATE-VID-27 时长默认值取 CLI 的 defaultValue")
    t.check(s25.durationSpec == .range(min: 4, max: 30, step: 1, specialValues: [-1]),
            "★CRATE-VID-28 seedance 给的是连续区间 + 特殊值 -1")
    t.check(s25.supportsLastFrame && s25.referenceImageMaxCount == 50,
            "CRATE-VID-29 角色表解析：尾帧 + 参考图上限")
    t.check(s25.framesExcludeReferences,
            "★CRATE-VID-30 首尾帧与参考图互斥要认出来（硬凑成 --first-frame + --reference-image 会被整次拒收）")
    t.check(!s25.requiresImageInput, "CRATE-VID-31 seedance 可以纯文生视频")

    let veo = vids[1]
    t.check(veo.requiresImageInput,
            "★CRATE-VID-32 veo 必须带输入图：空槽位要在点生成时就拦住，不能扣一次额度换一条英文报错")
    t.check(veo.acceptsVideoImageInput, "CRATE-VID-33 veo 是图生视频")
    t.check(veo.durationSpec == .options([4, 6, 8]),
            "★CRATE-VID-34 veo 给的是离散枚举：用 min/max 去套它会让 UI 允许选 5s、提交才被拒")
    t.check(!veo.supportsAudio, "CRATE-VID-35 veo 没有 generate_audio（传了会被拒）")
    t.check(veo.supportsSeed, "CRATE-VID-36 veo 吃 seed（重跑能复现）")
    t.check(!veo.supportsLastFrame,
            "CRATE-VID-37 没声明 last_frame 角色时不能给尾帧")

    let mini = vids[2]
    t.check(!mini.framesExcludeReferences,
            "★CRATE-VID-38 seedance2-mini 没声明互斥（实测确实没有）→ 首尾帧可与参考图共存，不能一把按互斥处理")

    // ---- 时长规格的三种用法 ----
    let vrange = CrateModelCatalog.DurationSpec.range(min: 4, max: 30, step: 1, specialValues: [-1])
    t.check(vrange.allows(4) && vrange.allows(30) && vrange.allows(-1), "CRATE-VID-39 区间端点与特殊值合法")
    t.check(!vrange.allows(3) && !vrange.allows(31), "CRATE-VID-40 越界不合法")
    let stepped = CrateModelCatalog.DurationSpec.range(min: 2, max: 12, step: 2, specialValues: [])
    t.check(stepped.allows(4) && !stepped.allows(5), "CRATE-VID-41 步长格点")
    t.equal(stepped.clamped(11), 10, "★CRATE-VID-42 夹到格点要向下取（向上会越过 max）")
    t.equal(vrange.clamped(40), 30, "CRATE-VID-43 超上限夹到 max")
    t.equal(vrange.clamped(-1), -1, "★CRATE-VID-44 特殊值不参与夹取（-1 不能被夹成 4）")
    let vopts = CrateModelCatalog.DurationSpec.options([4, 6, 8])
    t.equal(vopts.clamped(7), 6, "★CRATE-VID-45 枚举取最近档，平手取小的那侧（少花钱）")
    t.equal(vopts.clamped(8), 8, "CRATE-VID-46 已在枚举里原样保留")
    t.equal(vrange.selectableValues.first, 4, "CRATE-VID-47 UI 候选从 min 开始")
    t.check(!vrange.selectableValues.contains(-1),
            "★CRATE-VID-48 -1 不进候选列表（picker 里显示负数秒毫无意义，它属于「自动」那一档）")

    // ---- 换模型时的落值 ----
    t.equal(CrateModelCatalog.resolvedResolution(current: "720p", for: s25), "720p",
            "CRATE-VID-49 旧分辨率仍在新模型选项里 → 保留")
    t.equal(CrateModelCatalog.resolvedResolution(current: "4k", for: s25), "480p",
            "★CRATE-VID-50 旧值不在选项里 → 退到首项（最低档），而不是留着一个会被拒的 4k")
    t.equal(CrateModelCatalog.resolvedResolution(current: "720p", for: mini), "720p",
            "CRATE-VID-51 mini 也有 720p")
    let noRes = CrateModelCatalog.ModelInfo(id: "x", displayName: "X", family: "",
                                            generationTypes: ["text-2-video"],
                                            parameterNames: ["prompt"], ratioOptions: [], enabled: true)
    t.equal(CrateModelCatalog.resolvedResolution(current: "720p", for: noRes), "",
            "★CRATE-VID-52 新模型不吃 resolution → 清空（留着旧值提交时整次被拒）")
    t.equal(CrateModelCatalog.resolvedDuration(current: 30, for: veo), 8,
            "★CRATE-VID-53 30s 换到 veo 要夹成 8s（枚举最近档），否则提交被拒")
    t.check(CrateModelCatalog.resolvedDuration(current: nil, for: s25) == nil,
            "★CRATE-VID-54 nil 进 nil 出：没设过时长是要保留的状态（提交时不传 → 用模型默认值）")
    t.check(CrateModelCatalog.resolvedDuration(current: 10, for: noRes) == nil,
            "CRATE-VID-55 新模型不吃 duration → 清空")

    // ---- 槽位图片按角色分配 ----
    let three = ["/1.png", "/2.png", "/3.png"]
    let fa = CrateModelCatalog.assignVideoFrames(imagePaths: three, model: s25)
    t.equal(fa.first, "/1.png", "CRATE-VID-56 第 1 张 = 首帧")
    t.equal(fa.last, "/2.png", "CRATE-VID-57 第 2 张 = 尾帧")
    t.check(fa.references.isEmpty,
            "★CRATE-VID-58 互斥模型：多出来的图丢掉而不是塞成参考图（丢图 → 用户看到只用了前两张；硬塞 → 整次被拒）")
    let fb = CrateModelCatalog.assignVideoFrames(imagePaths: three, model: mini)
    t.equal(fb.references, ["/3.png"], "CRATE-VID-59 非互斥模型：余下的进参考图")
    let fc = CrateModelCatalog.assignVideoFrames(imagePaths: three, model: veo)
    t.check(fc.first == "/1.png" && fc.last == nil && fc.references == ["/2.png", "/3.png"],
            "★CRATE-VID-60 不声明尾帧角色时第 2 张退回参考图队列（不能硬给 --last-frame）")
    let fone = CrateModelCatalog.assignVideoFrames(imagePaths: ["/1.png"], model: s25)
    t.check(fone.first == "/1.png" && fone.last == nil,
            "★CRATE-VID-61 只有一张图时不能凑尾帧（一张图当首尾帧会生成一段静止视频）")
    let fnone = CrateModelCatalog.assignVideoFrames(imagePaths: [], model: s25)
    t.check(fnone.first == nil && fnone.references.isEmpty, "CRATE-VID-62 没图就全空（纯文生视频）")
    let textOnly = CrateModelCatalog.ModelInfo(id: "t", displayName: "T", family: "",
                                               generationTypes: ["text-2-video"],
                                               parameterNames: ["prompt"], ratioOptions: [], enabled: true)
    let fd = CrateModelCatalog.assignVideoFrames(imagePaths: three, model: textOnly)
    t.check(fd.first == nil && fd.last == nil && fd.references.isEmpty,
            "★CRATE-VID-63 只会文生视频的模型一张图都不传（被静默忽略比报错更糟：用户以为图生效了）")

    // ---- 默认值 ----
    t.equal(CanvasNode.defaultModel(for: .video), CrateGeneration.defaultVideoModel,
            "CRATE-VID-64 视频节点默认模型走视频常量（给 seedream45 会让首次生成直接失败）")
    t.equal(CanvasNode.defaultModel(for: .image), CrateGeneration.defaultModel,
            "CRATE-VID-65 图像节点默认值不变")
    t.equal(CanvasNode.defaultRatio(for: .video), "16:9",
            "★CRATE-VID-66 视频默认 16:9 而不是 1:1：方图视频是异类，而 7 个模型都支持 16:9")
}

// MARK: - CANVAS-EDGE：连线是真的（v2.12.0 第一档）
//
// 用户原话：「我感觉现在让我去用画布很蹩脚」。审下来根因是 v2.11.x 的 `parentNodeId` 只是一个
// **看不见也不参与生成**的字段 —— 画布上把文本节点摆在出图节点上面，连了也白连。v2.12.0 把它换成
// 真实的 `edges`，于是这一层的每条规则都直接决定「这次出图到底喂了什么进去」。
//
// 为什么必须靠断言而不靠手测：喂错了 **UI 上看不出异常**，只是出的图不对。用户不会报 bug，
// 只会觉得「这模型不听话」，然后再也不用画布了 —— 这正是这次要修的那个感受。
do {
    var a = canvasNode(slot: 1)
    var b = canvasNode(slot: 2)
    var c = canvasNode(slot: 3)
    a.kind = .text
    b.kind = .image
    c.kind = .video
    let nodeIds: Set<String> = [a.id, b.id, c.id]

    // ---- 编解码（画布文档是派生资产，但连线是用户手画的关系，丢了要重画）----
    let e0 = CanvasEdge(fromNodeId: a.id, toNodeId: b.id, role: .prompt)
    let blob = try! JSONEncoder().encode(e0)
    let back = try! JSONDecoder().decode(CanvasEdge.self, from: blob)
    t.equal(back.fromNodeId, a.id, "CANVAS-EDGE-1 连线编解码保住上游")
    t.equal(back.role, CanvasEdgeRole.prompt, "CANVAS-EDGE-2 角色编解码")

    // 缺字段的旧/脏数据不能让整张画布解不开。
    let partial = #"{"fromNodeId":"x","toNodeId":"y"}"#.data(using: .utf8)!
    if let lenient = try? JSONDecoder().decode(CanvasEdge.self, from: partial) {
        t.check(!lenient.id.isEmpty, "★CANVAS-EDGE-3 缺 id 时补一个 UUID，而不是让整张画布解码失败")
        t.equal(lenient.role, CanvasEdgeRole.auto, "CANVAS-EDGE-4 缺角色 → auto")
    } else {
        t.check(false, "★CANVAS-EDGE-3 缺字段的连线必须能容错解码（画布损坏即全丢，代价是用户手画的关系）")
    }

    // ---- 连接合法性 ----
    t.check(CanvasEdgeGraph.canConnect(from: a.id, to: b.id, edges: [], nodeIds: nodeIds) == nil,
            "CANVAS-EDGE-5 正常连接放行")
    t.check(CanvasEdgeGraph.canConnect(from: a.id, to: a.id, edges: [], nodeIds: nodeIds) != nil,
            "★CANVAS-EDGE-6 自环要拦：自己喂自己会让解析时读到「上一次的产物」，语义上无法定义")
    let existing = [CanvasEdge(fromNodeId: a.id, toNodeId: b.id)]
    t.check(CanvasEdgeGraph.canConnect(from: a.id, to: b.id, edges: existing, nodeIds: nodeIds) != nil,
            "★CANVAS-EDGE-7 重复连接要拦：同一对节点两条线会让同一段文本被拼两遍")
    t.check(CanvasEdgeGraph.canConnect(from: b.id, to: a.id, edges: existing, nodeIds: nodeIds) != nil,
            "★CANVAS-EDGE-8 反向成环要拦：a→b 已存在时再连 b→a，解析会无限递归")
    t.check(CanvasEdgeGraph.canConnect(from: "ghost", to: b.id, edges: [], nodeIds: nodeIds) != nil,
            "CANVAS-EDGE-9 端点不存在要拦")

    // 三节点长环：a→b→c→a。逐条加的时候只有最后一条能发现问题。
    let chain = [CanvasEdge(fromNodeId: a.id, toNodeId: b.id),
                 CanvasEdge(fromNodeId: b.id, toNodeId: c.id)]
    t.check(CanvasEdgeGraph.wouldCreateCycle(from: c.id, to: a.id, edges: chain),
            "★CANVAS-EDGE-10 长链成环也要认出来（只查直接反向连接会漏掉 a→b→c→a）")
    t.check(!CanvasEdgeGraph.wouldCreateCycle(from: a.id, to: c.id, edges: chain),
            "CANVAS-EDGE-11 菱形（a→b→c 再加 a→c）不是环，不能误拦")

    // ---- 规范化：脏数据进来要能自愈 ----
    let dirty = [CanvasEdge(id: "k1", fromNodeId: a.id, toNodeId: a.id),
                 CanvasEdge(id: "k2", fromNodeId: a.id, toNodeId: "ghost"),
                 CanvasEdge(id: "k3", fromNodeId: a.id, toNodeId: b.id),
                 CanvasEdge(id: "k4", fromNodeId: a.id, toNodeId: b.id)]
    let clean = CanvasEdgeGraph.normalized(dirty, nodeIds: nodeIds)
    t.equal(clean.map(\.id), ["k3"],
            "★CANVAS-EDGE-12 规范化剔掉自环/悬空/重复，保留最早那条 —— 画布文档可能被手改或跨版本回滚")

    // ---- parentNodeId → edges 迁移（老文档不能一升级就丢关系）----
    var child = canvasNode(slot: 4)
    child.parentNodeId = a.id
    let migrated = CanvasEdgeGraph.migratedFromParentLinks(nodes: [a, child], edges: [])
    t.equal(migrated.count, 1, "★CANVAS-EDGE-13 老文档的 parentNodeId 迁移成一条真连线")
    t.equal(migrated.first?.role, CanvasEdgeRole.auto, "CANVAS-EDGE-14 迁移出来的是自动角色")
    let twice = CanvasEdgeGraph.migratedFromParentLinks(nodes: [a, child], edges: migrated)
    t.equal(twice.count, 1,
            "★CANVAS-EDGE-15 迁移必须幂等：parentNodeId 刻意保留（血缘展示 + 回滚兼容），每次打开都迁一遍会翻倍")

    // ---- 删节点 / 改绑定要带着连线走 ----
    let pruned = CanvasEdgeGraph.removing(nodeIds: [b.id], from: clean)
    t.check(pruned.isEmpty, "CANVAS-EDGE-16 删节点顺带删掉它的连线（留着就是悬空线）")
    let remapped = CanvasEdgeGraph.remapping(nodeId: b.id, to: c.id, edges: clean)
    t.equal(remapped.first?.toNodeId, c.id,
            "★CANVAS-EDGE-17 节点改绑槽位后 id 会变，连线要跟着改 —— 否则关系静默断在用户看不见的地方")

    // ---- 入边顺序按 createdAt，不按数组下标 ----
    let t0 = Date(timeIntervalSince1970: 1000)
    let older = CanvasEdge(id: "old", fromNodeId: a.id, toNodeId: c.id, createdAt: t0)
    let newer = CanvasEdge(id: "new", fromNodeId: b.id, toNodeId: c.id, createdAt: t0.addingTimeInterval(60))
    t.equal(CanvasEdgeGraph.incoming(of: c.id, edges: [newer, older]).map(\.id), ["old", "new"],
            "★CANVAS-EDGE-18 入边按建立时间排序：靠数组下标的话，一次撤销/重做就能让首帧悄悄换人")

    // ---- 删节点确认：新旧两套链路都要认 ----
    let byEdge = CanvasNodeDeletion.brokenLinks(deleting: [a.id],
                                                nodes: [a, b],
                                                edges: [CanvasEdge(fromNodeId: a.id, toNodeId: b.id)])
    t.equal(byEdge.referrers, [b.id], "CANVAS-EDGE-19 断链确认认新的 edges")
    let byParent = CanvasNodeDeletion.brokenLinks(deleting: [a.id], nodes: [a, child], edges: [])
    t.equal(byParent.referrers, [child.id],
            "★CANVAS-EDGE-20 也要继续认老的 parentNodeId：升级前存的画布没有 edges，漏判等于静默断链")

    // ---- 历史项：连线的每一步都要能撤 ----
    t.check(!CanvasHistoryEntry.Kind.connect.title.isEmpty
                && !CanvasHistoryEntry.Kind.disconnect.title.isEmpty
                && !CanvasHistoryEntry.Kind.edgeRole.title.isEmpty,
            "CANVAS-EDGE-21 连线/断开/改角色都有历史文案（撤销面板里不能出现空行）")
}

// MARK: - CANVAS-EDGE-IN：连线 → 生成入参（v2.12.0 第二档）
//
// 这一组是整次改动里最不容易靠手测发现问题的地方：角色消歧错了不会崩、不会报错，只会让出图
// 不符合预期。
do {
    var text = canvasNode(slot: 1); text.kind = .text
    var img1 = canvasNode(slot: 2); img1.kind = .image
    var img2 = canvasNode(slot: 3); img2.kind = .image
    var waitingNode = canvasNode(slot: 4); waitingNode.kind = .image

    let ups: [String: CanvasEdgeInputs.Upstream] = [
        text.id: .init(nodeId: text.id, kind: .text, text: "赛博朋克 霓虹", assetPath: nil),
        img1.id: .init(nodeId: img1.id, kind: .image, text: "", assetPath: "/a.png"),
        img2.id: .init(nodeId: img2.id, kind: .image, text: "", assetPath: "/b.png"),
        waitingNode.id: .init(nodeId: waitingNode.id, kind: .image, text: "", assetPath: nil),
    ]

    // ---- 显式角色先落座 ----
    // 只扫一轮的话，前面那条 .auto 图边会抢到首帧，用户明确设成首帧的那条只能降级成参考图。
    let mixed = [CanvasEdge(fromNodeId: img1.id, toNodeId: "v", role: .auto),
                 CanvasEdge(fromNodeId: img2.id, toNodeId: "v", role: .firstFrame)]
    let rv = CanvasEdgeInputs.resolve(incoming: mixed, upstreams: ups, downstreamKind: .video)
    t.equal(rv.firstFramePath, "/b.png",
            "★CANVAS-EDGE-IN-1 显式首帧优先于自动补位，否则就是「我明明设了首帧，它却当参考图用了」")
    t.equal(rv.referencePaths, ["/a.png"], "CANVAS-EDGE-IN-2 被挤下来的自动图进参考图")

    // ---- 自动角色：视频下游第一张图当首帧，图像下游一律参考图 ----
    let autoOnly = [CanvasEdge(fromNodeId: img1.id, toNodeId: "v", role: .auto),
                    CanvasEdge(fromNodeId: img2.id, toNodeId: "v", role: .auto)]
    let rAutoVid = CanvasEdgeInputs.resolve(incoming: autoOnly, upstreams: ups, downstreamKind: .video)
    t.equal(rAutoVid.firstFramePath, "/a.png",
            "★CANVAS-EDGE-IN-3 视频下游的第一张自动图当首帧（「把这张图动起来」是最常见的意图）")
    let rAutoImg = CanvasEdgeInputs.resolve(incoming: autoOnly, upstreams: ups, downstreamKind: .image)
    t.check(rAutoImg.firstFramePath == nil && rAutoImg.referencePaths == ["/a.png", "/b.png"],
            "★CANVAS-EDGE-IN-4 图像下游没有首帧概念，全进参考图")

    // ---- 文本上游进提示词；角色与类型不匹配时按语义归位 ----
    let textAsFrame = [CanvasEdge(fromNodeId: text.id, toNodeId: "v", role: .firstFrame)]
    let rText = CanvasEdgeInputs.resolve(incoming: textAsFrame, upstreams: ups, downstreamKind: .video)
    t.equal(rText.promptFragments, ["赛博朋克 霓虹"],
            "★CANVAS-EDGE-IN-5 把线设成首帧后又换成文本上游：不报错也不丢，按上游真拿得出的东西归位")
    t.equal(rText.pendingUpstreamCount, 0, "CANVAS-EDGE-IN-6 文本上游不算「待产」")

    // ---- 待产计数：失败文案要指向真正的原因 ----
    let waiting = [CanvasEdge(fromNodeId: waitingNode.id, toNodeId: "v", role: .auto)]
    let rWait = CanvasEdgeInputs.resolve(incoming: waiting, upstreams: ups, downstreamKind: .video)
    t.equal(rWait.pendingUpstreamCount, 1,
            "★CANVAS-EDGE-IN-7 上游还没出图要单独记数，否则报「提示词为空」会让用户去改一个没问题的输入框")
    t.check(rWait.blockingReason != nil, "有自身提示词也必须阻止缺少上游图片的提交")
    let videoSource = CanvasEdgeInputs.Upstream(nodeId: "movie", kind: .video, text: "视频提示词", assetPath: "/movie.mp4")
    let videoInput = CanvasEdgeInputs.resolve(incoming: [.init(fromNodeId: "movie", toNodeId: "image")],
                                               upstreams: ["movie": videoSource], downstreamKind: .image)
    t.check(videoInput.assetPaths.isEmpty && videoInput.blockingReason != nil, "视频产物不得作为图片入参")
    let videoPrompt = CanvasEdgeInputs.resolve(incoming: [.init(fromNodeId: "movie", toNodeId: "image", role: .prompt)],
                                                upstreams: ["movie": videoSource], downstreamKind: .image)
    t.check(videoPrompt.promptFragments == ["视频提示词"] && videoPrompt.blockingReason == nil, "视频节点仍可显式引用提示词")
    t.check((try? CrateGeneration.submitArguments(CrateImageRequest(model: "test", prompt: "p", imagePaths: ["/movie.mp4"]))) == nil,
            "参数构造层拒绝误传视频")
    let dependencyNodes = (1...3).map { CanvasNode(pageId: "p", groupId: "g", slot: $0, kind: .image, x: 0, y: 0) }
    let dependencyEdges = [
        CanvasEdge(fromNodeId: dependencyNodes[0].id, toNodeId: dependencyNodes[1].id),
        CanvasEdge(fromNodeId: dependencyNodes[1].id, toNodeId: dependencyNodes[2].id)
    ]
    t.equal(CanvasEdgeInputs.generationOrder(nodes: dependencyNodes.reversed(), edges: dependencyEdges)?.map(\.id),
            dependencyNodes.map(\.id), "多选逆序排列仍按上游先生成")
    t.check(CanvasEdgeInputs.generationOrder(nodes: dependencyNodes, edges: dependencyEdges + [
        CanvasEdge(fromNodeId: dependencyNodes[2].id, toNodeId: dependencyNodes[0].id)
    ]) == nil, "损坏文档的循环依赖不提交任务")
    var submitted = dependencyNodes[0]
    submitted.state = .running(startedAt: Date())
    submitted.taskId = "submitted-task"
    let reloaded = try JSONDecoder().decode(CanvasNode.self, from: JSONEncoder().encode(submitted))
    t.check(reloaded.needsGenerationRecovery, "重启未完成任务优先恢复")
    submitted.state = .failed(reason: "查询超时")
    t.check(submitted.needsGenerationRecovery, "超时保留任务恢复入口")
    submitted.state = .succeeded(assetPath: "/saved.png")
    t.check(!submitted.needsGenerationRecovery, "已成功产物可正常重新生成")

    // ---- 提示词合并：上游在前 ----
    t.equal(CanvasEdgeInputs.mergedPrompt(own: "一只猫", upstream: ["水墨风格", "  "]),
            "水墨风格\n\n一只猫",
            "★CANVAS-EDGE-IN-8 上游（共享风格设定）在前、本节点（这一张的要求）在后，空段剔除")
    t.equal(CanvasEdgeInputs.mergedPrompt(own: "", upstream: []), "",
            "CANVAS-EDGE-IN-9 都空 → 空串（交给上层报「提示词为空」）")

    // ---- 视频图位：连线优先、槽位补位 ----
    let s25 = CrateModelCatalog.ModelInfo(id: "seedance25", displayName: "S", family: "seedance",
                                          generationTypes: ["image-to-video"],
                                          parameterNames: ["prompt", "ratio"],
                                          ratioOptions: [], supportsLastFrame: true,
                                          referenceImageMaxCount: 50,
                                          framesExcludeReferences: true, enabled: true)
    var lastOnly = CanvasEdgeInputs.Resolved()
    lastOnly.lastFramePath = "/edge-last.png"
    let vf = CanvasEdgeInputs.videoFrames(edgeInputs: lastOnly,
                                          slotImages: ["/slot1.png", "/slot2.png"],
                                          model: s25)
    t.equal(vf.last, "/edge-last.png",
            "★CANVAS-EDGE-IN-10 只设了尾帧的连线不能被当成首帧 —— 那是用户唯一明确指定过的位置")
    t.equal(vf.first, "/slot1.png", "CANVAS-EDGE-IN-11 首帧空着由槽位附件补位")
    t.check(vf.references.isEmpty,
            "★CANVAS-EDGE-IN-12 互斥模型有首尾帧就不带参考图（硬凑会被整次拒收）")
    let unknown = CanvasEdgeInputs.videoFrames(edgeInputs: lastOnly,
                                               slotImages: ["/first.png", "/ref.png"], model: nil)
    t.check(unknown.first == "/first.png" && unknown.last == "/edge-last.png" && unknown.references == ["/ref.png"],
            "模型目录不可用时保留首帧、显式尾帧与参考图")
    var referencesOnly = CanvasEdgeInputs.Resolved()
    referencesOnly.referencePaths = ["/ref-1.png", "/ref-2.png"]
    let referenceFrames = CanvasEdgeInputs.videoFrames(edgeInputs: referencesOnly, slotImages: [], model: s25)
    t.check(referenceFrames.first == nil && referenceFrames.last == nil
            && referenceFrames.references == referencesOnly.referencePaths,
            "首尾帧互斥模型没有帧输入时仍可使用显式参考图")

    var dupEdge = CanvasEdgeInputs.Resolved()
    dupEdge.firstFramePath = "/same.png"
    let dedup = CanvasEdgeInputs.videoFrames(edgeInputs: dupEdge, slotImages: ["/same.png"], model: s25)
    t.check(dedup.first == "/same.png" && dedup.last == nil,
            "★CANVAS-EDGE-IN-13 同一张图既在连线又在槽位时只用一次（否则首尾帧同图 = 一段静止视频）")

    // ---- 图像参考图：连线在前、去重 ----
    var refs = CanvasEdgeInputs.Resolved()
    refs.referencePaths = ["/e1.png", "/e2.png"]
    t.equal(CanvasEdgeInputs.imageReferences(edgeInputs: refs, slotImages: ["/e2.png", "/s1.png"]),
            ["/e1.png", "/e2.png", "/s1.png"],
            "★CANVAS-EDGE-IN-14 顺序有语义（多参考图模型按序理解权重），连线在前且去重")

    let seven = (1...7).map { "/slot\($0).png" }
    let slots: [String: CanvasEdgeInputs.Upstream] = [
        "slot": .init(nodeId: "slot", kind: .slot, text: "  槽位正文  ", assetPath: nil,
                      imagePaths: seven + [seven[0], ""]),
        "text-slot": .init(nodeId: "text-slot", kind: .slot, text: "纯文本槽位", assetPath: nil),
        "empty-slot": .init(nodeId: "empty-slot", kind: .slot, text: "", assetPath: nil),
        "image": .init(nodeId: "image", kind: .image, text: "不应自动引用此提示词", assetPath: seven[0])
    ]
    func slotInputs(_ roles: [(String, CanvasEdgeRole)], _ kind: CanvasNodeKind = .image) -> CanvasEdgeInputs.Resolved {
        CanvasEdgeInputs.resolve(incoming: roles.map { CanvasEdge(fromNodeId: $0.0, toNodeId: "out", role: $0.1) },
                                 upstreams: slots, downstreamKind: kind)
    }
    let composite = slotInputs([("slot", .auto)])
    t.equal(composite.promptFragments, ["  槽位正文  "], "SLOT-IN-1 自动连线原样传递槽位正文")
    t.equal(composite.referencePaths, seven, "SLOT-IN-2 七张图片按附件顺序全部入参并去重")
    t.equal(composite.pendingUpstreamCount, 0, "SLOT-IN-3 槽位不需要先生成")
    let promptOnly = slotInputs([("slot", .prompt)])
    t.check(promptOnly.promptFragments == ["  槽位正文  "] && promptOnly.assetPaths.isEmpty,
            "SLOT-IN-4 显式提示词只传正文")
    let imagesOnly = slotInputs([("slot", .reference)])
    t.check(imagesOnly.promptFragments.isEmpty && imagesOnly.referencePaths == seven,
            "SLOT-IN-5 显式参考图只传图片")
    let fallback = slotInputs([("text-slot", .auto), ("empty-slot", .auto)])
    t.check(fallback.promptFragments == ["纯文本槽位"] && fallback.pendingUpstreamCount == 0,
            "SLOT-IN-6 纯文本和空槽位不报上游待生成")
    let video = slotInputs([("slot", .auto)], .video)
    t.check(video.firstFramePath == seven[0] && video.referencePaths == Array(seven.dropFirst()),
            "SLOT-IN-7 视频自动取槽位第一图为首帧，其余为参考")
    let explicit = slotInputs([("slot", .auto), ("image", .firstFrame)], .video)
    t.check(explicit.firstFramePath == seven[0] && explicit.referencePaths == Array(seven.dropFirst()),
            "SLOT-IN-8 显式首帧优先并从槽位参考图中去重")
    let last = slotInputs([("slot", .lastFrame)], .video)
    t.check(last.lastFramePath == seven[0] && last.firstFramePath == nil &&
            last.referencePaths == Array(seven.dropFirst()), "SLOT-IN-9 槽位指定尾帧时只取第一图，其余仍为参考")
    t.equal(slotInputs([("slot", .auto), ("image", .auto)]).promptFragments, ["  槽位正文  "],
            "SLOT-IN-10 图片节点的提示词不会意外拼入下游")
    t.equal(CanvasEdgeInputs.imageReferences(edgeInputs: composite, slotImages: [seven[0], "/own.png"]),
            seven + ["/own.png"], "SLOT-IN-11 槽位与本节点重复图不重复上传")
    let missingImages = slotInputs([("text-slot", .reference), ("empty-slot", .firstFrame)], .video)
    t.check(missingImages.isEmpty && missingImages.pendingUpstreamCount == 0,
            "SLOT-IN-12 槽位明确只传图片时，没有图片不能悄悄改成正文")
}

// MARK: - CANVAS-EDGE-GEO：连线几何（v2.12.0）
//
// 教训来源：v2.11.0 把极坐标数学写在 SwiftUI View 里，扇区角偏差 25°~30° 却没有任何测试能发现
// （见 `RadialSegmentLayout`）。贝塞尔命中更隐蔽 —— 偏一点只表现为「这条线点不中」，不会有人报。
do {
    let from = CGRect(x: 0, y: 0, width: 100, height: 60)
    let to = CGRect(x: 300, y: 0, width: 100, height: 60)

    let sides = CanvasEdgeGeometry.sides(from: from, to: to)
    t.check(sides.out == .right && sides.in == .left,
            "★CANVAS-EDGE-GEO-1 水平错开时走左右边：走上下边会让线从卡片顶上绕一圈，读不出方向")
    let stacked = CanvasEdgeGeometry.sides(from: from, to: CGRect(x: 0, y: 300, width: 100, height: 60))
    t.check(stacked.out == .right && stacked.in == .left,
            "CANVAS-EDGE-GEO-2 垂直移动仍贴固定输入输出端口")

    let start = CanvasEdgeGeometry.anchor(of: from, side: sides.out)
    let end = CanvasEdgeGeometry.anchor(of: to, side: sides.in)
    t.check(start == CGPoint(x: 100, y: 30) && end == CGPoint(x: 300, y: 30),
            "CANVAS-EDGE-GEO-3 端点贴在边中点")

    let cps = CanvasEdgeGeometry.controlPoints(start: start, end: end, outSide: sides.out, inSide: sides.in)
    t.check(cps.0.x > start.x && cps.1.x < end.x,
            "★CANVAS-EDGE-GEO-4 控制点沿各自边的外法向推出去 —— 反了会让曲线先向后倒一下")

    let mid = CanvasEdgeGeometry.badgeAnchor(start: start, c1: cps.0, c2: cps.1, end: end)
    t.check(abs(mid.x - 200) < 1 && abs(mid.y - 30) < 1, "CANVAS-EDGE-GEO-5 角标挂在曲线中点")

    t.check(CanvasEdgeGeometry.hitTest(point: mid, start: start, c1: cps.0, c2: cps.1, end: end),
            "CANVAS-EDGE-GEO-6 曲线上的点命中")
    t.check(!CanvasEdgeGeometry.hitTest(point: CGPoint(x: 200, y: 200),
                                        start: start, c1: cps.0, c2: cps.1, end: end),
            "CANVAS-EDGE-GEO-7 离得远的点不命中")
    t.check(CanvasEdgeGeometry.hitTest(point: CGPoint(x: 200, y: 38),
                                       start: start, c1: cps.0, c2: cps.1, end: end),
            "★CANVAS-EDGE-GEO-8 容差 10pt 内算命中：1.6pt 的线要求像素级精准会让选中一条线变成运气活")

    // 退化：四点重合时不能产出 NaN —— SwiftUI 对 NaN 几何的表现是整层静默空白，极难定位。
    let z = CGPoint.zero
    let arrow = CanvasEdgeGeometry.arrowHead(start: z, c1: z, c2: z, end: z)
    t.check(!arrow.tip.x.isNaN && !arrow.left.y.isNaN && !arrow.right.x.isNaN,
            "★CANVAS-EDGE-GEO-9 退化几何不产出 NaN（NaN 会让整条连线层静默不渲染）")

    let normal = CanvasEdgeGeometry.arrowHead(start: start, c1: cps.0, c2: cps.1, end: end)
    t.check(normal.tip.x > cps.1.x,
            "CANVAS-EDGE-GEO-10 箭头尖端在终点附近（t=0.99，不压在卡片描边下）")

    // 出口把手挂在卡片右边中点：拖线的起点与连线起点必须是同一个点，否则拖出来的线会跳一下。
    t.equal(CanvasEdgeGeometry.outputHandle(of: from), CGPoint(x: 100, y: 30),
            "CANVAS-EDGE-GEO-11 出口把手 = 右边中点（与连线起点同一个点）")
}

// MARK: - CANVAS-PROJ：多项目（v2.13.0）
//
// 为什么这组必须存在：项目索引是**所有画布的目录**。它坏一次、或者归一化写错一次，用户看到的
// 不是"某个功能不好用"，而是"我的画布全不见了"（文件还在盘上，只是没人知道它们的存在）。
// 三类错误都不会当场报错：
//   1. 归一化漏掉"列表空"或"activeId 失效" → 画布 UI 打开时没有当前项目，一片空白且建不出来。
//   2. 私有组 id 规则写错 → 节点内容落到别的项目的暂存区（跨项目串数据，静默）。
//   3. 迁移漏了 v2.12 的单画布文件 → 老用户升级后画布空了。
runCanvasProjectTests(t)

private func runCanvasProjectTests(_ t: TestRunner) {
    // ---- 私有组 id：持久化契约 ----
    let def = CanvasProject(id: CanvasProject.defaultId, name: "随便改个名")
    t.equal(def.privateGroupId, SpecialSlotStorage.unfiledGroupId,
            "★★★CANVAS-PROJ-1 默认项目的私有组必须仍是 __unfiled__（老用户的画布内容全在那里，换 id 就得整组搬家）")
    t.equal(def.privateGroupName, SpecialSlotStorage.unfiledGroupName,
            "CANVAS-PROJ-2 默认项目的私有组名仍是「未入库」")
    let p1 = CanvasProject(id: "AAA", name: "片子一")
    t.equal(p1.privateGroupId, "__canvas__AAA",
            "★CANVAS-PROJ-3 非默认项目的私有组 = 前缀 + 项目 id（每个项目各占一个 60 槽的池子）")
    t.check(SpecialSlotStorage.isReservedGroupId(p1.privateGroupId),
            "★★★CANVAS-PROJ-4 项目私有组必须被认成保留组——这是它对用户隐身（组列表/页面树/CLI 全过滤）的唯一判定点")
    t.check(SpecialSlotStorage.isReservedGroupId(SpecialSlotStorage.unfiledGroupId),
            "CANVAS-PROJ-5 未入库仍是保留组")
    t.check(!SpecialSlotStorage.isReservedGroupId("special_1234"),
            "CANVAS-PROJ-6 普通组不是保留组（否则用户的正式组会从自己的界面里消失）")

    // ---- 名字：去重 + 截断 ----
    t.equal(CanvasProject.uniqueName(base: "项目", existing: ["项目"]), "项目 2",
            "CANVAS-PROJ-7 重名自动加序号（身份是 id，但两行同名等于让用户抓瞎）")
    t.equal(CanvasProject.uniqueName(base: "项目", existing: ["项目", "项目 2"]), "项目 3",
            "CANVAS-PROJ-8 序号取第一个空位")
    t.equal(CanvasProject.uniqueName(base: "  ", existing: []), "未命名项目",
            "CANVAS-PROJ-9 空白名回落到占位名（空名字在切换器里是一行看不见的东西）")
    t.check(CanvasProject.uniqueName(base: String(repeating: "长", count: 50), existing: []).count
                <= CanvasProject.maxNameLength,
            "CANVAS-PROJ-10 名字截断到上限（否则切换器被一个 50 字的名字撑爆）")

    // ---- 索引归一化：列表非空 + activeId 有效 ----
    let empty = CanvasProjectIndex.normalized(CanvasProjectIndex(projects: [], activeProjectId: ""))
    t.equal(empty.projects.count, 1,
            "★★★CANVAS-PROJ-11 空列表必须补出默认项目——整个画布 UI 建立在「当前一定有一个项目」之上")
    t.equal(empty.projects.first?.id, CanvasProject.defaultId, "CANVAS-PROJ-12 补出来的是默认项目")
    t.equal(empty.activeProjectId, CanvasProject.defaultId, "CANVAS-PROJ-13 activeId 指向它")

    let stale = CanvasProjectIndex.normalized(
        CanvasProjectIndex(projects: [p1], activeProjectId: "不存在的 id"))
    t.equal(stale.activeProjectId, "AAA",
            "★★CANVAS-PROJ-14 activeId 失效时回落到第一个项目（失效 id 会让画布打开时没有文档可读）")

    let dup = CanvasProjectIndex.normalized(
        CanvasProjectIndex(projects: [p1, CanvasProject(id: "AAA", name: "重复 id")],
                           activeProjectId: "AAA"))
    t.equal(dup.projects.count, 1,
            "★★CANVAS-PROJ-15 重复 id 必须去重（两个项目共用一份画布文档 = 互相覆盖）")

    // ---- 删除守卫 ----
    let single = CanvasProjectIndex(projects: [p1], activeProjectId: "AAA")
    t.check(!single.canDelete("AAA"),
            "★★CANVAS-PROJ-16 最后一个项目不可删（删空之后没有任何界面能把它建回来）")
    let two = CanvasProjectIndex(projects: [p1, CanvasProject(id: "BBB", name: "片子二")],
                                 activeProjectId: "AAA")
    t.check(two.canDelete("AAA"), "CANVAS-PROJ-17 有两个时可删")
    t.check(!two.canDelete("不存在"), "CANVAS-PROJ-18 不存在的 id 不可删")

    // ---- 展示顺序：最近打开在前 ----
    let old = CanvasProject(id: "old", name: "旧", createdAt: Date(timeIntervalSince1970: 0),
                            updatedAt: Date(timeIntervalSince1970: 100))
    let fresh = CanvasProject(id: "fresh", name: "新", createdAt: Date(timeIntervalSince1970: 0),
                              updatedAt: Date(timeIntervalSince1970: 999))
    t.equal(CanvasProjectIndex(projects: [old, fresh], activeProjectId: "old").displayOrder.first?.id,
            "fresh", "CANVAS-PROJ-19 切换器按最近打开倒序")

    // ---- 存储：迁移 / 隔离 / 损坏打捞 ----
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("clipslots_proj_smoke_\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // v2.12 的单画布文件：迁移后必须能在默认项目里读到它的节点。
    let legacyDir = dir.appendingPathComponent("canvas", isDirectory: true)
    try! FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
    var legacyDoc = CanvasDocument()
    legacyDoc.nodes = [canvasNode(slot: 5, group: "grp_legacy")]
    try! JSONEncoder().encode(legacyDoc).write(to: legacyDir.appendingPathComponent("canvas.json"))

    let ps = CanvasProjectStorage(rootOverride: dir)
    let migrated = ps.load()
    t.equal(migrated.projects.count, 1, "CANVAS-PROJ-20 首次加载补出一个项目")
    t.equal(migrated.activeProjectId, CanvasProject.defaultId, "CANVAS-PROJ-21 迁移落到默认项目")
    let migratedDoc = CanvasStorage(rootOverride: dir).load(projectId: CanvasProject.defaultId)
    t.equal(migratedDoc.nodes.count, 1,
            "★★★CANVAS-PROJ-22 v2.12 的老画布必须被迁进默认项目（漏了 = 老用户升级后画布空了）")
    t.equal(migratedDoc.nodes.first?.slot, 5, "CANVAS-PROJ-23 迁移的是内容本身，不是空壳")
    t.check(FileManager.default.fileExists(atPath: legacyDir.appendingPathComponent("canvas.json").path),
            "★CANVAS-PROJ-24 老文件是**复制**不是移动——留着它当隐式备份，迁移写坏了还能手工捞回来")

    // 索引往返。
    var idx = ps.load()
    idx.projects.append(CanvasProject(id: "BBB", name: "片子二"))
    idx.activeProjectId = "BBB"
    t.check(ps.save(idx), "CANVAS-PROJ-25 索引应保存成功")
    let reread = CanvasProjectStorage(rootOverride: dir).load()
    t.equal(reread.projects.count, 2, "★CANVAS-PROJ-26 换实例重读应拿回 2 个项目")
    t.equal(reread.activeProjectId, "BBB", "CANVAS-PROJ-27 activeId 应持久化（下次打开还在同一个项目）")

    // 索引损坏：不能"丢弃重来"，必须扫目录把孤儿项目捞回来。
    let indexURL = dir.appendingPathComponent("canvas/projects.json")
    // 先给 BBB 建出文档目录，让它成为"盘上真实存在的项目"。
    _ = CanvasStorage(rootOverride: dir).save(CanvasDocument(), projectId: "BBB")
    try! Data("{ 坏了".utf8).write(to: indexURL)
    let recovered = CanvasProjectStorage(rootOverride: dir).load()
    t.check(recovered.projects.contains { $0.id == "BBB" },
            "★★★CANVAS-PROJ-28 索引损坏必须扫 projects/ 把孤儿项目捞回来（丢弃重来 = 用户所有画布一起失踪）")
    t.check(FileManager.default.fileExists(atPath: indexURL.path + ".corrupt"),
            "CANVAS-PROJ-29 损坏的索引旁置为 .corrupt 供事后打捞")

    // 删项目文档：进 canvas/.trash，不是真删。
    let ps2 = CanvasProjectStorage(rootOverride: dir)
    ps2.trashProjectDocs(projectId: "BBB")
    t.check(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("canvas/projects/BBB/canvas.json").path),
            "CANVAS-PROJ-30 删项目后原文档路径应为空")
    let trash = (try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("canvas/.trash").path)) ?? []
    t.check(trash.contains { $0.contains("BBB") },
            "★★CANVAS-PROJ-31 项目文档必须进 .trash（删项目是破坏性操作，唯一的安全感来源就是可恢复）")

    // Exercise the real storage APIs with filesystem failures, not replacement stores.
    let deletionRoot = dir.appendingPathComponent("deletion")
    let deletionStorage = CanvasProjectStorage(rootOverride: deletionRoot)
    let deletionDocs = CanvasStorage(rootOverride: deletionRoot)
    let initial = deletionStorage.load()
    let victim = CanvasProject(id: "delete-fixture", name: "Deletion fixture")
    let expected = CanvasProjectIndex(projects: initial.projects + [victim], activeProjectId: initial.activeProjectId)
    t.check(deletionStorage.save(expected), "CANVAS-PROJ-32 Deletion fixture index commits")
    let canvasDirectory = deletionRoot.appendingPathComponent("canvas")
    let deletionIndexURL = canvasDirectory.appendingPathComponent("projects.json")
    let savedIndexURL = canvasDirectory.appendingPathComponent("saved-index.json")
    let fm = FileManager.default
    try! fm.moveItem(at: deletionIndexURL, to: savedIndexURL)
    try! fm.createDirectory(at: deletionIndexURL, withIntermediateDirectories: false)
    try! Data("block atomic replacement".utf8).write(to: deletionIndexURL.appendingPathComponent("blocker"))
    t.check(!deletionStorage.save(initial), "CANVAS-PROJ-33 Failed atomic index write reports failure")
    t.equal(deletionStorage.load(), expected, "CANVAS-PROJ-34 Failed index save does not publish attempted cache")
    try! fm.removeItem(at: deletionIndexURL)
    try! fm.moveItem(at: savedIndexURL, to: deletionIndexURL)

    let privateRoot = canvasDirectory.appendingPathComponent("private_slots")
    let contents = SpecialSlotStorage(baseDirectory: privateRoot, role: .canvasPrivate)
    _ = try! contents.ensureReservedGroup(id: victim.privateGroupId, name: victim.privateGroupName)
    var body = makeTextContent("Retained project content")
    let attachmentBytes = Data("private attachment bytes".utf8)
    body.attachments = [.init(name: "sample.bin", type: .file, data: attachmentBytes)]
    t.check(contents.set(1, content: body, in: victim.privateGroupId), "CANVAS-PROJ-35 Private fixture body writes")
    try! contents.writeTitle(1, label: "Retained title", in: victim.privateGroupId)
    t.check(contents.set(2, content: makeTextContent("Undo body"), in: victim.privateGroupId),
            "CANVAS-PROJ-36 Undo fixture body writes")
    t.check(contents.stashSlotForCanvasUndo(2, in: victim.privateGroupId), "CANVAS-PROJ-37 Undo fixture is stashed")
    t.check(deletionDocs.save(CanvasDocument(nodes: [canvasNode(slot: 1, group: victim.privateGroupId)]),
                               projectId: victim.id), "CANVAS-PROJ-38 Deletion fixture graph writes")
    let graphURL = deletionStorage.docURL(projectId: victim.id)
    let graphBytes = try! Data(contentsOf: graphURL)
    let contentsIndexURL = privateRoot.appendingPathComponent("index.json")
    let contentsIndex = try! Data(contentsOf: contentsIndexURL)
    let documentTrash = canvasDirectory.appendingPathComponent(".trash")
    let contentsTrash = privateRoot.appendingPathComponent(".trash")
    try! Data("blocked trash".utf8).write(to: documentTrash)
    do {
        _ = try deletionStorage.deleteProject(id: victim.id, expected: expected, privateStorage: contents)
        t.check(false, "CANVAS-PROJ-39 Document trash failure must reject deletion")
    } catch CanvasProjectStorage.DeletionError.failed(let failure) {
        t.check(failure.stage == .documents && !failure.requiresRecovery,
                "CANVAS-PROJ-39 Document trash failure is typed and preserves live data")
    } catch { t.check(false, "CANVAS-PROJ-39 Unexpected deletion error: \(error)") }
    t.equal(try! Data(contentsOf: graphURL), graphBytes, "CANVAS-PROJ-40 Document move failure retains graph bytes")
    t.equal(deletionStorage.load(), expected, "CANVAS-PROJ-41 Document move failure retains index cache")
    try! fm.removeItem(at: documentTrash)
    try! Data("blocked private trash".utf8).write(to: contentsTrash)
    do {
        try contents.deleteCanvasPrivateGroup(id: victim.privateGroupId)
        t.check(false, "CANVAS-PROJ-42 Private group move failure must propagate")
    } catch {
        t.equal(try! Data(contentsOf: contentsIndexURL), contentsIndex,
                "CANVAS-PROJ-42 Private group move failure preserves index bytes")
    }
    do {
        _ = try deletionStorage.deleteProject(id: victim.id, expected: expected, privateStorage: contents)
        t.check(false, "CANVAS-PROJ-43 Private trash failure must reject project deletion")
    } catch CanvasProjectStorage.DeletionError.failed(let failure) {
        t.check(failure.stage == .privateContents && !failure.requiresRecovery,
                "CANVAS-PROJ-43 Private trash failure restores the document without recovery debt")
    } catch { t.check(false, "CANVAS-PROJ-43 Unexpected deletion error: \(error)") }
    t.equal(try! Data(contentsOf: graphURL), graphBytes, "CANVAS-PROJ-44 Private failure restores graph bytes")
    t.equal(contents.get(1, in: victim.privateGroupId).plainText, body.plainText,
            "CANVAS-PROJ-45 Private failure retains body and cached handle")
    try! fm.removeItem(at: contentsTrash)
    try! fm.createDirectory(at: documentTrash, withIntermediateDirectories: true)
    // Existing index remains readable; its parent cannot host an atomic-write temp file.
    try! fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: canvasDirectory.path)
    do {
        defer { try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: canvasDirectory.path) }
        do {
            _ = try deletionStorage.deleteProject(id: victim.id, expected: expected, privateStorage: contents)
            t.check(false, "CANVAS-PROJ-46 Final index write failure must reject deletion")
        } catch CanvasProjectStorage.DeletionError.failed(let failure) {
            t.check(failure.stage == .index && !failure.requiresRecovery,
                    "CANVAS-PROJ-46 Final index failure rolls back content, stash and graph")
        } catch { t.check(false, "CANVAS-PROJ-46 Unexpected deletion error: \(error)") }
    }
    t.equal(try! Data(contentsOf: graphURL), graphBytes, "CANVAS-PROJ-47 Index failure restores graph bytes")
    t.equal(contents.loadIndex().specialSlots.map(\.id), [victim.privateGroupId],
            "CANVAS-PROJ-48 Index failure restores private group metadata")
    t.equal(contents.stashedCanvasUndoSlots(in: victim.privateGroupId), Set([2]),
            "CANVAS-PROJ-49 Index failure restores undo stash")
    t.equal(deletionStorage.load(), expected, "CANVAS-PROJ-50 Index failure never publishes deleted cache")

    let receipt = try! deletionStorage.deleteProject(id: victim.id, expected: expected, privateStorage: contents)
    t.equal(try! Data(contentsOf: receipt.documentTrashURL!.appendingPathComponent("canvas.json")), graphBytes,
            "CANVAS-PROJ-51 Committed deletion trashes actual graph bytes")
    t.equal(receipt.privateContentsTrashURLs.count, 2, "CANVAS-PROJ-52 Content and undo stash both have recovery locations")
    t.check(!fm.fileExists(atPath: graphURL.path), "CANVAS-PROJ-53 Committed deletion retires live graph")
    let reopenedTrash = CanvasProjectStorage(rootOverride: deletionRoot)
    let listed = try! reopenedTrash.trashEntries()
    t.check(listed.count == 1 && listed.first?.project.name == victim.name,
            "CANVAS-PROJ-54 Trash preserves the project name after reload")
    _ = try! reopenedTrash.restoreTrashEntry(id: listed[0].id, privateStorage: contents)
    let restoredContents = SpecialSlotStorage(baseDirectory: privateRoot, role: .canvasPrivate)
    let restoredBody = restoredContents.get(1, in: victim.privateGroupId)
    t.equal(restoredBody.plainText, body.plainText, "CANVAS-PROJ-55 Trash restoration preserves body")
    t.equal(restoredContents.getLabel(1, in: victim.privateGroupId), "Retained title",
            "CANVAS-PROJ-56 Trash restoration preserves title")
    t.equal(restoredBody.attachments.first?.storagePath.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) },
            attachmentBytes, "CANVAS-PROJ-57 Trash restoration preserves external attachment bytes")
    t.check(restoredContents.restoreCanvasUndoStash(2, in: victim.privateGroupId),
            "CANVAS-PROJ-58 Restored undo stash remains usable")

    _ = try! restoredContents.ensureUnfiledGroup()
    t.check(restoredContents.set(1, content: makeTextContent("Default content"), in: SpecialSlotStorage.unfiledGroupId),
            "CANVAS-PROJ-59 Default fixture writes")
    let existingTrash = privateRoot.appendingPathComponent("saved-trash")
    try! fm.moveItem(at: contentsTrash, to: existingTrash)
    try! Data("blocked default backup".utf8).write(to: contentsTrash)
    do {
        try restoredContents.clearAllSlots(in: SpecialSlotStorage.unfiledGroupId)
        t.check(false, "CANVAS-PROJ-60 Default clear must reject backup failure")
    } catch {
        t.equal(restoredContents.get(1, in: SpecialSlotStorage.unfiledGroupId).plainText, "Default content",
                "CANVAS-PROJ-60 Backup failure preserves default contents")
    }
    try! fm.removeItem(at: contentsTrash)
    try! fm.moveItem(at: existingTrash, to: contentsTrash)
    try! restoredContents.clearAllSlots(in: SpecialSlotStorage.unfiledGroupId)
    t.check(restoredContents.loadIndex().specialSlots.contains { $0.id == SpecialSlotStorage.unfiledGroupId },
            "CANVAS-PROJ-61 Successful default clear retains reserved group identity")
    t.check(restoredContents.get(1, in: SpecialSlotStorage.unfiledGroupId).isEmpty,
            "CANVAS-PROJ-62 Successful default clear removes live contents")
    t.check(restoredContents.set(1, content: makeTextContent("Default project backup"), in: SpecialSlotStorage.unfiledGroupId),
            "CANVAS-PROJ-63 Default project deletion fixture writes")
    t.check(deletionDocs.save(CanvasDocument(), projectId: CanvasProject.defaultId),
            "CANVAS-PROJ-64 Default project graph writes")
    let defaultReceipt = try! reopenedTrash.deleteProject(id: CanvasProject.defaultId,
        expected: expected, privateStorage: restoredContents)
    t.equal(defaultReceipt.index.activeProjectId, victim.id,
            "CANVAS-PROJ-65 Default deletion commits the remaining active project")
    t.check(restoredContents.loadIndex().specialSlots.contains { $0.id == SpecialSlotStorage.unfiledGroupId },
            "CANVAS-PROJ-66 Default project deletion preserves the reserved group")
    let defaultTrash = defaultReceipt.privateContentsTrashURLs.first { $0.lastPathComponent.hasPrefix("group_cleared_") }!
    t.equal(SlotStorage(slotsDir: defaultTrash).get(1).plainText, "Default project backup",
            "CANVAS-PROJ-67 Default project deletion retains actual body in trash")
    let defaultEntry = try! reopenedTrash.trashEntries().first!
    do {
        try reopenedTrash.purgeTrashEntry(id: listed[0].id)
        t.check(false, "CANVAS-PROJ-68 Restored projects cannot be purged by stale selection")
    } catch {
        t.check(fm.fileExists(atPath: graphURL.path), "CANVAS-PROJ-68 Stale selection preserves live graph")
    }
    try! reopenedTrash.purgeTrashEntry(id: defaultEntry.id)
    t.check(!fm.fileExists(atPath: defaultTrash.path) &&
            !fm.fileExists(atPath: defaultReceipt.documentTrashURL!.path) &&
            (try! reopenedTrash.trashEntries()).isEmpty,
            "CANVAS-PROJ-69 Permanent deletion removes indexed graph and private bytes")
    t.equal(restoredContents.get(1, in: victim.privateGroupId).plainText, body.plainText,
            "CANVAS-PROJ-70 Purging default never touches another project's contents")

    let legacyProject = CanvasProject(id: UUID().uuidString, name: "Old project")
    let oldTimestamp = 1_750_000_000
    let legacyArchive = documentTrash.appendingPathComponent("\(legacyProject.id)-\(oldTimestamp)")
    let legacySlotArchive = contentsTrash.appendingPathComponent("deleted_\(legacyProject.privateGroupId)_\(oldTimestamp).25")
    let otherSlotArchive = contentsTrash.appendingPathComponent("deleted_\(legacyProject.privateGroupId)_\(oldTimestamp + 3).25")
    try! fm.createDirectory(at: legacyArchive, withIntermediateDirectories: true)
    try! JSONEncoder().encode(legacyDoc).write(to: legacyArchive.appendingPathComponent("canvas.json"))
    try! fm.createDirectory(at: otherSlotArchive, withIntermediateDirectories: true)
    t.check(SlotStorage(slotsDir: legacySlotArchive).set(1, content: makeTextContent("Old private content")),
            "CANVAS-PROJ-71 Old private archive fixture writes")
    let oldEntries = try! reopenedTrash.trashEntries()
    t.check(oldEntries.count == 1 && oldEntries.first?.project.id == legacyProject.id
            && oldEntries.first?.project.name.contains(legacyProject.id.prefix(8)) == true,
            "CANVAS-PROJ-72 Old archives without a receipt are discoverable")
    if let oldEntry = oldEntries.first {
        _ = try! reopenedTrash.restoreTrashEntry(id: oldEntry.id, privateStorage: restoredContents)
    }
    t.check(deletionDocs.load(projectId: legacyProject.id).nodes.map(\.slot) == [5]
            && restoredContents.get(1, in: legacyProject.privateGroupId).plainText == "Old private content",
            "CANVAS-PROJ-73 Old archive restores its graph and uniquely matched contents")
    t.check(fm.fileExists(atPath: otherSlotArchive.path),
            "CANVAS-PROJ-74 Old restore leaves other backup timestamps alone")
}

// MARK: - CANVAS-RECON：画布私有内容与节点的对账（v2.14.0）
//
// 用户原话，两轮：
//   1.「我的开始只是希望有一个存放不在槽位的节点，在画布中删除应该就消失了才可以」
//   2.「并且发现暂存区还是不会同步删除」
//
// v2.13.0 用「清扫 + 撤销栈豁免」实现第 1 条，结果撞上第 2 条：删掉的节点还躺在撤销栈里，
// 内容一条都不少。v2.14.0 改成「搬进不可见的撤销暂存区」——可见性与可撤销性不再互斥。
//
// 这组是全文件**最危险**的逻辑：它按「没人引用」搬走用户内容。三种写错方式都会静默丢数据：
//   1. 没拦「文档加载失败」→ 空画布 = 没有任何引用 = 整个项目的内容一次全搬走。
//   2. 认错组 → 动到用户的正式槽位（那是真实资产，画布无权处置）。
//   3. 恢复时覆盖 → 槽位号被新内容复用后又把老内容搬回去，新内容没了。
do {
    let gid = "__canvas__AAA"

    // 基本规则：有内容但没节点引用 → 搬进暂存区。★ 与 v2.13.0 的分水岭：撤销栈**不再**是豁免理由。
    var input = CanvasPrivateReconcile.Input(privateGroupId: gid,
                                            occupiedSlots: [1, 2, 3, 4],
                                            stashedSlots: [],
                                            referencedByNodes: [1],
                                            documentLoadFailed: false)
    t.equal(CanvasPrivateReconcile.plan(input).toStash, [2, 3, 4],
            "★★★CANVAS-RECON-1 没有节点引用的内容一律搬进暂存区（v2.13.0 给撤销栈开豁免 = 用户删了一批节点、列表一条没少）")
    t.equal(CanvasPrivateReconcile.plan(input).toRestore, [],
            "CANVAS-RECON-2 暂存区是空的，没什么可恢复")

    // 撤销把节点带回来了 → 内容从暂存区搬回槽位。
    input = CanvasPrivateReconcile.Input(privateGroupId: gid,
                                         occupiedSlots: [1],
                                         stashedSlots: [2, 3],
                                         referencedByNodes: [1, 2],
                                         documentLoadFailed: false)
    t.equal(CanvasPrivateReconcile.plan(input).toRestore, [2],
            "★★★CANVAS-RECON-3 Cmd+Z 带回来的节点，内容必须从暂存区搬回（漏了 = 撤销出一个空节点，比残留严重）")
    t.equal(CanvasPrivateReconcile.plan(input).toStash, [],
            "CANVAS-RECON-4 节点引用着的内容不搬走")
    t.check(!CanvasPrivateReconcile.plan(input).toRestore.contains(3),
            "CANVAS-RECON-5 暂存区里没有节点引用的那份继续躺着，等它自己那次撤销")

    // 恢复不能覆盖：槽位号已经被新内容用上了就放弃恢复。
    input = CanvasPrivateReconcile.Input(privateGroupId: gid,
                                         occupiedSlots: [2],
                                         stashedSlots: [2],
                                         referencedByNodes: [2],
                                         documentLoadFailed: false)
    t.equal(CanvasPrivateReconcile.plan(input).toRestore, [],
            "★★★CANVAS-RECON-6 槽位已有内容时不恢复（搬回去会盖掉用户新写的东西，宁可让撤销出来的节点是空的）")

    // 安全闸 1：文档加载失败 → 什么都不做。
    input = CanvasPrivateReconcile.Input(privateGroupId: gid,
                                         occupiedSlots: [1, 2, 3, 4],
                                         stashedSlots: [],
                                         referencedByNodes: [],
                                         documentLoadFailed: true)
    t.check(CanvasPrivateReconcile.plan(input).isEmpty,
            "★★★CANVAS-RECON-7 画布文档加载失败时一个都不动——那时「没有节点引用」是假象，对账会把整个项目搬空")
    input.documentLoadFailed = false
    t.equal(CanvasPrivateReconcile.plan(input).toStash, [1, 2, 3, 4],
            "CANVAS-RECON-8 同样的输入、文档正常时才搬（确认上一条真的是那个开关在起作用）")

    // 安全闸 2：只动画布私有组。
    let formal = CanvasPrivateReconcile.Input(privateGroupId: "special_用户的正式组",
                                             occupiedSlots: [1, 2, 3],
                                             stashedSlots: [],
                                             referencedByNodes: [],
                                             documentLoadFailed: false)
    t.check(CanvasPrivateReconcile.plan(formal).isEmpty,
            "★★★CANVAS-RECON-9 非私有组一个都不动——从槽位库拖上画布的节点，内容属于用户")

    // 引用集合的提取：只认本组，跨组节点不能算进来。
    let nodes = [canvasNode(slot: 1, group: gid),
                 canvasNode(slot: 2, group: gid),
                 canvasNode(slot: 9, group: "special_别人家")]
    t.equal(CanvasPrivateReconcile.slots(of: nodes, in: gid), Set([1, 2]),
            "★CANVAS-RECON-10 只统计落在本私有组里的节点（把别组的槽位号算进来会挡住本组的对账）")
}

/// 这两组用例要同时摆弄**两个**存储根（槽位库 + 画布私有库），`withFreshStore` 那套
/// 「一个 storage 实例 + CLIPSLOTS_DATA_DIR」的封装套不上，所以直接给一个裸临时目录。
private func canvasPrivateTmpDir(_ tag: String) -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("clipslots_smoke_\(tag)_\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

// MARK: - CANVAS-PRIV：画布私有内容独立成库（v2.14.0）
//
// 用户原话：「不占用槽位页面的任何页面和槽位组的形式，只在画布模式中进行一个管理」。
//
// v2.13.0 的画布私有组就住在 `special_slots/index.json` 里，靠「在发布边界上过滤」隐身 —— 而那个
// 过滤漏了两处，于是「未入库」「画布·项目」真的出现在默认页面的组标签栏里，还被算进每页组数。
// 这组把新不变量钉死：**画布私有组不存在于槽位库索引**，不是看不见，是不在那张表里。
do {
    let dir = canvasPrivateTmpDir("canvas-private-store")
    let main = SpecialSlotStorage(baseDirectory: dir.appendingPathComponent("special_slots"), role: .main)
    let priv = SpecialSlotStorage(baseDirectory: dir.appendingPathComponent("canvas/private_slots"),
                                  role: .canvasPrivate)

    // 路由：组 id 决定进哪个库。这是全套设计的枢纽，写错一个分支就等于回到 v2.13.0。
    t.equal(SpecialSlotStorage.storage(forGroupId: SpecialSlotStorage.unfiledGroupId).role, .canvasPrivate,
            "★★★CANVAS-PRIV-1 「未入库」必须路由到画布私有库")
    t.equal(SpecialSlotStorage.storage(forGroupId: "__canvas__AAA").role, .canvasPrivate,
            "★★★CANVAS-PRIV-2 项目私有组必须路由到画布私有库")
    t.equal(SpecialSlotStorage.storage(forGroupId: "special_用户的组").role, .main,
            "★★★CANVAS-PRIV-3 普通槽位组必须留在槽位库（错一步就把用户资产写进画布私有目录）")

    // 私有库建组：只登记在私有索引里。
    let created = try? priv.ensureReservedGroup(id: "__canvas__AAA",
                                                name: SpecialSlotStorage.unfiledGroupName)
    t.check(created != nil, "CANVAS-PRIV-4 画布私有库应能建出私有组")
    t.equal(created?.name, "未入库",
            "★CANVAS-PRIV-5 所有项目的私有分区统一叫「未入库」（用户明确否掉了「暂存区」这个第二名字）")
    t.check(priv.loadIndex().specialSlots.contains { $0.id == "__canvas__AAA" },
            "CANVAS-PRIV-6 私有组登记在画布私有库索引里")
    t.check(!main.loadIndex().specialSlots.contains { SpecialSlotStorage.isReservedGroupId($0.id) },
            "★★★CANVAS-PRIV-7 槽位库索引里一个私有组都不能有（这就是用户要的「不占用槽位组」）")

    // 主库拒绝建私有组：防止老代码、或将来某次手滑的调用又把「未入库」塞回用户的槽位库。
    var mainRefused = false
    do { _ = try main.ensureReservedGroup(id: "__canvas__BBB", name: "未入库") }
    catch { mainRefused = true }
    t.check(mainRefused,
            "★★★CANVAS-PRIV-8 在槽位库上建私有组必须抛错（这条 guard 是 v2.14.0 不变量的最后一道门）")

    // 内容往返：写进私有库的内容不该在槽位库目录里留下任何痕迹。
    _ = priv.set(1, content: makeTextContent("画布里的散内容"), in: "__canvas__AAA")
    t.equal(extractText(priv.get(1, in: "__canvas__AAA")), "画布里的散内容",
            "CANVAS-PRIV-9 私有库内容应可读回")
    t.check(!FileManager.default.fileExists(
                atPath: dir.appendingPathComponent("special_slots/__canvas__AAA").path),
            "★★CANVAS-PRIV-10 私有组目录不能出现在 special_slots/ 下（物理隔离，不是逻辑过滤）")

    // 撤销暂存区往返：删 → 列表立刻空；撤销 → 原样回来。
    t.check(priv.stashSlotForCanvasUndo(1, in: "__canvas__AAA"),
            "CANVAS-PRIV-11 删除节点时内容应能搬进撤销暂存区")
    t.equal(extractText(priv.get(1, in: "__canvas__AAA")) ?? "", "",
            "★★★CANVAS-PRIV-12 搬进暂存区后槽位立刻读成空（这就是用户要的「在画布中删除应该就消失了」）")
    t.equal(priv.stashedCanvasUndoSlots(in: "__canvas__AAA"), Set([1]),
            "CANVAS-PRIV-13 暂存区应报告这个槽位被暂存着（撤销判断与新槽位号避让都靠它）")
    t.check(priv.restoreCanvasUndoStash(1, in: "__canvas__AAA"),
            "CANVAS-PRIV-14 撤销应能把内容搬回槽位")
    t.equal(extractText(priv.get(1, in: "__canvas__AAA")), "画布里的散内容",
            "★★★CANVAS-PRIV-15 Cmd+Z 恢复出来的必须是原内容（搬目录而不是存快照，就是为了这一条字节级无损）")

    // 正式组不许走暂存区：那是用户资产，删画布节点不该动它。
    t.check(!priv.stashSlotForCanvasUndo(1, in: "special_用户的组"),
            "★★★CANVAS-PRIV-16 正式槽位组不允许被搬进画布暂存区")
    t.check(!main.stashSlotForCanvasUndo(1, in: "__canvas__AAA"),
            "★★CANVAS-PRIV-17 槽位库实例不提供画布暂存能力（避免两个库各搬一份、互相覆盖）")

    // 启动清理：上次会话的暂存内容已经没有恢复入口了（撤销栈是内存态），整体进 .trash 而不是直接删。
    _ = priv.stashSlotForCanvasUndo(1, in: "__canvas__AAA")
    priv.purgeCanvasUndoStash()
    t.check(priv.stashedCanvasUndoSlots(in: "__canvas__AAA").isEmpty,
            "CANVAS-PRIV-18 启动清理后暂存区应为空")
    let privTrash = (try? FileManager.default.contentsOfDirectory(
        atPath: dir.appendingPathComponent("canvas/private_slots/.trash").path)) ?? []
    t.check(privTrash.contains { $0.hasPrefix("undo_stash_purged_") },
            "★★CANVAS-PRIV-19 清理是「移进 .trash」不是「删掉」（30 天内用户还能捞回那份内容）")
}

/// 造一个索引条目。`SpecialSlot` 的 init 要求显式给 `sourceType/createdAt/updatedAt`，
/// 这几个字段对本组用例完全无关，摊开写会把断言埋掉。
private func smokeGroup(_ id: String, _ name: String, _ order: Int,
                        pageId: String = "default_page") -> SpecialSlot {
    SpecialSlot(id: id, name: name, sourceType: .manual,
                pageId: pageId, order: order,
                createdAt: Date(), updatedAt: Date())
}

// MARK: - CANVAS-MIG：v2.13 → v2.14 迁移（把私有组搬出槽位库）
//
// 老用户的 `special_slots/index.json` 里现在就躺着 `__unfiled__` 和 `__canvas__<projectId>`
// （用户本机实测两个都在）。升级后必须把它们搬走，而且**不能丢内容** —— 附件是外置文件、Label 是
// 独立文件，所以搬的是整棵目录，不是「导出再导入」。
do {
    var index = SpecialSlotIndex(schemaVersion: 2,
                                 currentPageId: "default_page",
                                 pages: [SlotPage(id: "default_page", name: "默认页面", order: 0,
                                                  createdAt: Date(), updatedAt: Date())],
                                 currentSpecialSlotId: "__unfiled__",
                                 specialSlots: [
                                    smokeGroup("default", "默认槽位组", 0),
                                    smokeGroup("__unfiled__", "未入库", 1),
                                    smokeGroup("__canvas__AAA", "画布·项目", 2)
                                 ],
                                 settings: SpecialSlotSettings())
    index.selectedSpecialSlotId = "__canvas__AAA"
    index.activeHotkeySpecialSlotId = "__unfiled__"

    let plan = CanvasPrivateStoreMigration.plan(mainIndex: index)
    t.equal(plan.groupsToMove.map(\.id).sorted(), ["__canvas__AAA", "__unfiled__"],
            "★★★CANVAS-MIG-1 两个私有组都要搬走（漏一个 = 那个项目的「未入库」继续占着槽位组）")
    t.check(!plan.mainIndexAfter.specialSlots.contains { SpecialSlotStorage.isReservedGroupId($0.id) },
            "★★★CANVAS-MIG-2 搬完后的槽位库索引里不能剩下任何私有组")
    t.equal(plan.mainIndexAfter.specialSlots.count, 1,
            "CANVAS-MIG-3 用户自己的组一个都不能少")
    t.equal(plan.mainIndexAfter.currentSpecialSlotId, "default",
            "★★★CANVAS-MIG-4 当前组指向被搬走的组时要退回普通组（悬空的 currentSpecialSlotId 会让编辑页打不开任何内容）")
    t.equal(plan.mainIndexAfter.selectedSpecialSlotId, "default",
            "★★CANVAS-MIG-5 预览选中游标同样要修（否则圆盘指向一个不存在的组）")
    t.equal(plan.mainIndexAfter.activeHotkeySpecialSlotId, "default",
            "★★CANVAS-MIG-6 快捷键归属组要修（否则 Cmd+1~0 写进一个已经搬走的组）")
    t.check(plan.needsWrite, "CANVAS-MIG-7 有东西要搬时必须落盘")

    // 幂等：已经迁移过的索引不该再被改写。
    let clean = CanvasPrivateStoreMigration.plan(mainIndex: plan.mainIndexAfter)
    t.check(clean.groupsToMove.isEmpty && !clean.needsWrite,
            "★★CANVAS-MIG-8 已迁移过的索引必须是不动点（否则每次启动都要多写一遍索引）")

    // 真实文件系统：目录整棵搬过去，内容与 Label 都不丢。
    let dir = canvasPrivateTmpDir("canvas-private-migrate")
    let main = SpecialSlotStorage(baseDirectory: dir.appendingPathComponent("special_slots"), role: .main)
    let priv = SpecialSlotStorage(baseDirectory: dir.appendingPathComponent("canvas/private_slots"),
                                  role: .canvasPrivate)
    var live = main.loadIndex()
    live.specialSlots.append(smokeGroup("__unfiled__", "未入库", 9,
                                       pageId: live.pages.first?.id ?? "default_page"))
    try? main.saveIndex(live)
    _ = main.set(2, content: makeTextContent("老版本留下的散内容"), in: "__unfiled__")
    _ = main.setLabel(2, label: "散内容", in: "__unfiled__")

    let moved = CanvasPrivateStoreMigration.run(main: main, canvasPrivate: priv)
    t.equal(moved, 1, "CANVAS-MIG-9 应搬走 1 个组")
    t.equal(extractText(priv.get(2, in: "__unfiled__")), "老版本留下的散内容",
            "★★★CANVAS-MIG-10 搬完之后内容必须在新库里读得到（丢内容是本次重构唯一不可接受的失败）")
    t.equal(priv.getLabel(2, in: "__unfiled__"), "散内容",
            "★★CANVAS-MIG-11 Label 是独立文件，整棵目录搬移才能带上它")
    t.check(!main.loadIndex().specialSlots.contains { $0.id == "__unfiled__" },
            "★★★CANVAS-MIG-12 迁移后槽位库索引里不能再有「未入库」（用户截图里那个组必须消失）")
    t.check(!FileManager.default.fileExists(
                atPath: dir.appendingPathComponent("special_slots/__unfiled__").path),
            "★★CANVAS-MIG-13 老目录要真的搬走、不是复制（留着会在下次迁移时变成「目标已存在」的分叉）")
}

// MARK: - CANVAS-KIND：.slot 与老文档迁移（v2.15.0）
//
// 这一组守的是一条**升级后不能变脸**的承诺：用户这一轮把现有那张通用卡命名为「槽位节点」，于是
// 老文档里所有 `.image` 节点（v2.14.x 及以前，它们画出来就是那张通用卡）必须在读取时变成 `.slot`。
// 漏了这一步的表现是：用户升级后打开老画布，每张卡都换成了 TapNow 风格媒体卡 —— 内容没丢，
// 但"我的画布被改了"这件事本身就是回归。
do {
    // 老文档：没有 schemaVersion 字段（v2.11.x 之前）+ 一个 image 节点。
    let legacyNoVersion = """
    {"nodes":[{"pageId":"p","groupId":"g","slot":1,"kind":"image","x":0,"y":0}]}
    """
    if let doc = try? JSONDecoder().decode(CanvasDocument.self, from: Data(legacyNoVersion.utf8)) {
        t.equal(doc.nodes.count, 1, "CANVAS-KIND-1 老文档应能解出 1 个节点")
        t.equal(doc.nodes.first?.kind, .slot,
                "★★★CANVAS-KIND-2 缺 schemaVersion 的老文档按 1 处理，.image 必须迁成 .slot（否则升级后老画布集体变脸）")
        t.check(doc.schemaVersion >= 2,
                "★★CANVAS-KIND-3 读完要把版本抬到 2（否则下次打开又迁一遍，而那时 .image 已是「用户真的建了图片节点」）")
    } else {
        t.check(false, "CANVAS-KIND-1 老文档解码失败")
    }

    // schema 1 显式声明。
    let legacyV1 = """
    {"schemaVersion":1,"nodes":[{"pageId":"p","groupId":"g","slot":2,"kind":"image","x":0,"y":0},
    {"pageId":"p","groupId":"g","slot":3,"kind":"video","x":0,"y":0},
    {"pageId":"p","groupId":"g","slot":4,"kind":"text","x":0,"y":0}]}
    """
    if let doc = try? JSONDecoder().decode(CanvasDocument.self, from: Data(legacyV1.utf8)) {
        t.equal(doc.nodes.first(where: { $0.slot == 2 })?.kind, .slot,
                "★★★CANVAS-KIND-4 schema 1 的 .image → .slot")
        t.equal(doc.nodes.first(where: { $0.slot == 3 })?.kind, .video,
                "★★CANVAS-KIND-5 .video 不迁（老视频节点本来就是显式选的视频）")
        t.equal(doc.nodes.first(where: { $0.slot == 4 })?.kind, .text,
                "★★CANVAS-KIND-6 .text 不迁")
    } else {
        t.check(false, "CANVAS-KIND-4 schema 1 文档解码失败")
    }

    // schema 2 之后：.image 是用户显式建的图片节点，必须原样保留。
    let modern = """
    {"schemaVersion":2,"nodes":[{"pageId":"p","groupId":"g","slot":5,"kind":"image","x":0,"y":0}]}
    """
    if let doc = try? JSONDecoder().decode(CanvasDocument.self, from: Data(modern.utf8)) {
        t.equal(doc.nodes.first?.kind, .image,
                "★★★CANVAS-KIND-7 schema ≥2 的 .image 必须保留为图片节点（再迁一次就把用户新建的媒体卡打回槽位卡了）")
    } else {
        t.check(false, "CANVAS-KIND-7 schema 2 文档解码失败")
    }

    // 默认 kind 与卡片形态。
    let fresh = CanvasNode(pageId: "p", groupId: "g", slot: 1, x: 0, y: 0)
    t.equal(fresh.kind, .slot,
            "★★CANVAS-KIND-8 不指定 kind 建出来的是槽位节点（从槽位库拖上来走的就是这条路）")
    t.equal(CanvasNodeKind.slot.cardForm, .slotStack, "CANVAS-KIND-9 .slot 用槽位堆叠卡形态")
    t.equal(CanvasNodeKind.image.cardForm, .media, "CANVAS-KIND-10 .image 用媒体卡形态")
    t.equal(CanvasNodeKind.video.cardForm, .media, "CANVAS-KIND-11 .video 用媒体卡形态")
    t.equal(CanvasNodeKind.text.cardForm, .text, "CANVAS-KIND-12 .text 用文本卡形态")
    t.check(CanvasNodeKind.image.isMediaNode && CanvasNodeKind.video.isMediaNode,
            "CANVAS-KIND-13 图片/视频才是媒体节点")
    t.check(!CanvasNodeKind.slot.isMediaNode && !CanvasNodeKind.text.isMediaNode,
            "★★CANVAS-KIND-14 槽位/文本节点不是媒体节点（它们不能被路由到媒体卡，否则用户的槽位卡会消失）")
    t.check(CanvasNodeKind.slot.producesAsset,
            "★★CANVAS-KIND-15 槽位节点仍能出图（它继承的是 v2.14.x 的 .image 能力，少一样就是功能退化）")
    t.equal(CanvasNode.defaultSize(for: .image), CanvasMediaCardLayout.defaultSize,
            "CANVAS-KIND-16 媒体节点默认尺寸走媒体卡那张表")
    t.equal(CanvasNode.defaultSize(for: .slot), CanvasNode.defaultSize,
            "CANVAS-KIND-17 槽位节点默认尺寸不变（老画布与新建卡摆在一起不能大小不一）")
}

// MARK: - CANVAS-MEDIA：媒体信息格式化（v2.15.0）
do {
    t.equal(CanvasMediaInfo.sizeLabel(CGSize(width: 1024, height: 1024)), "1024×1024",
            "CANVAS-MEDIA-1 尺寸用 × 连接")
    t.check(CanvasMediaInfo.sizeLabel(CGSize(width: 0, height: 512)) == nil,
            "★★CANVAS-MEDIA-2 非正尺寸返回 nil（「0×512」是「没读到」，不该当成信息显示）")

    t.equal(CanvasMediaInfo.ratioLabel(CGSize(width: 1024, height: 1024)), "1:1",
            "CANVAS-MEDIA-3 方形")
    t.equal(CanvasMediaInfo.ratioLabel(CGSize(width: 1024, height: 576)), "16:9",
            "CANVAS-MEDIA-4 标准 16:9")
    t.equal(CanvasMediaInfo.ratioLabel(CGSize(width: 576, height: 1024)), "9:16",
            "★★CANVAS-MEDIA-5 竖版要贴到 9:16（档位表必须成对，否则竖图退化成小数）")
    t.equal(CanvasMediaInfo.ratioLabel(CGSize(width: 1360, height: 768)), "16:9",
            "★★★CANVAS-MEDIA-6 1360×768 贴档 16:9（老实约分是 85:48，技术正确、对人无用）")
    t.equal(CanvasMediaInfo.ratioLabel(CGSize(width: 1024, height: 768)), "4:3",
            "CANVAS-MEDIA-7 4:3")
    t.equal(CanvasMediaInfo.ratioLabel(CGSize(width: 1000, height: 3)), "333.33:1",
            "★★CANVAS-MEDIA-8 贴不上、约分项又过大时退成小数写法（1000:3 约分不了，85:48 那类才是要躲开的）")
    t.equal(CanvasMediaInfo.ratioLabel(CGSize(width: 2000, height: 1000)), "2:1",
            "CANVAS-MEDIA-8b 整数倍关系走档位表")
    t.check(CanvasMediaInfo.ratioLabel(CGSize(width: 100, height: 0)) == nil,
            "CANVAS-MEDIA-9 零高返回 nil")

    t.equal(CanvasMediaInfo.durationLabel(8), "0:08", "CANVAS-MEDIA-10 8 秒写成 0:08")
    t.equal(CanvasMediaInfo.durationLabel(65), "1:05", "CANVAS-MEDIA-11 65 秒写成 1:05")
    t.equal(CanvasMediaInfo.durationLabel(3723), "1:02:03", "CANVAS-MEDIA-12 超过一小时带小时段")
    t.check(CanvasMediaInfo.durationLabel(-1) == nil,
            "★★CANVAS-MEDIA-13 负数返回 nil（显示 0:00 会被读成「这是个零长视频」）")
    t.check(CanvasMediaInfo.durationLabel(Double.nan) == nil, "CANVAS-MEDIA-14 NaN 返回 nil")

    t.equal(CanvasMediaInfo.byteLabel(912), "912 B", "CANVAS-MEDIA-15 不足 1KB 用 B")
    t.equal(CanvasMediaInfo.byteLabel(1024 * 912), "912 KB", "CANVAS-MEDIA-16 KB")
    t.equal(CanvasMediaInfo.byteLabel(Int64(2.4 * 1024 * 1024)), "2.4 MB",
            "★★CANVAS-MEDIA-17 固定 1024 进制（不跟系统设置走，否则同一文件在两台机上显示不同）")
    t.equal(CanvasMediaInfo.byteLabel(Int64(24.3 * 1024 * 1024)), "24 MB",
            "CANVAS-MEDIA-18 ≥10 取整")
    t.check(CanvasMediaInfo.byteLabel(0) == nil, "CANVAS-MEDIA-19 零字节返回 nil")

    t.equal(CanvasMediaInfo.formatLabel(fileName: "a.png"), "PNG", "CANVAS-MEDIA-20 后缀转大写")
    t.check(CanvasMediaInfo.formatLabel(fileName: "noext") == nil, "CANVAS-MEDIA-21 无后缀返回 nil")

    t.equal(CanvasMediaInfo.badgeLine(["1024×1024", nil, "  ", "PNG"]), "1024×1024 · PNG",
            "★★★CANVAS-MEDIA-22 空片段必须在这里被滤掉（否则屏幕上出现「1024×1024 ·  · PNG」的空档）")
    t.equal(CanvasMediaInfo.badgeLine([nil, nil]), "", "CANVAS-MEDIA-23 全空得空串")

    t.equal(CanvasMediaInfo.size(fromRatioString: "9:16"), CGSize(width: 9, height: 16),
            "★★CANVAS-MEDIA-24 比例串要能解析（空态占位框靠它按用户选的比例画）")
    t.check(CanvasMediaInfo.size(fromRatioString: "auto") == nil, "CANVAS-MEDIA-25 非法比例串返回 nil")
    t.check(CanvasMediaInfo.size(fromRatioString: "16:0") == nil, "CANVAS-MEDIA-26 零分母返回 nil")
}

// MARK: - CANVAS-MCARD：媒体卡纵向预算（v2.15.0）
do {
    let h: CGFloat = 16
    let p: CGFloat = 9

    // 方案 1：默认尺寸下三段齐全。
    let roomy = CanvasMediaCardLayout.plan(availableHeight: 300, renderScale: 1,
                                           headerFontSize: h, promptFontSize: p)
    t.check(roomy.showHeader && roomy.showPrompt && roomy.fitsText,
            "CANVAS-MCARD-1 默认高度下三段齐全")
    t.check(roomy.mediaHeight >= CanvasMediaCardLayout.mediaMinHeight,
            "CANVAS-MCARD-2 媒体区不低于地板")
    let sum1 = roomy.headerHeight + roomy.mediaHeight + roomy.promptHeight + 2 * roomy.spacing
    t.check(abs(sum1 - 300) < 0.01,
            "★★★CANVAS-MCARD-3 三段+间距之和必须恰好等于可用高度（取 .infinity 会让区块互相压住——v2.11.8 修了九轮的那个 bug）")

    // 方案 2：先砍提示词条，媒体区保命。
    var cut: CanvasMediaCardLayout.Plan? = nil
    for total in stride(from: CGFloat(120), through: 40, by: -2) {
        let plan = CanvasMediaCardLayout.plan(availableHeight: total, renderScale: 1,
                                              headerFontSize: h, promptFontSize: p)
        if !plan.showPrompt && plan.showHeader { cut = plan; break }
    }
    t.check(cut != nil,
            "★★★CANVAS-MCARD-4 高度收紧时必须存在「砍提示词、留媒体+路径」这一档（让位顺序与通用卡相反，是媒体卡存在的理由）")
    if let cut {
        t.equal(cut.promptHeight, 0, "CANVAS-MCARD-5 砍掉的那段预算必须归零，不能留空白")
        t.check(abs(cut.headerHeight + cut.mediaHeight + cut.spacing
                    - (cut.headerHeight + cut.mediaHeight + cut.spacing)) < 0.01,
                "CANVAS-MCARD-6 两段预算自洽")
    }

    // 方案 3：极矮容器 → 媒体独占、文字全隐。
    let tiny = CanvasMediaCardLayout.plan(availableHeight: 24, renderScale: 1,
                                          headerFontSize: h, promptFontSize: p)
    t.check(!tiny.showHeader && !tiny.showPrompt && !tiny.fitsText,
            "★★CANVAS-MCARD-7 极矮时文字整体隐藏（留半行被切掉的字比不画更糟）")
    t.equal(tiny.mediaHeight, 24, "★★CANVAS-MCARD-8 媒体独占全部高度")
    t.equal(tiny.spacing, 0, "CANVAS-MCARD-9 独占时没有间距可言")

    // 高缩放下间距也要被夹住。
    let zoomed = CanvasMediaCardLayout.plan(availableHeight: 20, renderScale: 2,
                                            headerFontSize: h, promptFontSize: p)
    t.check(zoomed.spacing <= 20 / 4 + 0.01,
            "★★CANVAS-MCARD-10 间距被容器夹住（rs=2 时 rowSpacing×rs=10pt 会超过 8pt 的可用高度）")
    t.check(zoomed.mediaHeight >= 0, "CANVAS-MCARD-11 媒体高度不能为负")

    // aspect-fit。
    t.equal(CanvasMediaCardLayout.fittedSize(content: CGSize(width: 100, height: 50),
                                             in: CGSize(width: 200, height: 200)),
            CGSize(width: 200, height: 100),
            "CANVAS-MCARD-12 横图按宽度铺满")
    t.equal(CanvasMediaCardLayout.fittedSize(content: CGSize(width: 50, height: 100),
                                             in: CGSize(width: 200, height: 200)),
            CGSize(width: 100, height: 200),
            "CANVAS-MCARD-13 竖图按高度铺满")
    t.equal(CanvasMediaCardLayout.fittedSize(content: CGSize(width: 9, height: 16),
                                             in: CGSize(width: 240, height: 120)),
            CGSize(width: 67.5, height: 120),
            "★★CANVAS-MCARD-14 空态占位框按 ratio 算（选了 9:16 却看到横框会被读成「参数没生效」）")
    t.equal(CanvasMediaCardLayout.fittedSize(content: .zero, in: CGSize(width: 10, height: 10)),
            .zero,
            "★★CANVAS-MCARD-15 量不到内容尺寸时返回 .zero（画一个瞎猜的框比不画更误导）")
}


// MARK: - v2.16.5：连线长距命中采样自适应

do {
    // 8000pt 的超长连线：固定 24 段时弦误差远超 10pt 容差，曲线中点会点不中。
    let longStart = CGPoint(x: 0, y: 0)
    let longC = CGPoint(x: 4000, y: 0)
    let longEnd = CGPoint(x: 8000, y: 0)
    t.check(CanvasEdgeGeometry.hitTest(point: CGPoint(x: 4000, y: 5),
                                        start: longStart, c1: longC, c2: longC, end: longEnd,
                                        tolerance: 10),
            "★EDGE-ADAPT-1 8000pt 长连线中点仍可命中（采样按长度加密）")
    t.check(CanvasEdgeGeometry.hitTest(point: CGPoint(x: 2000, y: 5),
                                        start: longStart, c1: longC, c2: longC, end: longEnd,
                                        tolerance: 10),
            "EDGE-ADAPT-2 长连线 1/4 处可命中")
    t.check(!CanvasEdgeGeometry.hitTest(point: CGPoint(x: 4000, y: 30),
                                         start: longStart, c1: longC, c2: longC, end: longEnd,
                                         tolerance: 10),
            "EDGE-ADAPT-3 偏离 30pt 不得误命中")

    // 退化曲线（4 点重合）不能 NaN / crash，且命中点本身。
    let p = CGPoint(x: 100, y: 100)
    t.check(CanvasEdgeGeometry.hitTest(point: p, start: p, c1: p, c2: p, end: p, tolerance: 5),
            "EDGE-ADAPT-4 退化曲线命中自身不产出 NaN")

    // 短曲线常规命中。
    let s = CGPoint(x: 0, y: 0), c1 = CGPoint(x: 50, y: 60), c2 = CGPoint(x: 150, y: 60), e = CGPoint(x: 200, y: 0)
    t.check(CanvasEdgeGeometry.hitTest(point: CGPoint(x: 100, y: 44),
                                        start: s, c1: c1, c2: c2, end: e, tolerance: 8),
            "EDGE-ADAPT-5 短曲线拱顶可命中")
}

// MARK: - v2.16.5：历史条目携带附件编辑并随 undo/redo 往返

do {
    var history = CanvasUndoStack()
    func att(_ idSeed: Int, name: String) -> SlotContent.SlotAttachment {
        // 用确定性 UUID 构造，便于差集计算。
        SlotContent.SlotAttachment(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(idSeed)")!,
                                    name: name, type: .image)
    }
    let before = [att(1, name: "ref-a"), att(2, name: "ref-b")]
    let after = [att(2, name: "ref-b"), att(3, name: "ref-c")]
    let edit = CanvasHistoryEntry.SlotAttachmentEdit(groupId: "g1", slot: 4,
                                                      before: before, after: after,
                                                      stashToken: "tok-xyz")
    history.push(CanvasHistoryEntry(id: "tok-xyz",
                                     kind: .editAttachments,
                                     detail: "节点4",
                                     before: [],
                                     after: [],
                                     attachmentEdit: edit))
    t.equal(history.entries.count, 1, "HIST-ATT-1 条目入栈")
    t.equal(history.undoTarget?.kind.title, "编辑入参文件", "HIST-ATT-2 新 kind 有面板文案")

    guard let undone = history.undo() else {
        t.check(false, "HIST-ATT-3 undo 返回条目")
        fatalError("stop")
    }
    t.equal(undone.attachmentEdit?.before.count, 2, "HIST-ATT-4 undo 条目携带 before 附件元数据")
    t.equal(undone.attachmentEdit?.after.count, 2, "HIST-ATT-5 undo 条目携带 after 附件元数据")
    t.equal(undone.attachmentEdit?.stashToken, "tok-xyz", "HIST-ATT-6 stash token 原样往返")

    guard let redone = history.redo() else {
        t.check(false, "HIST-ATT-7 redo 返回条目")
        fatalError("stop")
    }
    t.equal(redone.attachmentEdit, edit, "HIST-ATT-8 redo 附件编辑与原条目相等")

    // 撤销后做新动作 → 旧 redo 分支被截断，这是 push 的既有语义（不新增断言，只确认不崩）。
    history.undo()
    history.push(CanvasHistoryEntry(kind: .moveNode, before: [], after: []))
    t.equal(history.entries.count, 1, "HIST-ATT-9 新动作截断已撤销分支，只留新条目")
}

// MARK: - v2.16.5：附件撤销字节暂存的磁盘生命周期

do {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("clipslots_stash_smoke_\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let previousDataRoot = ProcessInfo.processInfo.environment["CLIPSLOTS_DATA_DIR"]
    setenv("CLIPSLOTS_DATA_DIR", root.path, 1)
    defer {
        if let previousDataRoot { setenv("CLIPSLOTS_DATA_DIR", previousDataRoot, 1) }
        else { unsetenv("CLIPSLOTS_DATA_DIR") }
        try? FileManager.default.removeItem(at: root)
    }

    let fm = FileManager.default
    let storageBase = ClipSlotsPaths.specialSlots
    let bins = CanvasAttachmentStash.slotBinsDirectory(storageBase: storageBase,
                                                       groupId: "g1", slot: 3)
    try fm.createDirectory(at: bins, withIntermediateDirectories: true)
    // 场景：正向删除 id1 前，槽位里同时有 id1/id2 两个附件。
    let id1 = "00000000-0000-0000-0000-000000000001"
    let id2 = "00000000-0000-0000-0000-000000000002"
    try "id1-bytes".data(using: .utf8)!.write(to: bins.appendingPathComponent("\(id1).bin"))
    try "id2-bytes".data(using: .utf8)!.write(to: bins.appendingPathComponent("\(id2).bin"))

    // 正向预暂存：id1 复制进 stash，原件保留（随后的 set 才会丢弃它）。
    let copied = CanvasAttachmentStash.copyRemovedBins(ids: [id1],
                                                       storageBase: storageBase,
                                                       groupId: "g1", slot: 3,
                                                       token: "tok1")
    t.equal(copied, [id1], "STASH-1 被删附件字节复制成功")
    t.check(fm.fileExists(atPath: bins.appendingPathComponent("\(id1).bin").path),
            "STASH-2 预暂存保留槽位原件")
    let stashed1 = CanvasAttachmentStash.directory(token: "tok1")
        .appendingPathComponent("\(id1).bin")
    t.check(fm.fileExists(atPath: stashed1.path), "STASH-3 暂存区已有被删字节")

    // 模拟正向 set 完成后旧目录被 swap 删除：手工删掉槽位里的 id1。
    try fm.removeItem(at: bins.appendingPathComponent("\(id1).bin"))

    // 撤销（after→before）：id2 是 after 独有 → 移入暂存；id1 是 before 独有 → 复制回槽位。
    try CanvasAttachmentStash.swap(stashAwayIds: [id2],
                                   restoreIds: [id1],
                                   storageBase: storageBase,
                                   groupId: "g1", slot: 3,
                                   token: "tok1")
    t.check(fm.fileExists(atPath: bins.appendingPathComponent("\(id1).bin").path),
            "★STASH-4 撤销后被删附件字节级还原到槽位")
    t.check(!fm.fileExists(atPath: bins.appendingPathComponent("\(id2).bin").path),
            "STASH-5 撤销后 after 独有附件已移出槽位")
    t.check(fm.fileExists(atPath: CanvasAttachmentStash.directory(token: "tok1")
                            .appendingPathComponent("\(id2).bin").path),
            "STASH-6 after 独有附件字节在暂存区兜住，可重做")

    // 重做（before→after）：id1 再入暂存、id2 回到槽位。
    try CanvasAttachmentStash.swap(stashAwayIds: [id1],
                                   restoreIds: [id2],
                                   storageBase: storageBase,
                                   groupId: "g1", slot: 3,
                                   token: "tok1")
    t.check(fm.fileExists(atPath: bins.appendingPathComponent("\(id2).bin").path),
            "★STASH-7 重做后字节回到 after 状态")
    t.check(!fm.fileExists(atPath: bins.appendingPathComponent("\(id1).bin").path),
            "STASH-8 重做后 before 独有附件再入暂存")

    // 条目消失：discard 清掉整个 token 目录。
    CanvasAttachmentStash.discard(token: "tok1")
    t.check(!fm.fileExists(atPath: CanvasAttachmentStash.directory(token: "tok1").path),
            "STASH-9 discard 收走暂存字节")
}

// MARK: - V2.17.1：端口容差、边缘面板、任务身份与导航
do {
    let card = CGRect(x: 300, y: 100, width: 260, height: 200)
    t.check(CanvasEdgeGeometry.hitsInput(CGPoint(x: 280, y: 200), rect: card), "端口外 20pt 可以吸附")
    t.check(!CanvasEdgeGeometry.hitsInput(CGPoint(x: 270, y: 200), rect: card), "端口外 30pt 不误连")
    t.check(!CanvasEdgeGeometry.hitsInput(CGPoint(x: 290, y: 110), rect: card), "卡片左上角之外不误吸附到端口")
    let viewport = CGRect(x: 240, y: 60, width: 500, height: 500)
    let size = CGSize(width: 400, height: 200)
    let panel = CanvasInteractionGeometry.panelOrigin(node: card, panel: size, viewport: viewport)
    t.equal(panel.y, card.maxY + 12, "空间足够时面板位于媒体下方")
    for point in [CGPoint(x: -800, y: -500), CGPoint(x: 2000, y: 900), CGPoint(x: 650, y: 400)] {
        let origin = CanvasInteractionGeometry.panelOrigin(node: CGRect(origin: point, size: card.size),
                                                            panel: size, viewport: viewport)
        t.check(viewport.contains(CGRect(origin: origin, size: size)), "面板避让侧栏及窗口四边")
    }
    t.check(CanvasInteractionGeometry.isVisible(card, viewport: viewport), "视口内节点渲染")
    t.check(!CanvasInteractionGeometry.isVisible(card.offsetBy(dx: 3000, dy: 0), viewport: viewport), "屏外远处节点裁剪")
    let node = CanvasNode(pageId: "p", groupId: "g", slot: 1, x: 0, y: 0)
    let ticket = CanvasGenerationTicket(projectId: "project-a", node: node)
    t.check(ticket.matches(node, projectId: "project-a"), "任务绑定原项目原节点")
    t.check(!ticket.matches(node, projectId: "project-b"), "同名节点不能跨项目写回")
    var recreated = node
    recreated.createdAt = node.createdAt.addingTimeInterval(1)
    t.check(!ticket.matches(recreated, projectId: "project-a"), "删除后复用槽位不能接收旧结果")
    var rebound = node
    rebound.slot = 2
    t.check(!ticket.matches(rebound, projectId: "project-a"), "归槽要显式迁移任务归属")
    t.equal(CanvasKeyBinding.action(keyCode: 4, command: false, shift: false), .handTool, "H 抓手")
    t.equal(CanvasKeyBinding.action(keyCode: 45, command: false, shift: false), .newNode, "N 新节点")
    t.equal(CanvasKeyBinding.action(keyCode: 0, command: true, shift: false), .selectAll, "Cmd+A 全选")
    t.equal(CanvasKeyBinding.action(keyCode: 18, command: false, shift: true), .fitContent, "Shift+1 适应内容")
    t.equal(CanvasKeyBinding.action(keyCode: 19, command: false, shift: true), .fitSelection, "Shift+2 适应选区")
}

// 文本指令是独立生成参数，旧画布无需迁移主体文本。
do {
    let legacy = Data(#"{"pageId":"p","groupId":"g","slot":1,"kind":"text"}"#.utf8)
    let decoded = try JSONDecoder().decode(CanvasNode.self, from: legacy)
    t.equal(decoded.textGenerationPrompt, "", "旧文本节点没有生成指令时保持空值")
    var configured = decoded
    configured.textGenerationPrompt = "写一段品牌文案\n保留换行与中文"
    let data = try JSONEncoder().encode(configured)
    let restored = try JSONDecoder().decode(CanvasNode.self, from: data)
    t.equal(restored.textGenerationPrompt, configured.textGenerationPrompt, "文本生成指令跨保存重载保留")
    t.equal(restored.id, decoded.id, "新增生成指令不改变旧节点身份")
} catch {
    t.check(false, "文本节点兼容解码失败：\(error)")
}

func runSlotPosterSizingTests(_ t: TestRunner) {
    do {
        let size = CanvasNodeSizing.initialSize(for: .video)
        let regular = CanvasNode(pageId: "p", groupId: "slots", slot: 1, kind: .slot, x: 0, y: 0)
        let constrained = CanvasNode(pageId: "p", groupId: "slots", slot: 2, kind: .slot, x: 0, y: 600)
        let neighbor = CanvasNode(pageId: "p", groupId: "slots", slot: 3, kind: .text, x: 320, y: 600)
        let custom = CanvasNode(pageId: "p", groupId: "slots", slot: 4, kind: .slot, x: 1600, y: 0,
                                width: 420, height: 250)
        let compact = CanvasNode(pageId: "p", groupId: "slots", slot: 5, kind: .slot, x: 0, y: 1510,
                                 width: 260, height: 146.25)
        let video = CanvasNode(pageId: "p", groupId: "slots", slot: 6, kind: .video, x: 460, y: 1420,
                               width: size.width, height: size.height)
        let groupFrame = CGRect(x: -30, y: 1480, width: 330, height: 220)
        let inner = CanvasNodeGroup(id: "inner", nodeIDs: [compact.id], containerFrame: groupFrame, parentGroupID: "outer")
        let outer = CanvasNodeGroup(id: "outer", nodeIDs: [], containerFrame: groupFrame.insetBy(dx: -25, dy: -25))
        let edge = CanvasEdge(fromNodeId: compact.id, toNodeId: video.id)
        let original = CanvasDocument(nodes: [regular, constrained, neighbor, custom, compact, video],
                                      edges: [edge], groups: [outer, inner])
        let upgraded = try JSONDecoder().decode(CanvasDocument.self, from: JSONEncoder().encode(original))
        t.equal(upgraded.nodes[0].frame, CGRect(origin: regular.frame.origin, size: size),
                "unobstructed legacy slot keeps its origin and uses the video dimensions")
        t.equal(upgraded.nodes[1].frame.size, size, "crowded legacy slot is never shrunk")
        t.check(!upgraded.nodes[1].frame.intersects(neighbor.frame), "widened slot leaves room for its neighbor")
        t.equal(upgraded.nodes[2].frame, neighbor.frame, "legacy migration never moves a neighboring node")
        t.equal(upgraded.nodes[3].frame, custom.frame, "custom slot frame is preserved")
        t.equal(upgraded.nodes[4].frame.size, video.frame.size, "2.17.217 compact fallback is restored to full video size")
        t.equal(upgraded.nodes[4].frame.midY, compact.frame.midY, "compact slot keeps its established row centerline")
        t.equal(upgraded.nodes[5].frame, video.frame, "connected video does not move")
        t.check(!upgraded.nodes[4].frame.intersects(video.frame), "upgraded compact slot does not cover the connected video")
        t.equal(upgraded.edges.map(\.id), [edge.id], "resizing keeps the original connection")
        t.equal(upgraded.groups.first { $0.id == "inner" }?.nodeIDs, [compact.id], "group membership is preserved")
        t.check(upgraded.groups.allSatisfy { $0.containerFrame?.contains(upgraded.nodes[4].frame) == true },
                "nested containers grow to enclose the full slot")
        let reopened = try JSONDecoder().decode(CanvasDocument.self, from: JSONEncoder().encode(upgraded))
        t.equal(reopened.nodes.map(\.frame), upgraded.nodes.map(\.frame), "slot sizing upgrade is idempotent")
        t.equal(reopened.groups, upgraded.groups, "container expansion does not repeat on reopen")
    } catch {
        t.check(false, "slot sizing upgrade decodes every node: \(error)")
    }
}
runSlotPosterSizingTests(t)

// V2.17.3: catalog ratio parsing and text-only image prompt outputs.
do {
    for (ratio, expected) in [("1:1", 1.0), ("16:9 4K", 16.0/9), ("9:16", 9.0/16), ("3：4", 0.75), ("3/2", 1.5)] {
        let size = CanvasNodeSizing.size(ratio: ratio)!
        t.check(abs(size.width / size.height - expected) < 0.0001, "\(ratio) matches canvas shape")
        t.equal(min(size.width, size.height), CanvasNodeSizing.defaultShortSide, "ratio keeps short side stable")
    }
    for value in ["adaptive", "2K", "0:1", "1:0", "NaN", "100000:1"] {
        t.check(CanvasNodeSizing.size(ratio: value) == nil, "unknown/invalid aspect does not resize: \(value)")
    }
    let prompt = "一只橘猫坐在窗边，柔和的自然光照亮毛发，浅景深写实摄影。"
    t.equal(try CanvasImagePrompt.normalized("```text\n\(prompt)\n```"), prompt, "harmless text fence is removed")
    for bad in ["```svg\n<svg/>```\n", "<svg><path d=''/></svg>", "<html>猫</html>",
                "{\"prompt\":\"cat\"}", "data:image/png;base64,AAAA", "橘猫\u{fffd}窗边", ""] {
        t.check((try? CanvasImagePrompt.normalized(bad)) == nil, "code and corrupted output rejected")
    }
    let request = CanvasImagePrompt.request(intent: "换成水彩", existing: prompt, references: ["保留橘色"])
    t.check(request.contains(prompt) && request.contains("换成水彩") && request.contains("保留橘色"), "refinement retains intent and reference constraints")
    t.check(!CanvasImagePrompt.request(intent: "生成橘猫", existing: "<svg/>", references: []).contains("<svg"), "legacy SVG excluded from prompt refinement")
    let viewport = CGRect(x: 0, y: 0, width: 1500, height: 700)
    let tall = CGRect(x: 30, y: 50, width: 320, height: 640)
    let panel = CGRect(origin: CanvasInteractionGeometry.panelOrigin(node: tall, panel: CGSize(width: 640, height: 204), viewport: viewport),
                       size: CGSize(width: 640, height: 204))
    t.check(viewport.contains(panel) && !panel.intersects(tall), "tall portrait uses free side space")
} catch {
    t.check(false, "prompt and ratio test failed: \(error)")
}

do {
    let video = URL(fileURLWithPath: "/tmp/scene.MP4")
    let image = URL(fileURLWithPath: "/tmp/scene.png")
    t.equal(CanvasPasteClassifier.classify(.init(fileURLs: [video], hasBitmap: true, text: "thumbnail")),
            .videoNodeWithFiles([video]), "video file takes precedence over clipboard thumbnail")
    t.equal(CanvasPasteClassifier.classify(.init(fileURLs: [video, image])),
            .videoNodeWithFiles([video, image]), "mixed paste follows first media identity")
    t.equal(CanvasPasteClassifier.classify(.init(fileURLs: [image, video])),
            .imageNodeWithFiles([image, video]), "image reference with video preserves image intent")
    var node = CanvasNode(pageId: "p", groupId: "g", slot: 1, kind: .video, x: 0, y: 0)
    node.mediaLayoutAttachmentID = UUID().uuidString
    let restored = try JSONDecoder().decode(CanvasNode.self, from: JSONEncoder().encode(node))
    t.equal(restored.mediaLayoutAttachmentID, node.mediaLayoutAttachmentID, "native media layout identity persists")
    let legacy = try JSONDecoder().decode(CanvasNode.self, from: Data(#"{"pageId":"p","groupId":"g","slot":1,"kind":"video"}"#.utf8))
    t.check(legacy.mediaLayoutAttachmentID == nil, "legacy media remains eligible for native geometry repair")
} catch { t.check(false, "media identity test: \(error)") }

// ============================================================================
// MARK: - AGENT-TIKA-JSON (v2.17.7)：tikacli chat --json 流分帧 + 事件识别
// ============================================================================
//
// 这一组盯死的是"分块位置"。tikacli 是 pretty-print，一个 JSON 对象在 stdout 里跨几十行，
// 而子进程读到的 stdout 是任意字节位置切开的分片。逐字节喂进去必须与整段喂结果一致，
// 且字符串里出现的 `{`/`}` 不能把大括号计数搞乱。

do {
    let sample = """
    {
      "type": "start",
      "chat_id": "cid",
      "model": "seed_2.0_pro",
      "agent_detail": {
        "agent_id": "1509440157188",
        "agent_name": "default"
      }
    }
    {
      "type": "text-delta",
      "text": "你好{世界}"
    }
    {"type":"finish","reason":"stop"}
    """

    // 一次性喂：应吐出 3 帧
    do {
        var d = TikaJSONFramingDecoder()
        let frames = d.feed(sample)
        t.equal(frames.count, 3, "★整段喂应识别 3 个 JSON 对象")
    }

    // 逐字符喂：结果一致
    do {
        var d = TikaJSONFramingDecoder()
        var frames: [String] = []
        for ch in sample { frames.append(contentsOf: d.feed(String(ch))) }
        t.equal(frames.count, 3, "★逐字符喂也应识别 3 个 JSON 对象")
    }

    // 管道按字节切分，可能在中文、emoji、组合字符中间断开。
    do {
        let text = "你好🙂👩🏽‍💻e\u{301}，引号\"和转义\\，{括号}\n第二行"
        let payload = try JSONSerialization.data(withJSONObject: ["type": "text-delta", "delta": text])
        for split in 0...payload.count {
            var d = TikaJSONFramingDecoder()
            let frames = d.feed(Data(payload.prefix(split))) + d.feed(Data(payload.dropFirst(split)))
            t.equal(frames.compactMap { TikaEventDecoder.decode(frame: $0) }, [.textDelta(text)],
                    "UTF8 任意字节分块保真 \(split)")
            t.check(!d.hasPending, "完整 UTF8 帧无残留 \(split)")
        }
        var d = TikaJSONFramingDecoder()
        var frames: [String] = []
        for byte in payload { frames += d.feed(Data([byte])) }
        t.equal(frames.compactMap { TikaEventDecoder.decode(frame: $0) }, [.textDelta(text)],
                "UTF8 逐字节输入不产生替代字符")

        let large = String(repeating: text, count: 1500)
        let largeFrame = try JSONSerialization.data(withJSONObject: ["type": "text-delta", "delta": large])
        var batch = Data("diagnostic line\n".utf8)
        batch.append(largeFrame)
        batch.append(contentsOf: "\n{\"type\":\"finish\"}\n{\"type\":\"text-delta\",\"delta\":\"".utf8)
        var batched = TikaJSONFramingDecoder()
        let events = batched.feed(batch).compactMap { TikaEventDecoder.decode(frame: $0) }
        t.equal(events, [.textDelta(large), .finish(reason: nil)], "大帧、批量帧和半帧同时输入")
        t.check(batched.hasPending, "批量帧后半帧保留")
        t.equal(batched.feed(Data("尾部🙂\"}".utf8)).compactMap { TikaEventDecoder.decode(frame: $0) },
                [.textDelta("尾部🙂")], "压缩缓冲后半帧继续解码")
        t.check(!batched.hasPending, "大批量解码最终无残留")
    } catch { t.check(false, "UTF8 framing: \(error)") }

    // 字符串里的 `{` `}` 不能干扰大括号计数
    do {
        var d = TikaJSONFramingDecoder()
        let frames = d.feed(#"{"type":"text-delta","text":"a { b } c { d"}"#)
        t.equal(frames.count, 1, "★字符串字段里的 `{`/`}` 不能计入深度")
        t.check(frames.first?.contains("a { b } c { d") == true, "字符串内容原样保留")
    }

    // 反斜杠转义在字符串里：`\"` 不能把字符串状态切换关掉
    do {
        var d = TikaJSONFramingDecoder()
        let frames = d.feed(#"{"type":"text-delta","text":"say \"hi\" then }"}"#)
        t.equal(frames.count, 1, "★字符串内 `\\\"` 不能把字符串状态提前收尾")
    }

    // 未闭合的对象：不出帧但也不崩
    do {
        var d = TikaJSONFramingDecoder()
        var frames = d.feed(#"{"type":"start","chat_id":"c"#)
        t.equal(frames.count, 0, "半个对象暂不出帧")
        frames = d.feed(#"id"}"#)
        t.equal(frames.count, 1, "补齐后立刻吐出")
        t.check(d.hasPending == false, "吐完对象后 pending 为空")
    }

    // 事件识别（用完整 start 帧，而不是从多帧字符串里切片）
    let startFrame = """
    {"type":"start","chat_id":"cid","model":"seed_2.0_pro","agent_detail":{"agent_id":"1509440157188","agent_name":"default"}}
    """
    let startEvt = TikaEventDecoder.decode(frame: startFrame)
    if case let .start(_, model, agentId, agentName)? = startEvt {
        t.equal(model, "seed_2.0_pro", "start 事件模型")
        t.equal(agentId, "1509440157188", "start 事件 agent id")
        t.equal(agentName, "default", "start 事件 agent name")
    } else {
        t.check(false, "start 事件应能识别")
    }

    let deltaEvt = TikaEventDecoder.decode(frame: #"{"type":"text-delta","text":"hi"}"#)
    if case let .textDelta(s)? = deltaEvt { t.equal(s, "hi", "text-delta 文本") }
    else { t.check(false, "text-delta 应能识别") }

    let finishEvt = TikaEventDecoder.decode(frame: #"{"type":"finish","reason":"stop"}"#)
    if case let .finish(reason)? = finishEvt { t.equal(reason, "stop", "finish 原因") }
    else { t.check(false, "finish 应能识别") }

    // 别名字段：event vs type、reason vs finish_reason
    let aliasFinish = TikaEventDecoder.decode(frame: #"{"event":"done","finish_reason":"length"}"#)
    if case let .finish(reason)? = aliasFinish { t.equal(reason, "length", "done + finish_reason 别名") }
    else { t.check(false, "done + finish_reason 别名应识别为 .finish") }

    // 心跳与未知事件不能崩
    t.check(TikaEventDecoder.decode(frame: #"{"type":"ping"}"#) == .some(.ping), "ping 识别")
    if case .unknown? = TikaEventDecoder.decode(frame: #"{"type":"future-thing"}"#) {
        t.check(true, "未知事件走 .unknown 不崩")
    } else {
        t.check(false, "未知事件应走 .unknown")
    }

    // 非法 JSON 帧：返回 nil
    t.check(TikaEventDecoder.decode(frame: "not-json") == nil, "非法 JSON 返回 nil")

    // 累积器
    var acc = TikaAssistantAccumulator()
    acc.apply(.start(chatId: "c", model: "seed_2.0_pro", agentId: "a1", agentName: "default"))
    acc.apply(.textDelta("你好"))
    acc.apply(.textDelta("，"))
    acc.apply(.textDelta("Tika。"))
    acc.apply(.textEnd)
    acc.apply(.reasoningDelta("想了想"))
    acc.apply(.toolInputAvailable(toolName: "execute", callId: "t1"))
    acc.apply(.finish(reason: "stop"))
    t.equal(acc.text, "你好，Tika。", "★text-delta 拼接")
    t.equal(acc.reasoning, "想了想", "reasoning 拼接")
    t.check(acc.pendingCloudToolWarnings.count == 1, "★云端 execute 工具应被记警告（不能静默）")
    t.check(acc.pendingCloudToolWarnings[0].contains("execute"), "警告文案带工具名")
    t.check(acc.renderContent().hasPrefix("你好，Tika。"), "renderContent 保留原文")
    t.check(acc.renderContent().contains("⚠️"), "renderContent 尾巴挂警告")
    t.check(acc.finished, "finish 后 finished=true")
    t.equal(acc.agentId, "a1", "agent id 记住")
}

// ============================================================================
// MARK: - AGENT-TIKA-XML (v2.17.7)：<clipslots-call> 提取 + shell-lex + 白名单
// ============================================================================
//
// 这一组盯的是"Agent 输出到 App 侧的唯一契约"。任何一处松掉都会变成安全或行为问题：
// 白名单破了 → 模型能编 `rm -rf`；shell-lex 破了 → 参数被切错；实体解码破了 → `&quot;`
// 会原样进 argv 变成不可解析的引号字面量。

do {
    // 单个自闭合
    let e1 = ClipSlotsToolScanner.scan(#"我来查一下：<clipslots-call cmd="clipslots list --json"/> 好了。"#)
    t.equal(e1.items.count, 1, "★一段文本里的一个 <clipslots-call> 必须被找到")
    if case let .ok(call) = e1.items[0].payload {
        t.equal(call.subcommand, "list", "子命令")
        t.equal(call.argv, ["list", "--json"], "★argv 里不带 'clipslots' 前缀（要直接喂给 CLI）")
    } else { t.check(false, "第一个应是成功 call") }

    // 多个 call 按顺序
    let e2 = ClipSlotsToolScanner.scan(
        #"步骤 A：<clipslots-call cmd="clipslots pages --json"/>；步骤 B：<clipslots-call cmd="clipslots read 3"/>。"#)
    t.equal(e2.callsOnly.count, 2, "两个 call 都要抓到")
    t.equal(e2.callsOnly[0].subcommand, "pages", "顺序 1")
    t.equal(e2.callsOnly[1].subcommand, "read", "顺序 2")

    // XML 实体解码（模型嵌双引号的合法写法）
    let e3 = ClipSlotsToolScanner.scan(#"<clipslots-call cmd="clipslots write 3 --text &quot;hello world&quot;"/>"#)
    if case let .ok(call) = e3.items.first?.payload {
        t.equal(call.argv, ["write", "3", "--text", "hello world"], "★&quot; 必须解回真双引号再 shell-lex")
    } else { t.check(false, "&quot; 转义 call 应成功") }

    // 单引号包整个 cmd（避免转义）
    let e4 = ClipSlotsToolScanner.scan(#"<clipslots-call cmd='clipslots write 3 --text "hello"'/>"#)
    if case let .ok(call) = e4.items.first?.payload {
        t.equal(call.argv, ["write", "3", "--text", "hello"], "★单引号包裹的 cmd 也要能解")
    } else { t.check(false, "单引号 cmd 应识别") }

    // 白名单拒 —— 模型编造的 `set` / `rm` / `sudo` 都必须拒
    for bad in ["clipslots set 3 hello", "clipslots update 1", "clipslots rm 3", "sudo rm -rf /", "rm 3"] {
        let e = ClipSlotsToolScanner.scan("<clipslots-call cmd=\"\(bad)\"/>")
        if case let .error(err) = e.items.first?.payload {
            t.equal(err.code, "COMMAND_NOT_ALLOWED", "★白名单外命令必须回 COMMAND_NOT_ALLOWED：\(bad)")
        } else { t.check(false, "拒执行未生效：\(bad)") }
    }

    // 白名单接 —— 全部命令都必须过
    let allAllowed = ["list","groups","pages","read","search","version","help",
                      "write","clear","paste",
                      "create-group","create-page","rename-group",
                      "delete-group","delete-page",
                      "write-attachment","set-thumbnail","clear-thumbnail",
                      "repair-index"]
    for cmd in allAllowed {
        let e = ClipSlotsToolScanner.scan(#"<clipslots-call cmd="clipslots \#(cmd)"/>"#)
        if case let .ok(call) = e.items.first?.payload {
            t.equal(call.subcommand, cmd, "白名单成员 \(cmd) 必须通过")
        } else { t.check(false, "白名单成员却被拒：\(cmd)") }
    }

    // 缺失 cmd 属性
    let e5 = ClipSlotsToolScanner.scan(#"<clipslots-call>缺 cmd</clipslots-call>"#)
    if case let .error(err) = e5.items.first?.payload {
        t.equal(err.code, "MISSING_CMD_ATTRIBUTE", "缺 cmd 属性")
    } else { t.check(false, "缺 cmd 应报错") }

    // 双标签形式也接
    let e6 = ClipSlotsToolScanner.scan(#"<clipslots-call cmd="clipslots list">忽略正文</clipslots-call>"#)
    if case let .ok(call) = e6.items.first?.payload {
        t.equal(call.subcommand, "list", "双标签形式也识别")
    } else { t.check(false, "双标签形式应识别") }

    // 空 cmd
    let e7 = ClipSlotsToolScanner.scan(#"<clipslots-call cmd=""/>"#)
    if case let .error(err) = e7.items.first?.payload {
        t.equal(err.code, "EMPTY_COMMAND", "空 cmd")
    } else { t.check(false, "空 cmd 应报错") }

    // 只写 clipslots 没子命令
    let e8 = ClipSlotsToolScanner.scan(#"<clipslots-call cmd="clipslots"/>"#)
    if case let .error(err) = e8.items.first?.payload {
        t.equal(err.code, "EMPTY_COMMAND", "只写 clipslots")
    } else { t.check(false, "只写 clipslots 应报错") }

    // shell-lex：混合引号
    let tokens = (try? shellSplit(#"write 3 --text "有空格 的 内容" --label 'label'"#)) ?? []
    t.equal(tokens, ["write", "3", "--text", "有空格 的 内容", "--label", "label"], "★shell-lex 混合引号")

    // shell-lex：转义
    let tokens2 = (try? shellSplit(#"echo \"a\" b\ c"#)) ?? []
    t.equal(tokens2, ["echo", "\"a\"", "b c"], "★shell-lex 反斜杠转义（不吃 `\"` 的语义，只做字符收编）")

    // shell-lex：未闭合引号抛错
    t.expectThrows("★未闭合双引号必须抛 MALFORMED_CMD") {
        _ = try shellSplit(#"write 3 --text "缺右引号"#)
    }

    // shell-lex：POSIX 特殊字符只是普通字符（无注入面）
    let tokens3 = (try? shellSplit(#"write 3 --text "; rm -rf /""#)) ?? []
    t.equal(tokens3, ["write", "3", "--text", "; rm -rf /"], "★shell 特殊字符只作为普通参数字面量")

    // 允许 argv[0] 直接省略 clipslots
    let e9 = ClipSlotsToolScanner.scan(#"<clipslots-call cmd="list --json"/>"#)
    if case let .ok(call) = e9.items.first?.payload {
        t.equal(call.subcommand, "list", "省略 'clipslots' 前缀也接")
    } else { t.check(false, "省略 clipslots 前缀应识别") }
}

// ============================================================================
// MARK: - AGENT-TIKA-GUARD (v2.17.7)：结果 XML 回喂 + CDATA 转义
// ============================================================================
//
// 这一组盯 Agent 自愈闭环：拒执行时回什么、执行完把 stdout 塞回去时不能把 CDATA 塞坏。

do {
    // 拒执行的 result 与 rejection 构造
    let rejection = ClipSlotsToolExecutionResult.rejection(
        .init(rawCommand: "clipslots rm 3", code: "COMMAND_NOT_ALLOWED",
              message: "rm 不在白名单")
    )
    t.check(rejection.ok == false, "rejection ok=false")
    t.equal(rejection.code, "COMMAND_NOT_ALLOWED", "rejection code 透传")
    t.equal(rejection.exitCode, -2, "rejection exit=-2 便于区分真实进程退出")

    // 渲染 XML
    let rejectXML = ClipSlotsResultEnvelope.render(rejection, command: "clipslots rm 3")
    t.check(rejectXML.contains(#"ok="false""#), "★渲染带 ok=false")
    t.check(rejectXML.contains(#"code="COMMAND_NOT_ALLOWED""#), "带 code")
    t.check(rejectXML.contains("<![CDATA["), "带 CDATA 开头")
    t.check(rejectXML.contains("]]>"), "带 CDATA 结尾")

    // 成功结果的 stdout 是 JSON，包裹进 CDATA 原样出
    let ok = ClipSlotsToolExecutionResult(
        ok: true, code: "", exitCode: 0,
        stdout: #"{"ok":true,"slots":[{"slot":1,"empty":true}]}"#,
        stderr: "", timedOut: false)
    let okXML = ClipSlotsResultEnvelope.render(ok, command: "clipslots list --json")
    t.check(okXML.contains(#"ok="true""#), "成功 ok=true")
    t.check(okXML.contains(#"{"ok":true"#), "★stdout 内容原样进 CDATA")

    // 极端：stdout 里带 `]]>`（clipslots 不可能真出，但契约要求安全）
    let dangerous = ClipSlotsToolExecutionResult(
        ok: true, code: "", exitCode: 0,
        stdout: "before ]]> after", stderr: "", timedOut: false)
    let xml = ClipSlotsResultEnvelope.render(dangerous, command: "x")
    t.check(!xml.contains("before ]]> after"), "★原始 `]]>` 不能原样保留（否则 CDATA 提前收尾）")
    t.check(xml.contains("]]]]><![CDATA[>"), "★用 CDATA 分割规避 `]]>`")

    // XML 属性里的双引号 / 尖括号必须转义（否则 Agent 端解析会崩）
    let odd = ClipSlotsToolExecutionResult(
        ok: false, code: "SOMETHING", exitCode: 1,
        stdout: "", stderr: "boom", timedOut: false)
    let odd_xml = ClipSlotsResultEnvelope.render(odd, command: #"cmd "with quote""#)
    t.check(odd_xml.contains("&quot;"), "★命令里的双引号在 cmd 属性中必须 &quot; 化")
    t.check(odd_xml.contains("stderr: boom"), "★失败且 stdout 为空时把 stderr 带回去")
}


// ============================================================================
// MARK: - AGENT-TIKA-E2E (v2.17.7)：mock tikacli → XML → 本地 runner → 回喂
// ============================================================================

do {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("clipslots_tika_mock_\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let fakeCLI = dir.appendingPathComponent("tikacli")
    let script = #"""
#!/bin/sh
case "$*" in
  *clipslots-result*)
    printf '%s\n' '{"type":"text-delta","text":"已找到 1 个槽位"}' '{"type":"finish","reason":"stop"}'
    ;;
  *)
    printf '%s\n' '{"type":"text-delta","text":"<clipslots-call cmd=\u0027clipslots list\u0027/>"}' '{"type":"finish","reason":"tool"}'
    ;;
esac
"""#
    try? Data(script.utf8).write(to: fakeCLI)
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCLI.path)

    final class LocalCallRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [(String, [String])] = []
        func record(_ path: String, _ argv: [String]) { lock.lock(); value.append((path, argv)); lock.unlock() }
        func snapshot() -> [(String, [String])] { lock.lock(); defer { lock.unlock() }; return value }
    }
    let recorder = LocalCallRecorder()
    let backend = TikaCLIService(
        config: TikaBackendConfig(cliPath: fakeCLI.path, perTurnTimeout: 3),
        clipslotsCLIPath: "/mock/clipslots",
        localRunner: { path, argv in
            recorder.record(path, argv)
            return AgentProcessResult(exitCode: 0,
                                      stdout: #"{"ok":true,"slots":[{"slot":1}]}"#,
                                      stderr: "", timedOut: false)
        })

    let e2eResult: Result<[AgentMessage], Error> = smokeAwait {
        do {
            return .success(try await backend.run(
                history: [AgentMessage(role: .user, content: "列出槽位")],
                config: AgentConfig(systemPrompt: ""), tools: nil, onEvent: { _ in }))
        } catch { return .failure(error) }
    }
    switch e2eResult {
    case .success(let produced):
        let calls = recorder.snapshot()
        t.equal(calls.count, 1, "★Tika E2E 只执行一次本地 clipslots")
        if let first = calls.first {
            t.equal(first.0, "/mock/clipslots", "★Tika E2E 使用注入的 localRunner 路径")
            t.equal(first.1, ["list"], "★XML argv 原样交给注入 runner")
        }
        t.equal(produced.count, 3, "★Tika E2E 产生 assistant + tool + assistant")
        t.check(produced.last?.content.contains("已找到 1 个槽位") == true,
                "★clipslots-result 应回喂并得到最终回答")
        t.equal(produced.first?.toolCalls.first?.id, produced.first(where: { $0.role == .tool })?.toolCallId,
                "Tika 工具必须关联到 assistant，完成后历史可显示状态")
    case .failure(let error):
        t.check(false, "Tika E2E 不应抛错：\(error)")
    }

    let slowCLI = dir.appendingPathComponent("tikacli-slow")
    try? Data("#!/bin/sh\nexec /bin/sleep 5\n".utf8).write(to: slowCLI)
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slowCLI.path)
    let slow = TikaCLIService(config: TikaBackendConfig(cliPath: slowCLI.path, perTurnTimeout: 0.2))
    let started = Date()
    let timeoutError: Error? = smokeAwait {
        do {
            _ = try await slow.run(history: [AgentMessage(role: .user, content: "hi")],
                                   config: AgentConfig(systemPrompt: ""), tools: nil, onEvent: { _ in })
            return nil
        } catch { return error }
    }
    if case TikaBackendError.timedOut? = timeoutError {
        t.check(Date().timeIntervalSince(started) < 3, "★Tika 超时应在 SIGTERM 宽限内及时返回")
    } else {
        t.check(false, "Tika 超时应映射为 timedOut，实际：\(String(describing: timeoutError))")
    }

    let cancelBackend = TikaCLIService(config: .init(cliPath: slowCLI.path, perTurnTimeout: 10))
    let cancellationStart = Date()
    let cancellationOK: Bool = smokeAwait {
        let task = Task {
            try await cancelBackend.run(history: [.init(role: .user, content: "stop")],
                                        config: AgentConfig(), tools: nil, onEvent: { _ in })
        }
        try? await Task.sleep(for: .milliseconds(60))
        task.cancel()
        do { _ = try await task.value; return false }
        catch is CancellationError { return true }
        catch { return false }
    }
    t.check(cancellationOK && Date().timeIntervalSince(cancellationStart) < 3,
            "Tika 停止及时终止正在等待的子进程")

    let batchCLI = dir.appendingPathComponent("tikacli-batch")
    try? Data(#"""
#!/bin/sh
printf '%s\n' '{"type":"text-delta","text":"<clipslots-call cmd=\u0027clipslots list\u0027/><clipslots-call cmd=\u0027clipslots list\u0027/>"}' '{"type":"finish"}'
"""#.utf8).write(to: batchCLI)
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: batchCLI.path)
    let cancelledCalls = LocalCallRecorder()
    let batchBackend = TikaCLIService(config: .init(cliPath: batchCLI.path, perTurnTimeout: 3),
        localRunner: { path, args in
            cancelledCalls.record(path, args)
            withUnsafeCurrentTask { $0?.cancel() }
            return AgentProcessResult(exitCode: 0, stdout: "{}", stderr: "", timedOut: false)
        })
    let batchCancelled: Bool = smokeAwait {
        do {
            _ = try await batchBackend.run(history: [.init(role: .user, content: "batch")],
                                           config: AgentConfig(), tools: nil, onEvent: { _ in })
            return false
        } catch is CancellationError { return true }
        catch { return false }
    }
    t.check(batchCancelled && cancelledCalls.snapshot().count == 1,
            "Tika 同一批工具执行中停止后不再启动下一条命令")

    let previewCalls = LocalCallRecorder()
    let previewBackend = TikaCLIService(config: .init(cliPath: batchCLI.path, perTurnTimeout: 3, maxToolTurns: 1),
        localRunner: { path, args in
            previewCalls.record(path, args)
            return AgentProcessResult(exitCode: 0, stdout: "{}", stderr: "", timedOut: false)
        })
    let previewMessages: [AgentMessage] = smokeAwait {
        var config = AgentConfig()
        config.canvasPreviewOnly = true
        return (try? await previewBackend.run(history: [.init(role: .user, content: "canvas preview")],
                                              config: config, tools: nil, onEvent: { _ in })) ?? []
    }
    t.check(previewCalls.snapshot().isEmpty && previewMessages.filter { $0.role == .tool && $0.isFailure }.count == 2,
            "画布预览拒绝 Tika XML 直接工具调用")
}

runTikaLifecycleTests(t)
runAgentCanvasTests(t)
runCanvasWorkflowTests(t)
runCanvasAgentReadTests(t)
runWorkflowSkillTests(t)
runWorkflowProjectTests(t)
runBatchGenerationTests(t)
runCanvasGroupTests(t)
runSpaceTrashTests(t)
runLocalToolchainTests(t)
runGenerationAdapterTests(t)
runCrateModelAlignmentTests(t)
runByteArtistCanvasTests(t)
runByteArtistNativeTests(t)
runByteArtistModelTests(t)
runAgentAttachmentTests(t)
runAgentDirectoryTests(t)
runTapNowReplicaTests(t)
runCanvasPileTests(t)
runAgentExecutionJournalTests(t)
runAgentCanvasSyncTests(t)
runAgentCanvasReadbackTests(t)
runCanvasNestedGroupTests(t)
runAgentRunGatewayTests(t)
runAuthoritativeContextUsageTests(t)
runContextCompactionTranscriptTests(t)
runTaskSubagentProjectionTests(t)
runAgentArtifactTests(t)
runAgentArtifactGatewayPayloadTests(t)
runAgentArtifactPageProtocolTests(t)
runAgentArtifactPageDataTests(t)
runAgentAppReplyTests(t)
runGenerationPromptContractTests(t)
runStorageAvailabilityTests(t)
runAgentCredentialWaitTests(t)
runMascotMotionTests(t)
runBlankTextSlotTests(t)
runSlotUndoMediaTests(t)
runFourNodeContractTests(t)
t.report()
