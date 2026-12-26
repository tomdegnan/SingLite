import SingLiteCore
import SwiftUI

/// Compact, zero-bloat popover for finding a comfortable singing key:
/// 1) 5-second a cappella hum/chorus matcher (YIN pitch + chroma correlation)
/// 2) Instant 14-second chorus loop preview with <20ms mid-beat key switching
struct KeyFinderPopoverView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var engine: VocalMonitorEngine

    private var L: AppLanguage { engine.language }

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

    private var cardSurface: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.055)
            : Color.black.opacity(0.035)
    }

    private var cardBorder: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.09)
            : Color.black.opacity(0.07)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            humToMatchCard

            instantChorusPreviewCard
        }
        .padding(15)
        .frame(width: 348)
    }

    // MARK: - Header: Detected Original Key -> Current Target Key

    private var headerSection: some View {
        HStack(spacing: 8) {
            Label(L.t("智能找调助手", "Smart Key Finder"), systemImage: "wand.and.stars")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)

            Spacer()

            if let baseKey = engine.trackKeyAnalysis?.detectedKey {
                let targetKey = baseKey.transposed(by: engine.backingPitchSemitones)
                HStack(spacing: 4) {
                    Text(baseKey.shortName)
                        .foregroundStyle(.secondary)
                    if engine.backingPitchSemitones != 0 {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.tertiary)
                        Text("\(targetKey.shortName) (\(signedSemitones(engine.backingPitchSemitones)))")
                            .foregroundStyle(backingAccent)
                    } else {
                        Text(L.t("原调", "Original"))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(backingAccent.opacity(0.12), in: Capsule())
            }
        }
    }

    // MARK: - Card 1: 5-Second A-Cappella Hum / Sing Matcher

    private var humToMatchCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "mic.and.signal.meter.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(mintAccent)
                Text(L.t("方式 1：清唱一句自动配调", "1. Sing A Cappella to Auto-Match"))
                    .font(.system(size: 12.5, weight: .semibold))
            }

            Text(L.t(
                "不播伴奏，用你最舒服、不费嗓子的高度清唱两句副歌（约 5 秒），自动推算适合你的升降调。",
                "Without music, sing 2 lines of the chorus in your most comfortable voice (~5s) to auto-detect your key."
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if engine.isListeningForKeyMatch {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        ProgressView(value: engine.keyMatchProgress, total: 1.0)
                            .progressViewStyle(.linear)
                            .tint(mintAccent)

                        if let note = engine.liveDetectedNoteName {
                            Text("♪ \(note)")
                                .font(.system(size: 11.5, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(mintAccent)
                                .frame(minWidth: 40, alignment: .trailing)
                        } else {
                            Text(L.t("请开唱…", "Sing…"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        if engine.keyMatchProgress > 0.36 {
                            Button(L.t("唱好了，立即计算", "Compute Now")) {
                                engine.finishHumKeyMatchingEarly()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(mintAccent)
                            .controlSize(.small)
                        }

                        Button(L.t("取消", "Cancel")) {
                            engine.cancelHumKeyMatching()
                        }
                        .controlSize(.small)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Button {
                        engine.startHumKeyMatching()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "waveform.and.mic")
                            Text(engine.keyRecommendation == nil ? L.t("开始清唱测调 (5秒)", "Listen 5s & Match") : L.t("重新清唱测调", "Re-test Voice"))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(mintAccent)
                    .controlSize(.regular)
                }
            }

            if let rec = engine.keyRecommendation, !engine.isListeningForKeyMatch {
                recommendationBanner(rec)
            } else if let hint = engine.keyMatchHintMessage, !engine.isListeningForKeyMatch {
                Text(hint)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(cardSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(cardBorder, lineWidth: 1)
                )
        )
    }

    private func recommendationBanner(_ rec: KeyRecommendation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    engine.selectKeyInFinder(rec.recommendedSemitones)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10, weight: .bold))
                        Text(recommendationTitle(for: rec.recommendedSemitones, isPrimary: true))
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(
                                engine.backingPitchSemitones == rec.recommendedSemitones
                                    ? mintAccent
                                    : mintAccent.opacity(0.16)
                            )
                    )
                    .foregroundStyle(
                        engine.backingPitchSemitones == rec.recommendedSemitones
                            ? (colorScheme == .dark ? Color.black : Color.white)
                            : mintAccent
                    )
                }
                .buttonStyle(.plain)

                if let alt = rec.alternativeSemitones {
                    Button {
                        engine.selectKeyInFinder(alt)
                    } label: {
                        Text(recommendationTitle(for: alt, isPrimary: false))
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(
                                        engine.backingPitchSemitones == alt
                                            ? backingAccent
                                            : Color.primary.opacity(0.07)
                                    )
                            )
                            .foregroundStyle(
                                engine.backingPitchSemitones == alt
                                    ? Color.white
                                    : .secondary
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(L.t(
                "检测到你刚才的舒适音域：\(rec.minNoteName) – \(rec.maxNoteName)，点下方高潮试唱验证一下手感",
                "Detected comfortable notes: \(rec.minNoteName) – \(rec.maxNoteName). Try the chorus loop below to confirm!"
            ))
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Card 2: Instant 14-Second Chorus Loop Sing-Along

    private var instantChorusPreviewCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "repeat.circle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(backingAccent)
                Text(L.t("方式 2：高潮段循环秒切试唱", "2. Instant Chorus Loop Try-Out"))
                    .font(.system(size: 12.5, weight: .semibold))

                Spacer()

                if engine.isSwitchingChorusKey || engine.isPitchShifting {
                    ProgressView()
                        .controlSize(.mini)
                }
            }

            HStack(spacing: 8) {
                Button {
                    engine.toggleChorusPreview()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: engine.isPreviewingChorus ? "stop.fill" : "play.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text(
                            engine.isPreviewingChorus
                                ? L.t("停止试唱高潮", "Stop Chorus Loop")
                                : L.t("循环试唱高潮 (\(formatTime(engine.chorusPreviewStartTime)))", "Loop Chorus (\(formatTime(engine.chorusPreviewStartTime)))")
                        )
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(engine.isPreviewingChorus ? .orange : backingAccent)
                .controlSize(.regular)

                Button(L.t("用当前段", "Here")) {
                    engine.useCurrentPlayheadAsChorusWindow()
                }
                .controlSize(.regular)
                .help(L.t("改用时间线当前播放头所在的 14 秒片段来循环试调", "Loop 14 seconds starting from the current timeline playhead"))
            }

            // Instant clickable -6 ... +6 semitone strip
            VStack(spacing: 5) {
                HStack(spacing: 3) {
                    ForEach(-6...6, id: \.self) { st in
                        semitoneChip(st)
                    }
                }

                HStack {
                    Text(L.t("← 降调（高音更省力）", "← Lower (easier high notes)"))
                    Spacer()
                    if engine.backingPitchSemitones != 0 {
                        Button(L.t("回原调", "Reset 0")) {
                            engine.selectKeyInFinder(0)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(backingAccent)
                    }
                    Spacer()
                    Text(L.t("升调（低音更亮）→", "Higher (brighter lows) →"))
                }
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(cardSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            engine.isPreviewingChorus ? backingAccent.opacity(0.45) : cardBorder,
                            lineWidth: 1
                        )
                )
        )
    }

    private func semitoneChip(_ st: Int) -> some View {
        let isSelected = engine.backingPitchSemitones == st
        let isRecommended = engine.keyRecommendation?.recommendedSemitones == st

        return Button {
            engine.selectKeyInFinder(st)
        } label: {
            VStack(spacing: 1) {
                Text(st == 0 ? "0" : (st > 0 ? "+\(st)" : "\(st)"))
                    .font(.system(size: 10, weight: isSelected ? .bold : .medium, design: .rounded).monospacedDigit())

                Circle()
                    .fill(isRecommended ? mintAccent : Color.clear)
                    .frame(width: 3.5, height: 3.5)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isSelected
                            ? backingAccent
                            : (st == 0 ? Color.primary.opacity(0.09) : Color.primary.opacity(0.045))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isRecommended && !isSelected ? mintAccent.opacity(0.75) : Color.clear,
                                lineWidth: 1
                            )
                    )
            )
            .foregroundStyle(isSelected ? Color.white : (st == 0 ? .primary : .secondary))
        }
        .buttonStyle(.plain)
    }

    private func recommendationTitle(for st: Int, isPrimary: Bool) -> String {
        let prefix = isPrimary ? L.t("推荐 ", "Best ") : L.t("备选 ", "Alt ")
        let stLabel = st == 0 ? L.t("原调", "Orig") : "\(signedSemitones(st)) st"
        if let baseKey = engine.trackKeyAnalysis?.detectedKey {
            let target = baseKey.transposed(by: st).shortName
            return "\(prefix)\(stLabel) (\(target))"
        }
        return "\(prefix)\(stLabel)"
    }

    private func signedSemitones(_ st: Int) -> String {
        st > 0 ? "+\(st)" : "\(st)"
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded(.down)), 0)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
