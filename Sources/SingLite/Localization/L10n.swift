import Foundation
import SingLiteCore

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case zh
    case en

    var id: String { rawValue }

    var isEnglish: Bool {
        switch self {
        case .en:
            return true
        case .zh:
            return false
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return !preferred.hasPrefix("zh")
        }
    }

    var pickerLabel: String {
        switch self {
        case .system: isEnglish ? "System" : "跟随系统"
        case .zh: "中文"
        case .en: "English"
        }
    }

    @inline(__always)
    func t(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
    }

    func presetTitle(_ preset: VocalPreset) -> String {
        switch preset {
        case .ktv: t("经典 KTV", "Classic KTV")
        case .concert: t("演唱会", "Concert")
        case .studio: t("录音棚", "Studio")
        case .ballad: t("抒情", "Ballad")
        case .dry: t("干声", "Dry")
        }
    }

    func presetSubtitle(_ preset: VocalPreset) -> String {
        switch preset {
        case .ktv: t("Apple 大厅混响 + 柔和立体声回声", "Apple Hall Reverb + warm stereo echo")
        case .concert: t("大场馆宽广混响 + 舞台尾音", "Spacious concert hall + stage tail")
        case .studio: t("紧致贴耳房间混响 + 轻度润色", "Tight vocal room + subtle polish")
        case .ballad: t("丝滑板式混响（Plate）+ 温暖回声", "Silky studio Plate reverb + soft echo")
        case .dry: t("无混响无回声，纯净监听", "Pure dry vocal monitoring")
        }
    }

    func exportFormatTitle(_ format: ExportAudioFormat) -> String {
        switch format {
        case .m4a: t("M4A（高质量 AAC，体积小）", "M4A (256 kbps AAC, compact)")
        case .wav: t("WAV（无损 24-bit，适合进 Logic）", "WAV (Lossless 24-bit PCM)")
        }
    }

    func exportContentTitle(_ content: ExportAudioContent) -> String {
        switch content {
        case .fullMix: t("伴奏 + 人声成品", "Backing + Vocal Mix")
        case .vocalOnly: t("仅导出人声轨", "Vocal Stem Only")
        }
    }

    func formattedOutputVolume(_ settings: VocalSettings) -> String {
        if settings.outputVolume <= 0.005 {
            return t("静音", "Mute")
        }
        return "\(Int((settings.outputVolume * 100).rounded()))%"
    }
}
