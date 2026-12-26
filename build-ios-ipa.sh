#!/usr/bin/env bash
# Builds Driver: San Francisco (Xbox 360 static recompilation) into an unsigned iOS .ipa.
# Works on both Apple Silicon and Intel Macs (when local/generated/default is already present).
#
# Usage (from inside the DriverSFiOS folder):
#   ./build-ios-ipa.sh
#   ./build-ios-ipa.sh /path/to/extracted_xiso
#   ./build-ios-ipa.sh /path/to/default.xex

set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
LOCAL="$ROOT/local"
JOBS="${JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 8)}"
BUNDLE_ID="${BUNDLE_ID:-org.driversfrecomp.ios}"
BUILD_METAL="${BUILD_METAL:-auto}"

# Verify we are running inside the full DriverSFiOS project folder
if [[ ! -f "$ROOT/stage.py" || ! -d "$ROOT/ios-app" || ! -d "$ROOT/runtime-patches" ]]; then
  echo "ERROR: Run this script from inside the full DriverSFiOS folder (do not copy build-ios-ipa.sh alone)."
  exit 1
fi

# Verify required macOS build tools
for tool in xcodebuild xcrun cmake ninja python3 git curl unzip; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "ERROR: Missing required tool '$tool'."
    if [[ "$tool" == "cmake" || "$tool" == "ninja" ]]; then
      echo "Install with Homebrew:  brew install cmake ninja"
    elif [[ "$tool" == "xcodebuild" || "$tool" == "xcrun" ]]; then
      echo "Install Xcode from the Mac App Store and run:  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
    fi
    exit 1
  fi
done

SOURCE_INPUT="${1:-$ROOT/assets/default.xex}"
if [[ ! -e "$SOURCE_INPUT" ]]; then
  echo "ERROR: Could not find $SOURCE_INPUT"
  echo "Provide path to the extracted_xiso folder or Default.xex as the first argument."
  exit 1
fi

mkdir -p "$LOCAL"

echo "==> [1/6] Staging and verifying Driver SF executable..."
python3 "$ROOT/stage.py" "$SOURCE_INPUT" --work-dir "$LOCAL"

echo "==> [2/6] Ensuring ReXGlue 0.13.1 macOS SDK..."
if [[ -z "${REXGLUE_SDK:-}" ]]; then
  REXGLUE_SDK="$LOCAL/rexglue-sdk/mac-arm64"
  if [[ ! -f "$REXGLUE_SDK/include/rex/ppc/context.h" ]]; then
    mkdir -p "$LOCAL/rexglue-sdk"
    curl -fL "https://github.com/rexglue/rexglue-sdk/releases/download/v0.13.1/rexglue-sdk-0.13.1-mac-arm64.zip" \
      -o "$LOCAL/rexglue-sdk-mac.zip"
    unzip -qo "$LOCAL/rexglue-sdk-mac.zip" -d "$LOCAL/rexglue-sdk"
    rm -f "$LOCAL/rexglue-sdk-mac.zip"
  fi
fi

echo "==> [3/6] Checking ReXGlue static recompilation & vexptefp fix..."
if [[ ! -f "$LOCAL/generated/default/sources.cmake" ]]; then
  (cd "$LOCAL" && "$REXGLUE_SDK/bin/rexglue" codegen driversf_manifest.toml)
else
  echo "Using pre-generated C++ in $LOCAL/generated/default"
fi
python3 "$ROOT/fix_generated.py" "$LOCAL/generated/default"

echo "==> [4/6] Ensuring MoltenVK 1.4.2 & building patched ReXGlue 0.13.1 iOS runtime..."
if [[ -z "${MOLTENVK_IOS:-}" ]]; then
  MVK_DIR="$LOCAL/moltenvk"
  MOLTENVK_IOS="$(find "$MVK_DIR" -path '*/ios-arm64/libMoltenVK.a' 2>/dev/null | head -n 1 || true)"
  if [[ -z "$MOLTENVK_IOS" || ! -f "$MOLTENVK_IOS" ]]; then
    mkdir -p "$MVK_DIR"
    curl -fL "https://github.com/KhronosGroup/MoltenVK/releases/download/v1.4.2/MoltenVK-ios.tar" \
      -o "$LOCAL/MoltenVK-ios.tar"
    tar -xf "$LOCAL/MoltenVK-ios.tar" -C "$MVK_DIR"
    rm -f "$LOCAL/MoltenVK-ios.tar"
    MOLTENVK_IOS="$(find "$MVK_DIR" -path '*/ios-arm64/libMoltenVK.a' | head -n 1)"
  fi
fi
echo "Using MoltenVK: $MOLTENVK_IOS"

REX_SRC="$LOCAL/rexglue-source"
if [[ ! -d "$REX_SRC/.git" ]]; then
  git clone --branch v0.13.1 --depth 1 --recurse-submodules --shallow-submodules \
    https://github.com/rexglue/rexglue-sdk.git "$REX_SRC"
fi
for patch in "$ROOT"/runtime-patches/*.patch; do
  patch_name="$(basename "$patch")"

  # The v0.13.1 source snapshot used by this build may not contain the old
  # codegen path targeted by 0007. In that case the patch is inapplicable;
  # skip it explicitly rather than aborting the entire iOS build.
  if [[ "$patch_name" == "0007-codegen-vexptefp-out-of-range.patch" && \
        ! -f "$REX_SRC/src/codegen/builders/vector.cpp" ]]; then
    echo "WARNING: Skipping $patch_name: upstream codegen file src/codegen/builders/vector.cpp is absent in this ReXGlue source snapshot."
    continue
  fi

  if git -C "$REX_SRC" apply --check "$patch" >/dev/null 2>&1; then
    echo "Applying $patch_name..."
    git -C "$REX_SRC" apply "$patch"
  elif git -C "$REX_SRC" apply --reverse --check "$patch" >/dev/null 2>&1; then
    echo "Already applied $patch_name."
  else
    echo "ERROR: Failed to apply $patch_name:" >&2
    git -C "$REX_SRC" apply --check "$patch" >&2 || true
    exit 1
  fi
done

# SDL3 must compile its UIKit video backend for iOS. Some cross-toolchain
# configurations leave SDL's IOS variable unset even with an iPhoneOS sysroot.
SDL_CMAKE="$REX_SRC/thirdparty/sdl3/CMakeLists.txt"
python3 - "$SDL_CMAKE" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
marker = "# iOS hack needed"
if marker not in text:
    raise SystemExit(f"Could not find SDL3 platform section in {path}")
head, tail = text.split(marker, 1)
old = "if(IOS OR TVOS OR VISIONOS OR WATCHOS)"
new = 'if(CMAKE_SYSTEM_NAME STREQUAL "iOS" OR IOS OR TVOS OR VISIONOS OR WATCHOS)'
if new not in tail:
    if old not in tail:
        raise SystemExit("Could not find SDL3 iOS video-backend condition")
    tail = tail.replace(old, new, 1)
    path.write_text(head + marker + tail, encoding="utf-8")
    print("Enabled SDL3 UIKit video backend for CMAKE_SYSTEM_NAME=iOS.")
else:
    print("SDL3 UIKit video backend condition already patched.")
PY

# iOS / LiveContainer guest memory fix:
# 1) CreateFileMappingHandle: use an unlinked sparse temp file on iOS instead of shm_open()
#    (shm_open/ftruncate for 4.5 GB fails on iOS/LiveContainer), with errno logging.
# 2) MapViewsMac: if mmap(nullptr, 4.5 GB) fails, scan free virtual address gaps via
#    vm_region_64 (Madeira-style gap placement) and map into a free high gap.
python3 - "$REX_SRC" <<'PY'
import pathlib
import sys

rex_src = pathlib.Path(sys.argv[1])

# --- Patch 1: memory_posix.cpp ---
posix_matches = [
    p for p in rex_src.rglob("memory_posix.cpp")
    if "FileMappingHandle CreateFileMappingHandle" in p.read_text(encoding="utf-8", errors="ignore")
]
if not posix_matches:
    raise SystemExit(f"Could not find memory_posix.cpp defining CreateFileMappingHandle under {rex_src}")
posix_path = posix_matches[0]
pt = posix_path.read_text(encoding="utf-8")

if "rex_mem_XXXXXX" not in pt:
    # Ensure <cstdlib> and <TargetConditionals.h> are included
    inc_old = "#include <cstdio>"
    inc_new = "#include <cstdio>\n#include <cstdlib>"
    if inc_new not in pt and inc_old in pt:
        pt = pt.replace(inc_old, inc_new, 1)

    mac_inc_old = "#include <mach/mach.h>"
    mac_inc_new = "#include <TargetConditionals.h>\n#include <mach/mach.h>"
    if mac_inc_new not in pt and mac_inc_old in pt:
        pt = pt.replace(mac_inc_old, mac_inc_new, 1)

    fn_old = """  oflag |= O_CREAT | O_EXCL;
  auto full_path = BuildSHMName(path);
  int ret = shm_open(full_path.c_str(), oflag, 0777);
  if (ret < 0) {
    return kFileMappingHandleInvalid;
  }
  if (ftruncate(ret, static_cast<off_t>(length)) != 0) {
    close(ret);
    shm_unlink(full_path.c_str());
    return kFileMappingHandleInvalid;
  }"""

    fn_new = """#if REX_PLATFORM_MAC && defined(TARGET_OS_IPHONE) && TARGET_OS_IPHONE
  // On iOS / LiveContainer, shm_open() or ftruncate() for a 4.5 GB shared-memory object
  // can fail even with increased-memory-limit enabled. An unlinked sparse file in TMPDIR
  // provides identical MAP_SHARED view aliasing while consuming zero RAM/disk until touched.
  {
    const char* tmp_dir = std::getenv("TMPDIR");
    std::string dir = (tmp_dir && tmp_dir[0] != '\\0') ? std::string(tmp_dir) : std::string();
    if (dir.empty()) {
      if (const char* home = std::getenv("HOME")) {
        if (home[0] != '\\0') {
          dir = std::string(home) + "/tmp";
        }
      }
    }
    if (!dir.empty() && dir.back() != '/') {
      dir.push_back('/');
    }
    std::string tmpl = dir + "rex_mem_XXXXXX";
    int fd = mkstemp(tmpl.data());
    if (fd >= 0) {
      unlink(tmpl.c_str());
      if (ftruncate(fd, static_cast<off_t>(length)) == 0) {
        REXSYS_INFO("Created iOS sparse backing file for guest memory: 0x{:X} bytes (fd={})",
                    length, fd);
        return fd;
      }
      int terr = errno;
      REXSYS_ERROR("iOS sparse file ftruncate(0x{:X}) failed: {} ({})", length,
                   std::strerror(terr), terr);
      close(fd);
    } else {
      int merr = errno;
      REXSYS_ERROR("iOS sparse file mkstemp('{}') failed: {} ({})", tmpl,
                   std::strerror(merr), merr);
    }
  }
#endif
  oflag |= O_CREAT | O_EXCL;
  auto full_path = BuildSHMName(path);
  int ret = shm_open(full_path.c_str(), oflag, 0777);
  if (ret < 0) {
    int err = errno;
    REXSYS_ERROR("shm_open('{}') failed: {} ({})", full_path, std::strerror(err), err);
    return kFileMappingHandleInvalid;
  }
  if (ftruncate(ret, static_cast<off_t>(length)) != 0) {
    int err = errno;
    REXSYS_ERROR("shm ftruncate('{}', 0x{:X}) failed: {} ({})", full_path, length,
                 std::strerror(err), err);
    close(ret);
    shm_unlink(full_path.c_str());
    return kFileMappingHandleInvalid;
  }"""
    if fn_old not in pt:
        raise SystemExit(f"Could not find shm_open block in {posix_path}")
    pt = pt.replace(fn_old, fn_new, 1)
    posix_path.write_text(pt, encoding="utf-8")
    print(f"Patched iOS sparse backing file in {posix_path}")
else:
    print(f"iOS sparse backing file already patched in {posix_path}")

# --- Patch 2: memory.cpp (MapViewsMac free VA gap scanner) ---
mem_matches = [
    p for p in rex_src.rglob("memory.cpp")
    if "GuestAddressSpace::MapViewsMac()" in p.read_text(encoding="utf-8", errors="ignore")
]
if not mem_matches:
    raise SystemExit(f"Could not find memory.cpp defining MapViewsMac under {rex_src}")
mem_path = mem_matches[0]
mt = mem_path.read_text(encoding="utf-8")

if "REX_IOS_VA_GAP_SCAN" not in mt:
    mac_hdr_old = """#if REX_PLATFORM_MAC
#include <sys/mman.h>
#endif"""
    mac_hdr_new = """#if REX_PLATFORM_MAC
#include <TargetConditionals.h>
#include <mach/mach.h>
#include <mach/vm_map.h>
#include <sys/mman.h>
#endif"""
    if mac_hdr_old not in mt:
        raise SystemExit(f"Could not find REX_PLATFORM_MAC include block in {mem_path}")
    mt = mt.replace(mac_hdr_old, mac_hdr_new, 1)

    res_old = """  void* reserved_base = mmap(nullptr, total_size, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (reserved_base == MAP_FAILED) {
    REXSYS_FAIL(1, "MapViewsMac: reserve failed: {}", std::strerror(errno));
  }"""
    res_new = """  void* reserved_base = mmap(nullptr, total_size, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (reserved_base == MAP_FAILED) {
    // REX_IOS_VA_GAP_SCAN: scan free VM gaps (Madeira-style) and map into a free high gap.
    int first_err = errno;
    REXSYS_WARN("MapViewsMac: mmap(nullptr, 0x{:X}) failed: {} ({}); scanning VM gaps",
                total_size, std::strerror(first_err), first_err);
    vm_address_t addr = 0x100000000ull;
    vm_address_t prev_end = addr;
    vm_size_t max_gap = 0;
    while (true) {
      vm_size_t region_size = 0;
      vm_region_basic_info_data_64_t info{};
      mach_msg_type_number_t info_count = VM_REGION_BASIC_INFO_COUNT_64;
      mach_port_t obj_name = MACH_PORT_NULL;
      kern_return_t kr = vm_region_64(
          mach_task_self(), &addr, &region_size, VM_REGION_BASIC_INFO_64,
          reinterpret_cast<vm_region_info_t>(&info), &info_count, &obj_name);
      if (kr != KERN_SUCCESS) {
        break;
      }
      if (addr > prev_end) {
        const vm_size_t gap = addr - prev_end;
        if (gap > max_gap) {
          max_gap = gap;
        }
        const vm_address_t cand = (prev_end + 0xFFFFull) & ~0xFFFFull;
        if (cand < addr && (addr - cand) >= total_size) {
          void* try_base = mmap(reinterpret_cast<void*>(cand), total_size, PROT_NONE,
                                MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0);
          if (try_base != MAP_FAILED && try_base == reinterpret_cast<void*>(cand)) {
            reserved_base = try_base;
            REXSYS_INFO("MapViewsMac: reserved 0x{:X} in free gap at 0x{:016X} (gap {} MB)",
                        total_size, static_cast<unsigned long long>(cand),
                        static_cast<unsigned long long>(gap >> 20));
            break;
          }
        }
      }
      if (region_size == 0 || addr > (~vm_address_t{0} - region_size)) {
        break;
      }
      prev_end = addr + region_size;
      addr = prev_end;
    }
    if (reserved_base == MAP_FAILED) {
      REXSYS_FAIL(1, "MapViewsMac: reserve failed: {} ({}); largest free gap {} MB",
                  std::strerror(first_err), first_err,
                  static_cast<unsigned long long>(max_gap >> 20));
    }
  }"""
    if res_old not in mt:
        raise SystemExit(f"Could not find MapViewsMac mmap block in {mem_path}")
    mt = mt.replace(res_old, res_new, 1)
    mem_path.write_text(mt, encoding="utf-8")
    print(f"Patched MapViewsMac gap scanner in {mem_path}")
else:
    print(f"MapViewsMac gap scanner already patched in {mem_path}")
PY

IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
IOS_SDK_VER="$(xcrun --sdk iphoneos --show-sdk-version)"
echo "Using iPhoneOS SDK $IOS_SDK_VER at $IOS_SDK"

cmake -S "$REX_SRC" -B "$REX_SRC/out/build/ios-arm64" -G Ninja \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0 \
  -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
  -DCMAKE_MACOSX_BUNDLE=OFF \
  -DCMAKE_BUILD_TYPE=Release \
  -DREXGLUE_BUILD_TESTS=OFF \
  -DREXGLUE_ENABLE_TRACY=OFF \
  -DIconv_IS_BUILT_IN=OFF \
  -DIconv_LIBRARY="$IOS_SDK/usr/lib/libiconv.tbd" \
  -DREXGLUE_IOS_MOLTENVK_LIBRARY="$MOLTENVK_IOS" \
  "-DCMAKE_SHARED_LINKER_FLAGS=-framework UIKit"

cmake --build "$REX_SRC/out/build/ios-arm64" --parallel "$JOBS" --target \
  rexapp rexxam rexxbdm rexfilesystem rexapu rexhid rexui rexgpu-xenos-vulkan \
  rexapu-sdl3 rexhid-sdl3 rexui-sdl3

METAL_FLAG=""
SDK_MAJOR="${IOS_SDK_VER%%.*}"
if [[ "$BUILD_METAL" == "1" || ( "$BUILD_METAL" == "auto" && "$SDK_MAJOR" -ge 26 ) ]]; then
  echo "==> [5/6] Building Direct Metal driver (XeniOS commit 0761cac)..."
  METAL_DYLIB="$LOCAL/xenios-gpu/ios/librexgpu-xenos-metal.dylib"
  if [[ ! -f "$METAL_DYLIB" ]]; then
    chmod +x "$ROOT/build-metal-driver.sh"
    JOBS="$JOBS" REXGLUE_SDK="$REXGLUE_SDK" REXGLUE_SOURCE="$REX_SRC" \
      "$ROOT/build-metal-driver.sh"
  else
    echo "Using existing Direct Metal driver: $METAL_DYLIB"
  fi
  METAL_FLAG="-DDRIVERSF_METAL_DRIVER=$METAL_DYLIB"
else
  echo "==> [5/6] Using Vulkan/MoltenVK graphics driver (iOS SDK $IOS_SDK_VER)."
fi

echo "==> [6/6] Compiling Driver SF ARM64 CPU & packaging unsigned .ipa..."
CMAKE_ARGS=(
  -S "$ROOT/ios-app"
  -B "$LOCAL/build-ios"
  -G Ninja
  -DCMAKE_SYSTEM_NAME=iOS
  -DCMAKE_OSX_SYSROOT=iphoneos
  -DCMAKE_OSX_ARCHITECTURES=arm64
  -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0
  -DCMAKE_BUILD_TYPE=Release
  -DREXGLUE_RECOMP_OPTIMIZATION="${RECOMP_OPT:-O3}"
  -DREXGLUE_SDK="$REXGLUE_SDK"
  -DREXGLUE_IOS_SOURCE="$REX_SRC"
  -DDRIVERSF_BUNDLE_IDENTIFIER="$BUNDLE_ID"
  -DDRIVERSF_APP_ICON_ASSETS="$ROOT/ios-app/AppIcon.xcassets"
)
if [[ -n "$METAL_FLAG" ]]; then
  CMAKE_ARGS+=("$METAL_FLAG")
fi

cmake "${CMAKE_ARGS[@]}"
cmake --build "$LOCAL/build-ios" --parallel "$JOBS"

# Fix @rpath in the main binary and every bundled dylib for LiveContainer compatibility
# (replace host Mac build rpath with @loader_path / @loader_path/Frameworks).
APP_BUNDLE="$LOCAL/build-ios/driversf.app"
install_name_tool -add_rpath "@loader_path/Frameworks" "$APP_BUNDLE/driversf" 2>/dev/null || true
install_name_tool -delete_rpath "$REX_SRC/out/ios-arm64" "$APP_BUNDLE/driversf" 2>/dev/null || true
for dylib in "$APP_BUNDLE/Frameworks/"*.dylib; do
  [[ -f "$dylib" ]] || continue
  install_name_tool -add_rpath "@loader_path" "$dylib" 2>/dev/null || true
  install_name_tool -delete_rpath "$REX_SRC/out/ios-arm64" "$dylib" 2>/dev/null || true
done

IPA_STAGE="$LOCAL/ipa-stage"
rm -rf "$IPA_STAGE"
mkdir -p "$IPA_STAGE/Payload"
cp -R "$APP_BUNDLE" "$IPA_STAGE/Payload/driversf.app"
# Ad-hoc sign all bundled dylibs and the .app with entitlements (required for LiveContainer / ZSign)
for dylib in "$IPA_STAGE/Payload/driversf.app/Frameworks/"*.dylib; do
  [[ -f "$dylib" ]] || continue
  codesign -f -s - "$dylib"
done
codesign -f -s - --entitlements "$ROOT/ios-app/App.entitlements" "$IPA_STAGE/Payload/driversf.app"
IPA_OUT="$LOCAL/DriverSF-iOS-unsigned.ipa"
rm -f "$IPA_OUT"
(cd "$IPA_STAGE" && zip -qr "$IPA_OUT" Payload)

echo ""
echo "DONE! Unsigned IPA created at:"
echo "  $IPA_OUT"
echo "Sign/sideload with SideStore, AltStore, Sideloadly, Feather, or TrollStore."
