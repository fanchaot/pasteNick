import AppKit
import SwiftUI

actor ClipboardThumbnails {
    private let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 160
        return cache
    }()

    func image(_ reference: ClipboardPayloadReference, in store: HistoryStore) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let key = reference.digest as NSString
        if reference.kind != .file, let cached = cache.object(forKey: key) { return cached }
        let image = (try? store.loadPayload(reference))?.thumbnail(maxPixels: 112)
        if let image, reference.kind != .file { cache.setObject(image, forKey: key) }
        return image
    }
}

struct ClipboardThumbnailView: View {
    let entry: ClipboardEntry
    let clipboard: Clipboard
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .padding(2)
                    .accessibilityIdentifier("history-image-thumbnail")
            } else {
                Image(systemName: entry.kind.icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 42, height: 36)
        .background(Color.primary.opacity(0.055), in: .rect(cornerRadius: 7))
        .clipShape(.rect(cornerRadius: 7))
        .accessibilityHidden(true)
        .task(id: entry.payload?.digest) {
            let thumbnail = await clipboard.thumbnail(for: entry)
            if !Task.isCancelled { image = thumbnail }
        }
    }
}

@MainActor
struct ClipboardSourceIcon: View {
    private static let icons: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 100
        return cache
    }()

    let source: ClipboardSource
    var size: CGFloat = 22

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "app")
                    .font(.system(size: size * 0.7))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var icon: NSImage? {
        let identifier = source.bundleIdentifier
        let key = identifier as NSString
        if let image = Self.icons.object(forKey: key) { return image }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: app.path)
        Self.icons.setObject(image, forKey: key)
        return image
    }
}
