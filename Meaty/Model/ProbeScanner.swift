import CoreBluetooth
import Foundation
import ProbeKit

/// One advertisement or linked reading, copied out of Core Bluetooth's types.
struct Advertisement {
    let deviceID: UUID
    let name: String?
    let rssi: Int
    let serviceUUIDs: [String]
    let manufacturerRecord: [UInt8]?
    let date: Date
    /// Came over a connection instead of a broadcast.
    var isLinked = false
    /// Only a fresh, validated temperature characteristic can produce a MEATER reading.
    var meaterReading: ProbeReading?
    var meaterFrame: [UInt8]?

    var broadcast: ProbeBroadcast? {
        manufacturerRecord.flatMap(ProbeBroadcast.init(manufacturerRecord:))
    }
}

/// TempSpike broadcasts readings or sends them on a connection shared with TempPro.
/// MEATER needs a connection even when nothing else is listening.
final class ProbeScanner: NSObject {
    enum Scope: Equatable {
        /// Everything nearby. iOS allows this only with foreground privileges.
        case everything
        /// Only devices that advertise these services. This also works with a dark screen.
        case services([String])
    }

    var onAdvertisement: ((Advertisement) -> Void)?
    var onStateChange: ((CBManagerState) -> Void)?

    private var central: CBCentralManager?
    private var scope: Scope?

    private final class Link {
        let peripheral: CBPeripheral
        var meater = MeaterProbe()
        var silentPolls = 0
        var polling: Task<Void, Never>?

        init(_ peripheral: CBPeripheral) {
            self.peripheral = peripheral
        }

        deinit { polling?.cancel() }
    }

    /// Thermometers the app is connected to, or waiting to connect to.
    private var links: [UUID: Link] = [:]
    private var savedID: UUID?
    private var tryingMeater: UUID?
    private var retryAfter: [UUID: Date] = [:]

    private static let linkService = CBUUID(string: ProbeBroadcast.connectionServiceUUID)
    private static let readingCharacteristic = CBUUID(string: ProbeBroadcast.readingCharacteristicUUID)
    private static let meaterService = CBUUID(string: MeaterProbe.serviceUUID)
    private static let temperature = CBUUID(string: MeaterProbe.temperatureUUID)
    private static let battery = CBUUID(string: MeaterProbe.batteryUUID)
    private static let services = [linkService, meaterService]

    /// Starts scanning, or changes what is being scanned for. The first call shows the
    /// Bluetooth permission prompt.
    func scan(_ scope: Scope) {
        guard scope != self.scope else { return }
        self.scope = scope
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        }
        startScan()
    }

    func stop() {
        scope = nil
        for id in Array(links.keys) { unlink(id) }
        if central?.state == .poweredOn { central?.stopScan() }
    }

    /// With a dark screen, iOS reports each device only once per scan, so a new reading needs
    /// a new scan.
    func restart() {
        guard central?.state == .poweredOn else { return }
        central?.stopScan()
        startScan()
    }

    /// Joins thermometers that the iPhone is already connected to.
    /// - Parameters:
    ///   - id: The selected thermometer, or nil for any.
    ///   - connect: Whether to connect to that one even if nothing else has.
    ///   - browsing: Also show thermometers already connected to another app.
    func refreshLinks(saved id: UUID?, connect: Bool, browsing: Bool) {
        if let savedID, id != savedID { unlink(savedID) }
        if id != savedID, let id { retryAfter[id] = nil }
        savedID = id
        if let tryingMeater, id != nil {
            if tryingMeater != id { unlink(tryingMeater) }
            self.tryingMeater = nil
        }
        guard let central, central.state == .poweredOn, scope != nil else { return }
        var found = central.retrieveConnectedPeripherals(withServices: Self.services)
        if let id {
            if !browsing {
                for other in Array(links.keys) where other != id { unlink(other) }
                found.removeAll { $0.identifier != id }
            }
            if connect { found += central.retrievePeripherals(withIdentifiers: [id]) }
        }
        for peripheral in found { link(peripheral) }
    }

    /// Only try one advertised MEATER at a time. A temperature, not the name, confirms it.
    func tryMeater(_ candidates: [UUID]) {
        guard let central, central.state == .poweredOn, scope != nil, savedID == nil,
              tryingMeater == nil,
              let id = candidates.first(where: { links[$0] == nil && canRetry($0) }),
              let peripheral = central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        tryingMeater = id
        link(peripheral)
        links[id]?.polling = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled, self?.tryingMeater == id { self?.failed(id) }
        }
    }

    private func canRetry(_ id: UUID) -> Bool {
        (retryAfter[id] ?? .distantPast) <= Date()
    }

    private func link(_ peripheral: CBPeripheral) {
        let id = peripheral.identifier
        guard links[id] == nil, canRetry(id) else { return }
        links[id] = Link(peripheral)
        peripheral.delegate = self
        central?.connect(peripheral)
    }

    private func failed(_ id: UUID) {
        retryAfter[id] = Date().addingTimeInterval(10)
        unlink(id)
    }

    private func unlink(_ id: UUID) {
        if tryingMeater == id { tryingMeater = nil }
        guard let link = links.removeValue(forKey: id) else { return }
        link.polling?.cancel()
        link.peripheral.delegate = nil
        if central?.state == .poweredOn { central?.cancelPeripheralConnection(link.peripheral) }
    }

    private func startScan() {
        guard let central, central.state == .poweredOn, let scope else { return }
        let services: [CBUUID]? = switch scope {
        case .everything: nil
        case .services(let uuids): uuids.map { CBUUID(string: $0) }
        }
        central.scanForPeripherals(
            withServices: services,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }
}

// The manager runs on the main queue, so these callbacks are already on the main actor.
extension ProbeScanner: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            if central.state != .poweredOn {
                links = [:]
                tryingMeater = nil
                retryAfter = [:]
            }
            startScan()
            onStateChange?(central.state)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let overflow = advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? []
        let record = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let advertisement = Advertisement(
            deviceID: peripheral.identifier,
            name: advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name,
            rssi: RSSI.intValue,
            serviceUUIDs: (services + overflow).map(\.uuidString),
            manufacturerRecord: record.map { [UInt8]($0) },
            date: Date()
        )
        MainActor.assumeIsolated {
            guard scope != nil else { return }
            onAdvertisement?(advertisement)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard links[peripheral.identifier]?.peripheral === peripheral else { return }
            peripheral.discoverServices(Self.services)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        // The next refresh tries again.
        MainActor.assumeIsolated {
            if links[peripheral.identifier]?.peripheral === peripheral { failed(peripheral.identifier) }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            let id = peripheral.identifier
            guard let old = links.removeValue(forKey: id) else { return }
            old.polling?.cancel()
            if tryingMeater == id { tryingMeater = nil }
            // Core Bluetooth keeps a pending connection for a saved probe even with the screen off.
            if id == savedID { link(peripheral) }
        }
    }
}

extension ProbeScanner: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            let id = peripheral.identifier
            guard links[id]?.peripheral === peripheral else { return }
            guard error == nil, let service = peripheral.services?.first(where: { Self.services.contains($0.uuid) }) else {
                failed(id)
                return
            }
            let characteristics = service.uuid == Self.meaterService
                ? [Self.temperature, Self.battery] : [Self.readingCharacteristic]
            peripheral.discoverCharacteristics(characteristics, for: service)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            let id = peripheral.identifier
            guard let link = links[id], link.peripheral === peripheral else { return }
            guard error == nil, let characteristics = service.characteristics else {
                failed(id)
                return
            }
            if service.uuid == Self.meaterService {
                startMeater(link, characteristics: characteristics)
            } else if let characteristic = characteristics.first(where: { $0.uuid == Self.readingCharacteristic }) {
                peripheral.setNotifyValue(true, for: characteristic)
            } else {
                failed(id)
            }
        }
    }

    private func startMeater(_ link: Link, characteristics: [CBCharacteristic]) {
        let peripheral = link.peripheral
        guard let temperature = characteristics.first(where: { $0.uuid == Self.temperature }) else {
            failed(peripheral.identifier)
            return
        }
        let battery = characteristics.first { $0.uuid == Self.battery }
        for characteristic in [battery, temperature].compactMap({ $0 }) {
            let properties = characteristic.properties
            if properties.contains(.notify) || properties.contains(.indicate) {
                peripheral.setNotifyValue(true, for: characteristic)
            }
            if properties.contains(.read) { peripheral.readValue(for: characteristic) }
        }

        // A Plus charger can return empty data for several seconds while finding the probe.
        // Count unanswered polls instead of elapsed time, since iOS can suspend this task.
        link.silentPolls = 0
        link.polling?.cancel()
        link.polling = Task { [weak self, weak link] in
            var polls = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let link, peripheral.state == .connected else { return }
                if link.silentPolls >= 6 {
                    self?.failed(peripheral.identifier)
                    return
                }
                link.silentPolls += 1
                polls += 1
                // Read if notifications go quiet, and periodically to keep the link active.
                if temperature.properties.contains(.read), link.silentPolls > 1 || polls.isMultiple(of: 3) {
                    peripheral.readValue(for: temperature)
                }
                if polls.isMultiple(of: 12), let battery, battery.properties.contains(.read) {
                    peripheral.readValue(for: battery)
                }
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil, let value = characteristic.value else { return }
        MainActor.assumeIsolated {
            let id = peripheral.identifier
            guard let link = links[id], link.peripheral === peripheral else { return }
            let bytes = [UInt8](value)
            let now = Date()
            if characteristic.service?.uuid == Self.meaterService {
                if characteristic.uuid == Self.battery {
                    link.meater.updateBattery(bytes)
                    return
                }
                guard characteristic.uuid == Self.temperature,
                      let reading = link.meater.reading(bytes, at: now) else { return }
                link.silentPolls = 0
                onAdvertisement?(Advertisement(
                    deviceID: id, name: peripheral.name, rssi: 0,
                    serviceUUIDs: [MeaterProbe.serviceUUID], manufacturerRecord: nil,
                    date: now, isLinked: true, meaterReading: reading, meaterFrame: bytes
                ))
            } else if characteristic.uuid == Self.readingCharacteristic,
                      let record = ProbeBroadcast.manufacturerRecord(fromNotification: bytes) {
                onAdvertisement?(Advertisement(
                    deviceID: id, name: peripheral.name, rssi: 0, serviceUUIDs: [],
                    manufacturerRecord: record, date: now, isLinked: true
                ))
            }
        }
    }
}
