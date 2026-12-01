#!/usr/bin/env bash
# Download the newest ACCEPTED artifact of an exact name into a directory. Used by registry-sync.yml to carry the
# rollback mark (`mark-<case>`) and the served site (`site-<case>`) from one run to the next.
#
#   scripts/accepted-artifact.sh <name> <dest-dir>
#
# Needs GH_TOKEN (actions: read) and GITHUB_REPOSITORY. An artifact is accepted only when its run is
#   - a run of .github/workflows/registry-sync.yml, event workflow_dispatch, conclusion success,
#   - on the branch hex/signing-dogfood-mirror or the current ref ($GITHUB_REF_NAME),
#   - in this repository (also as the head repository),
# so a cache poisoned by another workflow, a pull request or a failed run is never read. The name is matched exactly,
# never as a prefix. No accepted artifact is not an error: the first run of a case starts from nothing.
set -euo pipefail

name="${1:-}"
dest="${2:-}"
repo="${GITHUB_REPOSITORY:?}"
if [[ ! "$name" =~ ^(mark|site)-[a-z0-9-]+$ ]] || [ -z "$dest" ]; then
  echo "usage: accepted-artifact.sh <mark-|site-><case> <dest-dir>" >&2
  exit 64
fi

branches=("hex/signing-dogfood-mirror" "${GITHUB_REF_NAME:-hex/signing-dogfood-mirror}")

# Newest first; the REST filter matches the name exactly, the jq select repeats it.
mapfile -t runs < <(gh api "repos/$repo/actions/artifacts?name=$name&per_page=100" \
  --jq "[.artifacts[] | select(.name == \"$name\" and .expired == false and .workflow_run.id != null)] | sort_by(.created_at) | reverse | .[0:20][] | .workflow_run.id")

for run in "${runs[@]}"; do
  [[ "$run" =~ ^[0-9]+$ ]] || continue
  IFS=$'\t' read -r path event conclusion branch run_repo head_repo < <(gh api "repos/$repo/actions/runs/$run" \
    --jq '[.path, .event, .conclusion, .head_branch, .repository.full_name, .head_repository.full_name] | @tsv')
  [[ "$path" == ".github/workflows/registry-sync.yml" || "$path" == ".github/workflows/registry-sync.yml@"* ]] || continue
  [ "$event" = workflow_dispatch ] && [ "$conclusion" = success ] || continue
  [ "$run_repo" = "$repo" ] && [ "$head_repo" = "$repo" ] || continue
  accepted=no
  for b in "${branches[@]}"; do [ "$branch" = "$b" ] && accepted=yes; done
  [ "$accepted" = yes ] || continue
  mkdir -p "$dest"
  gh run download "$run" -R "$repo" -n "$name" -D "$dest"
  echo "restored $name from run $run into $dest"
  exit 0
done
echo "no accepted $name artifact; starting empty"
