import Foundation

/// Allocation-free, transparent zero-latency (0.0 ms) vocal front-end + stereo echo DSP.
/// Paired with Apple's native 0.0 ms `MatrixReverb` AudioUnit in the CoreAudio HAL callback.
public final class VocalProcessor {
    private let sampleRate: Float
    private let attackCoeff: Float
    private let releaseCoeff: Float
    private let paramSmoothCoeff: Float
    private let hpfCoeff: Float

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

        // First-order 80 Hz high-pass filter
        let rc = 1.0 / (2.0 * Float.pi * 80.0)
        let dt = 1.0 / sr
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
        echoL.reset()
        echoR.reset()
    }

    private func applyEchoProfile(_ profile: VocalEchoProfile) {
        echoL.setDelaySamples(Int((profile.delayLeftMs / 1000.0) * sampleRate))
        echoR.setDelaySamples(Int((profile.delayRightMs / 1000.0) * sampleRate))
    }

    /// Stage 1 (Pre-Reverb): 80Hz HPF -> Mic Gain -> Transparent Zero-Latency Vocal Compressor.
    @inline(__always)
    public func processFrontEnd(
        inL: Float,
        inR: Float,
        targetGainLinear: Float,
        compressorAmount: Float
    ) -> (outL: Float, outR: Float, inputEnergy: Float, grDB: Float) {
        if compressorAmount != cachedCompAmount {
            cachedCompAmount = compressorAmount
            cachedSpec = VocalSettings(compressorAmount: Double(compressorAmount)).compressorSpec
        }
        let spec = cachedSpec

        smoothedGain = targetGainLinear + paramSmoothCoeff * (smoothedGain - targetGainLinear)
        smoothedMakeup = spec.makeupGainLinear + paramSmoothCoeff * (smoothedMakeup - spec.makeupGainLinear)

        let hpL = hpfCoeff * (hpfPrevOutL + inL - hpfPrevInL)
        hpfPrevInL = inL
        hpfPrevOutL = hpL

        let hpR = hpfCoeff * (hpfPrevOutR + inR - hpfPrevInR)
        hpfPrevInR = inR
        hpfPrevOutR = hpR

        let gL = hpL * smoothedGain
        let gR = hpR * smoothedGain

        let energy = 0.5 * (gL * gL + gR * gR)
        let peak = max(abs(gL), abs(gR))
        let levelDB = 20.0 * log10f(max(peak, 1e-5))

        if levelDB > envelopeDB {
            envelopeDB = levelDB + attackCoeff * (envelopeDB - levelDB)
        } else {
            envelopeDB = levelDB + releaseCoeff * (envelopeDB - levelDB)
        }

        let grDB = spec.gainReductionDB(forInputDB: envelopeDB)
        let compGain = (grDB > 0.001 ? powf(10.0, -grDB / 20.0) : 1.0) * smoothedMakeup

        return (gL * compGain, gR * compGain, energy, grDB)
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
