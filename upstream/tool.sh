#!/bin/sh
# The fixture's whole "upstream" program. build-upstream.sh fills the two tokens in per platform,
# so the archive bytes differ between linux/amd64 and linux/arm64.
echo "e2e-tool @VERSION@ @PLATFORM@"
