# mac-stats

A small, native macOS menu bar system monitor: CPU, memory and network at a glance, with a rich
dark panel for each when you click it. Swift 6 + AppKit + SwiftUI, public APIs only, no
dependencies.

## Build and run

Requirements: macOS 14+ (developed on macOS 26), Xcode / Swift 6 toolchain.

```sh
scripts/build-app.sh          # release build -> build/mac-stats.app (ad-hoc signed)
scripts/build-app.sh --run    # build, quit a running mac-stats, launch the new one
open build/mac-stats.app      # launch
```

The app is an agent (`LSUIElement`): no Dock icon, it lives only in the menu bar. Quit it from the
power button at the bottom of any panel. Launching it again while it runs opens Settings.

Other useful commands:

```sh
swift build                               # debug build
swift test                                # unit + sampler sanity tests
.build/debug/MacStats --dump 3            # print 3 s of sampled values (compare with top / vm_stat / netstat -ib)
.build/debug/MacStats --snapshot DIR      # render widgets (light + dark) and panels to PNGs, then quit
.build/debug/MacStats --open-panel cpu    # open a panel on launch and log its frame
.build/debug/MacStats --drag-selftest option -250   # exercise the ⌥-drag mover (see below)
MACSTATS_DEBUG=1 …                        # log ⌥-drag tracking / re-positioning
```

## What it shows

Menu bar (each is its own status item, ~22 pt tall, drawn with the menu bar's light/dark appearance):

| Widget  | Content |
|---------|---------|
| CPU     | vertical "CPU" label + one bar per logical core (user stacked under system, lightly smoothed), grouped by perf level (highest first, e.g. 6 Super │ 12 Performance) from `hw.perflevelN` + the IODeviceTree `cpus` cluster types; bar width adapts to the core count (0.5 pt steps, 2–8 pt) |
| Memory  | vertical "MEM" label + vertical usage bar (tinted by memory pressure) + `U:` used / `F:` free |
| Network | ↑/↓ arrows (light up when active) + upload / download rate, auto-scaled (KB/s, MB/s, GB/s) |
| Battery | battery glyph filled to the charge level (green on AC when charging/charged, orange ≤ 20 %, red ≤ 10 % on battery), bolt while charging, + percentage. Only on Macs with a battery |

Panels (click a widget; click it again, click elsewhere or press Esc to close):

- **CPU** – smooth user/system area chart (90 s), per-core bars, User / System / Idle %, chip and
  P/E core layout, top 8 processes by CPU (with app icons), load average chart with peak and
  1/5/15-minute values, uptime.
- **Memory** – pressure bar and %, App Memory / Wired / Compressed / Cached Files, stacked
  breakdown (wired / active / inactive / compressed / free) with legend, used of total, top 8
  processes by memory, swap usage bar ("x GB of y GB"), page-ins / page-outs per second.
- **Network** – public IP (only on demand, see Privacy), active interface (Wi-Fi / Ethernet…) with
  local IP, mirrored upload/download chart with peaks, current rates, other interfaces with
  connected state, top processes by traffic (via `nettop`).
- **Battery** – state (Charged / Charging / Not Charging / On Battery) with %, charge bar, time
  remaining or time to full (when macOS has an estimate), power source and adapter, charge /
  discharge power, Maximum Capacity (health), cycles, condition, temperature, capacity in mAh,
  and apps using significant energy.
- Footer: Activity Monitor, Network settings (Battery settings in the battery panel), mac-stats Settings, Quit.

Settings: show/hide each widget (the Battery toggle is disabled on Macs without a battery), update interval (0.5–5 s), ⌥-drag on/off, group helper processes
by app, per-process network traffic on/off, automatic public IP lookup (off by default), launch at
login (`SMAppService`; works for the bundled app).

## Moving widgets

- **⌘-drag** – the system gesture. Each widget has an `autosaveName`, so macOS remembers where you put it.
- **⌥-drag** – mac-stats' own mover. While you drag, a ghost of the widget follows the pointer; on
  release mac-stats re-creates the item at the drop point. A plain ⌥-click acts as a normal click.

Why ⌥-drag is not simply "⌘-drag with another key": on macOS 26 the menu bar items are hosted by
Control Center, and AppKit's in-process drag (`-[NSStatusItem _dragStatusItemWithOffset:]`) is an
empty stub, so rewriting ⌥ into ⌘ on the app's own events does nothing (checked with
`--drag-selftest command`). mac-stats therefore re-creates the item with a new "preferred
position" value (the per-`autosaveName` value AppKit persists for ⌘-drags), refining it with a
short search because those values only define an order relative to other apps' items.

Limitations: items that never had a position saved are always kept leftmost by the system, so
the spots just left of them cannot be reached by ⌥-drag (⌘-drag can). The search makes an empty
slot jump briefly (up to about a second) before the widget appears in its new place.

## Data sources (public APIs)

| Data | Source |
|------|--------|
| CPU load, per core | `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` tick deltas |
| Memory categories, page-ins/outs | `host_statistics64(HOST_VM_INFO64)`, `hw.memsize` |
| Memory pressure | `kern.memorystatus_level` (pressure = 100 − level) |
| Swap | `vm.swapusage` |
| Load average, uptime | `getloadavg`, `kern.boottime` |
| Interface byte counters | `sysctl(NET_RT_IFLIST2)` (`if_data64`) |
| Interfaces, IPs, primary | `getifaddrs`, SystemConfiguration (`SCNetworkInterfaceCopyAll`, `State:/Network/Global/IPv4`) |
| Per-process CPU / memory | `proc_listallpids` + `proc_pid_rusage` (CPU % from time deltas, memory = physical footprint) |
| Process grouping (CPU / memory lists) | (1) a process whose executable lives inside a user-facing `.app` bundle belongs to that app (helpers, renderers, bundled tools); (2) then its parent chain is followed (`proc_pidinfo` short BSD info) and, if it was started by a process belonging to another app, it belongs to that topmost app — e.g. Claude Code sessions (`~/Library/Application Support/Claude/claude-code/…/claude.app`, CFBundleName "Claude Code") started by the Claude app count as **Claude**. The walk stops at launchd (normally launched apps, daemons, orphans), at shells / tmux / sshd and at terminal apps, so anything run from a terminal (also an editor's integrated terminal) keeps its own row. Processes without an app stay one row per process — e.g. stand-alone Python processes. Rows are not merged by name: two different bundles with the same name stay separate. App name from `CFBundleDisplayName` → `CFBundleName`, plus the app icon. Executable path from `proc_pidpath`, falling back to the launch path (`KERN_PROCARGS2`) when the image was replaced by an update or runs from a copy (Chrome's main process runs from a code-sign clone) |
| Other users' processes (WindowServer, root daemons) | `proc_pid_rusage` is refused for them without root. CPU: `/bin/ps` (decaying %CPU) at most every 6 s. Memory: their physical footprint from the setuid `/usr/bin/top -l 1 -stats pid,mem` (same value as `ri_phys_footprint`), run in the background at most once a minute and only while the memory panel is open (~1.3 s CPU per run); until the first result, resident size from `ps` is shown |
| Per-process network | one cumulative `/usr/bin/nettop -P -L 1` snapshot every 2 s (≈10 ms each), rates computed from the difference to the previous snapshot; only while the network panel is open. (nettop's own delta mode `-L 2 -s 1 -d` costs ≈1.3 s CPU per call.) |
| Icons | `NSWorkspace.icon(forFile:)` for the app bundle |
| Battery state, %, times | IOKit power sources (`IOPSCopyPowerSourcesInfo` / `IOPSGetPowerSourceDescription`), updated instantly via `IOPSNotificationCreateRunLoopSource` (plus a 30 s safety poll) |
| Cycles, capacities, temperature, voltage/current | `AppleSmartBattery` IORegistry entry (read only while the battery panel is open) |
| Adapter | `IOPSCopyExternalPowerAdapterDetails` (Watts, Name) |
| Apps using significant energy | per-process `ri_energy_nj` from `proc_pid_rusage(RUSAGE_INFO_V6)`, delta over the sample interval = approximate watts; apps (helpers grouped) ≥ 0.1 W are listed. Only sampled while the panel is open. This is an approximation, not Activity Monitor's "Energy Impact" score, and it cannot see other users' processes |

Definitions (all memory figures in GiB, 1 GB = 1024³ bytes; pages
from `host_statistics64` × the kernel page size, 16 KB on Apple silicon):

- **U:** (menu bar) / **Used** = Active + Wired + Compressed (pages occupied by the compressor).
- **F:** / **Free** = free + inactive + speculative + throttled pages (`free_count` includes the
  speculative pages, so they are split out exactly like `vm_stat` does).
- The breakdown bar (Wired / Active / Compressed / Free) therefore adds up to the sum of all page
  buckets (about 47 GB on a 48 GB Mac), not to `hw.memsize`.
- Pressure section uses Activity Monitor's definitions: **App Memory** = internal − purgeable
  pages, **Cached Files** = external + purgeable pages, **Pressure** = 100 − `kern.memorystatus_level`
  (the "free percentage" printed by `memory_pressure`).
- **CPU %** = tick deltas from `host_processor_info` between two samples, summed over all cores
  (0–100 % of the whole machine; nice counts as user), matching `top`'s "CPU usage" line.
  Per-process % is relative to one core (100 % = one core busy), like Activity Monitor.

Network totals count physical interfaces (`en*`, cellular); tunnels/bridges are skipped to avoid
double counting.

Battery definitions: **Maximum Capacity** = `NominalChargeCapacity` / `DesignCapacity` (matches
System Settings and `system_profiler SPPowerDataType`; `AppleRawMaxCapacity` is shown as raw data
only in `--dump`). **Condition** comes from IOPS `BatteryHealthCondition` (empty = Normal) and the
registry's `PermanentFailureStatus`; the IOPS `BatteryHealth` string is ignored when the condition
key exists, because on Apple silicon it can read "Check Battery" for a healthy battery.
Temperature is the registry `Temperature` (hundredths of °C). macOS's own battery icon is left
alone; hide it in System Settings › Control Center if you prefer mac-stats' widget.

Overhead (measured on an M5 Pro, 1 s interval, ~1.3 % of one core idle):
- Ticks are aligned to wall-clock multiples of the interval with 10 % timer tolerance.
- Each widget redraws only when what it shows changes (formatted text, bar heights in whole
  device pixels, colour/state); accessibility values are updated only on change. Note that on
  macOS 26 every redraw is rendered several times by the system for the menu bar replicas
  (one per display), so the update interval is the main lever for idle cost (2 s ≈ half).
- Static vertical labels are pre-rendered bitmaps; text sizes are cached.
- Per tick only the interface byte counters are read; addresses / interface list are refreshed
  while the network panel is open, otherwise every 30 s.
- Process lists, `ps` and `nettop` run only while a panel that shows them is open, and the panel
  window and its SwiftUI view tree are released when it closes (≈90 MB of chart graphics memory).

## Privacy

mac-stats makes no network requests unless you ask for your public IP: either click **Look up**
in the network panel, or enable "Look up public IP automatically" (off by default). It then sends a
plain HTTPS GET to `https://api.ipify.org` (ephemeral session: no cookies, no cache, no
identifying data) at most every 5 minutes while the network panel is open.

## Layout

```
Package.swift
Sources/MacStatsCore/     samplers + formatting (no UI): CPU, Memory, Network, Process, NetTop
Sources/MacStats/         app: AppDelegate, SystemMonitor, status item widgets, panels, settings,
                          ⌥-drag mover, debug modes (--dump / --snapshot / --open-panel / --drag-selftest)
Tests/MacStatsCoreTests/  unit + sanity tests (swift-testing)
Resources/Info.plist      bundle metadata (LSUIElement)
scripts/build-app.sh      builds and ad-hoc signs build/mac-stats.app
```

## Known limitations

- Unprivileged processes get interface byte counters truncated to 32 bits by the kernel; mac-stats
  handles the wrap-around, but a single interval with > 4 GiB of traffic would be under-counted.
- `kernel_task` is not listed (its usage is not readable without privileges).
- `nettop` names are truncated to ~15 characters when the process can't be matched to a path.
- The Wi-Fi network name (SSID) is not shown (needs Location Services permission).
