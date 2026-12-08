import AppKit
import Carbon
import ClipSlotsKit

/// Exercises real Carbon registration and native recorder lifetimes with isolated bindings.
@MainActor enum ShortcutRegression {
    static func run() async -> (passes: [String], failures: [String]) {
        var passes: [String] = [], failures: [String] = []
        func check(_ value: Bool, _ label: String) {
            if value { passes.append(label) } else { failures.append(label) }
        }
        func event(_ code: UInt16, _ text: String, _ modifiers: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: 0, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
        }
        let one = UInt16(HotKeyManager.virtualKeyCode(forCharacter: "1") ?? 18)
        let e = UInt16(HotKeyManager.virtualKeyCode(forCharacter: "e") ?? 14)
        check(ShortcutCaptureTextField.shortcutString(from: event(one, "¡", .option),
            allowsSlotPlaceholder: true) == "option+{n}", "Option+1 records base key despite special character")
        check(ShortcutCaptureTextField.shortcutString(from: event(one, "!", [.command, .shift]),
            allowsSlotPlaceholder: true) == "cmd+shift+{n}", "Shift+number keeps slot placeholder")
        check(ShortcutCaptureTextField.shortcutString(from: event(e, "´", .option),
            allowsSlotPlaceholder: false) == "option+e", "Option dead key records physical letter")

        let manager = HotKeyManager.shared
        check(manager.shortcutConflict(in: AppConfig()) == nil, "Default save/paste bindings do not conflict")
        var duplicate = AppConfig()
        duplicate.saveKey = duplicate.pasteKey
        check(manager.shortcutConflict(in: duplicate) != nil, "Equal save and paste families rejected")
        duplicate = AppConfig()
        duplicate.radialKey = "cmd+1"
        check(manager.shortcutConflict(in: duplicate) != nil, "Radial collision with expanded slot rejected")
        duplicate = AppConfig()
        duplicate.radialKey = "cmd+left"
        check(manager.shortcutConflict(in: duplicate) != nil, "Reserved group navigation collision rejected")
        duplicate = AppConfig()
        duplicate.hotkeyTemplate = HotkeyTemplate(kind: .custom, customKeys: Array(repeating: "1", count: 10))
        check(manager.shortcutConflict(in: duplicate) != nil, "Duplicate custom slot keys rejected")
        check(HotKeyManager.isShortcutConfigurationApp("com.scrollapp.app"), "Scrollapp configuration is isolated")
        check(!HotKeyManager.isShortcutConfigurationApp("com.apple.TextEdit"), "Target editor allows background shortcut execution")
        check(!HotKeyManager.isShortcutConfigurationApp(nil), "Missing frontmost app does not permanently disable shortcuts")

        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 320, height: 120),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "ClipSlots isolated shortcut regression"
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try? await Task.sleep(nanoseconds: 100_000_000)
        manager.updateForegroundApplication("com.clipslots.shortcut-regression")
        var config = AppConfig()
        config.slots = 1
        config.pasteKey = "cmd+ctrl+option+shift+f8"
        config.saveKey = "cmd+ctrl+option+shift+f9"
        config.radialKey = "cmd+ctrl+option+shift+f10"
        var actions: [String] = []
        let registrationFailures = manager.register(config: config,
            onPaste: { actions.append("old-paste-\($0)") },
            onSave: { actions.append("old-save-\($0)") }, onRadial: {})
        check(!registrationFailures.contains { $0.contains("粘贴") || $0.contains("保存") || $0.contains("圆盘") },
              "Isolated Carbon bindings register")

        // RegisterEventHotKey must fail while owned and succeed once the recorder releases it.
        func canRegister(_ keyCode: UInt32) -> Bool {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(keyCode,
                UInt32(cmdKey | controlKey | optionKey | shiftKey),
                EventHotKeyID(signature: 0x54455354, id: 1), GetApplicationEventTarget(), 0, &ref)
            if let ref { UnregisterEventHotKey(ref) }
            return status == noErr
        }
        func dispatchPaste() {
            var carbonEvent: EventRef?
            guard CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                              0, EventAttributes(kEventAttributeUserEvent), &carbonEvent) == noErr,
                  let carbonEvent else { return }
            var id = EventHotKeyID(signature: 1, id: 1)
            SetEventParameter(carbonEvent, EventParamName(kEventParamDirectObject),
                              EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
            SendEventToEventTarget(carbonEvent, GetApplicationEventTarget())
            ReleaseEvent(carbonEvent)
        }
        check(!canRegister(100), "Active manager owns F8 test shortcut")
        dispatchPaste()
        let first = manager.beginRecording()
        await Task.yield()
        check(actions.isEmpty, "Queued Carbon callback discarded when recording begins")
        check(manager.isSuspended && canRegister(100), "Recording releases actual Carbon shortcut ownership")
        let second = manager.beginRecording()
        manager.endRecording(first)
        check(manager.isSuspended && canRegister(100), "Nested recorder keeps hotkeys suspended")
        var next = config
        next.pasteKey = "cmd+ctrl+option+shift+f11"
        _ = manager.register(config: next, onPaste: { actions.append("new-paste-\($0)") },
                             onSave: { actions.append("new-save-\($0)") }, onRadial: {})
        check(canRegister(103), "Config update while recording does not register prematurely")
        manager.endRecording(second)
        check(!manager.isSuspended && !canRegister(103) && canRegister(100),
              "Last recorder restores newest configuration without old bindings")
        manager.endRecording(second)
        check(!canRegister(103), "Repeated recorder cleanup does not unregister active shortcuts")
        dispatchPaste()
        try? await Task.sleep(nanoseconds: 20_000_000)
        check(actions == ["new-paste-1"], "Resumed Carbon callback uses latest action")
        manager.updateForegroundApplication("com.scrollapp.app")
        check(manager.isSuspended && canRegister(103), "Scrollapp foreground releases global shortcut registration")
        let ownRecorder = manager.beginRecording()
        manager.updateForegroundApplication("com.apple.TextEdit")
        check(manager.isSuspended && canRegister(103), "Switching target respects another active recorder")
        manager.endRecording(ownRecorder)
        check(!manager.isSuspended && !canRegister(103), "Target editor restores shortcut used by background Scrollapp")

        let field = ShortcutCaptureTextField(frame: NSRect(x: 10, y: 10, width: 208, height: 34))
        field.allowsSlotPlaceholder = true
        field.committedShortcut = "cmd+{n}"
        window.contentView?.addSubview(field)
        _ = field.becomeFirstResponder()
        check(manager.isSuspended, "Native recorder focus suspends hotkeys")
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        check(!field.isRecording && !manager.isSuspended,
              "Losing recorder window focus releases suspension")
        _ = field.becomeFirstResponder()
        field.removeFromSuperview()
        check(!field.isRecording && !manager.isSuspended,
              "Removing recorder view releases suspension")
        window.close()
        manager.unregisterAll()
        check(canRegister(103), "Final teardown releases Carbon ownership")
        return (passes, failures)
    }
}
