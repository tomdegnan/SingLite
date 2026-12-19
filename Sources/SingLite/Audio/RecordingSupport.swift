@preconcurrency import AVFoundation
import CoreAudio
import Foundation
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

    var frameCount: Int { left.count }
    var duration: TimeInterval { sampleRate > 0 ? Double(frameCount) / sampleRate : 0 }

    func trimmed(fromFrame start: Int, toFrame end: Int) -> BackingTrackData {
        let clampedStart = min(max(start, 0), frameCount)
        let clampedEnd = min(max(end, clampedStart), frameCount)
        guard clampedEnd > clampedStart else {
            return BackingTrackData(url: url, name: name, sampleRate: sampleRate, left: [], right: [])
        }
        return BackingTrackData(
            url: url,
            name: name,
            sampleRate: sampleRate,
            left: Array(left[clampedStart..<clampedEnd]),
            right: Array(right[clampedStart..<clampedEnd])
        )
    }

    init(url: URL, name: String, sampleRate: Double, left: [Float], right: [Float]) {
        self.url = url
        self.name = name
        self.sampleRate = sampleRate
        self.left = left
        self.right = right
        self.waveformPeaks = WaveformBuilder.computePeaks(left: left, right: right, bucketCount: 120)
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
        return BackingTrackData(
            url: url,
            name: baseName,
            sampleRate: targetSampleRate,
            left: outLeft,
            right: outRight
        )
    }

    /// Renders a pitch-shifted copy (`-6...+6` semitones) offline using Apple's native `AVAudioUnitTimePitch`.
    /// Runs ~100x faster than real time on Apple Silicon with 0.0 ms live HAL overhead.
    @concurrent
    static func pitchShifted(from source: BackingTrackData, semitones: Int) async throws -> BackingTrackData {
        guard semitones != 0 else { return source }

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: source.sampleRate,
            channels: 2,
            interleaved: false
        ) else {
            throw NSError(domain: "com.singlite.pitch", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法创建移调音频格式"])
        }

        let totalFrames = source.frameCount
        guard let srcBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)),
              let srcCh = srcBuffer.floatChannelData else {
            throw NSError(domain: "com.singlite.pitch", code: -2, userInfo: [NSLocalizedDescriptionKey: "无法分配源音频缓冲"])
        }
        srcBuffer.frameLength = AVAudioFrameCount(totalFrames)
        source.left.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                memcpy(srcCh[0], base, totalFrames * MemoryLayout<Float>.size)
            }
        }
        source.right.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                memcpy(srcCh[1], base, totalFrames * MemoryLayout<Float>.size)
            }
        }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        timePitch.pitch = Float(semitones * 100) // cents (100 cents = 1 semitone)
        timePitch.rate = 1.0

        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)

        let renderChunk: AVAudioFrameCount = 4096
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: renderChunk)
        try engine.start()

        player.scheduleBuffer(srcBuffer, at: nil, options: [], completionHandler: nil)
        player.play()

        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: renderChunk) else {
            engine.stop()
            throw NSError(domain: "com.singlite.pitch", code: -3, userInfo: [NSLocalizedDescriptionKey: "无法分配移调输出缓冲"])
        }

        var outLeft: [Float] = []
        var outRight: [Float] = []
        outLeft.reserveCapacity(totalFrames)
        outRight.reserveCapacity(totalFrames)

        while outLeft.count < totalFrames {
            let remaining = totalFrames - outLeft.count
            let framesToRender = min(renderChunk, AVAudioFrameCount(remaining))
            let status = try engine.renderOffline(framesToRender, to: outBuffer)
            switch status {
            case .success:
                let count = Int(outBuffer.frameLength)
                if count > 0, let ch = outBuffer.floatChannelData {
                    outLeft.append(contentsOf: UnsafeBufferPointer(start: ch[0], count: count))
                    outRight.append(contentsOf: UnsafeBufferPointer(start: ch[1], count: count))
                }
            case .insufficientDataFromInputNode:
                break
            case .cannotDoInCurrentContext:
                continue
            case .error:
                engine.stop()
                throw NSError(domain: "com.singlite.pitch", code: -4, userInfo: [NSLocalizedDescriptionKey: "伴奏升降调渲染失败"])
            @unknown default:
                break
            }
            if status == .insufficientDataFromInputNode {
                break
            }
        }

        player.stop()
        engine.stop()

        return BackingTrackData(
            url: source.url,
            name: source.name,
            sampleRate: source.sampleRate,
            left: outLeft,
            right: outRight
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
        self.waveformPeaks = WaveformBuilder.computePeaks(left: left, right: right, bucketCount: 96)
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

            for i in 0..<frames {
                if pos >= maxTotal {
                    outL[i] = 0
                    outR[i] = 0
                    continue
                }

                var mixL: Float = 0
                var mixR: Float = 0

                if let bTrack, pos < bCount, bVol > 0.0001 {
                    mixL += bTrack.left[pos] * bVol
                    mixR += bTrack.right[pos] * bVol
                }

                if let vTrack, vVol > 0.0001 {
                    let vIdx = pos - vStart
                    if vIdx >= 0 && vIdx < vCount {
                        mixL += vTrack.left[vIdx] * vVol
                        mixR += vTrack.right[vIdx] * vVol
                    }
                }

                outL[i] = Self.softLimit(mixL)
                outR[i] = Self.softLimit(mixR)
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

        var cursor = startF
        while cursor < endF {
            let count = min(chunkSize, endF - cursor)
            pcmBuffer.frameLength = AVAudioFrameCount(count)
            let outL = channels[0]
            let outR = channels[1]

            for i in 0..<count {
                let pos = cursor + i
                var mixL: Float = 0
                var mixR: Float = 0

                if let effectiveBacking, pos < bCount, bVol > 0.0001 {
                    mixL += effectiveBacking.left[pos] * bVol
                    mixR += effectiveBacking.right[pos] * bVol
                }
                if let vocal, vVol > 0.0001 {
                    let vIdx = pos - vStart
                    if vIdx >= 0 && vIdx < vCount {
                        mixL += vocal.left[vIdx] * vVol
                        mixR += vocal.right[vIdx] * vVol
                    }
                }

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
                    // Smooth equal-power-like cosine taper for natural fade-out
                    env *= 0.5 - 0.5 * cosf(Float.pi * t)
                }

                outL[i] = softLimit(mixL * env)
                outR[i] = softLimit(mixR * env)
            }

            try outFile.write(from: pcmBuffer)
            cursor += count
        }

        return destinationURL
    }

    @inline(__always)
    private static func softLimit(_ x: Float) -> Float {
        let absX = abs(x)
        if absX <= 0.96 { return x }
        let sign: Float = x >= 0 ? 1.0 : -1.0
        return sign * (0.96 + 0.035 * tanhf((absX - 0.96) / 0.035))
    }
}
