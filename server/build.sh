#!/bin/bash
# 編出 Windows / macOS / Linux 的電腦端程式。需要 Go 1.22 以上。
set -euo pipefail
cd "$(dirname "$0")"
OUT=${OUT:-../dist}; mkdir -p "$OUT"
b() { CGO_ENABLED=0 GOOS=$1 GOARCH=$2 go build -trimpath -ldflags "-s -w" -o "$OUT/$3" .; }
b windows amd64 PhotoMover-Windows.exe
b darwin arm64 PhotoMover-Mac-AppleSilicon
b darwin amd64 PhotoMover-Mac-Intel
b linux amd64 PhotoMover-Linux
ls -l "$OUT"
