import AppKit
import Carbon
import OSLog

struct ShortcutBinding: Codable, Equatable {
    static let standard = Self(keyCode: UInt16(kVK_ANSI_V), modifiers: [.shift, .command], keyLabel: "V")
    static let supportedModifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    let keyCode: UInt16
    let modifierBits: UInt
    let keyLabel: String

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, keyLabel: String) {
        self.keyCode = keyCode
        self.modifierBits = modifiers.intersection(Self.supportedModifiers).rawValue
        self.keyLabel = keyLabel
    }

    private var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifierBits) }

    var display: String {
        var prefix = ""
        if modifiers.contains(.control) { prefix += "⌃" }
        if modifiers.contains(.option) { prefix += "⌥" }
        if modifiers.contains(.shift) { prefix += "⇧" }
        if modifiers.contains(.command) { prefix += "⌘" }
        return prefix + keyLabel
    }

    var validationError: String? {
        if modifierBits & ~Self.supportedModifiers.rawValue != 0 || modifierBits.nonzeroBitCount < 2 {
            return "请按下包含至少两个修饰键的组合。"
        }
        if keyLabel.isEmpty { return "这个按键无法用作快捷键。" }
        return nil
    }

    var carbonModifiers: UInt32 {
        var flags = 0
        if modifiers.contains(.control) { flags |= controlKey }
        if modifiers.contains(.option) { flags |= optionKey }
        if modifiers.contains(.shift) { flags |= shiftKey }
        if modifiers.contains(.command) { flags |= cmdKey }
        return UInt32(flags)
    }

    fileprivate func hasSameKeys(as other: Self) -> Bool {
        keyCode == other.keyCode && modifierBits == other.modifierBits
    }

    fileprivate init(event: NSEvent) {
        self.init(keyCode: event.keyCode, modifiers: event.modifierFlags, keyLabel: Self.label(for: event))
    }

    private static func label(for event: NSEvent) -> String {
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Space: return "Space"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Escape: return "Esc"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_DownArrow: return "↓"
        case kVK_UpArrow: return "↑"
        case kVK_Home: return "Home"
        case kVK_End: return "End"
        case kVK_PageUp: return "Page Up"
        case kVK_PageDown: return "Page Down"
        default: break
        }

        if let code = event.charactersIgnoringModifiers?.unicodeScalars.first?.value,
           (0xF704...0xF717).contains(code) {
            return "F\(code - 0xF704 + 1)"
        }

        let label = unshiftedLabel(for: event.keyCode) ?? event.charactersIgnoringModifiers ?? ""
        return label.trimmingCharacters(in: .controlCharacters).uppercased()
    }

    private static func unshiftedLabel(for keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData),
              let bytes = CFDataGetBytePtr(Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()) else {
            return nil
        }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKey: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let result = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKey, characters.count,
                                    &length, &characters)
        guard result == noErr, length > 0 else { return nil }
        return String(decoding: characters.prefix(length), as: UTF16.self)
    }
}

@MainActor
final class Shortcut: ObservableObject {
    @Published private(set) var binding: ShortcutBinding
    @Published private(set) var isRegistered = false
    @Published private(set) var isRecording = false
    @Published private(set) var errorMessage: String?

    private static let signature: OSType = 0x504E434B // PNCK
    private static let defaultsKey = "historyPanelShortcut"
    private static let logger = Logger(subsystem: "com.pastenick.clipboard", category: "Shortcut")

    private var handler: EventHandlerRef?
    private var registration: (reference: EventHotKeyRef, id: UInt32, binding: ShortcutBinding)?
    private var nextID: UInt32 = 0
    private var recorder: Any?
    private let defaults: UserDefaults
    private let action: () -> Void

    init(defaults: UserDefaults = .standard, action: @escaping () -> Void) {
        self.defaults = defaults
        self.action = action
        if let data = defaults.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(ShortcutBinding.self, from: data), saved.validationError == nil {
            self.binding = saved
        } else {
            self.binding = .standard
        }
    }

    @discardableResult
    func register() -> Bool {
        let status = activate(binding)
        errorMessage = status == noErr ? nil : registrationError(status)
        return status == noErr
    }

    func startRecording() {
        guard !isRecording else { return }
        errorMessage = nil
        guard let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self else { return event }
            if !event.isARepeat { self.record(event) }
            return nil
        }) else {
            errorMessage = "无法开始录制快捷键。"
            return
        }
        recorder = monitor
        isRecording = true
        releaseRegistration()
    }

    func cancelRecording() {
        guard isRecording else { return }
        endRecording()
        register()
    }

    @discardableResult
    func reset() -> Bool {
        setBinding(.standard)
    }

    @discardableResult
    func setBinding(_ candidate: ShortcutBinding) -> Bool {
        if let error = candidate.validationError {
            errorMessage = error
            return false
        }

        endRecording()
        let status = activate(candidate)
        guard status == noErr else {
            let previousStatus = activate(binding)
            errorMessage = registrationError(status)
            if previousStatus != noErr {
                errorMessage = (errorMessage ?? "") + "原快捷键暂时也无法启用。"
            }
            return false
        }

        binding = candidate
        if candidate == .standard {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else if let data = try? JSONEncoder().encode(candidate) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
        errorMessage = nil
        return true
    }

    func unregister() {
        endRecording()
        releaseRegistration()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    private func record(_ event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape),
           event.modifierFlags.intersection(ShortcutBinding.supportedModifiers).isEmpty {
            cancelRecording()
            return
        }
        setBinding(ShortcutBinding(event: event))
    }

    private func endRecording() {
        if let recorder { NSEvent.removeMonitor(recorder) }
        recorder = nil
        isRecording = false
    }

    private func releaseRegistration() {
        if let registration { UnregisterEventHotKey(registration.reference) }
        registration = nil
        isRegistered = false
    }

    private func activate(_ requested: ShortcutBinding) -> OSStatus {
        if let registration, registration.binding.hasSameKeys(as: requested) { return noErr }
        guard let target = GetEventDispatcherTarget() else { return OSStatus(eventNotHandledErr) }
        let status = installHandler(in: target)
        guard status == noErr else { return status }

        nextID &+= 1
        let id = EventHotKeyID(signature: Self.signature, id: nextID)
        var reference: EventHotKeyRef?
        let registered = RegisterEventHotKey(UInt32(requested.keyCode), requested.carbonModifiers, id, target,
                                             OptionBits(kEventHotKeyExclusive), &reference)
        guard registered == noErr else {
            Self.logger.info("Global shortcut registration failed with status \(registered)")
            return registered
        }
        guard let reference else { return OSStatus(eventNotHandledErr) }
        if let registration { UnregisterEventHotKey(registration.reference) }
        registration = (reference, id.id, requested)
        isRegistered = true
        Self.logger.info("Global shortcut registered")
        return noErr
    }

    private func installHandler(in target: EventTargetRef) -> OSStatus {
        guard handler == nil else { return noErr }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var received = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &received)
            guard status == noErr, received.signature == Shortcut.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let shortcut = Unmanaged<Shortcut>.fromOpaque(context).takeUnretainedValue()
            return MainActor.assumeIsolated { shortcut.receive(id: received.id, kind: GetEventKind(event)) }
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    private func receive(id: UInt32, kind: UInt32) -> OSStatus {
        guard registration?.id == id, kind == UInt32(kEventHotKeyPressed) else {
            return OSStatus(eventNotHandledErr)
        }
        Self.logger.info("Global shortcut pressed")
        action()
        return noErr
    }

    private func registrationError(_ status: OSStatus) -> String {
        if status == OSStatus(eventHotKeyExistsErr) {
            return "这个快捷键已被系统或其他应用占用。"
        }
        return "系统未能注册这个快捷键，请尝试其他组合。"
    }
}
