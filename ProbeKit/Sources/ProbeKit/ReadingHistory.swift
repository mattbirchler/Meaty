import Foundation

public struct ProbeReading: Codable, Equatable, Sendable {
    public let date: Date
    public let meatCelsius: Double
    public let ambientCelsius: Double
    /// Some thermometers report battery on a separate characteristic, or not at all.
    public let batteryPercent: Double?

    public init(date: Date, meatCelsius: Double, ambientCelsius: Double, batteryPercent: Double?) {
        self.date = date
        self.meatCelsius = meatCelsius
        self.ambientCelsius = ambientCelsius
        self.batteryPercent = batteryPercent
    }

    public init(date: Date, broadcast: ProbeBroadcast) {
        self.init(
            date: date,
            meatCelsius: broadcast.meatCelsius,
            ambientCelsius: broadcast.ambientCelsius,
            batteryPercent: broadcast.batteryPercent
        )
    }
}

/// Readings for the chart. Long cooks are thinned out so the chart stays quick to draw.
public struct ReadingHistory: Codable, Sendable {
    public private(set) var readings: [ProbeReading] = []
    private var spacing: TimeInterval
    private let limit: Int

    public init(spacing: TimeInterval = 5, limit: Int = 600) {
        self.spacing = spacing
        self.limit = limit
    }

    public mutating func append(_ reading: ProbeReading) {
        if let last = readings.last, reading.date.timeIntervalSince(last.date) < spacing { return }
        readings.append(reading)
        if readings.count > limit {
            readings = readings.enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element)
            spacing *= 2
        }
    }
}

/// How far to trust the last reading, given its age.
public enum SignalFreshness: Equatable, Sendable {
    case live
    case delayed
    case lost

    public init(lastReading: Date, now: Date) {
        switch now.timeIntervalSince(lastReading) {
        case ..<20: self = .live
        case ..<120: self = .delayed
        default: self = .lost
        }
    }
}
