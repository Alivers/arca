#!/usr/bin/env python3
"""Writes Arca's app icon source, `Resources/AppIcon.icon`.

The icon is an Icon Composer package (`icon.json` plus SVG layers), so macOS
renders it with Liquid Glass and its light, dark, tinted and clear appearances.
The artwork is an "A" shelter whose crossbar is a container: the frame and the
box are two glass layers on a neutral background, the box in the accent blue.

Pure Python, no packages. `scripts/build-app.sh` compiles the package with
`actool` (Xcode) into `Assets.car`. The committed `Resources/AppIcon.icns` is the
fallback for builds without Xcode; refresh it with `scripts/make-icon-fallback.sh`.
"""
import json
import shutil
from pathlib import Path

CANVAS = 1024


def rounded_polygon(points, radius):
    """SVG path for a polygon whose corners are rounded with circular arcs."""
    import math

    count = len(points)
    parts = []
    for i in range(count):
        prev, cur, nxt = points[i - 1], points[i], points[(i + 1) % count]
        v1 = (prev[0] - cur[0], prev[1] - cur[1])
        v2 = (nxt[0] - cur[0], nxt[1] - cur[1])
        l1, l2 = math.hypot(*v1), math.hypot(*v2)
        u1 = (v1[0] / l1, v1[1] / l1)
        u2 = (v2[0] / l2, v2[1] / l2)
        angle = math.acos(max(-1.0, min(1.0, u1[0] * u2[0] + u1[1] * u2[1])))
        inset = radius / math.tan(angle / 2)
        a = (cur[0] + u1[0] * inset, cur[1] + u1[1] * inset)
        b = (cur[0] + u2[0] * inset, cur[1] + u2[1] * inset)
        sweep = 1 if u1[0] * u2[1] - u1[1] * u2[0] < 0 else 0
        parts.append(f"{'L' if i else 'M'}{a[0]:.2f} {a[1]:.2f}")
        parts.append(f"A{radius} {radius} 0 0 {sweep} {b[0]:.2f} {b[1]:.2f}")
    return "".join(parts) + "Z"


def rounded_rect(x, y, w, h, r):
    def n(v):
        return f"{round(v, 2):g}"

    return (
        f"M{n(x + r)} {n(y)}H{n(x + w - r)}A{n(r)} {n(r)} 0 0 1 {n(x + w)} {n(y + r)}V{n(y + h - r)}"
        f"A{n(r)} {n(r)} 0 0 1 {n(x + w - r)} {n(y + h)}H{n(x + r)}A{n(r)} {n(r)} 0 0 1 {n(x)} {n(y + h - r)}"
        f"V{n(y + r)}A{n(r)} {n(r)} 0 0 1 {n(x + r)} {n(y)}Z"
    )


def scaled(points, factor):
    """Scales design points (drawn on the 824 pt icon body) about the canvas centre."""
    c = CANVAS / 2
    return [(c + (x - c) * factor, c + (y - c) * factor) for x, y in points]


# Designed on the 824 pt macOS icon body (100...924); Icon Composer's canvas is the body itself.
SCALE = 1.15
FRAME = rounded_polygon(
    scaled([(512, 206), (796, 796), (664, 796), (512, 478), (360, 796), (228, 796)], SCALE),
    34 * SCALE,
)
_bx, _by = scaled([(442, 470)], SCALE)[0]
BOX = rounded_rect(_bx, _by, 140 * SCALE, 140 * SCALE, 32 * SCALE)


def svg(path):
    # Layers are plain black shapes; icon.json gives each one its fill per appearance.
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{CANVAS}" height="{CANVAS}" '
        f'viewBox="0 0 {CANVAS} {CANVAS}"><path d="{path}" fill="#000000"/></svg>\n'
    )


def srgb(hex_color, alpha=1.0):
    r, g, b = (int(hex_color[i:i + 2], 16) / 255 for i in (1, 3, 5))
    return f"extended-srgb:{r:.5f},{g:.5f},{b:.5f},{alpha:.5f}"


def gradient(top, bottom):
    return {"linear-gradient": [srgb(top), srgb(bottom)], "orientation": {"start": {"x": 0.5, "y": 0}, "stop": {"x": 0.5, "y": 1}}}


ICON = {
    "fill-specializations": [
        {"value": gradient("#FFFFFF", "#E2E6EC")},
        {"appearance": "dark", "value": gradient("#262A31", "#0C0E12")},
    ],
    "groups": [
        {
            "name": "Container",
            "layers": [
                {
                    "name": "box",
                    "image-name": "box.svg",
                    "glass": True,
                    "fill-specializations": [
                        {"value": gradient("#3D8BFF", "#1F5FE0")},
                        {"appearance": "dark", "value": gradient("#5A9BFF", "#2A66E8")},
                        # Tinted and clear icons keep only luminance: the box stays the brightest part.
                        {"appearance": "tinted", "value": {"solid": "extended-gray:1.00000,1.00000"}},
                    ],
                }
            ],
            "shadow": {"kind": "neutral", "opacity": 0.5},
            "translucency": {"enabled": False, "value": 0.5},
        },
        {
            "name": "Shelter",
            "layers": [
                {
                    "name": "frame",
                    "image-name": "frame.svg",
                    "glass": True,
                    "fill-specializations": [
                        {"value": gradient("#3B4250", "#171B22")},
                        {"appearance": "dark", "value": gradient("#F4F6FA", "#C9CFDA")},
                        {"appearance": "tinted", "value": {"solid": "extended-gray:0.55000,1.00000"}},
                    ],
                }
            ],
            "shadow": {"kind": "neutral", "opacity": 0.5},
            "translucency": {"enabled": True, "value": 0.15},
        },
    ],
    "supported-platforms": {"squares": "shared"},
}


def main():
    root = Path(__file__).resolve().parent.parent
    package = root / "Resources" / "AppIcon.icon"
    if package.exists():
        shutil.rmtree(package)
    (package / "Assets").mkdir(parents=True)
    (package / "Assets" / "frame.svg").write_text(svg(FRAME))
    (package / "Assets" / "box.svg").write_text(svg(BOX))
    (package / "icon.json").write_text(json.dumps(ICON, indent=2) + "\n")
    print(f"Wrote {package.relative_to(root)}")


if __name__ == "__main__":
    main()
