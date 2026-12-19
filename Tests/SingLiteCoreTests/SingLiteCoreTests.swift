import Foundation
import SingLiteCore
import Testing

@Suite("VocalSettings & DSP")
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
        #expect(ktv.reverbAmount > 0.15)
        #expect(ktv.echoAmount > 0.10)
        #expect(ktv.noiseReduction > 0.0)
        #expect(ktv.deEssAmount > 0.0)

        #expect(dry.gainDB == 4.5)
        #expect(dry.outputVolume == 1.25)
        #expect(dry.reverbAmount == 0.0)
        #expect(dry.echoAmount == 0.0)
    }

    @Test func `custom vocal preset encodes and decodes cleanly`() throws {
        let custom = CustomVocalPreset(
            name: "我的 KTV 声线",
            settings: VocalSettings(
                preset: .concert,
                outputVolume: 1.22,
                gainDB: 5.1,
                noiseReduction: 0.63,
                compressorAmount: 0.61,
                deEssAmount: 0.70,
                reverbAmount: 0.07,
                echoAmount: 0.17
            )
        )
        let data = try JSONEncoder().encode([custom])
        let decoded = try JSONDecoder().decode([CustomVocalPreset].self, from: data)
        #expect(decoded == [custom])
    }

    @Test func `noise reduction attenuates quiet room hiss while passing loud vocal`() {
        let processor = VocalProcessor(sampleRate: 48_000)

        // Feed low-level room noise (-50 dBFS ≈ 0.003) past hold & release (~200 ms = 9600 samples)
        var quietOut: Float = 0.0
        for i in 0..<12_000 {
            let noise = Float(sin(Double(i) * 0.1)) * 0.003
            let res = processor.processFrontEnd(
                inL: noise,
                inR: noise,
                targetGainLinear: 1.0,
                noiseReduction: 0.8,
                compressorAmount: 0.0,
                deEssAmount: 0.0
            )
            if i > 11_000 {
                quietOut = max(quietOut, abs(res.outL))
            }
        }
        #expect(quietOut < 0.001)

        // Feed loud vocal signal (-10 dBFS ≈ 0.31) and verify gate opens quickly
        var loudOut: Float = 0.0
        for i in 0..<1_000 {
            let vocal = Float(sin(Double(i) * 0.05)) * 0.31
            let res = processor.processFrontEnd(
                inL: vocal,
                inR: vocal,
                targetGainLinear: 1.0,
                noiseReduction: 0.8,
                compressorAmount: 0.0,
                deEssAmount: 0.0
            )
            if i > 600 {
                loudOut = max(loudOut, abs(res.outL))
            }
        }
        #expect(loudOut > 0.25)
    }

    @Test func `de-esser tames 8 kHz sibilance without dulling 400 Hz vocal fundamental`() {
        let sr = 48_000.0
        let procHigh = VocalProcessor(sampleRate: sr)
        let procLow = VocalProcessor(sampleRate: sr)

        var highWithDeEss: Float = 0.0
        var lowWithDeEss: Float = 0.0
        for i in 0..<4_000 {
            let sibilant = Float(sin(2.0 * Double.pi * 8000.0 * Double(i) / sr)) * 0.4
            let rHigh = procHigh.processFrontEnd(
                inL: sibilant,
                inR: sibilant,
                targetGainLinear: 1.0,
                noiseReduction: 0.0,
                compressorAmount: 0.0,
                deEssAmount: 0.9
            )

            let body = Float(sin(2.0 * Double.pi * 400.0 * Double(i) / sr)) * 0.4
            let rLow = procLow.processFrontEnd(
                inL: body,
                inR: body,
                targetGainLinear: 1.0,
                noiseReduction: 0.0,
                compressorAmount: 0.0,
                deEssAmount: 0.9
            )

            if i > 3_000 {
                highWithDeEss = max(highWithDeEss, abs(rHigh.outL))
                lowWithDeEss = max(lowWithDeEss, abs(rLow.outL))
            }
        }

        // 8 kHz sibilance should be strongly reduced while 400 Hz fundamental stays intact
        #expect(highWithDeEss < 0.25)
        #expect(lowWithDeEss > 0.35)
    }

    @Test func `VocalProcessor has zero-sample dry latency and produces clean stereo echo`() {
        let processor = VocalProcessor(sampleRate: 48_000)

        let front = processor.processFrontEnd(
            inL: 0.5,
            inR: 0.5,
            targetGainLinear: 1.0,
            noiseReduction: 0.0,
            compressorAmount: 0.4,
            deEssAmount: 0.3
        )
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

        var echoPeak: Float = 0.0
        for i in 1..<13_000 {
            let f = processor.processFrontEnd(
                inL: 0.0,
                inR: 0.0,
                targetGainLinear: 1.0,
                noiseReduction: 0.0,
                compressorAmount: 0.4,
                deEssAmount: 0.3
            )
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

@Suite("LRCParser & Synced Lyrics")
struct LRCParserTests {
    @Test func `parses synced LRC timestamps and finds active line with offset`() throws {
        let raw = """
        [ti:晴天]
        [00:10.50] 故事的小黄花
        [00:14.00][01:20.00] 从出生那年就飘着
        [00:18.250] 童年的荡秋千
        """
        let lines = LRCParser.parseSynced(raw)
        #expect(lines.count == 4)
        #expect(lines[0].text == "故事的小黄花")
        #expect(abs((lines[0].time ?? 0) - 10.5) < 0.01)
        #expect(lines[3].text == "从出生那年就飘着")
        #expect(abs((lines[3].time ?? 0) - 80.0) < 0.01)

        let doc = LyricsDocument(title: "晴天", artist: "周杰伦", lines: lines, isSynced: true)
        #expect(doc.activeLineIndex(at: 5.0) == nil)
        #expect(doc.activeLineIndex(at: 11.0) == 0)
        #expect(doc.activeLineIndex(at: 15.0) == 1)
        #expect(doc.activeLineIndex(at: 17.8, offset: 0.5) == 2)
    }

    @Test func `cleans karaoke and AI stem suffixes from backing track filenames`() {
        #expect(LRCParser.cleanTrackQuery(from: "周杰伦 - 晴天 (KTV版)_纯伴奏") == "周杰伦 晴天")
        #expect(LRCParser.cleanTrackQuery(from: "Coldplay_-_Yellow_(Karaoke_Instrumental)") == "Coldplay Yellow")
        #expect(
            LRCParser.cleanTrackQuery(from: "SIENNA SPIRO - Die On This Hill (Instrumental) (Mel-RoFormer by Gabox flowers v10)")
                == "SIENNA SPIRO Die On This Hill"
        )

        let split = LRCParser.splitArtistAndTitle(
            from: "SIENNA SPIRO - Die On This Hill (Instrumental) (Mel-RoFormer by Gabox flowers v10)"
        )
        #expect(split.artist == "SIENNA SPIRO")
        #expect(split.title == "Die On This Hill")
    }
}
