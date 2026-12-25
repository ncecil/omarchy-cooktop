import Foundation

@main
struct Tests {
    static func main() {
        let id = "12345678-0000-0000-0000-000000000000"
        let home = "/Users/demo"
        var link = ["Codex", "$(false)", id, "session", home + "/Projects/Space Game", ""]
        func action(copy: Bool = false) -> Action? { Action.forLink(link, home: home, copyID: copy) }
        assert(action() == .thread(URL(string: "codex://threads/" + id)!))
        assert(action(copy: true) == .copy(id))
        link[0] = "Claude Code"
        assert(action() == .copy("claude --resume " + id))
        link[0] = "Cursor"
        assert(action() == .cursor(URL(fileURLWithPath: link[4])))
        link[5] = "transcript"
        let trace = "\(home)/.cursor/projects/Users-demo-Projects-Space Game/agent-transcripts/\(id)/\(id).jsonl"
        assert(action() == .cursor(URL(fileURLWithPath: trace)))
        for path in [home + "2/game", home + "/../other", home + "/bad\npath"] {
            link[4] = path
            assert(action() == nil)
        }
        link[2] += "?extra"
        assert(action() == nil && action(copy: true) == nil)
        assert(Action.forLink([], home: home) == nil)

        var history = History()
        func line(_ at: Int, _ cpu: Int, _ title: String = "") -> String {
            let trace = title.isEmpty ? "" : #",["Codex","\#(title)","\#(id)","session","",""]"#
            return #"{"at":\#(at),"cores":8,"values":[\#(cpu),78,null,null],"ioMiBps":1.5,"ram":[800,1024],"ranks":[[["game","build",2,9\#(trace)]],[],[],[]]}"#
        }
        assert(!history.accept("{}", linking: true))
        assert(!history.accept(line(1, 10, "Private"), linking: false))
        assert(!history.accept(line(1, 10).replacingOccurrences(of: "78,null,null", with: "78"), linking: true))
        assert(history.live.isEmpty && history.peak(.cpu) == nil)
        assert(history.accept(line(1, 90, "First"), linking: true))
        assert(history.accept(line(2, 90, "Second"), linking: true))
        assert(history.accept(line(3, 12), linking: true))
        assert(history.peak(.gpu) == nil && history.peak(.cpu) == 1)
        assert(history.sample?.value(.io) == 1.5)
        history.hold(history.peak(.cpu)!)
        for i in 4...70 { assert(history.accept(line(i, 22), linking: true)) }
        assert(history.live.count == 60 && history.live.first?.at == 11)
        assert(history.sample?.ranks[0][0].link?[1] == "Second")
        history.resume()
        assert(history.sample?.at == 70)
        assert(history.accept(line(8000, 15), linking: false) && history.live.count == 1)
        assert(history.accept(line(7999, 12), linking: false) && history.live.count == 1)
        assert(history.sample?.rows(.cpu, byAgent: true).isEmpty == true)

        let agent = #"["Codex","node",8,24.5,["Codex","Build","\#(id)","session","",""]]"#
        func ranked(_ rows: String) -> String {
            line(8000, 50).replacingOccurrences(of: #""ranks":"#, with: #""agents":\#(rows),"ranks":"#)
        }
        let memory = agent.replacingOccurrences(of: "24.5", with: "2048")
        let sameName = memory.replacingOccurrences(of: id, with: "00000000-0000-0000-0000-000000000002")
                             .replacingOccurrences(of: "2048", with: "4096")
        let sessions = ranked("[[\(agent)],[\(sameName),\(memory)],[],[]]")
        assert(!history.accept(sessions, linking: false))
        assert(!history.accept(sessions.replacingOccurrences(of: "session", with: "worktree"), linking: true))
        assert(!history.accept(ranked("[[],[]]"), linking: true))
        assert(!history.accept(ranked(#"[[["node","node",1,3]],[],[],[]]"#), linking: true))
        let tooMany = Array(repeating: agent, count: 6).joined(separator: ",")
        assert(!history.accept(ranked("[[\(tooMany)],[],[],[]]"), linking: true))
        assert(history.accept(sessions, linking: true))
        history.hold(history.index)
        assert(history.accept(line(8200, 15), linking: true))
        assert(history.sample?.rows(.cpu, byAgent: false).first?.group == "game")
        let held = history.sample?.rows(.cpu, byAgent: true).first
        assert(held?.link?[1] == "Build" && held?.value == 24.5 && held?.task == "node")
        assert(history.sample?.otherUsage(held!.link!, excluding: .cpu) == "2.0 GiB")
        assert(history.sample?.otherUsage(held!.link!, excluding: .ram) == "24% CPU")
        history.resume()
        assert(history.sample?.rows(.cpu, byAgent: true).isEmpty == true)
        let detached = agent.replacingOccurrences(of: #""node",8"#, with: #""1 build job",0"#)
        let combined = memory.replacingOccurrences(of: "node", with: "node · 1 build job")
        let jobs = ranked("[[\(detached)],[\(sameName),\(combined)],[],[]]")
        assert(!history.accept(jobs, linking: false))
        assert(!history.accept(jobs.replacingOccurrences(of: "session", with: "directory"), linking: true))
        assert(!history.accept(jobs.replacingOccurrences(of: "1 build job", with: ""), linking: true))
        assert(!history.accept(jobs.replacingOccurrences(of: #""build",2"#, with: #""build",0"#), linking: true))
        assert(history.accept(jobs, linking: true))
        let work = history.sample?.rows(.cpu, byAgent: true).first
        assert(work?.detail == "1 build job")
        assert(history.sample?.rows(.ram, byAgent: true).last?.detail == "node · 1 build job · 8 processes")
        assert(history.sample?.otherUsage(work!.link!, excluding: .cpu) == "2.0 GiB")
        assert(Metric.ram.format(0.3, rank: true) == "<1 MiB")
        print("macOS history and actions passed")
    }
}
