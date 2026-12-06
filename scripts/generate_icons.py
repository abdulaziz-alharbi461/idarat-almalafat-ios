"""
Generates `icon.png` (1024x1024 RGB) and the complete iOS `AppIcon.appiconset`
from verified real web assets of Arlecchino's Snezhnaya Pyro Vision pendant and
Crimson Moon motif (Genshin Impact).

Verified Source URLs:
1. 3D Pyro Vision Fan Art Render (DeviantArt - Anatoran, 1152x648 unwatermarked):
   https://www.deviantart.com/anatoran/art/Genshin-Impact%3A-Mondstadt-Pyro-Vision-V2-1240763451
2. Arlecchino's Snezhnaya Pyro Vision Pendant (Genshin Impact Wiki, transparent PNG):
   https://static.wikia.nocookie.net/gensin-impact/images/4/43/Vision_Snezhnaya_Pyro.png/revision/latest?cb=20250731014035
"""

from __future__ import annotations

import json
import math
from pathlib import Path
from PIL import Image, ImageChops, ImageDraw, ImageEnhance, ImageFilter

PROJECT_ROOT = Path(__file__).resolve().parent.parent
CANDIDATES_DIR = PROJECT_ROOT / "assets_src"

ICON_OUTPUT = PROJECT_ROOT / "icon.png"
APPICONSET_DIR = PROJECT_ROOT / "IdaratAlMalafat" / "Resources" / "Assets.xcassets" / "AppIcon.appiconset"


def build_master_icon() -> Image.Image:
    size = 1024
    # 1. Start with a rich Obsidian-Crimson radial backdrop inspired by Arlecchino's Crimson Moon
    canvas = Image.new("RGBA", (size, size), (9, 9, 14, 255))
    bg_draw = ImageDraw.Draw(canvas)

    cx, cy = size // 2, size // 2
    for r in range(520, 0, -4):
        t = 1.0 - (r / 520.0)
        red = int(12 + 125 * (t ** 2.1))
        green = int(10 + 8 * (t ** 2.6))
        blue = int(16 + 22 * (t ** 2.2))
        bg_draw.ellipse((cx - r, cy - r, cx + r, cy + r), fill=(red, green, blue, 255))

    # Subtle Crimson Moon eclipse ring behind the pendant
    ring_layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    rdraw = ImageDraw.Draw(ring_layer)
    rdraw.ellipse((142, 142, 882, 882), outline=(220, 24, 52, 130), width=6)
    rdraw.ellipse((166, 166, 858, 858), outline=(185, 192, 210, 65), width=2)
    ring_layer = ring_layer.filter(ImageFilter.GaussianBlur(1.5))
    canvas = Image.alpha_composite(canvas, ring_layer)

    # 2. Load the verified real 3D Pyro Vision fan art render (1152x648) & Snezhnaya Pyro Vision pendant
    fanart_path = CANDIDATES_DIR / "da_pendant_71.jpg"
    snezhnaya_path = CANDIDATES_DIR / "snezhnaya_pyro_vision.png"

    if fanart_path.exists():
        fanart = Image.open(fanart_path)
        fanart.seek(0)
        fanart_rgba = fanart.convert("RGBA")
        fw, fh = fanart_rgba.size
        # Center square crop around the 3D Vision pendant
        side = min(fw, fh)
        left = (fw - side) // 2
        top = (fh - side) // 2
        cropped = fanart_rgba.crop((left, top, left + side, top + side)).resize((860, 860), Image.Resampling.LANCZOS)

        # Extract mask from black background and shift outer frame subtly toward Arlecchino's metallic silver-crimson
        r_ch, g_ch, b_ch, _ = cropped.split()
        lum = ImageChops.lighter(r_ch, ImageChops.lighter(g_ch, b_ch))
        mask = lum.point(lambda p: 0 if p < 14 else min(255, int((p - 14) * 2.4)))
        mask = mask.filter(ImageFilter.GaussianBlur(1.2))

        # Smoothly blend from the fiery crimson Pyro orb (dist <= 198) to Fatui brushed metallic silver spikes (dist >= 250)
        styled = cropped.copy()
        px = styled.load()
        scx, scy = 430, 430
        for y in range(860):
            for x in range(860):
                pr, pg, pb, pa = px[x, y]
                dist = math.hypot(x - scx, y - scy)
                cr = min(255, int(pr * 1.08))
                cg = int(pg * 0.78)
                cb = int(pb * 0.84)

                avg = int(0.35 * pr + 0.42 * pg + 0.23 * pb)
                sr = min(255, int(avg * 0.96 + pr * 0.14))
                sg = min(255, int(avg * 0.95))
                sb = min(255, int(avg * 1.05))

                if dist <= 198:
                    px[x, y] = (cr, cg, cb, 255)
                elif dist >= 250:
                    px[x, y] = (sr, sg, sb, 255)
                else:
                    u = (dist - 198.0) / (250.0 - 198.0)
                    blend = u * u * (3.0 - 2.0 * u)
                    mr = int(cr * (1.0 - blend) + sr * blend)
                    mg = int(cg * (1.0 - blend) + sg * blend)
                    mb = int(cb * (1.0 - blend) + sb * blend)
                    px[x, y] = (mr, mg, mb, 255)

        styled.putalpha(mask)

        # Soft crimson drop glow behind pendant
        glow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        glow_mask = mask.resize((860, 860), Image.Resampling.LANCZOS).filter(ImageFilter.GaussianBlur(28))
        crimson_fill = Image.new("RGBA", (860, 860), (225, 18, 48, 175))
        crimson_fill.putalpha(glow_mask)
        glow.paste(crimson_fill, ((size - 860) // 2, (size - 860) // 2), crimson_fill)
        canvas = Image.alpha_composite(canvas, glow)

        pendant_layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        pendant_layer.paste(styled, ((size - 860) // 2, (size - 860) // 2), styled)
        canvas = Image.alpha_composite(canvas, pendant_layer)
    elif snezhnaya_path.exists():
        pendant = Image.open(snezhnaya_path).convert("RGBA").resize((760, 760), Image.Resampling.LANCZOS)
        layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        layer.paste(pendant, ((size - 760) // 2, (size - 760) // 2), pendant)
        canvas = Image.alpha_composite(canvas, layer)

    # Full-bleed opaque RGB per Apple HIG (iOS masks squircle automatically)
    final_rgb = canvas.convert("RGB")
    final_rgb = ImageEnhance.Sharpness(final_rgb).enhance(1.18)
    return final_rgb


def generate_ios_appiconset(master: Image.Image) -> None:
    APPICONSET_DIR.mkdir(parents=True, exist_ok=True)

    # Complete iOS / iPadOS / App Store icon matrix
    specs = [
        ("iphone", "20x20", "2x", 40, "Icon-20@2x.png"),
        ("iphone", "20x20", "3x", 60, "Icon-20@3x.png"),
        ("iphone", "29x29", "2x", 58, "Icon-29@2x.png"),
        ("iphone", "29x29", "3x", 87, "Icon-29@3x.png"),
        ("iphone", "40x40", "2x", 80, "Icon-40@2x.png"),
        ("iphone", "40x40", "3x", 120, "Icon-40@3x.png"),
        ("iphone", "60x60", "2x", 120, "Icon-60@2x.png"),
        ("iphone", "60x60", "3x", 180, "Icon-60@3x.png"),
        ("ipad", "20x20", "1x", 20, "Icon-20.png"),
        ("ipad", "20x20", "2x", 40, "Icon-20-ipad@2x.png"),
        ("ipad", "29x29", "1x", 29, "Icon-29.png"),
        ("ipad", "29x29", "2x", 58, "Icon-29-ipad@2x.png"),
        ("ipad", "40x40", "1x", 40, "Icon-40.png"),
        ("ipad", "40x40", "2x", 80, "Icon-40-ipad@2x.png"),
        ("ipad", "76x76", "1x", 76, "Icon-76.png"),
        ("ipad", "76x76", "2x", 152, "Icon-76@2x.png"),
        ("ipad", "83.5x83.5", "2x", 167, "Icon-83.5@2x.png"),
        ("ios-marketing", "1024x1024", "1x", 1024, "Icon-1024.png"),
    ]

    images_json = []
    for idiom, pt_size, scale, px, filename in specs:
        resized = master.resize((px, px), Image.Resampling.LANCZOS) if px != 1024 else master
        resized.save(APPICONSET_DIR / filename, format="PNG", optimize=True)
        images_json.append(
            {
                "filename": filename,
                "idiom": idiom,
                "scale": scale,
                "size": pt_size,
            }
        )

    contents = {
        "images": images_json,
        "info": {"author": "xcode", "version": 1},
    }
    (APPICONSET_DIR / "Contents.json").write_text(
        json.dumps(contents, indent=2), encoding="utf-8"
    )


def main() -> None:
    master = build_master_icon()
    master.save(ICON_OUTPUT, format="PNG", optimize=True)
    generate_ios_appiconset(master)
    print(f"Generated {ICON_OUTPUT} ({master.size[0]}x{master.size[1]}, mode={master.mode})")
    print(f"Generated {len(list(APPICONSET_DIR.glob('*.png')))} icons in {APPICONSET_DIR}")


if __name__ == "__main__":
    main()
