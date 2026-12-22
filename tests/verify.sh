#!/usr/bin/env bash
# Lint and stub tests, the same locally and in CI. Needs podman, or ENGINE=docker.
set -euo pipefail
cd "$(dirname "$0")/.."
ENGINE="${ENGINE:-podman}"
run() { "$ENGINE" run --rm -v "$PWD":/repo:ro -w /repo "$@"; }

run docker.io/koalaman/shellcheck:v0.11.0 ./*/*.sh
# actionlint does not know the $/ syntax for an action in the same repository yet.
run docker.io/rhysd/actionlint:1.7.12 -ignore 'specifying action "\$/'
run ghcr.io/zizmorcore/zizmor:1.30.1 --offline .
for t in tests/*-test.sh; do bash "$t"; done
