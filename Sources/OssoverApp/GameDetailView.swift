// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: game detail (T1.7, T1.8).

import AppKit
import OssoverKit
import SwiftUI

/// The page of one game: Play or Stop, the bottle settings, the logs and the latest test result.
/// Settings go to the bottle's bottle.json at once.
struct GameDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let entry: LibraryEntry

    @State private var session: PlaySession?
    @State private var loadError: String?
    @State private var arguments = ""
    @State private var logs: [URL] = []
    @State private var result: HarnessResultSummary?
    /// A sync change that waits for the user to agree to stop Wine.
    @State private var pendingSync: SyncMode?
    /// A High resolution change that waits for the user to agree to stop Wine.
    @State private var pendingRetina: Bool?
    @FocusState private var argumentsFocused: Bool

    private var game: RunningGame? { model.running[entry.id] }

    var body: some View {
        Form {
            Section { header }
            if let session {
                settings(session)
                logSection
                if let result { resultSection(result) }
            } else if let loadError {
                Section { Label(loadError, systemImage: "exclamationmark.triangle") }
            } else if entry.bottle == nil {
                Section { Text("Settings show here after the game is installed.").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(entry.title)
        // Load again when the game starts or stops, so a new log shows.
        .task(id: game == nil) { load() }
        // Back to the grid when Remove took the game out of the library.
        // Only bottle programs: a store source that fails for a moment also drops its games from a reload.
        .onChange(of: model.library) { if entry.isRemovable, !model.library.contains(where: { $0.id == entry.id }) { dismiss() } }
        .confirmationDialog("Stop Wine to change sync?", isPresented: Binding(get: { pendingSync != nil }, set: { if !$0 { pendingSync = nil } })) {
            Button("Stop and Change") { Task { await changeSync() } }
            Button("Cancel", role: .cancel) { pendingSync = nil }
        } message: {
            Text("Wine runs in this game's bottle. A new sync mode needs a fresh start of Wine. Stop ends the game at once. Unsaved progress is lost.")
        }
        .confirmationDialog("Stop Wine to change the resolution mode?", isPresented: Binding(get: { pendingRetina != nil }, set: { if !$0 { pendingRetina = nil } })) {
            Button("Stop and Change") { Task { await changeRetina() } }
            Button("Cancel", role: .cancel) { pendingRetina = nil }
        } message: {
            Text("Wine runs in this game's bottle. Wine reads the display mode only when it starts. Stop ends every program in the bottle at once. Unsaved progress is lost.")
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(alignment: .top, spacing: 20) {
            CoverImage(title: entry.title, url: entry.coverURL).frame(width: 140)
            VStack(alignment: .leading, spacing: 10) {
                Text(entry.title).font(.largeTitle.bold())
                Text(game?.phase.label ?? entry.originLabel).foregroundStyle(.secondary)
                PlayButton(entry: entry).controlSize(.large)
                Button("Report a Problem…") { model.reportProblem(about: entry.id) }.buttonStyle(.link)
                if entry.isRemovable {
                    Button("Remove from Library…") { model.removeRequest = entry }
                        .buttonStyle(.link)
                        .disabled(game != nil)
                }
            }
            Spacer()
        }
    }

    private func settings(_ session: PlaySession) -> some View {
        Section {
            Picker("Renderer", selection: binding(session, \.settings.renderer)) {
                ForEach(session.rendererChoices(), id: \.self) { Text($0.label).tag($0) }
            }
            Picker("Sync", selection: Binding(get: { session.bottle.settings.sync }, set: { requestSync($0) })) {
                ForEach(session.syncChoices(), id: \.self) { Text($0.label).tag($0) }
            }
            // CrossOver's "High Resolution Mode" and Whisky's "Retina mode" are both one switch per bottle.
            Toggle(isOn: Binding(get: { session.bottle.settings.retina }, set: { requestRetina($0) })) {
                Text("High resolution mode")
                Text("Uses every pixel of the Retina display. Sharper, but the game must draw four times the pixels.")
            }
            // CrossOver keeps DLSS keys for D3DMetal and DXMT (REA L-58, L-59). DXVK and WineD3D have no DLSS bridge.
            if session.bottle.settings.renderer.kind != .dxvk, session.bottle.settings.renderer.kind != .wined3d {
                Toggle(isOn: binding(session, \.settings.dlssMetalFX)) {
                    Text("DLSS through MetalFX (experimental)")
                    Text("Games that offer DLSS get Apple's MetalFX upscaling in its place. Not tested on every game.")
                }
            }
            Toggle("Metal performance HUD", isOn: binding(session, \.settings.metalHUD))
            Toggle(isOn: Binding(get: { session.bottle.settings.preciseScrolling }, set: { setPreciseScrolling($0) })) {
                Text("Smooth trackpad scrolling")
                Text("Turn off if the game scrolls too far on a trackpad. Off sends whole mouse-wheel steps." + sharedBottleNote(session))
            }
            if entry.programID != nil {
                TextField("Launch arguments", text: $arguments, prompt: Text("none"))
                    .focused($argumentsFocused)
                    .onSubmit(saveArguments)
                    .onChange(of: argumentsFocused) { if !argumentsFocused { saveArguments() } }
            }
        } header: {
            Text("Settings")
        } footer: {
            if game != nil {
                Text("Renderer, MetalFX, HUD, scrolling and argument changes apply the next time the game starts.").foregroundStyle(.secondary)
            }
        }
    }

    private var logSection: some View {
        Section("Logs") {
            if let game { LogLines(lines: game.tail) }
            if logs.isEmpty {
                Text("No logs yet. The first start writes one.").foregroundStyle(.secondary)
            }
            ForEach(logs.prefix(8), id: \.self) { url in
                LabeledContent(url.lastPathComponent) {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
        }
    }

    private func resultSection(_ result: HarnessResultSummary) -> some View {
        Section("Latest test result") {
            LabeledContent(result.kind.rawValue, value: result.date.formatted(date: .abbreviated, time: .shortened))
            Text(result.text).textSelection(.enabled)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result.url]) }
        }
    }

    // MARK: Actions

    private func load() {
        guard let bottle = entry.bottle else { return }
        do {
            let opened = try PlaySession.open(bottle, paths: model.paths)
            session = opened
            loadError = nil
            arguments = entry.programID.flatMap { opened.bottle.program(id: $0) }.map { LaunchArguments.join($0.args) } ?? ""
            logs = opened.logFiles()
            result = entry.programID.flatMap { opened.latestResult(program: $0) }
        } catch {
            loadError = "Could not read the bottle \(bottle). \(error.localizedDescription)"
        }
    }

    /// Writes one setting to bottle.json.
    private func binding<Value>(_ session: PlaySession, _ keyPath: WritableKeyPath<Bottle, Value>) -> Binding<Value> {
        Binding(get: { session.bottle[keyPath: keyPath] }, set: { value in save { $0[keyPath: keyPath] = value } })
    }

    private func save(_ change: (inout Bottle) -> Void) {
        guard let session else { return }
        do {
            self.session = try session.updateBottle(change)
        } catch {
            model.errorMessage = "Could not save the settings of \(entry.title). \(error.localizedDescription)"
        }
    }

    /// Saves the switch and writes Wine's `UsePreciseScrolling` value. Wine reads it when a process
    /// starts, so a running game keeps the old value until it starts again.
    private func setPreciseScrolling(_ on: Bool) {
        save { $0.settings.preciseScrolling = on }
        guard let session else { return }
        LiveBridge.log("settings \(entry.id): preciseScrolling \(on)")
        Task {
            do {
                try await Prefix.applyDisplaySettings(bottle: session.bottle, engine: session.engine, layout: session.layout,
                                                      restart: false, log: LiveBridge.log)
            } catch OssoverError.missing {
                // Never started: its first start writes the value.
            } catch {
                model.errorMessage = "Could not apply the scrolling setting of \(entry.title). \(error.localizedDescription)"
            }
        }
    }

    /// The Steam and Epic bottles hold many games, and these switches are per bottle.
    private func sharedBottleNote(_ session: PlaySession) -> String {
        switch session.bottle.name {
        case SteamClient.bottleName: " Applies to every game in the Steam bottle."
        case EpicBottle.name: " Applies to every game in the Epic bottle."
        default: ""
        }
    }

    /// RetinaMode needs a fresh Wine (REA L-40). While Wine runs in the bottle, ask to stop it first.
    private func requestRetina(_ on: Bool) {
        guard let session, on != session.bottle.settings.retina else { return }
        Task {
            if (try? await WineServer.isRunning(layout: session.layout)) ?? false {
                pendingRetina = on
            } else {
                await applyRetina(on)
            }
        }
    }

    private func changeRetina() async {
        guard let on = pendingRetina else { return }
        pendingRetina = nil
        if game != nil { await model.stop(entry.id) }
        await applyRetina(on)
    }

    /// Saves the switch, writes the registry values and stops the bottle's wineserver so the next start reads them.
    private func applyRetina(_ on: Bool) async {
        save { $0.settings.retina = on }
        guard let session else { return }
        LiveBridge.log("settings \(entry.id): retina \(on)")
        do {
            try await Prefix.applyDisplaySettings(bottle: session.bottle, engine: session.engine, layout: session.layout,
                                                  restart: true, log: LiveBridge.log)
        } catch OssoverError.missing {
            // Never started: its first start writes the value.
        } catch {
            model.errorMessage = "Could not apply High resolution mode to \(entry.title). \(error.localizedDescription)"
        }
    }

    private func saveArguments() {
        guard let session, let id = entry.programID, var program = session.bottle.program(id: id) else { return }
        let args = LaunchArguments.split(arguments)
        guard args != program.args else { return }
        program.args = args
        save { $0.upsert(program) }
    }

    /// One WINEMSYNC value per wineserver lifetime (decision 19). While Wine runs in the bottle, ask to stop it first.
    private func requestSync(_ mode: SyncMode) {
        guard let session, mode != session.bottle.settings.sync else { return }
        Task {
            if (try? await WineServer.isRunning(layout: session.layout)) ?? false {
                pendingSync = mode
            } else {
                save { $0.settings.sync = mode }
            }
        }
    }

    private func changeSync() async {
        guard let mode = pendingSync, let session else { return }
        pendingSync = nil
        if game != nil { await model.stop(entry.id) }
        save { $0.settings.sync = mode }
        do {
            // Stops a wineserver that still runs with the old mode, as `ossover bottle settings` does.
            try await (self.session ?? session).runner.checkServerSync(restartServer: true)
        } catch {
            model.errorMessage = "Could not stop Wine in the bottle \(session.bottle.name). \(error.localizedDescription)"
        }
    }
}

extension RendererChoice {
    var label: String { kind?.displayName ?? "Automatic" }
}

extension SyncMode {
    var label: String {
        switch self {
        case .msync: "MSync"
        case .esync: "ESync"
        case .none: "Off"
        }
    }
}
