#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
if ! blood --version | grep -F 'blood 0.0.22 ' >/dev/null; then
  echo 'Cooktop requires Blood 0.0.22 on PATH.' >&2
  exit 1
fi
# Build away from the live plugin to avoid shell reloads on every compiler write.
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp sampler/*.blood sampler/linux.c "$scratch/"
(
  cd "$scratch"
  export BLOOD_CPU="${BLOOD_CPU:-generic}"
  blood check
  blood test --release
  blood build --release -o cooktop-sampler
)
install -m755 "$scratch/cooktop-sampler" ./cooktop-sampler
