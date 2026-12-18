#!/usr/bin/env python3
"""Generate the Open Graph / Twitter card images for Amic.

Composes a 1200x630 landscape card (the size social platforms expect) and a
400x400 square variant, both from `priv/static/images/logo.png`, on the site's
dark background colour (#0b0d10).

Pure standard library: no Pillow, no ImageMagick. PNG decode/encode is done
with `zlib` and `struct` so this runs anywhere the project already runs.

Usage:
    python3 scripts/make_og_image.py
"""

import struct
import sys
import zlib
from pathlib import Path

# Matches --bg in the page CSS, so the card blends with the site.
BG = (11, 13, 16)

CARD_SIZE = (1200, 630)
SQUARE_SIZE = (400, 400)

ROOT = Path(__file__).resolve().parent.parent
LOGO = ROOT / "priv" / "static" / "images" / "logo.png"
OUT_DIR = ROOT / "apps" / "amic_api" / "priv" / "static"


# --- PNG decoding ---------------------------------------------------------


def _paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    return b if pb <= pc else c


def _unfilter(raw, height, stride, bpp):
    """Undo PNG scanline filtering. Returns list of bytearrays, one per row."""
    rows = []
    prev = bytearray(stride)
    pos = 0
    for _ in range(height):
        ftype = raw[pos]
        pos += 1
        line = bytearray(raw[pos : pos + stride])
        pos += stride

        if ftype == 1:  # Sub
            for i in range(bpp, stride):
                line[i] = (line[i] + line[i - bpp]) & 0xFF
        elif ftype == 2:  # Up
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xFF
        elif ftype == 3:  # Average
            for i in range(stride):
                left = line[i - bpp] if i >= bpp else 0
                line[i] = (line[i] + ((left + prev[i]) >> 1)) & 0xFF
        elif ftype == 4:  # Paeth
            for i in range(stride):
                left = line[i - bpp] if i >= bpp else 0
                up = prev[i]
                upleft = prev[i - bpp] if i >= bpp else 0
                line[i] = (line[i] + _paeth(left, up, upleft)) & 0xFF
        # ftype 0 (None) needs no work.

        rows.append(line)
        prev = line
    return rows


def read_png(path):
    """Decode an 8-bit PNG into (width, height, rows of RGBA tuples)."""
    data = Path(path).read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path} is not a PNG")

    pos = 8
    idat = bytearray()
    width = height = bit_depth = color_type = None
    palette = None

    while pos < len(data):
        (length,) = struct.unpack(">I", data[pos : pos + 4])
        ctype = data[pos + 4 : pos + 8]
        chunk = data[pos + 8 : pos + 8 + length]
        pos += 12 + length

        if ctype == b"IHDR":
            width, height, bit_depth, color_type = struct.unpack(">IIBB", chunk[:10])
        elif ctype == b"PLTE":
            palette = [
                (chunk[i], chunk[i + 1], chunk[i + 2]) for i in range(0, len(chunk), 3)
            ]
        elif ctype == b"IDAT":
            idat += chunk
        elif ctype == b"IEND":
            break

    if bit_depth != 8:
        raise ValueError(f"only 8-bit PNGs are supported (got {bit_depth}-bit)")

    channels = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[color_type]
    bpp = channels
    stride = width * bpp

    raw = zlib.decompress(bytes(idat))
    rows = _unfilter(raw, height, stride, bpp)

    out = []
    for line in rows:
        row = []
        for x in range(width):
            px = line[x * bpp : x * bpp + bpp]
            if color_type == 6:
                row.append((px[0], px[1], px[2], px[3]))
            elif color_type == 2:
                row.append((px[0], px[1], px[2], 255))
            elif color_type == 0:
                row.append((px[0], px[0], px[0], 255))
            elif color_type == 4:
                row.append((px[0], px[0], px[0], px[1]))
            elif color_type == 3:
                r, g, b = palette[px[0]]
                row.append((r, g, b, 255))
        out.append(row)
    return width, height, out


# --- PNG encoding ---------------------------------------------------------


def write_png(path, width, height, rows):
    """Write rows of (r, g, b) tuples as an 8-bit RGB PNG."""
    raw = bytearray()
    for row in rows:
        raw.append(0)  # filter type: None
        for r, g, b in row:
            raw.append(r)
            raw.append(g)
            raw.append(b)

    def chunk(ctype, payload):
        return (
            struct.pack(">I", len(payload))
            + ctype
            + payload
            + struct.pack(">I", zlib.crc32(ctype + payload) & 0xFFFFFFFF)
        )

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", ihdr)
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 9))
    png += chunk(b"IEND", b"")

    Path(path).write_bytes(png)
    return len(png)


# --- Compositing ----------------------------------------------------------


def resize(rows, src_w, src_h, dst_w, dst_h):
    """Box-filter downscale of RGBA rows to RGB rows."""
    out = []
    for y in range(dst_h):
        y0 = y * src_h // dst_h
        y1 = max(y0 + 1, (y + 1) * src_h // dst_h)
        row = []
        for x in range(dst_w):
            x0 = x * src_w // dst_w
            x1 = max(x0 + 1, (x + 1) * src_w // dst_w)

            r = g = b = a = 0
            n = 0
            for yy in range(y0, y1):
                srow = rows[yy]
                for xx in range(x0, x1):
                    pr, pg, pb, pa = srow[xx]
                    r += pr
                    g += pg
                    b += pb
                    a += pa
                    n += 1

            row.append((r // n, g // n, b // n, a // n))
        out.append(row)
    return out


def composite(logo, logo_w, logo_h, canvas_w, canvas_h, offset_x, offset_y):
    """Alpha-blend the logo onto a solid background, centred at the offset."""
    rows = [[BG] * canvas_w for _ in range(canvas_h)]

    for y in range(logo_h):
        cy = offset_y + y
        if not (0 <= cy < canvas_h):
            continue
        lrow = logo[y]
        crow = rows[cy]
        for x in range(logo_w):
            cx = offset_x + x
            if not (0 <= cx < canvas_w):
                continue
            r, g, b, a = lrow[x]
            if a == 255:
                crow[cx] = (r, g, b)
            elif a != 0:
                inv = 255 - a
                br, bg_, bb = crow[cx]
                crow[cx] = (
                    (r * a + br * inv) // 255,
                    (g * a + bg_ * inv) // 255,
                    (b * a + bb * inv) // 255,
                )
    return rows


def build(src, dst, size, logo_fraction):
    src_w, src_h, src_rows = read_png(src)

    canvas_w, canvas_h = size
    target = int(min(canvas_w, canvas_h) * logo_fraction)

    logo = resize(src_rows, src_w, src_h, target, target)
    offset_x = (canvas_w - target) // 2
    offset_y = (canvas_h - target) // 2

    rows = composite(logo, target, target, canvas_w, canvas_h, offset_x, offset_y)
    written = write_png(dst, canvas_w, canvas_h, rows)
    print(f"{dst.name}: {canvas_w}x{canvas_h}, logo {target}px, {written // 1024} KiB")


def main():
    if not LOGO.exists():
        print(f"missing source logo: {LOGO}", file=sys.stderr)
        return 1

    OUT_DIR.mkdir(parents=True, exist_ok=True)

    # The landscape card leaves generous margin around the mark, the way a
    # social preview reads best at thumbnail size.
    build(LOGO, OUT_DIR / "og-card.png", CARD_SIZE, 0.52)
    # Square variant for Twitter's `summary` card.
    build(LOGO, OUT_DIR / "og-square.png", SQUARE_SIZE, 0.72)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
