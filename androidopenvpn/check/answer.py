#!/usr/bin/env python3
"""What emulator.sh talks to through the tunnel, on the server: answer.py ADDRESS...

Port 8000 of each address answers /N with N bytes, and anything else with a few; port 8002 takes whatever comes.
"""
import http.server
import socket
import sys
import threading


class Answer(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        n = int(self.path[1:]) if self.path[1:].isdigit() else 0
        body = b"x" * (n or 16)
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def swallow(connection):
    with connection:
        try:
            while connection.recv(1 << 20):
                pass
        except OSError:
            pass


def take(address):
    server = socket.create_server((address, 8002))
    while True:
        threading.Thread(target=swallow, args=(server.accept()[0],), daemon=True).start()


for a in sys.argv[1:]:
    threading.Thread(target=http.server.ThreadingHTTPServer((a, 8000), Answer).serve_forever).start()
    threading.Thread(target=take, args=(a,)).start()
