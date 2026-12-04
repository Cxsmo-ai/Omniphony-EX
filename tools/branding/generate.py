from pathlib import Path
from xml.etree import ElementTree as ET
import json

ROOT = Path(__file__).resolve().parents[2]
ASSETS = ROOT / "assets"
MANIFEST = ASSETS / "format-tags.json"
NS = "http://www.w3.org/2000/svg"
ET.register_namespace("", NS)

FONT = "-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif"


def sub(parent, tag, **attrs):
    return ET.SubElement(
        parent,
        f"{{{NS}}}{tag}",
        {k.replace("_", "-"): str(v) for k, v in attrs.items()},
    )


def badge_width(label: str, sub_label: str) -> int:
    # Deterministic optical width estimate (char width ~9.2px + padding + optional sub pill)
    main_w = max(58, int(len(label) * 9.5) + 28)
    if sub_label:
        sub_w = int(len(sub_label) * 6.8) + 20
        return main_w + sub_w + 10
    return main_w


def build_badge(entry: dict) -> ET.Element:
    label = entry["label"]
    sub_label = entry.get("sub", "")
    palette = entry["palette"]
    w = badge_width(label, sub_label)
    h = 32
    grad_id = f"rim-{entry['id']}"
    bg_id = f"bg-{entry['id']}"
    title_id = f"title-{entry['id']}"

    svg = ET.Element(
        f"{{{NS}}}svg",
        {
            "viewBox": f"0 0 {w} {h}",
            "width": str(w),
            "height": str(h),
            "role": "img",
            "aria-labelledby": title_id,
        },
    )
    t = sub(svg, "title", id=title_id)
    t.text = f"{label} ({sub_label})" if sub_label else label

    defs = sub(svg, "defs")
    rim = sub(defs, "linearGradient", id=grad_id, x1="0%", y1="0%", x2="100%", y2="0%")
    n = max(1, len(palette) - 1)
    for idx, color in enumerate(palette):
        pct = round((idx / n) * 100) if len(palette) > 1 else 0
        sub(rim, "stop", offset=f"{pct}%", stop_color=color)

    bg = sub(defs, "linearGradient", id=bg_id, x1="0%", y1="0%", x2="0%", y2="100%")
    sub(bg, "stop", offset="0%", stop_color="#111827")
    sub(bg, "stop", offset="100%", stop_color="#090d16")

    # Outer gradient-rimmed dark pill (legible on both GitHub light & dark themes)
    sub(
        svg,
        "rect",
        x="1",
        y="1",
        width=str(w - 2),
        height=str(h - 2),
        rx="8",
        fill=f"url(#{bg_id})",
        stroke=f"url(#{grad_id})",
        stroke_width="1.6",
    )

    if sub_label:
        sub_w = int(len(sub_label) * 6.8) + 16
        main_cx = (w - sub_w - 6) / 2
        txt = sub(
            svg,
            "text",
            x=f"{main_cx:.1f}",
            y="20.5",
            text_anchor="middle",
            fill="#f8fafc",
            font_family=FONT,
            font_size="12",
            font_weight="700",
            letter_spacing="0.8",
        )
        txt.text = label

        pill_x = w - sub_w - 5
        sub(
            svg,
            "rect",
            x=str(pill_x),
            y="6",
            width=str(sub_w),
            height="20",
            rx="5",
            fill="#1e293b",
            fill_opacity="0.85",
        )
        sub_txt = sub(
            svg,
            "text",
            x=f"{pill_x + sub_w / 2:.1f}",
            y="19.5",
            text_anchor="middle",
            fill=palette[0],
            font_family=FONT,
            font_size="9.5",
            font_weight="700",
            letter_spacing="0.5",
        )
        sub_txt.text = sub_label
    else:
        txt = sub(
            svg,
            "text",
            x=f"{w / 2:.1f}",
            y="20.5",
            text_anchor="middle",
            fill="#f8fafc",
            font_family=FONT,
            font_size="12",
            font_weight="700",
            letter_spacing="0.9",
        )
        txt.text = label

    return svg


def main() -> None:
    data = json.loads(MANIFEST.read_text(encoding="utf-8"))
    for entry in data["formats"]:
        out_dir = ASSETS / "formats" / entry["category"]
        out_dir.mkdir(parents=True, exist_ok=True)
        out_file = out_dir / f"{entry['id']}.svg"
        tree = ET.ElementTree(build_badge(entry))
        ET.indent(tree, space="  ")
        tree.write(out_file, encoding="utf-8", xml_declaration=False)
    print(f"Generated {len(data['formats'])} SVG format tags.")


if __name__ == "__main__":
    main()
