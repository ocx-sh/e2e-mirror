# /// script
# requires-python = ">=3.11"
# ///
"""Cross-build zstd for OCX_MIRROR_BUILD_PLATFORM on a Linux host with zig, cmake and ninja.

The platform key names the target, never the host: the zig target comes from the key alone.
Unverified until the e2e run (ADR): that zig links the darwin and windows targets from Linux.
"""
import os
import subprocess
import sys
import tempfile
from pathlib import Path

# (zig target, CMAKE_SYSTEM_NAME, CMAKE_SYSTEM_PROCESSOR) per platform key without its `+libc.*` suffix.
TARGETS = {
    "linux/amd64": ("x86_64-linux-musl", "Linux", "x86_64"),
    "linux/arm64": ("aarch64-linux-musl", "Linux", "aarch64"),
    "darwin/amd64": ("x86_64-macos", "Darwin", "x86_64"),
    "darwin/arm64": ("aarch64-macos", "Darwin", "arm64"),
    "windows/amd64": ("x86_64-windows-gnu", "Windows", "AMD64"),
    "windows/arm64": ("aarch64-windows-gnu", "Windows", "ARM64"),
}

src = Path(os.environ["OCX_MIRROR_BUILD_SOURCE"])
out = os.environ["OCX_MIRROR_BUILD_OUTPUT"]
work = os.environ["OCX_MIRROR_BUILD_WORK"]
key = os.environ["OCX_MIRROR_BUILD_PLATFORM"].split("+", 1)[0]
if key not in TARGETS:
    sys.exit(f"zstd recipe: no zig target for platform {key!r}")
zig, system, processor = TARGETS[key]

cc = f"zig cc -target {zig}"
# CXX and ASM too: zstd's CMake project enables both, and unset they resolve to the host g++ or bare `zig`
# (huf_decompress_amd64.S is assembled on x86_64).
env = {
    **os.environ,
    "CC": cc,
    "CXX": f"zig c++ -target {zig}",
    "ASM": cc,
}
# CMake takes one executable for CMAKE_AR, so zig's archiver gets a wrapper; the host `ar` writes
# archives that zig's Mach-O linker refuses ("unknown cpu architecture").
tools = Path(tempfile.mkdtemp(prefix="zig-tools-"))
for name in ("ar", "ranlib"):
    wrapper = tools / f"zig-{name}"
    wrapper.write_text(f'#!/bin/sh\nexec zig {name} "$@"\n')
    wrapper.chmod(0o755)
subprocess.run(
    [
        "cmake", "-S", str(src / "build" / "cmake"), "-B", work, "-G", "Ninja",
        "-DCMAKE_BUILD_TYPE=Release",
        f"-DCMAKE_INSTALL_PREFIX={out}",
        f"-DCMAKE_SYSTEM_NAME={system}",
        f"-DCMAKE_SYSTEM_PROCESSOR={processor}",
        f"-DCMAKE_AR={tools / 'zig-ar'}",
        f"-DCMAKE_RANLIB={tools / 'zig-ranlib'}",
        "-DZSTD_BUILD_PROGRAMS=ON",
        "-DZSTD_BUILD_STATIC=ON",
        "-DZSTD_BUILD_SHARED=OFF",
        "-DZSTD_BUILD_TESTS=OFF",
        "-DZSTD_LEGACY_SUPPORT=OFF",
    ],
    check=True,
    env=env,
)
subprocess.run(["cmake", "--build", work, "--target", "install"], check=True, env=env)
