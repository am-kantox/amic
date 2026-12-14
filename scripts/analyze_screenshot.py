"""Analyse a GUI screenshot: prove content rendered rather than assuming it.

Pure stdlib PNG decode — no PIL, no Image library — so this runs anywhere Python
does. A rendered page has structural variation and many colours; a failed render
is flat.

Usage:

    python3 scripts/analyze_screenshot.py PATH_TO_SCREENSHOT.png

Exits 0 when the page looks rendered, 1 when it looks blank or broken, 2 on bad
usage.
"""

import struct
import sys
import zlib

PNG_MAGIC = b"\x89PNG\r\n\x1a\n"

# The page's own palette, from `AmicApi.Web.Page`.
BACKGROUND = (11, 13, 16)   # --bg   #0b0d10
ACCENT = (79, 156, 249)     # --accent #4f9cf9

# Thresholds. Deliberately loose: this catches a blank or broken page, not a
# typography regression.
MIN_CONTENT_FRACTION = 0.15
MIN_COLOURS = 50
MIN_ACCENT_PIXELS = 20


class PngError(Exception):
    """Raised when the file is not a PNG this decoder understands."""


def load_png(path: str) -> tuple[int, int, bytearray]:
    """Decode an 8-bit RGBA PNG into raw RGB bytes.

    Returns ``(width, height, pixels)`` where ``pixels`` is a flat RGBA buffer.
    Only colour type 6 (RGBA) at bit depth 8 is supported, which is what a
    Firefox screenshot produces.
    """
    with open(path, "rb") as handle:
        data = handle.read()

    if data[:8] != PNG_MAGIC:
        raise PngError("not a PNG")

    pos = 8
    width = height = 0
    bit_depth = colour_type = 0
    idat = b""

    while pos < len(data):
        length = struct.unpack(">I", data[pos : pos + 4])[0]
        kind = data[pos + 4 : pos + 8]
        body = data[pos + 8 : pos + 8 + length]
        pos += 12 + length

        if kind == b"IHDR":
            width, height, bit_depth, colour_type = struct.unpack(">IIBB", body[:10])
        elif kind == b"IDAT":
            idat += body
        elif kind == b"IEND":
            break

    if bit_depth != 8 or colour_type != 6:
        raise PngError(f"unsupported PNG: bit depth {bit_depth}, colour type {colour_type}")

    raw = zlib.decompress(idat)

    bpp = 4
    stride = width * bpp
    out = bytearray(height * stride)
    prev = bytearray(stride)

    src = 0
    for y in range(height):
        filter_type = raw[src]
        src += 1
        line = bytearray(raw[src : src + stride])
        src += stride

        if filter_type == 1:
            for i in range(bpp, stride):
                line[i] = (line[i] + line[i - bpp]) & 0xFF
        elif filter_type == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xFF
        elif filter_type == 3:
            for i in range(stride):
                left = line[i - bpp] if i >= bpp else 0
                line[i] = (line[i] + ((left + prev[i]) >> 1)) & 0xFF
        elif filter_type == 4:
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                predictor = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + predictor) & 0xFF

        out[y * stride : (y + 1) * stride] = line
        prev = line

    return width, height, out


def main(path: str) -> int:
    width, height, px = load_png(path)
    print(f"dimensions: {width}x{height}")

    def pixel(x: int, y: int) -> tuple[int, int, int]:
        i = (y * width + x) * 4
        return px[i], px[i + 1], px[i + 2]

    content_rows = 0
    first = last = None

    for y in range(height):
        for x in range(0, width, 4):
            r, g, b = pixel(x, y)
            if abs(r - BACKGROUND[0]) + abs(g - BACKGROUND[1]) + abs(b - BACKGROUND[2]) > 24:
                content_rows += 1
                if first is None:
                    first = y
                last = y
                break

    print(f"rows with content: {content_rows} of {height}")
    print(f"content spans rows {first}..{last}")

    colours = {
        pixel(x, y)
        for y in range(0, height, 3)
        for x in range(0, width, 3)
    }
    print(f"distinct colours (sampled): {len(colours)}")

    accent = sum(
        1
        for y in range(0, height, 2)
        for x in range(0, width, 2)
        if abs(pixel(x, y)[0] - ACCENT[0]) < 30
        and abs(pixel(x, y)[1] - ACCENT[1]) < 30
        and abs(pixel(x, y)[2] - ACCENT[2]) < 30
    )
    print(f"accent-coloured pixels (sampled): {accent}")

    ok = (
        content_rows > height * MIN_CONTENT_FRACTION
        and len(colours) > MIN_COLOURS
        and accent > MIN_ACCENT_PIXELS
    )

    print("VERDICT:", "rendered" if ok else "SUSPICIOUS — investigate")
    return 0 if ok else 1


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} PATH_TO_SCREENSHOT.png", file=sys.stderr)
        sys.exit(2)

    try:
        sys.exit(main(sys.argv[1]))
    except (OSError, PngError) as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)
