#!/bin/sh
set -eu

repo_root="$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)"
output="$repo_root/build/gpt-proxy"
targets="${1:-ios,iossimulator}"
export GOBIN="$output/bin"
export PATH="$GOBIN:$PATH"
mkdir -p "$GOBIN"

cd "$repo_root/proxy/gpt"
go install golang.org/x/mobile/cmd/gobind golang.org/x/mobile/cmd/gomobile
gomobile bind -target="$targets" -iosversion=17.0 -trimpath \
    -o "$output/VenusGPTProxy.xcframework" .
