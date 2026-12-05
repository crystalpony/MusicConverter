"""Generate owned audio/NCM fixtures and serve controllable local downloads."""
import argparse
import array
import functools
import http.server
import math
from pathlib import Path
import struct
import subprocess
import threading
import time
import wave


def create_fixtures(root, ffmpeg):
    root.mkdir(parents=True, exist_ok=True)
    samples = array.array('h', (
        int(7000 * (math.sin(2 * math.pi * 220 * i / 44100) +
                    0.4 * math.sin(2 * math.pi * 330 * i / 44100)))
        for i in range(44100 * 8)
    )).tobytes()
    for name, repetitions in [('sample.wav', 1), ('medium.wav', 10), ('long.wav', 75)]:
        with wave.open(str(root / name), 'wb') as output:
            output.setnchannels(1)
            output.setsampwidth(2)
            output.setframerate(44100)
            for _ in range(repetitions):
                output.writeframes(samples)
    subprocess.run([ffmpeg, '-nostdin', '-n', '-i', str(root / 'sample.wav'),
                    '-c:a', 'libmp3lame', '-b:a', '192k', str(root / 'fixture.mp3')],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    # Synthetic NCM envelope based on the documented upstream file reader:
    # https://github.com/taurusxin/ncmdump/blob/master/src/ncmcrypt.cpp
    # The fixed public format key is not an account credential.
    stream_key = b'tunely-owned-test-audio'
    key = subprocess.run(['openssl', 'enc', '-aes-128-ecb', '-nosalt',
                          '-K', b'hzHRAmso5kInbaxW'.hex()],
                         input=b'neteasecloudmusic' + stream_key,
                         check=True, capture_output=True).stdout
    key = bytes(value ^ 0x64 for value in key)
    box = list(range(256))
    previous = 0
    for index in range(256):
        swap = box[index]
        selected = (swap + previous + stream_key[index % len(stream_key)]) & 255
        box[index], box[selected] = box[selected], swap
        previous = selected
    raw = (root / 'fixture.mp3').read_bytes()
    encrypted = bytearray(raw)
    for index in range(len(raw)):
        j = (index + 1) & 255
        encrypted[index] ^= box[(box[j] + box[(box[j] + j) & 255]) & 255]
    header = (b'CTENFDAM\x00\x00' + struct.pack('<I', len(key)) + key +
              struct.pack('<I', 0) + bytes(4) + bytes(1) + bytes(4) + bytes(4))
    (root / 'fixture.ncm').write_bytes(header + encrypted)


class Handler(http.server.BaseHTTPRequestHandler):
    def do_HEAD(self):
        self.respond(head=True)

    def do_GET(self):
        self.respond(head=False)

    def respond(self, head=False):
        name = self.path.split('/')[-1].split('?')[0]
        if '/slow/' in self.path:
            filename = self.server.root / 'long.wav'
        elif '/medium/' in self.path:
            filename = self.server.root / 'medium.wav'
        else:
            filename = self.server.root / 'sample.wav'
        if '/missing-batch/' in self.path and not (self.server.root / 'recover-batch').exists():
            self.send_error(404)
            return
        if '/missing/' in self.path and not (self.server.root / 'recover-404').exists():
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'audio/wav')
        self.send_header('Content-Length', str(filename.stat().st_size))
        self.end_headers()
        if head:
            return
        try:
            with filename.open('rb') as source:
                while data := source.read(16384):
                    self.wfile.write(data)
                    self.wfile.flush()
                    if '/slow/' in self.path:
                        time.sleep(0.025)
                    elif '/medium/' in self.path:
                        time.sleep(0.01)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def log_message(self, *_):
        pass


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('root', type=Path)
    parser.add_argument('port_file', type=Path)
    parser.add_argument('ffmpeg')
    args = parser.parse_args()
    create_fixtures(args.root, args.ffmpeg)
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    server.root = args.root
    args.port_file.write_text(str(server.server_port))
    server.serve_forever()
