import Foundation

class SonosTapStreamer {
    let sonosIP = "10.10.0.76"
    let port = 8889
    var isStreaming = false
    
    private var audioteeProcess: Process?
    private var serverProcess: Process?
    private var savedVolume: Int = 50
    
    // Paths
    private let audioteePath = "\(NSHomeDirectory())/Projects/audiotee/.build/arm64-apple-macosx/release/audiotee"
    private let ffmpegPath = "/opt/homebrew/bin/ffmpeg"
    private let switchAudioPath = "/opt/homebrew/bin/SwitchAudioSource"
    private let serverScriptPath = "\(NSHomeDirectory())/Projects/SonosTap/stream_server_aac.py"
    
    func start() {
        guard !isStreaming else { return }
        
        // Save current volume
        savedVolume = getCurrentVolume()
        
        // Kill any existing processes on port
        killPort(port)
        usleep(500_000)
        
        // Start audiotee | python3 stream_server_aac.py
        let pipe = Pipe()
        
        // audiotee process
        let audiotee = Process()
        audiotee.executableURL = URL(fileURLWithPath: audioteePath)
        audiotee.arguments = ["--stereo", "--sample-rate", "48000"]
        audiotee.standardOutput = pipe
        audiotee.standardError = FileHandle.nullDevice
        
        // Python AAC server process
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        server.arguments = ["python3", serverScriptPath]
        server.standardInput = pipe
        server.standardError = FileHandle.nullDevice
        server.currentDirectoryURL = URL(fileURLWithPath: "\(NSHomeDirectory())/Projects")
        
        do {
            try audiotee.launch()
            try server.launch()
            audioteeProcess = audiotee
            serverProcess = server
        } catch {
            NSLog("SonosTap: Failed to start pipeline: \(error)")
            return
        }
        
        // Wait for server to bind port
        var portReady = false
        for _ in 1...20 {
            usleep(250_000)
            if isPortListening(port) {
                portReady = true
                break
            }
        }
        if !portReady {
            NSLog("SonosTap: Stream server failed to bind port \(port)")
            stop()
            return
        }
        
        // Find our LAN IP (same subnet as Sonos)
        guard let lanIP = getLANIP() else {
            NSLog("SonosTap: Could not find LAN IP on same subnet as Sonos (\(sonosIP))")
            stop()
            return
        }
        NSLog("SonosTap: Streaming from \(lanIP):\(port)")
        
        // Tell Sonos to play with retry
        let streamURL = "x-rincon-mp3radio://\(lanIP):\(port)/stream.aac"
        var playing = false
        
        for attempt in 1...3 {
            sonosStop()
            usleep(500_000)
            sonosSetURI(streamURL)
            usleep(1_000_000)
            sonosPlay()
            usleep(5_000_000) // Wait for Sonos to buffer and connect
            
            let state = getSonosState()
            if state == "PLAYING" {
                NSLog("SonosTap: Sonos PLAYING on attempt \(attempt)")
                playing = true
                break
            }
            NSLog("SonosTap: Sonos state \(state), attempt \(attempt)/3")
        }
        
        if !playing {
            NSLog("SonosTap: WARNING - Sonos not confirmed PLAYING after 3 attempts")
            // Don't stop - Sonos might still be buffering
        }
        
        // Mute local speakers to prevent echo
        setSystemVolume(0)
        
        isStreaming = true
    }
    
    func stop() {
        guard isStreaming else { return }
        
        // Stop Sonos
        sonosStop()
        
        // Kill processes
        audioteeProcess?.terminate()
        serverProcess?.terminate()
        audioteeProcess = nil
        serverProcess = nil
        
        // Also kill any orphaned ffmpeg from the stream server
        let killTask = Process()
        killTask.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        killTask.arguments = ["-f", "ffmpeg.*aac.*pipe"]
        try? killTask.launch()
        
        // Restore volume
        setSystemVolume(savedVolume)
        
        isStreaming = false
    }
    
    func adjustVolume(delta: Int) {
        let current = getSonosVolume()
        let newVol = max(0, min(100, current + delta))
        setSonosVolume(newVol)
    }
    
    // MARK: - System Audio
    
    private func getCurrentVolume() -> Int {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", "output volume of (get volume settings)"]
        task.standardOutput = pipe
        try? task.launch()
        task.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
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
        _ = sonosSOAPWithResponse(service: "AVTransport", action: action, body: body)
    }
    
    private func sonosSOAPWithResponse(service: String, action: String, body: String) -> String? {
        let endpoint = service == "RenderingControl" ? "RenderingControl" : "AVTransport"
        let url = URL(string: "http://\(sonosIP):1400/MediaRenderer/\(endpoint)/Control")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"urn:schemas-upnp-org:service:\(service):1#\(action)\"", forHTTPHeaderField: "SOAPACTION")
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
        sem.wait(timeout: .now() + 5)
        return result
    }
    
    private func sonosSetURI(_ uri: String) {
        sonosSOAP(action: "SetAVTransportURI", body: """
        <u:SetAVTransportURI xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
        <InstanceID>0</InstanceID>
        <CurrentURI>\(uri)</CurrentURI>
        <CurrentURIMetaData></CurrentURIMetaData>
        </u:SetAVTransportURI>
        """)
    }
    
    private func sonosPlay() {
        sonosSOAP(action: "Play", body: """
        <u:Play xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
        <InstanceID>0</InstanceID><Speed>1</Speed>
        </u:Play>
        """)
    }
    
    private func sonosStop() {
        sonosSOAP(action: "Stop", body: """
        <u:Stop xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
        <InstanceID>0</InstanceID>
        </u:Stop>
        """)
    }
    
    private func getSonosState() -> String {
        let resp = sonosSOAPWithResponse(service: "AVTransport", action: "GetTransportInfo", body: """
        <u:GetTransportInfo xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
        <InstanceID>0</InstanceID>
        </u:GetTransportInfo>
        """)
        if let resp = resp,
           let range = resp.range(of: "(?<=<CurrentTransportState>)[A-Z_]+", options: .regularExpression) {
            return String(resp[range])
        }
        return "UNKNOWN"
    }
    
    private func getSonosVolume() -> Int {
        let resp = sonosSOAPWithResponse(service: "RenderingControl", action: "GetVolume", body: """
        <u:GetVolume xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1">
        <InstanceID>0</InstanceID><Channel>Master</Channel>
        </u:GetVolume>
        """)
        if let resp = resp,
           let range = resp.range(of: "(?<=<CurrentVolume>)\\d+", options: .regularExpression) {
            return Int(resp[range]) ?? 30
        }
        return 30
    }
    
    private func setSonosVolume(_ vol: Int) {
        _ = sonosSOAPWithResponse(service: "RenderingControl", action: "SetVolume", body: """
        <u:SetVolume xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1">
        <InstanceID>0</InstanceID><Channel>Master</Channel>
        <DesiredVolume>\(vol)</DesiredVolume>
        </u:SetVolume>
        """)
    }
    
    // MARK: - Network Helpers
    
    /// Find local IP on same subnet as the Sonos speaker
    /// Scans all interfaces, skips loopback and VPN (100.x Tailscale)
    private func getLANIP() -> String? {
        let sonosPrefix = sonosIP.components(separatedBy: ".").prefix(3).joined(separator: ".")
        
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/sbin/ifconfig")
        task.arguments = ["-a"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        try? task.launch()
        task.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        
        var candidates: [String] = []
        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("inet ") && !trimmed.contains("127.0.0.1") {
                let parts = trimmed.components(separatedBy: " ")
                if parts.count >= 2 {
                    let ip = parts[1]
                    // Best match: same subnet as Sonos
                    if ip.hasPrefix(sonosPrefix + ".") { return ip }
                    // Skip VPN/Tailscale
                    if !ip.hasPrefix("100.") {
                        candidates.append(ip)
                    }
                }
            }
        }
        // Fallback to first non-VPN IP
        return candidates.first
    }
    
    /// Check if a port is listening
    private func isPortListening(_ port: Int) -> Bool {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-i", ":\(port)", "-sTCP:LISTEN"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        try? task.launch()
        task.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return data.count > 0
    }
    
    private func killPort(_ port: Int) {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-ti", ":\(port)"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        try? task.launch()
        task.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        for pid in output.components(separatedBy: "\n").compactMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) {
            kill(Int32(pid), SIGTERM)
        }
    }
}
