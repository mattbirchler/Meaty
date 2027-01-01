import CoreBluetooth
import ProbeKit
import SwiftUI
import UIKit

/// The main screen: how hot is the meat, and how far is it from done?
struct CookView: View {
    @Environment(CookModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Group {
                if let reading = model.latest {
                    ReadingView(reading: reading)
                } else {
                    SearchingView()
                }
            }
            .background { Theme.background.ignoresSafeArea() }
            // Also without a reading, so a cook can always be ended.
            .safeAreaInset(edge: .bottom) {
                if model.latest != nil || model.isCooking { CookButton().padding() }
            }
            .navigationTitle("Meaty")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { model.activeSheet = .settings }
                }
            }
        }
        .sheet(item: $model.activeSheet) { sheet in
            switch sheet {
            case .target: TargetSheet(degrees: model.unit.degrees(fromCelsius: model.settings.targetCelsius))
            case .settings: SettingsView()
            }
        }
    }
}

private struct ReadingView: View {
    @Environment(CookModel.self) private var model
    let reading: ProbeReading

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                if model.isAlarmActive { AlarmBanner() }
                WarningsView()
                // Re-evaluates every second, so a lost signal shows even though nothing arrives.
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    VStack(spacing: 24) {
                        TemperatureDial(reading: reading, freshness: SignalFreshness(lastReading: reading.date, now: timeline.date))
                        SignalRow(reading: reading, now: timeline.date)
                    }
                }
                TargetRow()
                if model.isCooking, model.history.readings.count > 1 {
                    HistoryChart(
                        readings: model.history.readings,
                        targetCelsius: model.settings.targetCelsius,
                        unit: model.unit
                    )
                }
            }
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .padding()
        }
        #if DEBUG
        // `-demoChart YES` opens on the chart, for screenshots.
        .defaultScrollAnchor(UserDefaults.standard.bool(forKey: "demoChart") ? .bottom : .top)
        #endif
    }
}

private struct SearchingView: View {
    @Environment(CookModel.self) private var model

    var body: some View {
        switch model.bluetoothState {
        case .poweredOff:
            ContentUnavailableView(
                "Bluetooth Is Off",
                systemImage: "antenna.radiowaves.left.and.right.slash",
                description: Text("Turn on Bluetooth to read your thermometer.")
            )
        case .unauthorized:
            ContentUnavailableView {
                Label("Bluetooth Access Needed", systemImage: "hand.raised")
            } description: {
                Text("Meaty reads your thermometer over Bluetooth. Allow it in Settings.")
            } actions: {
                OpenSettingsButton()
            }
        case .unsupported:
            ContentUnavailableView(
                "No Bluetooth Here",
                systemImage: "iphone.slash",
                description: Text("The Simulator can't use Bluetooth. Turn on the simulated cook in Settings, or run the app on an iPhone.")
            )
        default:
            ContentUnavailableView {
                if !model.autoSelect {
                    Label("Choose a Thermometer", systemImage: "dot.radiowaves.left.and.right")
                } else if let probe = model.settings.probe, probe.isMeater {
                    Label("Looking for \(probe.name)", systemImage: "dot.radiowaves.left.and.right")
                } else {
                    Label("Looking for Your Thermometer", systemImage: "dot.radiowaves.left.and.right")
                }
            } description: {
                if !model.autoSelect {
                    Text("Select your thermometer in Settings under Nearby Devices.")
                } else if model.settings.probe?.isMeater == true {
                    Text("Remove the probe from its charger and close the MEATER app. Keep the charger near the probe while it reconnects.")
                } else {
                    Text("Take the probe out of its charger and keep it near your iPhone. For MEATER or MEATER Plus, close the MEATER app first.")
                }
            } actions: {
                Button("Pick It Myself") { model.activeSheet = .settings }
            }
        }
    }
}

private struct AlarmBanner: View {
    @Environment(CookModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            Label("Target reached", systemImage: "bell.and.waves.left.and.right.fill")
                .font(.title2.bold())
            Button {
                model.stopAlarm()
            } label: {
                Text("Stop Alarm")
                    .font(.headline)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(.white)
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity)
        .background { RoundedRectangle(cornerRadius: 24).fill(.red) }
    }
}

/// Anything that would keep an alert from reaching you.
private struct WarningsView: View {
    @Environment(CookModel.self) private var model

    var body: some View {
        if model.bluetoothState == .poweredOff || model.bluetoothState == .unauthorized {
            WarningRow(text: "Bluetooth is off, so this temperature is out of date.")
        }
        if model.isCooking, model.isNotificationPermissionDenied {
            WarningRow(text: "Notifications are off, so alerts only work with the app open.")
        }
        if model.isCooking, !CookActivity.isEnabled {
            WarningRow(text: "Live Activities are off, so readings will be slow when you leave the app.")
        }
    }
}

private struct WarningRow: View {
    let text: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
            OpenSettingsButton()
        }
        .font(.subheadline)
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { RoundedRectangle(cornerRadius: 16).fill(Theme.card) }
    }
}

struct OpenSettingsButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Open iPhone Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
    }
}

private struct SignalRow: View {
    @Environment(CookModel.self) private var model
    let reading: ProbeReading
    let now: Date

    var body: some View {
        HStack {
            Label("\(model.unit.long(reading.ambientCelsius)) ambient", systemImage: "flame")
            Spacer()
            Label(age, systemImage: "dot.radiowaves.left.and.right")
                .foregroundStyle(freshness == .live ? Color.secondary : Color.orange)
            if let battery = reading.batteryPercent {
                Spacer()
                Label("\(Int(battery.rounded()))%", systemImage: batterySymbol(battery))
                    .foregroundStyle(battery < 20 ? Color.orange : Color.secondary)
                    .accessibilityLabel("Probe battery \(Int(battery.rounded())) percent")
            }
        }
        .font(.subheadline)
        .monospacedDigit()
    }

    private var freshness: SignalFreshness {
        SignalFreshness(lastReading: reading.date, now: now)
    }

    private var age: String {
        let seconds = max(0, Int(now.timeIntervalSince(reading.date)))
        if freshness == .live { return "Live" }
        return seconds < 120 ? "\(seconds) sec ago" : "\(seconds / 60) min ago"
    }

    private func batterySymbol(_ percent: Double) -> String {
        switch percent {
        case ..<20: "battery.0percent"
        case ..<40: "battery.25percent"
        case ..<65: "battery.50percent"
        case ..<90: "battery.75percent"
        default: "battery.100percent"
        }
    }
}

private struct TargetRow: View {
    @Environment(CookModel.self) private var model

    var body: some View {
        Button {
            model.activeSheet = .target
        } label: {
            HStack {
                Label("Target", systemImage: "target")
                Spacer()
                Text(model.unit.long(model.settings.targetCelsius))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding()
            .contentShape(.rect)
            .background { RoundedRectangle(cornerRadius: 16).fill(Theme.card) }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Changes the target temperature")
    }
}

private struct CookButton: View {
    @Environment(CookModel.self) private var model
    @State private var isConfirmingEnd = false

    var body: some View {
        if model.isCooking {
            Button {
                isConfirmingEnd = true
            } label: {
                Text("End Cook").font(.headline).frame(maxWidth: 560)
            }
            .buttonStyle(.glass)
            .controlSize(.extraLarge)
            .confirmationDialog("End this cook?", isPresented: $isConfirmingEnd, titleVisibility: .visible) {
                Button("End Cook", role: .destructive) { model.endCook() }
            } message: {
                Text("Alerts stop, and the chart is cleared next time you start.")
            }
        } else {
            Button {
                model.startCook()
            } label: {
                Text("Start Cook").font(.headline).frame(maxWidth: 560)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.extraLarge)
        }
    }
}
