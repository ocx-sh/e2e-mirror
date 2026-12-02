#!/usr/bin/env bash
# Download the newest ACCEPTED artifact of an exact name into a directory. Used by registry-sync.yml to carry the
# rollback mark (`mark-<generation>-<case>`) and the served site (`site-<generation>-<case>`) from one run to the next.
#
#   scripts/accepted-artifact.sh <name> <dest-dir>
#
# Needs GH_TOKEN (actions: read) and GITHUB_REPOSITORY; RESET_STATE=true allows starting empty. The state is found
# through the RUNS of registry-sync.yml (successful workflow_dispatch runs on hex/signing-dogfood-mirror or the current
# ref, newest first, at most 10 pages of 100), then each run's artifacts of the exact name; the first non-expired match
# wins. An artifact is accepted only when its run is
#   - a run of .github/workflows/registry-sync.yml, event workflow_dispatch, conclusion success,
#   - on one of those branches,
#   - in this repository (also as the head repository),
# so a cache poisoned by another workflow, a pull request or a failed run is never read. The name is matched exactly,
# never as a prefix. If no run ever carried the name, the first run of a case starts from nothing. If an accepted run
# carried it but every such artifact expired, the script FAILS CLOSED: starting empty would drop the rollback mark (or
# the served site) unnoticed. The remedy is a dispatch with `reset_state: true`.
set -euo pipefail

name="${1:-}"
dest="${2:-}"
repo="${GITHUB_REPOSITORY:?}"
if [[ ! "$name" =~ ^(mark|site)-[a-z0-9-]+$ ]] || [ -z "$dest" ]; then
  echo "usage: accepted-artifact.sh <mark-|site-><case> <dest-dir>" >&2
  exit 64
fi

if [ "${RESET_STATE:-false}" = true ]; then
  echo "reset_state: starting $name empty"
  exit 0
fi

# One invocation per case and kind asks about the same runs, so every API answer is cached in ACCEPTED_ARTIFACT_CACHE
# (a directory the caller shares across the invocations of one job): a name no run carries yet, the first run of a new
# generation, would otherwise cost two calls per past run and per name and exhaust the token's hourly budget.
cache="${ACCEPTED_ARTIFACT_CACHE:-$(mktemp -d)}"
mkdir -p "$cache"
api() { # api <cache key> <gh api path>: the JSON answer, fetched once
  local file="$cache/${1//[^A-Za-z0-9._-]/_}.json"
  [ -s "$file" ] || gh api "$2" >"$file" || { rm -f "$file"; return 1; }
  cat "$file"
}

branches=("hex/signing-dogfood-mirror")
[ "${GITHUB_REF_NAME:-hex/signing-dogfood-mirror}" = "hex/signing-dogfood-mirror" ] || branches+=("$GITHUB_REF_NAME")

# Newest first (run ids grow with time), across the accepted branches.
runs=()
for b in "${branches[@]}"; do
  [[ "$b" =~ ^[A-Za-z0-9._/-]+$ ]] || continue
  for page in 1 2 3 4 5 6 7 8 9 10; do
    mapfile -t ids < <(api "runs-$b-$page" "repos/$repo/actions/workflows/registry-sync.yml/runs?event=workflow_dispatch&status=success&branch=$b&per_page=100&page=$page" | jq -r '.workflow_runs[].id')
    [ "${#ids[@]}" -gt 0 ] || break
    runs+=("${ids[@]}")
  done
done
mapfile -t runs < <(printf '%s\n' "${runs[@]}" | sort -rnu)

expired_run=""
for run in "${runs[@]}"; do
  [[ "$run" =~ ^[0-9]+$ ]] || continue
  IFS=$'\t' read -r path event conclusion branch run_repo head_repo < <(api "run-$run" "repos/$repo/actions/runs/$run" \
    | jq -r '[.path, .event, .conclusion, .head_branch, .repository.full_name, .head_repository.full_name] | @tsv')
  [[ "$path" == ".github/workflows/registry-sync.yml" || "$path" == ".github/workflows/registry-sync.yml@"* ]] || continue
  [ "$event" = workflow_dispatch ] && [ "$conclusion" = success ] || continue
  [ "$run_repo" = "$repo" ] && [ "$head_repo" = "$repo" ] || continue
  accepted=no
  for b in "${branches[@]}"; do [ "$branch" = "$b" ] && accepted=yes; done
  [ "$accepted" = yes ] || continue
  # The name is matched exactly by the jq select, never as a prefix.
  state="$(api "artifacts-$run" "repos/$repo/actions/runs/$run/artifacts?per_page=100" \
    | jq -r --arg n "$name" '[.artifacts[] | select(.name == $n)] | if length == 0 then "none" elif any(.[]; .expired == false) then "live" else "expired" end')"
  case "$state" in
    live)
      mkdir -p "$dest"
      gh run download "$run" -R "$repo" -n "$name" -D "$dest"
      echo "restored $name from run $run into $dest"
      exit 0
      ;;
    expired) [ -n "$expired_run" ] || expired_run="$run" ;;
  esac
done

if [ -n "$expired_run" ]; then
  echo "accepted-artifact: $name was carried by run $expired_run but has expired; starting empty would drop that state silently." >&2
  echo "accepted-artifact: dispatch registry-sync.yml again with reset_state: true to start empty on purpose." >&2
  exit 1
fi
echo "no accepted run ever carried $name; starting empty (first run)"
