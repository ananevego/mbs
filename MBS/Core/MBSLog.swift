import Foundation
import os

public enum MBSLog {
    public static let subsystem = "com.mbs.recorder"
    public static let permissions = Logger(subsystem: subsystem, category: "permissions")
    public static let capture = Logger(subsystem: subsystem, category: "capture")
    public static let audio = Logger(subsystem: subsystem, category: "audio")
    public static let output = Logger(subsystem: subsystem, category: "output")

    private static let fileWriter = LogFileWriter()

    public static func trace(_ category: String, _ message: String) {
        fileWriter.write(category: category, message: message)
    }
}

private final class LogFileWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let logURL: URL
    private let formatter: ISO8601DateFormatter

    init() {
        let logsDir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs/MBS", isDirectory: true)
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        self.logURL = logsDir.appendingPathComponent("mbs.log")
        self.formatter = ISO8601DateFormatter()
    }

    func write(category: String, message: String) {
        let line = "[\(formatter.string(from: Date()))] [\(category)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        lock.lock()
        defer { lock.unlock() }

        if let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
           let size = attrs[.size] as? UInt64,
           size > 512_000 {
            try? FileManager.default.removeItem(at: logURL)
        }

        if FileManager.default.fileExists(atPath: logURL.path),
           let handle = try? FileHandle(forWritingTo: logURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: logURL, options: .atomic)
        }
    }
}
