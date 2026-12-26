import Accelerate
import Foundation

public struct MusicalKey: Equatable, Codable, Sendable {
    private static let majorNames = ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
    private static let minorNames = ["Cm", "C♯m", "Dm", "E♭m", "Em", "Fm", "F♯m", "Gm", "G♯m", "Am", "B♭m", "Bm"]

    /// Pitch class `0...11` (`0 = C`, `7 = G`, `9 = A`, etc.).
    public let rootPitchClass: Int
    public let isMinor: Bool

    public init(rootPitchClass: Int, isMinor: Bool) {
        self.rootPitchClass = ((rootPitchClass % 12) + 12) % 12
        self.isMinor = isMinor
    }

    public var shortName: String {
        isMinor ? Self.minorNames[rootPitchClass] : Self.majorNames[rootPitchClass]
    }

    public func transposed(by semitones: Int) -> MusicalKey {
        MusicalKey(rootPitchClass: rootPitchClass + semitones, isMinor: isMinor)
    }
}

public struct TrackKeyAnalysis: Equatable, Sendable {
    public let detectedKey: MusicalKey
    /// Normalized 12-bin tonal chroma distribution (`0 = C ... 11 = B`).
    public let chroma: [Float]
    /// Best sustained high-energy chorus preview start time (in seconds).
    public let chorusStartTime: TimeInterval
    /// Duration of the chorus preview loop (typically 14s).
    public let chorusDuration: TimeInterval
    public let confidence: Float

    public init(
        detectedKey: MusicalKey,
        chroma: [Float],
        chorusStartTime: TimeInterval,
        chorusDuration: TimeInterval,
        confidence: Float
    ) {
        self.detectedKey = detectedKey
        self.chroma = chroma
        self.chorusStartTime = chorusStartTime
        self.chorusDuration = chorusDuration
        self.confidence = confidence
    }
}

public struct KeyRecommendation: Equatable, Sendable {
    public let recommendedSemitones: Int
    public let alternativeSemitones: Int?
    public let minNoteName: String
    public let maxNoteName: String
    public let voicedFrameCount: Int

    public init(
        recommendedSemitones: Int,
        alternativeSemitones: Int?,
        minNoteName: String,
        maxNoteName: String,
        voicedFrameCount: Int
    ) {
        self.recommendedSemitones = recommendedSemitones
        self.alternativeSemitones = alternativeSemitones
        self.minNoteName = minNoteName
        self.maxNoteName = maxNoteName
        self.voicedFrameCount = voicedFrameCount
    }
}

public enum KeyFinderDSP {
    private static let noteNames = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]

    // Temperley / Krumhansl-Kessler tonal hierarchy profiles
    private static let majorProfile: [Float] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minorProfile: [Float] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    public static func midiToNoteName(_ midi: Int) -> String {
        let clamped = min(max(midi, 12), 108)
        let pc = ((clamped % 12) + 12) % 12
        let octave = (clamped / 12) - 1
        return "\(noteNames[pc])\(octave)"
    }

    // MARK: - 1. Backing Track Key & Chorus Section Analysis (< 6 ms via Accelerate vDSP)

    public static func analyzeBackingTrack(
        left: [Float],
        right: [Float],
        sampleRate: Double
    ) -> TrackKeyAnalysis {
        let frameCount = min(left.count, right.count)
        let sr = max(sampleRate, 8000.0)
        let totalDuration = Double(frameCount) / sr

        let chorus = locateChorusWindow(left: left, right: right, sampleRate: sr, totalDuration: totalDuration)

        // Downsample mono center signal to ~8,000 Hz for high-resolution (1.95 Hz/bin) tonal chroma analysis
        let decimFactor = max(Int((sr / 8000.0).rounded()), 1)
        let decimatedSR = Float(sr) / Float(decimFactor)
        let mono8k = decimateMono(left: left, right: right, factor: decimFactor)

        let fftN = 4096
        let log2N = vDSP_Length(12)
        guard mono8k.count >= fftN,
              let fftSetup = vDSP_create_fftsetup(log2N, FFTRadix(kFFTRadix2)) else {
            return TrackKeyAnalysis(
                detectedKey: MusicalKey(rootPitchClass: 0, isMinor: false),
                chroma: Array(repeating: 1.0 / 12.0, count: 12),
                chorusStartTime: chorus.start,
                chorusDuration: chorus.duration,
                confidence: 0.0
            )
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var hann = [Float](repeating: 0, count: fftN)
        vDSP_hann_window(&hann, vDSP_Length(fftN), Int32(vDSP_HANN_NORM))

        // Analyze active body (12% to 88% when track is long) with ~160 evenly spaced STFT windows
        let startIdx = mono8k.count > fftN * 6 ? Int(Double(mono8k.count) * 0.12) : 0
        let endIdx = mono8k.count > fftN * 6 ? max(Int(Double(mono8k.count) * 0.88), startIdx + fftN) : mono8k.count
        let span = max(endIdx - startIdx - fftN, 1)
        let hop = max(span / 160, fftN / 2)

        let halfN = fftN / 2
        var windowed = [Float](repeating: 0, count: fftN)
        var realPart = [Float](repeating: 0, count: halfN)
        var imagPart = [Float](repeating: 0, count: halfN)
        var mags = [Float](repeating: 0, count: halfN)
        var chroma = [Float](repeating: 0, count: 12)

        let minBin = max(Int(ceilf(85.0 * Float(fftN) / decimatedSR)), 2)
        let maxBin = min(Int(floorf(1750.0 * Float(fftN) / decimatedSR)), halfN - 3)

        var pos = startIdx
        while pos + fftN <= endIdx {
            mono8k.withUnsafeBufferPointer { srcPtr in
                guard let base = srcPtr.baseAddress else { return }
                vDSP_vmul(base + pos, 1, hann, 1, &windowed, 1, vDSP_Length(fftN))
            }

            var meanSq: Float = 0
            vDSP_measqv(windowed, 1, &meanSq, vDSP_Length(fftN))
            if meanSq < 1e-6 {
                pos += hop
                continue
            }

            realPart.withUnsafeMutableBufferPointer { rBuf in
                imagPart.withUnsafeMutableBufferPointer { iBuf in
                    guard let rPtr = rBuf.baseAddress, let iPtr = iBuf.baseAddress else { return }
                    var split = DSPSplitComplex(realp: rPtr, imagp: iPtr)
                    windowed.withUnsafeBufferPointer { wBuf in
                        wBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cPtr in
                            vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(halfN))
                        }
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, log2N, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(halfN))
                }
            }

            // Pick narrowband harmonic peaks above local moving average to reject broadband drums/percussion
            if minBin < maxBin {
                for k in minBin...maxBin {
                    let m = mags[k]
                    guard m > mags[k - 1] && m >= mags[k + 1] else { continue }

                    let wLo = max(minBin - 1, k - 6)
                    let wHi = min(maxBin + 1, k + 6)
                    var localSum: Float = 0
                    for j in wLo...wHi { localSum += mags[j] }
                    let localMean = localSum / Float(wHi - wLo + 1)
                    guard m > localMean * 1.32 else { continue }

                    // Parabolic peak interpolation for sub-bin frequency accuracy
                    let alpha = mags[k - 1]
                    let beta = m
                    let gamma = mags[k + 1]
                    let denom = alpha - 2.0 * beta + gamma
                    let delta: Float = abs(denom) > 1e-6 ? 0.5 * (alpha - gamma) / denom : 0.0
                    let exactFreq = (Float(k) + min(max(delta, -0.5), 0.5)) * decimatedSR / Float(fftN)
                    guard exactFreq >= 80.0 else { continue }

                    let midi = 69.0 + 12.0 * log2f(exactFreq / 440.0)
                    let nearestNote = roundf(midi)
                    let detune = abs(midi - nearestNote)
                    guard detune < 0.42 else { continue }

                    // Gently downweight high harmonics so fundamentals & low-mid chord tones lead
                    let registerWeight: Float = exactFreq < 700.0 ? 1.0 : (700.0 / exactFreq)
                    let tuneWeight = cosf(detune * Float.pi)
                    let weight = log1pf(m * 12.0) * registerWeight * max(tuneWeight, 0.2)
                    let pc = ((Int(nearestNote) % 12) + 12) % 12
                    chroma[pc] += weight
                }
            }

            pos += hop
        }

        let chromaSum = chroma.reduce(0, +)
        if chromaSum > 1e-5 {
            for i in 0..<12 { chroma[i] /= chromaSum }
        } else {
            chroma = Array(repeating: 1.0 / 12.0, count: 12)
        }

        // Correlate against all 12 Major and 12 Minor profiles
        var bestCorr: Float = -2.0
        var secondCorr: Float = -2.0
        var bestKey = MusicalKey(rootPitchClass: 0, isMinor: false)

        for root in 0..<12 {
            let majRotated = rotateProfile(majorProfile, toRoot: root)
            let majScore = pearsonCorrelation(chroma, majRotated)
            if majScore > bestCorr {
                secondCorr = bestCorr
                bestCorr = majScore
                bestKey = MusicalKey(rootPitchClass: root, isMinor: false)
            } else if majScore > secondCorr {
                secondCorr = majScore
            }

            let minRotated = rotateProfile(minorProfile, toRoot: root)
            let minScore = pearsonCorrelation(chroma, minRotated)
            if minScore > bestCorr {
                secondCorr = bestCorr
                bestCorr = minScore
                bestKey = MusicalKey(rootPitchClass: root, isMinor: true)
            } else if minScore > secondCorr {
                secondCorr = minScore
            }
        }

        let confidence = min(max((bestCorr - max(secondCorr, 0)) * 2.5 + max(bestCorr, 0) * 0.5, 0), 1)
        return TrackKeyAnalysis(
            detectedKey: bestKey,
            chroma: chroma,
            chorusStartTime: chorus.start,
            chorusDuration: chorus.duration,
            confidence: confidence
        )
    }

    // MARK: - 2. Real-Time YIN Vocal Pitch Detector & A-Cappella Key Matcher

    /// Detects instantaneous fundamental vocal pitch (`80 Hz ... 920 Hz`) for live UI note feedback.
    public static func detectLivePitch(
        samples: [Float],
        sampleRate: Double
    ) -> (frequencyHz: Float, midi: Float, noteName: String)? {
        let decimFactor = max(Int((sampleRate / 16_000.0).rounded()), 1)
        let sr16k = Float(sampleRate) / Float(decimFactor)
        let mono16k = decimateMonoSingle(samples: samples, factor: decimFactor)
        let windowSize = 512
        guard mono16k.count >= windowSize * 2 else { return nil }

        let start = mono16k.count - windowSize * 2
        guard let est = yinEstimateFrame(
            buffer: mono16k,
            offset: start,
            windowSize: windowSize,
            sampleRate: sr16k
        ) else {
            return nil
        }

        let midi = 69.0 + 12.0 * log2f(est.freqHz / 440.0)
        let rounded = Int(midi.rounded())
        return (est.freqHz, midi, midiToNoteName(rounded))
    }

    /// Analyzes 2–5 seconds of a cappella chorus singing, auto-calibrates the singer's floating tuning offset,
    /// and finds the backing track semitone shift (`-6 ... +6`) that best matches the singer's natural key!
    public static func recommendKeyShift(
        vocalSamples: [Float],
        sampleRate: Double,
        trackAnalysis: TrackKeyAnalysis
    ) -> KeyRecommendation? {
        let decimFactor = max(Int((sampleRate / 16_000.0).rounded()), 1)
        let sr16k = Float(sampleRate) / Float(decimFactor)
        let mono16k = decimateMonoSingle(samples: vocalSamples, factor: decimFactor)

        let windowSize = 512 // 32 ms @ 16 kHz
        let hopSize = 320    // 20 ms hop
        guard mono16k.count >= windowSize * 3 else { return nil }

        struct RawFrame {
            let midi: Float
            let clarity: Float
        }

        var rawFrames: [RawFrame] = []
        var offset = 0
        while offset + windowSize * 2 <= mono16k.count {
            if let est = yinEstimateFrame(
                buffer: mono16k,
                offset: offset,
                windowSize: windowSize,
                sampleRate: sr16k
            ) {
                let midi = 69.0 + 12.0 * log2f(est.freqHz / 440.0)
                if midi >= 41.0 && midi <= 83.0 { // F2 ... B5
                    rawFrames.append(RawFrame(midi: midi, clarity: 1.0 - est.aperiodicity))
                }
            } else {
                rawFrames.append(RawFrame(midi: -1.0, clarity: 0.0))
            }
            offset += hopSize
        }

        // Keep steady syllabic note frames (reject pitch glides/scoops > 0.45 semitones per 20 ms)
        var steadyFrames: [RawFrame] = []
        for i in 1..<(rawFrames.count - 1) {
            let cur = rawFrames[i]
            guard cur.midi > 0 else { continue }
            let prev = rawFrames[i - 1]
            let next = rawFrames[i + 1]
            let steadyPrev = prev.midi > 0 && abs(cur.midi - prev.midi) < 0.45
            let steadyNext = next.midi > 0 && abs(cur.midi - next.midi) < 0.45
            if steadyPrev || steadyNext {
                steadyFrames.append(cur)
            }
        }

        // Need at least ~0.36s of clear pitched vowels
        guard steadyFrames.count >= 18 else { return nil }

        // Auto-calibrate micro-tuning offset (a cappella singers rarely sing at exact A=440.0 Hz!)
        var sinSum: Float = 0
        var cosSum: Float = 0
        for f in steadyFrames {
            let frac = f.midi - roundf(f.midi) // -0.5 ... +0.5
            let angle = 2.0 * Float.pi * frac
            sinSum += sinf(angle) * f.clarity
            cosSum += cosf(angle) * f.clarity
        }
        let tuningOffset = atan2f(sinSum, cosSum) / (2.0 * Float.pi)

        // Build 12-bin pitch-class histogram of the singer's calibrated melody notes
        var vocalChroma = [Float](repeating: 0, count: 12)
        var calibratedMIDIs: [Int] = []
        calibratedMIDIs.reserveCapacity(steadyFrames.count)

        for f in steadyFrames {
            let corrected = f.midi - tuningOffset
            let nearest = roundf(corrected)
            let residual = abs(corrected - nearest)
            guard residual < 0.38 else { continue }

            let noteInt = Int(nearest)
            calibratedMIDIs.append(noteInt)
            let pc = ((noteInt % 12) + 12) % 12
            vocalChroma[pc] += f.clarity * cosf(residual * Float.pi)
        }

        guard calibratedMIDIs.count >= 14 else { return nil }
        let vSum = vocalChroma.reduce(0, +)
        guard vSum > 1e-4 else { return nil }
        for i in 0..<12 { vocalChroma[i] /= vSum }

        calibratedMIDIs.sort()
        let lowNote = calibratedMIDIs[max(Int(Double(calibratedMIDIs.count) * 0.10), 0)]
        let highNote = calibratedMIDIs[min(Int(Double(calibratedMIDIs.count) * 0.90), calibratedMIDIs.count - 1)]

        let baseTemplate = rotateProfile(
            trackAnalysis.detectedKey.isMinor ? minorProfile : majorProfile,
            toRoot: trackAnalysis.detectedKey.rootPitchClass
        )

        // Evaluate all shifts s in -6 ... +6
        var scoredShifts: [(shift: Int, score: Float)] = []
        for s in -6...6 {
            let shiftedTrackChroma = shiftChroma(trackAnalysis.chroma, bySemitones: s)
            let shiftedScaleTemplate = shiftChroma(baseTemplate, bySemitones: s)

            let cCorr = pearsonCorrelation(vocalChroma, shiftedTrackChroma)
            let sCorr = pearsonCorrelation(vocalChroma, shiftedScaleTemplate)
            var score = 0.56 * cCorr + 0.44 * sCorr

            // Gentle musical prior: smaller pitch shifts preserve instrumental timbre better,
            // and for -6 vs +6 (identical pitch classes mod 12), prefer -6 unless singer sang very high (>= C5)
            score -= 0.008 * abs(Float(s))
            if s == 6 && highNote < 72 {
                score -= 0.05
            } else if s == -6 && highNote >= 72 {
                score -= 0.05
            }

            scoredShifts.append((s, score))
        }

        scoredShifts.sort { $0.score > $1.score }
        let best = scoredShifts[0]

        // Pick a meaningful runner-up (excluding the +/-12 octave twin of -6/+6)
        let runnerUp = scoredShifts.dropFirst().first { candidate in
            abs(candidate.shift - best.shift) != 12 && (best.score - candidate.score) < 0.22
        }?.shift

        return KeyRecommendation(
            recommendedSemitones: best.shift,
            alternativeSemitones: runnerUp,
            minNoteName: midiToNoteName(lowNote),
            maxNoteName: midiToNoteName(highNote),
            voicedFrameCount: calibratedMIDIs.count
        )
    }

    // MARK: - Internal Helpers

    private static func locateChorusWindow(
        left: [Float],
        right: [Float],
        sampleRate: Double,
        totalDuration: TimeInterval
    ) -> (start: TimeInterval, duration: TimeInterval) {
        let targetLen = min(14.0, max(totalDuration, 1.0))
        guard totalDuration > 22.0 else {
            return (0.0, targetLen)
        }

        let blockFrames = max(Int(sampleRate * 0.5), 1) // 0.5s energy blocks
        let totalFrames = min(left.count, right.count)
        let numBlocks = totalFrames / blockFrames
        guard numBlocks > 8 else { return (0.0, targetLen) }

        var blockRMS = [Float](repeating: 0, count: numBlocks)
        let strideStep = max(blockFrames / 256, 1)
        for b in 0..<numBlocks {
            let base = b * blockFrames
            var sumSq: Float = 0
            var count = 0
            var i = 0
            while i < blockFrames {
                let m = 0.5 * (left[base + i] + right[base + i])
                sumSq += m * m
                count += 1
                i += strideStep
            }
            blockRMS[b] = count > 0 ? sqrtf(sumSq / Float(count)) : 0
        }

        let windowBlocks = max(Int((targetLen / 0.5).rounded()), 4)
        let searchStart = max(Int(Double(numBlocks) * 0.14), 0)
        let searchEnd = min(max(Int(Double(numBlocks) * 0.94), searchStart + windowBlocks), numBlocks)

        var bestBlock = searchStart
        var bestScore: Float = -1.0
        if searchStart + windowBlocks <= searchEnd {
            for b in searchStart...(searchEnd - windowBlocks) {
                var sum: Float = 0
                for w in 0..<windowBlocks {
                    sum += blockRMS[b + w]
                }
                // Slight preference for the first full chorus (around 25%–55% of the track)
                let progress = Float(b) / Float(max(numBlocks, 1))
                let positionBias: Float = (progress >= 0.22 && progress <= 0.58) ? 1.04 : 1.0
                let score = (sum / Float(windowBlocks)) * positionBias
                if score > bestScore {
                    bestScore = score
                    bestBlock = b
                }
            }
        }

        let startSec = min(max(Double(bestBlock) * 0.5, 0.0), max(totalDuration - targetLen, 0.0))
        return (startSec, targetLen)
    }

    private static func yinEstimateFrame(
        buffer: [Float],
        offset: Int,
        windowSize: Int,
        sampleRate: Float
    ) -> (freqHz: Float, aperiodicity: Float)? {
        // Check RMS gate (~ -43 dBFS)
        var energy: Float = 0
        for i in 0..<windowSize {
            let s = buffer[offset + i]
            energy += s * s
        }
        let rms = sqrtf(energy / Float(windowSize))
        guard rms > 0.007 else { return nil }

        let minTau = max(Int(floorf(sampleRate / 920.0)), 4) // ~920 Hz max
        let maxTau = min(Int(ceilf(sampleRate / 78.0)), windowSize - 2) // ~78 Hz min
        guard minTau < maxTau else { return nil }

        var diff = [Float](repeating: 0, count: maxTau + 2)
        var cmndf = [Float](repeating: 1, count: maxTau + 2)
        var scratchSub = [Float](repeating: 0, count: windowSize)

        var runningSum: Float = 0
        buffer.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            let p1 = base + offset
            scratchSub.withUnsafeMutableBufferPointer { subBuf in
                guard let subPtr = subBuf.baseAddress else { return }
                for tau in 1...(maxTau + 1) {
                    let p2 = base + offset + tau
                    vDSP_vsub(p2, 1, p1, 1, subPtr, 1, vDSP_Length(windowSize))
                    var d: Float = 0
                    vDSP_dotpr(subPtr, 1, subPtr, 1, &d, vDSP_Length(windowSize))
                    diff[tau] = d
                    runningSum += d
                    cmndf[tau] = runningSum > 1e-9 ? (d * Float(tau) / runningSum) : 1.0
                }
            }
        }

        let threshold: Float = 0.16
        var chosenTau: Int?
        var tau = minTau
        while tau <= maxTau {
            if cmndf[tau] < threshold {
                while tau + 1 <= maxTau && cmndf[tau + 1] < cmndf[tau] {
                    tau += 1
                }
                chosenTau = tau
                break
            }
            tau += 1
        }

        if chosenTau == nil {
            var minVal: Float = 1.0
            var minIdx = minTau
            for t in minTau...maxTau where cmndf[t] < minVal {
                minVal = cmndf[t]
                minIdx = t
            }
            if minVal < 0.22 {
                chosenTau = minIdx
            }
        }

        guard let bestTau = chosenTau else { return nil }
        let s0 = cmndf[max(bestTau - 1, 1)]
        let s1 = cmndf[bestTau]
        let s2 = cmndf[min(bestTau + 1, maxTau + 1)]
        let denom = s0 - 2.0 * s1 + s2
        let delta: Float = abs(denom) > 1e-6 ? 0.5 * (s0 - s2) / denom : 0.0
        let refinedTau = Float(bestTau) + min(max(delta, -0.5), 0.5)
        guard refinedTau > 1.0 else { return nil }

        return (sampleRate / refinedTau, s1)
    }

    private static func decimateMono(left: [Float], right: [Float], factor: Int) -> [Float] {
        let n = min(left.count, right.count)
        guard factor > 1 else {
            var out = [Float](repeating: 0, count: n)
            for i in 0..<n { out[i] = 0.5 * (left[i] + right[i]) }
            return out
        }
        let outCount = n / factor
        var out = [Float](repeating: 0, count: outCount)
        let inv = 0.5 / Float(factor)
        for o in 0..<outCount {
            let base = o * factor
            var acc: Float = 0
            for k in 0..<factor {
                acc += left[base + k] + right[base + k]
            }
            out[o] = acc * inv
        }
        return out
    }

    private static func decimateMonoSingle(samples: [Float], factor: Int) -> [Float] {
        guard factor > 1 else { return samples }
        let outCount = samples.count / factor
        var out = [Float](repeating: 0, count: outCount)
        let inv = 1.0 / Float(factor)
        for o in 0..<outCount {
            let base = o * factor
            var acc: Float = 0
            for k in 0..<factor {
                acc += samples[base + k]
            }
            out[o] = acc * inv
        }
        return out
    }

    private static func rotateProfile(_ profile: [Float], toRoot root: Int) -> [Float] {
        var out = [Float](repeating: 0, count: 12)
        let r = ((root % 12) + 12) % 12
        for i in 0..<12 {
            out[(i + r) % 12] = profile[i]
        }
        return out
    }

    private static func shiftChroma(_ chroma: [Float], bySemitones semitones: Int) -> [Float] {
        var out = [Float](repeating: 0, count: 12)
        for pc in 0..<12 {
            let dst = ((pc + semitones) % 12 + 12) % 12
            out[dst] = chroma[pc]
        }
        return out
    }

    private static func pearsonCorrelation(_ a: [Float], _ b: [Float]) -> Float {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        let meanA = a.reduce(0, +) / Float(n)
        let meanB = b.reduce(0, +) / Float(n)
        var num: Float = 0
        var denA: Float = 0
        var denB: Float = 0
        for i in 0..<n {
            let da = a[i] - meanA
            let db = b[i] - meanB
            num += da * db
            denA += da * da
            denB += db * db
        }
        let denom = sqrtf(denA * denB)
        return denom > 1e-7 ? (num / denom) : 0
    }
}
