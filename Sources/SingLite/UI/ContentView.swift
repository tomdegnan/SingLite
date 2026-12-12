import AppKit
import SingLiteCore
import SwiftUI

struct ContentView: View {
    @Bindable var engine: VocalMonitorEngine
    @State private var isPinnedOnTop = false

    private var presetBinding: Binding<VocalPreset> {
        Binding(
            get: { engine.settings.preset },
            set: { engine.applyPreset($0) }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            monitorHeader
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 6)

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

                    Picker("缓冲大小", selection: $engine.bufferSize) {
                        ForEach(BufferSizeOption.allCases) { option in
                            Text("\(option.label) 帧").tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .help("帧数越小延迟越低（建议 32 帧）；如果出现爆音再调大")

                    if let warning = routeWarning {
                        Label(warning.text, systemImage: warning.icon)
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                }

                Section("人声预设") {
                    VStack(alignment: .leading, spacing: 6) {
                        Picker("人声预设", selection: presetBinding) {
                            ForEach(VocalPreset.allCases) { preset in
                                Text(preset.title).tag(preset)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        Text(engine.settings.preset.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }

                Section("人声调节") {
                    sliderRow(
                        title: "人声音量",
                        icon: engine.settings.outputVolume <= 0.005 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        valueText: engine.settings.formattedOutputVolume,
                        value: $engine.settings.outputVolume,
                        range: VocalSettings.minOutputVolume...VocalSettings.maxOutputVolume,
                        defaultValue: 1.0
                    )

                    sliderRow(
                        title: "话筒增益",
                        valueText: engine.settings.formattedGainDB,
                        value: $engine.settings.gainDB,
                        range: VocalSettings.minGainDB...VocalSettings.maxGainDB,
                        defaultValue: 0.0
                    )

                    sliderRow(
                        title: "压缩",
                        valueText: engine.settings.formattedCompressorPercent,
                        badgeText: engine.isMonitoring && engine.gainReductionDB >= 0.4
                            ? String(format: "-%.1f dB", engine.gainReductionDB)
                            : nil,
                        value: $engine.settings.compressorAmount,
                        range: 0.0...1.0,
                        defaultValue: engine.settings.preset.defaultSettings().compressorAmount
                    )

                    sliderRow(
                        title: "混响",
                        valueText: engine.settings.formattedReverbPercent,
                        value: $engine.settings.reverbAmount,
                        range: 0.0...1.0,
                        defaultValue: engine.settings.preset.defaultSettings().reverbAmount
                    )

                    sliderRow(
                        title: "回声",
                        valueText: engine.settings.formattedEchoPercent,
                        value: $engine.settings.echoAmount,
                        range: 0.0...1.0,
                        defaultValue: engine.settings.preset.defaultSettings().echoAmount
                    )
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
        }
        .frame(width: 420)
        .fixedSize(horizontal: true, vertical: true)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    engine.refreshDevices(initialLoad: false)
                } label: {
                    Label("刷新设备", systemImage: "arrow.clockwise")
                }
                .help("刷新音频设备列表")

                Button {
                    engine.resetToDefaults()
                } label: {
                    Label("恢复默认", systemImage: "arrow.counterclockwise")
                }
                .help("恢复经典 KTV 默认参数 (⌥⌘0)")

                Toggle(isOn: $isPinnedOnTop) {
                    Label("窗口置顶", systemImage: isPinnedOnTop ? "pin.fill" : "pin")
                }
                .help("窗口置顶，方便配合浏览器使用")
            }
        }
        .background(WindowPinBridge(isPinnedOnTop: isPinnedOnTop))
    }

    private var monitorHeader: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    engine.toggleMonitoring()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: engine.isMonitoring ? "mic.fill" : "mic.slash")
                            .font(.system(size: 14, weight: .semibold))
                        Text(engine.isMonitoring ? "监听中" : "开启监听")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .tint(engine.isMonitoring ? .green : .accentColor)
                .controlSize(.large)
                .keyboardShortcut("m", modifiers: [.command])

                VStack(alignment: .trailing, spacing: 2) {
                    if let latency = engine.roundTripLatencyMs {
                        Text(String(format: "%.1f ms", latency))
                            .font(.system(size: 14, weight: .semibold).monospacedDigit())
                            .foregroundStyle(latencyColor(latency))
                        Text("硬件往返")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("-- ms")
                            .font(.system(size: 14, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("等待设备")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minWidth: 66, alignment: .trailing)
            }

            levelMeterBar

            if let errorMessage = engine.errorMessage {
                HStack(spacing: 8) {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)

                    Spacer()

                    if engine.permissionState == .denied {
                        Button("系统设置") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var levelMeterBar: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.quaternary)

                Capsule()
                    .fill(meterGradient)
                    .frame(width: max(0, proxy.size.width * (engine.isMonitoring ? engine.inputLevel : 0)))
                    .animation(.linear(duration: 0.05), value: engine.inputLevel)
            }
        }
        .frame(height: 6)
    }

    private var meterGradient: LinearGradient {
        LinearGradient(
            colors: [.green, .yellow, .orange],
            startPoint: .leading,
            endPoint: .trailing
        )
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

    private func sliderRow(
        title: String,
        icon: String? = nil,
        valueText: String,
        badgeText: String? = nil,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        defaultValue: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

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
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(.orange.opacity(0.14)))
                }

                Text(valueText)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 58, alignment: .trailing)
            }

            Slider(value: value, in: range)
        }
        .padding(.vertical, 1)
    }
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
