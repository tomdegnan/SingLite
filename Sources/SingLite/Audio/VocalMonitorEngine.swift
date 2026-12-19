import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import Observation
import os
import SingLiteCore
import Synchronization

enum MicPermissionState: Equatable {
    case unknown
    case granted
    case denied
}

/// Lock-free real-time CoreAudio HAL session running directly inside `AudioDeviceCreateIOProcID`.
/// Records the clean processed stereo vocal stem to `StereoRingBuffer` while mixing vocal + backing
/// into the headphones for zero-drift 贴唱 monitoring.
nonisolated private final class DirectHALSession: @unchecked Sendable {
    private static let maxFrames = 4096
    private static let allPresets = VocalPreset.allCases

    private let deviceID: AudioDeviceID
    let sampleRate: Double
    private var ioProcID: AudioDeviceIOProcID?
    private let processor: VocalProcessor

    private var reverbAU: AudioUnit?
    private var currentRoomType: UInt32 = 6

    private let dryBufL: UnsafeMutablePointer<Float>
    private let dryBufR: UnsafeMutablePointer<Float>
    private let wetBufL: UnsafeMutablePointer<Float>
    private let wetBufR: UnsafeMutablePointer<Float>
    private var renderSampleTime: Float64 = 0

    // Vocal FX atomics
    let presetIndex = Atomic<Int>(0)
    let outputVolumeBits = Atomic<UInt32>(Float(1.0).bitPattern)
    let targetGainBits = Atomic<UInt32>(Float(1.0).bitPattern)
    let noiseReductionBits = Atomic<UInt32>(Float(0.30).bitPattern)
    let compressorAmountBits = Atomic<UInt32>(Float(0.40).bitPattern)
    let deEssAmountBits = Atomic<UInt32>(Float(0.30).bitPattern)
    let echoAmountBits = Atomic<UInt32>(Float(0.28).bitPattern)

    // Metering atomics
    let inputLevelBits = Atomic<UInt32>(Float(0.0).bitPattern)
    let gainReductionBits = Atomic<UInt32>(Float(0.0).bitPattern)

    // Backing track playback state (non-blocking on audio thread)
    private let backingLock = OSAllocatedUnfairLock<BackingTrackData?>(initialState: nil)
    let isPlayingBacking = Atomic<Bool>(false)
    let backingPlayhead = Atomic<Int>(0)
    let backingVolumeBits = Atomic<UInt32>(Float(0.85).bitPattern)
    let isBackingMuted = Atomic<Bool>(false)

    // Vocal stem recording ring buffer (captures processed vocal stem ONLY for post-mix balance!)
    private let ringBufferLock = OSAllocatedUnfairLock<StereoRingBuffer?>(initialState: nil)
    let isRecording = Atomic<Bool>(false)
    let recordedFrames = Atomic<Int>(0)

    init(deviceID: AudioDeviceID, sampleRate: Double) throws {
        self.deviceID = deviceID
        self.sampleRate = sampleRate
        self.processor = VocalProcessor(sampleRate: sampleRate)

        self.dryBufL = .allocate(capacity: Self.maxFrames)
        self.dryBufR = .allocate(capacity: Self.maxFrames)
        self.wetBufL = .allocate(capacity: Self.maxFrames)
        self.wetBufR = .allocate(capacity: Self.maxFrames)
        self.dryBufL.initialize(repeating: 0, count: Self.maxFrames)
        self.dryBufR.initialize(repeating: 0, count: Self.maxFrames)
        self.wetBufL.initialize(repeating: 0, count: Self.maxFrames)
        self.wetBufR.initialize(repeating: 0, count: Self.maxFrames)

        try setupMatrixReverb(sampleRate: sampleRate)
    }

    private func setupMatrixReverb(sampleRate: Double) throws {
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_MatrixReverb,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let comp = AudioComponentFindNext(nil, &desc) else {
            throw NSError(domain: "com.singlite.hal", code: -10, userInfo: [NSLocalizedDescriptionKey: "未找到系统 MatrixReverb 混响组件"])
        }
        var au: AudioUnit?
        let createStatus = AudioComponentInstanceNew(comp, &au)
        guard createStatus == noErr, let unit = au else {
            throw NSError(domain: "com.singlite.hal", code: Int(createStatus), userInfo: [NSLocalizedDescriptionKey: "无法创建混响组件"])
        }

        var fmt = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        let fmtSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &fmt, fmtSize)
        AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &fmt, fmtSize)

        var maxF = UInt32(Self.maxFrames)
        AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxF, UInt32(MemoryLayout<UInt32>.size))

        var callback = AURenderCallbackStruct(
            inputProc: Self.reverbInputCallback,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_SetRenderCallback,
            kAudioUnitScope_Input,
            0,
            &callback,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )

        var roomType = currentRoomType
        AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_ReverbRoomType,
            kAudioUnitScope_Global,
            0,
            &roomType,
            UInt32(MemoryLayout<UInt32>.size)
        )

        let initStatus = AudioUnitInitialize(unit)
        guard initStatus == noErr else {
            AudioComponentInstanceDispose(unit)
            throw NSError(domain: "com.singlite.hal", code: Int(initStatus), userInfo: [NSLocalizedDescriptionKey: "混响初始化失败 (OSStatus \(initStatus))"])
        }
        self.reverbAU = unit
    }

    func update(settings: VocalSettings) {
        if let idx = Self.allPresets.firstIndex(of: settings.preset) {
            presetIndex.store(idx, ordering: .relaxed)
        }
        outputVolumeBits.store(settings.linearOutputVolume.bitPattern, ordering: .relaxed)
        targetGainBits.store(settings.linearGain.bitPattern, ordering: .relaxed)
        noiseReductionBits.store(Float(settings.noiseReduction).bitPattern, ordering: .relaxed)
        compressorAmountBits.store(Float(settings.compressorAmount).bitPattern, ordering: .relaxed)
        deEssAmountBits.store(Float(settings.deEssAmount).bitPattern, ordering: .relaxed)
        echoAmountBits.store(Float(settings.echoAmount).bitPattern, ordering: .relaxed)

        if let unit = reverbAU {
            let room = settings.preset.appleReverbRoomType
            if room != currentRoomType {
                currentRoomType = room
                var mutableRoom = room
                AudioUnitSetProperty(
                    unit,
                    kAudioUnitProperty_ReverbRoomType,
                    kAudioUnitScope_Global,
                    0,
                    &mutableRoom,
                    UInt32(MemoryLayout<UInt32>.size)
                )
            }
            AudioUnitSetParameter(
                unit,
                kReverbParam_DryWetMix,
                kAudioUnitScope_Global,
                0,
                settings.reverbWetDryPercent,
                0
            )
        }
    }

    func setBackingTrack(_ track: BackingTrackData?, playhead: Int = 0) {
        isPlayingBacking.store(false, ordering: .releasing)
        backingLock.withLock { $0 = track }
        backingPlayhead.store(max(playhead, 0), ordering: .releasing)
    }

    func setBackingVolume(_ volume: Double) {
        backingVolumeBits.store(Float(min(max(volume, 0.0), 1.5)).bitPattern, ordering: .relaxed)
    }

    func setBackingMuted(_ muted: Bool) {
        isBackingMuted.store(muted, ordering: .relaxed)
    }

    func setRecordingRingBuffer(_ buffer: StereoRingBuffer?) {
        if buffer == nil {
            isRecording.store(false, ordering: .releasing)
            ringBufferLock.withLock { $0 = nil }
        } else {
            recordedFrames.store(0, ordering: .relaxed)
            ringBufferLock.withLock { $0 = buffer }
            isRecording.store(true, ordering: .releasing)
        }
    }

    func readInputLevel() -> Double {
        Double(Float(bitPattern: inputLevelBits.load(ordering: .relaxed)))
    }

    func readGainReductionDB() -> Double {
        Double(Float(bitPattern: gainReductionBits.load(ordering: .relaxed)))
    }

    func start() throws {
        var procID: AudioDeviceIOProcID?
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        let createStatus = AudioDeviceCreateIOProcID(
            deviceID,
            Self.halIOProc,
            selfPtr,
            &procID
        )
        guard createStatus == noErr, let procID else {
            throw NSError(
                domain: "com.singlite.hal",
                code: Int(createStatus),
                userInfo: [NSLocalizedDescriptionKey: "无法创建 CoreAudio HAL 回调 (OSStatus \(createStatus))"]
            )
        }
        self.ioProcID = procID

        let startStatus = AudioDeviceStart(deviceID, procID)
        if startStatus != noErr {
            AudioDeviceDestroyIOProcID(deviceID, procID)
            self.ioProcID = nil
            throw NSError(
                domain: "com.singlite.hal",
                code: Int(startStatus),
                userInfo: [NSLocalizedDescriptionKey: "无法启动音频设备 (OSStatus \(startStatus))"]
            )
        }
    }

    func stop() {
        isPlayingBacking.store(false, ordering: .releasing)
        isRecording.store(false, ordering: .releasing)
        if let procID = ioProcID {
            AudioDeviceStop(deviceID, procID)
            AudioDeviceDestroyIOProcID(deviceID, procID)
            ioProcID = nil
        }
    }

    deinit {
        stop()
        if let unit = reverbAU {
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            reverbAU = nil
        }
        dryBufL.deallocate()
        dryBufR.deallocate()
        wetBufL.deallocate()
        wetBufR.deallocate()
    }

    private static let reverbInputCallback: AURenderCallback = {
        inRefCon, _, _, _, inNumberFrames, ioData -> OSStatus in
        guard let ioData else { return noErr }
        let session = Unmanaged<DirectHALSession>.fromOpaque(inRefCon).takeUnretainedValue()
        let frames = min(Int(inNumberFrames), DirectHALSession.maxFrames)
        let abl = UnsafeMutableAudioBufferListPointer(ioData)
        let byteCount = frames * MemoryLayout<Float>.size

        if abl.count >= 2 {
            if let dstL = abl[0].mData {
                memcpy(dstL, session.dryBufL, byteCount)
                abl[0].mDataByteSize = UInt32(byteCount)
            }
            if let dstR = abl[1].mData {
                memcpy(dstR, session.dryBufR, byteCount)
                abl[1].mDataByteSize = UInt32(byteCount)
            }
        }
        return noErr
    }

    private static let halIOProc: AudioDeviceIOProc = {
        _, _, inInputData, _, outOutputData, _, inClientData -> OSStatus in
        guard let inClientData else { return noErr }
        let session = Unmanaged<DirectHALSession>.fromOpaque(inClientData).takeUnretainedValue()
        session.render(inputListPtr: inInputData, outputListPtr: outOutputData)
        return noErr
    }

    @inline(__always)
    private func render(
        inputListPtr: UnsafePointer<AudioBufferList>,
        outputListPtr: UnsafeMutablePointer<AudioBufferList>
    ) {
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputListPtr))
        let outList = UnsafeMutableAudioBufferListPointer(outputListPtr)

        guard !inList.isEmpty, !outList.isEmpty else { return }

        let inFirst = inList[0]
        let outFirst = outList[0]
        let inCh0 = max(Int(inFirst.mNumberChannels), 1)
        let outCh0 = max(Int(outFirst.mNumberChannels), 1)
        let inFrames = Int(inFirst.mDataByteSize) / (MemoryLayout<Float>.size * inCh0)
        let outFrames = Int(outFirst.mDataByteSize) / (MemoryLayout<Float>.size * outCh0)
        let frames = min(min(inFrames, outFrames), Self.maxFrames)
        guard frames > 0 else { return }

        let idx = presetIndex.load(ordering: .relaxed)
        let preset = (idx >= 0 && idx < Self.allPresets.count) ? Self.allPresets[idx] : .ktv
        let outputVolume = Float(bitPattern: outputVolumeBits.load(ordering: .relaxed))
        let targetGain = Float(bitPattern: targetGainBits.load(ordering: .relaxed))
        let noiseReduction = Float(bitPattern: noiseReductionBits.load(ordering: .relaxed))
        let compAmount = Float(bitPattern: compressorAmountBits.load(ordering: .relaxed))
        let deEssAmount = Float(bitPattern: deEssAmountBits.load(ordering: .relaxed))
        let echoAmount = Float(bitPattern: echoAmountBits.load(ordering: .relaxed))

        let inIsNonInterleaved = inList.count >= 2
        let outIsNonInterleaved = outList.count >= 2

        let inPtr0 = inFirst.mData?.assumingMemoryBound(to: Float.self)
        let inPtr1 = inIsNonInterleaved ? inList[1].mData?.assumingMemoryBound(to: Float.self) : nil

        let outPtr0 = outFirst.mData?.assumingMemoryBound(to: Float.self)
        let outPtr1 = outIsNonInterleaved ? outList[1].mData?.assumingMemoryBound(to: Float.self) : nil

        guard let inPtr0, let outPtr0 else { return }

        // Stage 1: Front-End (80Hz HPF -> Mic Gain -> Noise Reduction -> Compressor -> De-Esser)
        var sumEnergy: Float = 0.0
        var peakGR: Float = 0.0

        for i in 0..<frames {
            let inL: Float
            let inR: Float
            if inIsNonInterleaved {
                inL = inPtr0[i]
                inR = inPtr1?[i] ?? inL
            } else if inCh0 == 1 {
                let s = inPtr0[i]
                inL = s
                inR = s
            } else {
                let base = i * inCh0
                inL = inPtr0[base]
                inR = inPtr0[base + 1]
            }

            let front = processor.processFrontEnd(
                inL: inL,
                inR: inR,
                targetGainLinear: targetGain,
                noiseReduction: noiseReduction,
                compressorAmount: compAmount,
                deEssAmount: deEssAmount
            )
            dryBufL[i] = front.outL
            dryBufR[i] = front.outR
            sumEnergy += front.inputEnergy
            if front.grDB > peakGR { peakGR = front.grDB }
        }

        // Stage 2: Apple Studio MatrixReverb (0.0 ms latency)
        var reverbSucceeded = false
        if let unit = reverbAU {
            let byteSize = UInt32(frames * MemoryLayout<Float>.size)
            var renderFlags = AudioUnitRenderActionFlags()
            var ts = AudioTimeStamp()
            ts.mSampleTime = renderSampleTime
            ts.mFlags = .sampleTimeValid
            renderSampleTime += Float64(frames)

            var ablStorage = AudioBufferListStorage(
                numBuffers: 2,
                buf0: AudioBuffer(mNumberChannels: 1, mDataByteSize: byteSize, mData: wetBufL),
                buf1: AudioBuffer(mNumberChannels: 1, mDataByteSize: byteSize, mData: wetBufR)
            )
            let status = withUnsafeMutablePointer(to: &ablStorage) { ptr -> OSStatus in
                ptr.withMemoryRebound(to: AudioBufferList.self, capacity: 1) { ablPtr in
                    AudioUnitRender(unit, &renderFlags, &ts, 0, UInt32(frames), ablPtr)
                }
            }
            reverbSucceeded = (status == noErr)
        }

        let postRevL = reverbSucceeded ? wetBufL : dryBufL
        let postRevR = reverbSucceeded ? wetBufR : dryBufR

        let playingBacking = isPlayingBacking.load(ordering: .acquiring)
        let activeTrack: BackingTrackData? = playingBacking ? (backingLock.withLockIfAvailable { $0 } ?? nil) : nil
        let backingVol: Float = isBackingMuted.load(ordering: .relaxed)
            ? 0.0
            : Float(bitPattern: backingVolumeBits.load(ordering: .relaxed))
        var playhead = activeTrack != nil ? backingPlayhead.load(ordering: .relaxed) : 0
        let trackCount = activeTrack?.frameCount ?? 0

        let recordingNow = isRecording.load(ordering: .acquiring)
        let activeRing: StereoRingBuffer? = recordingNow ? (ringBufferLock.withLockIfAvailable { $0 } ?? nil) : nil

        // Stage 3: Echo + Vocal Volume -> Capture Vocal Stem Separately -> Mix Backing for Headphones
        for i in 0..<frames {
            let vocal = processor.processPostReverb(
                dryL: dryBufL[i],
                dryR: dryBufR[i],
                reverbOutL: postRevL[i],
                reverbOutR: postRevR[i],
                preset: preset,
                echoAmount: echoAmount,
                targetOutputVolume: outputVolume
            )

            // Record ONLY the processed vocal stem so backing & vocal volumes remain independently adjustable after recording!
            if let ring = activeRing {
                ring.push(left: vocal.outL, right: vocal.outR)
            }

            var mixL = vocal.outL
            var mixR = vocal.outR

            if let track = activeTrack, playhead < trackCount {
                if backingVol > 0.0001 {
                    mixL = Self.softCeiling(mixL + track.left[playhead] * backingVol)
                    mixR = Self.softCeiling(mixR + track.right[playhead] * backingVol)
                }
                playhead += 1
            }

            if outIsNonInterleaved {
                outPtr0[i] = mixL
                outPtr1?[i] = mixR
                if outList.count > 2 {
                    for b in 2..<outList.count {
                        if let extra = outList[b].mData?.assumingMemoryBound(to: Float.self) {
                            extra[i] = 0.0
                        }
                    }
                }
            } else if outCh0 == 1 {
                outPtr0[i] = 0.5 * (mixL + mixR)
            } else {
                let base = i * outCh0
                outPtr0[base] = mixL
                outPtr0[base + 1] = mixR
                if outCh0 > 2 {
                    for c in 2..<outCh0 {
                        outPtr0[base + c] = 0.0
                    }
                }
            }
        }

        if activeTrack != nil {
            backingPlayhead.store(playhead, ordering: .relaxed)
            if playhead >= trackCount {
                isPlayingBacking.store(false, ordering: .releasing)
            }
        }
        if activeRing != nil {
            recordedFrames.wrappingAdd(frames, ordering: .relaxed)
        }

        let rms = sqrtf(sumEnergy / Float(frames))
        let db = 20.0 * log10f(max(rms, 1e-5))
        let normalized = min(max((db + 52.0) / 48.0, 0.0), 1.0)
        inputLevelBits.store(normalized.bitPattern, ordering: .relaxed)
        gainReductionBits.store(peakGR.bitPattern, ordering: .relaxed)
    }

    @inline(__always)
    private static func softCeiling(_ x: Float) -> Float {
        let absX = abs(x)
        if absX <= 0.96 { return x }
        let sign: Float = x >= 0 ? 1.0 : -1.0
        return sign * (0.96 + 0.035 * tanhf((absX - 0.96) / 0.035))
    }
}

nonisolated private struct AudioBufferListStorage {
    var numBuffers: UInt32
    var buf0: AudioBuffer
    var buf1: AudioBuffer
}

@Observable
final class VocalMonitorEngine {
    private static let logger = Logger(subsystem: "com.singlite.app", category: "VocalMonitorEngine")

    private enum DefaultsKey {
        static let preset = "singlite.preset"
        static let customPresets = "singlite.customPresets"
        static let outputVolume = "singlite.outputVolume"
        static let gainDB = "singlite.gainDB"
        static let noiseReduction = "singlite.noiseReduction"
        static let compressorAmount = "singlite.compressorAmount"
        static let deEssAmount = "singlite.deEssAmount"
        static let reverbAmount = "singlite.reverbAmount"
        static let echoAmount = "singlite.echoAmount"
        static let backingVolume = "singlite.backingVolume"
        static let autoAlignLatency = "singlite.autoAlignLatency"
        static let language = "singlite.language"
        static let bufferSize = "singlite.bufferSize"
        static let inputUID = "singlite.inputUID"
        static let outputUID = "singlite.outputUID"
    }

    var isMonitoring = false
    var permissionState: MicPermissionState = .unknown
    var inputDevices: [AudioDeviceInfo] = []
    var outputDevices: [AudioDeviceInfo] = []

    var selectedInputUID: String = "" {
        didSet {
            guard selectedInputUID != oldValue, !selectedInputUID.isEmpty else { return }
            UserDefaults.standard.set(selectedInputUID, forKey: DefaultsKey.inputUID)
            updateEstimatedLatency()
            restartIfMonitoring()
        }
    }

    var selectedOutputUID: String = "" {
        didSet {
            guard selectedOutputUID != oldValue, !selectedOutputUID.isEmpty else { return }
            UserDefaults.standard.set(selectedOutputUID, forKey: DefaultsKey.outputUID)
            updateEstimatedLatency()
            restartIfMonitoring()
        }
    }

    var bufferSize: BufferSizeOption {
        didSet {
            guard bufferSize != oldValue else { return }
            UserDefaults.standard.set(bufferSize.rawValue, forKey: DefaultsKey.bufferSize)
            restartIfMonitoring()
        }
    }

    var settings: VocalSettings {
        didSet {
            guard settings != oldValue else { return }
            halSession?.update(settings: settings)
            persistSettings()
            if !isApplyingCustomPreset {
                activeCustomPresetID = nil
            }
        }
    }

    var customPresets: [CustomVocalPreset] = []
    var activeCustomPresetID: UUID?

    // Track 1: Backing Track
    var backingTrackName: String?
    var backingDuration: TimeInterval = 0
    var backingPeaks: [Float] = []
    var isLoadingBackingTrack = false
    var isPitchShifting = false
    var backingPitchSemitones: Int = 0
    var backingVolume: Double = 0.85 {
        didSet {
            guard backingVolume != oldValue else { return }
            halSession?.setBackingVolume(backingVolume)
            mixPlayer?.backingVolumeBits.store(Float(backingVolume).bitPattern, ordering: .relaxed)
            UserDefaults.standard.set(backingVolume, forKey: DefaultsKey.backingVolume)
        }
    }
    var isBackingMuted = false {
        didSet {
            halSession?.setBackingMuted(isBackingMuted)
            mixPlayer?.isBackingMuted.store(isBackingMuted, ordering: .relaxed)
        }
    }

    // Track 2: Single Clean Recorded Vocal Track
    var hasRecordedVocal: Bool { recordedVocalData != nil }
    var recordedVocalStartTime: TimeInterval = 0
    var recordedVocalDuration: TimeInterval = 0
    var recordedVocalPeaks: [Float] = []
    var recordedVocalVolume: Double = 1.0 {
        didSet {
            mixPlayer?.vocalVolumeBits.store(Float(recordedVocalVolume).bitPattern, ordering: .relaxed)
        }
    }
    var isVocalMuted = false {
        didSet {
            mixPlayer?.isVocalMuted.store(isVocalMuted, ordering: .relaxed)
        }
    }

    var autoAlignLatency = true {
        didSet {
            guard autoAlignLatency != oldValue else { return }
            UserDefaults.standard.set(autoAlignLatency, forKey: DefaultsKey.autoAlignLatency)
            mixPlayer?.autoAlignLatency.store(autoAlignLatency, ordering: .relaxed)
        }
    }

    // Shared 2-Track Timeline & Transport
    var timelineCurrentTime: TimeInterval = 0
    var isPlayingTimeline = false
    var isRecording = false
    var recordingStartTime: TimeInterval = 0
    var recordingDuration: TimeInterval = 0
    var liveRecordingPeaks: [Float] = []

    // Lightweight Non-Destructive / Apply Trim Editing + Undo Stack
    var isEditMode = false
    var trimStartTime: TimeInterval = 0
    var trimEndTime: TimeInterval = 0
    var canUndoTrim: Bool = false

    var effectiveTrimEndTime: TimeInterval {
        let total = timelineTotalDuration
        if trimEndTime <= trimStartTime + 0.05 || trimEndTime > total {
            return total
        }
        return trimEndTime
    }

    var hasActiveTrim: Bool {
        guard hasAnyTrackContent else { return false }
        return trimStartTime > 0.05 || effectiveTrimEndTime < timelineTotalDuration - 0.05
    }

    // Export state
    var isExporting = false
    var lastExportedURL: URL?

    // Guards bare single-key DAW shortcuts whenever a text field has focus
    var isTextInputFocused = false

    // App UI Language (defaults to following macOS system language)
    var language: AppLanguage = .system {
        didSet {
            guard language != oldValue else { return }
            UserDefaults.standard.set(language.rawValue, forKey: DefaultsKey.language)
        }
    }

    var timelineTotalDuration: TimeInterval {
        let recEnd = isRecording ? (recordingStartTime + recordingDuration) : (recordedVocalStartTime + recordedVocalDuration)
        return max(backingDuration, recEnd, 1.0)
    }

    var hasAnyTrackContent: Bool {
        backingTrackName != nil || recordedVocalData != nil || isRecording
    }

    // Live Metering
    var inputLevel: Double = 0.0
    var gainReductionDB: Double = 0.0
    var roundTripLatencyMs: Double?
    var errorMessage: String?

    var selectedInputDevice: AudioDeviceInfo? {
        inputDevices.first { $0.uid == selectedInputUID }
    }

    var selectedOutputDevice: AudioDeviceInfo? {
        outputDevices.first { $0.uid == selectedOutputUID }
    }

    private struct TrimSnapshot {
        let originalBacking: BackingTrackData?
        let loadedBacking: BackingTrackData?
        let vocal: RecordedVocalData?
        let trimStart: TimeInterval
        let trimEnd: TimeInterval
    }

    @ObservationIgnored private var halSession: DirectHALSession?
    @ObservationIgnored private var activeAggregateID: AudioDeviceID?
    @ObservationIgnored private var originalBackingTrack: BackingTrackData?
    @ObservationIgnored private var loadedBackingTrack: BackingTrackData?
    @ObservationIgnored private var backingSourceURL: URL?
    @ObservationIgnored private var pitchTask: Task<Void, Never>?
    @ObservationIgnored private var recordedVocalData: RecordedVocalData?
    @ObservationIgnored private var trimUndoStack: [TrimSnapshot] = []
    @ObservationIgnored private var isApplyingCustomPreset = false
    @ObservationIgnored private var activeStemRecorder: VocalStemRecorder?
    @ObservationIgnored private var mixPlayer: TwoTrackMixPlayer?
    @ObservationIgnored private var mixPollTask: Task<Void, Never>?
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var restartTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var deviceListListenerBlock: AudioObjectPropertyListenerBlock?

    init() {
        let defaults = UserDefaults.standard
        let savedPreset = defaults.string(forKey: DefaultsKey.preset).flatMap(VocalPreset.init(rawValue:)) ?? .ktv
        let base = savedPreset.defaultSettings()

        let savedVolume = defaults.object(forKey: DefaultsKey.outputVolume) as? Double ?? base.outputVolume
        let savedGain = defaults.object(forKey: DefaultsKey.gainDB) as? Double ?? base.gainDB
        let savedNR = defaults.object(forKey: DefaultsKey.noiseReduction) as? Double ?? base.noiseReduction
        let savedComp = defaults.object(forKey: DefaultsKey.compressorAmount) as? Double ?? base.compressorAmount
        let savedDeEss = defaults.object(forKey: DefaultsKey.deEssAmount) as? Double ?? base.deEssAmount
        let savedReverb = defaults.object(forKey: DefaultsKey.reverbAmount) as? Double ?? base.reverbAmount
        let savedEcho = defaults.object(forKey: DefaultsKey.echoAmount) as? Double ?? base.echoAmount

        self.settings = VocalSettings(
            preset: savedPreset,
            outputVolume: savedVolume,
            gainDB: savedGain,
            noiseReduction: savedNR,
            compressorAmount: savedComp,
            deEssAmount: savedDeEss,
            reverbAmount: savedReverb,
            echoAmount: savedEcho
        )

        self.backingVolume = defaults.object(forKey: DefaultsKey.backingVolume) as? Double ?? 0.85
        self.autoAlignLatency = defaults.object(forKey: DefaultsKey.autoAlignLatency) as? Bool ?? true
        self.language = defaults.string(forKey: DefaultsKey.language).flatMap(AppLanguage.init(rawValue:)) ?? .system

        let savedBufferRaw = defaults.integer(forKey: DefaultsKey.bufferSize)
        self.bufferSize = BufferSizeOption(rawValue: savedBufferRaw) ?? .frames32

        if let data = defaults.data(forKey: DefaultsKey.customPresets),
           let decoded = try? JSONDecoder().decode([CustomVocalPreset].self, from: data) {
            self.customPresets = decoded
        }

        refreshPermissionStatus()
        refreshDevices(initialLoad: true)
        registerHardwareDeviceListener()
    }

    deinit {
        if let block = deviceListListenerBlock {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                DispatchQueue.main,
                block
            )
        }
        mixPlayer?.stop()
        halSession?.stop()
        if let aggID = activeAggregateID {
            AudioDeviceHelper.destroyAggregateDevice(aggID)
        }
    }

    func applyPreset(_ preset: VocalPreset) {
        activeCustomPresetID = nil
        settings = preset.defaultSettings(
            preservingGainDB: settings.gainDB,
            outputVolume: settings.outputVolume
        )
    }

    func saveCurrentAsCustomPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let existingIdx = customPresets.firstIndex(where: { $0.name == trimmed }) {
            customPresets[existingIdx].settings = settings
            activeCustomPresetID = customPresets[existingIdx].id
        } else {
            let created = CustomVocalPreset(name: trimmed, settings: settings)
            customPresets.append(created)
            activeCustomPresetID = created.id
        }
        persistCustomPresets()
    }

    func applyCustomPreset(_ preset: CustomVocalPreset) {
        isApplyingCustomPreset = true
        settings = preset.settings
        activeCustomPresetID = preset.id
        isApplyingCustomPreset = false
    }

    func deleteCustomPreset(id: UUID) {
        customPresets.removeAll { $0.id == id }
        if activeCustomPresetID == id {
            activeCustomPresetID = nil
        }
        persistCustomPresets()
    }

    private func persistCustomPresets() {
        if let data = try? JSONEncoder().encode(customPresets) {
            UserDefaults.standard.set(data, forKey: DefaultsKey.customPresets)
        }
    }

    // MARK: - Track 1: Backing Track

    func importBackingTrack(from url: URL) async {
        errorMessage = nil
        stopMixPlayback()
        isLoadingBackingTrack = true
        defer { isLoadingBackingTrack = false }

        let targetSR = currentTargetSampleRate()
        do {
            let decoded = try await BackingTrackData.load(from: url, targetSampleRate: targetSR)
            backingSourceURL = url
            originalBackingTrack = decoded
            loadedBackingTrack = decoded
            backingTrackName = decoded.name
            backingDuration = decoded.duration
            backingPeaks = decoded.waveformPeaks
            backingPitchSemitones = 0
            timelineCurrentTime = 0
            trimStartTime = 0
            trimEndTime = decoded.duration
            lastExportedURL = nil

            if let session = halSession {
                session.setBackingTrack(decoded, playhead: 0)
                session.setBackingVolume(backingVolume)
                session.setBackingMuted(isBackingMuted)
            }
            Self.logger.info("Loaded backing track: \(decoded.name, privacy: .public) (\(decoded.duration)s @ \(targetSR)Hz)")
        } catch {
            errorMessage = "导入伴奏失败：\(error.localizedDescription)"
            Self.logger.error("Failed to load backing track: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setBackingPitchSemitones(_ semitones: Int) {
        let clamped = min(max(semitones, -6), 6)
        guard clamped != backingPitchSemitones else { return }
        backingPitchSemitones = clamped

        guard let original = originalBackingTrack else { return }
        pitchTask?.cancel()

        if clamped == 0 {
            isPitchShifting = false
            applyActiveBackingTrack(original)
            return
        }

        pitchTask = Task {
            isPitchShifting = true
            defer { isPitchShifting = false }
            do {
                let shifted = try await BackingTrackData.pitchShifted(from: original, semitones: clamped)
                guard !Task.isCancelled else { return }
                applyActiveBackingTrack(shifted)
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = "伴奏升降调失败：\(error.localizedDescription)"
            }
        }
    }

    private func applyActiveBackingTrack(_ track: BackingTrackData) {
        let wasPlayingHAL = halSession?.isPlayingBacking.load(ordering: .acquiring) ?? false
        let wasPlayingMix = mixPlayer?.isPlaying.load(ordering: .acquiring) ?? false
        let savedTime = timelineCurrentTime

        loadedBackingTrack = track
        backingDuration = track.duration
        backingPeaks = track.waveformPeaks

        if let session = halSession {
            let frame = min(Int(savedTime * track.sampleRate), max(track.frameCount - 1, 0))
            session.setBackingTrack(track, playhead: frame)
            if wasPlayingHAL {
                session.isPlayingBacking.store(true, ordering: .releasing)
            }
        }
        if wasPlayingMix {
            stopMixPlayback()
            Task {
                await playTimeline()
            }
        }
    }

    func clearBackingTrack() {
        pitchTask?.cancel()
        stopMixPlayback()
        halSession?.setBackingTrack(nil, playhead: 0)
        originalBackingTrack = nil
        loadedBackingTrack = nil
        backingSourceURL = nil
        backingTrackName = nil
        backingDuration = 0
        backingPeaks = []
        backingPitchSemitones = 0
        isPitchShifting = false
        if recordedVocalData == nil {
            timelineCurrentTime = 0
            trimStartTime = 0
            trimEndTime = 0
            isEditMode = false
        }
    }

    func clearRecordedVocal() {
        stopMixPlayback()
        recordedVocalData = nil
        syncRecordedVocalMetadata()
        lastExportedURL = nil
        if loadedBackingTrack == nil {
            timelineCurrentTime = 0
            trimStartTime = 0
            trimEndTime = 0
            isEditMode = false
        }
    }

    private func syncRecordedVocalMetadata() {
        if let vocal = recordedVocalData {
            recordedVocalStartTime = vocal.startTime
            recordedVocalDuration = vocal.duration
            recordedVocalPeaks = vocal.waveformPeaks
        } else {
            recordedVocalStartTime = 0
            recordedVocalDuration = 0
            recordedVocalPeaks = []
        }
    }

    // MARK: - Lightweight Audio Trimming

    func setTrimStart(_ seconds: TimeInterval) {
        let maxStart = max(effectiveTrimEndTime - 0.5, 0)
        trimStartTime = min(max(seconds, 0), maxStart)
        if timelineCurrentTime < trimStartTime {
            seekTimeline(to: trimStartTime)
        }
    }

    func setTrimEnd(_ seconds: TimeInterval) {
        let total = timelineTotalDuration
        let minEnd = min(trimStartTime + 0.5, total)
        trimEndTime = min(max(seconds, minEnd), total)
        if timelineCurrentTime > trimEndTime {
            seekTimeline(to: trimStartTime)
        }
    }

    func setTrimStartAtPlayhead() {
        setTrimStart(timelineCurrentTime)
    }

    func setTrimEndAtPlayhead() {
        setTrimEnd(timelineCurrentTime)
    }

    func resetTrimRange() {
        trimStartTime = 0
        trimEndTime = timelineTotalDuration
    }

    /// Destructively crops both Backing Track and all Recorded Vocal Takes to `[trimStartTime, effectiveTrimEndTime]`,
    /// saving an undo snapshot so `⌘Z` can restore immediately.
    func applyTrimToTracks() {
        guard hasActiveTrim, !isRecording else { return }
        stopMixPlayback()

        let sr = recordedVocalData?.sampleRate ?? loadedBackingTrack?.sampleRate ?? currentTargetSampleRate()
        let startFrame = Int(trimStartTime * sr)
        let endFrame = Int(effectiveTrimEndTime * sr)
        guard endFrame > startFrame else { return }

        let snapshot = TrimSnapshot(
            originalBacking: originalBackingTrack,
            loadedBacking: loadedBackingTrack,
            vocal: recordedVocalData,
            trimStart: trimStartTime,
            trimEnd: effectiveTrimEndTime
        )
        trimUndoStack.append(snapshot)
        if trimUndoStack.count > 5 {
            trimUndoStack.removeFirst()
        }
        canUndoTrim = !trimUndoStack.isEmpty

        if let orig = originalBackingTrack {
            originalBackingTrack = orig.trimmed(fromFrame: startFrame, toFrame: endFrame)
        }
        if let loaded = loadedBackingTrack {
            let trimmedLoaded = loaded.trimmed(fromFrame: startFrame, toFrame: endFrame)
            loadedBackingTrack = trimmedLoaded
            backingDuration = trimmedLoaded.duration
            backingPeaks = trimmedLoaded.waveformPeaks
            if let session = halSession {
                session.setBackingTrack(trimmedLoaded, playhead: 0)
            }
        }

        if let vocal = recordedVocalData {
            recordedVocalData = vocal.trimmed(timelineStart: startFrame, timelineEnd: endFrame, autoAlign: autoAlignLatency)
            syncRecordedVocalMetadata()
        }

        timelineCurrentTime = 0
        trimStartTime = 0
        trimEndTime = timelineTotalDuration
        lastExportedURL = nil
    }

    func undoTrim() {
        guard !isRecording, let snapshot = trimUndoStack.popLast() else { return }
        stopMixPlayback()
        canUndoTrim = !trimUndoStack.isEmpty

        originalBackingTrack = snapshot.originalBacking
        loadedBackingTrack = snapshot.loadedBacking
        if let loaded = snapshot.loadedBacking {
            backingDuration = loaded.duration
            backingPeaks = loaded.waveformPeaks
            if let session = halSession {
                session.setBackingTrack(loaded, playhead: 0)
            }
        }
        recordedVocalData = snapshot.vocal
        syncRecordedVocalMetadata()

        trimStartTime = snapshot.trimStart
        trimEndTime = snapshot.trimEnd
        timelineCurrentTime = snapshot.trimStart
        lastExportedURL = nil
    }

    // MARK: - Shared 2-Track Transport (Play / Pause / Seek)

    func toggleTimelinePlayback() {
        if isPlayingTimeline {
            pauseTimelinePlayback()
        } else {
            Task {
                await playTimeline()
            }
        }
    }

    func playTimeline() async {
        guard !isRecording else { return }
        errorMessage = nil

        // Crystal-clear Sing vs Review logic:
        // 1. If Live Monitoring is ON -> ALWAYS play backing track through low-latency HAL so you can sing along freely!
        if isMonitoring {
            guard let track = loadedBackingTrack, let session = halSession else { return }
            if timelineCurrentTime >= track.duration - 0.1 {
                seekTimeline(to: 0)
            }
            session.isPlayingBacking.store(true, ordering: .releasing)
            isPlayingTimeline = true
            return
        }

        // 2. If Live Monitoring is OFF and a recording exists -> Review 2-track mix (backing + recorded vocal)!
        if let vocal = recordedVocalData {
            let sr = vocal.sampleRate
            let player = TwoTrackMixPlayer(backing: loadedBackingTrack, vocal: vocal, sampleRate: sr)
            player.backingVolumeBits.store(Float(backingVolume).bitPattern, ordering: .relaxed)
            player.vocalVolumeBits.store(Float(recordedVocalVolume).bitPattern, ordering: .relaxed)
            player.isBackingMuted.store(isBackingMuted, ordering: .relaxed)
            player.isVocalMuted.store(isVocalMuted, ordering: .relaxed)
            player.autoAlignLatency.store(autoAlignLatency, ordering: .relaxed)

            let rangeStart = hasActiveTrim ? trimStartTime : 0
            let rangeEnd = hasActiveTrim ? effectiveTrimEndTime : timelineTotalDuration
            if timelineCurrentTime < rangeStart || timelineCurrentTime >= rangeEnd - 0.1 {
                timelineCurrentTime = rangeStart
            }
            let startFrame = Int(timelineCurrentTime * sr)
            let endFrame = Int(rangeEnd * sr)

            do {
                try player.start(outputDeviceID: selectedOutputDevice?.deviceID, fromFrame: startFrame, endFrame: endFrame)
                mixPlayer = player
                isPlayingTimeline = true
                startMixPollLoop(sampleRate: sr)
            } catch {
                errorMessage = "回放失败：\(error.localizedDescription)"
            }
            return
        }

        // 3. Otherwise (no recording yet, monitoring off) -> turn on monitoring and play backing track so you can sing right away!
        guard let track = loadedBackingTrack else { return }
        await startMonitoring()
        guard isMonitoring, let session = halSession else { return }
        if timelineCurrentTime >= track.duration - 0.1 {
            seekTimeline(to: 0)
        }
        session.isPlayingBacking.store(true, ordering: .releasing)
        isPlayingTimeline = true
    }

    func pauseTimelinePlayback() {
        stopMixPlayback()
        halSession?.isPlayingBacking.store(false, ordering: .releasing)
        isPlayingTimeline = false
    }

    func seekTimeline(to seconds: TimeInterval) {
        let clamped = min(max(seconds, 0), timelineTotalDuration)
        timelineCurrentTime = clamped

        if let player = mixPlayer {
            let sr = recordedVocalData?.sampleRate ?? loadedBackingTrack?.sampleRate ?? currentTargetSampleRate()
            player.playheadFrame.store(Int(clamped * sr), ordering: .relaxed)
        }
        if let track = loadedBackingTrack {
            let frame = min(Int(clamped * track.sampleRate), max(track.frameCount - 1, 0))
            halSession?.backingPlayhead.store(frame, ordering: .relaxed)
        }
    }

    // MARK: - 贴唱 Recording (Captures Clean Vocal Stem!)

    func toggleRecording() {
        if isRecording {
            Task {
                await stopRecording()
            }
        } else {
            Task {
                await startRecording()
            }
        }
    }

    func startRecording() async {
        errorMessage = nil
        stopMixPlayback()

        if !isMonitoring {
            await startMonitoring()
            guard isMonitoring else { return }
        }
        guard let session = halSession else { return }

        // If at the end of backing track, rewind to 0:00 before recording
        if let track = loadedBackingTrack, timelineCurrentTime >= track.duration - 0.1 {
            seekTimeline(to: 0)
        }

        let startFrame: Int
        if let track = loadedBackingTrack {
            startFrame = min(Int(timelineCurrentTime * track.sampleRate), max(track.frameCount - 1, 0))
            session.backingPlayhead.store(startFrame, ordering: .relaxed)
        } else {
            startFrame = 0
            timelineCurrentTime = 0
        }

        let latencyFrames = currentRoundTripLatencyFrames()
        let recorder = VocalStemRecorder(
            sampleRate: session.sampleRate,
            startFrame: startFrame,
            latencyCompensationFrames: latencyFrames
        )
        activeStemRecorder = recorder
        recordingStartTime = Double(startFrame) / session.sampleRate
        recordingDuration = 0
        liveRecordingPeaks = []
        lastExportedURL = nil

        session.setRecordingRingBuffer(recorder.ringBuffer)
        isRecording = true

        if loadedBackingTrack != nil {
            session.isPlayingBacking.store(true, ordering: .releasing)
            isPlayingTimeline = true
        }
        Self.logger.info("Started vocal stem recording at frame \(startFrame)")
    }

    func stopRecording() async {
        guard isRecording else { return }

        halSession?.setRecordingRingBuffer(nil)
        halSession?.isPlayingBacking.store(false, ordering: .releasing)
        isRecording = false
        isPlayingTimeline = false
        liveRecordingPeaks = []

        if let recorder = activeStemRecorder {
            activeStemRecorder = nil
            let stem = await recorder.finish()
            recordedVocalData = stem
            syncRecordedVocalMetadata()
            recordedVocalVolume = 1.0
            isVocalMuted = false
            if trimEndTime < timelineTotalDuration {
                trimEndTime = timelineTotalDuration
            }
            timelineCurrentTime = stem.startTime
            // Turn off live mic monitoring after finishing a recording so pressing Space immediately reviews your take!
            teardownSession()
            isMonitoring = false
            inputLevel = 0.0
            gainReductionDB = 0.0
            Self.logger.info("Captured vocal recording: \(stem.duration)s starting at \(stem.startTime)s")
        }
    }

    // MARK: - Offline Export Final Mix (.m4a / .wav / Vocal Only)

    func suggestedExportFileName(
        format: ExportAudioFormat = .m4a,
        content: ExportAudioContent = .fullMix
    ) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let stamp = formatter.string(from: Date())
        let base = backingTrackName ?? "清唱"
        let suffix = (content == .vocalOnly) ? "纯人声" : "贴唱"
        return "\(base)_\(suffix)_\(stamp).\(format.fileExtension)"
    }

    func exportFinalMix(
        to destinationURL: URL,
        format: ExportAudioFormat = .m4a,
        content: ExportAudioContent = .fullMix,
        fadeOutEnding: Bool = false
    ) async {
        errorMessage = nil
        isExporting = true
        defer { isExporting = false }

        let sr = recordedVocalData?.sampleRate ?? loadedBackingTrack?.sampleRate ?? currentTargetSampleRate()
        let startF = hasActiveTrim ? Int(trimStartTime * sr) : 0
        let endF: Int? = hasActiveTrim ? Int(effectiveTrimEndTime * sr) : nil
        do {
            let exported = try await OfflineMixExporter.exportMix(
                backing: loadedBackingTrack,
                vocal: recordedVocalData,
                backingVolume: Float(backingVolume),
                vocalVolume: Float(recordedVocalVolume),
                isBackingMuted: isBackingMuted,
                isVocalMuted: isVocalMuted,
                autoAlignLatency: autoAlignLatency,
                rangeStartFrame: startF,
                rangeEndFrame: endF,
                format: format,
                content: content,
                fadeOutEnding: fadeOutEnding,
                sampleRate: sr,
                to: destinationURL
            )
            lastExportedURL = exported
            Self.logger.info("Exported \(format.rawValue) (\(content.rawValue)) to \(exported.lastPathComponent, privacy: .public)")
        } catch {
            errorMessage = "导出失败：\(error.localizedDescription)"
            Self.logger.error("Export failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Device & Monitoring Lifecycle

    func requestMicrophonePermissionFromWelcome() async {
        let granted = await ensureMicrophonePermission()
        permissionState = granted ? .granted : .denied
    }

    func refreshPermissionStatus() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            permissionState = .granted
        case .denied, .restricted:
            permissionState = .denied
        case .notDetermined:
            permissionState = .unknown
        @unknown default:
            permissionState = .unknown
        }
    }

    func refreshDevices(initialLoad: Bool = false) {
        let all = AudioDeviceHelper.allDevices()
        inputDevices = all.filter(\.hasInput)
        outputDevices = all.filter(\.hasOutput)

        let defaults = UserDefaults.standard
        let defaultInUID = AudioDeviceHelper.defaultDeviceID(isInput: true).flatMap { AudioDeviceHelper.deviceUID(for: $0) }
        let defaultOutUID = AudioDeviceHelper.defaultDeviceID(isInput: false).flatMap { AudioDeviceHelper.deviceUID(for: $0) }

        if initialLoad {
            let savedIn = defaults.string(forKey: DefaultsKey.inputUID)
            if let savedIn, inputDevices.contains(where: { $0.uid == savedIn }) {
                selectedInputUID = savedIn
            } else if let defaultInUID, inputDevices.contains(where: { $0.uid == defaultInUID }) {
                selectedInputUID = defaultInUID
            } else {
                selectedInputUID = inputDevices.first?.uid ?? ""
            }

            let savedOut = defaults.string(forKey: DefaultsKey.outputUID)
            if let savedOut, outputDevices.contains(where: { $0.uid == savedOut }) {
                selectedOutputUID = savedOut
            } else if let defaultOutUID, outputDevices.contains(where: { $0.uid == defaultOutUID }) {
                selectedOutputUID = defaultOutUID
            } else {
                selectedOutputUID = outputDevices.first?.uid ?? ""
            }
        } else {
            if !inputDevices.contains(where: { $0.uid == selectedInputUID }) {
                selectedInputUID = defaultInUID ?? inputDevices.first?.uid ?? ""
            }
            if !outputDevices.contains(where: { $0.uid == selectedOutputUID }) {
                selectedOutputUID = defaultOutUID ?? outputDevices.first?.uid ?? ""
            }
        }

        updateEstimatedLatency()
    }

    func toggleMonitoring() {
        if isMonitoring {
            stopMonitoring()
        } else {
            Task {
                await startMonitoring()
            }
        }
    }

    func startMonitoring() async {
        errorMessage = nil
        stopMixPlayback()

        let authorized = await ensureMicrophonePermission()
        guard authorized else {
            permissionState = .denied
            errorMessage = "需要麦克风权限才能开启实时监听"
            return
        }
        permissionState = .granted

        guard let inputDevice = selectedInputDevice, let outputDevice = selectedOutputDevice else {
            errorMessage = "未找到可用的音频输入或输出设备"
            return
        }

        teardownSession()

        do {
            try await buildAndStartHAL(inputDevice: inputDevice, outputDevice: outputDevice)
            isMonitoring = true
            startMeterLoop()
            Self.logger.info("Direct HAL + MatrixReverb monitoring started: \(inputDevice.name, privacy: .public) -> \(outputDevice.name, privacy: .public)")
        } catch {
            teardownSession()
            errorMessage = "启动监听失败：\(error.localizedDescription)"
            Self.logger.error("Failed to start HAL monitoring: \(error.localizedDescription, privacy: .public)")
        }
    }

    func stopMonitoring() {
        restartTask?.cancel()
        if isRecording {
            Task {
                await stopRecording()
            }
        }
        halSession?.isPlayingBacking.store(false, ordering: .releasing)
        if mixPlayer == nil {
            isPlayingTimeline = false
        }
        teardownSession()
        isMonitoring = false
        inputLevel = 0.0
        gainReductionDB = 0.0
        Self.logger.info("Vocal monitoring stopped")
    }

    func resetToDefaults() {
        settings = VocalPreset.ktv.defaultSettings()
    }

    // MARK: - Private Helpers

    private func stopMixPlayback() {
        mixPollTask?.cancel()
        mixPollTask = nil
        mixPlayer?.stop()
        mixPlayer = nil
        if !isRecording {
            isPlayingTimeline = false
        }
    }

    private func startMixPollLoop(sampleRate: Double) {
        mixPollTask?.cancel()
        mixPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, let player = self.mixPlayer else { break }
                let frame = player.playheadFrame.load(ordering: .relaxed)
                self.timelineCurrentTime = min(Double(frame) / sampleRate, self.timelineTotalDuration)
                if !player.isPlaying.load(ordering: .acquiring) {
                    self.stopMixPlayback()
                    break
                }
            }
        }
    }

    private func currentTargetSampleRate() -> Double {
        if let sr = halSession?.sampleRate { return sr }
        if let outDev = selectedOutputDevice,
           let sr = AudioDeviceHelper.nominalSampleRate(for: outDev.deviceID) {
            return sr
        }
        return 48_000.0
    }

    private func restartIfMonitoring() {
        guard isMonitoring else { return }
        restartTask?.cancel()
        restartTask = Task {
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, isMonitoring else { return }
            if isRecording {
                await stopRecording()
            }
            await startMonitoring()
        }
    }

    private func ensureMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private func buildAndStartHAL(
        inputDevice: AudioDeviceInfo,
        outputDevice: AudioDeviceInfo
    ) async throws {
        let frames = bufferSize.frames

        AudioDeviceHelper.setBufferFrameSize(frames, for: inputDevice.deviceID, scope: kAudioDevicePropertyScopeInput)
        AudioDeviceHelper.setBufferFrameSize(frames, for: outputDevice.deviceID, scope: kAudioDevicePropertyScopeOutput)

        let ioDeviceID: AudioDeviceID
        if inputDevice.deviceID == outputDevice.deviceID {
            ioDeviceID = inputDevice.deviceID
        } else {
            let aggregateID = try AudioDeviceHelper.createPrivateAggregateDevice(
                inputDevice: inputDevice,
                outputDevice: outputDevice
            )
            activeAggregateID = aggregateID

            for _ in 0..<10 {
                let inCh = AudioDeviceHelper.channelCount(for: aggregateID, scope: kAudioDevicePropertyScopeInput)
                let outCh = AudioDeviceHelper.channelCount(for: aggregateID, scope: kAudioDevicePropertyScopeOutput)
                let sr = AudioDeviceHelper.nominalSampleRate(for: aggregateID) ?? 0
                if inCh > 0, outCh > 0, sr > 0 {
                    break
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            try? await Task.sleep(for: .milliseconds(30))

            AudioDeviceHelper.setBufferFrameSize(frames, for: aggregateID, scope: kAudioDevicePropertyScopeInput)
            AudioDeviceHelper.setBufferFrameSize(frames, for: aggregateID, scope: kAudioDevicePropertyScopeOutput)
            ioDeviceID = aggregateID
        }

        let sampleRate = AudioDeviceHelper.nominalSampleRate(for: ioDeviceID)
            ?? AudioDeviceHelper.nominalSampleRate(for: outputDevice.deviceID)
            ?? 48_000.0

        if let url = backingSourceURL, let existing = originalBackingTrack, abs(existing.sampleRate - sampleRate) > 1.0 {
            if let resampled = try? await BackingTrackData.load(from: url, targetSampleRate: sampleRate) {
                originalBackingTrack = resampled
                if backingPitchSemitones != 0,
                   let shifted = try? await BackingTrackData.pitchShifted(from: resampled, semitones: backingPitchSemitones) {
                    loadedBackingTrack = shifted
                } else {
                    loadedBackingTrack = resampled
                }
                backingDuration = loadedBackingTrack?.duration ?? resampled.duration
                backingPeaks = loadedBackingTrack?.waveformPeaks ?? resampled.waveformPeaks
            }
        }

        let session = try DirectHALSession(deviceID: ioDeviceID, sampleRate: sampleRate)
        session.update(settings: settings)
        session.setBackingVolume(backingVolume)
        session.setBackingMuted(isBackingMuted)
        if let track = loadedBackingTrack {
            let frame = min(Int(timelineCurrentTime * track.sampleRate), max(track.frameCount - 1, 0))
            session.setBackingTrack(track, playhead: frame)
        }
        try session.start()

        self.halSession = session
        updateEstimatedLatency()
    }

    private func teardownSession() {
        meterTask?.cancel()
        meterTask = nil

        halSession?.stop()
        halSession = nil

        if let aggID = activeAggregateID {
            AudioDeviceHelper.destroyAggregateDevice(aggID)
            activeAggregateID = nil
        }
    }

    private func persistSettings() {
        let defaults = UserDefaults.standard
        defaults.set(settings.preset.rawValue, forKey: DefaultsKey.preset)
        defaults.set(settings.outputVolume, forKey: DefaultsKey.outputVolume)
        defaults.set(settings.gainDB, forKey: DefaultsKey.gainDB)
        defaults.set(settings.noiseReduction, forKey: DefaultsKey.noiseReduction)
        defaults.set(settings.compressorAmount, forKey: DefaultsKey.compressorAmount)
        defaults.set(settings.deEssAmount, forKey: DefaultsKey.deEssAmount)
        defaults.set(settings.reverbAmount, forKey: DefaultsKey.reverbAmount)
        defaults.set(settings.echoAmount, forKey: DefaultsKey.echoAmount)
    }

    private func currentRoundTripLatencyFrames() -> Int {
        if let aggID = activeAggregateID {
            return AudioDeviceHelper.roundTripLatencyFrames(inputID: aggID, outputID: aggID)
        }
        guard let inDev = selectedInputDevice, let outDev = selectedOutputDevice else {
            return 0
        }
        return AudioDeviceHelper.roundTripLatencyFrames(inputID: inDev.deviceID, outputID: outDev.deviceID)
    }

    private func updateEstimatedLatency() {
        if let aggID = activeAggregateID {
            roundTripLatencyMs = AudioDeviceHelper.roundTripLatencyMs(inputID: aggID, outputID: aggID)
            return
        }
        guard let inDev = selectedInputDevice, let outDev = selectedOutputDevice else {
            roundTripLatencyMs = nil
            return
        }
        roundTripLatencyMs = AudioDeviceHelper.roundTripLatencyMs(
            inputID: inDev.deviceID,
            outputID: outDev.deviceID
        )
    }

    private func startMeterLoop() {
        meterTask?.cancel()
        meterTask = Task { [weak self] in
            var peakBucketMax: Float = 0
            var bucketTicks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, self.isMonitoring, let session = self.halSession else {
                    break
                }
                let rawLevel = session.readInputLevel()
                if rawLevel > self.inputLevel {
                    self.inputLevel = self.inputLevel * 0.30 + rawLevel * 0.70
                } else {
                    self.inputLevel = self.inputLevel * 0.72 + rawLevel * 0.28
                }

                let rawGR = session.readGainReductionDB()
                self.gainReductionDB = self.gainReductionDB * 0.55 + rawGR * 0.45

                if let track = self.loadedBackingTrack {
                    let playhead = session.backingPlayhead.load(ordering: .relaxed)
                    self.timelineCurrentTime = min(Double(playhead) / track.sampleRate, self.timelineTotalDuration)
                    let stillPlaying = session.isPlayingBacking.load(ordering: .acquiring)
                    if !self.isRecording && self.isPlayingTimeline != stillPlaying {
                        self.isPlayingTimeline = stillPlaying
                    }
                }

                if self.isRecording {
                    let frames = session.recordedFrames.load(ordering: .relaxed)
                    self.recordingDuration = Double(frames) / session.sampleRate
                    if self.loadedBackingTrack == nil {
                        self.timelineCurrentTime = self.recordingDuration
                    }

                    // Capture real-time vocal waveform peaks (~8 bars/sec) for live DAW-style drawing
                    peakBucketMax = max(peakBucketMax, Float(rawLevel))
                    bucketTicks += 1
                    if bucketTicks >= 4 {
                        self.liveRecordingPeaks.append(min(max(peakBucketMax, 0.03), 1.0))
                        peakBucketMax = 0
                        bucketTicks = 0
                    }
                } else {
                    peakBucketMax = 0
                    bucketTicks = 0
                }
            }
        }
    }

    private func registerHardwareDeviceListener() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let oldIn = self.selectedInputUID
                let oldOut = self.selectedOutputUID
                self.refreshDevices(initialLoad: false)
                if self.isMonitoring && (self.selectedInputUID != oldIn || self.selectedOutputUID != oldOut) {
                    self.restartIfMonitoring()
                }
            }
        }
        deviceListListenerBlock = block

        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
    }
}
