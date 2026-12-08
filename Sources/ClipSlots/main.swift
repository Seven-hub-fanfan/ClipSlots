import SwiftUI
import ClipSlotsKit
import Cocoa
import Carbon
import UniformTypeIdentifiers

/// Resolve the virtual key code that produces the letter 'v' on the current keyboard layout.
fileprivate func computeVirtualKeyForCharacterV() -> CGKeyCode {
    guard let inputSource = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return 9 }
    guard let layoutDataPtr = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else { return 9 }
    let layoutData = Unmanaged<CFData>.fromOpaque(layoutDataPtr).takeUnretainedValue() as Data
    guard let keyboardLayout = layoutData.withUnsafeBytes({ $0.bindMemory(to: UCKeyboardLayout.self).baseAddress }) else { return 9 }

    var deadKeyState: UInt32 = 0
    let maxLen = 4
    var actualLen = 0
    var unicodeString = [UniChar](repeating: 0, count: maxLen)

    for keyCode in UInt16(0)..<128 {
        let result = UCKeyTranslate(
            keyboardLayout, keyCode, UInt16(kUCKeyActionDisplay),
            0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
            &deadKeyState, maxLen, &actualLen, &unicodeString
        )
        if result == noErr, actualLen == 1, unicodeString[0] == 0x0076 { return CGKeyCode(keyCode) }
    }
    return 9
}

/// v2.10.6 (P2-2): cache the 'v' virtual key code. `computeVirtualKeyForCharacterV`
/// walks 128 key codes calling `UCKeyTranslate` (a relatively expensive TIS system
/// call) on every paste, yet the keyboard layout rarely changes. Cache the result
/// and only recompute when the selected keyboard input source actually changes.
fileprivate final class VirtualVKeyCache {
    static let shared = VirtualVKeyCache()

    private let lock = NSLock()
    private var cached: CGKeyCode?

    private init() {
        // Layout change events are posted on the distributed notification center.
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(layoutDidChange),
            name: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil
        )
    }

    @objc private func layoutDidChange() {
        lock.lock(); cached = nil; lock.unlock()
    }

    var keyCode: CGKeyCode {
        lock.lock()
        if let c = cached { lock.unlock(); return c }
        lock.unlock()
        let computed = computeVirtualKeyForCharacterV()
        lock.lock()
        // v2.10.7 (P2-6): 双重检查——若另一线程已在计算期间填充 cached，复用它，避免覆盖竞态。
        if let c = cached { lock.unlock(); return c }
        cached = computed
        lock.unlock()
        return computed
    }
}

fileprivate func virtualKeyForCharacterV() -> CGKeyCode {
    VirtualVKeyCache.shared.keyCode
}

// v2.7.33: Do not define slot keyboardShortcut helpers for foreground menu actions.
// All save/paste shortcuts must be owned by AppConfig + RegisterEventHotKey only.

// v2.9.12: request to open the in-app settings overlay (Cmd+, / menu).
extension Notification.Name {
    static let openInAppSettings = Notification.Name("com.clipslots.openInAppSettings")

    /// v2.11.7 hotfix24（诊断专用）：程序化切换工作区（`userInfo["mode"]` = "edit" / "canvas"）。
    ///
    /// 唯一用途是给 `PerfAutoTest` 的 `narrowshot` 场景当入口。窄窗口 UI 回归必须在**两个模式**下
    /// 各拍一张，而 `workspaceMode` 是 `@State` 且刻意不持久化（理由见 ContentView 的声明处），
    /// 外部既不能通过 UserDefaults 驱动，也无法从进程外可靠地点到那颗胶囊（本机 AX 不给主窗口
    /// 暴露 AXSize/AXChildren，System Events 看不到窗口，合成点击的坐标又依赖窗口所在显示器）。
    /// 用一条通知把切换入口打开，取数脚本才能复现「窄 + 画布 + 侧栏开」这类组合。
    static let setWorkspaceMode = Notification.Name("com.clipslots.setWorkspaceMode")
}

@main
struct ClipSlotsApp: App {
    init() {
        #if DEBUG || CINEMAP_INSPECTION
        CanvasUIRefinementRegression.runIfRequested()
        CanvasVisibilityRegression.runIfRequested()
        SlotThumbnailAmbientRegression.runIfRequested()
        InterfaceLanguageRegression.runIfRequested()
        UIPolishRegression.runIfRequested()
        CinemapDeletionRegression.runIfRequested()
        SlotHistoryDragRegression.runIfRequested()
        CinemapRegression.runIfRequested()
        CanvasProjectHomeRegression.runReadinessIfRequested()
        CanvasProjectHomeRegression.runIfRequested()
        #endif
        #if DEBUG
        ClipFlowAccountRegression.runIfRequested()
        AgentOnboardingRegression.runIfRequested()
        AttachmentTransferRegression.runIfRequested()
        SlotEditorRegression.runIfRequested()
        CanvasNestedGroupRegression.runIfRequested()
        #endif
        LaunchDefaults.applyForUpdate()
    }
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = SlotStoreObservable()
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue

    /// UNDO-1 (v2.10.95): Cmd+Z 的分流。Cmd+Z 是系统「撤销」的标准键位，直接抢下来会让
    /// 槽位文本编辑器 / 搜索框里的原生文本撤销失效。所以先看第一响应者是不是文本控件：
    /// 是且它自己有可撤销记录 → 交还给原生 undoManager；否则才执行槽位撤销。
    static func performSlotUndo(_ store: SlotStoreObservable) {
        if let responder = NSApp.keyWindow?.firstResponder,
           (responder is NSTextView || responder is NSTextField),
           let undoManager = responder.undoManager,
           undoManager.canUndo {
            undoManager.undo()
            return
        }
        store.undoLastClearIfPossible()
    }

    /// UNDO-2 (v2.10.96): Cmd+Shift+Z 的分流，规则与 performSlotUndo 对称——
    /// 焦点在文本控件且它自己有可重做记录时交还原生 undoManager，否则执行槽位重做。
    static func performSlotRedo(_ store: SlotStoreObservable) {
        if let responder = NSApp.keyWindow?.firstResponder,
           (responder is NSTextView || responder is NSTextField),
           let undoManager = responder.undoManager,
           undoManager.canRedo {
            undoManager.redo()
            return
        }
        store.redoLastUndoIfPossible()
    }

    // Each updated build starts in minimal light before the first rendered frame.
    // v2.10.93: App 根不再持有 `@AppStorage("appearanceMode")`。
    // 它唯一的用途是喂 `.preferredColorScheme`，而那条路径已按上面的注释移除；
    // 留着 @AppStorage 只会让**整个 Scene** 在切主题时重新求值一次（连带重新下发 ContentView 值）。
    // 主题现在只有一条生效路径：UserDefaults → AppDelegate.applyAppAppearance → NSApp.appearance。

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                .environment(\.locale, AppInterfaceLanguage.resolve(languageRaw).locale)
                // SwiftUI owns file-open events for WindowGroup. AppDelegate's
                // fallback alone creates empty windows instead of importing.
                .onOpenURL { url in
                    if url.isFileURL { store.importSelectedURLs([url]) }
                    else if url.scheme == ClipFlowWebAuthorization.scheme {
                        Task { await ClipFlowAccountStore.shared.receive(url) }
                    }
                }
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                // v2.9.23: 增大窗口最小尺寸，防止标题栏/应用图标在缩到最小时被挤压变形。
                //
                // v2.10.91 (perf 第四轮 · 被数据否证的假设，勿再尝试): `sample` 采样显示主线程活跃时间
                // 里约 1/3 落在 `NSHostingView.updateWindowContentSizeExtremaIfNecessary → minSize()
                // → ViewGraph.sizeThatFits`（AppKit 为把根视图 min/max 尺寸同步到窗口约束而跑的额外
                // 全树测量）。据此试过「移除本 frame，改用 NSWindow.contentMinSize 设置最小尺寸」，
                // A/B 实测**更差**：每次切组累计主线程停顿 507ms → 615ms、最大单次停顿 210ms → 639ms。
                // 原因推测是没有根部弹性 frame 后，hosting view 与窗口之间要反复协商内容尺寸，反而多了
                // 布局往返。故保留原写法。
                //
                // ★ v2.11.7 hotfix24: 数值从写死的 720×560 改为 `WindowLayoutMetrics` 常量。
                //
                // 720 是**假的下限** —— 编辑页顶栏一行（logo + 检查更新 + 两个拨杆 + 居中切换胶囊
                // + 搜索栏 + 5 枚图标）实际要 ~1058pt 才放得下，于是 720~1058 这一段窗口都处于
                // 「内容溢出、被窗口裁掉」的状态：logo 缺一半、齿轮掉出右边、页面行/组标签行/底栏
                // 同时顶到边缘、搜索栏被压到 0 宽后内部「全部」菜单溢出到图标簇底下叠字、
                // 窗口正中的切换胶囊盖住「自动粘贴」拨杆标签。用户看到的「缩小窗口 UI 错乱」就是这一段。
                //
                // 为什么必须是常量、不能靠内容自己顶：SwiftUI 的 HStack 面对「放不下」是静默溢出，
                // **不会**把差额上报成父容器最小宽度（实测 contentMinSize 恒为 720、
                // NSHostingView.fittingSize 返回 0×0）。而且画布模式根本没有顶栏，若让下限随模式
                // 浮动，用户可以在画布里缩到很窄再切回编辑 —— 等于没修。所以取「编辑页顶栏所需宽度」
                // 作为与模式无关的全局下限。数值推导见 WindowLayoutMetrics.minWindowContentWidth。
                .frame(minWidth: WindowLayoutMetrics.minWindowContentWidth,
                       minHeight: WindowLayoutMetrics.minWindowContentHeight)
                // ★ v2.10.93（切主题「卡颜色」第三刀）：这里**故意不再设 `.preferredColorScheme`**。
                //
                // 自 v2.10.91 起主题已经由 `AppDelegate.applyAppAppearance()` 同步到 `NSApp.appearance`
                // （启动时 + 每次偏好变化，见 AppDelegate）。若这里再设一次 `.preferredColorScheme`，
                // 主窗口就会被**两条独立路径**各改一次 appearance：SwiftUI 改 hosting window 的 appearance、
                // AppDelegate 改 NSApp 的 appearance。两次 appearance 变更 = 两轮全窗口重绘 + 两轮
                // AppKit `_viewDidChangeAppearance` 传播，而且两轮之间画面处于「一半旧色一半新色」的
                // 中间态——这正是用户反馈的「切深浅色卡颜色」。
                //
                // A/B 实测（release，10 张卡片，同一台机器交替跑）：
                //   保留 .preferredColorScheme：单次切主题主线程停顿 130ms / 131ms，>100ms 严重卡顿 3/3 次
                //   去掉（只留 NSApp.appearance）：85ms / 89ms，>100ms 严重卡顿 **0 次**
                //
                // 语义不变：`.system` 档 `NSApp.appearance = nil` 即跟随系统；显式 light/dark 则由
                // NSApp.appearance 决定，SwiftUI 的 `\.colorScheme` 环境值会从窗口 effectiveAppearance
                // 推导出来，与原先一致。（子窗口如环形菜单/悬浮提示仍各自设 preferredColorScheme，不受影响。）
                .onAppear {
                    appDelegate.store = store
                    #if DEBUG
                    BatchStoragePerformanceRegression.primaryStore = store
                    #endif
                    appDelegate.setupHotKeysAfterStoreReady()
                    store.installLocalHotkeyGuardIfNeeded()
                    // v2.9.8: 方案 Y — 每次启动检测辅助功能权限并引导。
                    AccessibilityPermissionGuide.checkAndGuideOnLaunch()
                    // v2.9.30: 启动时静默同步已安装的 Skill，确保各 Agent 用到最新决策流，
                    // 无需用户再手动点「安装 Skill」。onAppear 已在主线程，直接调用即可。
                    AgentSkillInstallManager().syncInstalledSkillsOnLaunch()
                    // v2.10.91 (perf): 主线程卡顿采样（默认关闭，CLIPSLOTS_PERF_LOG=1 开启）
                    PerfMonitor.shared.start()
                    PerfAutoTest.shared.start(store: store)
                }
        }
        .handlesExternalEvents(matching: ["*"])
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        // v2.9.18: 默认窗口 540×420 装不下 10 个卡片（开箱即需滚动）。放大到 1320×820，
        // 配合自适应网格可一屏 5 列 × 2 行完整显示 10 个槽位，无需滚动。
        .defaultSize(width: 1320, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appInfo) {
            Button(localized: "关于 ClipFlow") { NSApp.orderFrontStandardAboutPanel(nil) }
            }
            // v2.9.12: settings are now an in-app overlay (not a separate window).
            CommandGroup(after: .appInfo) {
                Button(localized: "账号…") { SettingsCategory.profile.open() }
            }
            // Keep Cmd+, working by broadcasting a request the main window observes.
            CommandGroup(replacing: .appSettings) {
                Button(localized: "设置…") {
                    NotificationCenter.default.post(name: .openInAppSettings, object: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            // UNDO-1 (v2.10.95): Cmd+Z 撤销最近若干步槽位操作（步数可在设置里配置，默认 10）（清空 / 覆盖保存 / 编辑 / 改附件 / 改标签）。
            // UNDO-3 (v2.10.97): 去掉旧的 Ctrl+Z 别名，只保留 macOS 标准的 Cmd+Z。
            // ⚠️ 必须用 replacing 而不是 after：SwiftUI 标准的「撤销」菜单项本身占着 Cmd+Z，
            // 用 after 追加时我们的项会被系统吞掉快捷键（AX 实测 cmdChar 为空），而那个标准项在本
            // App 里恒为禁用态 → Cmd+Z 什么都不会发生。替换掉整个 undoRedo 组，Cmd+Z 才真正归我们；
            // 文本框内的原生撤销由 performSlotUndo 的第一响应者分流保证不丢。
            CommandGroup(replacing: .undoRedo) {
                Button(localized: "撤销槽位操作") {
                    Self.performSlotUndo(store)
                }
                .keyboardShortcut("z", modifiers: [.command])
                // UNDO-2 (v2.10.96): Cmd+Shift+Z 反向撤回（重做），撤销过头可以再往前恢复。
                Button(localized: "重做槽位操作") {
                    Self.performSlotRedo(store)
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            // v2.7.32: Do NOT register hard-coded SwiftUI menu shortcuts here.
            // These keyboardShortcut modifiers bypass AppConfig and remain active
            // inside the app window even after global hotkeys are changed.
            // That is the real reason ctrl+option+number kept saving/HUD while the
            // configured shortcut was cmd+option+number.
            CommandMenu(AppInterfaceStrings.text("槽位", language: AppInterfaceLanguage.resolve(languageRaw))) {
                ForEach(Array(stride(from: 1, through: store.config.slots, by: 1)), id: \.self) { slot in
                    Button { store.pasteSlot(slot) } label: { AppLocalizedText("粘贴槽位 %ld", slot) }
                    Button { store.saveToSlot(slot) } label: { AppLocalizedText("保存到槽位 %ld", slot) }
                }
            }
        }
        .onChange(of: NSApplication.shared.keyWindow?.title) { _ in }
    }
}

/// v2.9.38: transient flash-highlight target carrying BOTH the group id and the
/// slot index, so the highlight only lights up the correct card in the correct
/// group (aligns with the group-aware `isLastPasted` check).
struct FlashHighlightTarget: Equatable {
    let groupId: String
    let slot: Int
}

/// v2.10.39: 导入进度模型。驱动 ContentView 的进度条浮层。
/// - completed/total：已处理 / 总条目数；total<=0 时显示为不确定（indeterminate）进度。
struct ImportProgress: Equatable {
    var title: String          // 浮层标题，如「正在导入槽位包」
    var detail: String = ""    // 副标题，如当前文件名 / 组名
    var completed: Int = 0
    var total: Int = 0

    /// 是否为不确定进度（未知总量，如解压/解析阶段）。
    var isIndeterminate: Bool { total <= 0 }

    /// 完成比例（0...1）。不确定时返回 0。
    var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completed) / Double(total)))
    }
}

final class SlotStoreObservable: ObservableObject {
    let instanceID = UUID().uuidString

    // P1-4: monotonically-increasing token for global search recompute. NOT @Published;
    // ContentView reads it through the shared reference to reliably detect stale results.
    var globalSearchGeneration: Int = 0

    // MARK: - v2.7.27 Local Hotkey Guard
    // Global hotkeys were fixed in v2.7.26, but the foreground app window can still
    // receive legacy local key equivalents (Ctrl+Option+number) through SwiftUI/AppKit
    // event handling. Install a local monitor that swallows only legacy shortcuts that
    // are no longer equal to the current config.
    private var localHotkeyMonitor: Any?

    func installLocalHotkeyGuardIfNeeded() {
        guard localHotkeyMonitor == nil else { return }
        localHotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            // v2.7.30: settings UI is a safe zone. No save/paste/radial hotkey may fire
            // while the user is editing shortcuts, even if the old global/local handler
            // still receives keyDown.
            if self.isSettingsPresented { return event }
            if let responder = NSApp.keyWindow?.firstResponder,
               String(describing: type(of: responder)).contains("ShortcutCaptureTextField") {
                return event
            }
            return self.shouldBlockLegacyLocalHotkey(event) ? nil : event
        }
    }

    private func shouldBlockLegacyLocalHotkey(_ event: NSEvent) -> Bool {
        // v2.7.29: only active config decides behavior. Never infer from any
        // Settings draft text. If current config actually is ctrl+option+{n},
        // allow it; otherwise consume the legacy local event without action/HUD.
        if config.saveKey.lowercased() == "ctrl+option+{n}" { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isLegacySave = flags.contains(.control) && flags.contains(.option) && !flags.contains(.command)
        let isNumber = Int(event.charactersIgnoringModifiers ?? "") != nil
        guard isLegacySave && isNumber else { return false }
        return true
    }

    @Published var config = AppConfig.load()
    @Published var slots: [Int: SlotContent] = [:] {
        didSet {
            // P2-28 (v2.10.9): 预计算槽位内容签名（contentId+updatedAt）派生值。此前
            // ContentView 在 .onChange 里对 store.slots.mapValues 每次 body 求值都新建一个
            // [Int:String]，开销随槽位数增长。改为在 slots 变化时计算一次并 @Published，
            // 视图直接观察该派生值即可感知底层内容变化。
            slotsContentSignature = slots.mapValues { "\($0.contentId):\($0.updatedAt)" }
        }
    }
    /// P2-28 (v2.10.9): slots 内容签名派生值，随 slots 变化自动更新（见 slots.didSet）。
    @Published private(set) var slotsContentSignature: [Int: String] = [:]
    @Published var labels: [Int: String] = [:]
    // ★ v2.10.91 (perf 第四轮): `refreshTrigger` 去掉 @Published。
    //
    // 全仓 grep 结果：本字段有 23 处**写入**、**零处读取**（无任何视图把它用作 .id / 依赖读取），
    // 与 v2.10.87 删掉的 `slotRenderTokens` 是同一类架构债。但它此前是主 store 的 @Published，
    // 于是每一次 `refreshTrigger = UUID()` 都会发一次 objectWillChange，让以 @ObservedObject 观察
    // 主 store 的整棵 ContentView.body（header / 组标签栏 / 10 张卡片的 LazyVGrid / 底栏 / 各 overlay）
    // 重新求值并触发一次完整 SwiftUI 布局 pass —— 而实测（PerfMonitor）表明单次这样的更新在本项目的
    // 树规模下要花 60~200ms 主线程时间。
    //
    // 为什么可以安全去掉 publish 而不是删字段：已逐一核对全部 23 处写入点，每一处都紧跟着一次**真实的**
    // @Published 变更（`slots = ` / `slots[x] = ` / `labels = ` / `config = ` / `currentSpecialSlotId = `
    // / `reloadAllAsync()`），所以该刷新的场景照旧会刷新；唯一被消除的是「什么都没变也强制整树重绘」。
    // 保留字段本身（而非删掉 23 处调用）是为了把改动面压到一行，避免与并行改动冲突；语义上它现在是一个
    // 纯粹的内部代次计数器。
    var refreshTrigger = UUID()

    /// 画布语境下**跨组槽位数据**的代次（★ v2.11.8 三轮 hotfix2，修「删了附件面板不刷新」）。
    ///
    /// ## 为什么必须新增一个 @Published，而不是复用 `refreshTrigger`
    ///
    /// 用户反馈：在画布的「入参文件」面板里点删除，磁盘数据确实删掉了（重开面板就没了），
    /// 但**面板当场没有任何变化**，卡片看起来还在。根因是一条纯观察链路问题：
    ///   - `AttachmentManagerPopover.attachments` 是 computed property，读的是
    ///     `store.canvasSlotAttachments(groupId:slot:)`（跨组时走 `specialStorage`）；
    ///   - 跨组写入走 `writeCanvasSlotAttachments` 的非当前组分支 → `specialStorage.set` +
    ///     `refreshTrigger = UUID()`；
    ///   - 而 `refreshTrigger` 在 v2.10.91 为了性能**去掉了 @Published**（见上面那段注释）。
    /// 于是这条路径上**一次 objectWillChange 都没有发出**，SwiftUI 没有任何理由重新求值 body，
    /// computed property 也就永远不会被重新读一次 —— 数据是新的，界面是旧的。
    ///
    /// 不把 `refreshTrigger` 改回 @Published：它在全仓有 23 处写入、且分布在高频路径上
    /// （切组 / 保存 / 批量导入的 `for slot in 1...10` 循环），改回去等于把 v2.10.91 那次
    /// 60~200ms/次的整树重绘回归全量退回来。
    ///
    /// 这个字段的写入点被刻意限制在**画布跨组写**这一处（用户点一次删除 / 提交一次编辑 = 一次），
    /// 频率是"人手速"级别，付一次重绘完全划算。
    @Published private(set) var canvasSlotRevision: Int = 0

    /// 手动宣告「跨组槽位数据变了」。见 `canvasSlotRevision`。
    func bumpCanvasSlotRevision() {
        canvasSlotRevision &+= 1
    }

    // Special slot state
    @Published var specialSlots: [SpecialSlot] = [] {
        didSet { orderedGroupsByPage = nil }
    }
    private var orderedGroupsByPage: [String: [SpecialSlot]]?
    @Published var currentSpecialSlotId: String = "default"  // UI preview layer
    @Published var currentSpecialSlot: SpecialSlot?
    @Published var activeHotkeySpecialSlotId: String = "default"  // Cmd+number hotkey layer
    @Published var activeHotkeySpecialSlot: SpecialSlot?
    @Published var specialSlotSettings: SpecialSlotSettings = .default
    // v2.10.1: 游标位置可视化预览。指向「下一次触发会落到的槽位」（而非上次落点）：
    // - autoStorePreview：下一次 Opt+1 自动存储会写入的空槽（绿色写游标角标）
    // - autoPastePreview：下一次 Cmd+1 自动粘贴会读取的非空槽（蓝色读游标角标）
    // 随游标推进 / 回退 / 重置、内容变化、拨杆切换实时重算。
    // v2.10.76 (Phase 1 交互状态下沉): 存储迁至 transientUI（独立 ObservableObject），主 store 仅保留
    // 同名转发计算属性——内部逻辑读写不变，但其变更不再触发主 store.objectWillChange 波及整棵
    // ContentView.body；改由观察 transientUI 的 CursorBadgesView / CrossGroupCursorHintView 单独承接。
    var autoStorePreview: SlotAddress? {
        get { transientUI.autoStorePreview }
        set { transientUI.autoStorePreview = newValue }
    }
    var autoPastePreview: SlotAddress? {
        get { transientUI.autoPastePreview }
        set { transientUI.autoPastePreview = newValue }
    }
    // v2.10.52 (perf 第四批 · 巨型 @Published Store 拆分): Toast / 浮层提示等瞬态覆盖层状态迁到
    // 独立的 TransientUIStore，避免其高频变更（几乎每次切组/保存/复制都会弹 Toast）触发主
    // store.objectWillChange、波及整棵 ContentView.body 与全部槽位卡片重绘。用只读引用持有，
    // 生命周期随主 store；ContentView 通过 store.transientUI 单独交给 TransientOverlayView 观察。
    let transientUI = TransientUIStore()
    @Published var hotkeyRegistrationErrors: [String] = []
    // v2.10.91 (perf): 去掉 @Published。全仓 grep：本标志只被**命令式**读取一处
    // （installLocalHotkeyGuardIfNeeded 的本地按键守卫，见上方 `if self.isSettingsPresented`），
    // 没有任何视图读它。此前它是 @Published，于是「开/关设置」这个动作会额外触发一次主 store
    // objectWillChange → 整棵 ContentView 重绘，纯属浪费。
    var isSettingsPresented: Bool = false

    /// v2.10.91: 统一的「应用内设置覆盖层」开关。显隐状态存放在 transientUI（只影响覆盖层子视图），
    /// 同时同步热键安全区标志 isSettingsPresented。动画曲线沿用原 ContentView 的 Anim.status。
    func setSettingsOverlay(_ shown: Bool, category: SettingsCategory? = nil) {
        if shown {
            if !transientUI.isSettingsOverlayPresented || category != nil {
                transientUI.settingsDestination = category
            }
        }
        isSettingsPresented = shown
        if transientUI.isSettingsOverlayPresented != shown {
            withAnimation(Anim.status) { transientUI.isSettingsOverlayPresented = shown }
        }
    }
    // v2.10.87 (perf): 已删除 `slotRenderTokens: [String: UUID]`。
    //
    // 它是 v2.10.72 之前「靠改卡片 .id 强刷缩略图」方案的遗留基础设施。v2.10.73（方案③）把缩略图
    // 刷新彻底改为「SlotThumbnailView 观察 ThumbnailProvider 的 keyed 共享缓存」后，全仓再无任何
    // 读取点（cellIdentity(for:) 同期删除），但仍保留了 16 处写入。由于它是主 store 上的 @Published，
    // 每次写入都会让 store.objectWillChange 发射，从而令以 @ObservedObject store 观察的整棵
    // ContentView.body（标题栏 / 搜索区 / 含 10 张卡片的 LazyVGrid / 底栏）重新求值 —— 为一个没人读的
    // 值付全局重绘的代价。最坏情况是 undoLastClearIfPossible / clearAllSlots / 批量导入 / 批量保存里
    // 的 `for slot in 1...config.slots` 循环：一次操作连发 10 次写入 = 10 个 UUID 分配 + 10 次字典 CoW。
    //
    // 删除前已逐一核验全部 16 处写入点：每一处都伴随 `slots = ` / `slots[x] = ` / `refreshTrigger = UUID()`
    // / `reloadAllAsync()` / `switchSpecialSlot()` 中的至少一个（同为 @Published 或最终写 @Published），
    // 因此 UI 刷新链路由这些真实数据变更保证，删除它不改变任何刷新时序与可见行为。
    @Published var isBatchSaving: Bool = false

    // v2.10.47: 切组/切页过渡态。为 true 时表示「已切到新组、新数据尚在后台异步读盘」，此窗口内
    // 主体内容仍保留旧组内容并叠一层轻微骨架/淡化遮罩（见 ContentView），待新数据就绪后整体淡入替换，
    // 消除 v2.10.42 附件外置后「切组瞬间全槽位闪成空槽位占位」的中间态。仅驱动 UI，不预加载、不增内存。
    // v2.10.76 (Phase 1 交互状态下沉): 存储迁至 transientUI，主 store 保留同名转发计算属性。切组遮罩
    // 的置位/复位（begin/endGroupSwitchTransition）改写 transientUI.isSwitchingGroup，其变更只触发
    // 观察 transientUI 的 GroupSwitchDimModifier / GroupSwitchVeilOverlay 重绘，不再波及整棵 ContentView.body。
    // v2.10.74 的延迟 token + 1.2s 兜底逻辑（下方 begin/endGroupSwitchTransition）完全等价保留。
    var isSwitchingGroup: Bool {
        get { transientUI.isSwitchingGroup }
        set { transientUI.isSwitchingGroup = newValue }
    }

    // v2.10.47: 兜底令牌——每次开启切组遮罩时自增；配合 asyncAfter 兜底关闭，避免任何异常路径下
    // 遮罩永久卡住（正常情况下 loadSlotsAsync/reloadAllAsync 提交新数据时即会关闭）。
    //
    // v2.10.74: 令牌语义升级为「延迟遮罩(Debounced Veil)」的可取消凭据。beginGroupSwitchTransition
    // 不再立即置位 isSwitchingGroup，而是自增 token 后延迟 80ms 才置位；任何「切换完成/复位」路径
    // 都会再次自增 token，使那次延迟置位闭包因 token 不匹配而作废。缓存命中时新数据几乎立刻提交，
    // token 在 80ms 到期前就已被推进 → 遮罩根本不出现，实现瞬时无闪动切换；仅当 80ms 后数据仍未就绪
    // （真异步等待）才置位遮罩，并保留原 1.2s 兜底关闭。
    private var groupSwitchVeilToken: Int = 0

    // v2.10.74: 开启「延迟切组过渡遮罩」。延迟 80ms 再置位 isSwitchingGroup，若这期间切换已完成
    // （endGroupSwitchTransition 推进了 token），则此闭包作废、遮罩不出现。置位后仍挂 1.2s 兜底关闭。
    private func beginGroupSwitchTransition() {
        groupSwitchVeilToken &+= 1
        let token = groupSwitchVeilToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            // 校验 token 未变：若这 80ms 内切换已完成/被复位，token 已自增 → 取消置位，遮罩不出现。
            guard let self = self, token == self.groupSwitchVeilToken else { return }
            self.isSwitchingGroup = true
            // 1.2s 兜底关闭：防止任何异常路径下遮罩卡死；触发时校验 token 仍属本次切换。
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self = self, self.isSwitchingGroup, token == self.groupSwitchVeilToken else { return }
                self.isSwitchingGroup = false
            }
        }
    }

    // v2.10.74: 复位切组过渡。所有「切换完成/新数据已提交」的路径统一调用它：
    //   1) 自增 token —— 让任何在途的 80ms 延迟置位闭包作废（缓存命中路径下遮罩因此从不出现）；
    //   2) 若遮罩已经显示（真异步等待路径），正常关闭它。
    private func endGroupSwitchTransition() {
        groupSwitchVeilToken &+= 1
        if isSwitchingGroup {
            isSwitchingGroup = false
        }
    }

    // v2.10.39: 导入进度（槽位包导入 / 批量图片文件导入 / 文件夹导入共用）。
    // 非空即表示有导入正在进行，ContentView 据此显示进度条浮层；完成/失败后置 nil 收起。
    //
    // v2.10.87 (perf): 存储下沉到 TransientUIStore（高频进度上报不再触发主 store.objectWillChange /
    // 整棵 ContentView.body 重算，详见 TransientUIStore.swift 该字段处注释）。这里保留同名转发
    // 计算属性，publishImportProgress 的代次守卫逻辑与全部调用方读写方式完全不变。
    var importProgress: ImportProgress? {
        get { transientUI.importProgress }
        set { transientUI.importProgress = newValue }
    }

    // v2.10.56: 进度浮层「会话代次」守卫。每次收起浮层（发布 nil）都会 +1，
    // 使得同一批导出/导入的后续 stale 非 nil 上报被丢弃，无法把已收起的浮层重新顶起来。
    // 只在主线程读写，无需加锁。
    private var importProgressGeneration: Int = 0

    // v2.10.39: 在主线程发布/更新导入进度。所有导入路径统一通过它驱动进度条浮层。
    //
    // v2.10.56 修复「打包完成后进度浮层卡在 628/628 100% 不消失」：
    // 根因是后台的最后一次进度上报（PackExporter 里 zip 前发的「正在压缩… total/total」）
    // 与主线程收起浮层的 `publishImportProgress(nil)` 之间存在时序竞态——某些时序下这条
    // 「100%」非 nil 上报会晚于 nil 落到主线程，把刚收起的浮层又顶了回去、并且不再有后续
    // 上报来收起它。这里用单调递增的 generation 令牌把「收起」变成一道不可逆的闸门：
    //   - 发布 nil（收起）：置 nil 并使 generation +1，让此后落地的 stale 非 nil 上报失效；
    //   - 发布非 nil（显示/更新）：在「入队瞬间」（可能在后台线程）快照当前 generation 并随
    //     block 一起带到主线程；真正落主线程 apply 时若发现 generation 已被某次收起推进过，
    //     则丢弃这条 stale 更新，绝不把浮层重新顶起来。
    //
    // 关键：非 nil 的代次快照必须在「入队时」抓取，而不是在主线程 apply 时抓取——否则一旦
    // nil 先落地推进了代次，晚到的非 nil 在 apply 时读到的就是新代次、会误判为「当前会话」放行。
    func publishImportProgress(_ progress: ImportProgress?) {
        // nil = 收起：不可逆地推进代次，压制所有在途 / 后续落地的 stale 非 nil 上报。
        guard let progress = progress else {
            let apply = {
                self.importProgress = nil
                self.importProgressGeneration &+= 1
                DispatchQueue.main.async { [weak self] in self?.startNextFileDrop() }
            }
            if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
            return
        }

        // 非 nil = 显示/更新：入队瞬间快照代次（主/后台线程都在此刻读取当前值）。
        if Thread.isMainThread {
            applyImportProgressIfCurrent(progress, generation: importProgressGeneration)
        } else {
            let snapshot = importProgressGeneration
            DispatchQueue.main.async {
                self.applyImportProgressIfCurrent(progress, generation: snapshot)
            }
        }
    }

    // v2.10.56: 仅当代次未被某次收起推进过时才写入非 nil 进度。必须在主线程调用。
    private func applyImportProgressIfCurrent(_ progress: ImportProgress, generation: Int) {
        guard generation == importProgressGeneration else { return }
        self.importProgress = progress
    }

    // v2.6.7: import options sheet
    @Published var pendingImportSelection: PendingImportSelection?

    // v2.10.14: 打包导出选择 sheet 的呈现状态
    @Published var showingPackExport: Bool = false

    // v2.4 Page state
    @Published var pages: [SlotPage] = []
    @Published var currentPageId: String = "default_page"
    @Published var currentPage: SlotPage?

    // v2.9.36: last paste location (persisted via UserDefaults / @AppStorage keys).
    @Published var lastPastePageId: String = UserDefaults.standard.string(forKey: UserPreferenceKeys.lastPastePageId) ?? ""
    @Published var lastPasteGroupId: String = UserDefaults.standard.string(forKey: UserPreferenceKeys.lastPasteGroupId) ?? ""
    @Published var lastPasteSlotIndex: Int = {
        UserDefaults.standard.object(forKey: UserPreferenceKeys.lastPasteSlotIndex) == nil
            ? -1
            : UserDefaults.standard.integer(forKey: UserPreferenceKeys.lastPasteSlotIndex)
    }()

    // v2.9.37: transient flash-highlight target for the main grid. Set by
    // jumpToLastPaste(); cleared automatically after ~2s. v2.9.38: now carries the
    // group id too so only the matching card in the matching group lights up.
    @Published var flashHighlightSlot: FlashHighlightTarget? = nil
    private var flashHighlightToken: UUID?

    // v2.7.0: Slot connection state
    @Published var currentConnectionMap: SlotConnectionMap = .empty
    @Published var isConnectionModeEnabled: Bool = false
    // v2.10.76 (Phase 1 交互状态下沉): hoveredSlot 存储迁至 transientUI，保留同名转发计算属性。
    // 历史上从未被写入（卡片 hover 用卡片内部 @State），仅 shouldShowPorts 读取，行为不变。
    var hoveredSlot: Int? {
        get { transientUI.hoveredSlot }
        set { transientUI.hoveredSlot = newValue }
    }
    @Published var activeDragConnection: ActiveDragConnection? = nil
    @Published var hoveredPortTarget: SlotPortTarget? = nil

    /// v2.7.0: Whether slot connection feature is enabled in settings
    var isSlotConnectionEnabled: Bool {
        if UserDefaults.standard.object(forKey: UserPreferenceKeys.enableSlotConnection) == nil {
            return true // default enabled
        }
        return UserDefaults.standard.bool(forKey: UserPreferenceKeys.enableSlotConnection)
    }

    /// Slot groups belonging to the current page, sorted by order.
    var currentPageSlotGroups: [SpecialSlot] {
        if orderedGroupsByPage == nil {
            orderedGroupsByPage = Dictionary(grouping: specialSlots, by: \.pageId)
                .mapValues { $0.sorted { ($0.order, $0.id) < ($1.order, $1.id) } }
        }
        return orderedGroupsByPage?[currentPageId] ?? []
    }

    var lastNonClipSlotsApp: NSRunningApplication?

    var onConfigChanged: (() -> Void)?

    let specialStorage = SpecialSlotStorage.shared
    private let clipboard = ClipboardManager.shared

    /// Cancellable delayed clipboard restore to prevent race with copy/save.
    private var pendingClipboardRestore: DispatchWorkItem?
    private var pendingClipboardRestoreContent: SlotContent?

    /// Pending paste keystroke work item. Cancelled when switching special slots.
    private var pendingPasteWorkItem: DispatchWorkItem?
    private var emptySlotFilePanel: NSOpenPanel?

    /// v2.8.1 (P0-1): monotonically increasing token identifying the current
    /// sequential-paste run. Each scheduled recursion step captures the token it
    /// was started with; if a newer sequence (or a cancel) bumps this value, the
    /// stale step becomes a no-op, so two sequences can never interleave keystrokes.
    private var pasteSequenceGeneration = 0
    /// Clipboard snapshot captured for the in-flight sequence, so a superseding
    /// sequence / cancel can restore it before starting fresh.
    private var inFlightSequencePrevious: SlotContent?
    /// Temp image files spilled for the in-flight sequence, cleaned on supersede.
    private var inFlightSequenceTempFiles: [URL] = []

    /// The special slot id that current in-memory `slots` / `labels` belong to.
    private var loadedSpecialSlotId: String?
    var displayedSpecialSlotId: String { loadedSpecialSlotId ?? currentSpecialSlotId }

    /// APP-1 (v2.10.32): monotonic generation stamp for `reloadAllAsync`. B-1 only dropped a
    /// stale snapshot when the user switched to ANOTHER group (activeId mismatch). But two
    /// reloadAllAsync runs for the SAME group (e.g. rapid back-to-back watcher batches) both pass
    /// the activeId==current check, and there is NO ordering guarantee on when each background
    /// read completes — an older, slower read can land AFTER a newer one and clobber fresh data
    /// with stale-but-same-group content. Each reloadAllAsync bumps this counter and captures its
    /// value; the completion applies its result only if it is still the latest generation.
    /// Main-thread only.
    private var reloadGeneration: Int = 0

    // v2.10.79 (改动B 副作用后台化): recomputeAutoPreviews 的磁盘扫描（findNextEmptySlot /
    // findNextNonEmptySlot → specialStorage.isEmpty 的跨页/跨组 FS-shape 探测）从主线程同步执行
    // 改到后台队列执行，结果回主线程再写入预览角标。此单调自增令牌用于防止异步时序错乱：每次调用
    // recomputeAutoPreviews 都在主线程 +1 并捕获当次值；后台扫描完成回主线程提交前校验令牌未变，
    // 若期间又发起了新的重算（更高代次），旧结果直接丢弃，避免绿/蓝角标显示陈旧值。
    // 仿 groupSwitchVeilToken 令牌思路，仅在主线程读写。
    private var autoPreviewGeneration: Int = 0

    // MARK: - v2.9.4 (Feature #2) Live disk refresh
    /// FSEvents watcher on the storage base dir. External (CLI / other GUI) writes
    /// trigger a debounced `reloadAll()` so the UI reflects disk changes without a
    /// manual group switch or restart.
    private var storageWatcher: StorageDirectoryWatcher?
    /// Debounces bursts of FSEvents into a single reload.
    private var watcherDebounceWorkItem: DispatchWorkItem?
    /// Self-write suppression: bumped to `now + 0.6s` right before every
    /// GUI-initiated disk write. If the debounced watcher handler fires while
    /// `Date() < ignoreWatcherUntil`, the reload is skipped — this prevents a
    /// reload loop/storm from the GUI's OWN writes while still reacting promptly
    /// to genuinely external writes.
    private var ignoreWatcherUntil: Date = .distantPast

    // CR-1 (v2.10.30): `ignoreWatcherUntil` 会被「可能运行在非主线程的 GUI 写入入口」(suppressWatcher)
    // 与「主线程 watcher 回调」并发读写，构成对 Date 的数据竞争。用专用 NSLock 串行化其所有读写，
    // 全部经由下方 setIgnoreWatcherUntil / currentIgnoreWatcherUntil 两个访问器进行，禁止再直接触碰。
    // 注：pendingSelfWriteFingerprints/fingerprintQueue 已由串行队列保护，此锁仅覆盖 ignoreWatcherUntil。
    private let watcherStateLock = NSLock()
    private func setIgnoreWatcherUntil(_ d: Date) {
        watcherStateLock.lock()
        ignoreWatcherUntil = d
        watcherStateLock.unlock()
    }
    private func currentIgnoreWatcherUntil() -> Date {
        watcherStateLock.lock()
        defer { watcherStateLock.unlock() }
        return ignoreWatcherUntil
    }

    // CR-2 / CS-3 (v2.10.30): 自动存储的 capture→找空槽→写入→推进游标 全流程串行化保护标志。
    // 快速连按 Opt+1 时，第二次按下若在第一次的异步剪贴板等待窗口内，会与第一次解析到同一个空槽
    // 造成重复写入。入口处若发现仍在进行中则忽略本次；所有完成/提前返回分支都必须复位为 false。
    // 仅在主线程读写（自动存储流程全程在主线程调度）。
    private var isAutoStoreInFlight = false

    // CS-2 (v2.10.30): 记录「连线链」本轮自动粘贴已粘过的成员（按组 id）。非连续链粘贴后读游标会
    // 推进到 chain.first（为了不跳过链内空档之外的普通槽），若不加记录，链内其余成员会在后续扫描中被
    // 再次选中而重复粘贴。auto-paste 的 isNonEmpty 探针会把命中该集合的槽位视为空跳过，做到「每轮每成员
    // 至多粘贴一次」；读游标重置（一轮结束）时清空。仅在主线程读写。
    private var pastedChainMembersByGroup: [String: Set<Int>] = [:]

    // P2-5 (v2.10.16): 纯时间窗（ignoreWatcherUntil）无法区分「本进程自写」与「恰好落在 0.6s 窗口内
    // 的外部 CLI 写」，后者会被一并吞掉导致 GUI 显示滞后。这里改用「自写内容指纹」辅助判定：每次自写
    // 完成后记录一次 special_slots 目录树指纹；watcher 回调在时间窗内命中时，用当前磁盘指纹与最近自写
    // 指纹比对——匹配才判定为自写并跳过（且消费掉该指纹），不匹配说明窗口内混入了外部写，即使仍在时间窗
    // 内也执行 reload，从而不再误吞外部写。
    // 线程约束：P1-B (v2.10.17) 起，本集合的读写以及指纹计算（整树遍历）统一挪到 fingerprintQueue
    // 串行队列执行，不再占用主线程——记录端（recordSelfWriteFingerprint）与消费端（watcher 回调）都在
    // 同一队列上访问，天然串行，无需额外加锁；主线程只负责最终的 reload/UI 刷新。
    private var pendingSelfWriteFingerprints: [UInt64] = []
    /// 最多保留的自写指纹数量（环形裁剪，覆盖连续多次自写；避免无界增长）。
    private let maxPendingSelfWriteFingerprints = 16
    // P1-B (v2.10.17): 指纹计算是 I/O 密集的整目录树递归 stat，放主线程会在大库写入时造成 UI 卡顿。
    // 统一改到该后台串行队列执行；队列的串行性同时充当 pendingSelfWriteFingerprints 的并发保护。
    private let fingerprintQueue = DispatchQueue(label: "com.clipslots.fingerprint", qos: .utility)
    // P2-A (v2.10.44): 自写指纹采集的突发合并标志。仅在 fingerprintQueue 上读写（串行，无需额外锁）。
    // 为 true 表示已有一次延后的整树指纹采集在排队，期间的其余自写记录直接跳过，由那次采集统一捕获
    // 最终磁盘状态，避免外置后文件数变多时对同一目录树反复整树遍历。
    private var fingerprintRecordPending = false
    // P2-05 (v2.10.45): 突发合并窗口内是否并入了后续自写（被跳过采集）。仅在 fingerprintQueue 上读写。
    // 为 true 表示合并窗内还有后续自写，其【最终磁盘态】可能晚于本次 +0.08s 采集落盘、落在采集之后；
    // 此时需在窗口末尾补采一次「尾指纹」入环，覆盖末尾态，消除「最终态落在两次采集之间 → 误判外部写 →
    // 多余 reloadAll（界面闪烁）」。
    private var fingerprintRecordCoalesced = false

    // P1-1 (v2.10.35): 槽位写盘统一串行队列。MT-1/APP-3（v2.10.30/32）把原先「主线程同步、天然有序」的
    // 写盘挪到了 DispatchQueue.global（并发队列）。并发队列上多个 async 写块在不同线程竞争同一把跨进程
    // flock，而 flock 的获取顺序并非 FIFO，SpecialSlotStorage.set 也不按 updatedAt 拒绝旧写——于是「较早
    // 提交但较晚抢到锁」的旧快照会覆盖较新快照，磁盘与内存缓存双双回退成陈旧值（数据永久丢失）。改为把
    // 所有 App 自身的槽位写盘（persist 快照 / 自动存储 / 文件夹导入 / 单槽保存 / 批量保存）都排入这一条
    // 串行队列：入队顺序即主线程发起编辑的顺序，串行执行保证 last-write-wins 与编辑顺序一致，彻底消除错序。
    let slotWriteQueue = DispatchQueue(label: "com.clipslots.slotwrite", qos: .userInitiated)
    // Only one file copy at a time. Never wait for physical I/O on slotWriteQueue.
    private let fileImportQueue = DispatchQueue(label: "com.clipslots.file-import", qos: .userInitiated)
    private var lastFileProgressUpdate: TimeInterval = 0
    #if DEBUG
    var fileImportPreferClone = true
    var fileImportReferenceOnly = false
    var fileImportCopyProbe: ((Int64, Int64) throws -> Void)?
    #endif

    private func beginFileImport(title: String) throws -> FileImportCancellation {
        guard transientUI.importCancellation == nil, !isBatchSaving, importProgress == nil else {
            throw AgentOperationError("正在导入文件，请完成或取消后重试。")
        }
        let cancellation = FileImportCancellation()
        lastFileProgressUpdate = 0
        transientUI.importCancellation = cancellation
        publishImportProgress(ImportProgress(title: title, detail: "准备中…"))
        return cancellation
    }

    private func finishFileImport(_ cancellation: FileImportCancellation) {
        guard transientUI.importCancellation === cancellation else { return }
        transientUI.importCancellation = nil
        publishImportProgress(nil)
    }

    private func reportFileCopy(_ cancellation: FileImportCancellation, name: String,
                                copied: Int64, total: Int64) {
        publishFileImportProgress(cancellation, ImportProgress(title: "正在保存文件",
            detail: "\(name) · \(ByteCountFormatter.string(fromByteCount: copied, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))",
            completed: total > 0 ? Int(Double(copied) / Double(total) * 100) : 0,
            total: total > 0 ? 100 : 0))
    }

    private func publishFileImportProgress(_ cancellation: FileImportCancellation, _ progress: ImportProgress) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.transientUI.importCancellation === cancellation else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - self.lastFileProgressUpdate >= 0.1 else { return }
            self.lastFileProgressUpdate = now
            self.publishImportProgress(progress)
        }
    }

    /// Called on fileImportQueue; the shared write queue sees only the checked commit.
    private func prepareAndCommitFile(_ content: SlotContent, snapshot: SlotEditorSnapshot,
                                      storage: SpecialSlotStorage, cancellation: FileImportCancellation,
                                      label: String? = nil, captureHistory: Bool = false)
        throws -> (before: SlotContent, after: SlotContent, undo: SlotUndoSnapshot) {
        #if DEBUG
        let preferClone = fileImportPreferClone
        let probe = fileImportCopyProbe
        var importedContent = content
        if fileImportReferenceOnly { importedContent.managedBodyFiles = nil }
        #else
        let preferClone = true
        let importedContent = content
        #endif
        let prepared = try PreparedSlotBody(content: importedContent, storageRoot: storage.storageRoot,
            cancellation: cancellation, preferClone: preferClone) { [weak self] copied, total in
                #if DEBUG
                try probe?(copied, total)
                #endif
                self?.reportFileCopy(cancellation, name: content.primaryFileURL?.lastPathComponent ?? "文件",
                                     copied: copied, total: total)
            }
        return try slotWriteQueue.sync {
            try StorageLock.shared.withLock(timeout: 0.15) {
                let fresh = try storage.editorSnapshot(snapshot.slot, in: snapshot.group.id)
                var previousBody = fresh.content
                previousBody.attachments = []
                let before = SlotUndoSnapshot(
                    slots: [snapshot.slot: previousBody], labels: [snapshot.slot: fresh.content.label ?? ""],
                    title: "保存文件到槽位 \(snapshot.slot)", groupId: snapshot.group.id,
                    affectedSlots: [snapshot.slot], preservesAttachments: true)
                let undo = captureHistory
                    ? try SlotUndoMediaArchive.shared.seal(before, storageRoot: storage.storageRoot,
                                                           replacingHistory: true) : before
                do {
                    let result = try storage.commitImportedBody(importedContent, snapshot: snapshot,
                        prepared: prepared, label: label)
                    return (result.before, result.after, undo)
                } catch {
                    SlotUndoMediaArchive.shared.releasePending(undo.mediaArchiveID)
                    throw error
                }
            }
        }
    }
    var canvasTextDocuments: [String: CanvasTextDocument] = [:]
    var canvasTextDidPersist: ((String, Int, String, String) -> Void)?
    // UNDO-1 (v2.10.95): 撤销栈落盘专用串行队列。快照可能较大（含内联附件字节），编码 + 写盘
    // 不能占用主线程，也不应挤在 slotWriteQueue 上拖慢槽位写盘热路径。
    private let undoPersistQueue = DispatchQueue(label: "com.clipslots.undopersist", qos: .utility)

    init() {
        NSLog("[ClipSlots] SlotStoreObservable init instanceID=\(instanceID)")
        // P2-B (v2.10.44): 老数据 inline→external 懒迁移由「读」触发、直接写 live slotDir，不经任何
        // GUI 写入入口，FSEvents watcher 会把它误判为外部写触发多余 reloadAll（升级后首次读老库尤为
        // 集中）。注册回调，把这类迁移写当作自写抑制掉。CLI 侧不设此 hook（无 watcher）。
        SlotStorage.didWriteLiveSlotDir = { [weak self] in
            self?.suppressWatcher()
        }
        // ★ v2.14.0：把画布私有组从槽位库搬进画布私有库，**必须在 loadSpecialSlots() 之前**。
        //
        // 顺序不是风格问题：迁移改的正是 `loadSpecialSlots()` 要读的那份 `special_slots/index.json`。
        // 放在后面等于让第一帧拿着旧索引渲染（组标签栏闪出「未入库」「画布·项目」），还得再补一次
        // reload 才能收回去。`runOnce()` 自带进程内幂等，重复调用是安全的。
        let movedGroups = CanvasPrivateStoreMigration.runOnce()
        if movedGroups > 0 {
            NSLog("[ClipSlots] v2.14.0 迁移：\(movedGroups) 个画布私有组已从槽位库搬到 canvas/private_slots")
        }
        // 上次会话留在撤销暂存区里的内容已经没有恢复入口了（画布撤销栈是内存态），启动时整体
        // 移进 `.trash`，30 天内仍可捞回。必须在这里做而不是"进画布时做"：进画布可能发生在
        // 本次会话已经产生了新暂存之后，那时清理会把用户正等着 Cmd+Z 的内容一起端走。
        SpecialSlotStorage.purgeCanvasUndoStashIfPresent()
        loadSpecialSlots()
        // P0-1 (v2.10.50): 启动首帧读盘异步化。原 init 同步 loadSlots 会在主线程逐槽抢跨进程 flock——
        // 冷启动瞬间若恰逢 CLI 批量写盘 / 另一实例持锁，主线程最长可被卡死 ~N×5s（启动即转圈、甚至被
        // 系统判为无响应）。改走 loadSlotsAsync 把逐槽读盘挪到后台队列，读完回主线程淡入回填；为避免首帧
        // 闪出空槽位网格，先开 GroupSwitchVeil 遮罩（含 1.2s 兜底关闭），新数据就绪后由 loadSlotsAsync
        // 提交并淡入、同时关闭遮罩。loadSlots 同步版仍保留，供无 UI 的内部兜底路径使用。
        beginGroupSwitchTransition()
        loadSlotsAsync()
        loadPersistedUndoSnapshot() // v2.9.5 (Feature #3): restore pending undo across restarts
        setupStorageWatcher()
        // v2.10.91 (perf): 性能自测驱动的启动挂载点（默认关闭；仅 CLIPSLOTS_PERF_AUTOTEST=1 生效）。
        // 不放在 ContentView.onAppear 是因为窗口若没有出现（例如所在 Space 被全屏应用占据），onAppear
        // 不会触发、取数会空转；这里在 store 初始化时就挂上，并由自测入口负责把窗口带到前台。
        if PerfAutoTest.isEnabled {
            let storeRef = self
            Task { @MainActor in PerfAutoTest.shared.startAtLaunch(store: storeRef) }
        }
    }

    deinit {
        storageWatcher?.stop()
        storageWatcher = nil
        // ★ v2.10.91 (第六轮): 停掉哨兵轮询并摘掉激活/可见性观察者，避免对象销毁后仍被回调。
        externalSentinelTimer?.cancel()
        externalSentinelTimer = nil
        for token in externalSentinelObservers {
            NotificationCenter.default.removeObserver(token)
        }
        externalSentinelObservers.removeAll()
        // v2.10.3 (P2): remove the local key monitor so it isn't leaked/dangling.
        if let monitor = localHotkeyMonitor {
            NSEvent.removeMonitor(monitor)
            localHotkeyMonitor = nil
        }
    }

    // MARK: - v2.9.4 Storage Watcher (Feature #2)

    private func setupStorageWatcher() {
        let base = ClipSlotsPaths.specialSlots
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let watcher = StorageDirectoryWatcher(path: base.path, onChange: { [weak self] in
            self?.handleStorageChange()
        }, onAnyEvent: { [weak self] in
            // 流心跳（过滤前）：区分「流活着但这批不值得刷新」与「流聋了」。
            self?.noteWatcherStreamAlive()
        }, ignoreVerifiedChange: { [weak self] paths in
            self?.navigationIndexWrites.matches(paths: paths) == true
        })
        watcher.start()
        storageWatcher = watcher
        // ★ v2.10.91 (第六轮): FSEvents 只是「快路径」，契约兜底交给 sentinel 轮询（见下）。
        setupExternalChangeSentinelPoll()
    }

    /// Called on the watcher's background queue for every FSEvents batch.
    /// Debounces ~300ms, then reloads on the main queue (unless self-write suppressed).
    private func handleStorageChange() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.watcherDebounceWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                // CR-1 (v2.10.30): 通过加锁访问器读取，避免与 suppressWatcher 的写入竞争；一次读入本地
                // 变量供后续两处判断使用（消除 TOCTOU）。
                let ignoreUntil = self.currentIgnoreWatcherUntil()
                if Date() < ignoreUntil {
                    // P2-5 (v2.10.16): 不再在时间窗内无条件跳过。
                    // (1) 开放式抑制窗（导入生命周期把 ignoreWatcherUntil 顶到极远未来，见 PK-2 v2.10.15）：
                    //     此时磁盘正被本进程持续写入、指纹频繁变化，仍需保持无条件跳过以避免导入期间反复
                    //     reload 造成的闪烁 / 当前页被重置。用一个较大的阈值区分它与普通自写窗（后者 ≤ 数秒）。
                    if ignoreUntil.timeIntervalSinceNow > 60 {
                        NSLog("[ClipSlots] watcher fired → suppressed (open-ended/import window)")
                        return
                    }
                    // (2) 普通自写窗：用磁盘指纹校验区分自写与外部写。仅当当前磁盘指纹命中本进程最近的自写
                    //     指纹时，才判定为自写并跳过（并消费该指纹，避免后续外部写复用同一指纹被误跳过）；
                    //     否则说明窗口内混入了外部 CLI 写，即使仍在时间窗内也执行 reload。
                    // P1-B (v2.10.17): 指纹计算（整树遍历 + 逐文件 stat）挪到 fingerprintQueue 后台执行，
                    //     不再阻塞主线程；命中自写则直接结束，未命中再回主线程执行 reload。
                    self.fingerprintQueue.async { [weak self] in
                        guard let self else { return }
                        self.evaluateSelfWriteWindowEvent(retriesLeft: 1)
                    }
                    return
                }
                self.performWatcherReload()
            }
            self.watcherDebounceWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
    }

    /// ★ v2.10.91 (perf 第五轮): 自写抑制窗内的「自写 vs 外部写」判定，从 handleStorageChange 抽出，
    /// 并加入**一次**延后复判。
    ///
    /// 为什么需要复判（实测证据）：连续快速切组/切页时（真机日志里 selectAndActivateSpecialSlot 每
    /// ~0.5s 一次），每一次切换都会打出
    ///   `watcher fired → external write detected within window (fingerprint mismatch) → reloadAll`
    /// —— 但当时**只有本进程在写**（index.json 的选中组/当前页）。原因是这套比对存在时序竞态：
    /// 自写指纹是在写入后 +0.08s（突发合并窗）才采集入环的，而 watcher 的 0.3s 去抖回调可能正好落在
    /// 「上一次自写指纹已被消费 / 下一次自写刚落盘但尚未采集」的缝隙里，甚至整树遍历本身就跨了下一次
    /// 自写；于是磁盘现状对不上环里任何一条指纹，被判成外部写，白付一次 140~180ms 的全量重载。
    ///
    /// 修法：首次比对不中时，若**仍处于自写抑制窗内**，等 0.15s 让在飞的采集落地后再比一次（至多一次）。
    /// 磁盘此时已稳定在那次自写的最终态，指纹自然命中 → 正确抑制。
    /// 对外部写的语义影响：仅在「外部写恰好落进本进程 0.6s 自写窗」这一小概率场景下，把刷新推迟
    /// ≤0.15s，之后照旧 reloadAll —— 绝不吞掉外部写（复判仍不中就一定 reload）。
    /// 线程约束：只能在 `fingerprintQueue` 上调用（pendingSelfWriteFingerprints 由该串行队列保护）。
    private func evaluateSelfWriteWindowEvent(retriesLeft: Int) {
        let fp = storageDirFingerprint()
        if let idx = pendingSelfWriteFingerprints.lastIndex(of: fp) {
            pendingSelfWriteFingerprints.remove(at: idx)
            NSLog("[ClipSlots] watcher fired → suppressed (self-write fingerprint match)")
            return
        }
        if retriesLeft > 0, Date() < currentIgnoreWatcherUntil() {
            fingerprintQueue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.evaluateSelfWriteWindowEvent(retriesLeft: retriesLeft - 1)
            }
            return
        }
        NSLog("[ClipSlots] watcher fired → external write detected within window (fingerprint mismatch) → reloadAll")
        DispatchQueue.main.async { [weak self] in self?.performWatcherReload() }
    }

    /// P1-B (v2.10.17): watcher 命中「需要 reload」时在主线程执行的收尾工作（缓存失效 + UI 刷新）。
    /// 从原 debounce work item 中抽出，供同步（非时间窗）与异步（指纹不匹配回主线程）两条路径共用。
    private func performWatcherReload() {
        NSLog("[ClipSlots] watcher fired → reloadAll")
        // ★ v2.10.91 (第六轮): 记下本次重载的起始时刻，供 sentinel 轮询判断「这次磁盘变化是否已被
        // 本次重载覆盖」，避免同一次外部写被 FSEvents 与轮询各重载一次。
        noteWatcherReloadStarted()
        // ★ v2.10.91 (第六轮): 把 sentinel 基线推到「当前磁盘态」。否则 FSEvents 快路径刚刚为这次
        // 外部写 reload 过，2s 后的轮询还会因为哨兵与旧基线不同而**再 reload 一次**（外部写触发
        // 次数从 1 变 2）。刷新基线后，一次外部写恰好只换来一次重载；若外部写仍在继续（哨兵在基线
        // 采集之后又变），下一 tick 依然会正确地再刷新一次，不会漏。
        fingerprintQueue.async { [weak self] in
            guard let self else { return }
            self.lastExternalSentinel = self.storageSentinel()
        }
        // v2.9.15 (fix): an external write (the `clipslots` CLI) changed
        // slot bodies on disk. SlotStorage.get() is cache-backed and would
        // otherwise keep returning the stale in-memory SlotContent, so the
        // body stayed "空槽位 0 B" even though the label (read from disk
        // directly) updated. Drop the content caches so reloadAll re-reads
        // the freshly written bodies from disk.
        // P2 (v2.10.13): 一并失效连接缓存。invalidateContentCaches 只清槽位内容缓存，
        // 不清 SlotConnectionStorage；外部删组/删页后 GUI 侧会残留已删除组的陈旧连线。
        // 连接缓存归 GUI 层的 SlotConnectionStorage 管辖（Kit 层无法引用），故在文件
        // 监听回调里一并清理。
        // P0-1 (v2.10.30): 改走异步 reload，把逐槽磁盘读移出主线程，避免 CLI 批量写盘时 GUI 卡死。
        // 原先紧跟在 reloadAll 之后的 UI 刷新触发（refreshTrigger）挪到异步完成闭包里，确保在 @Published
        // 赋值完成后再刷新。
        // A cache queue may still be decoding a large slot. Never wait for that
        // queue (or connection reload IO) on the main thread.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            self.specialStorage.invalidateContentCaches()
            SlotConnectionStorage.shared.invalidateCache()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reloadAllAsync(forceSlotRefresh: true) { [weak self] in
                    self?.refreshTrigger = UUID()
                    self?.canvasSlotRevision &+= 1
                }
            }
        }
    }

    /// Bump the suppression window right before a GUI-initiated disk write so the
    /// resulting FSEvents callback does not trigger a redundant `reloadAll()`.
    /// A single timestamp (rather than per-method bool flags) is simpler and safe
    /// as long as it is bumped at every GUI write entry point.
    /// P0-2 (v2.10.38): `recordFingerprint` lets a caller skip the post-write full-tree
    /// fingerprint walk. After a large `.clipslotspack` import the tree can be 1.6GB /
    /// thousands of files, so `storageDirFingerprint()` becomes a heavy disk walk that
    /// competes with the reload we run right after. The fingerprint only helps skip a
    /// possible EXTRA reload from a late self-write FSEvents; since we already reload
    /// explicitly (and a redundant reload is idempotent), skipping the walk there is a
    /// clear net win. The time window (`interval`) still suppresses the trailing events.
    func suppressWatcher(_ interval: TimeInterval = 0.6, recordFingerprint: Bool = true) {
        // CR-1 (v2.10.30): 经加锁访问器写入（本方法可能从非主线程的 GUI 写入入口调用）。
        setIgnoreWatcherUntil(Date().addingTimeInterval(interval))
        guard recordFingerprint else { return }
        // P2-5 (v2.10.16): 记录本次自写完成后的磁盘指纹，供 watcher 回调区分自写 / 外部写。
        // suppressWatcher 在实际写入「之前」调用，故用 main.async 把指纹采集排到当前主线程同步写入
        // 「之后」执行，从而捕获到「写后」磁盘状态（同步写入路径覆盖绝大多数入口）。watcher 的 debounce
        // 有 0.3s 延迟，采集必定先于回调完成，比对时指纹已就绪。
        // 注：开放式导入窗（ignoreWatcherUntil 被顶到极远未来）走 watcher 里的 (1) 分支无条件跳过，
        // 不依赖此处指纹；导入收敛时改调 suppressWatcher(2.0)，届时写入已完成，采集到的即最终磁盘状态，
        // 尾随 FSEvents 可凭指纹匹配被正确跳过。
        DispatchQueue.main.async { [weak self] in
            self?.recordSelfWriteFingerprint()
        }
    }

    /// P2-5 (v2.10.16): 采集当前 special_slots 目录树指纹并登记为一次自写指纹（环形裁剪）。
    /// P1-B (v2.10.17): 指纹计算与集合读写整体挪到 fingerprintQueue 后台串行队列，不再占用主线程。
    /// 由 suppressWatcher 经 main.async 调用（确保排在本次同步写入「之后」），本方法再把重活派发到
    /// fingerprintQueue，主线程仅承担一次 async 派发开销。
    private func recordSelfWriteFingerprint() {
        fingerprintQueue.async { [weak self] in
            guard let self else { return }
            // P2-A (v2.10.44): 附件字节外置后 special_slots 目录的文件数显著增加，storageDirFingerprint
            // 的整树遍历变重。一连串自写（批量导入尾声、连续编辑）若每次都各走一遍全树遍历十分浪费。
            // 这里把突发合并：若已有一次待执行的指纹采集在排队，则本次直接跳过——那次采集延后一小段再跑，
            // 会捕获到突发的【最终】磁盘状态（即 watcher 回调时刻磁盘的真实指纹）。0.08s 合并窗远小于
            // watcher 的 0.3s debounce，自写判定的正确性不受影响；分散的自写（间隔大于窗口）仍各自采集。
            if self.fingerprintRecordPending {
                // P2-05 (v2.10.45): 窗口内还有后续自写并入 → 标记，供窗口末尾补采尾指纹。
                self.fingerprintRecordCoalesced = true
                return
            }
            self.fingerprintRecordPending = true
            self.fingerprintRecordCoalesced = false
            self.fingerprintQueue.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard let self else { return }
                self.fingerprintRecordPending = false
                self.appendSelfWriteFingerprint(self.storageDirFingerprint())
                // P2-05 (v2.10.45): 若合并窗口内并入了后续自写，其最终磁盘态可能晚于上面这次采集落盘、
                // 落在采集之后 → 尾随 FSEvents 回调时磁盘指纹不在环里 → 误判外部写触发多余 reloadAll。
                // 在窗口末尾再补采一次尾指纹入环，覆盖末尾态。两次采集合计 0.16s，仍在 watcher 0.3s
                // debounce 内完成，自写判定正确性不受影响；无并入则不多采（分散自写各自采集足矣）。
                if self.fingerprintRecordCoalesced {
                    self.fingerprintRecordCoalesced = false
                    self.fingerprintQueue.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                        guard let self else { return }
                        self.appendSelfWriteFingerprint(self.storageDirFingerprint())
                    }
                }
            }
        }
    }

    /// P2-05 (v2.10.45): 从 recordSelfWriteFingerprint 抽出的「登记一次自写指纹」原语，供正常采集与
    /// 尾指纹补采复用。仅在 fingerprintQueue 上调用（串行，pendingSelfWriteFingerprints 无需额外锁）。
    private func appendSelfWriteFingerprint(_ fp: UInt64) {
        // 去重后追加到尾部（保持“最近”在后），避免重复自写把同一指纹塞满环。
        self.pendingSelfWriteFingerprints.removeAll { $0 == fp }
        self.pendingSelfWriteFingerprints.append(fp)
        if self.pendingSelfWriteFingerprints.count > self.maxPendingSelfWriteFingerprints {
            self.pendingSelfWriteFingerprints.removeFirst(
                self.pendingSelfWriteFingerprints.count - self.maxPendingSelfWriteFingerprints)
        }
        // ★ v2.10.91 (第六轮): 同一时刻登记一次「哨兵」，供 sentinel 轮询区分自写与外部写
        // （轮询看的是 index.json/根目录的 stat，与整树指纹是两套口径，必须各自登记）。
        let sentinel = self.storageSentinel()
        self.pendingSelfWriteSentinels.removeAll { $0 == sentinel }
        self.pendingSelfWriteSentinels.append(sentinel)
        if self.pendingSelfWriteSentinels.count > self.maxPendingSelfWriteFingerprints {
            self.pendingSelfWriteSentinels.removeFirst(
                self.pendingSelfWriteSentinels.count - self.maxPendingSelfWriteFingerprints)
        }
    }

    /// P2-5 (v2.10.16): 计算 special_slots 目录树的内容指纹。
    /// 对每个常规文件的 (相对路径, 大小, 修改时间) 生成局部哈希，用「与顺序无关」的 XOR 聚合，
    /// 再混入文件计数，得到一个对「任意文件的增/删/改」都敏感的 64 位指纹。
    /// - 跳过隐藏文件（.storage.lock / .DS_Store 等）以过滤写锁抖动噪声。
    /// - 指纹仅用于「同一进程运行内」的前后比对（记录 vs 回调时刻），因此使用进程内一致的 Hasher 即可，
    ///   不要求跨进程 / 跨启动稳定。
    private func storageDirFingerprint() -> UInt64 {
        let base = ClipSlotsPaths.specialSlots
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(
            at: base,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        let basePath = base.path
        var acc: UInt64 = 0
        var count: UInt64 = 0
        for case let url as URL in enumerator {
            guard let vals = try? url.resourceValues(forKeys: Set(keys)),
                  vals.isRegularFile == true else { continue }
            let rel = url.path.hasPrefix(basePath) ? String(url.path.dropFirst(basePath.count)) : url.path
            let size = UInt64(vals.fileSize ?? 0)
            // 毫秒精度足以区分外部写；避免浮点比较误差。
            let mtime = UInt64(max(0, (vals.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000))
            var hasher = Hasher()
            hasher.combine(rel)
            hasher.combine(size)
            hasher.combine(mtime)
            acc ^= UInt64(bitPattern: Int64(hasher.finalize())) // 顺序无关聚合
            count &+= 1
        }
        // 混入文件数，区分「删一个文件」与「改一个文件」等 XOR 抵消场景。
        acc ^= count &* 0x9E3779B97F4A7C15
        return acc
    }

    // MARK: - ★ v2.10.91 (第六轮) 外部写契约兜底：sentinel 轮询 + FSEvents 流自愈
    //
    // 为什么需要：本轮实测（真实数据目录 `~/.local/share/clipslots/special_slots`）抓到过这样的状态
    // —— ClipSlots 进程存活、主线程能响应 AppleEvent，但 FSEvents 回调在十几分钟里一次都没有投递；
    // 也抓到过 FSEvents 回调正常进入、但那个实例的**主队列根本不转**（`handleStorageChange` 打了日志，
    // 之后的 main.async 分支再没执行）的实例。二者都会让「外部进程写盘 → GUI 刷新」这条契约静默失效，
    // 而 watcher 本身**没有任何自检**：只要系统不投递事件，App 永远不知道自己已经聋了。
    //
    // 兜底设计（三条，全部很便宜）：
    //   1) sentinel 轮询：每 2s 在 fingerprintQueue 上做 **2 次 lstat**（存储根目录 + `index.json`），
    //      拿 (mtime, size, inode) 混成一个 64 位哨兵。所有数据变更（set/clear/setLabel/建组删组/
    //      切页……）在 SpecialSlotStorage 里都以 `saveIndex()` 原子重写 `index.json` 收尾，所以哨兵
    //      对「任何外部写」必然敏感；纯读**不会**改这两者（`.storage.lock` 是文件写、不改父目录 mtime，
    //      且本轮已在 StorageLock 里跳过同 PID 重复写）。→ 空闲时哨兵恒定，轮询零动作。
    //   2) 自写抑制：自写完成后除了登记整树指纹，同时登记一次哨兵；轮询命中环里的自写哨兵就只更新基线
    //      不 reload（并消费掉）。再叠加原有的 0.6s 时间窗判定，GUI 自己的写不会被轮询回灌。
    //   3) 流自愈：若哨兵变了、而 FSEvents 通道在最近 5s 内一次上报都没有，说明流已经聋了 →
    //      `storageWatcher?.restart()` 重建流，并照常 reload。
    //
    // 成本：稳态每 2s 两次 lstat（微秒级，且带 0.5s leeway 允许系统合并唤醒），不写盘、不产生 FSEvents，
    // 因此不会重新引入自触发循环；相比一次 140~180ms 的全量重载可以忽略。
    /// 轮询间隔（秒）。2s 是「外部写最坏刷新延迟」与「唤醒成本」的折中；FSEvents 正常时 0.3s 就刷新了。
    private static let externalSentinelPollInterval: TimeInterval = 2.0
    /// 判定「FSEvents 通道已聋」的静默阈值（秒）：哨兵已变化却在此时间内没有任何 FSEvents 上报。
    private static let watcherStreamDeafThreshold: TimeInterval = 5.0
    private var externalSentinelTimer: DispatchSourceTimer?
    /// 上一次轮询看到的哨兵值。仅在 fingerprintQueue 上读写（串行，无需加锁）。
    private var lastExternalSentinel: UInt64 = 0
    /// 自写哨兵环（与 pendingSelfWriteFingerprints 一一对应地登记）。仅在 fingerprintQueue 上读写。
    private var pendingSelfWriteSentinels: [UInt64] = []
    /// FSEvents 通道最近一次上报时刻（可能从 watcher 队列写、从 fingerprintQueue 读 → 加锁）。
    private var lastWatcherStreamEventAt: Date = .distantPast
    private let watcherStreamStampLock = NSLock()
    /// 观察者令牌（App 激活 / 窗口可见性变化时立即复查一次哨兵）。
    private var externalSentinelObservers: [NSObjectProtocol] = []

    private func noteWatcherStreamAlive() {
        watcherStreamStampLock.lock()
        lastWatcherStreamEventAt = Date()
        watcherStreamStampLock.unlock()
    }

    /// 上一次重载「开始读盘」的时刻（performWatcherReload 入口）。与 storageNewestMtime() 比较即可
    /// 判断某次磁盘变化是否已经被那次重载覆盖。跨线程访问 → 复用 watcherStreamStampLock。
    private var watcherReloadStartedAt: Date = .distantPast
    private func noteWatcherReloadStarted() {
        watcherStreamStampLock.lock()
        watcherReloadStartedAt = Date()
        watcherStreamStampLock.unlock()
    }
    private func lastWatcherReloadStartedAt() -> Date {
        watcherStreamStampLock.lock()
        defer { watcherStreamStampLock.unlock() }
        return watcherReloadStartedAt
    }

    private func watcherStreamSilentInterval() -> TimeInterval {
        watcherStreamStampLock.lock()
        defer { watcherStreamStampLock.unlock() }
        return Date().timeIntervalSince(lastWatcherStreamEventAt)
    }

    /// 极廉价的「存储发生了变化吗」哨兵：只 lstat 存储根目录与 `index.json`。
    /// - 根目录 mtime：建/删组目录、原子写 `index.json` 时的临时文件进出都会改它；
    /// - `index.json` 的 (mtime, size, inode)：所有数据变更都以原子重写它收尾（rename → inode 变）。
    private func storageSentinel() -> UInt64 {
        let base = ClipSlotsPaths.specialSlots.path
        var acc: UInt64 = 0
        for p in [base, base + "/index.json"] {
            var st = stat()
            guard lstat(p, &st) == 0 else { continue }
            var hasher = Hasher()
            hasher.combine(p)
            hasher.combine(st.st_ino)
            hasher.combine(st.st_size)
            hasher.combine(st.st_mtimespec.tv_sec)
            hasher.combine(st.st_mtimespec.tv_nsec)
            acc ^= UInt64(bitPattern: Int64(hasher.finalize()))
        }
        return acc
    }

    /// 哨兵所观测的两个路径里「最近一次修改时刻」。用于判断某次变化是否已经被上一次重载覆盖到，
    /// 从而避免「FSEvents 快路径刚刚重载过，轮询又重载一次」（实测一次 CLI write 变成 2 次）。
    private func storageNewestMtime() -> Date {
        let base = ClipSlotsPaths.specialSlots.path
        var newest: TimeInterval = 0
        for p in [base, base + "/index.json"] {
            var st = stat()
            guard lstat(p, &st) == 0 else { continue }
            let t = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000
            newest = max(newest, t)
        }
        return Date(timeIntervalSince1970: newest)
    }

    private func setupExternalChangeSentinelPoll() {
        fingerprintQueue.async { [weak self] in
            guard let self else { return }
            self.lastExternalSentinel = self.storageSentinel()
        }
        let timer = DispatchSource.makeTimerSource(queue: fingerprintQueue)
        timer.schedule(deadline: .now() + Self.externalSentinelPollInterval,
                       repeating: Self.externalSentinelPollInterval,
                       leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.pollExternalStorageChange() }
        timer.resume()
        externalSentinelTimer = timer
        // App 重新激活 / 窗口重新可见时立即复查一次：被 App Nap 挂起（或流聋掉）期间攒下的外部写，
        // 用户一看向窗口就能立刻看到最新内容，而不用等下一个 2s tick。
        for name in [NSApplication.didBecomeActiveNotification,
                     NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.didBecomeKeyNotification] {
            let token = NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.fingerprintQueue.async { [weak self] in self?.pollExternalStorageChange() }
            }
            externalSentinelObservers.append(token)
        }
    }

    /// 线程约束：只能在 `fingerprintQueue` 上调用（与自写指纹/哨兵环共用同一串行队列）。
    private func pollExternalStorageChange() {
        let now = storageSentinel()
        guard now != lastExternalSentinel else { return }
        lastExternalSentinel = now
        // (a) 本进程自写：命中自写哨兵环 → 消费掉，不 reload。
        if let idx = pendingSelfWriteSentinels.lastIndex(of: now) {
            pendingSelfWriteSentinels.remove(at: idx)
            return
        }
        // (b) 仍在自写抑制窗内（含导入的开放式窗）：交给 FSEvents 那条带指纹复判的路径处理，
        //     轮询只更新基线，避免把自写误判成外部写造成多余重载。
        if Date() < currentIgnoreWatcherUntil() { return }
        // (b2) 这次变化是否已被「上一次重载」覆盖？比较「哨兵路径的最新 mtime」与「上一次重载开始时刻」：
        //      若磁盘最后一次修改早于那次重载，说明 FSEvents 快路径已经把这次外部写读进去了，轮询
        //      不必再重载一次（这正是「外部写恰好触发 1 次」的关键；否则实测会变成 2 次）。
        //      反之（mtime 更新）一定重载，因此**不会漏**掉重载之后才落盘的改动。
        if storageNewestMtime() <= lastWatcherReloadStartedAt() { return }
        // (c) FSEvents 通道聋了 → 重建流（这才是本轮真正的可用性修复：watcher 从此有自检）。
        let silent = watcherStreamSilentInterval()
        if silent > Self.watcherStreamDeafThreshold {
            NSLog("[ClipSlots] sentinel poll: FSEvents stream silent for \(String(format: "%.1f", silent))s while storage changed → restarting stream")
            noteWatcherStreamAlive() // 避免重建后紧接着的下一次 tick 又重复重建
            DispatchQueue.main.async { [weak self] in self?.storageWatcher?.restart() }
        }
        // (d) 交给与 FSEvents **同一条** 0.3s 去抖路径，而不是直接 performWatcherReload：
        //     否则「轮询命中」与「FSEvents 上报」会各自触发一次重载（实测一次 CLI write 变成 2 次）。
        //     走同一个 debounce work item 后二者天然合并成恰好一次；自写指纹判定也照旧生效。
        //     日志刻意不含 "watcher fired"/"reloadAll" 字样，避免污染「触发次数」的口径统计。
        NSLog("[ClipSlots] sentinel poll: external storage change detected → scheduling debounced reload")
        handleStorageChange()
    }

    // MARK: - Special Slots

    func loadSpecialSlots() {
        let index = specialStorage.loadIndex()
        applySpecialSlotIndex(index)
    }

    private func applySpecialSlotIndex(_ index: SpecialSlotIndex) {
        // v2.10.91 (perf): 全部 @Published 赋值改为「值真的变了才写」。
        //
        // 本方法是所有 reload 路径（reloadAll / reloadAllAsync / watcher 刷新 / 建组删组 / 切页）的第一步，
        // 而其中绝大多数调用**读到的索引与内存里完全一致**（典型：FSEvents 触发的刷新、同页内切组）。
        // @Published 不做等值判断，原来的无条件赋值意味着一次「什么都没变的 reload」也要连发 8 次
        // objectWillChange → 整棵 ContentView.body 重新求值 + 完整布局 pass（实测本项目树规模下单次
        // 60~200ms 主线程时间）。等值跳过后，无变化的 reload 变成零重绘。
        // 语义不变：任何真实变化（改名/新建/删除/切换选中组）都会让对应值不等而照旧写入并刷新 UI。
        let newPages = index.pages
        if pages != newPages { pages = newPages }
        let newPageId = index.currentPageId.isEmpty ? (index.pages.first?.id ?? "default_page") : index.currentPageId
        if currentPageId != newPageId { currentPageId = newPageId }
        let newCurrentPage = index.pages.first { $0.id == newPageId }
        if currentPage != newCurrentPage { currentPage = newCurrentPage }

        // v2.11.8 二轮：保留组「未入库」在这里就被挡在 UI 之外。
        //
        // 这是**唯一**的过滤点，刻意如此：`specialSlots` 是编辑页组标签、切组快捷键、槽位库页面分区、
        // 组数上限统计等十几处的共同数据源。在每个消费点各写一遍 filter 迟早会漏（漏掉的那处表现是
        // 用户突然在组标签栏看到一个叫「未入库」的组，还能往里存东西），所以在**发布边界**上一次性
        // 剥掉。真正需要访问未入库的地方（槽位库的未入库分区、归档写入）走 `unfiledGroup` /
        // `specialStorage`，不经由这个数组。
        let visibleGroups = index.specialSlots.filter {
            !SpecialSlotStorage.isReservedGroupId($0.id)
        }
        if specialSlots != visibleGroups { specialSlots = visibleGroups }

        let fallbackId = visibleGroups.first?.id ?? "default"

        let selectedId = index.selectedSpecialSlotId ?? index.currentSpecialSlotId
        let activeId = index.activeHotkeySpecialSlotId ?? index.currentSpecialSlotId

        // If the persisted id no longer exists (e.g. after a delete), fall back.
        let validSelectedId = visibleGroups.contains(where: { $0.id == selectedId }) ? selectedId : fallbackId
        let validActiveId = visibleGroups.contains(where: { $0.id == activeId }) ? activeId : fallbackId

        if currentSpecialSlotId != validSelectedId { currentSpecialSlotId = validSelectedId }
        let newCurrentGroup = visibleGroups.first { $0.id == validSelectedId }
        if currentSpecialSlot != newCurrentGroup { currentSpecialSlot = newCurrentGroup }

        if activeHotkeySpecialSlotId != validActiveId { activeHotkeySpecialSlotId = validActiveId }
        let newActiveGroup = visibleGroups.first { $0.id == validActiveId }
        if activeHotkeySpecialSlot != newActiveGroup { activeHotkeySpecialSlot = newActiveGroup }

        if specialSlotSettings != index.settings { specialSlotSettings = index.settings }
    }

    // P0-1 (v2.10.50): 同步全量重载——现仅作【内部兜底】保留（不再由任何 UI 路径直接调用）。所有切组 /
    // 切页 / 建组删组 / 建页删页 / 启动首帧路径已统一改走 reloadAllAsync / loadSlotsAsync，把逐槽跨进程
    // flock 读盘挪到后台，杜绝主线程在锁竞争下卡死。此同步版逐槽读盘会阻塞主线程（每槽最长 ~5s），仅供
    // 无 UI、需强一致读的内部场景显式调用；日常刷新一律走异步版。
    func reloadAll() {
        loadSpecialSlots()
        loadSlots()
        loadConnectionMapForCurrentGroup()
        reloadLastPasteFromDefaults() // v2.10.3 (P2): reflect CLI-side paste into GUI
        recomputeAutoPreviews()
    }

    // P0-1 (v2.10.30): reloadAll 的异步版本。最初仅供「FSEvents watcher 触发」的 reload 使用，v2.10.50 起
    // 建组 / 删组 / 建页 / 删页等切组切页管理路径也统一改走本异步版（见各 caller）。
    // reloadAll 里最重的是 loadSlots 的逐槽磁盘读（N 次跨进程 flock，最长各阻塞 ~5s），此前直接跑在
    // 主线程上，CLI 批量写盘期间会把 GUI 主线程卡到转圈。这里把该重活挪到后台队列，读完再回主线程赋值
    // @Published 并执行其余较轻的收尾步骤。
    // 说明：loadSpecialSlots 只读索引（轻），保留在主线程先跑以拿到最新 currentSpecialSlotId；
    // loadConnectionMapForCurrentGroup / reloadLastPasteFromDefaults / recomputeAutoPreviews 均只做
    // 内存缓存读或轻量 FS-shape 探测且会写 @Published，统一放主线程完成闭包里执行。
    private func reloadAllAsync(forceSlotRefresh: Bool = false, completion: (() -> Void)? = nil) {
        // A watcher must not restore the previous on-disk selection while a
        // new UI selection is waiting for its ordered transaction.
        if transientUI.isNavigationPending {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.reloadAllAsync(forceSlotRefresh: forceSlotRefresh, completion: completion)
            }
            return
        }
        loadSpecialSlots()
        let activeId = currentSpecialSlotId
        // APP-1 (v2.10.32): stamp this reload; only the newest generation may commit its snapshot.
        reloadGeneration &+= 1
        let gen = reloadGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let snapshot = self.readSlotsSnapshot(for: activeId)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                // B-1 (v2.10.31): the background read above can take up to several seconds (N
                // per-slot cross-process flocks). If the user switched to another group while it
                // ran, `currentSpecialSlotId` no longer equals the `activeId` we snapshotted, and
                // unconditionally assigning `snapshot.slots` would overwrite the now-current group
                // with STALE data from the old group (title shows B, content is A). Drop the stale
                // result — loadSpecialSlots() during the switch already scheduled a fresh reload
                // for the new group. loadSpecialSlots() ran again on the main thread before this
                // block, so `currentSpecialSlotId` here is the up-to-date selection.
                guard activeId == self.currentSpecialSlotId else {
                    NSLog("[ClipSlots] reloadAllAsync: dropping stale snapshot for \(activeId) — active group is now \(self.currentSpecialSlotId)")
                    completion?()
                    return
                }
                // APP-1 (v2.10.32): even for the SAME group, a newer reloadAllAsync may have been
                // scheduled after us; if so its (higher) generation is authoritative. An older read
                // finishing late must NOT clobber the newer group state with stale-but-same-group
                // bytes. Drop this result unless we are still the latest generation.
                guard gen == self.reloadGeneration else {
                    NSLog("[ClipSlots] reloadAllAsync: dropping superseded snapshot gen=\(gen) latest=\(self.reloadGeneration)")
                    completion?()
                    return
                }
                // v2.10.52 (perf 第四批): 增量 diff 提交——快照与内存等价则跳过赋值，不触发重绘。
                if forceSlotRefresh {
                    // External editors may replace bodies without updating content.json.
                    // A verified external event must not be discarded by metadata equality.
                    self.acceptPreviewFingerprints(snapshot.previews, groupID: activeId)
                    self.slots = snapshot.slots
                    self.labels = snapshot.labels
                } else {
                    self.acceptPreviewFingerprints(snapshot.previews, groupID: activeId)
                    self.applySlotsSnapshot(snapshot.slots, labels: snapshot.labels)
                }
                self.loadedSpecialSlotId = activeId
                // v2.10.47: 若一次 watcher 触发的 reload 抢先在切组读盘之前提交（generation 更高），
                // 切组遮罩需在此一并关闭，避免遮罩因 loadSlotsAsync 被判超时丢弃而卡住。
                // v2.10.74: 统一走 endGroupSwitchTransition —— 既作废在途的 80ms 延迟置位（缓存命中不闪），
                // 也关闭已显示的遮罩。
                self.endGroupSwitchTransition()
                self.loadConnectionMapForCurrentGroup()
                self.reloadLastPasteFromDefaults()
                self.recomputeAutoPreviews()
                // v2.10.86: 与 loadSlotsAsync 的提交点保持一致——watcher / 外部写入触发的 reload
                // 也可能是「进入这一组后第一次拿到内容」的那次提交（例如它抢在切组读盘之前完成），
                // 所以同样补一次缩略图层收尾刷新。只清失败态 + 通知，不清缓存。
                ThumbnailProvider.shared.refreshAfterGroupSwitch(specialSlotId: activeId)
                completion?()
            }
        }
    }

    /// v2.10.3 (P2): re-read the "上次粘贴" location from UserDefaults so a paste made
    /// by the `clipslots` CLI (separate process) is reflected in the GUI after the
    /// storage watcher reload, instead of only updating on relaunch.
    func reloadLastPasteFromDefaults() {
        let d = UserDefaults.standard
        // v2.10.91 (perf): 三个 @Published 改为「值真的变了才赋值」。
        // 本方法在每次 reloadAllAsync 完成时都会被调用（切组、watcher 刷新、导入收尾…），而绝大多数
        // 情况下 UserDefaults 里的「上次粘贴」位置根本没变。@Published 的 willSet 不做等值判断，
        // 原来的无条件赋值等于每次 reload 白发 3 次 objectWillChange → 整棵 ContentView 重绘 + 重布局。
        let newPage = d.string(forKey: UserPreferenceKeys.lastPastePageId) ?? ""
        let newGroup = d.string(forKey: UserPreferenceKeys.lastPasteGroupId) ?? ""
        let newSlot = d.object(forKey: UserPreferenceKeys.lastPasteSlotIndex) == nil
            ? -1
            : d.integer(forKey: UserPreferenceKeys.lastPasteSlotIndex)
        if lastPastePageId != newPage { lastPastePageId = newPage }
        if lastPasteGroupId != newGroup { lastPasteGroupId = newGroup }
        if lastPasteSlotIndex != newSlot { lastPasteSlotIndex = newSlot }
    }

    func switchSpecialSlot(id: String, fromNavigation: Bool = false) {
        if fromNavigation { navigateToGroup(id: id); return }
        selectAndActivateSpecialSlot(id: id)
    }

    private final class NavigationTicket {
        private let lock = NSLock()
        private var value = UUID()
        func replace() -> UUID {
            lock.lock(); defer { lock.unlock() }
            value = UUID()
            return value
        }
        func contains(_ ticket: UUID) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return value == ticket
        }
    }
    private let navigationTicket = NavigationTicket()
    private final class NavigationIndexWrites {
        private let lock = NSLock()
        private var fingerprints: [String] = []
        private func fingerprint() -> String? {
            var info = stat()
            guard stat(ClipSlotsPaths.specialSlots.appendingPathComponent("index.json").path, &info) == 0 else { return nil }
            return "\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
        }
        func record() {
            guard let value = fingerprint() else { return }
            lock.lock(); defer { lock.unlock() }
            fingerprints.append(value)
            if fingerprints.count > 16 { fingerprints.removeFirst(fingerprints.count - 16) }
        }
        func matches(paths: [String]) -> Bool {
            let expected = ClipSlotsPaths.specialSlots.appendingPathComponent("index.json")
                .resolvingSymlinksInPath().path
            guard !paths.isEmpty, paths.allSatisfy({
                URL(fileURLWithPath: $0).resolvingSymlinksInPath().path == expected
            }), let value = fingerprint() else { return false }
            lock.lock(); defer { lock.unlock() }
            return fingerprints.contains(value)
        }
    }
    private let navigationIndexWrites = NavigationIndexWrites()
    private var navigationRequestedGroupId: String?

    /// Pending selection belongs to the small tabs; the editor keeps its last
    /// complete snapshot until the ordered disk transaction is ready.
    private func navigateToGroup(id: String) {
        guard id != currentSpecialSlotId || id != activeHotkeySpecialSlotId || transientUI.isNavigationPending,
              let group = specialSlots.first(where: { $0.id == id }),
              let page = pages.first(where: { $0.id == group.pageId }) else { return }
        if transientUI.isNavigationPending, navigationRequestedGroupId == id { return }
        let ticket = navigationTicket.replace()
        reloadGeneration &+= 1
        let generation = reloadGeneration
        beginGroupSwitchTransition()
        navigationRequestedGroupId = id
        transientUI.navigationGate.requestedGroupID = id
        transientUI.navigationGate.requestedPageID = page.id
        transientUI.isNavigationPending = true
        cancelPendingPasteOperations(restoreClipboard: true)
        #if DEBUG
        let traceStart = ProcessInfo.processInfo.systemUptime
        #endif
        slotWriteQueue.async { [weak self] in
            guard let self, self.navigationTicket.contains(ticket) else { return }
            do {
                guard let index = try self.specialStorage.persistNavigation(groupId: id,
                    shouldCommit: { self.navigationTicket.contains(ticket) },
                    didCommit: {
                        self.navigationIndexWrites.record()
                        let sentinel = self.storageSentinel()
                        self.fingerprintQueue.async {
                            self.pendingSelfWriteSentinels.append(sentinel)
                            if self.pendingSelfWriteSentinels.count > 16 {
                                self.pendingSelfWriteSentinels.removeFirst(self.pendingSelfWriteSentinels.count - 16)
                            }
                        }
                    }) else { return }
                #if DEBUG
                let tracePersist = ProcessInfo.processInfo.systemUptime
                #endif
                let snapshot = self.readSlotsSnapshot(for: id)
                let connections = SlotConnectionStorage.shared.load(pageId: page.id, groupId: id)
                #if DEBUG
                let traceRead = ProcessInfo.processInfo.systemUptime
                #endif
                DispatchQueue.main.async {
                    guard self.navigationTicket.contains(ticket) else { return }
                    guard generation == self.reloadGeneration else {
                        self.transientUI.isNavigationPending = false
                        self.reloadAllAsync()
                        return
                    }
                    self.applySpecialSlotIndex(index)
                    self.acceptPreviewFingerprints(snapshot.previews, groupID: id)
                    self.applySlotsSnapshot(snapshot.slots, labels: snapshot.labels)
                    self.loadedSpecialSlotId = id
                    self.pastedChainMembersByGroup.removeAll()
                    self.navigationRequestedGroupId = nil
                    self.transientUI.isNavigationPending = false
                    if self.currentConnectionMap != connections { self.currentConnectionMap = connections }
                    self.endGroupSwitchTransition()
                    ThumbnailProvider.shared.refreshAfterGroupSwitch(specialSlotId: id)
                    self.recomputeAutoPreviews()
                    #if DEBUG
                    if ProcessInfo.processInfo.environment["CLIPSLOTS_LARGE_LIBRARY_PROBE"] == "1" {
                        NSLog("[NavigationTiming] %@ persist=%.2f read=%.2f commit=%.2f", id,
                              (tracePersist - traceStart) * 1000, (traceRead - tracePersist) * 1000,
                              (ProcessInfo.processInfo.systemUptime - traceRead) * 1000)
                    }
                    #endif
                }
            } catch {
                let index = self.specialStorage.loadIndex()
                DispatchQueue.main.async {
                    guard self.navigationTicket.contains(ticket) else { return }
                    self.navigationRequestedGroupId = nil
                    self.transientUI.isNavigationPending = false
                    self.applySpecialSlotIndex(index)
                    self.loadSlotsAsync()
                    self.showToast("切换未保存：\(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Preview / Activate (Layer model)

    /// Click a tag: preview only, does NOT change Cmd+number binding.
    func selectSpecialSlotForPreview(id: String) {
        guard id != currentSpecialSlotId || transientUI.isNavigationPending else { return }

        guard specialSlots.contains(where: { $0.id == id }) else { return }
        _ = navigationTicket.replace()
        transientUI.isNavigationPending = false

        let oldId = currentSpecialSlotId
        NSLog("[ClipSlots] selectSpecialSlotForPreview from=\(oldId) to=\(id) activeHotkey=\(activeHotkeySpecialSlotId)")

        cancelPendingPasteOperations(restoreClipboard: true)

        // v2.10.47: 丝滑切组——不再立即清空 slots/labels（那会让所有槽位瞬间闪成「空槽位」占位）。
        // 改为保留旧组内容并开启切组遮罩，待新数据在 loadSlotsAsync 后台读盘就绪后整体淡入替换；
        // 旧组缩略图缓存推迟到新数据提交后再失效（onCommit），避免旧内容在遮罩下先掉图。
        beginGroupSwitchTransition()

        currentSpecialSlotId = id
        currentSpecialSlot = specialSlots.first { $0.id == id }

        suppressWatcher() // v2.9.4 (#2): self-write
        specialStorage.updateSelectedSpecialSlot(id: id)

        // APP-2 (v2.10.32): 切组读盘异步化，避免主线程被逐槽 flock 卡死。
        // PERF-1 (v2.10.84): 不再在切组时失效「离开组」的缩略图缓存。
        // 历史上这里挂 onCommit: invalidateSpecialSlot(oldId)，理由是「防止旧组的 late 异步回调
        // 写进错误的 UI」。该理由自 v2.10.73（缩略图改为 keyed 单一数据源）起已不成立：缓存键为
        // `specialSlotId::slot::contentId::updatedAt`，late 的旧 key 结果只会写到它自己的 key，
        // 物理上无法污染当前视图（详见 ThumbnailProvider 头部注释）。
        // 而这次清空的实际代价是：A→B 会把 A 的全部已解码缩略图丢掉，切回 A 时必须重新解码整组图片，
        // 这正是用户可感的「切组卡顿」主因。移除后缓存跨组常驻（仍受 maxCacheCount=200 的 LRU 约束），
        // A→B→A 直接命中、秒出图。
        // 不变量「切组立即刷新、不串图」仍由键身份保证：任一保存/覆盖都会 bump updatedAt（见
        // SlotContent.updatedAt 注释「updated on every save/overwrite」）→ 新 key → 必然 miss 重解码。
        loadSlotsAsync()
        loadConnectionMapForCurrentGroup()
        refreshTrigger = UUID()

        // v2.10.19: 游标跟随激活组——每次切到新组时重置读游标，
        // 下一次自动粘贴从「该组第一个非空槽」开始（含 A→B→A 切回 A 也重置到 A 头）。
        try? specialStorage.resetAutoPasteCursor()
        pastedChainMembersByGroup.removeAll() // CS-2 (v2.10.30): 读游标重置=开启新一轮，清空连线链已粘记录

        recomputeAutoPreviews() // v2.10.3 (P2): refresh cursor badges for the new group

        showToast("已预览「\(currentSpecialSlot?.name ?? id)」")
    }

    /// Activate this special slot as the Cmd+number hotkey layer.
    func activateSpecialSlotForHotkeys(id: String) {
        guard specialSlots.contains(where: { $0.id == id }) else { return }

        let oldId = activeHotkeySpecialSlotId
        guard id != oldId else { return }

        NSLog("[ClipSlots] activateSpecialSlotForHotkeys from=\(oldId) to=\(id)")

        cancelPendingPasteOperations(restoreClipboard: true)

        // PERF-1 (v2.10.84): 移除此处的 ThumbnailProvider.invalidateSpecialSlot(oldId)。
        // 原注释理由是「失效旧层缓存，避免 late 异步回调写进错误的 UI」——该风险自 v2.10.73 起已由
        // keyed 缓存（specialSlotId::slot::contentId::updatedAt）在结构上消除：旧 key 的结果只能写回
        // 旧 key。而且本函数只切换 Cmd+数字 的热键绑定层，**根本不改变当前显示的组**，清空缓存纯属
        // 无谓开销：它会让当前正在看的这一组（若恰为 oldId）所有缩略图凭空掉图并重新解码。
        activeHotkeySpecialSlotId = id
        activeHotkeySpecialSlot = specialSlots.first { $0.id == id }

        suppressWatcher() // v2.9.4 (#2): self-write
        try? specialStorage.updateActiveHotkeySpecialSlot(id: id)

        refreshTrigger = UUID()
        showToast("Cmd+数字 已切换至「\(activeHotkeySpecialSlot?.name ?? id)」")
    }

    /// Preview AND activate: both UI and Cmd+number switch to this slot.
    /// v2.4: also switches to the page that owns this slot group.
    func selectAndActivateSpecialSlot(id: String) {
        let wasPending = transientUI.isNavigationPending
        _ = navigationTicket.replace()
        transientUI.isNavigationPending = false
        guard id != currentSpecialSlotId || id != activeHotkeySpecialSlotId || wasPending else { return }
        guard specialSlots.contains(where: { $0.id == id }) else { return }

        let oldPreview = currentSpecialSlotId
        let oldActive = activeHotkeySpecialSlotId
        NSLog("[ClipSlots] selectAndActivateSpecialSlot preview:\(oldPreview)->\(id) hotkey:\(oldActive)->\(id)")

        cancelPendingPasteOperations(restoreClipboard: true)

        // v2.10.47: 丝滑切组——不再立即清空 slots/labels（那会让所有槽位瞬间闪成「空槽位」占位）。
        // 保留旧组内容并开启切组遮罩，待新数据在 loadSlotsAsync 后台读盘就绪后整体淡入替换；旧组缩略图
        // 缓存推迟到新数据提交后再失效（onCommit），避免旧内容在遮罩下先掉图。
        beginGroupSwitchTransition()

        // v2.10.91 (perf 测量): 切组同步段整体计时，内部再分项。
        let perfSwitchT0 = PerfMonitor.begin()

        suppressWatcher() // v2.9.4 (#2): self-write
        PerfMonitor.measure("切组.writeSelection") {
            do {
                try specialStorage.switchToSpecialSlot(id: id)
            } catch {
                NSLog("[ClipSlots] selectAndActivateSpecialSlot save failed: \(ApplicationDiagnostics.error(error))")
            }
        }

        let index = PerfMonitor.measure("切组.loadIndex") { specialStorage.loadIndex() }

        // v2.4: sync page state
        // v2.10.91 (perf): 切同一页内的组时，pages / specialSlots / currentPageId / currentPage 全都
        // **没有变化**，但原来无条件赋值 = 4 次多余的 objectWillChange。@Published 不做等值判断，
        // 且 `pages`/`specialSlots` 还是数组（下游 ForEach 会跟着做 diff）。改为等值跳过。
        if pages != index.pages { pages = index.pages }
        if currentPageId != index.currentPageId { currentPageId = index.currentPageId }
        let newCurrentPage = index.pages.first { $0.id == index.currentPageId }
        if currentPage != newCurrentPage { currentPage = newCurrentPage }

        currentSpecialSlotId = id
        currentSpecialSlot = index.specialSlots.first { $0.id == id }
        activeHotkeySpecialSlotId = id
        activeHotkeySpecialSlot = index.specialSlots.first { $0.id == id }
        // v2.14.0：这里也要走发布边界过滤。迁移后主索引里本不该再有保留组（画布私有内容已搬到
        // `canvas/private_slots`），但「主索引一定干净」是个**运行期才成立**的不变量：迁移失败、
        // 旧版本二进制回写、用户手改 JSON 都能破坏它。而 `specialSlots` 一旦被污染，组标签栏就会
        // 冒出「未入库」——正是用户反复反馈的那个现象。过滤的成本是一次 filter，别省。
        let visibleGroups = index.specialSlots.filter { !SpecialSlotStorage.isReservedGroupId($0.id) }
        if specialSlots != visibleGroups { specialSlots = visibleGroups }
        specialSlotSettings = index.settings

        // PERF-1 (v2.10.84): 同 selectSpecialSlotForPreview——移除切组时对「离开组」缩略图缓存的
        // 失效（onCommit: invalidateSpecialSlot(oldPreview)）。keyed 缓存已使 late 回调无法串组，
        // 而清空会导致切回旧组时整组图片重新解码，是「切组卡顿」的主因。详见上方同类注释。
        loadSlotsAsync()
        PerfMonitor.measure("切组.loadConnectionMap") { loadConnectionMapForCurrentGroup() }
        refreshTrigger = UUID()

        // v2.10.19: 游标跟随激活组——切组后重置读游标，下一次自动粘贴从「该组第一个非空槽」开始。
        // 注意：自动切换（autoAdvance）跨组时也经由此函数切组并触发本重置；随后 autoPasteFromHotkey
        // 会在粘贴完成回调里 advanceAutoPasteCursor(to:) 把游标重新设到落点，故跨组连续推进不受影响。
        PerfMonitor.measure("切组.resetCursor") { try? specialStorage.resetAutoPasteCursor() }
        pastedChainMembersByGroup.removeAll() // CS-2 (v2.10.30): 读游标重置=开启新一轮，清空连线链已粘记录

        PerfMonitor.measure("切组.recomputeAutoPreviews") { recomputeAutoPreviews() } // v2.10.3 (P2)

        showToast("已切换至「\(currentSpecialSlot?.name ?? id)」")
        PerfMonitor.end("切组.同步段合计", since: perfSwitchT0)
    }

    func createSpecialSlot(name: String) {
        suppressWatcher() // v2.9.4 (#2): self-write
        do {
            let slot = try specialStorage.createSpecialSlot(name: name)
            try specialStorage.switchToSpecialSlot(id: slot.id)
            // P0-1 (v2.10.50): 建组后切到新组的读盘统一走异步 reloadAllAsync，不再走同步 reloadAll。
            // 同步版里最重的 loadSlots 会在主线程逐槽抢跨进程 flock（CLI 批量写盘 / 另一实例持锁时每槽
            // 最长阻塞 ~5s），锁竞争下建组会把 GUI 主线程卡到转圈。切到新组属切组语义，先开 GroupSwitchVeil
            // 遮罩（保留旧内容淡化过渡、禁点击），新数据在后台读盘就绪后由 reloadAllAsync 提交并自动关闭
            // 遮罩（含 generation/activeId 双重陈旧守卫，防旧组读晚点回来盖掉新组）。
            beginGroupSwitchTransition()
            reloadAllAsync()
            refreshTrigger = UUID()
        } catch SpecialSlotError.duplicateName {
            // v2.9.4 (Feature #4): same-page duplicate names are rejected. Show a
            // non-fatal HUD instead of crashing / force-unwrapping.
            NSLog("[ClipSlots] createSpecialSlot rejected: duplicate name")
            showFloatingNotice(FloatingNotice(
                title: "名称重复",
                subtitle: "当前页面已存在「\(name.trimmingCharacters(in: .whitespacesAndNewlines))」，请换个名字",
                iconName: "exclamationmark.triangle.fill",
                kind: .warning
            ))
        } catch {
            NSLog("[ClipSlots] createSpecialSlot error: \(ApplicationDiagnostics.error(error))")
            showFloatingNotice(FloatingNotice(
                title: "创建槽位组失败",
                subtitle: error.localizedDescription,
                iconName: "exclamationmark.triangle.fill",
                kind: .warning
            ))
        }
    }

    /// Quick-create a special slot with an auto-numbered name and switch to it.
    func createQuickSpecialSlot() {
        let next = nextAvailableSpecialSlotNumber()
        createSpecialSlot(name: "\(next)")
    }

    private func nextAvailableSpecialSlotNumber() -> Int {
        // v2.4.1: auto-number based on current page's slot groups only
        let existing = Set(currentPageSlotGroups.compactMap { Int($0.name) })
        for i in 1...specialSlotSettings.maxSpecialSlots {
            if !existing.contains(i) { return i }
        }
        return currentPageSlotGroups.count + 1
    }

    func deleteSpecialSlot(id: String) {
        suppressWatcher() // v2.9.4 (#2): self-write
        do {
            try specialStorage.deleteSpecialSlot(id: id)
            // P0-1 (v2.10.50): 删组后会切到剩余组，读盘统一走异步 reloadAllAsync，避免主线程逐槽 flock
            // 卡死（同 createSpecialSlot）。切到剩余组属切组语义，开 GroupSwitchVeil 平滑过渡。
            beginGroupSwitchTransition()
            reloadAllAsync()
            refreshTrigger = UUID()
        } catch {
            NSLog("[ClipSlots] deleteSpecialSlot error: \(ApplicationDiagnostics.error(error))")
        }
    }

    func renameSpecialSlot(id: String, name: String) {
        suppressWatcher() // v2.9.4 (#2): self-write
        do {
            try specialStorage.renameSpecialSlot(id: id, name: name)
            loadSpecialSlots()
        } catch {
            NSLog("[ClipSlots] renameSpecialSlot error: \(ApplicationDiagnostics.error(error))")
        }
    }

    // MARK: - Page Operations (v2.4)

    func activateSpaceTeam(_ teamID: String) {
        let directory = WorkspaceTeamDirectory.shared
        guard directory.activeID == teamID else { return }
        let index = specialStorage.loadIndex()
        if directory.contains(index.currentPageId, in: .space) { return }
        if let page = index.pages.first(where: { directory.contains($0.id, in: .space) }) {
            switchToPage(id: page.id)
        } else if let team = directory.activeTeam {
            createPage(name: team.name, teamID: team.id)
        } else {
            createPage(name: AppInterfaceStrings.text("默认页面"))
        }
    }

    func createPage(name: String, teamID: String = WorkspaceTeamDirectory.personalID) {
        suppressWatcher() // v2.9.4 (#2): self-write
        do {
            let page = try specialStorage.createPage(name: name).page
            try WorkspaceTeamDirectory.shared.associate(page.id, with: teamID, in: .space)
            try specialStorage.switchToPage(id: page.id)
            // P0-1 (v2.10.50): 建页后切到新页读盘统一走异步 reloadAllAsync，避免主线程逐槽 flock 卡死
            // （同 createSpecialSlot）。切页会切到新页默认组，属切组语义，开 GroupSwitchVeil 平滑过渡。
            beginGroupSwitchTransition()
            reloadAllAsync()
            showToast("已创建页面「\(page.name)」")
        } catch {
            NSLog("[ClipSlots] createPage error: \(ApplicationDiagnostics.error(error))")
            showAlert(message: "创建页面失败: \(error.localizedDescription)")
        }
    }

    func renamePage(id: String, name: String) {
        suppressWatcher() // v2.9.4 (#2): self-write
        do {
            try specialStorage.renamePage(id: id, name: name)
            loadSpecialSlots()
            showToast("页面已重命名")
        } catch {
            NSLog("[ClipSlots] renamePage error: \(ApplicationDiagnostics.error(error))")
            showAlert(message: "重命名失败: \(error.localizedDescription)")
        }
    }

    func deletePage(id: String) {
        suppressWatcher() // v2.9.4 (#2): self-write
        do {
            try specialStorage.deletePage(id: id)
            // P0-1 (v2.10.50): 删页后切到剩余页读盘统一走异步 reloadAllAsync，避免主线程逐槽 flock 卡死
            // （同 createSpecialSlot）。切到剩余页属切组语义，开 GroupSwitchVeil 平滑过渡。
            beginGroupSwitchTransition()
            reloadAllAsync()
            showToast("已移入回收站")
        } catch {
            NSLog("[ClipSlots] deletePage error: \(ApplicationDiagnostics.error(error))")
            showAlert(message: "删除页面失败: \(error.localizedDescription)")
        }
    }

    func refreshAfterSpaceTrashRestore() {
        reloadAllAsync()
        showToast("已恢复")
    }

    func switchToPage(id: String, fromNavigation: Bool = false) {
        if fromNavigation {
            guard let group = specialSlots.filter({ $0.pageId == id })
                .min(by: { $0.order != $1.order ? $0.order < $1.order : $0.id < $1.id }) else { return }
            navigateToGroup(id: group.id)
            return
        }
        _ = navigationTicket.replace()
        transientUI.isNavigationPending = false
        suppressWatcher() // v2.9.4 (#2): self-write
        beginGroupSwitchTransition()
        do {
            try specialStorage.switchToPage(id: id)
            reloadAllAsync() // P1-3 (v2.10.35): 切页读盘异步化，避免主线程逐槽 flock 卡顿
            if let page = pages.first(where: { $0.id == id }) {
                showToast("已切换至「\(page.name)」")
            }
        } catch {
            NSLog("[ClipSlots] switchToPage error: \(ApplicationDiagnostics.error(error))")
        }
    }

    // v2.4.1: Cmd+Left / Cmd+Right — cycle through slot groups in current page
    func switchToPreviousSlotGroup() {
        navigateToAdjacentGroup(offset: -1)
    }

    func switchToNextSlotGroup() {
        navigateToAdjacentGroup(offset: 1)
    }

    private func navigateToAdjacentGroup(offset: Int) {
        let selectedId = transientUI.isNavigationPending ? (navigationRequestedGroupId ?? currentSpecialSlotId) : currentSpecialSlotId
        let pageId = specialSlots.first { $0.id == selectedId }?.pageId ?? currentPageId
        let groups = pageId == currentPageId ? currentPageSlotGroups
            : specialSlots.filter { $0.pageId == pageId }.sorted { ($0.order, $0.id) < ($1.order, $1.id) }
        guard !groups.isEmpty else { return }
        let current = groups.firstIndex { $0.id == selectedId } ?? 0
        let next = (current + offset + groups.count) % groups.count
        navigateToGroup(id: groups[next].id)
    }

    // MARK: - v2.9.31 Auto-Advance After Paste
    //
    // When the "自动切换" toggle is on, pasting the LAST non-empty slot of the
    // current group automatically switches focus + selection to the next group
    // (or the first group of the next page). It never wraps: the last group of
    // the last page simply stays put. When the toggle is off, paste behavior is
    // completely unchanged.

    var isAutoAdvanceEnabled: Bool {
        // v2.10.0: 「自动切换」统一由拨杆3（AutoModeState.autoAdvanceEnabled）控制。
        AutoModeState.shared.autoAdvanceEnabled
    }

    /// Index of the last non-empty slot in the given group, or nil if the group is empty.
    private func lastNonEmptySlot(in specialSlotId: String) -> Int? {
        // v2.9.38: guard against a degenerate `config.slots == 0`, which would make
        // `1...config.slots` an invalid range and crash.
        guard config.slots >= 1 else { return nil }
        var last: Int? = nil
        for slot in 1...config.slots where !specialStorage.isEmpty(slot, in: specialSlotId) {
            last = slot
        }
        return last
    }

    /// Resolve the group we should auto-advance to after finishing `currentGroupId`.
    /// Returns nil when there is nowhere to go (last group of the last page).
    private func autoAdvanceTargetGroupId(from currentGroupId: String) -> String? {
        guard let currentGroup = specialSlots.first(where: { $0.id == currentGroupId }) else { return nil }
        let pageId = currentGroup.pageId

        let groupsInPage = specialSlots
            .filter { $0.pageId == pageId }
            .sorted { ($0.order, $0.id) < ($1.order, $1.id) }

        if let idx = groupsInPage.firstIndex(where: { $0.id == currentGroupId }),
           idx < groupsInPage.count - 1 {
            // There is a next group within the same page.
            return groupsInPage[idx + 1].id
        }

        // Current group is the last one in its page — move to the next page's first group.
        let sortedPages = pages.sorted { ($0.order, $0.id) < ($1.order, $1.id) }
        guard let pageIdx = sortedPages.firstIndex(where: { $0.id == pageId }),
              pageIdx < sortedPages.count - 1 else {
            return nil // last page + last group → stop, no wrap.
        }

        let nextPageId = sortedPages[pageIdx + 1].id
        let nextPageGroups = specialSlots
            .filter { $0.pageId == nextPageId }
            .sorted { ($0.order, $0.id) < ($1.order, $1.id) }
        return nextPageGroups.first?.id
    }

    /// Called after a paste finishes. If auto-advance is enabled and `slot` was the
    /// last non-empty slot of `specialSlotId`, switch to the next group/page
    /// immediately (v2.9.33: no more 0.5s delay) with a subtle animation and a
    /// lightweight toast telling the user where it jumped to.
    // MARK: - v2.9.36 Last Paste Location Tracking

    /// Persist the location of the most recent paste so the footer status bar and
    /// the slot-card "上次粘贴" badge can keep pointing at it (also across relaunches).
    /// Called from every single-slot paste success path (hotkey / radial / UI button).
    func recordLastPaste(slot: Int, in groupId: String) {
        // A group may live on a page that differs from the currently displayed one
        // (e.g. Cmd+number hotkey targets activeHotkeySpecialSlotId). Resolve the
        // group's own page so the recorded location is accurate.
        let pageId = specialSlots.first(where: { $0.id == groupId })?.pageId ?? currentPageId
        let defaults = UserDefaults.standard
        defaults.set(pageId, forKey: UserPreferenceKeys.lastPastePageId)
        defaults.set(groupId, forKey: UserPreferenceKeys.lastPasteGroupId)
        defaults.set(slot, forKey: UserPreferenceKeys.lastPasteSlotIndex)
        // Mirror to @Published so SwiftUI views observing the store refresh promptly.
        lastPastePageId = pageId
        lastPasteGroupId = groupId
        lastPasteSlotIndex = slot
        NSLog("[ClipSlots] recordLastPaste page=\(pageId) group=\(groupId) slot=\(slot)")
    }

    /// Human-readable description for the footer, e.g. "常用页 / 图片组 · 槽位 3".
    /// Returns nil when nothing has been pasted yet or the location no longer exists.
    var lastPasteDescription: String? {
        guard lastPasteSlotIndex >= 0,
              !lastPasteGroupId.isEmpty else { return nil }
        guard let group = specialSlots.first(where: { $0.id == lastPasteGroupId }) else {
            return nil
        }
        let pageName = pages.first(where: { $0.id == lastPastePageId })?.name
            ?? pages.first(where: { $0.id == group.pageId })?.name
        let pagePart = pageName.map { "\($0) / " } ?? ""
        return "\(pagePart)\(group.name) · 槽位 \(lastPasteSlotIndex)"
    }

    /// True when the given slot on the currently displayed group is the last paste target.
    func isLastPasted(slot: Int, groupId: String) -> Bool {
        lastPasteSlotIndex >= 0
            && slot == lastPasteSlotIndex
            && groupId == lastPasteGroupId
    }

    /// v2.11.1: 「上次粘贴」的**有效**地址——组仍存在、槽位号在当前槽位数范围内。
    ///
    /// `lastPasteDescription` 只用于展示，不校验槽位号；而圆盘的跳转会拿这个 slot 去
    /// 聚焦扇区，因此必须额外挡住「用户把槽位数从 10 调到 5，而上次粘贴记在槽位 8」
    /// 这种越界情况（否则会聚焦到一个根本不存在的扇区）。
    var lastPasteAddress: SlotAddress? {
        guard lastPasteSlotIndex >= 1,
              lastPasteSlotIndex <= config.slots,
              !lastPasteGroupId.isEmpty,
              specialSlots.contains(where: { $0.id == lastPasteGroupId }) else { return nil }
        return SlotAddress(groupId: lastPasteGroupId, slot: lastPasteSlotIndex)
    }

    // MARK: - v2.9.37 Jump to Last Paste + flash highlight

    /// Switch the main view to the last-paste page/group and flash-highlight the
    /// slot card for ~2s. Called from the footer "上次粘贴" button.
    func jumpToLastPaste() {
        guard lastPasteSlotIndex >= 0,
              !lastPasteGroupId.isEmpty,
              specialSlots.contains(where: { $0.id == lastPasteGroupId }) else {
            return
        }

        // v2.9.38: switchSpecialSlot (= selectAndActivateSpecialSlot) already syncs
        // the page / currentPageId to the group's own page, so calling switchToPage
        // first was a redundant second reload + animation. Just switch the group.
        if currentSpecialSlotId != lastPasteGroupId {
            switchSpecialSlot(id: lastPasteGroupId)
        }

        // Flash-highlight the target slot, auto-clearing after 2s (guarded by a
        // token so a newer jump cancels the previous clear).
        let target = FlashHighlightTarget(groupId: lastPasteGroupId, slot: lastPasteSlotIndex)
        let token = UUID()
        flashHighlightToken = token
        withAnimation(Anim.status) {
            flashHighlightSlot = target
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self, self.flashHighlightToken == token else { return }
            withAnimation(Anim.status) {
                self.flashHighlightSlot = nil
            }
        }
    }

    /// v2.10.19: 点击「跨组游标提示」跳转到游标所在的组/页并高亮闪烁该槽位（滚动 + 高亮）。
    func jumpToCursorAddress(_ addr: SlotAddress) {
        guard specialSlots.contains(where: { $0.id == addr.groupId }),
              addr.slot >= 1, addr.slot <= config.slots else { return }

        if currentSpecialSlotId != addr.groupId {
            switchSpecialSlot(id: addr.groupId)
        }

        let target = FlashHighlightTarget(groupId: addr.groupId, slot: addr.slot)
        let token = UUID()
        flashHighlightToken = token
        withAnimation(Anim.status) {
            flashHighlightSlot = target
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self, self.flashHighlightToken == token else { return }
            withAnimation(Anim.status) {
                self.flashHighlightSlot = nil
            }
        }
    }

    func maybeAutoAdvance(afterPasting slot: Int, in specialSlotId: String, suppress: Bool = false) {
        guard !suppress else { return } // v2.10.0: 自动粘贴自行管理读游标推进，跳过此处组切换
        guard isAutoAdvanceEnabled else { return }

        // Slots without attachments switch groups immediately. Slots WITH
        // attachments are handled by completeAutoAdvanceAfterAttachments, called
        // from the sequential-paste success callback once every attachment has
        // finished pasting (switching earlier would interrupt the paste).
        performAutoAdvance(afterPasting: slot, in: specialSlotId)
    }

    /// v2.9.37: called from the attachment paste completion handler once all
    /// attachments have finished pasting — it is now safe to advance.
    func completeAutoAdvanceAfterAttachments(afterPasting slot: Int, in specialSlotId: String, suppress: Bool = false) {
        guard !suppress else { return } // v2.10.0: 自动粘贴自行管理读游标推进
        guard isAutoAdvanceEnabled else { return }
        performAutoAdvance(afterPasting: slot, in: specialSlotId)
    }

    // MARK: - v2.10.0 Auto Store / Auto Paste（拨杆状态分流）

    /// 校验持久化游标：若其所属组已不存在或槽位越界，返回 nil（视为从头开始）。
    private func validatedCursor(_ cursor: SpecialSlotCursor?) -> SlotAddress? {
        guard let cursor else { return nil }
        guard specialSlots.contains(where: { $0.id == cursor.groupId }) else { return nil }
        guard cursor.slot >= 1, cursor.slot <= config.slots else { return nil }
        return SlotAddress(groupId: cursor.groupId, slot: cursor.slot)
    }

    /// 拨杆1「自动存储」入口（Opt+1 且 autoStoreEnabled）：
    /// 读取系统剪贴板当前内容 → 找下一个空槽（跨组/跨页由拨杆3决定）→ 写入 → 推进写游标。
    func autoStoreFromHotkey(_ slot: Int) {
        // CR-2 / CS-3 (v2.10.30): 串行化整个 capture→写入→推进游标 流程。若上一次自动存储仍在进行
        // （尚未走完异步剪贴板等待 + 后台写入），忽略本次连按，避免两次按下解析到同一空槽造成重复写入。
        // 注意：以下每一条提前返回分支都必须把标志复位（见各 return 处 / placeCaptured 的所有分支）。
        if isAutoStoreInFlight {
            NSLog("[ClipSlots] autoStoreFromHotkey ignored: previous auto-store still in flight")
            showToast("正在自动存储，请稍候")
            return
        }
        isAutoStoreInFlight = true

        cancelPendingClipboardRestore()

        // v2.10.2: 先模拟 Cmd+C 复制「当前选中内容」，稍等系统完成复制后再读取剪贴板写入下一个空槽。
        // 与不开启自动存储时的 Opt+1 单槽存储体验一致（支持文字/图片/文件等任意类型），区别仅在游标自动推进。
        guard AXIsProcessTrusted() else {
            NSLog("[ClipSlots] Accessibility permission not granted. Cannot capture selection for auto-store.")
            promptAccessibilityPermissionIfNeeded()
            isAutoStoreInFlight = false // CR-2 / CS-3 (v2.10.30): 提前返回，复位在途标志
            return
        }

        let beforeChangeCount = NSPasteboard.general.changeCount
        NSLog("[ClipSlots] autoStoreFromHotkey requested slot=\(slot), beforeChangeCount=\(beforeChangeCount)")

        sendCopyKeystroke()

        waitForClipboardChangeOrDelay(from: beforeChangeCount, timeout: 0.6, interval: 0.03) { [weak self] changed in
            guard let self = self else { return }
            guard changed else {
                NSLog("[ClipSlots] autoStoreFromHotkey ignored: clipboard did not change")
                self.showFloatingNotice(FloatingNotice(
                    title: "自动存储失败",
                    subtitle: "没有捕获到内容，请先选中要复制的内容",
                    iconName: "xmark.circle.fill",
                    kind: .error
                ), duration: 2.5)
                self.isAutoStoreInFlight = false // CR-2 / CS-3 (v2.10.30): 剪贴板未变化，复位在途标志
                return
            }
            self.placeCapturedContentToNextEmptySlot()
        }
    }

    /// v2.10.2: 自动存储的落点写入逻辑——读取剪贴板当前内容并写入下一个空槽（游标自动推进）。
    private func placeCapturedContentToNextEmptySlot() {
        let content = clipboard.capture()
        guard !content.isEmpty else {
            showFloatingNotice(FloatingNotice(
                title: "剪贴板为空",
                subtitle: "没有可自动存储的内容",
                iconName: "doc.on.clipboard",
                kind: .warning
            ))
            isAutoStoreInFlight = false // CR-2 / CS-3 (v2.10.30): 复位在途标志
            return
        }

        let manager = AutoStoreManager(
            pages: pages,
            groups: specialSlots,
            slotCount: config.slots,
            isEmpty: { [weak self] addr in
                guard let self = self else { return false }
                // PERF: cheap FS-shape probe instead of a full-content read.
                return self.specialStorage.isEmpty(addr.slot, in: addr.groupId)
            }
        )

        let cursor = validatedCursor(specialStorage.autoStoreCursor())
        let autoAdvance = AutoModeState.shared.autoAdvanceEnabled
        let activeGroupId = currentSpecialSlotId

        // CS-1 (v2.10.30): 与 autoPasteFromHotkey 保持一致——扫描起点锁定「当前激活组」。
        // 持久化的写游标若属于别的组（切组 / 跨进程改动），此前会被原样当作扫描起点：在自动切换关闭时
        // 会把内容写进那个「其他组」而非当前激活组。这里把外组游标视为 nil（从当前组头部开始）。
        // 组内推进时仍透传 autoAdvance（组内写满后是否跨组），不改变自动切换 ON 时的既有跨组行为。
        let cursorInActiveGroup: SlotAddress? = (cursor?.groupId == activeGroupId) ? cursor : nil
        let target: SlotAddress?
        if cursorInActiveGroup == nil {
            target = manager.findNextEmptySlot(
                from: nil,
                startGroupId: activeGroupId,
                autoAdvance: false
            )
        } else {
            target = manager.findNextEmptySlot(
                from: cursorInActiveGroup,
                startGroupId: activeGroupId,
                autoAdvance: autoAdvance
            )
        }

        guard let target = target else {
            showFloatingNotice(FloatingNotice(
                title: "所有槽位已满",
                subtitle: autoAdvance ? "全部页面 / 组均无空槽" : "当前组已无空槽",
                iconName: "exclamationmark.triangle.fill",
                kind: .warning
            ))
            isAutoStoreInFlight = false // CR-2 / CS-3 (v2.10.30): 复位在途标志
            return
        }

        // UNDO-1 (v2.10.95): 自动存储的落点写入也算一步撤销。仅当落点就在【当前激活组】时抓快照——
        // 快照是「当前内存中的这一组」，落点在别的组时抓了也无法用于还原那个组（且会误占额度）。
        if target.groupId == currentSpecialSlotId {
            guard captureUndoSnapshot(title: "自动存储到槽位 \(target.slot)", affectedSlots: [target.slot]) else {
                isAutoStoreInFlight = false
                return
            }
        }
        suppressWatcher() // self-write
        // MT-2 / CS-4 (v2.10.30): specialStorage.set 需拿跨进程写锁，锁竞争时最长阻塞 ~5s。把它挪到后台
        // 队列执行，避免卡住主线程；写完再回主线程推进游标 / 切组 / 提示 / 复位在途标志。写入所需的内容与
        // 落点在派发前先固定为不可变快照，后台闭包不读取可变 @Published 状态。
        let capturedContent = content
        let capturedTarget = target
        slotWriteQueue.async { [weak self] in  // P1-1 (v2.10.35): 串行写队列，防并发错序覆盖
            guard let self = self else { return }
            // P2-3 (v2.10.5): 检查 set 返回值（@discardableResult -> Bool）。写入失败时既不推进写游标、
            // 也不弹「已自动存储」成功提示，避免「假成功 + 游标跳过一个未写入的槽位」。
            let ok = self.specialStorage.set(capturedTarget.slot, content: capturedContent, in: capturedTarget.groupId)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                // CR-2 / CS-3 (v2.10.30): 无论成功/失败，回到主线程后统一复位在途标志，放行下一次连按。
                defer { self.isAutoStoreInFlight = false }
                guard ok else {
                    self.showFloatingNotice(FloatingNotice(
                        title: "自动存储失败",
                        subtitle: "写入槽位 \(capturedTarget.slot) 未成功，请重试",
                        iconName: "exclamationmark.triangle.fill",
                        kind: .warning
                    ))
                    return
                }
                // 推进写游标（磁盘持久化，跨进程写锁内完成；旧游标压入 prev 供回退）。
                try? self.specialStorage.advanceAutoStoreCursor(to: SpecialSlotCursor(groupId: capturedTarget.groupId, slot: capturedTarget.slot))

                // 让 UI 跟随落点：写到别的组则切过去，否则刷新当前组。
                if capturedTarget.groupId != self.currentSpecialSlotId {
                    self.switchSpecialSlot(id: capturedTarget.groupId)
                } else {
                    self.reloadAllAsync() // P1-3 (v2.10.35): 自动存储回调刷新走异步读盘，避免主线程逐槽 flock 卡顿
                }
                self.recomputeAutoPreviews()

                let groupName = self.specialSlots.first(where: { $0.id == capturedTarget.groupId })?.name ?? ""
                self.showFloatingNotice(FloatingNotice(
                    title: "已自动存储 → 槽位 \(capturedTarget.slot)",
                    subtitle: groupName.isEmpty ? "" : "组「\(groupName)」",
                    iconName: "tray.and.arrow.down.fill",
                    kind: .success
                ))
            }
        }
    }

    /// 拨杆2「自动粘贴」入口（Cmd+1 且 autoPasteEnabled）：
    /// 从读游标位置找下一个非空槽 → 放入系统剪贴板 → 发出 Cmd+V → 推进读游标（跨组/跨页由拨杆3决定）。
    func autoPasteFromHotkey(_ slot: Int) {
        let manager = AutoPasteManager(
            pages: pages,
            groups: specialSlots,
            slotCount: config.slots,
            isNonEmpty: { [weak self] addr in
                guard let self = self else { return false }
                // CS-2 (v2.10.30): 本轮自动粘贴已粘过的连线链成员视为空槽跳过，避免非连续链重复粘贴。
                if self.pastedChainMembersByGroup[addr.groupId]?.contains(addr.slot) == true { return false }
                // PERF: cheap FS-shape probe instead of a full-content read.
                return !self.specialStorage.isEmpty(addr.slot, in: addr.groupId)
            }
        )

        let cursor = validatedCursor(specialStorage.autoPasteCursor())
        let autoAdvance = AutoModeState.shared.autoAdvanceEnabled
        let activeGroupId = currentSpecialSlotId

        // v2.10.19: 自动粘贴游标锁定「当前激活组」，与「自动切换」开关解耦。
        // 此前 autoAdvance=true 且无游标时会走 firstNonEmptySlot()（全局第一页第一组）重启，
        // 而 autoAdvance 状态还间接影响起点，导致：关掉自动切换后游标跑到第一个页面、忽略当前组。
        // 新语义：无论自动切换开/关，起点与轮转范围都以「当前激活组」为基准。
        // - 游标不在当前激活组（切组 / 跨进程改动）→ 视为「在当前组从头开始」，绝不回退全局。
        let cursorInActiveGroup: SlotAddress? = (cursor?.groupId == activeGroupId) ? cursor : nil

        let target: SlotAddress?
        if cursorInActiveGroup == nil {
            // 全新起点：只取「当前激活组」的第一个非空槽（组内域，cursor=nil）。不跨组、不跳全局。
            // 整组为空时返回 nil，走下方「组为空」提示分支。
            target = manager.findNextNonEmptySlot(
                from: nil,
                startGroupId: activeGroupId,
                autoAdvance: false
            )
        } else {
            // 组内推进；autoAdvance 决定「组内粘完后」是否跨组继续（ON 跨组，OFF 组内循环）。
            target = manager.findNextNonEmptySlot(
                from: cursorInActiveGroup,
                startGroupId: activeGroupId,
                autoAdvance: autoAdvance
            )
        }

        guard let target = target else {
            if cursorInActiveGroup == nil {
                // 当前激活组整组为空：明确提示，不静默跳过、不自动切到其他组（无论自动切换开/关）。
                let name = specialSlots.first(where: { $0.id == activeGroupId })?.name ?? "当前组"
                showFloatingNotice(FloatingNotice(
                    title: "「\(name)」没有可粘贴的内容",
                    subtitle: "该组所有槽位均为空，已停止（不会跳到其他组）",
                    iconName: "exclamationmark.triangle.fill",
                    kind: .warning
                ))
                return
            }
            // 自动切换 ON 且已线性推进到全局末尾（后续再无非空组）：重置读游标并提示，不循环卡死。
            try? specialStorage.resetAutoPasteCursor()
            pastedChainMembersByGroup.removeAll() // CS-2 (v2.10.30): 读游标重置=开启新一轮，清空连线链已粘记录
            recomputeAutoPreviews()
            showFloatingNotice(FloatingNotice(
                title: "所有槽位已粘贴完毕",
                subtitle: "读游标已重置，可再次从头开始",
                iconName: "checkmark.circle.fill",
                kind: .success
            ))
            return
        }

        // v2.10.3 (P2): 在推进读游标之前先确认辅助功能权限——否则 pasteSlot 会直接 return，
        // 游标却已前移，导致「粘贴没发生但游标跳过了一个槽位」。
        guard AXIsProcessTrusted() else {
            promptAccessibilityPermissionIfNeeded()
            return
        }

        // 切到目标组，保证 pasteSlot 的 stale-guard（currentSpecialSlotId == activeId）通过。
        if currentSpecialSlotId != target.groupId {
            switchSpecialSlot(id: target.groupId)
        }

        // P2-4 (v2.10.5): 读游标推进改到「粘贴已提交（Cmd+V 已发出 / 附件链已完成）」之后再执行。
        // 此前是先推进游标再调 pasteSlot；若用户在异步 Cmd+V 触发前手动切组，pasteSlot 的
        // stale-guard 会中止粘贴，但游标已前移——导致跳过一个未粘贴的槽位。改用 onCommitted
        // 回调后，只有真正提交粘贴才推进；中止路径不回调，游标保持原位。
        //
        // P1-1 (v2.10.6): 若 target.slot 是一条连线链的链首，pasteSlot 会把整条链依次粘贴，
        // 但旧实现只把游标推进到链首本身，链内后续成员下次触发会被重复粘贴。onCommitted 现在
        // 回传「实际应推进到的槽位」（连线链时为链内最大 slot，可跳过全部成员），据此推进游标。
        pasteSlot(target.slot, suppressAutoAdvance: true) { [weak self] committedSlot in
            guard let self = self else { return }
            try? self.specialStorage.advanceAutoPasteCursor(to: SpecialSlotCursor(groupId: target.groupId, slot: committedSlot))
            self.recomputeAutoPreviews()
        }
    }

    // MARK: - v2.10.1 游标回退 / 重置 / 可视化

    /// 重算「下一次触发的落点」预览（写游标 = 下一个空槽；读游标 = 下一个非空槽），
    /// 用于槽位格子上的绿色 / 蓝色角标。跟随游标推进 / 回退 / 重置、内容变化、拨杆切换调用。
    ///
    /// v2.10.79 (改动B 副作用后台化): 此前整段在主线程同步执行——findNextEmptySlot /
    /// findNextNonEmptySlot 会对 specialStorage.isEmpty 做跨页/跨组的大量 FS-shape 探测（自动切换
    /// 开启时尤甚），把「拨动开关 / 切组」那一帧卡住。现改为：
    ///   1) 在主线程同步快照所有主线程态（pages / specialSlots / slotCount / 当前组 / 两个游标 /
    ///      连线链已粘记录），避免后台线程直接读 @Published 造成数据竞争；
    ///   2) 把纯值遍历 + 磁盘探测放到后台 userInitiated 队列执行（isEmpty 探针内部用 queue.sync
    ///      保护缓存 + 撕裂读回退，可安全跨线程调用）；
    ///   3) 回主线程，用 autoPreviewGeneration 令牌校验未被更晚的重算取代后，才提交预览角标，
    ///      保证绿/蓝角标最终正确、不显示陈旧值。
    func recomputeAutoPreviews() {
        // 步骤 1：主线程快照（本方法所有调用点均在主线程）。
        let autoAdvance = AutoModeState.shared.autoAdvanceEnabled
        let pagesSnapshot = pages
        let groupsSnapshot = specialSlots
        let slotCount = config.slots
        let activeGroupId = currentSpecialSlotId
        let storeCursor = validatedCursor(specialStorage.autoStoreCursor())
        let pasteCursor = validatedCursor(specialStorage.autoPasteCursor())
        let pastedChainSnapshot = pastedChainMembersByGroup

        // v2.10.19: 预览角标须与 autoPasteFromHotkey 一致——起点与轮转范围锁定「当前激活组」，
        // 与自动切换开关解耦。游标不在当前组则视为「当前组从头开始」，不回退全局第一页。
        let pasteCursorInActiveGroup: SlotAddress? =
            (pasteCursor?.groupId == activeGroupId) ? pasteCursor : nil

        // 令牌自增并捕获本次代次。
        autoPreviewGeneration &+= 1
        let token = autoPreviewGeneration

        // 步骤 2：磁盘扫描挪到后台执行。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }

            let storeManager = AutoStoreManager(
                pages: pagesSnapshot,
                groups: groupsSnapshot,
                slotCount: slotCount,
                isEmpty: { addr in
                    // PERF: cheap FS-shape probe instead of loading full slot content just
                    // to check emptiness (this runs on every switch and can scan across
                    // groups/pages when 自动切换 is on). 探针内部线程安全，可后台调用。
                    self.specialStorage.isEmpty(addr.slot, in: addr.groupId)
                }
            )
            let newStorePreview = storeManager.findNextEmptySlot(
                from: storeCursor,
                startGroupId: activeGroupId,
                autoAdvance: autoAdvance
            )

            let pasteManager = AutoPasteManager(
                pages: pagesSnapshot,
                groups: groupsSnapshot,
                slotCount: slotCount,
                isNonEmpty: { addr in
                    // CS-2 (v2.10.30): 预览与实际自动粘贴一致——已粘过的连线链成员视为空槽跳过。
                    // 用主线程快照的 pastedChainSnapshot，避免后台读 self.pastedChainMembersByGroup。
                    if pastedChainSnapshot[addr.groupId]?.contains(addr.slot) == true { return false }
                    // PERF: cheap FS-shape probe instead of a full-content read.
                    return !self.specialStorage.isEmpty(addr.slot, in: addr.groupId)
                }
            )
            let newPastePreview: SlotAddress?
            if pasteCursorInActiveGroup == nil {
                newPastePreview = pasteManager.findNextNonEmptySlot(
                    from: nil,
                    startGroupId: activeGroupId,
                    autoAdvance: false
                )
            } else {
                newPastePreview = pasteManager.findNextNonEmptySlot(
                    from: pasteCursorInActiveGroup,
                    startGroupId: activeGroupId,
                    autoAdvance: autoAdvance
                )
            }

            // 步骤 3：回主线程，令牌校验后提交。
            DispatchQueue.main.async {
                // 期间若又发起新的重算（更高代次），本次结果作废，避免角标闪回陈旧值。
                guard token == self.autoPreviewGeneration else { return }
                self.autoStorePreview = newStorePreview
                self.autoPastePreview = newPastePreview
            }
        }
    }

    /// 在「当前激活组」内，找到严格位于 `beforeSlot` 之前、且满足 `matches` 的最后一个槽位序号。
    /// 找不到返回 nil。`beforeSlot <= 1` 时直接返回 nil（已在开头，无可回退）。
    /// v2.10.59: 支持「撤回」按钮连续点击，逐个槽位往回退，而非仅依赖深度 1 的 prev 历史。
    private func previousMatchingSlot(before beforeSlot: Int,
                                      in groupId: String,
                                      matches: (Int) -> Bool) -> Int? {
        guard beforeSlot > 1 else { return nil }
        for s in stride(from: beforeSlot - 1, through: 1, by: -1) where matches(s) {
            return s
        }
        return nil
    }

    /// 写游标回退一步（撤销最近一次自动存储的推进），并刷新预览角标。
    /// v2.10.61: 回退到 prev-history 单步语义。写游标指向「刚写入的（非空）槽位」，
    /// 与读游标（指向待粘的非空槽、可逐个往回退）语义不同——写游标做连续「找上一个空槽」
    /// 回退没有意义（前面的槽位都已填充），v2.10.60 的连续版会直接跳到开头，是回归。
    func autoStoreCursorGoBack() {
        _ = try? specialStorage.goBackAutoStoreCursor()
        recomputeAutoPreviews()
        showFloatingNotice(FloatingNotice(
            title: "写游标已回退",
            subtitle: "下一次 Opt+1 从上一个位置重新计算",
            iconName: "arrow.uturn.backward",
            kind: .info
        ))
    }

    /// 写游标重置到初始（从第一个空槽重新开始），并刷新预览角标。
    func autoStoreCursorReset() {
        try? specialStorage.resetAutoStoreCursor()
        recomputeAutoPreviews()
        showFloatingNotice(FloatingNotice(
            title: "写游标已重置",
            subtitle: "下一次 Opt+1 从第一个空槽重新开始",
            iconName: "backward.end",
            kind: .info
        ))
    }

    /// 读游标回退一步（撤销最近一次自动粘贴的推进），并刷新预览角标。
    /// v2.10.59: 可连续点击，在当前组内逐个非空槽往回退，直到回退到开头（游标清空）。
    func autoPasteCursorGoBack() {
        let groupId = currentSpecialSlotId
        let cursor = specialStorage.autoPasteCursor()
        // 游标不在当前激活组（切组 / 跨进程改动）视为「已在开头」，无可回退。
        let currentSlot: Int = (cursor?.groupId == groupId) ? (cursor?.slot ?? 0) : 0
        guard currentSlot > 0 else {
            showFloatingNotice(FloatingNotice(
                title: "已在开头",
                subtitle: "读游标已在起点，无法再回退",
                iconName: "arrow.uturn.backward",
                kind: .warning
            ))
            return
        }
        // 找当前槽之前的上一个非空槽（自动粘贴读取的是非空槽）。找不到 → 回退到开头（游标清空）。
        let target = previousMatchingSlot(before: currentSlot, in: groupId) { slot in
            !self.specialStorage.isEmpty(slot, in: groupId)
        }
        let newCursor = target.map { SpecialSlotCursor(groupId: groupId, slot: $0) }
        try? specialStorage.setAutoPasteCursor(newCursor)
        // 回退时只重置「回退目标及其之后」的已粘记录，让这些槽位重新可被粘贴/预览；
        // 保留回退点之前的其它独立连线链记录，避免组内多链场景误清导致重复粘贴。
        let clearFrom = target ?? 0
        if var members = pastedChainMembersByGroup[groupId] {
            members = members.filter { $0 < clearFrom }
            pastedChainMembersByGroup[groupId] = members.isEmpty ? nil : members
        }
        recomputeAutoPreviews()
        showFloatingNotice(FloatingNotice(
            title: newCursor == nil ? "读游标已回到开头" : "读游标已回退",
            subtitle: newCursor == nil ? "下一次 Cmd+1 从当前组第一个非空槽重新开始" : "下一次 Cmd+1 从上一个位置重新计算",
            iconName: "arrow.uturn.backward",
            kind: .info
        ))
    }

    /// 读游标重置到当前激活组的第一个非空槽（与切组时的自动行为一致），并刷新预览角标。
    func autoPasteCursorReset() {
        try? specialStorage.resetAutoPasteCursor()
        pastedChainMembersByGroup.removeAll() // CS-2 (v2.10.30): 读游标重置=开启新一轮，清空连线链已粘记录
        recomputeAutoPreviews()
        showFloatingNotice(FloatingNotice(
            title: "读游标已重置",
            subtitle: "下一次 Cmd+1 从当前组第一个非空槽重新开始",
            iconName: "backward.end",
            kind: .info
        ))
    }

    private func performAutoAdvance(afterPasting slot: Int, in specialSlotId: String) {
        guard isAutoAdvanceEnabled else { return }
        guard let last = lastNonEmptySlot(in: specialSlotId), slot == last else { return }
        guard let targetId = autoAdvanceTargetGroupId(from: specialSlotId) else {
            NSLog("[ClipSlots] autoAdvance: reached last group of last page, staying put")
            return
        }

        // v2.9.33: guard against the user having manually switched groups already.
        guard currentSpecialSlotId == specialSlotId
                || activeHotkeySpecialSlotId == specialSlotId else {
            NSLog("[ClipSlots] autoAdvance: group changed before advance fired, skipping")
            return
        }

        // Resolve whether this advance crosses a page boundary, and the display names,
        // BEFORE switching so we can craft the right toast message.
        let fromPageId = specialSlots.first(where: { $0.id == specialSlotId })?.pageId
        let targetGroup = specialSlots.first(where: { $0.id == targetId })
        let targetGroupName = targetGroup?.name ?? "下一组"
        let crossedPage = targetGroup?.pageId != nil && targetGroup?.pageId != fromPageId
        let targetPageName = pages.first(where: { $0.id == targetGroup?.pageId })?.name ?? "下一页"

        NSLog("[ClipSlots] autoAdvance: slot=\(slot) is last non-empty in \(specialSlotId), advancing to \(targetId) immediately")

        self.switchSpecialSlot(id: targetId)

        // v2.9.33: override the generic "已切换至" toast from switchSpecialSlot with a
        // dedicated auto-advance message that stays ~1.5s.
        let message = crossedPage
            ? "已跳转到下一页 · \(targetPageName)"
            : "已切换到「\(targetGroupName)」"
        showToast(message, duration: 1.5)
    }

    // MARK: - Delete Special Slot with Confirmation

    func deleteSpecialSlotWithConfirmation(id: String) {
        guard let target = specialSlots.first(where: { $0.id == id }) else { return }

        if specialSlotSettings.confirmBeforeDeleteSpecialSlot {
            let alert = NSAlert()
            alert.messageText = "删除槽位组？"
            alert.informativeText = "将删除槽位组「\(target.name)」及其全部槽位内容。此操作会移动到回收目录。"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "删除")
            alert.addButton(withTitle: "取消")

            let checkbox = NSButton(checkboxWithTitle: "不再提醒", target: nil, action: nil)
            alert.accessoryView = checkbox

            let response = alert.runModal()
            guard response == .alertFirstButtonReturn else { return }

            if checkbox.state == .on {
                do {
                    try specialStorage.updateSettings { $0.confirmBeforeDeleteSpecialSlot = false }
                    specialSlotSettings.confirmBeforeDeleteSpecialSlot = false
                } catch {
                    NSLog("[ClipSlots] update confirmBeforeDeleteSpecialSlot failed: \(ApplicationDiagnostics.error(error))")
                }
            }
        }

        deleteSpecialSlot(id: id)
    }

    // MARK: - Clear All Slots

    // MARK: - v2.7.26 Undo Clear

    // UNDO-1 (v2.10.95): 单步撤销升级为「每组最近 10 步」的撤销栈（Cmd+Z）。
    // 栈结构与不变量在 ClipSlotsKit.SlotUndoStack（纯逻辑、有 smoke 测试覆盖）；此处只负责
    //   ① 在破坏性/覆盖性写入前抓整组快照；② 撤销时把快照整组回写并落盘 + 刷新缩略图。
    // 快照是【整组 10 个槽位】的全量状态，所以「清空整组」撤销后内容全部返回（需求原话：
    // 「清空槽位算一次，撤销的话可以全部返回的」）。
    private var undoStack = SlotUndoStack()

    /// UNDO-2 (v2.10.96): 重做栈（Cmd+Shift+Z）。撤销时把「撤销前的状态」压进这里，
    /// 于是撤销过头可以再往前恢复。任何**新的**槽位改动会清掉当前组的重做栈——撤销后又
    /// 编辑就等于开了新的时间线，旧的重做分支必须作废（与所有编辑器一致）。
    private var redoStack = SlotUndoStack()

    /// 撤销栈持久化位置（沿用 .undo 目录，与槽位数据同生命周期）。
    private var undoStackURL: URL { ClipSlotsPaths.undoStackFile }

    /// 重做栈持久化位置。
    private var redoStackURL: URL { ClipSlotsPaths.redoStackFile }

    /// v2.9.5 时代的单快照文件，仅用于一次性迁移（读完即删）。
    private var legacyUndoSnapshotURL: URL {
        ClipSlotsPaths.specialSlots.appendingPathComponent(".undo/clear_snapshot.json")
    }

    private struct PersistedHistory: Codable {
        var undo: SlotUndoStack
        var redo: SlotUndoStack

        mutating func fitMediaBudget() throws {
            let archive = SlotUndoMediaArchive.shared
            while try archive.exceedsBudget(referencedIDs: Set((undo.entries + redo.entries).compactMap(\.mediaArchiveID))) {
                // A redo stack is appended in traversal order, just like undo.
                // Discard the farthest step first; never leave a hole in a chain.
                if let oldest = redo.entries.first,
                   undo.entries.first.map({ $0.capturedAt > oldest.capturedAt }) ?? true {
                    redo.removeOldest()
                } else {
                    guard undo.removeOldest() != nil else { throw AgentCanvasError.writeFailed }
                }
            }
        }
    }
    private var historyURL: URL { ClipSlotsPaths.undoDir.appendingPathComponent("history.json") }

    private func persistUndoStack() { _ = persistHistory() }
    private func persistRedoStack() { _ = persistHistory() }

    /// Media is already externalized. A single small atomic JSON commits both
    /// stacks so a restart cannot observe half of an undo/redo transition.
    @discardableResult private func persistHistory(commitCanonical: Bool = true) -> Bool {
        let history = PersistedHistory(undo: undoStack, redo: redoStack)
        let url = historyURL
        return undoPersistQueue.sync {
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if commitCanonical { try JSONEncoder().encode(history).write(to: url, options: .atomic) }
            } catch {
                NSLog("[ClipSlots] persist history failed: \(ApplicationDiagnostics.error(error))")
                return false
            }
            do {
                // Keep compatibility files for older tools. The pair above is
                // authoritative; GC only runs after all writes succeed.
                try JSONEncoder().encode(history.undo).write(to: undoStackURL, options: .atomic)
                try JSONEncoder().encode(history.redo).write(to: redoStackURL, options: .atomic)
                let ids = Set((history.undo.entries + history.redo.entries).compactMap(\.mediaArchiveID))
                try SlotUndoMediaArchive.shared.prune(referencedIDs: ids)
                return true
            } catch {
                // Canonical history is already durable (or committed with the
                // undo transaction). A stale mirror/failed GC cannot roll it back.
                NSLog("[ClipSlots] history mirror or cleanup deferred: \(ApplicationDiagnostics.error(error))")
                return true
            }
        }
    }

    /// 启动时恢复撤销栈，使「最近若干步」跨重启仍可撤销（沿用 v2.9.5 Feature #3 的契约）。
    private func loadPersistedUndoSnapshot() {
        let history = (try? Data(contentsOf: historyURL)).flatMap {
            try? JSONDecoder().decode(PersistedHistory.self, from: $0)
        }
        if let history {
            undoStack = history.undo
            redoStack = history.redo
        } else if let data = try? Data(contentsOf: undoStackURL),
           let stack = try? JSONDecoder().decode(SlotUndoStack.self, from: data) {
            undoStack = stack
            NSLog("[ClipSlots] restored undo stack: \(stack.entries.count) entr(ies)")
        } else if let data = try? Data(contentsOf: legacyUndoSnapshotURL),
                  let legacy = try? JSONDecoder().decode(LegacyUndoSnapshot.self, from: data) {
            // 老版本（≤v2.10.94）的单快照文件：迁移成栈里的一步，然后删掉旧文件。
            undoStack.push(SlotUndoSnapshot(slots: legacy.slots,
                                            labels: legacy.labels,
                                            title: legacy.title,
                                            groupId: legacy.specialSlotId))
            try? FileManager.default.removeItem(at: legacyUndoSnapshotURL)
            persistUndoStack()
            NSLog("[ClipSlots] migrated legacy undo snapshot: \(legacy.title)")
        }
        if history == nil, let data = try? Data(contentsOf: redoStackURL),
           let stack = try? JSONDecoder().decode(SlotUndoStack.self, from: data) {
            redoStack = stack
            NSLog("[ClipSlots] restored redo stack: \(stack.entries.count) entr(ies)")
        }
        // UNDO-3 (v2.10.97): config.toml 里的「撤销步数」是唯一真源——落盘 JSON 里带的旧上限
        // 不算数（用户可能在上次运行后改过设置）。这里统一按当前配置截断一次。
        applyUndoStepsLimit(config.undoSteps, persistIfTrimmed: true)
    }

    /// UNDO-3 (v2.10.97): 把配置里的撤销步数上限落到两条栈上，超出部分立即截断并落盘。
    /// 「改完设置后新操作按新上限截断，已有超出部分也截断」——需求原话。
    func applyUndoStepsLimit(_ steps: Int, persistIfTrimmed: Bool) {
        let dropped = undoStack.applyLimit(steps) + redoStack.applyLimit(steps)
        if dropped > 0 {
            NSLog("[ClipSlots] undo limit -> \(SlotUndoStack.clampLimit(steps)); trimmed \(dropped) entr(ies)")
            if persistIfTrimmed {
                persistUndoStack()
                persistRedoStack()
            }
        }
    }

    /// ≤v2.10.94 的单快照磁盘格式，仅用于迁移解码。
    private struct LegacyUndoSnapshot: Codable {
        let slots: [Int: SlotContent]
        let labels: [Int: String]
        let title: String
        let specialSlotId: String
    }

    /// Capture only what the pending operation can replace. Explicit nil is
    /// reserved for operations that really change the whole group.
    private func captureUndoSnapshot(title: String, affectedSlots: [Int]?, preservesAttachments: Bool = false) -> Bool {
        do {
            let snapshot = try makeStateSnapshot(title: title, affectedSlots: affectedSlots,
                                                 preservesAttachments: preservesAttachments)
            let previousUndo = undoStack, previousRedo = redoStack
            defer { SlotUndoMediaArchive.shared.releasePending(snapshot.mediaArchiveID) }
            var next = PersistedHistory(undo: undoStack, redo: redoStack)
            next.undo.push(snapshot)
            next.redo.removeAll(forGroup: snapshot.groupId)
            try next.fitMediaBudget()
            undoStack = next.undo
            redoStack = next.redo
            guard persistHistory() else {
                undoStack = previousUndo
                redoStack = previousRedo
                throw AgentOperationError("撤销记录保存失败，本次操作未执行。")
            }
            return true
        } catch {
            transientUI.showToast("未执行改动：\(error.localizedDescription)", duration: 4)
            return false
        }
    }

    private func makeStateSnapshot(title: String, affectedSlots: [Int]?, thumbnailOnly: Bool = false,
                                   preservesAttachments: Bool = false) throws -> SlotUndoSnapshot {
        let group = currentSpecialSlotId
        let scope = affectedSlots ?? Array(1...config.slots)
        let storage = canvasStorage(groupId: group)
        return try slotWriteQueue.sync {
            try StorageLock.shared.withLock(timeout: 0.15) {
                guard !StorageLock.shared.isDegraded else { throw AgentCanvasError.busy }
                var captured: [Int: SlotContent] = [:], capturedLabels: [Int: String] = [:]
                for slot in scope {
                    guard var authoritative = storage.getOrUnknown(slot, in: group) else {
                        throw AgentCanvasError.busy
                    }
                    if thumbnailOnly {
                        var cover = SlotContent()
                        cover.contentId = authoritative.manualThumbnailId ?? ""
                        cover.updatedAt = 0
                        cover.manualThumbnailId = authoritative.manualThumbnailId
                        captured[slot] = cover
                    } else {
                        if preservesAttachments { authoritative.attachments = [] }
                        captured[slot] = authoritative
                        capturedLabels[slot] = storage.getLabel(slot, in: group)
                    }
                }
                let snapshot = SlotUndoSnapshot(slots: captured, labels: capturedLabels,
                    title: title, groupId: group, affectedSlots: affectedSlots,
                    thumbnailOnly: thumbnailOnly ? true : nil,
                    preservesAttachments: preservesAttachments ? true : nil)
                return try SlotUndoMediaArchive.shared.seal(snapshot, storageRoot: storage.storageRoot,
                                                           replacingHistory: true)
            }
        }
    }

    /// 当前组还可撤销 / 重做几步（供 UI / 日志使用）。
    var undoStepsAvailableForCurrentGroup: Int { undoStack.count(forGroup: currentSpecialSlotId) }
    var redoStepsAvailableForCurrentGroup: Int { redoStack.count(forGroup: currentSpecialSlotId) }

    /// 把一份快照整组回写到磁盘 + 内存（撤销与重做共用）。
    private func applyStateSnapshot(_ snapshot: SlotUndoSnapshot, activeId: String, historyData: Data? = nil) throws {
        guard snapshot.groupId == activeId, flushCanvasTextDocuments() else { throw AgentCanvasError.conflict }
        suppressWatcher()             // v2.9.4 (#2): 自写，不要触发 watcher 反向 reload
        cancelPendingClipboardRestore()
        var normalized = snapshot
        if snapshot.affectedSlots == nil && snapshot.mediaArchiveID == nil {
            for slot in 1...config.slots where normalized.slots[slot] == nil {
                normalized.slots[slot] = SlotContent()
            }
        }
        let restored = try slotWriteQueue.sync {
            try canvasStorage(groupId: activeId).restoreUndoSnapshot(normalized, historyData: historyData)
        }
        for (slot, content) in restored {
            slots[slot] = content
            if snapshot.thumbnailOnly != true {
                if let label = snapshot.labels[slot], !label.isEmpty { labels[slot] = label }
                else { labels.removeValue(forKey: slot) }
            }
            if let document = canvasTextDocuments["\(activeId)#\(slot)"], !document.isDirty {
                document.refreshFromStorage(content)
            }
        }
        ThumbnailProvider.shared.invalidateSpecialSlot(specialSlotId: activeId)
        loadedSpecialSlotId = activeId
        refreshTrigger = UUID()
        bumpCanvasSlotRevision()
        recomputeAutoPreviews()       // 游标角标随内容还原重算
    }

    func undoLastClearIfPossible() {
        let activeId = currentSpecialSlotId
        guard undoStack.canUndo(forGroup: activeId) else {
            let subtitle = undoStack.isEmpty ? "最近没有可撤销的槽位改动" : "当前分组没有可撤销记录（请切回原分组）"
            showFloatingNotice(FloatingNotice(title: "没有可撤销操作", subtitle: subtitle, iconName: "arrow.uturn.backward", kind: .warning))
            return
        }
        // v2.8.7 (D) 的不变量保留：快照只回写到它被抓取的那个组（popLatest 按组取），
        // 绝不把 A 组的历史写进当前激活的 B 组。
        guard let snapshot = undoStack.latest(forGroup: activeId) else { return }
        guard exchangeHistory(snapshot, undo: true) else { return }

        let remaining = undoStack.count(forGroup: activeId)
        NSLog("[ClipSlots] UNDO specialSlot=\(activeId) title=\(snapshot.title) remaining=\(remaining)")
        showFloatingNotice(FloatingNotice(
            title: "已撤销",
            subtitle: remaining > 0 ? "\(snapshot.title)（还可撤销 \(remaining) 步）" : "\(snapshot.title)（Cmd+Shift+Z 可重做）",
            iconName: "arrow.uturn.backward.circle.fill",
            kind: .success))
    }

    /// UNDO-2 (v2.10.96): 重做（Cmd+Shift+Z）——把最近一次被撤销掉的改动重新应用回来。
    /// 与撤销完全对称：弹出当前组最新一条重做记录，同时把「重做前的状态」压回撤销栈，
    /// 于是 Cmd+Z / Cmd+Shift+Z 可以来回走。
    func redoLastUndoIfPossible() {
        let activeId = currentSpecialSlotId
        guard redoStack.canUndo(forGroup: activeId) else {
            let subtitle = redoStack.isEmpty ? "没有被撤销的改动可以恢复" : "当前分组没有可重做记录（请切回原分组）"
            showFloatingNotice(FloatingNotice(title: "没有可重做操作", subtitle: subtitle, iconName: "arrow.uturn.forward", kind: .warning))
            return
        }
        guard let snapshot = redoStack.latest(forGroup: activeId) else { return }
        guard exchangeHistory(snapshot, undo: false) else { return }

        let remaining = redoStack.count(forGroup: activeId)
        NSLog("[ClipSlots] REDO specialSlot=\(activeId) title=\(snapshot.title) remaining=\(remaining)")
        showFloatingNotice(FloatingNotice(
            title: "已重做",
            subtitle: remaining > 0 ? "\(snapshot.title)（还可重做 \(remaining) 步）" : snapshot.title,
            iconName: "arrow.uturn.forward.circle.fill",
            kind: .success))
    }

    /// Peek first; failed verification/write never consumes the user's history.
    private func exchangeHistory(_ snapshot: SlotUndoSnapshot, undo: Bool) -> Bool {
        var current: SlotUndoSnapshot?
        do {
            guard flushCanvasTextDocuments() else { throw AgentCanvasError.conflict }
            if snapshot.labelsOnly == true {
                guard let affected = snapshot.affectedSlots, affected.count == 1, let slot = affected.first else {
                    throw AgentCanvasError.conflict
                }
                current = makeTitleSnapshot(slot: slot, groupID: snapshot.groupId, title: snapshot.title)
            } else {
                current = try makeStateSnapshot(title: snapshot.title, affectedSlots: snapshot.affectedSlots,
                                                thumbnailOnly: snapshot.thumbnailOnly == true,
                                                preservesAttachments: snapshot.preservesAttachments == true)
            }
            var nextUndo = undoStack, nextRedo = redoStack
            if undo {
                _ = nextUndo.popLatest(forGroup: snapshot.groupId)
                nextRedo.push(current!)
            } else {
                _ = nextRedo.popLatest(forGroup: snapshot.groupId)
                nextUndo.push(current!)
            }
            var next = PersistedHistory(undo: nextUndo, redo: nextRedo)
            try next.fitMediaBudget()
            let historyData = try JSONEncoder().encode(next)
            try applyStateSnapshot(snapshot, activeId: currentSpecialSlotId, historyData: historyData)
            undoStack = next.undo
            redoStack = next.redo
            SlotUndoMediaArchive.shared.releasePending(current?.mediaArchiveID)
            if !persistHistory(commitCanonical: false) {
                transientUI.showToast("内容与撤销记录已恢复，旧格式历史副本暂未同步。", duration: 5)
            }
            return true
        } catch {
            SlotUndoMediaArchive.shared.releasePending(current?.mediaArchiveID)
            _ = persistHistory()
            showFloatingNotice(FloatingNotice(title: undo ? "撤销未执行" : "重做未执行",
                subtitle: "当前内容与历史记录已保留。\(error.localizedDescription)",
                iconName: "exclamationmark.triangle.fill", kind: .warning))
            return false
        }
    }

    private func persistCurrentSpecialSlotData(only targetSlot: Int? = nil) {
        guard flushCanvasTextDocuments() else { return }
        suppressWatcher() // v2.9.4 (#2): our own write — don't let it trigger a reload
        let activeId = currentSpecialSlotId
        // MT-1 (v2.10.30): 逐槽写盘（每次 set/setLabel 需拿跨进程写锁，锁竞争时最长各阻塞 ~5s）此前直接
        // 跑在主线程，拖拽导入 / 文本编辑等会卡住 UI。改为：在主线程先固定 slots/labels 的不可变快照，再把
        // 实际磁盘写入整体挪到后台队列。in-memory 的 slots/labels 变更已由各调用方在主线程完成（UI 立即
        // 更新），此处仅做持久化；写入成功与否不驱动任何后续 UI（与原同步实现一致，均忽略返回值）。
        // A single-slot edit must not replay stale neighbors over a file import
        // that committed while its main-thread completion was still pending.
        let slotsSnapshot = slots.filter { targetSlot == nil || $0.key == targetSlot }
        let labelsSnapshot = labels.filter { targetSlot == nil || $0.key == targetSlot }
        slotWriteQueue.async { [weak self] in  // P1-1 (v2.10.35): 串行写队列，防并发错序覆盖
            guard let self = self else { return }
            for (slot, content) in slotsSnapshot {
                self.specialStorage.set(slot, content: content, in: activeId)
            }
            for (slot, label) in labelsSnapshot {
                self.specialStorage.setLabel(slot, label: label, in: activeId)
            }
        }
    }

    // MARK: - v2.7.33 HTML Source Preservation
    // public.html copied from Feishu/Lark is rich HTML. Previous versions stored
    // only '[HTML]' preview + extracted plain text, so preview/edit could never
    // render the original button/chip UI again. Store original HTML separately.
    func saveHTMLToSlot(_ slot: Int, html: String, plainText: String? = nil) {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var content = SlotContent(text: plainText?.isEmpty == false ? plainText! : html)
        content.htmlSource = html
        // v2.7.74: preserve existing attachments when updating slot content.
        // v2.8.7 (A): read via contentForSlot so disk-backed attachments survive a cache miss.
        // P1-01 (v2.10.45): read via the UNKNOWN-aware accessor. When the authoritative disk
        // state is genuinely UNKNOWN (cross-process lock busy AND never cached), ABORT — copying
        // an empty placeholder's attachments would blank them and let the atomic swap drop the
        // externalized attachments/ bytes permanently.
        guard let existing = contentForSlotOrUnknown(slot) else {
            NSLog("[ClipSlots] saveHTMLToSlot slot=\(slot): storage state UNKNOWN (lock busy), aborting write to avoid dropping attachments")
            showFloatingNotice(FloatingNotice(title: "存储繁忙", subtitle: "槽位 \(slot) 暂不可写，请稍后重试", iconName: "exclamationmark.triangle.fill", kind: .warning))
            return
        }
        content.attachments = existing.attachments
        guard captureUndoSnapshot(title: "保存 HTML 到槽位 \(slot)", affectedSlots: [slot], preservesAttachments: true) else { return }
        slots[slot] = content
        persistCurrentSpecialSlotData(only: slot)
        refreshTrigger = UUID()
        showFloatingNotice(FloatingNotice(title: "已保存 HTML", subtitle: "槽位 \(slot)", iconName: "doc.richtext", kind: .success))
    }

    func updateHTMLSlot(_ slot: Int, html: String) {
        var content = slots[slot] ?? SlotContent(text: html)
        content.htmlSource = html
        // v2.8.0 (P1-1): explicitly carry over existing attachments so editing the
        // HTML source of a slot never silently drops its attachments.
        // v2.8.7 (A): read via contentForSlot so disk-backed attachments survive a cache miss.
        // P1-01 (v2.10.45): UNKNOWN-aware read + abort-on-unknown (see saveHTMLToSlot).
        guard let existing = contentForSlotOrUnknown(slot) else {
            NSLog("[ClipSlots] updateHTMLSlot slot=\(slot): storage state UNKNOWN (lock busy), aborting write to avoid dropping attachments")
            showFloatingNotice(FloatingNotice(title: "存储繁忙", subtitle: "槽位 \(slot) 暂不可写，请稍后重试", iconName: "exclamationmark.triangle.fill", kind: .warning))
            return
        }
        content.attachments = existing.attachments
        // P1-2 (v2.10.53): 复用了旧 SlotContent（仅改 htmlSource / attachments）却不刷新身份字段，会破坏
        // v2.10.52 增量 diff（slotsSnapshotEqual 以 contentId+updatedAt 判等）依赖的「内容变则 id/时间戳变」
        // 不变量：跨进程/多实例下别的实例改了本槽 html，本进程 reloadAllAsync 读到新磁盘态但 id/时间戳未变，
        // 被判等价 → 跳过 slots 赋值 → 网格/预览/附件停留旧态，且 slotsContentSignature 陈旧使搜索计数不更新。
        // 修法：改内容后统一刷新身份字段，恢复不变量（同步跨进程 + 搜索计数）。
        content.contentId = UUID().uuidString
        content.updatedAt = Date().timeIntervalSince1970
        guard captureUndoSnapshot(title: "编辑槽位 \(slot) HTML", affectedSlots: [slot], preservesAttachments: true) else { return }
        slots[slot] = content
        persistCurrentSpecialSlotData(only: slot)
        refreshTrigger = UUID()
    }

    // MARK: - v2.7.27 Text Edit / Drag File Import

    func updateTextSlot(_ slot: Int, text: String) {
        let data = text.data(using: .utf8) ?? Data()
        let item = PasteboardItem(type: "public.utf8-plain-text", data: data)
        var content = SlotContent()
        content.items = [[item]]
        content.timestamp = Date()
        // v2.7.74 BUGFIX: editing a slot's text used to build a fresh SlotContent()
        // and overwrite the whole record, silently dropping the slot's attachments.
        // Carry the existing attachments over so editing content keeps them.
        // v2.8.7 (A): read via contentForSlot so disk-backed attachments survive a cache miss.
        // P1-01 (v2.10.45): UNKNOWN-aware read + abort-on-unknown (see saveHTMLToSlot).
        guard let existing = contentForSlotOrUnknown(slot) else {
            NSLog("[ClipSlots] updateTextSlot slot=\(slot): storage state UNKNOWN (lock busy), aborting write to avoid dropping attachments")
            showFloatingNotice(FloatingNotice(title: "存储繁忙", subtitle: "槽位 \(slot) 暂不可写，请稍后重试", iconName: "exclamationmark.triangle.fill", kind: .warning))
            return
        }
        content.attachments = existing.attachments
        guard captureUndoSnapshot(title: "编辑槽位 \(slot) 文本", affectedSlots: [slot], preservesAttachments: true) else { return }
        slots[slot] = content
        persistCurrentSpecialSlotData(only: slot)
        showFloatingNotice(FloatingNotice(title: "已更新文本", subtitle: "槽位 \(slot)", iconName: "pencil.circle.fill", kind: .success))
    }

    // MARK: - 画布 ⇄ 槽位双向同步（v2.11.7 hotfix18）

    /// 画布内容读写的**存储路由**（v2.14.0）。
    ///
    /// 从 v2.14.0 起画布私有内容（`__unfiled__` / `__canvas__*`）不再住在用户的槽位库里，而是
    /// 独立的 `canvas/private_slots/`（见 `SpecialSlotStorage.canvasPrivate`）。画布侧的每一处
    /// 内容读写都必须经过这个路由，直接写 `specialStorage` 会把私有内容重新塞回槽位库索引 ——
    /// 那正是用户否掉 v2.13.0 的原因（「不占用槽位页面的任何页面和槽位组的形式」）。
    ///
    /// 普通组仍然原样落在 `specialStorage`：画布与编辑页看的是同一份槽位数据，这是 v2.11.7 起
    /// 「画布节点显示槽位本身而不是副本」的基础。
    func canvasStorage(groupId: String) -> SpecialSlotStorage {
        SpecialSlotStorage.storage(forGroupId: groupId)
    }

    /// Main-thread snapshot for async drag preparation; never falls back to disk.
    func canvasSlotHasUnsavedContent(groupId: String, slot: Int) -> Bool {
        if let draft = canvasTextDocuments["\(groupId)#\(slot)"], draft.isDirty, !draft.text.isEmpty {
            return true
        }
        return groupId == currentSpecialSlotId && loadedSpecialSlotId == groupId
            && slots[slot]?.isEmpty == false
    }

    /// 读一个**任意组**槽位的主体纯文本，供画布节点卡片实时展示。
    ///
    /// 画布上绑定了槽位的节点，显示的就是槽位数据本身，不是拖进来那一刻的副本 —— 所以每次求值都
    /// 从这里现取。当前组优先读内存里的 `slots`（编辑页刚改完还没落盘的那一瞬，盘上是旧值）；
    /// 其他组走 `SpecialSlotStorage`（它自带内容缓存，不是每次都碰盘）。
    func canvasSlotText(groupId: String, slot: Int) -> String? {
        if let draft = canvasTextDocuments["\(groupId)#\(slot)"], draft.isDirty {
            return draft.text
        }
        if groupId == currentSpecialSlotId {
            return contentForSlot(slot).plainText
        }
        return canvasStorage(groupId: groupId).get(slot, in: groupId).plainText
    }

    /// 读一个**任意组**槽位的 Label，供画布节点标题实时展示（用户在编辑页改了 Label，画布也要跟着改）。
    func canvasSlotLabel(groupId: String, slot: Int) -> String? {
        if groupId == currentSpecialSlotId {
            return labels[slot] ?? canvasStorage(groupId: groupId).getLabel(slot, in: groupId)
        }
        return canvasStorage(groupId: groupId).getLabel(slot, in: groupId)
    }

    /// 读一个**任意组**槽位的附件列表，供画布节点卡片展示缩略图 / 文件名（v2.11.7 hotfix19）。
    ///
    /// 用户反馈「在画布上看不到附件信息」：槽位的图片 / 文件全在 `SlotContent.attachments` 里，
    /// 而节点卡片此前只显示主体文本，于是一个"只有图片、没有文字"的槽位拖到画布上是一张空卡片。
    ///
    /// 取数口径与 `canvasSlotText` 完全一致（当前组读内存、其他组走 `SpecialSlotStorage`）：
    /// 两个字段若走不同来源，就会出现「文字是新的、附件是旧的」这种半新半旧状态。
    func canvasSlotAttachments(groupId: String, slot: Int) -> [SlotContent.SlotAttachment] {
        if groupId == currentSpecialSlotId {
            return contentForSlot(slot).attachments
        }
        return canvasStorage(groupId: groupId).get(slot, in: groupId).attachments
    }

    /// 画布新建节点时的「这个槽位能不能占」判定（v2.11.8）。
    ///
    /// ★ 为什么不能只看 `canvasSlotText` / `canvasSlotAttachments`
    ///
    /// 实测踩到的现场：Cmd+V 建节点时 `canvasSlotText(default, 5)` 返回空，于是槽位 5 被当成空槽
    /// 占掉；可这个槽位里躺着用户几千字的正文——日志同一毫秒内先是
    /// `contentForSlot storage slot=5 preview=(空)`、紧接着 `contentForSlot memory slot=5 preview=色彩…`。
    /// 也就是说**内存与磁盘会短暂不一致**（内存已有内容、盘上还没落，或反之），而
    /// `contentForSlot` 只挑一路读：挑到"空"的那一路，就会把有内容的槽位判成空槽。
    ///
    /// 空槽误判的后果是不可挽回的：节点建在别人家的槽位上，随后一次 inline 编辑 / 粘贴就把用户
    /// 的正文覆盖掉。所以这里改成**两路都读、任一非空即视为被占**——宁可多跳过一个真空槽（用户
    /// 只是换个槽位号，毫无损失），也绝不能覆盖已有内容。
    func canvasSlotIsFree(groupId: String, slot: Int) -> Bool {
        if let draft = canvasTextDocuments["\(groupId)#\(slot)"], draft.isDirty, !draft.text.isEmpty { return false }
        // 内存视图（当前组才有）。
        if groupId == currentSpecialSlotId {
            let mem = contentForSlot(slot)
            if !mem.isEmpty { return false }
        }
        // 磁盘 / 存储缓存视图。跨组节点本来就走这一路，当前组则用它兜住"内存还没同步"的情况。
        guard let disk = canvasStorage(groupId: groupId).getOrUnknown(slot, in: groupId) else { return false }
        if !disk.isEmpty { return false }
        // Label 不算内容：给槽位起了名但没放东西，仍然是空槽（命名是用户对"待放什么"的规划）。
        return true
    }

    /// 把画布里编辑好的文本写回**任意组**的槽位主体。
    ///
    /// 与 `updateTextSlot` 的三点差别，每一点都是刻意的：
    ///   1. **可跨组写**：画布节点可以绑到任何页任何组的槽位，不受"当前组"约束。
    ///   2. **不弹 toast**：画布是边打字边失焦提交的编辑体验，每次提交弹一次「已更新文本」是噪声。
    ///   3. **不进主 store 的撤销栈**：这一步由画布自己的撤销栈承载（连同节点状态一起回滚）。
    ///      两个栈都记会导致按一次 Cmd+Z 只回滚一半，另一半要再按一次 —— 那是最糟的撤销体验。
    ///
    /// 保留原有 `SlotContent` 的附件 / Label / 手动缩略图：只换 `items`，不重建整条记录
    /// （v2.7.74 就是重建整条记录静默丢附件踩出来的坑）。同时刷新 `contentId` / `updatedAt`，
    /// 否则 v2.10.52 起的增量 diff 会判等而跳过重绘（v2.10.64/65 同源坑）。
    @discardableResult
    func writeCanvasSlotText(groupId: String, slot: Int, text: String) -> Bool {
        guard slot >= 1, slot <= canvasSlotCapacity(groupId: groupId) else { return false }
        let document = canvasTextDocuments["\(groupId)#\(slot)"]
        guard document?.flush() != false else { return false }
        // Explicit writes use the same FIFO and checked body exchange as live drafts.
        slotWriteQueue.sync {}
        guard let existing = canvasReadFullContent(groupId: groupId, slot: slot) else { return false }
        do {
            let saved = try slotWriteQueue.sync {
                try canvasStorage(groupId: groupId).exchangeAgentBody(slot, in: groupId,
                    expected: AgentSlotBody(existing), replacement: AgentSlotBody(text: text))
            }
            if groupId == currentSpecialSlotId { slots[slot] = saved }
            document?.refreshFromStorage(saved)
            bumpCanvasSlotRevision()
            return true
        } catch {
            return false
        }
    }

    func captureSlotEditor(slot: Int, groupID: String) throws -> SlotEditorSnapshot {
        guard canvasTextDocuments["\(groupID)#\(slot)"]?.flush() != false else {
            throw AgentCanvasError.conflict
        }
        return try slotWriteQueue.sync {
            try canvasStorage(groupId: groupID).editorSnapshot(slot, in: groupID)
        }
    }

    func saveSlotEditor(_ snapshot: SlotEditorSnapshot, body: AgentSlotBody,
                        attachments: [SlotContent.SlotAttachment], markdownEdit: SlotMarkdownEdit? = nil) throws {
        let groupID = snapshot.group.id
        guard canvasTextDocuments["\(groupID)#\(snapshot.slot)"]?.isDirty != true else {
            throw AgentCanvasError.conflict
        }
        let storage = canvasStorage(groupId: groupID)
        let result = try slotWriteQueue.sync {
            try Self.exchangeSlotEditor(storage: storage, snapshot: snapshot, body: body,
                attachments: attachments, markdownEdit: markdownEdit)
        }
        finishSlotEditorSave(snapshot, undo: result.undo, saved: result.after)
    }

    /// Only the transaction and undo-byte capture run off main. UI and history
    /// are published after the transaction succeeds, just as in the sync path.
    @MainActor func saveSlotEditorAsync(_ snapshot: SlotEditorSnapshot, body: AgentSlotBody,
                             attachments: [SlotContent.SlotAttachment],
                             markdownEdit: SlotMarkdownEdit? = nil) async throws {
        let groupID = snapshot.group.id
        guard canvasTextDocuments["\(groupID)#\(snapshot.slot)"]?.isDirty != true else {
            throw AgentCanvasError.conflict
        }
        let storage = canvasStorage(groupId: groupID)
        let result: (undo: SlotUndoSnapshot, after: SlotContent) = try await withCheckedThrowingContinuation { continuation in
            slotWriteQueue.async {
                do {
                    continuation.resume(returning: try Self.exchangeSlotEditor(storage: storage,
                        snapshot: snapshot, body: body, attachments: attachments, markdownEdit: markdownEdit))
                } catch { continuation.resume(throwing: error) }
            }
        }
        finishSlotEditorSave(snapshot, undo: result.undo, saved: result.after)
    }

    private static func exchangeSlotEditor(storage: SpecialSlotStorage, snapshot: SlotEditorSnapshot,
                                          body: AgentSlotBody, attachments: [SlotContent.SlotAttachment],
                                          markdownEdit: SlotMarkdownEdit?) throws -> (undo: SlotUndoSnapshot, after: SlotContent) {
        try StorageLock.shared.withLock(timeout: 0.15) {
            let fresh = try storage.editorSnapshot(snapshot.slot, in: snapshot.group.id)
            var undoContent = markdownEdit?.document.contentForUndo(fresh.content) ?? fresh.content
            undoContent.label = fresh.content.label
            let undo = try SlotUndoMediaArchive.shared.seal(SlotUndoSnapshot(
                slots: [snapshot.slot: undoContent], labels: [snapshot.slot: undoContent.label ?? ""],
                title: "编辑槽位 \(snapshot.slot)", groupId: snapshot.group.id,
                affectedSlots: [snapshot.slot]), storageRoot: storage.storageRoot, replacingHistory: true)
            do {
                let saved = try storage.exchangeEditorContent(snapshot, body: body, attachments: attachments,
                                                              markdownEdit: markdownEdit)
                return (undo, saved)
            } catch {
                SlotUndoMediaArchive.shared.releasePending(undo.mediaArchiveID)
                throw error
            }
        }
    }

    private func recordCommittedUndo(_ undo: SlotUndoSnapshot) {
        let archive = SlotUndoMediaArchive.shared
        defer { archive.releasePending(undo.mediaArchiveID) }
        do {
            var next = PersistedHistory(undo: undoStack, redo: redoStack)
            next.undo.push(undo)
            next.redo.removeAll(forGroup: undo.groupId)
            try next.fitMediaBudget()
            guard next.undo.entries.contains(where: { $0.identitySignature == undo.identitySignature }) else {
                throw AgentOperationError("这批文件超过撤销容量。")
            }
            undoStack = next.undo
            redoStack = next.redo
            guard persistHistory() else { throw AgentCanvasError.writeFailed }
        } catch {
            // Undo may not cross an unrecorded mutation in this group.
            undoStack.removeAll(forGroup: undo.groupId)
            redoStack.removeAll(forGroup: undo.groupId)
            _ = persistHistory()
            transientUI.showToast("内容已保存，但撤销历史保存失败，请保持 App 打开后重试。", duration: 5)
        }
    }

    private func finishSlotEditorSave(_ snapshot: SlotEditorSnapshot, undo: SlotUndoSnapshot, saved: SlotContent) {
        let groupID = snapshot.group.id
        // Record only this slot, so undo cannot restore unrelated external writes.
        recordCommittedUndo(undo)
        if loadedSpecialSlotId == groupID { slots[snapshot.slot] = saved }
        if let document = canvasTextDocuments["\(groupID)#\(snapshot.slot)"], !document.isDirty {
            document.refreshFromStorage(saved)
        }
        bumpCanvasSlotRevision()
        refreshTrigger = UUID()
    }

    static func singleSlotFilePanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = "上传文件到槽位"
        panel.prompt = "上传"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel
    }

    func chooseFileForEmptySlot(slot: Int, groupID: String) {
        guard emptySlotFilePanel == nil else { return }
        do {
            let snapshot = try captureSlotEditor(slot: slot, groupID: groupID)
            guard snapshot.content.hasEmptyBody else { throw AgentCanvasError.conflict }
            let panel = Self.singleSlotFilePanel()
            emptySlotFilePanel = panel
            let completed: (NSApplication.ModalResponse) -> Void = { [weak self, weak panel] response in
                guard let self else { return }
                let urls = panel?.urls ?? []
                self.emptySlotFilePanel = nil
                guard response == .OK, urls.count == 1 else { return }
                Task { @MainActor in
                    do { try await self.importSelectedFile(urls[0], snapshot: snapshot) }
                    catch { self.transientUI.showToast(error.localizedDescription, duration: 4) }
                }
            }
            if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: completed) }
            else { panel.begin(completionHandler: completed) }
        } catch { transientUI.showToast(error.localizedDescription, duration: 4) }
    }

    @discardableResult
    func importSelectedFile(_ url: URL, snapshot: SlotEditorSnapshot, allowOverwrite: Bool = false,
                            originalName: String? = nil) async throws -> SlotContent {
        guard (snapshot.content.hasEmptyBody || allowOverwrite), url.isFileURL,
              (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw AgentCanvasError.unavailable
        }
        let groupID = snapshot.group.id
        guard canvasTextDocuments["\(groupID)#\(snapshot.slot)"]?.isDirty != true else {
            throw AgentCanvasError.conflict
        }
        let storage = canvasStorage(groupId: groupID)
        let cancellation = try beginFileImport(title: "正在上传文件")
        defer { finishFileImport(cancellation) }
        let body = folderImportService.makeSlotContent(for: url, originalName: originalName)
        let result: (before: SlotContent, after: SlotContent, undo: SlotUndoSnapshot) = try await withCheckedThrowingContinuation { continuation in
            fileImportQueue.async {
                do { continuation.resume(returning: try self.prepareAndCommitFile(body, snapshot: snapshot,
                    storage: storage, cancellation: cancellation, captureHistory: true)) }
                catch { continuation.resume(throwing: error) }
            }
        }
        recordCommittedUndo(result.undo)
        if loadedSpecialSlotId == groupID,
           slots[snapshot.slot].map({ AgentSlotBody($0) == AgentSlotBody(snapshot.content) }) != false {
            slots[snapshot.slot] = result.after
        }
        canvasTextDocuments["\(groupID)#\(snapshot.slot)"]?.refreshFromStorage(result.after)
        bumpCanvasSlotRevision()
        refreshTrigger = UUID()
        transientUI.showToast("已上传 \(originalName ?? url.lastPathComponent)")
        return result.after
    }

    /// Model banks use a captured authoritative revision, including attachments.
    func writeModelQuestion(groupID: String, slot: Int, expectedRevision: String, text: String) throws -> SlotContent {
        guard !canvasSlotHasUnsavedContent(groupId: groupID, slot: slot)
                || canvasTextDocuments["\(groupID)#\(slot)"]?.isDirty != true else {
            throw AgentCanvasError.conflict
        }
        let saved = try slotWriteQueue.sync {
            try canvasStorage(groupId: groupID).exchangeModelQuestion(slot, in: groupID,
                expectedRevision: expectedRevision, text: text)
        }
        if loadedSpecialSlotId == groupID { slots[slot] = saved }
        canvasTextDocuments["\(groupID)#\(slot)"]?.refreshFromStorage(saved)
        bumpCanvasSlotRevision()
        return saved
    }

    /// 把画布「入参文件」面板改好的附件列表写回**任意组**的槽位（v2.11.7 hotfix20）。
    ///
    /// 画布上的入参文件与槽位附件是**同一份数据**，所以这里没有第二套存储 —— 只是把
    /// `setAttachments(_:for:)` 的能力扩展到非当前组。
    ///
    /// 当前组直接复用 `setAttachments`：那条路径上有乐观内存更新、写盘失败回滚、撤销快照、
    /// `refreshTrigger` 重绘等一整套已经踩过坑的处理，重写一遍必然漏掉其中某一项。
    /// 非当前组走 `specialStorage` 读改写：那些槽位不在内存 `slots` 里，没有内存视图要维护，
    /// 也不参与编辑页重绘。
    @discardableResult
    func writeCanvasSlotAttachments(groupId: String,
                                    slot: Int,
                                    attachments: [SlotContent.SlotAttachment]) -> Bool {
        guard slot >= 1, slot <= canvasSlotCapacity(groupId: groupId) else { return false }
        guard canvasTextDocuments["\(groupId)#\(slot)"]?.flush() != false else { return false }

        let targetStorage = canvasStorage(groupId: groupId)
        guard var content = groupId == currentSpecialSlotId
                ? contentForSlotOrUnknown(slot)
                : targetStorage.getOrUnknown(slot, in: groupId) else {
            NSLog("[ClipSlots] writeCanvasSlotAttachments slot=\(slot) group=\(groupId): storage UNKNOWN, aborting")
            return false
        }
        content.attachments = attachments
        // 身份字段必须刷新，否则 v2.10.52 起的增量 diff 会判等而跳过重绘（v2.10.53 同源坑）。
        content.contentId = UUID().uuidString
        content.updatedAt = Date().timeIntervalSince1970
        let snapshot = content
        // 画布需要明确的事务完成结果才能推进撤销栈；与编辑侧写队列保序，不再返回乐观成功。
        let persisted: SlotContent? = slotWriteQueue.sync {
            guard targetStorage.set(slot, content: snapshot, in: groupId) else { return nil }
            return targetStorage.getOrUnknown(slot, in: groupId)
        }
        // ★ 三轮 hotfix2：除了那个已经不发通知的 `refreshTrigger`，这里必须再 bump 一个**真的**
        // @Published，否则「入参文件」面板（computed property 读 store）删完不会重新求值。
        // 详见 `canvasSlotRevision` 的注释。
        guard let persisted else { return false }
        if loadedSpecialSlotId == groupId { slots[slot] = persisted }
        refreshTrigger = UUID()
        bumpCanvasSlotRevision()
        return true
    }

    // MARK: - 画布附件编辑的撤销暂存桥（v2.16.5）

    /// 删除入参附件**之前**，把被删附件的外置字节复制进暂存区。
    ///
    /// 存储根按组选择：普通组在 `special_slots/`、画布私有组在 `canvas/private_slots/`，
    /// 暂存区统一在 `canvas/.attach_stash/<token>/`。
    /// - Returns: 实际找到并复制成功的附件 id（找不到 .bin 的被跳过）。
    @discardableResult
    func copyCanvasAttachmentBinsToStash(groupId: String,
                                         slot: Int,
                                         ids: [String],
                                         token: String) -> [String] {
        let storage = canvasStorage(groupId: groupId)
        return CanvasAttachmentStash.copyRemovedBins(ids: ids,
                                                     storageBase: storage.storageRoot,
                                                     groupId: groupId,
                                                     slot: slot,
                                                     token: token)
    }

    /// 撤销 / 重做附件编辑：先在槽位与暂存区间归位 `.bin`，再写入目标附件列表。
    ///
    /// - Parameters:
    ///   - stashAwayIds: 目标列表不再引用、需从槽位移入暂存的 id。
    ///   - restoreIds: 目标列表重新引用、需从暂存复制回槽位的 id。
    @discardableResult
    func applyCanvasAttachmentEdit(groupId: String,
                                   slot: Int,
                                   attachments: [SlotContent.SlotAttachment],
                                   stashToken: String,
                                   stashAwayIds: [String],
                                   restoreIds: [String]) -> Bool {
        let storage = canvasStorage(groupId: groupId)
        do {
            try CanvasAttachmentStash.swap(stashAwayIds: stashAwayIds,
                                           restoreIds: restoreIds,
                                           storageBase: storage.storageRoot,
                                           groupId: groupId,
                                           slot: slot,
                                           token: stashToken)
        } catch {
            NSLog("[ClipSlots] applyCanvasAttachmentEdit 字节归位失败：\(ApplicationDiagnostics.error(error))")
            return false
        }
        return writeCanvasSlotAttachments(groupId: groupId, slot: slot, attachments: attachments)
    }

    /// 历史条目消失（截断 / 清栈）时收走对应的暂存字节。
    func discardCanvasAttachmentStash(token: String) {
        CanvasAttachmentStash.discard(token: token)
    }

    // MARK: - 未入库保留组 / 归槽 / 排序（v2.11.8 二轮）

    @MainActor
    func prepareCanvasToolWrite() async {
        await withCheckedContinuation { continuation in
            slotWriteQueue.async { continuation.resume() }
        }
    }

    /// 生成下载的临时文件必须等存储摄取完成才能删除；普通附件入口是乐观异步写，不能用于此处。
    func appendCanvasGeneratedAttachment(_ attachment: SlotContent.SlotAttachment,
                                         groupId: String, slot: Int) -> SlotContent.SlotAttachment? {
        guard slot >= 1, slot <= canvasSlotCapacity(groupId: groupId) else { return nil }
        let targetStorage = canvasStorage(groupId: groupId)
        guard var content = groupId == currentSpecialSlotId
                ? Optional(contentForSlot(slot))
                : targetStorage.getOrUnknown(slot, in: groupId) else { return nil }
        content.attachments.append(attachment)
        content.contentId = UUID().uuidString
        content.updatedAt = Date().timeIntervalSince1970
        let snapshot = content
        // 与现有写队列保序；大文件由 SlotStorage 的 clonefile 路径摄取，不分配整包 Data。
        let persisted: SlotContent? = slotWriteQueue.sync {
            guard targetStorage.set(slot, content: snapshot, in: groupId) else { return nil }
            return targetStorage.getOrUnknown(slot, in: groupId)
        }
        guard let persisted else { return nil }
        if loadedSpecialSlotId == groupId { slots[slot] = persisted }
        bumpCanvasSlotRevision()
        return persisted.attachments.first { $0.id == attachment.id }
    }

    /// The foreground editor may have a newer snapshot awaiting the serial write queue.
    func batchVisibleSourceIsCurrent(_ source: BatchGenerationSource) -> Bool {
        guard loadedSpecialSlotId == source.groupID, let visible = slots[source.slot] else { return true }
        return BatchGenerationSource.revision(of: visible) == source.revision
    }

    @MainActor
    func appendBatchGeneratedAttachment(_ attachment: SlotContent.SlotAttachment,
                                         source: BatchGenerationSource) async throws {
        guard source.slot > 0, source.slot <= config.slots else { throw AgentCanvasError.unavailable }
        // Yield while previous editor writes drain. The final CAS and memory publish are
        // one main-actor turn so no editor snapshot can interleave and discard the append.
        await withCheckedContinuation { continuation in
            slotWriteQueue.async { continuation.resume() }
        }
        try Task.checkCancellation()
        if loadedSpecialSlotId == source.groupID, let visible = slots[source.slot],
           !visible.attachments.contains(where: { $0.id == attachment.id }),
           BatchGenerationSource.revision(of: visible) != source.revision {
            throw AgentCanvasError.conflict
        }
        let persisted = try specialStorage.appendBatchOutput(attachment, source: source)
        suppressWatcher()
        if loadedSpecialSlotId == source.groupID { slots[source.slot] = persisted }
        bumpCanvasSlotRevision()
        refreshTrigger = UUID()
    }

    /// 「未入库」保留组的 id。
    ///
    /// ## 为什么需要这么一个组
    ///
    /// 画布节点的身份是 `groupId#slot`（见 `CanvasNode`），也就是说**任何节点都必须站在一个槽位上**。
    /// 于是 ADD NODE / Cmd+V 这类"凭空建一个节点"的操作，此前只能去当前组里抢一个空槽 —— 用户在
    /// 画布上随手画三个想法，编辑页的槽位 3/4/5 就被占了，而那三个想法压根还没成型。用户的原话是
    /// 要一个「未入库层级，存放不在槽位的节点」。
    ///
    /// 做法是给这些节点一个**保留组**当停车场：它是真实的槽位组（因此节点照常有 id、内容照常有
    /// 落盘保障、撤销/导入导出全都免费继承），但被存储层标记为保留、被 UI 与 CLI 的发布边界过滤，
    /// 因此不会出现在编辑页的组列表里，也不会被 `clipslots list` 列出来。
    ///
    /// 备选方案是给 `CanvasNode.id` 换成独立 UUID、让 groupId/slot 变成可空引用。那样更"干净"，
    /// 但要动的是身份规则本身：selection、parentNodeId、撤销栈、`placeSlot` 的去重、持久化格式
    /// 全部跟着变，而收益只是省掉一个保留组。不值。
    var canvasUnfiledGroupId: String { SpecialSlotStorage.unfiledGroupId }

    /// 某个组的槽位上限。
    ///
    /// 普通组是用户配置的 `config.slots`（默认 10，也是圆盘/快捷键的物理上限）；**保留组**用
    /// `unfiledCapacity`（60）—— 它不需要快捷键、不上圆盘，唯一的约束是"别无限膨胀"。
    ///
    /// v2.13.0：判定从"等于未入库"放宽成"是不是保留组"。每个画布项目各有一个私有保留组
    /// （`CanvasProject.privateGroupId`），漏掉它们会让那些组被当成 10 槽的普通组，
    /// 表现为"第 11 个节点建不出来"。
    func canvasSlotCapacity(groupId: String) -> Int {
        SpecialSlotStorage.isReservedGroupId(groupId)
            ? SpecialSlotStorage.unfiledCapacity
            : config.slots
    }

    /// 确保「未入库」组存在。幂等，可以在每次要用它之前无脑调用。
    @discardableResult
    func ensureCanvasUnfiledGroup() -> Bool {
        ensureCanvasPrivateGroup(id: SpecialSlotStorage.unfiledGroupId,
                                 name: SpecialSlotStorage.unfiledGroupName)
    }

    /// 确保某个**画布项目私有组**存在（v2.13.0）。幂等。
    ///
    /// ★ v2.14.0：建在**画布私有库**（`canvas/private_slots`）里，不再往用户的槽位库索引写东西。
    @discardableResult
    func ensureCanvasPrivateGroup(id: String, name: String) -> Bool {
        do {
            _ = try SpecialSlotStorage.canvasPrivate.ensureReservedGroup(id: id, name: name)
            return true
        } catch {
            NSLog("[ClipSlots] ensureCanvasPrivateGroup(\(id)) failed: \(ApplicationDiagnostics.error(error))")
            return false
        }
    }

    /// 在「未入库」组里挑一个空槽（组内换位借的中转槽走这里）。
    func allocateUnfiledSlot(occupied: Set<Int>) -> Int? {
        allocateCanvasPrivateSlot(groupId: SpecialSlotStorage.unfiledGroupId, occupied: occupied)
    }

    /// 在某个画布私有组里挑一个空槽给新节点（v2.13.0）。
    ///
    /// - Parameter occupied: 画布上已被节点占用的槽位号。判空同样走 `canvasSlotIsFree`（两路都读，
    ///   见那个方法的注释）—— 私有组同样存的是用户真实内容，误判覆盖的后果一样不可挽回。
    ///
    /// ★ v2.14.0：**撤销暂存区里的槽位号也算占用**。删掉一个节点后它的内容被搬进暂存区等着
    /// Cmd+Z，如果这个槽位号立刻被新节点抢走，撤销就只能恢复出一个空节点（`restoreCanvasUndoStash`
    /// 拒绝覆盖已有内容）。避开它们的代价只是"槽位号跳一个"，用户看不见。
    func allocateCanvasPrivateSlot(groupId: String, occupied: Set<Int>) -> Int? {
        guard SpecialSlotStorage.isReservedGroupId(groupId) else { return nil }
        let cap = SpecialSlotStorage.unfiledCapacity
        let stashed = SpecialSlotStorage.canvasPrivate.stashedCanvasUndoSlots(in: groupId)
        for slot in 1...cap {
            if occupied.contains(slot) || stashed.contains(slot) { continue }
            if canvasSlotIsFree(groupId: groupId, slot: slot) { return slot }
        }
        return nil
    }

    /// 删掉一个画布项目的私有组（删项目时调用，v2.13.0）。
    ///
    /// 走画布私有库自己的 `.trash` 软删除，30 天内可恢复。
    ///
    /// ## 默认项目的分支
    ///
    /// 默认项目的私有组就是历史上的 `__unfiled__`（`CanvasProject.privateGroupId`），Kit 层拒绝
    /// 删除它 —— 它不是"某个项目的附属目录"，而是从 v2.11.8 一路留下来的组，还被组内换位的
    /// 中转槽等路径依赖着。但「删掉默认项目」是允许的（只要不是最后一个项目），所以这里给它一条
    /// 单独的路：**清空内容、保留组本身**。
    @discardableResult
    func deleteCanvasPrivateGroup(id: String) -> Bool {
        do {
            if id == SpecialSlotStorage.unfiledGroupId {
                try SpecialSlotStorage.canvasPrivate.clearAllSlots(in: id)
            } else {
                try SpecialSlotStorage.canvasPrivate.deleteCanvasPrivateGroup(id: id)
            }
            refreshTrigger = UUID()
            bumpCanvasSlotRevision()
            return true
        } catch {
            NSLog("[ClipSlots] deleteCanvasPrivateGroup(\(id)) failed: \(ApplicationDiagnostics.error(error))")
            return false
        }
    }

    /// 让画布私有内容与画布节点对账（v2.14.0，取代 v2.13.0 的 `sweepCanvasPrivateSlots`）。
    ///
    /// ## 它修的是什么
    ///
    /// 用户原话：「暂存区还是不会同步删除」。v2.13.0 的清扫会豁免"撤销栈还能恢复的内容"，于是刚
    /// 删掉的节点内容全都留在列表里 —— 逻辑安全，观感全错。
    ///
    /// v2.14.0 的不变量是：**可见内容 == 当前节点引用的内容**。多的搬进撤销暂存区（立刻消失、
    /// Cmd+Z 能原样搬回来），少的从暂存区搬回来。规则判定在 Kit 的纯函数 `CanvasPrivateReconcile`
    /// 里（带 smoke 断言），这里只负责读盘 / 搬盘。
    ///
    /// - Returns: `(stashed, restored)` 两组槽位号（升序），调用方据此决定要不要提示用户。
    @discardableResult
    func reconcileCanvasPrivateContents(groupId: String,
                                        referencedByNodes: Set<Int>,
                                        documentLoadFailed: Bool) -> (stashed: [Int], restored: [Int]) {
        guard SpecialSlotStorage.isReservedGroupId(groupId) else { return ([], []) }
        let store = SpecialSlotStorage.canvasPrivate
        // 组还不存在（全新项目一个节点都没建过）→ 无事可做。不能让"组不存在"走进下面的循环，
        // 那会对着一个 ghost 组做 60 次读。
        guard store.loadIndex().specialSlots.contains(where: { $0.id == groupId }) else { return ([], []) }

        var occupied = Set<Int>()
        let cap = SpecialSlotStorage.unfiledCapacity
        for slot in 1...cap where !canvasSlotIsFree(groupId: groupId, slot: slot) {
            occupied.insert(slot)
        }

        let plan = CanvasPrivateReconcile.plan(.init(privateGroupId: groupId,
                                                    occupiedSlots: occupied,
                                                    stashedSlots: store.stashedCanvasUndoSlots(in: groupId),
                                                    referencedByNodes: referencedByNodes,
                                                    documentLoadFailed: documentLoadFailed))
        guard !plan.isEmpty else { return ([], []) }

        var restored: [Int] = []
        for slot in plan.toRestore where store.restoreCanvasUndoStash(slot, in: groupId) {
            restored.append(slot)
        }
        var stashed: [Int] = []
        for slot in plan.toStash where store.stashSlotForCanvasUndo(slot, in: groupId) {
            stashed.append(slot)
        }
        guard !restored.isEmpty || !stashed.isEmpty else { return ([], []) }
        for slot in restored + stashed {
            canvasTextDocuments["\(groupId)#\(slot)"]?.refreshFromStorage(store.get(slot, in: groupId))
        }
        bumpCanvasSlotRevision()
        refreshTrigger = UUID()
        NSLog("[ClipSlots][canvas] 私有内容对账 \(groupId)：搬入暂存 \(stashed)，撤销恢复 \(restored)")
        return (stashed, restored)
    }

    /// 读一个任意组槽位的**完整** `SlotContent`（口径与 `canvasSlotText` 一致：当前组优先内存）。
    ///
    /// 返回 nil = 存储层报 UNKNOWN（读不出来），调用方必须中止而不是当成空内容 —— 把 UNKNOWN
    /// 当空内容处理，等于用一份空白覆盖掉一份读不出来的真实数据。
    func canvasReadFullContent(groupId: String, slot: Int) -> SlotContent? {
        if groupId == currentSpecialSlotId {
            return contentForSlotOrUnknown(slot)
        }
        return canvasStorage(groupId: groupId).getOrUnknown(slot, in: groupId)
    }

    /// Fence already queued snapshots before CAS. A bounded wait refuses a busy
    /// editor instead of letting an older queued snapshot overwrite the Agent result.
    func exchangeCanvasAgentBody(groupId: String, slot: Int, expected: AgentSlotBody,
                                 replacement: AgentSlotBody) throws {
        precondition(Thread.isMainThread)
        guard canvasTextDocuments["\(groupId)#\(slot)"]?.flush() != false else {
            throw AgentCanvasError.writeFailed
        }
        let drained = DispatchSemaphore(value: 0)
        slotWriteQueue.async { drained.signal() }
        guard drained.wait(timeout: .now() + 0.12) == .success else { throw AgentCanvasError.busy }
        guard let visible = canvasReadFullContent(groupId: groupId, slot: slot) else {
            throw AgentCanvasError.unavailable
        }
        guard AgentSlotBody(visible) == expected else { throw AgentCanvasError.conflict }
        let content = try canvasStorage(groupId: groupId).exchangeAgentBody(
            slot, in: groupId, expected: expected, replacement: replacement)
        suppressWatcher()
        if groupId == currentSpecialSlotId { slots[slot] = content }
        canvasTextDocuments["\(groupId)#\(slot)"]?.refreshFromStorage(content)
        bumpCanvasSlotRevision()
        refreshTrigger = UUID()
    }

    /// 写一个任意组槽位的完整 `SlotContent`（含刷新身份字段）。
    private func canvasWriteFullContent(groupId: String, slot: Int, content: SlotContent) -> Bool {
        var c = content
        c.contentId = UUID().uuidString
        c.updatedAt = Date().timeIntervalSince1970
        if groupId == currentSpecialSlotId {
            slots[slot] = c
            persistCurrentSpecialSlotData(only: slot)
            refreshTrigger = UUID()
            return true
        }
        let ok = canvasStorage(groupId: groupId).set(slot, content: c, in: groupId)
        if ok { refreshTrigger = UUID() }
        return ok
    }

    /// 清空一个任意组槽位（内容 + Label + 缩略图缓存）。
    private func canvasClearSlot(groupId: String, slot: Int) {
        let store = canvasStorage(groupId: groupId)
        _ = store.clear(slot, in: groupId)
        _ = store.setLabel(slot, label: nil, in: groupId)
        ThumbnailProvider.shared.invalidateSlot(specialSlotId: groupId, slot: slot)
        if groupId == currentSpecialSlotId {
            var newSlots = slots
            newSlots[slot] = SlotContent()
            slots = newSlots
            var newLabels = labels
            newLabels.removeValue(forKey: slot)
            labels = newLabels
        }
        canvasTextDocuments["\(groupId)#\(slot)"]?.refreshFromStorage(store.get(slot, in: groupId))
        refreshTrigger = UUID()
    }

    /// 把一个槽位的**全部内容整体搬到**另一个槽位（跨组亦可）。
    ///
    /// 这是「从画布拖节点到槽位库某个槽位块」的数据侧动作：节点的摆位由 `CanvasStore.rebindNode`
    /// 改，内容由这里搬。两者必须同时成功，所以调用方的顺序是「先搬内容、成功了再改摆位」。
    ///
    /// ## 三个不显然的地方
    ///
    /// 1. **先写目标、后清源**，顺序不能反。附件的字节以外置文件形式住在**源槽位目录**里
    ///    （`{slotDir}/attachments/{id}.bin`），`SlotStorage.set` 遇到"带 storagePath 且文件存在"
    ///    的附件会 clonefile 克隆一份进目标槽位。先清源就等于先把字节删了，写目标时只剩一堆断链附件。
    /// 2. **手动缩略图必须显式带字节**。`stageManualThumbnail` 只会在**目标槽位自己的**目录里找
    ///    既有 `.bin`，跨槽位搬迁时那里当然没有，于是它会判定 id 悬空、静默降级成"无缩略图"。
    ///    所以这里主动把源槽位的缩略图字节读出来塞进 `pendingManualThumbnailData`。
    ///    （这正是 v2.11.0 手动缩略图那批坑的同一族问题：id 在 content.json，字节在别处。）
    /// 3. **Label 一起搬**。它是用户给这份内容起的名字，留在原地会变成一个指着空槽的孤儿标签。
    ///
    /// - Returns: 成功与否。目标非空、任一端读写失败都返回 false，且**不会**清空源槽位
    ///   —— 失败时宁可"没搬动"，也不能出现"源清了、目标没写上"。
    @discardableResult
    func canvasMoveSlotContent(fromGroupId: String, fromSlot: Int,
                               toGroupId: String, toSlot: Int) -> Bool {
        guard fromGroupId != toGroupId || fromSlot != toSlot else { return true }
        guard toSlot >= 1, toSlot <= canvasSlotCapacity(groupId: toGroupId) else { return false }
        guard canvasSlotIsFree(groupId: toGroupId, slot: toSlot) else { return false }

        guard var content = canvasReadFullContent(groupId: fromGroupId, slot: fromSlot) else {
            NSLog("[ClipSlots] canvasMoveSlotContent: source \(fromGroupId)#\(fromSlot) UNKNOWN, aborting")
            return false
        }
        let label = canvasSlotLabel(groupId: fromGroupId, slot: fromSlot)

        // 见注释 2：把手动缩略图的字节随内容一起带走。
        if let thumbId = content.manualThumbnailId, !thumbId.isEmpty,
           let url = canvasStorage(groupId: fromGroupId).manualThumbnailURL(fromSlot, in: fromGroupId),
           let bytes = try? Data(contentsOf: url), !bytes.isEmpty {
            content.pendingManualThumbnailData = bytes
        }

        guard canvasWriteFullContent(groupId: toGroupId, slot: toSlot, content: content) else {
            NSLog("[ClipSlots] canvasMoveSlotContent: write \(toGroupId)#\(toSlot) failed, source kept")
            return false
        }
        if let label, !label.isEmpty {
            _ = canvasStorage(groupId: toGroupId).setLabel(toSlot, label: label, in: toGroupId)
            if toGroupId == currentSpecialSlotId {
                var newLabels = labels
                newLabels[toSlot] = label
                labels = newLabels
            }
        }
        canvasClearSlot(groupId: fromGroupId, slot: fromSlot)
        return true
    }

    /// 交换同一组内两个槽位的内容（槽位库里的拖拽排序）。
    ///
    /// ## 为什么是"交换"而不是"插入并顺移"
    ///
    /// 槽位号不是排序字段，而是**用户的肌肉记忆和快捷键**：Cmd+3 永远是第 3 个槽位，圆盘上第 3 格
    /// 也是它。列表式的"插入到第 2 位、其后全部顺移"会让 7 个槽位的编号集体改变 —— 用户拖了一下，
    /// 结果所有快捷键的指向全变了，这不是排序，这是洗牌。
    ///
    /// 交换只动两个槽位，语义是"把这两格的东西换一下位置"，与用户在实物槽位盒里做的动作一致。
    /// 代价是拖 A 到 C 不会把 B 挤开，但那正是槽位这个隐喻本来的样子。
    ///
    /// 实现走「借道未入库组」的三步走，而不是直接互写：直接互写要么需要一个临时槽位，要么就得
    /// 先把一边读到内存里再覆盖 —— 后者一旦中途失败（存储繁忙 / 写盘错误），被覆盖那一格的内容
    /// 就只存在于内存变量里，此时任何一次退出都是数据丢失。借道一个真实槽位，每一步都是原子落盘，
    /// 最坏情况是"内容暂时躺在未入库里"，用户能看到、能拖回来，没有任何字节消失。
    @discardableResult
    func canvasSwapSlotContent(groupId: String, _ a: Int, _ b: Int) -> Bool {
        guard a != b else { return true }
        do {
            return try StorageLock.shared.withLockIfAvailable {
                canvasSwapSlotContentWhileLocked(groupId: groupId, a, b)
            }
        } catch {
            return false
        }
    }

    private func canvasSwapSlotContentWhileLocked(groupId: String, _ a: Int, _ b: Int) -> Bool {
        guard a != b else { return true }
        let cap = canvasSlotCapacity(groupId: groupId)
        guard a >= 1, a <= cap, b >= 1, b <= cap else { return false }

        let aFree = canvasSlotIsFree(groupId: groupId, slot: a)
        let bFree = canvasSlotIsFree(groupId: groupId, slot: b)
        if aFree && bFree { return true }

        // 有一边是空的：一次搬迁就够，不需要中转。
        if bFree { return canvasMoveSlotContent(fromGroupId: groupId, fromSlot: a, toGroupId: groupId, toSlot: b) }
        if aFree { return canvasMoveSlotContent(fromGroupId: groupId, fromSlot: b, toGroupId: groupId, toSlot: a) }

        // 两边都有内容：借未入库组的一个空槽做中转。
        guard ensureCanvasUnfiledGroup(),
              let temp = allocateUnfiledSlot(occupied: []) else {
            NSLog("[ClipSlots] canvasSwapSlotContent: no temp slot available")
            return false
        }
        let unfiled = SpecialSlotStorage.unfiledGroupId
        guard canvasMoveSlotContent(fromGroupId: groupId, fromSlot: a, toGroupId: unfiled, toSlot: temp) else {
            return false
        }
        guard canvasMoveSlotContent(fromGroupId: groupId, fromSlot: b, toGroupId: groupId, toSlot: a) else {
            // 回滚第一步，别把内容留在中转槽里。
            canvasMoveSlotContent(fromGroupId: unfiled, fromSlot: temp, toGroupId: groupId, toSlot: a)
            return false
        }
        guard canvasMoveSlotContent(fromGroupId: unfiled, fromSlot: temp, toGroupId: groupId, toSlot: b) else {
            NSLog("[ClipSlots] canvasSwapSlotContent: stage-3 failed, content parked at \(unfiled)#\(temp)")
            return false
        }
        return true
    }

    private struct PendingSlotDrop {
        let group: SpecialSlot
        let firstSlot: Int
        let files: [URL]
        let expected: [SlotContent]
    }
    private var pendingSlotDrops: [PendingSlotDrop] = []

    func importDroppedFiles(_ urls: [URL], toSlot slot: Int, groupID: String? = nil) {
        let target = groupID ?? currentSpecialSlotId
        guard !urls.isEmpty, slot >= 1, slot <= config.slots,
              displayedSpecialSlotId == target, let group = specialSlots.first(where: { $0.id == target }) else {
            transientUI.showToast("拖放时分组已切换，请重新拖入。")
            return
        }
        guard pendingSlotDrops.count < 16 else {
            transientUI.showToast("待导入的文件较多，请稍等后再拖入。")
            return
        }
        let files = Array(urls.prefix(config.slots - slot + 1))
        let expected = files.indices.map { slots[slot + $0] ?? SlotContent() }
        pendingSlotDrops.append(PendingSlotDrop(group: group, firstSlot: slot, files: files, expected: expected))
        startNextFileDrop()
    }

    private func startNextFileDrop() {
        guard !pendingSlotDrops.isEmpty,
              let cancellation = try? beginFileImport(title: "正在导入文件") else { return }
        let drop = pendingSlotDrops.removeFirst()
        let groupID = drop.group.id
        let slot = drop.firstSlot
        let storage = canvasStorage(groupId: groupID)
        let imports = zip(drop.files, drop.expected).enumerated().map { offset, pair in
            (slot: slot + offset, url: pair.0, expected: pair.1)
        }
        guard imports.allSatisfy({ canvasTextDocuments["\(groupID)#\($0.slot)"]?.flush() != false }) else {
            transientUI.showToast("目标槽位有未保存的编辑，文件未导入。")
            finishFileImport(cancellation)
            return
        }
        suppressWatcher()
        fileImportQueue.async { [weak self] in
            guard let self else { return }
            var saved: [Int: SlotContent] = [:]
            var snapshots: [SlotUndoSnapshot] = []
            for item in imports {
                if cancellation.isCancelled { break }
                do {
                    let snapshot = try self.slotWriteQueue.sync { try storage.editorSnapshot(item.slot, in: groupID) }
                    guard snapshot.group.createdAt == drop.group.createdAt, snapshot.group.pageId == drop.group.pageId,
                          AgentSlotBody(snapshot.content) == AgentSlotBody(item.expected),
                          snapshot.content.managedBodyFiles == item.expected.managedBodyFiles else { continue }
                    let content = self.folderImportService.makeSlotContent(for: item.url)
                    let result = try self.prepareAndCommitFile(content, snapshot: snapshot,
                        storage: storage, cancellation: cancellation, captureHistory: true)
                    saved[item.slot] = result.after
                    snapshots.append(result.undo)
                } catch { NSLog("[ClipSlots] Dropped file import: \(ApplicationDiagnostics.error(error))") }
            }
            let results = saved
            let archive = SlotUndoMediaArchive.shared
            let history: [SlotUndoSnapshot]
            if snapshots.count > 1, let merged = try? archive.combine(snapshots, title: "导入 \(snapshots.count) 个文件"),
               let id = merged.mediaArchiveID {
                if (try? archive.exceedsBudget(referencedIDs: [id])) == false {
                    snapshots.forEach { archive.releasePending($0.mediaArchiveID) }
                    history = [merged]
                } else {
                    archive.releasePending(id)
                    history = snapshots
                }
            } else {
                history = snapshots
            }
            DispatchQueue.main.async {
                history.forEach { self.recordCommittedUndo($0) }
                self.finishFileImport(cancellation)
                if self.loadedSpecialSlotId == groupID {
                    for item in imports where self.slots[item.slot]?.contentId == item.expected.contentId
                        || self.slots[item.slot] == nil {
                        if let result = results[item.slot] {
                            self.slots[item.slot] = result
                            self.canvasTextDocuments["\(groupID)#\(item.slot)"]?.refreshFromStorage(result)
                        }
                    }
                }
                self.bumpCanvasSlotRevision()
                self.refreshTrigger = UUID()
                let complete = results.count == imports.count
                self.showFloatingNotice(FloatingNotice(
                    title: complete ? "已保存文件副本" : "部分文件未能导入",
                    subtitle: complete ? (imports.count == 1 ? imports[0].url.lastPathComponent : "\(imports.count) 个文件")
                        : "已保存 \(results.count) 个；未完成的文件请重新拖入",
                    iconName: complete ? "folder.badge.plus" : "exclamationmark.triangle.fill",
                    kind: complete ? .success : .warning))
            }
        }
    }

    func clearAllSlotsInCurrentSpecialSlotWithConfirmation() {
        // UNDO-1 (v2.10.95): 快照改到 clearAllSlotsInCurrentSpecialSlot() 内部抓——此前在确认弹窗
        // 【之前】就抓，用户点「取消」也会白占一步撤销额度（10 步额度下更明显）。
        if !specialSlotSettings.confirmBeforeClearAllSlots {
            clearAllSlotsInCurrentSpecialSlot()
            return
        }

        // v2.10.47: 回退 v2.10.46 的 inline 确认卡（负优化）——恢复系统 NSAlert（sheet 呈现）。
        let alert = NSAlert()
        alert.messageText = "清空当前槽位组？"
        alert.informativeText = "将清空「\(currentSpecialSlot?.name ?? "当前槽位组")」中的全部槽位内容。此操作不会删除槽位组本身。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")

        let checkbox = NSButton(checkboxWithTitle: "不再提醒", target: nil, action: nil)
        alert.accessoryView = checkbox

        // MT-3 (v2.10.30): 原 alert.runModal() 会阻塞主 run loop。改为非阻塞 sheet，确认后的清空动作移到
        // 完成闭包里执行；取不到宿主窗口时回退到 runModal() 以免流程中断。
        let onConfirm: (NSButton) -> Void = { [weak self] checkbox in
            guard let self = self else { return }
            if checkbox.state == .on {
                do {
                    try self.specialStorage.updateSettings { $0.confirmBeforeClearAllSlots = false }
                    self.specialSlotSettings.confirmBeforeClearAllSlots = false
                } catch {
                    NSLog("[ClipSlots] update confirmBeforeClearAllSlots failed: \(ApplicationDiagnostics.error(error))")
                }
            }
            self.clearAllSlotsInCurrentSpecialSlot()
        }

        guard let window = sheetHostWindow() else {
            let response = alert.runModal()
            guard response == .alertFirstButtonReturn else { return }
            onConfirm(checkbox)
            return
        }
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            onConfirm(checkbox)
        }
    }

    func clearAllSlotsInCurrentSpecialSlot() {
        let activeId = currentSpecialSlotId
        // UNDO-1 (v2.10.95): 清空整组算「一步」，且撤销后 10 个槽位的内容要全部返回 → 快照抓整组，
        // 并把全部槽位的外置附件字节内联进快照（clearAll 会物理删除整个组目录）。
        guard captureUndoSnapshot(title: "清空槽位组「\(currentSpecialSlot?.name ?? activeId)」", affectedSlots: nil) else { return }
        suppressWatcher() // v2.9.4 (#2): self-write
        cancelPendingClipboardRestore()

        ThumbnailProvider.shared.invalidateSpecialSlot(specialSlotId: activeId)

        do {
            // write guard removed (no timer)
            // defer removed (no timer)

            try specialStorage.clearAllSlots(in: activeId)

            var emptySlots: [Int: SlotContent] = [:]
            for slot in 1...config.slots {
                emptySlots[slot] = SlotContent()
            }

            slots = emptySlots
            labels = [:]
            loadedSpecialSlotId = activeId
            refreshTrigger = UUID()

            NSLog("[ClipSlots] CLEAR ALL specialSlot=\(activeId)")
        } catch {
            NSLog("[ClipSlots] CLEAR ALL failed specialSlot=\(activeId) error=\(ApplicationDiagnostics.error(error))")
            showAlert(message: "清空失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Paste All Slots

    private func orderedNonEmptySlots() -> [(slot: Int, content: SlotContent)] {
        (1...config.slots).compactMap { slot in
            let content = contentForSlot(slot)
            return content.isEmpty ? nil : (slot, content)
        }
    }

    // v2.7.58: radial group-hover preview support.
    func firstNonEmptySlotContent(pageId: String, specialSlotId: String) -> SlotContent? {
        for slot in 1...config.slots {
            let content = specialStorage.get(slot, in: specialSlotId)
            if !content.isEmpty { return content }
        }
        return nil
    }

    // v2.7.59: right-top realtime preview needs both content and its original slot.
    func firstNonEmptySlotSnapshot(pageId: String, specialSlotId: String) -> (slot: Int, content: SlotContent)? {
        for slot in 1...config.slots {
            // PERF-3 (v2.10.84): 先用廉价探针筛掉空槽，避免为「找第一个非空槽」而把前面每个空槽的
            // 完整 payload 都读进来。`isEmpty(_:in:)` 是 SpecialSlotStorage 专为热路径提供的探测
            // （指纹命中内存缓存时零文件系统操作、且常规路径不抢跨进程 flock），而 `get(_:in:)` 会在
            // storageLock 下读取整个槽位内容（含附件字节）。
            //
            // 为什么这条路径值得优化：本方法在环形菜单 hover 每次切换扇区时于**主线程**同步调用
            // （RadialMenuView.hoveredPreviewPayload），原实现最多触发 config.slots 次全量读盘 +
            // flock，是「划过环形菜单发粘」的直接来源。
            //
            // 语义完全不变：探针在 UNKNOWN 降级态会保守报「非空」，因此这里仍以 `get()` 的真实结果
            // 作最终判定——探针说空就跳过，说非空则读全量并再次校验 `!content.isEmpty` 才返回。
            if specialStorage.isEmpty(slot, in: specialSlotId) { continue }
            let content = specialStorage.get(slot, in: specialSlotId)
            if !content.isEmpty { return (slot, content) }
        }
        return nil
    }

    func pasteAllSlotsWithConfirmation() {
        let items = orderedNonEmptySlots()

        guard !items.isEmpty else {
            showAlert(message: "当前槽位组没有可粘贴的内容")
            return
        }

        if specialSlotSettings.confirmBeforePasteAllSlots {
            let alert = NSAlert()
            alert.messageText = "按序粘贴全部槽位？"
            alert.informativeText = "将按 1 到 \(config.slots) 的顺序，粘贴「\(currentSpecialSlot?.name ?? currentSpecialSlotId)」中的 \(items.count) 个非空槽位。"
            alert.addButton(withTitle: "开始粘贴")
            alert.addButton(withTitle: "取消")

            let checkbox = NSButton(checkboxWithTitle: "不再提醒", target: nil, action: nil)
            alert.accessoryView = checkbox

            // MT-3 (v2.10.30): 原 alert.runModal() 会阻塞主 run loop。改为非阻塞 sheet，确认后的粘贴动作
            // 移到完成闭包里执行（并 return 以跳过下方无条件调用）；取不到宿主窗口时回退 runModal()。
            let onConfirm: (NSButton) -> Void = { [weak self] checkbox in
                guard let self = self else { return }
                if checkbox.state == .on {
                    do {
                        try self.specialStorage.updateSettings { $0.confirmBeforePasteAllSlots = false }
                        self.specialSlotSettings.confirmBeforePasteAllSlots = false
                    } catch {
                        NSLog("[ClipSlots] update confirmBeforePasteAllSlots failed: \(ApplicationDiagnostics.error(error))")
                    }
                }
                self.pasteAllSlotsFromUI()
            }

            guard let window = sheetHostWindow() else {
                let response = alert.runModal()
                guard response == .alertFirstButtonReturn else { return }
                onConfirm(checkbox)
                return
            }
            alert.beginSheetModal(for: window) { response in
                guard response == .alertFirstButtonReturn else { return }
                onConfirm(checkbox)
            }
            return
        }

        pasteAllSlotsFromUI()
    }

    func pasteAllSlotsFromUI() {
        guard let target = lastNonClipSlotsApp else {
            showAlert(message: "没有可粘贴的目标应用。请先切换到目标应用后再试。")
            return
        }
        pasteAllSlotsToApp(targetApp: target)
    }

    func pasteAllSlotsToApp(targetApp: NSRunningApplication?) {
        let items = orderedNonEmptySlots()

        guard !items.isEmpty else {
            NSLog("[ClipSlots] pasteAll ignored: no content specialSlot=\(currentSpecialSlotId)")
            return
        }

        // P1-2 (v2.10.6): 「粘贴全部」改走带代数号(generation)守卫的统一执行器 runSequentialPaste
        // （经由 pasteSlotChainSequentially）。旧的 pasteItemsSequentially 是一条无中止守卫的递归
        // 链，快速重触发 / 中途切组会与旧序列交织错乱、乱序粘贴。runSequentialPaste 每次开跑都会
        // 领取新的 generation 令牌并作废在飞的旧序列，且统一处理 AX 权限、目标应用激活与剪贴板还原。
        let cleanTarget: NSRunningApplication?
        if isSelfApp(targetApp) {
            cleanTarget = lastNonClipSlotsApp
        } else {
            cleanTarget = targetApp ?? lastNonClipSlotsApp
        }

        let slotNumbers = items.map { $0.slot }
        let count = slotNumbers.count
        pasteSlotChainSequentially(
            slotNumbers,
            noticeTitle: "已粘贴全部 \(count) 个槽位",
            noticeSubtitle: "按顺序依次粘贴",
            activeId: currentSpecialSlotId,
            targetApp: cleanTarget
        )
    }

    // MARK: - Slot Loading

    private struct PreviewFingerprint: Equatable {
        let contentKey: String
        let bytesAndSource: Int
    }
    // Retain the last observed source metadata across group switches so a
    // same-path external edit also invalidates a cached preview on returning.
    private var previewFingerprints: [String: [Int: PreviewFingerprint]] = [:]
    private var previewRevisions: [String: [Int: Int]] = [:]

    /// Rendering-only generation. Never used to authorize storage writes.
    func slotPreviewRevision(_ slot: Int, groupID: String) -> Int {
        previewRevisions[groupID]?[slot] ?? 0
    }

    private func acceptPreviewFingerprints(_ next: [Int: PreviewFingerprint], groupID: String) {
        let previousGroup = previewFingerprints[groupID] ?? [:]
        for (slot, fingerprint) in next {
            // Normal writes already change thumbnailKey. Only an in-place
            // external edit with unchanged metadata needs explicit invalidation.
            if let previous = previousGroup[slot],
               previous.contentKey == fingerprint.contentKey,
               previous.bytesAndSource != fingerprint.bytesAndSource {
                ThumbnailProvider.shared.invalidateSlot(specialSlotId: groupID, slot: slot)
                previewRevisions[groupID, default: [:]][slot, default: 0] &+= 1
            }
        }
        previewFingerprints[groupID] = next
    }

    /// Runs on the snapshot reader, before publishing. File metadata checks do
    /// not read media bytes; rich-text/inline payloads are already in SlotContent.
    private func previewFingerprint(_ content: SlotContent, slot: Int, groupID: String) -> PreviewFingerprint {
        var hasher = Hasher()
        for group in content.items {
            hasher.combine(group.count)
            for item in group { hasher.combine(item.type); hasher.combine(item.data) }
        }
        hasher.combine(content.htmlSource)
        hasher.combine(content.manualThumbnailId)
        var urls = content.detectedFileURLs
        if content.hasManualThumbnail,
           let url = canvasStorage(groupId: groupID).manualThumbnailURL(slot, in: groupID) { urls.append(url) }
        for url in urls {
            hasher.combine(url.path)
            var info = stat()
            let result = stat(url.path, &info)
            hasher.combine(result)
            if result == 0 {
                hasher.combine(info.st_dev); hasher.combine(info.st_ino); hasher.combine(info.st_size)
                hasher.combine(info.st_mtimespec.tv_sec); hasher.combine(info.st_mtimespec.tv_nsec)
                hasher.combine(info.st_ctimespec.tv_sec); hasher.combine(info.st_ctimespec.tv_nsec)
            }
        }
        return PreviewFingerprint(contentKey: content.thumbnailKey(specialSlotId: groupID, slot: slot),
                                  bytesAndSource: hasher.finalize())
    }

    func loadSlots() {
        let activeId = currentSpecialSlotId
        NSLog("[ClipSlots] loadSlots activeSpecialSlotId=\(activeId)")
        // P0-1 (v2.10.30): 磁盘重读逻辑抽到 readSlotsSnapshot（纯函数，不触碰 @Published）。
        // 同步路径（init / 显式切组）保持原样：读完立即在主线程赋值 @Published。
        let snapshot = readSlotsSnapshot(for: activeId)
        // v2.10.52 (perf 第四批): 增量 diff 提交——快照与内存等价则跳过赋值，不触发重绘。
        acceptPreviewFingerprints(snapshot.previews, groupID: activeId)
        applySlotsSnapshot(snapshot.slots, labels: snapshot.labels)
        loadedSpecialSlotId = activeId
    }

    // APP-2 (v2.10.32): async variant of loadSlots() for the GROUP-SWITCH path. loadSlots() does
    // N per-slot cross-process flock reads (each up to ~5s under lock contention); running it
    // synchronously on the main thread froze the entire GUI when switching groups while the CLI
    // was writing in batch. The switch functions already clear slots/labels and update the
    // title/@Published selection synchronously (instant visual feedback), and the follow-up
    // recomputeAutoPreviews()/loadConnectionMapForCurrentGroup() do NOT read the in-memory `slots`
    // dict, so the heavy disk read can move to a background queue and back-fill slots/labels when
    // done. Reuses the shared reloadGeneration stamp (also bumped by reloadAllAsync) so a rapid
    // A→B→A switch — or a concurrent watcher reload — can never let an older read clobber the
    // newer group's state.
    private func loadSlotsAsync(onCommit: (() -> Void)? = nil) {
        if transientUI.isNavigationPending {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.loadSlotsAsync(onCommit: onCommit)
            }
            return
        }
        let activeId = currentSpecialSlotId
        reloadGeneration &+= 1
        let gen = reloadGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let snapshot = PerfMonitor.measure("切组.后台读盘") { self.readSlotsSnapshot(for: activeId) }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard activeId == self.currentSpecialSlotId, gen == self.reloadGeneration else {
                    NSLog("[ClipSlots] loadSlotsAsync: dropping stale/superseded snapshot for \(activeId)")
                    return
                }
                let perfCommitT0 = PerfMonitor.begin()
                // v2.10.47: 丝滑切组——旧组内容一直显示到此刻（切组时未清空），新数据就绪后连同关闭
                // 切组遮罩一起淡入替换（0.16s），消除「先闪空槽位」的中间态。onCommit 承接旧组缩略图缓存
                // 失效等收尾（此时已切走旧内容，安全）。
                self.acceptPreviewFingerprints(snapshot.previews, groupID: activeId)
                self.applySlotsSnapshot(snapshot.slots, labels: snapshot.labels)
                // v2.10.74: 新数据已提交——作废在途的 80ms 延迟置位（缓存命中不出现遮罩），
                // 若遮罩已显示（真异步等待路径）则正常关闭。
                self.endGroupSwitchTransition()
                self.loadedSpecialSlotId = activeId
                self.refreshTrigger = UUID()
                // v2.10.86（修复「切到一个组时全部槽位停在占位图，切走再切回才加载」）：
                // 新 slots 刚提交完，这里给缩略图层补一次「进入组」收尾刷新。它只清进入组的失败态
                // 并触发一次变更通知，**不清任何缓存**，所以 PERF-1（跨组常驻缓存）收益完整保留。
                // 这补回了 v2.10.83 之前由 onCommit 的 invalidateSpecialSlot(oldId) 顺带提供的
                // 「提交后一个 tick 再通知一次」，同时恢复了「偶发解码失败可在切组时自愈」的行为。
                ThumbnailProvider.shared.refreshAfterGroupSwitch(specialSlotId: activeId)
                onCommit?()
                PerfMonitor.end("切组.主线程提交段", since: perfCommitT0)
            }

        }
    }

    // P0-1 (v2.10.30): 逐槽磁盘读取（每次 get/getLabel 需拿跨进程 flock，最长阻塞 ~5s）。抽为纯函数
    // 返回局部字典，不做任何 @Published 赋值，便于在后台队列调用（见 reloadAllAsync），避免 watcher
    // 触发的 reload 在主线程上被 flock 阻塞导致 GUI 卡死（转圈）。
    private func readSlotsSnapshot(for activeId: String) -> (slots: [Int: SlotContent], labels: [Int: String],
                                                           previews: [Int: PreviewFingerprint]) {
        var result: [Int: SlotContent] = [:]
        var labelMap: [Int: String] = [:]
        var previews: [Int: PreviewFingerprint] = [:]
        // P2-7 (v2.10.7): 配置损坏导致 config.slots==0 时，1...0 闭区间会 fatalError；改用 stride 空迭代。
        for slot in stride(from: 1, through: config.slots, by: 1) {
            let content = specialStorage.get(slot, in: activeId)
            result[slot] = content
            previews[slot] = previewFingerprint(content, slot: slot, groupID: activeId)
            if let label = specialStorage.getLabel(slot, in: activeId), !label.isEmpty {
                labelMap[slot] = label
            }
        }
        return (result, labelMap, previews)
    }

    // MARK: - Slots snapshot commit (v2.10.52 · perf 第四批 · slots 增量 diff)

    /// 把「新读到的 slots/labels 快照」提交到 @Published 内存态——但只在真正发生变化时才赋值。
    ///
    /// 背景：此前所有 reload / 切组路径都无条件执行 `slots = snapshot.slots`。即便磁盘内容与内存
    /// 完全一致（FSEvents watcher 的自写回声、无关文件变更触发的整树 reload、A→A 重复切组等），
    /// 也会触发 slots 的 @Published 全量替换：`slots.didSet` 重算内容签名、`objectWillChange`
    /// 发射并令观察 store 的整棵 ContentView.body 与全部槽位卡片重绘。这类「无变化 reload」在
    /// 后台同步 / CLI 写盘场景相当常见，是纯浪费。
    ///
    /// 现改为按槽位 id（contentId + updatedAt）逐槽对比：快照与内存等价则直接跳过、不赋值、不
    /// 重绘；确有变化时仍一次性整体赋值（保持 didSet 只重算一次签名，避免逐槽赋值引发 N 次
    /// 签名重算）。labels 用值相等判定。返回值表示本次是否实际提交了变更。
    @discardableResult
    private func applySlotsSnapshot(_ newSlots: [Int: SlotContent], labels newLabels: [Int: String]) -> Bool {
        let slotsChanged = !Self.slotsSnapshotEqual(slots, newSlots)
        let labelsChanged = labels != newLabels
        if slotsChanged { slots = newSlots }
        if labelsChanged { labels = newLabels }
        return slotsChanged || labelsChanged
    }

    /// 按槽位 id（contentId + updatedAt）判定两份 slots 快照是否内容等价。
    ///
    /// SlotContent 未实现 Equatable（含 Data 附件，逐字节全等比较昂贵且无必要），而 contentId /
    /// updatedAt 在每次 save/overwrite 都会刷新，是内容变化的稳定判据；空槽的 contentId 由存储层
    /// 缓存保持稳定（同一实例的重复读返回同一 SlotContent）。即便某路径下 contentId 偶发不稳定，
    /// 也只会退化为「判为不等 → 照旧全量赋值」（原行为），不会漏更、无正确性风险。
    private static func slotsSnapshotEqual(_ a: [Int: SlotContent], _ b: [Int: SlotContent]) -> Bool {
        guard a.count == b.count else { return false }
        for (slot, ac) in a {
            guard let bc = b[slot] else { return false }
            if ac.contentId != bc.contentId || ac.updatedAt != bc.updatedAt { return false }
        }
        return true
    }

    /// Show a transient toast message that auto-dismisses after 1.2s.
    private func showToast(_ message: String, duration: TimeInterval = 1.2) {
        // v2.10.52: 瞬态状态迁至 transientUI（独立 ObservableObject），不再触发主 store 重绘。
        transientUI.toastMessage = message
        let captured = message
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            if self?.transientUI.toastMessage == captured {
                self?.transientUI.toastMessage = nil
            }
        }
    }

    /// v2.6.2: Show a floating notice with icon/title/subtitle, auto-dismiss.
    ///
    /// v2.11.7 hotfix13 —— **单通道投递**，修复「同一次保存弹出两张一模一样的卡片」。
    ///
    /// 原实现无条件同时点亮两个渲染通道：`transientUI.floatingNotice`（主窗口内的 SwiftUI 覆盖层）
    /// 与 `FloatingNoticeWindowController`（跨 App 可见的 HUD 面板）。后者是 v2.6.3 为「热键从
    /// Finder 存图、主窗口不在前台」补的，但它没有配套的「窗口在前台就不用 HUD」判断，于是最常见
    /// 的「人就在 App 里点保存」场景下两张卡片同时出现 —— 业务侧只调了一次，重复发生在渲染层。
    ///
    /// 现在由 `NoticePresentationRouter` 按窗口可见性选出**唯一**通道，并且切换到某一通道时主动
    /// 关掉另一通道的残留（上一条 HUD 还没到点自动消失时，新的一条可能选了窗内通道，两张会短暂叠住）。
    func showFloatingNotice(_ notice: FloatingNotice, duration: TimeInterval = 2.0) {
        let state = NoticeWindowState.current()
        let channel = NoticePresentationRouter.channel(for: state)
        // 只在弹通知时打一行：以后再有人报「弹了两个 / 一个都没弹」，看这行就能定位是哪条通道。
        NSLog("[ClipSlots] notice channel=\(channel.rawValue) active=\(state.appActive) visible=\(state.mainWindowVisible) mini=\(state.mainWindowMiniaturized) occluded=\(state.mainWindowOccluded) title=\(notice.title)")
        switch channel {
        case .inline:
            // 窗内通道：先掐掉可能还挂在屏幕上的 HUD，保证同一时刻只有一张卡片。
            FloatingNoticeWindowController.shared.dismiss()
            // v2.10.52: 瞬态状态迁至 transientUI（独立 ObservableObject），不再触发主 store 重绘。
            transientUI.floatingNotice = notice
            let noticeId = notice.id
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
                if self?.transientUI.floatingNotice?.id == noticeId {
                    self?.transientUI.floatingNotice = nil
                }
            }
        case .hud:
            // HUD 通道：主窗口看不见（热键场景 / 最小化 / 被完全遮挡）。窗内状态置空，
            // 避免用户切回来时看到一张早该消失的卡片。
            transientUI.floatingNotice = nil
            FloatingNoticeWindowController.shared.show(notice: notice, duration: duration)
        }
    }

    /// v2.7.2: Public accessor for node canvas.
    func slotContent(for slot: Int) -> SlotContent {
        contentForSlot(slot)
    }

    /// Returns slot content: in-memory state first (only if it belongs to current special slot), fallback to disk.
    private func contentForSlot(_ slot: Int) -> SlotContent {
        let activeId = currentSpecialSlotId

        // Only trust memory cache if it belongs to the currently active special slot.
        if loadedSpecialSlotId == activeId, let inMemory = slots[slot], !inMemory.isEmpty {
            return inMemory
        }

        let stored = specialStorage.get(slot, in: activeId)
        return stored
    }

    /// P1-01 (v2.10.45): UNKNOWN-aware variant of `contentForSlot` for read-modify-write paths
    /// that carry over existing attachments (updateTextSlot / updateHTMLSlot / saveHTMLToSlot).
    /// Returns nil ONLY when the authoritative disk state is genuinely UNKNOWN (cross-process
    /// lock busy AND this slot never cached). The memory-cache-hit path never returns nil.
    /// Callers MUST abort the write on nil: overwriting with a blank placeholder would let the
    /// staging→atomic-swap drop the externalized `attachments/` bytes permanently (no inline
    /// `data` fallback exists after externalization).
    private func contentForSlotOrUnknown(_ slot: Int) -> SlotContent? {
        let activeId = currentSpecialSlotId
        if loadedSpecialSlotId == activeId, let inMemory = slots[slot], !inMemory.isEmpty {
            return inMemory
        }
        return specialStorage.getOrUnknown(slot, in: activeId)
    }

    // MARK: - v2.7.65 Slot Attachments (node canvas)

    /// Attachments of a slot in the currently active group.
    func attachments(for slot: Int) -> [SlotContent.SlotAttachment] {
        specialStorage.get(slot, in: currentSpecialSlotId).attachments
    }

    /// Persist the attachment list for a slot in the currently active group and
    /// refresh in-memory state so the node canvas updates immediately.
    func setAttachments(_ attachments: [SlotContent.SlotAttachment], for slot: Int) {
        let activeId = currentSpecialSlotId
        guard canvasTextDocuments["\(activeId)#\(slot)"]?.flush() != false else { return }
        suppressWatcher() // v2.9.4 (#2): self-write
        // P1-1 (v2.10.36): 修复 v2.10.35 P1-4 引入的附件 lost-update 回归。
        // 上一版把 get + set 整体挪到 slotWriteQueue，并把内存视图 slots[slot] 的更新推迟到「异步写盘完成
        // 回主线程之后」。这段窗口里 in-memory slots[slot] 仍是旧附件，而 App 其它写盘路径
        // （persistCurrentSpecialSlotData / updateTextSlot / saveHTMLToSlot 等）都是「主线程抓 slots 快照 →
        // 整份 content 落盘」，且靠 contentForSlot(优先读内存) 来「保留」附件。于是窗口内一旦触发这些路径，
        // 就会用缺新附件的陈旧快照把刚写进磁盘的附件覆盖掉（串行队列 FIFO 让陈旧写稳定最后落盘 → 稳定丢失），
        // 在写盘队列拥塞（CLI 批量写 / 另一实例持锁 ~5s）时窗口最长、最易复现。
        // 修法：主线程先做同步「乐观内存更新」——用 contentForSlot 取当前最新内容（common case 命中内存、无
        // flock，成本极低）替换 attachments 后立即写回 slots[slot]，关闭 lost-update 窗口；磁盘写盘仍走
        // slotWriteQueue 异步串行（保序、last-write-wins、不卡主线程），保留 P1-4 的防 Beachball 收益。
        var content = contentForSlot(slot)
        let previousContent = content // P2-1 (v2.10.54): 乐观更新前的旧内容快照，写盘失败时回滚用。
        // UNDO-1 (v2.10.95): 改附件（节点画布增删附件）算一步撤销。旧附件字节仍在磁盘（set 会重新克隆），
        // 故无需 materialize。
        guard captureUndoSnapshot(title: "修改槽位 \(slot) 附件", affectedSlots: [slot]) else { return }
        content.attachments = attachments
        // P1-2 (v2.10.53): 同 updateHTMLSlot——复用旧 content 仅改 attachments 却不刷新身份字段，会破坏
        // v2.10.52 增量 diff（slotsSnapshotEqual 以 contentId+updatedAt 判等）的「内容变则 id/时间戳变」不变量，
        // 令跨进程/多实例改附件后本进程 UI（网格/预览/附件列表）陈旧、搜索计数不更新。改附件后统一刷新身份字段。
        content.contentId = UUID().uuidString
        content.updatedAt = Date().timeIntervalSince1970
        if loadedSpecialSlotId == activeId {
            slots[slot] = content
        }
        refreshTrigger = UUID()
        let toWrite = content
        slotWriteQueue.async { [weak self] in
            guard let self = self else { return }
            let success = self.specialStorage.set(slot, content: toWrite, in: activeId)
            // P2-1 (v2.10.54): 写盘失败时回滚乐观内存更新，避免内存（已含新附件）与磁盘（仍是旧附件）
            // 长期不一致。仅当仍停留在同组、且内存快照确为本次写入的值（未被后续写入覆盖）时才回滚。
            if !success {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    if self.loadedSpecialSlotId == activeId,
                       self.slots[slot]?.contentId == toWrite.contentId {
                        self.slots[slot] = previousContent
                        self.refreshTrigger = UUID()
                    }
                    NSLog("[ClipSlots] setAttachments 写盘失败，已回滚内存 specialSlot=\(activeId) slot=\(slot)")
                    self.showFloatingNotice(FloatingNotice(
                        title: "附件保存失败",
                        subtitle: "槽位 \(slot) 写入失败，已回滚",
                        iconName: "xmark.circle.fill",
                        kind: .error
                    ), duration: 2.5)
                }
            }
        }
    }

    private func isSelfApp(_ app: NSRunningApplication?) -> Bool {
        guard let app = app else { return false }
        return app.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    private func cancelPendingClipboardRestore(restoreImmediately: Bool = true) {
        if restoreImmediately, let content = pendingClipboardRestoreContent {
            _ = clipboard.restore(content)
        }
        pendingClipboardRestoreContent = nil
        pendingClipboardRestore?.cancel()
        pendingClipboardRestore = nil
    }

    private func cancelPendingPasteOperations(restoreClipboard: Bool = true) {
        pendingPasteWorkItem?.cancel()
        pendingPasteWorkItem = nil
        abortInFlightSequence(restoreClipboard: restoreClipboard)
        cancelPendingClipboardRestore(restoreImmediately: restoreClipboard)
    }

    /// v2.8.1 (P0-1): synchronously supersede any in-flight sequential paste. Bumps
    /// the generation token (so scheduled recursion steps become no-ops), optionally
    /// restores that sequence's captured clipboard, and cleans its temp image files.
    private func abortInFlightSequence(restoreClipboard: Bool) {
        pasteSequenceGeneration &+= 1
        if let prev = inFlightSequencePrevious {
            if restoreClipboard { _ = clipboard.restore(prev) }
            inFlightSequencePrevious = nil
        }
        if !inFlightSequenceTempFiles.isEmpty {
            cleanupTempFiles(inFlightSequenceTempFiles)
            inFlightSequenceTempFiles = []
        }
    }

    private func promptAccessibilityPermissionIfNeeded() {
        DispatchQueue.main.async { AccessibilityPermissionGuide.present() }
    }

    private func waitUntilFrontmost(
        _ app: NSRunningApplication,
        timeout: TimeInterval = 1.2,
        interval: TimeInterval = 0.05,
        completion: @escaping (Bool) -> Void
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        func check() {
            let frontmost = NSWorkspace.shared.frontmostApplication
            if frontmost?.processIdentifier == app.processIdentifier {
                completion(true)
                return
            }
            if Date() >= deadline {
                completion(false)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + interval) { check() }
        }
        check()
    }

    // MARK: - Send Keystroke

    /// Explicit Cmd down → V down → V up → Cmd up
    func sendPasteKeystroke() {
        // The original hotkey may have fired before focus moved into a recorder.
        guard !HotKeyManager.shared.isSuspended,
              !HotKeyManager.isShortcutConfigurationApp(NSWorkspace.shared.frontmostApplication?.bundleIdentifier),
              !(NSApp.isActive && isSettingsPresented) else { return }
        guard AXIsProcessTrusted() else {
            NSLog("[ClipSlots] Accessibility permission not granted. Cannot send Cmd+V.")
            promptAccessibilityPermissionIfNeeded()
            return
        }

        let vKey = virtualKeyForCharacterV()
        let commandKey: CGKeyCode = 55
        let src = CGEventSource(stateID: .hidSystemState)

        let cmdDown = CGEvent(keyboardEventSource: src, virtualKey: commandKey, keyDown: true)
        let vDown   = CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: true)
        let vUp     = CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: false)
        let cmdUp   = CGEvent(keyboardEventSource: src, virtualKey: commandKey, keyDown: false)

        vDown?.flags = .maskCommand
        vUp?.flags   = .maskCommand

        cmdDown?.post(tap: .cghidEventTap)
        vDown?.post(tap: .cghidEventTap)
        vUp?.post(tap: .cghidEventTap)
        cmdUp?.post(tap: .cghidEventTap)

        NSLog("[ClipSlots] Sent explicit Cmd+V keystroke, vKey=\(vKey)")
    }

    /// Send explicit Cmd+C keystroke to copy current selection in frontmost app.
    func sendCopyKeystroke() {
        guard !HotKeyManager.shared.isSuspended,
              !HotKeyManager.isShortcutConfigurationApp(NSWorkspace.shared.frontmostApplication?.bundleIdentifier),
              !(NSApp.isActive && isSettingsPresented) else { return }
        guard AXIsProcessTrusted() else {
            NSLog("[ClipSlots] Accessibility permission not granted. Cannot send Cmd+C.")
            promptAccessibilityPermissionIfNeeded()
            return
        }

        let cKey: CGKeyCode = 8
        let commandKey: CGKeyCode = 55
        let src = CGEventSource(stateID: .hidSystemState)

        let cmdDown = CGEvent(keyboardEventSource: src, virtualKey: commandKey, keyDown: true)
        let cDown   = CGEvent(keyboardEventSource: src, virtualKey: cKey, keyDown: true)
        let cUp     = CGEvent(keyboardEventSource: src, virtualKey: cKey, keyDown: false)
        let cmdUp   = CGEvent(keyboardEventSource: src, virtualKey: commandKey, keyDown: false)

        cDown?.flags = .maskCommand
        cUp?.flags   = .maskCommand

        cmdDown?.post(tap: .cghidEventTap)
        cDown?.post(tap: .cghidEventTap)
        cUp?.post(tap: .cghidEventTap)
        cmdUp?.post(tap: .cghidEventTap)

        NSLog("[ClipSlots] Sent explicit Cmd+C keystroke")
    }

    /// Poll until clipboard changeCount differs from `changeCount` or timeout.
    private func waitForClipboardChangeOrDelay(
        from changeCount: Int,
        timeout: TimeInterval = 0.6,
        interval: TimeInterval = 0.03,
        completion: @escaping (Bool) -> Void
    ) {
        let deadline = Date().addingTimeInterval(timeout)

        func check() {
            if NSPasteboard.general.changeCount != changeCount {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { completion(true) }
                return
            }
            if Date() >= deadline {
                completion(false)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + interval) { check() }
        }
        check()
    }

    /// For global save hotkey: send Cmd+C to copy current selection, wait for clipboard update, then save.
    func captureSelectionAndSaveToSlot(_ slot: Int) {
        guard !isBatchSaving else {
            showToast("正在批量保存，请稍候")
            return
        }
        cancelPendingClipboardRestore()

        guard AXIsProcessTrusted() else {
            NSLog("[ClipSlots] Accessibility permission not granted. Cannot capture selection.")
            promptAccessibilityPermissionIfNeeded()
            return
        }

        let beforeChangeCount = NSPasteboard.general.changeCount
        NSLog("[ClipSlots] captureSelectionAndSaveToSlot requested slot=\(slot), beforeChangeCount=\(beforeChangeCount)")

        sendCopyKeystroke()

        waitForClipboardChangeOrDelay(from: beforeChangeCount, timeout: 0.6, interval: 0.03) { [weak self] changed in
            guard let self = self else { return }

            guard changed else {
                NSLog("[ClipSlots] captureSelectionAndSaveToSlot ignored: clipboard did not change slot=\(slot)")
                self.showFloatingNotice(FloatingNotice(
                    title: "保存失败",
                    subtitle: "没有捕获到内容，请先复制",
                    iconName: "xmark.circle.fill",
                    kind: .error
                ), duration: 2.5)
                return
            }

            let content = self.clipboard.capture()
            guard !content.isEmpty else {
                NSLog("[ClipSlots] captureSelectionAndSaveToSlot ignored: empty capture slot=\(slot)")
                self.showFloatingNotice(FloatingNotice(
                    title: "保存失败",
                    subtitle: "没有可保存的内容",
                    iconName: "xmark.circle.fill",
                    kind: .error
                ), duration: 2.5)
                return
            }

            // v2.6.1: Overwrite confirmation (was bypassed in v2.6.0)
            let existing = self.contentForSlot(slot)
            if !existing.isEmpty && !UserDefaults.standard.skipOverwriteConfirmation {
                let alert = NSAlert()
                alert.messageText = "覆盖槽位 \(slot)？"
                alert.informativeText = "槽位 \(slot) 已有内容，继续保存会替换原内容。"
                alert.addButton(withTitle: "覆盖")
                alert.addButton(withTitle: "取消")

                let checkbox = NSButton(checkboxWithTitle: "以后覆盖时不再提醒", target: nil, action: nil)
                alert.accessoryView = checkbox

                // MT-3 (v2.10.30): 原 alert.runModal() 会阻塞主 run loop。改为非阻塞 sheet；确认后的保存动作
                // 移到完成闭包（并 return 跳过下方无条件保存）；取不到宿主窗口时回退 runModal()。
                let onConfirm: (NSButton) -> Void = { [weak self] checkbox in
                    guard let self = self else { return }
                    if checkbox.state == .on {
                        UserDefaults.standard.set(true, forKey: UserPreferenceKeys.skipOverwriteConfirmation)
                    }
                    self.handleCapturedContentForSave(content, targetSlot: slot)
                }

                guard let window = self.sheetHostWindow() else {
                    let response = alert.runModal()
                    guard response == .alertFirstButtonReturn else {
                        NSLog("[ClipSlots] SAVE cancelled by user slot=\(slot)")
                        return
                    }
                    onConfirm(checkbox)
                    return
                }
                alert.beginSheetModal(for: window) { response in
                    guard response == .alertFirstButtonReturn else {
                        NSLog("[ClipSlots] SAVE cancelled by user slot=\(slot)")
                        return
                    }
                    onConfirm(checkbox)
                }
                return
            }

            self.handleCapturedContentForSave(content, targetSlot: slot)
        }
    }

    // MARK: - Save (lightweight, synchronous)

    func saveToSlot(_ slot: Int) {
        guard !isBatchSaving else {
            showToast("正在批量保存，请稍候")
            return
        }
        cancelPendingClipboardRestore()

        let content = clipboard.capture()
        guard !content.isEmpty else {
            saveBlankTextForEmptyClipboard(slot, captured: content)
            return
        }

        // Check for overwrite confirmation
        let existing = contentForSlot(slot)
        if !existing.isEmpty && !UserDefaults.standard.skipOverwriteConfirmation {
            let alert = NSAlert()
            alert.messageText = "覆盖槽位 \(slot)？"
            alert.informativeText = "槽位 \(slot) 已有内容，继续保存会替换原内容。"
            alert.addButton(withTitle: "覆盖")
            alert.addButton(withTitle: "取消")

            let checkbox = NSButton(checkboxWithTitle: "以后覆盖时不再提醒", target: nil, action: nil)
            alert.accessoryView = checkbox

            // MT-3 (v2.10.30): 与 captureSelectionAndSaveToSlot 的覆盖确认同构——把阻塞的 runModal 改成非阻塞
            // sheet；确认后的保存移到完成闭包（并 return 跳过下方无条件保存）；无宿主窗口时回退 runModal()。
            let onConfirm: (NSButton) -> Void = { [weak self] checkbox in
                guard let self = self else { return }
                if checkbox.state == .on {
                    UserDefaults.standard.set(true, forKey: UserPreferenceKeys.skipOverwriteConfirmation)
                }
                self.handleCapturedContentForSave(content, targetSlot: slot)
            }

            guard let window = sheetHostWindow() else {
                let response = alert.runModal()
                guard response == .alertFirstButtonReturn else {
                    NSLog("[ClipSlots] SAVE cancelled by user slot=\(slot)")
                    return
                }
                onConfirm(checkbox)
                return
            }
            alert.beginSheetModal(for: window) { response in
                guard response == .alertFirstButtonReturn else {
                    NSLog("[ClipSlots] SAVE cancelled by user slot=\(slot)")
                    return
                }
                onConfirm(checkbox)
            }
            return
        }

        handleCapturedContentForSave(content, targetSlot: slot)
    }

    /// 空槽保存与提示文案恢复计划 P2（v2.17.107）：手动保存遇到空剪贴板时，
    /// 仅在「剪贴板确认为空 + 目标槽位确认为空」时创建零字节「空白文本」占用槽位，
    /// 让用户随后可点「编辑」直接输入。其余情况一律不写入：
    /// - 剪贴板读取失败/无法确认（capturedEmpty == false）→ 提示重试；
    /// - 槽位状态 UNKNOWN（锁繁忙且无缓存）→ 提示稍后重试；
    /// - 目标已有正文、附件或已创建的空白文本 → 不覆盖（重复点击也不会重复创建/刷新时间/加撤销）。
    /// 自动存储 / 自动捕获 / 批量导入不经过本路径，空剪贴板时行为不变。
    func saveBlankTextForEmptyClipboard(_ slot: Int, captured: SlotContent) {
        guard captured.capturedEmpty else {
            NSLog("[ClipSlots] SAVE ignored: clipboard unreadable slot=\(slot)")
            showFloatingNotice(FloatingNotice(title: "无法读取剪贴板", subtitle: "请重试",
                                              iconName: "exclamationmark.triangle.fill", kind: .warning))
            return
        }
        guard let existing = contentForSlotOrUnknown(slot) else {
            NSLog("[ClipSlots] SAVE blank aborted: slot \(slot) state UNKNOWN")
            showFloatingNotice(FloatingNotice(title: "存储繁忙", subtitle: "槽位 \(slot) 暂不可写，请稍后重试",
                                              iconName: "exclamationmark.triangle.fill", kind: .warning))
            return
        }
        guard existing.isEmpty else {
            NSLog("[ClipSlots] SAVE ignored: clipboard empty, slot \(slot) occupied (blank=\(existing.isBlankText))")
            showFloatingNotice(FloatingNotice(title: "剪贴板为空", subtitle: "未覆盖现有内容",
                                              iconName: "doc.on.clipboard", kind: .warning))
            return
        }
        var blank = SlotContent.blankText()
        // 保留空槽上已有的标题与手动封面（标签由存储层从磁盘保活）。
        blank.label = existing.label
        blank.manualThumbnailId = existing.manualThumbnailId
        NSLog("[ClipSlots] SAVE blank text slot=\(slot)")
        handleCapturedContentForSave(blank, targetSlot: slot)
    }

    // MARK: - Copy (lightweight)

    func copySlot(_ slot: Int) {
        cancelPendingClipboardRestore()

        let content = contentForSlot(slot)
        // v2.9.3: copySlot only ever restores the slot BODY (items) to the pasteboard
        // via clipboard.restore, which itself guards on items.isEmpty. Guard on
        // items.isEmpty here (not the unified content.isEmpty) so an attachment-only
        // slot is not falsely reported as "已复制" while restore() actually clears the
        // clipboard. This preserves the exact pre-v2.9.3 body-copy behavior.
        guard !content.items.isEmpty else {
            NSLog("[ClipSlots] COPY ignored: slot \(slot) empty")
            if UserDefaults.standard.showCopyToast {
                showToast("槽位 \(slot) 为空")
            }
            return
        }

        _ = clipboard.restore(content)
        NSLog("[ClipSlots] COPY slot=\(slot) items=\(content.items.count)")

        if UserDefaults.standard.showCopyToast {
            let summary = content.noticeSummary
            showFloatingNotice(FloatingNotice(
                title: "已复制槽位 \(slot)",
                subtitle: "\(summary.typeTitle) · \(summary.detail)",
                iconName: summary.iconName,
                kind: .info
            ))
        }
    }

    // MARK: - Simple Paste (hotkeys, menu)

    func pasteSlot(_ slot: Int, suppressAutoAdvance: Bool = false, onCommitted: ((_ committedSlot: Int) -> Void)? = nil) {
        let activeId = activeHotkeySpecialSlotId

        NSLog("[ClipSlots] pasteSlot instanceID=\(instanceID) slot=\(slot) activeSpecialSlotId=\(activeId) loadedSpecialSlotId=\(loadedSpecialSlotId ?? "nil")")

        // v2.7.0: Chain paste check (hotkey path)
        if isSlotConnectionEnabled {
            let chain = currentConnectionMap.chainSlots(startingAt: slot)
            if chain.count > 1 {
                NSLog("[ClipSlots] pasteSlot chain detected, chain=\(chain)")
                // P1-1 (v2.10.6): 旧实现在这里就同步调用 onCommitted?()（早于异步链粘贴），且只把
                // 游标推进到链首，导致链内后续成员下次触发被重复粘贴。现在把回调下沉到 pasteSlotChain
                // 的链尾（Cmd+V 真正发出后），并回传链内最大 slot，使游标一次性跳过整条链的全部成员。
                // P1-2 (v2.10.7): 仅当链为连续递增区间时才把读游标一次性推进到 chain.max()。
                // 非连续链（如 [1,5]）推进到 max 会让中间空档槽被 AutoPasteManager 永久跳过；
                // 此时改为按链首推进，下次自动粘贴从链首的下一个非空槽继续，保证空档不被跳过。
                let sortedChain = chain.sorted()
                let isContiguous = (sortedChain.count > 1)
                    && (sortedChain.last! - sortedChain.first! == sortedChain.count - 1)
                let advanceSlot = isContiguous ? (sortedChain.last ?? slot) : (chain.first ?? slot)
                // CS-2 (v2.10.30): 非连续链在自动粘贴（suppressAutoAdvance）路径下，读游标推进到
                // chain.first 后，链内其余成员会在后续扫描中被再次选中导致重复粘贴。此处在 Cmd+V 真正
                // 提交后的完成闭包内（与 onCommitted 同为主线程）记录本链全部成员为「本轮已粘贴」，之后
                // 自动粘贴扫描经 isNonEmpty 探针把它们视为空跳过；一轮结束（读游标重置）时清空。连续链
                // 因游标已推进到 chain.max 天然跳过全部成员，无需记录。
                let chainGroupId = activeId
                let chainMembers = chain
                pasteSlotChain(chain) { [weak self] in
                    if suppressAutoAdvance && !isContiguous {
                        self?.pastedChainMembersByGroup[chainGroupId, default: []].formUnion(chainMembers)
                    }
                    onCommitted?(advanceSlot)
                }
                return
            }
        }
        
        // v2.8.0 (P0-1/P1-2): Slot attachments auto-chain. If the slot has
        // attachments, paste main content + all attachments in order through the
        // shared central executor, which batches multiple images, restores the
        // original clipboard afterwards, guards against group / app switches, and
        // cleans up any spilled temp image files.
        let content = specialStorage.get(slot, in: activeId)
        if !content.attachments.isEmpty {
            // v2.10.37: 断链本地文件附件（源文件已移动/删除）检测。这些附件在 payload 解析阶段
            // 会被跳过（见 payloadForAttachment / fileURLForFileLikeAttachment 的 fileExists 校验），
            // 这里统计数量以便给出明确提示，杜绝「静默失败」。
            let brokenCount = content.attachments.filter { $0.isBrokenLocalFileRef }.count
            var tempFiles: [URL] = []
            let payloads = slotContentPayloads(slot: slot, activeId: activeId, tempFiles: &tempFiles)
            // 主体为空且全部附件均断链 → 没有任何可粘贴内容，明确报错并终止，不再走空粘贴。
            guard !payloads.isEmpty else {
                cleanupTempFiles(tempFiles)
                showFloatingNotice(FloatingNotice(
                    title: "无法粘贴",
                    subtitle: brokenCount > 0 ? "原始文件已移动或不存在，无法粘贴" : "该槽位没有可粘贴的内容",
                    iconName: "exclamationmark.triangle.fill",
                    kind: brokenCount > 0 ? .error : .info
                ))
                // v2.10.37: 即便无可粘贴内容，也要推进自动粘贴游标，否则游标会永久卡在该断链
                // 槽位（onCommitted 不触发 → 自动粘贴 livelock 卡死）。跳过该槽位继续向后推进。
                onCommitted?(slot)
                return
            }
            let pastedAttachCount = content.attachments.count - brokenCount
            runSequentialPaste(payloads, activeId: activeId, targetApp: nil, tempFiles: tempFiles) { [weak self] in
                self?.recordLastPaste(slot: slot, in: activeId) // v2.9.38: record only after the paste actually succeeds
                if brokenCount > 0 {
                    // 部分附件断链：明确告知已跳过的数量，而非假装全部成功。
                    self?.showFloatingNotice(FloatingNotice(
                        title: "已粘贴主内容 + \(pastedAttachCount) 个附件",
                        subtitle: "\(brokenCount) 个附件的原始文件已移动或不存在，已跳过",
                        iconName: "exclamationmark.triangle.fill",
                        kind: .warning
                    ))
                } else {
                    self?.showFloatingNotice(FloatingNotice(
                        title: "已粘贴主内容 + \(pastedAttachCount) 个附件",
                        subtitle: "主内容与附件已依次粘贴",
                        iconName: "paperclip.circle.fill",
                        kind: .success
                    ))
                }
                self?.completeAutoAdvanceAfterAttachments(afterPasting: slot, in: activeId, suppress: suppressAutoAdvance) // v2.9.37: attachments done → safe to advance
                // P2-4 (v2.10.5): 附件路径确认粘贴完成后再回调，供自动粘贴推进游标。
                onCommitted?(slot)
            }
            return
        }

        guard !content.isEmpty else {
            NSLog("[ClipSlots] pasteSlot ignored: specialSlot=\(activeId) slot=\(slot) empty")
            return
        }

        guard AXIsProcessTrusted() else {
            NSLog("[ClipSlots] Accessibility permission not granted.")
            promptAccessibilityPermissionIfNeeded()
            return
        }

        cancelPendingPasteOperations(restoreClipboard: true)

        let previous = clipboard.capture()
        guard clipboard.restore(content) else {
            NSLog("[ClipSlots] pasteSlot restore failed specialSlot=\(activeId) slot=\(slot)")
            return
        }

        let pasteWorkItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }

            // If user switched special slot before Cmd+V fires, abort this stale paste.
            guard self.currentSpecialSlotId == activeId else {
                NSLog("[ClipSlots] pasteSlot abort stale paste requestedSpecialSlot=\(activeId) current=\(self.currentSpecialSlotId) slot=\(slot)")
                _ = self.clipboard.restore(previous)
                self.pendingPasteWorkItem = nil
                return
            }

            self.sendPasteKeystroke()

            // P2-1 (v2.10.6): recordLastPaste 从「调度前无条件调用」移到这里——只有 stale 守卫
            // 通过、确认要发 Cmd+V 之后才记录一次粘贴，避免因中止路径记录到从未真正发生的粘贴
            // （与附件路径在完成回调里记录的时机保持一致）。
            self.recordLastPaste(slot: slot, in: activeId)

            // P2-4 (v2.10.5): 文本路径确认发送 Cmd+V 之后再回调，供自动粘贴推进读游标。
            // 若上面的 stale 守卫已中止，则不会走到这里，游标不会被错误推进。
            onCommitted?(slot)

            // v2.9.56 fix: auto-advance MUST fire only after the paste keystroke has
            // been sent. Previously maybeAutoAdvance was called synchronously right
            // after scheduling this work item, so for the last non-empty slot it
            // switched groups (changing currentSpecialSlotId) BEFORE this deferred
            // work item ran — tripping the `currentSpecialSlotId == activeId` guard
            // above and aborting the paste as "stale". Text-only slots therefore
            // jumped without ever pasting; attachment slots were unaffected because
            // they advance from the sequential-paste completion callback instead.
            self.maybeAutoAdvance(afterPasting: slot, in: activeId, suppress: suppressAutoAdvance) // v2.9.31 (moved post-keystroke in v2.9.56)

            // v2.10.3 fix: capture the pasteboard changeCount after our own write.
            // If the user copies new content during the 0.8s restore window, the
            // changeCount will differ — skip the restore so we don't clobber the
            // user's freshly copied data (previously surfaced as "复制失效").
            let expectedChangeCount = self.clipboard.changeCount
            let restoreWorkItem = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                defer {
                    self.pendingClipboardRestore = nil
                    self.pendingClipboardRestoreContent = nil
                }
                if self.clipboard.changeCount != expectedChangeCount {
                    NSLog("[ClipSlots] pasteSlot skip clipboard restore: user changed clipboard (expected=\(expectedChangeCount) current=\(self.clipboard.changeCount))")
                    return
                }
                _ = self.clipboard.restore(previous)
            }
            self.pendingClipboardRestoreContent = previous
            self.pendingClipboardRestore = restoreWorkItem
            self.pendingPasteWorkItem = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: restoreWorkItem)
        }

        self.pendingPasteWorkItem = pasteWorkItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: pasteWorkItem)

        NSLog("[ClipSlots] pasteSlot scheduled specialSlot=\(activeId) slot=\(slot) items=\(content.items.count)")
    }

    // MARK: - Radial Paste (targetApp activation + waitUntilFrontmost)

    func pasteSlotToApp(_ slot: Int, targetApp: NSRunningApplication?) {
        let activeId = currentSpecialSlotId

        // v2.7.0: Chain paste check (radial menu / UI path)
        if isSlotConnectionEnabled {
            let chain = currentConnectionMap.chainSlots(startingAt: slot)
            if chain.count > 1 {
                NSLog("[ClipSlots] pasteSlotToApp chain detected, chain=\(chain)")
                pasteSlotChainToApp(chain, targetApp: targetApp)
                return
            }
        }

        // Always read from the currently active special slot on disk.
        let content = specialStorage.get(slot, in: activeId)

        // v2.8.0 (P1-2): radial / UI single-slot paste now carries attachments too,
        // via the same central executor used by the hotkey path.
        if !content.attachments.isEmpty {
            var tempFiles: [URL] = []
            let payloads = slotContentPayloads(slot: slot, activeId: activeId, tempFiles: &tempFiles)
            let attachCount = content.attachments.count
            runSequentialPaste(payloads, activeId: activeId, targetApp: targetApp, tempFiles: tempFiles) { [weak self] in
                self?.recordLastPaste(slot: slot, in: activeId) // v2.9.38: record only after the paste actually succeeds
                self?.showFloatingNotice(FloatingNotice(
                    title: "已粘贴主内容 + \(attachCount) 个附件",
                    subtitle: "主内容与附件已依次粘贴",
                    iconName: "paperclip.circle.fill",
                    kind: .success
                ))
                self?.completeAutoAdvanceAfterAttachments(afterPasting: slot, in: activeId) // v2.9.37: attachments done → safe to advance
            }
            return
        }

        guard !content.isEmpty else {
            NSLog("[ClipSlots] radial paste ignored: specialSlot=\(activeId) slot \(slot) empty")
            return
        }

        recordLastPaste(slot: slot, in: activeId) // v2.9.36

        guard AXIsProcessTrusted() else {
            NSLog("[ClipSlots] Accessibility permission not granted.")
            promptAccessibilityPermissionIfNeeded()
            return
        }

        cancelPendingClipboardRestore()

        let cleanTarget: NSRunningApplication?
        if isSelfApp(targetApp) {
            cleanTarget = lastNonClipSlotsApp
        } else {
            cleanTarget = targetApp ?? lastNonClipSlotsApp
        }

        NSLog("[ClipSlots] PASTE radial specialSlot=\(activeId) slot=\(slot) items=\(content.items.count) targetPresent=\(cleanTarget != nil)")

        let previous = clipboard.capture()

        let performPaste = { [weak self] in
            guard let self = self else { return }

            // Abort if special slot changed while waiting for app activation.
            guard self.currentSpecialSlotId == activeId else {
                NSLog("[ClipSlots] radial paste abort stale paste requestedSpecialSlot=\(activeId) current=\(self.currentSpecialSlotId) slot=\(slot)")
                _ = self.clipboard.restore(previous)
                return
            }

            guard self.clipboard.restore(content) else {
                NSLog("[ClipSlots] radial paste restore failed specialSlot=\(activeId) slot=\(slot)")
                return
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard let self = self else { return }

                guard self.currentSpecialSlotId == activeId else {
                    NSLog("[ClipSlots] radial paste abort stale keystroke requestedSpecialSlot=\(activeId) current=\(self.currentSpecialSlotId) slot=\(slot)")
                    _ = self.clipboard.restore(previous)
                    return
                }

                self.sendPasteKeystroke()

                self.maybeAutoAdvance(afterPasting: slot, in: activeId) // v2.9.31

                let restoreWorkItem = DispatchWorkItem { [weak self] in
                    guard let self = self else { return }
                    _ = self.clipboard.restore(previous)
                    self.pendingClipboardRestore = nil
                    self.pendingClipboardRestoreContent = nil
                }
                self.pendingClipboardRestoreContent = previous
                self.pendingClipboardRestore = restoreWorkItem
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: restoreWorkItem)
            }
        }

        if let app = cleanTarget {
            app.activate(options: [.activateIgnoringOtherApps])
            waitUntilFrontmost(app, timeout: 1.2) { success in
                NSLog("[ClipSlots] radial waitUntilFrontmost success=\(success)")
                performPaste()
            }
        } else {
            performPaste()
        }
    }

    /// UI paste button fallback
    func pasteSlotFromUI(_ slot: Int) {
        guard let target = lastNonClipSlotsApp else {
            NSLog("[ClipSlots] UI paste has no target app, fallback to copy slot \(slot)")
            copySlot(slot)
            return
        }
        pasteSlotToApp(slot, targetApp: target)
    }

    // MARK: - v2.7.0 Connection Map

    func loadConnectionMapForCurrentGroup() {
        guard let pageId = currentPage?.id ?? Optional(currentPageId),
              !pageId.isEmpty else {
            if currentConnectionMap != .empty { currentConnectionMap = .empty }
            return
        }
        let groupId = currentSpecialSlotId
        // v2.10.91 (perf): SlotConnectionMap 是 Equatable，等值时不赋值——绝大多数组都没有连线
        // （.empty == .empty），此前每次切组/每次 watcher reload 都要白发一次 objectWillChange。
        let loaded = SlotConnectionStorage.shared.load(pageId: pageId, groupId: groupId)
        if currentConnectionMap != loaded { currentConnectionMap = loaded }
        NSLog("[ClipSlots] loadConnectionMap edges=\(currentConnectionMap.edges.count) pageId=\(pageId) groupId=\(groupId)")
    }

    func saveConnectionMapForCurrentGroup() {
        guard let pageId = currentPage?.id ?? Optional(currentPageId),
              !pageId.isEmpty else { return }
        SlotConnectionStorage.shared.save(currentConnectionMap, pageId: pageId, groupId: currentSpecialSlotId)
    }

    // MARK: - v2.7.0 Connect / Disconnect

    func connectSlots(fromSlot: Int, fromPort: SlotPort, toSlot: Int, toPort: SlotPort) {
        do {
            var map = currentConnectionMap
            try map.connect(fromSlot: fromSlot, fromPort: fromPort, toSlot: toSlot, toPort: toPort)
            currentConnectionMap = map
            saveConnectionMapForCurrentGroup()

            let chain = map.fullChain(containing: fromSlot)
            showFloatingNotice(FloatingNotice(
                title: "已连接槽位 \(fromSlot) → \(toSlot)",
                subtitle: "当前链路：\(compactChainDescription(chain))",
                iconName: "link.circle.fill",
                kind: .success
            ))
        } catch let error as SlotConnectionError {
            showFloatingNotice(FloatingNotice(
                title: error.noticeTitle,
                subtitle: error.localizedDescription,
                iconName: "exclamationmark.triangle.fill",
                kind: .warning
            ))
        } catch {
            showFloatingNotice(FloatingNotice(
                title: "连接失败",
                subtitle: error.localizedDescription,
                iconName: "xmark.circle.fill",
                kind: .error
            ))
        }
    }

    func disconnectConnectionInvolving(slot: Int, port: SlotPort) {
        var map = currentConnectionMap
        map.disconnectInvolving(slot: slot, port: port)
        currentConnectionMap = map
        saveConnectionMapForCurrentGroup()

        showFloatingNotice(FloatingNotice(
            title: "已断开连接",
            subtitle: "槽位内容未受影响",
            iconName: "link.badge.minus",
            kind: .info
        ))
    }

    // v2.9.20: 按连线 id 断开单条连线（节点画布连线中点 hover 删除入口调用）。
    func disconnectEdge(id: UUID) {
        var map = currentConnectionMap
        map.disconnect(edgeId: id)
        currentConnectionMap = map
        saveConnectionMapForCurrentGroup()

        showFloatingNotice(FloatingNotice(
            title: "已断开连接",
            subtitle: "槽位内容未受影响",
            iconName: "link.badge.minus",
            kind: .info
        ))
    }

    func confirmAndClearCurrentConnections() {
        guard !currentConnectionMap.edges.isEmpty else {
            showFloatingNotice(FloatingNotice(
                title: "没有可清除的连接",
                subtitle: "当前槽位组没有连接",
                iconName: "info.circle.fill",
                kind: .info
            ))
            return
        }

        let alert = NSAlert()
        alert.messageText = "清除当前槽位组所有连接？"
        alert.informativeText = "这只会清除连接关系，不会删除槽位内容。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "清除连接")
        alert.addButton(withTitle: "取消")

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        currentConnectionMap = .empty
        saveConnectionMapForCurrentGroup()

        showFloatingNotice(FloatingNotice(
            title: "已清除连接",
            subtitle: "槽位内容未受影响",
            iconName: "trash.fill",
            kind: .success
        ))
    }

    func toggleConnectionMode() {
        isConnectionModeEnabled.toggle()
        if !isConnectionModeEnabled {
            activeDragConnection = nil
            hoveredPortTarget = nil
        }
    }

    // MARK: - v2.7.0 Port Helpers

    func portColor(for slot: Int) -> Color? {
        guard let colorId = currentConnectionMap.colorId(for: slot) else { return nil }
        return SlotConnectionColor.color(for: colorId)
    }

    func connectedPorts(for slot: Int) -> Set<SlotPort> {
        var result = Set<SlotPort>()
        if let outgoing = currentConnectionMap.edgeFrom(slot: slot) {
            result.insert(outgoing.fromPort)
        }
        if let incoming = currentConnectionMap.edgeTo(slot: slot) {
            result.insert(incoming.toPort)
        }
        return result
    }

    func shouldShowPorts(for slot: Int) -> Bool {
        guard isSlotConnectionEnabled else { return false }
        return isConnectionModeEnabled
            || hoveredSlot == slot
            || activeDragConnection?.fromSlot == slot
            || activeDragConnection?.hoverTarget?.slot == slot
            || currentConnectionMap.colorId(for: slot) != nil
    }

    // MARK: - v2.7.0 Drag Connection

    func beginConnectionDrag(fromSlot: Int, fromPort: SlotPort, startPoint: CGPoint) {
        activeDragConnection = ActiveDragConnection(
            fromSlot: fromSlot,
            fromPort: fromPort,
            currentPoint: startPoint,
            hoverTarget: nil
        )
    }

    func updateConnectionDrag(currentPoint: CGPoint, hoverTarget: SlotPortTarget?) {
        guard var active = activeDragConnection else { return }
        active.currentPoint = currentPoint
        active.hoverTarget = hoverTarget
        activeDragConnection = active
        hoveredPortTarget = hoverTarget
    }

    func endConnectionDrag(target: SlotPortTarget?) {
        guard let active = activeDragConnection else { return }
        defer {
            activeDragConnection = nil
            hoveredPortTarget = nil
        }

        guard let target = target else {
            showFloatingNotice(FloatingNotice(
                title: "连接已取消",
                subtitle: "未选择目标槽位",
                iconName: "xmark.circle.fill",
                kind: .info
            ))
            return
        }

        connectSlots(
            fromSlot: active.fromSlot,
            fromPort: active.fromPort,
            toSlot: target.slot,
            toPort: target.port
        )
    }

    // MARK: - v2.7.0 Chain Paste

    func pasteSlotConsideringConnections(_ slot: Int) {
        guard isSlotConnectionEnabled else {
            pasteSlot(slot)
            return
        }

        let chain = currentConnectionMap.chainSlots(startingAt: slot)
        guard chain.count > 1 else {
            pasteSlot(slot)
            return
        }

        pasteSlotChain(chain)
    }

    // MARK: - v2.7.80 Chain paste with per-slot attachments

    /// True if any slot in the chain carries attachments (read from `activeId`).
    private func chainHasAttachments(_ chain: [Int], activeId: String) -> Bool {
        chain.contains { !specialStorage.get($0, in: activeId).attachments.isEmpty }
    }

    /// v2.8.0: Materialises `content → attachments` payloads for a SINGLE slot,
    /// read from the given group (`activeId`). Multiple image attachments are
    /// coalesced into ONE Finder-style multi-file URL payload (即梦AI batch), while
    /// a single image keeps its inline-bitmap payload (WeChat / rich-text). Any temp
    /// files spilled to disk for in-memory images are appended to `tempFiles` so the
    /// caller can clean them up after the paste (P1-4).
    private func slotContentPayloads(slot: Int, activeId: String, tempFiles: inout [URL]) -> [ChainPastePayload] {
        var result: [ChainPastePayload] = []

        // 1) Main content of the slot.
        let contentPayload = mainContentPayload(slot: slot, activeId: activeId)
        if !contentPayload.isEmpty { result.append(contentPayload) }

        // 2) Attachments belonging to THIS slot only.
        let attachments = specialStorage.get(slot, in: activeId).attachments
        guard !attachments.isEmpty else { return result }

        // v2.8.2: ALL file-like attachments (images + .file videos/documents/…) are
        // now unified. Indices are file-like when they can be resolved to a file URL
        // (image with path/data, or .file with a path); everything else (.text /
        // .url / .reference) is a non-file attachment pasted individually in order.
        let fileLikeIndices = attachments.indices.filter { idx in
            let att = attachments[idx]
            switch att.type {
            case .file:
                return (att.path?.isEmpty == false)
            case .image:
                // P2-01 (v2.10.45): 判空用【廉价谓词】，绝不为 file-like 分类触发 resolveData() 把整份
                // 外置 .bin 读进内存——粘贴含大图/大视频附件时这会造成 2× 内存 + 冗余整读（判空一次、
                // payloadForAttachment 再读一次），多张大图叠加即瞬时内存尖峰。storageFileURL 仅 stat
                // 文件是否存在、hasUsableInlineData 仅看内存 data，均为 O(1) 不读字节。
                return (att.path?.isEmpty == false) || att.storageFileURL != nil || att.hasUsableInlineData
            default:
                return false
            }
        }

        // 2a) Non-file attachments (.text / .url / .reference) in original order.
        for i in attachments.indices where !fileLikeIndices.contains(i) {
            let p = payloadForAttachment(attachments[i], activeId: activeId)
            if !p.isEmpty { result.append(p) }
        }

        // 2b) File-like attachments:
        //   • exactly one → keep the original single-item payload (inline bitmap for
        //     a lone image → WeChat / rich-text compatibility; a single file URL for
        //     a lone .file), preserving prior proven behaviour.
        //   • two or more → coalesce into ONE Finder-style multi-file URL payload
        //     (single Cmd+V), preserving the original attachment order. Only images
        //     spilled from in-memory data are added to `tempFiles` for cleanup; the
        //     user's original files are never touched.
        if fileLikeIndices.count == 1 {
            let p = payloadForAttachment(attachments[fileLikeIndices[0]], activeId: activeId)
            if !p.isEmpty { result.append(p) }
        } else if fileLikeIndices.count >= 2 {
            let urls = fileLikeIndices.compactMap { fileURLForFileLikeAttachment(attachments[$0], tempFiles: &tempFiles) }
            if !urls.isEmpty {
                result.append(ChainPastePayload(
                    sourceSlot: slot,
                    text: nil,
                    fileURLs: urls,
                    isImage: false,
                    isEmpty: false,
                    image: nil
                ))
            }
        }
        return result
    }

    /// v2.8.0: Expands a connection chain into an ordered payload list
    /// (content → attachments → next slot's content → …) read from `activeId`.
    private func expandedChainPayloads(for chain: [Int], activeId: String, tempFiles: inout [URL]) -> [ChainPastePayload] {
        var result: [ChainPastePayload] = []
        for slot in chain {
            result.append(contentsOf: slotContentPayloads(slot: slot, activeId: activeId, tempFiles: &tempFiles))
        }
        return result
    }

    func pasteSlotChain(_ slots: [Int], onChainCommitted: (() -> Void)? = nil) {
        let activeId = activeHotkeySpecialSlotId

        // v2.8.0: if any slot in the chain has attachments, expand each slot into
        // content → attachments and paste sequentially through the central executor
        // (unified clipboard restore + abort guard + temp cleanup). Attachment-free
        // chains keep the original fast merged behavior below.
        if chainHasAttachments(slots, activeId: activeId) {
            var tempFiles: [URL] = []
            let payloads = expandedChainPayloads(for: slots, activeId: activeId, tempFiles: &tempFiles)
            // v2.10.37: 链路展开后若全部为空（例如成员全是断链本地文件附件），runSequentialPaste 会
            // 早退且不回调 onSuccess → onChainCommitted 不触发，自动粘贴游标永久卡在此链（livelock）。
            // 这里提前拦截：清理临时文件、给出提示，并仍回调 onChainCommitted 推进游标越过该链。
            guard payloads.contains(where: { !$0.isEmpty }) else {
                cleanupTempFiles(tempFiles)
                showFloatingNotice(FloatingNotice(
                    title: "串联粘贴失败",
                    subtitle: "链路内容均已断链或为空",
                    iconName: "exclamationmark.triangle.fill",
                    kind: .warning
                ))
                onChainCommitted?()
                return
            }
            let attachmentTotal = slots.reduce(0) { $0 + specialStorage.get($1, in: activeId).attachments.count }
            let chainForNotice = slots
            let count = payloads.count
            runSequentialPaste(payloads, activeId: activeId, targetApp: nil, tempFiles: tempFiles) { [weak self] in
                self?.showFloatingNotice(FloatingNotice(
                    title: "已串联粘贴 \(count) 段内容",
                    subtitle: "含 \(attachmentTotal) 个附件 · \(compactChainDescription(chainForNotice))",
                    iconName: "link.circle.fill",
                    kind: .success
                ))
                // P1-3 (v2.10.7): 附件链粘贴完成后也记录「上次粘贴」为链首，与单槽/文本链口径一致。
                self?.recordLastPaste(slot: slots.first ?? 0, in: activeId)
                // P1-1 (v2.10.6): 整条链粘贴完成后再回调，供自动粘贴把游标推进到链尾。
                onChainCommitted?()
            }
            return
        }

        let payloads = slots.map { payloadForSlot($0) }
        let nonEmptyPayloads = payloads.filter { !$0.isEmpty }
        let skippedEmptyCount = payloads.count - nonEmptyPayloads.count

        guard !nonEmptyPayloads.isEmpty else {
            showFloatingNotice(FloatingNotice(
                title: "串联粘贴失败",
                subtitle: "链路中没有可粘贴内容",
                iconName: "exclamationmark.triangle.fill",
                kind: .warning
            ))
            return
        }

        guard AXIsProcessTrusted() else {
            promptAccessibilityPermissionIfNeeded()
            return
        }

        let kind = chainPasteKind(for: nonEmptyPayloads)

        switch kind {
        case .text:
            let merged = nonEmptyPayloads.compactMap(\.text).joined(separator: "\n\n")
            guard !merged.isEmpty else {
                showFloatingNotice(FloatingNotice(
                    title: "串联粘贴失败",
                    subtitle: "没有可粘贴文本",
                    iconName: "exclamationmark.triangle.fill",
                    kind: .warning
                ))
                return
            }

            cancelPendingPasteOperations(restoreClipboard: true)
            let previous = clipboard.capture()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(merged, forType: .string)

            let pasteWorkItem = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                guard self.currentSpecialSlotId == activeId else {
                    _ = self.clipboard.restore(previous)
                    return
                }
                self.sendPasteKeystroke()
                onChainCommitted?() // P1-1 (v2.10.6): 合并文本链的 Cmd+V 已发出，回调推进游标。
                // P1-3 (v2.10.7): 链式粘贴也要记录「上次粘贴」，取链首槽位，与单槽路径口径一致。
                self.recordLastPaste(slot: slots.first ?? 0, in: activeId)
                // P1-1 (v2.10.7): 捕获自身写入后的 changeCount，还原前比对，避免覆盖用户 0.8s 内新复制内容。
                let expectedChangeCount = self.clipboard.changeCount
                let restoreWorkItem = DispatchWorkItem { [weak self] in
                    guard let self = self else { return }
                    // 用 defer 保证跳过还原时也清理 pending 引用，
                    // 否则下次 cancelPendingClipboardRestore 会用旧内容覆盖用户新复制。
                    defer {
                        self.pendingClipboardRestore = nil
                        self.pendingClipboardRestoreContent = nil
                    }
                    if self.clipboard.changeCount != expectedChangeCount {
                        NSLog("[ClipSlots] skip clipboard restore: user changed clipboard (expected=\(expectedChangeCount) current=\(self.clipboard.changeCount))")
                        return
                    }
                    _ = self.clipboard.restore(previous)
                }
                self.pendingClipboardRestoreContent = previous
                self.pendingClipboardRestore = restoreWorkItem
                self.pendingPasteWorkItem = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: restoreWorkItem)
            }
            self.pendingPasteWorkItem = pasteWorkItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: pasteWorkItem)

            showChainPasteSuccess(slots: slots, pastedCount: nonEmptyPayloads.count, skippedEmptyCount: skippedEmptyCount)

        case .files:
            let urls = nonEmptyPayloads.flatMap(\.fileURLs)
            guard !urls.isEmpty else {
                showFloatingNotice(FloatingNotice(
                    title: "串联粘贴失败",
                    subtitle: "没有可粘贴文件",
                    iconName: "exclamationmark.triangle.fill",
                    kind: .warning
                ))
                return
            }

            cancelPendingPasteOperations(restoreClipboard: true)
            let previous = clipboard.capture()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(urls as [NSURL])

            let pasteWorkItem = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                guard self.currentSpecialSlotId == activeId else {
                    _ = self.clipboard.restore(previous)
                    return
                }
                self.sendPasteKeystroke()
                onChainCommitted?() // P1-1 (v2.10.6): 文件链的 Cmd+V 已发出，回调推进游标。
                // P1-3 (v2.10.7): 链式粘贴也要记录「上次粘贴」，取链首槽位，与单槽路径口径一致。
                self.recordLastPaste(slot: slots.first ?? 0, in: activeId)
                // P1-1 (v2.10.7): 捕获自身写入后的 changeCount，还原前比对，避免覆盖用户 0.8s 内新复制内容。
                let expectedChangeCount = self.clipboard.changeCount
                let restoreWorkItem = DispatchWorkItem { [weak self] in
                    guard let self = self else { return }
                    // 用 defer 保证跳过还原时也清理 pending 引用，
                    // 否则下次 cancelPendingClipboardRestore 会用旧内容覆盖用户新复制。
                    defer {
                        self.pendingClipboardRestore = nil
                        self.pendingClipboardRestoreContent = nil
                    }
                    if self.clipboard.changeCount != expectedChangeCount {
                        NSLog("[ClipSlots] skip clipboard restore: user changed clipboard (expected=\(expectedChangeCount) current=\(self.clipboard.changeCount))")
                        return
                    }
                    _ = self.clipboard.restore(previous)
                }
                self.pendingClipboardRestoreContent = previous
                self.pendingClipboardRestore = restoreWorkItem
                self.pendingPasteWorkItem = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: restoreWorkItem)
            }
            self.pendingPasteWorkItem = pasteWorkItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: pasteWorkItem)

            showFloatingNotice(FloatingNotice(
                title: "已串联粘贴 \(urls.count) 个文件",
                subtitle: compactChainDescription(slots),
                iconName: "link.circle.fill",
                kind: .success
            ))

        case .unsupported:
            // v2.7.4: Instead of rejecting mixed content chains, paste each item
            // sequentially in order (text → Cmd+V → image → Cmd+V → ...).
            pasteSlotChainSequentially(slots, activeId: activeId, onCommitted: onChainCommitted)

        case .empty:
            showFloatingNotice(FloatingNotice(
                title: "串联粘贴失败",
                subtitle: "链路中没有可粘贴内容",
                iconName: "exclamationmark.triangle.fill",
                kind: .warning
            ))
        }
    }

    func pasteSlotChainToApp(_ slots: [Int], targetApp: NSRunningApplication?) {
        let activeId = currentSpecialSlotId

        // v2.8.0: expand slots into content → attachments when any slot has
        // attachments, so the radial / UI chain paste no longer drops them, routed
        // through the central executor (clipboard restore + abort + temp cleanup).
        if chainHasAttachments(slots, activeId: activeId) {
            var tempFiles: [URL] = []
            let payloads = expandedChainPayloads(for: slots, activeId: activeId, tempFiles: &tempFiles)
            let attachmentTotal = slots.reduce(0) { $0 + specialStorage.get($1, in: activeId).attachments.count }
            let chainForNotice = slots
            let count = payloads.count
            runSequentialPaste(payloads, activeId: activeId, targetApp: targetApp, tempFiles: tempFiles) { [weak self] in
                self?.showFloatingNotice(FloatingNotice(
                    title: "已串联粘贴 \(count) 段内容",
                    subtitle: "含 \(attachmentTotal) 个附件 · \(compactChainDescription(chainForNotice))",
                    iconName: "link.circle.fill",
                    kind: .success
                ))
            }
            return
        }

        let payloads = slots.map { payloadForSlot($0) }
        let nonEmptyPayloads = payloads.filter { !$0.isEmpty }
        let skippedEmptyCount = payloads.count - nonEmptyPayloads.count

        guard !nonEmptyPayloads.isEmpty else {
            showFloatingNotice(FloatingNotice(
                title: "串联粘贴失败",
                subtitle: "链路中没有可粘贴内容",
                iconName: "exclamationmark.triangle.fill",
                kind: .warning
            ))
            return
        }

        guard AXIsProcessTrusted() else {
            promptAccessibilityPermissionIfNeeded()
            return
        }

        let kind = chainPasteKind(for: nonEmptyPayloads)

        switch kind {
        case .text:
            let merged = nonEmptyPayloads.compactMap(\.text).joined(separator: "\n\n")
            guard !merged.isEmpty else {
                showFloatingNotice(FloatingNotice(
                    title: "串联粘贴失败",
                    subtitle: "没有可粘贴文本",
                    iconName: "exclamationmark.triangle.fill",
                    kind: .warning
                ))
                return
            }

            cancelPendingClipboardRestore()
            let cleanTarget: NSRunningApplication?
            if isSelfApp(targetApp) { cleanTarget = lastNonClipSlotsApp }
            else { cleanTarget = targetApp ?? lastNonClipSlotsApp }

            let previous = clipboard.capture()
            let performPaste = { [weak self] in
                guard let self = self else { return }
                guard self.currentSpecialSlotId == activeId else {
                    _ = self.clipboard.restore(previous); return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(merged, forType: .string)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    guard let self = self else { return }
                    guard self.currentSpecialSlotId == activeId else {
                        _ = self.clipboard.restore(previous); return
                    }
                    self.sendPasteKeystroke()
                    let restoreWorkItem = DispatchWorkItem { [weak self] in
                        guard let self = self else { return }
                        _ = self.clipboard.restore(previous)
                        self.pendingClipboardRestore = nil
                        self.pendingClipboardRestoreContent = nil
                    }
                    self.pendingClipboardRestoreContent = previous
                    self.pendingClipboardRestore = restoreWorkItem
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: restoreWorkItem)
                }
            }
            if let app = cleanTarget {
                app.activate(options: [.activateIgnoringOtherApps])
                waitUntilFrontmost(app, timeout: 1.2) { _ in performPaste() }
            } else {
                performPaste()
            }
            showChainPasteSuccess(slots: slots, pastedCount: nonEmptyPayloads.count, skippedEmptyCount: skippedEmptyCount)

        case .files:
            let urls = nonEmptyPayloads.flatMap(\.fileURLs)
            guard !urls.isEmpty else {
                showFloatingNotice(FloatingNotice(
                    title: "串联粘贴失败",
                    subtitle: "没有可粘贴文件",
                    iconName: "exclamationmark.triangle.fill",
                    kind: .warning
                ))
                return
            }
            cancelPendingClipboardRestore()
            let cleanTarget: NSRunningApplication?
            if isSelfApp(targetApp) { cleanTarget = lastNonClipSlotsApp }
            else { cleanTarget = targetApp ?? lastNonClipSlotsApp }
            let previous = clipboard.capture()
            let performPaste = { [weak self] in
                guard let self = self else { return }
                guard self.currentSpecialSlotId == activeId else {
                    _ = self.clipboard.restore(previous); return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects(urls as [NSURL])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    guard let self = self else { return }
                    guard self.currentSpecialSlotId == activeId else {
                        _ = self.clipboard.restore(previous); return
                    }
                    self.sendPasteKeystroke()
                    let restoreWorkItem = DispatchWorkItem { [weak self] in
                        guard let self = self else { return }
                        _ = self.clipboard.restore(previous)
                        self.pendingClipboardRestore = nil
                        self.pendingClipboardRestoreContent = nil
                    }
                    self.pendingClipboardRestoreContent = previous
                    self.pendingClipboardRestore = restoreWorkItem
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: restoreWorkItem)
                }
            }
            if let app = cleanTarget {
                app.activate(options: [.activateIgnoringOtherApps])
                waitUntilFrontmost(app, timeout: 1.2) { _ in performPaste() }
            } else {
                performPaste()
            }
            showFloatingNotice(FloatingNotice(
                title: "已串联粘贴 \(urls.count) 个文件",
                subtitle: compactChainDescription(slots),
                iconName: "link.circle.fill",
                kind: .success
            ))

        case .unsupported:
            // P2-3 (v2.10.6): 与快捷键路径 pasteSlotChain 对齐——混合类型链不再直接报「暂不支持」，
            // 而是逐段依次粘贴（text → Cmd+V → image → Cmd+V → …），并把目标应用透传下去。
            let cleanTarget: NSRunningApplication?
            if isSelfApp(targetApp) { cleanTarget = lastNonClipSlotsApp }
            else { cleanTarget = targetApp ?? lastNonClipSlotsApp }
            pasteSlotChainSequentially(slots, activeId: activeId, targetApp: cleanTarget)
        case .empty:
            showFloatingNotice(FloatingNotice(
                title: "串联粘贴失败",
                subtitle: "链路中没有可粘贴内容",
                iconName: "exclamationmark.triangle.fill",
                kind: .warning
            ))
        }
    }

    private func payloadForSlot(_ slot: Int) -> ChainPastePayload {
        let content = slots[slot] ?? SlotContent()
        // v2.9.3: this builds the slot BODY payload only (attachments are appended
        // separately in slotContentPayloads). Guard on items.isEmpty (not the unified
        // content.isEmpty) so an attachment-only slot does not inject a spurious empty
        // body payload that would clear the clipboard and paste nothing.
        guard !content.items.isEmpty else {
            return ChainPastePayload(sourceSlot: slot, text: nil, fileURLs: [], isImage: false, isEmpty: true, image: nil)
        }
        return ChainPastePayload(
            sourceSlot: slot,
            text: content.plainText,
            fileURLs: content.detectedRegularFileURLs,
            isImage: content.hasImage || content.isImageFile,
            isEmpty: false,
            image: content.inlineImage
        )
    }

    /// v2.8.0 (P0-2): main-content payload read from a *specific* group on disk so
    /// every paste path resolves against the same authoritative data source rather
    /// than mixing the in-memory `slots` dictionary with the active hotkey group.
    private func mainContentPayload(slot: Int, activeId: String) -> ChainPastePayload {
        let content = specialStorage.get(slot, in: activeId)
        // v2.9.3: builds the slot BODY payload only (attachments handled separately in
        // slotContentPayloads). Guard on items.isEmpty (not the unified content.isEmpty)
        // so an attachment-only slot does not produce a non-empty-but-contentless payload
        // that would clear the clipboard and paste nothing during a chain/attachment paste.
        guard !content.items.isEmpty else {
            return ChainPastePayload(sourceSlot: slot, text: nil, fileURLs: [], isImage: false, isEmpty: true, image: nil)
        }
        return ChainPastePayload(
            sourceSlot: slot,
            text: content.plainText,
            fileURLs: content.detectedRegularFileURLs,
            isImage: content.hasImage || content.isImageFile,
            isEmpty: false,
            image: content.inlineImage
        )
    }

    /// v2.8.0 (P1-3): builds a paste payload for an *explicit* attachment value.
    /// This replaces the previous shared `pendingAttachmentContext` mutable state,
    /// so concurrent / nested materialisation can never contaminate each other.
    private func payloadForAttachment(_ att: SlotContent.SlotAttachment, activeId: String) -> ChainPastePayload {
        let empty = ChainPastePayload(sourceSlot: 0, text: nil, fileURLs: [], isImage: false, isEmpty: true, image: nil)
        switch att.type {
        case .text:
            let text = att.resolveData().flatMap { String(data: $0, encoding: .utf8) } ?? att.name
            return ChainPastePayload(sourceSlot: 0, text: text, fileURLs: [], isImage: false, isEmpty: text.isEmpty, image: nil)
        case .url:
            let text = att.url ?? att.name
            return ChainPastePayload(sourceSlot: 0, text: text, fileURLs: [], isImage: false, isEmpty: text.isEmpty, image: nil)
        case .file:
            // v2.10.37: 粘贴前做源文件可达性校验。断链的本地文件引用（源文件已移动/删除）
            // 返回空 payload 而非 `URL(fileURLWithPath:)` 一个不存在的路径——后者会被写进剪贴板
            // 却在真正 Cmd+V 时静默失败。跳过后由调用方统计并给出明确提示。
            // P0 (v2.10.99): 改走 materializedFileURL()——源文件仍在原位时行为不变（直接返回原路径），
            // 源文件已被清理但自有外置字节尚在时，按原始文件名 materialize 一份再粘贴。此前这里只看
            // `att.path`，摄取修复落地后会把「字节完好、仅源文件消失」的健康附件当成断链跳过。
            guard let url = att.materializedFileURL() else { return empty }
            return ChainPastePayload(sourceSlot: 0, text: nil, fileURLs: [url], isImage: false, isEmpty: false, image: nil)
        case .image:
            if let data = att.resolveData(), let image = NSImage(data: data) {
                return ChainPastePayload(sourceSlot: 0, text: nil, fileURLs: [], isImage: true, isEmpty: false, image: image)
            }
            // v2.10.37: 无内联字节时才回退到源文件；同样校验文件存在，断链即跳过。
            // P0 (v2.10.99): 同 .file，回退路径改用 materializedFileURL()。
            if let url = att.materializedFileURL() {
                return ChainPastePayload(sourceSlot: 0, text: nil, fileURLs: [url], isImage: false, isEmpty: false, image: nil)
            }
            return empty
        case .reference:
            // A reference stores the target slot number as a string in `path`.
            if let path = att.path, let refSlot = Int(path) {
                return mainContentPayload(slot: refSlot, activeId: activeId)
            }
            let text = att.url ?? att.name
            return ChainPastePayload(sourceSlot: 0, text: text, fileURLs: [], isImage: false, isEmpty: text.isEmpty, image: nil)
        }
    }

    private func chainPasteKind(for payloads: [ChainPastePayload]) -> ChainPasteKind {
        let hasText = payloads.contains { $0.text != nil && !($0.text?.isEmpty ?? true) }
        let hasFiles = payloads.contains { !$0.fileURLs.isEmpty }
        let hasImage = payloads.contains { $0.isImage }

        // Image in chain: unsupported for MVP
        if hasImage { return .unsupported }
        // Mixed text + files: unsupported
        if hasText && hasFiles { return .unsupported }
        if hasText { return .text }
        if hasFiles { return .files }
        return .empty
    }

    // v2.7.20: delete/ignore the v2.7.19 pasteAllSlotsInCurrentGroup() helper if it
    // exists locally. The radial "全部粘贴" now calls pasteAllSlotsWithConfirmation(),
    // the same proven path as the main toolbar button. This avoids accidentally using
    // node-connection chain paste and showing misleading "已串联粘贴" HUD.

    // MARK: - v2.7.21 Fast Radial Paste All
    // Radial menu paste-all should be faster than the safe mixed sequential path.
    func pasteAllSlotsFastFromRadialMenu() {
        let nonEmptySlots = (1...max(1, config.slots)).filter { slot in
            !(slots[slot] ?? SlotContent()).isEmpty
        }

        guard !nonEmptySlots.isEmpty else {
            showFloatingNotice(FloatingNotice(
                title: "当前槽位组为空",
                subtitle: "没有可粘贴内容",
                iconName: "tray",
                kind: .warning
            ))
            return
        }

        let contents = nonEmptySlots.compactMap { slots[$0] }
        guard let target = lastNonClipSlotsApp else {
            showFloatingNotice(FloatingNotice(
                title: "没有可粘贴的目标应用",
                subtitle: "请先切换到目标应用",
                iconName: "exclamationmark.triangle.fill",
                kind: .warning
            ))
            return
        }

        // P1-4 (v2.10.34): 这里只是判断「这批槽位是否全是纯文本（无文件、无图片）」以决定走文本合并
        // 快路径。原判据 `$0.inlineImage == nil` 会为【每个】槽位触发 inlineImage 的整图解码
        // （NSImage 全分辨率解码，主线程同步），只为拿一个「是否为图」的布尔——一次「全部粘贴」若涉及
        // 多张大图，会在主线程叠加多次全分辨率解码，直接卡顿掉帧。改用 `hasImage`（`!imageTypes.isEmpty`，
        // 只看 item 类型、零解码）这一廉价谓词，语义等价而无解码开销。
        if contents.allSatisfy({ $0.primaryFileURL == nil && !$0.hasImage }) {
            let merged = contents.compactMap { $0.plainText }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(merged, forType: .string)
            target.activate(options: [])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.sendPasteKeystroke()
            }
            showFloatingNotice(FloatingNotice(
                title: "已全部粘贴 \(contents.count) 段文本",
                subtitle: "当前槽位组",
                iconName: "square.stack.3d.up.fill",
                kind: .success
            ))
            return
        }

        let urls = contents.compactMap { $0.primaryFileURL }
        if urls.count == contents.count {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(urls as [NSURL])
            target.activate(options: [])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.sendPasteKeystroke()
            }
            showFloatingNotice(FloatingNotice(
                title: "已全部粘贴 \(urls.count) 个文件",
                subtitle: "当前槽位组",
                iconName: "square.stack.3d.up.fill",
                kind: .success
            ))
            return
        }

        // Mixed text + image/file: correctness first, but avoid node-connection HUD wording.
        pasteSlotChainSequentially(nonEmptySlots, noticeTitle: "已全部粘贴 \(contents.count) 段内容", noticeSubtitle: "当前槽位组", targetApp: target)
    }

    // MARK: - v2.7.4 Mixed Chain Sequential Paste

    func pasteSlotChainSequentially(_ slots: [Int], noticeTitle: String? = nil, noticeSubtitle: String? = nil, activeId: String? = nil, targetApp: NSRunningApplication? = nil, onCommitted: (() -> Void)? = nil) {
        let group = activeId ?? currentSpecialSlotId
        let payloads = slots.compactMap { slot -> ChainPastePayload? in
            let payload = payloadForSlot(slot)
            return payload.isEmpty ? nil : payload
        }
        let count = payloads.count
        runSequentialPaste(payloads, activeId: group, targetApp: targetApp, tempFiles: []) { [weak self] in
            guard let self else { return }
            self.showFloatingNotice(FloatingNotice(
                title: noticeTitle ?? "已串联粘贴 \(count) 段内容",
                subtitle: noticeSubtitle ?? compactChainDescription(slots),
                iconName: "link.circle.fill",
                kind: .success
            ))
            // P1-1 (v2.10.6): 混合内容链逐段粘贴完成后回调，供自动粘贴推进游标到链尾。
            onCommitted?()
        }
    }

    // MARK: - v2.8.0 Central sequential paste executor

    /// v2.8.0: The single entry point every attachment / chain / multi-image paste
    /// funnels through. It (1) captures the current clipboard ONCE, (2) optionally
    /// activates the target app, (3) pastes each materialised payload in order while
    /// guarding against special-slot-group switches AND frontmost-app changes, then
    /// (4) restores the original clipboard ~0.8s after the last paste, and finally
    /// (5) deletes any temp image files that were spilled to disk.
    ///
    /// `targetApp == nil` = paste into whatever app is currently frontmost (the
    /// global-hotkey path); a non-nil target is activated first (radial / UI path).
    private func runSequentialPaste(
        _ payloads: [ChainPastePayload],
        activeId: String,
        targetApp: NSRunningApplication?,
        tempFiles: [URL],
        onSuccess: @escaping () -> Void
    ) {
        let nonEmpty = payloads.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else {
            cleanupTempFiles(tempFiles)
            showFloatingNotice(FloatingNotice(
                title: "粘贴失败",
                subtitle: "没有可粘贴内容",
                iconName: "exclamationmark.triangle.fill",
                kind: .warning
            ))
            return
        }
        guard AXIsProcessTrusted() else {
            cleanupTempFiles(tempFiles)
            promptAccessibilityPermissionIfNeeded()
            return
        }

        // Cancel any in-flight paste/restore (restores its clipboard + cleans its
        // temp files + bumps the generation token) and snapshot the clipboard.
        cancelPendingPasteOperations(restoreClipboard: true)
        let previous = clipboard.capture()
        // v2.8.1 (P0-1): claim a fresh generation token for this run and publish the
        // in-flight bookkeeping so a later sequence / cancel can supersede us cleanly.
        // P2-8 (v2.10.7): cancelPendingPasteOperations 内部（abortInFlightSequence）已自增代际令牌，
        // 无需再手动 +1（否则每次开新序列 generation 跳变 2，仅影响日志可读性）。
        let gen = pasteSequenceGeneration
        inFlightSequencePrevious = previous
        inFlightSequenceTempFiles = tempFiles

        // Resolve the concrete target: nil means "current frontmost" (hotkey path).
        let cleanTarget: NSRunningApplication?
        if targetApp == nil {
            cleanTarget = nil
        } else if isSelfApp(targetApp) {
            cleanTarget = lastNonClipSlotsApp
        } else {
            cleanTarget = targetApp ?? lastNonClipSlotsApp
        }

        let onAbort: () -> Void = { [weak self] in
            guard let self else { return }
            _ = self.clipboard.restore(previous)
            self.cleanupTempFiles(tempFiles)
            if self.pasteSequenceGeneration == gen {
                self.inFlightSequencePrevious = nil
                self.inFlightSequenceTempFiles = []
            }
        }

        let onFinish: () -> Void = { [weak self] in
            guard let self else { return }
            onSuccess()
            // P1-1 (v2.10.7): 序列内部会多次写剪贴板，故在此（最后一次自身写入之后）捕获期望
            // changeCount；还原前比对，避免覆盖用户在 0.8s 窗口内新复制的内容。
            let expectedChangeCount = self.clipboard.changeCount
            let restoreWorkItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                // 用 defer 保证跳过还原时也清理 pending/in-flight 引用，
                // 否则下次 cancelPendingClipboardRestore 会用旧内容覆盖用户新复制。
                defer {
                    self.pendingClipboardRestore = nil
                    self.pendingClipboardRestoreContent = nil
                    if self.pasteSequenceGeneration == gen { self.inFlightSequencePrevious = nil }
                }
                if self.clipboard.changeCount != expectedChangeCount {
                    NSLog("[ClipSlots] skip clipboard restore: user changed clipboard (expected=\(expectedChangeCount) current=\(self.clipboard.changeCount))")
                    return
                }
                _ = self.clipboard.restore(previous)
            }
            self.pendingClipboardRestoreContent = previous
            self.pendingClipboardRestore = restoreWorkItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: restoreWorkItem)

            // v2.8.1 (P1-4): defer temp-file cleanup well past the clipboard restore.
            // Targets that read spilled image files asynchronously (即梦 / Finder-style
            // drops) still need the files after the paste lands. changeCount polling is
            // unreliable here (our own restore bumps changeCount), so a conservative
            // fixed delay is the safest option.
            //
            // v2.8.2 (P1-A): the sequence has SUCCEEDED, so detach its temp files from
            // the in-flight bookkeeping immediately. Otherwise a superseding sequence
            // that starts within this 3s protection window would call
            // abortInFlightSequence and delete these files out from under the target
            // app while it is still reading them asynchronously. Cleanup of these
            // now-orphaned files is owned solely by the delayed work item below, which
            // captures the local `tempFiles` array and is never touched by abort.
            if self.pasteSequenceGeneration == gen {
                self.inFlightSequenceTempFiles = []
            }
            if !tempFiles.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    guard let self else { return }
                    self.cleanupTempFiles(tempFiles)
                }
            }
        }

        let run: () -> Void = { [weak self] in
            guard let self else { return }
            // Expected target = the app we activated, else whatever is frontmost now.
            let expectedPid = cleanTarget?.processIdentifier
                ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
            self.pasteNextPayloadSequentially(
                nonEmpty,
                index: 0,
                activeId: activeId,
                generation: gen,
                expectedPid: expectedPid,
                onAbort: onAbort,
                completion: onFinish
            )
        }

        if let app = cleanTarget {
            app.activate(options: [.activateIgnoringOtherApps])
            waitUntilFrontmost(app, timeout: 1.2) { [weak self] ok in
                guard let self else { return }
                // v2.8.1 (P1-3): if activation failed, abort safely instead of
                // firing keystrokes at the wrong app. Restore clipboard + clean up
                // and surface a warning so the user knows nothing was pasted.
                guard ok else {
                    onAbort()
                    self.showFloatingNotice(FloatingNotice(
                        title: "粘贴失败",
                        subtitle: "目标应用未能激活，请重试",
                        iconName: "exclamationmark.triangle.fill",
                        kind: .warning
                    ))
                    return
                }
                run()
            }
        } else {
            run()
        }
    }

    /// v2.8.0 (P1-4): removes temp image files spilled to disk for a paste.
    private func cleanupTempFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        for url in urls { try? FileManager.default.removeItem(at: url) }
        NSLog("[ClipSlots] cleaned up \(urls.count) temp image file(s)")
    }

    /// Resolves a usable on-disk file URL for an image attachment. If the
    /// attachment references an existing file, that path is used; otherwise its
    /// in-memory bitmap `data` is spilled to a temp file with the correct
    /// extension. v2.8.0 (P1-4): any temp file created is appended to `tempFiles`
    /// so the caller can delete it once the paste has landed and the clipboard has
    /// been restored (files referencing an existing on-disk path are NOT tracked).
    /// v2.8.2: Resolves ANY file-like attachment (image OR .file) into a file URL
    /// suitable for a Finder-style multi-file paste.
    ///   • `.file` with an existing path → the user's ORIGINAL file (never appended
    ///     to `tempFiles`, so it is never deleted after paste).
    ///   • `.image` with an existing path → the original file (not a temp).
    ///   • `.image` with in-memory data only → spilled to a temp file that IS added
    ///     to `tempFiles` for post-paste cleanup.
    /// Returns nil for non-file-like attachments or unresolvable ones.
    private func fileURLForFileLikeAttachment(_ att: SlotContent.SlotAttachment, tempFiles: inout [URL]) -> URL? {
        switch att.type {
        case .file:
            // v2.10.37: 多附件合并粘贴同样先校验源文件存在，断链附件不加入 URL 列表。
            guard let path = att.path, !path.isEmpty,
                  FileManager.default.fileExists(atPath: path) else { return nil }
            return URL(fileURLWithPath: path)
        case .image:
            if let path = att.path, !path.isEmpty, FileManager.default.fileExists(atPath: path) {
                return URL(fileURLWithPath: path)
            }
            guard let data = att.resolveData(), !data.isEmpty else { return nil }
            return spillImageDataToTempFile(att, data: data, tempFiles: &tempFiles)
        default:
            return nil
        }
    }

    /// Writes in-memory image data to a temp file and records it in `tempFiles`.
    private func spillImageDataToTempFile(_ att: SlotContent.SlotAttachment, data: Data, tempFiles: inout [URL]) -> URL? {

        let ext = imageFileExtension(forName: att.name, data: data)
        let baseName = (att.name as NSString).deletingPathExtension
        let safeBase = baseName.isEmpty ? "clipslots-image" : baseName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let fileName = "clipslots-\(UUID().uuidString.prefix(8))-\(safeBase).\(ext)"
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(fileName)
        do {
            try data.write(to: url, options: .atomic)
            tempFiles.append(url)
            return url
        } catch {
            NSLog("[ClipSlots] failed to spill image attachment to temp file: \(ApplicationDiagnostics.error(error))")
            return nil
        }
    }

    /// Determines an image file extension from the attachment name, falling back
    /// to sniffing the data's magic bytes, then to png.
    private func imageFileExtension(forName name: String, data: Data) -> String {
        let nameExt = (name as NSString).pathExtension.lowercased()
        let allowed: Set<String> = ["png", "jpg", "jpeg", "gif", "tiff", "tif", "bmp", "heic", "webp"]
        if allowed.contains(nameExt) { return nameExt == "jpeg" ? "jpg" : nameExt }

        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 8, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 { return "png" }
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF { return "jpg" }
        if bytes.count >= 6, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46 { return "gif" }
        if bytes.count >= 2, bytes[0] == 0x42, bytes[1] == 0x4D { return "bmp" }
        if bytes.count >= 4, (bytes[0] == 0x49 && bytes[1] == 0x49) || (bytes[0] == 0x4D && bytes[1] == 0x4D) { return "tiff" }
        return "png"
    }

    /// v2.8.0: Pastes the payload at `index`, then recurses after a per-payload
    /// delay. Before each step it re-checks the abort conditions (special-slot group
    /// switch or frontmost-app change); on abort it calls `onAbort` (which restores
    /// the clipboard + cleans temp files) and stops. `expectedPid == nil` disables
    /// the app-change guard (kept for completeness; callers always pass a pid).
    private func pasteNextPayloadSequentially(
        _ payloads: [ChainPastePayload],
        index: Int,
        activeId: String,
        generation: Int,
        expectedPid: pid_t?,
        onAbort: @escaping () -> Void,
        completion: @escaping () -> Void
    ) {
        // v2.8.1 (P0-1): bail out if a newer sequence (or a cancel) has superseded
        // us. The superseding path already restored the clipboard / cleaned temp
        // files, so this stale step must do nothing (no keystroke, no restore).
        guard generation == pasteSequenceGeneration else {
            NSLog("[ClipSlots] sequential paste superseded (gen \(generation) != \(pasteSequenceGeneration)) at step \(index)")
            return
        }
        guard index < payloads.count else {
            completion()
            return
        }

        // Abort if the user switched special-slot group before this step lands.
        if currentSpecialSlotId != activeId {
            NSLog("[ClipSlots] sequential paste abort: group changed \(activeId) -> \(currentSpecialSlotId) at step \(index)")
            onAbort()
            return
        }
        // Abort if the frontmost target app changed mid-sequence.
        if let expectedPid,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedPid {
            NSLog("[ClipSlots] sequential paste abort: frontmost app changed at step \(index)")
            onAbort()
            return
        }

        writePayloadToPasteboard(payloads[index])
        sendPasteKeystroke()

        // v2.7.80: image / file payloads need more time to be ingested (and to keep
        // the clipboard stable) before the next item overwrites it; plain text is fast.
        let payload = payloads[index]
        let isHeavy = payload.isImage || payload.image != nil || !payload.fileURLs.isEmpty
        let delay = isHeavy ? 0.55 : 0.18

        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.pasteNextPayloadSequentially(
                payloads,
                index: index + 1,
                activeId: activeId,
                generation: generation,
                expectedPid: expectedPid,
                onAbort: onAbort,
                completion: completion
            )
        }
    }

    private func writePayloadToPasteboard(_ payload: ChainPastePayload) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        if let text = payload.text, !text.isEmpty {
            pasteboard.setString(text, forType: .string)
            return
        }

        if !payload.fileURLs.isEmpty {
            pasteboard.writeObjects(payload.fileURLs as [NSURL])
            return
        }

        if let image = payload.image {
            pasteboard.writeObjects([image])
            return
        }
    }

    private func showChainPasteSuccess(slots: [Int], pastedCount: Int, skippedEmptyCount: Int) {
        let subtitle: String
        if skippedEmptyCount > 0 {
            subtitle = "\(compactChainDescription(slots))，跳过 \(skippedEmptyCount) 个空槽位"
        } else {
            subtitle = compactChainDescription(slots)
        }
        showFloatingNotice(FloatingNotice(
            title: "已串联粘贴 \(pastedCount) 个槽位",
            subtitle: subtitle,
            iconName: "link.circle.fill",
            kind: .success
        ))
    }

    // MARK: - v2.7.0 Template Export / Import

    func exportConnectionTemplate() {
        guard !currentConnectionMap.edges.isEmpty else {
            showFloatingNotice(FloatingNotice(
                title: "没有可导出的连接",
                subtitle: "请先建立槽位连接",
                iconName: "exclamationmark.triangle.fill",
                kind: .warning
            ))
            return
        }

        let panel = NSSavePanel()
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd"
        panel.nameFieldStringValue = "ClipFlow连接模板-\(df.string(from: Date())).clipslotslink"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false

        if #available(macOS 12.0, *) {
            panel.allowedContentTypes = [UTType(filenameExtension: "clipslotslink") ?? .json]
        } else {
            panel.allowedFileTypes = ["clipslotslink", "json"]
        }

        let response = panel.runModal()
        guard response == .OK, let rawURL = panel.url else { return }
        let url = SlotConnectionTemplateService.sanitizedExportURL(rawURL)

        do {
            let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.7.0"
            let template = SlotConnectionTemplateService.makeTemplate(
                from: currentConnectionMap,
                name: "ClipFlow 连接模板",
                appVersion: appVersion
            )
            let data = try SlotConnectionTemplateService.encode(template)
            try data.write(to: url, options: [.atomic])

            let slotCount = Set(currentConnectionMap.edges.flatMap { [$0.fromSlot, $0.toSlot] }).count
            showFloatingNotice(FloatingNotice(
                title: "已导出连接模板",
                subtitle: "包含 \(currentConnectionMap.edges.count) 个连接，\(slotCount) 个槽位",
                iconName: "square.and.arrow.up.fill",
                kind: .success
            ))
        } catch {
            showFloatingNotice(FloatingNotice(
                title: "导出失败",
                subtitle: error.localizedDescription,
                iconName: "xmark.circle.fill",
                kind: .error
            ))
        }
    }

    func importConnectionTemplate() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false

        if #available(macOS 12.0, *) {
            panel.allowedContentTypes = [UTType(filenameExtension: "clipslotslink") ?? .json]
        } else {
            panel.allowedFileTypes = ["clipslotslink", "json"]
        }

        let response = panel.runModal()
        guard response == .OK, let url = panel.url else { return }

        suppressWatcher() // v2.9.4 (#2): self-write (template import creates groups on disk)
        do {
            let data = try Data(contentsOf: url)
            
            // 先尝试解码为 Bundle 格式（多组/多页模板）
            // v2.7.65: route through the service (ISO8601 + legacy fallback) and
            // require non-empty entries so a single-group template never gets
            // mis-detected as an (empty) bundle.
            if let bundle = try? SlotConnectionTemplateService.decodeBundle(data), !bundle.entries.isEmpty {
                // v2.7.62: 导入 Bundle 模板时创建多个新槽位组
                // P1-8 (v2.10.35): 根因——旧实现在同一个 do{} 循环里「边校验边建组落盘」，某个靠后的
                // entry 校验失败（循环/越界槽/colorId 越界）直接跳到 catch，但此前迭代已 createSpecialSlot
                // + save 落盘的组不做任何撤销 →「导入失败」提示下页面却残留若干用户并不想要的幽灵组。
                // 修法：改为两阶段——先对全部有效 entry 做 validateConnectionMap 预检（此时尚未落盘任何
                // 组），全部通过后再进入建组+落盘循环；且建组阶段若中途失败（如达每页组上限），回滚
                // （软删除）本次已创建的组，保证导入失败绝不残留半成品。
                // 阶段一：全量预检（过滤空连接 entry，与旧逻辑一致地跳过它们），任一非法立即抛错。
                let validEntries = bundle.entries.filter { !$0.map.edges.isEmpty }
                for entry in validEntries {
                    try validateConnectionMap(entry.map)
                }

                // 阶段二：全部校验通过后才建组 + 落盘；中途任一步失败即回滚已创建的组再抛错。
                var importedCount = 0
                var firstGroupId: String?
                var createdGroupIds: [String] = []
                do {
                    for entry in validEntries {
                        let newGroup = try specialStorage.createSpecialSlot(name: entry.groupName, pageId: currentPageId)
                        createdGroupIds.append(newGroup.id)
                        SlotConnectionStorage.shared.save(entry.map, pageId: currentPageId, groupId: newGroup.id)
                        if firstGroupId == nil { firstGroupId = newGroup.id }
                        importedCount += 1
                    }
                } catch {
                    // P1-8 (v2.10.35): 回滚本次已创建的组，避免导入失败后残留幽灵组。
                    for gid in createdGroupIds { try? specialStorage.deleteSpecialSlot(id: gid) }
                    throw error
                }

                guard importedCount > 0, let firstGroupId else {
                    showFloatingNotice(FloatingNotice(
                        title: "导入失败",
                        subtitle: "模板中没有有效的连接数据",
                        iconName: "exclamationmark.triangle.fill",
                        kind: .warning
                    ))
                    return
                }

                // v2.7.65 BUGFIX: the previous implementation created the groups on
                // disk but never refreshed the in-memory @Published state, so the
                // imported groups stayed invisible until the app restarted (the
                // "导入用不了" symptom). Switching to the first imported group reloads
                // the index, published arrays and the connection map for the canvas.
                selectAndActivateSpecialSlot(id: firstGroupId)

                showFloatingNotice(FloatingNotice(
                    title: "已导入连接模板",
                    subtitle: "包含 \(importedCount) 个槽位组，已切换至首个组",
                    iconName: "square.and.arrow.down.fill",
                    kind: .success
                ))
                return
            }
            
            // 否则解码为单组模板
            let template = try SlotConnectionTemplateService.decode(data)
            let importedMap = SlotConnectionMap(edges: template.edges)
            try validateConnectionMap(importedMap)

            // v2.7.61: Import always creates a new slot group, never overwrites current
            let newGroup = try specialStorage.createSpecialSlot(name: "导入 \(template.name.prefix(12))", pageId: currentPageId)
            SlotConnectionStorage.shared.save(importedMap, pageId: currentPageId, groupId: newGroup.id)
            
            // Switch to the new group
            selectAndActivateSpecialSlot(id: newGroup.id)

            let slotCount = Set(importedMap.edges.flatMap { [$0.fromSlot, $0.toSlot] }).count
            showFloatingNotice(FloatingNotice(
                title: "已导入连接模板",
                subtitle: "包含 \(importedMap.edges.count) 个连接，\(slotCount) 个槽位",
                iconName: "square.and.arrow.down.fill",
                kind: .success
            ))
        } catch let error as SlotConnectionError {
            showFloatingNotice(FloatingNotice(
                title: error.noticeTitle,
                subtitle: error.localizedDescription,
                iconName: "xmark.circle.fill",
                kind: .error
            ))
        } catch {
            // v2.7.66: surface the underlying decode error instead of silently
            // collapsing every failure to a generic "模板格式无效".
            NSLog("[ClipSlots] importConnectionTemplate decode failed: \(ApplicationDiagnostics.error(error))")
            showFloatingNotice(FloatingNotice(
                title: "导入失败",
                subtitle: "模板格式无效：\(error.localizedDescription)",
                iconName: "xmark.circle.fill",
                kind: .error
            ))
        }
    }

    func applyBuiltInFullChainTemplate() {
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.7.0"
        let template = SlotConnectionTemplateService.makeFullTenSlotChainTemplate(appVersion: appVersion)
        let map = SlotConnectionMap(edges: template.edges)

        do {
            try validateConnectionMap(map)

            if !currentConnectionMap.edges.isEmpty {
                guard confirmReplaceCurrentConnections() else { return }
            }

            currentConnectionMap = map
            saveConnectionMapForCurrentGroup()

            showFloatingNotice(FloatingNotice(
                title: "已应用十槽位全串联",
                subtitle: "粘贴槽位 1 时会串联 1 → 2 → 3 → … → 10",
                iconName: "link.circle.fill",
                kind: .success
            ))
        } catch {
            showFloatingNotice(FloatingNotice(
                title: "应用失败",
                subtitle: error.localizedDescription,
                iconName: "xmark.circle.fill",
                kind: .error
            ))
        }
    }

    // MARK: - v2.7.53 Batch Apply Current Connection Map

    func applyCurrentConnectionMapToAllGroupsInCurrentPage() {
        let source = currentConnectionMap
        guard !source.edges.isEmpty else {
            showToast("当前没有可批量应用的连接")
            return
        }
        let groups = currentPageSlotGroups
        guard !groups.isEmpty else {
            showToast("当前页面没有槽位组")
            return
        }
        for group in groups {
            SlotConnectionStorage.shared.save(source, pageId: currentPageId, groupId: group.id)
        }
        showToast("已批量应用当前连接到本页 \(groups.count) 个槽位组")
    }

    func applyCurrentConnectionMapToAllPagesAndGroups() {
        let source = currentConnectionMap
        guard !source.edges.isEmpty else {
            showToast("当前没有可批量应用的连接")
            return
        }
        var count = 0
        for page in pages {
            let groups = specialSlots.filter { $0.pageId == page.id }
            for group in groups {
                SlotConnectionStorage.shared.save(source, pageId: page.id, groupId: group.id)
                count += 1
            }
        }
        showToast("已批量应用当前连接到全部页面 \(count) 个槽位组")
    }

    private func confirmReplaceCurrentConnections() -> Bool {
        let alert = NSAlert()
        alert.messageText = "替换当前连接？"
        alert.informativeText = "当前槽位组已有连接。导入模板会替换现有连接，但不会修改槽位内容。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "替换连接")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - v2.7.7 Bulk Export / Clear

    func exportConnectionTemplate(scope: ConnectionExportScope) {
        switch scope {
        case .currentGroup:
            exportConnectionTemplate()
        case .currentPage:
            var entries: [SlotConnectionTemplateBundleEntry] = []
            for group in currentPageSlotGroups {
                let map = SlotConnectionStorage.shared.load(pageId: currentPageId, groupId: group.id)
                if !map.edges.isEmpty {
                    entries.append(SlotConnectionTemplateBundleEntry(
                        pageId: currentPageId,
                        groupId: group.id,
                        groupName: group.name,
                        map: map
                    ))
                }
            }
            guard !entries.isEmpty else {
                showFloatingNotice(FloatingNotice(
                    title: "没有可导出的连接",
                    subtitle: "当前页面没有连接数据",
                    iconName: "exclamationmark.triangle.fill",
                    kind: .warning
                ))
                return
            }
            let panel = NSSavePanel()
            let df = DateFormatter(); df.dateFormat = "yyyyMMdd"
        panel.nameFieldStringValue = "ClipFlow页面模板-\(df.string(from: Date())).clipslotslink"
            panel.canCreateDirectories = true
            if #available(macOS 12.0, *) {
                panel.allowedContentTypes = [UTType(filenameExtension: "clipslotslink") ?? .json]
            } else {
                panel.allowedFileTypes = ["clipslotslink", "json"]
            }
            guard panel.runModal() == .OK, let rawURL = panel.url else { return }
            let url = SlotConnectionTemplateService.sanitizedExportURL(rawURL)
            do {
                let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.7.7"
                let bundle = SlotConnectionTemplateService.makeBundleTemplate(from: entries, name: "ClipFlow 页面连接模板", appVersion: appVersion)
                let data = try SlotConnectionTemplateService.encodeBundle(bundle)
                try data.write(to: url, options: [.atomic])
                showFloatingNotice(FloatingNotice(
                    title: "已导出页面连接模板",
                    subtitle: "包含 \(entries.count) 个槽位组",
                    iconName: "square.and.arrow.up.fill",
                    kind: .success
                ))
            } catch {
                showFloatingNotice(FloatingNotice(title: "导出失败", subtitle: error.localizedDescription, iconName: "xmark.circle.fill", kind: .error))
            }
        case .all:
            let allMaps = SlotConnectionStorage.shared.allCachedMaps()
            var entries: [SlotConnectionTemplateBundleEntry] = []
            for (key, map) in allMaps where !map.edges.isEmpty {
                let parts = key.components(separatedBy: "::")
                let pageId = parts.first ?? ""
                let groupId = parts.count > 1 ? parts[1] : (parts.last ?? "")
                // v2.7.65 BUGFIX: previously used `parts.last` (the groupId / UUID)
                // as the display name, so imported groups were named with raw UUIDs.
                // Resolve the real group name from specialSlots, falling back to a
                // friendly label instead of the opaque id.
                let resolvedName = specialSlots.first { $0.id == groupId }?.name
                    ?? "导入组 \(entries.count + 1)"
                entries.append(SlotConnectionTemplateBundleEntry(
                    pageId: pageId,
                    groupId: groupId,
                    groupName: resolvedName,
                    map: map
                ))
            }
            guard !entries.isEmpty else {
                showFloatingNotice(FloatingNotice(title: "没有可导出的连接", subtitle: "没有找到连接数据", iconName: "exclamationmark.triangle.fill", kind: .warning))
                return
            }
            let panel = NSSavePanel()
            let df = DateFormatter(); df.dateFormat = "yyyyMMdd"
        panel.nameFieldStringValue = "ClipFlow全部模板-\(df.string(from: Date())).clipslotslink"
            panel.canCreateDirectories = true
            if #available(macOS 12.0, *) {
                panel.allowedContentTypes = [UTType(filenameExtension: "clipslotslink") ?? .json]
            } else {
                panel.allowedFileTypes = ["clipslotslink", "json"]
            }
            guard panel.runModal() == .OK, let rawURL = panel.url else { return }
            let url = SlotConnectionTemplateService.sanitizedExportURL(rawURL)
            do {
                let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.7.7"
                let bundle = SlotConnectionTemplateService.makeBundleTemplate(from: entries, name: "ClipFlow 全部连接模板", appVersion: appVersion)
                let data = try SlotConnectionTemplateService.encodeBundle(bundle)
                try data.write(to: url, options: [.atomic])
                showFloatingNotice(FloatingNotice(
                    title: "已导出全部连接模板",
                    subtitle: "包含 \(entries.count) 个槽位组",
                    iconName: "square.and.arrow.up.fill",
                    kind: .success
                ))
            } catch {
                showFloatingNotice(FloatingNotice(title: "导出失败", subtitle: error.localizedDescription, iconName: "xmark.circle.fill", kind: .error))
            }
        }
    }

    func clearCurrentConnectionsWithoutConfirm() {
        currentConnectionMap = .empty
        saveConnectionMapForCurrentGroup()
        showFloatingNotice(FloatingNotice(
            title: "已清除当前槽位组连接",
            subtitle: "槽位内容未受影响",
            iconName: "trash.fill",
            kind: .success
        ))
    }

    func clearCurrentPageConnections() {
        for group in currentPageSlotGroups {
            SlotConnectionStorage.shared.save(.empty, pageId: currentPageId, groupId: group.id)
        }
        currentConnectionMap = .empty
        showFloatingNotice(FloatingNotice(
            title: "已清除当前页面连接",
            subtitle: "槽位内容未受影响",
            iconName: "trash.fill",
            kind: .success
        ))
    }

    func clearAllConnections() {
        SlotConnectionStorage.shared.deleteAll { _, _ in true }
        currentConnectionMap = .empty
        showFloatingNotice(FloatingNotice(
            title: "已清除全部连接",
            subtitle: "槽位内容未受影响",
            iconName: "trash.fill",
            kind: .success
        ))
    }

    func applyFullChainToCurrentPage() {
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.7.7"
        let template = SlotConnectionTemplateService.makeFullTenSlotChainTemplate(appVersion: appVersion)
        let map = SlotConnectionMap(edges: template.edges)
        for group in currentPageSlotGroups {
            SlotConnectionStorage.shared.save(map, pageId: currentPageId, groupId: group.id)
        }
        currentConnectionMap = map
        showFloatingNotice(FloatingNotice(
            title: "已应用到当前页面全部槽位组",
            subtitle: "粘贴槽位 1 时会串联粘贴整条链",
            iconName: "link.circle.fill",
            kind: .success
        ))
    }

    // MARK: - v2.7.1 Stable Connection Management

    func connectionChainSummaries() -> [[Int]] {
        currentConnectionMap.chainStarts()
            .map { currentConnectionMap.chainSlots(startingAt: $0) }
            .filter { $0.count > 1 }
    }

    func addManagedConnection(fromSlot: Int, toSlot: Int) {
        connectSlots(
            fromSlot: fromSlot,
            fromPort: defaultFromPort(from: fromSlot, to: toSlot),
            toSlot: toSlot,
            toPort: defaultToPort(from: fromSlot, to: toSlot)
        )
    }

    func deleteManagedConnection(_ edgeId: UUID) {
        var map = currentConnectionMap
        map.disconnect(edgeId: edgeId)
        currentConnectionMap = map
        saveConnectionMapForCurrentGroup()
        showFloatingNotice(FloatingNotice(
            title: "已删除连接",
            subtitle: "槽位内容未受影响",
            iconName: "link.badge.minus",
            kind: .info
        ))
    }

    private func defaultFromPort(from: Int, to: Int) -> SlotPort {
        if to == from + 1 { return .right }
        if to == from - 1 { return .left }
        if to == from + 5 { return .bottom }
        if to == from - 5 { return .top }
        return .right
    }

    private func defaultToPort(from: Int, to: Int) -> SlotPort {
        if to == from + 1 { return .left }
        if to == from - 1 { return .right }
        if to == from + 5 { return .top }
        if to == from - 5 { return .bottom }
        return .left
    }

    // MARK: - Clear

    func clearSlot(_ slot: Int) {
        let activeId = currentSpecialSlotId
        // UNDO-1 (v2.10.95): 单槽清空算一步。clear() 会物理删除该槽目录（含外置附件字节），
        // 所以把该槽的附件字节内联进快照，撤销时主体 + 附件 + 标签能整体返回。
        guard captureUndoSnapshot(title: "清空槽位 \(slot)", affectedSlots: [slot]) else { return }

        suppressWatcher() // v2.9.4 (#2): self-write
        cancelPendingClipboardRestore()
        specialStorage.clear(slot, in: activeId)

        ThumbnailProvider.shared.invalidateSlot(specialSlotId: activeId, slot: slot)

        var newSlots = slots
        newSlots[slot] = SlotContent()
        slots = newSlots

        var newLabels = labels
        newLabels.removeValue(forKey: slot)
        labels = newLabels

        loadedSpecialSlotId = activeId
        refreshTrigger = UUID()
        NSLog("[ClipSlots] CLEAR specialSlot=\(activeId) slot=\(slot)")
        recomputeAutoPreviews()   // P1-5 (v2.10.7): 清空后重算游标角标（下一写入点/读取点）
    }

    /// v2.10.19: 只清空槽位「主体文本内容」（items），保留附件列表不变。
    /// 供槽位卡片内容区的叉号按钮调用，与整体清空（clearSlot）区分。
    func clearSlotBody(_ slot: Int) {
        let activeId = currentSpecialSlotId
        var content = contentForSlot(slot)

        // 已经没有主体内容则无需处理（避免误清附件 / 无谓写盘）。
        guard !content.items.isEmpty || content.htmlSource != nil else { return }

        guard captureUndoSnapshot(title: "删除槽位 \(slot) 内容", affectedSlots: [slot], preservesAttachments: true) else { return }

        suppressWatcher() // v2.9.4 (#2): self-write
        cancelPendingClipboardRestore()

        content.items = []
        content.htmlSource = nil
        content.timestamp = Date()
        // P1 (v2.10.54): 与 v2.10.53 P1-2 的 updateHTMLSlot/setAttachments 保持一致——清空主体也属于
        // 内容变化，必须刷新身份字段（contentId/updatedAt），否则跨进程/多实例下 slotsSnapshotEqual
        // 以 contentId+updatedAt 判等会误判等价而跳过 slots 赋值，导致网格/预览停留旧态、搜索计数陈旧。
        content.contentId = UUID().uuidString
        content.updatedAt = Date().timeIntervalSince1970
        // 附件（content.attachments）原样保留。
        _ = specialStorage.set(slot, content: content, in: activeId)

        ThumbnailProvider.shared.invalidateSlot(specialSlotId: activeId, slot: slot)

        var newSlots = slots
        newSlots[slot] = content
        slots = newSlots

        loadedSpecialSlotId = activeId
        refreshTrigger = UUID()
        NSLog("[ClipSlots] CLEAR BODY specialSlot=\(activeId) slot=\(slot) keptAttachments=\(content.attachments.count)")
        recomputeAutoPreviews()
        showFloatingNotice(FloatingNotice(
            title: "已删除内容",
            subtitle: content.attachments.isEmpty ? "槽位 \(slot)" : "槽位 \(slot)（附件已保留）",
            iconName: "xmark.circle",
            kind: .info
        ))
    }

    // MARK: - v2.11.0 槽位缩略图手动上传

    /// 入口 1：调起系统交互式截图，框选结果设为槽位缩略图。
    ///
    /// `screencapture -i` 会**阻塞到用户完成框选**（可能几十秒），所以整个采集 + 压缩流程都派到
    /// 后台队列，只在最后回主线程落盘刷 UI。若放在主线程，取景期间整个 App 会假死。
    ///
    /// v2.11.0 hotfix：取景前会先隐藏 ClipSlots 自己的窗口、截完自动恢复（微信/飞书同款体验），
    /// 具体实现见 `ScreenshotWindowHider`。隐藏/恢复由 `captureInteractiveScreenshot` 内部闭环，
    /// 这里不需要（也不应该）自己插手窗口状态。
    ///
    /// v2.11.0：屏幕录制权限未授权时，`captureInteractiveScreenshot` 会直接返回 nil 并弹出置顶
    /// 引导面板（`ScreenRecordingPermissionGuide`），不会走到这里的错误提示分支——所以「返回 nil」
    /// 现在有两种含义：用户 Esc 取消，或权限引导已接管。两者都应静默返回。
    func captureManualThumbnail(_ slot: Int) {
        let activeId = currentSpecialSlotId
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                guard let shot = try ManualThumbnailMaker.captureInteractiveScreenshot() else {
                    return  // 用户按 Esc 取消——静默返回，不打扰
                }
                defer { try? FileManager.default.removeItem(at: shot) }
                let data = try ManualThumbnailMaker.normalizedJPEGData(from: shot)
                DispatchQueue.main.async {
                    self.applyManualThumbnail(slot, in: activeId, jpegData: data, sourceLabel: "截图")
                }
            } catch {
                DispatchQueue.main.async {
                    self.showFloatingNotice(FloatingNotice(
                        title: "设置缩略图失败",
                        subtitle: error.localizedDescription,
                        iconName: "exclamationmark.triangle",
                        kind: .warning
                    ))
                }
            }
        }
    }

    /// 入口 2：弹出文件选择器，把用户选中的图片设为槽位缩略图。
    ///
    /// NSOpenPanel 必须在主线程跑；**压缩**（可能要解一张几千万像素的照片）则派到后台，
    /// 避免选完图后界面卡一下。
    func uploadManualThumbnail(_ slot: Int) {
        let activeId = currentSpecialSlotId
        guard let url = ManualThumbnailMaker.pickImageFile(slot: slot) else { return }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let data = try ManualThumbnailMaker.normalizedJPEGData(from: url)
                DispatchQueue.main.async {
                    self.applyManualThumbnail(slot, in: activeId, jpegData: data, sourceLabel: url.lastPathComponent)
                }
            } catch {
                DispatchQueue.main.async {
                    self.showFloatingNotice(FloatingNotice(
                        title: "设置缩略图失败",
                        subtitle: error.localizedDescription,
                        iconName: "exclamationmark.triangle",
                        kind: .warning
                    ))
                }
            }
        }
    }

    /// 移除手动缩略图，回落到自动生成逻辑。
    func clearManualThumbnail(_ slot: Int) {
        applyManualThumbnail(slot, in: currentSpecialSlotId, jpegData: nil, sourceLabel: "")
    }

    /// 两个入口共用的落盘 + 刷新收口。**必须在主线程调用。**
    ///
    /// 关键点：只把字节塞进 `pendingManualThumbnailData` 交给存储层，绝不自己往 live 目录写文件。
    /// `SlotStorage.writeSlotContent` 是「staging 整目录原子 swap」，直接写 live 的文件会在下一次
    /// 任意槽位写入时被物理抹掉（详见 SlotContent.pendingManualThumbnailData 的注释）。
    func applyManualThumbnail(_ slot: Int, in specialSlotId: String, jpegData: Data?, sourceLabel: String) {
        // 采集期间用户可能已经切走了组：此时若还按当前组写，就会把图设到**另一个组的同号槽位**上。
        // 明确中止并告知，而不是悄悄设错地方。
        guard specialSlotId == currentSpecialSlotId else {
            showFloatingNotice(FloatingNotice(
                title: "已取消设置缩略图",
                subtitle: "操作过程中切换了分组",
                iconName: "exclamationmark.arrow.triangle.2.circlepath",
                kind: .warning
            ))
            return
        }

        suppressWatcher()
        let storage = canvasStorage(groupId: specialSlotId)
        slotWriteQueue.async { [weak self] in
            let archive = SlotUndoMediaArchive.shared
            let result = Result { () -> (SlotContent, SlotUndoSnapshot)? in
                try StorageLock.shared.withLock(timeout: 0.15) {
                    var content = try storage.editorSnapshot(slot, in: specialSlotId).content
                    if jpegData == nil, !content.hasManualThumbnail { return nil }
                    var cover = SlotContent()
                    cover.contentId = content.manualThumbnailId ?? ""
                    cover.updatedAt = 0
                    cover.manualThumbnailId = content.manualThumbnailId
                    let title = "\(jpegData == nil ? "移除" : "设置")槽位 \(slot) 缩略图"
                    let undo = try archive.seal(.init(slots: [slot: cover], labels: [:],
                        title: title, groupId: specialSlotId, affectedSlots: [slot], thumbnailOnly: true),
                        storageRoot: storage.storageRoot, replacingHistory: true)
                    let newID = jpegData.map { _ in UUID().uuidString }
                    content.manualThumbnailId = newID
                    content.pendingManualThumbnailData = jpegData
                    content.contentId = UUID().uuidString
                    content.updatedAt = Date().timeIntervalSince1970
                    guard storage.set(slot, content: content, in: specialSlotId),
                          let saved = storage.getOrUnknown(slot, in: specialSlotId),
                          saved.manualThumbnailId == newID else {
                        archive.releasePending(undo.mediaArchiveID)
                        throw AgentCanvasError.writeFailed
                    }
                    return (saved, undo)
                }
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let value?):
                    let (saved, undo) = value
                    guard let self else { archive.releasePending(undo.mediaArchiveID); return }
                    self.recordCommittedUndo(undo)
                    ThumbnailProvider.shared.invalidateSlot(specialSlotId: specialSlotId, slot: slot)
                    if self.displayedSpecialSlotId == specialSlotId {
                        self.slots[slot] = saved
                        self.refreshTrigger = UUID()
                        self.recomputeAutoPreviews()
                    }
                    self.bumpCanvasSlotRevision()
                    self.showFloatingNotice(FloatingNotice(
                        title: jpegData == nil ? "已移除缩略图" : "已设置缩略图",
                        subtitle: jpegData == nil ? "槽位 \(slot) 恢复自动预览" : "槽位 \(slot) · \(sourceLabel)",
                        iconName: jpegData == nil ? "arrow.uturn.backward" : "photo.badge.checkmark",
                        kind: .success))
                case .success(nil): break
                case .failure(let error):
                    self?.transientUI.showToast("缩略图未保存：\(error.localizedDescription)")
                }
            }
        }
    }

    func clearSlotWithConfirmation(_ slot: Int) {
        // UNDO-1 (v2.10.95): 快照移到 clearSlot() 内部（点「取消」不再白占撤销额度）。
        if !specialSlotSettings.confirmBeforeClearSingleSlot {
            clearSlot(slot)
            return
        }

        let alert = NSAlert()
        alert.messageText = "清空槽位 \(slot)？"
        alert.informativeText = "该操作会删除当前槽位中的内容。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")

        let checkbox = NSButton(checkboxWithTitle: "不再提醒", target: nil, action: nil)
        alert.accessoryView = checkbox

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        if checkbox.state == .on {
            do {
                try specialStorage.updateSettings { $0.confirmBeforeClearSingleSlot = false }
                specialSlotSettings.confirmBeforeClearSingleSlot = false
            } catch {
                NSLog("[ClipSlots] update confirmBeforeClearSingleSlot failed: \(ApplicationDiagnostics.error(error))")
            }
        }

        clearSlot(slot)
    }

    // MARK: - Label

    @discardableResult func setLabel(_ slot: Int, label: String?, in groupID: String? = nil) -> Bool {
        let activeId = groupID ?? displayedSpecialSlotId
        let normalized = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        do {
            var nextUndo = undoStack, nextRedo = redoStack
            try slotWriteQueue.sync {
                try StorageLock.shared.withLock(timeout: 0.15) {
                    guard !StorageLock.shared.isDegraded else { throw AgentCanvasError.busy }
                    guard specialStorage.loadIndex().specialSlots.contains(where: { $0.id == activeId }) else {
                        throw AgentCanvasError.unavailable
                    }
                    if (specialStorage.getLabel(slot, in: activeId) ?? "") == normalized { return }
                    nextUndo.push(makeTitleSnapshot(slot: slot, groupID: activeId,
                                                   title: "修改槽位 \(slot) 标题"))
                    nextRedo.removeAll(forGroup: activeId)
                    let history = try JSONEncoder().encode(PersistedHistory(undo: nextUndo, redo: nextRedo))
                    suppressWatcher()
                    try specialStorage.writeTitle(slot, label: normalized, in: activeId, historyData: history)
                }
            }
            undoStack = nextUndo
            redoStack = nextRedo
            if displayedSpecialSlotId == activeId {
                if normalized.isEmpty { labels.removeValue(forKey: slot) }
                else { labels[slot] = normalized }
            }
            _ = persistHistory(commitCanonical: false)
            return true
        } catch {
            transientUI.showToast("标题未保存，原内容已保留。\(error.localizedDescription)", duration: 4)
            return false
        }
    }

    private func makeTitleSnapshot(slot: Int, groupID: String, title: String) -> SlotUndoSnapshot {
        let original = specialStorage.getLabel(slot, in: groupID)
        return SlotUndoSnapshot(slots: [slot: SlotContent(contentId: "title-history")],
            labels: original.map { [slot: $0] } ?? [:], title: title, groupId: groupID,
            affectedSlots: [slot], labelsOnly: true)
    }

    // MARK: - v2.7.26 Hotkey Generation Guard
    // When config changes, remove old hotkeys before registering new ones.
    // Otherwise previous ctrl+option+number shortcuts can still fire and show HUD.
    func updateConfig(_ newConfig: AppConfig) {
        // v2.7.33: atomic replacement. Settings draft must not be active before
        // Save; after Save, no old hotkey reference may survive.
        HotKeyManager.shared.unregisterAll()
        hotkeyRegistrationErrors.removeAll()
        config = newConfig.normalizedForRuntime()
        config.save()
        // UNDO-3 (v2.10.97): 撤销步数改动立即生效（含截断已有历史）。
        applyUndoStepsLimit(config.undoSteps, persistIfTrimmed: true)
        onConfigChanged?()
        refreshTrigger = UUID()
        installLocalHotkeyGuardIfNeeded()
        objectWillChange.send()
    }

    // MARK: - Folder Import

    private let folderImportService = FolderImportService()
    private let batchImportService = BatchImportService()
    private var queuedImportURLs: [URL] = []
    private var processingImportSelection = false

    // MARK: - Toolbar Import (v2.6.4)

    /// Opens NSOpenPanel for multi-select files + folders, then shows import options.
    /// v2.10.14: 智能适配——若选中 .clipslotspack 则走「槽位包导入」，否则保持原有
    /// 批量导入图片/文件夹逻辑。文件类型放开为「图片/任意文件 + .clipslotspack」。
    func startToolbarImport() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.message = "选择要导入的文件、文件夹或槽位包（.clipslotspack）"

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        importSelectedURLs(panel.urls)
    }

    /// Classify all selections by content, then import packages serially. Keep
    /// ordinary files and report invalid packs instead of silently dropping them.
    func importSelectedURLs(_ urls: [URL]) {
        queuedImportURLs.append(contentsOf: urls)
        guard !processingImportSelection else { return }
        drainImportSelection()
    }

    private func drainImportSelection() {
        guard !queuedImportURLs.isEmpty else { processingImportSelection = false; return }
        processingImportSelection = true
        let urls = queuedImportURLs
        queuedImportURLs.removeAll()
        let maxChild = specialSlotSettings.maxChildSlotsPerSpecialSlot
        publishImportProgress(ImportProgress(title: "正在解析槽位包", detail: "读取包信息…"))
        DispatchQueue.global(qos: .userInitiated).async {
            let items = PackImportSelection.classify(urls, maxChildSlots: maxChild)
            DispatchQueue.main.async {
                self.publishImportProgress(nil)
                var packs: [URL] = []
                var files: [URL] = []
                var failures: [String] = []
                for item in items {
                    switch item {
                    case .pack(let url): packs.append(url)
                    case .file(let url): files.append(url)
                    case .invalid(let url, let error): failures.append("\(url.lastPathComponent)：\(error)")
                    }
                }
                func next(_ index: Int) {
                    if index < packs.count {
                        self.importPack(from: packs[index], completion: { next(index + 1) })
                        return
                    }
                    if !failures.isEmpty {
                        let alert = NSAlert()
                        alert.messageText = AppInterfaceStrings.text("无法导入")
                        alert.informativeText = failures.joined(separator: "\n\n")
                        alert.addButton(withTitle: AppInterfaceStrings.text("确定"))
                        alert.runModal()
                    }
                    if !files.isEmpty { self.presentImportOptions(for: files) }
                    self.processingImportSelection = false
                    if !self.queuedImportURLs.isEmpty { self.drainImportSelection() }
                }
                next(0)
            }
        }
    }

    // MARK: - Pack Export / Import (v2.10.14)

    /// 打开「打包导出」选择 sheet。无内容时直接提示。
    func startPackExport() {
        guard !specialSlots.isEmpty else {
            showFloatingNotice(FloatingNotice(
                title: "暂无可导出的内容",
                subtitle: "请先创建页面或槽位组",
                iconName: "shippingbox",
                kind: .warning))
            return
        }
        showingPackExport = true
    }

    /// sheet 确认后：后台预估体积 → 必要时二次确认 → 弹 NSSavePanel → 后台导出。
    func performPackExport(_ selection: PackExportSelection) {
        showingPackExport = false
        guard !selection.isEmpty else { return }

        let exporter = PackExporter(
            maxChildSlots: specialSlotSettings.maxChildSlotsPerSpecialSlot,
            appVersion: appVersionString())

        DispatchQueue.global(qos: .userInitiated).async {
            let bytes = exporter.estimateBytes(for: selection)
            DispatchQueue.main.async {
                let sizeMB = Double(bytes) / (1024.0 * 1024.0)
                if sizeMB > 50 {
                    let alert = NSAlert()
                    alert.messageText = AppInterfaceStrings.text("导出内容较大")
                    alert.informativeText = String(format: AppInterfaceStrings.text("压缩前估算约 %.1f MB，实际包大小以导出结果为准。确认导出？"), sizeMB)
                    alert.addButton(withTitle: "确认导出")
                    alert.addButton(withTitle: "取消")
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                }
                self.presentPackSavePanelAndExport(selection: selection, exporter: exporter)
            }
        }
    }

    /// v2.10.58: 强制把导出目标 URL 规范为恰好一个 `.clipslotspack` 扩展名。
    /// 用户可能在 NSSavePanel 里删掉扩展名、改成别的后缀、或误加重复后缀；这里统一收敛，
    /// 保证导出的包始终带正确扩展名（配合导入端的内容探测，双重加固误判问题）。
    static func enforcePackExtension(_ url: URL) -> URL {
        let ext = "clipslotspack"
        let suffix = ".\(ext)"
        var last = url.lastPathComponent
        // 去掉末尾重复的 `.clipslotspack.clipslotspack`。
        let dupSuffix = suffix + suffix
        while last.lowercased().hasSuffix(dupSuffix) {
            last = String(last.dropLast(suffix.count))
        }
        // 若末尾不是（大小写不敏感）`.clipslotspack`，补上一个。
        if !last.lowercased().hasSuffix(suffix) {
            last += suffix
        }
        return url.deletingLastPathComponent().appendingPathComponent(last)
    }

    private func presentPackSavePanelAndExport(selection: PackExportSelection, exporter: PackExporter) {
        let panel = NSSavePanel()
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd"
        panel.nameFieldStringValue = "ClipFlow_pack_\(df.string(from: Date())).clipslotspack"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if #available(macOS 12.0, *) {
            panel.allowedContentTypes = [UTType(filenameExtension: "clipslotspack") ?? .data]
        } else {
            panel.allowedFileTypes = ["clipslotspack"]
        }

        guard panel.runModal() == .OK, let url = panel.url else { return }

        // v2.10.58: 锁定扩展名——即便用户在保存框里改掉/删掉扩展名，也强制写成
        // 单个 `.clipslotspack`，避免导出的包因扩展名不对而在导入时被误判为普通文件。
        let finalURL = Self.enforcePackExtension(url)

        DispatchQueue.global(qos: .userInitiated).async {
            // v2.10.55: 进入构建阶段先显示不确定进度浮层（分母尚未统计出），随后 export 通过
            // onProgress 逐槽位上报，复用与导入完全同款的 ImportProgress 浮层。
            self.publishImportProgress(ImportProgress(title: "正在导出槽位包", detail: "准备打包…"))
            do {
                // P1-3 (v2.10.36): 接住导出结果里的 failedAttachments——旧实现丢弃返回值、无论是否有附件
                // 因源文件缺失/为空而被跳过，都无脑弹「导出成功」，用户完全不知道附件已丢。现在若有附件未能
                // 打包，改弹 warning 明确告知数量，避免「以为导全了、实际缺附件」的静默数据丢失。
                let result = try exporter.export(selection, to: finalURL, onProgress: { done, total, name in
                    // v2.10.55: 后台线程回调，统一经 publishImportProgress 切主线程驱动浮层。
                    self.publishImportProgress(ImportProgress(
                        title: "正在导出槽位包",
                        detail: name,
                        completed: done,
                        total: total))
                })
                DispatchQueue.main.async {
                    self.publishImportProgress(nil) // v2.10.55: 收起进度条浮层
                    let failedCount = result.failedAttachments.count
                    if failedCount > 0 {
                        self.showFloatingNotice(FloatingNotice(
                            title: "导出完成，但有 \(failedCount) 个附件未能打包",
                            subtitle: "源文件缺失或不可读，已跳过；其余内容已导出",
                            iconName: "exclamationmark.triangle.fill",
                            kind: .warning))
                    } else {
                        self.showFloatingNotice(FloatingNotice(
                            title: "导出成功",
                            subtitle: "已导出 \(selection.totalGroupCount) 个槽位组 · \(ByteCountFormatter.string(fromByteCount: result.archiveBytes, countStyle: .file))",
                            iconName: "square.and.arrow.up.fill",
                            kind: .success))
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.publishImportProgress(nil) // v2.10.55: 失败也收起进度条浮层
                    self.showFloatingNotice(FloatingNotice(
                        title: "导出失败",
                        subtitle: error.localizedDescription,
                        iconName: "xmark.circle.fill",
                        kind: .error))
                }
            }
        }
    }

    /// 导入 .clipslotspack：解析 manifest → 逐一解决页/组名冲突 → 写回存储 → 刷新。
    ///
    /// PK-1 (v2.10.15): 整个导入（大包 unzip + JSON 解码 + 逐槽位持锁写入）此前全部同步跑在
    /// 主线程，大包会阻塞 runloop 导致转圈/无响应（导出早已后台化，导入却没有）。改为把整个
    /// 导入放到后台队列执行；仅「冲突弹窗」（必须主线程）与最终 UI 更新回到主线程。冲突弹窗通过
    /// DispatchQueue.main.sync 同步取用户选择后继续在后台推进。
    func importPack(from packURL: URL, completion: (() -> Void)? = nil,
                    resultCompletion: ((Result<PackImportResult, Error>) -> Void)? = nil) {
        let importer = PackImporter(maxChildSlots: specialSlotSettings.maxChildSlotsPerSpecialSlot)

        DispatchQueue.global(qos: .userInitiated).async {
            defer { DispatchQueue.main.async { completion?() } }
            // v2.10.39: 进入解压/解析阶段先显示不确定进度浮层（total 未知）。
            self.publishImportProgress(ImportProgress(title: "正在解析槽位包", detail: "读取包信息…"))
            // 先校验是否为有效槽位包（readManifest 只解出 manifest.json，放后台即可）。
            let manifest: PackManifest
            do {
                manifest = try importer.readManifest(from: packURL)
            } catch {
                DispatchQueue.main.async {
                    self.publishImportProgress(nil)
                    self.showFloatingNotice(FloatingNotice(
                        title: "无法导入",
                        subtitle: error.localizedDescription,
                        iconName: "xmark.circle.fill",
                        kind: .error))
                    resultCompletion?(.failure(error))
                }
                return
            }
            guard !manifest.pages.isEmpty else {
                DispatchQueue.main.async {
                    self.publishImportProgress(nil)
                    self.showFloatingNotice(FloatingNotice(
                        title: "槽位包为空",
                        subtitle: "包内没有可导入的页面",
                        iconName: "tray",
                        kind: .warning))
                    resultCompletion?(.failure(PackImportError.manifestCorrupt("槽位包为空")))
                }
                return
            }

            // 冲突解决：逐一弹窗，支持「对后续所有冲突应用此选择」。
            // PK-1: resolver 在后台线程被同步调用，NSAlert 必须主线程，故通过 main.sync 取选择。
            var pageDecisionForAll: PackConflictResolution?
            var groupDecisionForAll: PackConflictResolution?

            let resolvePage: (String) -> PackConflictResolution = { name in
                if let d = pageDecisionForAll { return d }
                var decision: PackConflictResolution = .skip
                DispatchQueue.main.sync {
                    let (d, applyAll) = self.askPackConflict(kind: "页面", name: name)
                    decision = d
                    if applyAll { pageDecisionForAll = d }
                }
                return decision
            }
            let resolveGroup: (String, String) -> PackConflictResolution = { pageName, groupName in
                if let d = groupDecisionForAll { return d }
                var decision: PackConflictResolution = .skip
                DispatchQueue.main.sync {
                    let (d, applyAll) = self.askPackConflict(kind: "槽位组", name: "\(pageName) / \(groupName)")
                    decision = d
                    if applyAll { groupDecisionForAll = d }
                }
                return decision
            }

            // PK-2 (v2.10.15): 用开放式抑制窗口覆盖整个导入生命周期（含 >2s 的模态冲突弹窗），
            // 取代原先固定 2s 窗口——固定窗口会在用户停留弹窗期间过期，使导入写入触发 FSEvents 让
            // StorageDirectoryWatcher 反复 reloadAll（闪烁 / 当前页被重置）。此处置为 distantFuture，
            // 待完成后再收敛为 suppressWatcher(2.0) 覆盖尾随 FSEvents 并自然恢复。
            // CR-1 (v2.10.30): 改用加锁访问器直接写入，去掉原 `DispatchQueue.main.sync { ... }` 包裹——
            // 该 sync 若碰巧已在主线程执行会死锁；锁本身即保证线程安全，无需再切主队列。
            self.setIgnoreWatcherUntil(.distantFuture)

            do {
                // v2.10.39: 进入实际写入阶段，切换为「正在导入槽位包」，并随每组写入刷新进度。
                self.publishImportProgress(ImportProgress(title: "正在导入槽位包", detail: "准备写入…"))
                let result = try importer.importPack(
                    from: packURL,
                    resolvePageConflict: resolvePage,
                    resolveGroupConflict: resolveGroup,
                    onProgress: { done, total, name in
                        self.publishImportProgress(ImportProgress(
                            title: "正在导入槽位包",
                            detail: name.isEmpty ? "" : "写入槽位组「\(name)」",
                            completed: done,
                            total: total))
                    })
                DispatchQueue.main.async {
                    self.publishImportProgress(nil)
                    // P0-2 (v2.10.38): 收敛抑制窗口但跳过重指纹（导入后整树可达 1.6GB，指纹全树遍历
                    // 会与紧随的刷新抢磁盘 I/O）；刷新改用 reloadAllAsync，把逐槽磁盘读移出主线程，
                    // 消除「导入完成瞬间全量刷新钉死主线程 3-5s」的彩球。
                    self.suppressWatcher(2.0, recordFingerprint: false)
                    self.reloadAllAsync()
                    var subtitle = "导入 \(result.importedGroups) 组 / \(result.importedSlots) 槽位"
                    if result.skippedGroups > 0 { subtitle += "，跳过 \(result.skippedGroups) 组" }
                    self.showFloatingNotice(FloatingNotice(
                        title: "导入完成",
                        subtitle: subtitle,
                        iconName: "square.and.arrow.down.fill",
                        kind: .success))
                    resultCompletion?(.success(result))
                }
            } catch {
                DispatchQueue.main.async {
                    self.publishImportProgress(nil)
                    // P0-2 (v2.10.38): 同上，异步刷新 + 跳过重指纹（回滚也写盘，需时间窗覆盖其 FSEvents）。
                    self.suppressWatcher(2.0, recordFingerprint: false)
                    self.reloadAllAsync()
                    self.showFloatingNotice(FloatingNotice(
                        title: "导入失败",
                        subtitle: error.localizedDescription,
                        iconName: "xmark.circle.fill",
                        kind: .error))
                    resultCompletion?(.failure(error))
                }
            }
        }
    }

    /// 弹出冲突处理弹窗，返回 (选择, 是否应用到后续全部同类冲突)。
    private func askPackConflict(kind: String, name: String) -> (PackConflictResolution, Bool) {
        let alert = NSAlert()
        alert.messageText = "\(kind)「\(name)」已存在"
        alert.informativeText = "选择处理方式：追加新建（名称后加 -导入）、覆盖同名内容，或跳过。"
        alert.addButton(withTitle: "追加新建")   // .alertFirstButtonReturn
        alert.addButton(withTitle: "覆盖")        // .alertSecondButtonReturn
        alert.addButton(withTitle: "跳过")        // .alertThirdButtonReturn
        let suppress = NSButton(checkboxWithTitle: "对后续所有\(kind)冲突应用此选择", target: nil, action: nil)
        suppress.sizeToFit()
        alert.accessoryView = suppress

        let response = alert.runModal()
        let applyAll = suppress.state == .on
        switch response {
        case .alertFirstButtonReturn: return (.append, applyAll)
        case .alertSecondButtonReturn: return (.overwrite, applyAll)
        default: return (.skip, applyAll)
        }
    }

    private func appVersionString() -> String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.10.14"
    }

    /// Show import mode picker for the selected URLs, then execute. (v2.6.7: SwiftUI sheet)
    func presentImportOptions(for urls: [URL]) {
        // Classify selection
        var folderCount = 0
        var fileCount = 0
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey]) else { continue }
            if values.isDirectory == true { folderCount += 1 }
            else if values.isRegularFile == true { fileCount += 1 }
        }

        let totalItems = fileCount + folderCount
        guard totalItems > 0 else {
            showFloatingNotice(FloatingNotice(
                title: "没有可导入的文件",
                iconName: "tray", kind: .warning))
            return
        }

        // Single file: import directly without options
        if fileCount == 1 && folderCount == 0, let fileURL = urls.first {
            executeToolbarImport(urls: [fileURL], mode: .allTotal, sortRule: specialSlotSettings.folderImportSortRule)
            return
        }

        // v2.6.7: Show SwiftUI sheet instead of NSAlert
        let summary = ImportSelectionSummary(fileCount: fileCount, folderCount: folderCount)
        pendingImportSelection = PendingImportSelection(
            urls: urls,
            summary: summary,
            startSlot: 1,
            source: .toolbar
        )
    }

    /// Called when user confirms import options from the sheet. (v2.6.7)
    func executeImportSelection(_ selection: PendingImportSelection, choice: ImportChoiceMode) {
        let mode = resolveExpansionMode(choice: choice, summary: selection.summary)
        expandImportInBackground(urls: selection.urls, mode: mode,
            sortRule: specialSlotSettings.folderImportSortRule, startSlot: selection.startSlot)
    }

    /// Expand URLs using the given mode and delegate to handleBatchSave.
    func executeToolbarImport(urls: [URL], mode: ImportLimitMode, sortRule: FolderImportSortRule) {
        expandImportInBackground(urls: urls, mode: mode, sortRule: sortRule, startSlot: 1)
    }

    private func expandImportInBackground(urls: [URL], mode: ImportLimitMode,
                                          sortRule: FolderImportSortRule, startSlot: Int) {
        let target = (pageID: currentPageId, groupID: currentSpecialSlotId)
        Task { @MainActor in
        let expansion = await Task.detached(priority: .userInitiated) {
            FolderImportService().expandSelection(urls: urls, mode: mode, sortRule: sortRule)
        }.value
        guard !expansion.items.isEmpty else {
            showFloatingNotice(FloatingNotice(
                title: "没有可导入的文件",
                subtitle: expansion.folderCount > 0 ? "文件夹为空或无可读取文件" : "",
                iconName: "tray",
                kind: .warning
            ))
            return
        }

        handleBatchSave(
            items: expansion.items,
            startSlot: startSlot,
            expansion: expansion,
            target: target
        )
        }
    }

    func importFolderIntoCurrentSpecialSlot(_ folderURL: URL) {
        suppressWatcher() // v2.9.4 (#2): self-write
        let activeId = currentSpecialSlotId
        let options = FolderImportOptions(
            maxFiles: specialSlotSettings.maxChildSlotsPerSpecialSlot,
            includeHiddenFiles: false,
            recursive: false,
            sortRule: specialSlotSettings.folderImportSortRule
        )

        Task { @MainActor in
        do {
            let preview = try await Task.detached(priority: .userInitiated) {
                try FolderImportService().preview(folderURL: folderURL, options: options)
            }.value

            guard preview.totalImportableCount > 0 else {
                showAlert(message: "该文件夹中没有可导入文件")
                return
            }

            // Overflow check
            if preview.overflowed, !specialSlotSettings.suppressFolderOverflowWarning {
                let decision = confirmFolderOverflow(count: preview.totalImportableCount, max: options.maxFiles)
                switch decision {
                case .cancel: return
                case .confirm(let suppress):
                    if suppress {
                        try? specialStorage.updateSettings { $0.suppressFolderOverflowWarning = true }
                        specialSlotSettings.suppressFolderOverflowWarning = true
                    }
                }
            }

            // Overwrite check
            let hasContent = (1...config.slots).contains { !specialStorage.isEmpty($0, in: activeId) }
            if hasContent && specialSlotSettings.confirmBeforeOverwrite {
                guard confirmOverwriteCurrentSpecialSlot() else { return }
            }

            // Prepare each file before touching its target. A failed or cancelled
            // import must not clear the old body or the remaining slots.
            ThumbnailProvider.shared.invalidateSpecialSlot(specialSlotId: activeId)

            suppressWatcher() // v2.9.4 (#2): re-bump after any modal so the write burst below stays suppressed

            // APP-3 (v2.10.32): the clear + per-file makeSlotContent + set() burst (each set() a
            // cross-process flock, plus big-file bytes loaded by makeSlotContent) previously ran
            // synchronously on the main thread — a folder of hundreds of files froze the GUI. Move
            // the whole burst to a background serial queue and commit the reload/toast back on main.
            let willImportFiles = preview.willImportFiles
            let cancellation = try beginFileImport(title: "正在导入文件夹")
            // v2.10.39: 显示导入进度浮层，分母为将导入的文件数。
            publishImportProgress(ImportProgress(
                title: "正在导入文件夹", detail: "准备中…", completed: 0, total: willImportFiles.count))
            fileImportQueue.async { [weak self] in
                guard let self = self else { return }
                do {
                    var successCount = 0
                    var failCount = 0
                    for (idx, fileURL) in willImportFiles.enumerated() {
                        if cancellation.isCancelled { break }
                        self.suppressWatcher() // keep the self-write window fresh during a long import
                        let slotNumber = idx + 1
                        var content = self.folderImportService.makeSlotContent(for: fileURL)
                        // Regenerate identity so thumbnails and SwiftUI views refresh.
                        content.contentId = UUID().uuidString
                        content.updatedAt = Date().timeIntervalSince1970
                        do {
                            let snapshot = try self.slotWriteQueue.sync {
                                try self.specialStorage.editorSnapshot(slotNumber, in: activeId)
                            }
                            _ = try self.prepareAndCommitFile(content, snapshot: snapshot,
                                storage: self.specialStorage, cancellation: cancellation,
                                label: fileURL.lastPathComponent)
                            successCount += 1
                        } catch {
                            failCount += 1
                        }
                        // v2.10.39: 刷新导入进度。
                        self.publishFileImportProgress(cancellation, ImportProgress(
                            title: "正在导入文件夹",
                            detail: fileURL.lastPathComponent,
                            completed: idx + 1,
                            total: willImportFiles.count))
                    }

                    try? self.specialStorage.updateCurrentSpecialSlotSource(
                        sourceType: .folderImport,
                        sourcePath: folderURL.path,
                        groupID: activeId
                    )

                    DispatchQueue.main.async { [weak self] in
                        guard let self = self else { return }
                        // v2.10.87 (perf): 原 v2.10.60 在此循环写 slotRenderTokens「强制 UI 刷新缩略图」的
                        // 代码已删除。自 v2.10.73（方案③）起缩略图由 ThumbnailProvider 的 keyed 缓存驱动，
                        // 新内容带来新的 contentId/updatedAt 即形成新 key，下面的 reloadAllAsync() 把新内容
                        // 灌进 @Published slots 后缩略图自然刷新，无需再逐槽写一个没人读的 token。
                        self.reloadAllAsync()
                        self.refreshTrigger = UUID()
                        self.suppressWatcher(2.0)
                        self.finishFileImport(cancellation)
                        // v2.6.2: Floating notice instead of blocking alert
                        self.showFloatingNotice(FloatingNotice(
                            title: "已导入 \(successCount) 个文件",
                            subtitle: failCount > 0 ? "\(failCount) 个失败" : "当前槽位组",
                            iconName: failCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                            kind: failCount > 0 ? .warning : .success
                        ))
                    }
                } catch {
                    NSLog("[ClipSlots] Folder import (bg) error: \(ApplicationDiagnostics.error(error))")
                    DispatchQueue.main.async { [weak self] in
                        self?.finishFileImport(cancellation)
                        self?.showAlert(message: "导入失败: \(error.localizedDescription)")
                    }
                }
            }

        } catch {
            NSLog("[ClipSlots] Folder import error: \(ApplicationDiagnostics.error(error))")
            showAlert(message: "导入失败: \(error.localizedDescription)")
        }
        }
    }

    // MARK: - Dialogs

    private func confirmFolderOverflow(count: Int, max: Int) -> FolderOverflowDecision {
        let alert = NSAlert()
        alert.messageText = "文件数量超过槽位上限"
        alert.informativeText = "当前文件夹包含 \(count) 个可导入文件，但每个槽位组最多只能保存 \(max) 个子槽位。是否仅导入排序后的前 \(max) 个文件？"
        alert.addButton(withTitle: "确认导入前 \(max) 个")
        alert.addButton(withTitle: "取消")

        let checkbox = NSButton(checkboxWithTitle: "不再提醒", target: nil, action: nil)
        alert.accessoryView = checkbox

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            return .confirm(suppressFutureWarning: checkbox.state == .on)
        }
        return .cancel
    }

    private func confirmOverwriteCurrentSpecialSlot() -> Bool {
        let alert = NSAlert()
        alert.messageText = "是否覆盖当前槽位内容？"
        alert.informativeText = "批量导入会清空当前槽位组下已有的子槽位内容。是否继续？"
        alert.addButton(withTitle: "继续并覆盖")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func showAlert(message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "确定")
        alert.runModal()
    }

    // MT-3 (v2.10.30): 为「把阻塞的 alert.runModal() 改成非阻塞 beginSheetModal(for:)」提供宿主窗口。
    // 优先 keyWindow（非面板），退回第一个可见的非面板窗口。取不到窗口时返回 nil，调用方回退到 runModal()。
    private func sheetHostWindow() -> NSWindow? {
        if let key = NSApp.keyWindow, !(key is NSPanel) { return key }
        return NSApp.windows.first(where: { !($0 is NSPanel) && $0.isVisible })
    }

    // MARK: - File Detection

    func handleCapturedContentForSave(_ content: SlotContent, targetSlot: Int) {
        suppressWatcher() // v2.9.4 (#2): self-write (covers all save/import sub-paths below)
        let activeId = currentSpecialSlotId
        let folderURLs = content.detectedFolderURLs

        // v2.6.4: Route multi-folder to import mode picker
        if folderURLs.count > 1 {
            presentImportModePickerForFolder(folderURLs, startSlot: targetSlot)
            return
        }
        if folderURLs.count == 1 {
            handleSingleFolderSave(folderURLs[0], targetSlot: targetSlot)
            return
        }

        // v2.6.0: Detect batch file save
        if let batchItems = batchImportService.detectBatchItems(from: content),
           batchItems.count > 1 {
            handleBatchSave(items: batchItems, startSlot: targetSlot)
            return
        }

        if let fileURL = content.primaryFileURL {
            saveCapturedFile(content, url: fileURL, slot: targetSlot, groupID: activeId)
            return
        }

        // Check if overwriting (before save)
        // P1 (v2.10.50): 保存前不再同步 specialStorage.get() 抢跨进程 flock（锁竞争时主线程最长阻塞 ~5s）。
        // 改读内存快照 contentForSlotOrUnknown：命中当前组内存即用（无 flock，成本极低），仅在磁盘状态确实
        // UNKNOWN（内存未命中 AND 跨进程锁繁忙）时返回 nil。参照 saveHTMLToSlot / updateTextSlot（v2.10.45）：
        // UNKNOWN 时 ABORT，绝不用空占位覆盖——附件已外置，若带空 attachments 覆盖会触发原子换目录、
        // 永久丢失该槽已有附件字节。⚠️ 不能把 get 移到后台线程（会重踩 v2.10.36 lost-update 附件丢失坑）；
        // 此处仅把「读源」从磁盘换成内存快照，写盘仍走下方 slotWriteQueue 串行异步，last-write-wins 时序不变。
        guard let existingBeforeSave = contentForSlotOrUnknown(targetSlot) else {
            NSLog("[ClipSlots] handleCapturedContentForSave slot=\(targetSlot): storage state UNKNOWN (lock busy), aborting save to avoid dropping attachments")
            showFloatingNotice(FloatingNotice(title: "存储繁忙", subtitle: "槽位 \(targetSlot) 暂不可写，请稍后重试", iconName: "exclamationmark.triangle.fill", kind: .warning))
            return
        }

        // Normal save — regenerate identity so thumbnails and SwiftUI views refresh.
        var savedContent = content
        // Files have already been routed through lock-external preparation.
        savedContent.contentId = UUID().uuidString
        savedContent.updatedAt = Date().timeIntervalSince1970
        // v2.7.74: overwriting a slot's main content should keep its attachments,
        // which belong to the slot rather than the captured clipboard payload.
        savedContent.attachments = existingBeforeSave.attachments

        // UNDO-1 (v2.10.95): 保存/覆盖单槽（Cmd+Option+数字保存、自动存储落点、划词保存等的统一收口）
        // 算一步撤销。覆盖写不会销毁附件字节（存储层保留 + .trash 备份），故无需 materialize。
        guard captureUndoSnapshot(title: "保存到槽位 \(targetSlot)", affectedSlots: [targetSlot],
                                  preservesAttachments: true) else { return }

        ThumbnailProvider.shared.invalidateSlot(specialSlotId: activeId, slot: targetSlot)

        // MT-1 (v2.10.30): 单槽保存写盘同样走跨进程写锁（锁竞争时最长阻塞 ~5s），从主线程挪到后台队列，
        // 写完再回主线程更新内存 @Published / 标签 / 提示。要写入的内容在派发前固定为不可变快照，后台
        // 闭包不读取可变 @Published 状态。callers（saveToSlot / captureSelectionAndSaveToSlot）不依赖本
        // 方法的同步返回，故异步化安全。
        let contentToWrite = savedContent
        let existingSnapshot = existingBeforeSave
        // P0 (v2.10.53): 派发写盘前先在主线程做一次同步「乐观内存更新」，对齐 v2.10.36 为 setAttachments 打的
        // 补丁。此前 slots[targetSlot] 的刷新被推迟到「后台写盘完成回主线程」之后（且仅 stillOnActiveGroup 时），
        // 这段窗口内内存 slots[targetSlot] 仍是【旧值】。若窗口内用户编辑另一槽位 B（updateTextSlot /
        // updateHTMLSlot / saveHTMLToSlot）触发 persistCurrentSpecialSlotData——它在主线程抓 slots 全量快照
        // （含旧的 A）再逐槽写盘并追加到同一 FIFO 串行 slotWriteQueue——就会在 set(A,新内容) 之后再执行
        // set(A,旧内容)，旧内容稳定地最后落盘，把刚保存的新内容静默覆盖（lost update）。跨进程写锁被占用
        // （CLI 批量写 / 另一实例持锁）时窗口最长可达 ~5s，极易复现。修法：写盘前把新内容同步写进内存快照，
        // 关闭 lost-update 窗口；磁盘写盘仍走下方后台串行队列，last-write-wins 时序不变；异步回调里的内存刷新
        // 保留作二次确认。仅当当前内存视图确属 activeId（loadedSpecialSlotId == activeId）时才更新，避免污染错组。
        if loadedSpecialSlotId == activeId {
            slots[targetSlot] = contentToWrite
        }
        slotWriteQueue.async { [weak self] in  // P1-1 (v2.10.35): 串行写队列，防并发错序覆盖
            guard let self = self else { return }
            let success = self.specialStorage.set(targetSlot, content: contentToWrite, in: activeId)
            // The storage writer rewrites file URLs to body-files/. Publish the
            // committed shape so immediate paste/open no longer uses the source.
            let committedContent = success
                ? self.specialStorage.getOrUnknown(targetSlot, in: activeId) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard success else {
                    NSLog("[ClipSlots] SAVE FAIL specialSlot=\(activeId) slot=\(targetSlot)")
                    // P2-1 (v2.10.54): 写盘失败时回滚乐观内存更新（第 5212 行提前写入的 contentToWrite），
                    // 避免内存（新内容）与磁盘（旧内容）长期不一致。仅当仍停留同组、且内存快照确为本次写入
                    // 的值（未被后续写入覆盖）时才回滚回 existingSnapshot。
                    if self.loadedSpecialSlotId == activeId,
                       self.slots[targetSlot]?.contentId == contentToWrite.contentId {
                        self.slots[targetSlot] = existingSnapshot
                        self.refreshTrigger = UUID()
                    }
                    self.showFloatingNotice(FloatingNotice(
                        title: "保存失败",
                        subtitle: "槽位 \(targetSlot) 写入失败，请重试",
                        iconName: "xmark.circle.fill",
                        kind: .error
                    ), duration: 2.5)
                    return
                }
                // P1-2 (v2.10.34): 组一致性守卫。本闭包在后台写盘（最长阻塞 ~5s 抢锁）完成后才回到
                // 主线程，这期间用户可能已切到别的组（currentSpecialSlotId 变了）。磁盘写已按捕获的
                // activeId 落到正确的组，但下面的内存刷新（slots / render token / loadedSpecialSlotId）
                // 与 setLabel（其内部按【当前】currentSpecialSlotId 写盘+内存）若无条件执行，会把「旧组
                // 的内容」灌进「新当前组」的内存视图，并把文件名标签持久化到错组——即污染错组内存 +
                // 标签写错组。故仅当仍停留在 activeId 时才刷新内存并走 setLabel；已切组时跳过内存刷新，
                // 且仅把文件名标签按 activeId 直接持久化到正确组的磁盘（不碰任何内存），避免标签丢失。
                let stillOnActiveGroup = (self.currentSpecialSlotId == activeId)
                if stillOnActiveGroup,
                   self.slots[targetSlot]?.contentId == contentToWrite.contentId {
                    var newSlots = self.slots
                    newSlots[targetSlot] = committedContent ?? contentToWrite
                    self.slots = newSlots
                    self.loadedSpecialSlotId = activeId
                    self.refreshTrigger = UUID()

                    // Update label to file name if present
                    if let fileURL = contentToWrite.primaryFileURL {
                        self.setLabel(targetSlot, label: fileURL.lastPathComponent)
                    }
                } else if !stillOnActiveGroup {
                    NSLog("[ClipSlots] SAVE 回调发现已切组（active=\(activeId) current=\(self.currentSpecialSlotId)），"
                        + "跳过内存刷新，仅按 activeId 持久化标签，避免污染错组内存 / 标签写错组")
                    if let fileURL = contentToWrite.primaryFileURL {
                        self.suppressWatcher() // 自写，避免文件监听回灌
                        _ = self.specialStorage.setLabel(targetSlot, label: fileURL.lastPathComponent, in: activeId)
                    }
                }

                NSLog("[ClipSlots] SAVE OK specialSlot=\(activeId) slot=\(targetSlot) items=\(contentToWrite.items.count) attachments=\(contentToWrite.attachments.count)")

                // v2.6.2: Floating notice with content summary
                if UserDefaults.standard.showSaveToast {
                    let summary = contentToWrite.noticeSummary
                    let isOverwrite = !existingSnapshot.isEmpty
                    self.showFloatingNotice(FloatingNotice(
                        title: isOverwrite ? "已覆盖槽位 \(targetSlot)" : "已保存到槽位 \(targetSlot)",
                        subtitle: "\(summary.typeTitle) · \(summary.detail)",
                        iconName: summary.iconName,
                        kind: .success
                    ))
                }
            }
        }
    }

    // MARK: - Batch Save (v2.6.1)

    private func saveCapturedFile(_ content: SlotContent, url: URL, slot: Int, groupID: String) {
        guard let expected = contentForSlotOrUnknown(slot) else {
            transientUI.showToast("存储繁忙，请稍后重试。")
            return
        }
        Task { @MainActor in
            do {
                let cancellation = try beginFileImport(title: "正在保存文件到槽位 \(slot)")
                defer { finishFileImport(cancellation) }
                var body = content
                body.manageBodyFile(url)
                let capturedBody = body
                let result: (before: SlotContent, after: SlotContent, undo: SlotUndoSnapshot) = try await withCheckedThrowingContinuation { continuation in
                    fileImportQueue.async {
                        do {
                            let snapshot = try self.slotWriteQueue.sync {
                                try self.specialStorage.editorSnapshot(slot, in: groupID)
                            }
                            guard AgentSlotBody(snapshot.content) == AgentSlotBody(expected),
                                  snapshot.content.managedBodyFiles == expected.managedBodyFiles else {
                                throw AgentCanvasError.conflict
                            }
                            let saved = try self.prepareAndCommitFile(capturedBody, snapshot: snapshot,
                                storage: self.specialStorage, cancellation: cancellation, label: url.lastPathComponent,
                                captureHistory: true)
                            continuation.resume(returning: saved)
                        } catch { continuation.resume(throwing: error) }
                    }
                }
                recordCommittedUndo(result.undo)
                if loadedSpecialSlotId == groupID,
                   slots[slot].map({ AgentSlotBody($0) == AgentSlotBody(result.before) }) != false {
                    slots[slot] = result.after
                }
                ThumbnailProvider.shared.invalidateSlot(specialSlotId: groupID, slot: slot)
                reloadAllAsync()
                bumpCanvasSlotRevision()
                showFloatingNotice(FloatingNotice(title: "已保存到槽位 \(slot)",
                    subtitle: url.lastPathComponent, iconName: "checkmark.circle.fill", kind: .success))
            } catch is CancellationError {
                transientUI.showToast("已取消保存")
            } catch {
                transientUI.showToast("保存失败：\(error.localizedDescription)", duration: 4)
            }
        }
    }

    private let maxAutoCreatePages: Int = 20
    private var isBatchPlanning = false

    private func handleBatchSave(
        items: [BatchImportItem],
        startSlot: Int,
        expansion: BatchImportExpansionResult? = nil,
        target: (pageID: String, groupID: String)? = nil
    ) {
        guard !isBatchPlanning else {
            showFloatingNotice(FloatingNotice(title: "正在准备批量保存，请稍候", iconName: "hourglass", kind: .info))
            return
        }
        let capturedTarget = target ?? (pageID: currentPageId, groupID: currentSpecialSlotId)
        isBatchPlanning = true
        Task { @MainActor in
        defer { isBatchPlanning = false }
        suppressWatcher() // v2.9.4 (#2): self-write (batch); re-bumped in the loop below
        // v2.6.2: Safety guards
        guard !isBatchSaving else {
            showFloatingNotice(FloatingNotice(
                title: "正在批量保存，请稍候", iconName: "hourglass", kind: .info))
            return
        }

        guard !items.isEmpty else {
            showFloatingNotice(FloatingNotice(
                title: "没有可保存的文件", iconName: "tray", kind: .warning))
            return
        }

        guard (1...config.slots).contains(startSlot) else {
            showFloatingNotice(FloatingNotice(
                title: "起始槽位无效", iconName: "exclamationmark.triangle.fill", kind: .error))
            return
        }

        let activeId = capturedTarget.groupID
        let originalPageId = capturedTarget.pageID
        let targetGroup = specialSlots.first { $0.id == activeId && $0.pageId == originalPageId }
            ?? (currentSpecialSlot?.id == activeId ? currentSpecialSlot : nil)
        guard pages.contains(where: { $0.id == originalPageId }), targetGroup != nil else {
            showFloatingNotice(FloatingNotice(
                title: "页面或槽位组不存在", iconName: "exclamationmark.triangle.fill", kind: .error))
            return
        }

        let pageGroups = specialSlots.filter { $0.pageId == originalPageId }
            .sorted { ($0.order, $0.id) < ($1.order, $1.id) }
        let allPages = pages
        let cfgSlots = config.slots
        let maxSpecial = specialSlotSettings.maxSpecialSlots
        let targetPageName = pages.first { $0.id == originalPageId }?.name ?? "页面"

        // Build target slot list: [(specialSlotId, slot)]
        var targets: [(specialSlotId: String, slot: Int)] = []

        // Current group from startSlot
        for s in startSlot...config.slots {
            targets.append((activeId, s))
        }

        // Find current group index
        let currentGroupIdx = pageGroups.firstIndex(where: { $0.id == activeId }) ?? 0

        // Subsequent existing groups in this page
        for i in (currentGroupIdx + 1)..<pageGroups.count {
            for s in 1...config.slots {
                targets.append((pageGroups[i].id, s))
            }
        }

        // Capacity: groups in current page + new groups we can create
        let existingCount = pageGroups.count
        let maxNewGroupsInPage = max(0, specialSlotSettings.maxSpecialSlots - existingCount)
        let newGroupsNeededInPage = min(maxNewGroupsInPage,
            max(0, (items.count - targets.count + config.slots - 1) / config.slots))

        // Calculate page-level capacity
        let capacityInPage = targets.count + newGroupsNeededInPage * config.slots
        var remainingAfterPage = max(0, items.count - capacityInPage)
        let pagesNeeded = min(maxAutoCreatePages,
            (remainingAfterPage + specialSlotSettings.maxSpecialSlots * config.slots - 1)
                / (specialSlotSettings.maxSpecialSlots * config.slots))

        let totalCapacity = capacityInPage + pagesNeeded * specialSlotSettings.maxSpecialSlots * config.slots

        let overwriteTargets = Array(targets.prefix(items.count))
        let overwriteCount: Int = await withCheckedContinuation { continuation in
            slotWriteQueue.async {
                continuation.resume(returning: self.countOverwrites(targets: overwriteTargets[...]))
            }
        }
        let plan = BatchSavePlan(
            items: items,
            startSlot: startSlot,
            willOverwriteCount: overwriteCount,
            needsNewGroups: newGroupsNeededInPage + pagesNeeded * maxSpecial,
            skippedFolderCount: 0,
            skippedUnsupportedCount: 0,
            availableCapacity: totalCapacity
        )

        // Show confirmation (updated to include page info)
        if !UserDefaults.standard.skipBatchSaveConfirmation || plan.willOverwriteCount > 0 {
            guard confirmBatchSaveV2(plan,
                currentGroupName: targetGroup?.name ?? "槽位组",
                pagesNeeded: pagesNeeded, pageName: targetPageName) else {
                return
            }
        }

        // Check capacity
        if plan.willSkipCount > 0 {
            guard confirmPartialBatchSave(plan) else {
                return
            }
        }

        let cancellation: FileImportCancellation
        do { cancellation = try beginFileImport(title: "正在导入文件") }
        catch { transientUI.showToast(error.localizedDescription); return }
        isBatchSaving = true
        // v2.10.39: 显示导入进度浮层，分母为将要保存的文件数。
        publishImportProgress(ImportProgress(
            title: "正在导入文件", detail: "准备中…", completed: 0, total: plan.willSaveCount))

        suppressWatcher() // v2.9.4 (#2): re-bump after confirmation modals, before the create/write burst

        // APP-3 (v2.10.32): the entire create-groups / create-pages + per-item makeSlotContent +
        // get + set + setLabel burst (each set/setLabel a cross-process flock, plus big-file bytes
        // loaded by makeSlotContent) previously ran SYNCHRONOUSLY on the main thread. MT-1 only
        // moved the single-slot write off-main; this batch call site was left behind, so importing
        // a folder of dozens~hundreds of files froze the GUI for seconds to minutes with no
        // response and no way to cancel — approaching a P0 under lock contention. isBatchSaving
        // only blocked re-entry; it did not yield the main thread. Fix: run the whole burst on a
        // background serial queue over an immutable item snapshot, then hop back to the main thread
        // to update @Published state, reloadAllAsync, and show the toast, clearing isBatchSaving
        // only after that completes.
        fileImportQueue.async { [weak self] in
            guard let self = self else { return }
            var savedCount = 0
            var failedCount = 0
            var overwrittenCount = 0
            var createdGroupCount = 0
            var createdPageCount = 0
            let itemsToSave = plan.willSaveCount
            var targets = targets

            // Create new groups in current page
            if newGroupsNeededInPage > 0 {
            for n in 1...newGroupsNeededInPage {
                let groupName = self.uniqueImportGroupName(existingNames: Set(pageGroups.map { $0.name }), startNumber: n)
                do {
                    let newGroup = try self.specialStorage.createSpecialSlot(name: groupName, pageId: originalPageId)
                    for s in 1...cfgSlots {
                        targets.append((newGroup.id, s))
                    }
                    createdGroupCount += 1
                } catch {
                    NSLog("[ClipSlots] Batch save: failed to create group: \(ApplicationDiagnostics.error(error))")
                    break
                }
            }
            } // end if newGroupsNeededInPage > 0

            // Create new pages if needed
            let remainingAfterPage = max(0, itemsToSave - targets.count)
            let actualPagesNeeded = min(pagesNeeded,
                (remainingAfterPage + maxSpecial * cfgSlots - 1)
                    / (maxSpecial * cfgSlots))

            let existingPageNames = Set(allPages.map { $0.name })
            if actualPagesNeeded > 0 {
            for pn in 1...actualPagesNeeded {
                let pageName = self.uniqueImportPageName(existingNames: existingPageNames, startNumber: pn + createdPageCount)
                do {
                    let newPage = try self.specialStorage.createPage(name: pageName, withDefaultGroup: false).page
                    createdPageCount += 1
                    // Create groups in the new page (up to maxSpecialSlots)
                    let groupsNeededInPage = min(maxSpecial,
                        max(0, (itemsToSave - targets.count + cfgSlots - 1) / cfgSlots))
                    if groupsNeededInPage > 0 {
                    for gn in 1...groupsNeededInPage {
                        let groupName = "导入 \(gn)"
                        do {
                            let newGroup = try self.specialStorage.createSpecialSlot(name: groupName, pageId: newPage.id)
                            for s in 1...cfgSlots {
                                targets.append((newGroup.id, s))
                            }
                            createdGroupCount += 1
                        } catch {
                            NSLog("[ClipSlots] Batch save: failed to create group in page: \(ApplicationDiagnostics.error(error))")
                            break
                        }
                    }
                    } // end if groupsNeededInPage > 0
                } catch {
                    NSLog("[ClipSlots] Batch save: failed to create page: \(ApplicationDiagnostics.error(error))")
                    break
                }
            }
            } // end if actualPagesNeeded > 0

            // Save items to targets
            for (index, item) in items.enumerated() {
                guard !cancellation.isCancelled, index < itemsToSave, index < targets.count else { break }
                self.suppressWatcher() // v2.9.4 (#2): keep the self-write window fresh during a long batch
                let target = targets[index]
                var content = self.batchImportService.makeSlotContent(for: item.fileURL)
                content.contentId = UUID().uuidString
                content.updatedAt = Date().timeIntervalSince1970

                // Check if overwriting
                do {
                    let snapshot = try self.slotWriteQueue.sync {
                        try self.specialStorage.editorSnapshot(target.slot, in: target.specialSlotId)
                    }
                    _ = try self.prepareAndCommitFile(content, snapshot: snapshot,
                        storage: self.specialStorage, cancellation: cancellation, label: item.fileName)
                    if !snapshot.content.isEmpty { overwrittenCount += 1 }
                    savedCount += 1
                } catch {
                    failedCount += 1
                }
                // v2.10.39: 刷新导入进度（已处理 = 已尝试的条目数）。
                self.publishFileImportProgress(cancellation, ImportProgress(
                    title: "正在导入文件",
                    detail: item.fileName,
                    completed: index + 1,
                    total: itemsToSave))
            }

            // Switch back to original page if we navigated away
            if pagesNeeded > 0 {
                try? self.specialStorage.switchToPage(id: originalPageId)
            }

            let refreshedIndex = self.specialStorage.loadIndex()
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                // Refresh state (must touch @Published on the main thread)
                // v2.14.0：同 selectAndActivateSpecialSlot —— 保留组永不进 `specialSlots`。
                self.specialSlots = refreshedIndex.specialSlots.filter {
                    !SpecialSlotStorage.isReservedGroupId($0.id)
                }
                self.pages = refreshedIndex.pages

                // v2.10.87 (perf): 原 v2.10.60 在此循环写 slotRenderTokens 的代码已删除，理由同批量导入
                // 路径——缩略图刷新由 ThumbnailProvider 的 keyed 缓存 + 下面 reloadAllAsync() 的真实内容
                // 变更驱动，token 自 v2.10.73 起已无任何读取点。

                // Reload current slots and show toast
                self.reloadAllAsync()
                self.refreshTrigger = UUID()

                // Count source folders
                let sourceFolderNames = Set(items.prefix(itemsToSave).compactMap { $0.sourceFolderName })
                let folderSourceCount = sourceFolderNames.count

                var parts: [String] = []
                parts.append("已保存 \(savedCount) 个文件")
                if cancellation.isCancelled { parts.append("已取消剩余导入") }
                if overwrittenCount > 0 { parts.append("覆盖 \(overwrittenCount) 个槽位") }
                if createdPageCount > 0 { parts.append("新建 \(createdPageCount) 个页面") }
                if createdGroupCount > 0 { parts.append("新建 \(createdGroupCount) 个槽位组") }
                if folderSourceCount > 0 { parts.append("来自 \(folderSourceCount) 个文件夹") }
                if failedCount > 0 { parts.append("\(failedCount) 个失败") }

                // v2.6.4: Include expansion context when available
                if let exp = expansion, exp.limitedByMode {
                    switch exp.mode {
                    case .firstTenTotal:
                        parts.append("已按设置只导入前 10 个")
                    case .firstTenPerFolder:
                        parts.append("每个文件夹前 10 个")
                    default:
                        break
                    }
                }

                let toast = parts.joined(separator: "，")
                if UserDefaults.standard.showSaveToast {
                    let iconName = failedCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                    self.showFloatingNotice(FloatingNotice(
                        title: "已批量保存 \(savedCount) 个文件",
                        subtitle: parts.dropFirst().joined(separator: "，"),
                        iconName: iconName,
                        kind: failedCount > 0 ? .warning : .success
                    ), duration: 2.5)
                }
                self.suppressWatcher(2.0) // 收敛抑制窗口，覆盖批量写入的尾随 FSEvents
                self.isBatchSaving = false
                self.finishFileImport(cancellation)
                NSLog("[ClipSlots] Batch save complete: \(toast)")
            }
        }
        }
    }

    private func countOverwrites(targets: ArraySlice<(specialSlotId: String, slot: Int)>) -> Int {
        targets.filter { target in
            !specialStorage.isEmpty(target.slot, in: target.specialSlotId)
        }.count
    }

    private func uniqueImportGroupName(existingNames: Set<String>, startNumber: Int) -> String {
        var n = startNumber
        while true {
            let name = "导入 \(n)"
            if !existingNames.contains(name) { return name }
            n += 1
        }
    }

    private func uniqueImportPageName(existingNames: Set<String>, startNumber: Int) -> String {
        var n = startNumber
        while true {
            let name = "导入页面 \(n)"
            if !existingNames.contains(name) { return name }
            n += 1
        }
    }

    private func confirmBatchSaveV2(_ plan: BatchSavePlan, currentGroupName: String, pagesNeeded: Int,
                                    pageName: String? = nil) -> Bool {
        let alert = NSAlert()
        alert.messageText = "批量保存文件？"
        alert.alertStyle = .informational

        var lines: [String] = []
        lines.append("即将保存 \(plan.items.count) 个文件。")
        lines.append("")
        let displayedPageName = pageName ?? currentPage?.name ?? "页面"
        lines.append("起点：页面「\(displayedPageName)」/ \(currentGroupName) / 槽位 \(plan.startSlot)")
        if pagesNeeded > 0 {
            lines.append("将新建：\(pagesNeeded) 个页面")
        }
        if plan.needsNewGroups > 0 {
            lines.append("将新建：\(plan.needsNewGroups) 个槽位组")
        }
        if plan.willOverwriteCount > 0 {
            lines.append("将覆盖：\(plan.willOverwriteCount) 个已有槽位")
        }

        alert.informativeText = lines.joined(separator: "\n")
        alert.addButton(withTitle: "开始保存")
        alert.addButton(withTitle: "取消")

        if plan.willOverwriteCount > 0 {
            let checkbox = NSButton(checkboxWithTitle: "以后覆盖时不再提醒", target: nil, action: nil)
            alert.accessoryView = checkbox
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                if checkbox.state == .on {
                    UserDefaults.standard.set(true, forKey: UserPreferenceKeys.skipOverwriteConfirmation)
                }
                return true
            }
            return false
        }

        return alert.runModal() == .alertFirstButtonReturn
    }

    private func confirmBatchSave(_ plan: BatchSavePlan, currentGroupName: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "批量保存文件？"
        alert.alertStyle = .informational

        var lines: [String] = []
        lines.append("即将保存 \(plan.items.count) 个文件。")
        lines.append("")
        let pageName = currentPage?.name ?? "页面"
        lines.append("起点：页面「\(pageName)」/ \(currentGroupName) / 槽位 \(plan.startSlot)")
        if plan.needsNewGroups > 0 {
            lines.append("将新建：\(plan.needsNewGroups) 个槽位组")
        }
        if plan.willOverwriteCount > 0 {
            lines.append("将覆盖：\(plan.willOverwriteCount) 个已有槽位")
        }

        alert.informativeText = lines.joined(separator: "\n")
        alert.addButton(withTitle: "开始保存")
        alert.addButton(withTitle: "取消")

        if plan.willOverwriteCount > 0 {
            let checkbox = NSButton(checkboxWithTitle: "以后覆盖时不再提醒", target: nil, action: nil)
            alert.accessoryView = checkbox
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                if checkbox.state == .on {
                    UserDefaults.standard.set(true, forKey: UserPreferenceKeys.skipOverwriteConfirmation)
                }
                return true
            }
            return false
        }

        return alert.runModal() == .alertFirstButtonReturn
    }

    private func confirmPartialBatchSave(_ plan: BatchSavePlan) -> Bool {
        let alert = NSAlert()
        alert.messageText = "只能保存部分文件"
        alert.informativeText = "当前可用容量只能保存前 \(plan.willSaveCount) 个文件，剩余 \(plan.willSkipCount) 个文件无法保存。\n\n原因：当前页面的槽位组数量已达到上限（\(specialSlotSettings.maxSpecialSlots) 个）。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "保存可用部分")
        alert.addButton(withTitle: "取消")

        return alert.runModal() == .alertFirstButtonReturn
    }

    private func handleSingleFolderSave(_ folderURL: URL, targetSlot: Int) {
        let alert = NSAlert()
        alert.messageText = "检测到文件夹"
        alert.informativeText = "当前剪贴板内容是文件夹 (\(folderURL.lastPathComponent))。\n你想如何处理？"
        alert.addButton(withTitle: "批量导入文件...")
        alert.addButton(withTitle: "作为普通文件保存")
        alert.addButton(withTitle: "取消")

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            // v2.6.4: Show import mode picker (first 10 / all)
            presentImportModePickerForFolder([folderURL], startSlot: targetSlot)
        case .alertSecondButtonReturn:
            let activeId = currentSpecialSlotId
            ThumbnailProvider.shared.invalidateSlot(specialSlotId: activeId, slot: targetSlot)
            suppressWatcher() // v2.9.4 (#2): self-write (bump right before the write, after the modal)
            // P1-4 (v2.10.35): makeSlotContent（可能读入大文件字节）+ specialStorage.set（跨进程 flock，
            // 锁竞争时最长阻塞 ~5s）此前同步跑在主线程，把文件夹当普通文件保存时会卡住 UI。改为把内容构造与
            // 写盘挪到统一串行写队列（与其他槽位写盘保序），写完再回主线程更新 @Published 视图与提示。
            slotWriteQueue.async { [weak self] in
                guard let self = self else { return }
                var content = self.folderImportService.makeSlotContent(for: folderURL)
                content.contentId = UUID().uuidString
                content.updatedAt = Date().timeIntervalSince1970
                let success = self.specialStorage.set(targetSlot, content: content, in: activeId)
                let committed = content
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    guard success else {
                        NSLog("[ClipSlots] save folder as normal FAIL specialSlot=\(activeId) slot=\(targetSlot)")
                        return
                    }
                    // 回主线程时可能已切组：仅当仍停留在原组才刷新内存视图，避免污染错组。
                    guard self.currentSpecialSlotId == activeId else { return }
                    var newSlots = self.slots
                    newSlots[targetSlot] = committed
                    self.slots = newSlots
                    self.loadedSpecialSlotId = activeId
                    self.refreshTrigger = UUID()
                    let summary = committed.noticeSummary
                    self.showFloatingNotice(FloatingNotice(
                        title: "已保存到槽位 \(targetSlot)",
                        subtitle: "\(summary.typeTitle) · \(summary.detail)",
                        iconName: summary.iconName,
                        kind: .success
                    ))
                }
            }
        default:
            break
        }
    }

    /// Show import mode picker for hotkey-sourced folder import. (v2.6.7: SwiftUI sheet)
    private func presentImportModePickerForFolder(_ folderURLs: [URL], startSlot: Int) {
        let folderCount = folderURLs.count
        let summary = ImportSelectionSummary(fileCount: 0, folderCount: folderCount)
        // v2.6.7: Bring window forward so the sheet is visible
        if let window = NSApp.windows.first(where: { !($0 is NSPanel) }) {
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        pendingImportSelection = PendingImportSelection(
            urls: folderURLs,
            summary: summary,
            startSlot: startSlot,
            source: .hotkey
        )
    }

    func createSpecialSlotAndImportFolder(_ folderURL: URL) {
        suppressWatcher() // v2.9.4 (#2): self-write (creates + switches group, then imports)
        do {
            let name = folderURL.lastPathComponent
            let slot = try specialStorage.createSpecialSlot(
                name: name,
                sourceType: .folderImport,
                sourcePath: folderURL.path
            )
            try specialStorage.switchToSpecialSlot(id: slot.id)
            // P0-1 (v2.10.50): 建组+切组读盘异步化（同 createSpecialSlot），避免主线程逐槽 flock 卡死。
            // 后续的文件夹导入原本依赖「reloadAll 之后」的时序（先把 UI 刷到新空组再往里导），故放进
            // reloadAllAsync 的完成回调里执行，保序不变；importFolder 内部按 currentSpecialSlotId 定位写入，
            // 不依赖 slots @Published 是否已回填，安全。开 GroupSwitchVeil 平滑过渡。
            beginGroupSwitchTransition()
            reloadAllAsync { [weak self] in
                self?.importFolderIntoCurrentSpecialSlot(folderURL)
            }
        } catch {
            NSLog("[ClipSlots] createSpecialSlotAndImportFolder error: \(ApplicationDiagnostics.error(error))")
            showAlert(message: "创建槽位组失败: \(error.localizedDescription)")
        }
    }

    // MARK: - Global Search (v2.5.2)

    /// P0-1 (v2.10.38): a lightweight, main-thread-captured reference to one searchable group.
    /// Holds metadata and the storage root; group handles resolve on the worker because their
    /// initialization checks disk directories. `pages`/`specialSlots`
    /// are mutated only on the main thread, so we read them here (on main) and hand the rest off.
    typealias SearchableGroupRef = SlotGlobalSearchGroup

    /// Capture only in-memory metadata on main; resolve storage handles during expansion.
    func searchableGroupsSnapshot() -> [SearchableGroupRef] {
        var refs: [SearchableGroupRef] = []
        let groupsByPage = Dictionary(grouping: specialSlots, by: \.pageId)
        for page in pages {
            let groups = (groupsByPage[page.id] ?? []).sorted { ($0.order, $0.id) < ($1.order, $1.id) }
            for group in groups {
                refs.append(SearchableGroupRef(
                    pageId: page.id,
                    pageName: page.name,
                    pageOrder: page.order,
                    groupId: group.id,
                    groupName: group.name,
                    groupOrder: group.order,
                    storageRoot: specialStorage,
                    slotCount: config.slots
                ))
            }
        }
        return refs
    }

    /// 把捕获到的分组引用展开成「已命中」的逐槽搜索结果。SAFE to call off the main thread：
    /// `searchScanSnapshot` / `get` / `getLabel` 都在内部串行队列 + 跨进程锁下同步。
    ///
    /// ★ v2.11.7 hotfix11（搜索修复的第二处根因）：此前这里读 `group.storage.snapshot()`，
    /// 而 `snapshot()` 只是**进程内缓存**——只有本次会话被 `get(_:)` 读过的槽位才在里面，也就是
    /// 用户真正打开过的组。于是「全局」搜索静默漏掉所有没访问过的组：冷启动后搜默认组的 `10%`、
    /// 搜另一页 prompt 组的 `骑马`，UI 都是 0 命中，而 CLI（走磁盘）都能搜到。现在改为
    /// `searchScanSnapshot(slotCount:)`，从磁盘扫全库。
    ///
    /// 内存：扫描是 textOnly 的（图片 / 视频只留 type，不读字节，也不进常驻缓存），所以扫全库
    /// 不会把 11 GB 数据目录拉进内存。结果行保留文字和类型元数据；
    /// 仅当前选中的预览由 SearchResultHydratedPreview 异步完整读取媒体。
    static func expandSearchableSlots(_ groups: [SearchableGroupRef],
                                      query: String,
                                      filter: SlotFilterType,
                                      isCancelled: () -> Bool = { false }) -> [SlotGlobalSearchResult] {
        expandSearchableSlotsResult(groups, query: query, filter: filter,
                                    isCancelled: isCancelled).results
    }

    typealias SearchExpansion = SlotGlobalSearchWorker.Expansion

    static func expandSearchableSlotsResult(_ groups: [SearchableGroupRef],
                                            query: String,
                                            filter: SlotFilterType,
                                            isCancelled: () -> Bool = { false },
                                            onProgress: (([SlotGlobalSearchResult], Int) -> Void)? = nil) -> SearchExpansion {
        SlotGlobalSearchWorker.expand(groups, query: query, filter: filter,
                                      isCancelled: isCancelled, onProgress: onProgress)
    }

    /// Return all searchable slots across all pages and groups (read-only). Convenience
    /// composition of `searchableGroupsSnapshot()` + `expandSearchableSlots(_:)` for callers
    /// that don't need the two-phase (main-capture / off-main-expand) split.
    /// 空 query + `.all` 过滤器 = 不筛选，等价于「全部可搜索槽位」。
    func allSearchableSlots() -> [SlotGlobalSearchResult] {
        SlotStoreObservable.expandSearchableSlots(searchableGroupsSnapshot(), query: "", filter: .all)
    }
}

// MARK: - v2.7.33 HTML Text Extractor

private enum HTMLTextExtractor {
    static func plainText(from html: String) -> String {
        guard let data = html.data(using: .utf8),
              let attr = try? NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue],
                documentAttributes: nil
              ) else { return html }
        return attr.string
    }
}

// MARK: - v2.7.33 Config Normalizer

private extension AppConfig {
    func normalizedForRuntime() -> AppConfig {
        var copy = self
        copy.saveKey = HotkeyTemplateNormalizer.normalizedShortcut(saveKey, allowsSlotPlaceholder: true)
        copy.pasteKey = HotkeyTemplateNormalizer.normalizedShortcut(pasteKey, allowsSlotPlaceholder: true)
        copy.radialKey = HotkeyTemplateNormalizer.normalizedShortcut(radialKey, allowsSlotPlaceholder: false)
        return copy
    }
}

// MARK: - v2.7.34 HTML String Helpers

private extension String {
    func clipSlotsPlainTextFromHTML() -> String {
        replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func clipSlotsHTMLPreviewSummary(fallback: String) -> String {
        let text = clipSlotsPlainTextFromHTML()
        if !text.isEmpty { return text }
        return fallback.isEmpty ? "[HTML]" : fallback
    }
}
