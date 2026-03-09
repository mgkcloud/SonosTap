#!/usr/bin/env python3
"""Buffered MP3 streaming server for Sonos.
Reads raw PCM from stdin, encodes via ffmpeg, buffers MP3 data,
and serves to HTTP clients with smooth delivery."""

import sys, socket, threading, subprocess, time, collections

PORT = 8889
SAMPLE_RATE = 48000
CHANNELS = 2
BITRATE = "192k"
# Pre-buffer: accumulate this much MP3 data before sending to new clients
# 192kbps = 24KB/s, so 48KB = ~2 seconds of pre-buffer
PREBUFFER_SIZE = 48 * 1024
# Send chunks of this size to clients (larger = smoother for Sonos)
SEND_CHUNK_SIZE = 8192

class BufferedStreamServer:
    def __init__(self, port):
        self.port = port
        self.clients = []  # list of (socket, lock)
        self.lock = threading.Lock()
        self.running = True
        # Ring buffer of recent MP3 data for new client pre-fill
        self.prebuffer = collections.deque(maxlen=PREBUFFER_SIZE // SEND_CHUNK_SIZE + 1)
        self.prebuffer_bytes = 0
        
    def start_encoder(self):
        """Start ffmpeg to encode stdin PCM to MP3."""
        self.ffmpeg = subprocess.Popen(
            ['/opt/homebrew/bin/ffmpeg', 
             '-f', 's16le', '-ar', str(SAMPLE_RATE), 
             '-ac', str(CHANNELS), '-i', 'pipe:0',
             '-codec:a', 'libmp3lame', '-b:a', BITRATE,
             '-flush_packets', '1',
             '-f', 'mp3', 'pipe:1'],
            stdin=sys.stdin.buffer,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL
        )
        
    def broadcast_loop(self):
        """Read MP3 from ffmpeg, buffer, and broadcast to all clients."""
        while self.running:
            chunk = self.ffmpeg.stdout.read(SEND_CHUNK_SIZE)
            if not chunk:
                break
            
            # Store in pre-buffer ring
            self.prebuffer.append(chunk)
            
            with self.lock:
                dead = []
                for i, (client_sock, client_lock) in enumerate(self.clients):
                    try:
                        with client_lock:
                            client_sock.sendall(chunk)
                    except Exception:
                        dead.append(i)
                for i in reversed(dead):
                    try: self.clients[i][0].close()
                    except: pass
                    self.clients.pop(i)
                    print(f"Client disconnected ({len(self.clients)} remaining)", file=sys.stderr, flush=True)
    
    def handle_client(self, conn, addr):
        """Handle incoming HTTP request with pre-buffered MP3 delivery."""
        try:
            data = conn.recv(4096)
            req = data.decode('utf-8', errors='ignore')
            first_line = req.split('\r\n')[0] if req else '?'
            print(f"Connection from {addr}: {first_line}", file=sys.stderr, flush=True)
            
            # Set TCP_NODELAY for low latency
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            # Increase send buffer
            conn.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 65536)
            
            # HTTP response headers
            response = (
                "HTTP/1.1 200 OK\r\n"
                "Content-Type: audio/mpeg\r\n"
                "Connection: close\r\n"
                "Cache-Control: no-cache, no-store\r\n"
                "Pragma: no-cache\r\n"
                "icy-name: SonosTap\r\n"
                "icy-br: 192\r\n"
                "\r\n"
            )
            conn.sendall(response.encode())
            
            # Send pre-buffered data so Sonos has something to chew on immediately
            prebuf_sent = 0
            for chunk in list(self.prebuffer):
                try:
                    conn.sendall(chunk)
                    prebuf_sent += len(chunk)
                except Exception:
                    try: conn.close()
                    except: pass
                    return
            
            if prebuf_sent > 0:
                print(f"  Pre-buffered {prebuf_sent} bytes to new client", file=sys.stderr, flush=True)
            
            client_lock = threading.Lock()
            with self.lock:
                self.clients.append((conn, client_lock))
            print(f"Client added ({len(self.clients)} total)", file=sys.stderr, flush=True)
        except Exception as e:
            print(f"Client error: {e}", file=sys.stderr, flush=True)
            try: conn.close()
            except: pass
    
    def serve(self):
        """Main HTTP server loop."""
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.settimeout(1)
        sock.bind(('0.0.0.0', self.port))
        sock.listen(5)
        print(f"Buffered MP3 streaming server on port {self.port}", file=sys.stderr, flush=True)
        print(f"Pre-buffer: {PREBUFFER_SIZE//1024}KB, chunk: {SEND_CHUNK_SIZE}B", file=sys.stderr, flush=True)
        
        while self.running:
            try:
                conn, addr = sock.accept()
                threading.Thread(target=self.handle_client, args=(conn, addr), daemon=True).start()
            except socket.timeout:
                continue
    
    def run(self):
        self.start_encoder()
        threading.Thread(target=self.broadcast_loop, daemon=True).start()
        self.serve()

if __name__ == '__main__':
    server = BufferedStreamServer(PORT)
    server.run()
