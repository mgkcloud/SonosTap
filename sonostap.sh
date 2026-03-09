#!/bin/bash
# SonosTap - Stream Mac audio to Sonos S1
# MUST run from GUI session (Terminal.app), not SSH
# CoreAudio Taps require GUI context

SONOS_IP="10.10.0.76"
PORT=8889
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
VOL_FILE="/tmp/sonostap_saved_vol"

get_lan_ip() {
    ifconfig | grep "inet 10\." | head -1 | awk '{print $2}'
}

sonos_cmd() {
    local action="$1" body="$2"
    curl -s -m 5 -X POST \
      -H "Content-Type: text/xml; charset=utf-8" \
      -H "SOAPACTION: \"urn:schemas-upnp-org:service:AVTransport:1#${action}\"" \
      -d "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>${body}</s:Body></s:Envelope>" \
      "http://$SONOS_IP:1400/MediaRenderer/AVTransport/Control"
}

sonos_render() {
    local action="$1" body="$2"
    curl -s -m 5 -X POST \
      -H "Content-Type: text/xml; charset=utf-8" \
      -H "SOAPACTION: \"urn:schemas-upnp-org:service:RenderingControl:1#${action}\"" \
      -d "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>${body}</s:Body></s:Envelope>" \
      "http://$SONOS_IP:1400/MediaRenderer/RenderingControl/Control"
}

get_sonos_volume() {
    sonos_render "GetVolume" '<u:GetVolume xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1"><InstanceID>0</InstanceID><Channel>Master</Channel></u:GetVolume>' | grep -o '<CurrentVolume>[0-9]*' | grep -o '[0-9]*'
}

set_sonos_volume() {
    sonos_render "SetVolume" "<u:SetVolume xmlns:u=\"urn:schemas-upnp-org:service:RenderingControl:1\"><InstanceID>0</InstanceID><Channel>Master</Channel><DesiredVolume>$1</DesiredVolume></u:SetVolume>" > /dev/null
}

get_sonos_state() {
    sonos_cmd "GetTransportInfo" '<u:GetTransportInfo xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><InstanceID>0</InstanceID></u:GetTransportInfo>' | grep -o "PLAYING\|STOPPED\|TRANSITIONING"
}

cmd_start() {
    # Kill any existing pipeline
    pkill -9 -f "audiotee.*stereo" 2>/dev/null
    pkill -9 -f "stream_server_aac" 2>/dev/null
    pkill -9 -f "ffmpeg.*aac.*adts" 2>/dev/null
    sleep 1

    echo "🔊 Starting SonosTap..."

    # Save current Mac volume, then mute
    osascript -e "output volume of (get volume settings)" > "$VOL_FILE"
    osascript -e "set volume output volume 0"

    # Start pipeline: audiotee → stream_server (has internal ffmpeg)
    "$HOME/Projects/audiotee/.build/arm64-apple-macosx/release/audiotee" \
        --stereo --sample-rate 48000 2>/dev/null | \
        python3 "$SCRIPT_DIR/stream_server_aac.py" &
    PIPELINE_PID=$!
    sleep 2

    if ! kill -0 $PIPELINE_PID 2>/dev/null; then
        echo "❌ Pipeline failed to start. Restoring volume."
        [ -f "$VOL_FILE" ] && osascript -e "set volume output volume $(cat "$VOL_FILE")"
        exit 1
    fi

    # Wait for server to listen
    for i in {1..10}; do
        lsof -i :$PORT -sTCP:LISTEN >/dev/null 2>&1 && break
        sleep 0.5
    done

    LAN_IP=$(get_lan_ip)
    echo "📡 Connecting Sonos (${LAN_IP}:${PORT})..."

    # Stop → Set URI → Play
    sonos_cmd "Stop" '<u:Stop xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><InstanceID>0</InstanceID></u:Stop>' > /dev/null
    sleep 1

    sonos_cmd "SetAVTransportURI" "<u:SetAVTransportURI xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\"><InstanceID>0</InstanceID><CurrentURI>x-rincon-mp3radio://${LAN_IP}:${PORT}/stream.aac</CurrentURI><CurrentURIMetaData></CurrentURIMetaData></u:SetAVTransportURI>" > /dev/null
    sleep 1

    sonos_cmd "Play" '<u:Play xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><InstanceID>0</InstanceID><Speed>1</Speed></u:Play>' > /dev/null

    # Wait for playback
    for i in {1..10}; do
        STATE=$(get_sonos_state)
        [ "$STATE" = "PLAYING" ] && break
        sleep 1
    done

    if [ "$STATE" = "PLAYING" ]; then
        SVOL=$(get_sonos_volume)
        echo "✅ SonosTap streaming! Sonos volume: ${SVOL}%"
        echo "   Stop:   $(basename "$0") stop"
        echo "   Status: $(basename "$0") status"
        echo "   Vol:    $(basename "$0") vol <0-100>"
    else
        echo "⚠️  Sonos state: $STATE (may need a moment to buffer)"
    fi

    wait $PIPELINE_PID
}

cmd_stop() {
    echo "🛑 Stopping SonosTap..."
    sonos_cmd "Stop" '<u:Stop xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><InstanceID>0</InstanceID></u:Stop>' > /dev/null
    pkill -f "audiotee.*stereo" 2>/dev/null
    pkill -f "stream_server_aac" 2>/dev/null
    pkill -f "ffmpeg.*aac.*adts" 2>/dev/null

    # Restore Mac volume
    if [ -f "$VOL_FILE" ]; then
        osascript -e "set volume output volume $(cat "$VOL_FILE")"
        rm -f "$VOL_FILE"
        echo "🔈 Mac volume restored"
    fi
    echo "Done."
}

cmd_status() {
    STATE=$(get_sonos_state)
    SVOL=$(get_sonos_volume)
    PROCS=$(pgrep -f "audiotee.*stereo" 2>/dev/null | wc -l | tr -d ' ')
    echo "Sonos: $STATE | Volume: ${SVOL}% | Pipeline: ${PROCS} process(es)"
}

cmd_vol() {
    if [ -z "$1" ]; then
        echo "Sonos volume: $(get_sonos_volume)%"
    else
        set_sonos_volume "$1"
        echo "Sonos volume → ${1}%"
    fi
}

case "${1:-start}" in
    start)  cmd_start ;;
    stop)   cmd_stop ;;
    status) cmd_status ;;
    vol)    cmd_vol "$2" ;;
    *)      echo "Usage: $(basename "$0") [start|stop|status|vol <0-100>]" ;;
esac
