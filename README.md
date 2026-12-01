# e2e-mirror

Dispatched end-to-end fixture for [ocx-mirror](https://github.com/ocx-sh/ocx-mirror): SBOMs for mirrored packages, signed registry mirroring, subsets and re-signing.

The fixture lives on branch `hex/signing-dogfood-mirror` until its pull request lands. This branch holds only the license, this file and one stub per workflow, because `workflow_dispatch` needs each workflow file on the default branch. Dispatch every workflow with `--ref hex/signing-dogfood-mirror`; the README and TESTING on that branch describe every case.
