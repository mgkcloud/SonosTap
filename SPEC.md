# SonosTap - macOS Menu Bar Audio Streaming App

## What It Does
A native macOS menu bar app that captures system audio using Core Audio Taps (macOS 14.4+) and streams it to a Sonos speaker on the local network via UPnP/HTTP. One click to enable, one click to disable and restore normal audio.

## Architecture

### Core Audio Tap (macOS 14.4+)
Use `CATapDescription` + `AudioHardwareCreateProcessTap` to tap system audio WITHOUT needing virtual audio devices (no BlackHole, no Loopback). This is Apple's official API for capturing audio from apps.

Key reference: https://github.com/insidegui/AudioCap by @insidegui

The flow:
1. Get the default system output device's AudioObjectID
2. Create a CATapDescription for ALL system audio (stereo mixdown)  
3. Create an aggregate device with the tap attached
4. Set up an AudioDeviceIOProc callback to receive PCM audio buffers
5. Encode to MP3 in real-time and serve via HTTP
6. Tell Sonos to play from the HTTP stream

### Menu Bar UI (SwiftUI)
- Menu bar icon: speaker icon (changes when streaming)
- Click shows popover with:
  - "Stream to Sonos" toggle button
  - Discovered Sonos speakers list (auto-discovered via SSDP/UPnP)
  - Volume slider (optional)
  - Status text
- When enabled: creates the audio tap, starts HTTP server, tells Sonos to play
- When disabled: stops Sonos, tears down tap, everything back to normal

### Sonos Discovery & Control
- SSDP multicast discovery (239.255.255.250:1900) for Sonos speakers
- UPnP AVTransport control:
  - SetAVTransportURI → point to our HTTP MP3 stream
  - Play / Stop / SetVolume
- S1 (Play:1) speakers use standard UPnP, NOT the new Sonos S2 API

### HTTP Audio Server
- Embedded HTTP server on a random high port
- Serves MP3 stream (Icecast-compatible headers)
- Single client (the Sonos speaker)
- Uses lame/AudioToolbox for MP3 encoding, or raw PCM → WAV if simpler

## File Structure
```
SonosTap/
├── Package.swift               # Swift Package Manager
├── Sources/
│   └── SonosTap/
│       ├── App.swift           # @main, MenuBarExtra
│       ├── AudioTap.swift      # CATapDescription, aggregate device, PCM capture
│       ├── AudioEncoder.swift  # PCM → MP3 encoding (AudioToolbox AAC or raw WAV)
│       ├── StreamServer.swift  # HTTP server serving audio stream
│       ├── SonosDiscovery.swift # SSDP discovery of Sonos speakers
│       ├── SonosControl.swift  # UPnP AVTransport control
│       ├── MenuBarView.swift   # SwiftUI popover UI
│       └── CoreAudioUtils.swift # From AudioCap reference
```

## Requirements
- macOS 14.4+ (for CATapDescription API)
- Swift 5.9+
- No external dependencies (pure Apple frameworks)
- Must work as a command-line tool first (for testing), then menu bar app

## Phase 1: CLI Proof of Concept
Build a command-line tool first that:
1. Creates a Core Audio Tap for system audio
2. Encodes to MP3/WAV 
3. Serves via HTTP
4. Sends UPnP commands to Sonos at 10.10.0.76 (known IP)
5. Audio plays through Sonos

## Phase 2: Menu Bar App
Wrap in SwiftUI MenuBarExtra with discovery, toggle, etc.

## Key Implementation Notes

### The AudioCap Pattern (from insidegui/AudioCap)
```swift
// 1. Get system output device
let systemOutputID = try AudioDeviceID.readDefaultSystemOutputDevice()
let outputUID = try systemOutputID.readDeviceUID()

// 2. Create tap for ALL processes (system audio)
// For system-wide: use all audio process object IDs
let processIDs = try AudioObjectID.readProcessList()
let tapDescription = CATapDescription(stereoMixdownOfProcesses: processIDs)
tapDescription.uuid = UUID()
tapDescription.muteBehavior = .unmuted  // Don't mute local audio!

// 3. Create process tap
var tapID: AudioObjectID = .unknown
AudioHardwareCreateProcessTap(tapDescription, &tapID)

// 4. Create aggregate device with tap
let description: [String: Any] = [
    kAudioAggregateDeviceNameKey: "SonosTap",
    kAudioAggregateDeviceUIDKey: UUID().uuidString,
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
AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateDeviceID)

// 5. Read tap format
let format = try tapID.readAudioTapStreamBasicDescription()

// 6. Set up IO proc to receive audio
AudioDeviceCreateIOProcIDWithBlock(&deviceProcID, aggregateDeviceID, queue) { 
    inNow, inInputData, inInputTime, outOutputData, inOutputTime in
    // inInputData contains the captured audio buffers
    // Encode and send to HTTP stream
}
AudioDeviceStart(aggregateDeviceID, deviceProcID)
```

### Sonos S1 UPnP Control
```bash
# SetAVTransportURI
curl -X POST http://SONOS_IP:1400/MediaRenderer/AVTransport/Control \
  -H 'Content-Type: text/xml; charset="utf-8"' \
  -H 'SOAPACTION: "urn:schemas-upnp-org:service:AVTransport:1#SetAVTransportURI"' \
  -d '<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:SetAVTransportURI xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><InstanceID>0</InstanceID><CurrentURI>http://MAC_IP:PORT/stream.mp3</CurrentURI><CurrentURIMetaData></CurrentURIMetaData></u:SetAVTransportURI></s:Body></s:Envelope>'

# Play
curl -X POST http://SONOS_IP:1400/MediaRenderer/AVTransport/Control \
  -H 'SOAPACTION: "urn:schemas-upnp-org:service:AVTransport:1#Play"' \
  -d '...Play action...'
```

### Permission
The app needs "Audio Recording" permission (NSAudioCaptureUsageDescription in Info.plist).
On first run, macOS will prompt the user to allow it.

## Sonos Speaker Details
- IP: 10.10.0.76 (already known, discovered earlier)
- Port: 1400 (standard Sonos UPnP)
- Type: Sonos Play:1 (S1)
- Mac's IP on same network: 10.10.0.153

## CRITICAL: Audio Format
Sonos S1 speakers support:
- MP3 (preferred - low latency, well supported)
- WAV/PCM (higher bandwidth but simpler)
- AAC (good but more complex)
- FLAC (overkill for streaming)

Use WAV/PCM for simplicity in Phase 1, then optimize to MP3 if needed.
