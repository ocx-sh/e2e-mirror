#!/usr/bin/env bash
# Keep every spec's destination under the generation in GENERATION (a path segment, g<number>).
#
#   scripts/set-generation.sh          # rewrite specs/*/mirror.yml and registry/*.yml to GENERATION
#   scripts/set-generation.sh --check  # exit 65 when a literal names another generation
#
# A generation is a fresh namespace: ghcr.io/ocx-sh/e2e-mirror/<generation>/..., and the `mark-`/`site-` artifacts of
# registry-sync.yml. The next fresh pass is: edit GENERATION, run this script, regenerate the workflows
# (scripts/generate-workflows.sh), commit. Scripts and workflows read GENERATION themselves.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

gen="$(tr -d '[:space:]' <GENERATION)"
[[ "$gen" =~ ^g[0-9]+$ ]] || {
  echo "GENERATION must be g<number>, got '$gen'" >&2
  exit 64
}
files=(specs/*/mirror.yml registry/*.yml)
pattern='(ocx-sh/e2e-mirror/)(g[0-9]+/)?'

case "${1:-}" in
  "") sed -E -i "s#$pattern#\\1$gen/#g" "${files[@]}" ;;
  --check)
    # A literal is stale when the path after the prefix is not the generation, or has none.
    if grep -En "ocx-sh/e2e-mirror/" "${files[@]}" | grep -Ev "ocx-sh/e2e-mirror/$gen/"; then
      echo "set-generation: literals above do not name generation $gen; run scripts/set-generation.sh" >&2
      exit 65
    fi
    ;;
  *)
    echo "usage: set-generation.sh [--check]" >&2
    exit 64
    ;;
esac
