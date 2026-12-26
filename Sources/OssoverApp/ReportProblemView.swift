// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: report a problem (T5).

import AppKit
import OssoverKit
import SwiftUI

/// The report sheet. It makes a redacted report folder and a zip on this Mac.
/// Nothing leaves this Mac. The user posts the issue on GitHub with their own account.
struct ReportProblemView: View {
    @Environment(AppModel.self) private var model

    @State private var text = ""
    @State private var gameID: String?
    @State private var attachments = ProblemReport.Attachments()
    @State private var busy = false
    @State private var message: String?
    @State private var built: (report: ProblemReport, output: ProblemReport.Output)?

    /// Games that run in a bottle. Only these have Wine logs.
    private var games: [LibraryEntry] { model.library.filter { $0.bottle != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Report a Problem").font(.title2.bold())
            if let note = crashNote {
                Label(note, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("What happened?").font(.headline)
                TextEditor(text: $text)
                    .font(.body)
                    .frame(height: 110)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
                    .accessibilityLabel("What happened")
                Text("Tell us what you did, what you expected, and what you saw.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Game", selection: $gameID) {
                Text("No game").tag(String?.none)
                ForEach(games) { Text($0.title).tag(String?.some($0.id)) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Include").font(.headline)
                Toggle("The newest Wine log of the game (up to 2 MB)", isOn: $attachments.wineLog)
                Toggle("The DXMT or DXVK log", isOn: $attachments.rendererLogs)
                Toggle("The bottle settings (bottle.json)", isOn: $attachments.bottleJSON)
                Toggle("The ossover setup: engines, renderers and bottles", isOn: $attachments.doctor)
                Toggle("System information: macOS, chip, memory, Rosetta", isOn: $attachments.systemInfo)
            }
            Text("Ossover removes your user name, computer name, home folder, e-mail addresses, IP addresses, Steam and Epic account names and IDs, and sign-in tokens. Nothing is sent from this app. You post the issue on GitHub with your own account.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let message {
                Text(message).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack {
                Button("Show What Will Be Sent") { run { NSWorkspace.shared.activateFileViewerSelecting([$0.folder, $0.zip]) } }
                Button("Copy Text") {
                    run { output in
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(output.text, forType: .string)
                        message = "The report text is on the clipboard."
                    }
                }
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button("Open GitHub Issue") {
                    run { output in
                        NSWorkspace.shared.open(output.issueURL)
                        NSWorkspace.shared.activateFileViewerSelecting([output.zip])
                        message = "GitHub opens in your browser. Sign in, read the text, then drag \(output.zip.lastPathComponent) from the Finder window into the issue."
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            .disabled(busy)
        }
        .padding(24)
        .frame(width: 560)
        .onAppear {
            // The game from the context, else the game played last.
            gameID = model.reportContext.gameID
                ?? games.filter { $0.lastPlayed != nil }.max { $0.lastPlayed! < $1.lastPlayed! }?.id
        }
    }

    private var crashNote: String? {
        let context = model.reportContext
        guard let status = context.exitStatus else { return nil }
        let title = model.library.first { $0.id == context.gameID }?.title ?? "The game"
        let after = context.seconds.map { " after \($0) seconds" } ?? ""
        return "\(title) stopped\(after) with exit code \(status)."
    }

    private var report: ProblemReport {
        let entry = games.first { $0.id == gameID }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return ProblemReport(description: text.trimmingCharacters(in: .whitespacesAndNewlines),
                             bottle: entry?.bottle, programID: entry?.programID, gameTitle: entry?.title,
                             appVersion: version ?? "built from source",
                             attachments: attachments,
                             exitStatus: entry?.id == model.reportContext.gameID ? model.reportContext.exitStatus : nil)
    }

    /// Makes the report when the input changed since the last time, then runs `action` with it.
    private func run(_ action: @escaping (ProblemReport.Output) -> Void) {
        let report = report
        if let built, built.report == report { return action(built.output) }
        busy = true
        message = nil
        let paths = model.paths
        Task {
            defer { busy = false }
            do {
                let output = try await report.write(paths: paths, redactor: Redactor.current(paths: paths))
                built = (report, output)
                action(output)
            } catch {
                message = "Could not make the report. \(error.localizedDescription)"
            }
        }
    }

    private func close() {
        model.reportContext = ReportContext()
        model.showReport = false
    }
}
