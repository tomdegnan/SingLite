import AppKit
import SingLiteCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    private static let hasSeenWelcomeKey = "singlite.hasSeenWelcome"

    @Environment(\.colorScheme) private var colorScheme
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

    private var mintAccent: Color {
        colorScheme == .dark
            ? Color(red: 0.14, green: 0.82, blue: 0.59)
            : Color(red: 0.05, green: 0.64, blue: 0.45)
    }

    private var canvasBackground: some ShapeStyle {
        if colorScheme == .dark {
            return AnyShapeStyle(
                LinearGradient(
                    colors: [
                        Color(white: 0.085),
                        Color(white: 0.065)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        } else {
            return AnyShapeStyle(
                LinearGradient(
                    colors: [
                        Color(nsColor: .windowBackgroundColor),
                        Color(nsColor: .underPageBackgroundColor).opacity(0.35)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
    }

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

            VStack(spacing: 14) {
                GeometryReader { stageProxy in
                    let spacing: CGFloat = 12
                    let fullH = max(stageProxy.size.height, 270)
                    let timelineH = showLyrics
                        ? min(max(round((fullH - spacing) * 0.54), 264), 420)
                        : fullH
                    let lyricsH = max(fullH - spacing - timelineH, 160)

                    VStack(spacing: spacing) {
                        TwoTrackStudioView(
                            engine: engine,
                            onImportBacking: presentBackingTrackPicker
                        )
                        .frame(height: timelineH)

                        if showLyrics {
                            LyricsPanelView(engine: engine, lyrics: lyrics)
                                .frame(height: lyricsH)
                                .transition(.opacity.combined(with: .move(edge: .bottom)))
                        }
                    }
                }
                .frame(minHeight: showLyrics ? 440 : 270, maxHeight: .infinity)

                centeredStudioDock
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 14)
            .animation(.easeOut(duration: 0.2), value: showLyrics)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(canvasBackground)
        .inspector(isPresented: $showInspector) {
            vocalInspector
                .inspectorColumnWidth(min: 286, ideal: 316, max: 364)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    showAudioRoutePopover.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(routeDotColor)
                            .frame(width: 6.5, height: 6.5)

                        Image(systemName: routeWarning != nil ? "exclamationmark.triangle.fill" : "headphones")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(routeWarning != nil ? Color.orange : .primary)

                        Text(compactRouteLabel)
                            .font(.system(size: 12.5, weight: .medium, design: .rounded).monospacedDigit())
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
        .background(WindowPinBridge(isPinnedOnTop: isPinnedOnTop, engine: engine))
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
        .onChange(of: engine.backingTrackName) { _, newName in
            if let newName, !newName.isEmpty {
                lyrics.autoMatchForBackingTrack(named: newName, duration: engine.backingDuration)
            }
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
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 6.5, height: 6.5)
                    .shadow(color: statusDotColor.opacity(0.55), radius: 3)
                Text(statusPromptText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.035) : Color.black.opacity(0.03))
            )

            HStack(spacing: 14) {
                Button {
                    engine.toggleMonitoring()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: engine.isMonitoring ? "mic.fill" : "mic.slash")
                            .font(.system(size: 16.5, weight: .semibold))
                        Text(engine.isMonitoring ? L.t("监听中", "Monitoring") : L.t("开启监听", "Monitor"))
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .frame(minWidth: 146, minHeight: 34)
                }
                .buttonStyle(.glassProminent)
                .tint(engine.isMonitoring ? mintAccent : .accentColor)
                .controlSize(.extraLarge)
                .help(L.t("开启或停止低延迟实时监听 (M)", "Toggle low-latency vocal monitor (M)"))

                Button {
                    engine.toggleRecording()
                } label: {
                    HStack(spacing: 10) {
                        Image(
                            systemName: engine.recordingCountdown != nil
                                ? "timer"
                                : (engine.isRecording ? "stop.fill" : "record.circle")
                        )
                        .font(.system(size: 16.5, weight: .semibold))

                        Text(recordButtonLabel)
                            .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                    }
                    .frame(minWidth: 146, minHeight: 34)
                }
                .buttonStyle(.glassProminent)
                .tint((engine.isRecording || engine.recordingCountdown != nil) ? .red : .orange)
                .controlSize(.extraLarge)
                .help(L.t("开始或停止贴唱录歌 (R)", "Start or stop recording (R)"))

                Toggle(isOn: $engine.countdownEnabled) {
                    HStack(spacing: 3.5) {
                        Image(systemName: "timer")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("3s")
                            .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                    }
                    .padding(.horizontal, 3)
                    .frame(height: 26)
                }
                .toggleStyle(.button)
                .tint(.orange)
                .disabled(engine.isRecording)
                .help(L.t("录歌前 3 秒预备倒计时（先开耳返，倒数 3·2·1 后开录）", "3-second pre-record countdown (enables monitor first, then starts recording)"))

                ControlGroup {
                    Button {
                        engine.seekTimeline(to: engine.hasActiveTrim ? engine.trimStartTime : 0)
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.system(size: 14.5, weight: .semibold))
                            .frame(width: 24, height: 28)
                    }
                    .disabled(!engine.hasAnyTrackContent || engine.isRecording)
                    .help(L.t("回到开头 (Return)", "Rewind to start (Return)"))

                    Button {
                        engine.toggleTimelinePlayback()
                    } label: {
                        Image(systemName: engine.isPlayingTimeline ? "pause.fill" : "play.fill")
                            .font(.system(size: 14.5, weight: .semibold))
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
            .padding(.vertical, 12)
            .glassEffect(.regular, in: .capsule)

            VStack(spacing: 5) {
                studioInputMeterBar
                    .frame(width: 296, height: 12)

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

    private var studioInputMeterBar: some View {
        let level = engine.isMonitoring ? min(max(engine.inputLevel, 0), 1) : 0

        return HStack(spacing: 7) {
            Image(systemName: "waveform")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(engine.isMonitoring ? mintAccent : .secondary.opacity(0.4))

            GeometryReader { proxy in
                let fullW = max(proxy.size.width, 1)
                let activeW = fullW * CGFloat(level)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08))

                    if activeW > 1 {
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: level > 0.85
                                        ? [mintAccent, .orange, .red]
                                        : [mintAccent.opacity(0.85), mintAccent],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(activeW, 5))
                    }
                }
            }
            .frame(height: 5)
            .animation(.linear(duration: 0.05), value: level)
        }
    }

    private var recordButtonLabel: String {
        if let sec = engine.recordingCountdown {
            return L.t("准备 \(sec)…", "Ready \(sec)…")
        }
        if engine.isRecording {
            return formatTime(engine.recordingDuration)
        }
        return engine.hasRecordedVocal ? L.t("重录", "Re-record") : L.t("开始录歌", "Record")
    }

    private var statusDotColor: Color {
        if engine.isRecording || engine.recordingCountdown != nil { return .red }
        if engine.isMonitoring { return mintAccent }
        if engine.isPlayingTimeline { return .blue }
        return .secondary.opacity(0.4)
    }

    private var routeDotColor: Color {
        if routeWarning != nil { return .orange }
        guard let ms = engine.roundTripLatencyMs else { return .secondary.opacity(0.5) }
        if ms <= 10.0 { return mintAccent }
        if ms <= 20.0 { return .blue }
        return .orange
    }

    private var statusPromptText: String {
        if let sec = engine.recordingCountdown {
            return L.t("预备倒计时 \(sec) 秒（耳返已开） · 按 R 或 Esc 取消", "Starting in \(sec)s (Monitor active) · Press R or Esc to cancel")
        }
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

    // MARK: - Refined Right-Side Vocal Inspector

    private var vocalInspector: some View {
        Form {
            Section(L.t("人声风格预设", "Vocal Style")) {
                LabeledContent {
                    Menu {
                        Section(L.t("内置声学链", "Studio Chains")) {
                            ForEach(VocalPreset.allCases) { preset in
                                Button {
                                    engine.applyPreset(preset)
                                } label: {
                                    if engine.activeCustomPresetID == nil && engine.settings.preset == preset {
                                        Label(L.presetTitle(preset), systemImage: "checkmark")
                                    } else {
                                        Label(L.presetTitle(preset), systemImage: preset.symbolName)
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
                                            Label(custom.name, systemImage: "person.wave.2")
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(activePresetDisplayName)
                                .fontWeight(.semibold)
                            if activeCustomPreset == nil && engine.settings.preset == .brat {
                                Text("brat")
                                    .font(.system(size: 9.5, weight: .black, design: .rounded))
                                    .foregroundStyle(Color.black)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1)
                                    .background(Color(red: 0.54, green: 0.81, blue: 0.0), in: Capsule())
                            } else if activeCustomPreset == nil && (engine.settings.preset == .modernPop || engine.settings.preset == .airyDoubler) {
                                Text("STUDIO")
                                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(mintAccent)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(mintAccent.opacity(0.16), in: Capsule())
                            }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: engine.settings.preset.symbolName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(mintAccent)
                        Text(L.t("当前预设", "Preset"))
                    }
                }

                Text(activePresetSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button {
                        newPresetName = activeCustomPreset?.name ?? L.t("我的声线", "My Vocal")
                        showSavePresetPopover = true
                    } label: {
                        Label(L.t("存为预设…", "Save…"), systemImage: "plus.circle")
                    }
                    .controlSize(.small)
                    .popover(isPresented: $showSavePresetPopover, arrowEdge: .bottom) {
                        savePresetPopoverContent
                    }

                    if let custom = activeCustomPreset {
                        Button(role: .destructive) {
                            engine.deleteCustomPreset(id: custom.id)
                        } label: {
                            Label(L.t("删除", "Delete"), systemImage: "trash")
                        }
                        .controlSize(.small)
                    }

                    Spacer()

                    Button {
                        engine.resetToDefaults()
                    } label: {
                        Label(L.t("恢复默认", "Reset"), systemImage: "arrow.counterclockwise")
                    }
                    .controlSize(.small)
                    .help(L.t("恢复当前预设默认参数 (⌥⌘0)", "Reset current vocal parameters to default (⌥⌘0)"))
                }
            }

            Section(L.t("电平与人声净化", "Levels & Cleanup")) {
                inspectorSlider(
                    title: L.t("人声音量", "Vocal Volume"),
                    icon: "speaker.wave.2",
                    valueText: L.formattedOutputVolume(engine.settings),
                    value: $engine.settings.outputVolume,
                    range: VocalSettings.minOutputVolume...VocalSettings.maxOutputVolume,
                    defaultValue: 1.0
                )

                inspectorSlider(
                    title: L.t("话筒增益", "Mic Gain"),
                    icon: "mic",
                    valueText: engine.settings.formattedGainDB,
                    value: $engine.settings.gainDB,
                    range: VocalSettings.minGainDB...VocalSettings.maxGainDB,
                    defaultValue: 0.0
                )

                inspectorSlider(
                    title: L.t("环境降噪", "Noise Gate"),
                    icon: "waveform.badge.minus",
                    valueText: engine.settings.formattedNoiseReductionPercent,
                    value: $engine.settings.noiseReduction,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().noiseReduction
                )

                inspectorSlider(
                    title: L.t("动态压缩", "Compressor"),
                    icon: "arrow.down.right.and.arrow.up.left",
                    valueText: engine.settings.formattedCompressorPercent,
                    badgeText: engine.isMonitoring && engine.gainReductionDB >= 0.4
                        ? String(format: "-%.1f dB", engine.gainReductionDB)
                        : nil,
                    value: $engine.settings.compressorAmount,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().compressorAmount
                )

                inspectorSlider(
                    title: L.t("齿音柔化", "De-Esser"),
                    icon: "waveform.path",
                    valueText: engine.settings.formattedDeEssPercent,
                    value: $engine.settings.deEssAmount,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().deEssAmount
                )
            }

            Section {
                inspectorSlider(
                    title: L.t("空间混响", "Reverb"),
                    icon: "sparkles",
                    valueText: engine.settings.formattedReverbPercent,
                    value: $engine.settings.reverbAmount,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().reverbAmount,
                    tint: mintAccent
                )

                inspectorSlider(
                    title: (engine.settings.preset == .airyDoubler || engine.settings.preset == .brat)
                        ? L.t("双轨微宽 / 尾音", "Doubler & Slap")
                        : L.t("立体声延迟", "Stereo Delay"),
                    icon: (engine.settings.preset == .airyDoubler || engine.settings.preset == .brat) ? "person.2.wave.2" : "repeat",
                    valueText: engine.settings.formattedEchoPercent,
                    value: $engine.settings.echoAmount,
                    range: 0.0...1.0,
                    defaultValue: engine.settings.preset.defaultSettings().echoAmount,
                    tint: mintAccent
                )

                Toggle(isOn: $engine.vocalPocketEnabled) {
                    HStack(spacing: 6) {
                        Image(systemName: "person.wave.2.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(engine.vocalPocketEnabled ? mintAccent : .secondary)
                            .frame(width: 14)
                        Text(L.t("伴奏智能让位", "Smart Vocal Pocket"))
                            .font(.system(size: 13, weight: .medium))
                    }
                }
                .tint(mintAccent)
                .help(L.t("开口唱时自动将伴奏中频轻微柔化约 1.5 dB，让人声更自然地嵌进伴奏", "Gently carves ~1.5 dB of midrange space in the backing track while you sing"))
            } header: {
                Text(L.t("空间氛围（精细监听范围）", "Space & Ambience"))
            } footer: {
                Text(L.t("双击任意参数名称可快速恢复该预设的推荐值。", "Double-click any parameter title to reset to its recommended value."))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .formStyle(.grouped)
    }

    private func inspectorSlider(
        title: String,
        icon: String,
        valueText: String,
        badgeText: String? = nil,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        defaultValue: Double,
        tint: Color? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 14)

                Text(title)
                    .font(.system(size: 13, weight: .medium))

                Spacer()

                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }

                Text(valueText)
                    .font(.system(size: 12.5, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 42, alignment: .trailing)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                value.wrappedValue = defaultValue
            }
            .help(L.t("双击恢复默认值", "Double-click to reset"))

            if let tint {
                Slider(value: value, in: range)
                    .controlSize(.small)
                    .tint(tint)
            } else {
                Slider(value: value, in: range)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 1.5)
    }

    private var compactRouteLabel: String {
        let outName = engine.selectedOutputDevice?.name ?? L.t("音频路由", "Audio")
        if let latency = engine.roundTripLatencyMs {
            return "\(outName) · \(String(format: "%.1f ms", latency))"
        }
        return outName
    }

    private func latencyColor(_ ms: Double) -> Color {
        if ms <= 10.0 { return mintAccent }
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
                "自定义预设（基于 \(L.presetTitle(engine.settings.preset)) 声学链）",
                "Custom preset (using \(L.presetTitle(engine.settings.preset)) chain)"
            )
        }
        return L.presetSubtitle(engine.settings.preset)
    }

    private var savePresetPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L.t("保存为自定义预设", "Save Custom Preset"))
                .font(.headline)

            TextField(L.t("例如：我的棚录声线", "e.g. My Studio Vocal"), text: $newPresetName)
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
                        "导出时会自动完成流媒体响度优化、防爆音限幅与头尾 15 ms 微淡入淡出；若有裁剪选区仅导出选区。",
                        "Automatically applies streaming loudness optimization, true-peak limiting, and 15 ms anti-click fades."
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
    let engine: VocalMonitorEngine

    final class Coordinator: NSObject {
        var engine: VocalMonitorEngine
        weak var hookedCloseButton: NSButton?
        weak var originalTarget: AnyObject?
        var originalAction: Selector?

        init(engine: VocalMonitorEngine) {
            self.engine = engine
        }

        @MainActor
        @objc func handleCloseButton(_ sender: NSButton) {
            if let delegate = NSApp.delegate as? SingLiteAppDelegate {
                guard delegate.confirmDiscardUnexportedRecordingIfNeeded(engine: engine) else {
                    return
                }
            }
            if let action = originalAction {
                NSApp.sendAction(action, to: originalTarget, from: sender)
            } else {
                sender.window?.close()
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(engine: engine)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        Task { @MainActor in
            apply(to: view.window, coordinator: coordinator)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.engine = engine
        Task { @MainActor in
            apply(to: nsView.window, coordinator: coordinator)
        }
    }

    @MainActor
    private func apply(to window: NSWindow?, coordinator: Coordinator) {
        guard let window else { return }
        window.level = isPinnedOnTop ? .floating : .normal
        window.collectionBehavior = isPinnedOnTop
            ? [.canJoinAllSpaces, .fullScreenAuxiliary]
            : [.managed]
        if let closeBtn = window.standardWindowButton(.closeButton),
           coordinator.hookedCloseButton !== closeBtn {
            coordinator.hookedCloseButton = closeBtn
            coordinator.originalTarget = closeBtn.target
            coordinator.originalAction = closeBtn.action
            closeBtn.target = coordinator
            closeBtn.action = #selector(Coordinator.handleCloseButton(_:))
        }
    }
}
