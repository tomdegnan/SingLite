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

public enum VocalPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case ktv
    case concert
    case studio
    case ballad
    case dry

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .ktv: "经典 KTV"
        case .concert: "演唱会"
        case .studio: "录音棚"
        case .ballad: "抒情"
        case .dry: "干声"
        }
    }

    public var subtitle: String {
        switch self {
        case .ktv: "Apple 大厅混响 + 柔和立体声回声"
        case .concert: "大场馆宽广混响 + 舞台尾音"
        case .studio: "紧致贴耳房间混响 + 轻度润色"
        case .ballad: "丝滑板式混响（Plate）+ 温暖回声"
        case .dry: "无混响无回声，纯净监听"
        }
    }

    /// Maps directly to CoreAudio `kAudioUnitProperty_ReverbRoomType` (AUReverbRoomType).
    public var appleReverbRoomType: UInt32 {
        switch self {
        case .ktv: 6       // kReverbRoomType_MediumHall2
        case .concert: 7   // kReverbRoomType_LargeHall (cleaner, less low-mid boom than LargeHall2)
        case .studio: 1    // kReverbRoomType_MediumRoom
        case .ballad: 9    // kReverbRoomType_Plate
        case .dry: 1       // kReverbRoomType_MediumRoom (wet=0)
        }
    }

    public var echoProfile: VocalEchoProfile {
        switch self {
        case .ktv:
            VocalEchoProfile(delayLeftMs: 220.0, delayRightMs: 255.0, maxFeedback: 0.36)
        case .concert:
            VocalEchoProfile(delayLeftMs: 290.0, delayRightMs: 335.0, maxFeedback: 0.42)
        case .studio:
            VocalEchoProfile(delayLeftMs: 140.0, delayRightMs: 165.0, maxFeedback: 0.22)
        case .ballad:
            VocalEchoProfile(delayLeftMs: 260.0, delayRightMs: 295.0, maxFeedback: 0.34)
        case .dry:
            VocalEchoProfile(delayLeftMs: 180.0, delayRightMs: 200.0, maxFeedback: 0.20)
        }
    }

    public func defaultSettings(preservingGainDB gainDB: Double = 0.0, outputVolume: Double = 1.0) -> VocalSettings {
        switch self {
        case .ktv:
            VocalSettings(
                preset: .ktv,
                outputVolume: outputVolume,
                gainDB: gainDB,
                noiseReduction: 0.30,
                compressorAmount: 0.40,
                deEssAmount: 0.30,
                reverbAmount: 0.20,
                echoAmount: 0.14
            )
        case .concert:
            VocalSettings(
                preset: .concert,
                outputVolume: outputVolume,
                gainDB: gainDB,
                noiseReduction: 0.30,
                compressorAmount: 0.45,
                deEssAmount: 0.35,
                reverbAmount: 0.26,
                echoAmount: 0.18
            )
        case .studio:
            VocalSettings(
                preset: .studio,
                outputVolume: outputVolume,
                gainDB: gainDB,
                noiseReduction: 0.35,
                compressorAmount: 0.35,
                deEssAmount: 0.40,
                reverbAmount: 0.12,
                echoAmount: 0.05
            )
        case .ballad:
            VocalSettings(
                preset: .ballad,
                outputVolume: outputVolume,
                gainDB: gainDB,
                noiseReduction: 0.30,
                compressorAmount: 0.35,
                deEssAmount: 0.35,
                reverbAmount: 0.22,
                echoAmount: 0.12
            )
        case .dry:
            VocalSettings(
                preset: .dry,
                outputVolume: outputVolume,
                gainDB: gainDB,
                noiseReduction: 0.20,
                compressorAmount: 0.15,
                deEssAmount: 0.15,
                reverbAmount: 0.0,
                echoAmount: 0.0
            )
        }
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
    public static let maxReverbWetDry: Float = 42.0

    public var preset: VocalPreset
    /// Post-FX master vocal monitor volume (0.0 = mute, 1.0 = 100%, 2.0 = 200% / +6 dB).
    public var outputVolume: Double
    /// Pre-compressor microphone input gain in dB.
    public var gainDB: Double
    /// Zero-latency soft downward expander noise reduction (0.0...1.0).
    public var noiseReduction: Double
    public var compressorAmount: Double
    /// Zero-latency 5.8 kHz split-band vocal De-Esser (0.0...1.0).
    public var deEssAmount: Double
    public var reverbAmount: Double
    public var echoAmount: Double

    public init(
        preset: VocalPreset = .ktv,
        outputVolume: Double = 1.0,
        gainDB: Double = 0.0,
        noiseReduction: Double = 0.30,
        compressorAmount: Double = 0.40,
        deEssAmount: Double = 0.30,
        reverbAmount: Double = 0.24,
        echoAmount: Double = 0.16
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

    /// Maps UI 0...1 reverb slider to Apple MatrixReverb's 0...65% DryWetMix parameter.
    public var reverbWetDryPercent: Float {
        let amount = Float(min(max(reverbAmount, 0.0), 1.0))
        if amount <= 0.005 { return 0.0 }
        return amount * Self.maxReverbWetDry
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

        // Clean studio vocal compression: gentle threshold, natural ratio, modest makeup so it never pumps or distorts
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
