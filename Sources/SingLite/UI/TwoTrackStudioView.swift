import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Full-width edge-to-edge Logic-style 2-track timeline (Backing Track + Recorded Vocal Track).
struct TwoTrackStudioView: View {
    @Bindable var engine: VocalMonitorEngine
    let onImportBacking: () -> Void
    @State private var isDropTargeted = false

    private let headerWidth: CGFloat = 216
    private let laneHeight: CGFloat = 92

    private var pitchBinding: Binding<Int> {
        Binding(
            get: { engine.backingPitchSemitones },
            set: { engine.setBackingPitchSemitones($0) }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // Subtle time ruler header
            HStack(spacing: 0) {
                HStack {
                    Text("轨道")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(formatTime(engine.timelineCurrentTime)) / \(formatTime(displayTotalDuration))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .frame(width: headerWidth, height: 28)

                Divider()

                GeometryReader { proxy in
                    let width = max(proxy.size.width, 1)
                    let total = engine.timelineTotalDuration
                    ZStack(alignment: .leading) {
                        rulerTicks(width: width, total: total)
                        playheadHead(width: width, total: total)
                    }
                    .contentShape(Rectangle())
                    .gesture(scrubGesture(width: width, total: total))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 28)
            }
            .background(.bar)

            Divider()

            // Track 1: Backing Track
            trackRow(
                title: engine.backingTrackName ?? "伴奏轨",
                subtitle: engine.backingTrackName != nil ? formatTime(engine.backingDuration) : "拖拽或导入伴奏",
                icon: "music.note",
                accent: .blue,
                isMuted: $engine.isBackingMuted,
                volume: $engine.backingVolume,
                volumeRange: 0.0...1.5,
                defaultVolume: 0.85,
                canClear: engine.backingTrackName != nil,
                onClear: { engine.clearBackingTrack() },
                extraFooter: {
                    if engine.backingTrackName != nil {
                        HStack(spacing: 5) {
                            Text(pitchLabel)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(engine.backingPitchSemitones == 0 ? .secondary : Color.accentColor)
                                .onTapGesture(count: 2) {
                                    engine.setBackingPitchSemitones(0)
                                }
                                .help("双击恢复原调")

                            if engine.isPitchShifting {
                                ProgressView()
                                    .controlSize(.mini)
                            }

                            Spacer()

                            Stepper("升降调", value: pitchBinding, in: -6...6)
                                .labelsHidden()
                                .controlSize(.mini)
                                .disabled(engine.isRecording)
                                .help("伴奏升降调（±6 半音）")
                        }
                    } else {
                        Text("拖拽或导入伴奏")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            ) {
                backingLane
            }

            Divider()

            // Track 2: Recorded Vocal Track
            trackRow(
                title: "人声轨",
                subtitle: vocalTrackSubtitle,
                icon: engine.isRecording ? "record.circle.fill" : "mic.fill",
                accent: engine.isRecording ? .red : .green,
                isMuted: $engine.isVocalMuted,
                volume: $engine.recordedVocalVolume,
                volumeRange: 0.0...2.0,
                defaultVolume: 1.0,
                canClear: engine.hasRecordedVocal && !engine.isRecording,
                onClear: { engine.clearRecordedVocal() },
                extraFooter: {
                    Text(vocalTrackSubtitle)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            ) {
                vocalLane
            }

            Divider()

            if let exportedURL = engine.lastExportedURL {
                HStack(spacing: 10) {
                    Label("已导出成品：\(exportedURL.lastPathComponent)", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("在 Finder 中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([exportedURL])
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)
                Divider()
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(Color.accentColor.opacity(0.08))
                    .overlay {
                        Label("松手导入伴奏轨", systemImage: "music.note.list")
                            .font(.headline)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers)
        }
    }

    private var pitchLabel: String {
        let s = engine.backingPitchSemitones
        if s == 0 { return "音调：原调" }
        return s > 0 ? "音调：+\(s) 半音" : "音调：\(s) 半音"
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: URL.self) }) else {
            return false
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in
                await engine.importBackingTrack(from: url)
            }
        }
        return true
    }

    private var displayTotalDuration: TimeInterval {
        let recEnd = engine.isRecording
            ? (engine.recordingStartTime + engine.recordingDuration)
            : (engine.recordedVocalStartTime + engine.recordedVocalDuration)
        return max(engine.backingDuration, recEnd)
    }

    // MARK: - Native Track Row

    private func trackRow<Footer: View, Lane: View>(
        title: String,
        subtitle: String,
        icon: String,
        accent: Color,
        isMuted: Binding<Bool>,
        volume: Binding<Double>,
        volumeRange: ClosedRange<Double>,
        defaultVolume: Double,
        canClear: Bool,
        onClear: @escaping () -> Void,
        @ViewBuilder extraFooter: () -> Footer,
        @ViewBuilder lane: () -> Lane
    ) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.callout)
                        .foregroundStyle(accent)

                    Text(title)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 2)

                    if canClear {
                        Button(role: .destructive, action: onClear) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .help("清除此轨道")
                    }

                    Toggle(isOn: isMuted) {
                        Image(systemName: isMuted.wrappedValue ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.caption2)
                    }
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .tint(.blue)
                    .help(isMuted.wrappedValue ? "取消静音" : "静音此轨")
                }

                HStack(spacing: 6) {
                    Slider(value: volume, in: volumeRange)
                        .controlSize(.small)
                        .disabled(isMuted.wrappedValue)

                    Text(isMuted.wrappedValue ? "静音" : "\(Int((volume.wrappedValue * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                        .onTapGesture(count: 2) {
                            volume.wrappedValue = defaultVolume
                        }
                        .help("双击恢复默认音量")
                }

                extraFooter()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(width: headerWidth, height: laneHeight, alignment: .leading)
            .background(.background.secondary)

            Divider()

            lane()
                .frame(maxWidth: .infinity)
                .frame(height: laneHeight)
                .background(.background)
        }
    }

    // MARK: - Waveform Lanes

    private var backingLane: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let total = engine.timelineTotalDuration

            ZStack(alignment: .leading) {
                if engine.backingTrackName != nil, !engine.backingPeaks.isEmpty {
                    let regionWidth = max(width * CGFloat(engine.backingDuration / total), 6)
                    WaveformRegionView(
                        peaks: engine.backingPeaks,
                        color: engine.isBackingMuted ? .secondary : .blue
                    )
                    .frame(width: regionWidth, height: laneHeight - 14)
                    .padding(.vertical, 7)
                } else {
                    HStack(spacing: 8) {
                        Text("拖拽音频文件到此处，或")
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                        Button("导入伴奏…") {
                            onImportBacking()
                        }
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                playheadNeedle(width: width, total: total)
            }
            .contentShape(Rectangle())
            .gesture(scrubGesture(width: width, total: total))
        }
    }

    private var vocalLane: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let total = engine.timelineTotalDuration

            ZStack(alignment: .leading) {
                if engine.isRecording {
                    let startX = width * CGFloat(engine.recordingStartTime / total)
                    let recW = max(width * CGFloat(engine.recordingDuration / total), 8)
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(.red.opacity(0.24))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(.red.opacity(0.8), lineWidth: 1)
                        )
                        .frame(width: recW, height: laneHeight - 14)
                        .offset(x: startX)
                } else if engine.hasRecordedVocal, !engine.recordedVocalPeaks.isEmpty {
                    let startX = width * CGFloat(engine.recordedVocalStartTime / total)
                    let regionW = max(width * CGFloat(engine.recordedVocalDuration / total), 8)
                    WaveformRegionView(
                        peaks: engine.recordedVocalPeaks,
                        color: engine.isVocalMuted ? .secondary : .green
                    )
                    .frame(width: regionW, height: laneHeight - 14)
                    .offset(x: startX)
                } else {
                    Text("点击顶部「录歌」开始贴唱，录完可在此独立调节人声与伴奏比例")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                playheadNeedle(width: width, total: total)
            }
            .contentShape(Rectangle())
            .gesture(scrubGesture(width: width, total: total))
        }
    }

    private func rulerTicks(width: CGFloat, total: TimeInterval) -> some View {
        let divisions = max(Int(width / 90), 4)
        return ZStack(alignment: .leading) {
            ForEach(0...divisions, id: \.self) { idx in
                let ratio = Double(idx) / Double(divisions)
                let t = ratio * displayTotalDuration
                let x = width * CGFloat(ratio)
                if idx < divisions {
                    Text(formatTime(t))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .offset(x: x + 4)
                }
            }
        }
    }

    private func playheadHead(width: CGFloat, total: TimeInterval) -> some View {
        let ratio = min(max(engine.timelineCurrentTime / max(total, 0.001), 0), 1)
        return Rectangle()
            .fill(Color.accentColor)
            .frame(width: 2, height: 28)
            .offset(x: width * CGFloat(ratio))
            .allowsHitTesting(false)
    }

    private func playheadNeedle(width: CGFloat, total: TimeInterval) -> some View {
        let ratio = min(max(engine.timelineCurrentTime / max(total, 0.001), 0), 1)
        return Rectangle()
            .fill(.primary.opacity(0.8))
            .frame(width: 1.5, height: laneHeight)
            .offset(x: width * CGFloat(ratio))
            .allowsHitTesting(false)
    }

    private func scrubGesture(width: CGFloat, total: TimeInterval) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard engine.hasAnyTrackContent, !engine.isRecording else { return }
                let ratio = min(max(Double(value.location.x / width), 0), 1)
                engine.seekTimeline(to: ratio * total)
            }
    }

    private var vocalTrackSubtitle: String {
        if engine.isRecording {
            return "录制中 \(formatTime(engine.recordingDuration))"
        }
        if engine.hasRecordedVocal {
            return "已录 \(formatTime(engine.recordedVocalDuration))"
        }
        return "待录制"
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded(.down)), 0)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

private struct WaveformRegionView: View {
    let peaks: [Float]
    let color: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(color.opacity(0.16))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(color.opacity(0.45), lineWidth: 1)
                )

            Canvas { context, size in
                guard !peaks.isEmpty else { return }
                let count = peaks.count
                let barWidth = max(size.width / CGFloat(count), 1.0)
                let midY = size.height * 0.5
                let maxHalfH = size.height * 0.42

                var path = Path()
                for i in 0..<count {
                    let h = max(CGFloat(peaks[i]) * maxHalfH, 1.5)
                    let x = CGFloat(i) * barWidth + barWidth * 0.5
                    path.move(to: CGPoint(x: x, y: midY - h))
                    path.addLine(to: CGPoint(x: x, y: midY + h))
                }
                context.stroke(path, with: .color(color.opacity(0.88)), lineWidth: max(barWidth * 0.55, 1.0))
            }
            .padding(.horizontal, 4)
        }
    }
}
