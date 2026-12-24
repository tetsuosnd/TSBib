import Foundation

/// A child process answering one JSON line per request line. PDFKit and Vision can crash or hang on
/// odd input; in a child that costs one request, not the whole indexing run.
public final class Worker {
    public enum Mode: String, CaseIterable, Sendable { case extract = "__extract-worker", ocr = "__ocr-worker" }
    enum Reply { case data(Data), crashed, timedOut }

    /// Child side. Returns false if the arguments do not ask for a worker.
    public static func serveIfRequested(_ arguments: [String]) -> Bool {
        guard let mode = arguments.first.flatMap(Mode.init) else { return false }
        // Keep the protocol channel private; frameworks may print to stdout.
        let channel = FileHandle(fileDescriptor: dup(1), closeOnDealloc: true)
        dup2(2, 1)
        let recognizer = PageRecognizer()
        while let line = readLine() {
            autoreleasepool {
                let encoder = JSONEncoder()
                let data = switch mode {
                case .extract: try? encoder.encode(ExtractedText.read(line))
                case .ocr: try? encoder.encode(recognizer.answer(line))
                }
                try? channel.write(contentsOf: (data ?? Data()) + Data("\n".utf8))
            }
        }
        return true
    }

    private let executable: URL
    private let mode: Mode
    private let timeout: TimeInterval
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?

    public init(executable: URL, mode: Mode, timeout: TimeInterval = 180) {
        self.executable = executable
        self.mode = mode
        self.timeout = timeout
    }

    deinit { stop() }

    private func stop() {
        try? input?.close()
        process = nil; input = nil; output = nil
    }

    private func start() throws {
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = executable
        p.arguments = [mode.rawValue]
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        try p.run()
        process = p; input = i.fileHandleForWriting; output = o.fileHandleForReading
    }

    func send(_ line: String) throws -> Reply {
        if process?.isRunning != true { try start() }
        guard let process, let input, let output else { throw TSBibError("処理用プロセスを起動できません") }
        try? input.write(contentsOf: Data((line + "\n").utf8))

        var data = Data()
        let deadline = Date(timeIntervalSinceNow: timeout)
        while true {
            var fd = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { process.terminate(); stop(); return .timedOut }
            guard poll(&fd, 1, Int32(min(left, 1) * 1000) + 1) > 0 else { continue }
            let chunk = output.availableData
            if chunk.isEmpty { stop(); return .crashed }
            data.append(chunk)
            if chunk.last == 0x0A { return .data(data) }
        }
    }
}
