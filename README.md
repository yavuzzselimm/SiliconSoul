# SiliconSoul

**Turning processor activity into digital art.**

SiliconSoul watches your Mac's processor and turns what it measures into a
continuously evolving, abstract picture: thin luminous strands, flowing
waveforms, drifting particles. It is not a monitoring dashboard: there are no
bars or percentages in the picture. But it is also not a screensaver
pretending to be data. Every important visual property is tied to a real
measurement, and anything that is computed or unavailable is labelled as such.

| Your Mac, idle | Compiling a Swift project | Six busy processes |
|---|---|---|
| ![idle](docs/images/live-idle.jpg) | ![compile](docs/images/live-compile.jpg) | ![six processes](docs/images/live-six-processes.jpg) |

*All three are real recordings from an M4 Pro (4 efficiency + 8 performance
cores). Idle: only the efficiency cores (violet, top) are awake; the
performance clusters are powered down. Compiling: the bursty work of the
compiler shows as complex harmonics and orange spikes. Six `yes` processes:
one performance cluster (cyan) is saturated.*

---

## Requirements

- A Mac with **Apple Silicon**. Developed and tested on an M4 Pro with macOS 26.
- **macOS 15** or later.
- **Swift 6** toolchain: Xcode, or the Command Line Tools (`xcode-select --install`).

There are no third-party dependencies. The shaders are compiled at runtime,
so no separate Metal build step is needed.

## Install and run

```sh
git clone https://github.com/yavuzzselimm/SiliconSoul.git
cd SiliconSoul
swift run -c release cpuart
```

A window opens, black at first; lines appear as the measurements come in.

### As a regular Mac app

```sh
scripts/make-app.sh
open "dist/CPU ART.app"
```

This builds `dist/CPU ART.app`, whose icon is rendered by the app itself.
Drag it into `/Applications` to start it from the Dock.

### Keys

| Key | Action |
|---|---|
| `f` or double-click | toggle fullscreen |
| `esc` | leave fullscreen |
| `h` | hide / show the status line |
| `⌘Q` | quit |

In fullscreen, the cursor hides after 2 s and the status line after 3 s
without mouse movement; both come back when the mouse moves.

## Try it

`scripts/stress.py` loads the CPU in patterns that are easy to recognise in
the picture. It runs one process per core and needs only Python 3.

```sh
python3 scripts/stress.py                              # rolling wave across all cores, 30 s
python3 scripts/stress.py --pattern pulse --period 2   # all cores on/off together: link arcs appear
python3 scripts/stress.py --pattern burst -w 6         # random bursts: orange spikes
python3 scripts/stress.py --background -w 4            # background QoS: only the efficiency cores light up
python3 scripts/stress.py --pattern steady -d 0        # every core at 100% until Ctrl-C
```

| Pattern | What it does |
|---|---|
| `steady` | every worker at 100% |
| `wave` | a sine wave rolling across the workers (default) |
| `pulse` | all workers switch on and off together |
| `burst` | random short bursts |
| `ramp` | load rises slowly from 0 to 100% |

Stop it with Ctrl-C. After the load stops, watch the picture calm down over
about ten seconds.

Without Python, plain `yes` works too:

```sh
for i in $(seq $(sysctl -n hw.ncpu)); do yes > /dev/null & done   # every core busy
pkill -x yes                                                     # stop
```

### Demo mode

```sh
swift run -c release cpuart --demo
```

This mode plays a scripted, deterministic six-scene scenario (idle →
background work → one flickering core → multi-threaded swell → saturation →
cooling down) through the real signal engine and renderer. The inputs are
synthetic, and the status line and window title say so.

## Configuration

Settings come from three layers; later layers win:

1. built-in defaults
2. `~/Library/Application Support/CPU ART/config.json` (or `--config FILE`)
3. command-line flags

Write the defaults to a file to start from:

```sh
swift run -c release cpuart --write-config
```

Every key is optional. Unknown keys and out-of-range values are reported (and
clamped) instead of being silently ignored.

| Key | Default | Meaning |
|---|---|---|
| `sampleInterval` | `0.1` | seconds between metric samples (0.02–10) |
| `frequencyEnabled` | `true` | measure per-core frequency |
| `frequencySampleInterval` | `0.5` | seconds between frequency samples |
| `processScanEnabled` | `true` | scan processes for threads / context switches |
| `processSampleInterval` | `1.0` | seconds between process scans |
| `framesPerSecond` | `60` | frame rate while the machine is active (15–120) |
| `adaptiveFrameRate` | `true` | drop to `calmFramesPerSecond` while the machine is calm |
| `calmFramesPerSecond` | `30` | frame rate while calm |
| `maxParticles` | `65536` | particle budget (0 disables particles) |
| `strandsPerCore` | `5` | strands per core ribbon (1–12) |
| `exposure` | `1.3` | overall brightness (0.2–5) |
| `lineWidth` | `1.6` | strand width in pixels (0.5–6) |
| `showStatusLine` | `true` | show the status line at start |
| `startFullscreen` | `false` | start in fullscreen |
| `keepDisplayAwake` | `false` | keep the display awake while the window is open |

Flags: `--demo`, `--config FILE`, `--write-config [FILE]`, `--interval S`,
`--fps N`, `--fixed-fps`, `--particles N`, `--no-frequency`,
`--no-process-scan`, `--fullscreen`, `--no-status`, `--keep-awake`,
`--snapshot FILE.png`, `--seconds S`, `--size WxH`. See `cpuart --help`.

### Snapshots

Render the picture headless to a PNG:

```sh
# live: records your machine for 20 s in real time, then saves the last frame
swift run -c release cpuart --snapshot ~/Desktop/siliconsoul.png --seconds 20

# demo: fast and deterministic
swift run -c release cpuart --demo --snapshot demo.png --seconds 31 --size 2400x1500
```

## What is measured, and what is not

SiliconSoul never fills a gap with invented numbers. Every value carries one
of three labels:

| Signal | Source | Label |
|---|---|---|
| Per-core busy time (user / system / nice / idle) | `host_processor_info` tick counters | **measured** |
| Core type (E/P) and cluster | IORegistry device tree, cross-checked against `sysctl hw.perflevel*` | **measured** |
| Memory: app, wired, compressed, cached, free | `host_statistics64` | **measured** |
| Paging, compression, swap traffic | `host_statistics64` counter deltas, `vm.swapusage` | **measured** |
| Load average | `getloadavg` | **measured** |
| Thermal pressure (nominal … critical) | `ProcessInfo.thermalState` | **measured** |
| Process count | `proc_listallpids` | **measured** |
| The app's own CPU use | `getrusage` | **measured** |
| CPU frequency per core | IOReport DVFS state residency × the power manager's frequency table | **derived** |
| Threads, context switches | summed over the processes a normal user can read | **derived, partial** |
| CPU temperature in °C | — | **unavailable** |
| System-wide interrupt counts | — | **unavailable** |

To see the raw numbers next to Activity Monitor:

```sh
swift run -c release cpuart-probe
```

## From measurements to picture

```
collector thread (10 Hz)          signal engine (per frame)              Metal renderer (30–60 fps)
──────────────────────────        ───────────────────────────            ─────────────────────────────
per-core ticks, memory,     ──▶   springs smooth 10 Hz steps      ──▶    one ribbon per core
frequency, load, thermal,         FFT of each core's last 6.4 s          particles in a curl-noise field
processes                         spikes, volatility, energy             link arcs, phosphor trails, bloom
                                  core-to-core correlation
```

| What you see | What drives it |
|---|---|
| One ribbon per core, stacked by cluster | core topology |
| Ribbon colour: violet / cyan / blue | efficiency cores / first P cluster / second P cluster |
| Amplitude and brightness | that core's load |
| Shape of the wave | the **FFT spectrum** of that core's recent load: steady load gives a calm sine, bursty load gives a jagged wave with many harmonics |
| How many waves fit across, how fast they travel | that core's frequency within its cluster's range |
| Strands fanning apart | volatility (standard deviation of recent load) |
| Orange flash | load jumping well above that core's recent average |
| Whiter tint | share of time spent in the kernel |
| A ribbon vanishing completely | the core is power-gated |
| Arcs between ribbons | cores that are busy *together*; twice as strong when their load rises and falls in step |
| Particles | born on active ribbons; their number follows memory use, their speed follows paging traffic and context switches |
| Length of the light trails, bending of the whole picture | "energy": rises within seconds under load, calms over ~10 s |
| Warm tone | thermal pressure |

Noise functions are used only as texture: their *strength* is always scaled
by a measured signal, so an idle machine produces a still, nearly black
picture. Each session starts from a seed derived from the first real
measurements, so each session composes differently.

## The observer effect

Drawing the picture uses CPU, and that use shows up in the measurements. The
app measures its own cost and shows it in the status line. On an M4 Pro
(release build, default window size):

| | CPU, % of one core |
|---|---|
| idle machine (adaptive 30 fps) | ~7.8% |
| active machine (60 fps) | ~10% |
| of which: collector / signal engine / render encoding | ~1.4% / 0.1% / 1% |

The remainder is the system's per-frame cost of presenting a window. Spread
over all cores, the idle figure is well under 1% of the machine. Measure it
yourself:

```sh
swift run -c release cpuart-bench
```

The collector thread runs at the highest QoS on purpose: at a lower priority
it was starved when every core was busy, which froze the picture exactly when
the machine was busiest.

## Development

```sh
swift test                              # full test suite
swift run -c release cpuart-probe       # raw metrics, for checking against Activity Monitor
swift run -c release cpuart-signals     # the signal engine's output as text, with waveform previews
swift run -c release cpuart-bench       # CPU cost of each part
```

The tests include live end-to-end checks on the real machine: spinning every
core must brighten the rendered image, and background-only work must light up
the efficiency-core band more than the performance bands.

| Module | Responsibility |
|---|---|
| `CPUArtMetrics` | metric sources, provenance labels, the collector thread |
| `CPUArtSignals` | smoothing, FFT, correlation, the signal engine, frame sources |
| `CPUArtRender` | Metal shaders and renderer, offscreen snapshots |
| `CPUArtConfig` | config file and command-line flags |
| `cpuart` | the macOS app |

## Troubleshooting

- **Status line says `freq n/a`.** The frequency source could not start on
  this macOS version. Everything else keeps working; the waves use their last
  known frequency.
- **`ctx partial 459/689`.** Expected: macOS only lets a normal user read
  task information for their own processes, so thread and context-switch
  figures cover those.
- **`no new data for N s`.** The collector stopped delivering samples and the
  picture is frozen on old data. Restart the app.
- **Nothing appears at first.** The picture starts from black on purpose and
  lines rise as data arrives. On a very quiet Mac it stays dark; that is the
  point.
