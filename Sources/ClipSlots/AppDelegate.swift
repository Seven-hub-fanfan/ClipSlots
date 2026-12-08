import Cocoa
import ClipSlotsKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var store: SlotStoreObservable? {
        didSet {
            if let store, !pendingOpenFiles.isEmpty {
                let urls = pendingOpenFiles
                pendingOpenFiles.removeAll()
                DispatchQueue.main.async { store.importSelectedURLs(urls) }
            }
        }
    }
    private var pendingOpenFiles: [URL] = []

    // WindowGroup delivers the first URL through onOpenURL and forwards the
    // rest through this URL-based delegate method (including on cold launch).
    // Implementing only openFiles silently loses the remaining selection.
    func application(_ application: NSApplication, open urls: [URL]) {
        receiveOpenFiles(urls.filter(\.isFileURL))
        let accountURLs = urls.filter { $0.scheme == ClipFlowWebAuthorization.scheme }
        if !accountURLs.isEmpty {
            Task { @MainActor in
                for url in accountURLs { await ClipFlowAccountStore.shared.receive(url) }
            }
        }
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        receiveOpenFiles(filenames.map { URL(fileURLWithPath: $0) })
        sender.reply(toOpenOrPrint: .success)
    }

    private func receiveOpenFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let store { store.importSelectedURLs(urls) }
        else { pendingOpenFiles.append(contentsOf: urls) }
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.styleMask.contains(.titled) && !($0 is NSPanel) }?.makeKeyAndOrderFront(nil)
    }
    private let hotkeyManager = HotKeyManager.shared
    private let radialMenuController = RadialMenuWindowController()
    private var hotKeysReady = false
    // P2-9 (v2.10.9): 保证「存储锁降级为无锁」通知只弹一次可见提示。
    private var didShowLocklessNotice = false

    // v2.10.49 (perf 第一批 P2「缓存内存压力回收」): 监听系统内存压力事件。图库很大时缩略图缓存
    // (ThumbnailProvider) 与内联图/缩略图/元数据解码缓存 (SlotContent) 会持续占用内存；收到
    // .warning/.critical 时主动清空这些「可重建」缓存（下次访问自动重新解码/生成），把内存让给系统。
    // 纯增益：只清可重建的内存缓存，绝不触碰磁盘数据。
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    // MARK: - v2.10.91 App 外观同步（修复 AppKit 弹窗缺浅色）

    /// 上一次已应用的主题原始值，用于在 UserDefaults 变更通知里过滤掉与外观无关的写入。
    private var lastAppliedAppearanceRaw: String?
    @MainActor private lazy var dockIcon = ClipFlowDockIcon()

    /// 把 App 内选择的主题同步到 `NSApp.appearance`。
    ///
    /// 背景：主题原先**只**经 SwiftUI 的 `.preferredColorScheme` 生效，作用域仅限 SwiftUI 视图层级。
    /// `NSAlert`（删除槽位组 / 清空 / 覆盖等确认框）、`NSMenu`、`NSOpenPanel` 这些由 AppKit 拥有、
    /// 不在 SwiftUI 层级内的界面，跟随的是 `NSApp.effectiveAppearance`；而 `NSApp.appearance` 一直是
    /// nil（= 跟随系统）。所以「App 选浅色 + 系统深色」时这些弹窗全是深色，看起来就是「弹窗没有浅色界面」。
    ///
    /// 设置 `NSApp.appearance` 后一处生效、覆盖全部 AppKit 界面，不必逐个 NSAlert 去设 window.appearance。
    /// `.system` 时置 nil，保持「跟随系统」语义不变。这只影响外观呈现，不改变任何主题偏好的存储与语义。
    private func applyAppAppearance() {
        let raw = AppearanceDefaults.currentRawValue
        let mode = ThemeMode(rawValue: raw) ?? AppearanceDefaults.theme
        lastAppliedAppearanceRaw = raw
        NSApp.appearance = mode.nsAppearance
    }

    /// 监听主题偏好变化。主题由 SwiftUI 侧的 `@AppStorage("appearanceMode")` 写入 UserDefaults，
    /// 这里观察 UserDefaults 变更并在原始值真的变化时才重新应用，避免无关写入触发多余的外观刷新。
    private func startObservingAppearancePreference() {
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            // v2.11.7: 顺带把皮肤缓存对齐一次。SettingsView 切换时是先走 AppSkinCenter.apply 再写
            // defaults，这里只会判等直接返回；真正用得上的是「外部写入」——CLI / 调试时
            // `defaults write ... appearanceSkin`，或将来多窗口场景下另一处入口改了它。
            AppSkinCenter.syncFromDefaults()
            let raw = AppearanceDefaults.currentRawValue
            guard raw != self.lastAppliedAppearanceRaw else { return }
            self.applyAppAppearance()
        }
    }

    /// v2.11.7 hotfix6：把主题同步提前到 `willFinishLaunching`。
    ///
    /// 原来它在 `didFinishLaunching` 里，而 SwiftUI 的第一帧比那更早——首帧渲染时
    /// `NSApp.effectiveAppearance` 还是系统值而不是用户选的档位。表面色是动态色不受影响，
    /// 但任何在求值期读 appearance 的地方都会拿到错的档（这正是 hotfix6 修的
    /// 「新开 App 工具栏漂浮」）。阴影 token 已改成动态色从根上免疫，这里再把时序也修正一次：
    /// 两道保险，且顺带让首帧的 AppKit 界面（菜单栏、弹窗）就是对的。
    /// 两个工作区共用透明窗口边缘；SwiftUI 根视图负责隐藏 toolbar 材质。
    /// 不再在槽位页移除 fullSizeContentView，否则切页会重现白色标题带。
    private func normalizeMainWindowChrome() {
        // SwiftUI 建窗有时晚于 didFinishLaunching，拿不到就下一轮再试（最多几次，避免死循环）。
        func apply(retry: Int) {
            guard let window = NSApp.windows.first(where: {
                $0.styleMask.contains(.titled) && !($0 is NSPanel)
            }) else {
                guard retry > 0 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { apply(retry: retry - 1) }
                return
            }
            if CanvasChromePin.shared.isActive {
                CanvasChromePin.shared.reapply(window)
                return
            }
            let frame = window.frame
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = false
            if window.frame != frame { window.setFrame(frame, display: false) }
        }
        apply(retry: 10)
    }

    /// v2.11.8：主窗口离屏 / 最小化自救。
    ///
    /// 复现：上次退出时窗口停在外接 4K 屏上并被最小化，拔掉外接屏后启动，`System Events` 里
    /// window 1 的 position 是 (1766, -816)、`AXMinimized = true`——进程活着、Dock 图标在，
    /// 但用户屏幕上完全看不到窗口，体感就是「App 打不开」。系统的窗口状态恢复不保证落在当前屏幕排布内。
    ///
    /// 修法：拿到主窗口后，先 deminiaturize，再用 `MainWindowRescueGeometry` 判断窗口面积是否有
    /// 足够比例落在某块屏幕的 visibleFrame 内，不够就夹/居中回可见区域。只在「确实看不见」时动窗口，
    /// 正常摆位（含用户故意放副屏）一律不碰。
    private func rescueMainWindowVisibility() {
        func apply(retry: Int) {
            guard let window = NSApp.windows.first(where: {
                $0.styleMask.contains(.titled) && !($0 is NSPanel)
            }) else {
                guard retry > 0 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { apply(retry: retry - 1) }
                return
            }

            // 主屏放首位：完全离屏时的兜底落点用主屏，符合「窗口回到眼前」的直觉。
            var frames: [CGRect] = []
            if let main = NSScreen.main {
                frames.append(main.visibleFrame)
            }
            for screen in NSScreen.screens where !frames.contains(screen.visibleFrame) {
                frames.append(screen.visibleFrame)
            }

            // v2.17.5 修复「点最小化按钮之后窗口又自动弹回来」。
            // 触发链：某些系统构型下（外接屏 / Stage Manager / Dock magnification）
            // Dock 加/减最小化 tile 会顺带发出 `didChangeScreenParametersNotification`；
            // 这条通知我们订了 `rescueMainWindowVisibility`，旧版本不判位置就 `deminiaturize`
            // 任何 miniaturized 窗口——用户按下最小化 ~0.6s 后被系统 Dock 回填反弹上来，
            // 用户体感就是"最小化按钮点了没反应"。
            //
            // 修法：只在真正需要重新定位窗口时才 deminiaturize。miniaturized 状态下 window.frame
            // 仍是入 Dock 之前的位置，`needsRescue` 可以直接用它判断；不需要救就是用户自愿的
            // 最小化，一律不碰。只有确实检测到离屏（例如从副屏 restore 到无副屏排布）时，
            // 才先 deminiaturize 再 setFrame，保留原自救语义。
            let current = window.frame
            guard MainWindowRescueGeometry.needsRescue(window: current, visibleFrames: frames) else { return }
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            let rescued = MainWindowRescueGeometry.rescuedFrame(window: current, visibleFrames: frames)
            NSLog("[ClipSlots] rescue main window \(NSStringFromRect(current)) -> \(NSStringFromRect(rescued))")
            window.setFrame(rescued, display: true)
        }
        apply(retry: 10)
    }

    /// 点 Dock 图标 / 重新打开时也走一次自救（窗口已存在时系统只是把它 order front，
    /// 若它停在屏外照样看不见）。
    ///
    /// 没有主窗口时必须允许系统的默认 reopen 处理。
    /// `applicationShouldTerminateAfterLastWindowClosed` 为 `false`（关掉窗口 App 继续驻留），
    /// 所以「⌘W 关窗」之后进程还活着但零窗口。此前零窗口分支返回 `false`，
    /// 只对**已存在**的窗口 `makeKeyAndOrderFront`，挡住了 SwiftUI `WindowGroup`
    /// 默认的「reopen 时补一个窗口」。
    /// AppKit 的约定是 true = 执行正常任务，false = 不做任何事。
    /// 零窗口时返回 false 会阻止 SwiftUI WindowGroup 恢复主窗口。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // #region debug-point B:window-reopen
        #if DEBUG
        if ProcessInfo.processInfo.environment["CLIPSLOTS_WINDOW_PROBE"] == "1" { var r = URLRequest(url: URL(string: "http://127.0.0.1:7786/event")!); r.httpMethod = "POST"; r.httpBody = try? JSONSerialization.data(withJSONObject: ["sessionId": "window-lifecycle", "runId": ProcessInfo.processInfo.environment["CANVAS_DEBUG_RUN"] ?? "pre-fix", "hypothesisId": "B", "msg": "[DEBUG] reopen requested", "data": ["hasVisibleWindows": flag, "active": sender.isActive, "windows": sender.windows.map { ["number": $0.windowNumber, "class": String(describing: type(of: $0)), "visible": $0.isVisible, "mini": $0.isMiniaturized, "titled": $0.styleMask.contains(.titled)] }]]); URLSession.shared.dataTask(with: r).resume() }
        #endif
        // #endregion
        guard let window = NSApp.windows.first(where: {
            $0.styleMask.contains(.titled) && !($0 is NSPanel)
        }) else {
            return true
        }
        // v2.17.5：Dock 图标点击 / reopen 是「把窗口拉回眼前」的显式语义，必须无条件
        // deminiaturize。`rescueMainWindowVisibility` 从 v2.17.5 起只在真正离屏时才动
        // miniaturized 状态（否则用户主动最小化会被 didChangeScreenParametersNotification
        // 触发的自救弹回来），Dock 唤回不能再依赖它来出 Dock。
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        // 顺带救一次几何：万一窗口停在已消失的副屏上。此时 isMiniaturized 已经是 false，
        // 走「只 setFrame」的路径。
        rescueMainWindowVisibility()
        window.makeKeyAndOrderFront(nil)
        // 只 orderFront 常常只把窗口 order 到前面而不把 App 激活到 frontmost，加一次 activate
        // 与从 Dock 打开 App 的默认体验对齐。
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        LaunchDefaults.applyForUpdate()
        applyAppAppearance()
        dockIcon.start(in: NSApp)
        // 皮肤缓存也在首帧前对齐，避免首帧用默认皮肤画一遍再被通知刷成用户选的那套。
        AppSkinCenter.syncFromDefaults()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // #region debug-point A-C:window-lifecycle
        #if DEBUG
        if ProcessInfo.processInfo.environment["CLIPSLOTS_WINDOW_PROBE"] == "1" {
            for name in [NSWindow.willMiniaturizeNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification, NSWindow.didBecomeKeyNotification, NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                    var r = URLRequest(url: URL(string: "http://127.0.0.1:7786/event")!); r.httpMethod = "POST"; r.httpBody = try? JSONSerialization.data(withJSONObject: ["sessionId": "window-lifecycle", "runId": ProcessInfo.processInfo.environment["CANVAS_DEBUG_RUN"] ?? "pre-fix", "hypothesisId": "A-C", "msg": "[DEBUG] window lifecycle event", "data": ["event": name.rawValue, "active": NSApp.isActive, "window": (note.object as? NSWindow)?.windowNumber ?? -1, "windows": NSApp.windows.map { ["number": $0.windowNumber, "class": String(describing: type(of: $0)), "visible": $0.isVisible, "mini": $0.isMiniaturized, "mask": $0.styleMask.rawValue] }]]); URLSession.shared.dataTask(with: r).resume()
                }
            }
        }
        #endif
        // #endregion
        NSApp.setActivationPolicy(.regular)

        // v2.11.7 hotfix9: 离屏渲染顶部 chrome 预览图后立刻退出（仅当设置了
        // CLIPSLOTS_RENDER_PREVIEW）。用来在「窗口截不到图」的场景下验收观感，见 NeuPreviewRenderer。
        if NeuPreviewRenderer.runIfRequested() {
            NSApp.terminate(nil)
            return
        }

        #if DEBUG
        if PermissionRegression.startIfRequested() { return }
        #endif

        // v2.10.91: 启动即把 App 主题同步到 NSApp.appearance，并持续跟随后续切换。
        // 修复「NSAlert 等 AppKit 弹窗不跟随 App 主题、没有浅色界面」。详见 applyAppAppearance。
        // hotfix6 起 willFinishLaunching 已经跑过一次，这里保留是为了「delegate 被晚装」的场景。
        applyAppAppearance()
        dockIcon.start(in: NSApp)

        // v2.11.7 hotfix6: 窗口 chrome 与皮肤解绑（见 normalizeMainWindowChrome）。
        normalizeMainWindowChrome()
        // v2.11.8: 窗口被系统恢复到当前屏幕排布之外 / 最小化时的自救，见 rescueMainWindowVisibility。
        rescueMainWindowVisibility()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // 拔插外接屏、改分辨率/排布后，原本在副屏的窗口可能瞬间落到屏外。
            self?.rescueMainWindowVisibility()
        }
        NotificationCenter.default.addObserver(
            forName: AppSkinCenter.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.normalizeMainWindowChrome()
        }
        startObservingAppearancePreference()

        setupMemoryPressureMonitor()

        // P2-9 (v2.10.9): 跨进程存储锁降级为「无锁」时，另一 Agent 侧的 StorageLock 会且仅会
        // post 一次 Notification.Name("ClipSlotsStorageLockLockless")。这里注册 GUI 观察者，
        // 复用 FloatingNotice / FloatingNoticeWindowController 弹一次可见提示，告知用户多进程
        // 并发写入可能相互覆盖。用 didShowLocklessNotice 保证整个进程生命周期内只提示一次。
        NotificationCenter.default.addObserver(
            forName: Notification.Name("ClipSlotsStorageLockLockless"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self, !self.didShowLocklessNotice else { return }
            self.didShowLocklessNotice = true
            let reason = (note.userInfo?["reason"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            FloatingNoticeWindowController.shared.show(
                notice: FloatingNotice(
                    title: "存储锁不可用",
                    subtitle: reason.isEmpty
                        ? "多进程并发写入可能相互覆盖"
                        : "多进程并发写入可能相互覆盖（\(reason)）",
                    iconName: "exclamationmark.triangle.fill",
                    kind: .warning
                ),
                duration: 6.0
            )
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self = self,
                  let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else {
                return
            }
            self.store?.lastNonClipSlotsApp = app
        }

        NSLog("[ClipSlots] App launched, will setup hotkeys after store is set")
    }

    /// Called by main.swift after store is assigned. Idempotent — only sets up once.
    func setupHotKeysAfterStoreReady() {
        guard !hotKeysReady else { return }
        guard let store = store else {
            NSLog("[ClipSlots] ERROR: setupHotKeysAfterStoreReady called but store is nil")
            return
        }

        hotKeysReady = true

        NSLog("[ClipSlots] setupHotKeys storeInstanceID=\(store.instanceID) currentSpecialSlotId=\(store.currentSpecialSlotId) activeHotkeySpecialSlotId=\(store.activeHotkeySpecialSlotId)")

        store.onConfigChanged = { [weak self] in
            self?.reloadHotkeys()
        }

        setupHotKeys()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let canvasSaved = CanvasStore.flushAll()
        let agentSaved = AgentChatModel.flushAll()
        guard !canvasSaved || !agentSaved else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = canvasSaved ? "Agent 会话尚未保存" : "画布尚未保存"
        alert.informativeText = "写入失败，修改仍保留在内存中。请检查存储位置或磁盘空间后重试。"
        alert.addButton(withTitle: "返回继续编辑")
        alert.addButton(withTitle: "重试保存")
        if alert.runModal() == .alertSecondButtonReturn {
            let canvasSaved = CanvasStore.flushAll()
            let agentSaved = AgentChatModel.flushAll()
            if canvasSaved && agentSaved { return .terminateNow }
        }
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkeyManager.unregisterAll()
        radialMenuController.dismiss()
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
    }

    // v2.10.49 (perf 第一批 P2): 建立系统内存压力监听。收到 warning/critical 时清空可重建的
    // 缩略图缓存与内联图/缩略图/元数据解码缓存（下次访问会自动重建），主动回收内存。事件在主队列
    // 回调；ThumbnailProvider.clearCache 内部持 NSLock、SlotContent 缓存为 NSCache，均线程安全。
    private func setupMemoryPressureMonitor() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        source.setEventHandler { [weak source] in
            let event = source?.data ?? []
            let level = event.contains(.critical) ? "critical" : "warning"
            NSLog("[ClipSlots] memory pressure (\(level)) → 清空缩略图/内联图缓存回收内存")
            ThumbnailProvider.shared.clearCache()
            SlotContent.purgeAllInlineImageCaches()
        }
        source.resume()
        memoryPressureSource = source
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func setupHotKeys() {
        guard let store = store else { return }
        hotkeyManager.onRegistrationFailures = { [weak store] failures in
            store?.hotkeyRegistrationErrors = failures
        }
        hotkeyManager.startObservingShortcutConfigurationApps()

        let failures = hotkeyManager.register(
            config: store.config,
            onPaste: { [weak store] slot in
                guard let store = store else { return }
                guard !(NSApp.isActive && store.isSettingsPresented) else { return }
                NSLog("[ClipSlots] onPaste slot=\(slot) storeInstanceID=\(store.instanceID) activeHotkeySpecialSlotId=\(store.activeHotkeySpecialSlotId)")
                // v2.11.7 hotfix18: 画布在台上时，Cmd+数字的语义变成「把该槽位送进画布」，
                // 而不是写系统剪贴板 —— 用户在画布里按 Cmd+1 想要的是内容进节点，不是进别的 App。
                // hotfix19 起：有选中节点 → 填进它；**没有选中节点 → 直接在视口中央新建一个节点**
                // （旧行为是提示"请先选中一个节点"，等于把一次操作硬拆成两步）。
                // 画布没登记 handler（不在画布模式）时照旧走剪贴板，编辑模式行为完全不变。
                if CanvasCommandBridge.shared.handleSlotCommand(slot) { return }
                // v2.10.0: 方案A —— 拨杆状态分流。拨杆2「自动粘贴」开 → 走游标自动粘贴；关 → 原有单槽粘贴。
                if AutoModeState.shared.autoPasteEnabled {
                    store.autoPasteFromHotkey(slot)
                } else {
                    store.pasteSlot(slot)
                }
            },
            onSave: { [weak store] slot in
                guard let store = store else { return }
                guard !(NSApp.isActive && store.isSettingsPresented) else { return }
                NSLog("[ClipSlots] onSave slot=\(slot) storeInstanceID=\(store.instanceID) activeHotkeySpecialSlotId=\(store.activeHotkeySpecialSlotId)")
                // v2.10.0: 方案A —— 拨杆状态分流。拨杆1「自动存储」开 → 走空槽自动存储；关 → 原有单槽保存。
                if AutoModeState.shared.autoStoreEnabled {
                    store.autoStoreFromHotkey(slot)
                } else {
                    store.captureSelectionAndSaveToSlot(slot)
                }
            },
            onRadial: { [weak self] in
                guard !(NSApp.isActive && self?.store?.isSettingsPresented == true) else { return }
                self?.showRadialMenu()
            },
            onPrevious: { [weak store] in
                guard !(NSApp.isActive && store?.isSettingsPresented == true) else { return }
                store?.switchToPreviousSlotGroup()
            },
            onNext: { [weak store] in
                guard !(NSApp.isActive && store?.isSettingsPresented == true) else { return }
                store?.switchToNextSlotGroup()
            }
        )

        if !failures.isEmpty {
            store.hotkeyRegistrationErrors = failures
            NSLog("[ClipSlots] Hotkey registration failures: \(failures)")
        } else {
            store.hotkeyRegistrationErrors = []
        }
    }

    func reloadHotkeys() {
        hotkeyManager.unregisterAll()
        setupHotKeys()
    }

    private func showRadialMenu() {
        guard let store = store else { return }

        let mouseLocation = NSEvent.mouseLocation
        let frontmost = NSWorkspace.shared.frontmostApplication
        let targetsCanvas = CanvasCommandBridge.shared.acceptsSlotCommands

        // Filter out ClipSlots itself
        let previousApp: NSRunningApplication?
        if frontmost?.bundleIdentifier == Bundle.main.bundleIdentifier {
            previousApp = store.lastNonClipSlotsApp
        } else {
            previousApp = frontmost
            if let frontmost = frontmost {
                store.lastNonClipSlotsApp = frontmost
            }
        }

        NSLog("[ClipSlots] RADIAL show menu, previousPresent=\(previousApp != nil), frontmostPresent=\(frontmost != nil)")

        radialMenuController.show(
            at: mouseLocation,
            store: store,
            onSelectSlot: { [weak self] slot in
                guard let self = self else { return }
                NSLog("[ClipSlots] RADIAL selected slot=\(slot)")
                self.radialMenuController.dismiss()

                // v2.11.7 hotfix18/19: 画布在台上 → 内容进画布（有选中填进去，无选中则新建节点）。
                // **刻意不切回上一个 App**：目标就在 ClipSlots 自己的画布里，把前台让出去等于让用户
                // 看不到刚才那一步的结果，还得手动切回来。
                // Opening our radial panel must not change an external app's paste target.
                if targetsCanvas, CanvasCommandBridge.shared.handleSlotCommand(slot) { return }

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    if let previousApp = previousApp ?? self.store?.lastNonClipSlotsApp {
                        self.store?.lastNonClipSlotsApp = previousApp
                        previousApp.activate(options: .activateIgnoringOtherApps)   // P1-3
                    }
                    self.store?.pasteSlot(slot)
                }
            },
            onDismiss: { [weak self] in
                self?.radialMenuController.dismiss()
            }
        )
    }
}
