# GlassesBLEProbe

A macOS / iOS SwiftUI app for scanning, connecting to, and probing BLE
peripherals — the tooling for step 4 of the
[BLE protocol reverse-engineering plan](../ble-protocol-reverse-engineer.md).

## What it does

- Scans for peripherals, filtered by name and/or service UUID
- Decodes the **advertisement packet**, including manufacturer data — often
  where a proprietary protocol exposes state with no connection at all
- Walks the full GATT tree (services → characteristics → properties)
- Subscribes to notify/indicate characteristics and records every payload as
  hex + ASCII with timestamps and byte counts
- Sends arbitrary hex payloads to writable characteristics
- Exports the whole session as a tab-separated log for byte-sequence diffing

## Project layout

```
GlassesBLEProbe/
├── project.yml                      # XcodeGen manifest (source of truth)
├── GlassesBLEProbe.entitlements     # macOS sandbox + Bluetooth
├── Info.plist.template              # Copy → Info.plist, fill in, do NOT commit
├── .gitignore
└── Sources/GlassesBLEProbe/
    ├── GlassesBLEProbeApp.swift     # @main entry point
    ├── BLEConfiguration.swift       # Reads all config from Info.plist
    ├── BLEManager.swift             # CoreBluetooth central manager
    ├── Models/
    │   └── BLEModels.swift          # Peripheral/Service/Characteristic wrappers
    ├── Utilities/
    │   ├── GATTRegistry.swift       # Well-known GATT UUID names
    │   ├── HexFormatter.swift       # Hex/ASCII formatting + payload parsing
    │   └── AdvertisementSnapshot.swift  # Sendable advertisement decoding
    └── Views/
        ├── ContentView.swift
        ├── PeripheralListView.swift
        ├── PeripheralDetailView.swift
        ├── WriteCharacteristicSheet.swift
        └── LogView.swift
```

## Build

```bash
brew install xcodegen          # once

cd GlassesBLEProbe
cp Info.plist.template Info.plist
xcodegen generate
open GlassesBLEProbe.xcodeproj
```

Pick the **GlassesBLEProbe (macOS)** or **(iOS)** scheme and run. Requires
macOS 14+ / iOS 17+ and **Xcode 16+**.

> Xcode 16 specifically: on the Xcode 15 SDK, SwiftUI's `View` is not yet
> `@MainActor @preconcurrency`, so the `@StateObject` initialiser and every
> `body` that touches a `@MainActor` model are reported as concurrency
> violations. `project.yml` sets `SWIFT_STRICT_CONCURRENCY: targeted` for the
> same reason — raise it to `complete` when you move to the Swift 6 language
> mode.

> Set your signing team in Xcode under *Signing & Capabilities*. It is not
> stored in `project.yml`, so no account identifiers land in the repo.

The macOS target needs `com.apple.security.device.bluetooth`, which
`GlassesBLEProbe.entitlements` already sets. Note the `.device.` component —
`com.apple.security.bluetooth` is not a real entitlement and is silently
ignored, leaving `CBCentralManager` stuck at `.unauthorized`.

## Configure

Edit your local `Info.plist` (git-ignored):

| Key | Default | Meaning |
|-----|---------|---------|
| `BLEDeviceNameFilter` | *(empty)* | Case-insensitive substring matched against peripheral names. Empty → discover everything. |
| `BLETargetServiceUUIDs` | *(empty)* | Comma-separated service UUIDs to restrict the scan (16-, 32- or 128-bit). Empty → scan all. Malformed entries are logged, not silently dropped. |
| `BLEScanDurationSeconds` | `30` | Seconds before the scan auto-stops. |
| `BLEAllowDuplicateDiscoveries` | `true` | Report every advertisement rather than just the first, keeping RSSI and manufacturer data live. Costs extra radio wake-ups. |
| `BLEAutoSubscribeToNotifications` | `true` | Subscribe to notify/indicate and read readable characteristics as soon as they're discovered. |

Start with **no filters** to see what's out there, then narrow once you know
your device's name.

## Workflow for mapping a protocol

1. **Scan with no filter.** Note your device's name and identifier.
2. **Read the Advertisement tab** before connecting. Manufacturer data here
   frequently encodes battery, state or pairing flags.
3. **Connect** and let auto-subscribe populate the Services tab.
4. **Interact with the device** — tap the frame, press buttons, trigger the
   wake word — and watch which characteristic fires.
5. **Filter the log to Traffic** and hit **Save** — export honours the active
   filter. Repeat the same gesture several times, then diff the saved `.tsv`
   files to isolate which bytes vary.
6. **Write candidate payloads** back to writable characteristics and observe
   the response.

Captured `valueHistory` survives disconnect and reconnect: wrappers are rebound
to the new CoreBluetooth objects by UUID and ordinal position rather than
rebuilt, so a reconnect mid-session doesn't throw away your capture.

Exports are tab-separated with four columns — `timestamp`, `level`, `source`
(which peripheral) and `message` — and every field is escaped, so a device name
containing a tab or newline can't corrupt the file. Each Save gets a unique
filename, so two exports in the same second don't overwrite each other.

On **macOS** the Save confirmation prints the full path; under the App Sandbox
that is `~/Library/Containers/<bundle-id>/Data/Documents`, not `~/Documents`.
On **iOS** the container isn't browsable, so use the **Share** button that
appears after a Save. `UIFileSharingEnabled` and
`LSSupportsOpeningDocumentsInPlace` also expose the folder in the Files app.

Record what you find in a `PROTOCOL.md`, following the table format in
[the plan](../ble-protocol-reverse-engineer.md#5-map-the-protocol).

## Implementation note: delegate threading

`BLEManager` is `@MainActor` and creates its `CBCentralManager` with
`queue: .main`, so every delegate callback already arrives on the main thread.
The delegate methods are `nonisolated` (the protocol requirements are) and
re-enter the actor with **`MainActor.assumeIsolated`**, a synchronous
assertion — not `Task { @MainActor in … }`.

That matters for correctness. CoreBluetooth reuses its objects, so an async hop
would let `characteristic.value` be overwritten by the *next* notification
before the deferred block read it, and could reorder two callbacks. Every
callback therefore copies the bytes it needs synchronously, before doing
anything else.

## No sensitive data in this repo

Device names, service UUIDs and command payloads are supplied at runtime via
the git-ignored `Info.plist` or typed into the Write sheet. Captured logs
(`*.tsv`, `ble-capture-*`) are git-ignored too, since they contain device
identifiers. Nothing device-specific is hardcoded.
