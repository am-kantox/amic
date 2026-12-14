"""Verify the SVG graph specifically rendered nodes and edges.

The general screenshot analysis only proves *something* painted. This looks for
the graph's own visual signature: the accent-coloured seed node, the muted node
colour, and the edge colour.

Usage:

    python3 scripts/verify_graph_render.py PATH_TO_SCREENSHOT.png

Exits 0 when the graph is present, 1 otherwise, 2 on bad usage.
"""

import os
import sys

# Resolve the sibling module relative to this file, so the script works from any
# working directory — a hardcoded absolute path breaks in CI.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from analyze_screenshot import load_png  # noqa: E402


def main(path: str) -> int:
    width, height, px = load_png(path)

    def pixel(x: int, y: int) -> tuple[int, int, int]:
        i = (y * width + x) * 4
        return px[i], px[i + 1], px[i + 2]

    def near(colour: tuple[int, int, int], target: tuple[int, int, int], tol: int = 26) -> bool:
        return all(abs(colour[i] - target[i]) <= tol for i in range(3))

    accent = (79, 156, 249)   # --accent, the seed node
    node = (95, 107, 122)     # --node, ordinary nodes
    edge = (58, 68, 80)       # --edge, links

    counts = {"accent": 0, "node": 0, "edge": 0}

    for y in range(0, height, 2):
        for x in range(0, width, 2):
            colour = pixel(x, y)
            if near(colour, accent):
                counts["accent"] += 1
            elif near(colour, node):
                counts["node"] += 1
            elif near(colour, edge):
                counts["edge"] += 1

    print(f"accent pixels (seed node + buttons): {counts['accent']}")
    print(f"node-coloured pixels (graph nodes):  {counts['node']}")
    print(f"edge-coloured pixels (graph links):  {counts['edge']}")

    # The fixture graph is 5 nodes and 6 edges: expect a meaningful amount of each.
    ok = counts["node"] > 40 and counts["edge"] > 200
    print("VERDICT:", "graph drew" if ok else "graph missing — investigate")
    return 0 if ok else 1


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} PATH_TO_SCREENSHOT.png", file=sys.stderr)
        sys.exit(2)

    sys.exit(main(sys.argv[1]))
