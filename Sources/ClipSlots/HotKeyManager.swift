import Carbon
import ClipSlotsKit
import Cocoa

// Global callback storage for Carbon event handler (C function pointer requirement)
fileprivate var gOnPaste: ((Int) -> Void)?
fileprivate var gOnSave: ((Int) -> Void)?
fileprivate var gOnRadial: (() -> Void)?
fileprivate var gOnPrevious: (() -> Void)?
fileprivate var gOnNext: (() -> Void)?
fileprivate var gHotKeyGeneration: UInt64 = 0

fileprivate func carbonEventHandler(_ handler: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event = event else { return noErr }
    var hotKeyID = EventHotKeyID()
    GetEventParameter(event,
                      EventParamName(kEventParamDirectObject),
                      EventParamType(typeEventHotKeyID),
                      nil,
                      MemoryLayout<EventHotKeyID>.size,
                      nil,
                      &hotKeyID)
    let slot = Int(hotKeyID.id)
    let generation = gHotKeyGeneration
    // v2.4.1: switch on signature to prevent new signatures from falling through to save
    DispatchQueue.main.async {
        // A Carbon event can already be queued when recording starts or bindings change.
        guard generation == gHotKeyGeneration,
              !HotKeyManager.shared.isSuspended,
              !HotKeyManager.isShortcutConfigurationApp(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        else { return }
        if hotKeyID.signature == 4 || hotKeyID.signature == 5,
           HotKeyManager.routeNavigationToTextEditor(previous: hotKeyID.signature == 4) { return }
        switch hotKeyID.signature {
        case 1: gOnPaste?(slot)
        case 2: gOnSave?(slot)
        case 3: gOnRadial?()
        case 4: gOnPrevious?()
        case 5: gOnNext?()
        default: break
        }
    }
    return noErr
}

final class HotKeyManager {
    /// Carbon owns these system shortcuts, so explicitly return their native text meaning.
    static func routeNavigationToTextEditor(previous: Bool) -> Bool {
        guard NSApp.isActive else { return false }
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable {
            if !editor.hasMarkedText() {
                editor.doCommand(by: previous ? #selector(NSResponder.moveToBeginningOfLine(_:))
                                              : #selector(NSResponder.moveToEndOfLine(_:)))
            }
            return true
        }
        if let field = NSApp.keyWindow?.firstResponder as? NSTextField, field.isEditable {
            return true
        }
        return false
    }
    static let shared = HotKeyManager()
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var eventHandlerRef: EventHandlerRef?
    private var radialHotKeyRef: EventHotKeyRef?
    private struct Registration {
        var config: AppConfig
        var onPaste: (Int) -> Void
        var onSave: (Int) -> Void
        var onRadial: () -> Void
        var onPrevious: () -> Void
        var onNext: () -> Void
    }
    private var requestedRegistration: Registration?
    private var recordingOwners: Set<UUID> = []
    private var configurationAppIsFrontmost = false
    private var activationObserver: NSObjectProtocol?
    var onRegistrationFailures: (([String]) -> Void)?
    var isSuspended: Bool { !recordingOwners.isEmpty || configurationAppIsFrontmost }

    /// Scrollapp's foreground window configures the gestures it sends to other apps.
    /// Release Carbon ownership there; background emissions to a target app remain enabled.
    static func isShortcutConfigurationApp(_ bundleID: String?) -> Bool {
        bundleID == "com.scrollapp.app"
    }

    func startObservingShortcutConfigurationApps() {
        guard activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.updateForegroundApplication(application?.bundleIdentifier)
        }
        updateForegroundApplication(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    func updateForegroundApplication(_ bundleID: String?) {
        let suspend = Self.isShortcutConfigurationApp(bundleID)
        guard configurationAppIsFrontmost != suspend else { return }
        configurationAppIsFrontmost = suspend
        reconcileRegistration()
    }

    @discardableResult
    func beginRecording() -> UUID {
        let token = UUID()
        recordingOwners.insert(token)
        removeRegisteredHotkeys()
        return token
    }

    func endRecording(_ token: UUID) {
        guard recordingOwners.remove(token) != nil else { return }
        reconcileRegistration()
    }

    private func reconcileRegistration() {
        removeRegisteredHotkeys()
        guard !isSuspended, let registration = requestedRegistration else { return }
        let failures = install(registration)
        onRegistrationFailures?(failures)
    }

    // AU-5 (v2.10.15): 防御性清理——即便当前是单例（理论上不会释放），也在 deinit 里
    // 注销所有全局热键与事件处理器，避免未来改为非单例时泄漏 Carbon 热键/事件监听。
    deinit {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        unregisterAll()
    }

    private let keyCodeMap: [String: Int] = [
        "0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23,
        "6": 22, "7": 26, "8": 28, "9": 25,
        "a": 0, "b": 11, "c": 8, "d": 2, "e": 14, "f": 3,
        "g": 5, "h": 4, "i": 34, "j": 38, "k": 40, "l": 37,
        "m": 46, "n": 45, "o": 31, "p": 35, "q": 12, "r": 15,
        "s": 1, "t": 17, "u": 32, "v": 9, "w": 13, "x": 7,
        "y": 16, "z": 6,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96,
        "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
        "f11": 103, "f12": 111,
        "space": 49, "tab": 48, "return": 36, "escape": 53,
        "left": 123, "right": 124, "up": 126, "down": 125,
    ]

    private let modifierMap: [String: Int] = [
        "ctrl": controlKey,
        "control": controlKey,
        "option": optionKey,
        "alt": optionKey,
        "cmd": cmdKey,
        "command": cmdKey,
        "shift": shiftKey,
    ]

    @discardableResult
    func register(config: AppConfig,
                  onPaste: @escaping (Int) -> Void,
                  onSave: @escaping (Int) -> Void,
                  onRadial: @escaping () -> Void,
                  onPrevious: @escaping () -> Void = {},
                  onNext: @escaping () -> Void = {}) -> [String] {
        removeRegisteredHotkeys()
        let registration = Registration(config: config, onPaste: onPaste, onSave: onSave,
                                        onRadial: onRadial, onPrevious: onPrevious, onNext: onNext)
        requestedRegistration = registration
        guard !isSuspended else { return [] }
        return install(registration)
    }

    private func install(_ registration: Registration) -> [String] {
        let config = registration.config
        var failures: [String] = []

        gOnPaste = registration.onPaste
        gOnSave = registration.onSave
        gOnRadial = registration.onRadial
        gOnPrevious = registration.onPrevious
        gOnNext = registration.onNext

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: OSType(kEventHotKeyPressed)
        )
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            carbonEventHandler,
            1, &eventType, nil, &eventHandlerRef
        )
        if installStatus != noErr {
            NSLog("[ClipSlots] ERROR: InstallEventHandler failed (status: \(installStatus))")
            failures.append("系统事件处理器注册失败")
        }

        // Radial menu hotkey: signature=3, single keybind (no {n} placeholder)
        if let (modifiers, keyCode) = parseSimpleKeybind(config.radialKey) {
            let id = EventHotKeyID(signature: 3, id: 0)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref = ref {
                radialHotKeyRef = ref
                hotKeyRefs.append(ref)
                NSLog("[ClipSlots] RADIAL hotkey registered: mod=\(modifiers) key=\(keyCode)")
            } else {
                NSLog("[ClipSlots] ERROR: RADIAL hotkey FAILED mod=\(modifiers) key=\(keyCode) status=\(status)")
                failures.append("圆盘菜单快捷键 (\(config.radialKey)) 注册失败")
            }
        }

        // v2.4.1: slot group navigation — Cmd+Left / Cmd+Right
        if let (mods, keyCode) = parseSimpleKeybind("cmd+left") {
            let id = EventHotKeyID(signature: 4, id: 0)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(keyCode), UInt32(mods), id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref = ref {
                hotKeyRefs.append(ref)
                NSLog("[ClipSlots] PREVIOUS hotkey registered: mod=\(mods) key=\(keyCode)")
            } else {
                NSLog("[ClipSlots] ERROR: PREVIOUS hotkey FAILED status=\(status)")
                failures.append("切换上一个槽位组快捷键 (Cmd+Left) 注册失败")
            }
        }
        if let (mods, keyCode) = parseSimpleKeybind("cmd+right") {
            let id = EventHotKeyID(signature: 5, id: 0)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(keyCode), UInt32(mods), id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref = ref {
                hotKeyRefs.append(ref)
                NSLog("[ClipSlots] NEXT hotkey registered: mod=\(mods) key=\(keyCode)")
            } else {
                NSLog("[ClipSlots] ERROR: NEXT hotkey FAILED status=\(status)")
                failures.append("切换下一个槽位组快捷键 (Cmd+Right) 注册失败")
            }
        }

        let template = config.hotkeyTemplate
        // P2-7 (v2.10.7): 配置损坏导致 config.slots==0 时，1...0 闭区间会 fatalError。
        // 改用 stride——slots==0 时直接空迭代，不崩溃；循环体保持不变。
        for slot in stride(from: 1, through: config.slots, by: 1) {
            // Paste hotkey: signature=1
            if let (modifiers, keyCode) = parseKeybind(config.pasteKey, slot: slot, template: template) {
                let id = EventHotKeyID(signature: 1, id: UInt32(slot))
                var ref: EventHotKeyRef?
                let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &ref)
                if status == noErr, let ref = ref {
                    hotKeyRefs.append(ref)
                    NSLog("[ClipSlots] PASTE hotkey registered: slot=\(slot) mod=\(modifiers) key=\(keyCode)")
                } else {
                    let keyStr = config.pasteKey.replacingOccurrences(of: "{n}", with: keyToken(for: slot, template: template))
                    NSLog("[ClipSlots] ERROR: PASTE hotkey FAILED slot=\(slot) mod=\(modifiers) key=\(keyCode) status=\(status)")
                    failures.append("粘贴快捷键 (\(keyStr)) 注册失败，可能被其他应用占用")
                }
            }
            // Save hotkey: signature=2
            if let (modifiers, keyCode) = parseKeybind(config.saveKey, slot: slot, template: template) {
                let id = EventHotKeyID(signature: 2, id: UInt32(slot))
                var ref: EventHotKeyRef?
                let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &ref)
                if status == noErr, let ref = ref {
                    hotKeyRefs.append(ref)
                    NSLog("[ClipSlots] SAVE hotkey registered: slot=\(slot) mod=\(modifiers) key=\(keyCode)")
                } else {
                    let keyStr = config.saveKey.replacingOccurrences(of: "{n}", with: keyToken(for: slot, template: template))
                    NSLog("[ClipSlots] ERROR: SAVE hotkey FAILED slot=\(slot) mod=\(modifiers) key=\(keyCode) status=\(status)")
                    failures.append("保存快捷键 (\(keyStr)) 注册失败，可能被其他应用占用")
                }
            }
        }

        return failures
    }

    private func keyToken(for slot: Int, template: HotkeyTemplate) -> String {
        return template.keyToken(for: slot) ?? String(slot)
    }

    private func parseKeybind(_ pattern: String, slot: Int, template: HotkeyTemplate) -> (modifiers: Int, keyCode: Int)? {
        let expanded = pattern.replacingOccurrences(of: "{n}", with: keyToken(for: slot, template: template))
        return parseSimpleKeybind(expanded)
    }

    // P1-5: resolve the key code that produces `character` on the CURRENT keyboard
    // layout so single-char hotkeys also work on non-US layouts (AZERTY/Dvorak/…).
    static func virtualKeyCode(forCharacter character: Character) -> Int? {
        guard let scalar = String(character).lowercased().unicodeScalars.first, scalar.value <= 0xFFFF else { return nil }
        let target = UniChar(scalar.value)
        // P2 (v2.10.13): TISCopyCurrentKeyboardLayoutInputSource 在当前输入源为中文/日文等
        // 非 ASCII 输入法时，其 UnicodeKeyLayoutData 可能缺失或无法映射到拉丁字符，导致单字符
        // 快捷键在这些输入法激活时解析失败。改用 ASCIICapable 变体获取与当前布局对应的
        // ASCII-capable 键盘布局，确保始终能得到拉丁字符的 keyCode 映射。
        guard let src = (TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
                         ?? TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()),
              let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> Int? in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            var deadKeyState: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var length = 0
            for keyCode in UInt16(0)..<128 {
                let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0,
                                            UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                            &deadKeyState, chars.count, &length, &chars)
                if status == noErr, length == 1, chars[0] == target { return Int(keyCode) }
            }
            return nil
        }
    }

    /// Translate the physical key without Option/Shift. Option+1 may otherwise arrive
    /// as ¡ (and Option+letter as a dead key), which is not the shortcut's base key.
    static func character(forVirtualKeyCode keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            var deadKeyState: UInt32 = 0
            var characters = [UniChar](repeating: 0, count: 4)
            var length = 0
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0,
                UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState, characters.count, &length, &characters)
            guard status == noErr, length == 1 else { return nil }
            return String(utf16CodeUnits: characters, count: length).lowercased()
        }
    }

    /// Validate the expanded bindings as Carbon will register them, including group navigation.
    func shortcutConflict(in config: AppConfig) -> String? {
        var used: [String: String] = [:]
        var bindings = [("切换上一个槽位组", "cmd+left"), ("切换下一个槽位组", "cmd+right")]
        for slot in stride(from: 1, through: config.slots, by: 1) {
            for (name, pattern) in [("保存", config.saveKey), ("粘贴", config.pasteKey)] {
                bindings.append(("\(name) \(slot)", pattern.replacingOccurrences(
                    of: "{n}", with: keyToken(for: slot, template: config.hotkeyTemplate))))
            }
        }
        bindings.append(("圆盘菜单", config.radialKey))
        for (name, pattern) in bindings {
            guard let (modifiers, keyCode) = parseSimpleKeybind(pattern) else {
                return String(format: AppInterfaceStrings.text("无法识别快捷键：%@"), pattern)
            }
            let identity = "\(modifiers):\(keyCode)"
            if let previous = used[identity] {
                return String(format: AppInterfaceStrings.text("快捷键冲突：%@ 与 %@。请修改后再保存。"), previous, name)
            }
            used[identity] = name
        }
        return nil
    }

    private func parseSimpleKeybind(_ pattern: String) -> (modifiers: Int, keyCode: Int)? {
        let parts = pattern.lowercased().split(separator: "+").map { String($0).trimmingCharacters(in: .whitespaces) }

        var modifiers: Int = 0
        var keyCode: Int?
        var isFunctionKey = false

        for part in parts {
            if let mod = modifierMap[part] {
                modifiers |= mod
            } else if part.count >= 2, part.hasPrefix("f"), Int(part.dropFirst()) != nil, let code = keyCodeMap[part] {
                keyCode = code
                isFunctionKey = true                                   // P2-6
            } else if part.count == 1, let ch = part.first, ch.isLetter || ch.isNumber,
                      let code = HotKeyManager.virtualKeyCode(forCharacter: ch) {
                keyCode = code                                         // P1-5: dynamic layout
            } else if let code = keyCodeMap[part] {
                keyCode = code
            }
        }

        guard let keyCode = keyCode, (modifiers != 0 || isFunctionKey) else { return nil }   // P2-6
        return (modifiers, keyCode)
    }

    func unregisterAll() {
        requestedRegistration = nil
        removeRegisteredHotkeys()
    }

    private func removeRegisteredHotkeys() {
        gHotKeyGeneration &+= 1
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        radialHotKeyRef = nil
        if let ref = eventHandlerRef {
            RemoveEventHandler(ref)
            eventHandlerRef = nil
        }
        gOnPaste = nil
        gOnSave = nil
        gOnRadial = nil
        gOnPrevious = nil
        gOnNext = nil
        NSLog("[ClipSlots] All hotkeys unregistered")
    }
}
