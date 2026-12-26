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

### iOS host: `ios-host/`

A SwiftUI app (`DoubleApple.xcodeproj`, bundle `dev.doubleapple.app`, iOS 17+) with
the full install-and-boot flow wired:

- `DoubleAppleApp.swift` — app entry point.
- `Guest.swift` — the four guests, mirroring `Device.java` after the removal
  (model, system, version/build, subdirectory, storage, firmware URL and the
  archive's whole size, download members and sizes, install weights, panel
  width, installed/downloaded checks).
- `GuestPickerView.swift` — pick a guest; shows installed state; opens setup.
- `SetupView.swift` — the first-run flow per guest: firmware download,
  on-device preparation, boot, and the guest display (`PanelView`: latest
  panel frame as an image, touch sent back to the guest).
- `FirmwareDownloader.swift` — port of the Android panel's
  `FirmwareDownload` + `FirmwareRange`: the IPSW is read from its end (EOCD,
  ZIP64 end record, central directory) to find each member's offset in the
  archive, the pinned compressed sizes are checked against the central
  directory, and the members are fetched at those offsets with HTTP range
  requests in 32 MiB chunks, resuming from a `.part.chunks` sidecar. A member
  is promoted only after its CRC (the zip's) checks out; deflated members
  (the device tree, the Mac's App cryptex) are inflated raw and CRC-checked
  on the inflated bytes. Apple TV's OTA member is the whole `.aea` file from
  offset 0. *(Implemented against the Java contract; not yet run end-to-end
  on a device.)*
- `FirmwareInstaller.swift` — runs fwprep in-process (linked Go c-archive,
  `scripts/build-fwprep-ios.sh`) through `DoubleAppleFwprepInstall`
  (`tools/fwprep/ios_export.go`, bridged by `FwprepBridge.c`), parsing the
  same `step`/`progress`/`error` stdout protocol the Android panel parses.
  The install builds `root.new/`; on `step done` + exit 0 the old `root/` is
  replaced and the staging renamed into place. A failed or stopped install
  deletes its staging, so a retry starts clean. The `-ikernel` path fwprep
  would exec for the Data volume's `newfs_apfs` is never exec'd on iOS: the
  export passes the app executable and `tools/fwprep/ikernel_ios.go` enters
  the linked kernel in-process (`DoubleAppleIkernelRun`,
  `IkernelBridge.c`) with the same argv the desktop build passes. *(Wired;
  the fwprep c-archive builds in CI, but the install still needs a booting
  kernel — see Status.)*
- `BootController.swift` — boots ikernel linked in as a static library
  (`scripts/build-ikernel-ios.sh`, entered through `IkernelBridge.c`) with the
  Android panel's core arguments (`--root`, `--panel-socket`, `--audio-socket`,
  `--battery-socket`, `--torch-socket`, `/sbin/launchd`), on a background
  thread. There is no in-process stop yet (see Status). *(Wired; the kernel
  does not compile for Darwin yet, so nothing boots.)*
- `PanelClient.swift` — client of ikernel's panel socket (`kernel/hostlink.h`):
  `'IDFB'` frames (u32 width/height/sequence, then RGBA) become images for
  the SwiftUI panel; touches go back as 20-byte `'IDTC'` records. *(Wire
  format fixed to hostlink.h; the socket is served by the guest's
  backboardd once the kernel boots.)*

Builds: `scripts/build-ios-host.sh` builds `libfwprep.a` and `libikernel.a`
first, then the app unsigned. The *iOS Host* workflow does the same on the
macOS 26 Tahoe Intel runner (`macos-26-intel`).

## The hard part: running `ikernel` on an iOS host

The Android host works because of three platform facts that do **not** hold on iOS:

1. **Executing a helper binary.** Android lets the app run `libikernel.so` (a packaged
   native library). iOS forbids executing anything but the signed main executable:
   `posix_spawn` of a bundled tool is killed. The kernel must become a **library linked
   into the app** (or a framework) with an `extern "C"` entry point the Swift host calls
   on a background thread, forking guest processes in-process. Guest processes are
   `fork`ed children of the app — possible on iOS only within the app sandbox and only
   because they never exec; each guest is a fork of the already-mapped kernel image.
   *(The entry point and call chain are wired — `IkernelBridge.c` +
   `BootController`, and fwprep's in-process `DoubleAppleIkernelRun` — but the
   library itself does not compile for Darwin yet; see Status.)*
2. **Trapping syscalls.** On Android, `ikernel` installs a `seccomp` filter so guest
   `svc #0x80` traps are intercepted (`kernel/signals.cpp: install_seccomp`, filtering
   on the guest PC range `[kGuestLo, kGuestHi)`). iOS has no seccomp for apps. The trap
   path must be rebuilt on Darwin primitives: `ptrace` is restricted, so the realistic
   options are (a) run the trap in the forked child with `EXC_BAD_ACCESS`/signal handlers and
   rewritten syscall stubs in the guest rootfs, or (b) use the same `svc` interception
   via `mach_exc` exception ports on the child tasks. This is the largest unknown and
   needs a spike on a real device before committing to either.
   *(Still open — this is the go/no-go. Note the kernel already has a userspace
   fast-svc path (`kernel/entry.S`: rewritten `svc` sites jump straight to
   `idroid_fast_svc_entry` with no seccomp round-trip), so the Darwin port mainly
   needs to replace the remaining seccomp-trapped sites.)*
3. **Graphics.** Android translates Metal→Vulkan on the phone GPU. On an iOS host the
   GPU *is* a Metal GPU: the guest's Metal calls can be forwarded to the host's Metal
   directly (the `gpu/` Metal bundle stubs already speak Metal), and the panel becomes
   a `CAMetalLayer`/`MTKView` instead of a Vulkan surface. This part gets easier, not harder.
   *(The panel-socket CPU path is wired in `PanelClient`/`PanelView` to
   hostlink.h's actual format; Metal forwarding remains.)*

Other host pieces and their iOS equivalents:

| Android host piece | iOS host equivalent |
| --- | --- |
| `ProcessBuilder` + `libikernel.so` | linked kernel library, `fork` per guest process *(wired: `BootController`; kernel does not compile for Darwin yet)* |
| `seccomp` syscall trap | exception-port / signal trap (spike required) |
| PanelView (SurfaceView) + touch | panel-socket frames + touch (`PanelClient`, `PanelView`) *(wired, CPU path)* |
| AudioTrack / Camera2 / SensorManager | AVAudioEngine / AVFoundation / CoreMotion |
| `files/watch|mac|tv|homeview/` | `Documents/<guest>/` in the app sandbox *(done)* |
| fwprep as `libfwprep.so` | fwprep as a linked Go library (cgo) *(c-archive builds in CI; install needs the booting kernel)* |
| Downloads from `updates.cdn-apple.com` | `URLSession` range downloads *(ported: `FirmwareDownloader`)* |
| Shared Android folder / SAF | file importer / security-scoped bookmarks |
| BackgroundService | `BGTaskScheduler` (limited; guests effectively run while foregrounded) |

## Suggested order of work

1. **Spike the trap mechanism** on a jailbroken/dev device: fork a child from the app,
   make it issue a trapped `svc`, and prove the parent kernel can answer it and resume
   the child. Everything else is engineering; this is the go/no-go question.
2. Link `ikernel` as a static library; boot the smallest guest (watchOS, smallest
   firmware) to a serial log with no display. *(Entry wired; the kernel's Darwin
   compile — Linux-only APIs in ~40 files, `entry.S`'s Android TLS assumptions,
   and the seccomp replacement — waits on 1.)*
3. Add the `MTKView` panel + touch for that guest. *(Panel-socket CPU path wired.)*
4. Wire fwprep on-device (Go cgo library) and the firmware download flow.
   *(Wired and contract-checked against the Android panel; end-to-end on a
   device still pending the kernel.)*
5. Repeat for tvOS/HomeView, then macOS (largest firmware, most daemons).

## Status

- [x] iOS/iPadOS guests removed from the Android panel (`Device.java` + all callers).
- [x] iOS host app skeleton (`ios-host/`): guest catalogue + picker UI.
- [x] Firmware download ported (`FirmwareDownloader`: IPSW central-directory
  plan, archive-offset range downloads, CRC, inflate). *Not yet run on a
  device.*
- [x] fwprep c-archive builds for iOS (`scripts/build-fwprep-ios.sh`, CI).
  *The on-device install (`FirmwareInstaller`) is wired but needs the kernel
  below to finish a `data` step.*
- [x] Boot and panel wiring (`BootController` + `IkernelBridge` +
  `PanelClient` to hostlink.h's wire format).
- [ ] Kernel library + trap spike (go/no-go). *The entry point is wired; the
  kernel does not compile for Darwin yet (`scripts/build-ikernel-ios.sh`
  stops at the first Linux-only file), and the Darwin trap replacing seccomp
  is the remaining kernel work. Nothing boots on iOS until this lands.*
- [ ] In-process guest stop, audio/camera/sensor bridges, Metal forwarding.

The Android panel (`app/`) is kept building-capable as the reference host and for the
guest-side work; it is no longer the product. A full `javac` check needs Android SDK
Platform 37, which this environment lacks — CI should run `scripts/build-apk.sh`.
