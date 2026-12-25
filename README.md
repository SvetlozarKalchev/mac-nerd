# Mac Nerd

A small, native macOS menu bar system monitor for CPU, GPU, memory, network, battery, and a clock with a calendar. Built with Swift 6, AppKit, and SwiftUI—no third-party dependencies, no private frameworks, no root, and no Dock icon.

Each metric lives as its own menu bar widget and opens a compact dark panel on click. Some GPU and Neural Engine figures come from undocumented IORegistry keys, and process details use macOS's built-in `/usr/bin/nettop`, `/bin/ps`, and `/usr/bin/top`.

<p align="center">
  <img src="docs/screenshots/hero.png" alt="Mac Nerd menu bar strip above the CPU, memory, network, and calendar panels" width="880">
</p>

*All screenshots show dark appearance with sample data.*

## Menu bar widgets

Each widget is a separate menu bar item: show or hide any of them in Settings, and **Command-drag** to reorder them right in the menu bar.

<p align="center">
  <img src="docs/screenshots/menubar.png" alt="All six Mac Nerd menu bar widgets side by side: CPU, GPU, memory, network, battery, and clock" width="640">
</p>

- **CPU** — one bar per logical core, user/system stacked, grouped by performance level.
- **GPU** — utilization bar and percentage (the percentage can be hidden).
- **Memory** — usage bar tinted by memory pressure, plus `U:` used and `F:` free.
- **Network** — upload and download rates with activity arrows.
- **Battery** — glyph, percentage, and charging bolt; orange at 20% and below, red at 10% and below. Shown only on Macs with a battery.
- **Clock** — day and time in your system language and 12/24-hour format.

## Panels

Click a widget to open its panel. Click again, click anywhere else, or press `Esc` to close it. Every panel shares the same footer with shortcuts to **Activity Monitor**, a context button (**Network settings**, **Battery settings**, or **Calendar**), **Mac Nerd Settings**, and **Quit**.

### CPU

A 90-sample user/system history chart, per-core bars, user/system/idle percentages, chip and core layout, a GPU summary, top 10 processes with app icons, a load average chart (1/5/15 min and peak), and uptime.

<p align="center">
  <img src="docs/screenshots/panel-cpu.png" alt="CPU panel with per-core bars, GPU summary, top processes, load average, and uptime" width="360">
</p>

### GPU

Utilization chart with utilization, renderer, tiler, and peak readings; GPU name and core count; top processes by GPU use; GPU memory in use and allocated; and an **AI Hardware** section showing Neural Engine core count and power state (on/off), plus GPU Neural Accelerator count (M5, M5 Pro, M5 Max, M5 Ultra, and M6 only, matched by chip name).

<p align="center">
  <img src="docs/screenshots/panel-gpu.png" alt="GPU panel with utilization chart, processes, GPU memory, and AI Hardware" width="360">
</p>

### Memory

Memory pressure, app/wired/compressed/cached breakdown with a stacked bar, top 10 processes by memory, swap usage, and page-ins/outs.

In the CPU, GPU, and Memory panels, helper processes are grouped under their parent app—click a group to expand and inspect its members.

<p align="center">
  <img src="docs/screenshots/panel-memory.png" alt="Memory panel with pressure, breakdown, top processes, swap, and pages" width="360">
  &nbsp;&nbsp;
  <img src="docs/screenshots/panel-memory-expanded.png" alt="Memory panel with the Xcode process group expanded" width="360">
</p>

### Network

On-demand public IP lookup, active interface with local IP, upload/download chart with peaks, other interfaces, and top processes by traffic.

<p align="center">
  <img src="docs/screenshots/panel-network.png" alt="Network panel with interface details, traffic chart, and per-process rates" width="360">
</p>

### Battery

Charging state, charge percentage, time remaining or time to full, power source, adapter, charge/discharge watts, maximum capacity (health), cycle count, condition, temperature, capacity in mAh, and apps using significant energy.

<p align="center">
  <img src="docs/screenshots/panel-battery.png" alt="Battery panel with status, health, and apps using significant energy" width="360">
</p>

### Calendar

Month view with ISO week numbers and event dots in calendar colours, month navigation arrows and **Today**, next event with countdown and a **Join** button, and a 14-day upcoming list. Click any day to see its events.

The **Join** button recognises Zoom, Google Meet, Teams, Webex, FaceTime, GoTo Meeting, Whereby, Jitsi Meet, Amazon Chime, and Slack huddles. Only known join-page links are offered, and nothing opens without a click.

<p align="center">
  <img src="docs/screenshots/panel-calendar.png" alt="Calendar panel with month view, next event with Join button, and upcoming events" width="360">
</p>

## Settings

Open Settings from any panel's footer, or launch the app again while it is already running:

- Show or hide each widget
- Show or hide the GPU percentage
- Update interval (`0.5`, `1`, `2`, `3`, or `5` seconds)
- Group helper processes by app
- Per-process network traffic on/off
- Automatic public IP lookup (off by default)
- Launch at login

Expensive sampling (process lists, `ps`, `top`, and `nettop`) runs only while a panel that needs it is open. With all panels closed, the GPU is read every 5 seconds, and widgets redraw only when their displayed values change.

## Download

For Apple silicon Macs with macOS 14 or later:

1. Get [Mac-Nerd-0.1.0.zip](https://github.com/SvetlozarKalchev/mac-nerd/releases/latest/download/Mac-Nerd-0.1.0.zip) and unzip it.
2. Drag `mac-nerd.app` into **Applications** and open it. macOS will block it the first time, because it isn't notarized.
3. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

## Requirements

- **macOS 14 or later** (declared in `Package.swift` and `Info.plist`). Developed on macOS 26; macOS 14 and 15 are not verified.
- **Apple silicon (`arm64`)**. The build script builds for the host architecture only; Intel is untested.
- **Swift 6 toolchain** (Xcode 16 or later). Tested with Swift 6.3.3.

## Build and run

To build it yourself (or see [Download](#download) for a ready-made app):

```sh
git clone https://github.com/SvetlozarKalchev/mac-nerd.git
cd mac-nerd
scripts/build-app.sh          # release build -> build/mac-nerd.app (ad-hoc signed)
scripts/build-app.sh --run    # build, quit any running copy, and launch the new one
open build/mac-nerd.app
```

- **Quit**: click the power button at the bottom of any panel.
- **Open Settings**: launch `mac-nerd.app` again while it is running, or click the Settings icon in any panel footer.

### Gatekeeper

Mac Nerd is ad-hoc signed and not notarized. A copy you build yourself normally opens without a warning. If you open a copy downloaded from someone else, macOS quarantines and blocks it. This is general macOS behaviour, not tested with this project; to allow it, go to **System Settings → Privacy & Security → Open Anyway**. On macOS 14, **right-click → Open** also works.

## Privacy

- **One optional internet request**: public IP lookup sends an HTTPS `GET` to `https://api.ipify.org` using an ephemeral session (no cookies, no cache, `User-Agent: mac-nerd`). It runs only when you click **Look up**, or—if you enable **Look up public IP automatically** (off by default)—at most every 5 minutes while the Network panel is open. The service necessarily sees your IP address.
- **No telemetry, analytics, or update checks.**
- **Calendar data stays local**: events are read only while the Calendar panel is open, kept in memory, and never written or sent anywhere.
- **External links**: **Join** and footer buttons open other apps or your browser, which make their own connections.

## Permissions

- **Calendar (full access, read-only use)** — requested only after you click **Allow Calendar Access…** in the Calendar panel. The month view works without permission; **Add events only** is not enough. Because the app is ad-hoc signed, macOS asks again after every rebuild.
- No Accessibility, Screen Recording, Location, or admin/root permission is requested.

## Limitations

- GPU, Neural Engine, and per-process GPU figures rely on undocumented IORegistry keys that a macOS update may rename or remove. Missing values appear as `—`.
- No utilization figure is available for the Neural Engine or Neural Accelerators (no public API).
- GPU Neural Accelerator count comes from a built-in chip list rather than querying the system.
- Renderer and Tiler percentages are reported directly by the driver and can read higher than overall GPU utilization.
- Per-app energy is an approximate wattage figure, not Activity Monitor's "Energy Impact", and cannot see other users' processes.
- Other users' processes (`WindowServer`, root daemons) are read via `ps` / `top`, so they update less precisely.
- `kernel_task` is not listed.
- Wi-Fi network name is not shown (would require Location permission).
- `nettop` process names can be truncated (~15 characters) when a process cannot be matched to a path.
- A single sampling interval with more than 4 GiB of traffic will be under-counted.
- All calendars are shown, including ones hidden in the Calendar app.
- Ad-hoc signed, not notarized, no app icon, bundle ID `local.mac-nerd`.
- Version `0.1.0`.

## Development

Build and run the test suite with Swift Package Manager (63 tests):

```sh
swift build
swift test
```

### Developer CLI options

Data sources, definitions and design notes are in [docs/TECHNICAL.md](docs/TECHNICAL.md).

Run the built binary (`.build/debug/MacNerd`) with any of these flags:

- `--dump [seconds]` — print collected metrics.
- `--snapshot DIR` — render panel snapshots using real values from the current Mac.
- `--snapshot-calendar DIR` — render calendar snapshots using made-up events.
- `--snapshot-demo DIR` — render all screenshots with made-up data (for example: `.build/debug/MacNerd --snapshot-demo docs/screenshots`).
- `--open-panel KIND` — launch straight into a specific panel.

## License

Mac Nerd is source-available under the [PolyForm Noncommercial License 1.0.0](LICENSE.md): you may use, change and share it for noncommercial purposes. **Commercial use needs a separate paid licence**. To arrange one, contact [@SvetlozarKalchev](https://github.com/SvetlozarKalchev).
