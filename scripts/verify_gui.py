"""Render the Amic GUI in a headless browser and verify it painted.

This is the CI entry point for the visual check. It:

  1. waits for the server to answer `/health`
  2. screenshots `/` with a headless browser
  3. runs `analyze_screenshot.py` on the result
  4. injects a real graph view into the page, screenshots again, and runs
     `verify_graph_render.py`

Step 4 matters because the general check cannot tell a working graph from a page
with a header — a lesson learned the hard way.

Usage:

    python3 scripts/verify_gui.py --url http://localhost:4000 --out /tmp/shots

Exits 0 when both checks pass, 1 otherwise. Skips (exit 0 with a warning) when no
supported headless browser is installed, so a runner without one does not fail
the build for the wrong reason.

## Snap-packaged browsers

A snap Firefox cannot write to `/tmp` and resolves paths inside its own sandbox
view of the filesystem, so a screenshot requested at `/tmp/x.png` may land
somewhere else entirely. `--work-dir` points it at a directory it can reach, and
the script falls back to searching that directory for the produced file.
Chromium on CI has neither restriction.
"""

import argparse
import glob
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import analyze_screenshot  # noqa: E402
import verify_graph_render  # noqa: E402
import visual_diff  # noqa: E402

BROWSERS = ["chromium", "chromium-browser", "google-chrome", "firefox", "firefox-esr"]

# Committed baselines. Regenerated deliberately, never automatically: an
# auto-updating baseline is a test that always passes.
BASELINE_DIR = os.path.join(HERE, "..", "test", "gui_baseline")


def find_browser() -> str | None:
    """Return the first available headless-capable browser, or None."""
    for name in BROWSERS:
        path = shutil.which(name)
        if path:
            return path
    return None


def wait_for_health(url: str, timeout: float = 60.0) -> bool:
    """Poll ``/health`` until it answers 200 or the timeout elapses."""
    deadline = time.time() + timeout
    health = url.rstrip("/") + "/health"

    while time.time() < deadline:
        try:
            with urllib.request.urlopen(health, timeout=5) as response:
                if response.status == 200:
                    return True
        except (urllib.error.URLError, OSError):
            pass
        time.sleep(1)

    return False


def screenshot(browser: str, url: str, out: str, size: str, work_dir: str) -> str | None:
    """Capture ``url``. Returns the path the file actually landed at, or None.

    A snap browser may write outside the requested path, so the caller gets the
    real location rather than a guess. The output directory is created here
    because a headless browser will not create it and reports only
    "No such file or directory".
    """
    name = os.path.basename(browser)
    basename = os.path.basename(out)

    os.makedirs(os.path.dirname(os.path.abspath(out)) or ".", exist_ok=True)
    os.makedirs(work_dir, exist_ok=True)

    if "firefox" in name:
        profile = os.path.join(work_dir, "ff-profile")
        os.makedirs(profile, exist_ok=True)
        command = [
            browser,
            "--headless",
            "--no-remote",
            "--profile",
            profile,
            "--screenshot",
            out,
            f"--window-size={size}",
            url,
        ]
    else:
        # Chromium's `--screenshot=` must precede the URL, and a `file://` URL
        # with a path containing spaces or unusual characters is rejected as
        # ERR_INVALID_URL unless percent-encoded.
        command = [
            browser,
            "--headless",
            "--disable-gpu",
            "--no-sandbox",
            "--hide-scrollbars",
            "--disable-dev-shm-usage",
            f"--window-size={size}",
            f"--screenshot={out}",
            url,
        ]

    try:
        result = subprocess.run(command, check=False, capture_output=True, timeout=180)
    except (subprocess.TimeoutExpired, OSError) as error:
        print(f"  screenshot failed: {error}", file=sys.stderr)
        return None

    if os.path.exists(out) and os.path.getsize(out) > 0:
        return out

    # The browser may have resolved the path inside its own sandbox view.
    for candidate in glob.glob(os.path.join(work_dir, "**", basename), recursive=True):
        if os.path.getsize(candidate) > 0:
            return candidate

    stderr = result.stderr.decode("utf-8", "replace").strip().splitlines()
    for line in stderr[-5:]:
        print(f"  {line}", file=sys.stderr)
    return None


def build_standalone(html: str, view: dict) -> str:
    """Return the page with a graph view injected before the script runs.

    The data must precede the script that consumes it: injecting it afterwards
    produces a page that renders the header and nothing else.
    """
    payload = json.dumps(view)
    html = html.replace(
        "<script>",
        f"<script>window.__AMIC_VIEW__ = {payload};</script>\n    <script>",
        1,
    )
    return html.replace(
        "var form = document.getElementById('form');",
        "if (window.__AMIC_VIEW__) { setTimeout(function () { render(window.__AMIC_VIEW__); }, 0); }\n"
        "      var form = document.getElementById('form');",
        1,
    )


def fetch(url: str) -> str:
    with urllib.request.urlopen(url, timeout=15) as response:
        return response.read().decode("utf-8")


def compare_to_baseline(shot: str, name: str, args) -> int:
    """Compare a screenshot to its committed baseline.

    Returns 0 when it matches or the baseline was updated, 1 when it differs.
    A missing baseline is not a failure: the first run on a new platform has
    nothing to compare against, and failing there would block every new
    contributor. It is reported loudly instead.
    """
    baseline = os.path.join(args.baseline_dir, name)

    if args.update_baseline:
        os.makedirs(args.baseline_dir, exist_ok=True)
        with open(shot, "rb") as src, open(baseline, "wb") as dst:
            dst.write(src.read())
        print(f"  baseline updated: {baseline}")
        return 0

    if not os.path.exists(baseline):
        print(f"  no baseline for {name} — run with --update-baseline to create one")
        return 0

    diff_out = os.path.join(args.out, "diff-" + name)
    return visual_diff.main([shot, baseline, "--diff-out", diff_out])


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify the Amic GUI renders.")
    parser.add_argument("--url", default="http://localhost:4000")
    parser.add_argument("--out", default=tempfile.mkdtemp(prefix="amic-shots-"))
    parser.add_argument("--work-dir", help="writable dir the browser can reach")
    parser.add_argument("--size", default="1280,1800")
    parser.add_argument("--graph-view", help="JSON file with an AmicApi.GraphView payload")
    parser.add_argument(
        "--baseline-dir",
        default=BASELINE_DIR,
        help="directory holding the committed baseline images",
    )
    parser.add_argument(
        "--update-baseline",
        action="store_true",
        help="overwrite the baselines with this run's screenshots",
    )
    args = parser.parse_args()

    work_dir = args.work_dir or args.out
    os.makedirs(work_dir, exist_ok=True)
    os.makedirs(args.out, exist_ok=True)

    browser = find_browser()

    if browser is None:
        print("no headless browser found — skipping the visual check")
        print("(install chromium or firefox to enable it)")
        return 0

    print(f"browser:  {browser}")
    print(f"work dir: {work_dir}")

    if not wait_for_health(args.url):
        print(f"server at {args.url} did not become healthy", file=sys.stderr)
        return 1

    failures = 0

    page_shot = screenshot(
        browser, args.url.rstrip("/") + "/", os.path.join(args.out, "gui.png"), args.size, work_dir
    )

    if page_shot:
        print("\n--- page render ---")
        failures += analyze_screenshot.main(page_shot)
        failures += compare_to_baseline(page_shot, "gui.png", args)
    else:
        print("could not screenshot the page", file=sys.stderr)
        failures += 1

    if args.graph_view:
        with open(args.graph_view, encoding="utf-8") as handle:
            view = json.load(handle)

        standalone = os.path.join(work_dir, "standalone.html")
        with open(standalone, "w", encoding="utf-8") as handle:
            handle.write(build_standalone(fetch(args.url.rstrip("/") + "/"), view))

        # Percent-encode the path: Chromium rejects a `file://` URL containing
        # characters it does not expect with ERR_INVALID_URL. `pathname2url`
        # already yields a leading slash, so no extra one is added.
        file_url = "file:" + urllib.request.pathname2url(os.path.abspath(standalone))

        graph_shot = screenshot(
            browser,
            file_url,
            os.path.join(args.out, "graph.png"),
            args.size,
            work_dir,
        )

        if graph_shot:
            print("\n--- graph render ---")
            failures += verify_graph_render.main(graph_shot)
            failures += compare_to_baseline(graph_shot, "graph.png", args)
        else:
            print("could not screenshot the graph", file=sys.stderr)
            failures += 1

    print("\nRESULT:", "ok" if failures == 0 else f"{failures} check(s) failed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
