#!/usr/bin/env python3
"""make-appicon.py — generate the Downlord app icon.

A download arrow dropping into a tray. It is folded down its centre the way the
sibling apps' glyphs are: orange on blue, lit on the left and in shade on the
right. The ground, the two planes and the geometry are
Dipstick's tools/icon/make-appicon.py, so the app sits on the same shelf.

Geometry follows Apple's macOS grid: on a 1024 canvas the body is 824x824 with
a ~185 corner radius, inset 100 a side, which is where every sibling sits.

Everything is drawn at 4x and downsampled with Lanczos — PIL's polygons and
rounded rectangles are aliased, and the fold seam shows every jaggy at 1024.

Usage:
  python3 tools/icon/make-appicon.py [--out FILE]

Writes assets/AppIcon.icns, which build.sh and release.sh copy into the
bundle. Requires Pillow, and iconutil from the Xcode command line tools.
"""

import argparse
import os
import subprocess
import sys
import tempfile

try:
    from PIL import Image, ImageChops, ImageDraw, ImageFilter
except ImportError:
    sys.exit("make-appicon: Pillow is required — pip install Pillow")

# ── Canvas ────────────────────────────────────────────────────────────────────
BASE = 1024          # the coordinate space every number below is written in
SS = 4               # supersampling factor
S = BASE * SS

BODY_INSET = 100     # Apple's grid: 824x824 body on a 1024 canvas
CORNER = 185

# The .iconset an .icns is built from: (point size, scale) -> file name.
ICONSET = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2),
           (256, 1), (256, 2), (512, 1), (512, 2)]

# ── Palette ───────────────────────────────────────────────────────────────────
# FilmStrip's ground, sampled down its left margin, as PasswordGen has it. It is
# not a straight ramp: it falls away quickly under the top edge and flattens
# toward the bottom, and a two-stop gradient between the same end colours reads
# visibly paler.
GROUND = [(100, (38, 104, 149)), (300, (18, 89, 137)), (500, (1, 77, 127)),
          (700, (0, 70, 116)), (924, (0, 64, 107))]
# The two planes either side of the fold, each a touch darker at the foot.
LIT = [(150, (252, 158, 72)), (874, (246, 145, 62))]
SHADE = [(150, (198, 95, 14)), (874, (190, 88, 10))]
GLYPH_SHADOW = (0, 18, 36)

# ── Glyph ─────────────────────────────────────────────────────────────────────
# A download arrow dropping into a tray, centred on the fold.
SHAFT_HALF = 74      # half the shaft's width
SHAFT_TOP = 196
HEAD_TOP = 470       # where the head's shoulders are
HEAD_HALF = 214      # half the head's width
HEAD_TIP = 690
ROUND = 34           # corner radius of the shaft and the tray
TRAY_HALF = 300      # half the tray's outside width
TRAY_TOP = 600       # top of its sides
TRAY_BOTTOM = 836
TRAY_WALL = 74       # thickness of its sides and floor
GAP = 44             # clear ground between the arrow's tip and the tray floor

def lerp(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def px(v):
    """1024-space value -> supersampled pixels."""
    return int(round(v * SS))


def vertical_gradient(stops):
    """A full-canvas gradient through (y, colour) stops, flat beyond the ends."""
    column = Image.new("RGB", (1, BASE))
    for y in range(BASE):
        if y <= stops[0][0]:
            colour = stops[0][1]
        elif y >= stops[-1][0]:
            colour = stops[-1][1]
        else:
            for (y0, c0), (y1, c1) in zip(stops, stops[1:]):
                if y0 <= y <= y1:
                    colour = lerp(c0, c1, (y - y0) / (y1 - y0))
                    break
        column.putpixel((0, y), colour)
    return column.resize((S, S), Image.BILINEAR)


def arrow():
    m = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(m)
    cx = BASE / 2

    d.rounded_rectangle([px(cx - SHAFT_HALF), px(SHAFT_TOP), px(cx + SHAFT_HALF), px(HEAD_TOP + 40)],
                        radius=px(ROUND), fill=255)
    d.polygon([(px(cx - HEAD_HALF), px(HEAD_TOP)), (px(cx + HEAD_HALF), px(HEAD_TOP)),
               (px(cx), px(HEAD_TIP))], fill=255)

    # The tray: a floor and two sides, rounded at the outside corners.
    d.rounded_rectangle([px(cx - TRAY_HALF), px(TRAY_TOP), px(cx + TRAY_HALF), px(TRAY_BOTTOM)],
                        radius=px(ROUND * 2), fill=255)
    d.rectangle([px(cx - TRAY_HALF + TRAY_WALL), px(TRAY_TOP - 1),
                 px(cx + TRAY_HALF - TRAY_WALL), px(TRAY_BOTTOM - TRAY_WALL)], fill=0)
    # Ground between the tip and the floor, so the arrow reads as falling into the tray.
    d.polygon([(px(cx - HEAD_HALF - GAP * 1.4), px(HEAD_TOP - GAP)), (px(cx + HEAD_HALF + GAP * 1.4), px(HEAD_TOP - GAP)),
               (px(cx), px(HEAD_TIP + GAP * 1.6))], fill=0)
    d.rounded_rectangle([px(cx - SHAFT_HALF), px(SHAFT_TOP), px(cx + SHAFT_HALF), px(HEAD_TOP + 40)],
                        radius=px(ROUND), fill=255)
    d.polygon([(px(cx - HEAD_HALF), px(HEAD_TOP)), (px(cx + HEAD_HALF), px(HEAD_TOP)),
               (px(cx), px(HEAD_TIP))], fill=255)
    return m


def build_master():
    canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))

    body = Image.new("L", (S, S), 0)
    ImageDraw.Draw(body).rounded_rectangle(
        [px(BODY_INSET), px(BODY_INSET),
         px(BASE - BODY_INSET), px(BASE - BODY_INSET)],
        radius=px(CORNER), fill=255)

    # ── Shadow ────────────────────────────────────────────────────────────────
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    shadow.putalpha(ImageChops.offset(body, 0, px(10))
                    .point(lambda v: v * 78 // 255))
    canvas = Image.alpha_composite(
        canvas, shadow.filter(ImageFilter.GaussianBlur(px(10))))

    # ── Ground ────────────────────────────────────────────────────────────────
    ground = vertical_gradient(GROUND).convert("RGBA")
    ground.putalpha(body)
    canvas = Image.alpha_composite(canvas, ground)

    # ── Glyph ─────────────────────────────────────────────────────────────────
    glyph = arrow()

    # Its shadow falls down and to the right, and stays on the ground.
    cast = Image.new("RGBA", (S, S), GLYPH_SHADOW + (0,))
    cast.putalpha(ImageChops.offset(glyph, px(12), px(22))
                  .point(lambda v: v * 175 // 255))
    cast = cast.filter(ImageFilter.GaussianBlur(px(18)))
    cast.putalpha(ImageChops.multiply(cast.getchannel("A"), body))
    canvas = Image.alpha_composite(canvas, cast)

    # The fold: lit left of the vertical centre line, shade right of it.
    right = Image.new("L", (S, S), 0)
    ImageDraw.Draw(right).rectangle([px(BASE / 2), 0, S, S], fill=255)
    planes = Image.composite(vertical_gradient(SHADE), vertical_gradient(LIT),
                             right).convert("RGBA")
    planes.putalpha(glyph)
    return Image.alpha_composite(canvas, planes)


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    default_out = os.path.normpath(
        os.path.join(here, "..", "..", "assets", "AppIcon.icns"))

    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=default_out,
                    help="the .icns file to write")
    ap.add_argument("--png", help="also write the 1024 px master here, to look at")
    args = ap.parse_args()

    if not os.path.isdir(os.path.dirname(os.path.abspath(args.out))):
        sys.exit(f"make-appicon: no such directory: {os.path.dirname(args.out)}")

    master = build_master()
    if args.png:
        master.resize((BASE, BASE), Image.LANCZOS).save(args.png, "PNG")
    with tempfile.TemporaryDirectory() as tmp:
        iconset = os.path.join(tmp, "AppIcon.iconset")
        os.mkdir(iconset)
        for points, scale in ICONSET:
            suffix = "@2x" if scale == 2 else ""
            size = points * scale
            name = f"icon_{points}x{points}{suffix}.png"
            master.resize((size, size), Image.LANCZOS).save(
                os.path.join(iconset, name), "PNG")
        subprocess.run(["iconutil", "-c", "icns", "-o", args.out, iconset],
                       check=True)
    print(f"  wrote {os.path.relpath(args.out)}")


if __name__ == "__main__":
    main()
