from pathlib import Path
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
ASSETS = ROOT / "assets"
NS = "http://www.w3.org/2000/svg"
FORBIDDEN_TAGS = {"script", "foreignObject", "image", "iframe", "object", "embed"}


def validate_svg(path: Path) -> None:
    raw = path.read_bytes()
    assert b"<!DOCTYPE" not in raw, f"DOCTYPE disallowed: {path}"
    assert b"<!ENTITY" not in raw, f"ENTITY disallowed: {path}"
    raw_no_ns = raw.replace(b"http://www.w3.org/2000/svg", b"")
    assert b"http://" not in raw_no_ns and b"https://" not in raw_no_ns, f"External URL in SVG: {path}"
    root = ET.fromstring(raw)
    assert root.tag == f"{{{NS}}}svg", f"Root must be SVG: {path}"
    assert root.attrib.get("viewBox"), f"Missing viewBox: {path}"
    for el in root.iter():
        local = el.tag.split("}")[-1]
        assert local not in FORBIDDEN_TAGS, f"Forbidden tag <{local}> in {path}"
        for k, v in el.attrib.items():
            assert not k.lower().startswith("on"), f"Event handler {k} in {path}"
            assert "javascript:" not in v.lower(), f"javascript: URI in {path}"


def main() -> None:
    svgs = sorted(ASSETS.rglob("*.svg"))
    assert svgs, "No SVGs found under assets/"
    for p in svgs:
        validate_svg(p)
    print(f"Validated {len(svgs)} SVG files cleanly.")


if __name__ == "__main__":
    main()
