#!/usr/bin/env bash
# Build the fixture's upstream release assets for one version into a directory.
#
#   scripts/build-upstream.sh <version> <out-dir>
#
# Per platform (linux/amd64, linux/arm64) this writes
#   tool-<version>-linux-<arch>.tar.gz    the program, bytes differ per platform
#   tool-<version>-linux-<arch>.cdx.json  CycloneDX 1.6 SBOM of that archive
# and, for 1.1.0 only,
#   tool-1.1.0-broken.sbom.json           deliberately not an SBOM (the red case)
# Deterministic: same inputs, same bytes (no clock, sorted tar, gzip -n).
set -euo pipefail

version="${1:?usage: build-upstream.sh <version> <out-dir>}"
out="${2:?usage: build-upstream.sh <version> <out-dir>}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
  echo "build-upstream: bad version '$version'" >&2
  exit 64
}
mkdir -p "$out"
out="$(cd "$out" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

for arch in amd64 arm64; do
  name="tool-${version}-linux-${arch}"
  mkdir -p "$work/$name/bin"
  sed -e "s/@VERSION@/${version}/" -e "s#@PLATFORM@#linux/${arch}#" "$root/upstream/tool.sh" >"$work/$name/bin/tool"
  chmod 0755 "$work/$name/bin/tool"
  tar -C "$work" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -cf - "$name" |
    gzip -n -9 >"$out/$name.tar.gz"
  sum="$(sha256sum "$out/$name.tar.gz" | cut -d' ' -f1)"
  # A serial number derived from the archive hash keeps the document reproducible.
  uuid="${sum:0:8}-${sum:8:4}-${sum:12:4}-${sum:16:4}-${sum:20:12}"
  cat >"$out/$name.cdx.json" <<JSON
{
  "bomFormat": "CycloneDX",
  "specVersion": "1.6",
  "serialNumber": "urn:uuid:${uuid}",
  "version": 1,
  "metadata": {
    "component": {
      "type": "application",
      "bom-ref": "e2e-tool-linux-${arch}",
      "name": "e2e-tool",
      "version": "${version}"
    },
    "properties": [
      {"name": "e2e:platform", "value": "linux/${arch}"}
    ]
  },
  "components": [
    {
      "type": "file",
      "bom-ref": "${name}.tar.gz",
      "name": "${name}.tar.gz",
      "version": "${version}",
      "hashes": [{"alg": "SHA-256", "content": "${sum}"}]
    }
  ]
}
JSON
done

if [[ "$version" == "1.1.0" ]]; then
  printf '{"bomFormat":"NotAnSbom","note":"deliberately invalid: neither CycloneDX 1.5-1.7 nor SPDX 2.x"}\n' \
    >"$out/tool-1.1.0-broken.sbom.json"
fi
