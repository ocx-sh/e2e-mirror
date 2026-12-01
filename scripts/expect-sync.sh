#!/usr/bin/env bash
# Run one registry/<case>.yml sync, then assert the case's expected outcome.
#
#   scripts/expect-sync.sh run   <case>   # the sync; the ONLY mode that sees the signing secrets
#   scripts/expect-sync.sh check <case>   # asserts exit code, message, report fields and served tree; no secrets
#   scripts/expect-sync.sh guard <case>   # fails when what would be uploaded holds a private key
#
# All run from the repository root. `run` leaves report/<case>.{json,log,rc,tree-before}; `check` reads them.
# The expectation table is expect(): the case, its process exit code, a fixed message the log must contain (empty =
# exit code only, because the refusal wording of those cases belongs to wave 1 of ocx-mirror), whether the
# served tree is written, `unchanged`, or `skip` (not asserted), the report's `upstream_index` and `served_index`
# (C-111) and, for a refused source, the source's own failure code.
# THE REPORT RULE: the report is checked only for a case that renders one. A load-time rejection (78, 65 at load)
# and a whole-run abort under `on_error: fail_fast` (77) render none, so those rows carry `-` and no report is read.
# A refusal that must be judged by its report (not by an exit code alone) runs under `on_error: continue`: the run
# exits 1 and the report names the source's failure code and slug, `served_index` `refused`, and the upstream_index
# (`refuted` for every refused source: the integrated build reports a failed check as its code and slug). Case-specific assertions follow in check_extra().
set -euo pipefail

mode="${1:-}"
case_name="${2:-}"
if [ -z "$mode" ] || [[ ! "$case_name" =~ ^[a-z0-9-]+$ ]] || [ ! -f "registry/$case_name.yml" ]; then
  echo "usage: scripts/expect-sync.sh run|check|guard <case>   (registry/<case>.yml must exist)" >&2
  exit 64
fi

report="report"
served="site/$case_name/e2e.ocx.sh"
upstream_base="https://ocx-sh.github.io/e2e-index/keyless"

# expect <case> -> "exit|message|tree|upstream_index|served_index|source_code"; tree is `written`, `unchanged` or `skip`;
# an upstream_index of `none` means the report must carry no value.
expect() {
  case "$1" in
    full) echo "0||written|verified|verbatim" ;;
    full-default | subset-unsigned) echo "0||written|verified|derived_unsigned" ;;
    subset-signed | subset-tags | resign-key) echo "0||written|verified|mirror_signed" ;;
    tampered-warn) echo "0||written|refuted|derived_unsigned" ;;
    subset-nosigner) echo "78|always rewrites the index|unchanged|-|-" ;;
    resign-warn) echo "65|needs \`enforce\` on every source|unchanged|-|-" ;;
    resign-tampered) echo "1||skip|verified|-" ;;
    resign-tampered-failfast) echo "77||unchanged|-|-" ;;
    tampered-enforce) echo "1||unchanged|refuted|refused|65" ;;
    tampered-verbatim | tampered-signed) echo "1||unchanged|refuted|refused|65" ;;
    expired-enforce) echo "1||unchanged|refuted|refused|81" ;;
    *)
      echo "no expectation for case '$1'" >&2
      exit 64
      ;;
  esac
}

# A digest of the served subtree, or "absent" when it holds no file.
tree_hash() {
  if [ -d "site/$1" ] && [ -n "$(find "site/$1" -type f -print -quit)" ]; then
    (cd "site/$1" && find . -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum)
  else
    echo absent
  fi
}

run() {
  mkdir -p "$report" "$RUNNER_TEMP/spec" ".mirror-cache/$case_name"
  tree_hash "$case_name" >"$report/$case_name.tree-before"

  # The one place the public key is read: keys/e2e-mirror-key.pub. A spec cannot reference a file, so the token
  # E2E_MIRROR_PUBLIC_KEY_PLACEHOLDER in a scratch copy becomes the key as one JSON string, a valid YAML scalar.
  # The committed spec is never changed, and a still-unset key stays the token, which the sync refuses at load.
  spec="$RUNNER_TEMP/spec/$case_name.yml"
  token="E2E_MIRROR_PUBLIC_KEY_PLACEHOLDER"
  key_json="$(jq -Rs . keys/e2e-mirror-key.pub)"
  shopt -u patsub_replacement 2>/dev/null || true
  while IFS= read -r line || [ -n "$line" ]; do
    printf '%s\n' "${line//"$token"/$key_json}"
  done <"registry/$case_name.yml" >"$spec"

  # No `set -e` around the sync: its exit code is the thing under test. Secrets arrive only through the step's
  # environment (env:// references in the spec); nothing is echoed and `set -x` is never on.
  set +e
  ocx-mirror registry sync "$spec" --cache-dir ".mirror-cache/$case_name" --format json \
    >"$report/$case_name.json" 2>"$report/$case_name.log"
  rc=$?
  set -e
  echo "$rc" >"$report/$case_name.rc"
  echo "sync exited $rc"
}

fail() {
  echo "FAIL $case_name: $*" >&2
  echo "--- log tail" >&2
  tail -n 20 "$report/$case_name.log" >&2 || true
  exit 1
}

fetch_upstream() { # fetch_upstream <path under keyless/> <destination file>
  mkdir -p "$(dirname "$2")"
  curl -fsS --retry 3 -o "$2" "$upstream_base/$1"
}

check_extra() {
  case "$case_name" in
    full)
      # V-14: the served index is the upstream's, byte for byte (catalog, signature, every root).
      local scratch
      scratch="$(mktemp -d)"
      for f in c/index.json c/index.json.sigstore.json; do
        fetch_upstream "$f" "$scratch/$f"
        cmp "$scratch/$f" "$served/$f" || fail "$f differs from the upstream's"
      done
      local pkg
      while IFS= read -r pkg; do
        # A package path comes from a remote index: only a plain relative path may reach a file name.
        [[ "$pkg" =~ ^[a-z0-9][a-z0-9._-]*(/[a-z0-9][a-z0-9._-]*)*$ ]] || fail "upstream package path '$pkg' is not a plain relative path"
        fetch_upstream "p/$pkg.json" "$scratch/p/$pkg.json"
        cmp "$scratch/p/$pkg.json" "$served/p/$pkg.json" || fail "root $pkg differs from the upstream's"
      done < <(jq -r '.packages | keys[]' "$scratch/c/index.json")
      ;;
    full-default)
      # V-14 red: today's derived index is neither the upstream's catalog nor signed.
      local scratch
      scratch="$(mktemp -d)"
      fetch_upstream c/index.json "$scratch/index.json"
      if cmp -s "$scratch/index.json" "$served/c/index.json"; then fail "derived c/index.json equals the upstream's"; fi
      [ ! -e "$served/c/index.json.sigstore.json" ] || fail "a signature file is served beside the derived index"
      ;;
    subset-signed | subset-tags | resign-key)
      [ -s "$served/c/index.json.sigstore.json" ] || fail "no mirror signature served beside the index"
      ;;
    subset-unsigned | tampered-warn)
      [ -s "$served/c/index.json" ] || fail "no index served"
      [ ! -e "$served/c/index.json.sigstore.json" ] || fail "a signature file is served"
      ;;
    resign-tampered)
      # V-18: each package failed with its own code 77 and was not copied. The plan defines no rule for the served
      # index when every package failed under index_sign, so it is neither asserted here nor in the tree check.
      local pkg
      for pkg in e2e/claims e2e/none; do
        jq -e --arg pkg "$pkg" \
          '[.sources[].packages[] | select(.name == $pkg and .outcome == "failed" and .failure.code == 77)] | length == 1' \
          "$report/$case_name.json" >/dev/null || fail "report does not show $pkg failed with code 77"
      done
      ;;
  esac
}

# check_report <upstream_index> <served_index> <source failure code>: the C-111 fields of the one source in the JSON
# report. `-` skips a field, `none` requires the field absent. A refused source (a failure code) is judged by what the
# report says and not by the exit code alone; its slug is printed.
check_report() {
  local want_up="$1" want_served="$2" want_code="$3" got
  [ "$want_up" = - ] && [ "$want_served" = - ] && return 0
  jq -e . "$report/$case_name.json" >/dev/null 2>&1 || fail "no JSON report"
  [ "$(jq '.sources | length' "$report/$case_name.json")" = 1 ] || fail "the report does not hold exactly one source"
  if [ "$want_up" != - ]; then
    got="$(jq -r '.sources[0].upstream_index | if type == "object" then (keys | first) elif . == null then "none" else . end' "$report/$case_name.json")"
    [ "$got" = "$want_up" ] || fail "report upstream_index is '$got', expected '$want_up'"
  fi
  if [ "$want_served" != - ]; then
    got="$(jq -r '.sources[0].served_index // "absent"' "$report/$case_name.json")"
    [ "$got" = "$want_served" ] || fail "report served_index is '$got', expected '$want_served'"
  fi
  if [ -n "$want_code" ]; then
    got="$(jq -r '.sources[0].failure.code // "absent"' "$report/$case_name.json")"
    [ "$got" = "$want_code" ] || fail "report source failure code is '$got', expected '$want_code'"
    echo "report: upstream_index=$want_up, served_index=$want_served, source failure slug $(jq -r '.sources[0].failure.slug // "none"' "$report/$case_name.json")"
  fi
}

# guard: nothing that is about to be uploaded (the report, the served tree, the rollback mark's cache) may hold a
# private key. The sync step holds the signing secrets; this is the net under every way one could reach a file.
guard() {
  local dir found hits=""
  for dir in "$report" "site/$case_name" ".mirror-cache/$case_name"; do
    [ -d "$dir" ] || continue
    found="$(grep -rlaF -- 'PRIVATE KEY' "$dir" || true)"
    [ -z "$found" ] || hits="$hits$found"$'\n'
  done
  [ -z "$hits" ] || {
    echo "FAIL $case_name: key material in files to be uploaded:" >&2
    printf '%s\n' "$hits" >&2
    exit 1
  }
  echo "guard $case_name: no private key in the report, the served tree or the mark"
}

check() {
  local want_exit want_message want_tree want_upstream want_served want_code rc before after
  IFS='|' read -r want_exit want_message want_tree want_upstream want_served want_code <<<"$(expect "$case_name")"
  rc="$(cat "$report/$case_name.rc")"
  [ "$rc" = "$want_exit" ] || fail "exit $rc, expected $want_exit"

  if [ -n "$want_message" ] && ! grep -qF -- "$want_message" "$report/$case_name.log"; then
    fail "log lacks the expected message: $want_message"
  fi

  check_report "$want_upstream" "$want_served" "$want_code"

  before="$(cat "$report/$case_name.tree-before")"
  after="$(tree_hash "$case_name")"
  if [ "$want_tree" = skip ]; then
    : # the plan defines no rule for the served tree here (see check_extra)
  elif [ "$want_tree" = unchanged ]; then
    [ "$before" = "$after" ] || fail "the served tree changed although the sync was refused"
  else
    [ "$after" != absent ] || fail "no served tree was written"
  fi

  check_extra
  echo "OK $case_name: exit $rc, tree $want_tree"
}

case "$mode" in
  run) run ;;
  check) check ;;
  guard) guard ;;
  *)
    echo "usage: scripts/expect-sync.sh run|check|guard <case>" >&2
    exit 64
    ;;
esac
