"""Analyse the GUI screenshot: prove content rendered rather than assuming it.

Pure stdlib PNG decode (no PIL available). A rendered page has structural
variation and many colours; a failed render is flat.
"""

import struct
import sys
import zlib


def load_png(path):
    with open(path, "rb") as handle:
        data = handle.read()

    assert data[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"

    pos = 8
    width = height = None
    bit_depth = colour_type = None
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

    raw = zlib.decompress(idat)

    # Only 8-bit RGBA (colour type 6) is needed for a Firefox screenshot.
    assert bit_depth == 8 and colour_type == 6, f"unsupported {bit_depth}/{colour_type}"

    bpp = 4
    stride = width * bpp
    out = bytearray(height * stride)
    prev = bytearray(stride)

    src = 0
    for y in range(height):
        ftype = raw[src]
        src += 1
        line = bytearray(raw[src : src + stride])
        src += stride

        if ftype == 1:
            for i in range(bpp, stride):
                line[i] = (line[i] + line[i - bpp]) & 0xFF
        elif ftype == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xFF
        elif ftype == 3:
            for i in range(stride):
                left = line[i - bpp] if i >= bpp else 0
                line[i] = (line[i] + ((left + prev[i]) >> 1)) & 0xFF
        elif ftype == 4:
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pr) & 0xFF

        out[y * stride : (y + 1) * stride] = line
        prev = line

    return width, height, out


def main(path):
    width, height, px = load_png(path)
    print(f"dimensions: {width}x{height}")

    bg = (11, 13, 16)  # --bg #0b0d10

    def pixel(x, y):
        i = (y * width + x) * 4
        return px[i], px[i + 1], px[i + 2]

    # Row-level structure.
    content_rows = 0
    first = last = None
    for y in range(height):
        row_has_content = False
        for x in range(0, width, 4):
            r, g, b = pixel(x, y)
            if abs(r - bg[0]) + abs(g - bg[1]) + abs(b - bg[2]) > 24:
                row_has_content = True
                break
        if row_has_content:
            content_rows += 1
            if first is None:
                first = y
            last = y

    print(f"rows with content: {content_rows} of {height}")
    print(f"content spans rows {first}..{last}")

    # Colour variety: a real UI has many distinct colours.
    colours = set()
    for y in range(0, height, 3):
        for x in range(0, width, 3):
            colours.add(pixel(x, y))
    print(f"distinct colours (sampled): {len(colours)}")

    # The accent colour #4f9cf9 should appear if buttons/links rendered.
    accent = sum(
        1
        for y in range(0, height, 2)
        for x in range(0, width, 2)
        if abs(pixel(x, y)[0] - 79) < 30
        and abs(pixel(x, y)[1] - 156) < 30
        and abs(pixel(x, y)[2] - 249) < 30
    )
    print(f"accent-coloured pixels (sampled): {accent}")

    ok = content_rows > height * 0.15 and len(colours) > 50 and accent > 20
    print("VERDICT:", "rendered" if ok else "SUSPICIOUS — investigate")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
