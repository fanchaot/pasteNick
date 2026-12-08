import AppKit
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, appearance, shortcuts, database

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "通用"
        case .appearance: "外观"
        case .shortcuts: "快捷键"
        case .database: "历史数据库"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var clipboard: Clipboard
    @ObservedObject var shortcut: Shortcut
    @ObservedObject var paste: DirectPaste
    @State private var page: SettingsPage
    @State private var pendingRetention: Int?
    @State private var confirmRetention = false
    @AppStorage(AppTheme.storageKey) private var theme = AppTheme.initial
    @Environment(\.colorScheme) private var colorScheme

    init(clipboard: Clipboard, shortcut: Shortcut, paste: DirectPaste, initialPage: SettingsPage) {
        self.clipboard = clipboard
        self.shortcut = shortcut
        self.paste = paste
        self._page = State(initialValue: initialPage)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("设置页面", selection: $page) {
                ForEach(SettingsPage.allCases) { page in Text(page.title).tag(page) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 372)
            .padding(.vertical, 13)

            Divider()

            switch page {
            case .general: general
            case .appearance: appearance
            case .shortcuts: shortcuts
            case .database: HistoryDatabaseView(clipboard: clipboard)
            }
        }
        .frame(minWidth: 620, idealWidth: 740, minHeight: 460, idealHeight: 530)
        .tint(theme.accent(for: colorScheme))
        .onChange(of: page) { if page != .shortcuts { shortcut.cancelRecording() } }
        .onAppear { paste.refreshAccess() }
        .onDisappear { shortcut.cancelRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            paste.refreshAccess()
        }
    }

    private var general: some View {
        Form {
            Section("粘贴") {
                Toggle("选中后直接粘贴", isOn: $paste.enabled)
                if paste.enabled {
                    LabeledContent("辅助功能权限") {
                        if paste.isTrusted {
                            Label("已授权", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.secondary)
                        } else {
                            Button("授予权限…", action: paste.requestAccess)
                        }
                    }
                }
                Text(paste.enabled && paste.isTrusted
                     ? "从历史取用条目时，\(AppInfo.name) 会返回原应用并执行粘贴。"
                     : "取用的条目会放到系统剪贴板，可用 ⌘V 粘贴。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("保留期限") {
                Picker("自动清理普通历史", selection: Binding(
                    get: { clipboard.retentionDays }, set: requestRetention
                )) {
                    ForEach(Clipboard.retentionDayOptions, id: \.self) { days in
                        Text(days == 0 ? "从不" : "保留最近 \(days) 天").tag(days)
                    }
                }
                Text("普通历史最多保留 \(History.ordinaryLimit) 条。按日期清理时会保留收藏。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let message = clipboard.storageError {
                    Label(message, systemImage: "externaldrive.badge.exclamationmark")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            if let version = AppInfo.version {
                Section("关于 \(AppInfo.name)") {
                    LabeledContent("版本", value: version)
                }
            }
        }
        .formStyle(.grouped)
        .alert("启用自动清理？", isPresented: $confirmRetention, presenting: pendingRetention) { days in
            Button("取消", role: .cancel) {}
            Button("启用清理", role: .destructive) { clipboard.setRetentionDays(days) }
        } message: { days in
            let count = clipboard.ordinaryCount(expiringAfter: days)
            Text("超过 \(days) 天的普通历史将自动移除。当前有 \(count) 条符合条件，收藏会保留。")
        }
    }

    private var appearance: some View {
        Form {
            Section("主题色") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 6), spacing: 16) {
                    ForEach(AppTheme.allCases) { preset in
                        Button { theme = preset } label: {
                            VStack(spacing: 5) {
                                ZStack {
                                    Circle()
                                        .strokeBorder(.primary, lineWidth: 1.5)
                                        .opacity(theme == preset ? 1 : 0)
                                        .frame(width: 36, height: 36)

                                    Circle()
                                        .fill(preset.swatch)
                                        .frame(width: 28, height: 28)
                                        .overlay {
                                            if theme == preset {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 12, weight: .bold))
                                                    .foregroundStyle([.yellow, .olive, .cyan, .gray].contains(preset)
                                                                     ? Color.black : Color.white)
                                            }
                                        }
                                }
                                Text(preset.name)
                                    .font(.caption)
                                    .foregroundStyle(theme == preset ? .primary : .secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preset.name)
                        .accessibilityAddTraits(theme == preset ? .isSelected : [])
                    }
                }
                .padding(.vertical, 10)
            }
        }
        .formStyle(.grouped)
    }

    private func requestRetention(_ days: Int) {
        guard days != clipboard.retentionDays else { return }
        if days == 0 {
            clipboard.setRetentionDays(days)
        } else {
            pendingRetention = days
            confirmRetention = true
        }
    }

    private var shortcuts: some View {
        Form {
            Section("全局快捷键") {
                HStack(spacing: 8) {
                    Text("显示或隐藏历史面板")
                    Spacer()
                    Text(shortcut.isRecording ? "按下组合键…" : shortcut.binding.display)
                        .font(.system(.body, design: .monospaced).weight(.medium))
                        .foregroundStyle(shortcut.isRecording ? .secondary : .primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.quaternary, in: .rect(cornerRadius: 5))

                    Button(shortcut.isRecording ? "取消录制" : "录制…") {
                        if shortcut.isRecording { shortcut.cancelRecording() }
                        else { shortcut.startRecording() }
                    }
                    Button("恢复默认") { _ = shortcut.reset() }
                        .disabled(shortcut.isRecording)
                }
                if let message = shortcut.errorMessage {
                    Label(message, systemImage: "exclamationmark.circle")
                        .foregroundStyle(Color.orange)
                } else if !shortcut.isRecording && !shortcut.isRegistered {
                    Label("快捷键尚未启用，可录制其他组合。", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                } else if shortcut.isRecording {
                    Text("按下至少包含两个修饰键的组合。按 Esc 可取消。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Section("面板快捷键") {
                LabeledContent("移动选择", value: "↑ / ↓   ⌃P / ⌃N")
                LabeledContent("取用结果", value: "Return   ⌘1–⌘9   ⌘0")
                LabeledContent("预览原文", value: "Space")
                LabeledContent("聚焦搜索", value: "⌘F")
            }
        }
        .formStyle(.grouped)
    }
}

private struct HistoryDatabaseView: View {
    enum Filter: Hashable {
        case all, kind(ClipboardKind), favorites

        static let options: [Self] = [.all] + ClipboardKind.allCases.map(Self.kind) + [.favorites]

        var title: String {
            switch self {
            case .all: "全部"
            case let .kind(kind): kind.title
            case .favorites: "收藏"
            }
        }
    }

    @ObservedObject var clipboard: Clipboard
    @AppStorage(AppTheme.storageKey) private var theme = AppTheme.initial
    @Environment(\.colorScheme) private var colorScheme
    @State private var search = ""
    @State private var searchResult: HistorySearchResult?
    @State private var filter: Filter = .all
    @State private var selection: ClipboardEntry.ID?
    @State private var showCleanup = false
    @State private var cleanupDate = Date.now
    @State private var confirmCleanup = false

    var body: some View {
        let history = clipboard.history
        let kind: ClipboardKind? = if case let .kind(kind) = filter { kind } else { nil }
        let query = HistoryQuery(revision: clipboard.historyRevision, text: search, favoritesOnly: filter == .favorites, kind: kind)
        let results = query.immediateResults(in: history) ?? (searchResult?.query == query ? searchResult?.entries : nil)
        let entries = results ?? []
        let selected = entries.first { $0.id == selection }
        let favoriteCount = history.entries.filter(\.isFavorite).count

        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                TextField("搜索数据库", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
                    .accessibilityIdentifier("history-database-search")

                Picker("记录类型", selection: $filter) {
                    ForEach(Filter.options, id: \.self) { filter in Text(filter.title).tag(filter) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 118)

                Spacer(minLength: 8)

                Button("按日期清理…") {
                    cleanupDate = .now
                    showCleanup = true
                }
                .disabled(clipboard.history.entries.allSatisfy(\.isFavorite))
            }

            VSplitView {
                databaseTable(entries, searching: results == nil)
                    .frame(minHeight: 160, idealHeight: 265)
                details(selected)
                    .frame(minHeight: 85, idealHeight: 125)
            }

            if let message = clipboard.storageError {
                Label(message, systemImage: "externaldrive.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text(results == nil ? "正在搜索…" : "\(entries.count) 条结果 · 共 \(history.entries.count) 条 · \(favoriteCount) 条收藏")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("在 Finder 中显示") { revealFile() }
                    .disabled(!fileExists)
                    .help(clipboard.storageFileURL?.path ?? "历史文件尚未创建")
            }
            .font(.caption)
        }
        .padding(16)
        .sheet(isPresented: $showCleanup) { cleanupSheet }
        .task(id: query) {
            guard !Task.isCancelled else { return }
            if query.immediateResults(in: history) != nil {
                searchResult = nil
            } else if let result = await query.search(history), !Task.isCancelled {
                searchResult = result
            }
        }
    }

    private func databaseTable(_ entries: [ClipboardEntry], searching: Bool) -> some View {
        Table(entries, selection: $selection) {
            TableColumn("内容") { entry in
                let preview = entry.text.prefix(180).split(whereSeparator: \.isNewline).joined(separator: "  ")
                Text(preview).lineLimit(1)
            }
            .width(min: 135, ideal: 155)
            TableColumn("来源") { entry in
                if let source = entry.source {
                    HStack(spacing: 5) {
                        ClipboardSourceIcon(source: source, size: 16)
                        Text(source.label).lineLimit(1)
                    }
                    .help(source.caption)
                    .accessibilityLabel(source.caption)
                }
            }
            .width(min: 92, ideal: 110)
            TableColumn("类型") { entry in
                Text(entry.kind.title)
            }
            .width(58)
            TableColumn("复制时间") { entry in
                Text(entry.copiedAt, format: .dateTime.year().month().day().hour().minute())
                    .lineLimit(1)
                    .monospacedDigit()
            }
            .width(min: 122, ideal: 145)
            TableColumn("收藏") { entry in
                if entry.isFavorite {
                    Image(systemName: "star.fill").foregroundStyle(theme.accent(for: colorScheme))
                        .accessibilityLabel("已收藏")
                }
            }
            .width(48)
        }
        .overlay {
            if searching {
                ProgressView().controlSize(.small)
            } else if entries.isEmpty {
                Text(clipboard.history.entries.isEmpty ? "还没有历史记录" : "没有符合条件的记录")
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
        }
    }

    private func details(_ entry: ClipboardEntry?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("原文预览")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)

            if let entry {
                ClipboardPreview(entry: entry, clipboard: clipboard, showFormats: true)
                    .id(entry.id)
            } else {
                Text("选择一条记录查看完整内容")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 7))
    }

    private var cleanupSheet: some View {
        let count = clipboard.ordinaryCount(before: cleanupDate)

        return VStack(alignment: .leading, spacing: 14) {
            Text("按日期清理")
                .font(.headline)
            DatePicker("移除早于该日期的普通历史", selection: $cleanupDate,
                       in: ...Date.now, displayedComponents: [.date])
            Text("将移除 \(count) 条记录，收藏会保留。")
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if let message = clipboard.storageError {
                Label(message, systemImage: "externaldrive.badge.exclamationmark")
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("取消") { showCleanup = false }
                    .keyboardShortcut(.cancelAction)
                Button("移除…", role: .destructive) { confirmCleanup = true }
                    .disabled(count == 0)
            }
        }
        .padding(22)
        .frame(minWidth: 365)
        .alert("移除 \(count) 条历史记录？", isPresented: $confirmCleanup) {
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                if clipboard.removeOrdinary(before: cleanupDate) > 0 { showCleanup = false }
            }
        } message: {
            Text("符合条件的普通历史会从本机移除，此操作无法撤销。")
        }
    }

    private var fileExists: Bool {
        guard let file = clipboard.storageFileURL else { return false }
        return FileManager.default.fileExists(atPath: file.path)
    }

    private func revealFile() {
        guard let file = clipboard.storageFileURL, fileExists else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
}
