# 🔊 SonosTap

Stream your Mac's system audio to Sonos speakers. No virtual audio devices needed.

## How it Works

```
System Audio → Core Audio Tap → audiotee → ffmpeg (MP3) → HTTP Stream → Sonos
```

SonosTap uses Apple's Core Audio Taps API (macOS 14.2+) to capture system audio
at the OS level. No BlackHole, no SoundFlower, no Loopback. Your local speakers
keep working normally (unmuted tap).

## Requirements

- **macOS 14.2+** (Sonoma or later)
- **audiotee** — system audio capture via Core Audio Taps
- **ffmpeg** — MP3 encoding
- **Python 3.9+** — already on macOS
- **Sonos speaker** on the same network

## Install

```bash
# 1. Install audiotee
git clone https://github.com/makeusabrew/audiotee
cd audiotee && swift build -c release
sudo cp .build/arm64-apple-macosx/release/audiotee /usr/local/bin/

# 2. Install ffmpeg
brew install ffmpeg

# 3. Install sonostap
cp sonostap /usr/local/bin/
chmod +x /usr/local/bin/sonostap
```

## Usage

```bash
# Start streaming (auto-discovers Sonos)
sonostap start

# Stream to a specific speaker
sonostap start --sonos 10.10.0.76

# Check status
sonostap status

# Stop streaming
sonostap stop

# Find speakers on your network
sonostap discover
```

## Options

| Flag | Default | Description |
|------|---------|-------------|
| `--sonos IP` | auto-discover | Target Sonos speaker IP |
| `--port PORT` | 8889 | HTTP stream port |
| `--bitrate RATE` | 192k | MP3 bitrate (128k, 192k, 320k) |

## Important: Permissions

**Must be launched from Terminal.app** (or another app with Screen & Audio Recording
permission). SSH sessions will capture silence because they don't have TCC permissions.

On first run, macOS will prompt for "Screen & Audio Recording" permission. Grant it.

If running headlessly, pre-grant permission in System Settings > Privacy & Security >
Screen & Audio Recording.

## Architecture

```
┌──────────────┐     ┌──────────┐     ┌────────────────┐     ┌───────┐
│   audiotee   │────>│  ffmpeg  │────>│  HTTP Server   │────>│ Sonos │
│ (Core Audio  │ PCM │ (MP3     │ MP3 │ (multi-client  │ MP3 │       │
│  Tap, s16le) │     │  encode) │     │  broadcast)    │     │       │
└──────────────┘     └──────────┘     └────────────────┘     └───────┘
     48kHz stereo         192kbps        port 8889         UPnP/SOAP
```

The Sonos connects via `x-rincon-mp3radio://` protocol and pulls the MP3 stream.
The server handles Sonos's probe-then-connect behavior (multiple HTTP connections).

## Troubleshooting

**Silence on Sonos?**
- Make sure you launched from Terminal.app, not SSH
- Check Terminal has Screen & Audio Recording permission
- Try: `sonostap stop && sonostap start`

**Sonos won't connect?**
- Ensure Mac and Sonos are on the same subnet
- Check no firewall blocking port 8889
- Try: `sonostap discover` to verify speaker is reachable

**Audio quality issues?**
- Increase bitrate: `sonostap start --bitrate 320k`
- There's ~2-3 second latency (inherent to HTTP streaming)

## Credits

- [audiotee](https://github.com/makeusabrew/audiotee) by Nick Sherlock
- [AudioCap](https://github.com/insidegui/AudioCap) for reference implementation
- Apple Core Audio Taps API documentation
