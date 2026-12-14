# Horizon2iOS · Community Edition

**Play the Xbox 360 edition of Forza Horizon 2 on iPhone with touch controls or a gamepad.** This experimental fork adds a more forgiving accelerator, phone rumble, MetalFX upscaling and optional 40 and 60 fps targets.

[First drive](#first-drive) · [Controls](#controls) · [Graphics](#graphics-and-performance) · [Troubleshooting](#troubleshooting) · [Build from source](DUO.md)

> **Bring your own game.** This repository provides source and build instructions. You need the supported US Xbox 360 disc image, an Apple silicon Mac to build the app, and your own iOS signing. The game code is compiled ahead of time. You do not need to enable JIT to play.

## First drive

Already signed and installed your IPA? The app still needs the same disc image you used to build it.

1. **Name your file** `Forza Horizon 2.iso`. Keep the spaces and a single `.iso` extension. Leave the disc image intact.
2. **Copy it to the app.** On a Mac, connect your unlocked iPhone, open **Finder → your iPhone → Files**, and drag the ISO onto **Forza Horizon 2**. Wait for the transfer to finish. [Apple’s file transfer guide](https://support.apple.com/en-us/119585) shows the Files tab.
3. **Check the location.** In the iPhone Files app, open **Browse → On My iPhone → Forza Horizon 2**. The ISO should be directly inside this folder. If you already have it on the phone, you can copy it here in Files.
4. **Open Forza Horizon 2** in landscape. Press **START** on the title screen. Once you can drive, tap an empty spot near the center of the picture to reveal **OPTIONS**. The buttons hide after four seconds.

The app looks for `Documents/Forza Horizon 2.iso`. Finder and Files already open that Documents folder. Creating another folder named Documents puts the game one level too deep.

**First run tip** — Start at 30 fps with **FILL** off. Drive the same short route twice before judging smoothness. New scenery can cause brief pauses as the game prepares shaders.

## Controls

| I want to… | What to do |
| --- | --- |
| Steer | Put your left thumb in the lower-left area and move it sideways. The stick appears under your thumb. |
| Accelerate or brake | Hold **GAS** or **BRAKE** on the right. The accelerator allows a little thumb movement beyond its edge. |
| Look around | Drag across an empty area away from the pedals and steering stick. |
| Open the map or pause | Tap **BACK** for the map or **START** for the game menu. |
| Keep the original proportions | Tap empty space and turn **FILL** off. Black bars are expected on some displays. |
| Feel the road | Tap empty space and turn **RUMBLE** on. Supported phones use the game's controller vibration signals. |
| Play with a controller | Connect your gamepad. Touch buttons hide automatically. Tap empty space and choose **TOUCH** to bring them back. |
| Hide the performance display | Open **OPTIONS → Settings** and turn off **Performance HUD**. |

## Graphics and performance

**OPTIONS** opens the iPhone controls. **START** opens the original game menu. Park before changing options. The game can keep moving while the overlay is open.

| Feature | Status | How to try it |
| --- | --- | --- |
| 30 fps | Default target | Start here for longer drives. Check actual FPS in the top-left display. |
| MetalFX spatial upscaling | Beta | Select **OPTIONS → MetalFX upscaling**, then fully close and reopen the app. When supported, it scales the picture toward screen resolution and can use more GPU power. |
| 40 and 60 fps | Optional beta | With the [frame target patch](duo/fps/README.md), use **OPTIONS → Frame rate**. Try 40 first. These are targets, and the actual rate depends on the scene and phone. |
| Background shader compilation | Available | Under **OPTIONS → Settings**, leave it on for fewer pauses. If effects appear late, try turning it off and restart the app. |
| Extra memory reserve | Optional build feature | The [memory patch](duo/memory/README.md) can raise the game's allocation budget from 480 to 640 MiB when enough memory is available. It works automatically. |

For a sharper picture, try upscaling at 30 fps. For smoother motion, turn upscaling off, restart, then try 40 fps. Change one setting at a time. A high frame target resets to 30 when the app loses focus or the phone gets hot. **Frame Rate Limit** in the general settings is a separate cap. Use **OPTIONS → Frame rate** to change the game target.

### In development

These are standalone graphics experiments. The community app has no gameplay switches for them yet. Developers can run the included tests on supported Macs without a game disc.

| Experiment | What the demo does |
| --- | --- |
| [HDR highlights](duo/hdr/README.md) | Uses scene brightness and the final color image to bring out highlights while protecting the lower HUD. |
| [Hardware ray tracing](duo/rays/README.md) | Tests reflections and shadowing against visible surfaces, with a 15 Hz scheduling option to reduce work. |
| [MetalFX frame generation](duo/frames/README.md) | Generates an intermediate 720p image between two test frames. The 30 → 60 and 40 → 80 modes remain experimental. |

## Troubleshooting

| What you see | What to check |
| --- | --- |
| The game closes at launch or cannot find the disc | Check the filename and folder above. Copy the full file locally, then reopen the app. Verify the [disc revision](disc-manifest.json) if it still fails. |
| There is no **OPTIONS** button | Tap the center of the picture without dragging. Check that you built the [community version](DUO.md#4-build-the-community-app) with `-S duo`. |
| There is no **Frame rate** row | The app needs the patched Metal driver. The stock driver lacks the frame target control. |
| The phone feels hot or FPS falls | Return to 30 fps, turn off upscaling and let the phone cool. Resume after the HUD returns to Normal. |
| There is no **RUMBLE** button | Disconnect any gamepad. Rumble requires a supported phone and a build with haptics enabled. Heat can pause vibration. |
| The picture looks stretched | Turn **FILL** off. This changes the aspect ratio independently of upscaling. |

**Before updating or deleting the app**, wait for the game to finish saving and copy the `user` folder from the app’s Documents to your Mac. Keep the same bundle identifier and signing team when updating. Deleting the app can remove local saves and the imported disc.

## Build and contribute

[Build the community app](DUO.md) · [Check the collision fixes](duo/contact/README.md) · [Read the original technical notes](https://github.com/ibuhs/Horizon2iOS/blob/f4ddcdcebfbd7ea723b466639d4d3104685df269/README.md#technical-notes)

For a useful bug report, include your device, iOS version, commit, game location, graphics settings, HUD readings and steps to reproduce. Remove personal details from logs. Keep game files, signed builds, saves and signing credentials private.

## Credits and licenses

This is an unofficial fork of [ibuhs/Horizon2iOS](https://github.com/ibuhs/Horizon2iOS). Thanks to [Gabrick75/FH2 Recompiled](https://github.com/Gabrick75/fh2-recompiled) for the original analysis, overrides and guards, [FH2iOS](https://github.com/ibuhs/FH2iOS) for touch controls, [ReXGlue](https://github.com/rexglue/rexglue-sdk) for recompilation and runtime support, and [XeniOS](https://github.com/xenios-jp/XeniOS) for the Metal renderer.

The overrides, contact guards, touch overlay and new files marked GPL-3.0-only use [GPLv3](third-party/FH2-Recompiled-LICENSE). See the [ReXGlue](third-party/ReXGlue-LICENSE) and [XeniOS](third-party/XeniOS-LICENSE) notices, plus the BSD licenses for the [memory](duo/memory/LICENSE) and [frame target](duo/fps/LICENSE) patches. Existing components retain their respective terms.

Forza Horizon 2 and its assets belong to their respective owners. This project is independent and unofficial.
