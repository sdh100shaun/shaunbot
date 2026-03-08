# GlassesBLEProbe

A minimal macOS / iOS SwiftUI app for scanning, connecting, and probing BLE
peripherals — built to support the
[BLE protocol reverse-engineering plan](../ble-protocol-reverse-engineer.md).

## Project layout

```
GlassesBLEProbe/
├── Info.plist.template          # Copy → Info.plist, fill in, do NOT commit
├── .gitignore
└── Sources/GlassesBLEProbe/
    ├── GlassesBLEProbeApp.swift # @main entry point
    ├── BLEConfiguration.swift   # Reads filter/UUID config from Info.plist
    ├── BLEManager.swift         # CoreBluetooth central manager (@MainActor)
    ├── Models/
    │   └── BLEModels.swift      # DiscoveredPeripheral/Service/Characteristic
    ├── Utilities/
    │   └── GATTRegistry.swift   # Well-known GATT UUID name look-up
    └── Views/
        ├── ContentView.swift          # NavigationSplitView root
        ├── PeripheralListView.swift   # Scan list + connect on tap
        ├── PeripheralDetailView.swift # Services tree + write sheet
        └── LogView.swift              # Structured BLE event log
```

## Setup

1. **Copy the plist template**

   ```bash
   cp GlassesBLEProbe/Info.plist.template GlassesBLEProbe/Info.plist
   ```

   Edit `Info.plist` and fill in:

   | Key | Description |
   |-----|-------------|
   | `BLEDeviceNameFilter` | Case-insensitive substring to filter by device name. Leave blank to see all peripherals. |
   | `BLETargetServiceUUIDs` | Comma-separated service UUIDs to pass to `scanForPeripherals`. Leave blank to scan all. |
   | `BLEScanDurationSeconds` | Seconds before auto-stop (default 30). |

   `Info.plist` is git-ignored — device-specific identifiers stay off the repo.

2. **Open in Xcode**

   Create a new *App* project in Xcode and copy the source files from
   `Sources/GlassesBLEProbe/` into it, or set the project's source root to
   that directory. Point the target's *Info.plist* setting at the filled-in
   `Info.plist`.

3. **Entitlements (macOS)**

   Add `com.apple.security.bluetooth` to your `.entitlements` file, or enable
   *Bluetooth* in the target's *Signing & Capabilities* tab.

4. **Build & run** on your Mac (macOS 13+) or iPhone (iOS 16+).

## Usage

- Tap **Scan** to discover nearby BLE peripherals.
- Tap a row to **connect**.
- The **Services** tab shows the GATT tree with live hex/ASCII value display.
- Tap **Write** on a writable characteristic to send an arbitrary hex payload.
- The **Log** tab shows all BLE events with timestamps.

## No sensitive data in this repo

Device names, service UUIDs, and characteristic payloads specific to your
glasses are configured at runtime via `Info.plist` (git-ignored) and entered
interactively in the Write sheet. Nothing device-specific is hardcoded.
