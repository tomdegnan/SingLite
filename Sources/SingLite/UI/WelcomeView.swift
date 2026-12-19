import AppKit
import SwiftUI

struct WelcomeView: View {
    @Bindable var engine: VocalMonitorEngine
    let onDismiss: () -> Void

    private var L: AppLanguage { engine.language }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                if let appIcon = NSApp.applicationIconImage {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 76, height: 76)
                        .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
                }

                Text("SingLite")
                    .font(.largeTitle.weight(.bold))

                Text(L.t(
                    "超低延迟 macOS 贴唱录歌与人声监听工作室",
                    "Ultra-low-latency vocal monitor & karaoke studio for macOS"
                ))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
            .padding(.top, 28)
            .padding(.horizontal, 28)
            .padding(.bottom, 22)

            VStack(alignment: .leading, spacing: 16) {
                featureRow(
                    icon: "headphones",
                    tint: .green,
                    title: L.t("戴上有线耳机，近零延迟实时监听", "Ultra-Low-Latency Monitoring"),
                    subtitle: L.t(
                        "CoreAudio HAL 直通架构（约 6 ms 往返），内置 0 延迟混响、压缩、降噪、齿音消除与回声。",
                        "Direct CoreAudio HAL (~6 ms on wired headphones) with 0 ms Apple reverb, compressor, noise reduction & de-esser."
                    )
                )

                featureRow(
                    icon: "waveform",
                    tint: .blue,
                    title: L.t("双轨贴唱、升降调与轻量裁剪", "2-Track Backing, Pitch Shift & Trim"),
                    subtitle: L.t(
                        "拖入伴奏即可 ±6 半音升降调、实时波形录歌、录后调人声/伴奏比例并导出 M4A 或 24-bit WAV。",
                        "Drop any backing track, shift key ±6 semitones, record live waveforms, trim clips, and export M4A or 24-bit WAV."
                    )
                )

                featureRow(
                    icon: "text.quote",
                    tint: .orange,
                    title: L.t("同步歌词与单键快捷键", "Synced Lyrics & DAW Shortcuts"),
                    subtitle: L.t(
                        "按 ⌘L 打开 LRCLIB 同步歌词；M 监听、R 录歌、Space 播停，一切顺手直觉。",
                        "Press ⌘L for LRCLIB synced lyrics. Use M to monitor, R to record, and Space to play/pause."
                    )
                )
            }
            .padding(.horizontal, 32)

            Spacer(minLength: 20)

            Divider()

            HStack(spacing: 12) {
                Picker("", selection: $engine.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.pickerLabel).tag(lang)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
                .controlSize(.small)

                Spacer()

                if engine.permissionState == .unknown {
                    Button {
                        Task {
                            await engine.requestMicrophonePermissionFromWelcome()
                            onDismiss()
                        }
                    } label: {
                        Text(L.t("授权麦克风并开始", "Allow Mic & Get Started"))
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button {
                        onDismiss()
                    } label: {
                        Text(L.t("开始使用", "Get Started"))
                            .frame(minWidth: 100)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .frame(width: 500, height: 470)
    }

    private func featureRow(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
