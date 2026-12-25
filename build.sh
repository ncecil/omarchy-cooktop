#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
platform=$(uname -s)
vm=false
if [[ $# == 1 && $1 == --with-vm ]]; then
  [[ $platform == Darwin ]] || { echo '--with-vm requires macOS.' >&2; exit 1; }
  command -v go >/dev/null || { echo '--with-vm requires Go 1.24 or later.' >&2; exit 1; }
  vm=true
elif [[ $# != 0 ]]; then
  echo 'Usage: ./build.sh [--with-vm]' >&2
  exit 2
fi
if [[ $platform == Darwin ]]; then
  export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
fi
if ! blood --version | grep -F 'blood 0.0.22 ' >/dev/null; then
  echo 'Cooktop requires Blood 0.0.22 on PATH.' >&2
  exit 1
fi
# Build away from the live plugin to avoid shell reloads on every compiler write.
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp sampler/*.blood sampler/*.c "$scratch/"
(
  cd "$scratch"
  export BLOOD_CPU="${BLOOD_CPU:-generic}"
  blood check
  blood test --release
  blood build --release -o cooktop-sampler
)
if [[ $platform == Darwin ]]; then
  swiftc macos/Sample.swift tests/macos.swift -o "$scratch/tests"
  "$scratch/tests"
  app="$scratch/Cooktop.app/Contents"
  mkdir -p "$app/MacOS" "$app/Resources"
  swiftc -O macos/*.swift -o "$app/MacOS/Cooktop"
  install -m755 "$scratch/cooktop-sampler" "$app/MacOS/"
  cp macos/Info.plist "$app/"
  plutil -insert CFBundleShortVersionString -string "$(plutil -extract version raw manifest.json)" "$app/Info.plist"
  cp -R LICENSE notices "$app/Resources/"
  if $vm; then ./macos/vm/build.sh "$app"; fi
  codesign -s - "$scratch/Cooktop.app"
  # Replace the signed bundle as a unit. Merging can leave stale executables.
  if [[ -e Cooktop.app || -L Cooktop.app ]]; then
    mv Cooktop.app "$scratch/previous.app"
  fi
  mv "$scratch/Cooktop.app" Cooktop.app
  codesign --verify --deep --strict Cooktop.app
fi
install -m755 "$scratch/cooktop-sampler" ./cooktop-sampler
