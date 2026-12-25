import Foundation
import Observation
import ServiceManagement

@MainActor
@Observable
final class AppSettings {
    private let defaults = UserDefaults.standard

    var showCPU: Bool { didSet { save("showCPU", showCPU) } }
    /// Only takes effect if a GPU driver publishes statistics.
    var showGPU: Bool { didSet { save("showGPU", showGPU) } }
    /// Percentage next to the bar in the GPU widget; off = label and bar only (narrower).
    var showGPUPercent: Bool { didSet { save("showGPUPercent", showGPUPercent) } }
    var showMemory: Bool { didSet { save("showMemory", showMemory) } }
    var showNetwork: Bool { didSet { save("showNetwork", showNetwork) } }
    /// Only takes effect on Macs with a battery.
    var showBattery: Bool { didSet { save("showBattery", showBattery) } }
    /// Day and time, with the calendar panel.
    var showCalendar: Bool { didSet { save("showCalendar", showCalendar) } }
    /// Seconds between menu bar samples.
    var updateInterval: Double { didSet { save("updateInterval", updateInterval) } }
    /// Off by default: looking up the public IP contacts an external service (api.ipify.org).
    var autoFetchPublicIP: Bool { didSet { save("autoFetchPublicIP", autoFetchPublicIP) } }
    /// Merge helper processes into their app (Chrome helpers → "Google Chrome").
    var groupProcessesByApp: Bool { didSet { save("groupProcessesByApp", groupProcessesByApp) } }
    /// Per-process network list in the network panel (samples `nettop` while the panel is open).
    var showNetworkProcesses: Bool { didSet { save("showNetworkProcesses", showNetworkProcesses) } }

    private(set) var launchAtLogin: Bool = false
    private(set) var launchAtLoginMessage: String?

    @ObservationIgnored var onChange: (() -> Void)?

    static let intervals: [Double] = [0.5, 1, 2, 3, 5]

    init() {
        defaults.register(defaults: [
            "showCPU": true, "showGPU": true, "showGPUPercent": true, "showMemory": true, "showNetwork": true, "showBattery": true, "showCalendar": true,
            "updateInterval": 1.0, "autoFetchPublicIP": false,
            "groupProcessesByApp": true, "showNetworkProcesses": true,
        ])
        showCPU = defaults.bool(forKey: "showCPU")
        showGPU = defaults.bool(forKey: "showGPU")
        showGPUPercent = defaults.bool(forKey: "showGPUPercent")
        showMemory = defaults.bool(forKey: "showMemory")
        showNetwork = defaults.bool(forKey: "showNetwork")
        showBattery = defaults.bool(forKey: "showBattery")
        showCalendar = defaults.bool(forKey: "showCalendar")
        updateInterval = defaults.double(forKey: "updateInterval")
        autoFetchPublicIP = defaults.bool(forKey: "autoFetchPublicIP")
        groupProcessesByApp = defaults.bool(forKey: "groupProcessesByApp")
        showNetworkProcesses = defaults.bool(forKey: "showNetworkProcesses")
        refreshLaunchAtLogin()
    }

    private func save(_ key: String, _ value: Any) {
        defaults.set(value, forKey: key)
        onChange?()
    }

    func isVisible(_ kind: WidgetKind) -> Bool {
        switch kind {
        case .cpu: showCPU
        case .gpu: showGPU
        case .memory: showMemory
        case .network: showNetwork
        case .battery: showBattery
        case .calendar: showCalendar
        }
    }

    func setVisible(_ kind: WidgetKind, _ visible: Bool) {
        switch kind {
        case .cpu: showCPU = visible
        case .gpu: showGPU = visible
        case .memory: showMemory = visible
        case .network: showNetwork = visible
        case .battery: showBattery = visible
        case .calendar: showCalendar = visible
        }
    }

    // MARK: Launch at login (SMAppService)

    func refreshLaunchAtLogin() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        switch status {
        case .requiresApproval:
            launchAtLoginMessage = "Approve mac-stats in System Settings › General › Login Items."
        case .notFound where Bundle.main.bundleURL.pathExtension != "app":
            launchAtLoginMessage = "Only available when running the bundled mac-stats.app."
        default:
            launchAtLoginMessage = nil
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLaunchAtLogin()
        } catch {
            refreshLaunchAtLogin()
            launchAtLoginMessage = error.localizedDescription
        }
    }
}
