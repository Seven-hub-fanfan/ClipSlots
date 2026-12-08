#if DEBUG
import AppKit
import ClipSlotsKit

/// The hidden content-removal affordance must not receive clicks while absent.
@MainActor
enum SlotHoverRegression {
    static func run(window: NSWindow, view: NSView, store: SlotStoreObservable,
                    agent: () -> Bool) async -> [String: Any] {
        var passed = 0, failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if condition { passed += 1 } else { failures.append(message) }
            print("\(condition ? "PASS" : "FAIL") \(message)")
            fflush(stdout)
        }
        func settle(_ ms: Int = 180) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func find(_ id: String) -> AnyObject? {
            NativeAccessibilityProbe.elements(view).first { $0.accessibilityIdentifier?() == id }
        }
        func frame(_ id: String) -> CGRect? { find(id)?.accessibilityFrame?() }
        func pointer(_ type: NSEvent.EventType, screen: CGPoint) {
            if let event = NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: screen),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: type == .mouseMoved ? 0 : 1, pressure: 1) {
                NSApp.postEvent(event, atStart: false)
            }
        }
        let pointerBefore = CGEvent(source: nil)?.location
        defer { if let pointerBefore { CGWarpMouseCursorPosition(pointerBefore) } }
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        func move(_ point: CGPoint) async {
            // SwiftUI's hover tracking samples the cursor location even when
            // the event itself is posted directly to this fixture window.
            let systemPoint = CGPoint(x: point.x, y: primaryTop - point.y)
            CGWarpMouseCursorPosition(systemPoint)
            if let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                   mouseCursorPosition: systemPoint, mouseButton: .left) {
                event.postToPid(ProcessInfo.processInfo.processIdentifier)
            }
            pointer(.mouseMoved, screen: point)
            await settle()
        }
        func click(_ point: CGPoint) async {
            pointer(.leftMouseDown, screen: point)
            pointer(.leftMouseUp, screen: point)
            await settle(260)
        }
        UserDefaults.standard.set(AppInterfaceLanguage.chinese.rawValue, forKey: AppInterfaceLanguage.preferenceKey)
        let footer = "slot-footer-last-paste"
        let orb = "workspace-agent-orb"
        let clear = "slot-preview-clear-body-1"
        let thumbnail = "slot-preview-thumbnail-1"
        let clearEmpty = "slot-preview-clear-body-5"
        let thumbnailEmpty = "slot-preview-thumbnail-5"
        let group = store.currentSpecialSlotId
        let outside = CGPoint(x: window.frame.midX, y: window.frame.maxY - 12)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.acceptsMouseMovedEvents = true
        store.lastPasteSlotIndex = -1
        store.lastPasteGroupId = ""
        store.lastPastePageId = ""
        await move(outside)
        check(find(footer) == nil, "footer is hidden when the pointer is away")
        check(find(clear) == nil && find(thumbnail) == nil, "slot controls do not mount at rest")
        guard let title = frame("slot-title-\(group)-1"),
              let emptyTitle = frame("slot-title-\(group)-5") else {
            check(false, "isolated filled and empty slot titles have native positions")
            return ["passed": passed, "failures": failures]
        }
        let filledPoint = CGPoint(x: title.midX, y: title.minY - 35)
        let contentFrame = window.convertToScreen(view.convert(view.bounds, to: nil))
        let footerPoint = CGPoint(x: contentFrame.minX + 34, y: contentFrame.minY + 15)
        let orbAtRest = frame(orb)
        check(orbAtRest.map {
            abs($0.width - 44) < 1 && abs($0.minY - contentFrame.minY - 6) < 1
        } == true, "Agent retains its 44pt bottom-right target with the footer hidden")
        for dark in [false, true] {
            UserDefaults.standard.set(dark ? "dark" : "light", forKey: AppearanceDefaults.key)
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await move(filledPoint)
            if find(clear) == nil {
                print("pointer check: window key=\(window.isKeyWindow) active=\(NSApp.isActive), mouse=\(NSEvent.mouseLocation), target=\(filledPoint), window=\(window.frame), title=\(title)")
            }
            check(find(clear) != nil && find(thumbnail) != nil && find(thumbnailEmpty) == nil,
                  "filled card alone reveals both controls (\(dark ? "dark" : "light"))")
            if let button = frame(clear), let menu = frame(thumbnail) {
                check(button.midX < menu.midX && abs(button.midY - menu.midY) < 8,
                      "clear and thumbnail stay in opposing preview corners")
                await move(CGPoint(x: menu.midX, y: menu.midY))
                check(find(thumbnail) != nil, "thumbnail control stays visible while pointed at")
            }
            await move(CGPoint(x: emptyTitle.midX, y: emptyTitle.minY - 35))
            check(find(clear) == nil && find(thumbnail) == nil && find(clearEmpty) == nil
                && find(thumbnailEmpty) != nil, "empty slot shows only thumbnail control on hover")
            await move(outside)
            check(find(clear) == nil && find(thumbnail) == nil && find(thumbnailEmpty) == nil,
                  "leaving the slots removes the preview controls")
            await move(footerPoint)
            check(find(footer)?.accessibilityLabel?() == "上次粘贴", "bottom edge reveals the short footer label")
            check(frame("slot-title-\(group)-1") == title && frame(orb) == orbAtRest,
                  "revealing the footer moves neither the cards nor the Agent launcher")
            await move(outside)
            check(find(footer) == nil && frame(orb) == orbAtRest, "leaving the footer keeps the launcher in place")
        }
        if let orbAtRest {
            let orbPoint = CGPoint(x: orbAtRest.midX, y: orbAtRest.midY)
            await move(orbPoint)
            check(find(footer) == nil, "hovering Agent does not wake the footer")
            await click(orbPoint)
            check(agent() && find(orb) != nil, "Agent opens directly while the footer is hidden")
            await move(footerPoint)
            check(find(footer) != nil && agent(), "the footer still reveals beside an open Agent panel")
            await move(outside)
            if let next = frame(orb) {
                let close = CGPoint(x: next.midX, y: next.midY)
                await move(close)
                check(find(footer) == nil, "hovering the open Agent launcher leaves the footer hidden")
                await click(close)
                check(!agent() && find(orb) != nil, "Agent closes and the launcher remains mounted")
                check(find(footer) == nil, "closing Agent does not reveal the footer")
            } else { check(false, "the open Agent panel retains the launcher") }
        }
        await move(filledPoint)
        if let node = find(clear) {
            _ = node.accessibilityPerformPress?()
            await settle()
            check(store.slots[1]?.hasEmptyBody == true && find(clear) == nil,
                  "revealed clear control invokes the existing body removal")
        } else { check(false, "revealed clear control can be activated") }
        store.recordLastPaste(slot: 2, in: group)
        await move(footerPoint)
        check(find(footer)?.accessibilityLabel?() == "上次粘贴", "footer label does not append location after a paste")
        if let button = frame(footer) {
            let point = CGPoint(x: button.midX, y: button.midY)
            await move(point)
            await click(point)
        }
        check(store.flashHighlightSlot == .init(groupId: group, slot: 2), "footer still locates and highlights the last pasted slot")
        await move(outside)
        check(find(footer) == nil && find(orb) != nil, "footer can hide immediately after using its action")
        return ["passed": passed, "failures": failures]
    }
}
#endif
