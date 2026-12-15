import AppKit
import SingLiteCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var engine: VocalMonitorEngine
    @State private var isPinnedOnTop = false
    @State private var showInspector = true
    @State private var showAudioRoutePopover = false

    private var presetBinding: Binding<VocalPreset> {
        Binding(
            get: { engine.settings.preset },
            set: { engine.applyPreset($0) }
        )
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

            // Main Studio Canvas: Elevated 2-Track Workspace + Prominent Centered Monitor/Record Console
            VStack(spacing: 24) {
                TwoTrackStudioView(
                    engine: engine,
                    onImportBacking: presentBackingTrackPicker
                )

                Spacer(minLength: 8)

                centeredStudioDock

                Spacer(minLength: 8)
            }
            .padding(20)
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
                Button {
                    presentBackingTrackPicker()
                } label: {
                    Label("导入伴奏", systemImage: "music.note.list")
                }
                .help("导入本地伴奏轨 (⌘O)")

                Button {
                    presentExportPanel()
                } label: {
                    Label("导出 M4A", systemImage: "square.and.arrow.up")
                }
                .disabled(!engine.hasRecordedVocal || engine.isRecording || engine.isExporting)
                .help("按当前双轨音量与裁剪区间导出成品 .m4a (⌘E)")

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
            presentExportPanel()
        }
    }

    // MARK: - Prominent Centered Monitor + Record Studio Dock

    private var centeredStudioDock: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                // Big Primary Monitor Toggle
                Button {
                    engine.toggleMonitoring()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: engine.isMonitoring ? "mic.fill" : "mic.slash")
                            .font(.system(size: 18, weight: .semibold))
                        Text(engine.isMonitoring ? "监听中" : "开启监听")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .frame(minWidth: 156, minHeight: 34)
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
                            .font(.system(size: 18, weight: .semibold))
                        Text(engine.isRecording ? formatTime(engine.recordingDuration) : (engine.hasRecordedVocal ? "重录" : "开始录歌"))
                            .font(.system(size: 16, weight: .semibold).monospacedDigit())
                    }
                    .frame(minWidth: 156, minHeight: 34)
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
            .padding(.vertical, 14)
            .glassEffect(.regular, in: .capsule)

            // Centered subtle live mic input level bar
            VStack(spacing: 5) {
                ProgressView(value: engine.isMonitoring ? engine.inputLevel : 0, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(engine.inputLevel > 0.85 ? .orange : .green)
                    .animation(.linear(duration: 0.05), value: engine.inputLevel)
                    .frame(maxWidth: 380)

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
                Picker("预设", selection: presetBinding) {
                    ForEach(VocalPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .pickerStyle(.menu)

                Text(engine.settings.preset.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("人声效果") {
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

    private func presentExportPanel() {
        let panel = NSSavePanel()
        panel.title = "导出贴唱成品"
        panel.nameFieldStringValue = engine.suggestedExportFileName()
        panel.allowedContentTypes = [.mpeg4Audio]

        if let musicDir = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first {
            let folder = musicDir.appendingPathComponent("SingLite Recordings", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            panel.directoryURL = folder
        }

        if panel.runModal() == .OK, let url = panel.url {
            Task {
                await engine.exportFinalMix(to: url)
            }
        }
    }
}

extension Notification.Name {
    static let singLiteImportBacking = Notification.Name("com.singlite.importBacking")
    static let singLiteExportMix = Notification.Name("com.singlite.exportMix")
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
