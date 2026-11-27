import ctypes
import math
import sys
from pathlib import Path

ORENDER_DLL = r"C:\OmniFusion-Standalone\mpv\orender.dll"
BRIDGE_DLL = r"C:\OmniFusion\modules\avs3a\av3a_bridge\target\release\av3a_bridge.dll"
CONFIG_YAML = r"C:\OmniFusion-Standalone\config\omniphony\config.yaml"
TEST_AV3A = r"C:\OmniFusion\modules\avs3a\avs3a-rust\tests\fixtures\test.av3a"


class OrenderConfig(ctypes.Structure):
    _fields_ = [
        ("sample_rate", ctypes.c_uint32),
        ("config_yaml_path", ctypes.c_char_p),
        ("speaker_layout_path", ctypes.c_char_p),
        ("bridge_path", ctypes.c_char_p),
        ("codec", ctypes.c_char_p),
        ("osc_enabled", ctypes.c_int),
        ("osc_port_in", ctypes.c_uint16),
        ("osc_port_out", ctypes.c_uint16),
        ("osc_bind", ctypes.c_char_p),
        ("osc_host", ctypes.c_char_p),
    ]


def main() -> int:
    dll = ctypes.CDLL(ORENDER_DLL)

    dll.orender_create.argtypes = [ctypes.POINTER(OrenderConfig)]
    dll.orender_create.restype = ctypes.c_void_p
    dll.orender_destroy.argtypes = [ctypes.c_void_p]
    dll.orender_destroy.restype = None
    dll.orender_set_channel_mode.argtypes = [ctypes.c_void_p, ctypes.c_int]
    dll.orender_set_channel_mode.restype = None
    dll.orender_channel_count.argtypes = [ctypes.c_void_p]
    dll.orender_channel_count.restype = ctypes.c_uint32
    dll.orender_output_sample_rate.argtypes = [ctypes.c_void_p]
    dll.orender_output_sample_rate.restype = ctypes.c_uint32
    dll.orender_has_objects.argtypes = [ctypes.c_void_p]
    dll.orender_has_objects.restype = ctypes.c_int
    dll.orender_object_count.argtypes = [ctypes.c_void_p]
    dll.orender_object_count.restype = ctypes.c_int
    dll.orender_source_label.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
    dll.orender_source_label.restype = ctypes.c_uint32
    dll.orender_process.argtypes = [
        ctypes.c_void_p,
        ctypes.POINTER(ctypes.c_uint8),
        ctypes.c_size_t,
        ctypes.c_int64,
        ctypes.POINTER(ctypes.c_float),
        ctypes.c_size_t,
        ctypes.POINTER(ctypes.c_size_t),
        ctypes.POINTER(ctypes.c_uint32),
        ctypes.POINTER(ctypes.c_int64),
    ]
    dll.orender_process.restype = ctypes.c_int

    cfg = OrenderConfig(
        sample_rate=48000,
        config_yaml_path=CONFIG_YAML.encode("utf-8"),
        speaker_layout_path=None,
        bridge_path=BRIDGE_DLL.encode("utf-8"),
        codec=b"av3a",
        osc_enabled=0,
        osc_port_in=0,
        osc_port_out=0,
        osc_bind=None,
        osc_host=None,
    )

    renderer = dll.orender_create(ctypes.byref(cfg))
    if not renderer:
        print("FAIL: orender_create returned NULL")
        return 1

    try:
        # Force spatial mode (1) so channel-based AV3A also renders through orender
        dll.orender_set_channel_mode(renderer, 1)

        raw = Path(TEST_AV3A).read_bytes()
        out_cap = 16384 * 16
        out_buf = (ctypes.c_float * out_cap)()
        out_frames = ctypes.c_size_t(0)
        out_channels = ctypes.c_uint32(0)
        out_pts = ctypes.c_int64(0)

        total_frames = 0
        sum_sq = 0.0
        total_samples = 0
        chunk_size = 512
        for off in range(0, len(raw), chunk_size):
            chunk = raw[off : off + chunk_size]
            c_in = (ctypes.c_uint8 * len(chunk)).from_buffer_copy(chunk)
            rc = dll.orender_process(
                renderer,
                c_in,
                len(chunk),
                off * 100,
                out_buf,
                out_cap,
                ctypes.byref(out_frames),
                ctypes.byref(out_channels),
                ctypes.byref(out_pts),
            )
            if rc < 0:
                print(f"FAIL: orender_process returned {rc}")
                return 2
            n_frames = out_frames.value
            n_ch = out_channels.value
            if n_frames > 0:
                total_frames += n_frames
                count = n_frames * n_ch
                for i in range(count):
                    v = out_buf[i]
                    sum_sq += v * v
                total_samples += count

        label_buf = ctypes.create_string_buffer(256)
        dll.orender_source_label(renderer, label_buf, 256)
        rms = math.sqrt(sum_sq / max(total_samples, 1))
        print(
            f"OK: rendered {total_frames} frames, channels={out_channels.value}, "
            f"sample_rate={dll.orender_output_sample_rate(renderer)}, "
            f"has_objects={dll.orender_has_objects(renderer)}, "
            f"objects={dll.orender_object_count(renderer)}, "
            f"label={label_buf.value.decode('utf-8', 'replace')!r}, rms={rms:.6f}"
        )
        return 0 if total_frames > 0 and rms > 0.0 else 3
    finally:
        dll.orender_destroy(renderer)


if __name__ == "__main__":
    sys.exit(main())
