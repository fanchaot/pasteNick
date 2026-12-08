import SwiftUI
import AppKit

struct HistoryPanel: View {
    @ObservedObject var clipboard: Clipboard
    @ObservedObject var navigation: PanelNavigation
    @ObservedObject var shortcut: Shortcut
    @ObservedObject var directPaste: DirectPaste
    let canPasteInTarget: Bool
    let onUse: (ClipboardEntry) -> Void
    let onCopy: (ClipboardEntry) -> Void
    let onCopyPlainText: (ClipboardEntry) -> Void
    let onSettings: () -> Void
    let onDatabase: () -> Void

    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppTheme.storageKey) private var theme = AppTheme.initial
    @State private var hoveredEntryID: ClipboardEntry.ID?

    private var accent: Color { theme.accent(for: colorScheme) }
    private var surface: Color { colorScheme == .dark ? Color(red: 0.11, green: 0.12, blue: 0.13)
        : Color(red: 0.985, green: 0.985, blue: 0.975) }
    private var field: Color { colorScheme == .dark ? .white.opacity(0.07) : .white.opacity(0.85) }
    private var line: Color { .primary.opacity(0.08) }
    private var willPaste: Bool { canPasteInTarget && directPaste.enabled && directPaste.isTrusted }
    private var actionLabel: String { willPaste ? "粘贴" : "复制" }

    var body: some View {
        let history = clipboard.history
        let query = navigation.query(revision: clipboard.historyRevision)
        let entries = navigation.results(in: history, for: query)

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 11) {
                header
                searchField
                filters
            }
            .padding(.horizontal, 18)
            .padding(.top, 15)
            .padding(.bottom, 10)

            if clipboard.accessDenied {
                notice("请在系统设置中允许 \(AppInfo.name) 访问剪贴板。", icon: "lock.fill")
            }
            if let storageError = clipboard.storageError {
                notice(storageError, icon: "externaldrive.badge.exclamationmark")
            }
            if clipboard.writeFailed {
                notice("写入剪贴板失败，请再试一次。", icon: "exclamationmark.circle")
            }

            Divider().overlay(line)
            ZStack {
                if let entries {
                    results(entries)
                        .allowsHitTesting(navigation.preview == nil)
                        .accessibilityHidden(navigation.preview != nil)
                } else {
                    ProgressView("正在搜索…").controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let preview = navigation.preview {
                    previewView(preview)
                }
            }
            Divider().overlay(line)
            footer
        }
        .frame(width: 412, height: 540)
        .tint(accent)
        .background(surface)
        .clipShape(.rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(line))
        .onAppear { focusSearch() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            focusSearch()
        }
        .onChange(of: navigation.focusRequest) { focusSearch() }
        .task(id: query) {
            if let entry = await navigation.search(history, for: query),
               !Task.isCancelled, navigation.query(revision: clipboard.historyRevision) == query {
                onUse(entry)
            }
        }
    }

    private func focusSearch() {
        DispatchQueue.main.async { searchFocused = true }
    }

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: "square.on.square")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 32, height: 32)
                    .background(accent.opacity(0.10), in: .rect(cornerRadius: 9))
                    .accessibilityHidden(true)

                Text(AppInfo.name)
                    .font(.system(size: 20, weight: .semibold, design: .monospaced))
                    .tracking(-0.85)
                    .accessibilityAddTraits(.isHeader)

                if let version = AppInfo.version {
                    Text("v\(version)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(.primary.opacity(0.045), in: .rect(cornerRadius: 4))
                        .accessibilityLabel("版本 \(version)")
                }
                Spacer(minLength: 0)
            }
            .overlay { PanelDragRegion().accessibilityHidden(true) }

            Button(action: clipboard.togglePaused) {
                Label(clipboard.isPaused ? "恢复记录" : "暂停记录",
                      systemImage: clipboard.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
            }
            .buttonStyle(PanelButton(tint: accent.opacity(0.09)))
            .foregroundStyle(clipboard.isPaused ? accent : .secondary)
            rowAction("设置", icon: "gearshape", color: .secondary, action: onSettings)
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(accent)
                .accessibilityHidden(true)

            TextField("搜索剪贴板历史", text: Binding(get: { navigation.search }, set: navigation.updateSearch))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($searchFocused)
                .accessibilityIdentifier("history-search")
                .simultaneousGesture(TapGesture().onEnded { navigation.beginTyping() })

            if !navigation.search.isEmpty {
                Button {
                    navigation.updateSearch("")
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .frame(width: 21, height: 23)
                }
                .buttonStyle(PanelButton(tint: accent.opacity(0.12)))
                .foregroundStyle(.secondary)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 36)
        .background(field, in: .rect(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9)
            .strokeBorder(searchFocused ? accent.opacity(0.46) : line))
    }

    private var filters: some View {
        HStack(spacing: 5) {
            filter("历史", icon: "clock", isFavorites: false)
            filter("收藏", icon: "star", isFavorites: true)
            Spacer()
            if directPaste.enabled && !directPaste.isTrusted {
                Button(action: onSettings) {
                    Label("授权直接粘贴", systemImage: "lock")
                        .font(.system(size: 11))
                        .padding(.horizontal, 6)
                        .frame(height: 24)
                }
                .buttonStyle(PanelButton(tint: accent.opacity(0.09)))
                .foregroundStyle(accent)
            } else if !shortcut.isRegistered {
                Label("快捷键不可用", systemImage: "keyboard.badge.exclamationmark")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func filter(_ title: String, icon: String, isFavorites: Bool) -> some View {
        let selected = navigation.favoritesOnly == isFavorites
        return Button {
            navigation.selectList(favorites: isFavorites)
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .padding(.horizontal, 10)
                .frame(height: 27)
                .background(selected ? accent.opacity(0.14) : .clear, in: .rect(cornerRadius: 7))
        }
        .buttonStyle(PanelButton(tint: accent.opacity(0.08)))
        .foregroundStyle(selected ? accent : .secondary)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func results(_ entries: [ClipboardEntry]) -> some View {
        if entries.isEmpty {
            emptyState
        } else {
            let selected = navigation.selected(in: entries)?.id
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            row(entry, index: index, selected: entry.id == selected)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .scrollPosition(id: $navigation.topVisibleID)
                .onChange(of: navigation.scrollRequest) {
                    if let selected {
                        proxy.scrollTo(selected, anchor: navigation.selectedID == nil ? .top : nil)
                    }
                }
            }
        }
    }

    private func row(_ entry: ClipboardEntry, index: Int, selected: Bool) -> some View {
        let title = entry.panelTitle
        let kind = entry.kind
        let hovered = hoveredEntryID == entry.id
        let sourceCaption = entry.source.map { "\n\($0.caption)" } ?? ""

        return HStack(spacing: 2) {
            Button { onUse(entry) } label: {
                HStack(spacing: 9) {
                    rowArtwork(entry, kind: kind)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 13, weight: .medium))
                            .truncationMode(kind == .file ? .middle : .tail)
                            .lineLimit(1)
                        rowSubtitle(entry, kind: kind, title: title)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text(index == 9 ? "⌘0" : "⌘\(index + 1)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(selected ? accent : .secondary)
                        .opacity(index < 10 ? 1 : 0)
                        .monospacedDigit()
                        .frame(width: 24)
                        .accessibilityHidden(true)
                }
                .padding(.leading, 5)
                .padding(.trailing, 2)
                .frame(height: 47)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help((willPaste ? "粘贴到原应用" : "复制到剪贴板") + sourceCaption)
            .accessibilityLabel("\(actionLabel) \(title.prefix(120))\(sourceCaption)")
            .accessibilityAddTraits(selected ? .isSelected : [])

            rowAction(entry.isFavorite ? "取消收藏" : "收藏条目", icon: entry.isFavorite ? "star.fill" : "star",
                      color: entry.isFavorite ? accent : .secondary) { clipboard.toggleFavorite(entry.id) }
                .opacity(entry.isFavorite || selected || hovered ? 1 : 0.65)
            rowAction("删除条目", icon: "trash", color: .secondary) { clipboard.delete(entry.id) }
                .opacity(selected || hovered ? 1 : 0.65)
        }
        .padding(.trailing, 5)
        .background(selected ? accent.opacity(0.12) : hovered ? Color.primary.opacity(0.035) : .clear,
                    in: .rect(cornerRadius: 9))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 9).strokeBorder(accent.opacity(0.16)).allowsHitTesting(false)
            }
        }
        .onHover { isHovered in
            if isHovered { hoveredEntryID = entry.id }
            else if hoveredEntryID == entry.id { hoveredEntryID = nil }
        }
        .contextMenu {
            Button("预览") { navigation.showPreview(entry) }
            if willPaste { Button("粘贴到原应用") { onUse(entry) } }
            Button("复制到剪贴板") { onCopy(entry) }
            if entry.payload != nil && (entry.kind == .richText || entry.kind == .link) && entry.text != entry.kind.title {
                Button("复制为纯文本") { onCopyPlainText(entry) }
            }
            Button(entry.isFavorite ? "取消收藏" : "收藏条目") { clipboard.toggleFavorite(entry.id) }
            Divider()
            Button("删除条目", role: .destructive) { clipboard.delete(entry.id) }
        }
    }

    private func rowArtwork(_ entry: ClipboardEntry, kind: ClipboardKind) -> some View {
        let showsThumbnail = kind == .image || entry.payload?.hasThumbnail == true ||
            (kind == .file && entry.payload?.hasThumbnail == nil)
        return ZStack(alignment: .bottomLeading) {
            if showsThumbnail || entry.source == nil {
                ClipboardThumbnailView(entry: entry, clipboard: clipboard)
                    .frame(width: 42, height: 35)
            }
            if let source = entry.source {
                if showsThumbnail {
                    ClipboardSourceIcon(source: source, size: 14)
                        .padding(2)
                        .background(surface, in: .rect(cornerRadius: 5))
                } else {
                    ClipboardSourceIcon(source: source, size: 25)
                        .frame(width: 42, height: 35)
                }
            }
        }
        .frame(width: 42, height: 35)
    }

    private func rowSubtitle(_ entry: ClipboardEntry, kind: ClipboardKind, title: String) -> some View {
        HStack(spacing: 5) {
            if let source = entry.source {
                if source.attribution == .inferred {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 8, weight: .medium))
                        .accessibilityHidden(true)
                }
                Text(source.name)
                Text("·").accessibilityHidden(true)
            }
            if let host = entry.webURL?.host {
                Text(host).layoutPriority(1)
            } else if kind == .text || title == kind.title {
                Text(entry.copiedAt, format: Calendar.current.isDateInToday(entry.copiedAt)
                     ? .dateTime.hour().minute() : .dateTime.month().day())
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Text(kind.title).fixedSize(horizontal: true, vertical: false)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func previewView(_ entry: ClipboardEntry) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Label("\(entry.kind.title)预览", systemImage: "eye")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(actionLabel) { onUse(entry) }
                rowAction("关闭预览", icon: "xmark", color: .secondary, action: navigation.closePreview)
            }
            .padding(.horizontal, 14)
            .frame(height: 37)
            Divider()

            ClipboardPreview(entry: entry, clipboard: clipboard)
                .padding(10)
                .id(entry.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(field, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(line))
        .padding(12)
        .background(surface)
    }

    private func rowAction(_ title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 28)
        }
        .buttonStyle(PanelButton(tint: accent.opacity(0.11)))
        .foregroundStyle(color)
        .help(title)
        .accessibilityLabel(title)
    }

    private var emptyState: some View {
        let hasSearch = !navigation.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let favoritesOnly = navigation.favoritesOnly
        return VStack(spacing: 8) {
            Image(systemName: hasSearch ? "magnifyingglass" : favoritesOnly ? "star" : "square.on.square")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(accent)
                .padding(.bottom, 5)
                .accessibilityHidden(true)
            Text(hasSearch ? "没有匹配的记录" : favoritesOnly ? "还没有收藏" : "剪贴板历史为空")
                .font(.system(size: 14, weight: .semibold))
            if !hasSearch {
                Text(favoritesOnly ? "用星标收藏常用内容" : clipboard.isPaused
                     ? "恢复记录后会收录新的复制内容" : "复制一段文字或链接，它就会出现在这里")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func notice(_ message: String, icon: String) -> some View {
        Label(message, systemImage: icon)
            .font(.system(size: 11))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(accent.opacity(0.12), in: .rect(cornerRadius: 7))
            .padding(.horizontal, 18)
            .padding(.bottom, 8)
    }

    private var footer: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(clipboard.isPaused || clipboard.accessDenied ? Color.secondary : accent)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(clipboard.isPaused ? "已暂停" : clipboard.accessDenied ? "剪贴板未授权" : "记录开启")
                .fontWeight(.medium)

            Spacer()

            Text(navigation.preview != nil ? "Esc 返回 · ↩ \(actionLabel)"
                 : willPaste ? "↑↓ 选择 · ↩ 粘贴" : "↑↓ 选择 · ↩ 复制 · ⌘V 粘贴")
            if shortcut.isRegistered {
                Text(shortcut.binding.display)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 4))
                    .help("打开或关闭历史面板")
            }

            Menu {
                Button("查看历史数据库", action: onDatabase)
                Button("设置…", action: onSettings)
                Divider()
                Button("退出 \(AppInfo.name)") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15))
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("更多操作")
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .frame(height: 40)
    }
}

private struct PanelButton: ButtonStyle {
    var tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HoverLabel(configuration: configuration, tint: tint)
    }

    private struct HoverLabel: View {
        let configuration: Configuration
        let tint: Color
        @State private var hovered = false

        var body: some View {
            configuration.label
                .background(configuration.isPressed ? Color.primary.opacity(0.12) : hovered ? tint : .clear,
                            in: .rect(cornerRadius: 7))
                .contentShape(.rect)
                .onHover { hovered = $0 }
        }
    }
}
