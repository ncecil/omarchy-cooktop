# Cooktop

**See which worktree made your desktop slow.** Cooktop puts three small graphs in the Omarchy bar and keeps the last two minutes of activity in memory. If a build finishes before you can investigate, click **Peak** to see what was running at the busiest moment.

![Cooktop showing a compiler, a test suite and a video encoder in separate worktrees](docs/cooktop.png)

*The screenshot uses sample workloads.*

## Install on Omarchy

The [Linux x86-64 release](https://github.com/ncecil/omarchy-cooktop/releases/tag/v0.2.0) includes the native sampler. It requires the Omarchy shell with Quickshell plugin support. GPU readings use the first NVIDIA device through NVML. CPU, memory and I/O work without NVIDIA.

For a fresh install, run these commands in Bash. The installer verifies the checksum and stops if a Cooktop directory already exists.

```bash
(
  set -eu
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  cd "$tmp"
  release=https://github.com/ncecil/omarchy-cooktop/releases/download/v0.2.0
  archive=cooktop-0.2.0-linux-x86_64.tar.gz
  curl -fLO "$release/$archive"
  curl -fLO "$release/SHA256SUMS"
  sha256sum -c SHA256SUMS
  tar -xzf "$archive"
  omarchy plugin validate "$PWD/ncecil.cooktop"
  plugins="$HOME/.config/omarchy/plugins"
  mkdir -p "$plugins"
  mkdir "$plugins/ncecil.cooktop"
  cp -R ncecil.cooktop/. "$plugins/ncecil.cooktop/"
  omarchy-shell shell rescanPlugins
  omarchy plugin enable ncecil.cooktop --section right
)
```

Move it with `omarchy bar move ncecil.cooktop --after omarchy.agents`. Hide it with `omarchy plugin disable ncecil.cooktop`.

## Read the bar

- **C, R, G** show CPU, RAM and GPU over roughly 20 seconds. Amber indicates at least 10% I/O pressure over the past 10 seconds. Red means the sampler stopped reporting.
- **Hover** over the widget for current utilization and the leading CPU group.
- **Click** to open the panel. Choose CPU, RAM, GPU or I/O stalls. Hover over the chart to inspect a sample. Click the chart to hold it or click **Peak** to jump to the maximum for that metric. Click again to resume.

## What the rankings mean

Totals cover the machine. Rankings cover processes visible under your Linux account. Cooktop groups working directories under `~/Projects`, `~/Work` and `~/.codex/worktrees`. It follows parent processes to identify Cargo tasks and falls back to application names. Each row shows the group's busiest task and process count. Several jobs can share a directory, and jobs can finish between samples.

| Metric | Machine reading | Group ranking |
| --- | --- | --- |
| CPU | Busy time across all logical CPUs, excluding idle and I/O wait | Share of whole-machine capacity |
| RAM | Total minus available memory | Combined resident memory, which can count shared pages more than once |
| GPU | Device utilization and VRAM usage | NVIDIA streaming multiprocessor activity. Samples can overlap or be missing |
| I/O stalls | Time with at least one task waiting on I/O, averaged over 10 seconds | Estimated read and write traffic. High throughput alone does not establish the cause of a stall |

Cooktop reads Linux process counters, working directories, executable names and Cargo arguments locally. It samples every two seconds, keeps 60 readings in memory and retains a held view until you resume or dismiss it. No network requests or history files. Project and process names can appear on screen.

## Build from source

Install [Blood 0.0.22](https://github.com/anomalyco/blood/releases/tag/v0.0.22) and Clang on Linux. Put `blood` on your PATH. Git checkouts and GitHub's automatic source archives need a build before the widget can run.

```bash
git clone https://github.com/ncecil/omarchy-cooktop.git
cd omarchy-cooktop
./build.sh
omarchy plugin validate "$PWD"
```

The build runs the Blood checks and release tests, then writes `cooktop-sampler` beside the QML. To install a fresh build, copy the plugin files into a new directory.

```bash
(
  set -eu
  dest="$HOME/.config/omarchy/plugins/ncecil.cooktop"
  mkdir -p "$(dirname "$dest")"
  mkdir "$dest"
  cp -R BarWidget.qml Details.qml i18n manifest.json cooktop-sampler LICENSE notices "$dest/"
  omarchy-shell shell rescanPlugins
  omarchy plugin enable ncecil.cooktop --section right
)
```

The QML launches the sampler and reads one JSON line per sample. [proc.blood](sampler/proc.blood) reads Linux process data, [rank.blood](sampler/rank.blood) groups and ranks tasks, and [linux.c](sampler/linux.c) connects to system calls and NVML.

Run `./package.sh` on x86-64 Omarchy with jq to build, test and validate a release archive and checksum in `dist/`.

## License

Cooktop is [MIT licensed](LICENSE). The release includes [Blood's license and third-party notices](notices/blood/). Omarchy and the NVIDIA driver are separate dependencies.
