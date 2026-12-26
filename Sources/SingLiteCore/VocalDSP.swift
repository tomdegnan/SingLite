import Foundation

/// Allocation-free, zero-latency (0.0 ms) studio vocal front-end + Stereo Micro-Doubler + analog delay DSP.
/// Specifically voiced so consumer EarPods & MacBook Pro built-in mics (as well as dedicated mics) achieve
/// rich chest warmth, silky top-end air, smooth 2-stage optical leveling, and 3D stereo width.
public final class VocalProcessor {
    private let sampleRate: Float
    private let fastAttackCoeff: Float
    private let fastReleaseCoeff: Float
    private let optoAttackCoeff: Float
    private let optoReleaseCoeff: Float
    private let paramSmoothCoeff: Float

    // Noise Reduction (Soft Downward Expander) coefficients & state
    private let nrAttackCoeff: Float
    private let nrReleaseCoeff: Float
    private let nrHoldSamples: Int
    private var nrEnvelopeDB: Float = -96.0
    private var nrHoldCounter: Int = 0
    private var nrGainSmoothed: Float = 1.0

    // Split-Band 5.5 kHz De-Esser coefficients & state (phase-coherent complementary crossover)
    private let deEssAttackCoeff: Float
    private let deEssReleaseCoeff: Float
    private let deEssSplitCoeff: Float
    private var deEssEnvelopeDB: Float = -96.0
    private var deEssLowL: Float = 0.0
    private var deEssLowR: Float = 0.0

    // Gentle HPF & 4-Band Studio Mic Voicing Biquads
    private var hpfCoeff: Float = 0.99
    private var hpfPrevInL: Float = 0.0
    private var hpfPrevOutL: Float = 0.0
    private var hpfPrevInR: Float = 0.0
    private var hpfPrevOutR: Float = 0.0

    private var bodyWarmthEQ = StereoBiquad()
    private var boxyCutEQ = StereoBiquad()
    private var harshnessCutEQ = StereoBiquad()
    private var airShelfEQ = StereoBiquad()
    private var activeTonePreset: VocalPreset?

    private var smoothedGain: Float = 1.0
    private var smoothedOutputVolume: Float = 1.0
    private var smoothedMakeup: Float = 1.0
    private var smoothedEchoAmount: Float = 0.0
    private var fastEnvelopeDB: Float = -96.0
    private var optoEnvelopeDB: Float = -96.0

    private var cachedCompAmount: Float = -1.0
    private var cachedSpec = VocalSettings().compressorSpec
    private var cachedEchoPreset: VocalPreset?

    // 0-ms Hard Auto-Pitch Quantizer for Charli XCX `brat` hyperpop/club vocal preset
    private let bratTuner: BratHardTuner

    // Eventide / Soundtoys MicroShift-inspired Pitch-Modulated Stereo Vocal Doubler
    private let microDoubler: StereoMicroDoubler

    // Warm band-limited stereo studio delay lines (up to 600 ms per channel)
    private let echoL: FilteredEchoLine
    private let echoR: FilteredEchoLine

    public init(sampleRate: Double) {
        let sr = Float(max(sampleRate, 44_100.0))
        self.sampleRate = sr

        // Stage A: Fast FET peak catcher (1176-inspired: 4.5 ms attack, 85 ms release)
        self.fastAttackCoeff = expf(-1.0 / (0.0045 * sr))
        self.fastReleaseCoeff = expf(-1.0 / (0.085 * sr))

        // Stage B: Smooth optical vocal leveler (LA-2A-inspired: 32 ms attack, 260 ms release)
        self.optoAttackCoeff = expf(-1.0 / (0.032 * sr))
        self.optoReleaseCoeff = expf(-1.0 / (0.260 * sr))

        self.paramSmoothCoeff = expf(-1.0 / (0.012 * sr))

        // Noise reduction: fast 3 ms open, 45 ms hold, smooth 110 ms close
        self.nrAttackCoeff = expf(-1.0 / (0.003 * sr))
        self.nrReleaseCoeff = expf(-1.0 / (0.110 * sr))
        self.nrHoldSamples = Int(0.045 * sr)

        // De-Esser: crisp 1.5 ms attack, 35 ms release, 5.5 kHz complementary split
        self.deEssAttackCoeff = expf(-1.0 / (0.0015 * sr))
        self.deEssReleaseCoeff = expf(-1.0 / (0.035 * sr))
        let splitRC = 1.0 / (2.0 * Float.pi * 5500.0)
        let dt = 1.0 / sr
        self.deEssSplitCoeff = dt / (splitRC + dt)

        self.bratTuner = BratHardTuner(sampleRate: sr)
        self.microDoubler = StereoMicroDoubler(sampleRate: sr)

        let maxEchoSamples = Int(sr * 0.600) + 1
        self.echoL = FilteredEchoLine(maxSamples: maxEchoSamples, sampleRate: sr)
        self.echoR = FilteredEchoLine(maxSamples: maxEchoSamples, sampleRate: sr)

        configureToneFilters(for: .dry)
        applyEchoProfile(VocalPreset.modernPop.echoProfile)
        cachedEchoPreset = .modernPop
    }

    public func reset() {
        hpfPrevInL = 0; hpfPrevOutL = 0
        hpfPrevInR = 0; hpfPrevOutR = 0
        fastEnvelopeDB = -96.0
        optoEnvelopeDB = -96.0
        nrEnvelopeDB = -96.0
        nrHoldCounter = 0
        nrGainSmoothed = 1.0
        deEssEnvelopeDB = -96.0
        deEssLowL = 0.0
        deEssLowR = 0.0
        bodyWarmthEQ.resetState()
        boxyCutEQ.resetState()
        harshnessCutEQ.resetState()
        airShelfEQ.resetState()
        bratTuner.reset()
        microDoubler.reset()
        echoL.reset()
        echoR.reset()
    }

    private func configureToneFilters(for preset: VocalPreset) {
        activeTonePreset = preset
        let tone = preset.toneProfile
        let dt = 1.0 / sampleRate
        let rc = 1.0 / (2.0 * Float.pi * max(tone.hpfHz, 20.0))
        hpfCoeff = rc / (rc + dt)

        // 185 Hz lower-mid chest warmth (restores rich body on EarPods & laptop mics)
        bodyWarmthEQ.setPeaking(freqHz: 185.0, q: 0.80, gainDB: tone.bodyWarmthDB, sampleRate: sampleRate)
        // 380 Hz desk-bounce / boxy resonance dip (cleans MacBook Pro desk reflections)
        boxyCutEQ.setPeaking(freqHz: 380.0, q: 1.25, gainDB: tone.boxyCutDB, sampleRate: sampleRate)
        // 2250 Hz harshness dip (removes "phone-mic / FaceTime" nasal hardness)
        harshnessCutEQ.setPeaking(freqHz: 2250.0, q: 1.10, gainDB: tone.harshnessCutDB, sampleRate: sampleRate)
        // 8000 Hz silky condenser air shelf (catches actual EarPods/MacBook breath harmonics pre-De-Esser)
        airShelfEQ.setHighShelf(freqHz: 8000.0, gainDB: tone.airShelfDB, sampleRate: sampleRate)
    }

    private func applyEchoProfile(_ profile: VocalEchoProfile) {
        echoL.setDelaySamples(Int((profile.delayLeftMs / 1000.0) * sampleRate))
        echoR.setDelaySamples(Int((profile.delayRightMs / 1000.0) * sampleRate))
    }

    /// Stage 1 (Pre-Reverb): HPF -> Gain -> NR -> Mic Body/Anti-Harshness EQ -> Tube Warmth
    /// -> 2-Stage Optical Compression -> Condenser Air Shelf -> Split-Band De-Esser.
    @inline(__always)
    public func processFrontEnd(
        inL: Float,
        inR: Float,
        preset: VocalPreset = .dry,
        musicalKey: MusicalKey? = nil,
        targetGainLinear: Float,
        noiseReduction: Float,
        compressorAmount: Float,
        deEssAmount: Float
    ) -> (outL: Float, outR: Float, inputEnergy: Float, grDB: Float) {
        if activeTonePreset != preset {
            configureToneFilters(for: preset)
        }
        let tone = preset.toneProfile

        if compressorAmount != cachedCompAmount {
            cachedCompAmount = compressorAmount
            cachedSpec = VocalSettings(compressorAmount: Double(compressorAmount)).compressorSpec
        }
        let spec = cachedSpec

        smoothedGain = targetGainLinear + paramSmoothCoeff * (smoothedGain - targetGainLinear)
        smoothedMakeup = spec.makeupGainLinear + paramSmoothCoeff * (smoothedMakeup - spec.makeupGainLinear)

        // 1. Gentle 72 Hz High-Pass Filter (clears rumble without thinning vocal chest)
        let hpL = hpfCoeff * (hpfPrevOutL + inL - hpfPrevInL)
        hpfPrevInL = inL
        hpfPrevOutL = hpL

        let hpR = hpfCoeff * (hpfPrevOutR + inR - hpfPrevInR)
        hpfPrevInR = inR
        hpfPrevOutR = hpR

        // 2. Mic Gain
        var gL = hpL * smoothedGain
        var gR = hpR * smoothedGain

        let rawPeak = max(abs(gL), abs(gR))
        let rawDB = 20.0 * log10f(max(rawPeak, 1e-5))

        // 3. Zero-Latency Soft Downward Expander (Noise Reduction)
        if noiseReduction > 0.005 {
            let nrThresholdDB = -58.0 + (28.0 * noiseReduction)
            if rawDB > nrEnvelopeDB {
                nrEnvelopeDB = rawDB + nrAttackCoeff * (nrEnvelopeDB - rawDB)
            } else {
                nrEnvelopeDB = rawDB + nrReleaseCoeff * (nrEnvelopeDB - rawDB)
            }

            let targetNRGain: Float
            if nrEnvelopeDB >= nrThresholdDB {
                nrHoldCounter = nrHoldSamples
                targetNRGain = 1.0
            } else if nrHoldCounter > 0 {
                nrHoldCounter -= 1
                targetNRGain = 1.0
            } else {
                let belowDB = nrThresholdDB - nrEnvelopeDB
                let attenDB = min(belowDB * 2.0, 28.0)
                targetNRGain = powf(10.0, -attenDB / 20.0)
            }

            let coeff = targetNRGain > nrGainSmoothed ? nrAttackCoeff : nrReleaseCoeff
            nrGainSmoothed = targetNRGain + coeff * (nrGainSmoothed - targetNRGain)
            gL *= nrGainSmoothed
            gR *= nrGainSmoothed
        } else {
            nrGainSmoothed = 1.0 + nrAttackCoeff * (nrGainSmoothed - 1.0)
        }

        // 4. Studio Mic Corrective Voicing (185 Hz Warmth + 380 Hz Desk De-Box + 2.25 kHz Anti-Harshness)
        if tone.bodyWarmthDB != 0.0 {
            (gL, gR) = bodyWarmthEQ.process(inL: gL, inR: gR)
        }
        if tone.boxyCutDB != 0.0 {
            (gL, gR) = boxyCutEQ.process(inL: gL, inR: gR)
        }
        if tone.harshnessCutDB != 0.0 {
            (gL, gR) = harshnessCutEQ.process(inL: gL, inR: gR)
        }

        // 5. Subtle Class-A Tube / Tape Harmonic Warmth (adds rich even-order density)
        if tone.warmthDrive > 0.001 {
            gL = Self.tubeWarmth(gL, drive: tone.warmthDrive)
            gR = Self.tubeWarmth(gR, drive: tone.warmthDrive)
        }

        let energy = 0.5 * (gL * gL + gR * gR)
        let peak = max(abs(gL), abs(gR))
        let levelDB = 20.0 * log10f(max(peak, 1e-5))

        // 6. Vocal Compression (Single-stage OR 2-stage 1176 -> LA-2A serial studio leveling)
        if levelDB > fastEnvelopeDB {
            fastEnvelopeDB = levelDB + fastAttackCoeff * (fastEnvelopeDB - levelDB)
        } else {
            fastEnvelopeDB = levelDB + fastReleaseCoeff * (fastEnvelopeDB - levelDB)
        }

        if levelDB > optoEnvelopeDB {
            optoEnvelopeDB = levelDB + optoAttackCoeff * (optoEnvelopeDB - levelDB)
        } else {
            optoEnvelopeDB = levelDB + optoReleaseCoeff * (optoEnvelopeDB - levelDB)
        }

        let grDB: Float
        if tone.usesSerialOpticalStage && spec.isEnabled {
            let fastGR = spec.gainReductionDB(forInputDB: fastEnvelopeDB) * 0.55
            let optoGR = spec.gainReductionDB(forInputDB: optoEnvelopeDB + 1.5) * 0.55
            grDB = fastGR + optoGR
        } else {
            grDB = spec.gainReductionDB(forInputDB: fastEnvelopeDB)
        }

        let compGain = (grDB > 0.001 ? powf(10.0, -grDB / 20.0) : 1.0) * smoothedMakeup
        var compL = gL * compGain
        var compR = gR * compGain

        // 6.5. Charli XCX `brat` 0-ms Hard Electronic Pitch Quantizer (bypassed with 0.0 ms cost on natural presets)
        if tone.hardTuneStrength > 0.001 {
            let tuned = bratTuner.process(
                input: 0.5 * (compL + compR),
                strength: tone.hardTuneStrength,
                musicalKey: musicalKey
            )
            compL = tuned
            compR = tuned
        }

        // 7. Silky Condenser Air Shelf (8.0 kHz)
        if tone.airShelfDB != 0.0 {
            (compL, compR) = airShelfEQ.process(inL: compL, inR: compR)
        }

        // 8. Phase-Coherent Split-Band 5.5 kHz Vocal De-Esser (cushions S/SH/T after Air boost & before Reverb!)
        if deEssAmount > 0.005 {
            deEssLowL += deEssSplitCoeff * (compL - deEssLowL)
            deEssLowR += deEssSplitCoeff * (compR - deEssLowR)
            let sibL = compL - deEssLowL
            let sibR = compR - deEssLowR

            let sibPeak = max(abs(sibL), abs(sibR))
            let sibDB = 20.0 * log10f(max(sibPeak, 1e-5))

            if sibDB > deEssEnvelopeDB {
                deEssEnvelopeDB = sibDB + deEssAttackCoeff * (deEssEnvelopeDB - sibDB)
            } else {
                deEssEnvelopeDB = sibDB + deEssReleaseCoeff * (deEssEnvelopeDB - sibDB)
            }

            let deEssThresholdDB = -18.0 - (20.0 * deEssAmount)
            if deEssEnvelopeDB > deEssThresholdDB {
                let overDB = deEssEnvelopeDB - deEssThresholdDB
                let maxCut = min(0.78 * deEssAmount, 0.78)
                let cutFraction = min((overDB / 14.0) * maxCut, maxCut)
                let highGain = 1.0 - cutFraction
                compL = deEssLowL + sibL * highGain
                compR = deEssLowR + sibR * highGain
            }
        }

        return (compL, compR, energy, grDB)
    }

    /// Stage 2 (Post-Reverb): Blends pitch-modulated Stereo Micro-Doubler (3D vocal width that glues mono mics
    /// into stereo backing tracks) + warm studio delay, master volume & transparent soft limiter.
    @inline(__always)
    public func processPostReverb(
        dryL: Float,
        dryR: Float,
        reverbOutL: Float,
        reverbOutR: Float,
        preset: VocalPreset,
        echoAmount: Float,
        targetOutputVolume: Float
    ) -> (outL: Float, outR: Float) {
        if cachedEchoPreset != preset {
            cachedEchoPreset = preset
            applyEchoProfile(preset.echoProfile)
        }

        smoothedEchoAmount = echoAmount + paramSmoothCoeff * (smoothedEchoAmount - echoAmount)
        smoothedOutputVolume = targetOutputVolume + paramSmoothCoeff * (smoothedOutputVolume - targetOutputVolume)

        let monoDry = (dryL + dryR) * 0.5
        let tone = preset.toneProfile

        // 1. Pitch-modulated Stereo Micro-Doubler (Soundtoys MicroShift / Eventide H3000 style 3D vocal thickener)
        var dblL: Float = 0.0
        var dblR: Float = 0.0
        if tone.microDoublerMix > 0.001 {
            // For Airy Doubler & brat Club, the second space slider also scales stereo synth-doubler width smoothly
            let doublerScale: Float = (preset == .airyDoubler || preset == .brat)
                ? (0.65 + 0.75 * smoothedEchoAmount)
                : 1.0
            let mix = tone.microDoublerMix * doublerScale
            let pair = microDoubler.process(monoInput: monoDry)
            dblL = pair.left * mix
            dblR = pair.right * mix
        }

        // 2. Warm analog-filtered stereo studio delay
        var echoOutL: Float = 0.0
        var echoOutR: Float = 0.0
        if echoAmount > 0.001 || smoothedEchoAmount > 0.001 {
            let fb = min(preset.echoProfile.maxFeedback * (0.55 + 0.45 * smoothedEchoAmount), 0.46)
            let delayScale: Float = preset == .airyDoubler ? 0.65 : 1.0
            let wetGain = powf(max(smoothedEchoAmount, 0.0), 1.12) * VocalSettings.maxEchoWetGain * delayScale
            echoOutL = echoL.process(input: monoDry, feedback: fb) * wetGain
            echoOutR = echoR.process(input: monoDry, feedback: fb) * wetGain
        }

        let outL = (reverbOutL + dblL + echoOutL) * smoothedOutputVolume
        let outR = (reverbOutR + dblR + echoOutR) * smoothedOutputVolume
        return (Self.softLimit(outL), Self.softLimit(outR))
    }

    /// Gentle asymmetric transformer/tube saturation normalized to unity small-signal gain.
    @inline(__always)
    private static func tubeWarmth(_ x: Float, drive: Float) -> Float {
        let k = 1.0 + drive * 1.4
        let bias = 0.05 * drive
        let y = tanhf(x * k + bias) - tanhf(bias)
        return y / k
    }

    @inline(__always)
    private static func softLimit(_ x: Float) -> Float {
        let absX = abs(x)
        if absX <= 0.95 { return x }
        let sign: Float = x >= 0 ? 1.0 : -1.0
        return sign * (0.95 + 0.045 * tanhf((absX - 0.95) / 0.045))
    }
}

// MARK: - Allocation-Free Period-Synchronous Hard Auto-Pitch Quantizer (Charli XCX `brat` Club Chain)

private final class BratHardTuner {
    private static let majorScaleMask: UInt16 = (1 << 0) | (1 << 2) | (1 << 4) | (1 << 5) | (1 << 7) | (1 << 9) | (1 << 11)
    private static let minorScaleMask: UInt16 = (1 << 0) | (1 << 2) | (1 << 3) | (1 << 5) | (1 << 7) | (1 << 8) | (1 << 10)

    private let sampleRate: Float
    private let bufSize: Int = 4096
    private let bufMask: Int = 4095
    private var ring: [Float]
    private var writeIndex: Int = 0

    // Pre-allocated decimated YIN scratch buffers (zero heap allocation on audio thread!)
    private let hopSize: Int = 128
    private let halfWindow: Int = 256
    private let minHalfTau: Int
    private let maxHalfTau: Int
    private var decimated: [Float]
    private var cmndf: [Float]
    private var hopCounter: Int = 0

    // Period-locked dual-tap delay resynthesizer state
    private let centerDelay: Float
    private let minDelay: Float
    private let maxDelay: Float
    private let xfadeLength: Int = 128
    private let ratioSmoothCoeff: Float

    private var delayA: Float
    private var delayB: Float
    private var xfadePos: Int = 128
    private var detectedPeriod: Float
    private var targetRatio: Float = 1.0
    private var currentRatio: Float = 1.0
    private var lockedTargetMIDI: Int = -1

    init(sampleRate: Float) {
        self.sampleRate = sampleRate
        self.ring = Array(repeating: 0.0, count: 4096)

        let halfSR = sampleRate * 0.5
        self.minHalfTau = max(Int(floorf(halfSR / 860.0)), 12)
        self.maxHalfTau = min(Int(ceilf(halfSR / 82.0)), 320)
        self.decimated = Array(repeating: 0.0, count: 256 + 328)
        self.cmndf = Array(repeating: 1.0, count: 330)

        self.centerDelay = 0.008 * sampleRate // ~8.0 ms lookback center
        self.minDelay = 0.002 * sampleRate
        self.maxDelay = 0.016 * sampleRate
        self.delayA = self.centerDelay
        self.delayB = self.centerDelay
        self.detectedPeriod = sampleRate / 220.0
        // Ultra-fast ~1.6 ms pitch-snap response for robotic hyperpop step quantization
        self.ratioSmoothCoeff = 1.0 - expf(-1.0 / (0.0016 * sampleRate))
    }

    func reset() {
        for i in 0..<ring.count { ring[i] = 0.0 }
        writeIndex = 0
        hopCounter = 0
        delayA = centerDelay
        delayB = centerDelay
        xfadePos = xfadeLength
        currentRatio = 1.0
        targetRatio = 1.0
        lockedTargetMIDI = -1
    }

    @inline(__always)
    func process(input: Float, strength: Float, musicalKey: MusicalKey?) -> Float {
        ring[writeIndex] = input

        hopCounter += 1
        if hopCounter >= hopSize {
            hopCounter = 0
            updatePitchEstimate(strength: strength, musicalKey: musicalKey)
        }

        currentRatio += ratioSmoothCoeff * (targetRatio - currentRatio)
        let deltaDelay = 1.0 - currentRatio
        delayA += deltaDelay

        let outSample: Float
        if xfadePos < xfadeLength {
            delayB += deltaDelay
            let t = Float(xfadePos) / Float(xfadeLength)
            let wB = 0.5 - 0.5 * cosf(Float.pi * t)
            let sA = readInterpolated(delay: delayA)
            let sB = readInterpolated(delay: delayB)
            outSample = sA * (1.0 - wB) + sB * wB
            xfadePos += 1
            if xfadePos >= xfadeLength {
                delayA = delayB
            }
        } else {
            if delayA < minDelay || delayA > maxDelay {
                // Jump read head B back near centerDelay by an exact integer multiple of vocal period T0!
                let period = min(max(detectedPeriod, 48.0), 580.0)
                let rawJumps = roundf((centerDelay - delayA) / period)
                let jumps: Float = abs(rawJumps) >= 1.0 ? rawJumps : (delayA < centerDelay ? 1.0 : -1.0)
                delayB = min(max(delayA + jumps * period, minDelay + 16.0), maxDelay - 16.0)
                xfadePos = 0
            }
            outSample = readInterpolated(delay: delayA)
        }

        writeIndex = (writeIndex + 1) & bufMask
        return outSample
    }

    private func updatePitchEstimate(strength: Float, musicalKey: MusicalKey?) {
        let totalDecim = halfWindow + maxHalfTau + 2
        var energy: Float = 0.0
        // Fill decimated-by-2 analysis window ending at writeIndex
        let startFull = (writeIndex - totalDecim * 2 + bufSize * 4) & bufMask
        for i in 0..<totalDecim {
            let idx0 = (startFull + i * 2) & bufMask
            let idx1 = (idx0 + 1) & bufMask
            let s = 0.5 * (ring[idx0] + ring[idx1])
            decimated[i] = s
            if i >= maxHalfTau {
                energy += s * s
            }
        }

        let rms = sqrtf(energy / Float(halfWindow))
        guard rms > 0.0055 else {
            // Unvoiced consonant or breath -> release ratio smoothly to 1.0 so s/t/k stay razor-crisp!
            targetRatio = 1.0
            lockedTargetMIDI = -1
            return
        }

        var runningSum: Float = 0.0
        for tau in 1...(maxHalfTau + 1) {
            var d: Float = 0.0
            for j in 0..<halfWindow {
                let diff = decimated[j] - decimated[j + tau]
                d += diff * diff
            }
            runningSum += d
            cmndf[tau] = runningSum > 1e-9 ? (d * Float(tau) / runningSum) : 1.0
        }

        let threshold: Float = 0.17
        var bestHalfTau: Int = -1
        var tau = minHalfTau
        while tau <= maxHalfTau {
            if cmndf[tau] < threshold {
                while tau + 1 <= maxHalfTau && cmndf[tau + 1] < cmndf[tau] {
                    tau += 1
                }
                bestHalfTau = tau
                break
            }
            tau += 1
        }

        if bestHalfTau < 0 {
            var minVal: Float = 1.0
            var minIdx: Int = -1
            for t in minHalfTau...maxHalfTau where cmndf[t] < minVal {
                minVal = cmndf[t]
                minIdx = t
            }
            if minVal < 0.22 {
                bestHalfTau = minIdx
            }
        }

        guard bestHalfTau > 1 else {
            targetRatio = 1.0
            return
        }

        // Parabolic sub-sample lag refinement -> full-rate period T0
        let y0 = cmndf[bestHalfTau - 1]
        let y1 = cmndf[bestHalfTau]
        let y2 = cmndf[bestHalfTau + 1]
        let denom = y0 - 2.0 * y1 + y2
        let delta: Float = abs(denom) > 1e-6 ? 0.5 * (y0 - y2) / denom : 0.0
        let refinedPeriod = (Float(bestHalfTau) + min(max(delta, -0.5), 0.5)) * 2.0
        guard refinedPeriod >= 48.0 else {
            targetRatio = 1.0
            return
        }

        detectedPeriod = refinedPeriod
        let f0 = sampleRate / refinedPeriod
        let midi = 69.0 + 12.0 * log2f(f0 / 440.0)

        let targetNote = quantizeMIDI(midi, musicalKey: musicalKey)
        lockedTargetMIDI = targetNote

        let diffSemitones = min(max(Float(targetNote) - midi, -3.5), 3.5)
        let hardRatio = powf(2.0, (diffSemitones * strength) / 12.0)
        targetRatio = min(max(hardRatio, 0.80), 1.25)
    }

    private func quantizeMIDI(_ midi: Float, musicalKey: MusicalKey?) -> Int {
        // Hysteresis hold: flatten natural vibrato (up to ±62 cents) onto the currently locked note
        if lockedTargetMIDI > 0 && abs(midi - Float(lockedTargetMIDI)) < 0.62 {
            return lockedTargetMIDI
        }

        let center = Int(midi.rounded())
        guard let key = musicalKey else {
            return center
        }

        // Gentle diatonic scale attraction (+18 cents preference for in-key scale degrees, while still permitting deliberate chromatics)
        let baseMask = key.isMinor ? Self.minorScaleMask : Self.majorScaleMask
        var bestNote = center
        var bestDist: Float = 99.0
        for candidate in (center - 1)...(center + 1) {
            let relPC = (((candidate - key.rootPitchClass) % 12) + 12) % 12
            let inScale = (baseMask & (1 << relPC)) != 0
            let dist = abs(midi - Float(candidate)) - (inScale ? 0.18 : 0.0)
            if dist < bestDist {
                bestDist = dist
                bestNote = candidate
            }
        }
        return bestNote
    }

    @inline(__always)
    private func readInterpolated(delay: Float) -> Float {
        var pos = Float(writeIndex) - delay
        while pos < 0 { pos += Float(bufSize) }
        let i0 = Int(pos) & bufMask
        let i1 = (i0 + 1) & bufMask
        let frac = pos - floorf(pos)
        return ring[i0] * (1.0 - frac) + ring[i1] * frac
    }
}

// MARK: - Pitch-Modulated Stereo Vocal Micro-Doubler (22 ms L / 33 ms R, ±0.55 ms detune, 220 Hz – 4.2 kHz)

private final class StereoMicroDoubler {
    private var buffer: [Float]
    private var writeIndex: Int = 0
    private let baseDelayL: Float
    private let baseDelayR: Float
    private let modDepthSamples: Float
    private var phaseL: Float = 0.0
    private var phaseR: Float = 1.7
    private let phaseIncL: Float
    private let phaseIncR: Float

    private let lpCoeff: Float
    private let hpCoeff: Float
    private var lpState: Float = 0.0
    private var hpPrevIn: Float = 0.0
    private var hpPrevOut: Float = 0.0

    init(sampleRate: Float) {
        let capacity = max(Int(sampleRate * 0.065) + 8, 64)
        self.buffer = Array(repeating: 0.0, count: capacity)
        self.baseDelayL = 0.0225 * sampleRate
        self.baseDelayR = 0.0335 * sampleRate
        self.modDepthSamples = 0.00055 * sampleRate
        self.phaseIncL = (2.0 * Float.pi * 0.53) / sampleRate
        self.phaseIncR = (2.0 * Float.pi * 0.69) / sampleRate

        let dt = 1.0 / sampleRate
        let lpRC = 1.0 / (2.0 * Float.pi * 4200.0)
        self.lpCoeff = dt / (lpRC + dt)
        let hpRC = 1.0 / (2.0 * Float.pi * 220.0)
        self.hpCoeff = hpRC / (hpRC + dt)
    }

    func reset() {
        for i in 0..<buffer.count { buffer[i] = 0.0 }
        writeIndex = 0
        lpState = 0.0
        hpPrevIn = 0.0
        hpPrevOut = 0.0
    }

    @inline(__always)
    func process(monoInput: Float) -> (left: Float, right: Float) {
        // Band-limit input before modulated taps so low-end stays tight & high sibilants never phase
        lpState += lpCoeff * (monoInput - lpState)
        let shaped = hpCoeff * (hpPrevOut + lpState - hpPrevIn)
        hpPrevIn = lpState
        hpPrevOut = shaped

        buffer[writeIndex] = shaped

        phaseL += phaseIncL
        if phaseL > 2.0 * Float.pi { phaseL -= 2.0 * Float.pi }
        phaseR += phaseIncR
        if phaseR > 2.0 * Float.pi { phaseR -= 2.0 * Float.pi }

        let delayL = baseDelayL + sinf(phaseL) * modDepthSamples
        let delayR = baseDelayR - sinf(phaseR) * modDepthSamples

        let outL = readInterpolated(delaySamples: delayL)
        let outR = readInterpolated(delaySamples: delayR)

        writeIndex += 1
        if writeIndex >= buffer.count { writeIndex = 0 }

        return (outL, outR)
    }

    @inline(__always)
    private func readInterpolated(delaySamples: Float) -> Float {
        let count = buffer.count
        var readPos = Float(writeIndex) - delaySamples
        while readPos < 0 { readPos += Float(count) }
        let idx0 = Int(readPos) % count
        let idx1 = (idx0 + 1) % count
        let frac = readPos - floorf(readPos)
        return buffer[idx0] * (1.0 - frac) + buffer[idx1] * frac
    }
}

// MARK: - Zero-Latency Direct Form II Transposed Stereo Biquad EQ

private struct StereoBiquad {
    private var b0: Float = 1.0
    private var b1: Float = 0.0
    private var b2: Float = 0.0
    private var a1: Float = 0.0
    private var a2: Float = 0.0

    private var z1L: Float = 0.0
    private var z2L: Float = 0.0
    private var z1R: Float = 0.0
    private var z2R: Float = 0.0

    mutating func resetState() {
        z1L = 0; z2L = 0
        z1R = 0; z2R = 0
    }

    mutating func setBypass() {
        b0 = 1.0; b1 = 0.0; b2 = 0.0
        a1 = 0.0; a2 = 0.0
    }

    mutating func setPeaking(freqHz: Float, q: Float, gainDB: Float, sampleRate: Float) {
        guard abs(gainDB) > 0.01 else {
            setBypass()
            return
        }
        let clampedFreq = min(max(freqHz, 20.0), sampleRate * 0.44)
        let A = powf(10.0, gainDB / 40.0)
        let w0 = 2.0 * Float.pi * clampedFreq / sampleRate
        let cosW0 = cosf(w0)
        let sinW0 = sinf(w0)
        let alpha = sinW0 / (2.0 * max(q, 0.1))

        let rawA0 = 1.0 + alpha / A
        let invA0 = 1.0 / rawA0
        b0 = (1.0 + alpha * A) * invA0
        b1 = (-2.0 * cosW0) * invA0
        b2 = (1.0 - alpha * A) * invA0
        a1 = (-2.0 * cosW0) * invA0
        a2 = (1.0 - alpha / A) * invA0
    }

    mutating func setHighShelf(freqHz: Float, gainDB: Float, sampleRate: Float) {
        guard abs(gainDB) > 0.01 else {
            setBypass()
            return
        }
        let clampedFreq = min(max(freqHz, 1000.0), sampleRate * 0.42)
        let A = powf(10.0, gainDB / 40.0)
        let w0 = 2.0 * Float.pi * clampedFreq / sampleRate
        let cosW0 = cosf(w0)
        let sinW0 = sinf(w0)
        let alpha = sinW0 * 0.5 * sqrtf(2.0)
        let twoSqrtAAlpha = 2.0 * sqrtf(A) * alpha

        let rawA0 = (A + 1.0) - (A - 1.0) * cosW0 + twoSqrtAAlpha
        let invA0 = 1.0 / rawA0
        b0 = (A * ((A + 1.0) + (A - 1.0) * cosW0 + twoSqrtAAlpha)) * invA0
        b1 = (-2.0 * A * ((A - 1.0) + (A + 1.0) * cosW0)) * invA0
        b2 = (A * ((A + 1.0) + (A - 1.0) * cosW0 - twoSqrtAAlpha)) * invA0
        a1 = (2.0 * ((A - 1.0) - (A + 1.0) * cosW0)) * invA0
        a2 = ((A + 1.0) - (A - 1.0) * cosW0 - twoSqrtAAlpha) * invA0
    }

    @inline(__always)
    mutating func process(inL: Float, inR: Float) -> (Float, Float) {
        let outL = b0 * inL + z1L
        z1L = b1 * inL - a1 * outL + z2L
        z2L = b2 * inL - a2 * outL

        let outR = b0 * inR + z1R
        z1R = b1 * inR - a1 * outR + z2R
        z2R = b2 * inR - a2 * outR

        return (outL, outR)
    }
}

// MARK: - Warm Analog-Voiced Band-Limited Stereo Delay Line (260 Hz – 2.95 kHz)

private final class FilteredEchoLine {
    private var buffer: [Float]
    private var writeIndex: Int = 0
    private var delaySamples: Int
    private let lpCoeff: Float
    private let hpCoeff: Float
    private var lpState: Float = 0.0
    private var hpPrevIn: Float = 0.0
    private var hpPrevOut: Float = 0.0

    init(maxSamples: Int, sampleRate: Float) {
        self.buffer = Array(repeating: 0.0, count: max(maxSamples, 2))
        self.delaySamples = min(Int(sampleRate * 0.20), maxSamples - 1)

        // 2.95 kHz tape/BBD warm high-cut so delay repeats melt behind vocal lyrics
        let lpRC = 1.0 / (2.0 * Float.pi * 2950.0)
        let dt = 1.0 / sampleRate
        self.lpCoeff = dt / (lpRC + dt)

        let hpRC = 1.0 / (2.0 * Float.pi * 260.0)
        self.hpCoeff = hpRC / (hpRC + dt)
    }

    func setDelaySamples(_ samples: Int) {
        delaySamples = min(max(samples, 1), buffer.count - 1)
    }

    func reset() {
        for i in 0..<buffer.count { buffer[i] = 0.0 }
        writeIndex = 0
        lpState = 0.0
        hpPrevIn = 0.0
        hpPrevOut = 0.0
    }

    @inline(__always)
    func process(input: Float, feedback: Float) -> Float {
        var readIndex = writeIndex - delaySamples
        if readIndex < 0 { readIndex += buffer.count }
        let delayed = buffer[readIndex]

        lpState += lpCoeff * (delayed - lpState)
        let shaped = hpCoeff * (hpPrevOut + lpState - hpPrevIn)
        hpPrevIn = lpState
        hpPrevOut = shaped

        buffer[writeIndex] = input + shaped * feedback
        writeIndex += 1
        if writeIndex >= buffer.count { writeIndex = 0 }
        return shaped
    }
}

// MARK: - Phase-Coherent Midrange Vocal-Pocket Ducker (320 Hz – 3.8 kHz Dynamic Carve)

/// Gently attenuates ONLY the crowded 320 Hz – 3.8 kHz midrange of the backing track by up to ~1.7 dB
/// while the singer is actively singing, leaving bass/kick (<320 Hz) and hi-hat air (>3.8 kHz) untouched.
/// Bit-transparent (`low + mid + high == input`) when idle.
public struct VocalPocketDucker: Sendable {
    private let attackCoeff: Float
    private let releaseCoeff: Float
    private let lowSplitCoeff: Float
    private let highSplitCoeff: Float

    private var vocalEnvDB: Float = -96.0
    private var smoothedMidGain: Float = 1.0
    private var lowL: Float = 0.0
    private var lowR: Float = 0.0
    private var lpHighL: Float = 0.0
    private var lpHighR: Float = 0.0

    public init(sampleRate: Double) {
        let sr = Float(max(sampleRate, 44_100.0))
        self.attackCoeff = expf(-1.0 / (0.010 * sr))
        self.releaseCoeff = expf(-1.0 / (0.160 * sr))

        let dt = 1.0 / sr
        let lowRC = 1.0 / (2.0 * Float.pi * 320.0)
        self.lowSplitCoeff = dt / (lowRC + dt)

        let highRC = 1.0 / (2.0 * Float.pi * 3800.0)
        self.highSplitCoeff = dt / (highRC + dt)
    }

    public mutating func reset() {
        vocalEnvDB = -96.0
        smoothedMidGain = 1.0
        lowL = 0; lowR = 0
        lpHighL = 0; lpHighR = 0
    }

    @inline(__always)
    public mutating func process(
        backingL: Float,
        backingR: Float,
        vocalL: Float,
        vocalR: Float,
        isEnabled: Bool
    ) -> (outL: Float, outR: Float) {
        // Maintain filter states continuously so toggling never clicks
        lowL += lowSplitCoeff * (backingL - lowL)
        lowR += lowSplitCoeff * (backingR - lowR)

        lpHighL += highSplitCoeff * (backingL - lpHighL)
        lpHighR += highSplitCoeff * (backingR - lpHighR)

        // Exact complementary decomposition: low + mid + high == backing
        let midL = lpHighL - lowL
        let midR = lpHighR - lowR
        let highL = backingL - lpHighL
        let highR = backingR - lpHighR

        let targetMidGain: Float
        if isEnabled {
            let vPeak = max(abs(vocalL), abs(vocalR))
            let vDB = 20.0 * log10f(max(vPeak, 1e-5))
            if vDB > vocalEnvDB {
                vocalEnvDB = vDB + attackCoeff * (vocalEnvDB - vDB)
            } else {
                vocalEnvDB = vDB + releaseCoeff * (vocalEnvDB - vDB)
            }

            // Soft threshold at -35 dBFS, smoothly reaching max -1.75 dB (gain ~0.817) around -11 dBFS
            if vocalEnvDB > -35.0 {
                let norm = min((vocalEnvDB + 35.0) / 24.0, 1.0)
                let cutDB = 1.75 * norm
                targetMidGain = powf(10.0, -cutDB / 20.0)
            } else {
                targetMidGain = 1.0
            }
        } else {
            vocalEnvDB = -96.0
            targetMidGain = 1.0
        }

        let coeff = targetMidGain < smoothedMidGain ? attackCoeff : releaseCoeff
        smoothedMidGain = targetMidGain + coeff * (smoothedMidGain - targetMidGain)

        let outL = lowL + midL * smoothedMidGain + highL
        let outR = lowR + midR * smoothedMidGain + highR
        return (outL, outR)
    }
}

// MARK: - Transparent Streaming Loudness & True-Peak Export Normalizer

public enum MixLoudnessNormalizer {
    /// Computes a single static linear mastering gain for an exported mix or vocal stem so the song's
    /// active loudness matches modern streaming playback (~-14.5 dBFS gated RMS, -0.8 dBTP ceiling)
    /// while preserving 100% of the singer's natural dynamic expression.
    public static func computeMasteringGain(
        peakAmplitude: Float,
        gatedRMS: Float,
        isVocalOnly: Bool
    ) -> Float {
        guard peakAmplitude > 1e-4 else { return 1.0 }

        let targetPeak: Float = 0.91 // ~ -0.82 dBFS true-peak headroom for 256 kbps AAC encoding
        let maxBoostLinear: Float = isVocalOnly ? 2.51 : 2.66 // cap lift at ~ +8.0 to +8.5 dB

        if isVocalOnly || gatedRMS <= 1e-4 {
            // Clean peak normalization with capped boost so quiet room noise is never over-amplified
            let peakGain = targetPeak / peakAmplitude
            return min(max(peakGain, 0.5), maxBoostLinear)
        }

        // Target active gated RMS around -14.5 dBFS (0.188 linear) for full mix
        let targetRMS: Float = 0.188
        let desiredGain = min(targetRMS / gatedRMS, maxBoostLinear)

        // Allow up to ~1.8 dB of transparent soft-ceiling catching on isolated micro-transients,
        // while pulling down hot mixes so nothing ever clips.
        let safePeakGain = (targetPeak * 1.22) / peakAmplitude
        return min(max(min(desiredGain, safePeakGain), 0.45), maxBoostLinear)
    }
}
