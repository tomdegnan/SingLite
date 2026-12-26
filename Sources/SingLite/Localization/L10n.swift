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
        case .modernPop: t("现代流行", "Modern Pop")
        case .airyDoubler: t("空气双轨", "Airy Doubler")
        case .warmTape: t("温暖磁带", "Warm Tape")
        case .brat: t("brat 电音", "brat Club")
        case .studio: t("贴耳录音间", "Vocal Booth")
        case .liveSession: t("现场录音室", "Live Session")
        case .dry: t("纯净干声", "Pure Dry")
        }
    }

    func presetSubtitle(_ preset: VocalPreset) -> String {
        switch preset {
        case .modernPop:
            t(
                "胸腔补厚 + 去耳机麦生硬感 + 空气感提亮 + 润泽板式混响",
                "Chest warmth + mic harshness cut + 9.2kHz Air + lush studio Plate"
            )
        case .airyDoubler:
            t(
                "欧美独立流行风：细腻气息 + MicroShift 立体声双轨加厚",
                "Indie-pop vocal sheen + modulated stereo Micro-Doubler width"
            )
        case .warmTape:
            t(
                "R&B / 叙事慢歌：电子管温暖密度 + 木质混响室（Chamber）包裹感",
                "R&B / Soul tube saturation + warm Abbey Road-style Chamber"
            )
        case .brat:
            t(
                "Charli XCX 俱乐部电音：零速硬电音修音 + 失真咬字 + 宽体合成双轨",
                "Charli XCX hyperpop club chain: 0-ms Hard Auto-Pitch + club grit + wide synth doubler"
            )
        case .studio:
            t(
                "清澈近场收音：自然均衡修饰 + 紧致录音棚短反射",
                "Intimate close-mic vocal booth + tight natural room reflection"
            )
        case .liveSession:
            t(
                "Live Lounge 棚内现场：通透立体空间支撑，舒展不轰头",
                "Live Lounge session hall + open stereo tail without low-mid boom"
            )
        case .dry:
            t(
                "无空间效果，零染色原始参考监听",
                "Uncolored zero-FX reference monitoring"
            )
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
