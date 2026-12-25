# Cooktop

**See which worktree made your desktop slow.** Cooktop puts three small graphs in the Omarchy bar or the [macOS menu bar](#run-on-macos) and keeps the last two minutes of activity in memory. If a build finishes before you can investigate, click **Peak** to see what was running at the busiest moment.

![Cooktop showing Codex, Claude Code and Cursor workloads in separate worktrees](docs/cooktop.png)

*The screenshot uses sample workloads.*

## Follow a spike to an agent

A colored line under a workload shows the agent and conversation name. The label on the right tells you why Cooktop associated them. Hover over the line to see what clicking will do. Right-click to copy the session ID using `wl-copy` on Omarchy or choose **Copy session ID** on macOS.

| Agent | Click the colored line |
| --- | --- |
| Codex | Open the exact thread through the desktop app’s `codex://threads/` handler. |
| Claude Code | Copy `claude --resume <session-id>` for use in the project directory. Cooktop leaves the running session alone. |
| Cursor | Open the matching local JSONL transcript in Cursor if available. Otherwise open the associated folder. |

A **Session** match uses an inherited ID or a Claude process and its start time. **Service** matches a running systemd unit to a recent Codex launch command. **Worktree** matches a registered attachment or Cursor worktree path. **Recent folder** means one recent session used that directory. The last two are clues about the workspace and can include work you launched yourself. Conflicting matches at the same level stay unassigned. Different sessions can appear separately for the same checkout. A held peak keeps its original links.

### Local data and controls

Agent links are enabled by default. On macOS, use the **Agent links** switch in the panel. On Omarchy, disable them with `omarchy bar set ncecil.cooktop agentLinks false --json` and use `true` to restore them. The standalone sampler accepts `--no-links`. Disabling links clears the history, including a held peak. Session titles, paths and IDs can be visible on your screen or in the sampler’s local JSON output.

Cooktop refreshes a bounded local index every 15 seconds. It reads the following data under your account.

- Codex uses names, folders and attachments from `~/.codex/state_5.sqlite`. For up to 12 recently updated threads it checks the latest 80 items per thread in `thread_history_1.sqlite` for command directories and literal `systemd-run --unit` names from the past 30 minutes. It does not display command contents, output, or prompts. A missing name falls back to a short ID.
- Claude Code uses `~/.claude/sessions/<pid>.json` and process ancestry. Cooktop checks the process start tick on Linux or the local start time on macOS to ignore stale files.
- Cursor uses local and worktree composer headers in `Cursor/User/globalStorage/state.vscdb` under `~/.config` on Linux or `~/Library/Application Support` on macOS. It checks for a corresponding file under `~/.cursor/projects` without reading the transcript. On macOS, Cursor may need to be running for SQLite to open its database read-only.
- For processes working under your home directory, the sampler scans the first 32 KiB of the initial environment for `CODEX_THREAD_ID`, `CLAUDE_CODE_SESSION_ID` or `CURSOR_CONVERSATION_ID`. Only a matching UUID is passed along. On macOS the same check covers your processes in `/tmp` and the system’s per-user temporary directories. A temporary path alone never establishes a match. macOS can hide the environment of protected processes. Linux also checks cgroups for service matches. Database connections are read-only.

The provider formats are local implementation details and may vary across versions. Missing, old or inaccessible records can leave a row without a link. The widget can still show resource usage.

## Install on Omarchy

The [Linux x86-64 release](https://github.com/ncecil/omarchy-cooktop/releases/tag/v0.3.0) includes the native sampler. It requires SQLite 3 and the Omarchy shell with Quickshell plugin support. The link actions use the desktop apps, xdg-open and wl-clipboard. GPU readings use the first NVIDIA device through NVML. CPU, memory and I/O work without NVIDIA.

For a fresh install, run these commands in Bash. The installer verifies the checksum and stops if a Cooktop directory already exists.

```bash
(
  set -eu
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  cd "$tmp"
  release=https://github.com/ncecil/omarchy-cooktop/releases/download/v0.3.0
  archive=cooktop-0.3.0-linux-x86_64.tar.gz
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

## Run on macOS

Use an Apple silicon Mac with the Xcode Command Line Tools and [Blood 0.0.22](https://github.com/anomalyco/blood/releases/tag/v0.0.22). Extract the `macos-arm64` archive and put its directory on your PATH, keeping `std-store` next to `blood`. Blood lists macOS 15 or later. Cooktop has also been built and tested on macOS 14.6.

```bash
git clone https://github.com/ncecil/omarchy-cooktop.git
cd omarchy-cooktop
./build.sh
open ./Cooktop.app
```

Look for **C R G** in the menu bar. Click the graphs to open the panel. Hover to inspect a reading, click to hold it, or use **Peak** and **Resume live**. The app bundles its sampler, so you can move `Cooktop.app` to Applications after quitting it. The standalone `./cooktop-sampler --no-links` also works in Terminal.

![Cooktop on macOS showing CPU usage by Codex, Claude Code and Cursor session](docs/macos.png)

*The screenshot uses sample workloads.*

Choose **Agents** to rank the five busiest sessions for the selected metric. Cooktop adds up each session’s processes across folders before ranking them, including jobs that fall below the top five in **Worktrees & apps**. Each row shows the session title, busiest task, process count and any other metrics where the session ranks in the top five. Choose **RAM** to find idle jobs. The panel remembers your view and metric. The chart still shows overall activity.

Only **Session** matches count toward these totals. Folder hints, shared app helpers and the VM itself stay in **Worktrees & apps**. Turning off **Agent links** hides the Agents view and omits `agents` from the sampler output.

On macOS, Cooktop also looks for the nearest `.git` file or directory under `~/git`. For example, a build in `~/git/team/orbit/src` appears under **orbit**.

- CPU covers all logical CPUs. RAM estimates physical memory used by non-purgeable internal, wired and compressed pages.
- GPU shows device utilization when the driver exposes it. Per-process GPU activity and dedicated VRAM readings are unavailable.
- **Disk I/O** shows estimated read and write traffic across your sampled processes in MiB/s. The JSON field is `ioMiBps`. Linux pressure readings (`values[3]` and `wait`) stay `null` on macOS.

### Include container usage in Agents (optional)

The default build needs no Go toolchain and runs just the app and sampler. To add CPU and memory from local Docker Desktop containers and Dagger executions to the same session rows, install Go 1.24 or later and run `./build.sh --with-vm`. Quit Cooktop and move the whole new bundle to `~/Applications/Cooktop.app`, replacing any previous copy.

```bash
./macos/agent-path.py install
open ~/Applications/Cooktop.app
```

The installer adds a marked block to `.zshenv` and `.zlogin` under `$ZDOTDIR` or your home directory. New zsh shells with a Codex, Claude Code or Cursor session ID find the bundled launchers first on PATH. Keep using your usual commands. Set `COOKTOP_VM_DISABLE=1` to bypass them or run `./macos/agent-path.py remove` to remove both blocks. Building and opening the app never edit shell files.

Only jobs started through those launchers while **Agent links** is on can contribute. Very short jobs, cache hits and commands using absolute paths can be missing. Shared VM overhead stays unassigned. See [how the helper measures jobs and handles local data](macos/vm/README.md).

## Read the bar

- **C, R, G** show CPU, RAM and GPU over roughly 20 seconds. On Omarchy, amber indicates at least 10% I/O pressure over the past 10 seconds. Red means the sampler stopped reporting. On macOS a warning triangle appears if sampling stops.
- **Hover** over the widget for current utilization and the leading CPU group.
- **Click** to open the panel. Choose CPU, RAM, GPU or I/O stalls (Disk I/O on macOS). Hover over the chart to inspect a sample. Click the chart to hold it or click **Peak** to jump to the maximum for that metric. Click again to resume.

## What the rankings mean

Rankings cover processes visible under your account. Cooktop groups working directories under `~/Projects`, `~/Work` and agent worktrees. It follows parent processes to identify Cargo tasks and falls back to application names. Each row shows the group's busiest task and process count. Several jobs can share a directory, and jobs can finish between samples.

On Linux, totals cover the machine.

| Metric | Machine reading | Group ranking |
| --- | --- | --- |
| CPU | Busy time across all logical CPUs, excluding idle and I/O wait | Share of whole-machine capacity |
| RAM | Total minus available memory | Combined resident memory, which can count shared pages more than once |
| GPU | Device utilization and VRAM usage | NVIDIA streaming multiprocessor activity. Samples can overlap or be missing |
| I/O stalls | Time with at least one task waiting on I/O, averaged over 10 seconds | Estimated read and write traffic. High throughput alone does not establish the cause of a stall |

Cooktop reads process counters, working directories, executable names and Cargo arguments locally. It samples every two seconds, keeps 60 readings in memory and retains a held view until you resume or dismiss it. The default build makes no network requests. Neither build writes history files. Project and process names can appear on screen.

## Build from source on Linux

Install [Blood 0.0.22](https://github.com/anomalyco/blood/releases/tag/v0.0.22) and Clang with SQLite development headers on Linux. Put `blood` on your PATH. Git checkouts and GitHub's automatic source archives need a build before the widget can run.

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
  cp -R BarWidget.qml Details.qml Actions.js i18n manifest.json cooktop-sampler LICENSE notices "$dest/"
  omarchy-shell shell rescanPlugins
  omarchy plugin enable ncecil.cooktop --section right
)
```

Run `./package.sh` on x86-64 Omarchy with jq to build, test and validate a release archive and checksum in `dist/`.

## Development and tests

Both builds run `blood check` and `blood test --release`. Run `./tests/providers.sh` with the SQLite CLI for provider fixtures and `node tests/actions.cjs` to check Omarchy link routing. On macOS the build also runs [history and action tests](tests/macos.swift), and the provider fixtures start a disposable process to check the native adapter. The tests use synthetic session data.

On macOS, `./build.sh --with-vm` also runs the Go tests. Follow it with `./tests/vm.sh` to exercise the launchers and sampler with a temporary home and fake tools. These tests need neither Docker nor Dagger.

The QML and [macOS app](macos/) launch the same sampler and read one JSON line per sample. [proc.blood](sampler/proc.blood) collects process data, [rank.blood](sampler/rank.blood) groups and ranks tasks, and [links.blood](sampler/links.blood) matches sessions using [metadata.c](sampler/metadata.c). [linux.c](sampler/linux.c) connects to Linux and NVML. [macos.c](sampler/macos.c) reads Mach, libproc and IOKit counters.

## License

Cooktop is [MIT licensed](LICENSE). The release includes [Blood's license and third-party notices](notices/blood/). Omarchy and the NVIDIA driver are separate dependencies.
