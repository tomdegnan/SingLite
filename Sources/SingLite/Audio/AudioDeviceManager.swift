import CoreAudio
import Foundation
import os

struct AudioDeviceInfo: Identifiable, Equatable, Hashable, Sendable {
    let deviceID: AudioDeviceID
    let uid: String
    let name: String
    let inputChannels: Int
    let outputChannels: Int
    let isBluetooth: Bool
    let isBuiltInSpeaker: Bool

    var id: String { uid }
    var hasInput: Bool { inputChannels > 0 }
    var hasOutput: Bool { outputChannels > 0 }
}

nonisolated enum AudioDeviceHelper {
    private static let logger = Logger(subsystem: "com.singlite.app", category: "AudioDeviceHelper")
    private static let aggregateUIDPrefix = "com.singlite.aggregate."

    static func allDevices() -> [AudioDeviceInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = Array(repeating: AudioDeviceID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        return deviceIDs.compactMap { deviceID -> AudioDeviceInfo? in
            guard let uid = deviceUID(for: deviceID),
                  !uid.hasPrefix(aggregateUIDPrefix),
                  let name = deviceName(for: deviceID) else {
                return nil
            }
            let inCh = channelCount(for: deviceID, scope: kAudioDevicePropertyScopeInput)
            let outCh = channelCount(for: deviceID, scope: kAudioDevicePropertyScopeOutput)
            guard inCh > 0 || outCh > 0 else { return nil }

            return AudioDeviceInfo(
                deviceID: deviceID,
                uid: uid,
                name: name,
                inputChannels: inCh,
                outputChannels: outCh,
                isBluetooth: isBluetoothDevice(deviceID: deviceID),
                isBuiltInSpeaker: outCh > 0 && isLikelyBuiltInSpeaker(deviceID: deviceID, name: name)
            )
        }
    }

    static func defaultDeviceID(isInput: Bool) -> AudioDeviceID? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    static func deviceUID(for deviceID: AudioDeviceID) -> String? {
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &uid)
        guard status == noErr, let value = uid?.takeRetainedValue() else { return nil }
        return value as String
    }

    static func deviceName(for deviceID: AudioDeviceID) -> String? {
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &name)
        guard status == noErr, let value = name?.takeRetainedValue() else { return nil }
        return value as String
    }

    static func nominalSampleRate(for deviceID: AudioDeviceID) -> Double? {
        var sampleRate: Double = 0
        var size = UInt32(MemoryLayout<Double>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &sampleRate)
        guard status == noErr, sampleRate > 0 else { return nil }
        return sampleRate
    }

    static func channelCount(for deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return 0
        }

        let rawBuffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawBuffer.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawBuffer) == noErr else {
            return 0
        }

        let bufferList = UnsafeMutableAudioBufferListPointer(rawBuffer.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func transportType(for deviceID: AudioDeviceID) -> UInt32? {
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else {
            return nil
        }
        return transport
    }

    static func isBluetoothDevice(deviceID: AudioDeviceID) -> Bool {
        guard let transport = transportType(for: deviceID) else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    static func isLikelyBuiltInSpeaker(deviceID: AudioDeviceID, name: String) -> Bool {
        if transportType(for: deviceID) == kAudioDeviceTransportTypeBuiltIn {
            var dataSource: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDataSource,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &dataSource) == noErr {
                let internalSpeakerCode: UInt32 = 0x6973706B // 'ispk'
                let headphoneCode: UInt32 = 0x6864706E       // 'hdpn'
                if dataSource == internalSpeakerCode { return true }
                if dataSource == headphoneCode { return false }
            }
        }
        let lower = name.lowercased()
        return lower.contains("speakers") || lower.contains("扬声器")
    }

    @discardableResult
    static func setBufferFrameSize(
        _ preferredFrames: UInt32,
        for deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) -> UInt32? {
        var targetFrames = preferredFrames
        var range = AudioValueRange()
        var rangeSize = UInt32(MemoryLayout<AudioValueRange>.size)
        var rangeAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSizeRange,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(deviceID, &rangeAddress, 0, nil, &rangeSize, &range) == noErr {
            let minF = UInt32(max(range.mMinimum, 16))
            let maxF = UInt32(max(range.mMaximum, Double(minF)))
            targetFrames = min(max(preferredFrames, minF), maxF)
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<UInt32>.size)
        var isSettable: DarwinBoolean = false
        if AudioObjectIsPropertySettable(deviceID, &address, &isSettable) == noErr, isSettable.boolValue {
            let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &targetFrames)
            if status != noErr {
                logger.debug("Buffer size \(targetFrames) rejected on device \(deviceID): \(status)")
            }
        }

        var actual: UInt32 = 0
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &actual) == noErr, actual > 0 else {
            return nil
        }
        return actual
    }

    static func clockDomain(for deviceID: AudioDeviceID) -> UInt32 {
        var domain: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyClockDomain,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &domain) == noErr else {
            return 0
        }
        return domain
    }

    static func createPrivateAggregateDevice(
        inputDevice: AudioDeviceInfo,
        outputDevice: AudioDeviceInfo
    ) throws -> AudioDeviceID {
        let uid = "\(aggregateUIDPrefix)\(UUID().uuidString)"
        let inClock = clockDomain(for: inputDevice.deviceID)
        let outClock = clockDomain(for: outputDevice.deviceID)
        // CRITICAL for low latency: if input and output share the same hardware clock domain
        // (e.g. EarPods mic + EarPods, or built-in mic + wired headphones), disable drift compensation
        // to avoid CoreAudio's 15-30 ms varispeed SRC ring buffer!
        let needsDriftComp = (inClock == 0 || outClock == 0 || inClock != outClock) ? 1 : 0

        let subDevices: [[String: Any]] = [
            [
                kAudioSubDeviceUIDKey as String: outputDevice.uid,
                kAudioSubDeviceDriftCompensationKey as String: 0
            ],
            [
                kAudioSubDeviceUIDKey as String: inputDevice.uid,
                kAudioSubDeviceDriftCompensationKey as String: needsDriftComp
            ]
        ]

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "SingLite I/O",
            kAudioAggregateDeviceUIDKey as String: uid,
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceIsStackedKey as String: false,
            kAudioAggregateDeviceClockDeviceKey as String: outputDevice.uid,
            kAudioAggregateDeviceMasterSubDeviceKey as String: outputDevice.uid,
            kAudioAggregateDeviceSubDeviceListKey as String: subDevices
        ]

        var aggregateID = AudioDeviceID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID)
        guard status == noErr, aggregateID != kAudioObjectUnknown else {
            throw NSError(
                domain: "com.singlite.coreaudio",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "无法创建低延迟聚合音频设备 (OSStatus \(status))"]
            )
        }
        return aggregateID
    }

    static func destroyAggregateDevice(_ deviceID: AudioDeviceID) {
        let status = AudioHardwareDestroyAggregateDevice(deviceID)
        if status != noErr {
            logger.debug("Destroy aggregate device \(deviceID) returned \(status)")
        }
    }

    /// Computes true hardware round-trip latency in frames (buffers + device latency + safety offsets).
    static func roundTripLatencyFrames(inputID: AudioDeviceID, outputID: AudioDeviceID) -> Int {
        let inBuf = uint32Property(kAudioDevicePropertyBufferFrameSize, deviceID: inputID, scope: kAudioDevicePropertyScopeInput) ?? 0
        let inLat = uint32Property(kAudioDevicePropertyLatency, deviceID: inputID, scope: kAudioDevicePropertyScopeInput) ?? 0
        let inSafe = uint32Property(kAudioDevicePropertySafetyOffset, deviceID: inputID, scope: kAudioDevicePropertyScopeInput) ?? 0

        let outBuf = uint32Property(kAudioDevicePropertyBufferFrameSize, deviceID: outputID, scope: kAudioDevicePropertyScopeOutput) ?? 0
        let outLat = uint32Property(kAudioDevicePropertyLatency, deviceID: outputID, scope: kAudioDevicePropertyScopeOutput) ?? 0
        let outSafe = uint32Property(kAudioDevicePropertySafetyOffset, deviceID: outputID, scope: kAudioDevicePropertyScopeOutput) ?? 0

        return Int(inBuf + inLat + inSafe + outBuf + outLat + outSafe)
    }

    /// Computes true hardware round-trip latency in ms (buffers + device latency + safety offsets).
    static func roundTripLatencyMs(inputID: AudioDeviceID, outputID: AudioDeviceID) -> Double? {
        guard let sampleRate = nominalSampleRate(for: outputID) ?? nominalSampleRate(for: inputID),
              sampleRate > 0 else {
            return nil
        }

        let totalFrames = Double(roundTripLatencyFrames(inputID: inputID, outputID: outputID))
        guard totalFrames > 0 else { return nil }
        return (totalFrames / sampleRate) * 1000.0
    }

    private static func uint32Property(
        _ selector: AudioObjectPropertySelector,
        deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) -> UInt32? {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }
}
