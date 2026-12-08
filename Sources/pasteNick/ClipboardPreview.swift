import SwiftUI

struct ClipboardPreview: View {
    let entry: ClipboardEntry
    let clipboard: Clipboard
    var showFormats = false

    @State private var image: NSImage?
    @State private var color: NSColor?
    @State private var formats: [String] = []
    @State private var content: String?
    @State private var isTruncated = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.medium)
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 280)
                        .accessibilityLabel(entry.kind.title)
                } else if let color {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(nsColor: color))
                        .frame(height: 60)
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.12)))
                        .accessibilityHidden(true)
                }

                if image == nil || entry.text != entry.kind.title {
                    Text(verbatim: content ?? entry.text)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if isTruncated {
                    Text("预览只显示开头，取用时仍会复制完整内容。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if showFormats && !formats.isEmpty {
                    Text(formats.joined(separator: " · "))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .padding(4)
        }
        .task(id: entry.id) {
            let payload = entry.payload.flatMap(clipboard.payload(for:))
            image = payload?.previewImage()
            color = entry.kind == .color ? payload?.previewColor() ?? ClipboardPayload.color(fromHex: entry.text) : nil
            formats = payload?.formatNames ?? [NSPasteboard.PasteboardType.string.rawValue]
            let text = payload?.summary ?? entry.text
            isTruncated = text.utf8.count > ClipboardPayload.inlineTextLimit
            content = isTruncated ? String(decoding: text.utf8.prefix(ClipboardPayload.inlineTextLimit), as: UTF8.self) : text
        }
    }
}
