#!/bin/bash
# Xcode pre-build phase for the Centipede target: build the `centipede` CLI and
# the `centipede-mcp` server (release) from Packages/CentipedeKit, same invocation as
# `make cli` / `make mcp`. Both are embedded by embed-cli.sh.
# Release configuration builds a universal (arm64 + x86_64) helper; Debug
# stays host-arch. xcodebuild exports SDKROOT, ARCHS, SWIFT_* etc. that
# confuse a nested `swift build`, so run it in a clean environment.
set -euo pipefail

root="${SRCROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
dev_dir="${DEVELOPER_DIR:-$(xcode-select -p)}"

arch_flags=()
if [ "${CONFIGURATION:-}" = "Release" ]; then
    arch_flags=(--arch arm64 --arch x86_64)
fi

cd "$root/Packages/CentipedeKit"
for product in centipede centipede-mcp; do
    env -i HOME="$HOME" USER="${USER:-}" PATH="/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin" \
        DEVELOPER_DIR="$dev_dir" TMPDIR="${TMPDIR:-/tmp}" \
        swift build -c release ${arch_flags[@]+"${arch_flags[@]}"} --product "$product"
done
