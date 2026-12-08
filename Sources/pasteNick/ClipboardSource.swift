import AppKit

struct ClipboardSource: Codable, Equatable, Sendable {
    enum Attribution: String, Codable, Sendable {
        case declared
        case inferred
    }

    static let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")
    static let remoteType = NSPasteboard.PasteboardType("com.apple.is-remote-clipboard")

    let bundleIdentifier: String
    let name: String
    let attribution: Attribution

    var label: String {
        attribution == .declared ? name : "可能来自 \(name)"
    }

    var caption: String {
        switch attribution {
        case .declared: "\(name)（剪贴板标注）"
        case .inferred: "\(label)（按前台应用推测）"
        }
    }

    @MainActor
    static func capture(from pasteboard: NSPasteboard, fallback: @autoclosure () -> Self?) -> Self? {
        guard let types = pasteboard.types else { return nil }
        if types.contains(sourceType) {
            guard let identifier = pasteboard.string(forType: sourceType),
                  isBundleIdentifier(identifier) else { return nil }
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
            let bundle = url.flatMap(Bundle.init(url:))
            let name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? url?.deletingPathExtension().lastPathComponent
                ?? identifier
            return Self(bundleIdentifier: identifier, name: name, attribution: .declared)
        }
        return types.contains(remoteType) ? nil : fallback()
    }

    @MainActor
    static func infer(from application: NSRunningApplication?) -> Self? {
        guard let application, let identifier = application.bundleIdentifier,
              application.processIdentifier != NSRunningApplication.current.processIdentifier else { return nil }
        return Self(bundleIdentifier: identifier, name: application.localizedName ?? identifier, attribution: .inferred)
    }

    private static func isBundleIdentifier(_ identifier: String) -> Bool {
        let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
        return identifier.utf8.count <= 255 && parts.count > 1 && parts.allSatisfy { part in
            !part.isEmpty && part.utf8.allSatisfy { byte in
                byte == 45 || (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
            }
        }
    }
}
