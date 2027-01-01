import Foundation

/// The original MEATER and MEATER Plus expose the same two GATT characteristics.
/// Keep one decoder per connection so a battery level never follows another probe.
public struct MeaterProbe: Sendable {
    public static let serviceUUID = "A75CC7FC-C956-488F-AC2A-2DBC08B63A04"
    public static let temperatureUUID = "7EDDA774-045E-4BBF-909B-45D1991A2876"
    public static let batteryUUID = "2ADB4877-68D8-4884-BD3C-D83853BF27B8"

    public enum Match: Sendable {
        case probe
        case plus
        /// Apption Labs has other products. Let the user try these manually.
        case possible
    }

    public static func match(name: String?, serviceUUIDs: [String], manufacturerRecord: [UInt8]?) -> Match? {
        let services = serviceUUIDs.map { $0.uppercased() }
        // Some newer models also call themselves MEATER+. Their data format is different.
        if services.contains("C9E2746C-59F1-4E54-A0DD-E1E54555CF8B")
            || services.contains("DCBB67CA-64FB-41A3-99D1-5D9FD8CF33CA") { return nil }
        let label = name?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        if label == "MEATER+" || label == "MEATER PLUS" { return .plus }
        if label == "MEATER" || services.contains(serviceUUID) { return .probe }
        if label.isEmpty, manufacturerRecord?.starts(with: [0x7B, 0x03]) == true { return .possible }
        return nil
    }

    public private(set) var batteryPercent: Double?

    public init() {}

    /// The charge level runs from zero to ten. This is never a temperature event.
    public mutating func updateBattery(_ bytes: [UInt8]) {
        guard bytes.count == 2 else { return }
        let level = bytes.uint16(at: 0)
        guard level <= 10 else { return }
        batteryPercent = Double(level) * 10
    }

    /// See nathanfaber/meaterble for the original eight-byte capture and calibration.
    /// The six-byte format omits the final, unused word. Neither is a TempSpike frame.
    public func reading(_ bytes: [UInt8], at date: Date) -> ProbeReading? {
        guard bytes.count == 6 || bytes.count == 8 else { return nil }
        let tip = Int(bytes.uint16(at: 0))
        let rawAmbient = Int(bytes.uint16(at: 2))
        let offset = Int(bytes.uint16(at: 4))
        guard tip != 0 || rawAmbient != 0 || offset != 0 else { return nil }

        // Apply the ambient correction in the probe's raw units, then convert once.
        let correction = max(0, rawAmbient - min(offset, 48)) * 16 * 589 / 1487
        let meat = Double(tip + 8) / 16
        let ambient = Double(tip + correction + 8) / 16
        guard meat <= 130, ambient <= 400 else { return nil }
        return ProbeReading(date: date, meatCelsius: meat, ambientCelsius: ambient, batteryPercent: batteryPercent)
    }
}
