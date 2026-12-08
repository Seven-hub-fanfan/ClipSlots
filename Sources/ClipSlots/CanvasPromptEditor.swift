import SwiftUI
import AppKit
import ClipSlotsKit

/// 画布节点卡片里的 inline 提示词编辑器（v2.11.7 hotfix20）。
///
/// ## 为什么要自己裹一个 NSTextView
///
/// 用户的要求是「点编辑可以改提示词，回车就默认是修改保存」。这条键位契约在 SwiftUI 原生控件上
/// **做不出来**：
///   - `TextEditor`：Return 被它自己吞掉插成换行，macOS 13 上没有任何合法钩子能在它之前截住
///     （`.onKeyPress` 要 macOS 14，本项目最低 13；`.onSubmit` 对 `TextEditor` 根本不触发）。
///   - `TextField(axis: .vertical)`：Return 会提交，但 Shift+Return 也一样提交 —— 拿不到换行。
///
/// 而"回车保存 + Shift+回车换行"这两条必须同时成立：提示词是多行文本，只给保存不给换行等于
/// 逼用户去编辑页才能写第二行；只给换行不给保存就是用户现在抱怨的那个状态。
///
/// `NSTextView` 的 `textView(_:doCommandBy:)` 是唯一能按修饰键分流 Return 的位置。
///
/// ## 焦点
///
/// 进编辑态后必须**立刻能打字**，否则用户会以为按钮没反应。这里在 `viewDidMoveToWindow` 之后
/// 异步抢 first responder：卡片位于被 `scaleEffect` 包裹的画布子树里，SwiftUI 的 `@FocusState`
/// 在这种子树里实测抢不稳（会被下一次视图重建丢掉），而 NSTextView 自己抢是确定性的。
struct CanvasPromptEditor: NSViewRepresentable {
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    static func owns(_ responder: NSResponder?) -> Bool { responder is FocusGrabbingTextView }
    @Binding var text: String
    let font: NSFont
    /// 回车时调用（文本已经通过 binding 同步）。
    let onCommit: () -> Void
    /// Esc。
    let onCancel: () -> Void
    /// 失焦。与 `onCommit` 分开传是为了让调用方能给两条路径不同语义（当前两者都保存）。
    let onBlur: () -> Void
    var autoFocus: Bool = true
    var placeholder: String? = nil
    var onFocus: (() -> Void)? = nil
    var returnInsertsNewline = false
    var allowsLiveReplacement = false
    var maximumHeight: CGFloat = 260
    var onHeightChange: ((CGFloat) -> Void)? = nil

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = returnInsertsNewline
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true

        let textView = FocusGrabbingTextView()
        textView.autoFocus = autoFocus
        textView.placeholder = placeholder.map { AppInterfaceStrings.text($0, language: AppInterfaceLanguage.resolve(languageRaw)) }
        textView.onFocus = onFocus
        textView.delegate = context.coordinator
        textView.string = text
        textView.font = font
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.textContainerInset = NSSize(width: 2, height: 2)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.layoutManager?.allowsNonContiguousLayout = true
        // V2.17.4: 编辑正文、占位和选区跟随宿主外观，切换主题不替换编辑器或丢失光标。
        textView.textColor = NSColor(TapSkin.ink)
        textView.insertionPointColor = NSColor.controlAccentColor
        scroll.appearance = nil
        // 全选，符合"点编辑就想整段重写"的常见意图；想追加的话按一下 → 即可。
        // ★ v2.11.9：**不再全选**，而是把插入点放到文本开头。
        //
        // ## 修的是什么（用户录屏 20260918114939）
        //
        // 点进正文后：边框一下就变成聚焦蓝，但**看不到光标**；约 1s 后整段文字“啖”地变成
        // 蓝底全选；想正常打字得**再点一次**把选区收成插入点。三个现象同一个根因：
        // 这里开就 `selectAll`，而选区高亮只在成为 first responder 后才画、抢焦点又是异步的
        // （见 `FocusGrabbingTextView`）—— 于是“无光标的一秒” + “延迟冒出的全选”。
        //
        // ## 为什么全选不只是“怪”，而是危险
        //
        // 全选状态下用户随便敲一个字，**整段 prompt 当场被替掉**（几千字的分镜表只剩一个字）。
        // 提交还是回车/失焦自动写回槽位的，等用户反应过来已经落盘。“双击全选”是短标题输入框
        // 的习惯（改名），套到一整篇提示词上就是一个隐形的“清空”按钮。
        //
        // ## 为什么放开头而不是“点哪里就在哪里”
        //
        // 预览态看到的是**清洗过的渲染文本**（`CanvasCardText` 剥了 `|`/`**`/`|:---|`），
        // 而编辑态是**原始 Markdown**，两边字符不一一对应 —— 把点击坐标映射成原文下标只能猬，
        // 猬错了光标就落在别的句子里，比固定开头更令人困惑。开头至少是**可预测**的，
        // 而且与预览态看到的第一行对得上（预览就是从头截的）。
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollRangeToVisible(NSRange(location: 0, length: 0))

        scroll.documentView = textView
        context.coordinator.textView = textView
        textView.onLayout = { [weak coordinator = context.coordinator] in coordinator?.measureHeight() }
        context.coordinator.measureHeight()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        context.coordinator.parent = self
        if let view = textView as? FocusGrabbingTextView {
            view.onFocus = onFocus
            let localized = placeholder.map { AppInterfaceStrings.text($0, language: AppInterfaceLanguage.resolve(languageRaw)) }
            if view.placeholder != localized { view.placeholder = localized; view.needsDisplay = true }
            let shouldFocus = autoFocus && !view.autoFocus
            view.autoFocus = autoFocus
            if shouldFocus { DispatchQueue.main.async { [weak view] in
                guard let view, view.autoFocus else { return }
                view.window?.makeFirstResponder(view)
            } }
        }
        if textView.font != font { textView.font = font }
        textView.textColor = NSColor(TapSkin.ink)
        textView.insertionPointColor = NSColor.controlAccentColor
        // ★ 只在**外部**值与视图内容不一致时才回写，且必须跳过"正在输入"的情形。
        // 无条件 `textView.string = text` 会在每次 SwiftUI 重建时把光标弹回开头（打一个字跳一次），
        // 这是 NSViewRepresentable 包文本控件最经典的翻车点。
        if textView.string != text && !textView.hasMarkedText()
            && (!context.coordinator.isEditing || allowsLiveReplacement) {
            let selection = textView.selectedRange()
            textView.string = text
            let length = (text as NSString).length
            let location = min(selection.location, length)
            textView.setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
            textView.undoManager?.removeAllActions()
        }
        context.coordinator.measureHeight()
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CanvasPromptEditor
        weak var textView: NSTextView?
        /// 用户正在这个控件里打字。用来挡掉 `updateNSView` 的回写（见那边注释）。
        var isEditing = false
        private var finished = false
        private var measuredHeight: CGFloat = 0

        init(parent: CanvasPromptEditor) {
            self.parent = parent
        }

        func textDidBeginEditing(_ notification: Notification) {
            isEditing = true
            finished = false
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            isEditing = true
            // IME owns marked text until candidate commit. Never persist pinyin
            // or replace its marked range during a SwiftUI refresh.
            if !tv.hasMarkedText() { parent.text = tv.string }
            measureHeight()
        }

        func measureHeight() {
            guard let view = textView, let container = view.textContainer,
                  let layout = view.layoutManager, parent.onHeightChange != nil else { return }
            let ceiling = parent.maximumHeight
            layout.ensureLayout(forBoundingRect: CGRect(x: 0, y: 0,
                width: max(1, container.containerSize.width), height: ceiling), in: container)
            let height = min(ceiling, max(112, ceil(layout.usedRect(for: container).height + view.textContainerInset.height * 2 + 8)))
            guard abs(height - measuredHeight) > 1 else { return }
            measuredHeight = height
            DispatchQueue.main.async { [weak self] in
                guard let self, self.measuredHeight == height else { return }
                self.parent.onHeightChange?(height)
            }
        }

        func textDidEndEditing(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            // #region debug-point E:composer-blur
            #if DEBUG
            if ProcessInfo.processInfo.environment["CLIPSLOTS_MEDIA_THEME_PROBE"] == "1" { var r = URLRequest(url: URL(string: "http://127.0.0.1:7785/event")!); r.httpMethod = "POST"; r.httpBody = try? JSONSerialization.data(withJSONObject: ["sessionId": "optimization-repairs", "runId": ProcessInfo.processInfo.environment["CANVAS_DEBUG_RUN"] ?? "", "hypothesisId": "E", "msg": "[DEBUG] composer blur", "data": ["length": tv.string.count, "finished": finished]]); URLSession.shared.dataTask(with: r).resume() }
            #endif
            // #endregion
            isEditing = false
            guard !finished else { return }
            finished = true
            parent.text = tv.string
            // 失焦即落库。不判"改没改"—— 下游（槽位写入）本身在无变化时提前返回，
            // 在这里判反而会漏掉边界（比如 IME 组字刚提交就切走）。
            parent.onBlur()
        }

        /// 键位分流。**这个方法是整个文件存在的理由**。
        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                if textView.hasMarkedText() { return false }
                if parent.returnInsertsNewline {
                    // Enter/Shift+Enter are ordinary editing; no key starts AI.
                    // Cmd+Enter saves and leaves the editor.
                    if NSApp.currentEvent?.modifierFlags.contains(.command) != true { return false }
                }
                // Shift+回车 → 换行。判定必须看**当前事件**的修饰键：AppKit 对
                // Return 与 Shift+Return 默认发的是同一个 `insertNewline:`，光看 selector 分不开。
                let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
                if shift {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                parent.text = textView.string
                isEditing = false
                finished = true
                parent.onCommit()
                textView.window?.makeFirstResponder(nil)
                return true

            case #selector(NSResponder.insertLineBreak(_:)):
                // 有些键盘布局 / 输入法把 Shift+Return 映射成这个。语义同上：换行。
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true

            case #selector(NSResponder.cancelOperation(_:)):
                if textView.hasMarkedText() { return false }
                isEditing = false
                finished = true
                parent.onCancel()
                textView.window?.makeFirstResponder(nil)
                return true

            default:
                return false
            }
        }
    }
}

/// 挂到窗口上就自己抢焦点的 NSTextView。见 `CanvasPromptEditor` 的「焦点」一节。
private final class FocusGrabbingTextView: NSTextView {
    private var hasGrabbedFocus = false
    var autoFocus = true
    var placeholder: String?
    var onFocus: (() -> Void)?
    var onLayout: (() -> Void)?

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        onLayout?()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { DispatchQueue.main.async { [weak self] in self?.onFocus?() } }
        return accepted
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty, let placeholder {
            (placeholder as NSString).draw(at: CGPoint(x: textContainerInset.width + 5, y: textContainerInset.height),
                                          withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 13),
                                                           .foregroundColor: NSColor(TapSkin.faintInk)])
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard autoFocus, !hasGrabbedFocus, let window else { return }
        hasGrabbedFocus = true

        // ★ v2.11.9：先**同帧同步**抢一次。
        //
        // 下面那个 `DispatchQueue.main.async` 是兵不是主力：它让“进编辑态”和“拿到键盘焦点”
        // 差了一个 runloop 以上（录屏里实测差了约 1s，SwiftUI 在上屏前先构好了 NSView），
        // 用户的感受就是“框亮了但打不了字”。先同步抢一次，绝大多数情况当帧就有光标；
        // 异步那次保留作为兼底（此时 `window` 可能还不是 key window，同步抢会失败），
        // 幂等：已经是 first responder 时 `makeFirstResponder` 不会重置选区。
        window.makeFirstResponder(self)
        // 异步一拍：`viewDidMoveToWindow` 时视图层级还在装配，同步 makeFirstResponder 会被
        // 随后的布局回合抢回去。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === window else { return }
            window.makeFirstResponder(self)
        }
    }

    /// 画布上的卡片经常不在活跃窗口的第一响应链里，用户往往是"一下点进来就开始打字"。
    /// 接受 first mouse 能省掉那次"第一下只是激活"的空点。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .iBeam)
    }
}
