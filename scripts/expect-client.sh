#!/usr/bin/env bash
# One client-side check of what the mirror published, run by .github/workflows/client-check.yml.
#
#   scripts/expect-client.sh <check>
#
# Every check names its V-row (the plan's verification matrix) and prints, per assertion, the row, the half (red = must
# fail, green = must pass), the command, and the observed value against the expected one. A mismatch is counted and the
# script exits 1 after the last assertion of the check. Exit codes are compared as numbers and documents as parsed JSON
# (jq); the one loose match is a log line, where ocx has no structured form (V-23).
#
# Runs from anywhere on a clean runner. Each client gets a fresh OCX_HOME and its own config.toml. GHCR credentials
# arrive as OCX_AUTH_ghcr_io_USER / OCX_AUTH_ghcr_io_TOKEN, the same variables ocx reads. The mirror's public key is read
# from keys/e2e-mirror-key.pub and nowhere else.
#
# Inputs, all through the environment: RUN_ID (v11), TAGS (v10, v12; comma separated, default 1.0.0), TARGET and
# EXPECTED_SBOMS (v12).
set -euo pipefail

check="${1:-}"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
key_file="$repo_root/keys/e2e-mirror-key.pub"

owner_repo="ocx-sh/e2e-mirror"
pkg_base="ghcr.io/$owner_repo"
pages="https://ocx-sh.github.io/e2e-mirror"
upstream_index="https://ocx-sh.github.io/e2e-index/keyless"
upstream_repo="ocx-sh/e2e-package"
issuer="https://token.actions.githubusercontent.com"
# Every workflow of this repository is dispatched on the loop's branch, so every certificate identity carries this ref.
wf_ref="refs/heads/hex/signing-dogfood-mirror"
release_identity="https://github.com/ocx-sh/e2e-package/.github/workflows/release.yml@refs/heads/main"
index_identity="https://github.com/ocx-sh/e2e-index/.github/workflows/pages.yml@refs/heads/main"
root_ref="e2e.ocx.sh/e2e/release:0.1.0"
platforms=(linux/amd64 linux/arm64)

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
out="$work/stdout"
err="$work/stderr"
fails=0

# ---------------------------------------------------------------- assertions

# verdict <row> <half> <what> <observed> <expected>
verdict() {
  if [ "$4" = "$5" ]; then
    printf '  PASS %s %s: %s observed=%s expected=%s\n' "$1" "$2" "$3" "$4" "$5"
  else
    printf '  FAIL %s %s: %s observed=%s expected=%s\n' "$1" "$2" "$3" "$4" "$5"
    fails=$((fails + 1))
  fi
}

# expect_exit <row> <half> <want> <command...>: stdout and stderr land in $out and $err.
expect_exit() {
  local row="$1" half="$2" want="$3" rc=0
  shift 3
  printf '[%s %s] $ %s\n' "$row" "$half" "$*"
  "$@" >"$out" 2>"$err" || rc=$?
  verdict "$row" "$half" "exit code" "$rc" "$want"
  if [ "$rc" != "$want" ]; then tail -n 5 "$err" | sed 's/^/    stderr: /'; fi
}

# jq_is <row> <half> <what> <expected> <file> <filter> [jq args...]: the filter's raw output against the expectation.
jq_is() {
  local row="$1" half="$2" what="$3" want="$4" file="$5" filter="$6" got
  shift 6
  got="$(jq -r "$@" "$filter" "$file")"
  verdict "$row" "$half" "$what" "$got" "$want"
}

canon_sha() { jq -cS . "$1" | sha256sum | cut -d' ' -f1; }

same_json() { # same_json <row> <half> <what> <file a> <file b>
  verdict "$1" "$2" "$3 (canonical JSON sha256)" "$(canon_sha "$4")" "$(canon_sha "$5")"
}

differs_json() { # differs_json <row> <half> <what> <file a> <file b>
  local a b
  a="$(canon_sha "$4")"
  b="$(canon_sha "$5")"
  if [ "$a" != "$b" ]; then verdict "$1" "$2" "$3 (canonical JSON sha256 differ)" differ differ; else verdict "$1" "$2" "$3 (canonical JSON sha256 differ)" "same $a" differ; fi
}

finish() {
  if [ "$fails" -ne 0 ]; then
    printf 'FAILED %s: %s assertion(s) did not hold\n' "$check" "$fails" >&2
    exit 1
  fi
  printf 'OK %s\n' "$check"
}

# ---------------------------------------------------------------- helpers

spec_identity() { printf 'https://github.com/%s/.github/workflows/mirror-specs-%s.yml@%s' "$owner_repo" "$1" "$wf_ref"; }

# sbom_prop <document> <property name>: the value, or "absent".
sbom_prop() { jq -r --arg n "$2" '[.metadata.properties[]? | select(.name == $n) | .value] | first // "absent"' "$1"; }

# fetch_sbom <row> <half> <ref> <platform> <dest>: the attached CycloneDX document, unverified (content check only).
fetch_sbom() {
  expect_exit "$1" "$2" 0 ocx package sbom --no-verify --type cyclonedx --platform "$4" --output "$5" "$3"
}

# asset <version> <asset name> <dest>: a release asset of this repository's fixture upstream.
asset() { curl -fsS --retry 3 -o "$3" "https://github.com/$owner_repo/releases/download/upstream-v$1/$2"; }

fetch_url() { curl -fsS --retry 3 -o "$2" "$1"; }
http_code() { curl -s --retry 3 -o /dev/null -w '%{http_code}' "$1"; }

# A fresh OCX_HOME and config for one client. new_client <case> <index_signature> <publishers: upstream|mirror|none>
# points e2e.ocx.sh at the case's served index and ghcr.io traffic at the case's copies.
new_client() {
  local case_name="$1" mode="$2" pubs="$3"
  OCX_HOME="$(mktemp -d "$work/home.XXXXXX")"
  export OCX_HOME
  export OCX_CONFIG="$OCX_HOME/config.toml"
  {
    printf '[registries."e2e.ocx.sh"]\n'
    printf 'index = "%s/%s/e2e.ocx.sh"\n' "$pages" "$case_name"
    printf 'index_signature = "%s"\n' "$mode"
    case "$pubs" in
      upstream) printf 'index_publishers = [{ kind = "keyless", oidc_issuer = "%s", identity = "%s", claims = { source_repository_identifier = "1455949056" } }]\n' "$issuer" "$index_identity" ;;
      mirror) printf 'index_publishers = [{ kind = "key", key_pem = %s }]\n' "$(jq -Rs . "$key_file")" ;;
      none) ;;
    esac
    printf '\n[mirrors."ghcr.io"]\nregistry = "%s/sync-%s"\n' "$pkg_base" "$case_name"
  } >"$OCX_CONFIG"
  printf 'client: index %s/%s/e2e.ocx.sh, index_signature=%s, publishers=%s, mirror ghcr.io -> %s/sync-%s\n' "$pages" "$case_name" "$mode" "$pubs" "$pkg_base" "$case_name"
}

# A fresh home with no config, for packages addressed by their registry path.
plain_client() {
  OCX_HOME="$(mktemp -d "$work/home.XXXXXX")"
  export OCX_HOME
  export OCX_CONFIG="$OCX_HOME/config.toml"
  : >"$OCX_CONFIG"
}

ghcr_token() { # ghcr_token <repository>
  curl -fsS -u "${OCX_AUTH_ghcr_io_USER:?}:${OCX_AUTH_ghcr_io_TOKEN:?}" "https://ghcr.io/token?service=ghcr.io&scope=repository:$1:pull" | jq -r .token
}

accept_manifests='application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json'

# manifest_of <repository> <tag or digest> <body file>: writes the manifest body, prints its digest.
manifest_of() {
  local token
  token="$(ghcr_token "$1")"
  curl -fsS --retry 3 -D "$work/headers" -H "Authorization: Bearer $token" -H "Accept: $accept_manifests" \
    -o "$3" "https://ghcr.io/v2/$1/manifests/$2"
  tr -d '\r' <"$work/headers" | awk -F': ' 'tolower($1) == "docker-content-digest" { print $2 }'
}

# sigstore_referrers <repository> <digest>: how many Sigstore-bundle signatures reference the digest. Referrers API
# first, the cosign fallback tag (sha256-<hex>) when the registry has none.
sigstore_referrers() {
  local token
  token="$(ghcr_token "$1")"
  if curl -fsS -H "Authorization: Bearer $token" -H 'Accept: application/vnd.oci.image.index.v1+json' \
    -o "$work/referrers.json" "https://ghcr.io/v2/$1/referrers/$2" 2>/dev/null; then
    :
  elif ! curl -fsS -H "Authorization: Bearer $token" -H "Accept: $accept_manifests" \
    -o "$work/referrers.json" "https://ghcr.io/v2/$1/manifests/sha256-${2#sha256:}" 2>/dev/null; then
    echo '{"manifests":[]}' >"$work/referrers.json"
  fi
  jq '[.manifests[]? | select((.artifactType // "") | startswith("application/vnd.dev.sigstore.bundle"))] | length' "$work/referrers.json"
}

# block_sigstore: the offline cases. The three Sigstore hosts resolve to 0.0.0.0, and the block is itself checked.
block_sigstore() {
  local host
  printf '0.0.0.0 fulcio.sigstore.dev rekor.sigstore.dev tuf-repo-cdn.sigstore.dev\n' | sudo -n tee -a /etc/hosts >/dev/null
  for host in fulcio.sigstore.dev rekor.sigstore.dev tuf-repo-cdn.sigstore.dev; do
    verdict V-20 setup "$host resolves to" "$(getent hosts "$host" | awk '{ print $1; exit }')" 0.0.0.0
  done
}

key_verify=(--key "$key_file")
upstream_verify=(--certificate-identity "$release_identity" --certificate-oidc-issuer "$issuer")

# ---------------------------------------------------------------- SBOM cases

check_v01_green() {
  plain_client
  local ref="$pkg_base/url-index-sbom:1.0.0" plat arch
  for plat in "${platforms[@]}"; do
    arch="${plat#linux/}"
    expect_exit V-01 green 0 ocx package verify --attestation --type cyclonedx --certificate-identity "$(spec_identity url-index-sbom)" --certificate-oidc-issuer "$issuer" --platform "$plat" "$ref"
    fetch_sbom V-01 green "$ref" "$plat" "$work/doc-$arch.json"
    asset 1.0.0 "tool-1.0.0-linux-$arch.cdx.json" "$work/asset-$arch.json"
    same_json V-01 green "$plat attested document equals the upstream asset" "$work/doc-$arch.json" "$work/asset-$arch.json"
  done
}

check_v01_red() {
  plain_client
  local plat ver
  for plat in "${platforms[@]}"; do
    # Every sha256 is wrong: no version of -badsha may exist.
    for ver in 1.0.0 1.1.0; do
      expect_exit V-01 red 79 ocx package sbom --no-verify --platform "$plat" "$pkg_base/url-index-sbom-badsha:$ver"
    done
    # 1.1.0 carries the invalid document: it was not published, while 1.0.0 (the control) was.
    expect_exit V-01 red 79 ocx package sbom --no-verify --platform "$plat" "$pkg_base/url-index-sbom-invalid:1.1.0"
    expect_exit V-01 green 0 ocx package sbom --no-verify --platform "$plat" "$pkg_base/url-index-sbom-invalid:1.0.0"
  done
}

check_v02() {
  plain_client
  local arch
  for arch in amd64 arm64; do asset 1.0.0 "tool-1.0.0-linux-$arch.cdx.json" "$work/asset-$arch.json"; done
  fetch_sbom V-02 green "$pkg_base/asset-sbom:1.0.0" linux/arm64 "$work/override-arm64.json"
  same_json V-02 green "asset-sbom arm64 document equals the arm64 asset" "$work/override-arm64.json" "$work/asset-arm64.json"
  fetch_sbom V-02 red "$pkg_base/asset-sbom-nooverride:1.0.0" linux/arm64 "$work/nooverride-arm64.json"
  same_json V-02 red "asset-sbom-nooverride arm64 document equals the amd64 asset" "$work/nooverride-arm64.json" "$work/asset-amd64.json"
  differs_json V-02 red "asset-sbom-nooverride arm64 document differs from the arm64 asset" "$work/nooverride-arm64.json" "$work/asset-arm64.json"
}

check_v03() {
  plain_client
  local plat
  for plat in "${platforms[@]}"; do
    fetch_sbom V-03 green "$pkg_base/command-sbom:1.0.0" "$plat" "$work/doc.json"
    verdict V-03 green "$plat ocx-mirror:sbom-source" "$(sbom_prop "$work/doc.json" ocx-mirror:sbom-source)" command
  done
}

check_v04_v05() {
  plain_client
  local spec row plat ver
  for spec in command-broken:V-04 command-broken-invalid:V-05; do
    row="${spec#*:}"
    for plat in "${platforms[@]}"; do
      for ver in 1.0.0 1.1.0; do
        expect_exit "$row" red 79 ocx package sbom --no-verify --platform "$plat" "$pkg_base/${spec%:*}:$ver"
      done
    done
  done
}

check_v06() {
  plain_client
  local ref="$pkg_base/minimal-sbom:1.0.0" plat arch
  for plat in "${platforms[@]}"; do
    arch="${plat#linux/}"
    fetch_sbom V-06 green "$ref" "$plat" "$work/doc.json"
    asset 1.0.0 "tool-1.0.0-linux-$arch.tar.gz" "$work/archive.tgz"
    jq_is V-06 green "$plat metadata.tools.components[0].name" ocx-mirror "$work/doc.json" '.metadata.tools.components[0].name'
    verdict V-06 green "$plat ocx-mirror:sbom-source" "$(sbom_prop "$work/doc.json" ocx-mirror:sbom-source)" generated
    jq_is V-06 green "$plat file components, each with a SHA-256 hash" true "$work/doc.json" \
      '[.components[]? | select(.type == "file")] | (length >= 1) and all(.[]; any(.hashes[]?; .alg == "SHA-256" and (.content | test("^[0-9a-f]{64}$"))))'
    # shellcheck disable=SC2016 # $sha is a jq variable
    jq_is V-06 green "$plat a file component carries the upstream archive's sha256" true "$work/doc.json" \
      'any(.components[]?; .type == "file" and any(.hashes[]?; .content == $sha))' --arg sha "$(sha256sum "$work/archive.tgz" | cut -d' ' -f1)"
  done
}

check_v07() {
  plain_client
  local ref="$pkg_base/minimal-sbom:1.0.0" mode
  for mode in signature attestation; do
    local flags=()
    [ "$mode" = attestation ] && flags=(--attestation --type cyclonedx)
    expect_exit V-07 red 77 ocx package verify "${flags[@]}" --certificate-identity "$(spec_identity wrong-workflow)" --certificate-oidc-issuer "$issuer" --platform linux/amd64 "$ref"
    expect_exit V-07 green 0 ocx package verify "${flags[@]}" --certificate-identity "$(spec_identity minimal-sbom)" --certificate-oidc-issuer "$issuer" --platform linux/amd64 "$ref"
  done
}

check_v08() {
  plain_client
  local plat
  for plat in "${platforms[@]}"; do
    fetch_sbom V-08 green "$pkg_base/pypi-sbom:latest" "$plat" "$work/doc.json"
    jq_is V-08 green "$plat interpreter listed as pkg:oci/...@sha256:..." true "$work/doc.json" \
      '[.components[]? | select((.purl // "") | test("^pkg:oci/.+@sha256:[0-9a-f]{64}"))] | length >= 1'
    jq_is V-08 green "$plat no nested SBOM under an OCI component" true "$work/doc.json" \
      '[.components[]? | select((.purl // "") | startswith("pkg:oci/")) | select(has("components") or any(.externalReferences[]?; .type == "bom"))] | length == 0'
  done
}

check_v09() {
  plain_client
  local ref="$pkg_base/pypi-sbom:latest" plat
  for plat in "${platforms[@]}"; do
    expect_exit V-09 green 0 ocx package verify --attestation --type cyclonedx --certificate-identity "$(spec_identity pypi-sbom)" --certificate-oidc-issuer "$issuer" --platform "$plat" "$ref"
    fetch_sbom V-09 green "$ref" "$plat" "$work/doc.json"
    jq_is V-09 green "$plat ocx-mirror-sdk:syft-version is present" true "$work/doc.json" \
      '[.metadata.properties[]? | select(.name == "ocx-mirror-sdk:syft-version")] | length == 1'
  done
}

check_v10() {
  plain_client
  local tag plat
  # Red: signed by upstream-release.yml, so the package workflow's identity must not match.
  expect_exit V-10 red 77 ocx package verify --certificate-identity "$(spec_identity minimal-sbom)" --certificate-oidc-issuer "$issuer" "$pkg_base/other-workflow:scratch"
  # The control: the same package does verify under the workflow that really signed it.
  expect_exit V-10 green 0 ocx package verify --certificate-identity "https://github.com/$owner_repo/.github/workflows/upstream-release.yml@$wf_ref" --certificate-oidc-issuer "$issuer" "$pkg_base/other-workflow:scratch"
  # One identity covers the mirror run's tag and every backfilled tag.
  IFS=',' read -r -a tags <<<"${TAGS:-1.0.0}"
  for tag in "${tags[@]}"; do
    for plat in "${platforms[@]}"; do
      expect_exit V-10 green 0 ocx package verify --certificate-identity "$(spec_identity minimal-sbom)" --certificate-oidc-issuer "$issuer" --platform "$plat" "$pkg_base/minimal-sbom:$tag"
    done
  done
}

check_v11() {
  local run_id="${RUN_ID:-}" repo="${GITHUB_REPOSITORY:-$owner_repo}"
  [[ "$run_id" =~ ^[0-9]+$ ]] || {
    echo "run_id must be digits, got '$run_id'" >&2
    exit 64
  }
  gh api --paginate "repos/$repo/actions/runs/$run_id" >"$work/run.json"
  gh api --paginate "repos/$repo/actions/runs/$run_id/jobs" --jq '.jobs[] | {name, conclusion}' | jq -s . >"$work/jobs.json"
  jq_is V-11 red "run event" workflow_dispatch "$work/run.json" '.event'
  jq_is V-11 red "run is a generated spec workflow" true "$work/run.json" '.path | startswith(".github/workflows/mirror-specs-")'
  # The reader's floor: the run has backfill jobs to judge and mirror jobs that really ran.
  jq_is V-11 red "backfill jobs found" true "$work/jobs.json" '[.[] | select(.name | startswith("backfill"))] | length >= 1'
  jq_is V-11 red "jobs that ran for the mirror" true "$work/jobs.json" '[.[] | select((.name | startswith("backfill") | not) and .conclusion == "success")] | length >= 1'
  jq_is V-11 red "backfill jobs not concluded skipped" 0 "$work/jobs.json" '[.[] | select((.name | startswith("backfill")) and .conclusion != "skipped")] | length'
}

# V-12: the SBOM attestation count over TAGS and both platforms, against EXPECTED_SBOMS. Dispatch after a backfill, then
# after a second backfill with the same expectation: an unchanged count is convergence.
check_v12() {
  plain_client
  local target="${TARGET:-minimal-sbom}" expected="${EXPECTED_SBOMS:-}" tag plat total=0 n rc
  [[ "$expected" =~ ^[0-9]+$ ]] || {
    echo "expected_sboms must be digits, got '$expected'" >&2
    exit 64
  }
  [[ "$target" =~ ^[a-z0-9-]+$ ]] || {
    echo "target must be a spec case name, got '$target'" >&2
    exit 64
  }
  IFS=',' read -r -a tags <<<"${TAGS:-1.0.0}"
  for tag in "${tags[@]}"; do
    for plat in "${platforms[@]}"; do
      rc=0
      ocx --format json package sbom --no-verify --type cyclonedx --platform "$plat" "$pkg_base/$target:$tag" >"$out" 2>"$err" || rc=$?
      n=0
      if [ "$rc" = 0 ]; then n="$(jq '[.attestations[] | select(.shadowed | not)] | length' "$out")"; fi
      printf '[V-12 green] %s:%s %s: exit %s, %s attestation(s)\n' "$target" "$tag" "$plat" "$rc" "$n"
      verdict V-12 green "$tag $plat carries an SBOM attestation" "$((n >= 1 ? 1 : 0))" 1
      total=$((total + n))
    done
  done
  verdict V-12 green "total CycloneDX attestations over TAGS" "$total" "$expected"
}

# ---------------------------------------------------------------- registry cases

check_v13() {
  local plat
  new_client full enforce upstream
  expect_exit V-13 green 0 ocx index sync e2e.ocx.sh
  for plat in "${platforms[@]}"; do
    expect_exit V-13 green 0 ocx package verify --platform "$plat" "$root_ref"
    expect_exit V-13 green 0 ocx package verify --attestation --type cyclonedx --platform "$plat" "$root_ref"
    expect_exit V-13 green 0 ocx package verify "${upstream_verify[@]}" --platform "$plat" "$root_ref"
    expect_exit V-13 green 0 ocx package verify --attestation --type cyclonedx "${upstream_verify[@]}" --platform "$plat" "$root_ref"
    # A signer list without the real signer.
    expect_exit V-13 red 77 ocx package verify --certificate-identity "https://github.com/ocx-sh/e2e-package/.github/workflows/not-the-signer.yml@refs/heads/main" --certificate-oidc-issuer "$issuer" --platform "$plat" "$root_ref"
    expect_exit V-13 red 77 ocx package verify --attestation --type cyclonedx --certificate-identity "https://github.com/ocx-sh/e2e-package/.github/workflows/not-the-signer.yml@refs/heads/main" --certificate-oidc-issuer "$issuer" --platform "$plat" "$root_ref"
  done
}

check_v14() {
  new_client full enforce upstream
  expect_exit V-14 green 0 ocx index sync e2e.ocx.sh
  # Red: the same served index judged against the mirror key, which did not sign it.
  new_client full enforce mirror
  expect_exit V-14 red 77 ocx index sync e2e.ocx.sh
}

check_v15() {
  local base="$pages/tampered-warn/e2e.ocx.sh/c"
  verdict V-15 green "tampered-warn serves c/index.json (HTTP)" "$(http_code "$base/index.json")" 200
  verdict V-15 green "tampered-warn serves no c/index.json.sigstore.json (HTTP)" "$(http_code "$base/index.json.sigstore.json")" 404
}

# V-16 and the red half of V-17, on the platform-subset case.
check_v16() {
  local dest="$owner_repo/sync-subset-signed/$upstream_repo" tag=0.1.0 d_digest u_digest plat_digest
  new_client subset-signed enforce mirror
  # V-16 green: per-platform signatures and SBOM attestations verify against the upstream publishers in the root.
  expect_exit V-16 green 0 ocx package verify --platform linux/amd64 "$root_ref"
  expect_exit V-16 green 0 ocx package verify --attestation --type cyclonedx --platform linux/amd64 "$root_ref"
  d_digest="$(manifest_of "$dest" "$tag" "$work/dest-index.json")"
  u_digest="$(manifest_of "$upstream_repo" "$tag" "$work/up-index.json")"
  # V-17 red: a platform subset is a different image index, holding only the selected platform.
  verdict V-17 red "subset-signed $tag destination index digest differs from the upstream's" "$([ "$d_digest" != "$u_digest" ] && echo differ || echo "same $d_digest")" differ
  jq_is V-17 red "subset-signed $tag destination index holds only linux/amd64" '["linux/amd64"]' "$work/dest-index.json" \
    '[.manifests[] | .platform.os + "/" + .platform.architecture] | sort'
  # V-16: the upstream image-index signature is not copied; the reader is first shown to see a signature that exists.
  plat_digest="$(jq -r '.manifests[0].digest' "$work/dest-index.json")"
  verdict V-16 green "reader floor: signatures on the destination amd64 manifest (at least one)" "$([ "$(sigstore_referrers "$dest" "$plat_digest")" -ge 1 ] && echo ">=1" || echo 0)" ">=1"
  verdict V-16 red "signatures on the destination image index" "$(sigstore_referrers "$dest" "$d_digest")" 0
}

check_v17() {
  local dest="$owner_repo/sync-subset-tags/$upstream_repo" tag d_digest u_digest n=0
  fetch_url "$pages/subset-tags/e2e.ocx.sh/p/e2e/release.json" "$work/root.json"
  jq_is V-17 green "served root lists tags (reader floor, at least one)" true "$work/root.json" '(.tags | length) >= 1'
  while IFS= read -r tag; do
    d_digest="$(manifest_of "$dest" "$tag" "$work/dest.json")"
    u_digest="$(manifest_of "$upstream_repo" "$tag" "$work/up.json")"
    verdict V-17 green "tag $tag destination image index digest equals the upstream's" "$d_digest" "$u_digest"
    n=$((n + 1))
  done < <(jq -r '.tags | keys[]' "$work/root.json")
  printf 'compared %s tag(s)\n' "$n"
}

check_v19() {
  local plat
  new_client resign-key enforce mirror
  expect_exit V-19 green 0 ocx index sync e2e.ocx.sh
  for plat in "${platforms[@]}"; do
    expect_exit V-19 green 0 ocx package verify "${key_verify[@]}" --platform "$plat" "$root_ref"
    expect_exit V-19 green 0 ocx package verify "${key_verify[@]}" --attestation --type cyclonedx --platform "$plat" "$root_ref"
  done
  fetch_url "$pages/resign-key/e2e.ocx.sh/p/e2e/release.json" "$work/served.json"
  fetch_url "$upstream_index/p/e2e/release.json" "$work/upstream.json"
  # shellcheck disable=SC2016 # $up, $k, $u, $s are jq variables
  jq_is V-19 green "served root publishers = upstream entries + the mirror key entry" true "$work/served.json" \
    '($up[0].publishers) as $u | .publishers as $s
     | ($u | length) >= 1 and ($s | length) == ($u | length) + 1 and $s[0:($u | length)] == $u
     and $s[-1].kind == "key" and (($s[-1].key_pem | gsub("\\s"; "")) == ($k | gsub("\\s"; "")))' \
    --slurpfile up "$work/upstream.json" --rawfile k "$key_file"
}

check_v20() {
  local plat
  block_sigstore
  new_client resign-key off none
  # Red: only the upstream keyless list. The trust root cannot be fetched and none is cached.
  expect_exit V-20 red 81 ocx package verify --offline "${upstream_verify[@]}" --platform linux/amd64 "$root_ref"
  # Green: only the mirror key, for the index, the packages and their SBOM attestations.
  new_client resign-key enforce mirror
  expect_exit V-20 green 0 ocx index sync e2e.ocx.sh
  for plat in "${platforms[@]}"; do
    expect_exit V-20 green 0 ocx package verify --offline "${key_verify[@]}" --platform "$plat" "$root_ref"
    expect_exit V-20 green 0 ocx package verify --offline "${key_verify[@]}" --attestation --type cyclonedx --platform "$plat" "$root_ref"
  done
}

check_v22() {
  new_client subset-signed enforce upstream
  expect_exit V-22 red 77 ocx index sync e2e.ocx.sh
  new_client subset-signed enforce mirror
  expect_exit V-22 green 0 ocx index sync e2e.ocx.sh
}

check_v23() {
  local base="$pages/subset-unsigned/e2e.ocx.sh/c"
  verdict V-23 green "subset-unsigned serves c/index.json (HTTP)" "$(http_code "$base/index.json")" 200
  verdict V-23 green "subset-unsigned serves no c/index.json.sigstore.json (HTTP)" "$(http_code "$base/index.json.sigstore.json")" 404
  new_client subset-unsigned warn upstream
  expect_exit V-23 green 0 ocx index sync e2e.ocx.sh
  verdict V-23 green "warn: stderr carries a warning" "$(grep -ciE 'warn' "$err" | awk '{ print ($1 >= 1) ? "yes" : "no" }')" yes
  new_client subset-unsigned off upstream
  expect_exit V-23 green 0 ocx index sync e2e.ocx.sh
  verdict V-23 green "off: stderr carries no warning" "$(grep -ciE 'warn' "$err" || true)" 0
}

case "$check" in
  v01-green) check_v01_green ;;
  v01-red) check_v01_red ;;
  v02) check_v02 ;;
  v03) check_v03 ;;
  v04-v05) check_v04_v05 ;;
  v06) check_v06 ;;
  v07) check_v07 ;;
  v08) check_v08 ;;
  v09) check_v09 ;;
  v10) check_v10 ;;
  v11) check_v11 ;;
  v12) check_v12 ;;
  v13) check_v13 ;;
  v14) check_v14 ;;
  v15) check_v15 ;;
  v16) check_v16 ;;
  v17) check_v17 ;;
  v19) check_v19 ;;
  v20-offline) check_v20 ;;
  v22) check_v22 ;;
  v23) check_v23 ;;
  *)
    echo "usage: scripts/expect-client.sh <check>   (see .github/workflows/client-check.yml for the list)" >&2
    exit 64
    ;;
esac
finish
