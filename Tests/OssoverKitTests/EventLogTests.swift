// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import OssoverKit

@Suite struct EventLogTests {
    @Test("one timestamped line per event, secrets redacted, newlines flattened, rotation past maxBytes")
    func writeAndRotate() throws {
        let paths = OssoverPaths(home: try Fixtures.temporaryDirectory())
        defer { try? FileManager.default.removeItem(at: paths.home) }
        let log = EventLog(paths: paths, maxBytes: 200)
        let date = Date(timeIntervalSince1970: 0)

        log.write("play epic:x args -AUTH_PASSWORD=hunter2 -dx11", date: date)
        log.write("error banner: two\nlines", date: date)
        let text = try String(contentsOf: log.url, encoding: .utf8)
        #expect(text == "1970-01-01T00:00:00Z play epic:x args -AUTH_PASSWORD=[redacted] -dx11\n"
            + "1970-01-01T00:00:00Z error banner: two | lines\n")

        log.write(String(repeating: "x", count: 150), date: date)
        log.write("after rotation", date: date)
        #expect(try String(contentsOf: log.url, encoding: .utf8) == "1970-01-01T00:00:00Z after rotation\n")
        #expect(FileManager.default.fileExists(atPath: log.url.appendingPathExtension("1").path))
    }
}
