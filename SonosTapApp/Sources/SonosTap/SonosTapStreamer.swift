import Foundation
import Combine
import CoreAudio

enum StreamState: String {
    case idle = "Idle"
    case connecting = "Connecting..."
    case streaming = "Streaming"
    case stopping = "Stopping..."
}

class SonosTapStreamer: ObservableObject {
    let sonosIP = "10.10.0.76"
    let port = 8889
    @Published var isStreaming = false
    @Published var streamState: StreamState = .idle
    @Published var sonosVolume: Int = 30
    @Published var volumeSyncEnabled = true
    
    private var audioteeProcess: Process?
    private var serverProcess: Process?
    private var pipe: Pipe?
    
    private let audioteePath = "\(NSHomeDirectory())/Projects/audiotee/.build/arm64-apple-macosx/release/audiotee"
    private let serverScriptPath = "\(NSHomeDirectory())/Projects/SonosTap/stream_server_aac.py"
    
    // BlackHole volume monitoring (output device = BlackHole, silent locally)
    private var blackholeDeviceID: AudioObjectID = kAudioObjectUnknown
    private var volumeListenerRegistered = false
    private var lastVolumeSync: Date = .distantPast
    private let volumeSyncDebounce: TimeInterval = 0.1
    
    init() {
        findBlackholeDevice()
        ensureBlackholeIsDefault()
        
        DispatchQueue.global().async { [weak self] in
            let vol = self?.getSonosVolume() ?? 30
            DispatchQueue.main.async { self?.sonosVolume = vol }
        }
    }
    
    deinit {
        removeVolumeListener()
    }
    
    // MARK: - BlackHole Device Discovery
    
    private func findBlackholeDevice() {
        var size: UInt32 = 0
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var devices = [AudioObjectID](repeating: 0, count: count)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devices)
        
        for dev in devices {
            let uid = getDeviceUID(dev)
            if uid == "BlackHole2ch_UID" {
                blackholeDeviceID = dev
                NSLog("SonosTap: Found BlackHole 2ch: \(dev)")
                return
            }
        }
        NSLog("SonosTap: WARNING - BlackHole 2ch not found!")
    }
    
    private func getDeviceUID(_ deviceID: AudioObjectID) -> String {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &uid)
        return uid as String
    }
    
    private func ensureBlackholeIsDefault() {
        guard blackholeDeviceID != kAudioObjectUnknown else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var current: AudioObjectID = 0
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &current)
        
        if current != blackholeDeviceID {
            var bhID = blackholeDeviceID
            AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, size, &bhID)
            NSLog("SonosTap: Set BlackHole 2ch as default output (silent locally)")
        }
    }
    
    // MARK: - Volume Listener
    
    private func registerVolumeListener() {
        guard blackholeDeviceID != kAudioObjectUnknown else { return }
        guard !volumeListenerRegistered else { return }
        
        // BlackHole has master volume on element 0
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: 0
        )
        
        let err = AudioObjectAddPropertyListenerBlock(blackholeDeviceID, &addr, DispatchQueue.main) { [weak self] _, _ in
            self?.handleVolumeChange()
        }
        
        if err == noErr {
            NSLog("SonosTap: Volume listener registered on BlackHole master")
        } else {
            NSLog("SonosTap: Failed to register volume listener: \(err)")
        }
        
        volumeListenerRegistered = true
    }
    
    private func removeVolumeListener() {
        guard blackholeDeviceID != kAudioObjectUnknown else { return }
        guard volumeListenerRegistered else { return }
        
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: 0
        )
        AudioObjectRemovePropertyListenerBlock(blackholeDeviceID, &addr, DispatchQueue.main) { _, _ in }
        
        volumeListenerRegistered = false
    }
    
    private func handleVolumeChange() {
        guard volumeSyncEnabled else { return }
        
        let now = Date()
        guard now.timeIntervalSince(lastVolumeSync) > volumeSyncDebounce else { return }
        lastVolumeSync = now
        
        // Read BlackHole master volume (element 0)
        var vol: Float32 = 0
        var volSize = UInt32(MemoryLayout<Float32>.size)
        
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: 0
        )
        
        AudioObjectGetPropertyData(blackholeDeviceID, &addr, 0, nil, &volSize, &vol)
        
        let sonosTarget = Int(round(vol * 100.0))
        
        NSLog("SonosTap: Volume sync: \(vol) -> Sonos \(sonosTarget)%")
        
        DispatchQueue.main.async {
            self.sonosVolume = sonosTarget
        }
        
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            self?.setSonosVolume(sonosTarget)
        }
    }
    
    // MARK: - Streaming
    
    func start() {
        guard !isStreaming else { return }
        
        DispatchQueue.main.async { self.streamState = .connecting }
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            
            self.killPort(self.port)
            usleep(500_000)
            
            self.ensureBlackholeIsDefault()
            
            let audioPipe = Pipe()
            self.pipe = audioPipe
            
            let audiotee = Process()
            audiotee.executableURL = URL(fileURLWithPath: self.audioteePath)
            audiotee.arguments = ["--stereo", "--sample-rate", "48000"]
            audiotee.standardOutput = audioPipe
            audiotee.standardError = FileHandle.nullDevice
            
            let server = Process()
            server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            server.arguments = ["python3", self.serverScriptPath]
            server.standardInput = audioPipe
            server.standardError = FileHandle.nullDevice
            
            do {
                try audiotee.launch()
                try server.launch()
                self.audioteeProcess = audiotee
                self.serverProcess = server
            } catch {
                NSLog("SonosTap: Failed to start pipeline: \(error)")
                return
            }
            
            usleep(3_000_000)
            
            let lanIP = self.getLANIP() ?? "10.10.0.153"
            let streamURL = "x-rincon-mp3radio://\(lanIP):\(self.port)/stream.aac"
            self.sonosSetURI(streamURL)
            usleep(500_000)
            self.sonosPlay()
            
            DispatchQueue.main.async {
                self.registerVolumeListener()
                self.handleVolumeChange()
                self.isStreaming = true
                self.streamState = .streaming
            }
        }
    }
    
    func stop() {
        guard isStreaming else { return }
        
        DispatchQueue.main.async { self.streamState = .stopping }
        
        removeVolumeListener()
        sonosStop()
        
        audioteeProcess?.terminate()
        serverProcess?.terminate()
        audioteeProcess = nil
        serverProcess = nil
        pipe = nil
        
        let kill = Process()
        kill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        kill.arguments = ["-f", "ffmpeg.*aac.*pipe"]
        try? kill.launch()
        
        killPort(port)
        
        DispatchQueue.main.async {
            self.isStreaming = false
            self.streamState = .idle
        }
    }
    
    func adjustVolume(delta: Int) {
        DispatchQueue.global().async { [weak self] in
            guard let self = self else { return }
            let newVol = max(0, min(100, self.sonosVolume + delta))
            self.setSonosVolume(newVol)
            DispatchQueue.main.async {
                self.sonosVolume = newVol
            }
        }
    }
    
    // MARK: - Sonos UPnP
    
    private func sonosSOAP(action: String, body: String) {
        guard let url = URL(string: "http://\(sonosIP):1400/MediaRenderer/AVTransport/Control") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"urn:schemas-upnp-org:service:AVTransport:1#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = """
        <?xml version="1.0"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
        <s:Body>\(body)</s:Body>
        </s:Envelope>
        """.data(using: .utf8)
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { _, _, _ in sem.signal() }.resume()
        _ = sem.wait(timeout: .now() + 5)
    }
    
    @discardableResult
    private func sonosRenderingSOAP(action: String, body: String) -> String? {
        guard let url = URL(string: "http://\(sonosIP):1400/MediaRenderer/RenderingControl/Control") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"urn:schemas-upnp-org:service:RenderingControl:1#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = """
        <?xml version="1.0"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
        <s:Body>\(body)</s:Body>
        </s:Envelope>
        """.data(using: .utf8)
        var result: String?
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, _, _ in
            if let data = data { result = String(data: data, encoding: .utf8) }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 5)
        return result
    }
    
    private func sonosSetURI(_ uri: String) {
        sonosSOAP(action: "SetAVTransportURI", body: """
        <u:SetAVTransportURI xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
        <InstanceID>0</InstanceID><CurrentURI>\(uri)</CurrentURI><CurrentURIMetaData></CurrentURIMetaData>
        </u:SetAVTransportURI>
        """)
    }
    
    private func sonosPlay() {
        sonosSOAP(action: "Play", body: """
        <u:Play xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><InstanceID>0</InstanceID><Speed>1</Speed></u:Play>
        """)
    }
    
    private func sonosStop() {
        sonosSOAP(action: "Stop", body: """
        <u:Stop xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><InstanceID>0</InstanceID></u:Stop>
        """)
    }
    
    func getSonosVolume() -> Int {
        let resp = sonosRenderingSOAP(action: "GetVolume", body: """
        <u:GetVolume xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1">
        <InstanceID>0</InstanceID><Channel>Master</Channel></u:GetVolume>
        """)
        if let resp = resp,
           let range = resp.range(of: "(?<=<CurrentVolume>)\\d+", options: .regularExpression) {
            return Int(resp[range]) ?? 30
        }
        return 30
    }
    
    private func setSonosVolume(_ vol: Int) {
        sonosRenderingSOAP(action: "SetVolume", body: """
        <u:SetVolume xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1">
        <InstanceID>0</InstanceID><Channel>Master</Channel><DesiredVolume>\(vol)</DesiredVolume></u:SetVolume>
        """)
    }
    
    // MARK: - Helpers
    
    private func getLANIP() -> String? {
        let route = Process()
        let routeOut = Pipe()
        route.executableURL = URL(fileURLWithPath: "/sbin/route")
        route.arguments = ["get", sonosIP]
        route.standardOutput = routeOut
        route.standardError = FileHandle.nullDevice
        try? route.launch()
        route.waitUntilExit()
        let routeStr = String(data: routeOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        
        var iface = "en0"
        for line in routeStr.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("interface:") {
                iface = t.replacingOccurrences(of: "interface:", with: "").trimmingCharacters(in: .whitespaces)
                break
            }
        }
        
        let task = Process()
        let out = Pipe()
        task.executableURL = URL(fileURLWithPath: "/sbin/ifconfig")
        task.arguments = [iface]
        task.standardOutput = out
        try? task.launch()
        task.waitUntilExit()
        let output = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        for line in output.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("inet ") && !t.contains("127.0.0.1") {
                let parts = t.components(separatedBy: " ")
                if parts.count >= 2 { return parts[1] }
            }
        }
        return nil
    }
    
    private func killPort(_ port: Int) {
        let task = Process()
        let out = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-ti", ":\(port)"]
        task.standardOutput = out
        try? task.launch()
        task.waitUntilExit()
        let output = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        for pid in output.components(separatedBy: "\n").compactMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) {
            Foundation.kill(Int32(pid), SIGTERM)
        }
    }
}
