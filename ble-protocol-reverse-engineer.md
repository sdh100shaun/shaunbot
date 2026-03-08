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

1. **Create a new Xcode project**
   - `File > New > Project…`
   - Choose **App** (SwiftUI or UIKit).
   - Name it something like `GlassesBLEProbe`.

2. **Add CoreBluetooth**
   - In your main file, import:
     ```swift
     import CoreBluetooth
     ```

3. **Implement a simple central manager**

   ```swift
   import Foundation
   import CoreBluetooth

   class BLEManager: NSObject, ObservableObject {
       private var central: CBCentralManager!
       @Published var peripherals: [CBPeripheral] = []
       private var targetPeripheral: CBPeripheral?

       override init() {
           super.init()
           central = CBCentralManager(delegate: self, queue: nil)
       }
   }

   extension BLEManager: CBCentralManagerDelegate {
       func centralManagerDidUpdateState(_ central: CBCentralManager) {
           if central.state == .poweredOn {
               central.scanForPeripherals(withServices: nil, options: nil)
           }
       }

       func centralManager(_ central: CBCentralManager,
                           didDiscover peripheral: CBPeripheral,
                           advertisementData: [String : Any],
                           rssi RSSI: NSNumber) {
           if !peripherals.contains(where: { $0.identifier == peripheral.identifier }) {
               peripherals.append(peripheral)
           }

           if peripheral.name?.contains("Cyan") == true { // adjust name match
               targetPeripheral = peripheral
               targetPeripheral?.delegate = self
               central.stopScan()
               central.connect(peripheral, options: nil)
           }
       }

       func centralManager(_ central: CBCentralManager,
                           didConnect peripheral: CBPeripheral) {
           peripheral.discoverServices(nil)
       }
   }

   extension BLEManager: CBPeripheralDelegate {
       func peripheral(_ peripheral: CBPeripheral,
                       didDiscoverServices error: Error?) {
           peripheral.services?.forEach { service in
               peripheral.discoverCharacteristics(nil, for: service)
           }
       }

       func peripheral(_ peripheral: CBPeripheral,
                       didDiscoverCharacteristicsFor service: CBService,
                       error: Error?) {
           service.characteristics?.forEach { characteristic in
               if characteristic.properties.contains(.notify) {
                   peripheral.setNotifyValue(true, for: characteristic)
               }
               if characteristic.properties.contains(.read) {
                   peripheral.readValue(for: characteristic)
               }
           }
       }

       func peripheral(_ peripheral: CBPeripheral,
                       didUpdateValueFor characteristic: CBCharacteristic,
                       error: Error?) {
           if let data = characteristic.value {
               print("Char \(characteristic.uuid): \(data as NSData)")
           }
       }
   }
   ```

4. **Hook into SwiftUI (if using SwiftUI)**
   - In your `App` or main view, create and observe `BLEManager` to show a list of discovered peripherals and logs.

5. **Run and interact**
   - Build & run on your Mac or iPhone.
   - Connect to the glasses.
   - Watch console output as you:
     - Tap the frame.
     - Use buttons.
     - Trigger voice wake word.
   - Note which characteristic UUIDs produce notifications and what the bytes look like.

6. **Reference docs**
   - Core Bluetooth Programming Guide:
     https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/
   - Core Bluetooth Framework Reference:
     https://developer.apple.com/documentation/corebluetooth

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

## 6. Implement a command sender in Swift

Once you have a hypothesis for a writable command characteristic, test it:

```swift
func sendCommand(_ bytes: [UInt8], to characteristic: CBCharacteristic) {
    let data = Data(bytes)
    targetPeripheral?.writeValue(
        data,
        for: characteristic,
        type: .withResponse  // or .withoutResponse
    )
}
```

Try sending known byte patterns and observe how the glasses respond (LEDs, audio, gestures).

---

## 7. Next steps

- **Document the full protocol** in a markdown file (e.g., `PROTOCOL.md`) in this repo.
- **Build a higher-level Swift/Python API** for controlling the glasses.
- **Automate testing** by scripting sequences of BLE commands.
- **Explore OTA updates** (if the glasses support DFU, look for Nordic DFU service UUID `0xFE59`).
