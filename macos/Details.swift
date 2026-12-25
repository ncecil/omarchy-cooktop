import SwiftUI

struct Details: View {
    @ObservedObject var monitor: Cooktop
    @Environment(\.colorScheme) private var scheme
    @AppStorage("rankByAgent") private var rankByAgent = false
    @AppStorage("selectedMetric") private var metric = Metric.cpu
    @State private var message = ""

    private var history: History { monitor.history }
    private var sample: Sample? { history.sample }
    private var byAgent: Bool { monitor.linking && rankByAgent }
    private var rows: [Row] { sample?.rows(metric, byAgent: byAgent) ?? [] }
    private func tint(_ m: Metric) -> Color {
        let dark = [0xffa085, 0x75ddd0, 0xbcb7ff, 0xffd36e]
        let light = [0x953913, 0x00665c, 0x49399a, 0x795000]
        let rgb = (scheme == .dark ? dark : light)[m.rawValue]
        return Color(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Cooktop").font(.headline)
                Spacer()
                if history.held != nil {
                    Button("Resume live") { monitor.history.resume() }
                }
                if history.cursor != nil, let s = sample {
                    Text(Date(timeIntervalSince1970: Double(s.at) / 1000).formatted(date: .omitted, time: .standard))
                } else if monitor.stale {
                    Text("Waiting for the sampler…").foregroundStyle(.red)
                } else if sample == nil {
                    Text("Sampling…")
                } else {
                    Circle().fill(.green).frame(width: 8, height: 8)
                    Text("Live")
                }
            }.frame(height: 22)
            HStack(spacing: 6) {
                ForEach(Metric.allCases, id: \.self) { m in
                    Button {
                        metric = m
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(m.name).font(.caption.bold()).foregroundStyle(tint(m))
                            Text(m.format(sample?.value(m))).font(.title2.bold()).minimumScaleFactor(0.6)
                        }
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(metric == m ? tint(m).opacity(0.16) : Color.primary.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 7))
                        .overlay(alignment: .bottom) {
                            if metric == m { Capsule().fill(tint(m)).frame(height: 2).padding(.horizontal, 4) }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(metric == m ? .isSelected : [])
                }
            }
            Text(info).foregroundStyle(.secondary)
            plot
            HStack {
                Text("2 min").foregroundStyle(.secondary)
                if let i = history.peak(metric) {
                    Button("Peak " + metric.format(history.series[i].value(metric))) {
                        monitor.history.hold(i)
                    }.buttonStyle(.link)
                }
                Spacer()
                Text(history.held == nil ? "Hover to inspect · Click to hold" : "Click the chart to resume")
                    .foregroundStyle(.secondary)
            }.font(.caption)
            Divider()
            HStack {
                if monitor.linking {
                    Picker("Rank by", selection: $rankByAgent) {
                        Text("Worktrees & apps").tag(false)
                        Text("Agents").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                } else {
                    Text("Worktrees & apps").bold()
                }
                Spacer()
                Text(["Machine CPU", "Combined RSS", "GPU activity", "Read + write"][metric.rawValue])
                    .foregroundStyle(tint(metric))
            }
            VStack(spacing: 0) {
                if rows.isEmpty {
                    Text(emptyMessage).foregroundStyle(.secondary)
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    entry(row)
                }
            }.frame(maxWidth: .infinity, minHeight: monitor.linking ? 290 : 200,
                    alignment: rows.isEmpty ? .center : .top)
            Divider()
            HStack {
                Toggle("Agent links", isOn: $monitor.linking).toggleStyle(.switch).controlSize(.small)
                Spacer()
                Text(message).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Quit Cooktop") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
        }
        .padding(16).frame(width: 476).lineLimit(1).monospacedDigit()
        .onChange(of: monitor.linking) { message = "" }
        .task(id: message) {
            if !message.isEmpty {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if !Task.isCancelled { message = "" }
            }
        }
    }

    private var emptyMessage: String {
        if metric == .gpu { return "Per-process GPU usage is unavailable on macOS." }
        guard byAgent else { return "No user processes sampled for this metric" }
        if metric == .ram { return "No processes with a matching session ID or verified parent" }
        return "No linked \(metric.name) activity · Check RAM for idle sessions"
    }

    private var info: String {
        guard let s = sample else { return "Sampling…" }
        guard s.value(metric) != nil else { return "Reading unavailable" }
        switch metric {
        case .cpu: return "\(s.cores) logical CPUs · Share of whole-machine capacity"
        case .ram: return String(format: "%.1f of %.1f GiB · Shared pages can count twice", s.ram[0] / 1024, s.ram[1] / 1024)
        case .gpu: return "Device utilization · Unified memory"
        case .io: return "Estimated disk traffic across your sampled processes"
        }
    }

    private var plot: some View {
        GeometryReader { geometry in
            let width = geometry.size.width / 60
            let offset = 60 - history.series.count
            let scale = metric == .io ? max(0.1, history.series.compactMap(\.ioMiBps).max() ?? 0) : 100
            Canvas { context, size in
                for y in [0, size.height / 2, size.height - 1] {
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)),
                                 with: .color(.secondary.opacity(0.2)))
                }
                for (i, s) in history.series.enumerated() {
                    let x = CGFloat(offset + i) * width
                    let selected = i == history.index
                    if selected {
                        context.fill(Path(CGRect(x: x, y: 0, width: width - 1, height: size.height)),
                                     with: .color(tint(metric).opacity(0.2)))
                    }
                    guard let value = s.value(metric) else { continue }
                    let height = max(2, min(1, value / scale) * size.height)
                    let bar = CGRect(x: x, y: size.height - height, width: width - 1, height: height)
                    context.fill(Path(bar), with: .color(selected ? .primary : tint(metric).opacity(0.8)))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard history.held == nil, !history.live.isEmpty else { return }
                if case .active(let point) = phase {
                    monitor.history.cursor = max(0, min(59, Int(point.x / width)) - offset)
                } else { monitor.history.cursor = nil }
            }
            .onTapGesture { point in
                if history.held == nil {
                    monitor.history.hold(max(0, min(59, Int(point.x / width)) - offset))
                } else { monitor.history.resume() }
            }
        }.frame(height: 72)
    }

    private func entry(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                let title = byAgent ? row.link?[1] ?? row.group : row.group
                Text(title).bold().help(title)
                Spacer()
                Text(metric.format(row.value, rank: true)).bold().layoutPriority(1)
            }
            HStack {
                let task = row.group == row.task ? "" : row.task + " · "
                Text(task + "\(row.count) " + (row.count == 1 ? "process" : "processes"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                ProgressView(value: row.value, total: max(0.1, rows.first?.value ?? 0))
                    .tint(tint(metric)).frame(width: 92)
            }
            if monitor.linking, let link = row.link {
                let home = NSHomeDirectory()
                let reason = ["session": "Session", "directory": "Recent folder", "worktree": "Worktree"]
                let action = link[0] == "Claude Code" ? "Copy resume command" : "Open in " + link[0]
                let other = byAgent ? sample?.otherUsage(link, excluding: metric) ?? "" : ""
                Button {
                    activate(Action.forLink(link, home: home))
                } label: {
                    HStack {
                        Text(byAgent ? (link[0] == "Claude Code" ? "Claude Code · Copy resume command" : action + " ↗")
                                     : link[0] + " · " + link[1]).foregroundStyle(tint(metric))
                        Spacer()
                        Text(other.isEmpty ? reason[link[3]] ?? link[3] : other)
                            .foregroundStyle(.secondary).layoutPriority(1)
                    }.font(.caption).contentShape(Rectangle())
                }
                .id(link[2])
                .buttonStyle(.plain)
                .help(action)
                .contextMenu {
                    Button("Copy session ID") { activate(Action.forLink(link, home: home, copyID: true)) }
                }
            }
        }.frame(height: monitor.linking ? 58 : 40, alignment: .top)
    }

    private func activate(_ action: Action?) {
        guard monitor.linking else { return }
        let workspace = NSWorkspace.shared
        switch action {
        case .copy(let text):
            NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
            message = NSPasteboard.general.setString(text, forType: .string) ? "Copied" : "Copy failed"
        case .thread(let url):
            if !workspace.open(url) { message = "Couldn’t open Codex" }
        case .cursor(let url):
            guard let app = workspace.urlForApplication(withBundleIdentifier: "com.todesktop.230313mzl4w4u92")
            else { message = "Cursor isn’t installed"; return }
            workspace.open([url], withApplicationAt: app, configuration: .init()) { _, error in
                if error != nil { message = "Couldn’t open Cursor" }
            }
        case nil:
            message = "Link unavailable"
        }
    }
}
