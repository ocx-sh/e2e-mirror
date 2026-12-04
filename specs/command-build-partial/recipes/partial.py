# /// script
# requires-python = ">=3.11"
# ///
"""Installs a one-line `tool`; fails for linux/arm64 while the toggle file exists.

The toggle is specs/command-build-partial/fail-on-linux-arm64, committed. Remove it to turn the run green.
"""
import os
import sys
from pathlib import Path

platform = os.environ["OCX_MIRROR_BUILD_PLATFORM"]
toggle = Path(__file__).resolve().parent.parent / "fail-on-linux-arm64"
if platform.split("+", 1)[0] == "linux/arm64" and toggle.exists():
    sys.exit(f"partial recipe: {toggle.name} exists, failing {platform} on purpose")

bin_dir = Path(os.environ["OCX_MIRROR_BUILD_OUTPUT"]) / "bin"
bin_dir.mkdir(parents=True)
tool = bin_dir / "tool"
tool.write_text(f"#!/bin/sh\necho 'e2e-tool built {os.environ['OCX_MIRROR_BUILD_VERSION']} {platform}'\n")
tool.chmod(0o755)
