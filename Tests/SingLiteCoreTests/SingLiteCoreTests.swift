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
        let pop = VocalPreset.modernPop.defaultSettings(preservingGainDB: 4.5, outputVolume: 1.25)
        let dry = VocalPreset.dry.defaultSettings(preservingGainDB: 4.5, outputVolume: 1.25)

        #expect(pop.gainDB == 4.5)
        #expect(pop.outputVolume == 1.25)
        #expect(pop.reverbAmount > 0.30)
        #expect(pop.echoAmount > 0.20)
        #expect(pop.noiseReduction > 0.0)
        #expect(pop.deEssAmount > 0.0)

        #expect(dry.gainDB == 4.5)
        #expect(dry.outputVolume == 1.25)
        #expect(dry.reverbAmount == 0.0)
        #expect(dry.echoAmount == 0.0)
    }

    @Test func `custom vocal preset encodes and migrates legacy raw values cleanly`() throws {
        let custom = CustomVocalPreset(
            name: "我的棚录声线",
            settings: VocalSettings(
                preset: .warmTape,
                outputVolume: 1.22,
                gainDB: 5.1,
                noiseReduction: 0.63,
                compressorAmount: 0.61,
                deEssAmount: 0.70,
                reverbAmount: 0.42,
                echoAmount: 0.28
            )
        )
        let data = try JSONEncoder().encode([custom])
        let decoded = try JSONDecoder().decode([CustomVocalPreset].self, from: data)
        #expect(decoded == [custom])

        // Verify legacy saved raw values migrate smoothly
        #expect(VocalPreset.fromPersistedRawValue("ktv") == .airyDoubler)
        #expect(VocalPreset.fromPersistedRawValue("ballad") == .warmTape)
        #expect(VocalPreset.fromPersistedRawValue("proVocal") == .modernPop)
    }

    @Test func `noise reduction attenuates quiet room hiss while passing loud vocal`() {
        let processor = VocalProcessor(sampleRate: 48_000)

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

        #expect(highWithDeEss < 0.25)
        #expect(lowWithDeEss > 0.35)
    }

    @Test func `VocalProcessor has zero-sample dry latency and produces stereo doubler and studio delay`() {
        let processor = VocalProcessor(sampleRate: 48_000)

        let front = processor.processFrontEnd(
            inL: 0.5,
            inR: 0.5,
            preset: .airyDoubler,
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
            preset: .airyDoubler,
            echoAmount: 0.35,
            targetOutputVolume: 1.0
        )
        #expect(first.outL > 0.1)
        #expect(first.outR > 0.1)

        var stereoDiffPeak: Float = 0.0
        var delayTailPeak: Float = 0.0
        for i in 1..<10_000 {
            let sig: Float = i < 2_400 ? Float(sin(2.0 * Double.pi * 440.0 * Double(i) / 48_000.0)) * 0.35 : 0.0
            let f = processor.processFrontEnd(
                inL: sig,
                inR: sig,
                preset: .airyDoubler,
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
                preset: .airyDoubler,
                echoAmount: 0.35,
                targetOutputVolume: 1.0
            )
            #expect(s.outL.isFinite && s.outR.isFinite)
            stereoDiffPeak = max(stereoDiffPeak, abs(s.outL - s.outR))
            if i > 5_000 && i < 8_500 {
                delayTailPeak = max(delayTailPeak, max(abs(s.outL), abs(s.outR)))
            }
        }
        // Stereo Micro-Doubler creates genuine L/R stereo width from a mono mic input
        #expect(stereoDiffPeak > 0.004)
        #expect(delayTailPeak > 0.0005)
    }

    @Test func `modernPop boosts 185Hz chest warmth and 10kHz air while softening 2250Hz phone-mic harshness`() {
        let sr = 48_000.0
        let procBodyDry = VocalProcessor(sampleRate: sr)
        let procBodyPop = VocalProcessor(sampleRate: sr)
        let procHarshDry = VocalProcessor(sampleRate: sr)
        let procHarshPop = VocalProcessor(sampleRate: sr)
        let procAirDry = VocalProcessor(sampleRate: sr)
        let procAirPop = VocalProcessor(sampleRate: sr)

        var bodyDryPeak: Float = 0.0
        var bodyPopPeak: Float = 0.0
        var harshDryPeak: Float = 0.0
        var harshPopPeak: Float = 0.0
        var airDryPeak: Float = 0.0
        var airPopPeak: Float = 0.0

        for i in 0..<4_000 {
            let bodyWave = Float(sin(2.0 * Double.pi * 185.0 * Double(i) / sr)) * 0.18
            let harshWave = Float(sin(2.0 * Double.pi * 2250.0 * Double(i) / sr)) * 0.18
            let airWave = Float(sin(2.0 * Double.pi * 10_500.0 * Double(i) / sr)) * 0.12

            let bDry = procBodyDry.processFrontEnd(inL: bodyWave, inR: bodyWave, preset: .dry, targetGainLinear: 1.0, noiseReduction: 0, compressorAmount: 0, deEssAmount: 0)
            let bPop = procBodyPop.processFrontEnd(inL: bodyWave, inR: bodyWave, preset: .modernPop, targetGainLinear: 1.0, noiseReduction: 0, compressorAmount: 0, deEssAmount: 0)

            let hDry = procHarshDry.processFrontEnd(inL: harshWave, inR: harshWave, preset: .dry, targetGainLinear: 1.0, noiseReduction: 0, compressorAmount: 0, deEssAmount: 0)
            let hPop = procHarshPop.processFrontEnd(inL: harshWave, inR: harshWave, preset: .modernPop, targetGainLinear: 1.0, noiseReduction: 0, compressorAmount: 0, deEssAmount: 0)

            let aDry = procAirDry.processFrontEnd(inL: airWave, inR: airWave, preset: .dry, targetGainLinear: 1.0, noiseReduction: 0, compressorAmount: 0, deEssAmount: 0)
            let aPop = procAirPop.processFrontEnd(inL: airWave, inR: airWave, preset: .modernPop, targetGainLinear: 1.0, noiseReduction: 0, compressorAmount: 0, deEssAmount: 0)

            if i > 2_500 {
                bodyDryPeak = max(bodyDryPeak, abs(bDry.outL))
                bodyPopPeak = max(bodyPopPeak, abs(bPop.outL))
                harshDryPeak = max(harshDryPeak, abs(hDry.outL))
                harshPopPeak = max(harshPopPeak, abs(hPop.outL))
                airDryPeak = max(airDryPeak, abs(aDry.outL))
                airPopPeak = max(airPopPeak, abs(aPop.outL))
            }
        }

        #expect(bodyPopPeak > bodyDryPeak * 1.12)
        #expect(harshPopPeak < harshDryPeak * 0.90)
        #expect(airPopPeak > airDryPeak * 1.22)

        // Default Modern Pop reverb (~44%) sits in the lush ~8.5% MatrixReverb sweet spot, capped at 22%
        let popDefaults = VocalPreset.modernPop.defaultSettings()
        #expect(popDefaults.reverbWetDryPercent > 7.5 && popDefaults.reverbWetDryPercent < 10.0)
        let maxReverb = VocalSettings(preset: .modernPop, reverbAmount: 1.0)
        #expect(abs(maxReverb.reverbWetDryPercent - 22.0) < 0.01)
    }

    @Test func `VocalPocketDucker is transparent when idle and carves midrange pocket while preserving sub-bass`() {
        let sr = 48_000.0
        var duckerIdle = VocalPocketDucker(sampleRate: sr)
        var duckerMid = VocalPocketDucker(sampleRate: sr)
        var duckerBass = VocalPocketDucker(sampleRate: sr)

        // 1. Bit-exact transparency when idle (vocal = 0)
        for i in 0..<500 {
            let x = Float(sin(Double(i) * 0.23)) * 0.5
            let out = duckerIdle.process(backingL: x, backingR: -x, vocalL: 0, vocalR: 0, isEnabled: true)
            #expect(abs(out.outL - x) < 1e-5)
            #expect(abs(out.outR - (-x)) < 1e-5)
        }

        // 2. When vocal sings, 1.2 kHz midrange gently steps back (~1.5 dB) while 65 Hz sub-bass stays firm
        var midPeak: Float = 0.0
        var bassPeak: Float = 0.0
        for i in 0..<4_000 {
            let midWave = Float(sin(2.0 * Double.pi * 1200.0 * Double(i) / sr)) * 0.40
            let bassWave = Float(sin(2.0 * Double.pi * 65.0 * Double(i) / sr)) * 0.40
            let activeVocal = Float(sin(2.0 * Double.pi * 440.0 * Double(i) / sr)) * 0.32

            let mOut = duckerMid.process(backingL: midWave, backingR: midWave, vocalL: activeVocal, vocalR: activeVocal, isEnabled: true)
            let bOut = duckerBass.process(backingL: bassWave, backingR: bassWave, vocalL: activeVocal, vocalR: activeVocal, isEnabled: true)

            if i > 2_500 {
                midPeak = max(midPeak, abs(mOut.outL))
                bassPeak = max(bassPeak, abs(bOut.outL))
            }
        }

        #expect(midPeak < 0.40 * 0.90)
        #expect(midPeak > 0.40 * 0.78)
        #expect(bassPeak > 0.40 * 0.96)
    }

    @Test func `MixLoudnessNormalizer lifts quiet mixes toward streaming target without clipping hot mixes`() {
        let quietGain = MixLoudnessNormalizer.computeMasteringGain(peakAmplitude: 0.28, gatedRMS: 0.065, isVocalOnly: false)
        #expect(quietGain > 1.8 && quietGain <= 2.66)

        let hotGain = MixLoudnessNormalizer.computeMasteringGain(peakAmplitude: 1.30, gatedRMS: 0.30, isVocalOnly: false)
        #expect(hotGain < 0.90)
    }

    @Test func `brat preset hard-tunes flat 428Hz vocal cleanly onto exact 440Hz A4`() throws {
        let sr = 48_000.0
        let processor = VocalProcessor(sampleRate: sr)
        let totalSamples = 24_000 // 0.5s
        var tunedOutput = [Float](repeating: 0, count: totalSamples)

        // Feed a 428 Hz vocal wave (~48 cents flat of A4 = 440 Hz) with realistic 2nd & 3rd harmonics
        let flatF0 = 428.0
        for i in 0..<totalSamples {
            let t = Double(i) / sr
            let v = Float(
                0.28 * sin(2.0 * Double.pi * flatF0 * t)
                + 0.12 * sin(2.0 * Double.pi * (flatF0 * 2.0) * t)
                + 0.05 * sin(2.0 * Double.pi * (flatF0 * 3.0) * t)
            )
            let res = processor.processFrontEnd(
                inL: v,
                inR: v,
                preset: .brat,
                musicalKey: MusicalKey(rootPitchClass: 9, isMinor: true), // A Minor
                targetGainLinear: 1.0,
                noiseReduction: 0.0,
                compressorAmount: 0.5,
                deEssAmount: 0.3
            )
            #expect(res.outL.isFinite)
            tunedOutput[i] = res.outL
        }

        // Measure pitch of the stabilized output tail -> must snap tightly onto A4 (440 Hz)!
        let tail = Array(tunedOutput[14_000..<23_000])
        let detected = try #require(KeyFinderDSP.detectLivePitch(samples: tail, sampleRate: sr))
        #expect(detected.noteName == "A4")
        #expect(abs(detected.frequencyHz - 440.0) < 3.5)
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

@Suite("Smart Key Finder DSP")
struct KeyFinderDSPTests {
    @Test func `detects G Major chord progression, locates chorus window, and matches -3 semitone vocal`() throws {
        let sr = 48_000.0
        let totalSeconds = 30.0
        let totalFrames = Int(sr * totalSeconds)
        var left = [Float](repeating: 0, count: totalFrames)
        var right = [Float](repeating: 0, count: totalFrames)

        // Synthesize G Major pop progression: G (G3-B3-D4), D (D3-F#3-A3), Em (E3-G3-B3), C (C3-E3-G3)
        // Make 12s..26s louder to simulate the chorus peak!
        let chords: [[Double]] = [
            [196.00, 246.94, 293.66], // G
            [146.83, 185.00, 220.00], // D
            [164.81, 196.00, 246.94], // Em
            [130.81, 164.81, 196.00]  // C
        ]

        for i in 0..<totalFrames {
            let t = Double(i) / sr
            let chordIdx = Int(t / 1.5) % chords.count
            let amp: Float = (t >= 12.0 && t <= 26.0) ? 0.35 : 0.12
            var sample: Double = 0
            for f in chords[chordIdx] {
                sample += sin(2.0 * Double.pi * f * t) + 0.35 * sin(2.0 * Double.pi * (f * 2.0) * t)
            }
            let s = Float(sample / 3.0) * amp
            left[i] = s
            right[i] = s
        }

        let analysis = KeyFinderDSP.analyzeBackingTrack(left: left, right: right, sampleRate: sr)
        // G Major rootPitchClass == 7 (or relative Em == 4; G Major should dominate with G-D-Em-C)
        #expect(analysis.detectedKey == MusicalKey(rootPitchClass: 7, isMinor: false))
        #expect(analysis.detectedKey.shortName == "G")
        #expect(analysis.detectedKey.transposed(by: -3).shortName == "E")
        #expect(analysis.chorusStartTime >= 10.5 && analysis.chorusStartTime <= 14.0)

        // Verify live YIN pitch detection on E4 (329.63 Hz)
        let e4Frames = 8192
        var e4Signal = [Float](repeating: 0, count: e4Frames)
        for i in 0..<e4Frames {
            let t = Double(i) / sr
            e4Signal[i] = Float(0.3 * sin(2.0 * Double.pi * 329.63 * t) + 0.12 * sin(2.0 * Double.pi * 659.26 * t))
        }
        let livePitch = try #require(KeyFinderDSP.detectLivePitch(samples: e4Signal, sampleRate: sr))
        #expect(livePitch.noteName == "E4")
        #expect(abs(livePitch.frequencyHz - 329.63) < 3.0)

        // Now simulate a singer singing a 4-second chorus phrase in E Major (-3 semitones from G Major),
        // even drifting +30 cents sharp (realistic unaccompanied a cappella tuning offset!)
        let detuneFactor = pow(2.0, 0.30 / 12.0)
        // E Major pentatonic/diatonic chorus notes: E3, F#3, G#3, B3, C#4, E4, B3, G#3
        let melodyMIDI = [52, 54, 56, 59, 61, 64, 59, 56]
        let noteLen = Int(sr * 0.5)
        var vocalSamples = [Float](repeating: 0, count: melodyMIDI.count * noteLen)

        for (nIdx, midi) in melodyMIDI.enumerated() {
            let f0 = 440.0 * pow(2.0, Double(midi - 69) / 12.0) * detuneFactor
            for j in 0..<noteLen {
                let t = Double(j) / sr
                let wave = 0.32 * sin(2.0 * Double.pi * f0 * t)
                    + 0.15 * sin(2.0 * Double.pi * (f0 * 2.0) * t)
                    + 0.07 * sin(2.0 * Double.pi * (f0 * 3.0) * t)
                vocalSamples[nIdx * noteLen + j] = Float(wave)
            }
        }

        let rec = try #require(
            KeyFinderDSP.recommendKeyShift(
                vocalSamples: vocalSamples,
                sampleRate: sr,
                trackAnalysis: analysis
            )
        )
        #expect(rec.recommendedSemitones == -3)
        #expect(rec.maxNoteName == "E4")
    }

    @Test func `StudioPitchShifter Rubber Band R3 shifts pitch accurately and preserves transient timing`() async throws {
        let sr = 48_000.0
        let totalFrames = Int(sr * 2.0) // 2 seconds
        var left = [Float](repeating: 0, count: totalFrames)
        var right = [Float](repeating: 0, count: totalFrames)

        let impulseCenter = Int(sr * 1.0) // sharp drum hit at 1.000s
        for i in 0..<totalFrames {
            let t = Double(i) / sr
            var s = Float(0.28 * sin(2.0 * Double.pi * 440.0 * t))
            if abs(i - impulseCenter) < 120 {
                s += 0.65 * Float(cos(Double(i - impulseCenter) * 0.15))
            }
            left[i] = s
            right[i] = s * 0.9
        }

        let shifted = try #require(
            await StudioPitchShifter.shiftStereoAsync(
                left: left,
                right: right,
                sampleRate: sr,
                semitones: -3
            )
        )
        #expect(shifted.left.count == totalFrames)
        #expect(shifted.right.count == totalFrames)

        // 1. Verify A4 (440 Hz) shifted -3 semitones becomes F#4 (~369.99 Hz)
        let toneTail = Array(shifted.left[Int(sr * 0.3)..<Int(sr * 0.6)])
        let pitch = try #require(KeyFinderDSP.detectLivePitch(samples: toneTail, sampleRate: sr))
        #expect(pitch.noteName == "F♯4")
        #expect(abs(pitch.frequencyHz - 370.0) < 4.0)

        // 2. Verify transient hit at 1.000s stays tightly time-aligned (within 5 ms = 240 frames)
        var peakIdx = 0
        var peakVal: Float = 0
        for i in Int(sr * 0.8)..<Int(sr * 1.2) {
            let a = abs(shifted.left[i])
            if a > peakVal {
                peakVal = a
                peakIdx = i
            }
        }
        #expect(abs(peakIdx - impulseCenter) < 240)
    }
}
