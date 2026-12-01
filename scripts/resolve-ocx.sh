#!/usr/bin/env bash
# Print the absolute path of the repository toolchain's `ocx` (the canary pinned in ocx.toml) and fail unless it is a
# canary build. setup-ocx installs a released bootstrap ocx first; that release ignores `index_signature` and
# `index_publishers`, so a check run through it would pass for the wrong reason (every `ocx index sync` returns 0).
#
#   ocx_bin="$(scripts/resolve-ocx.sh)"
#
# The path comes from the toolchain's own composed PATH (`ocx env`), never from the ambient PATH. The reader floor is
# the build identity: `ocx version` or `ocx about` must name a canary.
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

identity="$("$bin" version 2>&1; "$bin" about 2>&1)"
if ! grep -qi canary <<<"$identity"; then
  echo "resolve-ocx: $bin is not a canary build; the client checks need one that knows index signing" >&2
  printf '%s\n' "$identity" | head -n 6 >&2
  exit 1
fi
printf '%s\n' "$bin"
