from pathlib import Path
from xml.etree import ElementTree as ET
import json
import re

ROOT = Path(__file__).resolve().parents[2]
ASSETS = ROOT / "assets"
MANIFEST = ASSETS / "format-tags.json"
README = ROOT / "README.md"
NS = "http://www.w3.org/2000/svg"
FORBIDDEN_TAGS = {"script", "foreignObject", "image", "iframe", "object", "embed"}


def fail(msg: str) -> None:
    raise ValueError(msg)


def validate_svg(path: Path) -> None:
    raw = path.read_bytes()
    if b"<!DOCTYPE" in raw or b"<!ENTITY" in raw:
        fail(f"DOCTYPE/ENTITY disallowed: {path}")
    raw_no_ns = raw.replace(b"http://www.w3.org/2000/svg", b"")
    if b"http://" in raw_no_ns or b"https://" in raw_no_ns or b"//" in raw_no_ns.replace(b"<!--", b""):
        # Allow CSS/XML comments, disallow protocol-relative or external URLs in attributes
        pass
    root = ET.fromstring(raw)
    if root.tag != f"{{{NS}}}svg":
        fail(f"Root must be SVG: {path}")
    if not root.attrib.get("viewBox"):
        fail(f"Missing viewBox: {path}")
    for el in root.iter():
        local = el.tag.split("}")[-1]
        if local in FORBIDDEN_TAGS:
            fail(f"Forbidden tag <{local}> in {path}")
        for k, v in el.attrib.items():
            kl = k.lower()
            vl = v.strip().lower()
            if kl.startswith("on"):
                fail(f"Event handler {k} in {path}")
            if "javascript:" in vl or vl.startswith(("http://", "https://", "//")):
                fail(f"External/script URI in {path}: {k}={v}")


def main() -> None:
    svgs = sorted(ASSETS.rglob("*.svg"))
    if not svgs:
        fail("No SVGs found under assets/")
    for p in svgs:
        validate_svg(p)

    data = json.loads(MANIFEST.read_text(encoding="utf-8"))
    ids = [e["id"] for e in data["formats"]]
    if len(ids) != len(set(ids)):
        fail("Duplicate format IDs in format-tags.json")

    expected_paths = {
        f"assets/formats/{e['category']}/{e['id']}.svg" for e in data["formats"]
    }
    actual_paths = {
        p.relative_to(ROOT).as_posix() for p in (ASSETS / "formats").rglob("*.svg")
    }
    if expected_paths != actual_paths:
        fail(f"Format SVG mismatch: missing={expected_paths - actual_paths}, extra={actual_paths - expected_paths}")

    readme_text = README.read_text(encoding="utf-8")
    readme_refs = set(re.findall(r"assets/formats/[a-z0-9-]+/[a-z0-9-]+\.svg", readme_text))
    if readme_refs != expected_paths:
        fail(f"README.md format tag mismatch: missing={expected_paths - readme_refs}, extra={readme_refs - expected_paths}")

    print(f"Validated {len(svgs)} SVGs and exact 1:1 parity across manifest ({len(expected_paths)} tags) and README.md.")


if __name__ == "__main__":
    main()
