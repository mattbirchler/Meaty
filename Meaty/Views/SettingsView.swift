import ProbeKit
import SwiftUI

struct SettingsView: View {
    @Environment(CookModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Thermometer") {
                    if let probe = model.settings.probe {
                        LabeledContent("Using", value: probe.name)
                        if model.probeNumbers.count > 1 {
                            Picker("Probe", selection: probeNumber) {
                                ForEach(model.probeNumbers.sorted(), id: \.self) { Text("Probe \($0)").tag($0) }
                            }
                        }
                    }
                    NavigationLink("Nearby Devices") { NearbyDevicesView() }
                    if model.settings.probe != nil {
                        Button("Forget This Thermometer", role: .destructive) { model.forgetProbe() }
                    }
                }
                Section {
                    Picker("Units", selection: unit) {
                        Text("Fahrenheit").tag(TemperatureUnit.fahrenheit)
                        Text("Celsius").tag(TemperatureUnit.celsius)
                    }
                    Toggle("Keep Screen On While Cooking", isOn: keepScreenOn)
                } footer: {
                    Text("With the screen on, readings and alerts are immediate. With it dark, iOS can hold readings back for minutes. If none arrives for 5 minutes, you get a warning.")
                }
                Section {
                    NavigationLink("Reading Log") { ReceptionLogView() }
                    #if DEBUG
                    if !model.isDemo {
                        Button(model.isSimulating ? "Stop Simulated Cook" : "Start Simulated Cook") {
                            model.toggleSimulation()
                            dismiss()
                        }
                    }
                    #endif
                } header: {
                    Text("Troubleshooting")
                } footer: {
                    Text("TempSpike decoding is based on thermopro-ble by J. Nick Koston and contributors, used under the MIT License. MEATER decoding uses the protocol documented by the meaterble community.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
    }

    private var probeNumber: Binding<Int> {
        Binding { model.settings.probe?.probeNumber ?? 1 } set: { model.setProbeNumber($0) }
    }

    private var unit: Binding<TemperatureUnit> {
        Binding { model.unit } set: { model.setUnit($0) }
    }

    private var keepScreenOn: Binding<Bool> {
        Binding { model.settings.keepScreenOn } set: { model.setKeepScreenOn($0) }
    }
}

/// Every reading, with whether the app was open when it came in.
private struct ReceptionLogView: View {
    @Environment(CookModel.self) private var model

    var body: some View {
        List(model.receptionLog) { entry in
            LabeledContent {
                Text(model.unit.long(entry.meatCelsius)).monospacedDigit()
            } label: {
                Text(entry.date, format: .dateTime.hour().minute().second())
                Text(entry.wasInBackground ? "In the background" : "App open")
            }
        }
        .overlay {
            if model.receptionLog.isEmpty {
                ContentUnavailableView("No Readings Yet", systemImage: "list.bullet")
            }
        }
        .navigationTitle("Reading Log")
    }
}
