# SonosTap Menu Bar App

## What It Does
A macOS menu bar app that streams system audio to a Sonos speaker with one click.

## Behavior

### Menu Bar Icon
- Speaker icon (🔊) when streaming is active
- Speaker-off icon (🔇) when inactive
- Click toggles streaming on/off

### When Activated (Click to turn ON):
1. Start `audiotee` process (capture system audio as PCM)
2. Pipe through the AAC stream server (port 8889)
3. Send UPnP SOAP commands to Sonos to play the stream
4. Mute the Mac local speakers (set system volume to 0, or use a virtual silent output)
5. Show green/active icon in menu bar

### When Deactivated (Click to turn OFF):
1. Stop Sonos playback (UPnP Stop command)
2. Kill audiotee + stream server processes
3. Restore Mac local speakers (restore previous volume)
4. Show grey/inactive icon in menu bar

### Menu (right-click or long-press):
- "Streaming to: Living Room" (status)
- "Volume: [slider]" (Sonos volume via UPnP)
- Separator
- "Sonos IP: 10.10.0.76" (editable in preferences)
- "Port: 8889"
- "Codec: AAC 256k"
- Separator
- "Quit SonosTap"

## Technical Details

### Audio Capture
- Use `audiotee` binary at `~/Projects/audiotee/.build/arm64-apple-macosx/release/audiotee`
- Args: `--stereo --sample-rate 48000`
- Outputs raw PCM s16le to stdout

### Stream Server
- Embedded Python subprocess running stream_server_aac.py
- Or better: rewrite the server in Swift inline (no Python dependency)
- Port 8889, AAC 256k ADTS via ffmpeg

### Sonos Control
- UPnP SOAP to 10.10.0.76:1400
- SetAVTransportURI with `x-rincon-mp3radio://{localIP}:8889/stream.aac`
- Play/Stop commands
- GetVolume/SetVolume for the slider

### Muting Local Audio
- Save current output device + volume with `SwitchAudioSource` 
- On activate: set volume to 0 (keep output device so audiotee still captures)
- On deactivate: restore volume
- Note: Do NOT switch output device, that would stop audiotee from capturing

### Auto-detect LAN IP
- Same logic as sonostap CLI: enumerate interfaces, prefer same subnet as Sonos

### Build
- Swift, SwiftUI for menu bar
- No Xcode project needed, use swift build with Package.swift
- Target: macOS 14.2+ (for Core Audio taps used by audiotee)

### Key Files
- audiotee binary: ~/Projects/audiotee/.build/arm64-apple-macosx/release/audiotee
- ffmpeg: /opt/homebrew/bin/ffmpeg
- SwitchAudioSource: /opt/homebrew/bin/SwitchAudioSource

