#!/usr/bin/env bash
# Called by ./build.sh --with-vm before signing the app.
set -euo pipefail
app=$(cd "$1" && pwd -P)
cd "$(dirname "$0")"

go test ./...
go build -trimpath -buildvcs=false -ldflags="-s -w" -o "$app/MacOS/cooktop-vm" .
codesign -f -s - "$app/MacOS/cooktop-vm"
mkdir -p "$app/Resources/agents"
for tool in dagger docker; do
  ln -s ../../MacOS/cooktop-vm "$app/Resources/agents/$tool"
done

licenses="$app/Resources/notices"
cp "$(go list -m -f '{{.Dir}}' go.opentelemetry.io/proto/otlp)/LICENSE" "$licenses/otlp.txt"
cp "$(go list -m -f '{{.Dir}}' google.golang.org/protobuf)/LICENSE" "$licenses/protobuf.txt"
goroot=$(go env GOROOT)
if [[ ! -f "$goroot/LICENSE" ]]; then goroot="$goroot/.."; fi
cp "$goroot/LICENSE" "$licenses/go.txt"
