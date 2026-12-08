import SwiftUI
import AppKit
import ClipSlotsKit

/// 画布的滚轮 / 中键 / 键盘输入路由（v2.11.7 hotfix17、hotfix18 扩展键盘）。
///
/// ## 为什么需要它
///
/// SwiftUI 在 macOS 上没有任何原生手势能表达这两件事：
///   - **滚轮**：`DragGesture` 收不到 `scrollWheel`；把画布塞进 `ScrollView` 又会失去无限画布语义
///     （内容尺寸未知、缩放后滚动区间要重算，而且和 `scaleEffect` 打架）。
///   - **鼠标中键**：SwiftUI 只有左键语义，`otherMouseDown/Dragged/Up` 完全不可见。
///
/// ## 为什么监听器挂在这个 `ObservableObject` 上，而不是挂在 NSView 里
///
/// 第一版把 `NSEvent.addLocalMonitorForEvents` 装在自定义 `NSView.viewDidMoveToWindow` 里，
/// **实测有 bug**：日志显示那个 NSView 每秒被 SwiftUI 摘下再挂上一次（本项目主 store 单一
/// `@Published` 导致的整树重建，是已知技术债），于是监听器跟着反复安装/卸载，
/// 落在空窗期的滚轮与中键事件**全部丢失** —— 表现就是「滚一下有反应，再滚就没反应了」。
///
/// 现在监听器的寿命由 `@StateObject` 持有的这个对象决定（视图重建不影响它），NSView 退化为
/// 纯粹的**几何参照物**：提供画布区域的 bounds 与窗口坐标换算。谁被重挂都不再影响事件流。
///
/// ## 为什么 NSView 对鼠标透明
///
/// AppKit 的 `hitTest` 只认真实 subview，SwiftUI 自绘内容不是 subview —— 任何可命中的 AppKit
/// 子视图都会在命中判定上赢过它上面的节点卡片和浮动按钮。所以锚点视图 `hitTest` 直接返回 nil。
final class CanvasInputRouter: ObservableObject {
    /// (scrollDeltaX, scrollDeltaY, 是否精确滚动增量, 是否按下 Command, 光标在画布坐标系中的位置)
    var onScroll: ((CGFloat, CGFloat, Bool, Bool, CGPoint) -> Void)?
    var galleryScrollTarget: ((CGPoint) -> String?)?
    var galleryScrollHandlers: [String: CanvasGalleryWheelHandler] = [:]
    private var hoveredGalleryID: String?
    func updateGalleryHover(id: String? = nil, point: CGPoint? = nil, overCaption: Bool = false) {
        if hoveredGalleryID != id, let previous = hoveredGalleryID {
            galleryScrollHandlers[previous]?.hover(nil, false)
        }
        hoveredGalleryID = id
        if let id { galleryScrollHandlers[id]?.hover(point, overCaption) }
    }
    /// 中键拖动的**增量**位移（画布屏幕空间，y 向下为正）。
    var onMiddleDrag: ((CGSize) -> Void)?
    /// 中键松开。
    var onMiddleDragEnded: (() -> Void)?
    /// 键盘动作（Delete / Cmd+Z / Cmd+Shift+Z）。返回 true 表示已消费，事件不再下派。
    var onKeyAction: ((CanvasKeyBinding.Action) -> Bool)?
    var onLibraryKey: ((NSEvent) -> Bool)?
    var blocksCanvasInput: (() -> Bool)?
    /// A hosted project-home page owns its text input and keyboard navigation.
    var passesBlockedKeyboard: (() -> Bool)?
    var usesHandTool: (() -> Bool)?
    var onPointer: ((NSEvent, CGPoint) -> Bool)?
    var onHover: ((CGPoint?) -> Void)?
    var canPanAt: ((CGPoint) -> Bool)?
    var onCancelPointer: (() -> Void)?
    var allowsEditorFocus: (() -> Bool)?
    var canFocusEditorAt: ((CGPoint) -> Bool)?
    var isInsideStage: ((CGPoint) -> Bool)?
    /// 非发布属性：光标移动本身无需触发任何 SwiftUI 更新。
    var cursorPoint: CGPoint = .zero

    /// 几何参照物。弱引用：视图随时可能被 SwiftUI 摘掉，路由器不该把它吊住。
    weak var anchorView: NSView?

    /// 原生路由消费了点击，AppKit 不会自动将焦点从 Agent/提示词交给画布。
    /// 仅在确定点击属于画布选择时调用；文本控件仍保留自己的键盘语义。
    func claimKeyboardFocus() {
        guard let anchor = anchorView, let window = anchor.window else { return }
        activateForPointer(in: window)
        window.makeFirstResponder(anchor)
    }

    /// A consumed mouse-down never reaches NSWindow's normal key-window activation.
    /// First responder alone can receive Latin keys without owning caret/IME focus.
    private func activateForPointer(in window: NSWindow) {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
    }

    private var monitor: Any?
    private var middleDragging = false
    private var pointerOwned = false
    private var pointerAnchor: NSView?
    private var pointerWindow: NSWindow?
    private var lastMiddlePoint: CGPoint = .zero
    /// 一次滚轮/触控板平移手势是否已经归属给画布。
    ///
    /// v2.16.4：此前每个 scrollWheel 事件都会重新命中测试。如果长距离双指平移时光标扫过
    /// 左侧槽位库里的 `NSScrollView`，事件会突然改派给列表，画布平移当场中断。设计类画布（TapNow /
    /// Figma / Freeform）更接近「手势开始归谁，结束前就一直归谁」；所以这里在画布消费首帧后锁定
    /// 本次滚动序列，直到系统发出 ended/cancelled，或一小段时间内没有后续滚轮事件。
    private var scrollLockedToCanvas = false
    private var scrollGalleryID: String?
    private var scrollUnlockWork: DispatchWorkItem?
    private var spaceHeld = false
    #if DEBUG
    var regressionSpaceHeld: Bool { spaceHeld }
    #endif
    private var spaceDragging = false
    private var resignObserver: NSObjectProtocol?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel, .otherMouseDown, .otherMouseDragged, .otherMouseUp,
                       .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .mouseMoved, .keyDown, .keyUp]
        ) { [weak self] event in
            guard let self else { return event }
            let consumed = self.routeWithProbeEvidence(event)
            // #region debug-point A:window-button-routing
            #if DEBUG
            if ProcessInfo.processInfo.environment["CLIPSLOTS_WINDOW_PROBE"] == "1", event.type == .leftMouseDown || event.type == .leftMouseUp { var r = URLRequest(url: URL(string: "http://127.0.0.1:7786/event")!); r.httpMethod = "POST"; r.httpBody = try? JSONSerialization.data(withJSONObject: ["sessionId": "window-lifecycle", "runId": ProcessInfo.processInfo.environment["CANVAS_DEBUG_RUN"] ?? "pre-fix", "hypothesisId": "A", "msg": "[DEBUG] window button pointer routing", "data": ["type": event.type.rawValue, "point": NSStringFromPoint(event.locationInWindow), "consumed": consumed, "contentHit": String(describing: event.window?.contentView?.hitTest(event.locationInWindow)), "frameHit": String(describing: event.window?.contentView?.superview?.hitTest(event.locationInWindow)), "inCanvas": self.anchorView.map { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) } ?? false]]); URLSession.shared.dataTask(with: r).resume() }
            #endif
            // #endregion
            // #region debug-point B-C:control-delivery
            #if DEBUG
            if ProcessInfo.processInfo.environment["CLIPSLOTS_CONTROL_PROBE"] == "1", event.type == .leftMouseDown || event.type == .leftMouseUp { var r = URLRequest(url: URL(string: "http://127.0.0.1:7784/event")!); r.httpMethod = "POST"; r.httpBody = try? JSONSerialization.data(withJSONObject: ["sessionId": "slot-input-controls", "runId": ProcessInfo.processInfo.environment["CANVAS_DEBUG_RUN"] ?? "pre-fix", "hypothesisId": "B-C", "msg": "[DEBUG] native control delivery", "data": ["type": event.type.rawValue, "point": NSStringFromPoint(event.locationInWindow), "consumed": consumed, "key": event.window?.isKeyWindow ?? false, "active": NSApp.isActive, "hit": String(describing: event.window?.contentView?.hitTest(event.locationInWindow))]]); URLSession.shared.dataTask(with: r).resume() }
            #endif
            // #endregion
            return consumed ? nil : event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
        ) { [weak self] notification in
            // #region debug-point B:resign
            #if DEBUG
            if ProcessInfo.processInfo.environment["CLIPSLOTS_CANVAS_REGRESSION"] == "1" { var r = URLRequest(url: URL(string: "http://127.0.0.1:7780/event")!); r.httpMethod = "POST"; r.httpBody = try? JSONSerialization.data(withJSONObject: ["sessionId": "canvas-overlay-hit", "runId": ProcessInfo.processInfo.environment["CANVAS_DEBUG_RUN"] ?? "pre-fix", "hypothesisId": "B", "msg": "[DEBUG] window resign", "data": ["window": (notification.object as? NSWindow)?.windowNumber ?? -1, "anchor": self?.anchorView?.window?.windowNumber ?? -1]]); URLSession.shared.dataTask(with: r).resume() }
            #endif
            // #endregion
            guard let self, notification.object as? NSWindow === self.anchorView?.window else { return }
            self.resetHand()
            self.onHover?(nil)
            self.onCancelPointer?()
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        scrollUnlockWork?.cancel()
        scrollLockedToCanvas = false
        scrollGalleryID = nil
        middleDragging = false
        pointerOwned = false
        resetHand()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
    }

    deinit { stop() }

    private func resetHand() {
        pointerOwned = false
        pointerAnchor = nil
        pointerWindow = nil
        if spaceHeld { NSCursor.pop() }
        if spaceDragging || middleDragging { onMiddleDragEnded?() }
        spaceHeld = false
        spaceDragging = false
        middleDragging = false
    }

    #if DEBUG
    func routeForRegression(_ event: NSEvent) -> Bool { routeWithProbeEvidence(event) }
    func routeScrollForRegression(_ event: NSEvent, at point: CGPoint) -> Bool {
        scroll(event, at: point) { false }
    }
    #endif

    private func routeWithProbeEvidence(_ event: NSEvent) -> Bool {
        let consumed = handle(event)
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if env["CLIPSLOTS_PILE_PROBE"] == "1",
           Bundle.main.bundleIdentifier == "com.clipslots.app.canvas-v2174-test",
           let directory = env["CLIPSLOTS_FIXTURE_DIR"], directory.hasPrefix("/tmp/clipslots-v2174-"),
           [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) {
            let anchor = anchorView
            let row: [String: Any] = [
                "type": event.type.rawValue, "window": event.windowNumber,
                "anchorWindow": anchor?.window?.windowNumber ?? -1, "consumed": consumed,
                "sourceIndex": event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0,
                "windowPoint": NSStringFromPoint(event.locationInWindow),
                "localPoint": NSStringFromPoint(anchor?.convert(event.locationInWindow, from: nil) ?? .zero),
                "active": NSApp.isActive, "keyWindow": anchor?.window?.isKeyWindow ?? false,
                "pointerOwned": pointerOwned, "blocksCanvas": blocksCanvasInput?() ?? false,
                "unixSeconds": Date().timeIntervalSince1970
            ]
            let file = URL(fileURLWithPath: directory).appendingPathComponent("native-pointer-routing.jsonl")
            if !FileManager.default.fileExists(atPath: file.path) {
                FileManager.default.createFile(atPath: file.path, contents: nil)
            }
            if let handle = try? FileHandle(forWritingTo: file),
               let data = try? JSONSerialization.data(withJSONObject: row) {
                handle.seekToEndOfFile(); handle.write(data); handle.write(Data([10])); try? handle.close()
            }
        }
        #endif
        return consumed
    }

    /// 返回 true 表示事件已被画布吃掉，不再往下派发。
    private func handle(_ event: NSEvent) -> Bool {
        // A transient size picker owns Esc even if the canvas remains key.
        // Closing it must not also clear the selected node and its composer.
        if CanvasParameterPopoverSession.consumeEscape(event) { return true }
        // #region debug-point B:delete-routing
        #if DEBUG
        if event.type == .keyDown, ProcessInfo.processInfo.environment["CLIPSLOTS_REFERENCE_DELETE_PROBE"] == "1" { var r = URLRequest(url: URL(string: "http://127.0.0.1:7792/event")!); r.httpMethod = "POST"; r.httpBody = try? JSONSerialization.data(withJSONObject: ["sessionId": "canvas-reference-delete", "runId": ProcessInfo.processInfo.environment["CANVAS_DEBUG_RUN"] ?? "pre-fix", "hypothesisId": "B", "msg": "[DEBUG] key routing", "data": ["keyCode": event.keyCode, "window": event.windowNumber, "anchorWindow": anchorView?.window?.windowNumber ?? -1, "responder": anchorView?.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil", "editingText": anchorView?.window.map { isEditingText(window: $0) } ?? false]]); URLSession.shared.dataTask(with: r).resume() }
        #endif
        // #endregion
        guard let anchor = pointerOwned ? pointerAnchor ?? anchorView : anchorView,
              let window = pointerOwned ? pointerWindow ?? anchor.window : anchor.window,
              // 只处理落在**本窗口**的事件：App 还有 HUD / 圆盘等其它窗口，
              // 一个全局 monitor 若不做窗口过滤，会把它们的滚轮也算成画布平移。
              event.window === window
        else { return false }
        // Once a canvas press has been consumed, all its drags/releases stay
        // with that owner. A modifier, hover update or newly visible control
        // cannot replace an in-flight link with pan or another gesture.
        if pointerOwned && (event.type == .leftMouseDragged || event.type == .leftMouseUp) {
            let point = anchor.convert(event.locationInWindow, from: nil)
            cursorPoint = point
            _ = onPointer?(event, point)
            if event.type == .leftMouseUp {
                pointerOwned = false
                pointerAnchor = nil
                pointerWindow = nil
            }
            return true
        }

        // v2.17.5: 修复「最小化按钮点不动 / 点击程序坞图标唤不回窗口」。
        // v2.17.4 起本 monitor 开始拦截 `.leftMouseDown`，它是全 App 级 local monitor：
        // **先于** AppKit 的 sendEvent 触发，返回 nil 就把事件吞掉。画布模式下窗口开着
        // `fullSizeContentView`，红绿灯（miniaturize / close / zoom）和标题栏拖拽区都
        // 浮在画布之上，坐标同样会落进 anchor.bounds；只要 `handle` 里任意一个分支返回 true，
        // 那些系统按钮当场失灵，用户体感就是「最小化没反应」。
        //
        // 判据：`contentView.hitTest` 只认 contentView 的 subview 树，红绿灯挂在 titlebar
        // container 上 → 对这些点位返回 nil。命中 nil = 事件不属于 SwiftUI 内容层，一律放行，
        // 交回 AppKit 默认路由，标题栏拖拽、红绿灯、resize 边框都能正常工作。
        if event.type == .leftMouseDown,
           window.contentView?.hitTest(event.locationInWindow) == nil {
            return false
        }

        let local = anchor.convert(event.locationInWindow, from: nil)
        if event.type == .mouseMoved {
            cursorPoint = local
            if !pointerOwned {
                onHover?(anchor.bounds.contains(local) && isInsideStage?(local) != false ? local : nil)
            }
            return false
        }
        // #region debug-point A:router
        #if DEBUG
        if event.type == .leftMouseDown, ProcessInfo.processInfo.environment["CLIPSLOTS_CANVAS_REGRESSION"] == "1" { var r = URLRequest(url: URL(string: "http://127.0.0.1:7777/event")!); r.httpMethod = "POST"; r.httpBody = try? JSONSerialization.data(withJSONObject: ["sessionId": "canvas-pointer-routing", "runId": ProcessInfo.processInfo.environment["CANVAS_DEBUG_RUN"] ?? "pre-fix", "hypothesisId": "A", "msg": "[DEBUG] router", "data": ["local": NSStringFromPoint(local), "bounds": NSStringFromRect(anchor.bounds)]]); URLSession.shared.dataTask(with: r).resume() }
        #endif
        // #endregion
        if event.type == .keyUp, event.keyCode == 49 {
            let consumed = spaceHeld
            if !pointerOwned { resetHand() }
            return consumed
        }
        guard window.attachedSheet == nil else { return false }
        if event.type == .keyDown, onLibraryKey?(event) == true { return true }
        if blocksCanvasInput?() == true {
            resetHand()
            if passesBlockedKeyboard?() == true { return false }
            if event.type == .keyDown, event.keyCode == 53 {
                return onKeyAction?(.cancel) ?? false
            }
            // 模态层自行处理点击、滚轮；键盘不再穿透到节点。
            return event.type == .keyDown
        }

        switch event.type {
        case .rightMouseDown:
            cursorPoint = local
            guard anchor.bounds.contains(local), isInsideStage?(local) != false else { return false }
            return onPointer?(event, local) ?? false
        case .leftMouseDown:
            cursorPoint = local
            if isInsideStage?(local) != false, allowsEditorFocus?() != false,
               canFocusEditorAt?(local) != false,
               let editor = editorUnderPointer(in: window.contentView, point: local, anchor: anchor) {
                // SwiftUI 的浮层宿主有时先吃掉 first mouse；焦点按实际 NSTextView 几何补齐。
                // 事件继续下派，文本系统仍负责插入点、拖选和输入法。
                activateForPointer(in: window)
                window.makeFirstResponder(editor)
                return false
            }
            guard spaceHeld || usesHandTool?() == true, anchor.bounds.contains(local),
                  canPanAt?(local) != false,
                  !pointerIsOverScrollView(event, window: window) else {
                pointerOwned = onPointer?(event, local) ?? false
                pointerAnchor = pointerOwned ? anchor : nil
                pointerWindow = pointerOwned ? window : nil
                return pointerOwned
            }
            spaceDragging = true
            lastMiddlePoint = local
            NSCursor.closedHand.set()
            return true
        case .leftMouseDragged:
            guard spaceDragging else { return onPointer?(event, local) ?? false }
            onMiddleDrag?(CGSize(width: local.x - lastMiddlePoint.x,
                                 height: local.y - lastMiddlePoint.y))
            lastMiddlePoint = local
            return true
        case .leftMouseUp:
            guard spaceDragging else { return onPointer?(event, local) ?? false }
            spaceDragging = false
            onMiddleDragEnded?()
            NSCursor.openHand.set()
            return true
        case .scrollWheel:
            return scroll(event, at: local) { pointerIsOverScrollView(event, window: window) }

        case .otherMouseDown:
            // buttonNumber 2 = 中键。侧键（3/4）不参与，免得误触发平移。
            guard !pointerOwned, event.buttonNumber == 2, anchor.bounds.contains(local),
                  isInsideStage?(local) != false else { return false }
            middleDragging = true
            lastMiddlePoint = local
            return true

        case .otherMouseDragged:
            guard middleDragging else { return false }
            // 位移用两点相减算，不用 `event.deltaY` —— 后者在不同输入设备
            //（鼠标 / 触控板 / 远程桌面）上的符号与缩放不一致。
            let delta = CGSize(width: local.x - lastMiddlePoint.x,
                               height: local.y - lastMiddlePoint.y)
            lastMiddlePoint = local
            onMiddleDrag?(delta)
            return true

        case .otherMouseUp:
            guard middleDragging else { return false }
            middleDragging = false
            onMiddleDragEnded?()
            return true

        case .keyDown:
            if pointerOwned {
                if event.keyCode == 53 {
                    pointerOwned = false
                    pointerAnchor = nil
                    pointerWindow = nil
                    onCancelPointer?()
                }
                return true
            }
            // 正在编辑文本时一律放行。Delete 在文本框里是「删一个字符」，Cmd+Z 是「撤销一次输入」；
            // 这两件事必须让文本系统自己处理，否则用户在节点里改 prompt 时按退格会把整个节点删掉
            // —— 这是不可撤回的破坏性误伤，不能靠事后 undo 兜。
            guard !isEditingText(window: window) else { return false }
            guard !event.modifierFlags.contains(.control) else { return false }
            if event.keyCode == 49, event.modifierFlags.intersection([.command, .option, .shift]).isEmpty {
                if !spaceHeld { spaceHeld = true; NSCursor.openHand.push() }
                return true
            }
            let action = CanvasKeyBinding.action(keyCode: event.keyCode,
                                                command: event.modifierFlags.contains(.command),
                                                shift: event.modifierFlags.contains(.shift),
                                                option: event.modifierFlags.contains(.option))
            guard action != .none else { return false }
            return onKeyAction?(action) ?? false

        default:
            return false
        }
    }

    /// 焦点是否落在可编辑文本上。
    ///
    /// 判 `NSText.isEditable` 而不是判类型：SwiftUI 的 `TextField` 在获得焦点时把窗口的 field editor
    /// （一个 `NSTextView`）设成 first responder，`TextEditor` 直接就是 `NSTextView`，两者都被这条
    /// 覆盖；而只读的富文本展示视图（`isEditable == false`）不该拦住画布快捷键。
    private func isEditingText(window: NSWindow) -> Bool {
        guard let responder = window.firstResponder else { return false }
        if let text = responder as? NSText { return text.isEditable }
        return false
    }

    private func editorUnderPointer(in view: NSView?, point: CGPoint, anchor: NSView) -> NSTextView? {
        guard let view, !view.isHiddenOrHasHiddenAncestor else { return nil }
        for child in view.subviews.reversed() {
            if let editor = editorUnderPointer(in: child, point: point, anchor: anchor) { return editor }
        }
        guard let editor = view as? NSTextView, editor.isEditable,
              editor.visibleRect.width > 0, editor.visibleRect.height > 0,
              anchor.convert(editor.visibleRect, from: editor).contains(point) else { return nil }
        return editor
    }

    private func scroll(_ event: NSEvent, at point: CGPoint, overScrollView: () -> Bool) -> Bool {
        let inside = anchorView?.bounds.contains(point) == true && isInsideStage?(point) != false
        guard inside || scrollLockedToCanvas || scrollGalleryID != nil else { return false }
        let zoom = event.modifierFlags.contains(.command)
        if !scrollLockedToCanvas, !spaceHeld, !zoom {
            // Preserve the owner when the cursor crosses the card's edge mid-gesture.
            let id = scrollGalleryID ?? (!galleryScrollHandlers.isEmpty && inside ? galleryScrollTarget?(point) : nil)
            if let id {
                scrollGalleryID = id
                galleryScrollHandlers[id]?.scroll(event)
                scheduleScrollUnlock(for: event)
                return true
            }
        }
        // An ordinary scroll over a list belongs to AppKit unless the canvas
        // already took the first tick.
        if !scrollLockedToCanvas && overScrollView() { return false }
        scrollGalleryID = nil
        scrollLockedToCanvas = true
        scheduleScrollUnlock(for: event)
        onScroll?(event.scrollingDeltaX, event.scrollingDeltaY, event.hasPreciseScrollingDeltas, zoom, point)
        return true
    }

    private func scheduleScrollUnlock(for event: NSEvent) {
        scrollUnlockWork?.cancel()
        if event.phase.contains(.ended) || event.phase.contains(.cancelled)
            || event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
            // The trackpad can send momentum after the touch phase has ended.
            if scrollGalleryID != nil && event.phase.contains(.ended) {
                armScrollUnlock()
                return
            }
            scrollLockedToCanvas = false
            scrollGalleryID = nil
            scrollUnlockWork = nil
            return
        }
        armScrollUnlock()
    }

    private func armScrollUnlock() {
        let work = DispatchWorkItem { [weak self] in
            self?.scrollLockedToCanvas = false
            self?.scrollGalleryID = nil
            self?.scrollUnlockWork = nil
        }
        scrollUnlockWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    /// 光标是否停在某个 `NSScrollView`（= SwiftUI `ScrollView`）之上。
    ///
    /// 按「命中点往上找 NSScrollView 祖先」判定，而不是按坐标硬算槽位库面板的矩形：
    /// 面板的宽高、展开状态、以后新增的滚动区域都不需要同步到这里。
    private func pointerIsOverScrollView(_ event: NSEvent, window: NSWindow) -> Bool {
        guard let hit = window.contentView?.hitTest(event.locationInWindow) else { return false }
        var node: NSView? = hit
        while let current = node {
            if current is NSScrollView { return true }
            node = current.superview
        }
        return false
    }
}

/// 画布的几何锚点视图：只为路由器提供 bounds 与坐标换算，对鼠标完全透明。
struct CanvasInputAnchor: NSViewRepresentable {
    let router: CanvasInputRouter

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        router.anchorView = view
        router.start()
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        // 视图被 SwiftUI 重建时重新登记，路由器始终指向当前活着的那一个。
        router.anchorView = nsView
        // 自愈：`start()` 幂等。万一 SwiftUI 只调了 onDisappear 而没有再调 onAppear
        //（视图被复用而非重建时会发生），监听器也能在下一次 body 时恢复，不会静默失效。
        router.start()
    }

    final class AnchorView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.acceptsMouseMovedEvents = true
        }
        /// 与 SwiftUI 对齐：y 向下为正。`CanvasGeometry` 的全部公式都建立在左上原点、y 向下之上。
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
