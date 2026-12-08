import AppKit
import OSLog
import SwiftUI

@main
struct PasteNickApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let logger = Logger(subsystem: "com.pastenick.clipboard", category: "HistoryPanel")
    private let clipboard = Clipboard()
    private let navigation = PanelNavigation()
    private let directPaste = DirectPaste()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var panel: HistoryWindow?
    private var draggedPanelOrigin: NSPoint?
    private var panelSourcePID: pid_t?
    private var pasteTarget: DirectPaste.Target?
    private var outsideClickMonitor: Any?
    private var settingsWindow: NSWindow?
    private lazy var shortcut = Shortcut { [weak self] in
        DispatchQueue.main.async { [weak self] in self?.togglePanel(nearPointer: true) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: AppInfo.name)
            button.image?.isTemplate = true
            button.setAccessibilityLabel(AppInfo.name)
            button.toolTip = AppInfo.version.map { "\(AppInfo.name) v\($0)" } ?? AppInfo.name
            button.target = self
            button.action = #selector(toggleFromStatusItem)
        }

        _ = shortcut.register()
        clipboard.start()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(frontAppChanged(_:)),
                                                            name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        closePanel()
        directPaste.cancelPending()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        shortcut.unregister()
        clipboard.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let panel { panel.makeKeyAndOrderFront(nil) }
        else if let settingsWindow, settingsWindow.isVisible { settingsWindow.makeKeyAndOrderFront(nil) }
        else { openPanel(nearPointer: false) }
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        directPaste.refreshAccess()
    }

    func applicationDidResignActive(_ notification: Notification) {
        shortcut.cancelRecording()
    }

    @objc private func frontAppChanged(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app != .current, app.processIdentifier != panelSourcePID,
              app == NSWorkspace.shared.frontmostApplication else { return }
        closePanel()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? HistoryWindow, panel === window else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.panel === window, !window.isKeyWindow else { return }
            self.closePanel()
        }
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === settingsWindow { shortcut.cancelRecording() }
    }

    @objc private func toggleFromStatusItem() {
        togglePanel(nearPointer: false)
    }

    private func togglePanel(nearPointer: Bool) {
        if panel?.isVisible == true {
            closePanel()
        } else {
            closePanel()
            openPanel(nearPointer: nearPointer)
        }
    }

    private func openPanel(nearPointer: Bool) {
        directPaste.cancelPending()
        panelSourcePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        pasteTarget = directPaste.captureTarget()
        clipboard.poll()
        navigation.opened(captureRevision: clipboard.captureRevision)
        let root = HistoryPanel(clipboard: clipboard, navigation: navigation,
                                shortcut: shortcut, directPaste: directPaste, canPasteInTarget: pasteTarget != nil,
                                onUse: { [weak self] entry in self?.use(entry, paste: true) },
                                onCopy: { [weak self] entry in self?.use(entry, paste: false) },
                                onCopyPlainText: { [weak self] entry in self?.use(entry, paste: false, asPlainText: true) },
                                onSettings: { [weak self] in self?.showSettings() },
                                onDatabase: { [weak self] in self?.showSettings(page: .database) })

        let window = HistoryWindow(contentRect: NSRect(x: 0, y: 0, width: 412, height: 540),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "\(AppInfo.name) 历史"
        window.level = .floating
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isMovable = true
        window.isMovableByWindowBackground = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.initialFirstResponder = host
        window.delegate = self
        window.onKey = { [weak self] key, repeated in self?.handle(key, repeated: repeated) ?? false }
        position(window, nearPointer: nearPointer)
        panel = window
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            self?.dismissIfClickedOutside()
        }
        window.makeKeyAndOrderFront(nil)
        Self.logger.info("History panel requested; visible: \(window.isVisible)")
    }

    private func use(_ entry: ClipboardEntry, paste: Bool, asPlainText: Bool = false) {
        guard clipboard.copy(entry, asPlainText: asPlainText) else { return }
        let target = paste ? pasteTarget : nil
        closePanel()
        if let target { directPaste.pasteAfterClosing(to: target) }
    }

    private func handle(_ key: PanelKey, repeated: Bool) -> Bool {
        let query = navigation.query(revision: clipboard.historyRevision)
        let entries = navigation.results(in: clipboard.history, for: query)
        if entries == nil, !repeated, navigation.deferCopy(key, for: query) { return true }
        switch navigation.handle(key, entries: entries ?? [], isRepeat: repeated) {
        case .passThrough: return false
        case .handled: break
        case let .copy(entry): use(entry, paste: true)
        case .dismiss: closePanel()
        case .settings: showSettings()
        }
        return true
    }

    private func dismissIfClickedOutside() {
        let mouse = NSEvent.mouseLocation
        guard let panel, !panel.frame.contains(mouse), statusItem.button?.window?.frame.contains(mouse) != true else { return }
        closePanel()
    }

    private func closePanel() {
        guard let window = panel else { return }
        if window.wasUserDragged { draggedPanelOrigin = window.frame.origin }
        panel = nil
        panelSourcePID = nil
        pasteTarget = nil
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
        navigation.closed()
        window.orderOut(nil)
    }

    @objc private func openSettings(_ sender: Any?) { showSettings() }

    private func showSettings(page: SettingsPage? = nil) {
        closePanel()
        directPaste.cancelPending()
        directPaste.refreshAccess()
        if let window = settingsWindow {
            if let page {
                shortcut.cancelRecording()
                window.contentView = NSHostingView(rootView: SettingsView(clipboard: clipboard, shortcut: shortcut,
                                                                           paste: directPaste, initialPage: page))
            }
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }

        let host = NSHostingView(rootView: SettingsView(clipboard: clipboard, shortcut: shortcut,
                                                         paste: directPaste, initialPage: page ?? .general))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 750, height: 550),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "\(AppInfo.name) 设置"
        window.contentView = host
        window.minSize = NSSize(width: 650, height: 480)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        settingsWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func position(_ window: NSWindow, nearPointer: Bool) {
        let size = window.frame.size
        if let saved = draggedPanelOrigin {
            let center = NSPoint(x: saved.x + size.width / 2, y: saved.y + size.height / 2)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
                let area = screen.visibleFrame.insetBy(dx: 8, dy: 8)
                window.setFrameOrigin(NSPoint(x: max(area.minX, min(saved.x, area.maxX - size.width)),
                                              y: max(area.minY, min(saved.y, area.maxY - size.height))))
                return
            }
            draggedPanelOrigin = nil
        }

        let mouse = NSEvent.mouseLocation
        let buttonWindow = nearPointer ? nil : statusItem.button?.window
        guard let screen = buttonWindow?.screen
                ?? NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else {
            window.center()
            return
        }
        let area = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let origin: NSPoint
        if nearPointer {
            let offset: CGFloat = 12
            let x = mouse.x + offset + size.width <= area.maxX ? mouse.x + offset : mouse.x - size.width - offset
            let y = mouse.y - offset - size.height >= area.minY ? mouse.y - offset : mouse.y + size.height + offset
            origin = NSPoint(x: x, y: y)
        } else {
            origin = NSPoint(x: (buttonWindow?.frame.midX ?? area.maxX) - size.width / 2, y: area.maxY)
        }
        let x = max(area.minX, min(origin.x, area.maxX - size.width))
        let y = min(area.maxY, max(origin.y, area.minY + size.height))
        window.setFrameTopLeftPoint(NSPoint(x: x, y: y))
    }

    private func installMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let editItem = NSMenuItem()
        menu.items = [appItem, editItem]

        let appMenu = NSMenu(title: AppInfo.name)
        let settingsItem = appMenu.addItem(withTitle: "设置…", action: #selector(openSettings(_:)), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 \(AppInfo.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        NSApp.mainMenu = menu
    }
}

private final class HistoryWindow: NSPanel {
    var onKey: ((PanelKey, Bool) -> Bool)?
    var wasUserDragged = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let composing = (firstResponder as? NSTextInputClient)?.hasMarkedText() == true
            if !composing, let key = PanelKey(event: event), onKey?(key, event.isARepeat) == true {
                return
            }
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        if onKey?(.escape, false) != true { super.cancelOperation(sender) }
    }
}

struct PanelDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        private var dragOffset: NSPoint?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            guard window is HistoryWindow else { return }
            dragOffset = event.locationInWindow
        }

        override func mouseDragged(with event: NSEvent) {
            guard let panel = window as? HistoryWindow, let dragOffset else { return }
            let pointer = panel.convertPoint(toScreen: event.locationInWindow)
            panel.wasUserDragged = true
            panel.setFrameOrigin(NSPoint(x: pointer.x - dragOffset.x, y: pointer.y - dragOffset.y))
        }

        override func mouseUp(with event: NSEvent) { dragOffset = nil }
    }
}
