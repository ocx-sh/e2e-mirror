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
# served tree is written, `unchanged`, `absent` (no file served: V-21) or `skip` (not asserted), the report's `upstream_index` and `served_index`
# (C-111) and, for a refused source, the source's own failure code.
# THE REPORT RULE: the report is checked only for a case that renders one. A load-time rejection (65 at load) renders
# none, and subset-nosigner's 78 under `fail_fast` prints one the case does not read, so those rows carry `-`. A package failure under `on_error: fail_fast` prints the
# report, then the process exits with that package's own code (77): the report ends at the failed package.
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

# expect <case> -> "exit|message|tree|upstream_index|served_index|source_code"; tree is `written`, `unchanged`, `absent` or `skip`;
# an upstream_index of `none` means the report must carry no value.
expect() {
  case "$1" in
    full) echo "0||written|verified|verbatim" ;;
    full-default | subset-unsigned) echo "0||written|verified|derived_unsigned" ;;
    subset-signed | subset-tags | resign-key) echo "0||written|verified|mirror_signed" ;;
    tampered-warn) echo "0|upstream index of source 'e2e.ocx.sh':|written|refuted|derived_unsigned" ;;
    subset-nosigner) echo "78|always rewrites the index|absent|-|-" ;;
    subset-libc-miss) echo "1||unchanged|verified|unchanged|78" ;;
    resign-warn) echo "65|needs \`enforce\` on every source|unchanged|-|-" ;;
    resign-tampered) echo "1||unchanged|verified|unchanged" ;;
    resign-tampered-failfast) echo "77||unchanged|verified|unchanged" ;;
    resign-foreign-sbom) echo "1||unchanged|verified|unchanged" ;;
    adopt-served) echo "0||written|verified|mirror_signed" ;;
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

# The scratch copy of registry/<case>.yml with the public key in place. The one place the public key is read:
# keys/e2e-mirror-key.pub. A spec cannot reference a file, so the token E2E_MIRROR_PUBLIC_KEY_PLACEHOLDER becomes the
# key as one JSON string, a valid YAML scalar. The committed spec is never changed, and a still-unset key stays the
# token, which the sync refuses at load.
write_spec() { # write_spec <destination file>
  local token="E2E_MIRROR_PUBLIC_KEY_PLACEHOLDER" key_json line
  key_json="$(jq -Rs . keys/e2e-mirror-key.pub)"
  shopt -u patsub_replacement 2>/dev/null || true
  while IFS= read -r line || [ -n "$line" ]; do
    printf '%s\n' "${line//"$token"/$key_json}"
  done <"registry/$case_name.yml" >"$1"
}

# One sync; report/<name>.{json,log,rc}. No `set -e` around it: its exit code is the thing under test. Secrets arrive
# only through the step's environment (env:// references in the spec); nothing is echoed and `set -x` is never on.
sync_step() { # sync_step <spec file> <name> [extra flags...]
  local spec_file="$1" name="$2"
  shift 2
  set +e
  ocx-mirror registry sync "$spec_file" --cache-dir ".mirror-cache/$case_name" --format json "$@" \
    >"$report/$name.json" 2>"$report/$name.log"
  echo "$?" >"$report/$name.rc"
  set -e
  echo "sync $name exited $(cat "$report/$name.rc")"
}

# adopt-served: a derived tree becomes mirror-signed, which needs the adoption act. A chain on its own state, so it
# starts clean (the carried tree, if any, is signed and a derived run over it is refused as a downgrade), and the
# rollback mark does not outlive a run:
#   1. the spec without `index_sign`: a derived, unsigned tree;
#   2. the spec as written: the tree has no record, so exit 65 and nothing is written (the signature is missing, so
#      the unchanged upstream does not short-circuit);
#   3. --adopt-served-index: records the served index, exit 0;
#   4. the spec as written again: signs on top of the adopted tree. These are the case's main report/<case>.* files.
run_adopt() {
  rm -rf "site/$case_name" ".mirror-cache/$case_name"
  mkdir -p "$report" "$RUNNER_TEMP/spec" ".mirror-cache/$case_name"
  tree_hash "$case_name" >"$report/$case_name.tree-before"
  local spec="$RUNNER_TEMP/spec/$case_name.yml" derived="$RUNNER_TEMP/spec/$case_name.derived.yml"
  write_spec "$spec"
  awk '/^index_sign:/ { skip = 1; next } skip && /^[[:space:]]/ { next } { skip = 0; print }' "$spec" >"$derived"
  sync_step "$derived" "$case_name.derived"
  if [ -e "$served/c/index.json.sigstore.json" ]; then echo signed; else echo unsigned; fi >"$report/$case_name.derived.signature"
  tree_hash "$case_name" >"$report/$case_name.derived.tree"
  sync_step "$spec" "$case_name.refused"
  tree_hash "$case_name" >"$report/$case_name.refused.tree"
  sync_step "$spec" "$case_name.adopt" --adopt-served-index
  sync_step "$spec" "$case_name"
}

run() {
  if [ "$case_name" = adopt-served ]; then
    run_adopt
    return
  fi
  mkdir -p "$report" "$RUNNER_TEMP/spec" ".mirror-cache/$case_name"
  tree_hash "$case_name" >"$report/$case_name.tree-before"
  local spec="$RUNNER_TEMP/spec/$case_name.yml"
  write_spec "$spec"
  sync_step "$spec" "$case_name"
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
      local pkg roots=0
      while IFS= read -r pkg; do
        # A package path comes from a remote index: only a plain relative path may reach a file name.
        [[ "$pkg" =~ ^[a-z0-9][a-z0-9._-]*(/[a-z0-9][a-z0-9._-]*)*$ ]] || fail "upstream package path '$pkg' is not a plain relative path"
        fetch_upstream "p/$pkg.json" "$scratch/p/$pkg.json"
        cmp "$scratch/p/$pkg.json" "$served/p/$pkg.json" || fail "root $pkg differs from the upstream's"
        roots=$((roots + 1))
      done < <(jq -r '.packages | keys[]' "$scratch/c/index.json")
      # The reader's floor: an empty catalog compares no root and must not pass as "every root equal".
      [ "$roots" -ge 1 ] || fail "no root was compared: the upstream catalog lists no package"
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
      # The served root must list a tag, or the client checks run against an empty mirror: an older ocx-mirror
      # served a signed root with no tag when its subset selected nothing (subset-libc-miss holds the refusal).
      jq -e '(.tags | length) >= 1' "$served/p/e2e/release.json" >/dev/null || fail "served e2e/release root lists no tag"
      ;;
    subset-unsigned | tampered-warn)
      [ -s "$served/c/index.json" ] || fail "no index served"
      jq -e '(.tags | length) >= 1' "$served/p/e2e/release.json" >/dev/null || fail "served e2e/release root lists no tag"
      [ ! -e "$served/c/index.json.sigstore.json" ] || fail "a signature file is served"
      ;;
    resign-tampered)
      # V-18: each package failed with its own code 77 and was not copied; a failed mirror-signed source is staged,
      # so the report says `unchanged` and the tree is untouched (the expect row).
      local pkg
      for pkg in e2e/claims e2e/none; do
        jq -e --arg pkg "$pkg" \
          '[.sources[].packages[] | select(.name == $pkg and .outcome == "failed" and .failure.code == 77)] | length == 1' \
          "$report/$case_name.json" >/dev/null || fail "report does not show $pkg failed with code 77"
      done
      ;;
    resign-foreign-sbom)
      # V-18: the one package fails 77 `package_signer_not_listed`, not copied, because an SBOM attestation of its
      # shared amd64 child is by another signer than the upstream publishers (resign.rs verify_all).
      jq -e '.sources[0].packages | length == 1 and .[0].name == "e2e/release" and .[0].outcome == "failed"
             and .[0].failure.code == 77 and .[0].failure.slug == "package_signer_not_listed"
             and (.[0].detail | test("an SBOM attestation of sha256:[0-9a-f]{64} does not verify under the upstream publishers"))' \
        "$report/$case_name.json" >/dev/null || fail "report does not show e2e/release failed 77 on an unverifiable SBOM attestation"
      ;;
    subset-libc-miss)
      # Subsets red: plain linux/amd64 against libc.glibc entries is a near miss. The package fails 78 and its detail
      # names the filter as written and the entry the package offers; the source refuses with the same slug, so nothing
      # is signed or served (the tree row, registry-yml.md "A subset that selects nothing is reported").
      jq -e '.sources[0].failure.slug == "subset_selects_nothing"
             and (.sources[0].packages | length == 1 and .[0].name == "e2e/release" and .[0].outcome == "failed"
                  and .[0].failure == {"code": 78, "slug": "subset_selects_nothing"}
                  and .[0].tags_skipped >= 1
                  and (.[0].detail | contains("platforms: [linux/amd64]") and contains("linux/amd64+libc.glibc")))' \
        "$report/$case_name.json" >/dev/null || fail "report does not show e2e/release and the source refused 78 subset_selects_nothing, naming platforms: [linux/amd64] and the offered linux/amd64+libc.glibc"
      ;;
    resign-tampered-failfast)
      # V-18: fail-fast stops after the first failed package in catalog order, which is e2e/claims, so e2e/none is
      # never attempted and the report holds that one package. The exit code is its own (77).
      jq -e '.sources[0].packages | length == 1 and .[0].name == "e2e/claims" and .[0].outcome == "failed" and .[0].failure.code == 77' \
        "$report/$case_name.json" >/dev/null || fail "report does not end at e2e/claims failed with code 77"
      ;;
    adopt-served)
      local step
      [ "$(cat "$report/$case_name.derived.rc")" = 0 ] || fail "step 1 (derived sync) exited $(cat "$report/$case_name.derived.rc")"
      [ "$(cat "$report/$case_name.derived.signature")" = unsigned ] || fail "step 1 served a signature"
      step="$report/$case_name.refused"
      [ "$(cat "$step.rc")" = 65 ] || fail "step 2 (no record) exited $(cat "$step.rc"), expected 65"
      grep -qF -- "is not the one this mirror last published" "$step.log" || fail "step 2 log lacks the served_index_unrecognized message"
      [ "$(cat "$report/$case_name.derived.tree")" = "$(cat "$step.tree")" ] || fail "step 2 changed the served tree"
      step="$report/$case_name.adopt"
      [ "$(cat "$step.rc")" = 0 ] || fail "step 3 (--adopt-served-index) exited $(cat "$step.rc"), expected 0"
      jq -e '.sources[0].served_index_adoption | .outcome == "adopted" and (.digest | test("^sha256:[0-9a-f]{64}$"))' \
        "$step.json" >/dev/null || fail "step 3 report does not show the served index adopted"
      [ -s "$served/c/index.json.sigstore.json" ] || fail "no mirror signature served after step 4"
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
  elif [ "$want_tree" = absent ]; then
    [ "$after" = absent ] || fail "a served tree exists although the case requires none"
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
