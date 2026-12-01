import Foundation

/// Follows one Rex server's events (`rex events --all --json`) and hands each
/// event to `onEvent` on a background thread. Restarts the stream when it
/// ends, waiting longer each time a server stays unreachable.
final class EventStream {
    private let args: [String]
    private let onEvent: ([String: Any]) -> Void
    private var process: Process?
    private var buffer = Data()
    private var backoff: TimeInterval = 2
    private let lock = NSLock()
    private var stopped = false

    init(args: [String], onEvent: @escaping ([String: Any]) -> Void) {
        self.args = args
        self.onEvent = onEvent
        start()
    }

    deinit { stop() }

    func stop() {
        lock.lock(); stopped = true; let p = process; lock.unlock()
        p?.terminate()
    }

    private func start() {
        guard let path = RexCLI.path else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args + ["events", "--all", "--json"]
        p.environment = Shell.environment
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        let startedAt = Date()
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard let self, !data.isEmpty else { return }
            self.consume(data)
        }
        p.terminationHandler = { [weak self] _ in
            out.fileHandleForReading.readabilityHandler = nil
            guard let self else { return }
            self.lock.lock()
            let stopped = self.stopped
            // A stream that ran a while was healthy: start over quickly.
            self.backoff = Date().timeIntervalSince(startedAt) > 60 ? 2 : min(self.backoff * 2, 120)
            let wait = self.backoff
            self.buffer = Data()
            self.lock.unlock()
            guard !stopped else { return }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + wait) { [weak self] in self?.start() }
        }
        do { try p.run() } catch { return }
        lock.lock(); process = p; lock.unlock()
    }

    private func consume(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [Data] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            lines.append(buffer[buffer.startIndex..<nl])
            buffer = Data(buffer[buffer.index(after: nl)...])
        }
        lock.unlock()
        for line in lines where !line.isEmpty {
            if let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { onEvent(obj) }
        }
    }
}
