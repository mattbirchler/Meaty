import Foundation
import ProbeKit

/// The probe being watched.
struct SavedProbe: Codable, Equatable {
    var deviceID: UUID
    var name: String
    var probeNumber: Int
    var serviceUUIDs: [String]
    /// Set once a reading has come over a connection. Optional, so older saved settings still load.
    var connects: Bool?

    var isMeater: Bool { serviceUUIDs.contains(MeaterProbe.serviceUUID) }
}

/// Everything that outlives a launch.
struct Settings: Codable, Equatable {
    var unit: TemperatureUnit = .preferred(for: .current)
    /// 145 °F
    var targetCelsius: Double = TemperatureUnit.fahrenheit.celsius(fromDegrees: 145)
    var probe: SavedProbe?
    var keepScreenOn = true
    /// Set while a cook is running, so that a relaunch picks it up again.
    var cookStartedAt: Date?

    private static let key = "settings"

    static func load() -> Settings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let settings = try? JSONDecoder().decode(Settings.self, from: data)
        else { return Settings() }
        return settings
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}
