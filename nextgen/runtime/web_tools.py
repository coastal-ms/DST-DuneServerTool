"""Open the existing NextGen web applications on an authenticated guest URL."""

import hmac
import http.client
import ipaddress
import json
import os
import pwd
import re
import secrets
import selectors
import subprocess
import sys
import time
from http.cookies import CookieError, SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit


SESSION_SECONDS = 2 * 60 * 60
FILE_BROWSER_PORT = 18888
DIRECTOR_WRITES = {
    "/v0/BattlegroupClearCharacterTransferOverrides",
    "/v0/BattlegroupClearMapConfigOverrides",
    "/v0/BattlegroupFetchCharacterTransferRules",
    "/v0/BattlegroupUpdateCharacterTransferSettings",
    "/v0/BattlegroupUpdateServerGroupConfig",
}

def loopback_available(port):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
    try:
        connection.request("HEAD", "/")
        return connection.getresponse().status < 500
    except (OSError, http.client.HTTPException):
        return False
    finally:
        connection.close()

def wait_for_file_browser(world, name):
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        container = world.owned("container", name)
        if not container or not container["State"]["Running"]:
            return False
        if loopback_available(FILE_BROWSER_PORT):
            return True
        time.sleep(0.35)
    return False

def start_file_browser(world, project, template):
    from user_ini import enable_file_browser_settings

    name = f"dst-{project}-file-browser"
    image = template["world"]["spec"]["utilities"]["fileBrowser"]["spec"]["image"]
    if not re.fullmatch(r"filebrowser/filebrowser:v[0-9]+[.][0-9]+[.][0-9]+", image):
        raise ValueError("The installed template does not identify a supported File Browser image.")
    image = "docker.io/" + image
    saved = f"dst-{project}-game-1-saved"
    volume = world.owned("volume", saved)
    if not volume:
        raise ValueError("Start the NextGen battlegroup once before opening its File Browser.")
    enable_file_browser_settings(world.PRIVATE, world.ASSETS, project, volume)
    current = world.owned("container", name)
    if current:
        if not current["State"]["Running"]:
            world.podman("start", name, check=False)
        if wait_for_file_browser(world, name):
            return FILE_BROWSER_PORT
        current = world.owned("container", name)
        if current and current["State"]["Running"]:
            raise ValueError("The NextGen File Browser is running but its local HTTP service did not respond.")
    if loopback_available(FILE_BROWSER_PORT):
        raise ValueError("The NextGen File Browser port is already in use.")
    database = world.PRIVATE / "file-browser"
    database.mkdir(mode=0o700, exist_ok=True)
    if database.is_symlink() or not database.is_dir():
        raise ValueError("The File Browser database directory is unexpected.")
    os.chown(database, 1000, 65534)
    previous = None
    if current:
        previous = f"{name}-previous-{secrets.token_hex(4)}"
        world.podman("rename", name, previous)
    try:
        world.podman("run", "--detach", "--name", name, "--label", f"io.dst.nextgen.owner={world.OWNER}",
                     "--user", "1000:65534", "--security-opt", "no-new-privileges", "--cap-drop", "all",
                     "--publish", f"127.0.0.1:{FILE_BROWSER_PORT}:8080", "--volume", f"{saved}:/srv",
                     "--volume", f"{database}:/database", "--read-only", "--tmpfs", "/tmp",
                     image, "--root", "/srv", "--address", "0.0.0.0", "--port", "8080",
                     "--database", "/database/filebrowser.db", "--disable-exec", "--noauth", timeout=110)
        if not wait_for_file_browser(world, name):
            raise ValueError("File Browser was started but its local HTTP service did not respond.")
    except (ValueError, RuntimeError, subprocess.SubprocessError):
        if previous:
            if world.owned("container", name):
                world.podman("rm", "--force", name)
            world.podman("rename", previous, name)
        raise
    if previous:
        world.podman("rm", previous, check=False)
    return FILE_BROWSER_PORT


def serve(config):
    client, guest = config["client"], config["guest"]
    token, session = config["token"], secrets.token_urlsafe(32)
    backend, kind = config["backend"], config["tool"]

    class RelayRequest(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *_args):
            pass

        def empty(self, status):
            self.send_response(status)
            self.send_header("Content-Length", "0")
            self.send_header("Connection", "close")
            self.close_connection = True
            self.end_headers()

        def relay(self):
            self.connection.settimeout(30)
            self.close_connection = True
            host = f"{guest}:{self.server.server_port}"
            origin = f"http://{host}"
            cookie_name = f"DSTNextGenWeb{self.server.server_port}"
            if self.client_address[0] != client or self.headers.get("Host") != host:
                return self.empty(403)
            if self.command == "GET" and hmac.compare_digest(self.path.encode(), f"/_dst/open/{token}".encode()):
                self.send_response(303)
                self.send_header("Location", "/")
                self.send_header("Set-Cookie", f"{cookie_name}={session}; Path=/; HttpOnly; SameSite=Lax")
                self.send_header("Referrer-Policy", "no-referrer")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Connection", "close")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return

            cookies = SimpleCookie()
            try:
                cookies.load(self.headers.get("Cookie", ""))
            except CookieError:
                return self.empty(403)
            if cookie_name not in cookies or not hmac.compare_digest(cookies[cookie_name].value.encode(), session.encode()):
                return self.empty(403)
            if not self.path.startswith("/") or self.path.startswith("//") or any(c in self.path for c in ("\r", "\n", "\\")):
                return self.empty(400)
            if self.command not in ("GET", "HEAD") and self.headers.get("Origin") != origin:
                return self.empty(403)
            path = urlsplit(self.path).path
            if kind == "director" and self.command not in ("GET", "HEAD") and (
                    self.command != "POST" or path not in DIRECTOR_WRITES):
                return self.empty(405)
            if self.headers.get("Transfer-Encoding"):
                return self.empty(400)
            size = self.headers.get("Content-Length", "0")
            if not re.fullmatch(r"[0-9]{1,10}", size) or int(size) > 2 * 1024**3:
                return self.empty(413)
            upstream = http.client.HTTPConnection("127.0.0.1", backend, timeout=30)
            sent = False
            try:
                upstream.putrequest(self.command, self.path, skip_host=True)
                upstream.putheader("Host", host)
                upstream.putheader("Connection", "close")
                for header in ("Content-Type", "Accept", "Range", "If-None-Match", "If-Modified-Since", "X-Auth"):
                    if header in self.headers:
                        upstream.putheader(header, self.headers[header])
                remaining = int(size)
                if remaining or self.command in ("POST", "PUT", "PATCH"):
                    upstream.putheader("Content-Length", size)
                upstream.endheaders()
                while remaining:
                    data = self.rfile.read(min(remaining, 65536))
                    if not data:
                        return self.empty(400)
                    upstream.send(data)
                    remaining -= len(data)
                response = upstream.getresponse()
                location = response.getheader("Location")
                if location and not (location.startswith("/") and not location.startswith("//")):
                    return self.empty(502)
                self.send_response(response.status)
                sent = True
                for header in ("Content-Type", "Content-Length", "Content-Disposition", "Content-Range",
                               "Accept-Ranges", "Content-Encoding", "Location", "Last-Modified", "ETag"):
                    value = response.getheader(header)
                    if value is not None:
                        self.send_header(header, value)
                self.send_header("Connection", "close")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Referrer-Policy", "no-referrer")
                self.send_header("X-Frame-Options", "DENY")
                self.send_header("X-Content-Type-Options", "nosniff")
                self.end_headers()
                if self.command != "HEAD":
                    while chunk := response.read(65536):
                        self.wfile.write(chunk)
            except (OSError, http.client.HTTPException):
                if not sent:
                    self.empty(502)
            finally:
                upstream.close()

        do_GET = do_HEAD = do_POST = do_PUT = do_PATCH = do_DELETE = relay

    with ThreadingHTTPServer((guest, 0), RelayRequest) as server:
        print(server.server_port, flush=True)
        server.timeout = 1
        deadline = time.monotonic() + SESSION_SECONDS
        while time.monotonic() < deadline:
            server.handle_request()

def create_link(tool, guest, client, backend):
    client_ip, guest_ip = ipaddress.IPv4Address(client), ipaddress.IPv4Address(guest)
    if client_ip == guest_ip or any(not address.is_private or address.is_loopback or address.is_link_local
                                    for address in (client_ip, guest_ip)):
        raise ValueError("The web interface requires a private host and guest address.")
    if not loopback_available(backend):
        raise ValueError("The requested NextGen web interface did not respond.")
    token = secrets.token_urlsafe(32)
    request = {"tool": tool, "guest": str(guest_ip), "client": str(client_ip), "backend": backend, "token": token}
    guest_user = pwd.getpwnam("dststatus")
    process = subprocess.Popen(
        [sys.executable, "-I", os.fspath(Path(__file__).resolve())],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        start_new_session=True, user=guest_user.pw_uid, group=guest_user.pw_gid, extra_groups=[],
    )
    try:
        with process.stdin:
            process.stdin.write(json.dumps(request).encode("utf-8"))
        with selectors.DefaultSelector() as watcher:
            watcher.register(process.stdout, selectors.EVENT_READ)
            if not watcher.select(6):
                raise ValueError("The NextGen web interface did not open.")
        port = process.stdout.readline(20).strip()
        if not port.isdigit() or not 1024 < int(port) <= 65535:
            raise ValueError("The NextGen web interface did not return a local port.")
        return {"url": f"http://{guest_ip}:{int(port)}/_dst/open/{token}"}
    except (ValueError, OSError):
        process.kill()
        process.wait(timeout=5)
        raise
    finally:
        process.stdout.close()

if __name__ == "__main__":
    serve(json.load(sys.stdin))
