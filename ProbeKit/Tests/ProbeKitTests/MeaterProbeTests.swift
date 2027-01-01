import Foundation
import Testing
@testable import ProbeKit

struct MeaterProbeTests {
    private let now = Date(timeIntervalSince1970: 1234)

    @Test func recognizesAProbeEvenWhenTheScanResponseIsIncomplete() {
        #expect(MeaterProbe.match(name: "MEATER", serviceUUIDs: ["180A"], manufacturerRecord: [0x7B, 3, 0]) == .probe)
        for name in ["Meater+", "MEATER Plus "] {
            #expect(MeaterProbe.match(name: name, serviceUUIDs: ["180A"], manufacturerRecord: [0x7B, 3, 0x80]) == .plus)
        }
        let services = ["180A", "a75cc7fc-c956-488f-ac2a-2dbc08b63a04"]
        #expect(MeaterProbe.match(name: nil, serviceUUIDs: services, manufacturerRecord: nil) == .probe)
        #expect(MeaterProbe.match(name: nil, serviceUUIDs: [], manufacturerRecord: [0x7B, 0x03, 1]) == .possible)
        #expect(MeaterProbe.match(name: "TP960R", serviceUUIDs: [], manufacturerRecord: nil) == nil)
        #expect(MeaterProbe.match(name: nil, serviceUUIDs: ["180A"], manufacturerRecord: [0x7B]) == nil)
    }

    @Test func skipsIncompatibleModelsEvenWhenNamesOverlap() {
        for service in ["c9e2746c-59f1-4e54-a0dd-e1e54555cf8b", "dcbb67ca-64fb-41a3-99d1-5d9fd8cf33ca"] {
            #expect(MeaterProbe.match(name: "MEATER+", serviceUUIDs: [service], manufacturerRecord: [0x7B, 3]) == nil)
        }
        #expect(MeaterProbe.match(name: "MEATER2", serviceUUIDs: [], manufacturerRecord: [0x7B, 3]) == nil)
    }

    @Test func decodesOriginalProbeCapture() throws {
        // nathanfaber/meaterble, firmware 1.0.5, handles 31 and 35.
        var probe = MeaterProbe()
        probe.updateBattery([5, 0])
        let bytes: [UInt8] = [0xCC, 3, 0xDE, 0, 0x13, 0, 9, 0]
        let reading = try #require(probe.reading(bytes, at: now))
        #expect(reading == ProbeReading(date: now, meatCelsius: 61.25, ambientCelsius: 141.625, batteryPercent: 50))
        #expect(probe.reading(Array(bytes.prefix(6)), at: now) == reading)
    }

    @Test func ambientCorrectionCannotGoNegativeAndOffsetIsCapped() throws {
        let probe = MeaterProbe()
        let cool = try #require(probe.reading([0x38, 1, 2, 0, 30, 0], at: now))
        #expect(cool.meatCelsius == 20)
        #expect(cool.ambientCelsius == 20)
        let hot = try #require(probe.reading([0x38, 1, 250, 0, 60, 0], at: now))
        #expect(hot.ambientCelsius == 100)
    }

    @Test func plusRelayStartsEmptyThenStreamsReadings() throws {
        // Observed on a Plus charger during a real disconnect and reconnect.
        var relay = MeaterProbe()
        relay.updateBattery([0, 0])
        #expect(relay.reading([], at: now) == nil)
        relay.updateBattery([10, 0])
        #expect(relay.reading([], at: now + 5) == nil)
        let frame: [UInt8] = [0xB0, 1, 0x22, 0, 0x21, 0, 0x20, 0]
        let reading = try #require(relay.reading(frame, at: now + 10))
        #expect(reading == ProbeReading(date: now + 10, meatCelsius: 27.5, ambientCelsius: 27.875, batteryPercent: 100))
    }

    @Test func warmProbeFeedsTheChartAndAlarm() throws {
        let probe = MeaterProbe()
        var history = ReadingHistory()
        var alarm = TargetAlarm(targetCelsius: 28)
        var fired: [Bool] = []
        for (index, tip) in [0x90, 0xA5, 0xB8, 0xC0].enumerated() {
            let frame: [UInt8] = [UInt8(tip), 1, 0x1F, 0, 0x1F, 0, 0x1D, 0]
            let reading = try #require(probe.reading(frame, at: now + Double(index * 5)))
            history.append(reading)
            fired.append(alarm.shouldFire(meatCelsius: reading.meatCelsius, unit: .celsius))
        }
        #expect(history.readings.map(\.meatCelsius) == [25.5, 26.8125, 28, 28.5])
        #expect(fired == [false, false, true, false])
    }

    @Test func rejectsMalformedDataAndDifferentProbeFormats() {
        let probe = MeaterProbe()
        for length in 0...24 where length != 6 && length != 8 {
            #expect(probe.reading(Array(repeating: 1, count: length), at: now) == nil)
        }
        #expect(probe.reading([0, 0, 0, 0, 0, 0], at: now) == nil)
        #expect(probe.reading([0xFF, 0xFF, 1, 0, 1, 0], at: now) == nil)
        #expect(probe.reading([0x38, 1, 0xFF, 0xFF, 0, 0], at: now) == nil)
    }

    @Test func temperatureDoesNotDependOnBatteryOrAnotherConnection() throws {
        let frame: [UInt8] = [0x38, 1, 20, 0, 20, 0]
        var probe = MeaterProbe()
        let first = try #require(probe.reading(frame, at: now))
        #expect(first.batteryPercent == nil)
        let saved = try JSONEncoder().encode(first)
        #expect(try JSONDecoder().decode(ProbeReading.self, from: saved) == first)
        probe.updateBattery([0, 0])
        #expect(probe.batteryPercent == 0)
        probe.updateBattery([10, 0])
        for invalid: [UInt8] in [[], [1], [11, 0], [1, 1], [99, 0, 0, 0, 0]] {
            probe.updateBattery(invalid)
        }
        #expect(probe.reading(frame, at: now + 5)?.batteryPercent == 100)
        #expect(first.date == now)
        #expect(MeaterProbe().reading(frame, at: now)?.batteryPercent == nil)
    }
}
