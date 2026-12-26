@preconcurrency import AVFoundation
import CoreAudio
import Foundation
import SingLiteCore
import Synchronization

/// Computes compact normalized waveform peaks (`0.0...1.0`) for lightweight Logic-style track display.
nonisolated enum WaveformBuilder {
    static func computePeaks(left: [Float], right: [Float], bucketCount: Int = 120) -> [Float] {
        let total = min(left.count, right.count)
        guard total > 0, bucketCount > 0 else { return [] }

        var peaks = Array(repeating: Float(0), count: bucketCount)
        let framesPerBucket = max(Double(total) / Double(bucketCount), 1.0)

        for b in 0..<bucketCount {
            let start = Int(Double(b) * framesPerBucket)
            let end = min(Int(Double(b + 1) * framesPerBucket), total)
            guard start < end else { continue }

            // Stride slightly on very long tracks so peak calculation stays instant (< 5 ms)
            let strideStep = max((end - start) / 256, 1)
            var peak: Float = 0
            var i = start
            while i < end {
                let amp = max(abs(left[i]), abs(right[i]))
                if amp > peak { peak = amp }
                i += strideStep
            }
            peaks[b] = min(peak, 1.0)
        }
        return peaks
    }
}

/// Decoded stereo Float32 backing track ready for sample-accurate CoreAudio HAL playback.
nonisolated final class BackingTrackData: Sendable {
    let url: URL
    let name: String
    let sampleRate: Double
    let left: [Float]
    let right: [Float]
    let waveformPeaks: [Float]
    let keyAnalysis: TrackKeyAnalysis?

    var frameCount: Int { left.count }
    var duration: TimeInterval { sampleRate > 0 ? Double(frameCount) / sampleRate : 0 }

    func trimmed(fromFrame start: Int, toFrame end: Int) -> BackingTrackData {
        let clampedStart = min(max(start, 0), frameCount)
        let clampedEnd = min(max(end, clampedStart), frameCount)
        guard clampedEnd > clampedStart else {
            return BackingTrackData(url: url, name: name, sampleRate: sampleRate, left: [], right: [], keyAnalysis: keyAnalysis)
        }
        let subL = Array(left[clampedStart..<clampedEnd])
        let subR = Array(right[clampedStart..<clampedEnd])
        let updatedAnalysis = KeyFinderDSP.analyzeBackingTrack(left: subL, right: subR, sampleRate: sampleRate)
        return BackingTrackData(
            url: url,
            name: name,
            sampleRate: sampleRate,
            left: subL,
            right: subR,
            keyAnalysis: updatedAnalysis
        )
    }

    func slice(fromTime: TimeInterval, duration sliceDuration: TimeInterval) -> BackingTrackData {
        let startF = min(max(Int(fromTime * sampleRate), 0), max(frameCount - 1, 0))
        let endF = min(max(startF + Int(sliceDuration * sampleRate), startF + 1), frameCount)
        var subL = Array(left[startF..<endF])
        var subR = Array(right[startF..<endF])

        // Apply tiny 18 ms micro-fades at loop edges so seamless chorus looping never clicks
        let fadeFrames = min(Int(sampleRate * 0.018), subL.count / 6)
        if fadeFrames > 1 {
            for i in 0..<fadeFrames {
                let g = Float(i) / Float(fadeFrames)
                subL[i] *= g
                subR[i] *= g
                let tailIdx = subL.count - 1 - i
                subL[tailIdx] *= g
                subR[tailIdx] *= g
            }
        }

        return BackingTrackData(
            url: url,
            name: name,
            sampleRate: sampleRate,
            left: subL,
            right: subR,
            computePeaks: false,
            keyAnalysis: nil
        )
    }

    init(
        url: URL,
        name: String,
        sampleRate: Double,
        left: [Float],
        right: [Float],
        computePeaks: Bool = true,
        keyAnalysis: TrackKeyAnalysis? = nil
    ) {
        self.url = url
        self.name = name
        self.sampleRate = sampleRate
        self.left = left
        self.right = right
        self.waveformPeaks = computePeaks ? WaveformBuilder.computePeaks(left: left, right: right, bucketCount: 960) : []
        self.keyAnalysis = keyAnalysis
    }

    @concurrent
    static func load(from url: URL, targetSampleRate: Double) async throws -> BackingTrackData {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        let audioFile = try AVAudioFile(forReading: url)
        let srcFormat = audioFile.processingFormat
        let totalSrcFrames = AVAudioFrameCount(audioFile.length)
        guard totalSrcFrames > 0 else {
            throw NSError(domain: "com.singlite.track", code: -1, userInfo: [NSLocalizedDescriptionKey: "音频文件为空"])
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 2,
            interleaved: false
        ) else {
            throw NSError(domain: "com.singlite.track", code: -2, userInfo: [NSLocalizedDescriptionKey: "无法创建目标音频格式"])
        }

        guard let converter = AVAudioConverter(from: srcFormat, to: targetFormat) else {
            throw NSError(domain: "com.singlite.track", code: -3, userInfo: [NSLocalizedDescriptionKey: "不支持的伴奏音频格式"])
        }

        let estimatedOutFrames = Int(ceil(Double(totalSrcFrames) * (targetSampleRate / srcFormat.sampleRate))) + 4096
        var outLeft: [Float] = []
        var outRight: [Float] = []
        outLeft.reserveCapacity(estimatedOutFrames)
        outRight.reserveCapacity(estimatedOutFrames)

        let chunkSize: AVAudioFrameCount = 16_384
        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: chunkSize),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: chunkSize * 2) else {
            throw NSError(domain: "com.singlite.track", code: -4, userInfo: [NSLocalizedDescriptionKey: "无法分配音频缓冲区"])
        }

        var reachedEOF = false
        while true {
            var convertError: NSError?
            let status = converter.convert(to: outBuffer, error: &convertError) { _, outStatus in
                if reachedEOF {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try audioFile.read(into: inBuffer, frameCount: chunkSize)
                    if inBuffer.frameLength == 0 {
                        reachedEOF = true
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    outStatus.pointee = .haveData
                    return inBuffer
                } catch {
                    reachedEOF = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
            }

            if let convertError {
                throw convertError
            }

            let produced = Int(outBuffer.frameLength)
            if produced > 0, let channels = outBuffer.floatChannelData {
                outLeft.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: produced))
                outRight.append(contentsOf: UnsafeBufferPointer(start: channels[1], count: produced))
            }

            if status == .endOfStream || status == .error {
                break
            }
        }

        guard !outLeft.isEmpty else {
            throw NSError(domain: "com.singlite.track", code: -5, userInfo: [NSLocalizedDescriptionKey: "未能解码伴奏音频"])
        }

        let baseName = url.deletingPathExtension().lastPathComponent
        let analysis = KeyFinderDSP.analyzeBackingTrack(
            left: outLeft,
            right: outRight,
            sampleRate: targetSampleRate
        )
        return BackingTrackData(
            url: url,
            name: baseName,
            sampleRate: targetSampleRate,
            left: outLeft,
            right: outRight,
            keyAnalysis: analysis
        )
    }

    /// Renders a studio-grade pitch-shifted copy (`-6...+6` semitones) offline using Rubber Band R3 (`OptionEngineFiner`)
    /// with Mid-Side stereo locking, multi-core Apple Silicon parallelism, and >11.5 kHz cymbal transient air preservation.
    @concurrent
    static func pitchShifted(from source: BackingTrackData, semitones: Int) async throws -> BackingTrackData {
        guard semitones != 0 else { return source }

        guard let shifted = await StudioPitchShifter.shiftStereoAsync(
            left: source.left,
            right: source.right,
            sampleRate: source.sampleRate,
            semitones: semitones
        ) else {
            throw CancellationError()
        }

        return BackingTrackData(
            url: source.url,
            name: source.name,
            sampleRate: source.sampleRate,
            left: shifted.left,
            right: shifted.right,
            computePeaks: !source.waveformPeaks.isEmpty,
            keyAnalysis: source.keyAnalysis
        )
    }
}

/// Recorded stereo vocal stem aligned to `startFrame` on the shared timeline.
nonisolated final class RecordedVocalData: Sendable {
    let sampleRate: Double
    let startFrame: Int
    let latencyCompensationFrames: Int
    let left: [Float]
    let right: [Float]
    let waveformPeaks: [Float]

    var frameCount: Int { left.count }
    var duration: TimeInterval { sampleRate > 0 ? Double(frameCount) / sampleRate : 0 }
    var startTime: TimeInterval { sampleRate > 0 ? Double(startFrame) / sampleRate : 0 }
    var endFrame: Int { startFrame + frameCount }
    var endTime: TimeInterval { sampleRate > 0 ? Double(endFrame) / sampleRate : 0 }

    func effectiveStartFrame(autoAlign: Bool) -> Int {
        autoAlign ? (startFrame - latencyCompensationFrames) : startFrame
    }

    func trimmed(timelineStart: Int, timelineEnd: Int, autoAlign: Bool) -> RecordedVocalData? {
        let vStart = effectiveStartFrame(autoAlign: autoAlign)
        let vEnd = vStart + frameCount
        let overlapStart = max(timelineStart, vStart)
        let overlapEnd = min(timelineEnd, vEnd)
        guard overlapEnd > overlapStart else { return nil }

        let srcStart = overlapStart - vStart
        let srcEnd = overlapEnd - vStart
        let newStartFrame = overlapStart - timelineStart
        return RecordedVocalData(
            sampleRate: sampleRate,
            startFrame: newStartFrame,
            latencyCompensationFrames: 0,
            left: Array(left[srcStart..<srcEnd]),
            right: Array(right[srcStart..<srcEnd])
        )
    }

    init(sampleRate: Double, startFrame: Int, latencyCompensationFrames: Int = 0, left: [Float], right: [Float]) {
        self.sampleRate = sampleRate
        self.startFrame = max(startFrame, 0)
        self.latencyCompensationFrames = max(latencyCompensationFrames, 0)
        self.left = left
        self.right = right
        self.waveformPeaks = WaveformBuilder.computePeaks(left: left, right: right, bucketCount: 640)
    }
}

/// Lock-free mono ring buffer for 5-second dry mic pitch analysis (Smart Key Finder).
nonisolated final class MonoPitchRingBuffer: @unchecked Sendable {
    private let mask: Int
    private let buf: UnsafeMutablePointer<Float>
    private let writeIndex = Atomic<Int>(0)
    private let readIndex = Atomic<Int>(0)

    init(capacityPowerOfTwo: Int = 524_288) {
        self.mask = capacityPowerOfTwo - 1
        self.buf = .allocate(capacity: capacityPowerOfTwo)
        self.buf.initialize(repeating: 0, count: capacityPowerOfTwo)
    }

    deinit {
        buf.deallocate()
    }

    @inline(__always)
    func push(_ sample: Float) {
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        let nextW = (w + 1) & mask
        if nextW == r { return }
        buf[w] = sample
        writeIndex.store(nextW, ordering: .releasing)
    }

    func drainAvailable() -> [Float] {
        var r = readIndex.load(ordering: .relaxed)
        let w = writeIndex.load(ordering: .acquiring)
        guard r != w else { return [] }
        var out: [Float] = []
        out.reserveCapacity(4096)
        while r != w {
            out.append(buf[r])
            r = (r + 1) & mask
        }
        readIndex.store(r, ordering: .releasing)
        return out
    }
}

/// Lock-free Single-Producer Single-Consumer stereo ring buffer for real-time audio capture.
nonisolated final class StereoRingBuffer: @unchecked Sendable {
    private let capacity: Int
    private let mask: Int
    private let leftBuf: UnsafeMutablePointer<Float>
    private let rightBuf: UnsafeMutablePointer<Float>
    private let writeIndex = Atomic<Int>(0)
    private let readIndex = Atomic<Int>(0)

    init(capacityPowerOfTwo: Int = 262_144) {
        self.capacity = capacityPowerOfTwo
        self.mask = capacityPowerOfTwo - 1
        self.leftBuf = .allocate(capacity: capacityPowerOfTwo)
        self.rightBuf = .allocate(capacity: capacityPowerOfTwo)
        self.leftBuf.initialize(repeating: 0, count: capacityPowerOfTwo)
        self.rightBuf.initialize(repeating: 0, count: capacityPowerOfTwo)
    }

    deinit {
        leftBuf.deallocate()
        rightBuf.deallocate()
    }

    @inline(__always)
    func push(left: Float, right: Float) {
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        let nextW = (w + 1) & mask
        if nextW == r { return }
        leftBuf[w] = left
        rightBuf[w] = right
        writeIndex.store(nextW, ordering: .releasing)
    }

    func pop(into dstLeft: UnsafeMutablePointer<Float>, dstRight: UnsafeMutablePointer<Float>, maxFrames: Int) -> Int {
        var r = readIndex.load(ordering: .relaxed)
        let w = writeIndex.load(ordering: .acquiring)
        var count = 0
        while r != w && count < maxFrames {
            dstLeft[count] = leftBuf[r]
            dstRight[count] = rightBuf[r]
            r = (r + 1) & mask
            count += 1
        }
        if count > 0 {
            readIndex.store(r, ordering: .releasing)
        }
        return count
    }
}

/// Captures the processed stereo vocal stem off the realtime audio thread into a `RecordedVocalData` stem.
nonisolated final class VocalStemRecorder: @unchecked Sendable {
    let ringBuffer = StereoRingBuffer()
    private let sampleRate: Double
    private let startFrame: Int
    private let latencyCompensationFrames: Int

    private var capturedLeft: [Float] = []
    private var capturedRight: [Float] = []
    private var drainTask: Task<Void, Never>?
    private let isFinished = Atomic<Bool>(false)

    init(sampleRate: Double, startFrame: Int, latencyCompensationFrames: Int = 0) {
        self.sampleRate = sampleRate
        self.startFrame = max(startFrame, 0)
        self.latencyCompensationFrames = max(latencyCompensationFrames, 0)
        // Pre-reserve ~60 seconds so background appends rarely reallocate
        let initialCap = Int(sampleRate * 60)
        self.capturedLeft.reserveCapacity(initialCap)
        self.capturedRight.reserveCapacity(initialCap)
        startDrainLoop()
    }

    private func startDrainLoop() {
        drainTask = Task.detached(priority: .utility) { [weak self] in
            let chunkSize = 8192
            let tmpL = UnsafeMutablePointer<Float>.allocate(capacity: chunkSize)
            let tmpR = UnsafeMutablePointer<Float>.allocate(capacity: chunkSize)
            defer {
                tmpL.deallocate()
                tmpR.deallocate()
            }

            while let self, !self.isFinished.load(ordering: .acquiring) {
                let n = self.ringBuffer.pop(into: tmpL, dstRight: tmpR, maxFrames: chunkSize)
                if n > 0 {
                    self.capturedLeft.append(contentsOf: UnsafeBufferPointer(start: tmpL, count: n))
                    self.capturedRight.append(contentsOf: UnsafeBufferPointer(start: tmpR, count: n))
                }
                try? await Task.sleep(for: .milliseconds(25))
            }

            if let self {
                while true {
                    let n = self.ringBuffer.pop(into: tmpL, dstRight: tmpR, maxFrames: chunkSize)
                    if n <= 0 { break }
                    self.capturedLeft.append(contentsOf: UnsafeBufferPointer(start: tmpL, count: n))
                    self.capturedRight.append(contentsOf: UnsafeBufferPointer(start: tmpR, count: n))
                }
            }
        }
    }

    func finish() async -> RecordedVocalData {
        isFinished.store(true, ordering: .releasing)
        await drainTask?.value
        drainTask = nil
        return RecordedVocalData(
            sampleRate: sampleRate,
            startFrame: startFrame,
            latencyCompensationFrames: latencyCompensationFrames,
            left: capturedLeft,
            right: capturedRight
        )
    }
}

/// Real-time 2-track review mixer: plays Backing Track + Recorded Vocal Track in sample-accurate sync
/// with live adjustable volume & mute per track.
nonisolated final class TwoTrackMixPlayer: @unchecked Sendable {
    private let sampleRate: Double
    private let backing: BackingTrackData?
    private let vocal: RecordedVocalData?
    let totalFrames: Int

    let playheadFrame = Atomic<Int>(0)
    let rangeEndFrame = Atomic<Int>(0)
    let isPlaying = Atomic<Bool>(false)
    let backingVolumeBits = Atomic<UInt32>(Float(0.85).bitPattern)
    let vocalVolumeBits = Atomic<UInt32>(Float(1.0).bitPattern)
    let isBackingMuted = Atomic<Bool>(false)
    let isVocalMuted = Atomic<Bool>(false)
    let autoAlignLatency = Atomic<Bool>(true)
    let vocalPocketEnabled = Atomic<Bool>(true)

    private var engine: AVAudioEngine?

    init(backing: BackingTrackData?, vocal: RecordedVocalData?, sampleRate: Double) {
        self.backing = backing
        self.vocal = vocal
        self.sampleRate = sampleRate
        self.totalFrames = max(backing?.frameCount ?? 0, vocal?.endFrame ?? 0)
    }

    func start(outputDeviceID: AudioDeviceID?, fromFrame: Int, endFrame: Int? = nil) throws {
        stop()

        let effectiveEnd = min(max(endFrame ?? totalFrames, 1), max(totalFrames, 1))
        let clampedStart = min(max(fromFrame, 0), max(effectiveEnd - 1, 0))
        playheadFrame.store(clampedStart, ordering: .releasing)
        rangeEndFrame.store(effectiveEnd, ordering: .releasing)

        let eng = AVAudioEngine()
        if let deviceID = outputDeviceID {
            try? eng.outputNode.auAudioUnit.setDeviceID(deviceID)
        }

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        ) else {
            throw NSError(domain: "com.singlite.player", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法创建回放格式"])
        }

        var ducker = VocalPocketDucker(sampleRate: sampleRate)
        let sourceNode = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self else { return noErr }
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  let outL = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let outR = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }

            let frames = Int(frameCount)
            guard self.isPlaying.load(ordering: .acquiring) else {
                for i in 0..<frames {
                    outL[i] = 0
                    outR[i] = 0
                }
                return noErr
            }

            let bVol = self.isBackingMuted.load(ordering: .relaxed)
                ? Float(0)
                : Float(bitPattern: self.backingVolumeBits.load(ordering: .relaxed))
            let vVol = self.isVocalMuted.load(ordering: .relaxed)
                ? Float(0)
                : Float(bitPattern: self.vocalVolumeBits.load(ordering: .relaxed))

            var pos = self.playheadFrame.load(ordering: .relaxed)
            let bTrack = self.backing
            let bCount = bTrack?.frameCount ?? 0
            let vTrack = self.vocal
            let align = self.autoAlignLatency.load(ordering: .relaxed)
            let vStart = vTrack?.effectiveStartFrame(autoAlign: align) ?? 0
            let vCount = vTrack?.frameCount ?? 0
            let maxTotal = self.rangeEndFrame.load(ordering: .relaxed)
            let pocketOn = self.vocalPocketEnabled.load(ordering: .relaxed)

            for i in 0..<frames {
                if pos >= maxTotal {
                    outL[i] = 0
                    outR[i] = 0
                    continue
                }

                var vL: Float = 0
                var vR: Float = 0
                if let vTrack, vVol > 0.0001 {
                    let vIdx = pos - vStart
                    if vIdx >= 0 && vIdx < vCount {
                        vL = vTrack.left[vIdx] * vVol
                        vR = vTrack.right[vIdx] * vVol
                    }
                }

                var bL: Float = 0
                var bR: Float = 0
                if let bTrack, pos < bCount, bVol > 0.0001 {
                    bL = bTrack.left[pos] * bVol
                    bR = bTrack.right[pos] * bVol
                    let carved = ducker.process(
                        backingL: bL,
                        backingR: bR,
                        vocalL: vL,
                        vocalR: vR,
                        isEnabled: pocketOn
                    )
                    bL = carved.outL
                    bR = carved.outR
                }

                outL[i] = Self.softLimit(bL + vL)
                outR[i] = Self.softLimit(bR + vR)
                pos += 1
            }

            self.playheadFrame.store(pos, ordering: .relaxed)
            if pos >= maxTotal {
                self.isPlaying.store(false, ordering: .releasing)
            }
            return noErr
        }

        eng.attach(sourceNode)
        eng.connect(sourceNode, to: eng.mainMixerNode, format: format)
        eng.prepare()
        isPlaying.store(true, ordering: .releasing)
        try eng.start()
        self.engine = eng
    }

    func stop() {
        isPlaying.store(false, ordering: .releasing)
        engine?.stop()
        engine = nil
    }

    deinit {
        stop()
    }

    @inline(__always)
    private static func softLimit(_ x: Float) -> Float {
        let absX = abs(x)
        if absX <= 0.96 { return x }
        let sign: Float = x >= 0 ? 1.0 : -1.0
        return sign * (0.96 + 0.035 * tanhf((absX - 0.96) / 0.035))
    }
}

enum ExportAudioFormat: String, CaseIterable, Identifiable, Sendable {
    case m4a
    case wav

    var id: String { rawValue }

    var title: String {
        switch self {
        case .m4a: "M4A（高质量 AAC，体积小）"
        case .wav: "WAV（无损 24-bit，适合进 Logic）"
        }
    }

    var fileExtension: String { rawValue }
}

enum ExportAudioContent: String, CaseIterable, Identifiable, Sendable {
    case fullMix
    case vocalOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullMix: "伴奏 + 人声成品"
        case .vocalOnly: "仅导出人声轨"
        }
    }
}

/// Offline stereo mixdown exporter: renders Backing Track + Recorded Vocal with current track volumes,
/// mutes, anti-click micro-fades, optional 2s ending fade-out, and M4A or lossless WAV output.
nonisolated enum OfflineMixExporter {
    @concurrent
    static func exportMix(
        backing: BackingTrackData?,
        vocal: RecordedVocalData?,
        backingVolume: Float,
        vocalVolume: Float,
        isBackingMuted: Bool,
        isVocalMuted: Bool,
        autoAlignLatency: Bool,
        vocalPocketEnabled: Bool = true,
        rangeStartFrame: Int = 0,
        rangeEndFrame: Int? = nil,
        format: ExportAudioFormat = .m4a,
        content: ExportAudioContent = .fullMix,
        fadeOutEnding: Bool = false,
        sampleRate: Double,
        to destinationURL: URL
    ) async throws -> URL {
        let effectiveBacking: BackingTrackData? = (content == .fullMix) ? backing : nil
        let fullFrames = max(effectiveBacking?.frameCount ?? 0, vocal?.endFrame ?? 0)
        let startF = min(max(rangeStartFrame, 0), fullFrames)
        let endF = min(max(rangeEndFrame ?? fullFrames, startF), fullFrames)
        let exportFrames = endF - startF
        guard exportFrames > 0 else {
            throw NSError(domain: "com.singlite.export", code: -1, userInfo: [NSLocalizedDescriptionKey: "没有可导出的音频内容"])
        }

        let dir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }

        let settings: [String: Any]
        switch format {
        case .m4a:
            settings = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 256_000
            ]
        case .wav:
            settings = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 24,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
        }

        let outFile = try AVAudioFile(
            forWriting: destinationURL,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        guard let pcmFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        ) else {
            throw NSError(domain: "com.singlite.export", code: -2, userInfo: [NSLocalizedDescriptionKey: "无法创建导出格式"])
        }

        let chunkSize = 16_384
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(chunkSize)),
              let channels = pcmBuffer.floatChannelData else {
            throw NSError(domain: "com.singlite.export", code: -3, userInfo: [NSLocalizedDescriptionKey: "无法分配导出缓冲区"])
        }

        let bVol: Float = (isBackingMuted || effectiveBacking == nil) ? 0 : backingVolume
        let vVol: Float = (isVocalMuted && content == .fullMix) ? 0 : vocalVolume
        let bCount = effectiveBacking?.frameCount ?? 0
        let vStart = vocal?.effectiveStartFrame(autoAlign: autoAlignLatency) ?? 0
        let vCount = vocal?.frameCount ?? 0

        // Automatic 15 ms anti-click micro fade-in/out + optional 2.0 s smooth ending fade-out
        let fadeInFrames = min(Int(sampleRate * 0.015), exportFrames / 4)
        let fadeOutSeconds = fadeOutEnding ? 2.0 : 0.015
        let fadeOutFrames = min(Int(sampleRate * fadeOutSeconds), exportFrames / 2)

        // Pass 1 (<4 ms): Measure peak & gated active loudness for transparent streaming loudness normalization
        var measuredPeak: Float = 0.0
        var activeEnergySum: Double = 0.0
        var activeWindowFrames: Int = 0
        let gateBlock = max(Int(sampleRate * 0.100), 512) // 100 ms gating blocks
        var blockEnergy: Double = 0.0
        var blockCount: Int = 0
        var analysisDucker = VocalPocketDucker(sampleRate: sampleRate)

        for pos in startF..<endF {
            var vL: Float = 0
            var vR: Float = 0
            if let vocal, vVol > 0.0001 {
                let vIdx = pos - vStart
                if vIdx >= 0 && vIdx < vCount {
                    vL = vocal.left[vIdx] * vVol
                    vR = vocal.right[vIdx] * vVol
                }
            }

            var bL: Float = 0
            var bR: Float = 0
            if let effectiveBacking, pos < bCount, bVol > 0.0001 {
                bL = effectiveBacking.left[pos] * bVol
                bR = effectiveBacking.right[pos] * bVol
                let carved = analysisDucker.process(
                    backingL: bL,
                    backingR: bR,
                    vocalL: vL,
                    vocalR: vR,
                    isEnabled: vocalPocketEnabled && content == .fullMix
                )
                bL = carved.outL
                bR = carved.outR
            }

            let mL = bL + vL
            let mR = bR + vR
            let pk = max(abs(mL), abs(mR))
            if pk > measuredPeak { measuredPeak = pk }

            let e = Double(0.5 * (mL * mL + mR * mR))
            blockEnergy += e
            blockCount += 1
            if blockCount >= gateBlock {
                let blockRMS = sqrt(blockEnergy / Double(blockCount))
                // Gate out silence / intro dead air below -45 dBFS (0.0056)
                if blockRMS > 0.0056 {
                    activeEnergySum += blockEnergy
                    activeWindowFrames += blockCount
                }
                blockEnergy = 0
                blockCount = 0
            }
        }
        if blockCount > 0 {
            let blockRMS = sqrt(blockEnergy / Double(blockCount))
            if blockRMS > 0.0056 {
                activeEnergySum += blockEnergy
                activeWindowFrames += blockCount
            }
        }

        let gatedRMS: Float = activeWindowFrames > 0
            ? Float(sqrt(activeEnergySum / Double(activeWindowFrames)))
            : 0.0
        let masterGain = MixLoudnessNormalizer.computeMasteringGain(
            peakAmplitude: measuredPeak,
            gatedRMS: gatedRMS,
            isVocalOnly: content == .vocalOnly
        )

        // Pass 2: Render final mastered audio with fades & -0.8 dBTP transparent ceiling
        var renderDucker = VocalPocketDucker(sampleRate: sampleRate)
        var cursor = startF
        while cursor < endF {
            let count = min(chunkSize, endF - cursor)
            pcmBuffer.frameLength = AVAudioFrameCount(count)
            let outL = channels[0]
            let outR = channels[1]

            for i in 0..<count {
                let pos = cursor + i
                var vL: Float = 0
                var vR: Float = 0
                if let vocal, vVol > 0.0001 {
                    let vIdx = pos - vStart
                    if vIdx >= 0 && vIdx < vCount {
                        vL = vocal.left[vIdx] * vVol
                        vR = vocal.right[vIdx] * vVol
                    }
                }

                var bL: Float = 0
                var bR: Float = 0
                if let effectiveBacking, pos < bCount, bVol > 0.0001 {
                    bL = effectiveBacking.left[pos] * bVol
                    bR = effectiveBacking.right[pos] * bVol
                    let carved = renderDucker.process(
                        backingL: bL,
                        backingR: bR,
                        vocalL: vL,
                        vocalR: vR,
                        isEnabled: vocalPocketEnabled && content == .fullMix
                    )
                    bL = carved.outL
                    bR = carved.outR
                }

                let mixL = (bL + vL) * masterGain
                let mixR = (bR + vR) * masterGain

                // Smooth fade envelope at clip boundaries (zero clicks/pops!)
                var env: Float = 1.0
                let relPos = pos - startF
                if fadeInFrames > 0 && relPos < fadeInFrames {
                    let t = Float(relPos) / Float(fadeInFrames)
                    env *= t
                }
                let distFromEnd = (endF - 1) - pos
                if fadeOutFrames > 0 && distFromEnd < fadeOutFrames {
                    let t = Float(distFromEnd) / Float(fadeOutFrames)
                    env *= 0.5 - 0.5 * cosf(Float.pi * t)
                }

                outL[i] = exportCeiling(mixL * env)
                outR[i] = exportCeiling(mixR * env)
            }

            try outFile.write(from: pcmBuffer)
            cursor += count
        }

        return destinationURL
    }

    @inline(__always)
    private static func exportCeiling(_ x: Float) -> Float {
        let absX = abs(x)
        if absX <= 0.87 { return x }
        let sign: Float = x >= 0 ? 1.0 : -1.0
        return sign * (0.87 + 0.045 * tanhf((absX - 0.87) / 0.045))
    }
}
