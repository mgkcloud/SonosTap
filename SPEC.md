# SonosTap — macOS Menu Bar App

A menu bar app that streams all Mac system audio to a Sonos speaker with one click.

## Architecture

### Core Audio Capture (sonostap_pcm)
Already built and working at `./sonostap_pcm`. Captures ALL system audio via Core Audio Taps (CATapDescription), outputs raw PCM s16le 48kHz stereo to stdout. muteBehavior = .unmuted (local speakers still work).

### Stream Server (stream_server.py)  
Already built and working at `./stream_server.py`. Reads PCM stdin, encodes to MP3 via ffmpeg subprocess, serves HTTP on port 8889 to multiple clients.

### Menu Bar App (NEW — build this)
A SwiftUI menu bar app (no dock icon) with:

1. **Menu bar icon**: Speaker icon (speaker.wave.2) when streaming, speaker.slash when off
2. **Click toggles streaming on/off**
3. **On enable**: 
   - Detect local LAN IP automatically (not hardcoded!)
   - Launch sonostap_pcm piped to stream_server.py as child processes
   - Wait 3 seconds for server to start
   - Send UPnP SOAP to Sonos at 10.10.0.76:1400 to SetAVTransportURI + Play
   - URI: x-rincon-mp3radio://<LOCAL_IP>:8889/stream
4. **On disable**:
   - Send UPnP SOAP Stop to Sonos
   - Kill child processes (sonostap_pcm, stream_server.py, ffmpeg)
5. **Right-click menu** (or long-press):
   - "Streaming to Sonos ✓" / "Stopped" status
   - "Quit SonosTap"

### Key Files (already working, bundle with the app)
- `sonostap_pcm` — compiled binary, captures system audio
- `stream_server.py` — Python HTTP streaming server  
- Both in the same directory as the app or in Resources/

### Build
SwiftUI app, compile with:
```
swiftc -framework SwiftUI -framework AppKit -framework Foundation SonosTapApp.swift -o SonosTapApp
```

Or as an Xcode-free .app bundle.

### Sonos UPnP Commands

SetAVTransportURI:
```xml
POST http://10.10.0.76:1400/MediaRenderer/AVTransport/Control
SOAPACTION: "urn:schemas-upnp-org:service:AVTransport:1#SetAVTransportURI"

<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
<s:Body><u:SetAVTransportURI xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
<InstanceID>0</InstanceID>
<CurrentURI>x-rincon-mp3radio://<IP>:8889/stream</CurrentURI>
<CurrentURIMetaData></CurrentURIMetaData>
</u:SetAVTransportURI></s:Body></s:Envelope>
```

Play:
```xml
SOAPACTION: "urn:schemas-upnp-org:service:AVTransport:1#Play"
<u:Play xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
<InstanceID>0</InstanceID><Speed>1</Speed></u:Play>
```

Stop:
```xml
SOAPACTION: "urn:schemas-upnp-org:service:AVTransport:1#Stop"
<u:Stop xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
<InstanceID>0</InstanceID></u:Stop>
```

### Requirements
- No Xcode project needed, single Swift file
- No hardcoded IPs except Sonos (10.10.0.76)
- Auto-detect Mac LAN IP
- Bundle helper binaries (sonostap_pcm + stream_server.py) or expect them in same directory
- Python3 and ffmpeg expected at /opt/homebrew/bin/
