// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import os

/// `$OSSOVER_HOME/logs/events.log`: one line per app action and its result, so a failure can be read
/// back after the fact. Line format: `<ISO-8601 UTC time> <message>`. Secret launch arguments are
/// redacted (`SecretArguments`). The file moves to `events.log.1` when it passes `maxBytes`.
public final class EventLog: Sendable {
    public static let fileName = "events.log"

    public let url: URL
    private let maxBytes: Int
    private let lock = OSAllocatedUnfairLock()

    public init(paths: OssoverPaths, maxBytes: Int = 1_000_000) {
        url = paths.logs.appending(path: Self.fileName)
        self.maxBytes = maxBytes
    }

    /// Appends one line. A write error is ignored: logging must never stop the app.
    public func write(_ message: String, date: Date = Date()) {
        let words = SecretArguments.redact(message.split(separator: " ", omittingEmptySubsequences: false).map(String.init))
        let flat = words.joined(separator: " ").replacingOccurrences(of: "\n", with: " | ")
        let line = Data("\(date.formatted(.iso8601)) \(flat)\n".utf8)
        lock.withLock {
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes {
                let old = url.appendingPathExtension("1")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            guard let handle = try? FileHandle(forWritingTo: url) else {
                try? line.write(to: url)
                return
            }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }
}
