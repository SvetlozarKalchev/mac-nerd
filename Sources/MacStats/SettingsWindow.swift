import AppKit
import MacStatsCore
import SwiftUI

struct SettingsView: View {
    @Bindable var settings: AppSettings
    var hasGPU: Bool
    private let hasBattery = BatteryReader.hasBattery

    var body: some View {
        Form {
            Section("Menu Bar") {
                Toggle("CPU", isOn: $settings.showCPU)
                Toggle("GPU", isOn: hasGPU ? $settings.showGPU : .constant(false))
                    .disabled(!hasGPU)
                Toggle("Show GPU percentage", isOn: $settings.showGPUPercent)
                    .disabled(!hasGPU || !settings.showGPU)
                Toggle("Memory", isOn: $settings.showMemory)
                Toggle("Network", isOn: $settings.showNetwork)
                Toggle("Battery", isOn: hasBattery ? $settings.showBattery : .constant(false))
                    .disabled(!hasBattery)
                if !hasBattery {
                    Text("This Mac has no battery.").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Clock and calendar", isOn: $settings.showCalendar)
                Picker("Update every", selection: $settings.updateInterval) {
                    ForEach(AppSettings.intervals, id: \.self) { value in
                        Text(value < 1 ? "0.5 seconds" : "\(Int(value)) second\(value == 1 ? "" : "s")").tag(value)
                    }
                }
            }
            Section("Panels") {
                Toggle("Group helper processes by app", isOn: $settings.groupProcessesByApp)
                Toggle("Show network traffic per process", isOn: $settings.showNetworkProcesses)
                Text("Per-process traffic runs /usr/bin/nettop every 2 seconds, only while the network panel is open.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Privacy") {
                Toggle("Look up public IP automatically", isOn: $settings.autoFetchPublicIP)
                Text("When on, the network panel asks api.ipify.org for your public IP (at most every 5 minutes, only while the panel is open). When off, nothing is sent unless you click “Look up”.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("General") {
                Toggle("Launch at login", isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { settings.setLaunchAtLogin($0) }))
                if let message = settings.launchAtLoginMessage {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { settings.refreshLaunchAtLogin() }
    }
}

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let settings: AppSettings

    private let hasGPU: Bool

    init(settings: AppSettings, hasGPU: Bool) {
        self.settings = settings
        self.hasGPU = hasGPU
    }

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(settings: settings, hasGPU: hasGPU))
            hosting.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = "mac-stats Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
