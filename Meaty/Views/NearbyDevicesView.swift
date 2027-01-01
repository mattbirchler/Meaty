import ProbeKit
import SwiftUI
import UIKit

/// Every Bluetooth device in range, with its raw data. This is how to find a thermometer that
/// the app doesn't recognize by itself.
struct NearbyDevicesView: View {
    @Environment(CookModel.self) private var model
    @State private var searchText = ""
    /// Held here rather than in a row, so a refresh of the list can't close the sheet.
    @State private var selected: NearbyDevice?

    var body: some View {
        List {
            Section {
                ForEach(likely) { row(for: $0) }
                if likely.isEmpty {
                    Text("Take the probe out of its charger and move closer. Close the MEATER or TempPro app if it’s open.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Thermometers")
            }
            Section {
                ForEach(named) { row(for: $0) }
            } header: {
                Text("Other named devices")
            }
            Section {
                ForEach(unnamed) { row(for: $0) }
            } header: {
                Text("Unnamed devices")
            } footer: {
                Text("Hold your iPhone near the probe or charger. A signal closer to zero is stronger.")
            }
        }
        .searchable(text: $searchText, prompt: "Device name")
        .autocorrectionDisabled()
        .navigationTitle("Nearby Devices")
        .onAppear { model.startBrowsing() }
        .onDisappear { model.stopBrowsing() }
        .sheet(item: $selected) { device in
            DeviceDetails(device: model.nearbyDevices.first { $0.id == device.id } ?? device)
        }
    }

    private func row(for device: NearbyDevice) -> some View {
        DeviceRow(device: device) { selected = device }
    }

    private var matches: [NearbyDevice] {
        guard !searchText.isEmpty else { return model.nearbyDevices }
        return model.nearbyDevices.filter { $0.displayName.localizedCaseInsensitiveContains(searchText) }
    }

    private var likely: [NearbyDevice] { matches.filter(\.isLikelyProbe) }
    private var named: [NearbyDevice] { matches.filter { !$0.isLikelyProbe && $0.name != nil } }
    private var unnamed: [NearbyDevice] { matches.filter { !$0.isLikelyProbe && $0.name == nil } }
}

private struct DeviceRow: View {
    @Environment(CookModel.self) private var model
    let device: NearbyDevice
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            LabeledContent {
                Text(device.signalText).monospacedDigit()
            } label: {
                Text(device.displayName)
                if let summary = device.summary(in: model.unit) { Text(summary) }
            }
        }
        .tint(.primary)
    }
}

private struct DeviceDetails: View {
    @Environment(CookModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let device: NearbyDevice

    var body: some View {
        NavigationStack {
            Form {
                Section(device.meater == nil ? "TempSpike" : "MEATER") {
                    if let reading = device.reading {
                        LabeledContent("Meat", value: model.unit.long(reading.meatCelsius))
                        LabeledContent("Ambient", value: model.unit.long(reading.ambientCelsius))
                        if let battery = reading.batteryPercent {
                            LabeledContent("Battery", value: "\(Int(battery.rounded()))%")
                        }
                        if let broadcast = device.broadcast {
                            LabeledContent("Probe number", value: "\(broadcast.probeNumber)")
                        }
                    } else if device.meater != nil {
                        if model.settings.probe?.deviceID == device.id {
                            Text("Waiting for a temperature. Close the MEATER app and keep the probe near its charger.")
                        } else {
                            Text("Close the MEATER app, then tap “Use This Device” to connect and read temperatures.")
                        }
                    } else {
                        Text("This data isn't in a format the app knows.")
                    }
                }
                Section("Bluetooth") {
                    LabeledContent("Signal", value: device.signalText)
                    LabeledContent("Services", value: device.serviceText)
                    LabeledContent("Manufacturer data", value: device.recordText)
                    if let frame = device.latest.meaterFrame {
                        LabeledContent("Temperature data", value: frame.hexString)
                    }
                }
                .monospaced()
                Section {
                    Button("Use This Device") {
                        model.use(device)
                        dismiss()
                    }
                    .disabled(!device.canUse || model.settings.probe?.deviceID == device.id)
                    Button("Copy Details") { UIPasteboard.general.string = device.report }
                }
            }
            .navigationTitle(device.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
    }
}

extension NearbyDevice {
    fileprivate func summary(in unit: TemperatureUnit) -> String? {
        if let reading {
            return "Meat \(unit.long(reading.meatCelsius)), ambient \(unit.long(reading.ambientCelsius))"
        }
        switch meater {
        case .plus: return "Plus charger · Extended range"
        case .probe: return "Connect directly to the probe"
        case .possible: return "Possible MEATER device"
        case nil: return nil
        }
    }

    fileprivate var signalText: String {
        if latest.isLinked {
            return SignalFreshness(lastReading: latest.date, now: Date()) == .live ? "Connected" : "Last reading"
        }
        return "\(latest.rssi) dBm"
    }

    fileprivate var serviceText: String {
        serviceUUIDs.isEmpty ? "None" : serviceUUIDs.joined(separator: "\n")
    }

    fileprivate var recordText: String {
        manufacturerRecord.map { "\($0.hexString)\n(\($0.count) bytes)" } ?? "None"
    }

    fileprivate var report: String {
        """
        Name: \(name ?? "none")
        Signal: \(signalText)
        Services: \(serviceUUIDs.isEmpty ? "none" : serviceUUIDs.joined(separator: ", "))
        Manufacturer data: \(manufacturerRecord?.hexString ?? "none")
        Temperature data: \(latest.meaterFrame?.hexString ?? "none")
        """
    }
}
