# Build the community app

[Already installed? Start here.](README.md#first-drive)

Build from the repository root on an Apple silicon Mac. This guide targets an iPhone running iOS 26 or later with the Metal driver. You will need Xcode with the iPhone SDK, CMake 3.25 or newer, Ninja, Python 3.9 or newer and your own signing identity. Keep the project and dependencies in paths without spaces for the driver scripts. Your disc filename can contain spaces.

The [original build instructions](https://github.com/ibuhs/Horizon2iOS/blob/f4ddcdcebfbd7ea723b466639d4d3104685df269/README.md#build) cover the base port and macOS test host. Use the **duo** entry point below for the iPhone controls, Core Haptics and ARM64 copy optimization.

## 1. Prepare your own game

Use the regular US Xbox 360 edition, Title ID `4D530AA4`, Media ID `7C7779D1`, executable version `0.0.0.12`. The Xbox One edition and Fast & Furious use different game files. Download the [ReXGlue 0.13.1 macOS ARM64 SDK](https://github.com/rexglue/rexglue-sdk/releases/tag/v0.13.1), extract it, then replace the sample paths below.

```sh
rexglue_sdk='/path/to/rexglue-sdk'
python3 stage.py '/path/to/Forza Horizon 2.iso' &&
  (cd local && "$rexglue_sdk/bin/rexglue" codegen fh2_manifest.toml)
```

Staging checks all three programs against [disc-manifest.json](disc-manifest.json). Stop if verification fails. The generated C++ and compiled libraries stay in the ignored `local/` folder.

## 2. Build the iOS runtime

Use the [upstream runtime instructions](https://github.com/ibuhs/Horizon2iOS/blob/f4ddcdcebfbd7ea723b466639d4d3104685df269/README.md#2-build-the-ios-runtime) from the repository root. They use ReXGlue v0.13.1, this repository's `runtime-patches` and the [MoltenVK 1.4.2 iOS library](https://github.com/KhronosGroup/MoltenVK/releases/expanded_assets/v1.4.2).

**Optional memory reserve** — Apply the [memory patch](duo/memory/README.md) after the standard patch loop and before configuring ReXGlue. It lets the game request up to 640 MiB of aggregate allocations when iOS reports at least 1.5 GiB of available process memory. Keep the default runtime budget setting. The emulated physical memory map stays at 512 MiB.

## 3. Build the Metal driver

Use a dedicated [XeniOS checkout at 0761cac](https://github.com/xenios-jp/XeniOS/tree/0761cac73829cbb7dc2b85ba4060fe01e6d4bb27). Follow its build instructions for an iOS Ninja Release build. Set these two paths to the checkout and its build directory.

```sh
export XENIOS_SOURCE='/path/to/XeniOS'
export XENIOS_BUILD='/path/to/XeniOS/ios-release-build'
```

- For **30, 40 and 60 fps** targets, follow the [frame target patch and driver build](duo/fps/README.md#build). Confirm the driver exports `_Fh2SetFrameTarget`.
- For the **stock 30 fps** target, skip the patch and run `REXGLUE_SDK="$rexglue_sdk" metal-driver/build-ios.sh`.

Both choices produce `local/xenios-gpu/ios/librexgpu-xenos-metal.dylib`. The community app detects the available controls when it loads this driver.

## 4. Build the community app

Pick a bundle identifier covered by your profile and keep it consistent across updates.

```sh
bundle_id='com.example.horizon2'
cmake -S duo -B local/build-duo -G Ninja \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 \
  -DCMAKE_BUILD_TYPE=Release -DREXGLUE_RECOMP_OPTIMIZATION=O1 \
  -DREXGLUE_SDK="$rexglue_sdk" -DREXGLUE_IOS_SOURCE="$PWD/local/rexglue-source" \
  -DFH2_BUNDLE_IDENTIFIER="$bundle_id" \
  -DFH2_METAL_DRIVER="$PWD/local/xenios-gpu/ios/librexgpu-xenos-metal.dylib" &&
  cmake --build local/build-duo --parallel 6 --target fh2
```

The result is `local/build-duo/fh2.app`. Use a fresh build directory if switching from the base project. Rebuild the driver and relink the app after changing a driver patch.

| To disable a feature | Default | Effect |
| --- | --- | --- |
| `-DFH2_LAYERED_HAPTICS=OFF` | On | Omit phone rumble. Touch input still works. |
| `-DFH2_NATIVE_COPY=OFF` | On | Skip the [ARM64 copy generator](duo/copy/generate.py) and use standard ReXGlue output. Use this if the generator rejects a different translation. |

## 5. Sign and install

Use your signing tool to sign the embedded libraries in `Frameworks` and the app bundle with your own development identity and matching profile. Check the [app entitlements](ios-app/App.entitlements) against that profile. The optional runtime reserve and the [iOS Increased Memory Limit capability](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.kernel.increased-memory-limit) are separate features.

If your signing tool expects an IPA, these commands wrap the app into a local archive. They do not sign it.

```sh
(
  set -e
  cd local/build-duo
  stage=$(mktemp -d)
  trap 'rm -rf "$stage"' EXIT
  mkdir "$stage/Payload"
  ditto fh2.app "$stage/Payload/fh2.app"
  ditto -c -k --norsrc --noextattr --keepParent "$stage/Payload" Horizon2iOS.ipa
)
```

Sign and install the resulting `local/build-duo/Horizon2iOS.ipa`, then follow [First drive](README.md#first-drive). Keep the IPA private. It includes code compiled from your disc.

## Developer checks

- Run [contact tests](duo/contact/README.md), [timing tests](duo/fps/README.md#check-the-timing-logic) or [memory tests](duo/memory/README.md#verify) for the corresponding changes.
- For phone rumble logic, run `mkdir -p local && c++ -std=c++17 -O2 ios-app/haptics/test.cpp -o local/check-rumble && local/check-rumble`.
- Run the [HDR](duo/hdr/README.md), [ray tracing](duo/rays/README.md) and [MetalFX frame generation](duo/frames/README.md) demos separately. Each uses synthetic inputs and writes temporary build outputs. They still need live game integration in this fork.
