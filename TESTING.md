# Testing

Every check is a dispatched workflow. A check prints its V-row, its half (red or green), the command, and the observed value against the expected one. Exit codes compare as numbers, documents as canonical JSON. Dispatch commands and order are in [README.md](./README.md). Add `--ref hex/signing-dogfood-mirror` to every `gh workflow run` until the fixture lands.

Exit codes are ocx and ocx-mirror's: 0 success, 1 a per-package failure under `on_error: continue`, and 65, 77, 78, 79 and 81 as named by each row.

## Package workflows

`mirror-specs-<case>.yml` runs these stages: `pipeline plan`, `pipeline prepare`, `ocx package test`, `pipeline push`, `pipeline notify`.

```sh
ocx-mirror package pipeline plan --spec specs/<case>/mirror.yml --format json > plan.json
ocx-mirror package pipeline prepare --spec specs/<case>/mirror.yml --version <v> --plan plan.json
ocx-mirror package pipeline push --spec specs/<case>/mirror.yml ...
```

Clients then run `scripts/expect-client.sh <check>` through `client-check.yml`, from a fresh `OCX_HOME`. Packages are `ghcr.io/ocx-sh/e2e-mirror/<case>:<tag>`; platforms are `linux/amd64` and `linux/arm64`.

| Check | Command | Expected | Half and V-row |
|---|---|---|---|
| `v01-green` | `ocx package verify --attestation --type cyclonedx --certificate-identity <mirror-specs-url-index-sbom.yml@refs/heads/hex/signing-dogfood-mirror> --certificate-oidc-issuer https://token.actions.githubusercontent.com --platform <p> url-index-sbom:1.0.0`, then `ocx package sbom --no-verify --type cyclonedx` | verify 0; document equals asset `tool-1.0.0-linux-<arch>.cdx.json` | green, V-01 |
| `v01-red` | `ocx package sbom --no-verify --platform <p>` on `url-index-sbom-badsha:1.0.0` and `:1.1.0`, `url-index-sbom-invalid:1.1.0` | 79 each; control `url-index-sbom-invalid:1.0.0` exits 0 | red, V-01 |
| `v02` | `ocx package sbom --no-verify --type cyclonedx --platform linux/arm64` on `asset-sbom:1.0.0` and `asset-sbom-nooverride:1.0.0`, each exit 0 | `asset-sbom` document equals the arm64 asset; `asset-sbom-nooverride` document equals the amd64 asset and differs from the arm64 asset | green and red, V-02 |
| `v03` | `ocx package sbom --no-verify ... command-sbom:1.0.0` | 0; property `ocx-mirror:sbom-source` is `command`, both platforms | green, V-03 |
| `v04-v05` | `ocx package sbom --no-verify --platform <p>` on `command-broken` and `command-broken-invalid`, tags `1.0.0` and `1.1.0` | 79 each: nothing was attested or published | red, V-04 and V-05 |
| `v06` | `ocx package sbom --no-verify ... minimal-sbom:1.0.0` | 0; `metadata.tools.components[0].name` is `ocx-mirror`; source `generated`; every file component has a SHA-256; one carries the upstream archive's sha256 | green, V-06 |
| `v07` | `ocx package verify [--attestation --type cyclonedx] --certificate-identity <identity> ... minimal-sbom:1.0.0` | wrong workflow identity 77; the `mirror-specs-minimal-sbom.yml` identity 0; both for signature and attestation | red and green, V-07 |
| `v08` | `ocx package sbom --no-verify ... pypi-sbom:latest` | 0; at least one component with `pkg:oci/...@sha256:<64 hex>`; none carries a nested SBOM | green, V-08 |
| `v09` | `ocx package verify --attestation --type cyclonedx ... pypi-sbom:latest`, then `ocx package sbom` | verify 0; property `ocx-mirror-sdk:syft-version` present once | green, V-09 |
| `v10` | `ocx package verify --certificate-identity <mirror-specs-minimal-sbom.yml> ... other-workflow:scratch`; the same with `upstream-release.yml` identity; then every `tags` entry of `minimal-sbom` on both platforms | first 77; second 0; every tag verifies with the one `minimal-sbom` identity | red and green, V-10 |
| `v11` | `gh api repos/ocx-sh/e2e-mirror/actions/runs/<run_id>/jobs` for a `mode=mirror` dispatch | event `workflow_dispatch`; at least one `backfill*` job and one successful mirror job; zero `backfill*` jobs not `skipped` | red, V-11 |
| `v12` | `ocx --format json package sbom --no-verify --type cyclonedx --platform <p> <target>:<tag>` over `tags` and both platforms | every tag and platform carries one attestation; total equals `expected_sboms`; dispatch again after a second backfill with the same value | green, V-12 |

Spec-level outcomes the workflow itself asserts: `command-broken` fails 65 "wrote no document", `command-broken-invalid` fails 65 "not CycloneDX 1.5-1.7", `url-index-sbom-badsha` fails 65 on the sha256 mismatch, `url-index-sbom-invalid` fails 65 for 1.1.0. A failing mirror run is the expected result for those four cases.

## Registry sync

`registry-sync.yml` runs `scripts/expect-sync.sh run <case>` (the only step with the signing secrets), then `scripts/expect-sync.sh check <case>`. The run is:

```sh
ocx-mirror registry sync <registry/<case>.yml with the public key substituted> --cache-dir .mirror-cache/<case> --format json
```

`check` compares the sync's exit code, a fixed log message, and the served tree (`written`, or `unchanged` against the hash taken before the run).

| Case | Exit | Log message | Served tree | Extra assertion | Half and V-row |
|---|---|---|---|---|---|
| `full` | 0 | none | written | `c/index.json`, its `.sigstore.json` and every root equal the upstream bytes (`cmp`) | green, V-13 and V-14 |
| `full-default` | 0 | none | written | derived `c/index.json` differs from the upstream; no signature file | red, V-14 |
| `subset-nosigner` | 78 | `always rewrites the index` | unchanged | none | red, V-21 |
| `subset-signed` | 0 | none | written | signature file served | green, V-16 and V-22 |
| `subset-tags` | 0 | none | written | signature file served | green, V-17 |
| `subset-unsigned` | 0 | none | written | index served, no signature file | green, V-23 |
| `resign-key` | 0 | none | written | signature file served | green, V-19 |
| `resign-tampered` | 1 | none | unchanged | report shows `e2e/claims` and `e2e/none` failed with code 77 | red, V-18 |
| `resign-tampered-failfast` | 77 | none | unchanged | none | red, V-18 |
| `resign-warn` | 65 | ``needs `enforce` on every source`` | unchanged | none | red, V-18 |
| `tampered-enforce` | 65 | none | unchanged | none | red, V-15 |
| `tampered-verbatim` | 65 | none | unchanged | none | red, V-15 |
| `tampered-signed` | 65 | none | unchanged | none | red, V-15 |
| `expired-enforce` | 81 | none | unchanged | none | red, V-15 |
| `tampered-warn` | 0 | none | written | index served, no signature file | green, V-15 |

A rejected run never saves the rollback mark or the site cache, so a failed assertion publishes nothing.

## Registry client checks

Each check builds a client config with `index = https://ocx-sh.github.io/e2e-mirror/<case>/e2e.ocx.sh`, an `index_signature` mode, `index_publishers` (`upstream`: the e2e-index `pages.yml` keyless identity; `mirror`: `keys/e2e-mirror-key.pub`; `none`), and `[mirrors."ghcr.io"]` pointing at `ghcr.io/ocx-sh/e2e-mirror/sync-<case>`. The root is `e2e.ocx.sh/e2e/release:0.1.0`.

| Check | Command | Expected | Half and V-row |
|---|---|---|---|
| `v13` | client `full`, `enforce`, upstream signer: `ocx index sync e2e.ocx.sh`; `ocx package verify [--attestation --type cyclonedx] --platform <p> <root>` with no flags and with the upstream release identity; then with an unlisted identity | sync 0; every verify 0; the unlisted identity 77 | green and red, V-13 |
| `v14` | `ocx index sync e2e.ocx.sh` on `full` with the upstream signer, then with the mirror key | upstream signer 0; mirror key 77 | green and red, V-14 |
| `v15` | HTTP GET on `tampered-warn/e2e.ocx.sh/c/index.json` and `.../index.json.sigstore.json` | 200; 404 | green, V-15 |
| `v16` | client `subset-signed`, `enforce`, mirror key: `ocx package verify [--attestation --type cyclonedx] --platform linux/amd64 <root>`; manifest and referrer lookups at GHCR | verify 0; destination image index digest differs from the upstream's and lists only `linux/amd64`; the amd64 manifest has at least one signature; the image index has 0 | green (V-16), red (V-17) |
| `v17` | for every tag of the served `subset-tags` root: destination and upstream image index digest | equal for each tag; at least one tag compared | green, V-17 |
| `v19` | client `resign-key`, `enforce`, mirror key: `ocx index sync e2e.ocx.sh`; `ocx package verify --key keys/e2e-mirror-key.pub [--attestation --type cyclonedx] --platform <p> <root>` | all 0; served root `publishers` equal the upstream entries plus one `key` entry holding the mirror key | green, V-19 |
| `v20-offline` | `fulcio.sigstore.dev`, `rekor.sigstore.dev` and `tuf-repo-cdn.sigstore.dev` resolve to `0.0.0.0`; `ocx package verify --offline` with the upstream release identity; then `ocx index sync` and `ocx package verify --offline --key keys/e2e-mirror-key.pub` | keyless 81; mirror key 0 for the index, packages and attestations | red and green, V-20 |
| `v22` | `ocx index sync e2e.ocx.sh` on `subset-signed`, `enforce`, with the upstream signer, then with the mirror key | upstream signer 77; mirror key 0 | red and green, V-22 |
| `v23` | HTTP GET on `subset-unsigned/e2e.ocx.sh/c/index.json` and its signature; `ocx index sync` under `warn` and under `off` | 200; 404; both sync 0; `warn` prints a warning, `off` prints none | green, V-23 |

Groups: `all-sbom` runs `v01-green` through `v10`; `all-registry` runs `v13` through `v23`. `v11` and `v12` are dispatched alone.

## Not covered here

- Per-pull-request halves of the rows labelled PR (unit renders, local-registry signing, scripted commands, golden workflow renders, the rollback mark and downgrade guard, V-24, V-25, V-27 to V-31) live in ocx-mirror's acceptance suite.
- Documentation rows (V-26) are checked in ocx-mirror and the SDK repository.
- Nothing here exercises Sigstore outside GitHub-hosted runners.
