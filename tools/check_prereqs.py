#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Check that this Mac can build tile art and run the app. Run it first.

    python3 tools/check_prereqs.py            # everything
    python3 tools/check_prereqs.py --offline  # skip the OpenAI call

Prints one line per check, PASS or FAIL, and for each failure the fix. Exits 1
if anything failed. It changes nothing; the only network call is a free
"describe this model" request to OpenAI, which proves the key works and can see
the image model the tools draw with.

Guide: docs/guides/localizing-tile-art.md, "Before you start".
"""
import argparse
import importlib
import json
import os
import platform
import shutil
import ssl
import sysconfig
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path

IMAGE_MODEL = "gpt-image-2.6-sunburst"     # tools/generate_by_reference.py MODEL
PYTHON_MIN = (3, 11)
# import name → pip name, from tools/requirements.txt
PACKAGES = {"PIL": "Pillow", "numpy": "numpy", "scipy": "scipy",
            "requests": "requests", "certifi": "certifi"}
LFS_SAMPLE = Path("tools/tile_sets/classic/apple.png")

results: list[tuple[bool, str, str]] = []


def check(ok: bool, what: str, fix: str = "") -> bool:
    results.append((ok, what, fix))
    return ok


def run(*cmd: str) -> tuple[int, str]:
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
        return p.returncode, (p.stdout + p.stderr).strip()
    except (FileNotFoundError, subprocess.TimeoutExpired) as e:
        return 127, str(e)


def first_line(s: str) -> str:
    return s.splitlines()[0] if s else ""


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--offline", action="store_true", help="skip the OpenAI key check")
    args = ap.parse_args()

    # Where we are
    check(platform.system() == "Darwin", "macOS",
          "The tools encode HEIC with sips and the app builds with Xcode: both need a Mac.")
    if not check(Path("claudeBlast.xcodeproj").exists() and Path("tools").is_dir(),
                 f"run from the repo root ({Path.cwd()})",
                 "cd into your clone of the blasterai repo, then run this again."):
        report()

    # Xcode
    code, out = run("xcodebuild", "-version")
    check(code == 0, f"Xcode ({first_line(out) or 'not found'})",
          "Install Xcode from the App Store, open it once, then run: "
          "sudo xcode-select -s /Applications/Xcode.app")
    code, out = run("xcrun", "simctl", "list", "devices", "available", "-j")
    sims = []
    if code == 0:
        for devs in json.loads(out).get("devices", {}).values():
            sims += [d["name"] for d in devs if d["name"].startswith(("iPad", "iPhone"))]
    check(bool(sims), f"an iPad or iPhone simulator ({len(sims)} available)",
          "Xcode → Settings → Components: install an iOS simulator runtime.")
    check(shutil.which("sips") is not None, "sips (HEIC encoder)", "sips ships with macOS.")

    # Homebrew, then git
    code, out = run("brew", "--version")
    check(code == 0, f"Homebrew ({first_line(out) or 'not found'})",
          "Install from https://brew.sh, then run the two lines it prints to add brew to your PATH.")
    code, out = run("git", "--version")
    check(code == 0, f"git ({out or 'not found'})",
          "xcode-select --install   (Apple's command-line tools, which include git)")
    code, out = run("git", "lfs", "version")
    check(code == 0, f"git-lfs ({first_line(out) or 'not found'})",
          "brew install git-lfs && git lfs install")
    head = LFS_SAMPLE.read_bytes()[:8] if LFS_SAMPLE.exists() else b""
    check(head.startswith(b"\x89PNG"), "master art pulled from LFS",
          "git lfs pull   (the masters are LFS pointers until pulled; several GB)")
    code, out = run("gh", "auth", "status")
    check(code == 0, "gh, signed in to GitHub",
          "brew install gh && gh auth login   (needed to fork and open a pull request)")

    # Python
    v = sys.version_info
    system_py = any(m in sys.executable for m in ("/usr/bin/", "/Developer/", "/CommandLineTools/"))
    check(v >= PYTHON_MIN,
          f"Python {v.major}.{v.minor} at {sys.executable} (need {PYTHON_MIN[0]}.{PYTHON_MIN[1]}+)",
          ("that is macOS's own Python. " if system_py else "")
          + "Install Python from https://www.python.org/downloads/macos/, open a new terminal, "
            "and check that `which python3` no longer says /usr/bin/python3.")
    missing = []
    for mod, pip_name in PACKAGES.items():
        try:
            importlib.import_module(mod)
        except ImportError:
            missing.append(pip_name)
    managed = Path(sysconfig.get_path("stdlib"), "EXTERNALLY-MANAGED").exists() and sys.prefix == sys.base_prefix
    check(not missing, "Python packages" + (f" (missing {', '.join(missing)})" if missing else ""),
          "this Python (probably Homebrew's) refuses pip install. Use python.org's Python instead, "
          "or a virtual environment: python3 -m venv .venv && source .venv/bin/activate, then "
          "python3 -m pip install -r tools/requirements.txt"
          if managed else "python3 -m pip install -r tools/requirements.txt")

    # Claude Code
    code, out = run("claude", "--version")
    app = Path("/Applications/Claude.app").exists() or Path.home().joinpath("Applications/Claude.app").exists()
    found = [n for n, ok in (("desktop app", app), (f"CLI {first_line(out)}", code == 0)) if ok]
    check(bool(found), f"Claude Code ({', '.join(found) or 'not found'})",
          "Install the Claude desktop app from https://claude.com/download and use its Code tab "
          "(recommended), or the claude CLI from https://claude.com/claude-code.")

    # OpenAI
    key = os.environ.get("OPENAI_API_KEY", "").strip()
    if check(bool(key), "OPENAI_API_KEY is set",
             "Create a key at platform.openai.com → API keys, then add "
             "`export OPENAI_API_KEY=sk-...` to ~/.zshrc and open a new terminal."):
        if args.offline:
            check(True, "OpenAI key check skipped (--offline)")
        else:
            ok, why = model_visible(key)
            check(ok, f"the key can see {IMAGE_MODEL}" + (f" ({why})" if why else ""),
                  "Check the key is active and its project allows image models; new "
                  "accounts may need organization verification and a funded balance "
                  "(platform.openai.com → Settings → Billing).")
    report()


def model_visible(key: str) -> tuple[bool, str]:
    try:
        import certifi
        ctx = ssl.create_default_context(cafile=certifi.where())
    except ImportError:
        ctx = ssl.create_default_context()
    req = urllib.request.Request(f"https://api.openai.com/v1/models/{IMAGE_MODEL}",
                                 headers={"Authorization": f"Bearer {key}"})
    try:
        with urllib.request.urlopen(req, timeout=20, context=ctx) as r:
            return r.status == 200, ""
    except urllib.error.HTTPError as e:
        return False, {401: "key rejected", 403: "not allowed for this key",
                       404: "model not visible to this key"}.get(e.code, f"HTTP {e.code}")
    except (urllib.error.URLError, TimeoutError) as e:
        return False, f"no connection: {e}"


def report() -> None:
    failed = 0
    for ok, what, fix in results:
        print(f"{'PASS' if ok else 'FAIL'}  {what}")
        if not ok:
            failed += 1
            if fix:
                print(f"      fix: {fix}")
    print(f"\n{len(results) - failed} passed, {failed} failed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
