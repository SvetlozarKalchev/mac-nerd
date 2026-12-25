import Foundation

/// Decides which app a process is shown under (when "Group helper processes by app" is on).
///
/// Rule (e.g. Chrome with all helpers, Claude including the
/// Claude Code sessions it started, but separate rows for stand-alone Python processes):
/// 1. A process inside a user-facing `.app` bundle belongs to that app
///    (helpers, renderers, bundled tools).
/// 2. Then the parent chain is followed: if the process was started by a process that belongs
///    to another app, it belongs to that (topmost) app instead. The walk stops at launchd
///    (apps launched normally, daemons, orphans), at shells / terminal multiplexers and at
///    terminal apps — so anything run from a terminal (including one inside an editor) keeps
///    its own row.
/// Processes without an app after this stay one row per process.
public enum ProcessGrouping {
    public struct Node: Sendable, Equatable {
        public var ppid: pid_t
        public var bundle: String?
        public var executableName: String
        public init(ppid: pid_t, bundle: String?, executableName: String) {
            self.ppid = ppid; self.bundle = bundle; self.executableName = executableName
        }
    }

    /// Executables that end attribution: work started from them is the user's, not the app's.
    static let shells: Set<String> = [
        "sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "nu", "xonsh", "elvish",
        "login", "sudo", "su", "tmux", "screen", "sshd", "mosh-server", "zellij",
    ]

    /// Terminal apps: their own processes group as usual, but nothing started inside them is
    /// attributed to them.
    static let terminalBundleNames: Set<String> = [
        "terminal", "iterm", "iterm2", "ghostty", "wezterm", "alacritty", "kitty", "warp", "hyper", "tabby", "rio",
    ]

    static func isShell(_ name: String) -> Bool {
        var n = name.lowercased()
        if n.hasPrefix("-") { n.removeFirst() } // login shells show as "-zsh"
        return shells.contains(n)
    }

    static func isTerminalApp(_ bundle: String) -> Bool {
        let name = ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        return terminalBundleNames.contains(name)
    }

    /// pid → owning app bundle path (nil = no app, show the process on its own).
    public static func owningApps(_ nodes: [pid_t: Node]) -> [pid_t: String?] {
        var result: [pid_t: String?] = [:]
        result.reserveCapacity(nodes.count)
        for pid in nodes.keys {
            result[pid] = owner(of: pid, in: nodes)
        }
        return result
    }

    static func owner(of pid: pid_t, in nodes: [pid_t: Node]) -> String? {
        guard let start = nodes[pid] else { return nil }
        var owner = start.bundle
        var current = start
        var seen: Set<pid_t> = [pid]
        while current.ppid > 1, seen.count < 64, seen.insert(current.ppid).inserted, let parent = nodes[current.ppid] {
            if isShell(parent.executableName) { break }
            if let bundle = parent.bundle {
                if isTerminalApp(bundle) { break }
                owner = bundle
            }
            current = parent
        }
        return owner
    }
}
