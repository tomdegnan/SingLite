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
/// Uses Apple's native 0.0 ms `MatrixReverb` AudioUnit (Logic Pro / GarageBand reverb engine)
/// directly inside the HAL callback — studio-grade reverb quality with zero AVAudioEngine overhead.
nonisolated private final class DirectHALSession: @unchecked Sendable {
    private static let maxFrames = 4096
    private static let allPresets = VocalPreset.allCases

    private let deviceID: AudioDeviceID
    private var ioProcID: AudioDeviceIOProcID?
    private let processor: VocalProcessor

    // Apple studio-grade MatrixReverb AU (0.0 ms latency)
    private var reverbAU: AudioUnit?
    private var currentRoomType: UInt32 = 6

    // Pre-allocated non-interleaved stereo scratch buffers (zero heap allocations on audio thread)
    private let dryBufL: UnsafeMutablePointer<Float>
    private let dryBufR: UnsafeMutablePointer<Float>
    private let wetBufL: UnsafeMutablePointer<Float>
    private let wetBufR: UnsafeMutablePointer<Float>
    private var renderSampleTime: Float64 = 0

    let presetIndex = Atomic<Int>(0)
    let outputVolumeBits = Atomic<UInt32>(Float(1.0).bitPattern)
    let targetGainBits = Atomic<UInt32>(Float(1.0).bitPattern)
    let compressorAmountBits = Atomic<UInt32>(Float(0.40).bitPattern)
    let echoAmountBits = Atomic<UInt32>(Float(0.28).bitPattern)

    let inputLevelBits = Atomic<UInt32>(Float(0.0).bitPattern)
    let gainReductionBits = Atomic<UInt32>(Float(0.0).bitPattern)

    init(deviceID: AudioDeviceID, sampleRate: Double) throws {
        self.deviceID = deviceID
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
        compressorAmountBits.store(Float(settings.compressorAmount).bitPattern, ordering: .relaxed)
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
        let compAmount = Float(bitPattern: compressorAmountBits.load(ordering: .relaxed))
        let echoAmount = Float(bitPattern: echoAmountBits.load(ordering: .relaxed))

        let inIsNonInterleaved = inList.count >= 2
        let outIsNonInterleaved = outList.count >= 2

        let inPtr0 = inFirst.mData?.assumingMemoryBound(to: Float.self)
        let inPtr1 = inIsNonInterleaved ? inList[1].mData?.assumingMemoryBound(to: Float.self) : nil

        let outPtr0 = outFirst.mData?.assumingMemoryBound(to: Float.self)
        let outPtr1 = outIsNonInterleaved ? outList[1].mData?.assumingMemoryBound(to: Float.self) : nil

        guard let inPtr0, let outPtr0 else { return }

        // Stage 1: Front-End (80Hz HPF -> Mic Gain -> Transparent Zero-Latency Compressor)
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
                compressorAmount: compAmount
            )
            dryBufL[i] = front.outL
            dryBufR[i] = front.outR
            sumEnergy += front.inputEnergy
            if front.grDB > peakGR { peakGR = front.grDB }
        }

        // Stage 2: Apple Studio MatrixReverb (0.0 ms latency, rendered in-place on realtime thread)
        var reverbSucceeded = false
        if let unit = reverbAU {
            let byteSize = UInt32(frames * MemoryLayout<Float>.size)
            var renderFlags = AudioUnitRenderActionFlags()
            var ts = AudioTimeStamp()
            ts.mSampleTime = renderSampleTime
            ts.mFlags = .sampleTimeValid
            renderSampleTime += Float64(frames)

            // Stack-allocated 2-buffer AudioBufferList (zero heap allocation!)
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

        // Stage 3: Warm Stereo Echo + Master Output Volume + Transparent Limiter -> HAL DAC
        for i in 0..<frames {
            let final = processor.processPostReverb(
                dryL: dryBufL[i],
                dryR: dryBufR[i],
                reverbOutL: postRevL[i],
                reverbOutR: postRevR[i],
                preset: preset,
                echoAmount: echoAmount,
                targetOutputVolume: outputVolume
            )

            if outIsNonInterleaved {
                outPtr0[i] = final.outL
                outPtr1?[i] = final.outR
                if outList.count > 2 {
                    for b in 2..<outList.count {
                        if let extra = outList[b].mData?.assumingMemoryBound(to: Float.self) {
                            extra[i] = 0.0
                        }
                    }
                }
            } else if outCh0 == 1 {
                outPtr0[i] = 0.5 * (final.outL + final.outR)
            } else {
                let base = i * outCh0
                outPtr0[base] = final.outL
                outPtr0[base + 1] = final.outR
                if outCh0 > 2 {
                    for c in 2..<outCh0 {
                        outPtr0[base + c] = 0.0
                    }
                }
            }
        }

        let rms = sqrtf(sumEnergy / Float(frames))
        let db = 20.0 * log10f(max(rms, 1e-5))
        let normalized = min(max((db + 52.0) / 48.0, 0.0), 1.0)
        inputLevelBits.store(normalized.bitPattern, ordering: .relaxed)
        gainReductionBits.store(peakGR.bitPattern, ordering: .relaxed)
    }
}

/// Fixed-size stack-allocated 2-channel AudioBufferList layout matching C `AudioBufferList` for 2 buffers.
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
        static let outputVolume = "singlite.outputVolume"
        static let gainDB = "singlite.gainDB"
        static let compressorAmount = "singlite.compressorAmount"
        static let reverbAmount = "singlite.reverbAmount"
        static let echoAmount = "singlite.echoAmount"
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
        }
    }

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

    @ObservationIgnored private var halSession: DirectHALSession?
    @ObservationIgnored private var activeAggregateID: AudioDeviceID?
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var restartTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var deviceListListenerBlock: AudioObjectPropertyListenerBlock?

    init() {
        let defaults = UserDefaults.standard
        let savedPreset = defaults.string(forKey: DefaultsKey.preset).flatMap(VocalPreset.init(rawValue:)) ?? .ktv
        let base = savedPreset.defaultSettings()

        let savedVolume = defaults.object(forKey: DefaultsKey.outputVolume) as? Double ?? base.outputVolume
        let savedGain = defaults.object(forKey: DefaultsKey.gainDB) as? Double ?? base.gainDB
        let savedComp = defaults.object(forKey: DefaultsKey.compressorAmount) as? Double ?? base.compressorAmount
        let savedReverb = defaults.object(forKey: DefaultsKey.reverbAmount) as? Double ?? base.reverbAmount
        let savedEcho = defaults.object(forKey: DefaultsKey.echoAmount) as? Double ?? base.echoAmount

        self.settings = VocalSettings(
            preset: savedPreset,
            outputVolume: savedVolume,
            gainDB: savedGain,
            compressorAmount: savedComp,
            reverbAmount: savedReverb,
            echoAmount: savedEcho
        )

        let savedBufferRaw = defaults.integer(forKey: DefaultsKey.bufferSize)
        self.bufferSize = BufferSizeOption(rawValue: savedBufferRaw) ?? .frames32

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
        halSession?.stop()
        if let aggID = activeAggregateID {
            AudioDeviceHelper.destroyAggregateDevice(aggID)
        }
    }

    func applyPreset(_ preset: VocalPreset) {
        settings = preset.defaultSettings(
            preservingGainDB: settings.gainDB,
            outputVolume: settings.outputVolume
        )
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
        teardownSession()
        isMonitoring = false
        inputLevel = 0.0
        gainReductionDB = 0.0
        Self.logger.info("Vocal monitoring stopped")
    }

    func resetToDefaults() {
        settings = VocalPreset.ktv.defaultSettings()
    }

    // MARK: - Private Direct HAL Setup

    private func restartIfMonitoring() {
        guard isMonitoring else { return }
        restartTask?.cancel()
        restartTask = Task {
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, isMonitoring else { return }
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

        let session = try DirectHALSession(deviceID: ioDeviceID, sampleRate: sampleRate)
        session.update(settings: settings)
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
        defaults.set(settings.compressorAmount, forKey: DefaultsKey.compressorAmount)
        defaults.set(settings.reverbAmount, forKey: DefaultsKey.reverbAmount)
        defaults.set(settings.echoAmount, forKey: DefaultsKey.echoAmount)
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
