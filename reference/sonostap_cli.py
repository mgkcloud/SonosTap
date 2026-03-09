#!/usr/bin/env python3
"""
SonosTap — Stream your Mac's system audio to Sonos speakers.

Uses audiotee (Core Audio Taps) to capture system audio without
virtual audio devices, streams lossless audio
to any Sonos speaker on the network via UPnP.

Requirements:
  - macOS 14.2+ (Sonoma)
  - audiotee binary (brew install or build from source)
  - ffmpeg (only needed for --lossy mode)
  - Terminal.app must have Screen & Audio Recording permission

Usage:
  sonostap start [--sonos IP] [--port PORT] [--lossy] [--bitrate RATE]
  sonostap stop
  sonostap status
  sonostap discover

Examples:
  sonostap start                    # Auto-discover Sonos, start streaming
  sonostap start --sonos 10.10.0.76 # Stream to specific speaker
  sonostap stop                     # Stop streaming, restore Sonos
"""

import argparse
import json
import os
import signal
import socket
import struct
import subprocess
import sys
import textwrap
import threading
import time
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

VERSION = "1.1.0"
PID_FILE = Path.home() / ".sonostap.pid"
STATE_FILE = Path.home() / ".sonostap.json"
DEFAULT_PORT = 8889
DEFAULT_BITRATE = "192k"
DEFAULT_SAMPLE_RATE = 48000

# ─── Colors ───────────────────────────────────────────────────

class C:
    BOLD = "\033[1m"
    DIM = "\033[2m"
    GREEN = "\033[32m"
    YELLOW = "\033[33m"
    RED = "\033[31m"
    CYAN = "\033[36m"
    RESET = "\033[0m"

def info(msg): print(f"  {C.GREEN}✓{C.RESET} {msg}")
def warn(msg): print(f"  {C.YELLOW}⚠{C.RESET} {msg}")
def err(msg):  print(f"  {C.RED}✗{C.RESET} {msg}")
def dim(msg):  return f"{C.DIM}{msg}{C.RESET}"

# ─── Network Helpers ──────────────────────────────────────────

def get_lan_ip():
    """Get this machine's LAN IP address."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("10.255.255.255", 1))
        return s.getsockname()[0]
    except Exception:
        return "127.0.0.1"
    finally:
        s.close()

def discover_sonos(timeout=3):
    """Discover Sonos speakers via SSDP/UPnP."""
    msg = (
        "M-SEARCH * HTTP/1.1\r\n"
        "HOST: 239.255.255.250:1900\r\n"
        'MAN: "ssdp:discover"\r\n'
        "MX: 2\r\n"
        "ST: urn:schemas-upnp-org:device:ZonePlayer:1\r\n"
        "\r\n"
    )
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.settimeout(timeout)
    sock.sendto(msg.encode(), ("239.255.255.250", 1900))

    speakers = {}
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            data, addr = sock.recvfrom(4096)
            ip = addr[0]
            if ip not in speakers:
                name = get_sonos_name(ip)
                speakers[ip] = name
        except socket.timeout:
            break
    sock.close()
    return speakers

def get_sonos_name(ip):
    """Get the friendly name of a Sonos speaker."""
    try:
        url = f"http://{ip}:1400/xml/device_description.xml"
        req = urllib.request.Request(url, headers={"User-Agent": "SonosTap"})
        with urllib.request.urlopen(req, timeout=2) as resp:
            tree = ET.fromstring(resp.read())
            ns = {"d": "urn:schemas-upnp-org:device-1-0"}
            name = tree.find(".//d:roomName", ns)
            if name is not None and name.text:
                return name.text
            name = tree.find(".//d:friendlyName", ns)
            return name.text if name is not None else ip
    except Exception:
        return ip

def sonos_soap(ip, action, body_xml):
    """Send a UPnP SOAP command to a Sonos speaker."""
    url = f"http://{ip}:1400/MediaRenderer/AVTransport/Control"
    envelope = (
        '<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
        f"<s:Body>{body_xml}</s:Body>"
        "</s:Envelope>"
    )
    req = urllib.request.Request(
        url,
        data=envelope.encode(),
        headers={
            "Content-Type": 'text/xml; charset="utf-8"',
            "SOAPACTION": f'"urn:schemas-upnp-org:service:AVTransport:1#{action}"',
        },
    )
    with urllib.request.urlopen(req, timeout=5) as resp:
        return resp.read().decode()

def sonos_set_stream(ip, stream_url):
    """Tell a Sonos to play an HTTP audio stream."""
    body = (
        '<u:SetAVTransportURI xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">'
        "<InstanceID>0</InstanceID>"
        f"<CurrentURI>{stream_url}</CurrentURI>"
        "<CurrentURIMetaData></CurrentURIMetaData>"
        "</u:SetAVTransportURI>"
    )
    sonos_soap(ip, "SetAVTransportURI", body)

def sonos_play(ip):
    body = (
        '<u:Play xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">'
        "<InstanceID>0</InstanceID><Speed>1</Speed>"
        "</u:Play>"
    )
    sonos_soap(ip, "Play", body)

def sonos_stop(ip):
    body = (
        '<u:Stop xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">'
        "<InstanceID>0</InstanceID>"
        "</u:Stop>"
    )
    try:
        sonos_soap(ip, "Stop", body)
    except Exception:
        pass

def sonos_get_state(ip):
    body = (
        '<u:GetTransportInfo xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">'
        "<InstanceID>0</InstanceID>"
        "</u:GetTransportInfo>"
    )
    try:
        resp = sonos_soap(ip, "GetTransportInfo", body)
        if "PLAYING" in resp:
            return "PLAYING"
        elif "TRANSITIONING" in resp:
            return "TRANSITIONING"
        elif "PAUSED" in resp:
            return "PAUSED"
        return "STOPPED"
    except Exception:
        return "UNREACHABLE"

def sonos_set_volume(ip, volume):
    """Set Sonos volume (0-100)."""
    url = f"http://{ip}:1400/MediaRenderer/RenderingControl/Control"
    body = (
        '<u:SetVolume xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1">'
        "<InstanceID>0</InstanceID>"
        "<Channel>Master</Channel>"
        f"<DesiredVolume>{volume}</DesiredVolume>"
        "</u:SetVolume>"
    )
    envelope = (
        '<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
        f"<s:Body>{body}</s:Body>"
        "</s:Envelope>"
    )
    req = urllib.request.Request(
        url,
        data=envelope.encode(),
        headers={
            "Content-Type": 'text/xml; charset="utf-8"',
            "SOAPACTION": '"urn:schemas-upnp-org:service:RenderingControl:1#SetVolume"',
        },
    )
    urllib.request.urlopen(req, timeout=5)

# ─── Stream Server ────────────────────────────────────────────

class StreamServer:
    """MP3 streaming server: reads PCM from audiotee via stdin, encodes with
    ffmpeg, broadcasts to HTTP clients (Sonos speakers)."""

    def __init__(self, port, sample_rate, channels, bitrate, stdin_pipe):
        self.port = port
        self.sample_rate = sample_rate
        self.channels = channels
        self.bitrate = bitrate
        self.stdin_pipe = stdin_pipe
        self.clients = []
        self.lock = threading.Lock()
        self.running = True

    def start_encoder(self):
        self.ffmpeg = subprocess.Popen(
            [
                "ffmpeg", "-f", "s16le",
                "-ar", str(self.sample_rate),
                "-ac", str(self.channels),
                "-i", "pipe:0",
                "-codec:a", "libmp3lame",
                "-b:a", self.bitrate,
                "-f", "mp3", "pipe:1",
            ],
            stdin=self.stdin_pipe,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )

    def broadcast_loop(self):
        while self.running:
            chunk = self.ffmpeg.stdout.read(4096)
            if not chunk:
                break
            with self.lock:
                dead = []
                for i, client in enumerate(self.clients):
                    try:
                        client.sendall(chunk)
                    except Exception:
                        dead.append(i)
                for i in reversed(dead):
                    try:
                        self.clients[i].close()
                    except Exception:
                        pass
                    self.clients.pop(i)

    def handle_client(self, conn, addr):
        try:
            conn.recv(4096)  # Read HTTP request
            response = (
                "HTTP/1.1 200 OK\r\n"
                "Content-Type: audio/mpeg\r\n"
                "Connection: close\r\n"
                "Cache-Control: no-cache, no-store\r\n"
                "icy-name: SonosTap\r\n"
                "\r\n"
            )
            conn.sendall(response.encode())
            with self.lock:
                self.clients.append(conn)
        except Exception:
            try:
                conn.close()
            except Exception:
                pass

    def serve(self):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.settimeout(1)
        self.sock.bind(("0.0.0.0", self.port))
        self.sock.listen(5)
        while self.running:
            try:
                conn, addr = self.sock.accept()
                threading.Thread(target=self.handle_client, args=(conn, addr), daemon=True).start()
            except socket.timeout:
                continue

    def stop(self):
        self.running = False
        try:
            self.ffmpeg.terminate()
        except Exception:
            pass
        try:
            self.sock.close()
        except Exception:
            pass
        with self.lock:
            for c in self.clients:
                try:
                    c.close()
                except Exception:
                    pass
            self.clients.clear()

    def run(self):
        self.start_encoder()
        threading.Thread(target=self.broadcast_loop, daemon=True).start()
        self.serve()


class LosslessStreamServer:
    """Lossless WAV streaming server: reads PCM from audiotee via stdin,
    wraps in WAV headers, broadcasts to HTTP clients. No ffmpeg needed."""

    def __init__(self, port, sample_rate, channels, stdin_pipe):
        self.port = port
        self.sample_rate = sample_rate
        self.channels = channels
        self.stdin_pipe = stdin_pipe
        self.clients = []
        self.lock = threading.Lock()
        self.running = True
        self.bits_per_sample = 16
        self.byte_rate = sample_rate * channels * 2
        self.block_align = channels * 2

    def wav_header(self):
        """Generate WAV header for streaming (max length)."""
        data_size = 0x7FFFFFFF
        header = struct.pack('<4sI4s', b'RIFF', data_size + 36, b'WAVE')
        header += struct.pack('<4sIHHIIHH', b'fmt ', 16,
                             1, self.channels, self.sample_rate,
                             self.byte_rate, self.block_align,
                             self.bits_per_sample)
        header += struct.pack('<4sI', b'data', data_size)
        return header

    def broadcast_loop(self):
        while self.running:
            chunk = self.stdin_pipe.read(4096)
            if not chunk:
                break
            with self.lock:
                dead = []
                for i, client in enumerate(self.clients):
                    try:
                        client.sendall(chunk)
                    except Exception:
                        dead.append(i)
                for i in reversed(dead):
                    try:
                        self.clients[i].close()
                    except Exception:
                        pass
                    self.clients.pop(i)

    def handle_client(self, conn, addr):
        try:
            conn.recv(4096)
            response = (
                "HTTP/1.1 200 OK\r\n"
                "Content-Type: audio/wav\r\n"
                "Connection: close\r\n"
                "Cache-Control: no-cache, no-store\r\n"
                "Accept-Ranges: none\r\n"
                "\r\n"
            )
            conn.sendall(response.encode())
            conn.sendall(self.wav_header())
            with self.lock:
                self.clients.append(conn)
        except Exception:
            try:
                conn.close()
            except Exception:
                pass

    def serve(self):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.settimeout(1)
        self.sock.bind(("0.0.0.0", self.port))
        self.sock.listen(5)
        while self.running:
            try:
                conn, addr = self.sock.accept()
                threading.Thread(target=self.handle_client, args=(conn, addr), daemon=True).start()
            except socket.timeout:
                continue

    def stop(self):
        self.running = False
        try:
            self.sock.close()
        except Exception:
            pass
        with self.lock:
            for c in self.clients:
                try:
                    c.close()
                except Exception:
                    pass
            self.clients.clear()

    def run(self):
        threading.Thread(target=self.broadcast_loop, daemon=True).start()
        self.serve()

# ─── Process Management ───────────────────────────────────────

def find_audiotee():
    """Find the audiotee binary."""
    candidates = [
        Path.home() / "Projects" / "audiotee" / ".build" / "arm64-apple-macosx" / "release" / "audiotee",
        Path("/usr/local/bin/audiotee"),
        Path("/opt/homebrew/bin/audiotee"),
    ]
    for p in candidates:
        if p.exists():
            return str(p)
    # Try PATH
    result = subprocess.run(["which", "audiotee"], capture_output=True, text=True)
    if result.returncode == 0:
        return result.stdout.strip()
    return None

def save_state(sonos_ip, port, pid):
    STATE_FILE.write_text(json.dumps({
        "sonos_ip": sonos_ip,
        "port": port,
        "pid": pid,
        "lan_ip": get_lan_ip(),
        "started": time.strftime("%Y-%m-%d %H:%M:%S"),
    }))

def load_state():
    try:
        return json.loads(STATE_FILE.read_text())
    except Exception:
        return None

def is_running():
    state = load_state()
    if not state:
        return False
    pid = state.get("pid")
    if not pid:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False

def kill_existing():
    """Kill any running sonostap processes."""
    state = load_state()
    if state:
        pid = state.get("pid")
        if pid:
            try:
                os.kill(pid, signal.SIGTERM)
                time.sleep(1)
            except ProcessLookupError:
                pass
        sonos_ip = state.get("sonos_ip")
        if sonos_ip:
            sonos_stop(sonos_ip)
    # Also kill orphaned processes
    subprocess.run(["pkill", "-f", "audiotee.*stereo"], capture_output=True)
    subprocess.run(["pkill", "-f", "ffmpeg.*libmp3lame.*pipe"], capture_output=True)
    subprocess.run(["pkill", "-f", "stream_server_lossless"], capture_output=True)
    try:
        STATE_FILE.unlink()
        PID_FILE.unlink()
    except FileNotFoundError:
        pass

# ─── Commands ─────────────────────────────────────────────────

def cmd_start(args):
    print(f"\n  {C.BOLD}🔊 SonosTap v{VERSION}{C.RESET}\n")

    # Check if already running
    if is_running():
        state = load_state()
        warn(f"Already streaming to {state['sonos_ip']} (PID {state['pid']})")
        print(f"     Run {C.CYAN}sonostap stop{C.RESET} first.\n")
        return 1

    # Find audiotee
    audiotee = find_audiotee()
    if not audiotee:
        err("audiotee not found. Install: git clone https://github.com/makeusabrew/audiotee && cd audiotee && swift build -c release")
        return 1
    info(f"audiotee: {dim(audiotee)}")

    # Check ffmpeg
    if subprocess.run(["which", "ffmpeg"], capture_output=True).returncode != 0:
        err("ffmpeg not found. Install: brew install ffmpeg")
        return 1
    info("ffmpeg: found")

    # Find Sonos
    sonos_ip = args.sonos
    if not sonos_ip:
        print(f"  {C.DIM}Discovering Sonos speakers...{C.RESET}", end="", flush=True)
        speakers = discover_sonos()
        print("\r" + " " * 40 + "\r", end="")
        if not speakers:
            err("No Sonos speakers found on the network.")
            return 1
        if len(speakers) == 1:
            sonos_ip = list(speakers.keys())[0]
        else:
            print("  Found speakers:")
            for i, (ip, name) in enumerate(speakers.items(), 1):
                print(f"    {C.CYAN}{i}{C.RESET}) {name} ({ip})")
            choice = input(f"  Select [1-{len(speakers)}]: ").strip()
            try:
                sonos_ip = list(speakers.keys())[int(choice) - 1]
            except (ValueError, IndexError):
                sonos_ip = list(speakers.keys())[0]

    name = get_sonos_name(sonos_ip)
    info(f"Sonos: {C.BOLD}{name}{C.RESET} ({sonos_ip})")

    lan_ip = get_lan_ip()
    port = args.port
    info(f"Stream: http://{lan_ip}:{port}/stream")

    # NOTE: This process must be launched from Terminal.app (which has
    # Screen & Audio Recording permission) for audio capture to work.
    # SSH sessions will capture silence.

    # Start audiotee
    audiotee_proc = subprocess.Popen(
        [audiotee, "--stereo", "--sample-rate", str(DEFAULT_SAMPLE_RATE)],
        stdout=subprocess.PIPE,
        stderr=open("/tmp/sonostap-audiotee.log", "w"),
    )
    info("Audio capture started")

    # Start stream server
    if args.lossy:
        server = StreamServer(port, DEFAULT_SAMPLE_RATE, 2, args.bitrate, audiotee_proc.stdout)
        info(f"Encoding: {C.YELLOW}MP3 {args.bitrate}{C.RESET} (lossy)")
    else:
        server = LosslessStreamServer(port, DEFAULT_SAMPLE_RATE, 2, audiotee_proc.stdout)
        info(f"Encoding: {C.GREEN}Lossless WAV{C.RESET} (48kHz/16-bit PCM)")
    server_thread = threading.Thread(target=server.run, daemon=True)
    server_thread.start()
    info("Stream server started")

    # Wait for server to be ready
    time.sleep(2)

    # Tell Sonos to play
    if args.lossy:
        stream_url = f"x-rincon-mp3radio://{lan_ip}:{port}/stream"
    else:
        stream_url = f"http://{lan_ip}:{port}/stream.wav"
    try:
        sonos_set_stream(sonos_ip, stream_url)
        time.sleep(1)
        sonos_play(sonos_ip)
        time.sleep(3)
        state = sonos_get_state(sonos_ip)
        if state == "PLAYING":
            info(f"Sonos: {C.GREEN}PLAYING{C.RESET} ✓")
        else:
            warn(f"Sonos state: {state} (may take a moment)")
    except Exception as e:
        err(f"Sonos command failed: {e}")

    # Save state
    save_state(sonos_ip, port, os.getpid())
    PID_FILE.write_text(str(os.getpid()))

    print(f"\n  {C.GREEN}{C.BOLD}Streaming!{C.RESET} System audio → {name}")
    print(f"  {C.DIM}Press Ctrl+C to stop{C.RESET}\n")

    # Keep alive
    def shutdown(sig, frame):
        print(f"\n  {C.DIM}Stopping...{C.RESET}")
        server.stop()
        audiotee_proc.terminate()
        sonos_stop(sonos_ip)
        try:
            STATE_FILE.unlink()
            PID_FILE.unlink()
        except FileNotFoundError:
            pass
        info("Stopped.")
        print()
        sys.exit(0)

    signal.signal(signal.SIGINT, shutdown)
    signal.signal(signal.SIGTERM, shutdown)

    while True:
        time.sleep(1)
        if audiotee_proc.poll() is not None:
            err("audiotee exited unexpectedly")
            server.stop()
            break

    return 0

def cmd_stop(args):
    print(f"\n  {C.BOLD}🔊 SonosTap{C.RESET}\n")
    if not is_running():
        warn("Not currently streaming.")
        # Clean up orphans anyway
        kill_existing()
        return 0
    state = load_state()
    info(f"Stopping stream to {state.get('sonos_ip', '?')}")
    kill_existing()
    info("Stopped.")
    print()
    return 0

def cmd_status(args):
    print(f"\n  {C.BOLD}🔊 SonosTap v{VERSION}{C.RESET}\n")
    if not is_running():
        print(f"  Status: {C.DIM}not running{C.RESET}\n")
        return 0
    state = load_state()
    sonos_ip = state.get("sonos_ip", "?")
    name = get_sonos_name(sonos_ip)
    transport = sonos_get_state(sonos_ip)
    color = C.GREEN if transport == "PLAYING" else C.YELLOW
    print(f"  Status:  {color}{C.BOLD}STREAMING{C.RESET}")
    print(f"  Sonos:   {name} ({sonos_ip}) [{color}{transport}{C.RESET}]")
    print(f"  Stream:  http://{state.get('lan_ip', '?')}:{state.get('port', '?')}/stream")
    print(f"  Started: {state.get('started', '?')}")
    print(f"  PID:     {state.get('pid', '?')}")
    print()
    return 0

def cmd_discover(args):
    print(f"\n  {C.BOLD}🔍 Discovering Sonos speakers...{C.RESET}\n")
    speakers = discover_sonos(timeout=5)
    if not speakers:
        warn("No speakers found.")
    else:
        for ip, name in speakers.items():
            state = sonos_get_state(ip)
            color = C.GREEN if state == "PLAYING" else C.DIM
            print(f"  {C.CYAN}●{C.RESET} {C.BOLD}{name}{C.RESET} ({ip}) [{color}{state}{C.RESET}]")
    print()
    return 0

# ─── Main ─────────────────────────────────────────────────────

def main():
    parser = argparse.ArgumentParser(
        prog="sonostap",
        description="Stream Mac system audio to Sonos speakers.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("--version", action="version", version=f"SonosTap {VERSION}")
    sub = parser.add_subparsers(dest="command")

    p_start = sub.add_parser("start", help="Start streaming")
    p_start.add_argument("--sonos", help="Sonos speaker IP (auto-discover if omitted)")
    p_start.add_argument("--port", type=int, default=DEFAULT_PORT, help=f"HTTP port (default: {DEFAULT_PORT})")
    p_start.add_argument("--lossy", action="store_true", help="Use MP3 encoding instead of lossless WAV")
    p_start.add_argument("--bitrate", default=DEFAULT_BITRATE, help=f"MP3 bitrate (default: {DEFAULT_BITRATE})")

    sub.add_parser("stop", help="Stop streaming")
    sub.add_parser("status", help="Show streaming status")
    sub.add_parser("discover", help="Find Sonos speakers on the network")

    args = parser.parse_args()

    if not args.command:
        parser.print_help()
        return 0

    commands = {
        "start": cmd_start,
        "stop": cmd_stop,
        "status": cmd_status,
        "discover": cmd_discover,
    }
    return commands[args.command](args)

if __name__ == "__main__":
    sys.exit(main() or 0)
