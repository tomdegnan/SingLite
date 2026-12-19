import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Refined, Light & Dark adaptive Apple-native 2-track studio timeline.
struct TwoTrackStudioView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var engine: VocalMonitorEngine
    let onImportBacking: () -> Void
    @State private var isDropTargeted = false

    private let headerWidth: CGFloat = 228
    private let laneHeight: CGFloat = 112

    private var L: AppLanguage { engine.language }

    private var pitchBinding: Binding<Int> {
        Binding(
            get: { engine.backingPitchSemitones },
            set: { engine.setBackingPitchSemitones($0) }
        )
    }

    // Adaptive surface tokens for Light & Dark Mode
    private var cardBackground: Color {
        colorScheme == .dark
            ? Color(nsColor: .controlBackgroundColor).opacity(0.72)
            : Color(nsColor: .controlBackgroundColor)
    }

    private var headerColumnBackground: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.03)
            : Color(nsColor: .windowBackgroundColor).opacity(0.65)
    }

    private var rulerBackground: Color {
        colorScheme == .dark
            ? Color.black.opacity(0.20)
            : Color.primary.opacity(0.025)
    }

    private var laneBackground: Color {
        colorScheme == .dark
            ? Color.black.opacity(0.24)
            : Color.primary.opacity(0.02)
    }

    private var gridLineColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.05)
            : Color.black.opacity(0.055)
    }

    private var cardBorderColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.11)
            : Color.black.opacity(0.08)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top Timeline Ruler & Trim Mode Bar
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(formatTime(engine.timelineCurrentTime))
                            .font(.callout.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                        Text("/ \(formatTime(displayTotalDuration))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Toggle(isOn: $engine.isEditMode) {
                        Label(L.t("剪辑", "Trim"), systemImage: "scissors")
                            .font(.caption)
                    }
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .disabled(!engine.hasAnyTrackContent || engine.isRecording)
                    .help(L.t("开启/关闭区间裁剪 (C)", "Toggle trim mode (C)"))
                }
                .padding(.horizontal, 14)
                .frame(width: headerWidth, height: 36)
                .background(headerColumnBackground)

                Divider()

                GeometryReader { proxy in
                    let width = max(proxy.size.width, 1)
                    let total = engine.timelineTotalDuration
                    ZStack(alignment: .leading) {
                        rulerTicks(width: width, total: total)
                        if engine.hasAnyTrackContent {
                            playheadCap(width: width, total: total)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(scrubGesture(width: width, total: total))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(rulerBackground)
            }

            if engine.isEditMode && engine.hasAnyTrackContent {
                Divider()
                trimControlBar
            }

            Divider()

            // Track 1: Backing Track
            trackRow(
                title: engine.backingTrackName ?? L.t("伴奏轨", "Backing Track"),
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
                                .help(L.t("双击恢复原调", "Double-click to reset key"))

                            if engine.isPitchShifting {
                                ProgressView()
                                    .controlSize(.mini)
                            }

                            Spacer()

                            Stepper(L.t("升降调", "Pitch"), value: pitchBinding, in: -6...6)
                                .labelsHidden()
                                .controlSize(.mini)
                                .disabled(engine.isRecording)
                                .help(L.t("伴奏升降调（±6 半音）", "Shift backing key (±6 semitones)"))
                        }
                    } else {
                        Text("MP3 · WAV · M4A · FLAC")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            ) {
                backingLane
            }

            Divider()

            // Track 2: Recorded Vocal Track (clean single recording)
            vocalTrackRow

            if let exportedURL = engine.lastExportedURL {
                Divider()
                HStack(spacing: 10) {
                    Label(L.t("已导出：\(exportedURL.lastPathComponent)", "Exported: \(exportedURL.lastPathComponent)"), systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(L.t("在 Finder 中显示", "Show in Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([exportedURL])
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(headerColumnBackground)
            }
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
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.accentColor.opacity(0.08))
                    )
                    .overlay {
                        Label(L.t("松手导入伴奏轨", "Drop to Import Backing Track"), systemImage: "music.note.list")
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
                Label(L.t("设为起点", "Set In"), systemImage: "arrow.right.to.line")
            }
            .controlSize(.small)
            .help(L.t("将当前播放头位置设为裁剪起点 (I)", "Set trim start at playhead (I)"))

            Button {
                engine.setTrimEndAtPlayhead()
            } label: {
                Label(L.t("设为终点", "Set Out"), systemImage: "arrow.left.to.line")
            }
            .controlSize(.small)
            .help(L.t("将当前播放头位置设为裁剪终点 (O)", "Set trim end at playhead (O)"))

            Text(L.t("保留区间 ", "Range ") + "\(formatTime(engine.trimStartTime)) – \(formatTime(engine.effectiveTrimEndTime))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            Spacer()

            if engine.canUndoTrim {
                Button {
                    engine.undoTrim()
                } label: {
                    Label(L.t("撤销裁剪", "Undo Trim"), systemImage: "arrow.uturn.backward")
                }
                .controlSize(.small)
                .disabled(engine.isRecording)
                .help(L.t("撤销上一次应用裁剪 (⌘Z)", "Undo last trim (⌘Z)"))
            }

            Button(L.t("重置", "Reset")) {
                engine.resetTrimRange()
            }
            .controlSize(.small)
            .disabled(!engine.hasActiveTrim)

            Button(L.t("应用裁剪", "Apply Trim")) {
                engine.applyTrimToTracks()
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
            .disabled(!engine.hasActiveTrim || engine.isRecording)
            .help(L.t("直接裁掉选区之外的头尾音频", "Crop both tracks to the selected range"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(colorScheme == .dark ? 0.09 : 0.07))
    }

    private var pitchLabel: String {
        let s = engine.backingPitchSemitones
        if s == 0 { return L.t("音调：原调", "Key: Original") }
        return s > 0
            ? L.t("音调：+\(s) 半音", "Key: +\(s) st")
            : L.t("音调：\(s) 半音", "Key: \(s) st")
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

    // MARK: - Native Track Row with Subtle Left Color Accent Strip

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
            HStack(spacing: 0) {
                // Restrained 3pt Logic-style color identifier bar
                Rectangle()
                    .fill(isMuted.wrappedValue ? Color.secondary.opacity(0.35) : accent.opacity(0.85))
                    .frame(width: 3)

                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: icon)
                            .font(.callout)
                            .foregroundStyle(isMuted.wrappedValue ? .secondary : accent)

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
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .frame(width: headerWidth, height: laneHeight, alignment: .leading)
            .background(headerColumnBackground)

            Divider()

            lane()
                .frame(maxWidth: .infinity)
                .frame(height: laneHeight)
                .background(laneBackground)
        }
    }

    private var vocalTrackRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                Rectangle()
                    .fill(
                        engine.isRecording
                            ? Color.red.opacity(0.9)
                            : (engine.hasRecordedVocal && !engine.isVocalMuted ? Color.green.opacity(0.85) : Color.secondary.opacity(0.3))
                    )
                    .frame(width: 3)

                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: engine.isRecording ? "record.circle.fill" : "mic.fill")
                            .font(.callout)
                            .foregroundStyle(engine.isRecording ? .red : (engine.hasRecordedVocal && !engine.isVocalMuted ? .green : .secondary))

                        Text(L.t("人声录音", "Vocal Recording"))
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)

                        Spacer(minLength: 2)

                        if engine.hasRecordedVocal && !engine.isRecording {
                            Button(role: .destructive) {
                                engine.clearRecordedVocal()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .help("删除当前录音")

                            Toggle(isOn: $engine.isVocalMuted) {
                                Image(systemName: engine.isVocalMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .font(.caption2)
                            }
                            .toggleStyle(.button)
                            .controlSize(.mini)
                            .tint(.blue)
                            .help(engine.isVocalMuted ? "取消静音" : "静音人声录音")
                        }
                    }

                    if engine.hasRecordedVocal && !engine.isRecording {
                        HStack(spacing: 6) {
                            Slider(value: $engine.recordedVocalVolume, in: 0.0...2.0)
                                .controlSize(.small)
                                .disabled(engine.isVocalMuted)

                            Text(engine.isVocalMuted ? "静音" : "\(Int((engine.recordedVocalVolume * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 36, alignment: .trailing)
                                .onTapGesture(count: 2) {
                                    engine.recordedVocalVolume = 1.0
                                }
                                .help("双击恢复 100% 回放音量")
                        }
                    }

                    Text(vocalTrackSubtitle)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .frame(width: headerWidth, height: laneHeight, alignment: .leading)
            .background(headerColumnBackground)

            Divider()

            vocalLane
                .frame(maxWidth: .infinity)
                .frame(height: laneHeight)
                .background(laneBackground)
        }
    }

    // MARK: - Waveform Lanes

    private var backingLane: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let total = engine.timelineTotalDuration

            ZStack(alignment: .leading) {
                laneGrid(width: width)

                if engine.backingTrackName != nil, !engine.backingPeaks.isEmpty {
                    let regionWidth = max(width * CGFloat(engine.backingDuration / total), 8)
                    WaveformRegionView(
                        peaks: engine.backingPeaks,
                        color: engine.isBackingMuted ? .secondary : .blue,
                        colorScheme: colorScheme
                    )
                    .frame(width: regionWidth, height: laneHeight - 16)
                    .padding(.vertical, 8)
                } else {
                    emptyLanePlaceholder(
                        icon: "music.note",
                        text: L.t("拖拽伴奏音频到此处，或", "Drop backing audio here, or"),
                        buttonTitle: L.t("导入伴奏…", "Import…"),
                        action: onImportBacking
                    )
                }

                if engine.isEditMode && engine.hasAnyTrackContent {
                    trimOverlay(width: width, total: total)
                }

                if engine.hasAnyTrackContent {
                    playheadNeedle(width: width, total: total)
                }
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
                laneGrid(width: width)

                if engine.isRecording {
                    let startX = width * CGFloat(engine.recordingStartTime / total)
                    let recW = max(width * CGFloat(engine.recordingDuration / total), 4)
                    WaveformRegionView(
                        peaks: engine.liveRecordingPeaks,
                        color: .red,
                        colorScheme: colorScheme
                    )
                    .frame(width: recW, height: laneHeight - 16)
                    .offset(x: startX)
                } else if engine.hasRecordedVocal, !engine.recordedVocalPeaks.isEmpty {
                    let startX = width * CGFloat(engine.recordedVocalStartTime / total)
                    let regionW = max(width * CGFloat(engine.recordedVocalDuration / total), 10)
                    WaveformRegionView(
                        peaks: engine.recordedVocalPeaks,
                        color: (engine.isVocalMuted || engine.isMonitoring) ? .secondary : .green,
                        colorScheme: colorScheme
                    )
                    .frame(width: regionW, height: laneHeight - 16)
                    .offset(x: startX)
                } else {
                    emptyLanePlaceholder(
                        icon: "mic",
                        text: L.t("按 R 或点击下方「开始录歌」，录完可在此回放混音与剪辑", "Press R or click Record to capture your vocal take"),
                        buttonTitle: nil,
                        action: nil
                    )
                }

                if engine.isEditMode && engine.hasAnyTrackContent {
                    trimOverlay(width: width, total: total)
                }

                if engine.hasAnyTrackContent {
                    playheadNeedle(width: width, total: total)
                }
            }
            .contentShape(Rectangle())
            .gesture(scrubGesture(width: width, total: total))
        }
    }

    private func emptyLanePlaceholder(
        icon: String,
        text: String,
        buttonTitle: String?,
        action: (() -> Void)?
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.callout)
                .foregroundStyle(.quaternary)
            Text(text)
                .font(.callout)
                .foregroundStyle(.tertiary)
            if let buttonTitle, let action {
                Button(buttonTitle, action: action)
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func laneGrid(width: CGFloat) -> some View {
        let divisions = max(Int(width / 96), 4)
        return Canvas { context, size in
            var path = Path()
            for idx in 1..<divisions {
                let x = size.width * CGFloat(idx) / CGFloat(divisions)
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(path, with: .color(gridLineColor), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }

    private func rulerTicks(width: CGFloat, total: TimeInterval) -> some View {
        let divisions = max(Int(width / 96), 4)
        return ZStack(alignment: .leading) {
            Canvas { context, size in
                var path = Path()
                for idx in 0..<divisions {
                    let x = size.width * CGFloat(idx) / CGFloat(divisions)
                    path.move(to: CGPoint(x: x, y: size.height - 9))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    let midX = x + (size.width / CGFloat(divisions)) * 0.5
                    if midX < size.width {
                        path.move(to: CGPoint(x: midX, y: size.height - 5))
                        path.addLine(to: CGPoint(x: midX, y: size.height))
                    }
                }
                context.stroke(path, with: .color(Color.primary.opacity(0.16)), lineWidth: 1)
            }
            .allowsHitTesting(false)

            if engine.hasAnyTrackContent {
                ForEach(0..<divisions, id: \.self) { idx in
                    let ratio = Double(idx) / Double(divisions)
                    let t = ratio * displayTotalDuration
                    let x = width * CGFloat(ratio)
                    Text(formatTime(t))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .offset(x: x + 5, y: -5)
                }
            } else {
                Text(L.t("时间轴", "Timeline"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 10)
            }
        }
    }

    private func playheadCap(width: CGFloat, total: TimeInterval) -> some View {
        let ratio = min(max(engine.timelineCurrentTime / max(total, 0.001), 0), 1)
        let color: Color = engine.isRecording ? .red : .accentColor
        return VStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(color)
                .frame(width: 9, height: 10)
            Rectangle()
                .fill(color)
                .frame(width: 1.5, height: 26)
        }
        .offset(x: width * CGFloat(ratio) - 4.5)
        .allowsHitTesting(false)
    }

    private func playheadNeedle(width: CGFloat, total: TimeInterval) -> some View {
        let ratio = min(max(engine.timelineCurrentTime / max(total, 0.001), 0), 1)
        let color: Color = engine.isRecording ? .red : .accentColor
        return Rectangle()
            .fill(color.opacity(0.9))
            .frame(width: 1.5, height: laneHeight)
            .offset(x: width * CGFloat(ratio))
            .allowsHitTesting(false)
    }

    private func trimOverlay(width: CGFloat, total: TimeInterval) -> some View {
        let startRatio = min(max(engine.trimStartTime / max(total, 0.001), 0), 1)
        let endRatio = min(max(engine.effectiveTrimEndTime / max(total, 0.001), startRatio), 1)
        let startX = width * CGFloat(startRatio)
        let endX = width * CGFloat(endRatio)
        let dimColor = colorScheme == .dark ? Color.black.opacity(0.55) : Color.black.opacity(0.16)

        return ZStack(alignment: .leading) {
            if startX > 0 {
                Rectangle()
                    .fill(dimColor)
                    .frame(width: startX, height: laneHeight)
                    .allowsHitTesting(false)
            }

            if endX < width {
                Rectangle()
                    .fill(dimColor)
                    .frame(width: max(width - endX, 0), height: laneHeight)
                    .offset(x: endX)
                    .allowsHitTesting(false)
            }

            trimHandle(isLeft: true)
                .offset(x: max(startX - 5, 0))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let ratio = min(max(Double(value.location.x / width), 0), 1)
                            engine.setTrimStart(ratio * total)
                        }
                )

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
                .frame(width: 11, height: 28)
                .overlay(
                    Image(systemName: isLeft ? "chevron.right" : "chevron.left")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(.white)
                )
        }
        .frame(width: 14, height: laneHeight)
        .contentShape(Rectangle())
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
            return L.t("正在录制 \(formatTime(engine.recordingDuration))", "Recording \(formatTime(engine.recordingDuration))")
        }
        if engine.hasRecordedVocal {
            return engine.isMonitoring
                ? L.t("已录 \(formatTime(engine.recordedVocalDuration))（监听时静音）", "Recorded \(formatTime(engine.recordedVocalDuration)) (muted while monitoring)")
                : L.t("已录 \(formatTime(engine.recordedVocalDuration)) · 回放音量", "Recorded \(formatTime(engine.recordedVocalDuration)) · Mix level")
        }
        return L.t("尚未录音 · 按 R 开始录歌", "No take yet · Press R to record")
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
    let colorScheme: ColorScheme

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(color.opacity(colorScheme == .dark ? 0.18 : 0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(color.opacity(colorScheme == .dark ? 0.45 : 0.30), lineWidth: 1)
                )

            Canvas { context, size in
                guard !peaks.isEmpty else { return }
                let count = peaks.count
                let barWidth = max(size.width / CGFloat(count), 1.0)
                let midY = size.height * 0.5
                let maxHalfH = size.height * 0.40

                var centerLine = Path()
                centerLine.move(to: CGPoint(x: 0, y: midY))
                centerLine.addLine(to: CGPoint(x: size.width, y: midY))
                context.stroke(centerLine, with: .color(color.opacity(0.16)), lineWidth: 0.5)

                var path = Path()
                for i in 0..<count {
                    let h = max(CGFloat(peaks[i]) * maxHalfH, 1.5)
                    let x = CGFloat(i) * barWidth + barWidth * 0.5
                    path.move(to: CGPoint(x: x, y: midY - h))
                    path.addLine(to: CGPoint(x: x, y: midY + h))
                }
                context.stroke(
                    path,
                    with: .color(color.opacity(colorScheme == .dark ? 0.88 : 0.78)),
                    style: StrokeStyle(lineWidth: max(barWidth * 0.50, 1.4), lineCap: .round)
                )
            }
            .padding(.horizontal, 5)
        }
    }
}
