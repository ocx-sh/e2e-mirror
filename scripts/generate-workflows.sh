#!/usr/bin/env bash
# Regenerate (or, with --check, verify) the per-spec workflows under .github/workflows/.
#
#   scripts/generate-workflows.sh [--check]
#
# Uses the `ocx-mirror` on PATH (the project toolchain's dev build). Every specs/*/mirror.yml is a spec;
# specs/_base.yml is only an `extends:` base. Exit code is ocx-mirror's (65 on drift under --check).
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

args=(package pipeline generate ci --repo-root .)
for spec in specs/*/mirror.yml; do
  args+=(--spec "$spec")
done
case "${1:-}" in
  "") ;;
  --check) args+=(--check) ;;
  *)
    echo "usage: generate-workflows.sh [--check]" >&2
    exit 64
    ;;
esac
exec ocx-mirror "${args[@]}"
