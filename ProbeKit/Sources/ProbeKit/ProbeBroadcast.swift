import Foundation

// The frame layouts and the battery curve below are ported from thermopro-ble,
// Copyright (c) 2022 J. Nick Koston, MIT License. See THIRD_PARTY_NOTICES.md.
// https://github.com/Bluetooth-Devices/thermopro-ble

/// One decoded Bluetooth advertisement from a TempSpike-style probe.
public struct ProbeBroadcast: Equatable, Sendable {
    /// 1 for a single-probe unit. Twin units also send 2.
    public let probeNumber: Int
    public let meatCelsius: Double
    public let ambientCelsius: Double
    public let batteryPercent: Double

    public init(probeNumber: Int, meatCelsius: Double, ambientCelsius: Double, batteryPercent: Double) {
        self.probeNumber = probeNumber
        self.meatCelsius = meatCelsius
        self.ambientCelsius = ambientCelsius
        self.batteryPercent = batteryPercent
    }

    /// The service UUID in every TP96x and TP97x advertisement captured by thermopro-ble.
    /// iOS needs a service UUID to keep scanning once the screen is dark.
    public static let serviceUUID = "72FBB631-6F6B-D1BA-DB55-2EE6FDD942BD"

    /// Where a connected thermometer sends its readings. Found on a twin unit that calls itself "ASR".
    public static let connectionServiceUUID = "93BB7CAB-EB14-C5A9-2354-A24F4DF9330F"
    public static let readingCharacteristicUUID = "FF01"

    /// Turns a reading sent over a connection into the record a broadcast would carry.
    /// It's the same seven bytes, after a 0x10.
    public static func manufacturerRecord(fromNotification value: [UInt8]) -> [UInt8]? {
        guard value.count == 8, value[0] == 0x10 else { return nil }
        return Array(value.dropFirst())
    }

    /// Whether an advertisement looks like one of these probes, by name or by service.
    public static func isLikelyProbe(name: String?, serviceUUIDs: [String]) -> Bool {
        if let name = name?.uppercased(), name.hasPrefix("TP96") || name.hasPrefix("TP97") {
            return true
        }
        return serviceUUIDs.contains { $0.uppercased() == serviceUUID }
    }

    /// Decodes a manufacturer data record, starting at the two company ID bytes.
    /// That is exactly what Core Bluetooth returns for `CBAdvertisementDataManufacturerDataKey`.
    ///
    /// These probes don't send a real company ID. The first byte is the probe index, and the
    /// second is already the low byte of a temperature.
    ///
    /// Returns nil for an unknown length. Check `isPlausible` before trusting the numbers.
    public init?(manufacturerRecord record: [UInt8]) {
        switch record.count {
        case 7, 13:
            // Index, meat °C + 30, battery, ambient °C + 30.
            // The longer form adds six bytes, believed to be the booster's address.
            self.init(
                probeNumber: Int(record[0]) + 1,
                meatCelsius: Double(record.uint16(at: 1)) - 30,
                ambientCelsius: Double(record.uint16(at: 5)) - 30,
                batteryPercent: Self.batteryPercent(raw: record.uint16(at: 3))
            )
        case 23:
            // TP972: index, ambient °F + 54, battery, then tip, center and end °F + 54 as floats.
            // The tip is the one deepest in the meat, so it stands in for "meat".
            let tip = Float(bitPattern: record.uint32(at: 5))
            guard tip.isFinite else { return nil }
            self.init(
                probeNumber: Int(record[0]) + 1,
                meatCelsius: Self.celsius(fromFahrenheit: Double(tip) - 54),
                ambientCelsius: Self.celsius(fromFahrenheit: Double(record.uint16(at: 1)) - 54),
                batteryPercent: Self.batteryPercent(raw: record.uint16(at: 3))
            )
        default:
            return nil
        }
    }

    /// The manual's ranges are -10 to 100 °C for meat and -10 to 300 °C for ambient.
    /// The margins allow for a probe stored in a freezer or over-run by a hot grill.
    public var isPlausible: Bool {
        (1...4).contains(probeNumber)
            && (-29...130).contains(meatCelsius)
            && (-29...400).contains(ambientCelsius)
    }

    /// A curve fitted by the thermopro-ble authors. The raw value looks like a voltage.
    static func batteryPercent(raw: UInt16) -> Double {
        let level = 52.317286 * tanh(Double(raw) / 273.624277936 - 8.76485439394) + 51.06925
        return min(max(level, 0), 100)
    }

    private static func celsius(fromFahrenheit value: Double) -> Double {
        (value - 32) * 5 / 9
    }
}

extension [UInt8] {
    func uint16(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }

    fileprivate func uint32(at offset: Int) -> UInt32 {
        UInt32(uint16(at: offset)) | UInt32(uint16(at: offset + 2)) << 16
    }

    /// "00 3A 30 08 38 00", for the Nearby Devices screen.
    public var hexString: String {
        map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}
