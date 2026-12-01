#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.13"
# dependencies = [
#   "ocx-mirror-sdk @ git+https://github.com/ocx-sh/ocx-mirror-sdk@c8d3b7d8b3a57988af076dbb1586ae78fbfe3e42",
# ]
# ///
"""url-index generator over this repository's `upstream-v*` releases, with SBOM references.

    uv run generate.py --variant ok|badsha|invalid > index.json

ok       amd64 uses the version-level `sbom`, arm64 an asset-level `sbom`; every sha256 is real.
badsha   as ok, but every sbom sha256 is wrong (red: the mirror must reject it).
invalid  as ok, but 1.1.0's version-level sbom is the deliberately invalid document (red).
"""

import argparse
import hashlib
import urllib.request

from ocx_mirror_sdk import IndexAsset, IndexBuilder, SbomRef, github

OWNER, REPO = "ocx-sh", "e2e-mirror"
WRONG_SHA256 = "0" * 64


def sha256_of(url: str) -> str:
    with urllib.request.urlopen(url, timeout=60) as response:  # noqa: S310 - fixed https release URL
        return hashlib.sha256(response.read()).hexdigest()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--variant", choices=["ok", "badsha", "invalid"], required=True)
    variant = parser.parse_args().variant

    builder = IndexBuilder()
    for release in github.list_releases(OWNER, REPO):
        if release.draft or not release.tag_name.startswith("upstream-v"):
            continue
        version = release.tag_name.removeprefix("upstream-v")
        urls = {a.name: a.browser_download_url for a in release.assets}

        def sbom(name: str, *, variant: str = variant, urls: dict[str, str] = urls) -> SbomRef:
            url = urls[name]
            return SbomRef(url, WRONG_SHA256 if variant == "badsha" else sha256_of(url))

        amd64, arm64 = f"tool-{version}-linux-amd64", f"tool-{version}-linux-arm64"
        version_sbom = sbom(f"{amd64}.cdx.json")
        if variant == "invalid" and version == "1.1.0":
            version_sbom = sbom("tool-1.1.0-broken.sbom.json")
        builder.add_version(
            version,
            assets={
                f"{amd64}.tar.gz": urls[f"{amd64}.tar.gz"],
                f"{arm64}.tar.gz": IndexAsset(urls[f"{arm64}.tar.gz"], sbom=sbom(f"{arm64}.cdx.json")),
            },
            sbom=version_sbom,
        )
    builder.emit()


if __name__ == "__main__":
    main()
