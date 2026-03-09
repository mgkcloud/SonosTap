import Foundation
import Combine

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
    
    private var audioteeProcess: Process?
    private var serverProcess: Process?
    private var ffmpegProcess: Process?
    private var pipe: Pipe?
    
    private let audioteePath = "\(NSHomeDirectory())/Projects/audiotee/.build/arm64-apple-macosx/release/audiotee"
    private let ffmpegPath = "/opt/homebrew/bin/ffmpeg"
    private let serverScriptPath = "\(NSHomeDirectory())/Projects/SonosTap/stream_server_aac.py"
    
    init() {
        // Fetch initial Sonos volume
        DispatchQueue.global().async { [weak self] in
            let vol = self?.getSonosVolume() ?? 30
            DispatchQueue.main.async { self?.sonosVolume = vol }
        }
    }
    
    func start() {
        guard !isStreaming else { return }
        
        DispatchQueue.main.async { self.streamState = .connecting }
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            
            // Kill anything on port
            self.killPort(self.port)
            usleep(500_000)
            
            // Pipe: audiotee stdout -> python stdin
            let audioPipe = Pipe()
            self.pipe = audioPipe
            
            // 1. audiotee captures system audio
            let audiotee = Process()
            audiotee.executableURL = URL(fileURLWithPath: self.audioteePath)
            audiotee.arguments = ["--stereo", "--sample-rate", "48000"]
            audiotee.standardOutput = audioPipe
            audiotee.standardError = FileHandle.nullDevice
            
            // 2. Python AAC streaming server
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
            
            // Wait for server startup
            usleep(3_000_000)
            
            // Get our LAN IP
            let lanIP = self.getLANIP() ?? "10.10.0.153"
            
            // Tell Sonos to play
            let streamURL = "x-rincon-mp3radio://\(lanIP):\(self.port)/stream.aac"
            self.sonosSetURI(streamURL)
            usleep(500_000)
            self.sonosPlay()
            
            // Audio taps capture at system level - no need to mute
            // User controls Mac volume independently
            
            DispatchQueue.main.async {
                self.isStreaming = true
                self.streamState = .streaming
            }
        }
    }
    
    func stop() {
        guard isStreaming else { return }
        
        DispatchQueue.main.async { self.streamState = .stopping }
        
        // Stop Sonos
        sonosStop()
        
        // Kill processes
        audioteeProcess?.terminate()
        serverProcess?.terminate()
        ffmpegProcess?.terminate()
        audioteeProcess = nil
        serverProcess = nil
        ffmpegProcess = nil
        pipe = nil
        
        // Kill orphaned ffmpeg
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
            let current = self.getSonosVolume()
            let newVol = max(0, min(100, current + delta))
            self.setSonosVolume(newVol)
            DispatchQueue.main.async {
                self.sonosVolume = newVol
            }
        }
    }
    
    // MARK: - System Audio
    
    private func getCurrentVolume() -> Int {
        let task = Process()
        let out = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", "output volume of (get volume settings)"]
        task.standardOutput = out
        try? task.launch()
        task.waitUntilExit()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        return Int(String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "50") ?? 50
    }
    
    private func setSystemVolume(_ vol: Int) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", "set volume output volume \(vol)"]
        try? task.launch()
        task.waitUntilExit()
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
    
    private func getSonosVolume() -> Int {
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
        // Use route to find the interface that reaches the Sonos
        let route = Process()
        let routeOut = Pipe()
        route.executableURL = URL(fileURLWithPath: "/sbin/route")
        route.arguments = ["get", sonosIP]
        route.standardOutput = routeOut
        route.standardError = FileHandle.nullDevice
        try? route.launch()
        route.waitUntilExit()
        let routeStr = String(data: routeOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        
        // Extract interface name
        var iface = "en0"
        for line in routeStr.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("interface:") {
                iface = t.replacingOccurrences(of: "interface:", with: "").trimmingCharacters(in: .whitespaces)
                break
            }
        }
        
        // Get IP of that interface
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
