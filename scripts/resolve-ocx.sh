#!/usr/bin/env bash
# Print the absolute path of the repository toolchain's `ocx` (the canary pinned in ocx.toml) and fail unless it is exactly
# the pinned canary build. setup-ocx installs a released bootstrap ocx first; that release ignores `index_signature` and
# `index_publishers`, so a check run through it would pass for the wrong reason (every `ocx index sync` returns 0).
#
#   ocx_bin="$(scripts/resolve-ocx.sh)"
#
# The path comes from the toolchain's own composed PATH (`ocx env`), never from the ambient PATH. The reader floor is
# the build identity: `ocx version` must equal the version of the canary pinned in ocx.toml.
set -euo pipefail

dir=""
while IFS= read -r candidate; do
  if [ -x "$candidate/ocx" ]; then
    dir="$candidate"
    break
  fi
  if [ -x "$candidate/bin/ocx" ]; then
    dir="$candidate/bin"
    break
  fi
done < <(ocx --format json env | jq -r '.items[] | select(.key == "PATH") | .value')

if [ -z "$dir" ]; then
  echo "resolve-ocx: no ocx in the toolchain PATH (ocx.toml pins ocx.sh/ocx/cli)" >&2
  exit 1
fi
bin="$dir/ocx"

# ocx.toml pins ocx.sh/ocx/cli:<tag>; `ocx version` prints the tag with the first `_` after `canary` as `+`.
tag="$(sed -n 's|^ocx = "ocx.sh/ocx/cli:\(.*\)"$|\1|p' "$(dirname "${BASH_SOURCE[0]}")/../ocx.toml")"
if [ -z "$tag" ]; then
  echo "resolve-ocx: ocx.toml has no ocx = \"ocx.sh/ocx/cli:<tag>\" pin" >&2
  exit 1
fi
expected="${tag/canary_/canary+}"
identity="$("$bin" version 2>&1)"
if [ "$identity" != "$expected" ]; then
  echo "resolve-ocx: $bin reports '$identity', ocx.toml pins '$expected'; the client checks need that exact canary" >&2
  exit 1
fi
printf '%s\n' "$bin"
