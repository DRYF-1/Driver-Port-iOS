# Driver: San Francisco - iOS Port

An unofficial, work-in-progress port of the Xbox 360 version of *Driver: San Francisco*
to iOS (arm64, iOS 18+), built by static recompilation with
[ReXGlue](https://github.com/rexglue/rexglue-sdk) 0.13.1.

**No game files are included.** You need your own legally obtained copy of the game.

## How the port works

1. `stage.py` verifies your `default.xex` (XEX2) and copies it into `local/`.
2. ReXGlue translates the PowerPC code into C++ (configured by `driversf_manifest.toml`);
   `fix_generated.py` post-processes the output.
3. The ReXGlue runtime is patched for iOS (`runtime-patches/` and `build-ios-ipa.sh`):
   guest memory mapping, SDL3 UIKit video, and statically linked MoltenVK.
4. The generated code is compiled with the iOS app in `ios-app/` and packaged as an unsigned IPA.

Graphics use Vulkan over MoltenVK, or optionally a direct Metal driver (`metal-driver/`)
built from [XeniOS](https://github.com/xenios-jp/XeniOS) commit `0761cac`.

## Layout

| Path | Contents |
| --- | --- |
| `ios-app/` | App entry point, overlay, settings, audio, guest hooks |
| `ios-cpu/` | CMake project for the recompiled CPU code |
| `metal-driver/` | Direct Metal GPU backend |
| `runtime-patches/` | iOS patches for ReXGlue |
| `templates/` | Code generation template |
| `third-party/` | Third-party licenses |
| `game_fixes.cpp` | Game-specific fixes (currently scaffolding only) |
| `driversf_*.log` | Device logs kept for debugging |

## Building

Requires macOS with Xcode, CMake, Ninja, Python 3 and Git.

```bash
brew install cmake ninja
chmod +x build-ios-ipa.sh build-metal-driver.sh stage.py fix_generated.py
BUILD_METAL=0 ./build-ios-ipa.sh /path/to/default.xex
```

Use `BUILD_METAL=1` for the Metal driver. The output is
`local/DriverSF-iOS-unsigned.ipa`; sign it with SideStore, AltStore, Sideloadly or similar.

The CI files (`codemagic.yaml`, `.github/workflows/build-ios.yml`) expect
`assets/default.xex`, so they will not build from this repository as is.

## Game data

Copy your game data into a `DriverSF/` folder in the app's Documents directory
(`Default.xex`, `$SystemUpdate/`, `Common/`, `Install/`, `Locale/`, `media/`,
`AvatarAssetPack`, `nxeart`), or place a single `DriverSF.iso` in Documents.

## Status

Experimental. Aspect ratio, input and present hooks are not finished, and the game
is not confirmed to be playable.

## Disclaimer

Not affiliated with or endorsed by Ubisoft. All trademarks belong to their owners.
