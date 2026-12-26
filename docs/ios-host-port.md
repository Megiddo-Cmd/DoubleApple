# DoubleApple: iOS/iPadOS host port

<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

DoubleApple is a fork of `tiann/iDroid` turned inside out:

- **Before:** Android host (`app/`, `dev.idroid.panel`) running an **iOS** guest
  (`ikernel` standing in for XNU), plus experimental iPadOS/macOS/watchOS/tvOS/HomeView guests.
- **After:** **iOS/iPadOS host** (`ios-host/`) running **watchOS, macOS, tvOS and HomeView**
  guests. iOS and iPadOS guests were removed.

The kernel (`kernel/`), firmware preparation (`tools/fwprep`) and GPU work (`gpu/`) are
shared between the two hosts. Only the host glue changes.

## What changed in this fork

### Guests: iPhone/iPad removed

`app/src/dev/idroid/panel/Device.java` was the single guest catalogue. The `PHONE`
(iPhone 14 / iOS 27.2.1) and `PAD` (iPad mini 6 / iPadOS 27.2.1) entries were deleted:

- `Device.listed()` now returns `{MAC, WATCH, TV, HOMEVIEW}`.
- `Device.defaultDevice()` returns `MAC` (was the phone).
- `Device.ios()` now always returns `false`. Every iOS-only host feature (CarPlay,
  cellular, mic bridge, GuestClipboard/GuestAirDrop daemons, Sileo, Dynamic Island,
  iPhone display/camera-hole setup, phone clock companion) is gated on it, so those
  paths stay correctly disabled with no iOS guest.
- All ~120 `Device.PHONE` / `Device.PAD` references in the Android panel were rewritten
  to `device.ios()`, `Device.defaultDevice()`, or the current guest, each marked with a
  `DoubleApple:` comment. No `Device.PHONE`/`Device.PAD` references remain.

Remaining guests (unchanged firmware pins):

| Guest | Device | System | Storage |
| --- | --- | --- | --- |
| MacBook Air (M1) | `MacBookAir10,1` | macOS 27.2.1 (26B131) | 65 GB |
| Apple Watch Series 9 | `Watch7,1` | watchOS 27.2 (24S118) | 24 GB |
| Apple TV 4K | `AppleTV14,1` | tvOS 27.3 (24K312) | 26 GB |
| Apple HomeView | `HomeAccessory17,1` | HomeView Software 27.3 (24V669) | 29 GB |

### New iOS host skeleton: `ios-host/`

A SwiftUI app (`DoubleApple.xcodeproj`, bundle `dev.doubleapple.app`, iOS 17+) with:

- `DoubleAppleApp.swift` — app entry point.
- `Guest.swift` — the four guests, mirroring `Device.java` after the removal
  (model, system, version/build, subdirectory, storage, `isInstalled` check).
- `GuestPickerView.swift` — pick a guest; shows installed state. The boot button is
  disabled until the host bridge lands (see below).

## The hard part: running `ikernel` on an iOS host

The Android host works because of three platform facts that do **not** hold on iOS:

1. **Executing a helper binary.** Android lets the app run `libikernel.so` (a packaged
   native library). iOS forbids executing anything but the signed main executable:
   `posix_spawn` of a bundled tool is killed. The kernel must become a **library linked
   into the app** (or a framework) with an `extern "C"` entry point the Swift host calls
   on a background thread, forking guest processes in-process. Guest processes are
   `fork`ed children of the app — possible on iOS only within the app sandbox and only
   because they never exec; each guest is a fork of the already-mapped kernel image.
2. **Trapping syscalls.** On Android, `ikernel` installs a `seccomp` filter so guest
   `svc #0x80` traps are intercepted. iOS has no seccomp for apps. The trap path must be
   rebuilt on Darwin primitives: `ptrace` is restricted, so the realistic options are
   (a) run the trap in the forked child with `EXC_BAD_ACCESS`/signal handlers and
   rewritten syscall stubs in the guest rootfs, or (b) use the same `svc` interception
   via `mach_exc` exception ports on the child tasks. This is the largest unknown and
   needs a spike on a real device before committing to either.
3. **Graphics.** Android translates Metal→Vulkan on the phone GPU. On an iOS host the
   GPU *is* a Metal GPU: the guest's Metal calls can be forwarded to the host's Metal
   directly (the `gpu/` Metal bundle stubs already speak Metal), and the panel becomes
   a `CAMetalLayer`/`MTKView` instead of a Vulkan surface. This part gets easier, not harder.

Other host pieces and their iOS equivalents:

| Android host piece | iOS host equivalent |
| --- | --- |
| `ProcessBuilder` + `libikernel.so` | linked kernel library, `fork` per guest process |
| `seccomp` syscall trap | exception-port / signal trap (spike required) |
| PanelView (SurfaceView) + touch | `MTKView` + `UITouch`/`GCController` |
| AudioTrack / Camera2 / SensorManager | AVAudioEngine / AVFoundation / CoreMotion |
| `files/watch|mac|tv|homeview/` | `Documents/<guest>/` in the app sandbox |
| fwprep as `libfwprep.so` | fwprep as a linked Go library (cgo) or a bundled helper run at build time on the Mac; on-device prep needs the in-app Go build |
| Downloads from `updates.cdn-apple.com` | `URLSession` background downloads |
| Shared Android folder / SAF | file importer / security-scoped bookmarks |
| BackgroundService | `BGTaskScheduler` (limited; guests effectively run while foregrounded) |

## Suggested order of work

1. **Spike the trap mechanism** on a jailbroken/dev device: fork a child from the app,
   make it issue a trapped `svc`, and prove the parent kernel can answer it and resume
   the child. Everything else is engineering; this is the go/no-go question.
2. Link `ikernel` as a static library; boot the smallest guest (watchOS, smallest
   firmware) to a serial log with no display.
3. Add the `MTKView` panel + touch for that guest.
4. Wire fwprep on-device (Go cgo library) and the firmware download flow.
5. Repeat for tvOS/HomeView, then macOS (largest firmware, most daemons).

## Status

- [x] iOS/iPadOS guests removed from the Android panel (`Device.java` + all callers).
- [x] iOS host app skeleton (`ios-host/`): guest catalogue + picker UI.
- [ ] Kernel library + trap spike (go/no-go).
- [ ] On-device fwprep, display/touch/audio bridges.

The Android panel (`app/`) is kept building-capable as the reference host and for the
guest-side work; it is no longer the product. A full `javac` check needs Android SDK
Platform 37, which this environment lacks — CI should run `scripts/build-apk.sh`.
