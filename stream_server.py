#!/usr/bin/env python3
"""MP3 streaming server that reads from stdin (raw PCM) and serves to multiple HTTP clients.
Uses ffmpeg subprocess for MP3 encoding."""

import sys, os, socket, threading, subprocess, time

PORT = 8889
SAMPLE_RATE = 48000
CHANNELS = 2

class StreamServer:
    def __init__(self, port):
        self.port = port
        self.clients = []
        self.lock = threading.Lock()
        
    def start_encoder(self):
        """Start ffmpeg to encode stdin PCM to MP3, output to pipe"""
        self.ffmpeg = subprocess.Popen(
            ['/opt/homebrew/bin/ffmpeg', '-f', 's16le', '-ar', str(SAMPLE_RATE), 
             '-ac', str(CHANNELS), '-i', 'pipe:0',
             '-codec:a', 'libmp3lame', '-b:a', '192k',
             '-f', 'mp3', 'pipe:1'],
            stdin=sys.stdin.buffer,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL
        )
        
    def broadcast_loop(self):
        """Read MP3 from ffmpeg and broadcast to all connected clients"""
        while True:
            chunk = self.ffmpeg.stdout.read(4096)
            if not chunk:
                break
            with self.lock:
                dead = []
                for i, client in enumerate(self.clients):
                    try:
                        client.sendall(chunk)
                    except:
                        dead.append(i)
                for i in reversed(dead):
                    try: self.clients[i].close()
                    except: pass
                    self.clients.pop(i)
                    print(f"Client disconnected ({len(self.clients)} remaining)", file=sys.stderr)
    
    def handle_client(self, conn, addr):
        """Handle incoming HTTP request"""
        try:
            # Read request
            data = conn.recv(4096)
            req = data.decode('utf-8', errors='ignore')
            print(f"Connection from {addr}: {req.split(chr(13))[0]}", file=sys.stderr)
            
            # Send HTTP response with MP3 headers
            response = (
                "HTTP/1.1 200 OK\r\n"
                "Content-Type: audio/mpeg\r\n"
                "Connection: close\r\n"
                "Cache-Control: no-cache, no-store\r\n"
                "Pragma: no-cache\r\n"
                "icy-name: SonosTap\r\n"
                "\r\n"
            )
            conn.sendall(response.encode())
            
            with self.lock:
                self.clients.append(conn)
            print(f"Client added ({len(self.clients)} total)", file=sys.stderr)
        except Exception as e:
            print(f"Client error: {e}", file=sys.stderr)
            try: conn.close()
            except: pass
    
    def serve(self):
        """Main HTTP server loop"""
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind(('0.0.0.0', self.port))
        sock.listen(5)
        print(f"Streaming server on port {self.port}", file=sys.stderr)
        
        while True:
            conn, addr = sock.accept()
            threading.Thread(target=self.handle_client, args=(conn, addr), daemon=True).start()
    
    def run(self):
        self.start_encoder()
        threading.Thread(target=self.broadcast_loop, daemon=True).start()
        self.serve()

if __name__ == '__main__':
    server = StreamServer(PORT)
    server.run()
