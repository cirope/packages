"""A stand-in for the Buzón: answers a link read the way its contract says."""

import socket
import struct
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

BODY = (
    b"APP_LICENSE=ab== #c d\n"
    b"REGISTRY_URL=030650017690.dkr.ecr.us-east-1.amazonaws.com\n"
    b"REGISTRY_REPOSITORY=mw2/install-test\n"
    b"REGISTRY_ACCESS_KEY_ID=AKIATEST\n"
    b"REGISTRY_SECRET_ACCESS_KEY=se/cr+et=\n"
    b"SMTP_ADDRESS=smtp.example.com\n"
    b"SMTP_PORT=587\n"
    b"SMTP_USER_NAME=mawidabp\n"
    b"SMTP_PASSWORD=p@ss w=rd#1\n"
    b"SMTP_DOMAIN=example.com\n"
    b"EMAIL_ADDRESS=no-reply@example.com\n"
)

requests = 0


class Buzon(BaseHTTPRequestHandler):
    def answer(self, status, body, length=None):
        self.send_response(status)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body) if length is None else length))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        global requests
        path = urlsplit(self.path).path
        if path == "/count":
            return self.answer(200, str(requests).encode())
        if path == "/body":
            return self.answer(200, BODY)
        requests += 1
        if self.headers.get("Accept") != "text/plain":
            return self.answer(406, b"Accept must be text/plain")
        if path == "/ok":
            return self.answer(200, BODY)
        if path == "/pass":
            if self.headers.get("X-Passphrase") == "pw":
                return self.answer(200, BODY)
            return self.answer(401, b"passphrase missing or wrong")
        if path == "/gone":
            return self.answer(404, b"already read")
        if path == "/bad":
            return self.answer(422, b"not KEY=value")
        if path == "/fail":
            return self.answer(500, b"oops")
        if path == "/cut":
            self.answer(200, BODY[:30], length=999)
            self.close_connection = True
            return
        if path == "/reset":
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(BODY)))
            self.end_headers()
            self.wfile.write(BODY[:30])
            self.wfile.flush()
            self.connection.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
            self.connection.close()
            self.close_connection = True
            return
        if path == "/invalid":
            return self.answer(200, b"APP_LICENSE=x\n")
        return self.answer(404, b"unknown")

    def log_message(self, *args):
        pass


ThreadingHTTPServer(("", 8001), Buzon).serve_forever()
