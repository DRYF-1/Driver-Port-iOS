#!/usr/bin/env bash
# Builds the Direct Metal driver (librexgpu-xenos-metal.dylib) from XeniOS commit 0761cac.
# Uses XENIOS_SOURCE and XENIOS_BUILD if already provided, otherwise clones & builds XeniOS for iOS.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
LOCAL="$ROOT/local"
XENIOS_COMMIT="${XENIOS_COMMIT:-0761cac}"
mkdir -p "$LOCAL"

echo "==> Building Direct Metal driver from XeniOS (commit $XENIOS_COMMIT)"

if [[ -z "${XENIOS_SOURCE:-}" ]]; then
  XENIOS_SOURCE="$LOCAL/xenios-src"
  if [[ ! -d "$XENIOS_SOURCE/.git" ]]; then
    echo "Cloning xenios-jp/XeniOS..."
    git clone --recurse-submodules https://github.com/xenios-jp/XeniOS.git "$XENIOS_SOURCE"
  fi
  echo "Checking out XeniOS commit $XENIOS_COMMIT..."
  git -C "$XENIOS_SOURCE" fetch --depth 1 origin "$XENIOS_COMMIT" || true
  git -C "$XENIOS_SOURCE" checkout "$XENIOS_COMMIT"
  git -C "$XENIOS_SOURCE" submodule update --init --recursive
fi

if [[ -z "${XENIOS_BUILD:-}" ]]; then
  # Locate an existing iOS Release build first
  EXISTING_LIB="$(find "$XENIOS_SOURCE" -maxdepth 6 -path '*/obj/iOS/libxenia-ui-metal.a' 2>/dev/null | head -n 1 || true)"
  if [[ -z "$EXISTING_LIB" ]]; then
    echo "Building XeniOS static libraries for iOS (Release)..."
    (
      cd "$XENIOS_SOURCE"
      chmod +x ./xb
      ./xb slang
      ./xb build --target_os=ios --config=release
    )
    EXISTING_LIB="$(find "$XENIOS_SOURCE" -maxdepth 6 -path '*/obj/iOS/libxenia-ui-metal.a' 2>/dev/null | head -n 1 || true)"
  fi
  if [[ -z "$EXISTING_LIB" ]]; then
    echo "ERROR: Could not locate obj/iOS/libxenia-ui-metal.a under $XENIOS_SOURCE" >&2
    exit 1
  fi
  # EXISTING_LIB = <XENIOS_BUILD>/obj/iOS/libxenia-ui-metal.a
  XENIOS_BUILD="$(dirname "$(dirname "$(dirname "$EXISTING_LIB")")")"
fi

echo "Using XENIOS_SOURCE=$XENIOS_SOURCE"
echo "Using XENIOS_BUILD=$XENIOS_BUILD"

chmod +x "$ROOT/metal-driver/build-ios.sh"
XENIOS_SOURCE="$XENIOS_SOURCE" XENIOS_BUILD="$XENIOS_BUILD" \
REXGLUE_SDK="${REXGLUE_SDK:-$LOCAL/rexglue-sdk/mac-arm64}" \
REXGLUE_SOURCE="${REXGLUE_SOURCE:-$LOCAL/rexglue-source}" \
  "$ROOT/metal-driver/build-ios.sh"
