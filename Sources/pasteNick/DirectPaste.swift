import AppKit
import ApplicationServices
import Carbon
import OSLog

@MainActor
final class DirectPaste: ObservableObject {
    private static let logger = Logger(subsystem: "com.pastenick.clipboard", category: "DirectPaste")
    private static let nativeMenuPasteApps: Set<String> = ["com.tencent.xinWeChat", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"]
    struct Target {
        let application: NSRunningApplication
        let accessibilityApplication: AXUIElement
        let field: AXUIElement?
        let window: AXUIElement?
        let windowNumber: CGWindowID?
        let prefersPasteMenu: Bool
    }

    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: "directPasteEnabled")
            if !enabled { cancelPending() }
        }
    }
    @Published private(set) var isTrusted = false

    private let defaults: UserDefaults
    private let pasteboard: NSPasteboard
    private var pending: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, pasteboard: NSPasteboard = .general) {
        self.defaults = defaults
        self.pasteboard = pasteboard
        self.enabled = defaults.object(forKey: "directPasteEnabled") as? Bool ?? true
        refreshAccess()
    }

    func refreshAccess() {
        let trusted = AXIsProcessTrusted() && CGPreflightPostEventAccess()
        if isTrusted != trusted { isTrusted = trusted }
    }

    func requestAccess() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        if AXIsProcessTrusted() && !CGPreflightPostEventAccess() {
            _ = CGRequestPostEventAccess()
        }
        refreshAccess()
        if !isTrusted,
           let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func captureTarget() -> Target? {
        refreshAccess()
        guard enabled else { return nil }
        guard isTrusted else {
            Self.logger.info("Direct paste unavailable: accessibility permission is missing")
            return nil
        }
        guard let application = NSWorkspace.shared.frontmostApplication,
              application != .current, !application.isTerminated else { return nil }

        let access = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(access, 0.15)
        let field = element(kAXFocusedUIElementAttribute, in: access)
        let window = focusedWindow(in: access)
        let windowNumber = window == nil ? frontWindowNumber(for: application.processIdentifier) : nil
        guard field != nil || window != nil || windowNumber != nil else {
            Self.logger.info("Direct paste unavailable: no accessible focused element or source window")
            return nil
        }
        if let field {
            AXUIElementSetMessagingTimeout(field, 0.15)
            guard !isSecure(field) else { return nil }
        } else {
            Self.logger.info("Focused control unavailable; verifying the source window instead")
        }
        let prefersPasteMenu = field == nil || application.bundleIdentifier.map(Self.nativeMenuPasteApps.contains) == true
        return Target(application: application, accessibilityApplication: access, field: field,
                      window: window, windowNumber: windowNumber, prefersPasteMenu: prefersPasteMenu)
    }

    func pasteAfterClosing(to target: Target) {
        cancelPending()
        let change = pasteboard.changeCount
        pending = Task { [weak self] in
            // AppKit releases the picker’s keyboard focus when its window orders out.
            // Give the original field time to regain it, then recheck the clipboard and destination.
            for _ in 0..<4 {
                try? await Task.sleep(for: .milliseconds(55))
                guard let self, !Task.isCancelled, self.enabled, self.isTrusted,
                      self.pasteboard.changeCount == change, !target.application.isTerminated,
                      NSWorkspace.shared.frontmostApplication == target.application else { return }
                guard !IsSecureEventInputEnabled() else { return }
                guard self.isOriginalWindow(target) else { continue }

                let field = self.element(kAXFocusedUIElementAttribute, in: target.accessibilityApplication)
                if let field, self.isSecure(field) { return }
                if let originalField = target.field {
                    guard let field, CFEqual(field, originalField) else { continue }
                }

                guard !Task.isCancelled, self.pasteboard.changeCount == change,
                      NSWorkspace.shared.frontmostApplication == target.application else { return }
                if target.prefersPasteMenu, let command = self.pasteMenuItem(in: target.accessibilityApplication),
                   self.isOriginalWindow(target), self.pasteboard.changeCount == change,
                   NSWorkspace.shared.frontmostApplication == target.application,
                   AXUIElementPerformAction(command, kAXPressAction as CFString) == .success {
                    Self.logger.info("Original application pasted through Edit > Paste")
                    return
                }
                guard self.isOriginalWindow(target), self.pasteboard.changeCount == change,
                      NSWorkspace.shared.frontmostApplication == target.application else { return }
                self.sendPaste(to: target.application.processIdentifier)
                return
            }
            Self.logger.info("Direct paste stayed on the clipboard because the original focus could not be verified")
        }
    }

    func cancelPending() {
        pending?.cancel()
        pending = nil
    }

    private func sendPaste(to process: pid_t) {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else { return }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(process)
        up.postToPid(process)
        Self.logger.info("Paste shortcut sent to the original application")
    }

    private func focusedWindow(in app: AXUIElement) -> AXUIElement? {
        element(kAXFocusedWindowAttribute, in: app) ?? element(kAXMainWindowAttribute, in: app)
    }

    private func isOriginalWindow(_ target: Target) -> Bool {
        if let original = target.window {
            guard let current = focusedWindow(in: target.accessibilityApplication) else { return false }
            return CFEqual(current, original)
        }
        if let original = target.windowNumber {
            return frontWindowNumber(for: target.application.processIdentifier) == original
        }
        return true
    }

    private func frontWindowNumber(for process: pid_t) -> CGWindowID? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]
        let window = windows?.first { item in
            (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == process &&
                (item[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
        }
        return (window?[kCGWindowNumber as String] as? NSNumber)?.uint32Value
    }

    private func isSecure(_ field: AXUIElement) -> Bool {
        (attribute(kAXSubroleAttribute, in: field) as? String) == kAXSecureTextFieldSubrole
    }

    private func pasteMenuItem(in app: AXUIElement) -> AXUIElement? {
        guard let menuBar = element(kAXMenuBarAttribute, in: app),
              let top = attribute(kAXChildrenAttribute, in: menuBar) as? [AXUIElement],
              let edit = top.first(where: { item in
                  let title = attribute(kAXTitleAttribute, in: item) as? String
                  return ["Edit", "编辑", "編輯"].contains(title)
              }),
              let menu = (attribute(kAXChildrenAttribute, in: edit) as? [AXUIElement])?.first,
              let commands = attribute(kAXChildrenAttribute, in: menu) as? [AXUIElement] else { return nil }
        return commands.first { item in
            let title = attribute(kAXTitleAttribute, in: item) as? String ?? ""
            guard ["Paste", "粘贴", "貼上", "黏貼"].contains(title),
                  (attribute(kAXEnabledAttribute, in: item) as? Bool) == true else { return false }
            return true
        }
    }

    private func element(_ name: String, in element: AXUIElement) -> AXUIElement? {
        guard let value = attribute(name, in: element), CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    private func attribute(_ name: String, in element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
}
