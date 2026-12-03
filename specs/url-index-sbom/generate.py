#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.13"
# dependencies = [
#   "ocx-mirror-sdk @ git+https://github.com/ocx-sh/ocx-mirror-sdk@2c5698187936f39603a7cade623202a9b12f5c95",
# ]
#
# [tool.uv]
# exclude-newer = "2026-12-01T00:00:00Z"
# ///
"""url-index generator over this repository's `upstream-v*` releases, with SBOM references.

    uv run generate.py --variant ok|badsha|invalid > index.json

ok       amd64 uses the version-level `sbom`, arm64 an asset-level `sbom`; every sha256 is real.
badsha   as ok, but every sbom sha256 is wrong (red: the mirror must reject it).
invalid  as ok, but both platforms' 1.1.0 sbom is the deliberately invalid document (red).
"""

import argparse
import hashlib
import urllib.request

from ocx_mirror_sdk import IndexAsset, IndexBuilder, SbomRef, github

OWNER, REPO = "ocx-sh", "e2e-mirror"
WRONG_SHA256 = "0" * 64
ALLOWED_PREFIX = f"https://github.com/{OWNER}/{REPO}/releases/download/"
MAX_BYTES = 15 * 1024 * 1024


def sha256_of(url: str) -> str:
    if not url.startswith(ALLOWED_PREFIX):
        raise SystemExit(f"refusing url outside {ALLOWED_PREFIX}: {url}")
    with urllib.request.urlopen(url, timeout=60) as response:  # noqa: S310 - prefix checked above
        body = response.read(MAX_BYTES + 1)
    if len(body) > MAX_BYTES:
        raise SystemExit(f"{url} is larger than {MAX_BYTES} bytes")
    return hashlib.sha256(body).hexdigest()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--variant", choices=["ok", "badsha", "invalid"], required=True)
    variant = parser.parse_args().variant

    builder = IndexBuilder()
    for release in github.list_releases(f"{OWNER}/{REPO}"):
        if release.draft or not release.tag_name.startswith("upstream-v"):
            continue
        version = release.tag_name.removeprefix("upstream-v")
        urls = {a.name: a.browser_download_url for a in release.assets}

        def sbom(name: str, *, variant: str = variant, urls: dict[str, str] = urls) -> SbomRef:
            url = urls[name]
            if not url.startswith(ALLOWED_PREFIX):
                raise SystemExit(f"refusing url outside {ALLOWED_PREFIX}: {url}")
            return SbomRef(url, WRONG_SHA256 if variant == "badsha" else sha256_of(url))

        amd64, arm64 = f"tool-{version}-linux-amd64", f"tool-{version}-linux-arm64"
        version_sbom = sbom(f"{amd64}.cdx.json")
        arm64_sbom = sbom(f"{arm64}.cdx.json")
        if variant == "invalid" and version == "1.1.0":
            # Both platforms point at the broken document, so the red holds for each.
            version_sbom = arm64_sbom = sbom("tool-1.1.0-broken.sbom.json")
        builder.add_version(
            version,
            assets={
                f"{amd64}.tar.gz": urls[f"{amd64}.tar.gz"],
                f"{arm64}.tar.gz": IndexAsset(urls[f"{arm64}.tar.gz"], sbom=arm64_sbom),
            },
            sbom=version_sbom,
        )
    builder.emit()


if __name__ == "__main__":
    main()
