// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: report a problem (T5).

import Foundation
import OssoverKit

/// What the report sheet opens with: the game, and the exit status after a crash.
struct ReportContext: Equatable {
    var gameID: String?
    var exitStatus: Int32?
    /// Seconds from start to exit, after a crash.
    var seconds: Int?
}

extension AppModel {
    /// Launch argument for automated tests: `-OssoverReport <library item id>` opens the report sheet.
    /// The value "none" opens it with no game.
    static let reportArgument = "OssoverReport"

    /// Opens the report sheet about a game, or about no game when `gameID` is nil.
    func reportProblem(about gameID: String?, exitStatus: Int32? = nil, seconds: Int? = nil) {
        reportContext = ReportContext(gameID: gameID, exitStatus: exitStatus, seconds: seconds)
        showReport = true
    }

    /// Opens the report sheet when the game exits with an error within `ProblemReport.crashWindow` seconds.
    /// A stop from the app does not count.
    func offerReportOnCrash(_ game: RunningGame) {
        guard let program = game.program else { return }
        Task {
            let status = await program.wait()
            let seconds = Date().timeIntervalSince(program.startedAt)
            guard status != 0, seconds < ProblemReport.crashWindow, game.phase != .stopping else { return }
            reportProblem(about: game.entry.id, exitStatus: status, seconds: Int(seconds))
        }
    }

    func openReportFromLaunchArguments() {
        guard let id = UserDefaults.standard.string(forKey: Self.reportArgument) else { return }
        reportProblem(about: id == "none" ? nil : id)
    }
}
