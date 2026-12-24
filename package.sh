#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
[[ $(uname -sm) == 'Linux x86_64' ]] || { echo 'Requires Linux x86-64' >&2; exit 1; }
version=$(jq -r .version manifest.json)
id=$(jq -r .id manifest.json)
[[ $id == ncecil.cooktop && $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
./build.sh
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/$id" dist
cp -R BarWidget.qml Details.qml Actions.js i18n manifest.json cooktop-sampler LICENSE notices "$stage/$id/"
omarchy plugin validate "$stage/$id"
archive="cooktop-$version-linux-x86_64.tar.gz"
tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -C "$stage" -czf "dist/$archive" "$id"
(cd dist && sha256sum "$archive" > SHA256SUMS)
