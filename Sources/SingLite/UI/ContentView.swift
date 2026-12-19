import AppKit
import SingLiteCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    private static let hasSeenWelcomeKey = "singlite.hasSeenWelcome"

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
    @State private var showWelcomeSheet = false

    private var L: AppLanguage { engine.language }

    var body: some View {
        VStack(spacing: 0) {
            if let errorMessage = engine.errorMessage {
                HStack(spacing: 8) {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                    Spacer()
                    if engine.permissionState == .denied {
                        Button(L.t("打开系统设置", "Open System Settings")) {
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
                .help(L.t("配置输入/输出设备、缓冲大小与语言", "Audio devices, buffer size & language"))
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Toggle(isOn: $showLyrics) {
                    Label(L.t("歌词", "Lyrics"), systemImage: "text.quote")
                }
                .help(L.t("显示或隐藏 LRCLIB 同步歌词提词器 (⌘L)", "Show or hide synced lyrics (⌘L)"))

                Button {
                    presentBackingTrackPicker()
                } label: {
                    Label(L.t("导入伴奏", "Import Backing"), systemImage: "music.note.list")
                }
                .help(L.t("导入本地伴奏轨 (⌘O)", "Import local backing track (⌘O)"))

                Button {
                    showExportSheet = true
                } label: {
                    Label(L.t("导出", "Export"), systemImage: "square.and.arrow.up")
                }
                .disabled(!engine.hasRecordedVocal || engine.isRecording || engine.isExporting)
                .help(L.t("导出成品 M4A / 无损 WAV / 仅人声轨 (⌘E)", "Export M4A, 24-bit WAV, or Vocal Stem (⌘E)"))

                Toggle(isOn: $isPinnedOnTop) {
                    Label(L.t("窗口置顶", "Pin Window"), systemImage: isPinnedOnTop ? "pin.fill" : "pin")
                }
                .help(L.t("窗口置顶", "Keep window on top"))

                Button {
                    showInspector.toggle()
                } label: {
                    Label(L.t("人声调音台", "Vocal Inspector"), systemImage: "sidebar.trailing")
                }
                .help(L.t("显示或隐藏右侧人声调音台", "Toggle right vocal inspector"))
            }
        }
        .background(WindowPinBridge(isPinnedOnTop: isPinnedOnTop))
        .onAppear {
            if !UserDefaults.standard.bool(forKey: Self.hasSeenWelcomeKey) {
                showWelcomeSheet = true
            }
        }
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
        .onReceive(NotificationCenter.default.publisher(for: .singLiteShowWelcome)) { _ in
            showWelcomeSheet = true
        }
        .onChange(of: showSavePresetPopover) { _, open in
            engine.isTextInputFocused = open
        }
        .sheet(isPresented: $showExportSheet) {
            exportOptionsSheet
        }
        .sheet(isPresented: $showWelcomeSheet) {
            WelcomeView(engine: engine) {
                UserDefaults.standard.set(true, forKey: Self.hasSeenWelcomeKey)
                showWelcomeSheet = false
            }
        }
    }

    // MARK: - Prominent Centered Monitor + Record Studio Dock

    private var centeredStudioDock: some View {
        VStack(spacing: 12) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)
                Text(statusPromptText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 14) {
                Button {
                    engine.toggleMonitoring()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: engine.isMonitoring ? "mic.fill" : "mic.slash")
                            .font(.system(size: 17, weight: .semibold))
                        Text(engine.isMonitoring ? L.t("监听中", "Monitoring") : L.t("开启监听", "Monitor"))
                            .font(.system(size: 15.5, weight: .semibold))
                    }
                    .frame(minWidth: 148, minHeight: 34)
                }
                .buttonStyle(.glassProminent)
                .tint(engine.isMonitoring ? .green : .accentColor)
                .controlSize(.extraLarge)
                .help(L.t("开启或停止低延迟实时监听 (M)", "Toggle low-latency vocal monitor (M)"))

                Button {
                    engine.toggleRecording()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: engine.isRecording ? "stop.fill" : "record.circle")
                            .font(.system(size: 17, weight: .semibold))
                        Text(
                            engine.isRecording
                                ? formatTime(engine.recordingDuration)
                                : (engine.hasRecordedVocal ? L.t("重录", "Re-record") : L.t("开始录歌", "Record"))
                        )
                        .font(.system(size: 15.5, weight: .semibold).monospacedDigit())
                    }
                    .frame(minWidth: 148, minHeight: 34)
                }
                .buttonStyle(.glassProminent)
                .tint(engine.isRecording ? .red : .orange)
                .controlSize(.extraLarge)
                .help(L.t("开始或停止贴唱录歌 (R)", "Start or stop recording (R)"))

                ControlGroup {
                    Button {
                        engine.seekTimeline(to: engine.hasActiveTrim ? engine.trimStartTime : 0)
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 24, height: 28)
                    }
                    .disabled(!engine.hasAnyTrackContent || engine.isRecording)
                    .help(L.t("回到开头 (Return)", "Rewind to start (Return)"))

                    Button {
                        engine.toggleTimelinePlayback()
                    } label: {
                        Image(systemName: engine.isPlayingTimeline ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 28, height: 28)
                    }
                    .disabled(!engine.hasAnyTrackContent || engine.isRecording)
                    .help(
                        engine.hasRecordedVocal
                            ? L.t("试听双轨混音 (Space)", "Play / pause mix review (Space)")
                            : L.t("播放伴奏 (Space)", "Play / pause backing track (Space)")
                    )
                }
                .controlSize(.large)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .glassEffect(.regular, in: .capsule)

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
            return L.t("正在贴唱录制 · 按 R 停止并进入回放", "Recording · Press R to stop and review")
        }
        if engine.isMonitoring {
            return engine.backingTrackName != nil
                ? L.t("跟唱模式 · 按空格播放伴奏（只唱不录） · 按 R 录歌", "Live Sing-Along · Space to play backing · R to record")
                : L.t("实时监听中 · 按 R 清唱录歌 · 按 M 关闭监听", "Live Monitoring · R to record · M to stop")
        }
        if engine.isPlayingTimeline {
            return L.t("回放试听中 · 可实时调左侧伴奏与人声比例 · 空格暂停", "Reviewing Mix · Adjust track sliders live · Space to pause")
        }
        if engine.hasRecordedVocal {
            return L.t("录音已完成 · 按空格回放试听 · 按 M 切回实时跟唱", "Take Ready · Space to review mix · M for live monitor")
        }
        return L.t("按 M 开启监听跟唱 · 按 R 开始录歌 · 空格播停", "M to Monitor · R to Record · Space to Play/Pause")
    }

    // MARK: - Native Audio Route & Language Popover

    private var audioRoutePopoverContent: some View {
        Form {
            Section(L.t("音频路由", "Audio Routing")) {
                Picker(L.t("输入设备", "Input"), selection: $engine.selectedInputUID) {
                    ForEach(engine.inputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }

                Picker(L.t("输出设备", "Output"), selection: $engine.selectedOutputUID) {
                    ForEach(engine.outputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }

                LabeledContent(L.t("缓冲大小", "Buffer Size")) {
                    Picker("", selection: $engine.bufferSize) {
                        ForEach(BufferSizeOption.allCases) { option in
                            Text(L.t("\(option.label) 帧", "\(option.label)")).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 190)
                }

                if let latency = engine.roundTripLatencyMs {
                    LabeledContent(L.t("硬件往返延迟", "Round-Trip Latency")) {
                        Text(String(format: "%.1f ms", latency))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(latencyColor(latency))
                    }
                }

                Toggle(L.t("贴唱延迟自动对齐", "Auto-Align Recording Latency"), isOn: $engine.autoAlignLatency)
                    .help(L.t("录制完成后自动按硬件往返延迟对齐人声与伴奏节奏", "Automatically aligns recorded vocals using reported hardware round-trip latency"))

                if let warning = routeWarning {
                    Label(warning.text, systemImage: warning.icon)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section(L.t("界面语言", "Language")) {
                Picker(L.t("语言", "Language"), selection: $engine.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.pickerLabel).tag(lang)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Section {
                Button(L.t("刷新音频设备", "Refresh Audio Devices")) {
                    engine.refreshDevices(initialLoad: false)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
        .frame(width: 350, height: 390)
    }

    // MARK: - Native Right-Side Vocal Inspector

    private var vocalInspector: some View {
        Form {
            Section(L.t("人声预设", "Vocal Preset")) {
                LabeledContent(L.t("当前预设", "Preset")) {
                    Menu(activePresetDisplayName) {
                        Section(L.t("内置预设", "Built-in")) {
                            ForEach(VocalPreset.allCases) { preset in
                                Button {
                                    engine.applyPreset(preset)
                                } label: {
                                    if engine.activeCustomPresetID == nil && engine.settings.preset == preset {
                                        Label(L.presetTitle(preset), systemImage: "checkmark")
                                    } else {
                                        Text(L.presetTitle(preset))
                                    }
                                }
                            }
                        }

                        if !engine.customPresets.isEmpty {
                            Section(L.t("我的预设", "My Presets")) {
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
                        newPresetName = activeCustomPreset?.name ?? L.t("我的声线", "My Vocal")
                        showSavePresetPopover = true
                    } label: {
                        Label(L.t("存为预设…", "Save Preset…"), systemImage: "plus.circle")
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
                            Label(L.t("删除", "Delete"), systemImage: "trash")
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section(L.t("电平与净化", "Levels & Cleanup")) {
                inspectorSlider(
                    title: L.t("人声音量", "Vocal Volume"),
                    valueText: L.formattedOutputVolume(engine.settings),
                    value: $engine.settings.outputVolume,
                    range: VocalSettings.minOutputVolume...VocalSettings.maxOutputVolume,
                    defaultValue: 1.0
                )

                inspectorSlider(
                    title: L.t("话筒增益", "Mic Gain"),
                    valueText: engine.settings.formattedGainDB,
                    value: $engine.settings.gainDB,
                    range: VocalSettings.minGainDB...VocalSettings.maxGainDB,
                    defaultValue: 0.0
                )

                inspectorSlider(
                    title: L.t("降噪", "Noise Reduction"),
                    valueText: engine.settings.formattedNoiseReductionPercent,
                    value: $engine.settings.noiseReduction,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().noiseReduction
                )

                inspectorSlider(
                    title: L.t("压缩", "Compressor"),
                    valueText: engine.settings.formattedCompressorPercent,
                    badgeText: engine.isMonitoring && engine.gainReductionDB >= 0.4
                        ? String(format: "-%.1f dB", engine.gainReductionDB)
                        : nil,
                    value: $engine.settings.compressorAmount,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().compressorAmount
                )

                inspectorSlider(
                    title: L.t("齿音消除", "De-Esser"),
                    valueText: engine.settings.formattedDeEssPercent,
                    value: $engine.settings.deEssAmount,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().deEssAmount
                )
            }

            Section(L.t("空间效果", "Space")) {
                inspectorSlider(
                    title: L.t("混响", "Reverb"),
                    valueText: engine.settings.formattedReverbPercent,
                    value: $engine.settings.reverbAmount,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().reverbAmount
                )

                inspectorSlider(
                    title: L.t("回声", "Echo"),
                    valueText: engine.settings.formattedEchoPercent,
                    value: $engine.settings.echoAmount,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().echoAmount
                )
            }

            Section {
                Button(L.t("恢复默认人声参数", "Reset to Defaults")) {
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
                    .help(L.t("双击恢复默认值", "Double-click to reset"))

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
        let outName = engine.selectedOutputDevice?.name ?? L.t("音频路由", "Audio")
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
            return (
                "antenna.radiowaves.left.and.right",
                L.t("蓝牙设备延迟较高，唱歌建议换有线耳机", "Bluetooth adds high latency; wired headphones recommended")
            )
        }
        if engine.selectedOutputDevice?.isBuiltInSpeaker == true {
            return (
                "headphones",
                L.t("当前为扬声器输出，建议戴耳机防啸叫", "Using speakers — wear headphones to prevent feedback")
            )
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
        panel.title = L.t("选择伴奏音频文件", "Choose Backing Track Audio")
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
        activeCustomPreset?.name ?? L.presetTitle(engine.settings.preset)
    }

    private var activePresetSubtitle: String {
        if activeCustomPreset != nil {
            return L.t(
                "自定义预设（基于 \(L.presetTitle(engine.settings.preset)) 声场）",
                "Custom preset (using \(L.presetTitle(engine.settings.preset)) space)"
            )
        }
        return L.presetSubtitle(engine.settings.preset)
    }

    private var savePresetPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L.t("保存为自定义预设", "Save Custom Preset"))
                .font(.headline)

            TextField(L.t("例如：我的 KTV 声线", "e.g. My KTV Vocal"), text: $newPresetName)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    commitSaveCustomPreset()
                }

            HStack {
                Spacer()
                Button(L.t("取消", "Cancel")) {
                    showSavePresetPopover = false
                }
                Button(L.t("保存", "Save")) {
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
                Section(L.t("导出设置", "Export Options")) {
                    Picker(L.t("音频格式", "Format"), selection: $exportFormat) {
                        ForEach(ExportAudioFormat.allCases) { fmt in
                            Text(L.exportFormatTitle(fmt)).tag(fmt)
                        }
                    }

                    Picker(L.t("导出内容", "Content"), selection: $exportContent) {
                        ForEach(ExportAudioContent.allCases) { content in
                            Text(L.exportContentTitle(content)).tag(content)
                        }
                    }
                    .disabled(engine.backingTrackName == nil)

                    Toggle(L.t("结尾 2 秒渐弱淡出", "2-Second Ending Fade-Out"), isOn: $exportFadeOutEnding)

                    Text(L.t(
                        "导出时会自动在头尾加入 15 ms 防爆音微淡入淡出；若设置了裁剪区间，仅导出选区内容。",
                        "Applies automatic 15 ms anti-click fades. If a trim range is set, only the selected range is exported."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button(L.t("取消", "Cancel")) {
                    showExportSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button(L.t("选择保存位置…", "Choose Location…")) {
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
        .frame(width: 420, height: 280)
    }

    private func presentExportPanel(
        format: ExportAudioFormat,
        content: ExportAudioContent,
        fadeOutEnding: Bool
    ) {
        let panel = NSSavePanel()
        panel.title = content == .vocalOnly ? L.t("导出纯人声轨", "Export Vocal Stem") : L.t("导出贴唱成品", "Export Mix")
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
    static let singLiteShowWelcome = Notification.Name("com.singlite.showWelcome")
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
