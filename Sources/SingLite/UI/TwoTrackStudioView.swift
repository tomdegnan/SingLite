import AppKit
import SingLiteCore
import SwiftUI
import UniformTypeIdentifiers

/// Unified, fluid-height Light & Dark adaptive macOS studio timeline stage for SingLite.
/// Supports zero-UI trackpad pinch-to-zoom (`1.0× ... 10.0×`) + two-finger horizontal panning.
struct TwoTrackStudioView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var engine: VocalMonitorEngine
    let onImportBacking: () -> Void

    @State private var isDropTargeted = false
    @State private var isHoveringEmptyBacking = false
    @State private var hoverTimelinePoint: CGPoint?
    @State private var isScrubbing = false
    @State private var isHoveringRuler = false
    @State private var showKeyFinderPopover = false

    // Pure-gesture trackpad zoom & pan state (1.0 = full track fit)
    @State private var timelineZoom: Double = 1.0
    @State private var zoomStartTime: TimeInterval = 0.0

    private let headerWidth: CGFloat = 232
    private let columnGap: CGFloat = 12
    private let rowGap: CGFloat = 10
    private let rulerHeight: CGFloat = 38
    private let minTrackHeight: CGFloat = 106

    private var L: AppLanguage { engine.language }

    // MARK: - SingLite Brand & Cohesive Window Surface Tokens

    private var mintAccent: Color {
        colorScheme == .dark
            ? Color(red: 0.16, green: 0.86, blue: 0.63)
            : Color(red: 0.05, green: 0.64, blue: 0.45)
    }

    private var backingAccent: Color {
        colorScheme == .dark
            ? Color(red: 0.26, green: 0.63, blue: 0.99)
            : Color(red: 0.10, green: 0.49, blue: 0.92)
    }

    private var liveRecordAccent: Color {
        Color(red: 0.98, green: 0.26, blue: 0.31)
    }

    private var playheadColor: Color {
        if engine.isRecording {
            return liveRecordAccent
        }
        return colorScheme == .dark
            ? Color.white
            : Color(red: 0.11, green: 0.13, blue: 0.17)
    }

    private var podBackground: Color {
        colorScheme == .dark
            ? Color(white: 0.135)
            : Color.white.opacity(0.92)
    }

    private var podBorderColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.085)
            : Color.black.opacity(0.075)
    }

    private var wellBackground: Color {
        colorScheme == .dark
            ? Color(white: 0.052)
            : Color.black.opacity(0.036)
    }

    private var wellBorderColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.085)
            : Color.black.opacity(0.075)
    }

    private var rulerWellBackground: Color {
        colorScheme == .dark
            ? Color(white: 0.115)
            : Color.white.opacity(0.80)
    }

    private var gridLineColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.055)
            : Color.black.opacity(0.055)
    }

    private var activeViewport: TimelineViewport {
        let total = max(engine.timelineTotalDuration, 1.0)
        let z = engine.hasAnyTrackContent ? min(max(timelineZoom, 1.0), 10.0) : 1.0
        let vis = total / z
        let maxStart = max(total - vis, 0.0)
        let clampedStart = min(max(zoomStartTime, 0.0), maxStart)
        return TimelineViewport(totalDuration: total, zoom: z, startTime: clampedStart)
    }

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { proxy in
                let fullWidth = max(proxy.size.width, headerWidth + columnGap + 120)
                let fullHeight = max(proxy.size.height, rulerHeight + rowGap * 2 + minTrackHeight * 2)
                let tracksSpace = max(fullHeight - rulerHeight - rowGap * 2, minTrackHeight * 2)

                let backingRatio: CGFloat = (engine.backingTrackName == nil && !engine.hasRecordedVocal) ? 0.53 : 0.50
                let backingH = max(round(tracksSpace * backingRatio), minTrackHeight)
                let vocalH = max(tracksSpace - backingH, minTrackHeight)
                let stageHeight = rulerHeight + rowGap + backingH + rowGap + vocalH
                let rightWidth = max(fullWidth - headerWidth - columnGap, 120)

                HStack(alignment: .top, spacing: columnGap) {
                    leftControlsColumn(backingHeight: backingH, vocalHeight: vocalH)
                        .frame(width: headerWidth, height: stageHeight)

                    rightTimelineStage(
                        width: rightWidth,
                        backingHeight: backingH,
                        vocalHeight: vocalH,
                        stageHeight: stageHeight
                    )
                    .frame(width: rightWidth, height: stageHeight)
                }
            }
            .frame(minHeight: rulerHeight + rowGap * 2 + minTrackHeight * 2, maxHeight: .infinity)

            if engine.isEditMode && engine.hasAnyTrackContent {
                trimControlBar
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let exportedURL = engine.lastExportedURL {
                exportedBanner(url: exportedURL)
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(backingAccent, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(backingAccent.opacity(0.10))
                    )
                    .overlay {
                        Label(
                            L.t("松手即可导入伴奏音频", "Drop to Import Backing Track"),
                            systemImage: "waveform.badge.plus"
                        )
                        .font(.headline)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                    }
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers)
        }
        .onChange(of: engine.backingTrackName) { _, _ in
            timelineZoom = 1.0
            zoomStartTime = 0.0
        }
        .onChange(of: engine.timelineCurrentTime) { _, newTime in
            guard timelineZoom > 1.01,
                  (engine.isPlayingTimeline || engine.isRecording),
                  !isScrubbing else { return }
            let vp = activeViewport
            if newTime > vp.endTime - vp.visibleDuration * 0.06 {
                let maxStart = max(vp.totalDuration - vp.visibleDuration, 0)
                zoomStartTime = min(max(newTime - vp.visibleDuration * 0.15, 0), maxStart)
            } else if newTime < vp.startTime {
                zoomStartTime = max(newTime, 0)
            }
        }
        .animation(.easeOut(duration: 0.18), value: engine.isEditMode)
    }

    // MARK: - Left Column: Timecode Header + Channel Pods

    private func leftControlsColumn(backingHeight: CGFloat, vocalHeight: CGFloat) -> some View {
        VStack(spacing: rowGap) {
            timecodeAndTrimHeader
                .frame(height: rulerHeight)

            backingControlPod
                .frame(height: backingHeight)

            vocalControlPod
                .frame(height: vocalHeight)
        }
    }

    private var timecodeAndTrimHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Circle()
                    .fill(transportLEDColor)
                    .frame(width: 6.5, height: 6.5)
                    .shadow(color: transportLEDColor.opacity(0.6), radius: 3)

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(formatTime(engine.timelineCurrentTime))
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.primary)

                    Text(engine.hasAnyTrackContent ? "/ \(formatTime(displayTotalDuration))" : "/ --:--")
                        .font(.system(size: 11.5, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 11)
            .frame(maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(podBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(podBorderColor, lineWidth: 1)
                    )
            )

            Spacer(minLength: 2)

            Toggle(isOn: $engine.isEditMode) {
                HStack(spacing: 4) {
                    Image(systemName: "scissors")
                        .font(.system(size: 11, weight: .semibold))
                    Text(L.t("剪辑", "Trim"))
                        .font(.system(size: 11.5, weight: .medium))
                }
            }
            .toggleStyle(.button)
            .controlSize(.regular)
            .tint(.orange)
            .disabled(!engine.hasAnyTrackContent || engine.isRecording)
            .help(L.t("开启/关闭区间裁剪 (C)", "Toggle trim mode (C)"))
        }
    }

    private var transportLEDColor: Color {
        if engine.isRecording { return liveRecordAccent }
        if engine.isPlayingTimeline { return mintAccent }
        if engine.isMonitoring { return mintAccent.opacity(0.85) }
        return Color.secondary.opacity(0.35)
    }

    private var backingControlPod: some View {
        let hasBacking = engine.backingTrackName != nil
        let stripColor: Color = !hasBacking
            ? backingAccent.opacity(0.45)
            : (engine.isBackingMuted ? Color.secondary.opacity(0.35) : backingAccent)

        return HStack(spacing: 10) {
            Capsule()
                .fill(stripColor)
                .frame(width: 3.5)
                .padding(.vertical, 12)

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Image(systemName: "music.note")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(hasBacking && !engine.isBackingMuted ? backingAccent : .secondary)

                    Text(cleanedBackingDisplayName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(engine.backingTrackName ?? L.t("伴奏轨", "Backing Track"))

                    Spacer(minLength: 2)

                    if hasBacking {
                        Button(action: onImportBacking) {
                            Image(systemName: "folder")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(engine.isRecording)
                        .help(L.t("更换伴奏音频 (⌘O)", "Replace backing track (⌘O)"))

                        Button(role: .destructive) {
                            engine.clearBackingTrack()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .disabled(engine.isRecording)
                        .help(L.t("移除当前伴奏", "Remove backing track"))

                        Toggle(isOn: $engine.isBackingMuted) {
                            Image(systemName: engine.isBackingMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .toggleStyle(.button)
                        .controlSize(.mini)
                        .tint(backingAccent)
                        .help(engine.isBackingMuted ? L.t("取消伴奏静音", "Unmute backing") : L.t("静音伴奏", "Mute backing"))
                    }
                }

                if hasBacking {
                    HStack(spacing: 6) {
                        Slider(value: $engine.backingVolume, in: 0.0...1.5)
                            .controlSize(.small)
                            .tint(backingAccent)
                            .disabled(engine.isBackingMuted)

                        Text(engine.isBackingMuted ? L.t("静音", "Mute") : "\(Int((engine.backingVolume * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                            .onTapGesture(count: 2) {
                                engine.backingVolume = 0.85
                            }
                            .help(L.t("双击恢复默认音量 (85%)", "Double-click to reset (85%)"))
                    }

                    HStack(spacing: 5) {
                        Text(shortPitchBadge)
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(engine.backingPitchSemitones == 0 ? .secondary : backingAccent)
                            .lineLimit(1)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(
                                        engine.backingPitchSemitones == 0
                                            ? Color.primary.opacity(0.06)
                                            : backingAccent.opacity(0.15)
                                    )
                            )
                            .onTapGesture(count: 2) {
                                engine.setBackingPitchSemitones(0)
                            }
                            .help(L.t("双击恢复原调", "Double-click to reset original key"))

                        Button {
                            showKeyFinderPopover.toggle()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "wand.and.stars")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(L.t("找调", "Find Key"))
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundStyle(
                                (showKeyFinderPopover || engine.isPreviewingChorus || engine.isListeningForKeyMatch)
                                    ? Color.white
                                    : mintAccent
                            )
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule()
                                    .fill(
                                        (showKeyFinderPopover || engine.isPreviewingChorus || engine.isListeningForKeyMatch)
                                            ? mintAccent
                                            : mintAccent.opacity(0.13)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(engine.isRecording)
                        .popover(isPresented: $showKeyFinderPopover, arrowEdge: .trailing) {
                            KeyFinderPopoverView(engine: engine)
                        }
                        .onChange(of: showKeyFinderPopover) { _, isOpen in
                            if !isOpen {
                                engine.endKeyFinderSession(syncFullTrack: true)
                            }
                        }
                        .help(L.t("智能找调：清唱 5 秒自动配调 / 副歌高潮秒切试唱", "Smart Key Finder: 5s hum matcher & instant chorus loop try-out"))

                        if engine.isPitchShifting {
                            ProgressView()
                                .controlSize(.mini)
                        }

                        Spacer(minLength: 2)

                        HStack(spacing: 3) {
                            Button {
                                engine.setBackingPitchSemitones(max(engine.backingPitchSemitones - 1, -6))
                            } label: {
                                Image(systemName: "minus")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .frame(width: 20, height: 18)
                                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(engine.isRecording || engine.backingPitchSemitones <= -6)
                            .help(L.t("降半音", "Lower key by 1 semitone"))

                            Button {
                                engine.setBackingPitchSemitones(min(engine.backingPitchSemitones + 1, 6))
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .frame(width: 20, height: 18)
                                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(engine.isRecording || engine.backingPitchSemitones >= 6)
                            .help(L.t("升半音", "Raise key by 1 semitone"))
                        }
                    }
                } else {
                    Text(L.t("导入本地伴奏即可跟唱或贴唱混音", "Load an instrumental to sing along or record"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("MP3 · WAV · M4A · FLAC")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                }

                Spacer(minLength: 0)
            }
            .padding(.trailing, 12)
            .padding(.vertical, 12)
        }
        .padding(.leading, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(podBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(podBorderColor, lineWidth: 1)
                )
        )
    }

    private var vocalControlPod: some View {
        let stripColor: Color = if engine.isRecording {
            liveRecordAccent
        } else if engine.hasRecordedVocal && !engine.isVocalMuted {
            mintAccent
        } else if engine.isMonitoring {
            mintAccent.opacity(0.60)
        } else {
            Color.secondary.opacity(0.30)
        }

        return HStack(spacing: 10) {
            Capsule()
                .fill(stripColor)
                .frame(width: 3.5)
                .padding(.vertical, 12)

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Image(systemName: engine.isRecording ? "record.circle.fill" : "mic.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(
                            engine.isRecording
                                ? liveRecordAccent
                                : (engine.hasRecordedVocal && !engine.isVocalMuted ? mintAccent : .secondary)
                        )

                    Text(L.t("人声录音", "Vocal Take"))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    if engine.isRecording {
                        Text(formatTime(engine.recordingDuration))
                            .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(liveRecordAccent, in: Capsule())
                    } else {
                        if engine.canUndoVocalTake {
                            Button {
                                engine.performUndo()
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(.system(size: 9.5, weight: .bold))
                                    if !engine.hasRecordedVocal {
                                        Text(L.t("恢复", "Undo"))
                                            .font(.system(size: 10.5, weight: .semibold))
                                    }
                                }
                                .foregroundStyle(mintAccent)
                                .padding(.horizontal, engine.hasRecordedVocal ? 5 : 7)
                                .padding(.vertical, 2.5)
                                .background(mintAccent.opacity(0.13), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help(L.t("恢复上一遍人声录音 (⌘Z)", "Restore previous vocal take (⌘Z)"))
                        }

                        if engine.hasRecordedVocal {
                            Button(role: .destructive) {
                                engine.clearRecordedVocal()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .help(L.t("删除当前人声录音（可按 ⌘Z 找回）", "Delete vocal take (⌘Z to undo)"))

                            Toggle(isOn: $engine.isVocalMuted) {
                                Image(systemName: engine.isVocalMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .toggleStyle(.button)
                            .controlSize(.mini)
                            .tint(mintAccent)
                            .help(engine.isVocalMuted ? L.t("取消人声静音", "Unmute vocal take") : L.t("静音人声录音", "Mute vocal take"))
                        }
                    }
                }

                if engine.hasRecordedVocal && !engine.isRecording {
                    HStack(spacing: 6) {
                        Slider(value: $engine.recordedVocalVolume, in: 0.0...2.0)
                            .controlSize(.small)
                            .tint(mintAccent)
                            .disabled(engine.isVocalMuted)

                        Text(engine.isVocalMuted ? L.t("静音", "Mute") : "\(Int((engine.recordedVocalVolume * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                            .onTapGesture(count: 2) {
                                engine.recordedVocalVolume = 1.0
                            }
                            .help(L.t("双击恢复 100% 回放音量", "Double-click to reset (100%)"))
                    }
                }

                Text(vocalTrackSubtitle)
                    .font(.caption)
                    .foregroundStyle(engine.isRecording ? liveRecordAccent : .secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
            }
            .padding(.trailing, 12)
            .padding(.vertical, 12)
        }
        .padding(.leading, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(podBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            engine.isRecording ? liveRecordAccent.opacity(0.45) : podBorderColor,
                            lineWidth: 1
                        )
                )
        )
    }

    // MARK: - Right Column: Unified Fluid Timeline Stage (with Trackpad Pinch-Zoom & Horizontal Pan)

    private func rightTimelineStage(
        width: CGFloat,
        backingHeight: CGFloat,
        vocalHeight: CGFloat,
        stageHeight: CGFloat
    ) -> some View {
        let lanesTopY = rulerHeight + rowGap
        let lanesHeight = backingHeight + rowGap + vocalHeight
        let vp = activeViewport
        let tickSpec = computeTickSpec(width: width, viewport: vp)

        return ZStack(alignment: .topLeading) {
            VStack(spacing: rowGap) {
                // 1. Interactive Ruler Well
                rulerWell(width: width, viewport: vp, tickSpec: tickSpec)
                    .frame(width: width, height: rulerHeight)

                // 2. Backing Waveform or Prominent Import Drop Card
                backingWaveformWell(width: width, height: backingHeight, viewport: vp, tickSpec: tickSpec)
                    .frame(width: width, height: backingHeight)

                // 3. Vocal Waveform Well
                vocalWaveformWell(width: width, height: vocalHeight, viewport: vp, tickSpec: tickSpec)
                    .frame(width: width, height: vocalHeight)
            }

            // 4. Unified Trim Overlay across both tracks
            if engine.isEditMode && engine.hasAnyTrackContent {
                unifiedTrimOverlay(
                    width: width,
                    viewport: vp,
                    topY: lanesTopY,
                    height: lanesHeight
                )
            }

            // 5. Hover Scrub Ghost Line + Floating Timestamp Pill
            if let hoverPt = hoverTimelinePoint,
               shouldShowHoverScrub(at: hoverPt, backingHeight: backingHeight),
               !isScrubbing,
               engine.hasAnyTrackContent,
               !engine.isRecording {
                hoverScrubPreview(
                    x: min(max(hoverPt.x, 0), width),
                    width: width,
                    viewport: vp,
                    stageHeight: stageHeight
                )
            }

            // 6. Continuous High-Contrast Playhead & Top Handle
            if engine.hasAnyTrackContent {
                unifiedPlayhead(
                    width: width,
                    viewport: vp,
                    stageHeight: stageHeight
                )
            }
        }
        .background(
            TimelineTrackpadBridge(
                onMagnify: { deltaMag, cursorRatio in
                    handlePinchZoom(deltaMagnification: deltaMag, cursorRatio: cursorRatio)
                },
                onSmartMagnify: { cursorRatio in
                    handleSmartZoomToggle(cursorRatio: cursorRatio)
                },
                onHorizontalPan: { deltaPoints in
                    handleHorizontalPan(deltaPoints: deltaPoints, stageWidth: width)
                }
            )
            .allowsHitTesting(false)
        )
        .coordinateSpace(name: "timelineStage")
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                hoverTimelinePoint = location
            case .ended:
                hoverTimelinePoint = nil
            }
        }
    }

    // MARK: - Trackpad Pinch-to-Zoom & Two-Finger Pan Handlers

    private func handlePinchZoom(deltaMagnification: Double, cursorRatio: Double) {
        guard engine.hasAnyTrackContent else { return }
        let vp = activeViewport
        let clampedCursor = min(max(cursorRatio, 0.0), 1.0)
        let anchorTime = vp.startTime + clampedCursor * vp.visibleDuration

        let factor = max(1.0 + deltaMagnification, 0.5)
        var nextZoom = min(max(vp.zoom * factor, 1.0), 10.0)
        if nextZoom < 1.025 {
            nextZoom = 1.0
        }

        let nextVis = vp.totalDuration / nextZoom
        let maxStart = max(vp.totalDuration - nextVis, 0.0)
        timelineZoom = nextZoom
        zoomStartTime = nextZoom <= 1.0 ? 0.0 : min(max(anchorTime - clampedCursor * nextVis, 0.0), maxStart)
    }

    private func handleSmartZoomToggle(cursorRatio: Double) {
        guard engine.hasAnyTrackContent else { return }
        withAnimation(.easeOut(duration: 0.16)) {
            if timelineZoom > 1.05 {
                timelineZoom = 1.0
                zoomStartTime = 0.0
            } else {
                let vp = activeViewport
                let clampedCursor = min(max(cursorRatio, 0.0), 1.0)
                let anchorTime = vp.startTime + clampedCursor * vp.visibleDuration
                let targetZoom = 3.0
                let nextVis = vp.totalDuration / targetZoom
                let maxStart = max(vp.totalDuration - nextVis, 0.0)
                timelineZoom = targetZoom
                zoomStartTime = min(max(anchorTime - clampedCursor * nextVis, 0.0), maxStart)
            }
        }
    }

    private func handleHorizontalPan(deltaPoints: CGFloat, stageWidth: CGFloat) {
        guard engine.hasAnyTrackContent, timelineZoom > 1.005 else { return }
        let vp = activeViewport
        let secondsPerPoint = vp.visibleDuration / Double(max(stageWidth, 1.0))
        let nextStart = vp.startTime - Double(deltaPoints) * secondsPerPoint
        let maxStart = max(vp.totalDuration - vp.visibleDuration, 0.0)
        zoomStartTime = min(max(nextStart, 0.0), maxStart)
    }

    // MARK: - Ruler Well with Clean Musical / Round Time Intervals

    private func rulerWell(width: CGFloat, viewport: TimelineViewport, tickSpec: TimelineTickSpec) -> some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(rulerWellBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(podBorderColor, lineWidth: 1)
                )

            if engine.hasAnyTrackContent {
                // Hair-thin viewport scroll indicator along top edge ONLY when zoomed in
                if viewport.zoom > 1.02 {
                    let barW = max(width * CGFloat(1.0 / viewport.zoom), 18)
                    let barX = width * CGFloat(viewport.startTime / max(viewport.totalDuration, 0.001))
                    VStack(spacing: 0) {
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(Color.primary.opacity(0.05))
                                .frame(height: 2.5)
                            Capsule()
                                .fill(backingAccent.opacity(0.75))
                                .frame(width: min(barW, width), height: 2.5)
                                .offset(x: min(max(barX, 0), max(width - barW, 0)))
                        }
                        Spacer()
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .allowsHitTesting(false)
                }

                Canvas { context, size in
                    var majorPath = Path()
                    var minorPath = Path()

                    for t in tickSpec.majorTimes {
                        let x = viewport.x(for: t, width: size.width)
                        if x >= -2 && x <= size.width + 2 {
                            majorPath.move(to: CGPoint(x: x, y: size.height - 11))
                            majorPath.addLine(to: CGPoint(x: x, y: size.height - 1))
                        }

                        if tickSpec.minorStep > 0 {
                            var sub = t + tickSpec.minorStep
                            while sub < min(t + tickSpec.majorStep - 0.001, viewport.endTime + tickSpec.minorStep) {
                                let subX = viewport.x(for: sub, width: size.width)
                                if subX >= 0 && subX <= size.width {
                                    minorPath.move(to: CGPoint(x: subX, y: size.height - 6))
                                    minorPath.addLine(to: CGPoint(x: subX, y: size.height - 1))
                                }
                                sub += tickSpec.minorStep
                            }
                        }
                    }

                    context.stroke(majorPath, with: .color(Color.primary.opacity(0.24)), lineWidth: 1)
                    context.stroke(minorPath, with: .color(Color.primary.opacity(0.11)), lineWidth: 1)
                }
                .allowsHitTesting(false)

                ForEach(tickSpec.majorTimes, id: \.self) { t in
                    let x = viewport.x(for: t, width: width)
                    let rightReserve: CGFloat = viewport.zoom > 1.02 ? 78 : 34
                    if x >= -4 && x < width - rightReserve {
                        Text(formatRulerTime(t, showTenths: tickSpec.majorStep < 1.0))
                            .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .offset(x: max(x, 0) + (x < 4 ? 8 : 5), y: -4)
                            .allowsHitTesting(false)
                    }
                }

                // Subtle zoom indicator pill ONLY when zoomed in (click to snap back to 1.0x)
                if viewport.zoom > 1.02 {
                    HStack {
                        Spacer()
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                timelineZoom = 1.0
                                zoomStartTime = 0.0
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "plus.magnifyingglass")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(String(format: "%.1f×", viewport.zoom))
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                            }
                            .foregroundStyle(backingAccent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(backingAccent.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(L.t("触控板双指缩放/左右滑动 · 点击恢复全曲视图", "Pinch to zoom / two-finger scroll · Click to reset"))
                        .padding(.trailing, 8)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "timeline.selection")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(L.t("时间线就绪 · 导入伴奏或直接开始清唱录音", "Timeline Ready · Import a backing track or press R to record"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHoveringRuler = hovering
        }
        .pointerStyle(engine.hasAnyTrackContent && !engine.isRecording ? (isScrubbing ? .grabActive : .grabIdle) : .default)
        .gesture(scrubGesture(width: width, viewport: viewport))
    }

    // MARK: - Backing Track Well (Loaded Fluid Waveform vs. Prominent Hero Drop Card)

    @ViewBuilder
    private func backingWaveformWell(
        width: CGFloat,
        height: CGFloat,
        viewport: TimelineViewport,
        tickSpec: TimelineTickSpec
    ) -> some View {
        if engine.isLoadingBackingTrack {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(wellBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(backingAccent.opacity(0.35), lineWidth: 1)
                    )

                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L.t("正在解析伴奏音频与波形…", "Decoding backing audio & waveform…"))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        } else if engine.backingTrackName != nil, !engine.backingPeaks.isEmpty {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(wellBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(wellBorderColor, lineWidth: 1)
                    )

                laneVerticalGrid(width: width, viewport: viewport, tickSpec: tickSpec)

                if let clipSlice = visibleClipGeometry(
                    clipStart: 0,
                    clipDuration: engine.backingDuration,
                    viewport: viewport,
                    laneWidth: width
                ) {
                    WaveformRegionView(
                        peaks: engine.backingPeaks,
                        sliceStartFraction: clipSlice.startFrac,
                        sliceEndFraction: clipSlice.endFrac,
                        playedFractionInSlice: clipSlice.playedFrac,
                        color: engine.isBackingMuted ? .secondary : backingAccent,
                        badgeTitle: cleanedBackingDisplayName,
                        badgeIcon: "music.note",
                        colorScheme: colorScheme
                    )
                    .frame(width: clipSlice.width, height: max(height - 14, 60))
                    .offset(x: clipSlice.x)
                    .padding(.vertical, 7)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
            .pointerStyle(!engine.isRecording ? .link : .default)
            .gesture(scrubGesture(width: width, viewport: viewport))
        } else {
            emptyBackingHeroCard
        }
    }

    private var emptyBackingHeroCard: some View {
        let highlighted = isHoveringEmptyBacking || isDropTargeted

        return Button(action: onImportBacking) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                backingAccent.opacity(highlighted ? 0.14 : (colorScheme == .dark ? 0.08 : 0.055)),
                                wellBackground
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                highlighted ? backingAccent.opacity(0.82) : backingAccent.opacity(colorScheme == .dark ? 0.36 : 0.30),
                                style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])
                            )
                    )

                HStack(spacing: 16) {
                    ZStack {
                        Circle()
                            .fill(backingAccent.opacity(highlighted ? 0.22 : 0.14))
                            .frame(width: 46, height: 46)
                        Image(systemName: "waveform.badge.plus")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(backingAccent)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(L.t("导入伴奏音频", "Import Backing Track"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.primary)

                            Text("⌘O")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.07), in: Capsule())
                        }

                        Text(L.t("点击此处选择文件，或直接拖入 MP3 · WAV · M4A · FLAC", "Click anywhere here to browse, or drag & drop MP3 · WAV · M4A · FLAC"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(L.t("选择文件…", "Choose File…"))
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 17)
                    .padding(.vertical, 9)
                    .background(
                        Capsule()
                            .fill(backingAccent)
                            .shadow(color: backingAccent.opacity(0.35), radius: highlighted ? 8 : 4, y: 2)
                    )
                    .scaleEffect(highlighted ? 1.02 : 1.0)
                }
                .padding(.horizontal, 24)
            }
        }
        .buttonStyle(.plain)
        .disabled(engine.isRecording)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                isHoveringEmptyBacking = hovering
            }
        }
        .pointerStyle(.link)
    }

    // MARK: - Vocal Waveform Well

    private func vocalWaveformWell(
        width: CGFloat,
        height: CGFloat,
        viewport: TimelineViewport,
        tickSpec: TimelineTickSpec
    ) -> some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(wellBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            engine.isRecording ? liveRecordAccent.opacity(0.45) : wellBorderColor,
                            lineWidth: 1
                        )
                )

            laneVerticalGrid(width: width, viewport: viewport, tickSpec: tickSpec)

            if engine.isRecording {
                if let clipSlice = visibleClipGeometry(
                    clipStart: engine.recordingStartTime,
                    clipDuration: max(engine.recordingDuration, 0.05),
                    viewport: viewport,
                    laneWidth: width
                ) {
                    WaveformRegionView(
                        peaks: engine.liveRecordingPeaks,
                        sliceStartFraction: clipSlice.startFrac,
                        sliceEndFraction: clipSlice.endFrac,
                        playedFractionInSlice: 1.0,
                        color: liveRecordAccent,
                        badgeTitle: L.t("录制中 \(formatTime(engine.recordingDuration))", "REC \(formatTime(engine.recordingDuration))"),
                        badgeIcon: "record.circle.fill",
                        colorScheme: colorScheme
                    )
                    .frame(width: max(clipSlice.width, 6), height: max(height - 14, 60))
                    .offset(x: clipSlice.x)
                }
            } else if engine.hasRecordedVocal, !engine.recordedVocalPeaks.isEmpty {
                let isInactiveForPlayback = engine.isVocalMuted || engine.isMonitoring
                if let clipSlice = visibleClipGeometry(
                    clipStart: engine.recordedVocalStartTime,
                    clipDuration: engine.recordedVocalDuration,
                    viewport: viewport,
                    laneWidth: width
                ) {
                    WaveformRegionView(
                        peaks: engine.recordedVocalPeaks,
                        sliceStartFraction: clipSlice.startFrac,
                        sliceEndFraction: clipSlice.endFrac,
                        playedFractionInSlice: clipSlice.playedFrac,
                        color: isInactiveForPlayback ? .secondary : mintAccent,
                        badgeTitle: "\(L.t("人声", "Vocal")) · \(formatTime(engine.recordedVocalDuration))",
                        badgeIcon: "mic.fill",
                        colorScheme: colorScheme
                    )
                    .frame(width: max(clipSlice.width, 10), height: max(height - 14, 60))
                    .offset(x: clipSlice.x)
                }
            } else {
                ZStack {
                    Canvas { context, size in
                        var guide = Path()
                        guide.move(to: CGPoint(x: 16, y: size.height * 0.5))
                        guide.addLine(to: CGPoint(x: max(size.width - 16, 16), y: size.height * 0.5))
                        context.stroke(
                            guide,
                            with: .color(Color.primary.opacity(0.06)),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 5])
                        )
                    }

                    HStack(spacing: 8) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(engine.isMonitoring ? mintAccent : .secondary.opacity(0.6))

                        Text(
                            L.t(
                                "按 R 键或点击下方「开始录歌」录制人声，录完可独立调音量与剪辑",
                                "Press R or click Record below to capture your vocal take"
                            )
                        )
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(
                        Capsule()
                            .fill(colorScheme == .dark ? Color.white.opacity(0.03) : Color.black.opacity(0.025))
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .pointerStyle(engine.hasAnyTrackContent && !engine.isRecording ? .link : .default)
        .gesture(scrubGesture(width: width, viewport: viewport))
    }

    // MARK: - Hover Ghost Guide, Unified Playhead & Unified Trim Overlay

    private func hoverScrubPreview(
        x: CGFloat,
        width: CGFloat,
        viewport: TimelineViewport,
        stageHeight: CGFloat
    ) -> some View {
        let hoverTime = viewport.time(forX: x, width: width)
        let pillX = min(max(x, 26), max(width - 26, 26))

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.24 : 0.20))
                .frame(width: 1, height: max(stageHeight - 16, 10))
                .offset(x: x, y: 16)

            Text(formatTime(hoverTime))
                .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    Capsule()
                        .fill(.regularMaterial)
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                        )
                )
                .shadow(color: .black.opacity(0.14), radius: 4, y: 1)
                .position(x: pillX, y: 14)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func unifiedPlayhead(
        width: CGFloat,
        viewport: TimelineViewport,
        stageHeight: CGFloat
    ) -> some View {
        let x = viewport.x(for: engine.timelineCurrentTime, width: width)
        if x >= -2 && x <= width + 2 {
            let clampedX = min(max(x, 0), width)
            let pillX = min(max(clampedX, 28), max(width - 28, 28))

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(playheadColor)
                    .frame(width: isScrubbing ? 2.2 : 1.75, height: max(stageHeight - 10, 10))
                    .shadow(
                        color: colorScheme == .dark ? Color.black.opacity(0.65) : Color.white.opacity(0.8),
                        radius: 2,
                        x: 0,
                        y: 0
                    )
                    .offset(x: clampedX - (isScrubbing ? 1.1 : 0.875), y: 10)

                if isScrubbing {
                    Text(formatTime(engine.timelineCurrentTime))
                        .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(playheadColor)
                                .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
                        )
                        .position(x: pillX, y: 13)
                } else {
                    PlayheadPointerShape()
                        .fill(playheadColor)
                        .frame(width: isHoveringRuler ? 14 : 12, height: isHoveringRuler ? 16 : 14)
                        .shadow(color: .black.opacity(0.28), radius: 3, y: 1)
                        .offset(x: clampedX - (isHoveringRuler ? 7 : 6), y: 3)
                        .animation(.easeOut(duration: 0.12), value: isHoveringRuler)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func unifiedTrimOverlay(
        width: CGFloat,
        viewport: TimelineViewport,
        topY: CGFloat,
        height: CGFloat
    ) -> some View {
        let rawStartX = viewport.x(for: engine.trimStartTime, width: width)
        let rawEndX = viewport.x(for: engine.effectiveTrimEndTime, width: width)
        let clampedStartX = min(max(rawStartX, 0), width)
        let clampedEndX = min(max(rawEndX, clampedStartX), width)
        let dimColor = colorScheme == .dark ? Color.black.opacity(0.58) : Color.black.opacity(0.18)

        return ZStack(alignment: .topLeading) {
            if clampedStartX > 0 {
                UnevenRoundedRectangle(
                    topLeadingRadius: 12,
                    bottomLeadingRadius: 12,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 0
                )
                .fill(dimColor)
                .frame(width: clampedStartX, height: height)
                .allowsHitTesting(false)
            }

            if clampedEndX < width {
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 12,
                    topTrailingRadius: 12
                )
                .fill(dimColor)
                .frame(width: max(width - clampedEndX, 0), height: height)
                .offset(x: clampedEndX)
                .allowsHitTesting(false)
            }

            if clampedEndX > clampedStartX {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.85), lineWidth: 1.5)
                    .frame(width: max(clampedEndX - clampedStartX, 4), height: height)
                    .offset(x: clampedStartX)
                    .allowsHitTesting(false)
            }

            if rawStartX >= -8 && rawStartX <= width + 8 {
                trimHandle(isLeft: true, height: height)
                    .offset(x: min(max(rawStartX - 8, 0), max(width - 16, 0)))
                    .pointerStyle(.frameResize(position: .leading))
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("timelineStage"))
                            .onChanged { value in
                                engine.setTrimStart(viewport.time(forX: value.location.x, width: width))
                            }
                    )
            }

            if rawEndX >= -8 && rawEndX <= width + 8 {
                trimHandle(isLeft: false, height: height)
                    .offset(x: min(max(rawEndX - 8, 0), max(width - 16, 0)))
                    .pointerStyle(.frameResize(position: .trailing))
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("timelineStage"))
                            .onChanged { value in
                                engine.setTrimEnd(viewport.time(forX: value.location.x, width: width))
                            }
                    )
            }
        }
        .offset(y: topY)
    }

    private func trimHandle(isLeft: Bool, height: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(Color.orange)
                .frame(width: 2.5, height: height)

            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.orange)
                .frame(width: 13, height: 36)
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                .overlay(
                    Image(systemName: isLeft ? "chevron.compact.right" : "chevron.compact.left")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                )
        }
        .frame(width: 16, height: height)
        .contentShape(Rectangle())
    }

    // MARK: - Trim Bar & Exported Banner

    private var trimControlBar: some View {
        HStack(spacing: 8) {
            Button {
                engine.setTrimStartAtPlayhead()
            } label: {
                Label(L.t("设为起点", "Set In"), systemImage: "arrow.right.to.line")
            }
            .controlSize(.small)
            .help(L.t("将当前播放头设为裁剪起点 (I)", "Set trim start at playhead (I)"))

            Button {
                engine.setTrimEndAtPlayhead()
            } label: {
                Label(L.t("设为终点", "Set Out"), systemImage: "arrow.left.to.line")
            }
            .controlSize(.small)
            .help(L.t("将当前播放头设为裁剪终点 (O)", "Set trim end at playhead (O)"))

            Text(L.t("保留区间 ", "Range ") + "\(formatTime(engine.trimStartTime)) – \(formatTime(engine.effectiveTrimEndTime))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            Spacer()

            if engine.canUndoTrim {
                Button {
                    engine.undoTrim()
                } label: {
                    Label(L.t("撤销", "Undo"), systemImage: "arrow.uturn.backward")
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
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.orange.opacity(colorScheme == .dark ? 0.12 : 0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
                )
        )
    }

    private func exportedBanner(url: URL) -> some View {
        HStack(spacing: 10) {
            Label(
                L.t("已导出：\(url.lastPathComponent)", "Exported: \(url.lastPathComponent)"),
                systemImage: "checkmark.circle.fill"
            )
            .font(.callout)
            .foregroundStyle(mintAccent)
            .lineLimit(1)
            .truncationMode(.middle)

            Spacer()

            Button(L.t("在 Finder 中显示", "Show in Finder")) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(mintAccent.opacity(colorScheme == .dark ? 0.11 : 0.08))
        )
    }

    // MARK: - Grid, Scrubbing & Viewport Geometry Helpers

    private struct VisibleClipSlice {
        let x: CGFloat
        let width: CGFloat
        let startFrac: Double
        let endFrac: Double
        let playedFrac: Double
    }

    private func visibleClipGeometry(
        clipStart: TimeInterval,
        clipDuration: TimeInterval,
        viewport: TimelineViewport,
        laneWidth: CGFloat
    ) -> VisibleClipSlice? {
        guard clipDuration > 0.001 else { return nil }
        let clipEnd = clipStart + clipDuration
        let visStart = max(clipStart, viewport.startTime)
        let visEnd = min(clipEnd, viewport.endTime)
        guard visEnd > visStart else { return nil }

        let x0 = max(viewport.x(for: visStart, width: laneWidth), 0)
        let x1 = min(viewport.x(for: visEnd, width: laneWidth), laneWidth)
        let w = max(x1 - x0, 6)

        let startFrac = min(max((visStart - clipStart) / clipDuration, 0), 1)
        let endFrac = min(max((visEnd - clipStart) / clipDuration, startFrac + 0.0001), 1)

        let playTime = engine.timelineCurrentTime
        let playedFrac: Double
        if playTime <= visStart {
            playedFrac = 0
        } else if playTime >= visEnd {
            playedFrac = 1
        } else {
            playedFrac = (playTime - visStart) / max(visEnd - visStart, 0.0001)
        }

        return VisibleClipSlice(
            x: x0,
            width: w,
            startFrac: startFrac,
            endFrac: endFrac,
            playedFrac: playedFrac
        )
    }

    private func laneVerticalGrid(width: CGFloat, viewport: TimelineViewport, tickSpec: TimelineTickSpec) -> some View {
        Canvas { context, size in
            var path = Path()
            if engine.hasAnyTrackContent {
                for t in tickSpec.majorTimes where t > 0 {
                    let x = viewport.x(for: t, width: size.width)
                    if x >= 0 && x <= size.width {
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: size.height))
                    }
                }
            } else {
                let divisions = max(Int(width / 110), 4)
                for idx in 1..<divisions {
                    let x = size.width * CGFloat(idx) / CGFloat(divisions)
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                }
            }
            context.stroke(path, with: .color(gridLineColor), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }

    private func scrubGesture(width: CGFloat, viewport: TimelineViewport) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("timelineStage"))
            .onChanged { value in
                guard engine.hasAnyTrackContent, !engine.isRecording else { return }
                if !isScrubbing {
                    isScrubbing = true
                }
                engine.seekTimeline(to: viewport.time(forX: value.location.x, width: width))
            }
            .onEnded { _ in
                isScrubbing = false
            }
    }

    private func shouldShowHoverScrub(at point: CGPoint, backingHeight: CGFloat) -> Bool {
        if engine.backingTrackName == nil {
            let backingTop = rulerHeight + rowGap
            let backingBottom = backingTop + backingHeight
            if point.y >= backingTop && point.y <= backingBottom {
                return false
            }
        }
        return true
    }

    private var cleanedBackingDisplayName: String {
        guard let raw = engine.backingTrackName else {
            return L.t("伴奏轨", "Backing Track")
        }
        let cleaned = LRCParser.cleanTrackQuery(from: raw)
        return cleaned.isEmpty ? raw : cleaned
    }

    private var shortPitchBadge: String {
        let s = engine.backingPitchSemitones
        if let baseKey = engine.trackKeyAnalysis?.detectedKey {
            if s == 0 {
                return L.t("\(baseKey.shortName) 原调", "\(baseKey.shortName) Orig")
            }
            let target = baseKey.transposed(by: s).shortName
            let sign = s > 0 ? "+\(s)" : "\(s)"
            return "\(target) (\(sign))"
        }
        if s == 0 { return L.t("原调", "Orig") }
        return s > 0 ? "+\(s) st" : "\(s) st"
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

    private var vocalTrackSubtitle: String {
        if engine.isRecording {
            return L.t("实时波形采集中 · 按 R 完成录制", "Recording live vocal · Press R to finish")
        }
        if engine.hasRecordedVocal {
            return engine.isMonitoring
                ? L.t("已录 \(formatTime(engine.recordedVocalDuration)) · 监听开启时自动静音", "Recorded \(formatTime(engine.recordedVocalDuration)) · Muted while monitoring")
                : L.t("已录 \(formatTime(engine.recordedVocalDuration)) · 空格回放混音", "Recorded \(formatTime(engine.recordedVocalDuration)) · Space to review mix")
        }
        if engine.isMonitoring {
            return L.t("实时耳返已开启 · 按 R 随时开录", "Live monitor ON · Press R to record")
        }
        return L.t("尚未录音 · 按 R 开始录歌", "No take yet · Press R to record")
    }

    private func computeTickSpec(width: CGFloat, viewport: TimelineViewport) -> TimelineTickSpec {
        let visDuration = max(viewport.visibleDuration, 0.5)
        let targetMajorCount = max(Double(width / 108.0), 3.0)
        let rawStep = visDuration / targetMajorCount

        let candidates: [(major: TimeInterval, minor: TimeInterval)] = [
            (0.5, 0.1),
            (1, 0.25),
            (2, 0.5),
            (5, 1),
            (10, 2),
            (15, 5),
            (30, 10),
            (60, 15),
            (120, 30),
            (300, 60)
        ]

        let chosen = candidates.first(where: { $0.major >= rawStep }) ?? (300, 60)
        let firstTick = max(floor(viewport.startTime / chosen.major) * chosen.major, 0)
        var times: [TimeInterval] = []
        var t = firstTick
        let limit = viewport.endTime + chosen.major
        while t <= limit {
            times.append(t)
            t += chosen.major
        }
        return TimelineTickSpec(
            majorStep: chosen.major,
            minorStep: chosen.minor,
            majorTimes: times
        )
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded(.down)), 0)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private func formatRulerTime(_ seconds: TimeInterval, showTenths: Bool = false) -> String {
        let clamped = max(seconds, 0)
        if showTenths {
            let mins = Int(clamped) / 60
            let secs = clamped - Double(mins * 60)
            return String(format: "%d:%04.1f", mins, secs)
        }
        let total = Int(clamped.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct TimelineViewport {
    let totalDuration: TimeInterval
    let zoom: Double
    let startTime: TimeInterval

    var visibleDuration: TimeInterval {
        max(totalDuration / max(zoom, 1.0), 0.1)
    }

    var endTime: TimeInterval {
        min(startTime + visibleDuration, totalDuration)
    }

    func x(for time: TimeInterval, width: CGFloat) -> CGFloat {
        width * CGFloat((time - startTime) / visibleDuration)
    }

    func time(forX x: CGFloat, width: CGFloat) -> TimeInterval {
        let ratio = min(max(Double(x / max(width, 1)), 0.0), 1.0)
        return min(max(startTime + ratio * visibleDuration, 0.0), totalDuration)
    }
}

private struct TimelineTickSpec {
    let majorStep: TimeInterval
    let minorStep: TimeInterval
    let majorTimes: [TimeInterval]
}

/// Zero-hit-test AppKit bridge that forwards two-finger trackpad pinch (`magnify`),
/// double-tap (`smartMagnify`), and horizontal two-finger scroll (`scrollWheel`) over the timeline stage
/// without intercepting any mouse clicks or scrub/trim drag gestures.
private struct TimelineTrackpadBridge: NSViewRepresentable {
    var onMagnify: (Double, Double) -> Void
    var onSmartMagnify: (Double) -> Void
    var onHorizontalPan: (CGFloat) -> Void

    final class MonitorView: NSView {
        var onMagnify: ((Double, Double) -> Void)?
        var onSmartMagnify: ((Double) -> Void)?
        var onHorizontalPan: ((CGFloat) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil && monitor == nil {
                installMonitor()
            } else if window == nil, let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        isolated deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        private func installMonitor() {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .smartMagnify, .scrollWheel]) { [weak self] event in
                guard let self,
                      let win = self.window,
                      event.window === win else {
                    return event
                }
                let localPt = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(localPt), self.bounds.width > 1 else {
                    return event
                }
                let cursorRatio = Double(localPt.x / self.bounds.width)

                switch event.type {
                case .magnify:
                    self.onMagnify?(Double(event.magnification), cursorRatio)
                    return nil
                case .smartMagnify:
                    self.onSmartMagnify?(cursorRatio)
                    return nil
                case .scrollWheel:
                    let rawDX: CGFloat
                    if abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY) {
                        rawDX = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : event.scrollingDeltaX * 10.0
                    } else if event.modifierFlags.contains(.shift) {
                        rawDX = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10.0
                    } else {
                        return event
                    }
                    if abs(rawDX) > 0.05 {
                        self.onHorizontalPan?(rawDX)
                        return nil
                    }
                    return event
                default:
                    return event
                }
            }
        }
    }

    func makeNSView(context: Context) -> MonitorView {
        let v = MonitorView()
        v.onMagnify = onMagnify
        v.onSmartMagnify = onSmartMagnify
        v.onHorizontalPan = onHorizontalPan
        return v
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.onMagnify = onMagnify
        nsView.onSmartMagnify = onSmartMagnify
        nsView.onHorizontalPan = onHorizontalPan
    }
}

private struct PlayheadPointerShape: Shape {
    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path()
        let r: CGFloat = 3.0
        let shoulderY = rect.maxY * 0.60

        path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + r),
            control: CGPoint(x: rect.maxX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: shoulderY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: shoulderY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + r, y: rect.minY),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}

/// High-definition zoom-adaptive waveform region view:
/// Slices `[sliceStartFraction ..< sliceEndFraction]` from the 960-bucket peak buffer and max-pools into
/// crisp rounded studio bars so pinching in reveals fine breath & syllable detail without visual clutter.
private struct WaveformRegionView: View {
    let peaks: [Float]
    let sliceStartFraction: Double
    let sliceEndFraction: Double
    let playedFractionInSlice: Double
    let color: Color
    let badgeTitle: String
    let badgeIcon: String
    let colorScheme: ColorScheme

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let clampedProgress = min(max(playedFractionInSlice, 0), 1)
            let playedWidth = width * CGFloat(clampedProgress)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(color.opacity(colorScheme == .dark ? 0.11 : 0.08))

                if playedWidth > 1 {
                    Rectangle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    color.opacity(colorScheme == .dark ? 0.22 : 0.15),
                                    color.opacity(colorScheme == .dark ? 0.13 : 0.09)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: playedWidth)
                }

                Canvas { context, size in
                    guard !peaks.isEmpty else { return }
                    let totalPeaks = peaks.count
                    let fStart = min(max(sliceStartFraction, 0.0), 1.0)
                    let fEnd = min(max(sliceEndFraction, fStart + 0.0001), 1.0)

                    let inset: CGFloat = 6
                    let drawWidth = max(size.width - inset * 2, 1)
                    let rawSpan = max((fEnd - fStart) * Double(totalPeaks), 1.0)
                    let maxScreenBars = min(max(Int(drawWidth / 4.2), 16), 240)
                    let barCount = min(max(Int(rawSpan.rounded(.up)), 1), maxScreenBars)

                    let barStep = drawWidth / CGFloat(barCount)
                    let midY = size.height * 0.52
                    let maxHalfH = size.height * 0.39
                    let splitX = size.width * CGFloat(clampedProgress)

                    var centerLine = Path()
                    centerLine.move(to: CGPoint(x: inset, y: midY))
                    centerLine.addLine(to: CGPoint(x: size.width - inset, y: midY))
                    context.stroke(centerLine, with: .color(color.opacity(0.16)), lineWidth: 0.6)

                    var playedPath = Path()
                    var upcomingPath = Path()

                    for b in 0..<barCount {
                        let b0 = fStart + (fEnd - fStart) * (Double(b) / Double(barCount))
                        let b1 = fStart + (fEnd - fStart) * (Double(b + 1) / Double(barCount))
                        let i0 = min(max(Int((b0 * Double(totalPeaks)).rounded(.down)), 0), totalPeaks - 1)
                        let i1 = min(max(Int((b1 * Double(totalPeaks)).rounded(.up)), i0 + 1), totalPeaks)

                        var peakVal: Float = 0
                        for idx in i0..<i1 {
                            if peaks[idx] > peakVal { peakVal = peaks[idx] }
                        }

                        let amp = CGFloat(min(max(peakVal, 0), 1))
                        let h = max(amp * maxHalfH, 1.6)
                        let x = inset + CGFloat(b) * barStep + barStep * 0.5
                        if x <= splitX {
                            playedPath.move(to: CGPoint(x: x, y: midY - h))
                            playedPath.addLine(to: CGPoint(x: x, y: midY + h))
                        } else {
                            upcomingPath.move(to: CGPoint(x: x, y: midY - h))
                            upcomingPath.addLine(to: CGPoint(x: x, y: midY + h))
                        }
                    }

                    let strokeStyle = StrokeStyle(
                        lineWidth: min(max(barStep * 0.54, 1.45), 3.4),
                        lineCap: .round
                    )

                    context.stroke(
                        upcomingPath,
                        with: .color(color.opacity(colorScheme == .dark ? 0.38 : 0.34)),
                        style: strokeStyle
                    )

                    context.stroke(
                        playedPath,
                        with: .linearGradient(
                            Gradient(colors: [
                                color.opacity(0.98),
                                color.opacity(0.84)
                            ]),
                            startPoint: CGPoint(x: 0, y: midY - maxHalfH),
                            endPoint: CGPoint(x: 0, y: midY + maxHalfH)
                        ),
                        style: strokeStyle
                    )
                }

                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(color.opacity(colorScheme == .dark ? 0.42 : 0.30), lineWidth: 1)

                if width > 96 {
                    HStack(spacing: 4) {
                        Image(systemName: badgeIcon)
                            .font(.system(size: 9, weight: .bold))
                        Text(badgeTitle)
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.90) : color)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule()
                            .fill(
                                colorScheme == .dark
                                    ? Color.black.opacity(0.45)
                                    : Color.white.opacity(0.82)
                            )
                    )
                    .padding(.leading, 8)
                    .padding(.top, 6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .allowsHitTesting(false)
    }
}
