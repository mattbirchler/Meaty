import CoreBluetooth
import Foundation
import Observation
import ProbeKit
import UIKit

/// A device on the Nearby Devices screen.
struct NearbyDevice: Identifiable {
    var latest: Advertisement
    /// When it was first heard. Unnamed devices are listed in this order, so rows stay put.
    let firstSeen: Date
    /// Kept from earlier advertisements, because not every one repeats them.
    var name: String?
    var serviceUUIDs: [String]
    /// From the lowest-numbered probe, so a twin unit doesn't flip between its two.
    var manufacturerRecord: [UInt8]?
    var probeNumbers: Set<Int> = []
    var isLinked = false

    var id: UUID { latest.deviceID }
    var meater: MeaterProbe.Match? {
        MeaterProbe.match(name: name, serviceUUIDs: serviceUUIDs, manufacturerRecord: manufacturerRecord)
    }
    var displayName: String { name ?? (meater == nil ? "Unnamed" : "MEATER") }
    var broadcast: ProbeBroadcast? {
        guard meater == nil else { return nil }
        return manufacturerRecord.flatMap(ProbeBroadcast.init(manufacturerRecord:))
    }
    var isLikelyProbe: Bool {
        meater != nil || isLinked || ProbeBroadcast.isLikelyProbe(name: name, serviceUUIDs: serviceUUIDs)
    }
    var canUse: Bool { meater != nil || broadcast?.isPlausible == true }
    var reading: ProbeReading? {
        if let reading = latest.meaterReading { return reading }
        guard let broadcast, broadcast.isPlausible else { return nil }
        return ProbeReading(date: latest.date, broadcast: broadcast)
    }
}

/// When a reading arrived, and whether the app was open. For checking how readings behave
/// with the phone locked.
struct ReceptionLogEntry: Identifiable {
    let id = UUID()
    let date: Date
    let wasInBackground: Bool
    let meatCelsius: Double
}

@Observable
final class CookModel {
    enum ActiveSheet: String, Identifiable {
        case target, settings
        var id: String { rawValue }
    }

    // MARK: State the views read

    private(set) var settings: Settings {
        didSet { if settings != oldValue { settings.save() } }
    }
    private(set) var latest: ProbeReading?
    private(set) var history = ReadingHistory()
    private(set) var bluetoothState: CBManagerState = .unknown
    private(set) var isAlarmActive = false
    private(set) var isNotificationPermissionDenied = false
    private(set) var isSimulating = false
    private(set) var autoSelect = true
    private(set) var nearbyDevices: [NearbyDevice] = []
    /// The probes heard from the current thermometer. Twin units have two.
    private(set) var probeNumbers: Set<Int> = []
    private(set) var receptionLog: [ReceptionLogEntry] = []
    var activeSheet: ActiveSheet?

    var isCooking: Bool { settings.cookStartedAt != nil }
    var unit: TemperatureUnit { settings.unit }

    // MARK: Plumbing

    /// How long without a reading before the app warns. With a dark screen, iOS can take
    /// minutes to pass one on, so a shorter wait would warn for no reason.
    private static let watchdogDelay: TimeInterval = 5 * 60

    @ObservationIgnored private let scanner = ProbeScanner()
    @ObservationIgnored private let alerts = AlertCenter()
    @ObservationIgnored private let activity = CookActivity()
    @ObservationIgnored private let widgets = WidgetPublisher()
    @ObservationIgnored private var alarm: TargetAlarm
    @ObservationIgnored private var isInBackground = false
    @ObservationIgnored private var isBrowsing = false
    @ObservationIgnored private var devicesByID: [UUID: NearbyDevice] = [:]
    @ObservationIgnored private var browsingTask: Task<Void, Never>?
    @ObservationIgnored private var simulationTask: Task<Void, Never>?
    @ObservationIgnored private var linkTask: Task<Void, Never>?
    @ObservationIgnored private var rescanTask: Task<Void, Never>?
    @ObservationIgnored private var watchdogScheduledAt: Date?
    @ObservationIgnored private var cookSavedAt: Date?

    private static let cookURL = URL.applicationSupportDirectory.appending(path: "cook.json")

    init() {
        var settings = Settings.load()
        // A cook left running since yesterday was forgotten, not paused.
        if let startedAt = settings.cookStartedAt, Date().timeIntervalSince(startedAt) > CookSnapshot.expiresAfter {
            settings.cookStartedAt = nil
        }
        self.settings = settings
        alarm = TargetAlarm(targetCelsius: settings.targetCelsius)
        if let startedAt = settings.cookStartedAt,
           let record = CookRecord.load(from: Self.cookURL, startedAt: startedAt) {
            history = record.history
            alarm = record.resumedAlarm(targetCelsius: settings.targetCelsius)
        }
        alerts.onStopAlarm = { [weak self] in self?.stopAlarm() }
        #if DEBUG
        if let demo = UserDefaults.standard.string(forKey: "demo") {
            startDemo(demo)
            return
        }
        #endif
        scanner.onAdvertisement = { [weak self] in self?.receive($0) }
        scanner.onStateChange = { [weak self] state in
            self?.bluetoothState = state
            if state == .poweredOn { self?.refreshLinks() }
        }
    }

    // MARK: App lifecycle

    func enterForeground() {
        isInBackground = false
        autoSelect = true
        rescanTask?.cancel()
        rescanTask = nil
        updateScan()
        scanner.restart()
        startLinking()
        updateIdleTimer()
        if isCooking {
            if let state = activityState, let startedAt = settings.cookStartedAt {
                activity.start(startedAt: startedAt, state: state)
            }
        } else {
            activity.end()
        }
        widgets.publish(snapshot)
    }

    func enterBackground() {
        isInBackground = true
        linkTask?.cancel()
        linkTask = nil
        saveCook()
        widgets.publish(snapshot)
        guard isCooking, !isSimulating else {
            scanner.stop()
            return
        }
        updateScan()
    }

    private func updateScan() {
        guard !isSimulating else {
            scanner.stop()
            return
        }
        if isInBackground || !isBrowsing, let services = settings.probe?.serviceUUIDs, !services.isEmpty {
            scanner.scan(.services(services))
        } else {
            scanner.scan(.everything)
        }
        refreshLinks()
    }

    private func refreshLinks() {
        // While browsing, connected thermometers other than the saved one are listed too.
        scanner.refreshLinks(
            saved: settings.probe?.deviceID,
            connect: settings.probe?.connects == true,
            browsing: isBrowsing
        )
    }

    /// Wait for a scan interval before connecting. The direct probe can appear first
    /// and claiming it immediately would prevent the Plus charger from extending its range.
    private func tryNearbyMeater() {
        guard autoSelect, !isBrowsing, !isSimulating, !isInBackground, settings.probe == nil else { return }
        let cutoff = Date().addingTimeInterval(-6)
        let candidates = devicesByID.values.filter {
            $0.latest.date >= cutoff && !$0.latest.isLinked && ($0.meater == .plus || $0.meater == .probe)
        }.sorted {
            if $0.meater != $1.meater { return $0.meater == .plus }
            return $0.latest.rssi > $1.latest.rssi
        }
        scanner.tryMeater(candidates.map(\.id))
    }

    /// Core Bluetooth doesn't say when another app connects to a thermometer, so this checks.
    private func startLinking() {
        linkTask?.cancel()
        linkTask = Task {
            while !Task.isCancelled {
                refreshLinks()
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { tryNearbyMeater() }
            }
        }
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = isCooking && settings.keepScreenOn
    }

    // MARK: Cooking

    func startCook() {
        settings.cookStartedAt = Date()
        history = ReadingHistory()
        alarm.reset()
        updateIdleTimer()
        if let latest, let state = activityState, let startedAt = settings.cookStartedAt {
            history.append(latest)
            activity.start(startedAt: startedAt, state: state)
        }
        saveCook()
        widgets.publish(snapshot)
        Task {
            await alerts.requestPermission()
            isNotificationPermissionDenied = alerts.isPermissionDenied
            if isCooking { resetWatchdog(force: true) }
        }
    }

    func endCook() {
        settings.cookStartedAt = nil
        stopAlarm()
        alerts.cancelWatchdog()
        watchdogScheduledAt = nil
        activity.end()
        updateIdleTimer()
        try? FileManager.default.removeItem(at: Self.cookURL)
        widgets.publish(nil)
    }

    func stopAlarm() {
        isAlarmActive = false
        alerts.stopTargetAlarm()
        saveCook()
    }

    /// Saves the chart and the alarm, so that a relaunch doesn't lose them.
    private func saveCook() {
        guard let startedAt = settings.cookStartedAt else { return }
        cookSavedAt = Date()
        let record = CookRecord(startedAt: startedAt, history: history, alarm: alarm, isAlarmActive: isAlarmActive)
        try? record.save(to: Self.cookURL)
    }

    // MARK: Settings

    func setTarget(degrees: Int) {
        let celsius = unit.celsius(fromDegrees: degrees)
        settings.targetCelsius = celsius
        alarm.setTarget(celsius: celsius)
        if isAlarmActive { stopAlarm() }
        saveCook()
        if let state = activityState { activity.update(state) }
        widgets.publish(snapshot)
    }

    func setUnit(_ unit: TemperatureUnit) {
        settings.unit = unit
        if let state = activityState { activity.update(state) }
        widgets.publish(snapshot)
    }

    func setKeepScreenOn(_ isOn: Bool) {
        settings.keepScreenOn = isOn
        updateIdleTimer()
    }

    func use(_ device: NearbyDevice) {
        guard device.canUse else { return }
        if settings.probe?.deviceID == device.id { return }
        autoSelect = true
        settings.probe = SavedProbe(
            deviceID: device.id,
            name: device.displayName,
            probeNumber: device.broadcast?.probeNumber ?? 1,
            serviceUUIDs: device.meater != nil ? [MeaterProbe.serviceUUID] : device.serviceUUIDs,
            connects: device.meater != nil || device.isLinked ? true : nil
        )
        probeNumbers = device.probeNumbers
        latest = nil
        history = ReadingHistory()
        alarm.reset()
        if isAlarmActive { stopAlarm() }
        saveCook()
        widgets.publish(snapshot)
        updateScan()
    }

    /// Switches between the probes of a twin unit.
    func setProbeNumber(_ number: Int) {
        guard let probe = settings.probe, probe.probeNumber != number else { return }
        settings.probe?.probeNumber = number
        latest = nil
        history = ReadingHistory()
        alarm.reset()
        if isAlarmActive { stopAlarm() }
        saveCook()
        widgets.publish(snapshot)
    }

    func forgetProbe() {
        if isCooking { endCook() }
        // Otherwise the very next advertisement would undo the user's choice.
        autoSelect = false
        settings.probe = nil
        probeNumbers = []
        latest = nil
        history = ReadingHistory()
        scanner.stop()
        updateScan()
    }

    // MARK: Nearby devices

    func startBrowsing() {
        isBrowsing = true
        devicesByID = [:]
        nearbyDevices = []
        updateScan()
        // Advertisements arrive many times a second, so the list refreshes on a timer instead.
        browsingTask?.cancel()
        browsingTask = Task {
            while !Task.isCancelled {
                // Never by signal strength: it changes constantly, and rows would jump around.
                nearbyDevices = devicesByID.values.sorted {
                    let order = ($0.name ?? "").localizedStandardCompare($1.name ?? "")
                    if order != .orderedSame { return order == .orderedAscending }
                    return ($0.firstSeen, $0.id.uuidString) < ($1.firstSeen, $1.id.uuidString)
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stopBrowsing() {
        isBrowsing = false
        browsingTask?.cancel()
        browsingTask = nil
        updateScan()
    }

    // MARK: Readings

    private func receive(_ advertisement: Advertisement) {
        let device = remember(advertisement)

        if autoSelect, settings.probe == nil, !isBrowsing, device.isLikelyProbe,
           advertisement.meaterReading != nil || device.broadcast?.isPlausible == true {
            use(device)
        }

        guard let probe = settings.probe, probe.deviceID == advertisement.deviceID else { return }
        if let reading = advertisement.meaterReading {
            if device.probeNumbers != probeNumbers { probeNumbers = device.probeNumbers }
            accept(reading)
            return
        }
        // MEATER advertisements identify the device but never contain temperatures.
        if probe.isMeater { return }
        if isInBackground, !advertisement.isLinked { scheduleRescan() }
        if advertisement.isLinked, probe.connects != true { settings.probe?.connects = true }
        if device.probeNumbers != probeNumbers { probeNumbers = device.probeNumbers }

        // The first advertisement can arrive without its services. Save them once they show up.
        if !device.serviceUUIDs.isEmpty, device.serviceUUIDs != probe.serviceUUIDs {
            settings.probe?.serviceUUIDs = device.serviceUUIDs
        }

        guard let broadcast = advertisement.broadcast,
              broadcast.isPlausible,
              broadcast.probeNumber == probe.probeNumber
        else { return }
        accept(ProbeReading(date: advertisement.date, broadcast: broadcast))
    }

    private func remember(_ advertisement: Advertisement) -> NearbyDevice {
        var device = devicesByID[advertisement.deviceID]
            ?? NearbyDevice(latest: advertisement, firstSeen: advertisement.date, name: nil, serviceUUIDs: [], manufacturerRecord: nil)
        device.latest = advertisement
        device.name = advertisement.name ?? device.name
        if advertisement.isLinked { device.isLinked = true }
        if advertisement.meaterReading != nil {
            device.probeNumbers.insert(1)
        } else if let broadcast = advertisement.broadcast, broadcast.isPlausible {
            device.probeNumbers.insert(broadcast.probeNumber)
            if broadcast.probeNumber == device.probeNumbers.min() {
                device.manufacturerRecord = advertisement.manufacturerRecord
            }
        } else if device.probeNumbers.isEmpty {
            device.manufacturerRecord = advertisement.manufacturerRecord ?? device.manufacturerRecord
        }
        if !advertisement.serviceUUIDs.isEmpty {
            device.serviceUUIDs = Set(device.serviceUUIDs + advertisement.serviceUUIDs).sorted()
        }
        devicesByID[advertisement.deviceID] = device
        return device
    }

    private func accept(_ reading: ProbeReading) {
        // The probe can repeat itself several times a second. Once a second is plenty.
        if let latest, reading.date.timeIntervalSince(latest.date) < 1 { return }
        latest = reading
        logReception(reading)

        guard isCooking, let startedAt = settings.cookStartedAt else { return }
        history.append(reading)

        let alarmBefore = alarm
        let shouldSound = alarm.shouldFire(meatCelsius: reading.meatCelsius, unit: unit)
        if shouldSound {
            isAlarmActive = true
            activeSheet = nil
            alerts.soundTargetAlarm(
                title: "Your meat is at \(unit.long(reading.meatCelsius))",
                body: "It reached your \(unit.long(settings.targetCelsius)) target."
            )
        }

        // The alarm's state matters most. For the chart, every 30 seconds is often enough.
        if alarm != alarmBefore || Date().timeIntervalSince(cookSavedAt ?? .distantPast) >= 30 { saveCook() }

        resetWatchdog(force: false)
        if let state = activityState {
            if isInBackground {
                activity.update(state)
            } else {
                activity.start(startedAt: startedAt, state: state)
            }
        }
        widgets.publishReading(isInBackground: isInBackground) { snapshot }
    }

    private func logReception(_ reading: ProbeReading) {
        // In the foreground, one line every 10 seconds is enough to see that it works.
        if !isInBackground, let last = receptionLog.first, !last.wasInBackground,
           reading.date.timeIntervalSince(last.date) < 10 { return }
        receptionLog.insert(
            ReceptionLogEntry(date: reading.date, wasInBackground: isInBackground, meatCelsius: reading.meatCelsius),
            at: 0
        )
        if receptionLog.count > 200 { receptionLog.removeLast() }
    }

    private var activityState: CookActivity.State? {
        guard let latest else { return nil }
        return CookActivity.State(
            meatCelsius: latest.meatCelsius,
            ambientCelsius: latest.ambientCelsius,
            targetCelsius: settings.targetCelsius,
            unit: unit,
            lastReading: latest.date,
            isTargetReached: unit.degrees(fromCelsius: latest.meatCelsius)
                >= unit.degrees(fromCelsius: settings.targetCelsius)
        )
    }

    /// For the widgets. After a relaunch, the saved chart has the last reading.
    private var snapshot: CookSnapshot? {
        guard let startedAt = settings.cookStartedAt else { return nil }
        return CookSnapshot(
            startedAt: startedAt,
            targetCelsius: settings.targetCelsius,
            unit: unit,
            latest: latest ?? history.readings.last,
            history: history.readings
        )
    }

    /// Pushes the "no reading" warning back. Every 20 seconds is often enough.
    private func resetWatchdog(force: Bool) {
        if !force, let scheduled = watchdogScheduledAt, Date().timeIntervalSince(scheduled) < 20 { return }
        watchdogScheduledAt = Date()
        let body = if let latest {
            "The meat was last at \(unit.long(latest.meatCelsius)). Open Meaty to check on it."
        } else {
            "Open Meaty to check on your thermometer."
        }
        alerts.scheduleWatchdog(after: Self.watchdogDelay, body: body)
    }

    /// Asks iOS for the next reading while the app is in the background. See `ProbeScanner.restart()`.
    private func scheduleRescan() {
        guard rescanTask == nil else { return }
        let assertion = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        rescanTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if isInBackground, isCooking, !Task.isCancelled { scanner.restart() }
            if !Task.isCancelled { rescanTask = nil }
            UIApplication.shared.endBackgroundTask(assertion)
        }
    }

    // MARK: Simulator

    #if DEBUG
    /// True when launched with `-demo <state>`, for screenshots.
    private(set) var isDemo = false

    /// Shows one moment of a made-up cook: a chicken that takes 88 minutes to reach 165 °F.
    /// The states are searching, ready, early, midway, almost, done, lost, target and settings.
    private func startDemo(_ name: String) {
        isDemo = true
        isSimulating = true
        bluetoothState = .poweredOn
        settings = Settings()
        settings.unit = .fahrenheit
        settings.targetCelsius = TemperatureUnit.fahrenheit.celsius(fromDegrees: 165)
        alarm = TargetAlarm(targetCelsius: settings.targetCelsius)
        history = ReadingHistory()
        guard name != "searching" else { return }

        settings.probe = SavedProbe(deviceID: UUID(), name: "TP960R", probeNumber: 1, serviceUUIDs: [])
        let now = Date()
        if name == "ready" {
            latest = ProbeReading(date: now, meatCelsius: 4, ambientCelsius: 22, batteryPercent: 92)
        } else {
            let minutes: Double = switch name {
            case "early": 9
            case "almost": 81
            case "done": 88
            default: 47
            }
            // A lost signal is a last reading from four minutes ago.
            let end = name == "lost" ? now.addingTimeInterval(-4 * 60) : now
            let start = end.addingTimeInterval(-minutes * 60)
            settings.cookStartedAt = start
            history = ReadingHistory(spacing: 1)
            for step in 0...Int(minutes * 2) {
                let elapsed = min(Double(step) / 2, minutes)
                history.append(Self.demoReading(minute: elapsed, date: start.addingTimeInterval(elapsed * 60)))
            }
            latest = Self.demoReading(minute: minutes, date: end)
            if name == "done" {
                _ = alarm.shouldFire(meatCelsius: latest?.meatCelsius ?? 0, unit: unit)
                isAlarmActive = true
            }
        }
        switch name {
        case "target": activeSheet = .target
        case "settings": activeSheet = .settings
        default: break
        }
        guard name != "lost" else { return }
        // Keeps the reading fresh, so the screen says Live for as long as it's open.
        simulationTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let latest else { continue }
                self.latest = ProbeReading(
                    date: Date(),
                    meatCelsius: latest.meatCelsius,
                    ambientCelsius: latest.ambientCelsius,
                    batteryPercent: latest.batteryPercent
                )
                if let state = activityState { activity.update(state) }
            }
        }
    }

    private static func demoReading(minute: Double, date: Date) -> ProbeReading {
        let x = min(minute / 88, 1)
        let meat = 40 + 125 * (0.7 * x + 0.3 * (3 * x * x - 2 * x * x * x))
        let warmUp = 1 - exp(-minute / 2.5)
        // The dip is the lid coming off to baste.
        let lidOpen = -70 * exp(-pow((minute - 40) / 1.3, 2))
        let ambient = 72 + 253 * warmUp + 7 * sin(minute / 3.1) * warmUp + lidOpen
        return ProbeReading(
            date: date,
            meatCelsius: (meat - 32) * 5 / 9,
            ambientCelsius: (ambient - 32) * 5 / 9,
            batteryPercent: 92 - minute / 12
        )
    }

    func toggleSimulation() {
        if isSimulating {
            simulationTask?.cancel()
            simulationTask = nil
            isSimulating = false
            if isCooking { endCook() }
            latest = nil
            history = ReadingHistory()
            updateScan()
            return
        }
        isSimulating = true
        latest = nil
        updateScan()
        let start = Date()
        simulationTask = Task {
            while !Task.isCancelled {
                let frame = SimulatedCook.manufacturerRecord(elapsed: Date().timeIntervalSince(start))
                if let broadcast = ProbeBroadcast(manufacturerRecord: frame) {
                    accept(ProbeReading(date: Date(), broadcast: broadcast))
                }
                try? await Task.sleep(for: .seconds(1.1))
            }
        }
    }
    #endif
}
