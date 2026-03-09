#!/usr/bin/env python3
import sys, socket, threading, subprocess, collections

PORT = 8889
SAMPLE_RATE = 48000
CHANNELS = 2
BITRATE = "256k"
PREBUFFER_SIZE = 64 * 1024
SEND_CHUNK_SIZE = 8192

class AACStreamServer:
    def __init__(self, port):
        self.port = port
        self.clients = []
        self.lock = threading.Lock()
        self.running = True
        self.prebuffer = collections.deque(maxlen=PREBUFFER_SIZE // SEND_CHUNK_SIZE + 1)
        
    def start_encoder(self):
        self.ffmpeg = subprocess.Popen(
            ["/opt/homebrew/bin/ffmpeg", 
             "-f", "s16le", "-ar", str(SAMPLE_RATE), 
             "-ac", str(CHANNELS), "-i", "pipe:0",
             "-codec:a", "aac", "-b:a", BITRATE,
             "-flush_packets", "1",
             "-f", "adts", "pipe:1"],
            stdin=sys.stdin.buffer,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL
        )
        
    def broadcast_loop(self):
        while self.running:
            chunk = self.ffmpeg.stdout.read(SEND_CHUNK_SIZE)
            if not chunk: break
            self.prebuffer.append(chunk)
            with self.lock:
                dead = []
                for i, (sock, lock) in enumerate(self.clients):
                    try:
                        with lock: sock.sendall(chunk)
                    except: dead.append(i)
                for i in reversed(dead):
                    try: self.clients[i][0].close()
                    except: pass
                    self.clients.pop(i)
                    print(f"Client disconnected ({len(self.clients)} remaining)", file=sys.stderr, flush=True)
    
    def handle_client(self, conn, addr):
        try:
            conn.recv(4096)
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            conn.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 65536)
            response = "HTTP/1.1 200 OK\r\nContent-Type: audio/aac\r\nConnection: close\r\nCache-Control: no-cache\r\n\r\n"
            conn.sendall(response.encode())
            for chunk in list(self.prebuffer):
                try: conn.sendall(chunk)
                except: return
            lock = threading.Lock()
            with self.lock: self.clients.append((conn, lock))
            print(f"Client added ({len(self.clients)} total) [AAC 256k]", file=sys.stderr, flush=True)
        except Exception as e:
            print(f"Error: {e}", file=sys.stderr, flush=True)
            try: conn.close()
            except: pass
    
    def serve(self):
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.settimeout(1)
        sock.bind(("0.0.0.0", self.port))
        sock.listen(5)
        print(f"AAC 256k streaming server on port {self.port}", file=sys.stderr, flush=True)
        while self.running:
            try:
                conn, addr = sock.accept()
                threading.Thread(target=self.handle_client, args=(conn, addr), daemon=True).start()
            except socket.timeout: continue
    
    def run(self):
        self.start_encoder()
        threading.Thread(target=self.broadcast_loop, daemon=True).start()
        self.serve()

if __name__ == "__main__":
    AACStreamServer(PORT).run()
