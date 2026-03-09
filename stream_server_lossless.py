#!/usr/bin/env python3
"""Lossless WAV streaming server for Sonos.
Reads raw PCM s16le from stdin, wraps in WAV headers, streams to HTTP clients.
No ffmpeg needed - zero quality loss."""

import sys, socket, threading, struct, time

PORT = 8889
SAMPLE_RATE = 48000
CHANNELS = 2
BITS_PER_SAMPLE = 16
BYTE_RATE = SAMPLE_RATE * CHANNELS * (BITS_PER_SAMPLE // 8)  # 192000 bytes/sec
BLOCK_ALIGN = CHANNELS * (BITS_PER_SAMPLE // 8)  # 4

class LosslessStreamServer:
    def __init__(self, port):
        self.port = port
        self.clients = []
        self.lock = threading.Lock()
        self.running = True
        
    def wav_header(self, data_size=0x7FFFFFFF):
        """Generate a WAV header. Use max size for streaming (unknown length)."""
        header = struct.pack('<4sI4s', b'RIFF', data_size + 36, b'WAVE')
        header += struct.pack('<4sIHHIIHH', b'fmt ', 16, 
                             1,  # PCM format
                             CHANNELS, SAMPLE_RATE, BYTE_RATE,
                             BLOCK_ALIGN, BITS_PER_SAMPLE)
        header += struct.pack('<4sI', b'data', data_size)
        return header
        
    def broadcast_loop(self):
        """Read PCM from stdin and broadcast to all connected clients."""
        while self.running:
            chunk = sys.stdin.buffer.read(4096)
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
                    try: self.clients[i].close()
                    except: pass
                    self.clients.pop(i)
                    print(f"Client disconnected ({len(self.clients)} remaining)", file=sys.stderr)
    
    def handle_client(self, conn, addr):
        """Handle incoming HTTP request - serve lossless WAV stream."""
        try:
            data = conn.recv(4096)
            req = data.decode('utf-8', errors='ignore')
            first_line = req.split('\r\n')[0] if req else '?'
            print(f"Connection from {addr}: {first_line}", file=sys.stderr)
            
            wav_hdr = self.wav_header()
            
            # HTTP response with WAV content type
            response = (
                "HTTP/1.1 200 OK\r\n"
                "Content-Type: audio/wav\r\n"
                "Connection: close\r\n"
                "Cache-Control: no-cache, no-store\r\n"
                "Accept-Ranges: none\r\n"
                "Transfer-Encoding: chunked\r\n"
                "\r\n"
            )
            # Actually, Sonos may not like chunked encoding. Use raw streaming instead.
            response = (
                "HTTP/1.1 200 OK\r\n"
                "Content-Type: audio/wav\r\n"
                "Connection: close\r\n"
                "Cache-Control: no-cache, no-store\r\n"
                "Accept-Ranges: none\r\n"
                "\r\n"
            )
            conn.sendall(response.encode())
            
            # Send WAV header first
            conn.sendall(wav_hdr)
            
            with self.lock:
                self.clients.append(conn)
            print(f"Client added ({len(self.clients)} total) [lossless WAV]", file=sys.stderr)
        except Exception as e:
            print(f"Client error: {e}", file=sys.stderr)
            try: conn.close()
            except: pass
    
    def serve(self):
        """Main HTTP server loop."""
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.settimeout(1)
        sock.bind(('0.0.0.0', self.port))
        sock.listen(5)
        print(f"Lossless WAV streaming server on port {self.port}", file=sys.stderr)
        print(f"Format: {SAMPLE_RATE}Hz {BITS_PER_SAMPLE}-bit {CHANNELS}ch PCM ({BYTE_RATE//1000}KB/s)", file=sys.stderr)
        
        while self.running:
            try:
                conn, addr = sock.accept()
                threading.Thread(target=self.handle_client, args=(conn, addr), daemon=True).start()
            except socket.timeout:
                continue
    
    def run(self):
        threading.Thread(target=self.broadcast_loop, daemon=True).start()
        self.serve()

if __name__ == '__main__':
    server = LosslessStreamServer(PORT)
    server.run()
