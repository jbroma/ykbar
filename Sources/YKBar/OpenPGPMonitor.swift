import Foundation

/// Streams macOS CryptoTokenKit CCID debug logs to detect OpenPGP/smartcard touch requests
/// ("Time extension received") and completion ("Card response received").
final class OpenPGPMonitor {
    var onLine: ((String) -> Void)?

    private var process: Process?
    private var restartTask: Task<Void, Never>?
    private var isRunning = false

    private static let predicate =
        #"processImagePath == "/System/Library/CryptoTokenKit/usbsmartcardreaderd.slotd/Contents/MacOS/usbsmartcardreaderd" AND subsystem == "com.apple.CryptoTokenKit" AND category == "ccid""#

    func start() {
        guard !isRunning else { return }
        isRunning = true
        launchStream()
    }

    func stop() {
        isRunning = false
        restartTask?.cancel()
        restartTask = nil
        if let proc = process {
            process = nil
            if proc.isRunning {
                proc.terminate()
            }
        }
    }

    private func launchStream() {
        guard isRunning, process == nil else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        proc.arguments = [
            "stream",
            "--level", "debug",
            "--style", "compact",
            "--predicate", Self.predicate,
        ]

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        let lineBuffer = LineBuffer()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            let lines = lineBuffer.append(data)
            guard !lines.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self, self.process === proc else { return }
                for line in lines {
                    self.onLine?(line)
                }
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            pipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor [weak self] in
                guard let self, self.process === terminated else { return }
                self.process = nil
                guard self.isRunning else { return }
                self.scheduleRestart()
            }
        }

        do {
            try proc.run()
            process = proc
        } catch {
            NSLog("YKBar: failed to start log stream: %@", error.localizedDescription)
            scheduleRestart()
        }
    }

    private func scheduleRestart() {
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.launchStream()
        }
    }
}

private nonisolated final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let chunk = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            if let line = String(data: chunk, encoding: .utf8), !line.isEmpty {
                lines.append(line)
            }
        }
        return lines
    }
}
