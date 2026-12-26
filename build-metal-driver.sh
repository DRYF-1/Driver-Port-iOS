#!/usr/bin/env bash
# Builds the optional Direct Metal driver used by the Driver SF iOS app.
# Requires XENIOS_SOURCE and XENIOS_BUILD to be set in the environment.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"

echo "==> Building Direct Metal driver from XeniOS sources"
if [[ -z "${XENIOS_SOURCE:-}" || -z "${XENIOS_BUILD:-}" ]]; then
  echo "ERROR: set XENIOS_SOURCE and XENIOS_BUILD before building the Metal driver." >&2
  echo "Example:" >&2
  echo "  XENIOS_SOURCE=/path/to/XeniOS XENIOS_BUILD=/path/to/XeniOS/ios-release-build \\" >&2
  echo "    ./build-metal-driver.sh" >&2
  exit 1
fi

chmod +x "$ROOT/metal-driver/build-ios.sh"
XENIOS_SOURCE="$XENIOS_SOURCE" XENIOS_BUILD="$XENIOS_BUILD" \
REXGLUE_SDK="${REXGLUE_SDK:-$ROOT/local/rexglue-sdk/mac-arm64}" \
REXGLUE_SOURCE="${REXGLUE_SOURCE:-$ROOT/local/rexglue-source}" \
  "$ROOT/metal-driver/build-ios.sh"
