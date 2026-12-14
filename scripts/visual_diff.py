"""Compare a screenshot against a committed baseline.

The render checks in `analyze_screenshot.py` and `verify_graph_render.py` answer
"did it paint?". This answers the harder question: **"did it change?"**

## Why a pixel diff rather than a perceptual hash

A perceptual hash (dHash, pHash) is robust to antialiasing and font rendering
differences, which sounds ideal — but it is *too* robust for this job. It would
happily accept a button moving 40 pixels or a colour shifting a full step,
because the coarse structure is unchanged. For a UI whose whole job is to look
right, that is the wrong trade.

A per-pixel diff with a tolerance is the honest choice: it catches real layout
changes, and the tolerance absorbs the antialiasing noise that makes exact
comparison useless across machines.

## The tolerance problem

Two renders of the same page on different machines are never byte-identical:
font hinting, subpixel antialiasing and GPU rasterisation all differ. So a raw
diff is meaningless. Instead:

  * a pixel counts as **changed** only if any channel differs by more than
    `PIXEL_TOLERANCE` (default 24/255)
  * the image fails only if more than `MAX_CHANGED_FRACTION` (default 2%) of
    pixels changed

2% is roughly "a button moved or a colour changed"; it is far above rendering
noise and far below a layout regression.

## Baselines

Baselines live in `test/gui_baseline/` and are committed. They are regenerated
deliberately with `--update-baseline`, never automatically — an auto-updating
baseline is a test that always passes.

Usage:

    python3 scripts/visual_diff.py CURRENT.png BASELINE.png
    python3 scripts/visual_diff.py CURRENT.png --update-baseline BASELINE.png
    python3 scripts/visual_diff.py CURRENT.png BASELINE.png --diff-out diff.png

Exits 0 when within tolerance (or when the baseline was created), 1 when it
differs, 2 on bad usage.
"""

import argparse
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from analyze_screenshot import load_png  # noqa: E402

# A channel must move by more than this to count as changed. 24/255 is well
# above antialiasing noise and below a visible colour shift.
PIXEL_TOLERANCE = 24

# Fraction of pixels allowed to change before the image is considered different.
#
# Calibrated against measurement, not guessed: two consecutive renders of the
# same page on the same machine differed by 0.00% of pixels, so the noise floor
# is effectively zero and this budget is entirely available for real change.
#
# 0.1% of a 1280x1800 page is ~2300 pixels -- a button-sized region. The earlier
# 2% figure was too generous: a 200x100 block change (0.87%) slipped through.
MAX_CHANGED_FRACTION = 0.001


def compare(
    current_path: str,
    baseline_path: str,
    pixel_tolerance: int = PIXEL_TOLERANCE,
    max_changed_fraction: float = MAX_CHANGED_FRACTION,
) -> dict:
    """Compare two PNGs.

    Returns a dict with ``ok``, ``changed``, ``total``, ``fraction``,
    ``dimensions_match``, ``current_size`` and ``baseline_size``.
    """
    cw, ch, cpx = load_png(current_path)
    bw, bh, bpx = load_png(baseline_path)

    if (cw, ch) != (bw, bh):
        return {
            "ok": False,
            "changed": cw * ch,
            "total": cw * ch,
            "fraction": 1.0,
            "dimensions_match": False,
            "current_size": (cw, ch),
            "baseline_size": (bw, bh),
        }

    changed = 0
    total = cw * ch

    for i in range(total):
        base = i * 4
        if (
            abs(cpx[base] - bpx[base]) > pixel_tolerance
            or abs(cpx[base + 1] - bpx[base + 1]) > pixel_tolerance
            or abs(cpx[base + 2] - bpx[base + 2]) > pixel_tolerance
        ):
            changed += 1

    fraction = changed / total if total else 0.0

    return {
        "ok": fraction <= max_changed_fraction,
        "changed": changed,
        "total": total,
        "fraction": fraction,
        "dimensions_match": True,
        "current_size": (cw, ch),
        "baseline_size": (bw, bh),
    }


def write_diff(current_path: str, baseline_path: str, out_path: str, tolerance: int = PIXEL_TOLERANCE) -> None:
    """Write a PNG highlighting changed pixels in red over a dimmed current image.

    Written by hand rather than with an image library: the project has no image
    dependency, and a diff image is a flat RGB buffer, which is a few lines of
    zlib.
    """
    cw, ch, cpx = load_png(current_path)
    bw, bh, bpx = load_png(baseline_path)

    width = min(cw, bw)
    height = min(ch, bh)

    rows = bytearray()

    for y in range(height):
        rows.append(0)  # PNG filter type: none

        for x in range(width):
            i = (y * cw + x) * 4
            j = (y * bw + x) * 4

            changed = (
                abs(cpx[i] - bpx[j]) > tolerance
                or abs(cpx[i + 1] - bpx[j + 1]) > tolerance
                or abs(cpx[i + 2] - bpx[j + 2]) > tolerance
            )

            if changed:
                rows += bytes((255, 0, 0))
            else:
                # Dim the unchanged pixels so the differences stand out.
                rows += bytes((cpx[i] // 3, cpx[i + 1] // 3, cpx[i + 2] // 3))

    _write_png(out_path, width, height, bytes(rows))


def _write_png(path: str, width: int, height: int, raw_rows: bytes) -> None:
    """Write an 8-bit RGB PNG. ``raw_rows`` must already carry filter bytes."""
    import struct
    import zlib

    def chunk(kind: bytes, body: bytes) -> bytes:
        return (
            struct.pack(">I", len(body))
            + kind
            + body
            + struct.pack(">I", zlib.crc32(kind + body) & 0xFFFFFFFF)
        )

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)

    with open(path, "wb") as handle:
        handle.write(b"\x89PNG\r\n\x1a\n")
        handle.write(chunk(b"IHDR", ihdr))
        handle.write(chunk(b"IDAT", zlib.compress(raw_rows, 6)))
        handle.write(chunk(b"IEND", b""))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Compare a screenshot to a baseline.")
    parser.add_argument("current", help="screenshot produced by this run")
    parser.add_argument("baseline", help="committed baseline image")
    parser.add_argument("--diff-out", help="write a PNG highlighting changes")
    parser.add_argument("--tolerance", type=int, default=PIXEL_TOLERANCE)
    parser.add_argument(
        "--max-changed",
        type=float,
        default=MAX_CHANGED_FRACTION,
        help="fraction of pixels allowed to change (default 0.02)",
    )
    parser.add_argument(
        "--update-baseline",
        action="store_true",
        help="overwrite the baseline with the current image and succeed",
    )
    args = parser.parse_args(argv)

    if args.update_baseline:
        os.makedirs(os.path.dirname(os.path.abspath(args.baseline)) or ".", exist_ok=True)
        with open(args.current, "rb") as src, open(args.baseline, "wb") as dst:
            dst.write(src.read())
        print(f"baseline updated: {args.baseline}")
        return 0

    if not os.path.exists(args.baseline):
        print(f"no baseline at {args.baseline}", file=sys.stderr)
        print("create one with --update-baseline", file=sys.stderr)
        return 1

    result = compare(args.current, args.baseline, args.tolerance, args.max_changed)

    if not result["dimensions_match"]:
        print(
            f"dimensions differ: current {result['current_size']}, "
            f"baseline {result['baseline_size']}"
        )
    else:
        print(
            f"changed pixels: {result['changed']} of {result['total']} "
            f"({result['fraction'] * 100:.2f}%, tolerance {args.max_changed * 100:.2f}%)"
        )

    if args.diff_out:
        write_diff(args.current, args.baseline, args.diff_out, args.tolerance)
        print(f"diff written: {args.diff_out}")

    print("VERDICT:", "unchanged" if result["ok"] else "CHANGED — review the diff")
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
