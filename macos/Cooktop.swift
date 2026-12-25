import AppKit
import SwiftUI

@main
@MainActor
final class Cooktop: NSObject, NSApplicationDelegate, NSPopoverDelegate, ObservableObject {
    @Published var history = History()
    @Published private(set) var stale = false
    @Published var linking = UserDefaults.standard.bool(forKey: "agentLinks") {
        didSet {
            UserDefaults.standard.set(linking, forKey: "agentLinks")
            stop()
            history = History()
            start()
        }
    }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var child: Process?
    private let helper = Bundle.main.url(forAuxiliaryExecutable: "cooktop-vm")
    var includesVM: Bool { linking && helper != nil }
    private var collector: Process?
    private var frames: Pipe?
    private var nextAttempt = Date.distantPast
    private var timer: Timer?

    static func main() {
        UserDefaults.standard.register(defaults: ["agentLinks": true])
        let app = NSApplication.shared
        let delegate = Cooktop()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        popover.behavior = .transient
        popover.delegate = self
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.setAccessibilityLabel("Cooktop")
        start()
    }

    func applicationWillTerminate(_ notification: Notification) { stop() }

    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
        history.resume()
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.contentViewController = NSHostingController(rootView: Details(monitor: self))
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func stop() {
        timer?.invalidate()
        if let child, child.isRunning { child.terminate() }
        if let collector, collector.isRunning { collector.terminate() }
        child = nil
        collector = nil
        frames = nil
        nextAttempt = .distantPast
    }

    // Keep the sampler running if the optional collector exits. Retain the
    // writer in the app so a new collector can resume on the same pipe.
    private func collect() {
        guard let helper, let frames, collector?.isRunning != true, Date() >= nextAttempt else { return }
        nextAttempt = Date().addingTimeInterval(15)
        let process = Process()
        process.executableURL = helper
        process.arguments = ["--collect"]
        process.standardOutput = frames.fileHandleForWriting
        do {
            try process.run()
            collector = process
        } catch {
            collector = nil
        }
    }

    @objc private func retry() {
        stop()
        stale = true
        draw()
        timer = Timer.scheduledTimer(timeInterval: 10, target: self, selector: #selector(start),
                                     userInfo: nil, repeats: false)
    }

    private func watch() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(timeInterval: 7, target: self, selector: #selector(retry),
                                     userInfo: nil, repeats: false)
    }

    @objc private func start() {
        guard let sampler = Bundle.main.url(forAuxiliaryExecutable: "cooktop-sampler") else {
            retry()
            return
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = sampler
        process.arguments = linking ? [] : ["--no-links"]
        if includesVM {
            let input = Pipe()
            frames = input
            process.standardInput = input
            process.arguments = ["--vm-stdin"]
        }
        process.standardOutput = pipe
        do { try process.run() } catch { retry(); return }
        child = process
        collect()
        watch()
        draw()
        Task {
            do {
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    // An earlier sampler can still have buffered lines after toggling links.
                    guard child === process else { return }
                    if history.accept(line, linking: linking) {
                        collect()
                        if stale { stale = false }
                        watch()
                        draw()
                    }
                }
            } catch { /* EOF and read failures both restart the sampler. */ }
            if child === process { retry() }
        }
    }

    // A template image stays legible on light and dark menu bars.
    private func draw() {
        let samples = history.live.suffix(10)
        let metrics: [Metric] = [.cpu, .ram, .gpu]
        let image = NSImage(size: NSSize(width: 120, height: 16), flipped: false) { _ in
            for (i, metric) in metrics.enumerated() {
                let x = CGFloat(i * 40)
                String(metric.name.prefix(1)).draw(at: NSPoint(x: x, y: 2), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.black
                ])
                for j in 0..<10 {
                    var bar = NSRect(x: x + 10 + CGFloat(j * 3), y: 1, width: 2, height: 14)
                    NSColor.black.withAlphaComponent(0.18).setFill()
                    bar.fill()
                    let offset = samples.endIndex - 10 + j
                    if offset >= samples.startIndex, let n = samples[offset].value(metric) {
                        NSColor.black.setFill()
                        bar.size.height = max(1, (n * 0.14).rounded())
                        bar.fill()
                    }
                }
            }
            return true
        }
        image.isTemplate = true
        item.button?.image = stale ? NSImage(systemSymbolName: "exclamationmark.triangle",
                                             accessibilityDescription: "Sampler stopped") : image
        var summary = stale ? "Waiting for the sampler…" : "Sampling…"
        if !stale, let s = samples.last {
            summary = metrics.map { "\($0.name) \($0.format(s.value($0)))" }.joined(separator: "    ")
            if let top = s.ranks[0].first {
                summary += "\n\(top.group) · \(Metric.cpu.format(top.value)) CPU"
                if let link = top.link { summary += "\n\(link[0]) · \(link[1])" }
            }
        }
        item.button?.toolTip = summary
        item.button?.setAccessibilityValue(summary)
    }
}
