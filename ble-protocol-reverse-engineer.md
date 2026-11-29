# Plan: Reverse‑engineer your AI glasses BLE protocol on macOS

## 1. Set up tools on macOS

1. **Install Xcode (if not already)**
   - From the Mac App Store:
     https://apps.apple.com/app/xcode/id497799835

2. **Download Xcode Additional Tools**
   - Contains **Bluetooth Explorer** (and sometimes **PacketLogger**).
   - Sign in with your Apple ID at:
     https://developer.apple.com/download/all/
   - Search for: `Additional Tools for Xcode` (pick the version matching your Xcode).
   - Open the `.dmg` and drag **Bluetooth Explorer** to `/Applications/Additional Tools/` (or wherever you prefer).

3. **Optionally install a BLE sniffer (later)**
   - Nordic nRF Sniffer (requires a supported dev board):
     https://www.nordicsemi.com/Products/Development-tools/nRF-Sniffer-for-Bluetooth-LE
   - Ubertooth One:
     https://greatscottgadgets.com/ubertoothone/

---

## 2. Get a ready‑made BLE scanner running

1. **Clone an open‑source BLE scanner (Swift)**
   - Example (generic BLE scanner in Swift):
     https://github.com/paulw11/BlueCap
     or search GitHub for: `Swift CoreBluetooth scanner`

2. **Open the project in Xcode**
   - `File > Open…` → select the cloned project.

3. **Run on your Mac or iPhone**
   - Choose a target (Mac Catalyst/iOS device).
   - Build & run.
   - Use it to:
     - Scan for your glasses.
     - Note:
       - **Device name**
       - **Identifier (UUID)**
       - **Advertised services** (if shown)
       - RSSI (signal strength)

4. **Record findings**
   - Create a simple table in a notes file:
     - Device name
     - MAC/UUID
     - Advertised service UUIDs

---

## 3. Inspect services and characteristics with Bluetooth Explorer

1. **Launch Bluetooth Explorer**
   - From the Additional Tools folder you created earlier.

2. **Connect to your glasses**
   - Put the glasses in pairing/connected mode.
   - Use Bluetooth Explorer to:
     - Discover nearby devices.
     - Connect to your glasses.

3. **View GATT services and characteristics**
   - In Bluetooth Explorer, open the GATT browser.
   - For each service:
     - Note **Service UUID**
     - For each characteristic:
       - Note **Characteristic UUID**
       - Properties (Read/Write/Notify/Indicate)
   - Reference for GATT concepts:
     https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/

4. **Log what you see**
   - Build a table (in a markdown or text file) like:

     | Service UUID | Characteristic UUID | Properties         | Notes              |
     |-------------|---------------------|--------------------|--------------------|
     | 0xXXXX      | 0xYYYY              | Read, Notify       | Likely battery     |
     | 0xAAAA      | 0xBBBB              | Write, WriteWithout| Maybe commands     |

---

## 4. Build a minimal CoreBluetooth test app in Swift

A working app now lives in [`GlassesBLEProbe/`](GlassesBLEProbe/) — see its
[README](GlassesBLEProbe/README.md) for build and configuration steps. It
covers everything this section used to sketch, plus advertisement decoding and
log export.

```bash
brew install xcodegen
cd GlassesBLEProbe
cp Info.plist.template Info.plist   # then set BLEDeviceNameFilter
xcodegen generate && open GlassesBLEProbe.xcodeproj
```

### What it gives you

| Capability | Where |
|------------|-------|
| Scan with name / service-UUID filters | `BLEManager.startScan()` |
| Advertisement decode, incl. manufacturer data | `AdvertisementSnapshot` |
| Full GATT walk with properties | Services tab |
| Auto-subscribe to notify/indicate | `BLEAutoSubscribeToNotifications` |
| Hex + ASCII value history per characteristic | `DiscoveredCharacteristic` |
| Send arbitrary hex payloads | Write sheet |
| TSV log export for diffing | Log tab → **Save** |

### Two things worth understanding before you modify it

**1. Copy values synchronously inside delegate callbacks.**

This is the mistake that is easiest to make and hardest to notice. CoreBluetooth
reuses its objects, so a callback's data is only valid *during* that callback:

```swift
// WRONG — `characteristic.value` may hold the NEXT notification's bytes
// by the time this runs, and two callbacks can be reordered.
func peripheral(_ p: CBPeripheral,
                didUpdateValueFor characteristic: CBCharacteristic,
                error: Error?) {
    Task { @MainActor in
        guard let data = characteristic.value else { return }
        handle(data)
    }
}

// RIGHT — read first, then hand off.
nonisolated func peripheral(_ p: CBPeripheral,
                            didUpdateValueFor characteristic: CBCharacteristic,
                            error: Error?) {
    let value = characteristic.value          // copied now
    MainActor.assumeIsolated { handle(value) } // synchronous, no hop
}
```

`assumeIsolated` is valid here only because the manager is created with
`queue: .main`, so callbacks already arrive on the main thread. The same applies
to `peripheral.services` and `service.characteristics`, which CoreBluetooth
mutates as discovery proceeds.

**2. Don't key anything on a CBUUID.**

A peripheral may legally expose several services — or characteristics — sharing
one UUID. Match on object identity (`===`) and give your own wrappers their own
`id`, or updates will be routed to whichever was discovered first and SwiftUI's
`ForEach` will misbehave on the duplicate ids.

### Run and interact

Connect, then exercise the device while watching the Log tab:

- Tap the frame
- Press each button
- Trigger the voice wake word
- Let the battery level change

Note which characteristic UUIDs fire, and what the bytes look like. The
**CUSTOM** badge marks vendor-defined UUIDs — those are where an undocumented
protocol lives, since the standard ones already have published meanings.

### Reference docs

- Core Bluetooth Programming Guide:
  https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/
- Core Bluetooth Framework Reference:
  https://developer.apple.com/documentation/corebluetooth
- Assigned numbers (service / characteristic / company IDs):
  https://www.bluetooth.com/specifications/assigned-numbers/

---

## 5. Map the protocol

1. **Create a protocol mapping file (markdown or text)**

   Example structure:

   ```markdown
   # Glasses BLE Protocol Map

   ## Battery Service (UUID: 0xXXXX)
   - Characteristic: 0xYYYY (Notify, Read)
   - Observed values:
     - `0x64` → 100%
     - `0x32` → 50%

   ## Gesture Service (UUID: 0xAAAA)
   - Characteristic: 0xBBBB (Notify)
   - Observed values:
     - `0x01 0x00` → single tap
     - `0x02 0x00` → double tap
   ```

2. **Trigger actions and record byte sequences**
   - For each interaction (tap, button press, etc.), record the full byte payload.
   - Look for patterns:
     - Fixed header bytes
     - Command/type byte
     - Length field
     - CRC/checksum at the end

3. **Hypothesize a packet structure**

   Example hypothesis table:

   | Byte(s) | Name    | Example value | Notes                  |
   |---------|---------|---------------|------------------------|
   | 0       | Header  | `0xAA`        | Always the same?       |
   | 1       | Command | `0x01`        | Varies per action      |
   | 2       | Length  | `0x02`        | Length of payload      |
   | 3–N     | Payload | `0x00 0x01`   | Action-specific data   |
   | N+1     | CRC     | `0xFF`        | Checksum (if present)  |

---

## 6. Send commands

Once you have a hypothesis for a writable command characteristic, test it from
the app's **Write** sheet — tap *Write* on any writable characteristic, type
hex bytes, and send. It accepts space-, comma- or colon-separated bytes, or an
unseparated run such as `AA01FF`.

Watch for three things in the log:

- **`TX … (awaiting ack)`** followed by **`TX acknowledged by …`** — the write
  landed. A `TX` with no acknowledgement means it was dropped, which is why the
  two are logged separately.
- **An `RX` on another characteristic** — many devices answer a command on a
  separate notify characteristic rather than in the write response.
- **A physical response** — LED, audio, haptic.

Two gotchas when guessing payloads:

- `maximumWriteValueLength(for:)` differs between `.withResponse` and
  `.withoutResponse`. The app warns when a payload exceeds the negotiated
  limit, but an over-long write is simply truncated or rejected.
- A characteristic exposing only `writeWithoutResponse` can never acknowledge,
  so absence of an ack proves nothing there. The Write sheet hides the
  *Request a response* toggle in that case.

If you want this scripted rather than hand-driven, `BLEManager.write(bytes:to:withResponse:)`
is the single entry point — drive it from a loop to sweep a byte range.

---

## 7. Next steps

- **Document the full protocol** in a markdown file (e.g., `PROTOCOL.md`) in this repo.
- **Build a higher-level Swift/Python API** for controlling the glasses.
- **Automate testing** by scripting sequences of BLE commands.
- **Explore OTA updates** (if the glasses support DFU, look for Nordic DFU service UUID `0xFE59`).
