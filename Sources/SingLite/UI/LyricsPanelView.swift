import AppKit
import SingLiteCore
import SwiftUI
import UniformTypeIdentifiers

/// Apple Music-inspired synced lyrics teleprompter powered by LRCLIB + local .lrc / manual paste.
struct LyricsPanelView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var engine: VocalMonitorEngine
    @Bindable var lyrics: LyricsController

    @FocusState private var isSearchFocused: Bool
    @State private var showPasteSheet = false
    @State private var pasteTitle = ""
    @State private var pasteText = ""

    private var L: AppLanguage { engine.language }

    private var cardBackground: Color {
        colorScheme == .dark
            ? Color(nsColor: .controlBackgroundColor).opacity(0.72)
            : Color(nsColor: .controlBackgroundColor)
    }

    private var cardBorderColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.11)
            : Color.black.opacity(0.08)
    }

    private var activeIndex: Int? {
        guard lyrics.autoScrollEnabled else { return nil }
        return lyrics.activeDocument?.activeLineIndex(
            at: engine.timelineCurrentTime,
            offset: lyrics.timeOffsetSeconds
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar

            Divider()

            if let error = lyrics.errorMessage {
                HStack(spacing: 8) {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    if let webURL = lyrics.webSearchURL() {
                        Button(L.t("去网上搜", "Web Search")) {
                            NSWorkspace.shared.open(webURL)
                        }
                        .controlSize(.mini)
                    }
                    Button(L.t("从剪贴板载入", "Paste Clipboard")) {
                        _ = lyrics.pasteFromClipboard(defaultTitle: engine.backingTrackName ?? lyrics.searchQuery)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.orange.opacity(0.06))
                Divider()
            }

            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(cardBorderColor, lineWidth: 1)
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.06),
            radius: colorScheme == .dark ? 14 : 10,
            x: 0,
            y: 4
        )
        .onChange(of: isSearchFocused) { _, focused in
            engine.isTextInputFocused = focused || showPasteSheet
        }
        .onChange(of: showPasteSheet) { _, open in
            engine.isTextInputFocused = open || isSearchFocused
        }
        .sheet(isPresented: $showPasteSheet) {
            pasteLyricsSheet
        }
    }

    // MARK: - Top Search & Tools Bar

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.callout)
                .foregroundStyle(.secondary)

            TextField(L.t("搜索歌名或歌手（LRCLIB 同步歌词）…", "Search song or artist (LRCLIB synced lyrics)…"), text: $lyrics.searchQuery)
                .textFieldStyle(.plain)
                .font(.callout)
                .focused($isSearchFocused)
                .onSubmit {
                    isSearchFocused = false
                    lyrics.search()
                }

            if !lyrics.searchQuery.isEmpty {
                Button {
                    lyrics.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }

            if lyrics.isSearching {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button(L.t("搜索", "Search")) {
                    isSearchFocused = false
                    lyrics.search()
                }
                .controlSize(.small)
                .disabled(lyrics.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let trackName = engine.backingTrackName {
                Button(L.t("按伴奏搜", "Match Track")) {
                    isSearchFocused = false
                    lyrics.searchForBackingTrack(named: trackName)
                }
                .controlSize(.small)
                .help(L.t("根据当前伴奏文件名自动搜索歌词", "Search lyrics from backing track filename"))
            }

            Menu {
                Button {
                    _ = lyrics.pasteFromClipboard(defaultTitle: engine.backingTrackName ?? lyrics.searchQuery)
                } label: {
                    Label(L.t("从剪贴板一键载入", "Load from Clipboard"), systemImage: "doc.on.clipboard.fill")
                }

                Button {
                    openPasteSheet()
                } label: {
                    Label(L.t("手动编辑 / 粘贴歌词…", "Paste / Edit Lyrics…"), systemImage: "square.and.pencil")
                }

                Button {
                    importLRCFile()
                } label: {
                    Label(L.t("导入本地 .lrc 文件…", "Import .lrc File…"), systemImage: "doc.text")
                }

                if let webURL = lyrics.webSearchURL(for: lyrics.searchQuery.isEmpty ? engine.backingTrackName : nil) {
                    Divider()
                    Button {
                        NSWorkspace.shared.open(webURL)
                    } label: {
                        Label(L.t("在浏览器中搜索歌词", "Search Lyrics in Browser"), systemImage: "safari")
                    }
                }

                if lyrics.activeDocument != nil {
                    Divider()
                    Button(role: .destructive) {
                        lyrics.clearLyrics()
                    } label: {
                        Label(L.t("清空歌词", "Clear Lyrics"), systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.callout)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("更多歌词来源")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(colorScheme == .dark ? Color.white.opacity(0.03) : Color(nsColor: .windowBackgroundColor).opacity(0.65))
    }

    // MARK: - Main Content Area (Results List / Teleprompter / Empty State)

    @ViewBuilder
    private var contentArea: some View {
        if lyrics.showingResults && !lyrics.searchResults.isEmpty {
            resultsListView
        } else if let doc = lyrics.activeDocument {
            teleprompterView(doc: doc)
        } else {
            emptyStateView
        }
    }

    private var resultsListView: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L.t("找到 \(lyrics.searchResults.count) 个版本，点击加载", "\(lyrics.searchResults.count) results — click to load"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if lyrics.activeDocument != nil {
                    Button(L.t("返回当前歌词", "Back to Lyrics")) {
                        lyrics.showingResults = false
                    }
                    .controlSize(.mini)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(lyrics.searchResults) { track in
                        Button {
                            lyrics.selectResult(track)
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.displayTitle)
                                        .font(.callout.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if !track.displayArtist.isEmpty {
                                        Text(track.displayArtist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }

                                Spacer()

                                if let dur = track.duration, dur > 0 {
                                    Text(formatTime(dur))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                }

                                Text(track.hasSynced ? L.t("同步 LRC", "Synced") : L.t("纯文本", "Plain"))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(track.hasSynced ? .green : .secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule()
                                            .fill(track.hasSynced ? Color.green.opacity(0.14) : Color.primary.opacity(0.06))
                                    )
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider()
                            .padding(.leading, 14)
                    }
                }
            }
        }
    }

    private func teleprompterView(doc: LyricsDocument) -> some View {
        VStack(spacing: 0) {
            // Sub-header with song info & optional sync offset nudge
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Text(doc.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if !doc.artist.isEmpty {
                        Text("· \(doc.artist)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if doc.isSynced {
                    Toggle(isOn: $lyrics.autoScrollEnabled) {
                        Label(L.t("自动滚动", "Auto-Scroll"), systemImage: lyrics.autoScrollEnabled ? "arrow.up.and.down.text.horizontal" : "hand.draw")
                            .font(.caption2)
                    }
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .help(lyrics.autoScrollEnabled ? L.t("已开启同步自动滚动；点击关闭以自由手动翻看歌词", "Auto-scroll enabled; click to scroll freely") : L.t("已关闭自动滚动，可自由上下滚动歌词", "Manual scroll mode"))

                    if lyrics.autoScrollEnabled {
                        HStack(spacing: 4) {
                            Button("-0.5s") {
                                lyrics.nudgeOffset(by: -0.5)
                            }
                            .controlSize(.mini)
                            .help("歌词延后 0.5 秒")

                            Text(offsetLabel)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(abs(lyrics.timeOffsetSeconds) < 0.01 ? Color.secondary : Color.accentColor)
                                .frame(minWidth: 42)
                                .multilineTextAlignment(.center)
                                .onTapGesture(count: 2) {
                                    lyrics.resetOffset()
                                }
                                .help("双击归零歌词偏移")

                            Button("+0.5s") {
                                lyrics.nudgeOffset(by: 0.5)
                            }
                            .controlSize(.mini)
                            .help("歌词提前 0.5 秒")
                        }
                    }
                }

                if lyrics.searchResults.count > 1 {
                    Button(L.t("切换版本", "Versions")) {
                        lyrics.showingResults = true
                    }
                    .controlSize(.mini)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.02))

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(Array(doc.lines.enumerated()), id: \.element.id) { idx, line in
                            let isCurrent = (activeIndex == idx)
                            Text(line.text)
                                .font(.system(size: isCurrent ? 19 : 15, weight: isCurrent ? .bold : .medium))
                                .foregroundStyle(lineColor(idx: idx, active: activeIndex, isSynced: doc.isSynced))
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 18)
                                .padding(.vertical, isCurrent ? 4 : 1)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if let t = line.time, engine.hasAnyTrackContent, !engine.isRecording {
                                        engine.seekTimeline(to: max(t - lyrics.timeOffsetSeconds, 0))
                                    }
                                }
                                .id(line.id)
                                .animation(.easeOut(duration: 0.18), value: isCurrent)
                        }
                    }
                    .padding(.vertical, 24)
                }
                .onChange(of: activeIndex) { _, newIdx in
                    guard lyrics.autoScrollEnabled, let newIdx, newIdx < doc.lines.count else { return }
                    withAnimation(.easeInOut(duration: 0.28)) {
                        proxy.scrollTo(doc.lines[newIdx].id, anchor: .center)
                    }
                }
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 8) {
            Image(systemName: "text.quote")
                .font(.title2)
                .foregroundStyle(.quaternary)
            Text(L.t("搜索歌名获取 LRCLIB 同步歌词，唱到哪句自动高亮滚动", "Search any song for LRCLIB synced lyrics that follow your backing track"))
                .font(.callout)
                .foregroundStyle(.tertiary)
            if let trackName = engine.backingTrackName {
                let cleaned = LRCParser.cleanTrackQuery(from: trackName)
                Button(L.t("搜索「\(cleaned)」的歌词", "Search lyrics for \"\(cleaned)\"")) {
                    lyrics.searchForBackingTrack(named: trackName)
                }
                .controlSize(.small)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var pasteLyricsSheet: some View {
        VStack(spacing: 12) {
            HStack {
                Text(L.t("粘贴歌词或 LRC 文本", "Paste Lyrics or LRC"))
                    .font(.headline)
                Spacer()
            }

            TextField(L.t("歌名（可选）", "Song Title (optional)"), text: $pasteTitle)
                .textFieldStyle(.roundedBorder)

            TextEditor(text: $pasteText)
                .font(.callout)
                .frame(minHeight: 220)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                )

            HStack {
                Text(L.t("支持带 [00:12.34] 时间戳的 LRC，也支持纯文本歌词", "Supports timestamped [mm:ss.xx] LRC or plain lyrics"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L.t("取消", "Cancel")) {
                    showPasteSheet = false
                }
                .keyboardShortcut(.cancelAction)
                Button(L.t("载入歌词", "Load Lyrics")) {
                    lyrics.applyManualLyrics(title: pasteTitle, rawText: pasteText)
                    showPasteSheet = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 440, height: 350)
    }

    private func lineColor(idx: Int, active: Int?, isSynced: Bool) -> Color {
        guard isSynced, let active else {
            return .primary.opacity(0.85)
        }
        if idx == active { return .primary }
        if idx < active { return .secondary.opacity(0.45) }
        return .secondary.opacity(0.75)
    }

    private var offsetLabel: String {
        if abs(lyrics.timeOffsetSeconds) < 0.01 { return "0.0s" }
        let sign = lyrics.timeOffsetSeconds > 0 ? "+" : ""
        return "\(sign)\(String(format: "%.1f", lyrics.timeOffsetSeconds))s"
    }

    private func openPasteSheet() {
        pasteTitle = engine.backingTrackName ?? ""
        pasteText = ""
        showPasteSheet = true
    }

    private func importLRCFile() {
        let panel = NSOpenPanel()
        panel.title = "选择本地 LRC 或 TXT 歌词文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "lrc") ?? .plainText]

        if panel.runModal() == .OK, let url = panel.url {
            lyrics.importLRCFile(from: url)
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded(.down)), 0)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
