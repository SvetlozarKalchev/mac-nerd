import Foundation
import Observation
import ServiceManagement

@MainActor
@Observable
final class AppSettings {
    private let defaults = UserDefaults.standard

    var showCPU: Bool { didSet { save("showCPU", showCPU) } }
    var showMemory: Bool { didSet { save("showMemory", showMemory) } }
    var showNetwork: Bool { didSet { save("showNetwork", showNetwork) } }
    /// Only takes effect on Macs with a battery.
    var showBattery: Bool { didSet { save("showBattery", showBattery) } }
    /// Seconds between menu bar samples.
    var updateInterval: Double { didSet { save("updateInterval", updateInterval) } }
    /// Off by default: looking up the public IP contacts an external service (api.ipify.org).
    var autoFetchPublicIP: Bool { didSet { save("autoFetchPublicIP", autoFetchPublicIP) } }
    /// Merge helper processes into their app (Chrome helpers → "Google Chrome").
    var groupProcessesByApp: Bool { didSet { save("groupProcessesByApp", groupProcessesByApp) } }
    /// Per-process network list in the network panel (samples `nettop` while the panel is open).
    var showNetworkProcesses: Bool { didSet { save("showNetworkProcesses", showNetworkProcesses) } }
    /// Allow plain Option-drag (in addition to ⌘-drag) to move widgets in the menu bar.
    var optionDragToMove: Bool { didSet { save("optionDragToMove", optionDragToMove) } }

    private(set) var launchAtLogin: Bool = false
    private(set) var launchAtLoginMessage: String?

    @ObservationIgnored var onChange: (() -> Void)?

    static let intervals: [Double] = [0.5, 1, 2, 3, 5]

    init() {
        defaults.register(defaults: [
            "showCPU": true, "showMemory": true, "showNetwork": true, "showBattery": true,
            "updateInterval": 1.0, "autoFetchPublicIP": false,
            "groupProcessesByApp": true, "showNetworkProcesses": true,
            "optionDragToMove": true,
        ])
        showCPU = defaults.bool(forKey: "showCPU")
        showMemory = defaults.bool(forKey: "showMemory")
        showNetwork = defaults.bool(forKey: "showNetwork")
        showBattery = defaults.bool(forKey: "showBattery")
        updateInterval = defaults.double(forKey: "updateInterval")
        autoFetchPublicIP = defaults.bool(forKey: "autoFetchPublicIP")
        groupProcessesByApp = defaults.bool(forKey: "groupProcessesByApp")
        showNetworkProcesses = defaults.bool(forKey: "showNetworkProcesses")
        optionDragToMove = defaults.bool(forKey: "optionDragToMove")
        refreshLaunchAtLogin()
    }

    private func save(_ key: String, _ value: Any) {
        defaults.set(value, forKey: key)
        onChange?()
    }

    func isVisible(_ kind: WidgetKind) -> Bool {
        switch kind {
        case .cpu: showCPU
        case .memory: showMemory
        case .network: showNetwork
        case .battery: showBattery
        }
    }

    func setVisible(_ kind: WidgetKind, _ visible: Bool) {
        switch kind {
        case .cpu: showCPU = visible
        case .memory: showMemory = visible
        case .network: showNetwork = visible
        case .battery: showBattery = visible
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
