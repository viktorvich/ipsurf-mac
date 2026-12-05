"""Run an HTTPS and WebSocket peer-address observer on your own test server."""
import argparse
import base64
import hashlib
import json
import re
import ssl
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


class Observer(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, fmt, *args):
        pass  # The reply and bounded packet capture suffice.

    def do_GET(self):
        path = urlsplit(self.path).path
        if not path.startswith(self.server.prefix):
            self.send_error(404)
            return
        name = path[len(self.server.prefix):]
        if name in ('contexts.html', 'contexts.js'):
            mime = 'text/javascript' if name.endswith('.js') else 'text/html; charset=utf-8'
            body = (Path(__file__).parent / name).read_bytes()
        elif name == 'tick':
            values=parse_qs(urlsplit(self.path).query).get('run', [])
            if len(values)!=1 or not re.fullmatch('[a-f0-9]{8}',values[0]):
                self.send_error(400)
                return
            print(json.dumps({'heartbeat':values[0], 'source':self.client_address[0]}),flush=True)
            mime,body='text/plain',b'ok'
        elif name == 'echo':
            mime, body = 'application/json', json.dumps({'observed_ip':self.client_address[0]}).encode()
        elif name == 'socket' and self.headers.get('Upgrade','').lower() == 'websocket':
            self.websocket()
            return
        else:
            self.send_error(404)
            return
        self.send_response(200)
        for k,v in [('Content-Type',mime),('Content-Length',str(len(body))),('Cache-Control','no-store'),
                    ('Referrer-Policy','no-referrer'),('X-Content-Type-Options','nosniff')]:
            self.send_header(k,v)
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if urlsplit(self.path).path != self.server.prefix+'report':
            self.send_error(404)
            return
        try:
            n=int(self.headers.get('Content-Length','0'))
            if not 0<n<=8192:
                raise ValueError('length')
            data=json.loads(self.rfile.read(n))
            if not re.fullmatch('[a-f0-9]{8}',data['run']) or data.get('done') is not True:
                raise ValueError('run')
        except (ValueError,TypeError,KeyError):
            self.send_error(400)
            return
        print(json.dumps({'source':self.client_address[0], 'probe':data},ensure_ascii=True),flush=True)
        self.send_response(204)
        self.end_headers()

    def websocket(self):
        key = self.headers.get('Sec-WebSocket-Key','')
        try:
            if len(base64.b64decode(key,validate=True)) != 16:
                raise ValueError('key')
        except ValueError:
            self.send_error(400)
            return
        accept = hashlib.sha1((key+'258EAFA5-E914-47DA-95CA-C5AB0DC85B11').encode()).digest()
        self.send_response(101)
        self.send_header('Upgrade','websocket')
        self.send_header('Connection','Upgrade')
        self.send_header('Sec-WebSocket-Accept',base64.b64encode(accept).decode())
        self.end_headers()
        peer = self.client_address[0].encode()
        self.wfile.write(bytes([0x81,len(peer)]) + peer + bytes([0x88,2,3,232]))
        self.close_connection = True


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bind', default='127.0.0.1')
    parser.add_argument('--port', type=int, default=34483)
    parser.add_argument('--prefix', required=True)
    parser.add_argument('--cert', required=True)
    parser.add_argument('--key', required=True)
    args = parser.parse_args()
    if not args.prefix or not all(c.isascii() and (c.isalnum() or c=='-') for c in args.prefix):
        parser.error('invalid test path')
    server = ThreadingHTTPServer((args.bind, args.port), Observer)
    server.prefix = '/'+args.prefix+'/'
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(args.cert, args.key)
    server.socket = tls.wrap_socket(server.socket,server_side=True)
    server.serve_forever()
