import AppKit
import SingLiteCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var engine: VocalMonitorEngine
    @State private var lyrics = LyricsController()
    @State private var isPinnedOnTop = false
    @State private var showInspector = true
    @State private var showLyrics = false
    @State private var showAudioRoutePopover = false
    @State private var showSavePresetPopover = false
    @State private var newPresetName = ""
    @State private var showExportSheet = false
    @State private var exportFormat: ExportAudioFormat = .m4a
    @State private var exportContent: ExportAudioContent = .fullMix
    @State private var exportFadeOutEnding = false

    var body: some View {
        VStack(spacing: 0) {
            if let errorMessage = engine.errorMessage {
                HStack(spacing: 8) {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                    Spacer()
                    if engine.permissionState == .denied {
                        Button("打开系统设置") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(.orange.opacity(0.10))
                Divider()
            }

            // Main Studio Canvas: Elevated 2-Track Workspace + Optional Synced Lyrics + Centered Console
            VStack(spacing: 18) {
                TwoTrackStudioView(
                    engine: engine,
                    onImportBacking: presentBackingTrackPicker
                )

                if showLyrics {
                    LyricsPanelView(engine: engine, lyrics: lyrics)
                        .frame(minHeight: 190, maxHeight: .infinity)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else {
                    Spacer(minLength: 8)
                }

                centeredStudioDock

                if !showLyrics {
                    Spacer(minLength: 8)
                }
            }
            .padding(20)
            .animation(.easeInOut(duration: 0.2), value: showLyrics)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .inspector(isPresented: $showInspector) {
            vocalInspector
                .inspectorColumnWidth(min: 280, ideal: 310, max: 360)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    showAudioRoutePopover.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: routeWarning != nil ? "exclamationmark.triangle.fill" : "headphones")
                            .foregroundStyle(routeWarning != nil ? Color.orange : .primary)
                        Text(compactRouteLabel)
                            .font(.callout)
                            .lineLimit(1)
                    }
                }
                .popover(isPresented: $showAudioRoutePopover, arrowEdge: .bottom) {
                    audioRoutePopoverContent
                }
                .help("配置输入/输出设备、缓冲大小与延迟对齐")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Toggle(isOn: $showLyrics) {
                    Label("歌词", systemImage: "text.quote")
                }
                .help("显示或隐藏 LRCLIB 同步歌词提词器 (⌘L)")

                Button {
                    presentBackingTrackPicker()
                } label: {
                    Label("导入伴奏", systemImage: "music.note.list")
                }
                .help("导入本地伴奏轨 (⌘O)")

                Button {
                    showExportSheet = true
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .disabled(!engine.hasRecordedVocal || engine.isRecording || engine.isExporting)
                .help("导出成品 M4A / 无损 WAV / 仅人声轨 (⌘E)")

                Toggle(isOn: $isPinnedOnTop) {
                    Label("窗口置顶", systemImage: isPinnedOnTop ? "pin.fill" : "pin")
                }
                .help("窗口置顶")

                Button {
                    showInspector.toggle()
                } label: {
                    Label("人声调音台", systemImage: "sidebar.trailing")
                }
                .help("显示或隐藏右侧人声调音台")
            }
        }
        .background(WindowPinBridge(isPinnedOnTop: isPinnedOnTop))
        .onReceive(NotificationCenter.default.publisher(for: .singLiteImportBacking)) { _ in
            presentBackingTrackPicker()
        }
        .onReceive(NotificationCenter.default.publisher(for: .singLiteExportMix)) { _ in
            guard engine.hasRecordedVocal, !engine.isRecording, !engine.isExporting else { return }
            showExportSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .singLiteToggleLyrics)) { _ in
            showLyrics.toggle()
        }
        .onChange(of: showSavePresetPopover) { _, open in
            engine.isTextInputFocused = open
        }
        .sheet(isPresented: $showExportSheet) {
            exportOptionsSheet
        }
    }

    // MARK: - Prominent Centered Monitor + Record Studio Dock

    private var centeredStudioDock: some View {
        VStack(spacing: 12) {
            // Understated live status line above the dock
            HStack(spacing: 6) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)
                Text(statusPromptText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 14) {
                // Big Primary Monitor Toggle
                Button {
                    engine.toggleMonitoring()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: engine.isMonitoring ? "mic.fill" : "mic.slash")
                            .font(.system(size: 17, weight: .semibold))
                        Text(engine.isMonitoring ? "监听中" : "开启监听")
                            .font(.system(size: 15.5, weight: .semibold))
                    }
                    .frame(minWidth: 148, minHeight: 34)
                }
                .buttonStyle(.glassProminent)
                .tint(engine.isMonitoring ? .green : .accentColor)
                .controlSize(.extraLarge)
                .help("开启或停止低延迟实时监听 (M)")

                // Big Primary Record Toggle
                Button {
                    engine.toggleRecording()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: engine.isRecording ? "stop.fill" : "record.circle")
                            .font(.system(size: 17, weight: .semibold))
                        Text(engine.isRecording ? formatTime(engine.recordingDuration) : (engine.hasRecordedVocal ? "重录" : "开始录歌"))
                            .font(.system(size: 15.5, weight: .semibold).monospacedDigit())
                    }
                    .frame(minWidth: 148, minHeight: 34)
                }
                .buttonStyle(.glassProminent)
                .tint(engine.isRecording ? .red : .orange)
                .controlSize(.extraLarge)
                .help("开始或停止贴唱录歌 (R)")

                // Playback Transport beside Monitor & Record
                ControlGroup {
                    Button {
                        engine.seekTimeline(to: engine.hasActiveTrim ? engine.trimStartTime : 0)
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 24, height: 28)
                    }
                    .disabled(!engine.hasAnyTrackContent || engine.isRecording)
                    .help("回到开头 (Return)")

                    Button {
                        engine.toggleTimelinePlayback()
                    } label: {
                        Image(systemName: engine.isPlayingTimeline ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 28, height: 28)
                    }
                    .disabled(!engine.hasAnyTrackContent || engine.isRecording)
                    .help(engine.hasRecordedVocal ? "试听双轨混音 (Space)" : "播放伴奏 (Space)")
                }
                .controlSize(.large)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .glassEffect(.regular, in: .capsule)

            // Centered subtle live mic input level bar
            VStack(spacing: 6) {
                ProgressView(value: engine.isMonitoring ? engine.inputLevel : 0, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(engine.inputLevel > 0.85 ? .orange : .green)
                    .animation(.linear(duration: 0.05), value: engine.inputLevel)
                    .frame(maxWidth: 360)

                if let warning = routeWarning {
                    Button {
                        showAudioRoutePopover = true
                    } label: {
                        Label(warning.text, systemImage: warning.icon)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var statusDotColor: Color {
        if engine.isRecording { return .red }
        if engine.isMonitoring { return .green }
        if engine.isPlayingTimeline { return .blue }
        return .secondary.opacity(0.4)
    }

    private var statusPromptText: String {
        if engine.isRecording {
            return "正在贴唱录制 · 按 R 停止并进入回放"
        }
        if engine.isMonitoring {
            return engine.backingTrackName != nil
                ? "跟唱模式 · 按空格播放伴奏（只唱不录） · 按 R 录歌"
                : "实时监听中 · 按 R 清唱录歌 · 按 M 关闭监听"
        }
        if engine.isPlayingTimeline {
            return "回放试听中 · 可实时调左侧伴奏与人声比例 · 空格暂停"
        }
        if engine.hasRecordedVocal {
            return "录音已完成 · 按空格回放试听 · 按 M 切回实时跟唱"
        }
        return "按 M 开启监听跟唱 · 按 R 开始录歌 · 空格播停"
    }

    // MARK: - Native Audio Route Popover (Moved Off Main Canvas)

    private var audioRoutePopoverContent: some View {
        Form {
            Section("音频路由") {
                Picker("输入设备", selection: $engine.selectedInputUID) {
                    ForEach(engine.inputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }

                Picker("输出设备", selection: $engine.selectedOutputUID) {
                    ForEach(engine.outputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }

                LabeledContent("缓冲大小") {
                    Picker("缓冲大小", selection: $engine.bufferSize) {
                        ForEach(BufferSizeOption.allCases) { option in
                            Text("\(option.label) 帧").tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 190)
                }

                if let latency = engine.roundTripLatencyMs {
                    LabeledContent("硬件往返延迟") {
                        Text(String(format: "%.1f ms", latency))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(latencyColor(latency))
                    }
                }

                Toggle("贴唱延迟自动对齐", isOn: $engine.autoAlignLatency)
                    .help("录制完成后自动按硬件往返延迟对齐人声与伴奏节奏")

                if let warning = routeWarning {
                    Label(warning.text, systemImage: warning.icon)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Button("刷新音频设备") {
                    engine.refreshDevices(initialLoad: false)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
        .frame(width: 340, height: 310)
    }

    // MARK: - Native Right-Side Vocal Inspector

    private var vocalInspector: some View {
        Form {
            Section("人声预设") {
                LabeledContent("当前预设") {
                    Menu(activePresetDisplayName) {
                        Section("内置预设") {
                            ForEach(VocalPreset.allCases) { preset in
                                Button {
                                    engine.applyPreset(preset)
                                } label: {
                                    if engine.activeCustomPresetID == nil && engine.settings.preset == preset {
                                        Label(preset.title, systemImage: "checkmark")
                                    } else {
                                        Text(preset.title)
                                    }
                                }
                            }
                        }

                        if !engine.customPresets.isEmpty {
                            Section("我的预设") {
                                ForEach(engine.customPresets) { custom in
                                    Button {
                                        engine.applyCustomPreset(custom)
                                    } label: {
                                        if engine.activeCustomPresetID == custom.id {
                                            Label(custom.name, systemImage: "checkmark")
                                        } else {
                                            Text(custom.name)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                Text(activePresetSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Button {
                        newPresetName = activeCustomPreset?.name ?? "我的声线"
                        showSavePresetPopover = true
                    } label: {
                        Label("存为预设…", systemImage: "plus.circle")
                    }
                    .controlSize(.small)
                    .popover(isPresented: $showSavePresetPopover, arrowEdge: .bottom) {
                        savePresetPopoverContent
                    }

                    Spacer()

                    if let custom = activeCustomPreset {
                        Button(role: .destructive) {
                            engine.deleteCustomPreset(id: custom.id)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("电平与净化") {
                inspectorSlider(
                    title: "人声音量",
                    valueText: engine.settings.formattedOutputVolume,
                    value: $engine.settings.outputVolume,
                    range: VocalSettings.minOutputVolume...VocalSettings.maxOutputVolume,
                    defaultValue: 1.0
                )

                inspectorSlider(
                    title: "话筒增益",
                    valueText: engine.settings.formattedGainDB,
                    value: $engine.settings.gainDB,
                    range: VocalSettings.minGainDB...VocalSettings.maxGainDB,
                    defaultValue: 0.0
                )

                inspectorSlider(
                    title: "降噪",
                    valueText: engine.settings.formattedNoiseReductionPercent,
                    value: $engine.settings.noiseReduction,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().noiseReduction
                )

                inspectorSlider(
                    title: "压缩",
                    valueText: engine.settings.formattedCompressorPercent,
                    badgeText: engine.isMonitoring && engine.gainReductionDB >= 0.4
                        ? String(format: "-%.1f dB", engine.gainReductionDB)
                        : nil,
                    value: $engine.settings.compressorAmount,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().compressorAmount
                )

                inspectorSlider(
                    title: "齿音消除",
                    valueText: engine.settings.formattedDeEssPercent,
                    value: $engine.settings.deEssAmount,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().deEssAmount
                )
            }

            Section("空间效果") {
                inspectorSlider(
                    title: "混响",
                    valueText: engine.settings.formattedReverbPercent,
                    value: $engine.settings.reverbAmount,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().reverbAmount
                )

                inspectorSlider(
                    title: "回声",
                    valueText: engine.settings.formattedEchoPercent,
                    value: $engine.settings.echoAmount,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().echoAmount
                )
            }

            Section {
                Button("恢复默认人声参数") {
                    engine.resetToDefaults()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
    }

    private func inspectorSlider(
        title: String,
        valueText: String,
        badgeText: String? = nil,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        defaultValue: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .onTapGesture(count: 2) {
                        value.wrappedValue = defaultValue
                    }
                    .help("双击恢复默认值")

                Spacer()

                if let badgeText {
                    Text(badgeText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.orange)
                }

                Text(valueText)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Slider(value: value, in: range)
                .controlSize(.small)
        }
        .padding(.vertical, 1)
    }

    private var compactRouteLabel: String {
        let outName = engine.selectedOutputDevice?.name ?? "音频路由"
        if let latency = engine.roundTripLatencyMs {
            return "\(outName) · \(String(format: "%.1f ms", latency))"
        }
        return outName
    }

    private func latencyColor(_ ms: Double) -> Color {
        if ms <= 10.0 { return .green }
        if ms <= 20.0 { return .primary }
        return .orange
    }

    private var routeWarning: (icon: String, text: String)? {
        if engine.selectedOutputDevice?.isBluetooth == true {
            return ("antenna.radiowaves.left.and.right", "蓝牙设备延迟较高，唱歌建议换有线耳机")
        }
        if engine.selectedOutputDevice?.isBuiltInSpeaker == true {
            return ("headphones", "当前为扬声器输出，建议戴耳机防啸叫")
        }
        return nil
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded(.down)), 0)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private func presentBackingTrackPicker() {
        let panel = NSOpenPanel()
        panel.title = "选择伴奏音频文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio, .mp3, .wav, .mpeg4Audio, .aiff]

        if panel.runModal() == .OK, let url = panel.url {
            Task {
                await engine.importBackingTrack(from: url)
            }
        }
    }

    private var activeCustomPreset: CustomVocalPreset? {
        guard let id = engine.activeCustomPresetID else { return nil }
        return engine.customPresets.first { $0.id == id }
    }

    private var activePresetDisplayName: String {
        activeCustomPreset?.name ?? engine.settings.preset.title
    }

    private var activePresetSubtitle: String {
        if activeCustomPreset != nil {
            return "已保存的自定义人声预设（基于 \(engine.settings.preset.title) 声场）"
        }
        return engine.settings.preset.subtitle
    }

    private var savePresetPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("保存为自定义预设")
                .font(.headline)

            TextField("例如：我的 KTV 声线", text: $newPresetName)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    commitSaveCustomPreset()
                }

            HStack {
                Spacer()
                Button("取消") {
                    showSavePresetPopover = false
                }
                Button("保存") {
                    commitSaveCustomPreset()
                }
                .buttonStyle(.borderedProminent)
                .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 240)
    }

    private func commitSaveCustomPreset() {
        let trimmed = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        engine.saveCurrentAsCustomPreset(name: trimmed)
        showSavePresetPopover = false
    }

    private var exportOptionsSheet: some View {
        VStack(spacing: 0) {
            Form {
                Section("导出设置") {
                    Picker("音频格式", selection: $exportFormat) {
                        ForEach(ExportAudioFormat.allCases) { fmt in
                            Text(fmt.title).tag(fmt)
                        }
                    }

                    Picker("导出内容", selection: $exportContent) {
                        ForEach(ExportAudioContent.allCases) { content in
                            Text(content.title).tag(content)
                        }
                    }
                    .disabled(engine.backingTrackName == nil)

                    Toggle("结尾 2 秒渐弱淡出", isOn: $exportFadeOutEnding)

                    Text("导出时会自动在头尾加入 15 ms 防爆音微淡入淡出；若设置了裁剪区间，仅导出选区内容。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("取消") {
                    showExportSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button("选择保存位置…") {
                    showExportSheet = false
                    presentExportPanel(
                        format: exportFormat,
                        content: engine.backingTrackName == nil ? .vocalOnly : exportContent,
                        fadeOutEnding: exportFadeOutEnding
                    )
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 400, height: 270)
    }

    private func presentExportPanel(
        format: ExportAudioFormat,
        content: ExportAudioContent,
        fadeOutEnding: Bool
    ) {
        let panel = NSSavePanel()
        panel.title = content == .vocalOnly ? "导出纯人声轨" : "导出贴唱成品"
        panel.nameFieldStringValue = engine.suggestedExportFileName(format: format, content: content)
        panel.allowedContentTypes = format == .wav ? [.wav] : [.mpeg4Audio]

        if let musicDir = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first {
            let folder = musicDir.appendingPathComponent("SingLite Recordings", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            panel.directoryURL = folder
        }

        if panel.runModal() == .OK, let url = panel.url {
            Task {
                await engine.exportFinalMix(
                    to: url,
                    format: format,
                    content: content,
                    fadeOutEnding: fadeOutEnding
                )
            }
        }
    }
}

extension Notification.Name {
    static let singLiteImportBacking = Notification.Name("com.singlite.importBacking")
    static let singLiteExportMix = Notification.Name("com.singlite.exportMix")
    static let singLiteToggleLyrics = Notification.Name("com.singlite.toggleLyrics")
}

private struct WindowPinBridge: NSViewRepresentable {
    let isPinnedOnTop: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        Task { @MainActor in
            apply(to: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        Task { @MainActor in
            apply(to: nsView.window)
        }
    }

    @MainActor
    private func apply(to window: NSWindow?) {
        guard let window else { return }
        window.level = isPinnedOnTop ? .floating : .normal
        window.collectionBehavior = isPinnedOnTop
            ? [.canJoinAllSpaces, .fullScreenAuxiliary]
            : [.managed]
    }
}
