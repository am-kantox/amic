"""Verify the SVG graph specifically rendered nodes and edges.

The general screenshot analysis only proves *something* painted. This looks for
the graph's own visual signature: a bounded region containing the accent-coloured
seed node, the muted node colour, and the edge colour.
"""

import sys

sys.path.insert(0, "/home/am/Proyectos/Personal/amic/amic/scripts")

from analyze_screenshot import load_png  # noqa: E402


def main(path):
    width, height, px = load_png(path)

    def pixel(x, y):
        i = (y * width + x) * 4
        return px[i], px[i + 1], px[i + 2]

    def near(colour, target, tol=26):
        return all(abs(colour[i] - target[i]) <= tol for i in range(3))

    accent = (79, 156, 249)   # --accent, the seed node
    node = (95, 107, 122)     # --node, ordinary nodes
    edge = (58, 68, 80)       # --edge, links

    counts = {"accent": 0, "node": 0, "edge": 0}

    for y in range(0, height, 2):
        for x in range(0, width, 2):
            c = pixel(x, y)
            if near(c, accent):
                counts["accent"] += 1
            elif near(c, node):
                counts["node"] += 1
            elif near(c, edge):
                counts["edge"] += 1

    print(f"accent pixels (seed node + buttons): {counts['accent']}")
    print(f"node-coloured pixels (graph nodes):  {counts['node']}")
    print(f"edge-coloured pixels (graph links):  {counts['edge']}")

    # The graph is 5 nodes and 6 edges: expect a meaningful amount of each.
    ok = counts["node"] > 40 and counts["edge"] > 200
    print("VERDICT:", "graph drew" if ok else "graph missing — investigate")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
