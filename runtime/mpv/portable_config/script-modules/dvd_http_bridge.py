import http.client
import json
import os
import re
import ssl
import struct
import sys
import threading
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse


class IsoSource:
    """Random-access reader over a local file or HTTP(S) Range-capable ISO."""

    def __init__(self, target: str):
        self.target = target
        self.is_remote = target.startswith("http://") or target.startswith("https://")
        self.size = 0
        self._tls = threading.local()
        if not self.is_remote:
            self.size = os.path.getsize(target)
        else:
            self.parsed = urlparse(target)
            req = urllib.request.Request(target, method="HEAD")
            with urllib.request.urlopen(req, timeout=15) as resp:
                cl = resp.headers.get("Content-Length")
                self.size = int(cl) if cl else 0

    def _get_conn(self):
        conn = getattr(self._tls, "conn", None)
        if conn is None:
            if self.parsed.scheme == "https":
                conn = http.client.HTTPSConnection(
                    self.parsed.hostname,
                    self.parsed.port or 443,
                    timeout=15,
                    context=ssl.create_default_context(),
                )
            else:
                conn = http.client.HTTPConnection(
                    self.parsed.hostname, self.parsed.port or 80, timeout=15
                )
            self._tls.conn = conn
        return conn

    def open_range_stream(self, start: int, length: int):
        """Yield chunks from a single contiguous read (file or one upstream HTTP Range GET)."""
        if length <= 0:
            return
        if not self.is_remote:
            with open(self.target, "rb") as f:
                f.seek(start)
                left = length
                while left > 0:
                    chunk = f.read(min(262144, left))
                    if not chunk:
                        break
                    yield chunk
                    left -= len(chunk)
            return

        end = start + length - 1
        req = urllib.request.Request(
            self.target, headers={"Range": f"bytes={start}-{end}"}
        )
        with urllib.request.urlopen(req, timeout=20) as resp:
            left = length
            while left > 0:
                chunk = resp.read(min(262144, left))
                if not chunk:
                    break
                yield chunk
                left -= len(chunk)

    def read_range(self, start: int, length: int) -> bytes:
        if length <= 0:
            return b""
        if not self.is_remote:
            with open(self.target, "rb") as f:
                f.seek(start)
                return f.read(length)
        end = start + length - 1
        path = self.parsed.path + (f"?{self.parsed.query}" if self.parsed.query else "")
        for _ in range(2):
            conn = self._get_conn()
            try:
                conn.request("GET", path, headers={"Range": f"bytes={start}-{end}"})
                resp = conn.getresponse()
                data = resp.read()
                if resp.status in (200, 206):
                    return data
            except Exception:
                try:
                    conn.close()
                except Exception:
                    pass
                self._tls.conn = None
        req = urllib.request.Request(
            self.target, headers={"Range": f"bytes={start}-{end}"}
        )
        with urllib.request.urlopen(req, timeout=20) as resp:
            return resp.read()


def parse_iso9660_video_ts(src: IsoSource):
    """Return dict of VIDEO_TS filename -> (offset_bytes, size_bytes) and volume_id."""
    pvd = src.read_range(16 * 2048, 2048)
    if pvd[0:6] != b"\x01CD001":
        raise RuntimeError("Not a valid ISO9660 DVD image")
    vol_id = pvd[40:72].decode("ascii", errors="replace").strip()
    root_rec = pvd[156 : 156 + 34]
    root_lba = struct.unpack_from("<I", root_rec, 2)[0]
    root_size = struct.unpack_from("<I", root_rec, 10)[0]

    def parse_dir(lba: int, size: int):
        data = src.read_range(lba * 2048, size)
        pos = 0
        entries = {}
        while pos < len(data):
            rec_len = data[pos]
            if rec_len == 0:
                next_sec = ((pos // 2048) + 1) * 2048
                if next_sec >= len(data):
                    break
                pos = next_sec
                continue
            ext_lba = struct.unpack_from("<I", data, pos + 2)[0]
            data_len = struct.unpack_from("<I", data, pos + 10)[0]
            flags = data[pos + 25]
            name_len = data[pos + 32]
            name = data[pos + 33 : pos + 33 + name_len].decode("ascii", errors="replace")
            name = name.split(";")[0].upper()
            if name not in ("\x00", "\x01"):
                entries[name] = (ext_lba * 2048, data_len, bool(flags & 2))
            pos += rec_len
        return entries

    root = parse_dir(root_lba, root_size)
    if "VIDEO_TS" not in root:
        raise RuntimeError("VIDEO_TS directory not found in ISO")
    vt_off, vt_size, _ = root["VIDEO_TS"]
    vts_files = parse_dir(vt_off // 2048, vt_size)
    return vol_id, {k: (off, sz) for k, (off, sz, is_dir) in vts_files.items() if not is_dir}


def scan_pci_buttons(src: IsoSource, vob_off: int, vob_size: int):
    """Scan the start of a menu VOB for DVD PCI highlight button rectangles."""
    chunk_sz = min(vob_size, 8 * 1024 * 1024)
    data = src.read_range(vob_off, chunk_sz)
    idx = 0
    while True:
        idx = data.find(b"\x00\x00\x01\xbf", idx)
        if idx == -1 or idx + 7 >= len(data):
            break
        pkt_len = struct.unpack_from(">H", data, idx + 4)[0]
        substream = data[idx + 6]
        if substream == 0x00 and pkt_len >= 0x3D4 and idx + 6 + pkt_len <= len(data):
            pci = data[idx + 7 : idx + 6 + pkt_len]
            hli_ss = struct.unpack_from(">H", pci, 0x60)[0]
            if hli_ss != 0:
                btn_ns = pci[0x60 + 0x0E]
                btn_base = 0x60 + 0x16 + 0x18
                buttons = []
                for b in range(min(btn_ns, 36)):
                    off = btn_base + b * 18
                    b_data = pci[off : off + 18]
                    v_x = int.from_bytes(b_data[0:3], "big")
                    v_y = int.from_bytes(b_data[3:6], "big")
                    xs = (v_x >> 12) & 0x3FF
                    xe = v_x & 0x3FF
                    ys = (v_y >> 12) & 0x3FF
                    ye = v_y & 0x3FF
                    if xe > xs and ye > ys:
                        buttons.append(
                            {
                                "id": b + 1,
                                "x1": xs,
                                "y1": ys,
                                "x2": xe,
                                "y2": ye,
                                "up": b_data[6] & 0x3F,
                                "down": b_data[7] & 0x3F,
                                "left": b_data[8] & 0x3F,
                                "right": b_data[9] & 0x3F,
                            }
                        )
                if buttons:
                    return buttons
        idx += 4
    return []


def build_dvd_layout(src: IsoSource):
    vol_id, files = parse_iso9660_video_ts(src)

    # Group VTS_XX_1.VOB .. VTS_XX_9.VOB per titleset
    vts_map = {}
    for name, (off, sz) in sorted(files.items()):
        m = re.match(r"^VTS_(\d{2})_([1-9])\.VOB$", name)
        if m:
            vts_num = int(m.group(1))
            vts_map.setdefault(vts_num, []).append((off, sz))

    # Find menu VOB with PCI buttons (prefer VTS_01_0.VOB, fallback VIDEO_TS.VOB)
    menu_segments = None
    buttons = []
    for candidate in ("VIDEO_TS.VOB", "VTS_01_0.VOB"):
        if candidate in files:
            off, sz = files[candidate]
            btns = scan_pci_buttons(src, off, sz)
            if btns or menu_segments is None:
                menu_segments = [(off, sz)]
                buttons = btns
                if btns:
                    break

    # Map each button to its VTS stream (1..N)
    vts_nums = sorted(vts_map.keys())
    for i, btn in enumerate(buttons):
        btn["vts"] = vts_nums[i] if i < len(vts_nums) else (vts_nums[0] if vts_nums else 1)

    return {
        "volume_id": vol_id,
        "menu_segments": menu_segments or [],
        "vts_map": vts_map,
        "buttons": buttons,
        "vts_count": len(vts_nums),
        "menu_width": 720,
        "menu_height": 576,
    }


def read_segments(src: IsoSource, segments, start: int, length: int) -> bytes:
    """Read `length` bytes starting at `start` across concatenated ISO segments."""
    out = bytearray()
    cur = 0
    rem = length
    pos = start
    for seg_off, seg_sz in segments:
        if pos >= cur + seg_sz:
            cur += seg_sz
            continue
        in_seg = pos - cur
        take = min(rem, seg_sz - in_seg)
        out.extend(src.read_range(seg_off + in_seg, take))
        pos += take
        rem -= take
        cur += seg_sz
        if rem <= 0:
            break
    return bytes(out)


def make_handler(src: IsoSource, layout: dict, server_ref: list):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *args):
            pass

        def _send_json(self, obj):
            body = json.dumps(obj).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _serve_segments(self, segments, send_body: bool):
            total = sum(sz for _, sz in segments)
            if total == 0:
                self.send_error(404, "Empty stream")
                return
            rng = self.headers.get("Range")
            start, end = 0, total - 1
            status = 200
            if rng and rng.startswith("bytes="):
                spec = rng[6:].split(",")[0].strip()
                s_str, e_str = spec.split("-", 1)
                if s_str:
                    start = int(s_str)
                    end = int(e_str) if e_str else total - 1
                elif e_str:
                    suffix = int(e_str)
                    start = max(0, total - suffix)
                    end = total - 1
                end = min(end, total - 1)
                if start > end or start >= total:
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{total}")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                status = 206

            length = end - start + 1
            self.send_response(status)
            self.send_header("Content-Type", "video/mpeg")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(length))
            self.send_header("Connection", "close")
            if status == 206:
                self.send_header("Content-Range", f"bytes {start}-{end}/{total}")
            self.end_headers()
            self.close_connection = True

            if not send_body:
                return

            cur = 0
            pos = start
            left = length
            for seg_off, seg_sz in segments:
                if pos >= cur + seg_sz:
                    cur += seg_sz
                    continue
                in_seg = pos - cur
                take = min(left, seg_sz - in_seg)
                for data in src.open_range_stream(seg_off + in_seg, take):
                    try:
                        self.wfile.write(data)
                    except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
                        return
                pos += take
                left -= take
                cur += seg_sz
                if left <= 0:
                    break

        def do_HEAD(self):
            path = urlparse(self.path).path
            if path == "/menu.vob":
                self._serve_segments(layout["menu_segments"], send_body=False)
            elif path.startswith("/vts/") and path.endswith(".vob"):
                try:
                    idx = int(path[5:-4])
                except ValueError:
                    self.send_error(404)
                    return
                segs = layout["vts_map"].get(idx)
                if not segs:
                    self.send_error(404)
                    return
                self._serve_segments(segs, send_body=False)
            else:
                self.send_error(404)

        def do_GET(self):
            path = urlparse(self.path).path
            if path == "/info.json":
                self._send_json(
                    {
                        "volume_id": layout["volume_id"],
                        "buttons": layout["buttons"],
                        "vts_count": layout["vts_count"],
                        "vts_ids": sorted(layout["vts_map"].keys()),
                        "menu_width": layout["menu_width"],
                        "menu_height": layout["menu_height"],
                    }
                )
            elif path == "/menu.vob":
                self._serve_segments(layout["menu_segments"], send_body=True)
            elif path.startswith("/vts/") and path.endswith(".vob"):
                try:
                    idx = int(path[5:-4])
                except ValueError:
                    self.send_error(404)
                    return
                segs = layout["vts_map"].get(idx)
                if not segs:
                    self.send_error(404)
                    return
                self._serve_segments(segs, send_body=True)
            elif path == "/shutdown":
                self._send_json({"ok": True})
                threading.Thread(target=server_ref[0].shutdown, daemon=True).start()
            else:
                self.send_error(404)

    return Handler


def main():
    if len(sys.argv) < 2:
        print("Usage: dvd_http_bridge.py <iso_url_or_path> [port_file]", file=sys.stderr)
        sys.exit(2)

    target = sys.argv[1]
    port_file = sys.argv[2] if len(sys.argv) >= 3 else None
    src = IsoSource(target)
    layout = build_dvd_layout(src)
    server_ref = []
    handler = make_handler(src, layout, server_ref)
    httpd = ThreadingHTTPServer(("127.0.0.1", 0), handler)
    server_ref.append(httpd)
    port = httpd.server_address[1]
    if port_file:
        with open(port_file, "w", encoding="utf-8") as f:
            f.write(str(port))
    print(f"READY {port}", flush=True)
    httpd.serve_forever()


if __name__ == "__main__":
    main()
