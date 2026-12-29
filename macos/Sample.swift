import Foundation

// The sampler's rows are [group, task, count, value, optional link].
struct Row: Decodable {
    let group: String
    let task: String
    let count: Int
    let value: Double
    let link: [String]?

    init(from decoder: Decoder) throws {
        var fields = try decoder.unkeyedContainer()
        group = try fields.decode(String.self)
        task = try fields.decode(String.self)
        count = try fields.decode(Int.self)
        value = try fields.decode(Double.self)
        link = fields.isAtEnd ? nil : try fields.decode([String].self)
        guard fields.isAtEnd, value >= 0, link == nil || link?.count == 6,
              count > 0 || (count == 0 && link?[3] == "session" && !task.isEmpty) else {
            throw DecodingError.dataCorruptedError(in: fields, debugDescription: "Invalid Cooktop row")
        }
    }

    var detail: String {
        // An agent's job can outlive its last local process.
        if count == 0 { return task }
        let label = group == task || task.isEmpty ? "" : task + " · "
        return label + "\(count) " + (count == 1 ? "process" : "processes")
    }
}

enum Action: Equatable {
    case thread(URL), cursor(URL), copy(String)

    // As in Actions.js, never pass a title, ID or path to a shell.
    static func forLink(_ link: [String], home: String, copyID: Bool = false) -> Action? {
        guard link.count == 6, link[2].utf8.count == 36, UUID(uuidString: link[2]) != nil else { return nil }
        let id = link[2]
        if copyID { return .copy(id) }
        switch link[0] {
        case "Codex":
            return URL(string: "codex://threads/" + id).map(Action.thread)
        case "Claude Code":
            return .copy("claude --resume " + id)
        case "Cursor":
            let root = link[4]
            guard !home.isEmpty, root.hasPrefix(home + "/"), root.utf8.count <= 512,
                  !root.unicodeScalars.contains(where: { $0.value < 32 }),
                  !root.split(separator: "/").contains("..") else { return nil }
            if link[5] == "transcript" {
                let dir = root.dropFirst().replacingOccurrences(of: "/", with: "-")
                let path = "\(home)/.cursor/projects/\(dir)/agent-transcripts/\(id)/\(id).jsonl"
                return .cursor(URL(fileURLWithPath: path))
            }
            return .cursor(URL(fileURLWithPath: root))
        default:
            return nil
        }
    }
}

enum Metric: Int, CaseIterable {
    case cpu, ram, gpu, io

    var name: String { ["CPU", "RAM", "GPU", "Disk I/O"][rawValue] }

    func format(_ value: Double?, rank: Bool = false) -> String {
        guard let value else { return "—" }
        if self == .io { return String(format: "%.1f MiB/s", value) }
        if self == .ram && rank {
            if value > 0 && value < 1 { return "<1 MiB" }
            return value >= 1024 ? String(format: "%.1f GiB", value / 1024) : String(format: "%.0f MiB", value)
        }
        return String(format: value > 0 && value < 10 ? "%.1f%%" : "%.0f%%", value)
    }
}

struct Sample: Decodable {
    let at: Int64
    let values: [Double?]
    let ioMiBps: Double?
    let ram: [Double]
    let cores: Int
    let ranks: [[Row]]
    let agents: [[Row]]?

    func value(_ metric: Metric) -> Double? {
        metric == .io ? ioMiBps : values[metric.rawValue]
    }

    func rows(_ metric: Metric, byAgent: Bool) -> [Row] {
        byAgent ? agents?[metric.rawValue] ?? [] : ranks[metric.rawValue]
    }

    // A missing rank can mean the session was below the cutoff. Never
    // substitute zero or join on a title shared by several conversations.
    func otherUsage(_ link: [String], excluding selected: Metric) -> String {
        guard let agents else { return "" }
        return Metric.allCases.compactMap { metric -> String? in
            guard metric != selected,
                  let row = agents[metric.rawValue].first(where: {
                      $0.link?[0] == link[0] && $0.link?[2] == link[2]
                  }) else { return nil }
            let value = metric.format(row.value, rank: true)
            return metric == .cpu ? value + " CPU" : value
        }.joined(separator: " · ")
    }
}

struct History {
    private(set) var live: [Sample] = []
    private(set) var held: [Sample]?
    var cursor: Int?
    var series: [Sample] { held ?? live }
    var index: Int { min(cursor ?? series.count - 1, series.count - 1) }
    var sample: Sample? { series.indices.contains(index) ? series[index] : nil }

    mutating func accept(_ line: String, linking: Bool) -> Bool {
        guard line.utf8.count <= 65536,
              let s = try? JSONDecoder().decode(Sample.self, from: Data(line.utf8)),
              s.at > 0, s.values.count == 4, s.ram.count == 2, s.ranks.count == 4,
              s.ranks.allSatisfy({ $0.count <= 5 && $0.allSatisfy { $0.count > 0 && (linking || $0.link == nil) } })
        else { return false }
        if let agents = s.agents {
            guard linking, agents.count == 4,
                  agents.allSatisfy({ $0.count <= 5 && $0.allSatisfy { $0.link?[3] == "session" } })
            else { return false }
        }
        if let last = live.last, s.at <= last.at || s.at - last.at > 7000 { live.removeAll() }
        if live.count == 60 { live.removeFirst() }
        live.append(s)
        return true
    }

    func peak(_ metric: Metric) -> Int? {
        var best: Int?
        for i in series.indices {
            guard let value = series[i].value(metric) else { continue }
            if value >= (best.flatMap { series[$0].value(metric) } ?? 0) { best = i }
        }
        return best
    }

    mutating func hold(_ position: Int) {
        guard series.indices.contains(position) else { return }
        cursor = position
        held = series
    }

    mutating func resume() {
        cursor = nil
        held = nil
    }
}
