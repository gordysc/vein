"""Run one command against disposable loopback sites and a private test certificate."""

from contextlib import ExitStack, contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import ssl
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Thread


class Site(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def handle(self):
        try:
            super().handle()
        except ConnectionResetError:
            # WebKit may close the socket when it rejects the certificate.
            pass

    def do_GET(self):
        if self.path == "/" and self.server.redirect:
            self.send_response(302)
            self.send_header("Location", self.server.redirect)
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(self.server.html.encode())


@contextmanager
def site(html="", redirect=None, tls=None):
    with ThreadingHTTPServer(("127.0.0.1", 0), Site) as server:
        server.html = html
        server.redirect = redirect
        if tls:
            server.socket = tls.wrap_socket(server.socket, server_side=True)
        thread = Thread(target=server.serve_forever, args=(0.05,))
        thread.start()
        try:
            scheme = "https" if tls else "http"
            yield f"{scheme}://127.0.0.1:{server.server_port}/"
        finally:
            server.shutdown()
            thread.join()


def certificate(directory):
    config = directory / "openssl.cnf"
    config.write_text("""[req]
prompt = no
distinguished_name = dn
[issuer]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
[dn]
CN = Vein test issuer
[server]
subjectAltName = IP:127.0.0.1
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
""")

    def openssl(*args):
        subprocess.run(["/usr/bin/openssl", *args], cwd=directory, check=True,
                       stderr=subprocess.PIPE)

    req = ["req", "-newkey", "rsa:2048", "-nodes", "-sha256", "-config", config]
    openssl(*req, "-x509", "-days", "1", "-extensions", "issuer",
            "-keyout", "ca.key", "-out", "ca.pem")
    openssl(*req, "-subj", "/CN=127.0.0.1", "-keyout", "site.key", "-out", "site.csr")
    openssl("x509", "-req", "-in", "site.csr", "-CA", "ca.pem", "-CAkey", "ca.key",
            "-set_serial", "1", "-days", "1", "-sha256", "-extfile", config,
            "-extensions", "server", "-out", "site.pem")
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(directory / "site.pem", directory / "site.key")
    der = directory / "ca.der"
    der.write_bytes(ssl.PEM_cert_to_DER_cert((directory / "ca.pem").read_text()))
    return context, der


def run(command):
    with TemporaryDirectory() as temporary, ExitStack() as stack:
        folder = Path(temporary)
        context, anchor = certificate(folder)
        local = folder / "local.html"
        local.write_text("<title>Local file</title>Private text")
        https = stack.enter_context(site("<title>TLS site</title>", tls=context))
        frame = stack.enter_context(site("<title>Another origin</title>"))
        destination = stack.enter_context(site(
            f'<title>https://spoof.invalid</title><iframe src="{frame}"></iframe>'))
        redirect = destination.replace("://", "://trusted.invalid:password@") + "page"
        http = stack.enter_context(site(redirect=redirect))
        return subprocess.call(command, env=dict(
            os.environ, VEIN_TRUST_HTTP=http, VEIN_TRUST_FINAL=destination,
            VEIN_TRUST_HTTPS=https, VEIN_TRUST_ANCHOR=str(anchor),
            VEIN_TRUST_LOCAL=local.as_uri()))


if __name__ == "__main__":
    sys.exit(run(sys.argv[1:]))
