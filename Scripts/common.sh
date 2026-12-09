#!/usr/bin/env bash
# Sourced by the scripts and mise tasks: where SwiftPM's scratch directory and
# the bundle's intermediate builds go.
#
# KOBAN_BUILD_ROOT points them at another disk (a cache volume, say) and is set
# per machine in the git-ignored mise.local.toml. It is used only while it
# exists and is writable; an unplugged disk falls back to .build in the
# checkout instead of failing or creating a stray directory under /Volumes.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -n "${KOBAN_BUILD_ROOT:-}" ] && [ -d "$KOBAN_BUILD_ROOT" ] && [ -w "$KOBAN_BUILD_ROOT" ]; then
	BUILD_ROOT="${KOBAN_BUILD_ROOT%/}"
	SCRATCH="$BUILD_ROOT/swiftpm"
else
	BUILD_ROOT="$ROOT/.build"
	SCRATCH="$ROOT/.build"
fi
