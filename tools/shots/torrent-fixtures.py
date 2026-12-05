#!/usr/bin/env python3
"""Fixtures for the torrent test: a tiny HTTP tracker that always answers with the seeder
(10.0.2.2:6881, the host as the emulator sees it), and the info hash of a .torrent."""
import hashlib, sys, struct, socket
from http.server import BaseHTTPRequestHandler, HTTPServer

def bdec(b, i=0):
    c = b[i:i+1]
    if c == b'i':
        j = b.index(b'e', i); return int(b[i+1:j]), j+1
    if c == b'l':
        i += 1; out = []
        while b[i:i+1] != b'e':
            v, i = bdec(b, i); out.append(v)
        return out, i+1
    if c == b'd':
        i += 1; out = {}; 
        while b[i:i+1] != b'e':
            k, i = bdec(b, i); v, i = bdec(b, i); out[k] = (v, i)
        return out, i+1
    j = b.index(b':', i); n = int(b[i:j]); return b[j+1:j+1+n], j+1+n

def info_hash(path):
    b = open(path, 'rb').read()
    # find the raw bytes of the top-level "info" value
    assert b[:1] == b'd'
    i = 1
    while b[i:i+1] != b'e':
        k, i = bdec(b, i)
        start = i
        v, i = bdec(b, i)
        if k == b'info':
            return hashlib.sha1(b[start:i]).hexdigest()
    raise SystemExit('no info')

def benc(x):
    if isinstance(x, int): return b'i%de' % x
    if isinstance(x, bytes): return b'%d:%s' % (len(x), x)
    if isinstance(x, list): return b'l' + b''.join(benc(i) for i in x) + b'e'
    return b'd' + b''.join(benc(k) + benc(v) for k, v in sorted(x.items())) + b'e'

class H(BaseHTTPRequestHandler):
    def do_GET(self):
        peers = socket.inet_aton('10.0.2.2') + struct.pack('>H', 6881)
        body = benc({b'interval': 30, b'complete': 1, b'incomplete': 0, b'peers': peers})
        self.send_response(200); self.send_header('Content-Length', str(len(body))); self.end_headers()
        self.wfile.write(body)
        sys.stderr.write('announce ' + self.path[:80] + '\n')
    def log_message(self, *a): pass

if __name__ == '__main__':
    if sys.argv[1] == 'hash': print(info_hash(sys.argv[2]))
    else: HTTPServer(('0.0.0.0', 6969), H).serve_forever()
