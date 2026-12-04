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


def parse_udf_bdmv(src: IsoSource):
    """Parse UDF 2.50 Metadata Partition for BDMV playlists and M2TS stream extents."""
    avdp = src.read_range(256 * 2048, 2048)
    if struct.unpack_from("<H", avdp, 0)[0] != 2:
        raise RuntimeError("Not a valid UDF 2.50 Blu-ray image")
    mvds_len, mvds_loc = struct.unpack_from("<II", avdp, 16)
    vds = src.read_range(mvds_loc * 2048, mvds_len)

    part_start = None
    fsd_lba = None
    meta_file_lba = None
    vol_id = "BLU-RAY DISC"

    pos = 0
    while pos + 512 <= len(vds):
        tag = struct.unpack_from("<H", vds, pos)[0]
        if tag == 8:
            break
        if tag == 1:
            raw_vid = vds[pos + 24 : pos + 56]
            vid_len = raw_vid[31] if len(raw_vid) == 32 else 0
            if raw_vid and raw_vid[0] in (8, 16) and 1 < vid_len <= 31:
                payload = raw_vid[1:vid_len]
                vol_id = payload.decode("utf-16-be" if raw_vid[0] == 16 else "latin1", "replace").replace("\x00", "").strip() or vol_id
        elif tag == 5:
            part_start = struct.unpack_from("<I", vds, pos + 188)[0]
        elif tag == 6:
            _, fsd_lba, _ = struct.unpack_from("<IIH", vds, pos + 248)
            n_pm = struct.unpack_from("<I", vds, pos + 268)[0]
            pm_off = pos + 440
            for _ in range(n_pm):
                pm_type = vds[pm_off]
                pm_len = vds[pm_off + 1]
                if pm_type == 2 and pm_len == 64:
                    meta_file_lba = struct.unpack_from("<I", vds, pm_off + 40)[0]
                pm_off += pm_len
        pos += 2048

    if part_start is None or fsd_lba is None or meta_file_lba is None:
        raise RuntimeError("Missing UDF 2.50 metadata partition")

    mfe = src.read_range((part_start + meta_file_lba) * 2048, 2048)
    mfe_tag = struct.unpack_from("<H", mfe, 0)[0]
    mfe_off_ea = 168 if mfe_tag == 261 else 208
    l_ea, l_ad = struct.unpack_from("<II", mfe, mfe_off_ea)
    ad_off = mfe_off_ea + 8 + l_ea
    meta_buf = bytearray()
    for i in range(0, l_ad, 16):
        elen, elba, _ = struct.unpack_from("<IIH", mfe, ad_off + i)
        elen &= 0x3FFFFFFF
        if elen:
            meta_buf.extend(src.read_range((part_start + elba) * 2048, elen))

    def read_fe(lba: int, is_dir: bool = False):
        fe = meta_buf[lba * 2048 : (lba + 1) * 2048]
        ftag = struct.unpack_from("<H", fe, 0)[0]
        ad_type = struct.unpack_from("<H", fe, 18)[0] & 7
        info_len = struct.unpack_from("<Q", fe, 56)[0]
        off_ea = 168 if ftag == 261 else 208
        lea, lad = struct.unpack_from("<II", fe, off_ea)
        aoff = off_ea + 8 + lea
        if ad_type == 3:
            return bytes(fe[aoff : aoff + info_len]), info_len, []
        out = bytearray()
        exts = []
        step = 8 if ad_type == 0 else 16
        for i in range(0, lad, step):
            if ad_type == 0:
                ln, lb = struct.unpack_from("<II", fe, aoff + i)
                ep = 1 if is_dir else 0
            else:
                ln, lb, ep = struct.unpack_from("<IIH", fe, aoff + i)
            ln &= 0x3FFFFFFF
            if ln:
                if ep == 1:
                    out.extend(meta_buf[lb * 2048 : lb * 2048 + ln])
                else:
                    exts.append(((part_start + lb) * 2048, ln))
        return bytes(out[:info_len]), info_len, exts

    def parse_fid(data: bytes):
        p = 0
        res = {}
        while p + 38 <= len(data):
            if struct.unpack_from("<H", data, p)[0] != 257:
                break
            l_fi = data[p + 19]
            lba = struct.unpack_from("<I", data, p + 24)[0]
            l_iu = struct.unpack_from("<H", data, p + 36)[0]
            nr = data[p + 38 + l_iu : p + 38 + l_iu + l_fi]
            if nr:
                name = nr[1:].decode("utf-16-be" if nr[0] == 16 else "latin1", "replace")
                res[name] = lba
            p += ((38 + l_iu + l_fi + 3) // 4) * 4
        return res

    fsd = meta_buf[fsd_lba * 2048 : (fsd_lba + 1) * 2048]
    root_lba = struct.unpack_from("<I", fsd, 404)[0]
    root_d = parse_fid(read_fe(root_lba, True)[0])
    if "BDMV" not in root_d:
        raise RuntimeError("BDMV directory not found in UDF image")
    bdmv_d = parse_fid(read_fe(root_d["BDMV"], True)[0])
    pl_d = parse_fid(read_fe(bdmv_d["PLAYLIST"], True)[0])
    st_d = parse_fid(read_fe(bdmv_d["STREAM"], True)[0])

    # Try disc title from BDMV/META/DL/bdmt_eng.xml
    if "META" in bdmv_d:
        try:
            meta_d = parse_fid(read_fe(bdmv_d["META"], True)[0])
            if "DL" in meta_d:
                dl_d = parse_fid(read_fe(meta_d["DL"], True)[0])
                for xml_name in ("bdmt_eng.xml", "bdmt_zho.xml", "bdmt_jpn.xml"):
                    if xml_name in dl_d:
                        xdata, xsz, xexts = read_fe(dl_d[xml_name], False)
                        if not xdata and xexts:
                            xdata = src.read_range(xexts[0][0], xsz)
                        m = re.search(rb"<di:name>([^<]+)</di:name>", xdata)
                        if m:
                            vol_id = m.group(1).decode("utf-8", "replace").strip()
                            break
        except Exception:
            pass

    stream_extents = {}
    for sname, slba in st_d.items():
        if sname.lower().endswith(".m2ts"):
            _, ssz, sexts = read_fe(slba, False)
            if sexts:
                # Trim last extent to exact file size
                trimmed = []
                rem = ssz
                for off, ln in sexts:
                    take = min(rem, ln)
                    if take > 0:
                        trimmed.append((off, take))
                        rem -= take
                stream_extents[sname.lower()] = trimmed

    raw_titles = []
    seen_clips = set()
    for pname, plba in sorted(pl_d.items()):
        if not pname.lower().endswith(".mpls"):
            continue
        pdata, psz, pexts = read_fe(plba, False)
        if not pdata and pexts:
            pdata = src.read_range(pexts[0][0], psz)
        if pdata[:4] != b"MPLS":
            continue
        pl_pos, mark_pos = struct.unpack_from(">II", pdata, 8)
        n_items = struct.unpack_from(">H", pdata, pl_pos + 6)[0]
        p = pl_pos + 10
        clips = []
        dur_s = 0.0
        for _ in range(n_items):
            item_len = struct.unpack_from(">H", pdata, p)[0]
            clip_id = pdata[p + 2 : p + 7].decode("ascii", "ignore")
            in_t, out_t = struct.unpack_from(">II", pdata, p + 14)
            dur_s += max(0, out_t - in_t) / 45000.0
            clips.append(clip_id.lower() + ".m2ts")
            p += 2 + item_len
        n_marks = struct.unpack_from(">H", pdata, mark_pos + 4)[0] if mark_pos + 6 <= len(pdata) else 0
        # Skip massive BD-J still/loop playlists (>30 repeated items)
        if len(clips) > 30 or dur_s < 5.0:
            continue
        segs = []
        for c in clips:
            segs.extend(stream_extents.get(c, []))
        if not segs:
            continue
        clip_sig = tuple(clips)
        if clip_sig in seen_clips:
            continue
        seen_clips.add(clip_sig)
        raw_titles.append({
            "mpls": pname,
            "duration": round(dur_s, 1),
            "chapters": n_marks,
            "clips": clips,
            "segments": segs,
        })

    raw_titles.sort(key=lambda t: t["duration"], reverse=True)
    title_map = {}
    titles_meta = []
    for idx, t in enumerate(raw_titles[:24], start=1):
        title_map[idx] = t["segments"]
        role = "Main Feature" if idx == 1 else f"Bonus / Title {idx}"
        titles_meta.append({
            "id": idx,
            "mpls": t["mpls"],
            "label": role,
            "duration": t["duration"],
            "chapters": t["chapters"],
            "clips": t["clips"],
        })

    # Pick a rich animated menu background M2TS (prefer largest 10-150 MB clip, else any under 150 MB)
    menu_segments = []
    candidates = []
    for sname, segs in sorted(stream_extents.items()):
        tot = sum(sz for _, sz in segs)
        if 2 * 1024 * 1024 <= tot <= 150 * 1024 * 1024:
            candidates.append((tot, sname, segs))
    if candidates:
        candidates.sort(reverse=True)
        menu_segments = candidates[0][2]
    elif 1 in title_map:
        menu_segments = title_map[1][:1]

    return {
        "disc_type": "bluray",
        "volume_id": vol_id,
        "menu_segments": menu_segments,
        "vts_map": title_map,
        "titles": titles_meta,
        "buttons": [],
        "vts_count": len(title_map),
        "menu_width": 1920,
        "menu_height": 1080,
    }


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


def build_disc_layout(src: IsoSource):
    try:
        return build_dvd_layout(src)
    except Exception:
        return parse_udf_bdmv(src)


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
        "disc_type": "dvd",
        "volume_id": vol_id,
        "menu_segments": menu_segments or [],
        "vts_map": vts_map,
        "titles": [],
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
            if path in ("/menu.vob", "/menu.m2ts"):
                self._serve_segments(layout["menu_segments"], send_body=False)
            elif (path.startswith("/vts/") and path.endswith(".vob")) or (
                path.startswith("/bd/title/") and path.endswith(".m2ts")
            ):
                try:
                    raw = path[5:-4] if path.startswith("/vts/") else path[10:-5]
                    idx = int(raw)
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
                        "disc_type": layout.get("disc_type", "dvd"),
                        "volume_id": layout["volume_id"],
                        "buttons": layout["buttons"],
                        "titles": layout.get("titles", []),
                        "vts_count": layout["vts_count"],
                        "vts_ids": sorted(layout["vts_map"].keys()),
                        "menu_width": layout["menu_width"],
                        "menu_height": layout["menu_height"],
                    }
                )
            elif path in ("/menu.vob", "/menu.m2ts"):
                self._serve_segments(layout["menu_segments"], send_body=True)
            elif (path.startswith("/vts/") and path.endswith(".vob")) or (
                path.startswith("/bd/title/") and path.endswith(".m2ts")
            ):
                try:
                    raw = path[5:-4] if path.startswith("/vts/") else path[10:-5]
                    idx = int(raw)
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
    layout = build_disc_layout(src)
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
