import Foundation

/// Allocation-free, transparent zero-latency (0.0 ms) vocal front-end + stereo echo DSP.
/// Chain: 80Hz HPF -> Mic Gain -> Soft Downward Expander (Noise Reduction) -> Soft-Knee Compressor -> 5.8kHz Split-Band De-Esser
/// Paired with Apple's native 0.0 ms `MatrixReverb` AudioUnit in the CoreAudio HAL callback.
public final class VocalProcessor {
    private let sampleRate: Float
    private let attackCoeff: Float
    private let releaseCoeff: Float
    private let paramSmoothCoeff: Float
    private let hpfCoeff: Float

    // Noise Reduction (Soft Downward Expander) coefficients & state
    private let nrAttackCoeff: Float
    private let nrReleaseCoeff: Float
    private let nrHoldSamples: Int
    private var nrEnvelopeDB: Float = -96.0
    private var nrHoldCounter: Int = 0
    private var nrGainSmoothed: Float = 1.0

    // Split-Band 5.8 kHz De-Esser coefficients & state (phase-coherent complementary crossover)
    private let deEssAttackCoeff: Float
    private let deEssReleaseCoeff: Float
    private let deEssSplitCoeff: Float
    private var deEssEnvelopeDB: Float = -96.0
    private var deEssLowL: Float = 0.0
    private var deEssLowR: Float = 0.0

    // 80Hz high-pass state (removes mic rumble / breath pops)
    private var hpfPrevInL: Float = 0.0
    private var hpfPrevOutL: Float = 0.0
    private var hpfPrevInR: Float = 0.0
    private var hpfPrevOutR: Float = 0.0

    private var smoothedGain: Float = 1.0
    private var smoothedOutputVolume: Float = 1.0
    private var smoothedMakeup: Float = 1.0
    private var smoothedEchoAmount: Float = 0.0
    private var envelopeDB: Float = -96.0

    private var cachedCompAmount: Float = -1.0
    private var cachedSpec = VocalSettings().compressorSpec
    private var cachedPreset: VocalPreset = .ktv

    // Warm band-limited stereo echo delay lines (up to 600 ms per channel)
    private let echoL: FilteredEchoLine
    private let echoR: FilteredEchoLine

    public init(sampleRate: Double) {
        let sr = Float(max(sampleRate, 44_100.0))
        self.sampleRate = sr
        self.attackCoeff = expf(-1.0 / (0.008 * sr))
        self.releaseCoeff = expf(-1.0 / (0.110 * sr))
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

        // First-order 80 Hz high-pass filter
        let rc = 1.0 / (2.0 * Float.pi * 80.0)
        self.hpfCoeff = rc / (rc + dt)

        let maxEchoSamples = Int(sr * 0.600) + 1
        self.echoL = FilteredEchoLine(maxSamples: maxEchoSamples, sampleRate: sr)
        self.echoR = FilteredEchoLine(maxSamples: maxEchoSamples, sampleRate: sr)

        applyEchoProfile(VocalPreset.ktv.echoProfile)
    }

    public func reset() {
        hpfPrevInL = 0; hpfPrevOutL = 0
        hpfPrevInR = 0; hpfPrevOutR = 0
        envelopeDB = -96.0
        nrEnvelopeDB = -96.0
        nrHoldCounter = 0
        nrGainSmoothed = 1.0
        deEssEnvelopeDB = -96.0
        deEssLowL = 0.0
        deEssLowR = 0.0
        echoL.reset()
        echoR.reset()
    }

    private func applyEchoProfile(_ profile: VocalEchoProfile) {
        echoL.setDelaySamples(Int((profile.delayLeftMs / 1000.0) * sampleRate))
        echoR.setDelaySamples(Int((profile.delayRightMs / 1000.0) * sampleRate))
    }

    /// Stage 1 (Pre-Reverb): 80Hz HPF -> Mic Gain -> Noise Reduction -> Compressor -> De-Esser.
    @inline(__always)
    public func processFrontEnd(
        inL: Float,
        inR: Float,
        targetGainLinear: Float,
        noiseReduction: Float,
        compressorAmount: Float,
        deEssAmount: Float
    ) -> (outL: Float, outR: Float, inputEnergy: Float, grDB: Float) {
        if compressorAmount != cachedCompAmount {
            cachedCompAmount = compressorAmount
            cachedSpec = VocalSettings(compressorAmount: Double(compressorAmount)).compressorSpec
        }
        let spec = cachedSpec

        smoothedGain = targetGainLinear + paramSmoothCoeff * (smoothedGain - targetGainLinear)
        smoothedMakeup = spec.makeupGainLinear + paramSmoothCoeff * (smoothedMakeup - spec.makeupGainLinear)

        // 1. 80 Hz HPF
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
                // Soft 3:1 downward expansion capped at -28 dB floor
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

        let energy = 0.5 * (gL * gL + gR * gR)
        let peak = max(abs(gL), abs(gR))
        let levelDB = 20.0 * log10f(max(peak, 1e-5))

        // 4. Transparent Zero-Latency Vocal Compressor
        if levelDB > envelopeDB {
            envelopeDB = levelDB + attackCoeff * (envelopeDB - levelDB)
        } else {
            envelopeDB = levelDB + releaseCoeff * (envelopeDB - levelDB)
        }

        let grDB = spec.gainReductionDB(forInputDB: envelopeDB)
        let compGain = (grDB > 0.001 ? powf(10.0, -grDB / 20.0) : 1.0) * smoothedMakeup

        var compL = gL * compGain
        var compR = gR * compGain

        // 5. Phase-Coherent Split-Band 5.5 kHz Vocal De-Esser (tames harsh S/SH/C before Reverb!)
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
                // Smoothly attenuate up to 78% (~13 dB) of the >5.5 kHz sibilant band only
                let maxCut = min(0.78 * deEssAmount, 0.78)
                let cutFraction = min((overDB / 14.0) * maxCut, maxCut)
                let highGain = 1.0 - cutFraction
                compL = deEssLowL + sibL * highGain
                compR = deEssLowR + sibR * highGain
            }
        }

        return (compL, compR, energy, grDB)
    }

    /// Stage 2 (Post-Reverb): Adds warm stereo echo from dry vocal, applies master output volume & transparent limiter.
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
        if preset != cachedPreset {
            cachedPreset = preset
            applyEchoProfile(preset.echoProfile)
        }

        smoothedEchoAmount = echoAmount + paramSmoothCoeff * (smoothedEchoAmount - echoAmount)
        smoothedOutputVolume = targetOutputVolume + paramSmoothCoeff * (smoothedOutputVolume - targetOutputVolume)

        var echoOutL: Float = 0.0
        var echoOutR: Float = 0.0
        if echoAmount > 0.001 || smoothedEchoAmount > 0.001 {
            let monoDry = (dryL + dryR) * 0.5
            let fb = min(cachedPreset.echoProfile.maxFeedback * (0.55 + 0.50 * smoothedEchoAmount), 0.48)
            let wetGain = smoothedEchoAmount * 0.32
            echoOutL = echoL.process(input: monoDry, feedback: fb) * wetGain
            echoOutR = echoR.process(input: monoDry, feedback: fb) * wetGain
        }

        let outL = (reverbOutL + echoOutL) * smoothedOutputVolume
        let outR = (reverbOutR + echoOutR) * smoothedOutputVolume
        return (Self.softLimit(outL), Self.softLimit(outR))
    }

    @inline(__always)
    private static func softLimit(_ x: Float) -> Float {
        let absX = abs(x)
        if absX <= 0.95 { return x }
        let sign: Float = x >= 0 ? 1.0 : -1.0
        return sign * (0.95 + 0.045 * tanhf((absX - 0.95) / 0.045))
    }
}

// MARK: - Warm Band-Limited Stereo Echo Line (250 Hz – 3.8 kHz feedback loop)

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
        self.delaySamples = min(Int(sampleRate * 0.22), maxSamples - 1)

        let lpRC = 1.0 / (2.0 * Float.pi * 3800.0)
        let dt = 1.0 / sampleRate
        self.lpCoeff = dt / (lpRC + dt)

        let hpRC = 1.0 / (2.0 * Float.pi * 250.0)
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
