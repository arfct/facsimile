#!/usr/bin/env python3
"""Facsimile for a Raspberry Pi: a bridge machine that prints faxes.

A machine of kind `bridge` on the Facsimile server. It long-polls its queue,
renders each fax with the server's own renderer (`/render/` in headless
Chromium), thresholds it to 1 bit at the printer's width, sends it to a
receipt printer as ESC/POS, and confirms it printed. See pi/README.md.

Python 3.11+, Pillow and websocket-client (Debian: python3-pil,
python3-websocket), and Chromium. Nothing else.
"""

from __future__ import annotations

import argparse
import base64
import getpass
import io
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import uuid
from dataclasses import dataclass
from pathlib import Path

VERSION = "0.1.0"
DEFAULT_SERVER = "https://facsimile.fyi"
# Cloudflare's Browser Integrity Check refuses Python's default user agent
# (issue #10), so every request names this client.
USER_AGENT = f"facsimile-pi/{VERSION}"
POLL_WAIT = 25

CONFIG_DIR = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")) / "facsimile-pi"
STATE_DIR = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local" / "state")) / "facsimile-pi"
CONFIG_PATH = CONFIG_DIR / "config.json"


def log(msg: str) -> None:
    print(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {msg}", flush=True)


# ------------------------------------------------------------------ printers


@dataclass(frozen=True)
class Profile:
    """A printer model: its width in dots, how it takes the image, and whether it cuts."""

    name: str
    dots: int
    stored_bands: bool
    cutter: bool
    rotates: bool = False
    # Stored bands start on where the model takes them; the TM-m30III's start off.
    bands_by_default: bool = True
    # Takes ESC B after the job. Not the TM-m30III: no buzzer, and ESC B is not Epson's.
    beeps: bool = True

    @property
    def row_bytes(self) -> int:
        return (self.dots + 7) // 8


PROFILES = {
    # NETUM NT-861 (devices/netum-nt-861): 80 mm, 576 dots, stored bands, cutter.
    # It prints the fax rotated 180° by default, as the Android app does: the bottom comes out first.
    "nt861": Profile("NT-861", 576, True, True, rotates=True),
    # Epson TM-m30III (docs/plans/2026-12-18-epson-tm-m30iii.md): 80 mm, 576 dots, cutter, no buzzer.
    # Takes stored bands, off by default (GS v 0); rotated 180° by default, as the NT-861.
    "tmm30iii": Profile("TM-M30III", 576, True, True, rotates=True, bands_by_default=False, beeps=False),
    # Any 80 mm ESC/POS printer: GS v 0, cut.
    "escpos80": Profile("ESC/POS 80MM", 576, False, True),
    # Any 58 mm ESC/POS printer: GS v 0, no cut.
    "escpos58": Profile("ESC/POS 58MM", 384, False, False),
}


class EscPos:
    """The ESC/POS jobs of android/.../RasterJobs.kt, byte for byte."""

    MAX_BLOCK_LINES = 255
    RECEIPT_HEADER = bytes([0x1B, 0x40])
    RECEIPT_FOOTER = bytes([0x1B, 0x64, 0x03, 0x1D, 0x56, 0x42, 0x00])
    RECEIPT_FOOTER_NO_CUT = bytes([0x1B, 0x64, 0x07])
    BEEP = bytes([0x1B, 0x42, 0x02, 0x02])
    PRINT_STORED = bytes([0x1D, 0x28, 0x4C, 0x02, 0x00, 0x30, 0x32])
    STORED_BAND_BYTES = 65_520
    # Sent before a job that follows one cut short: fills out a half-taken band with white.
    FINISH_CUT_SHORT = bytes(65_535)

    @staticmethod
    def raster(rows: bytes, row_bytes: int, height: int) -> bytes:
        """GS v 0 blocks of at most 255 lines."""
        out = bytearray()
        top = 0
        while top < height:
            lines = min(EscPos.MAX_BLOCK_LINES, height - top)
            out += bytes([0x1D, 0x76, 0x30, 0x00, row_bytes & 0xFF, row_bytes >> 8, lines & 0xFF, lines >> 8])
            out += rows[top * row_bytes : (top + lines) * row_bytes]
            top += lines
        return bytes(out)

    @staticmethod
    def band_rows(row_bytes: int, buffer_bytes: int = STORED_BAND_BYTES) -> int:
        return max(8, buffer_bytes // row_bytes // 8 * 8)

    @staticmethod
    def stored_bands(rows: bytes, row_bytes: int, height: int, band_rows: int | None = None) -> bytes:
        """Each band stored whole (GS ( L fn 112), then printed (GS ( L fn 50)."""
        band_rows = band_rows or EscPos.band_rows(row_bytes)
        dots = row_bytes * 8
        out = bytearray()
        top = 0
        while top < height:
            lines = min(band_rows, height - top)
            p = 10 + lines * row_bytes
            if p > 0xFFFF:
                raise ValueError(f"band of {lines} rows is too big for GS ( L")
            out += bytes([0x1D, 0x28, 0x4C, p & 0xFF, p >> 8, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31,
                          dots & 0xFF, dots >> 8, lines & 0xFF, lines >> 8])
            out += rows[top * row_bytes : (top + lines) * row_bytes]
            out += EscPos.PRINT_STORED
            top += lines
        return bytes(out)

    @staticmethod
    def rotate180(rows: bytes, row_bytes: int, height: int) -> bytes:
        """The last row first, each row right to left (whole bytes; widths here are multiples of 8)."""
        rev = bytes(int(f"{b:08b}"[::-1], 2) for b in range(256))
        return bytes(rows[: row_bytes * height][::-1]).translate(rev)

    @staticmethod
    def job(rows: bytes, height: int, profile: Profile, cut: bool = True, beep: bool = False,
            rotate: bool = False, bands: bool = True) -> bytes:
        if rotate:
            rows = EscPos.rotate180(rows, profile.row_bytes, height)
        if bands and profile.stored_bands:
            body = EscPos.stored_bands(rows, profile.row_bytes, height)
        else:
            body = EscPos.raster(rows, profile.row_bytes, height)
        footer = EscPos.RECEIPT_FOOTER if (cut and profile.cutter) else EscPos.RECEIPT_FOOTER_NO_CUT
        return EscPos.RECEIPT_HEADER + body + footer + (EscPos.BEEP if beep and profile.beeps else b"")


STATUS_REQUEST = bytes([0x10, 0x04, 0x01])  # DLE EOT 1
MAKER_REQUEST = bytes([0x1D, 0x49, 66])  # GS I 66
MODEL_REQUEST = bytes([0x1D, 0x49, 67])  # GS I 67


def parse_status(reply: bytes) -> str:
    """DLE EOT 1's reply, Epson's `0xx1xx10`: bit 3 set is OFFLINE. Nothing that fits: NO STATUS."""
    for b in reversed(reply):
        if b & 0x93 == 0x12:
            return "OFFLINE" if b & 0x08 else "ONLINE"
    return "NO STATUS"


def parse_identity(reply: bytes) -> str | None:
    if b"\x00" in reply:
        reply = reply[: reply.index(b"\x00")]
    if reply[:1] == b"_":
        reply = reply[1:]
    text = "".join(chr(b) for b in reply if 0x20 <= b <= 0x7E).strip()
    return text or None


def parse_address(text: str, port: int = 9100) -> tuple[str, int] | None:
    """`host`, `host:port` or `[v6]:port`."""
    s = text.strip()
    if not s or any(c.isspace() or c == "/" for c in s):
        return None
    if s.startswith("["):
        end = s.find("]")
        if end < 2:
            return None
        rest = s[end + 1 :]
        if not rest:
            return s[1:end], port
        return (s[1:end], int(rest[1:])) if rest.startswith(":") and rest[1:].isdigit() else None
    if s.count(":") > 1:
        return s, port
    if ":" in s:
        host, _, p = s.partition(":")
        if not host or not p.isdigit() or not 0 < int(p) < 65536:
            return None
        return host, int(p)
    return s, port


class PrinterError(Exception):
    pass


class NetworkPrinter:
    """Raw ESC/POS on TCP 9100 (docs/plans/2026-12-13-network-printers.md): one connection per job."""

    def __init__(self, address: str):
        parsed = parse_address(address)
        if not parsed:
            raise PrinterError(f"not an address: {address}")
        self.host, self.port = parsed

    def __str__(self) -> str:
        return f"network {self.host}:{self.port}"

    def _connect(self, timeout: float = 4.0) -> socket.socket:
        try:
            s = socket.create_connection((self.host, self.port), timeout=timeout)
        except OSError as e:
            raise PrinterError(f"no printer at {self.host}:{self.port} ({e})") from e
        s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        return s

    @staticmethod
    def _request(s: socket.socket, data: bytes, wait: float) -> bytes:
        s.sendall(data)
        s.settimeout(wait)
        reply = b""
        try:
            while True:
                chunk = s.recv(256)
                if not chunk:
                    break
                reply += chunk
                s.settimeout(0.1)
        except (TimeoutError, socket.timeout):
            pass
        return reply

    def status(self) -> str:
        try:
            with self._connect() as s:
                return parse_status(self._request(s, STATUS_REQUEST, 1.5))
        except PrinterError:
            return "OFFLINE"

    def identify(self) -> tuple[str, str | None, str | None]:
        with self._connect() as s:
            status = parse_status(self._request(s, STATUS_REQUEST, 1.5))
            maker = parse_identity(self._request(s, MAKER_REQUEST, 0.8))
            model = parse_identity(self._request(s, MODEL_REQUEST, 0.8))
        return status, maker, model

    def send(self, job: bytes) -> str:
        with self._connect() as s:
            status = parse_status(self._request(s, STATUS_REQUEST, 1.5))
            if status == "OFFLINE":
                raise PrinterError("the printer is offline (out of paper or the lid is open?)")
            s.settimeout(30)
            try:
                s.sendall(job)
                s.shutdown(socket.SHUT_WR)
            except OSError as e:
                raise PrinterError(f"lost the printer while sending ({e})") from e
        return status


class UsbPrinter:
    """A USB printer through the kernel's usblp driver, e.g. /dev/usb/lp0."""

    def __init__(self, path: str):
        self.path = path

    def __str__(self) -> str:
        return f"usb {self.path}"

    def status(self) -> str:
        return "NO STATUS" if os.access(self.path, os.W_OK) else "OFFLINE"

    def send(self, job: bytes) -> str:
        try:
            with open(self.path, "wb", buffering=0) as f:
                f.write(job)
        except OSError as e:
            raise PrinterError(f"cannot write to {self.path} ({e})") from e
        return "NO STATUS"


class FilePrinter:
    """No printer: each fax is written to a folder as the PNG and the ESC/POS job."""

    def __init__(self, folder: str):
        self.folder = Path(folder).expanduser()

    def __str__(self) -> str:
        return f"file {self.folder}"

    def status(self) -> str:
        return "ONLINE"

    def send(self, job: bytes, name: str = "job") -> str:
        self.folder.mkdir(parents=True, exist_ok=True)
        (self.folder / f"{name}.bin").write_bytes(job)
        return "ONLINE"


def make_printer(cfg: dict):
    p = cfg.get("printer") or {}
    kind = p.get("type", "file")
    if kind == "network":
        return NetworkPrinter(p["address"])
    if kind == "usb":
        return UsbPrinter(p["address"])
    return FilePrinter(p.get("address") or str(STATE_DIR / "out"))


def scan_network(port: int = 9100) -> list[tuple[str, str, str | None, str | None]]:
    """TCP 9100 on every host of each local /24, 32 at a time; each that answers is identified."""
    from concurrent.futures import ThreadPoolExecutor

    own = set()
    out = subprocess.run(["hostname", "-I"], capture_output=True, text=True).stdout.split()
    for a in out:
        parts = a.split(".")
        if len(parts) == 4 and all(x.isdigit() for x in parts):
            own.add(a)
    hosts = set()
    for a in own:
        base, last = a.rsplit(".", 1)
        hosts |= {f"{base}.{n}" for n in range(1, 255)}
    hosts -= own
    hosts = sorted(hosts)

    def try_host(h: str):
        try:
            socket.create_connection((h, port), timeout=0.6).close()
        except OSError:
            return None
        try:
            return (h,) + NetworkPrinter(f"{h}:{port}").identify()
        except (PrinterError, OSError):
            return None

    with ThreadPoolExecutor(32) as ex:
        return [r for r in ex.map(try_host, hosts) if r]


def profile_for(maker: str | None, model: str | None) -> str:
    """ZYWELL or P80 is the NT-861; EPSON with a TM-m30III model (the TM-m30III-H too) the TM-m30III; else generic."""
    m = f"{maker or ''} {model or ''}".upper()
    if "ZYWELL" in m or "P80" in m:
        return "nt861"
    if "EPSON" in (maker or "").upper() and "TM-M30III" in (model or "").upper():
        return "tmm30iii"
    return "escpos80"


# ------------------------------------------------------------------ server


class ApiError(Exception):
    def __init__(self, status: int, code: str):
        super().__init__(f"{status} {code}")
        self.status = status
        self.code = code


class Api:
    def __init__(self, server: str, token: str | None = None):
        self.server = server.rstrip("/")
        self.token = token

    def request(self, method: str, path: str, body=None, expect=(200,), timeout: float = 30, raw: bool = False):
        data = None
        headers = {"User-Agent": USER_AGENT, "Accept": "application/json"}
        if body is not None:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        if self.token:
            headers["Authorization"] = f"Bearer {self.token}"
        req = urllib.request.Request(self.server + path, data=data, method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                status, payload, hdrs = r.status, r.read(), r.headers
        except urllib.error.HTTPError as e:
            status, payload, hdrs = e.code, e.read(), e.headers
        if status not in expect:
            try:
                code = json.loads(payload).get("error", "")
            except (ValueError, AttributeError):
                code = payload[:80].decode("utf-8", "replace")
            raise ApiError(status, code)
        if raw:
            return status, payload, hdrs
        return status, (json.loads(payload) if payload.strip() else None), hdrs


# ------------------------------------------------------------------ renderer


class Renderer:
    """The server's renderer page in headless Chromium, driven over the DevTools protocol."""

    def __init__(self, server: str, chromium: str | None = None):
        self.url = server.rstrip("/") + "/render/"
        self.chromium = chromium or shutil.which("chromium") or shutil.which("chromium-browser") or shutil.which("google-chrome")
        if not self.chromium:
            raise RuntimeError("Chromium not found: apt install chromium")
        self.proc = None
        self.ws = None
        self.profile = None
        self._id = 0

    def start(self) -> None:
        import websocket  # python3-websocket

        self.profile = tempfile.mkdtemp(prefix="facsimile-chromium-")
        self.proc = subprocess.Popen(
            [self.chromium, "--headless=new", "--remote-debugging-port=0", f"--user-data-dir={self.profile}",
             "--no-first-run", "--no-default-browser-check", "--disable-gpu", "--hide-scrollbars",
             "--force-device-scale-factor=1", "--mute-audio", "--disable-extensions",
             # Without a desktop session, Chromium's cookie store waits forever on the keyring over
             # D-Bus and no http(s) request ever starts. The renderer keeps no secrets.
             "--password-store=basic", "--disable-background-networking", "about:blank"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        port_file = Path(self.profile) / "DevToolsActivePort"
        for _ in range(300):
            if port_file.exists() and port_file.read_text().strip():
                break
            if self.proc.poll() is not None:
                raise RuntimeError("Chromium exited at start")
            time.sleep(0.1)
        else:
            raise RuntimeError("Chromium did not open its DevTools port in 30 s")
        port = int(port_file.read_text().split()[0])
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/list", timeout=5) as r:
            pages = [t for t in json.load(r) if t.get("type") == "page"]
        self.ws = websocket.create_connection(pages[0]["webSocketDebuggerUrl"], timeout=60, suppress_origin=True)
        self.call("Page.enable")
        self.call("Runtime.enable")

    def stop(self) -> None:
        try:
            if self.ws:
                self.ws.close()
        except Exception:
            pass
        if self.proc and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(5)
            except subprocess.TimeoutExpired:
                self.proc.kill()
        if self.profile:
            shutil.rmtree(self.profile, ignore_errors=True)
        self.proc = self.ws = self.profile = None

    def alive(self) -> bool:
        return self.proc is not None and self.proc.poll() is None

    def call(self, method: str, **params):
        self._id += 1
        mid = self._id
        self.ws.send(json.dumps({"id": mid, "method": method, "params": params}))
        while True:
            msg = json.loads(self.ws.recv())
            if msg.get("id") == mid:
                if "error" in msg:
                    raise RuntimeError(f"{method}: {msg['error'].get('message')}")
                return msg.get("result", {})

    def _wait_ready(self, timeout: float = 30) -> None:
        end = time.time() + timeout
        while time.time() < end:
            r = self.call("Runtime.evaluate", expression="document.readyState === 'complete' && !!window.facsimile", returnByValue=True)
            if r.get("result", {}).get("value") is True:
                return
            time.sleep(0.1)
        raise RuntimeError(f"the renderer at {self.url} did not load")

    def render(self, transmission: dict, photos: list[str], dots: int):
        """Returns a 1-bit PIL image `dots` wide: black is ink."""
        from PIL import Image

        if not self.alive():
            self.stop()
            self.start()
        self.call("Emulation.setDeviceMetricsOverride", width=dots, height=64, deviceScaleFactor=1, mobile=False)
        self.call("Page.navigate", url=self.url)
        self._wait_ready()
        expr = f"window.facsimile.render({json.dumps(transmission)}, {json.dumps({'dots': dots, 'photos': photos})})"
        r = self.call("Runtime.evaluate", expression=expr, awaitPromise=True, returnByValue=True)
        if "exceptionDetails" in r:
            d = r["exceptionDetails"]
            raise RuntimeError("render() failed: " + (d.get("exception", {}).get("description") or d.get("text", "")))
        size = r["result"]["value"]
        width, height = int(size["width"]), int(size["height"])
        if width <= 0 or height <= 0:
            raise RuntimeError("render() returned no usable size")
        self.call("Emulation.setDeviceMetricsOverride", width=width, height=height, deviceScaleFactor=1, mobile=False)
        shot = self.call("Page.captureScreenshot", format="png", captureBeyondViewport=True,
                         clip={"x": 0, "y": 0, "width": width, "height": height, "scale": 1})
        img = Image.open(io.BytesIO(base64.b64decode(shot["data"]))).convert("L")
        if img.size != (width, height):
            img = img.resize((width, height), Image.Resampling.BOX)
        # As Threshold.kt: at or above 128 is white. In mode "1" a set bit is white, so ink is
        # mapped to 255 here and the packed bytes come out with 1 = black, as ESC/POS wants.
        return img.point(lambda v: 255 if v < 128 else 0, mode="1")


def ink_rows(ink) -> tuple[bytes, int]:
    """Packed rows of a 1-bit ink image (1 = black), MSB the leftmost dot."""
    return ink.tobytes(), ink.size[1]


def paper_png(ink) -> bytes:
    """The ink image as the sheet looks: black on white."""
    from PIL import ImageOps

    buf = io.BytesIO()
    ImageOps.invert(ink.convert("L")).convert("1").save(buf, "PNG")
    return buf.getvalue()


def data_url(payload: bytes, content_type: str | None) -> str:
    return f"data:{content_type or 'application/octet-stream'};base64,{base64.b64encode(payload).decode()}"


# ------------------------------------------------------------------ config


def load_config() -> dict:
    if not CONFIG_PATH.exists():
        sys.exit(f"No machine yet: run `facsimile-pi claim` first ({CONFIG_PATH}).")
    return json.loads(CONFIG_PATH.read_text())


def save_config(cfg: dict) -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    tmp = CONFIG_PATH.with_suffix(".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(cfg, f, indent=2)
        f.write("\n")
    os.replace(tmp, CONFIG_PATH)


def profile_of(cfg: dict) -> Profile:
    return PROFILES[(cfg.get("printer") or {}).get("profile", "nt861")]


def job_for(rows: bytes, height: int, profile: Profile, p: dict) -> bytes:
    """The job with the printer's switches; rotate and bands default to the model's."""
    return EscPos.job(rows, height, profile, cut=p.get("cut", True), beep=p.get("beep", False),
                      rotate=p.get("rotate", profile.rotates), bands=p.get("bands", profile.bands_by_default))


# ------------------------------------------------------------------ the station


class Station:
    def __init__(self, cfg: dict, once: bool = False):
        self.cfg = cfg
        self.once = once
        self.api = Api(cfg["server"], cfg["token"])
        self.printer = make_printer(cfg)
        self.profile = profile_of(cfg)
        self.renderer = Renderer(cfg["server"], cfg.get("chromium"))
        self.done_path = STATE_DIR / "printed.json"
        self.done: dict[str, float] = json.loads(self.done_path.read_text()) if self.done_path.exists() else {}
        self.cut_short = False
        self.stopping = False

    def remember(self, tid: str) -> None:
        now = time.time()
        self.done[tid] = now
        # A fax is held 99 hours at most, so nothing older can come back.
        self.done = {k: v for k, v in self.done.items() if now - v < 100 * 3600}
        STATE_DIR.mkdir(parents=True, exist_ok=True)
        self.done_path.write_text(json.dumps(self.done))

    def wait_for_printer(self) -> None:
        delay = 5
        while not self.stopping:
            status = self.printer.status()
            if status != "OFFLINE":
                return
            log(f"Printer {self.printer}: OFFLINE; trying again in {delay} s")
            time.sleep(delay)
            delay = min(60, delay * 2)

    def handle(self, t: dict) -> None:
        tid = t["id"]
        n = t.get("photos") or 0
        n = n if isinstance(n, int) else len(n)
        log(f"Transmission {tid} ref {t.get('ref') or '-'} from {(t.get('from') or {}).get('name', '?')}, {n} photos")
        if tid in self.done:
            # Printed before but the confirmation was lost: confirm again, print nothing.
            try:
                self.api.request("POST", f"/v1/transmissions/{tid}/printed", expect=(200, 204))
                log(f"Transmission {tid} already printed; confirmed again")
            except (ApiError, OSError) as e:
                log(f"Transmission {tid} already printed; could not confirm again: {e}")
            return
        try:
            photos = []
            for i in range(n):
                _, payload, hdrs = self.api.request("GET", f"/v1/transmissions/{tid}/photos/{i}", raw=True)
                photos.append(data_url(payload, hdrs.get("Content-Type")))
            started = time.time()
            ink = self.renderer.render(t, photos, self.profile.dots)
            rows, height = ink_rows(ink)
            log(f"Rendered {ink.size[0]}x{height} in {time.time() - started:.1f} s")
            if self.cfg.get("keep_png", True):
                out = STATE_DIR / "faxes"
                out.mkdir(parents=True, exist_ok=True)
                (out / f"{tid}.png").write_bytes(paper_png(ink))
            p = self.cfg.get("printer") or {}
            job = job_for(rows, height, self.profile, p)
            if self.cut_short:
                job = EscPos.FINISH_CUT_SHORT + job
            started = time.time()
            if isinstance(self.printer, FilePrinter):
                self.printer.send(job, tid)
                (self.printer.folder / f"{tid}.png").write_bytes(paper_png(ink))
            else:
                try:
                    self.printer.send(job)
                    self.cut_short = False
                except PrinterError:
                    self.cut_short = True
                    raise
            secs = time.time() - started
            log(f"Job {self.profile.name}: {len(job)} bytes, {height} rows, "
                f"{'stored-bands' if self.profile.stored_bands and p.get('bands', self.profile.bands_by_default) else 'legacy'}, {str(self.printer).split()[0]}, {secs:.2f} s")
            self.remember(tid)
            self.api.request("POST", f"/v1/transmissions/{tid}/printed", expect=(200, 204))
            log(f"Confirmed {tid} printed")
        except Exception as e:  # noqa: BLE001 - any failure goes back to the server's queue
            reason = str(e) or type(e).__name__
            log(f"Transmission {tid} failed: {reason}")
            try:
                self.api.request("POST", f"/v1/transmissions/{tid}/failed", {"reason": reason[:200]}, expect=(200, 204))
            except Exception as e2:  # noqa: BLE001
                log(f"Could not report failed: {e2}")
            time.sleep(10)

    def run(self) -> None:
        log(f"facsimile-pi {VERSION}: machine {self.cfg['id']} ({self.cfg.get('name')}), "
            f"printer {self.printer} ({self.profile.name}, {self.profile.dots} dots), server {self.cfg['server']}")
        self.renderer.start()
        backoff = 1
        try:
            while not self.stopping:
                self.wait_for_printer()
                try:
                    status, t, hdrs = self.api.request(
                        "GET", f"/v1/machines/{self.cfg['id']}/poll?wait={0 if self.once else POLL_WAIT}",
                        expect=(200, 204), timeout=POLL_WAIT + 20)
                    backoff = 1
                except (ApiError, OSError) as e:
                    if isinstance(e, ApiError) and e.status == 401:
                        sys.exit("The server refused this machine's token (401). Claim it again.")
                    log(f"Poll failed: {e}; again in {backoff} s")
                    time.sleep(backoff)
                    backoff = min(60, backoff * 2)
                    continue
                handle = hdrs.get("Facsimile-Handle")
                if handle and handle != self.cfg.get("handle"):
                    self.cfg["handle"] = handle
                    save_config(self.cfg)
                    log(f"Learned handle {handle}")
                if status == 204 or not t:
                    if self.once:
                        return
                    continue
                self.handle(t)
        finally:
            self.renderer.stop()


# ------------------------------------------------------------------ commands


def cmd_claim(a) -> None:
    api = Api(a.server, a.token)
    width = PROFILES[a.profile].dots
    body = {"name": a.name, "number": a.address, "kind": "bridge", "width": width}
    if not a.token:
        status, resp, _ = api.request("POST", "/api/v1/verifications", {"number": a.address}, expect=(200, 202))
        if not (status == 200 and resp and resp.get("codeRequired") is False):
            code = a.code or input(f"Code sent to {a.address}: ").strip()
            body["code"] = code
    _, m, _ = api.request("POST", "/api/v1/machines", body, expect=(201,))
    cfg = {"server": a.server.rstrip("/"), "id": m["id"], "token": m["token"], "name": m["name"],
           "number": m["number"], "handle": m.get("handle"), "width": m["width"],
           "printer": {"type": "file", "address": str(STATE_DIR / "out"), "profile": a.profile, "cut": True, "beep": False}}
    if CONFIG_PATH.exists():
        cfg["printer"] = json.loads(CONFIG_PATH.read_text()).get("printer", cfg["printer"])
    save_config(cfg)
    print(f"Claimed {m['name']} on {m['number']} as machine {m['id']}, handle ~{m.get('handle')}.")
    print(f"Saved to {CONFIG_PATH}. Set the printer with `facsimile-pi printer`.")


def cmd_printer(a) -> None:
    cfg = load_config()
    p = cfg.get("printer") or {}
    if a.type:
        p["type"] = a.type
        p["address"] = a.address or (str(STATE_DIR / "out") if a.type == "file" else None)
        if a.type != "file" and not a.address:
            sys.exit("A network or USB printer needs an address: host[:port] or /dev/usb/lp0")
    if a.profile:
        p["profile"] = a.profile
    for k in ("cut", "beep", "rotate", "bands"):
        v = getattr(a, k)
        if v is not None:
            p[k] = v == "on"
    if a.type == "network" and not a.profile:
        try:
            status, maker, model = NetworkPrinter(p["address"]).identify()
            p["profile"] = profile_for(maker, model)
            print(f"{p['address']}: {status}, {maker or '?'} {model or '?'} -> {PROFILES[p['profile']].name}")
        except PrinterError as e:
            print(f"Could not identify the printer: {e}")
    cfg["printer"] = p
    save_config(cfg)
    print(json.dumps(p, indent=2))


def cmd_scan(a) -> None:
    found = scan_network()
    if not found:
        print("No printer answered on TCP 9100.")
    for host, status, maker, model in sorted(found, key=lambda r: tuple(int(x) for x in r[0].split("."))):
        print(f"{host}:9100  {status:9}  {maker or '?'} {model or '?'}  -> profile {profile_for(maker, model)}")


def cmd_status(a) -> None:
    cfg = load_config()
    printer = make_printer(cfg)
    shown = {k: v for k, v in cfg.items() if k != "token"}
    print(json.dumps(shown, indent=2))
    print(f"Printer {printer}: {printer.status()}")
    _, j, _ = Api(cfg["server"], cfg["token"]).request("GET", f"/v1/machines/{cfg['id']}/journal")
    print(f"Journal: {len(j.get('transmissions', []))} faxes held on the server")


def cmd_run(a) -> None:
    station = Station(load_config(), once=a.once)

    def stop(*_):
        station.stopping = True
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, stop)
    try:
        station.run()
    except KeyboardInterrupt:
        log("Stopped")


def cmd_render(a) -> None:
    """Renders a transmission JSON file to a PNG at the printer's width, without the server's queue."""
    cfg = json.loads(CONFIG_PATH.read_text()) if CONFIG_PATH.exists() else {}
    server = a.server or cfg.get("server", DEFAULT_SERVER)
    t = json.loads(Path(a.transmission).read_text())
    photos = [data_url(Path(p).read_bytes(), "image/" + Path(p).suffix.lstrip(".").replace("jpg", "jpeg")) for p in a.photo]
    dots = a.dots or (profile_of(cfg).dots if cfg else 576)
    r = Renderer(server, cfg.get("chromium"))
    r.start()
    try:
        started = time.time()
        ink = r.render(t, photos, dots)
    finally:
        r.stop()
    if a.out:
        Path(a.out).write_bytes(paper_png(ink))
        print(f"{a.out}: {ink.size[0]}x{ink.size[1]} in {time.time() - started:.1f} s")
    if a.print:
        p = cfg.get("printer") or {}
        printer = make_printer(cfg) if cfg else FilePrinter(str(STATE_DIR / "out"))
        rows, height = ink_rows(ink)
        job = job_for(rows, height, profile_of(cfg) if cfg else PROFILES["nt861"], p)
        started = time.time()
        status = printer.send(job)
        print(f"Printed on {printer}: {len(job)} bytes, {height} rows, {time.time() - started:.2f} s, status {status}")


def escape(s: str) -> str:
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")


def cmd_send(a) -> None:
    """Sends a text fax, as the apps' Payload builds it."""
    cfg = load_config()
    parts = [f'<article data-form="{escape(a.form)}">' if a.form else "<article>"]
    if a.re:
        parts.append(f"<h1>{escape(a.re)}</h1>")
    for para in [p for p in a.text.replace("\r\n", "\n").split("\n\n") if p.strip()]:
        parts.append("<p>" + "<br>".join(escape(line) for line in para.strip().split("\n")) + "</p>")
    parts.append("</article>")
    body = {"id": str(uuid.uuid4()), "to": a.to, "html": "\n".join(parts), "photos": []}
    _, r, _ = Api(cfg["server"], cfg["token"]).request("POST", "/api/v1/faxes", body, expect=(200, 201))
    print(json.dumps(r, indent=2))


def main(argv=None) -> None:
    ap = argparse.ArgumentParser(prog="facsimile-pi", description="A Facsimile machine that prints on a receipt printer.")
    ap.add_argument("--version", action="version", version=VERSION)
    sub = ap.add_subparsers(dest="cmd", required=True)

    c = sub.add_parser("claim", help="claim this Pi as a machine on an address")
    c.add_argument("address", help="the email address (or E.164 number) faxes come to")
    c.add_argument("--name", default=socket.gethostname().upper()[:32], help="the machine's name (default: the hostname)")
    c.add_argument("--code", help="the code sent to the address (asked for when not given)")
    c.add_argument("--token", help="join with the token of a machine already on the address, no code")
    c.add_argument("--profile", choices=PROFILES, default="nt861")
    c.add_argument("--server", default=DEFAULT_SERVER)
    c.set_defaults(fn=cmd_claim)

    c = sub.add_parser("printer", help="set the printer")
    c.add_argument("type", nargs="?", choices=["network", "usb", "file"])
    c.add_argument("address", nargs="?", help="host[:port] for network, a device for usb, a folder for file")
    c.add_argument("--profile", choices=PROFILES)
    c.add_argument("--cut", choices=["on", "off"])
    c.add_argument("--beep", choices=["on", "off"])
    c.add_argument("--rotate", choices=["on", "off"], help="turn the fax 180° (default: on for the NT-861)")
    c.add_argument("--bands", choices=["on", "off"], help="stored bands (GS ( L) where the model takes them; off: GS v 0")
    c.set_defaults(fn=cmd_printer)

    sub.add_parser("scan", help="find ESC/POS printers on TCP 9100 on the local /24").set_defaults(fn=cmd_scan)
    sub.add_parser("status", help="show the machine, the printer's status and the journal").set_defaults(fn=cmd_status)

    c = sub.add_parser("run", help="poll, render, print and confirm, until stopped")
    c.add_argument("--once", action="store_true", help="print what is queued now, then exit")
    c.set_defaults(fn=cmd_run)

    c = sub.add_parser("render", help="render a transmission JSON file to a PNG, or print it with --print")
    c.add_argument("transmission")
    c.add_argument("out", nargs="?")
    c.add_argument("--print", action="store_true", help="print it on the configured printer too")
    c.add_argument("--photo", action="append", default=[])
    c.add_argument("--dots", type=int)
    c.add_argument("--server")
    c.set_defaults(fn=cmd_render)

    c = sub.add_parser("send", help="send a text fax")
    c.add_argument("to", nargs="+", help="addresses or ~handles")
    c.add_argument("--re", help="the heading")
    c.add_argument("--text", required=True)
    c.add_argument("--form", help="the form, e.g. standard, stamp, addressed")
    c.set_defaults(fn=cmd_send)

    a = ap.parse_args(argv)
    try:
        a.fn(a)
    except ApiError as e:
        sys.exit(f"Server: {e}")
    except PrinterError as e:
        sys.exit(f"Printer: {e}")


if __name__ == "__main__":
    main()
