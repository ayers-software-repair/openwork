# Copyright Ayers Electronics Inc. All rights reserved.
"""Plays the computer for the check on an Android 9 emulator.

It speaks TLS 1.3 only, with the same kind of certificate as the real computer, and answers with the
version that was spoken. It prints its port and its certificate's fingerprint. Give it an empty folder.
"""
import base64
import hashlib
import http.server
import json
import pathlib
import ssl
import subprocess
import sys


class Computer(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        body = json.dumps({"spoken": self.connection.version()}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


folder = pathlib.Path(sys.argv[1])
certificate, key = folder / "certificate.pem", folder / "key.pem"
subprocess.run(
    ["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
     "-subj", "/CN=Howland", "-days", "1", "-keyout", key, "-out", certificate],
    check=True, capture_output=True)
tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
tls.minimum_version = ssl.TLSVersion.TLSv1_3
tls.load_cert_chain(certificate, key)
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Computer)
server.socket = tls.wrap_socket(server.socket, server_side=True)
raw = ssl.PEM_cert_to_DER_cert(certificate.read_text())
print(server.server_port, base64.urlsafe_b64encode(hashlib.sha256(raw).digest()).rstrip(b"=").decode(), flush=True)
server.serve_forever()
