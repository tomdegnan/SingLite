import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Elevated, high-contrast Logic-style 2-track workspace with interactive In/Out audio trimming.
struct TwoTrackStudioView: View {
    @Bindable var engine: VocalMonitorEngine
    let onImportBacking: () -> Void
    @State private var isDropTargeted = false

    private let headerWidth: CGFloat = 216
    private let laneHeight: CGFloat = 104

    private var pitchBinding: Binding<Int> {
        Binding(
            get: { engine.backingPitchSemitones },
            set: { engine.setBackingPitchSemitones($0) }
        )
    }

    private var takeBinding: Binding<Int> {
        Binding(
            get: { engine.selectedTakeIndex },
            set: { engine.selectTake(at: $0) }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top timeline ruler & lightweight剪辑 toggle bar
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text("\(formatTime(engine.timelineCurrentTime)) / \(formatTime(displayTotalDuration))")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.primary)

                    Spacer()

                    Toggle(isOn: $engine.isEditMode) {
                        Label("剪辑", systemImage: "scissors")
                            .font(.caption)
                    }
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .disabled(!engine.hasAnyTrackContent || engine.isRecording)
                    .help("开启/关闭区间裁剪 (C)")
                }
                .padding(.horizontal, 12)
                .frame(width: headerWidth, height: 32)
                .background(Color.primary.opacity(0.05))

                Divider()

                GeometryReader { proxy in
                    let width = max(proxy.size.width, 1)
                    let total = engine.timelineTotalDuration
                    ZStack(alignment: .leading) {
                        if engine.hasAnyTrackContent {
                            rulerTicks(width: width, total: total)
                        } else {
                            Text("时间轴")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .padding(.leading, 10)
                        }
                        playheadHead(width: width, total: total)
                    }
                    .contentShape(Rectangle())
                    .gesture(scrubGesture(width: width, total: total))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(Color.black.opacity(0.20))
            }

            if engine.isEditMode && engine.hasAnyTrackContent {
                Divider()
                trimControlBar
            }

            Divider()

            // Track 1: Backing Track
            trackRow(
                title: engine.backingTrackName ?? "伴奏轨",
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
                icon: engine.isRecording ? "record.circle.fill" : "mic.fill",
                accent: engine.isRecording ? .red : .green,
                isMuted: $engine.isVocalMuted,
                volume: $engine.recordedVocalVolume,
                volumeRange: 0.0...2.0,
                defaultVolume: 1.0,
                canClear: engine.hasRecordedVocal && !engine.isRecording,
                onClear: { engine.clearRecordedVocal() },
                extraFooter: {
                    HStack(spacing: 6) {
                        Text(vocalTrackSubtitle)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)

                        Spacer(minLength: 2)

                        if engine.recordedTakesCount > 1 && !engine.isRecording {
                            Picker("版本", selection: takeBinding) {
                                ForEach(0..<engine.recordedTakesCount, id: \.self) { idx in
                                    Text("Take \(idx + 1)").tag(idx)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .controlSize(.mini)
                            .help("切换对比不同遍录音（播放中也可实时切换）")
                        }
                    }
                }
            ) {
                vocalLane
            }

            if let exportedURL = engine.lastExportedURL {
                Divider()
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
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.04))
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 12, x: 0, y: 4)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.accentColor.opacity(0.10))
                    )
                    .overlay {
                        Label("松手导入伴奏轨", systemImage: "music.note.list")
                            .font(.headline)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers)
        }
    }

    // MARK: - Lightweight Trim Edit Bar

    private var trimControlBar: some View {
        HStack(spacing: 8) {
            Button {
                engine.setTrimStartAtPlayhead()
            } label: {
                Label("设为起点", systemImage: "arrow.right.to.line")
            }
            .controlSize(.small)
            .help("将当前播放头位置设为裁剪起点 (I)")

            Button {
                engine.setTrimEndAtPlayhead()
            } label: {
                Label("设为终点", systemImage: "arrow.left.to.line")
            }
            .controlSize(.small)
            .help("将当前播放头位置设为裁剪终点 (O)")

            Text("保留区间：\(formatTime(engine.trimStartTime)) – \(formatTime(engine.effectiveTrimEndTime))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            Spacer()

            if engine.canUndoTrim {
                Button {
                    engine.undoTrim()
                } label: {
                    Label("撤销裁剪", systemImage: "arrow.uturn.backward")
                }
                .controlSize(.small)
                .disabled(engine.isRecording)
                .help("撤销上一次应用裁剪 (⌘Z)")
            }

            Button("重置") {
                engine.resetTrimRange()
            }
            .controlSize(.small)
            .disabled(!engine.hasActiveTrim)

            Button("应用裁剪") {
                engine.applyTrimToTracks()
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
            .disabled(!engine.hasActiveTrim || engine.isRecording)
            .help("直接裁掉选区之外的头尾音频（也可不应用，导出时会自动只导出选区）")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.08))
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
            VStack(alignment: .leading, spacing: 7) {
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
            .padding(.vertical, 10)
            .frame(width: headerWidth, height: laneHeight, alignment: .leading)
            .background(Color.primary.opacity(0.04))

            Divider()

            // Deeper recessed track well for crisp separation from window background
            lane()
                .frame(maxWidth: .infinity)
                .frame(height: laneHeight)
                .background(Color.black.opacity(0.26))
        }
    }

    // MARK: - Waveform Lanes with Trim Overlay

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
                    .frame(width: regionWidth, height: laneHeight - 16)
                    .padding(.vertical, 8)
                } else {
                    HStack(spacing: 8) {
                        Text("拖拽音频文件到此处，或")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("导入伴奏…") {
                            onImportBacking()
                        }
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if engine.isEditMode && engine.hasAnyTrackContent {
                    trimOverlay(width: width, total: total)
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
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(.red.opacity(0.28))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(.red.opacity(0.85), lineWidth: 1.5)
                        )
                        .frame(width: recW, height: laneHeight - 16)
                        .offset(x: startX)
                } else if engine.hasRecordedVocal, !engine.recordedVocalPeaks.isEmpty {
                    let startX = width * CGFloat(engine.recordedVocalStartTime / total)
                    let regionW = max(width * CGFloat(engine.recordedVocalDuration / total), 8)
                    WaveformRegionView(
                        peaks: engine.recordedVocalPeaks,
                        color: engine.isVocalMuted ? .secondary : .green
                    )
                    .frame(width: regionW, height: laneHeight - 16)
                    .offset(x: startX)
                } else {
                    Text("点击下方「录歌」开始贴唱，录完可独立调音量与剪辑")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if engine.isEditMode && engine.hasAnyTrackContent {
                    trimOverlay(width: width, total: total)
                }

                playheadNeedle(width: width, total: total)
            }
            .contentShape(Rectangle())
            .gesture(scrubGesture(width: width, total: total))
        }
    }

    private func trimOverlay(width: CGFloat, total: TimeInterval) -> some View {
        let startRatio = min(max(engine.trimStartTime / max(total, 0.001), 0), 1)
        let endRatio = min(max(engine.effectiveTrimEndTime / max(total, 0.001), startRatio), 1)
        let startX = width * CGFloat(startRatio)
        let endX = width * CGFloat(endRatio)

        return ZStack(alignment: .leading) {
            // Dimmed left trimmed-out area
            if startX > 0 {
                Rectangle()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: startX, height: laneHeight)
                    .allowsHitTesting(false)
            }

            // Dimmed right trimmed-out area
            if endX < width {
                Rectangle()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: max(width - endX, 0), height: laneHeight)
                    .offset(x: endX)
                    .allowsHitTesting(false)
            }

            // Left draggable trim handle
            trimHandle(isLeft: true)
                .offset(x: max(startX - 5, 0))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let ratio = min(max(Double(value.location.x / width), 0), 1)
                            engine.setTrimStart(ratio * total)
                        }
                )

            // Right draggable trim handle
            trimHandle(isLeft: false)
                .offset(x: min(max(endX - 5, 0), max(width - 10, 0)))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let ratio = min(max(Double(value.location.x / width), 0), 1)
                            engine.setTrimEnd(ratio * total)
                        }
                )
        }
    }

    private func trimHandle(isLeft: Bool) -> some View {
        ZStack {
            Rectangle()
                .fill(Color.orange)
                .frame(width: 3, height: laneHeight)

            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.orange)
                .frame(width: 10, height: 26)
                .overlay(
                    Image(systemName: isLeft ? "chevron.right" : "chevron.left")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.black)
                )
        }
        .frame(width: 14, height: laneHeight)
        .contentShape(Rectangle())
    }

    private func rulerTicks(width: CGFloat, total: TimeInterval) -> some View {
        let divisions = max(Int(width / 96), 4)
        return ZStack(alignment: .leading) {
            ForEach(0..<divisions, id: \.self) { idx in
                let ratio = Double(idx) / Double(divisions)
                let t = ratio * displayTotalDuration
                let x = width * CGFloat(ratio)
                Text(formatTime(t))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .offset(x: x + 6)
            }
        }
    }

    private func playheadHead(width: CGFloat, total: TimeInterval) -> some View {
        let ratio = min(max(engine.timelineCurrentTime / max(total, 0.001), 0), 1)
        return Rectangle()
            .fill(Color.accentColor)
            .frame(width: 2, height: 32)
            .offset(x: width * CGFloat(ratio))
            .allowsHitTesting(false)
    }

    private func playheadNeedle(width: CGFloat, total: TimeInterval) -> some View {
        let ratio = min(max(engine.timelineCurrentTime / max(total, 0.001), 0), 1)
        return Rectangle()
            .fill(Color.white.opacity(0.9))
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
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(color.opacity(0.22))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(color.opacity(0.60), lineWidth: 1.2)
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
                context.stroke(path, with: .color(color.opacity(0.95)), lineWidth: max(barWidth * 0.55, 1.2))
            }
            .padding(.horizontal, 4)
        }
    }
}
