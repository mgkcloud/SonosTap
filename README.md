# 🔊 SonosTap

Stream your Mac's system audio to Sonos speakers over your local network. No virtual audio devices, no AirPlay, no Sonos app required.

## How it Works

```
System Audio → Core Audio Tap → AAC encode → HTTP stream → Sonos (UPnP)
```

Uses Apple's **Core Audio Taps API** (macOS 14.2+) to capture system audio at the OS level. No BlackHole, no SoundFlower, no Loopback needed. Works with Sonos S1 and S2 speakers.

## Requirements

- **macOS 14.2+** (Sonoma or later)
- **[audiotee](https://github.com/makeusabrew/audiotee)** for system audio capture
- **ffmpeg** for AAC encoding
- **Python 3** (ships with macOS / Xcode)
- **Sonos speaker** on the same LAN

## Quick Start

```bash
# Install dependencies
brew install ffmpeg
git clone https://github.com/makeusabrew/audiotee && cd audiotee
swift build -c release

# Clone SonosTap
git clone https://github.com/mgkid/SonosTap && cd SonosTap

# Edit sonostap.sh to set your Sonos IP and audiotee path
# Then run from Terminal.app (not SSH!):
./sonostap.sh
```

## Usage

```bash
# Start streaming (mutes Mac speakers, audio only from Sonos)
./sonostap.sh start

# Stop streaming (restores Mac volume)
./sonostap.sh stop

# Check status
./sonostap.sh status

# Set Sonos volume (0-100)
./sonostap.sh vol 50
```

## Architecture

```
┌──────────────┐     ┌──────────┐     ┌────────────────┐     ┌───────┐
│   audiotee   │────>│  ffmpeg  │────>│  HTTP Server   │────>│ Sonos │
│ (Core Audio  │ PCM │ (AAC     │ AAC │ (multi-client  │ AAC │       │
│  Tap, s16le) │     │  256kbps)│     │  broadcast)    │     │       │
└──────────────┘     └──────────┘     └────────────────┘     └───────┘
     48kHz stereo                        port 8889         UPnP/SOAP
```

- **audiotee** creates a Core Audio process tap capturing all system audio as raw PCM
- **ffmpeg** encodes to AAC 256kbps ADTS
- **stream_server_aac.py** serves the stream over HTTP, handling Sonos's probe-then-connect behavior
- Sonos connects via `x-rincon-mp3radio://` protocol and pulls the AAC stream

## Configuration

Edit `sonostap.sh` to set:
- `SONOS_IP` - your Sonos speaker's IP address
- `PORT` - HTTP stream port (default: 8889)

## Important: Permissions

**Must be launched from Terminal.app** (or another GUI app with audio permissions). SSH sessions cannot access Core Audio Taps.

On first run, macOS will prompt for **Screen & Audio Recording** permission. Grant it to Terminal.app in System Settings > Privacy & Security.

## Troubleshooting

**No audio / silence?**
- Launch from Terminal.app, not SSH
- Check Terminal has Screen & Audio Recording permission
- Restart: `./sonostap.sh stop && ./sonostap.sh start`

**Echo / double audio?**
- Check you don't have AirPlay also sending to the same Sonos
- The script auto-mutes Mac speakers on start to prevent echo
- If using Proxy Audio Device, switch output to MacBook Air Speakers first

**Sonos won't connect?**
- Ensure Mac and Sonos are on the same subnet
- Check no firewall blocking the stream port
- Verify Sonos IP: `./sonostap.sh status`

**Latency?**
- Expect 2-3 seconds (inherent to HTTP streaming + Sonos buffering)
- Not suitable for video sync; great for music/podcasts/background audio

## Menu Bar App (experimental)

The `MenuBar/` and `SonosTapApp/` directories contain a SwiftUI menu bar app that wraps the CLI pipeline with start/stop toggle and volume control. Build with:

```bash
cd MenuBar && swift build -c release
```

## Credits

- [audiotee](https://github.com/makeusabrew/audiotee) by Nick Sherlock for Core Audio tap capture
- Apple Core Audio Taps API

## License

MIT
