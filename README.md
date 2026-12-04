# e2e-mirror

Dispatched end-to-end fixture for [ocx-mirror](https://github.com/ocx-sh/ocx-mirror). It proves four things against real infrastructure: a real Sigstore certificate, GHCR and a Pages-served index.

- SBOMs for mirrored packages: from the upstream, from a spec command, and generated.
- Signed registry mirroring: copied signatures and SBOM attestations verify against the upstream's signers.
- Subsets: tag, package and platform selections, and the index signer a subset requires.
- Re-signing: the mirror's own key signs packages, SBOMs and the index.

Per-pull-request halves of the same rows run in ocx-mirror's acceptance suite against a local registry. [TESTING.md](./TESTING.md) lists each case's command and expected exit code.

The fixture lives on the branch `hex/signing-dogfood-mirror` until its pull request lands. `main` holds only the license, this file and one stub per workflow, so `workflow_dispatch` finds every workflow. A stub fails with "dispatch this workflow on hex/signing-dogfood-mirror". Dispatch always with `--ref hex/signing-dogfood-mirror`.

## Cases

"Red" means the check must fail; "green" means it must pass. V-rows come from the signing dogfood mirror plan's verification matrix.

### SBOM cases (package workflows)

Each case is a spec under `specs/<case>/mirror.yml` with the generated workflow `.github/workflows/mirror-specs-<case>.yml`. The fixture's own upstream is the GitHub releases `upstream-v1.0.0` and `upstream-v1.1.0` of this repository.

| Case | What it proves | V-row | Dispatch | Expected outcome |
|---|---|---|---|---|
| `url-index-sbom` | Version index points at upstream CycloneDX assets with sha256 | V-01 | `mirror-specs-url-index-sbom.yml`, check `v01-green` | Green: attestation verifies, document equals the upstream asset |
| `url-index-sbom-badsha` | Wrong sha256 refuses the version | V-01 | `mirror-specs-url-index-sbom-badsha.yml`, check `v01-red` | Red: run fails 65, no version published, client exit 79 |
| `url-index-sbom-invalid` | Invalid upstream document refuses the version | V-01 | `mirror-specs-url-index-sbom-invalid.yml`, check `v01-red` | Red: 1.1.0 fails 65 and is absent; 1.0.0 is the control |
| `asset-sbom` | Platform override picks the arm64 asset | V-02 | `mirror-specs-asset-sbom.yml`, check `v02` | Green: arm64 carries its own document |
| `asset-sbom-nooverride` | Without the override arm64 gets the amd64 document | V-02 | `mirror-specs-asset-sbom-nooverride.yml`, check `v02` | Red: arm64 document equals the amd64 asset and differs from the arm64 asset |
| `command-sbom` | The SDK syft helper output is attested | V-03 | `mirror-specs-command-sbom.yml`, check `v03` | Green: `ocx-mirror:sbom-source` is `command` |
| `command-broken` | A command that writes nothing fails | V-04 | `mirror-specs-command-broken.yml`, check `v04-v05` | Red: run fails 65 "wrote no document", nothing attested |
| `command-broken-invalid` | A command writing invalid CycloneDX fails | V-05 | `mirror-specs-command-broken-invalid.yml`, check `v04-v05` | Red: run fails 65 "not CycloneDX 1.5-1.7" |
| `minimal-sbom` | `sbom: {}` generates a document naming ocx-mirror | V-06, V-07 | `mirror-specs-minimal-sbom.yml`, checks `v06`, `v07` | Green: tool, components and SHA-256 hashes; wrong identity 77, spec identity 0 |
| `pypi-sbom` | PyPI source lists the interpreter as `pkg:oci`; syft report measured | V-08, V-09 | `mirror-specs-pypi-sbom.yml`, checks `v08`, `v09`, `v09-report` | Green: interpreter component, no nested SBOM, `ocx-mirror-sdk:syft-version` present; the `sbom` job log holds one syft report line per platform (`v09-report` takes the run id of the dispatch) |
| `cargo-build` | A cargo source is built on each native runner, tested, signed, cascaded | B-1 | `mirror-specs-cargo-build.yml`, check `b01-cargo-build` | Green: `cargo-llvm-lines` 0.4.48 on all six targets (linux, darwin, windows; amd64 and arm64) |
| `cargo-build-sbom` | The cargo build leg with `sbom: {}` and the `cargo-cyclonedx` toolchain | B-2 | `mirror-specs-cargo-build-sbom.yml`, check `b02-cargo-build-sbom` | Green: CycloneDX attestation verifies and the document reads on five targets (no windows/arm64: the pinned cargo-cyclonedx has no leaf for it) |
| `cargo-build-libonly` | A crate with no binary target is refused at plan | B-4 | `mirror-specs-cargo-build-libonly.yml` | Red by design: `semver` has `bin_names: []`; `pipeline plan` exits 65 and no prepare runner starts |
| `command-build` | `build.command` (`recipes/zstd.py`, zig + cmake + ninja from the `build` group) cross-builds zstd 1.5.7 on one Linux runner | B-3 | `mirror-specs-command-build.yml`, check `b03-command-build` | Green: five platforms, each tested natively |
| `command-build-partial` | A command build that fails on linux/arm64 while `specs/command-build-partial/fail-on-linux-arm64` exists | B-5 | `mirror-specs-command-build-partial.yml` | Red on linux/arm64 (run Partial, cascade withheld); remove the toggle file, commit, dispatch again: green, linux/arm64 backfilled |
| one workflow per spec | A signature from another workflow file does not verify | V-10 | `upstream-release.yml`, check `v10` | Red: `other-workflow:scratch` with the package identity 77; green with its own identity 0 |
| `backfill-sbom` | A tag with no SBOM and no signature gets both from a backfill dispatch, and a second dispatch adds nothing | V-10, V-11, V-12 | `upstream-release.yml` (job `seed-backfill`) seeds `backfill-sbom:1.0.0`; then `mirror-specs-backfill-sbom.yml` with `-f mode=backfill -f dry_run=false`, twice; checks `v12` (0, 2, 2), `v10-backfill` | Green: 0 attestations after seeding, 1 per platform after the backfill and after the second one; signature and SBOM verify under the `mirror-specs-backfill-sbom.yml` identity, not `minimal-sbom`'s |
| backfill skip | A scheduled or mirror-mode run skips backfill jobs | V-11 | `mirror-specs-minimal-sbom.yml` with `mode: mirror`, check `v11` | Red: every `backfill*` job `skipped` |
| failed spec runs | The red SBOM cases fail in the push stage, not before | V-01, V-04, V-05 | check `run-outcome` with the run id of each failing dispatch, `workflow` the spec case and `failing_job` the failing job, e.g. `gh workflow run client-check.yml --ref hex/signing-dogfood-mirror -f case=run-outcome -f run_id=<id> -f workflow=command-broken -f failing_job=sbom` | Red: a `workflow_dispatch` of `mirror-specs-<case>.yml` on this ref; `discover` succeeded; every `<failing_job>*` job `failure`: `push` for V-01 red, `sbom` for `command-broken` and `command-broken-invalid` (V-04, V-05) |

#### Build-leg crate choice

`cargo-build*` build `cargo-llvm-lines` 0.4.48 (`min: "0.4.48"`, `max: "0.4.49"` exclusive, one version). The criterion is: a binary crate with a `Cargo.lock` in the `.crate`, no prebuilt GitHub release binaries, and no native (`links`) C dependency. `windows-sys` and `linux-raw-sys` appear in every candidate's tree; they are Rust-only bindings, so the criterion applied is "no C dependency".

| Crate | bins | Cargo.lock in `.crate` | GitHub release binaries | native `links` crate | Linux build | Verdict |
|---|---|---|---|---|---|---|
| **cargo-llvm-lines 0.4.48** | `cargo-llvm-lines` | yes | none (0 assets on the latest 10 releases) | none | `cargo install --locked -j 4`: 43.7 s, 34 deps | **chosen** |
| cargo-expand 1.0.129 | `cargo-expand` | yes | none | only `prettyplease` (a Rust-only `links` marker) | not timed | spare: MSRV 1.96, 204 packages |
| cargo-show-asm 0.2.65 | `cargo-asm` | yes | none | none | not timed | spare: bin name differs from the crate |
| cargo-sort 2.1.5 | `cargo-sort` | yes | yes (3 archives per release) | none | not timed | rejected: prebuilt binaries |
| cargo-hack 0.6.47 | `cargo-hack` | yes | yes (19 assets) | none | not timed | rejected: prebuilt binaries |
| semver 1.0.28 | none (`bin_names: []`, `has_lib: true`) | yes | none | none | n/a | lib-only red case (`cargo-build-libonly`) |

Measured on a shared host (1-min load 115-155 on 12 cores), so the timing is an upper bound. Whether it builds on all six targets is settled only by the dispatch on the real runners.

The build tools (`[group.build.tools]` in `ocx.toml`): zig 0.14.1, cmake 4.5.1, ninja 1.13.2, uv 0.13.12, cargo-cyclonedx 0.5.9. The three cargo specs do not extend `specs/_base.yml`, whose `assets`, `asset_type` and `metadata` a cargo spec refuses.

### Registry cases (`registry-sync.yml`)

Each case is `registry/<case>.yml`, a sync of the upstream index `https://ocx-sh.github.io/e2e-index/keyless`. The served tree is at `https://ocx-sh.github.io/e2e-mirror/<case>/e2e.ocx.sh`.

| Case | What it proves | V-row | Dispatch | Expected outcome |
|---|---|---|---|---|
| `full` | Verbatim copy: index, signature and roots equal the upstream's; copied signatures verify | V-13, V-14 | `registry-sync.yml` case `full`; checks `v13`, `v14` | Green: sync exit 0, `cmp` identical; clients verify against the upstream signer |
| `full-default` | Default derived index is not the upstream's and unsigned | V-14 | case `full-default` | Red: exit 0, `c/index.json` differs, no signature file |
| `subset-nosigner` | A subset needs an index signer | V-21 | case `subset-nosigner` | Red: exit 78 "always rewrites the index", nothing served |
| `subset-signed` | Subset signed by the mirror; per-platform signatures verify | V-16, V-17, V-22 | case `subset-signed`; checks `v16`, `v22` | Green: exit 0; upstream signer 77, mirror key 0 |
| `subset-libc-miss` | A subset that selects nothing is refused, never served empty | none | case `subset-libc-miss` | Red: exit 1, `e2e/release` and the source fail 78 `subset_selects_nothing`, nothing served |
| `subset-tags` | Tag and package subsets copy byte for byte | V-17 | case `subset-tags`; check `v17` | Green: destination image index digest equals the upstream's per tag |
| `subset-unsigned` | Explicit unsigned subset | V-23 | case `subset-unsigned`; check `v23` | Green: exit 0, no signature file; `warn` warns, `off` accepts |
| `resign-key` | Re-signing signs packages, SBOMs and the index; tags `0.1.1*` and `0.1.2*` of `e2e/release` | V-19, V-20 | case `resign-key`; checks `v19`, `v20-offline` (root `0.1.1`) | Green: mirror key verifies everything, also with Sigstore blocked |
| `resign-foreign-sbom` | A package with an SBOM attestation by a signer outside its publishers is not re-signed: tag `0.1.0` of `e2e/release`, whose amd64 child carries one by `other-signer.yml` | V-18 | case `resign-foreign-sbom` | Red: exit 1; `e2e/release` fails 77 `package_signer_not_listed`, not copied; `served_index` `unchanged` |
| `resign-tampered` | Unverified packages are not re-signed | V-18 | case `resign-tampered` | Red: exit 1; `e2e/claims` and `e2e/none` fail 77, neither copied; `served_index` `unchanged` |
| `resign-tampered-failfast` | The same with `fail_fast` | V-18 | case `resign-tampered-failfast` | Red: exit 77; the report prints and ends at `e2e/claims` failed 77, `e2e/none` is never attempted |
| `resign-warn` | `resign` needs `enforce` on every source | V-18 | case `resign-warn` | Red: exit 65 at load |
| `tampered-enforce`, `tampered-verbatim`, `tampered-signed` | Refuted upstream catalog fails the source | V-15 | each case | Red: process exit 1 (`on_error: continue`), source failure 65, `served_index` `refused`, nothing written; `upstream_index` `refuted` |
| `tampered-warn` | Refuted catalog under `warn` only warns | V-15 | case `tampered-warn`; check `v15` | Green: exit 0, no signature file served |
| `expired-enforce` | Expired upstream index under `enforce` | V-15 | case `expired-enforce` | Red: process exit 1 (`on_error: continue`), source failure 81, `served_index` `refused`, nothing written |
| `adopt-served` | A derived tree becomes mirror-signed only through the adoption act | none | case `adopt-served` | Green: a chain in one run on a clean start: derived sync 0; signed sync 65 `served_index_unrecognized`, tree untouched; `--adopt-served-index` 0, `served_index_adoption` `adopted`; signed sync 0, `mirror_signed` |

## Dispatch order

Every command uses `--ref hex/signing-dogfood-mirror` until the fixture lands.

1. `gh workflow run upstream-release.yml --ref hex/signing-dogfood-mirror` publishes the two upstream releases, the `other-workflow:scratch` package and the unsigned, SBOM-less `backfill-sbom:1.0.0`. `seed-backfill` seeds once per generation: after a backfill the tag has an SBOM, so V-12's 0 is reproduced only by a new generation.
2. `gh workflow run mirror-specs-<case>.yml --ref hex/signing-dogfood-mirror` per SBOM case, in mode `mirror`. Once the integrated build renders the backfill mode, dispatch `mirror-specs-backfill-sbom.yml` with `-f mode=backfill -f dry_run=false`, check `v12` with `-f target=backfill-sbom -f expected_sboms=2`, and repeat both for convergence.
3. `gh workflow run registry-sync.yml --ref hex/signing-dogfood-mirror -f case=<case>` per registry case.
4. `gh workflow run client-check.yml --ref hex/signing-dogfood-mirror -f case=<check>` per check. The groups `all-sbom` and `all-registry` fan out one job per check. `v11`, `v12`, `v09-report` and `run-outcome` take `run_id`, `tags`, `target`, `expected_sboms`, `workflow`, `expected_outcome` and `failing_job`, and run on their own.

`registry-sync.yml` runs one case at a time. It carries each case's rollback mark and served tree from the last successful run as artifacts (`mark-<generation>-<case>`, `site-<generation>-<case>`), accepted only from a successful dispatch of that workflow in this repository, and assembles the Pages site from all of them, so dispatching one case keeps the others. A case not dispatched for 90 days drops out; dispatch it again.

The client checks run the canary `ocx` pinned in `ocx.toml`; a job fails at `Require the canary ocx` when the toolchain resolves a release build.

## Required settings

- Actions enabled; the repository's default workflow permissions are **read-only** (every workflow declares `permissions: {}` at the top, and jobs that need more declare it).
- Pages source: GitHub Actions. The `github-pages` environment must allow deployments from `hex/signing-dogfood-mirror`: its default branch policy allows only `main`, so a deploy from the feature branch is refused until the policy is widened.
- Environment `backfill` with no required reviewer.
- Secrets `E2E_MIRROR_SIGNING_KEY` and `E2E_MIRROR_SIGNING_KEY_PASSWORD`. Set each from stdin, for example `gh secret set E2E_MIRROR_SIGNING_KEY < key-file`, never with `--body` or argv.
- The matching public key in `keys/e2e-mirror-key.pub`. Clients and the sync read the key only from this file.
- Repository secrets `OCX_MIRROR_DISCORD_HOOK` and `OCX_ANNOUNCE_TOKEN`, both set to inert values. They shadow the organization secrets of the same names, because a repository secret wins over an organization secret. The fixture has no notification channel and never announces, so its workflows must not reach the real hook or the real index token.
- With the inert hook, the `notify` job of every `mirror-specs-*` run in mirror mode fails at its POST. That one red job is expected. A run counts as green when `notify` is its only failed job; a negative case fails in its named job as well.

Packages are written only under `ghcr.io/ocx-sh/e2e-mirror/<generation>/*`, by workflows with the workflow token. Client checks read them with the same token.

## Pins

| Pin | Where | State until set |
|---|---|---|
| Dev build of ocx-mirror | `ocx.toml`, the line `ocx-mirror = "ghcr.io/ocx-sh/dev/mirror:OCX_MIRROR_DEV_TAG_PLACEHOLDER"` | Replace the token with the dev build tag of `ghcr.io/ocx-sh/dev/mirror`, then run `ocx lock` |
| Mirror public key | `keys/e2e-mirror-key.pub` | Holds `E2E_MIRROR_PUBLIC_KEY_PLACEHOLDER` until the key pair exists; a sync refuses the token at load |
| `ocx-mirror-sdk` commit | `specs/command-sbom/mirror.yml`, `specs/pypi-sbom/mirror.yml`, `specs/url-index-sbom/generate.py` | A 40-hex commit; bump all three together |

## Generations

A pass that proves first runs needs state no earlier run left: packages that already hold a version make a mirror run plan nothing, and a registry case reports a second sync differently. The file `GENERATION` names a fresh namespace: every destination is `ghcr.io/ocx-sh/e2e-mirror/<generation>/...`, and the registry state artifacts carry it (`mark-<generation>-<case>`, `site-<generation>-<case>`), so the first run of a case in a new generation starts from nothing and the Pages site holds only that generation's trees. Nothing is deleted; the old generation stays where it is. To start the next one, edit `GENERATION`, run `scripts/set-generation.sh` (rewrites the spec literals; `--check` exits 65 on a stale one), regenerate the workflows and commit.

## Regenerating the workflows

The per-spec workflows under `.github/workflows/` are generated. The SBOM-command and backfill cases run only after they are regenerated with the integrated ocx-mirror build, because earlier builds do not render the `sbom` job or the backfill mode.

```sh
scripts/generate-workflows.sh          # render
scripts/generate-workflows.sh --check  # exit 65 on drift
```

`verify-generated.yml` runs the same check in CI. Never edit a generated file by hand.
