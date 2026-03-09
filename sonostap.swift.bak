import Foundation
import AudioToolbox
import CoreAudio

// MARK: - AudioObjectID Extensions (from AudioCap reference)

extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let unknown = kAudioObjectUnknown
    var isValid: Bool { self != .unknown }

    static func readDefaultSystemOutputDevice() throws -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID.unknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let err = AudioObjectGetPropertyData(system, &address, 0, nil, &size, &deviceID)
        guard err == noErr else { throw NSError(domain: "CoreAudio", code: Int(err)) }
        return deviceID
    }

    static func readProcessList() throws -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        var err = AudioObjectGetPropertyDataSize(system, &address, 0, nil, &dataSize)
        guard err == noErr else { throw NSError(domain: "CoreAudio", code: Int(err)) }
        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: .unknown, count: count)
        err = AudioObjectGetPropertyData(system, &address, 0, nil, &dataSize, &ids)
        guard err == noErr else { throw NSError(domain: "CoreAudio", code: Int(err)) }
        return ids
    }

    func readDeviceUID() throws -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        let err = AudioObjectGetPropertyData(self, &address, 0, nil, &size, &uid)
        guard err == noErr else { throw NSError(domain: "CoreAudio", code: Int(err)) }
        return uid as String
    }

    func readTapFormat() throws -> AudioStreamBasicDescription {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let err = AudioObjectGetPropertyData(self, &address, 0, nil, &size, &format)
        guard err == noErr else { throw NSError(domain: "CoreAudio", code: Int(err)) }
        return format
    }
}

// MARK: - WAV Header

func makeWAVHeader(sampleRate: Int, channels: Int, bitsPerSample: Int) -> Data {
    let byteRate = sampleRate * channels * (bitsPerSample / 8)
    let blockAlign = channels * (bitsPerSample / 8)
    // Use 0xFFFFFFFF for streaming (unknown length)
    let dataSize: UInt32 = 0xFFFFFFFF
    let fileSize: UInt32 = 0xFFFFFFFF

    var header = Data()
    header.append(contentsOf: "RIFF".utf8)
    header.append(contentsOf: withUnsafeBytes(of: fileSize.littleEndian) { Array($0) })
    header.append(contentsOf: "WAVE".utf8)
    header.append(contentsOf: "fmt ".utf8)
    header.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { Array($0) })  // chunk size
    header.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Array($0) })   // PCM format
    header.append(contentsOf: withUnsafeBytes(of: UInt16(channels).littleEndian) { Array($0) })
    header.append(contentsOf: withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { Array($0) })
    header.append(contentsOf: withUnsafeBytes(of: UInt32(byteRate).littleEndian) { Array($0) })
    header.append(contentsOf: withUnsafeBytes(of: UInt16(blockAlign).littleEndian) { Array($0) })
    header.append(contentsOf: withUnsafeBytes(of: UInt16(bitsPerSample).littleEndian) { Array($0) })
    header.append(contentsOf: "data".utf8)
    header.append(contentsOf: withUnsafeBytes(of: dataSize.littleEndian) { Array($0) })
    return header
}

// MARK: - Float32 to Int16 conversion

func floatBufferToInt16(_ input: UnsafeBufferPointer<Float>, channels: Int) -> Data {
    var data = Data(capacity: input.count * 2)
    for sample in input {
        let clamped = max(-1.0, min(1.0, sample))
        let int16 = Int16(clamped * Float(Int16.max))
        withUnsafeBytes(of: int16.littleEndian) { data.append(contentsOf: $0) }
    }
    return data
}

// MARK: - Simple HTTP Stream Server

class StreamServer {
    let port: UInt16
    var serverSocket: Int32 = -1
    var clientSocket: Int32 = -1
    let lock = NSLock()
    var headerSent = false
    let sampleRate: Int
    let channels: Int

    init(port: UInt16, sampleRate: Int = 48000, channels: Int = 2) {
        self.port = port
        self.sampleRate = sampleRate
        self.channels = channels
    }

    func start() {
        serverSocket = socket(AF_INET, SOCK_STREAM, 0)
        guard serverSocket >= 0 else {
            print("ERROR: Could not create socket")
            return
        }

        var yes: Int32 = 1
        setsockopt(serverSocket, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = INADDR_ANY

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(serverSocket, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            print("ERROR: Could not bind to port \(port): \(String(cString: strerror(errno)))")
            return
        }

        listen(serverSocket, 1)
        print("HTTP stream server listening on port \(port)")

        // Accept connections in background
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while let self = self, self.serverSocket >= 0 {
                print("Waiting for Sonos to connect...")
                let client = accept(self.serverSocket, nil, nil)
                if client >= 0 {
                    print("Client connected!")
                    // Read the HTTP request (we don't care about contents)
                    var buf = [UInt8](repeating: 0, count: 4096)
                    let _ = read(client, &buf, buf.count)
                    let request = String(bytes: buf.prefix(while: { $0 != 0 }), encoding: .utf8) ?? ""
                    print("Request: \(request.prefix(200))")

                    // Send HTTP response headers
                    let headers = "HTTP/1.1 200 OK\r\nContent-Type: audio/wav\r\nConnection: close\r\nCache-Control: no-cache\r\nTransfer-Encoding: identity\r\n\r\n"
                    let headerData = [UInt8](headers.utf8)
                    send(client, headerData, headerData.count, 0)

                    // Send WAV header
                    let wavHeader = makeWAVHeader(sampleRate: self.sampleRate, channels: self.channels, bitsPerSample: 16)
                    let _ = wavHeader.withUnsafeBytes { ptr in
                        send(client, ptr.baseAddress!, ptr.count, 0)
                    }

                    self.lock.lock()
                    self.clientSocket = client
                    self.headerSent = true
                    self.lock.unlock()
                }
            }
        }
    }

    func sendAudio(_ data: Data) {
        lock.lock()
        let client = clientSocket
        let ready = headerSent
        lock.unlock()

        guard ready, client >= 0 else { return }

        let result = data.withUnsafeBytes { ptr in
            send(client, ptr.baseAddress!, ptr.count, 0)
        }
        if result < 0 {
            print("Client disconnected")
            lock.lock()
            clientSocket = -1
            headerSent = false
            lock.unlock()
        }
    }

    func stop() {
        lock.lock()
        if clientSocket >= 0 { close(clientSocket); clientSocket = -1 }
        lock.unlock()
        if serverSocket >= 0 { close(serverSocket); serverSocket = -1 }
    }
}

// MARK: - Sonos UPnP Control

func sonosSetURI(_ sonosIP: String, streamURL: String) {
    let url = URL(string: "http://\(sonosIP):1400/MediaRenderer/AVTransport/Control")!
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
    request.setValue("\"urn:schemas-upnp-org:service:AVTransport:1#SetAVTransportURI\"", forHTTPHeaderField: "SOAPACTION")
    request.httpBody = """
    <?xml version="1.0"?>
    <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
    <s:Body>
    <u:SetAVTransportURI xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
    <InstanceID>0</InstanceID>
    <CurrentURI>\(streamURL)</CurrentURI>
    <CurrentURIMetaData></CurrentURIMetaData>
    </u:SetAVTransportURI>
    </s:Body>
    </s:Envelope>
    """.data(using: .utf8)

    let sem = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: request) { data, response, error in
        if let error = error {
            print("SetURI error: \(error)")
        } else if let data = data {
            print("SetURI response: \(String(data: data, encoding: .utf8) ?? "nil")")
        }
        sem.signal()
    }.resume()
    sem.wait()
}

func sonosPlay(_ sonosIP: String) {
    let url = URL(string: "http://\(sonosIP):1400/MediaRenderer/AVTransport/Control")!
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
    request.setValue("\"urn:schemas-upnp-org:service:AVTransport:1#Play\"", forHTTPHeaderField: "SOAPACTION")
    request.httpBody = """
    <?xml version="1.0"?>
    <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
    <s:Body>
    <u:Play xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
    <InstanceID>0</InstanceID>
    <Speed>1</Speed>
    </u:Play>
    </s:Body>
    </s:Envelope>
    """.data(using: .utf8)

    let sem = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: request) { data, response, error in
        if let error = error {
            print("Play error: \(error)")
        } else if let data = data {
            print("Play response: \(String(data: data, encoding: .utf8) ?? "nil")")
        }
        sem.signal()
    }.resume()
    sem.wait()
}

func sonosStop(_ sonosIP: String) {
    let url = URL(string: "http://\(sonosIP):1400/MediaRenderer/AVTransport/Control")!
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
    request.setValue("\"urn:schemas-upnp-org:service:AVTransport:1#Stop\"", forHTTPHeaderField: "SOAPACTION")
    request.httpBody = """
    <?xml version="1.0"?>
    <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
    <s:Body>
    <u:Stop xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
    <InstanceID>0</InstanceID>
    </u:Stop>
    </s:Body>
    </s:Envelope>
    """.data(using: .utf8)

    let sem = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: request) { data, response, error in
        if let error = error {
            print("Stop error: \(error)")
        } else {
            print("Sonos stopped")
        }
        sem.signal()
    }.resume()
    sem.wait()
}

// MARK: - Main

let sonosIP = "10.10.0.76"
let macIP = "10.10.0.21"
let httpPort: UInt16 = 8889
let streamURL = "http://\(macIP):\(httpPort)/stream.wav"

print("SonosTap - System Audio to Sonos Streamer")
print("==========================================")
print("Sonos: \(sonosIP)")
print("Stream URL: \(streamURL)")
print("")

// 1. Get system output device
let systemOutputID = try AudioObjectID.readDefaultSystemOutputDevice()
let outputUID = try systemOutputID.readDeviceUID()
print("System output device UID: \(outputUID)")

// 2. Get all audio process objects for system-wide tap
let processIDs = try AudioObjectID.readProcessList()
print("Found \(processIDs.count) audio processes")

// 3. Create CATapDescription for all processes (stereo mixdown)
let tapDescription = CATapDescription(stereoMixdownOfProcesses: processIDs)
tapDescription.uuid = UUID()
tapDescription.muteBehavior = .unmuted  // Keep local audio playing!
print("Created tap description (unmuted, stereo mixdown)")

// 4. Create process tap
var tapID: AudioObjectID = .unknown
var err = AudioHardwareCreateProcessTap(tapDescription, &tapID)
guard err == noErr else {
    print("ERROR: Failed to create process tap: \(err)")
    exit(1)
}
print("Created process tap: \(tapID)")

// 5. Read tap format
let tapFormat = try tapID.readTapFormat()
print("Tap format: \(tapFormat.mSampleRate)Hz, \(tapFormat.mChannelsPerFrame)ch, \(tapFormat.mBitsPerChannel)bit, flags=\(tapFormat.mFormatFlags)")

// 6. Create aggregate device with tap
let aggregateUID = UUID().uuidString
let aggregateDescription: NSDictionary = [
    kAudioAggregateDeviceNameKey: "SonosTap",
    kAudioAggregateDeviceUIDKey: aggregateUID,
    kAudioAggregateDeviceMainSubDeviceKey: outputUID,
    kAudioAggregateDeviceIsPrivateKey: true,
    kAudioAggregateDeviceIsStackedKey: false,
    kAudioAggregateDeviceTapAutoStartKey: true,
    kAudioAggregateDeviceSubDeviceListKey: [
        [kAudioSubDeviceUIDKey: outputUID]
    ],
    kAudioAggregateDeviceTapListKey: [
        [kAudioSubTapDriftCompensationKey: true,
         kAudioSubTapUIDKey: tapDescription.uuid.uuidString]
    ]
]

var aggregateDeviceID: AudioObjectID = .unknown
err = AudioHardwareCreateAggregateDevice(aggregateDescription, &aggregateDeviceID)
guard err == noErr else {
    print("ERROR: Failed to create aggregate device: \(err)")
    AudioHardwareDestroyProcessTap(tapID)
    exit(1)
}
print("Created aggregate device: \(aggregateDeviceID)")

// 7. Start HTTP stream server
let sampleRate = Int(tapFormat.mSampleRate)
let channels = Int(tapFormat.mChannelsPerFrame)
let server = StreamServer(port: httpPort, sampleRate: sampleRate, channels: channels)
server.start()

// 8. Set up IO proc to capture audio
var deviceProcID: AudioDeviceIOProcID?
let queue = DispatchQueue(label: "com.sonostap.audio", qos: .userInteractive)

err = AudioDeviceCreateIOProcIDWithBlock(&deviceProcID, aggregateDeviceID, queue) {
    inNow, inInputData, inInputTime, outOutputData, inOutputTime in

    let bufferList = inInputData.pointee

    // Process the first buffer (stereo mixdown = 1 buffer)
    let buffer = bufferList.mBuffers
    do {
        guard let dataPtr = buffer.mData else { return }
        let frameCount = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)

        // Convert Float32 interleaved to Int16
        let floatPtr = dataPtr.bindMemory(to: Float.self, capacity: frameCount * channels)
        let floatBuffer = UnsafeBufferPointer(start: floatPtr, count: frameCount * channels)
        let pcmData = floatBufferToInt16(floatBuffer, channels: channels)

        server.sendAudio(pcmData)
    }  // end do
}

guard err == noErr, let procID = deviceProcID else {
    print("ERROR: Failed to create IO proc: \(err)")
    AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
    AudioHardwareDestroyProcessTap(tapID)
    exit(1)
}

// Start the IO
err = AudioDeviceStart(aggregateDeviceID, procID)
guard err == noErr else {
    print("ERROR: Failed to start audio device: \(err)")
    exit(1)
}
print("Audio capture started!")

// 9. Tell Sonos to play our stream
print("\nConfiguring Sonos...")
sleep(1)  // Give HTTP server a moment
sonosSetURI(sonosIP, streamURL: streamURL)
sleep(1)
sonosPlay(sonosIP)
print("\nStreaming! Press Ctrl+C to stop.\n")

// Handle Ctrl+C gracefully
signal(SIGINT) { _ in
    print("\nStopping...")
    sonosStop(sonosIP)
    exit(0)
}

// Keep running
RunLoop.current.run()
