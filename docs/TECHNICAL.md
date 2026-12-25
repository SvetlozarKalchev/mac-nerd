# mac-stats: technical notes

A small, native macOS menu bar system monitor: CPU, GPU, memory, network, battery, and a clock with
your calendar at a glance, with a rich dark panel for each when you click it. Swift 6 + AppKit + SwiftUI, no private frameworks, no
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
.build/debug/MacStats --snapshot DIR      # render widgets (light + dark) and panels to PNGs off-screen, then quit
.build/debug/MacStats --snapshot-calendar DIR  # only the clock and every state of the calendar panel, with made-up events
.build/debug/MacStats --open-panel cpu    # open a panel on launch and log its frame
MACSTATS_DEBUG=1 …                        # log how often each widget redraws
```

## What it shows

Menu bar (each is its own status item, ~22 pt tall, drawn with the menu bar's light/dark appearance):

| Widget  | Content |
|---------|---------|
| CPU     | vertical "CPU" label + one bar per logical core (user stacked under system, lightly smoothed), grouped by perf level (highest first, e.g. 6 Super │ 12 Performance) from `hw.perflevelN` + the IODeviceTree `cpus` cluster types; bar width adapts to the core count (0.5 pt steps, 2–8 pt) |
| GPU     | vertical "GPU" label + vertical utilization bar + percentage (can be hidden in Settings to save space) |
| Memory  | vertical "MEM" label + vertical usage bar (tinted by memory pressure) + `U:` used / `F:` free |
| Network | ↑/↓ arrows (light up when active) + upload / download rate, auto-scaled (KB/s, MB/s, GB/s) |
| Battery | battery glyph filled to the charge level (green on AC when charging/charged, orange ≤ 20 %, red ≤ 10 % on battery), bolt while charging, + percentage. Only on Macs with a battery |
| Clock   | day and time, e.g. "Fri 02:53", in the system language and 12/24-hour format; as wide as its widest text, so its neighbours never move |

Panels (click a widget; click it again, click elsewhere or press Esc to close):

- **CPU** – smooth user/system area chart (90 s), per-core bars, User / System / Idle %, chip and
  P/E core layout, GPU section (utilization history, core count, memory in use), top 10 processes
  by CPU (with app icons), load average chart with peak and 1/5/15-minute values, uptime.
- **GPU** – utilization chart (90 samples), utilization / renderer / tiler %, peak, GPU name and core
  count, top 10 processes by GPU use (same app grouping as the CPU list), GPU memory in use and allocated, and an "AI Hardware" section: Neural Engine core count
  and power state, and the number of GPU Neural Accelerators (see "GPU and AI hardware" below).
- **Memory** – pressure bar and %, App Memory / Wired / Compressed / Cached Files, stacked
  breakdown (wired / active / inactive / compressed / free) with legend, used of total, top 10
  processes by memory, swap usage bar ("x GB of y GB"), page-ins / page-outs per second.
- **Network** – public IP (only on demand, see Privacy), active interface (Wi-Fi / Ethernet…) with
  local IP, mirrored upload/download chart with peaks, current rates, other interfaces with
  connected state, top processes by traffic (via `nettop`).
- **Battery** – state (Charged / Charging / Not Charging / On Battery) with %, charge bar, time
  remaining or time to full (when macOS has an estimate), power source and adapter, charge /
  discharge power, Maximum Capacity (health), cycles, condition, temperature, capacity in mAh,
  and apps using significant energy.
- **Calendar** – month view with ISO week numbers and dots in the calendars' colours, arrows to change
  the month and a Today button; the next event with a countdown and a Join button for online
  meetings; and the events of the next 14 days. Click a day to list its events instead, click it
  again (or ×) to go back. Without calendar access the month view still works (see "Calendar" below).
- Footer: Activity Monitor, Network settings (Battery settings in the battery panel, the Calendar app in the calendar panel), mac-stats Settings, Quit.
- Lists have a fixed height, so a panel does not resize while entries come and go.

Settings: show/hide each widget (the Battery toggle is disabled on Macs without a battery), GPU percentage on/off, update interval (0.5–5 s), group helper processes
by app, per-process network traffic on/off, automatic public IP lookup (off by default), launch at
login (`SMAppService`; works for the bundled app).

## Moving widgets

Hold ⌘ and drag a widget, as with any menu bar item. Each widget has an `autosaveName`, so macOS
remembers where you put it, also when you turn the widget off and on again. A widget that has never
been moved has no saved position; macOS places it to the left of the ones that do. The clock is
created last, so it first appears left of the other widgets and leaves them where they are.

## Data sources

| Data | Source |
|------|--------|
| CPU load, per core | `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` tick deltas |
| Memory categories, page-ins/outs | `host_statistics64(HOST_VM_INFO64)`, `hw.memsize` |
| Memory pressure | `kern.memorystatus_level` (pressure = 100 − level) |
| Swap | `vm.swapusage` |
| GPU utilization | sum of the per-process GPU time below |
| GPU renderer / tiler %, memory | `PerformanceStatistics` of the `IOAccelerator` IORegistry entry (undocumented keys, see below) |
| Per-process GPU use | `AppUsage` (`accumulatedGPUTime`) and `IOUserClientCreator` of the GPU driver's client entries in the IORegistry (undocumented keys; ≈2 ms per read. The list is sampled every 2 s, only while the GPU panel is open) |
| GPU name, core count | `model` and `gpu-core-count` of the same entry |
| Neural Engine cores, power state | `DeviceProperties` / `IOPowerManagement` of the `H11ANEIn` IORegistry entry (undocumented keys; read at launch, then only while the GPU panel is open) |
| GPU Neural Accelerators | not reported by the system: chip name matched against the chips Apple states have one per GPU core |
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
| Calendar events | EventKit (`EKEventStore`), read-only, only while the calendar panel is open |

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

### GPU and AI hardware

The registry is read with the public IOKit API, but the **keys are undocumented**: Apple can rename
or drop them in any macOS release. Missing values show as "—", and the GPU widget is unavailable if
no driver publishes statistics.

- **Utilization** is the GPU time all processes accumulated since the previous read, divided by the
  time elapsed: an exact average, and the sum of the process list (capped at 100 %).
- **Renderer / Tiler** are the driver's own `Renderer` / `Tiler Utilization %`. They are not time
  averages: after a short burst they stay high (a GPU busy 40 % of the time can read 90 %), so they
  can exceed the utilization. They also read 0 right after another program has read them; mac-stats
  then keeps the previous values. The driver's `Device Utilization %` behaves the same way and is
  used only if the driver doesn't report per-process time.
- The GPU is read every tick while the CPU or GPU panel is open, otherwise every 5 s for the menu bar
  widget (each reading is then a 5 s average, and fills the 5 s it covers in the chart), and not at
  all while the widget is hidden (a gap in the chart).
- **Process %** is the share of time the GPU worked for that process since the previous sample
  (100 % = busy the whole time). The list is sampled every 2 s, the utilization every tick, so their
  totals differ slightly. Work the system does on an app's behalf, such as compositing its windows,
  counts for WindowServer.
- **In Use / Allocated** are `In use system memory` / `Alloc system memory`; this is unified memory,
  already part of the figures in the memory panel.
- **Neural Engine Power** says whether the engine is powered at that moment. It switches on while
  something uses the engine and off again when idle; it is *not* a load percentage.
- **GPU Neural Accelerators** = GPU core count on M5, M5 Pro, M5 Max, M5 Ultra and M6, following
  Apple's announcements ([M5](https://www.apple.com/newsroom/2025/10/apple-unleashes-m5-the-next-big-leap-in-ai-performance-for-apple-silicon/),
  [M5 Pro / Max](https://www.apple.com/newsroom/2026/03/apple-debuts-m5-pro-and-m5-max-to-supercharge-the-most-demanding-pro-workflows/),
  [M6 / M5 Ultra](https://www.apple.com/newsroom/2026/08/apple-introduces-m6-and-m5-ultra-for-a-big-leap-in-performance-and-ai-compute/)).
  The row is hidden on any other chip.
- There is no load figure for the Neural Engine or the Neural Accelerators, because macOS has no
  public API for one.

### Calendar

- **Access**: macOS asks once, after you click **Allow Calendar Access…** in the panel. If access is
  off, the panel links to System Settings › Privacy & Security › Calendars. "Add events only" is not
  enough to read events. The debug binary has no usage description, so it never reads the calendar.
- **After a rebuild macOS asks again**: an ad-hoc signature identifies one exact build, and calendar
  access is granted to that build. Signing with a certificate would keep it. The app doesn't use the
  hardened runtime; if it ever does, it also needs the
  `com.apple.security.personal-information.calendars` entitlement.
- **Week numbers** are ISO 8601 (the week of the row's Thursday), also where weeks start on Sunday.
  The first day of the week follows the system setting.
- **Next event** ignores all-day events. A running event stays for its first 15 minutes, or until its
  end if it has a meeting link, unless another one starts within 10 minutes.
- **Join** looks for a link in the event's URL, location and notes, in that order. Invitations can
  come from anyone, so only http(s), Zoom and Teams links to the join pages of known services are
  offered: Zoom, Google Meet, Teams, Webex, FaceTime, GoTo Meeting, Whereby, Jitsi Meet, Amazon Chime
  and Slack huddles (see `MeetingLink.swift`). Outlook's "Safe Links" are unwrapped.
- All calendars are shown, also ones hidden in the Calendar app (macOS doesn't tell which are).
  Cancelled events and invitations you declined are left out.

Network totals count physical interfaces (`en*`, cellular); tunnels/bridges are skipped to avoid
double counting.

Battery definitions: **Maximum Capacity** = `NominalChargeCapacity` / `DesignCapacity` (matches
System Settings and `system_profiler SPPowerDataType`; `AppleRawMaxCapacity` is shown as raw data
only in `--dump`). **Condition** comes from IOPS `BatteryHealthCondition` (empty = Normal) and the
registry's `PermanentFailureStatus`; the IOPS `BatteryHealth` string is ignored when the condition
key exists, because on Apple silicon it can read "Check Battery" for a healthy battery.
Temperature is the registry `Temperature` (hundredths of °C). macOS's own battery icon is left
alone; hide it in System Settings › Control Center if you prefer mac-stats' widget.

Overhead (measured on an M5 Pro, 1 s interval, ~1.2 % of one core idle):
- Ticks are aligned to wall-clock multiples of the interval with 10 % timer tolerance.
- Each widget redraws only when what it shows changes (formatted text, bar heights in whole
  device pixels, colour/state); accessibility values are updated only on change. Note that on
  macOS 26 every redraw is rendered several times by the system for the menu bar replicas
  (one per display), so the update interval is the main lever for idle cost (2 s ≈ half).
- Static vertical labels are pre-rendered bitmaps; text sizes are cached.
- Most of the idle cost is this drawing, not the sampling. The GPU widget is therefore updated only
  every 5 s while no panel shows GPU data; it then adds ≈0.05 % of one core.
- Per tick only the interface byte counters are read; addresses / interface list are refreshed
  while the network panel is open, otherwise every 30 s.
- The clock uses the same ticks (they fall on whole minutes) and is formatted and redrawn once a
  minute. Events are read when the calendar panel opens, when you change the month, and when macOS
  reports a change while the panel is open; the event store is released when it closes.
- Process lists, `ps` and `nettop` run only while a panel that shows them is open, and the panel
  window and its SwiftUI view tree are released when it closes (≈90 MB of chart graphics memory).

## Privacy

mac-stats makes no network requests unless you ask for your public IP: either click **Look up**
in the network panel, or enable "Look up public IP automatically" (off by default). It then sends a
plain HTTPS GET to `https://api.ipify.org` (ephemeral session: no cookies, no cache, no
identifying data) at most every 5 minutes while the network panel is open.

Calendar events are read only if you allow it, and only while the calendar panel is open. They are
kept in memory to be shown, never written to disk, changed or sent anywhere. **Join** opens the
meeting link in your browser or the meeting app; nothing is opened without a click.

## Layout

```
Package.swift
Sources/MacStatsCore/     samplers + formatting (no UI): CPU, GPU, Memory, Network, Process, NetTop,
                          and the calendar logic: month grid, agenda, countdown, meeting links
Sources/MacStats/         app: AppDelegate, SystemMonitor, status item widgets, panels, settings,
                          debug modes (--dump / --snapshot / --snapshot-calendar / --open-panel)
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
