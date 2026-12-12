import Foundation
import SingLiteCore
import Testing

@Suite("VocalSettings & Presets")
struct VocalSettingsTests {
    @Test func `zero gain dB maps to unity linear gain`() {
        let settings = VocalSettings(gainDB: 0.0)
        #expect(abs(settings.linearGain - 1.0) < 0.0001)
        #expect(settings.formattedGainDB == "0.0 dB")
    }

    @Test func `output volume mutes cleanly at zero and scales up to 200 percent`() {
        let muted = VocalSettings(outputVolume: 0.0)
        #expect(muted.linearOutputVolume == 0.0)
        #expect(muted.formattedOutputVolume == "静音")

        let loud = VocalSettings(outputVolume: 1.5)
        #expect(abs(loud.linearOutputVolume - 1.5) < 0.0001)
        #expect(loud.formattedOutputVolume == "150%")
    }

    @Test func `presets preserve user gain and volume while updating FX`() {
        let ktv = VocalPreset.ktv.defaultSettings(preservingGainDB: 4.5, outputVolume: 1.25)
        let dry = VocalPreset.dry.defaultSettings(preservingGainDB: 4.5, outputVolume: 1.25)

        #expect(ktv.gainDB == 4.5)
        #expect(ktv.outputVolume == 1.25)
        #expect(ktv.reverbAmount > 0.3)
        #expect(ktv.echoAmount > 0.2)

        #expect(dry.gainDB == 4.5)
        #expect(dry.outputVolume == 1.25)
        #expect(dry.reverbAmount == 0.0)
        #expect(dry.echoAmount == 0.0)
    }

    @Test func `zero-latency compressor bypasses at zero and increases reduction with amount`() {
        let off = VocalSettings(compressorAmount: 0.0).compressorSpec
        #expect(off.isEnabled == false)
        #expect(off.gainReductionDB(forInputDB: -6.0) == 0.0)

        let gentle = VocalSettings(compressorAmount: 0.25).compressorSpec
        let strong = VocalSettings(compressorAmount: 0.90).compressorSpec
        #expect(gentle.isEnabled == true)
        #expect(strong.isEnabled == true)
        #expect(strong.thresholdDB < gentle.thresholdDB)
        #expect(strong.ratio > gentle.ratio)
        #expect(strong.makeupGainLinear > gentle.makeupGainLinear)
        #expect(strong.gainReductionDB(forInputDB: -10.0) > gentle.gainReductionDB(forInputDB: -10.0))
    }

    @Test func `VocalProcessor has zero-sample dry latency and produces clean stereo echo`() {
        let processor = VocalProcessor(sampleRate: 48_000)

        let front = processor.processFrontEnd(inL: 0.5, inR: 0.5, targetGainLinear: 1.0, compressorAmount: 0.4)
        let first = processor.processPostReverb(
            dryL: front.outL,
            dryR: front.outR,
            reverbOutL: front.outL,
            reverbOutR: front.outR,
            preset: .ktv,
            echoAmount: 0.35,
            targetOutputVolume: 1.0
        )
        #expect(first.outL > 0.1)
        #expect(first.outR > 0.1)

        // Feed silence past 220 ms echo delay (~10560 samples)
        var echoPeak: Float = 0.0
        for i in 1..<13_000 {
            let f = processor.processFrontEnd(inL: 0.0, inR: 0.0, targetGainLinear: 1.0, compressorAmount: 0.4)
            let s = processor.processPostReverb(
                dryL: f.outL,
                dryR: f.outR,
                reverbOutL: f.outL,
                reverbOutR: f.outR,
                preset: .ktv,
                echoAmount: 0.35,
                targetOutputVolume: 1.0
            )
            #expect(s.outL.isFinite && s.outR.isFinite)
            if i > 9_500 && i < 12_800 {
                echoPeak = max(echoPeak, max(abs(s.outL), abs(s.outR)))
            }
        }
        #expect(echoPeak > 0.001)
    }
}
