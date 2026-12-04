# Testing

Every check is a dispatched workflow. A check prints its V-row, its half (red or green), the command, and the observed value against the expected one. Exit codes compare as numbers, documents as canonical JSON. Dispatch commands and order are in [README.md](./README.md). Add `--ref hex/signing-dogfood-mirror` to every `gh workflow run` until the fixture lands.

Exit codes are ocx and ocx-mirror's: 0 success, 1 a per-package failure under `on_error: continue`, and 65, 77, 78, 79 and 81 as named by each row.

## Package workflows

`mirror-specs-<case>.yml` runs these stages: `pipeline plan`, `pipeline prepare`, `ocx package test`, `pipeline push`, `pipeline notify`.

```sh
ocx-mirror package pipeline plan --spec specs/<case>/mirror.yml --format json > plan.json
ocx-mirror package pipeline prepare --spec specs/<case>/mirror.yml --version <v> --plan plan.json
ocx-mirror package pipeline sbom --spec specs/<case>/mirror.yml --bundles-dir ... --out-dir ... --plan plan.json   # only with sbom.command
ocx-mirror package pipeline push --spec specs/<case>/mirror.yml --bundles-dir ... --junit-dir ... --write-summary run-summary.json --plan plan.json
```

Clients then run `scripts/expect-client.sh <check>` through `client-check.yml`, from a fresh `OCX_HOME`, with the canary `ocx` pinned in `ocx.toml` (`scripts/resolve-ocx.sh` fails on a release build, which ignores index signing). Packages are `ghcr.io/ocx-sh/e2e-mirror/<generation>/<case>:<tag>` (the generation is the file `GENERATION`, see README); platforms are `linux/amd64` and `linux/arm64`.

| Check | Command | Expected | Half and V-row |
|---|---|---|---|
| `v01-green` | `ocx package verify --attestation --type cyclonedx --certificate-identity <mirror-specs-url-index-sbom.yml@refs/heads/hex/signing-dogfood-mirror> --certificate-oidc-issuer https://token.actions.githubusercontent.com --platform <p> url-index-sbom:1.0.0`, then `ocx package sbom --no-verify --type cyclonedx` | verify 0; document equals asset `tool-1.0.0-linux-<arch>.cdx.json` | green, V-01 |
| `v01-red` | `ocx package sbom --no-verify --platform <p>` on `url-index-sbom-badsha:1.0.0` and `:1.1.0`, `url-index-sbom-invalid:1.1.0` | 79 each; controls `url-index-sbom-invalid:1.0.0` and `url-index-sbom:1.0.0` exit 0 | red, V-01 |
| `v02` | `ocx package sbom --no-verify --type cyclonedx --platform linux/arm64` on `asset-sbom:1.0.0` and `asset-sbom-nooverride:1.0.0`, each exit 0 | `asset-sbom` document equals the arm64 asset; `asset-sbom-nooverride` document equals the amd64 asset and differs from the arm64 asset | green and red, V-02 |
| `v03` | `ocx package sbom --no-verify ... command-sbom:1.0.0` | 0; property `ocx-mirror:sbom-source` is `command`, both platforms | green, V-03 |
| `v04-v05` | `ocx package sbom --no-verify --platform <p>` on `command-broken` and `command-broken-invalid`, tags `1.0.0` and `1.1.0` | 79 each: nothing was attested or published; control `minimal-sbom:1.0.0` exits 0 | red, V-04 and V-05 |
| `v06` | `ocx package sbom --no-verify ... minimal-sbom:1.0.0` | 0; `metadata.tools.components[0].name` is `ocx-mirror`; source `generated`; every file component has a SHA-256; one carries the upstream archive's sha256 | green, V-06 |
| `v07` | `ocx package verify [--attestation --type cyclonedx] --certificate-identity <identity> ... minimal-sbom:1.0.0` | wrong workflow identity 77; the `mirror-specs-minimal-sbom.yml` identity 0; both for signature and attestation | red and green, V-07 |
| `v08` | `ocx package sbom --no-verify ... pypi-sbom:latest` | 0; at least one component with `pkg:oci/...@sha256%3A<64 hex>` (the digest colon percent-encoded as the package URL specification writes it; a literal `:` also passes); none carries a nested SBOM | green, V-08 |
| `v09` | `ocx package verify --attestation --type cyclonedx ... pypi-sbom:latest`, then `ocx package sbom` | verify 0; property `ocx-mirror-sdk:syft-version` present once | green, V-09 |
| `v09-report` | `gh api repos/ocx-sh/e2e-mirror/actions/runs/<run_id>` and the log of each successful `sbom` job of a `mirror-specs-pypi-sbom.yml` dispatch (`gh api repos/ocx-sh/e2e-mirror/actions/jobs/<id>/logs`, needs `actions: read`) | path `mirror-specs-pypi-sbom.yml` on this ref; per log exactly one report line (`{"platform":...}`) per platform of the spec, each parsing as JSON, with a non-empty `wheels` list and at least one wheel with `bundled_libs_found` above 0; at least one log read. The helper prints the report on stdout, the mirror shows it on its stderr: a report written beside the output is discarded and this check goes red while every job stays green. `SBOM_LOG_DIR=<dir of saved *.log> scripts/expect-client.sh v09-report` replays saved logs without GitHub | green, V-09 (the red is the log of run 46812275733, which holds no report line) |
| `v10` | `ocx package verify --certificate-identity <mirror-specs-minimal-sbom.yml> ... other-workflow:scratch`; the same with `upstream-release.yml` identity; then every `tags` entry of `minimal-sbom` on both platforms | first 77; second 0; every tag verifies with the one `minimal-sbom` identity | red and green, V-10 |
| `b01-cargo-build` | `ocx package verify --certificate-identity <mirror-specs-cargo-build.yml@refs/heads/hex/signing-dogfood-mirror> ... --platform <p> cargo-build:0.4.48` over all six targets (linux as `+libc.glibc`, darwin, windows; amd64, arm64) | 0 each | green, B-1 |
| `b02-cargo-build-sbom` | `ocx package verify --attestation --type cyclonedx --certificate-identity <mirror-specs-cargo-build-sbom.yml...> ...`, then `ocx package sbom --no-verify --type cyclonedx` on `cargo-build-sbom:0.4.48`, five targets (no windows/arm64) | 0 each; the document reads | green, B-2 |
| `b03-command-build` | `ocx package verify --certificate-identity <mirror-specs-command-build.yml...> ... --platform <p> command-build:1.5.7` over linux/amd64, linux/arm64, darwin/arm64, windows/amd64, windows/arm64 | 0 each | green, B-3 |
| `v10-backfill` | `ocx package verify [--attestation --type cyclonedx] --certificate-identity <identity> ... backfill-sbom:1.0.0` on both platforms, after a backfill dispatch | the `mirror-specs-backfill-sbom.yml` identity 0, `minimal-sbom`'s 77, for signature and attestation | green and red, V-10 |
| `v11` | `gh api repos/ocx-sh/e2e-mirror/actions/runs/<run_id>/jobs` for a `mode=mirror` dispatch | event `workflow_dispatch`; at least one `backfill*` job and one successful mirror job; zero `backfill*` jobs not `skipped` | red, V-11 |
| `v12` | `ocx --format json package sbom --no-verify --type cyclonedx --platform <p> <target>:<tag>` over `tags` and both platforms, with `target` `backfill-sbom` | `expected_sboms` 0 after `seed-backfill` (each tag and platform carries none; `seed-backfill` seeds once per generation, so reproducing the 0 later needs a new generation); 2 after the backfill dispatch (one per platform, no shadowed duplicate); 2 again after a second dispatch | green, V-12 |
| `run-outcome` | `gh api repos/ocx-sh/e2e-mirror/actions/runs/<run_id>` and its jobs | event `workflow_dispatch`; path `mirror-specs-<workflow>.yml`; branch `hex/signing-dogfood-mirror`; job `discover` succeeded; at least one `<failing_job>*` job exists and every one concluded `<expected_outcome>` | red, V-01, V-04, V-05 |

The failing spec cases are red twice over, from two checks. `run-outcome` shows the failing dispatch failed in the job the case fails in, passed as `failing_job` (`sbom` for the `command-broken*` cases once the integrated build renders the `sbom` job, `push` for V-01 red), after a successful `discover`; the package-absent checks (`v01-red`, `v04-v05`) show nothing was published, each against a control that must exist (`url-index-sbom:1.0.0`, `minimal-sbom:1.0.0`). The workflow does not assert the failure text: the exit code 65 and its message ("wrote no document", "not CycloneDX 1.5-1.7", the sha256 mismatch) are in the run's log for a reader to confirm, and the dispatched run is expected to end red.

The build-leg cases are dispatched like any package workflow. `cargo-build`, `cargo-build-sbom` and `command-build` are expected green (six, six and five platforms). Two are red by design: `cargo-build-libonly` fails at `pipeline plan` with exit 65 ("no binary target") before any prepare runner starts (read the run's jobs: only `discover` runs, nothing is published); `command-build-partial` is red on linux/arm64 while `specs/command-build-partial/fail-on-linux-arm64` exists (linux/amd64 builds, the run reads Partial, the cascade is withheld), and green on the next dispatch after the file is removed in a commit (linux/arm64 is backfilled).

## Registry sync

`registry-sync.yml` runs `scripts/expect-sync.sh run <case>` (the only step with the signing secrets), then `scripts/expect-sync.sh check <case>`. The run is:

```sh
ocx-mirror registry sync <registry/<case>.yml with the public key substituted> --cache-dir .mirror-cache/<case> --format json
```

`check` compares the sync's exit code, a fixed log message, the report's `upstream_index` and `served_index` for the one source (a refused source must also carry its own failure code, 65 or 81, and `served_index` `refused`, never the exit code alone: those four cases run under `on_error: continue`, which renders the report and exits 1), and the served tree (`written`, or `unchanged` against the hash taken before the run). `-` marks a field the run does not produce (no report exists for a load-time rejection, so those rows read none; a package failure under `fail_fast` still prints one) or the plan does not define. A `guard` step refuses to upload a report, tree or mark that contains `PRIVATE KEY`.

| Case | Exit | Log message | Report `upstream_index` / `served_index` | Served tree | Extra assertion | Half and V-row |
|---|---|---|---|---|---|---|
| `full` | 0 | none | `verified` / `verbatim` | written | `c/index.json`, its `.sigstore.json` and every root equal the upstream bytes (`cmp`) | green, V-13 and V-14 |
| `full-default` | 0 | none | `verified` / `derived_unsigned` | written | derived `c/index.json` differs from the upstream; no signature file | red, V-14 |
| `subset-nosigner` | 78 | `always rewrites the index` | not asserted (a source refused under `fail_fast` prints the report; the exit code and message carry the case) | unchanged | none | red, V-21 |
| `subset-signed` | 0 | none | `verified` / `mirror_signed` | written | signature file served | green, V-16 and V-22 |
| `subset-libc-miss` | 1 | none | `verified` / `unchanged`; source failure code 78 | unchanged | `e2e/release` failed 78 `subset_selects_nothing`, detail names `linux/amd64+libc.glibc`; source slug `subset_selects_nothing` | red, Subsets (no V-row; needs an ocx-mirror build with `31650f4`) |
| `subset-tags` | 0 | none | `verified` / `mirror_signed` | written | signature file served | green, V-17 |
| `subset-unsigned` | 0 | none | `verified` / `derived_unsigned` | written | index served, no signature file | green, V-23 |
| `resign-key` | 0 | none | `verified` / `mirror_signed` | written | signature file served | green, V-19 |
| `resign-foreign-sbom` | 1 | none | `verified` / `unchanged` | unchanged | report holds `e2e/release` failed with code 77, slug `package_signer_not_listed`, detail naming an SBOM attestation that does not verify | red, V-18 |
| `resign-tampered` | 1 | none | `verified` / `unchanged` | unchanged | report shows `e2e/claims` and `e2e/none` failed with code 77 | red, V-18 |
| `resign-tampered-failfast` | 77 | none | `verified` / `unchanged` | unchanged | report holds one package, `e2e/claims`, failed with code 77 (fail-fast stops there) | red, V-18 |
| `resign-warn` | 65 | ``needs `enforce` on every source`` | none (load-time refusal) | unchanged | none | red, V-18 |
| `tampered-enforce` | 1 | none | `refuted` / `refused`; source failure code 65 | unchanged | none | red, V-15 |
| `tampered-verbatim` | 1 | none | `refuted` / `refused`; source failure code 65 | unchanged | none | red, V-15 |
| `tampered-signed` | 1 | none | `refuted` / `refused`; source failure code 65 | unchanged | none | red, V-15 |
| `expired-enforce` | 1 | none | `refuted` / `refused`; source failure code 81 | unchanged | none | red, V-15 |
| `tampered-warn` | 0 | none | `refuted` / `derived_unsigned` | written | index served, no signature file | green, V-15 |
| `adopt-served` | 0 | none | `verified` / `mirror_signed` | written | chain, see below | green, no V-row |

`adopt-served` runs a chain on its own state (it removes its served tree and cache first): the spec without `index_sign` syncs a derived tree (exit 0, no signature); the spec as written is refused (exit 65, log "is not the one this mirror last published", tree unchanged); `--adopt-served-index` exits 0 and reports `served_index_adoption` `adopted` with a `sha256:` digest; the spec as written then signs (exit 0). The chain's main report is the last step's.

A rejected run never uploads the `mark-<generation>-<case>` or `site-<generation>-<case>` artifact (both are uploaded at the end of a fully successful job; `mark-<generation>-<case>` holds the rollback `*.mark` and the served-index record `*.served`), so a failed assertion publishes nothing. The next run restores the newest artifact of the exact name whose run was a successful dispatch of `registry-sync.yml` in this repository (`scripts/accepted-artifact.sh`).

## Registry client checks

Each check builds a client config with `index = https://ocx-sh.github.io/e2e-mirror/<case>/e2e.ocx.sh`, an `index_signature` mode, `index_publishers` (`upstream`: the e2e-index `pages.yml` keyless identity; `mirror`: `keys/e2e-mirror-key.pub`; `none`), and `[mirrors."ghcr.io"]` pointing at `ghcr.io/ocx-sh/e2e-mirror/sync-<case>`. Every `e2e/release` entry declares `os.features` `libc.glibc`, so `<p>` here is `linux/amd64+libc.glibc` or `linux/arm64+libc.glibc`, and `subset-signed` selects `linux/amd64+libc.glibc`: a plain `linux/amd64` selects no entry. The root is `e2e.ocx.sh/e2e/release:0.1.0`, except `v19` and `v20-offline`, whose `resign-key` mirror holds only `0.1.1*` and `0.1.2*` and so verify `:0.1.1`.

| Check | Command | Expected | Half and V-row |
|---|---|---|---|
| `v13` | client `full`, `enforce`, upstream signer: `ocx index sync e2e.ocx.sh`; `ocx package verify [--attestation --type cyclonedx] --platform <p> <root>` with no flags and with the upstream release identity; then with an unlisted identity | sync 0; every verify 0; the unlisted identity 77, except the amd64 signature verify, 65 `candidate_limit_exhausted`: that child carries 19 bundles, past the 8 ocx examines | green and red, V-13 |
| `v14` | `ocx index sync e2e.ocx.sh` on `full` with the upstream signer, then with the mirror key | upstream signer 0 | green, V-14 (the red is `full-default` in `registry-sync`) |
| `v15` | HTTP GET on `tampered-warn/e2e.ocx.sh/c/index.json` and `.../index.json.sigstore.json` | 200; 404 | green, V-15 |
| `v16` | client `subset-signed`, `enforce`, mirror key: `ocx package verify [--attestation --type cyclonedx] --platform linux/amd64+libc.glibc <root>`; image index digest and platforms through `ocx --remote index update` and `index list --platforms`; the amd64 manifest digest and the referrer counts through the GHCR API, which ocx cannot answer | verify 0; destination image index digest differs from the upstream's and lists only `linux/amd64`; the amd64 manifest has at least one signature; the image index has 0 | green (V-16), red (V-17) |
| `v17` | for every tag of the served `subset-tags` root: destination and upstream image index digest through `ocx --remote index update` | equal for each tag; at least one tag compared | green, V-17 |
| `v19` | client `resign-key`, `enforce`, mirror key: `ocx index sync e2e.ocx.sh`; `ocx package verify --key keys/e2e-mirror-key.pub [--attestation --type cyclonedx] --platform <p> <root>` | all 0; served root `publishers` equal the upstream entries plus one `key` entry holding the mirror key | green, V-19 |
| `v20-offline` | `ocx index sync` online first (a fresh home, signature checking off, so no Sigstore state exists); then `fulcio.sigstore.dev`, `rekor.sigstore.dev`, `tuf-repo-cdn.sigstore.dev` and `oauth2.sigstore.dev` resolve to `0.0.0.0` and `::`, checked through every lookup path; `ocx --offline package verify` with the upstream release identity; then `ocx index sync` and `ocx --offline package verify --key keys/e2e-mirror-key.pub` | keyless 81 (the trust root, not an unresolved tag); mirror key 0 for the index, packages and attestations | red and green, V-20 |
| `v22` | `ocx index sync e2e.ocx.sh` on `subset-signed`, `enforce`, with the upstream signer, then with the mirror key | upstream signer 77; mirror key 0 | red and green, V-22 |
| `v23` | HTTP GET on `subset-unsigned/e2e.ocx.sh/c/index.json` and its signature; `ocx index sync` under `warn` and under `off` | 200; 404; both sync 0; `warn` prints a warning, `off` prints none | green, V-23 |

Groups: `all-sbom` runs `v01-green` through `v10`; `all-registry` runs `v13` through `v23`. `v10-backfill`, `v11`, `v12`, `v09-report` and `run-outcome` are dispatched alone.

## Not covered here

- Per-pull-request halves of the rows labelled PR (unit renders, local-registry signing, scripted commands, golden workflow renders, the rollback mark and downgrade guard, V-24, V-25, V-27 to V-31) live in ocx-mirror's acceptance suite.
- Documentation rows (V-26) are checked in ocx-mirror and the SDK repository.
- Nothing here exercises Sigstore outside GitHub-hosted runners.
