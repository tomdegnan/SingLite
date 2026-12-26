import Foundation

public enum BufferSizeOption: Int, CaseIterable, Identifiable, Sendable {
    case frames32 = 32
    case frames64 = 64
    case frames128 = 128

    public var id: Int { rawValue }

    public var frames: UInt32 { UInt32(rawValue) }

    public var label: String {
        switch self {
        case .frames32: "32"
        case .frames64: "64"
        case .frames128: "128"
        }
    }
}

public struct VocalToneProfile: Equatable, Sendable {
    /// Gentle high-pass cutoff in Hz (removes rumble while preserving full vocal chest warmth).
    public let hpfHz: Float
    /// 185 Hz lower-mid chest warmth boost (compensates thin EarPods / headset mic pickup).
    public let bodyWarmthDB: Float
    /// 380 Hz desk-reflection / boxiness cleanup (cleans MacBook Pro built-in mic desk bounce).
    public let boxyCutDB: Float
    /// 2.25 kHz harshness / "phone-mic" nasal resonance softener (<= 0 dB).
    public let harshnessCutDB: Float
    /// 9.2 kHz condenser-style "Air Band" high-shelf shimmer, placed pre-De-Esser.
    public let airShelfDB: Float
    /// Subtle Class-A tube/tape even-harmonic saturation drive (0 = clean bypass).
    public let warmthDrive: Float
    /// Subtle Eventide/MicroShift-style stereo vocal doubler mix (wraps mono mic in 3D width).
    public let microDoublerMix: Float
    /// 0-ms hard electronic pitch quantizer strength (`0.0` = pure natural voice, `1.0` = Charli XCX `brat` club snap).
    public let hardTuneStrength: Float
    /// Enables 2-stage serial compression (fast 1176 peak catcher -> smooth LA-2A optical leveler).
    public let usesSerialOpticalStage: Bool
}

public enum VocalPreset: String, CaseIterable, Identifiable, Sendable {
    case modernPop
    case airyDoubler
    case warmTape
    case brat
    case studio
    case liveSession
    case dry

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .modernPop: "现代流行"
        case .airyDoubler: "空气双轨"
        case .warmTape: "温暖磁带"
        case .brat: "brat 电音"
        case .studio: "贴耳录音间"
        case .liveSession: "现场录音室"
        case .dry: "纯净干声"
        }
    }

    public var subtitle: String {
        switch self {
        case .modernPop: "胸腔补厚 + 去耳机麦生硬感 + 空气感提亮 + 润泽板式混响"
        case .airyDoubler: "欧美独立流行风：细腻气息 + MicroShift 立体声双轨加厚"
        case .warmTape: "R&B / 叙事慢歌：电子管温暖密度 + 木质混响室（Chamber）包裹感"
        case .brat: "Charli XCX 俱乐部电音：零速硬电音修音 + 失真咬字 + 宽体合成双轨"
        case .studio: "清澈近场收音：自然均衡修饰 + 紧致录音棚短反射"
        case .liveSession: "Live Lounge 棚内现场：通透立体空间支撑，尾音绵长舒展"
        case .dry: "无空间效果，零染色原始参考监听"
        }
    }

    public var symbolName: String {
        switch self {
        case .modernPop: "sparkles"
        case .airyDoubler: "person.2.wave.2.fill"
        case .warmTape: "recordingtape"
        case .brat: "bolt.fill"
        case .studio: "dial.medium.fill"
        case .liveSession: "music.mic"
        case .dry: "circle.dotted"
        }
    }

    /// Maps directly to CoreAudio `kAudioUnitProperty_ReverbRoomType` (AUReverbRoomType).
    public var appleReverbRoomType: UInt32 {
        switch self {
        case .modernPop: 9     // kReverbRoomType_Plate (velvety commercial pop vocal plate)
        case .airyDoubler: 9   // kReverbRoomType_Plate (silky airy indie-pop plate)
        case .warmTape: 4      // kReverbRoomType_MediumChamber (warm, woody Abbey Road chamber)
        case .brat: 0          // kReverbRoomType_SmallRoom (tight, dry, in-your-face club vocal booth)
        case .studio: 1        // kReverbRoomType_MediumRoom (intimate close-mic vocal booth)
        case .liveSession: 7   // kReverbRoomType_LargeHall (smooth, airy decay tail without abrupt drop-off)
        case .dry: 1           // kReverbRoomType_MediumRoom (wet=0)
        }
    }

    /// Zero-latency EQ, tube warmth, stereo micro-doubler & leveling voiced for EarPods, MacBook Pro & studio mics.
    public var toneProfile: VocalToneProfile {
        switch self {
        case .modernPop:
            VocalToneProfile(
                hpfHz: 72.0,
                bodyWarmthDB: 1.7,
                boxyCutDB: -1.2,
                harshnessCutDB: -1.3,
                airShelfDB: 2.8,
                warmthDrive: 0.16,
                microDoublerMix: 0.055,
                hardTuneStrength: 0.0,
                usesSerialOpticalStage: true
            )
        case .airyDoubler:
            VocalToneProfile(
                hpfHz: 75.0,
                bodyWarmthDB: 1.3,
                boxyCutDB: -1.2,
                harshnessCutDB: -1.2,
                airShelfDB: 3.3,
                warmthDrive: 0.10,
                microDoublerMix: 0.090,
                hardTuneStrength: 0.0,
                usesSerialOpticalStage: true
            )
        case .warmTape:
            VocalToneProfile(
                hpfHz: 68.0,
                bodyWarmthDB: 2.2,
                boxyCutDB: -1.1,
                harshnessCutDB: -1.6,
                airShelfDB: 1.4,
                warmthDrive: 0.24,
                microDoublerMix: 0.048,
                hardTuneStrength: 0.0,
                usesSerialOpticalStage: true
            )
        case .brat:
            // A. G. Cook / Charli XCX hyperpop club chain: tight low cut, crisp 2.2kHz synth bite,
            // crunchy saturation, 0-ms Hard Auto-Tune snap, and wide synthetic stereo chorus doubler
            VocalToneProfile(
                hpfHz: 118.0,
                bodyWarmthDB: -0.4,
                boxyCutDB: -1.8,
                harshnessCutDB: 0.9,
                airShelfDB: 3.6,
                warmthDrive: 0.38,
                microDoublerMix: 0.165,
                hardTuneStrength: 1.0,
                usesSerialOpticalStage: true
            )
        case .studio:
            VocalToneProfile(
                hpfHz: 74.0,
                bodyWarmthDB: 1.1,
                boxyCutDB: -1.0,
                harshnessCutDB: -0.9,
                airShelfDB: 1.6,
                warmthDrive: 0.08,
                microDoublerMix: 0.025,
                hardTuneStrength: 0.0,
                usesSerialOpticalStage: false
            )
        case .liveSession:
            VocalToneProfile(
                hpfHz: 75.0,
                bodyWarmthDB: 1.4,
                boxyCutDB: -1.3,
                harshnessCutDB: -1.1,
                airShelfDB: 2.0,
                warmthDrive: 0.12,
                microDoublerMix: 0.045,
                hardTuneStrength: 0.0,
                usesSerialOpticalStage: true
            )
        case .dry:
            VocalToneProfile(
                hpfHz: 72.0,
                bodyWarmthDB: 0.0,
                boxyCutDB: 0.0,
                harshnessCutDB: 0.0,
                airShelfDB: 0.0,
                warmthDrive: 0.0,
                microDoublerMix: 0.0,
                hardTuneStrength: 0.0,
                usesSerialOpticalStage: false
            )
        }
    }

    public var echoProfile: VocalEchoProfile {
        switch self {
        case .modernPop:
            // Warm 1/8th-note studio vocal delay tucked smoothly behind sustained notes
            VocalEchoProfile(delayLeftMs: 185.0, delayRightMs: 225.0, maxFeedback: 0.26)
        case .airyDoubler:
            // Short, wide indie-pop ambient pillow
            VocalEchoProfile(delayLeftMs: 120.0, delayRightMs: 150.0, maxFeedback: 0.18)
        case .warmTape:
            // Vintage analog tape slap-delay
            VocalEchoProfile(delayLeftMs: 155.0, delayRightMs: 190.0, maxFeedback: 0.26)
        case .brat:
            // Tight rhythmic club slap-back (360 / Von dutch crisp stereo club bounce)
            VocalEchoProfile(delayLeftMs: 94.0, delayRightMs: 126.0, maxFeedback: 0.22)
        case .studio:
            // Tight studio booth early reflection
            VocalEchoProfile(delayLeftMs: 95.0, delayRightMs: 120.0, maxFeedback: 0.15)
        case .liveSession:
            // Longer quarter-note Live Lounge stereo delay with gradual multi-repeat tape decay (~1.6–2.0s smooth fade)
            VocalEchoProfile(delayLeftMs: 310.0, delayRightMs: 365.0, maxFeedback: 0.44)
        case .dry:
            VocalEchoProfile(delayLeftMs: 150.0, delayRightMs: 180.0, maxFeedback: 0.14)
        }
    }

    /// Maps legacy saved preset rawValues (`proVocal`, `ktv`, `ballad`, `concert`) seamlessly to the new studio lineup.
    public static func fromPersistedRawValue(_ raw: String) -> VocalPreset? {
        if let exact = VocalPreset(rawValue: raw) {
            return exact
        }
        switch raw {
        case "proVocal": return .modernPop
        case "ktv": return .airyDoubler
        case "ballad": return .warmTape
        case "concert": return .liveSession
        default: return nil
        }
    }

    public func defaultSettings(preservingGainDB gainDB: Double = 0.0, outputVolume: Double = 1.0) -> VocalSettings {
        switch self {
        case .modernPop:
            VocalSettings(
                preset: .modernPop,
                outputVolume: outputVolume,
                gainDB: gainDB,
                noiseReduction: 0.36,
                compressorAmount: 0.52,
                deEssAmount: 0.45,
                reverbAmount: 0.44,
                echoAmount: 0.30
            )
        case .airyDoubler:
            VocalSettings(
                preset: .airyDoubler,
                outputVolume: outputVolume,
                gainDB: gainDB,
                noiseReduction: 0.36,
                compressorAmount: 0.50,
                deEssAmount: 0.48,
                reverbAmount: 0.42,
                echoAmount: 0.34
            )
        case .warmTape:
            VocalSettings(
                preset: .warmTape,
                outputVolume: outputVolume,
                gainDB: gainDB,
                noiseReduction: 0.35,
                compressorAmount: 0.50,
                deEssAmount: 0.40,
                reverbAmount: 0.44,
                echoAmount: 0.28
            )
        case .brat:
            VocalSettings(
                preset: .brat,
                outputVolume: outputVolume,
                gainDB: gainDB,
                noiseReduction: 0.38,
                compressorAmount: 0.68,
                deEssAmount: 0.52,
                reverbAmount: 0.18,
                echoAmount: 0.26
            )
        case .studio:
            VocalSettings(
                preset: .studio,
                outputVolume: outputVolume,
                gainDB: gainDB,
                noiseReduction: 0.35,
                compressorAmount: 0.44,
                deEssAmount: 0.42,
                reverbAmount: 0.34,
                echoAmount: 0.20
            )
        case .liveSession:
            VocalSettings(
                preset: .liveSession,
                outputVolume: outputVolume,
                gainDB: gainDB,
                noiseReduction: 0.34,
                compressorAmount: 0.48,
                deEssAmount: 0.40,
                reverbAmount: 0.50,
                echoAmount: 0.36
            )
        case .dry:
            VocalSettings(
                preset: .dry,
                outputVolume: outputVolume,
                gainDB: gainDB,
                noiseReduction: 0.22,
                compressorAmount: 0.18,
                deEssAmount: 0.18,
                reverbAmount: 0.0,
                echoAmount: 0.0
            )
        }
    }
}

extension VocalPreset: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = Self.fromPersistedRawValue(raw) ?? .modernPop
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct VocalEchoProfile: Equatable, Sendable {
    public let delayLeftMs: Float
    public let delayRightMs: Float
    public let maxFeedback: Float
}

public struct ZeroLatencyCompressorSpec: Equatable, Sendable {
    public let isEnabled: Bool
    public let thresholdDB: Float
    public let ratio: Float
    public let kneeDB: Float
    public let makeupGainLinear: Float

    /// Computes soft-knee static gain reduction (in dB, >= 0) for a given detector level in dBFS.
    public func gainReductionDB(forInputDB inputDB: Float) -> Float {
        guard isEnabled, ratio > 1.0 else { return 0.0 }
        let halfKnee = kneeDB * 0.5
        let overshoot = inputDB - thresholdDB

        if overshoot <= -halfKnee {
            return 0.0
        } else if overshoot >= halfKnee {
            return overshoot * (1.0 - 1.0 / ratio)
        } else {
            let x = overshoot + halfKnee
            return (1.0 - 1.0 / ratio) * (x * x) / (2.0 * kneeDB)
        }
    }
}

public struct VocalSettings: Equatable, Codable, Sendable {
    public static let minGainDB: Double = -12.0
    public static let maxGainDB: Double = 18.0
    public static let minOutputVolume: Double = 0.0
    public static let maxOutputVolume: Double = 2.0
    /// Studio-calibrated reverb ceiling (0...22% MatrixReverb DryWetMix; 40–45% sits right in the lush 7.5–8.5% studio sweet spot).
    public static let maxReverbWetDry: Float = 22.0
    /// Studio-calibrated stereo delay wet ceiling (warm, musical cushion without KTV slap).
    public static let maxEchoWetGain: Float = 0.105

    public var preset: VocalPreset
    /// Post-FX master vocal monitor volume (0.0 = mute, 1.0 = 100%, 2.0 = 200% / +6 dB).
    public var outputVolume: Double
    /// Pre-compressor microphone input gain in dB.
    public var gainDB: Double
    /// Zero-latency soft downward expander noise reduction (0.0...1.0).
    public var noiseReduction: Double
    public var compressorAmount: Double
    /// Zero-latency 5.5 kHz split-band vocal De-Esser (0.0...1.0).
    public var deEssAmount: Double
    public var reverbAmount: Double
    public var echoAmount: Double

    public init(
        preset: VocalPreset = .modernPop,
        outputVolume: Double = 1.0,
        gainDB: Double = 0.0,
        noiseReduction: Double = 0.36,
        compressorAmount: Double = 0.50,
        deEssAmount: Double = 0.44,
        reverbAmount: Double = 0.44,
        echoAmount: Double = 0.30
    ) {
        self.preset = preset
        self.outputVolume = min(max(outputVolume, Self.minOutputVolume), Self.maxOutputVolume)
        self.gainDB = min(max(gainDB, Self.minGainDB), Self.maxGainDB)
        self.noiseReduction = min(max(noiseReduction, 0.0), 1.0)
        self.compressorAmount = min(max(compressorAmount, 0.0), 1.0)
        self.deEssAmount = min(max(deEssAmount, 0.0), 1.0)
        self.reverbAmount = min(max(reverbAmount, 0.0), 1.0)
        self.echoAmount = min(max(echoAmount, 0.0), 1.0)
    }

    public var linearGain: Float {
        let clamped = min(max(gainDB, Self.minGainDB), Self.maxGainDB)
        return Float(pow(10.0, clamped / 20.0))
    }

    public var linearOutputVolume: Float {
        let v = Float(min(max(outputVolume, Self.minOutputVolume), Self.maxOutputVolume))
        if v <= 0.005 { return 0.0 }
        return v
    }

    /// Smooth perceptual mapping from 0...1 UI slider to 0...22% Apple MatrixReverb DryWetMix.
    /// Defaults (~42–45%) produce ~8.2% lush studio plate/chamber without ever feeling dry or muddy.
    public var reverbWetDryPercent: Float {
        let amount = Float(min(max(reverbAmount, 0.0), 1.0))
        if amount <= 0.005 { return 0.0 }
        return powf(amount, 1.12) * Self.maxReverbWetDry
    }

    /// Transparent zero-latency soft-knee vocal compressor curve (0.0 ms lookahead).
    public var compressorSpec: ZeroLatencyCompressorSpec {
        let amount = Float(min(max(compressorAmount, 0.0), 1.0))
        if amount <= 0.005 {
            return ZeroLatencyCompressorSpec(
                isEnabled: false,
                thresholdDB: 0.0,
                ratio: 1.0,
                kneeDB: 8.0,
                makeupGainLinear: 1.0
            )
        }

        let thresholdDB = -12.0 - (16.0 * amount)
        let ratio = 1.8 + (2.7 * amount)
        let makeupDB = 4.5 * amount
        let makeupLinear = powf(10.0, makeupDB / 20.0)

        return ZeroLatencyCompressorSpec(
            isEnabled: true,
            thresholdDB: thresholdDB,
            ratio: ratio,
            kneeDB: 8.0,
            makeupGainLinear: makeupLinear
        )
    }

    public var formattedOutputVolume: String {
        if outputVolume <= 0.005 { return "静音" }
        return "\(Int((outputVolume * 100).rounded()))%"
    }

    public var formattedGainDB: String {
        let sign = gainDB >= 0.05 ? "+" : ""
        return "\(sign)\(String(format: "%.1f", gainDB)) dB"
    }

    public var formattedNoiseReductionPercent: String {
        "\(Int((noiseReduction * 100).rounded()))%"
    }

    public var formattedCompressorPercent: String {
        "\(Int((compressorAmount * 100).rounded()))%"
    }

    public var formattedDeEssPercent: String {
        "\(Int((deEssAmount * 100).rounded()))%"
    }

    public var formattedReverbPercent: String {
        "\(Int((reverbAmount * 100).rounded()))%"
    }

    public var formattedEchoPercent: String {
        "\(Int((echoAmount * 100).rounded()))%"
    }
}

public struct CustomVocalPreset: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var settings: VocalSettings

    public init(id: UUID = UUID(), name: String, settings: VocalSettings) {
        self.id = id
        self.name = name
        self.settings = settings
    }
}
