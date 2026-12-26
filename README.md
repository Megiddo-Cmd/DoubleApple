<p align="center">
  <img src="assets/doubleapple-icon-512.png" alt="DoubleApple" width="160" height="160">
</p>

<h1 align="center">DoubleApple</h1>

<p align="center">
  Run unmodified watchOS, macOS, tvOS and HomeView natively on iOS/iPadOS, inside an ordinary app.<br>
  iOS and iPadOS are the host here — they are not guests.<br>
  No flashing. No root. No CPU emulation.
</p>

<p align="center">
  A fork of <a href="https://github.com/tiann/iDroid">tiann/iDroid</a> turned inside out ·
  <a href="docs/ios-host-port.md">iOS host port plan</a> ·
  <a href="https://github.com/Megiddo-Cmd/DoubleApple/actions/workflows/ios-host.yml">iOS Host build</a>
</p>

---

DoubleApple runs Apple's other systems natively on your iPhone or iPad's arm64 CPU, inside an
ordinary app, without root or flashing. There is no CPU emulation and no hypervisor: a small
program, `ikernel`, stands in for Apple's XNU kernel — the same trick upstream iDroid uses on
Android, now hosted on iOS/iPadOS itself.

> **Work in progress.** The iOS host is a skeleton: the guest catalogue and picker UI are in
> `ios-host/`, and booting a real guest needs the kernel trap port described in
> [docs/ios-host-port.md](docs/ios-host-port.md). DoubleApple contains no Apple software: the
> app downloads the firmware directly from Apple's servers onto your device.

## Supported guests

iOS and iPadOS are **not** guests in DoubleApple — this app runs on them. The guests are:

| System | Device | Status | Download | Free storage |
| --- | --- | --- | --- | --- |
| **macOS 27.2.1** (26B131) | MacBook Air (M1) | Experimental | 14 GB | 65 GB |
| **watchOS 27.2** (24S118) | Apple Watch Series 9 | Experimental | 5 GB | 24 GB |
| **tvOS 27.3** (24K312) ([guide](docs/tvos.md)) | Apple TV 4K | Experimental | 5 GB | 26 GB |
| **HomeView Software 27.3** (24V669) ([guide](docs/homeview.md)) | Apple HomeView | Experimental | 7.4 GB | 29 GB |

The table above is the **target** guest catalogue for the iOS host. In the current skeleton
the picker in `ios-host/` only lists these guests — downloading firmware and booting a guest
on iOS is not implemented yet (see the [port plan](docs/ios-host-port.md)). Once the port lands,
guests will be installed side by side, each with its own apps and data, one running at a time.

## How it works

iPhones, iPads and Apple's other devices share the arm64 architecture, so DoubleApple replaces
only the kernel. Every guest runs the same way:

- **`ikernel` plays XNU.** Every system call the guest makes is intercepted and answered by
  `ikernel` (BSD calls, Mach IPC, IOKit, and more). On Android upstream traps via `seccomp`;
  the iOS host needs the Darwin equivalent — see the port plan.
- **Real processes.** Each guest process runs as a process inside the app's sandbox, sharing
  kernel state through shared memory.
- **Metal on your GPU.** On an iOS host the GPU is already a Metal GPU, so the guest's Metal
  calls forward to the host's Metal directly, with CPU rendering as fallback.
- **Hardware described, not emulated.** The display, touch, speaker, and motion sensors are
  exposed directly to the guest as its own devices.

For technical details, see [docs/architecture.md](docs/architecture.md),
[docs/ios-host-port.md](docs/ios-host-port.md) and [gpu/README.md](gpu/README.md).

## Requirements

| Requirement | Details |
| --- | --- |
| **Device** | iPhone or iPad with an arm64 chip (A12 or later recommended) |
| **OS** | iOS/iPadOS 17 or later |
| **Memory** | 8 GB RAM recommended (the macOS guest is the heaviest) |
| **Free storage** | 24–65 GB depending on the guest (see the table above) |
| **Firmware** | Downloaded from Apple's servers during setup (Apple's software, under Apple's license; complying with that license is up to you) |

## Getting started

1. Open `ios-host/DoubleApple.xcodeproj` in Xcode and build the **DoubleApple** scheme
   (iOS 17+, Swift 5), or run `scripts/build-ios-host.sh` on a Mac. CI builds it unsigned on
   every push that touches `ios-host/` (the *iOS Host* workflow).
2. The welcome screen lists the target guests, but the boot button is currently disabled:
   the skeleton does not download firmware or boot a guest yet. The planned flow once the
   kernel trap port is done is: pick a guest, download the firmware (~5–14 GB, resumable)
   from Apple's servers, prepare it on the device, then boot it (first boot takes a few
   minutes at the Apple logo; macOS would start at its login window). Track progress in
   [docs/ios-host-port.md](docs/ios-host-port.md).

## Repository layout

| Path | Role |
| --- | --- |
| `ios-host/` | The iOS/iPadOS host app (SwiftUI) — currently a skeleton: guest catalogue and picker UI; boot and display/touch/audio bridges are planned (see the port plan) |
| `kernel/` | `ikernel` (C++20): traps, BSD, Mach/IPC/MIG, VM, IOKit, IOSurface, host links |
| `tools/fwprep/` | Firmware preparation (Go): unpacks the IPSW, prepares the dyld shared cache, builds the IOKit registry |
| `gpu/` | Hardware rendering: `gpu-host`, Metal bundle compat stubs, device records |
| `guest/` | DoubleApple code running inside the guest (arm64e): audio, camera, location, DNS, installer daemons |
| `app/` | The original Android panel (`dev.idroid.panel`), kept as the reference host; iOS/iPadOS guests were removed from it (see below) |
| `docs/` | Developer documentation, including the [iOS host port plan](docs/ios-host-port.md) |

## What changed from upstream iDroid

- **Host flipped:** Android panel → iOS/iPadOS app (`ios-host/`). The kernel, fwprep and GPU
  work are shared; only the host glue changes.
- **iOS/iPadOS guests removed:** the `PHONE` (iPhone/iOS) and `PAD` (iPad/iPadOS) entries are
  deleted from `Device.java`; `Device.listed()` is now `{MAC, WATCH, TV, HOMEVIEW}`,
  `Device.defaultDevice()` is `MAC`, and `Device.ios()` always returns `false`, so iOS-only
  host features (CarPlay, cellular, Sileo, Dynamic Island, the phone clock companion) stay
  disabled. Every former `Device.PHONE`/`Device.PAD` reference (~120) was rewritten to
  `ios()`/`defaultDevice()`/the current guest.
- **Builds:** a new *iOS Host* workflow (`.github/workflows/ios-host.yml`) builds the iOS app
  unsigned on a Mac runner; `scripts/build-ios-host.sh` wraps `xcodebuild` locally. The APK
  workflow gained a check that the iPhone/iPad guests stay gone.

## License

GPL-3.0-or-later, as upstream (see [LICENSE](LICENSE) and [CONTRIBUTING.md](CONTRIBUTING.md)).
DoubleApple contains no Apple software; firmware is downloaded from Apple's servers under
Apple's license.
