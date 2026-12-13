import AppKit
import SingLiteCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var engine: VocalMonitorEngine
    @State private var isPinnedOnTop = false
    @State private var showInspector = true

    private var presetBinding: Binding<VocalPreset> {
        Binding(
            get: { engine.settings.preset },
            set: { engine.applyPreset($0) }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // Subtle live mic input level bar flush along the top of the workspace
            ProgressView(value: engine.isMonitoring ? engine.inputLevel : 0, total: 1.0)
                .progressViewStyle(.linear)
                .tint(engine.inputLevel > 0.85 ? .orange : .green)
                .animation(.linear(duration: 0.05), value: engine.inputLevel)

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
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.orange.opacity(0.10))
                Divider()
            }

            // Full-width edge-to-edge 2-track timeline (no centered box!)
            TwoTrackStudioView(
                engine: engine,
                onImportBacking: presentBackingTrackPicker
            )

            // Bottom native audio route & device settings filling the rest of the canvas cleanly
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
                        HStack(spacing: 12) {
                            Picker("缓冲大小", selection: $engine.bufferSize) {
                                ForEach(BufferSizeOption.allCases) { option in
                                    Text("\(option.label) 帧").tag(option)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 220)

                            if let latency = engine.roundTripLatencyMs {
                                Text(String(format: "往返 %.1f ms", latency))
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(latencyColor(latency))
                            }
                        }
                    }

                    Toggle("贴唱延迟自动对齐", isOn: $engine.autoAlignLatency)
                        .help("录制完成后自动按硬件往返延迟对齐人声与伴奏节奏，无需手动调节")

                    if let warning = routeWarning {
                        Label(warning.text, systemImage: warning.icon)
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .inspector(isPresented: $showInspector) {
            vocalInspector
                .inspectorColumnWidth(min: 290, ideal: 320, max: 380)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    engine.toggleMonitoring()
                } label: {
                    Label(
                        engine.isMonitoring ? "监听中" : "开启监听",
                        systemImage: engine.isMonitoring ? "mic.fill" : "mic.slash"
                    )
                }
                .buttonStyle(.glassProminent)
                .tint(engine.isMonitoring ? .green : .accentColor)
                .keyboardShortcut("m", modifiers: [.command])
                .help("开启或停止低延迟实时监听 (⌘M)")
            }

            ToolbarItemGroup(placement: .principal) {
                ControlGroup {
                    Button {
                        engine.seekTimeline(to: 0)
                    } label: {
                        Label("回到开头", systemImage: "backward.end.fill")
                    }
                    .disabled(!engine.hasAnyTrackContent || engine.isRecording)
                    .help("回到开头")

                    Button {
                        engine.toggleTimelinePlayback()
                    } label: {
                        Label(
                            engine.isPlayingTimeline ? "暂停" : "播放",
                            systemImage: engine.isPlayingTimeline ? "pause.fill" : "play.fill"
                        )
                    }
                    .disabled(!engine.hasAnyTrackContent || engine.isRecording)
                    .help(engine.hasRecordedVocal ? "试听双轨混音" : "播放伴奏")
                }

                Button {
                    engine.toggleRecording()
                } label: {
                    Label(
                        engine.isRecording ? "停止" : (engine.hasRecordedVocal ? "重录" : "录歌"),
                        systemImage: engine.isRecording ? "stop.fill" : "record.circle"
                    )
                }
                .buttonStyle(.glassProminent)
                .tint(engine.isRecording ? .red : .orange)
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .help("开始/停止贴唱录歌 (⌘⇧R)")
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
                .help("按当前双轨音量导出成品 .m4a")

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
    }

    // MARK: - Native Right-Side Vocal Inspector (macOS 27 Liquid Glass Inspector)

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

    private func latencyColor(_ ms: Double) -> Color {
        if ms <= 10.0 { return .green }
        if ms <= 20.0 { return .primary }
        return .orange
    }

    private var routeWarning: (icon: String, text: String)? {
        if engine.selectedOutputDevice?.isBluetooth == true {
            return ("antenna.radiowaves.left.and.right", "蓝牙设备硬件延迟约 100–200ms，唱歌建议换有线耳机或声卡")
        }
        if engine.selectedOutputDevice?.isBuiltInSpeaker == true {
            return ("headphones", "当前为扬声器输出，建议戴耳机防止啸叫")
        }
        return nil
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
