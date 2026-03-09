import Foundation
import AudioToolbox
import CoreAudio

// Minimal sonostap that writes raw PCM to stdout
// Usage: ./sonostap_mp3 | ffmpeg -f s16le -ar 48000 -ac 2 -i - ...

// MARK: - AudioObjectID helpers (minimal)
extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let unknown = kAudioObjectUnknown
    
    func readProcessList() throws -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        var err = AudioObjectGetPropertyDataSize(self, &address, 0, nil, &dataSize)
        guard err == noErr else { throw NSError(domain: "AudioError", code: Int(err)) }
        var value = [AudioObjectID](repeating: .unknown, count: Int(dataSize) / MemoryLayout<AudioObjectID>.size)
        err = AudioObjectGetPropertyData(self, &address, 0, nil, &dataSize, &value)
        guard err == noErr else { throw NSError(domain: "AudioError", code: Int(err)) }
        return value
    }
}

// Get all audio process object IDs
let processIDs = try! AudioObjectID.system.readProcessList()
fputs("Found \(processIDs.count) audio processes\n", stderr)

// Create a tap for all processes
var tapDesc = CATapDescription(stereoMixdownOfProcesses: processIDs)
tapDesc.uuid = UUID()
tapDesc.muteBehavior = .unmuted  // Keep local audio playing

var tapID: AudioObjectID = .unknown
var err = AudioHardwareCreateProcessTap(tapDesc, &tapID)
guard err == noErr else {
    fputs("ERROR: Failed to create tap: \(err)\n", stderr)
    exit(1)
}
fputs("Created audio tap: \(tapID)\n", stderr)

// Read tap format
var formatAddr = AudioObjectPropertyAddress(
    mSelector: kAudioTapPropertyFormat,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
)
var tapFormat = AudioStreamBasicDescription()
var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
err = AudioObjectGetPropertyData(tapID, &formatAddr, 0, nil, &formatSize, &tapFormat)
guard err == noErr else {
    fputs("ERROR: Failed to get tap format: \(err)\n", stderr)
    exit(1)
}
fputs("Tap format: \(tapFormat.mSampleRate)Hz, \(tapFormat.mChannelsPerFrame)ch\n", stderr)

// Create aggregate device with the tap
let aggDesc: [String: Any] = [
    kAudioAggregateDeviceNameKey: "SonosTapAgg",
    kAudioAggregateDeviceUIDKey: "com.sonostap.agg.\(UUID().uuidString)",
    kAudioAggregateDeviceIsPrivateKey: true,
    kAudioAggregateDeviceTapListKey: [[
        kAudioSubTapUIDKey: tapDesc.uuid.uuidString
    ]],
    kAudioAggregateDeviceTapAutoStartKey: true
]

var aggregateDeviceID: AudioDeviceID = .unknown
err = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &aggregateDeviceID)
guard err == noErr else {
    fputs("ERROR: Failed to create aggregate device: \(err)\n", stderr)
    AudioHardwareDestroyProcessTap(tapID)
    exit(1)
}
fputs("Created aggregate device: \(aggregateDeviceID)\n", stderr)

// Set up IO proc - write raw PCM Int16LE to stdout
let channels = Int(tapFormat.mChannelsPerFrame)
let stdoutFD = FileHandle.standardOutput

var deviceProcID: AudioDeviceIOProcID?
let queue = DispatchQueue(label: "com.sonostap.audio", qos: .userInteractive)

err = AudioDeviceCreateIOProcIDWithBlock(&deviceProcID, aggregateDeviceID, queue) {
    inNow, inInputData, inInputTime, outOutputData, inOutputTime in
    let buffer = inInputData.pointee.mBuffers
    guard let dataPtr = buffer.mData else { return }
    let frameCount = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
    let floatPtr = dataPtr.bindMemory(to: Float.self, capacity: frameCount * channels)
    
    // Convert Float32 to Int16 LE
    var pcmData = Data(capacity: frameCount * channels * 2)
    for i in 0..<(frameCount * channels) {
        let clamped = max(-1.0, min(1.0, floatPtr[i]))
        let int16 = Int16(clamped * Float(Int16.max))
        withUnsafeBytes(of: int16.littleEndian) { pcmData.append(contentsOf: $0) }
    }
    stdoutFD.write(pcmData)
}

guard err == noErr, let procID = deviceProcID else {
    fputs("ERROR: Failed to create IO proc: \(err)\n", stderr)
    exit(1)
}

err = AudioDeviceStart(aggregateDeviceID, procID)
guard err == noErr else {
    fputs("ERROR: Failed to start audio device: \(err)\n", stderr)
    exit(1)
}
fputs("Audio capture started! Streaming raw PCM to stdout...\n", stderr)

signal(SIGINT) { _ in
    fputs("\nStopping...\n", stderr)
    exit(0)
}
signal(SIGPIPE) { _ in
    fputs("\nPipe broken, exiting...\n", stderr)
    exit(0)
}

RunLoop.current.run()
