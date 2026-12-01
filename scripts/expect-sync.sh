#!/usr/bin/env bash
# Run one registry/<case>.yml sync, then assert the case's expected outcome.
#
#   scripts/expect-sync.sh run   <case>   # the sync; the ONLY mode that sees the signing secrets
#   scripts/expect-sync.sh check <case>   # asserts exit code, message and served tree; no secrets
#
# Both run from the repository root. `run` leaves report/<case>.{json,log,rc,tree-before}; `check` reads them.
# The expectation table is expect(): the case, its exit code, a fixed message the log must contain (empty =
# exit code only, because the refusal wording of those cases belongs to wave 1 of ocx-mirror), and whether the
# served tree is written or must be absent/unchanged. Case-specific tree assertions follow in check_extra().
set -euo pipefail

mode="${1:-}"
case_name="${2:-}"
if [ -z "$mode" ] || [ -z "$case_name" ] || [ ! -f "registry/$case_name.yml" ]; then
  echo "usage: scripts/expect-sync.sh run|check <case>   (registry/<case>.yml must exist)" >&2
  exit 64
fi

report="report"
served="site/$case_name/e2e.ocx.sh"
upstream_base="https://ocx-sh.github.io/e2e-index/keyless"

# expect <case> -> "exit|message|tree"; tree is `written` or `unchanged`.
expect() {
  case "$1" in
    full | full-default | subset-signed | subset-tags | subset-unsigned | resign-key | tampered-warn) echo "0||written" ;;
    subset-nosigner) echo "78|always rewrites the index|unchanged" ;;
    resign-warn) echo "65|needs \`enforce\` on every source|unchanged" ;;
    resign-tampered) echo "1||unchanged" ;;
    resign-tampered-failfast) echo "77||unchanged" ;;
    tampered-enforce | tampered-verbatim | tampered-signed) echo "65||unchanged" ;;
    expired-enforce) echo "81||unchanged" ;;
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
      # V-18: each package failed with its own code 77 and was not copied.
      local pkg
      for pkg in e2e/claims e2e/none; do
        jq -e --arg pkg "$pkg" \
          '[.sources[].packages[] | select(.name == $pkg and .outcome == "failed" and .failure.code == 77)] | length == 1' \
          "$report/$case_name.json" >/dev/null || fail "report does not show $pkg failed with code 77"
      done
      ;;
  esac
}

check() {
  local want_exit want_message want_tree rc before after
  IFS='|' read -r want_exit want_message want_tree <<<"$(expect "$case_name")"
  rc="$(cat "$report/$case_name.rc")"
  [ "$rc" = "$want_exit" ] || fail "exit $rc, expected $want_exit"

  if [ -n "$want_message" ] && ! grep -qF -- "$want_message" "$report/$case_name.log"; then
    fail "log lacks the expected message: $want_message"
  fi

  before="$(cat "$report/$case_name.tree-before")"
  after="$(tree_hash "$case_name")"
  if [ "$want_tree" = unchanged ]; then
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
  *)
    echo "usage: scripts/expect-sync.sh run|check <case>" >&2
    exit 64
    ;;
esac
