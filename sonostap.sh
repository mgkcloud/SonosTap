#!/bin/bash
# SonosTap - Stream Mac audio to Sonos S1
# MUST run from GUI session (Terminal.app), not SSH
# CoreAudio Taps require GUI context

SONOS_IP="10.10.0.76"
GILGAMESH_IP="10.10.0.21"
PORT=8889

# Kill any existing pipeline
pkill -9 -f "audiotee.*stereo" 2>/dev/null
pkill -9 -f "stream_server_aac" 2>/dev/null
pkill -9 -f "ffmpeg.*aac.*adts" 2>/dev/null
sleep 1

echo "🔊 Starting SonosTap..."

# Start pipeline: audiotee → stream_server (has internal ffmpeg)
~/Projects/audiotee/.build/arm64-apple-macosx/release/audiotee --stereo --sample-rate 48000 2>/dev/null | \
  python3 ~/Projects/SonosTap/stream_server_aac.py &
PIPELINE_PID=$!
sleep 2

# Check it started
if ! kill -0 $PIPELINE_PID 2>/dev/null; then
    echo "❌ Pipeline failed to start"
    exit 1
fi

# Wait for server to be ready
for i in {1..10}; do
    if lsof -i :$PORT -sTCP:LISTEN >/dev/null 2>&1; then break; fi
    sleep 0.5
done

# Tell Sonos to connect
echo "📡 Connecting Sonos..."

# Stop existing playback
curl -s -X POST \
  -H "Content-Type: text/xml; charset=utf-8" \
  -H "SOAPACTION: \"urn:schemas-upnp-org:service:AVTransport:1#Stop\"" \
  -d "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><u:Stop xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\"><InstanceID>0</InstanceID></u:Stop></s:Body></s:Envelope>" \
  http://$SONOS_IP:1400/MediaRenderer/AVTransport/Control > /dev/null
sleep 1

# Set stream URI
curl -s -X POST \
  -H "Content-Type: text/xml; charset=utf-8" \
  -H "SOAPACTION: \"urn:schemas-upnp-org:service:AVTransport:1#SetAVTransportURI\"" \
  -d "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><u:SetAVTransportURI xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\"><InstanceID>0</InstanceID><CurrentURI>x-rincon-mp3radio://$GILGAMESH_IP:$PORT/stream.aac</CurrentURI><CurrentURIMetaData></CurrentURIMetaData></u:SetAVTransportURI></s:Body></s:Envelope>" \
  http://$SONOS_IP:1400/MediaRenderer/AVTransport/Control > /dev/null
sleep 1

# Play
curl -s -X POST \
  -H "Content-Type: text/xml; charset=utf-8" \
  -H "SOAPACTION: \"urn:schemas-upnp-org:service:AVTransport:1#Play\"" \
  -d "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><u:Play xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\"><InstanceID>0</InstanceID><Speed>1</Speed></u:Play></s:Body></s:Envelope>" \
  http://$SONOS_IP:1400/MediaRenderer/AVTransport/Control > /dev/null

# Wait for playback
sleep 5
STATE=$(curl -s -m 3 -X POST \
  -H "Content-Type: text/xml; charset=utf-8" \
  -H "SOAPACTION: \"urn:schemas-upnp-org:service:AVTransport:1#GetTransportInfo\"" \
  -d "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><u:GetTransportInfo xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\"><InstanceID>0</InstanceID></u:GetTransportInfo></s:Body></s:Envelope>" \
  http://$SONOS_IP:1400/MediaRenderer/AVTransport/Control | grep -o "PLAYING\|STOPPED\|TRANSITIONING")

if [ "$STATE" = "PLAYING" ]; then
    echo "✅ SonosTap streaming! PID: $PIPELINE_PID"
    echo "   Stop with: pkill -f audiotee && pkill -f stream_server_aac"
else
    echo "⚠️  Sonos state: $STATE (may need a moment to buffer)"
fi

wait $PIPELINE_PID
