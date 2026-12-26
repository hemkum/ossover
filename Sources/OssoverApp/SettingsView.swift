// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: settings (T1.9).

import AppKit
import OssoverKit
import SwiftUI
import UniformTypeIdentifiers

/// Engines, D3DMetal, defaults for new bottles, this Mac and the data folder.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var settings = SettingsModel()
    @State private var removing: Engine?
    @State private var choosingToolkit = false
    private var installer: EngineInstaller { .shared }

    var body: some View {
        Form {
            if settings.engines.isEmpty, !installer.isRunning {
                Section {
                    CheckRow(state: .missing, title: "Ossover is not set up yet",
                             detail: "The setup assistant checks this Mac and downloads the Windows engine.") {
                        Button("Open Setup Assistant") { model.showSetup = true }
                    }
                }
            }
            enginesSection
            d3dmetalSection
            defaultsSection
            macSection
            Section("Storage") {
                LabeledContent("Data folder") {
                    Text(model.paths.home.path).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }
                Button("Show in Finder") {
                    try? model.paths.ensureLayout()
                    NSWorkspace.shared.activateFileViewerSelecting([model.paths.home])
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .task {
            settings.reload(paths: model.paths)
            await settings.checkMac()
        }
        .onChange(of: installer.isRunning) { settings.reload(paths: model.paths) }
        .onChange(of: model.showSetup) { settings.reload(paths: model.paths) }
        .onChange(of: settings.errorMessage) {
            guard let message = settings.errorMessage else { return }
            model.errorMessage = message
            settings.errorMessage = nil
        }
        .confirmationDialog(removing.map { "Remove \($0.manifest.displayName)?" } ?? "",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { engine in
            Button("Remove", role: .destructive) { Task { await settings.remove(engine, paths: model.paths) } }
        } message: { engine in
            Text(removeMessage(engine))
        }
        .fileImporter(isPresented: $choosingToolkit, allowedContentTypes: [.diskImage]) { result in
            if case .success(let url) = result {
                Task { await settings.importToolkit(url, paths: model.paths) }
            }
        }
        .sheet(isPresented: Binding(get: { settings.licencePackID != nil }, set: { if !$0 { settings.licencePackID = nil } })) {
            LicenceSheet(accept: { settings.acceptLicence(paths: model.paths) }, decline: { settings.licencePackID = nil })
        }
    }

    // MARK: Engines

    private var enginesSection: some View {
        Section {
            ForEach(settings.engines, id: \.id) { engine in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        EngineTitle(manifest: engine.manifest)
                        Spacer()
                        if settings.busyEngineID == engine.id { ProgressView().controlSize(.small) }
                        if let version = settings.dxmtUpdates[engine.id] {
                            Button("Update DXMT to \(version)") { Task { await settings.updateDXMT(engine, paths: model.paths) } }
                                .help("Download DXMT \(version) from its pinned source. It takes the place of the DXMT that came with this engine. Quit every game and Steam on this engine first.")
                        }
                        Button("Verify") { Task { await settings.verify(engine, paths: model.paths) } }
                            .help("Check every engine file against the checksums recorded at install.")
                        Button("Remove…", role: .destructive) { removing = engine }
                    }
                    .disabled(settings.busyEngineID != nil)
                    if let result = settings.verifyResults[engine.id] {
                        Text(result).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(settings.available, id: \.id) { manifest in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        EngineTitle(manifest: manifest)
                        Spacer()
                        if installer.engineID == manifest.id {
                            Button("Stop") { installer.cancel() }
                        } else {
                            Button("Install") { Task { await installer.install(manifest, paths: model.paths) } }
                                .disabled(installer.isRunning)
                        }
                    }
                    if installer.engineID == manifest.id {
                        ProgressRow(title: installer.status, fraction: installer.fraction)
                    }
                }
            }
            if let message = installer.errorMessage {
                Text(message).font(.callout).foregroundStyle(.red)
            }
        } header: {
            Text("Windows engines")
        } footer: {
            Text("An engine is Wine plus the translators that come with it. Downloads are checked against a pinned SHA-256.").multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func removeMessage(_ engine: Engine) -> String {
        let bottles = settings.bottles(using: engine, paths: model.paths)
        let again = "You can install it again here. The download stays in the downloads folder."
        guard !bottles.isEmpty else { return again }
        return "These bottles use it and will not start until you install it again: \(bottles.joined(separator: ", ")). " + again
    }

    // MARK: D3DMetal

    private var d3dmetalSection: some View {
        Section {
            if settings.d3dmetal.isEmpty {
                CheckRow(state: .optional, title: "Not imported",
                         detail: "Ossover cannot download D3DMetal. Get the Game Porting Toolkit disk image from Apple, then import it here.")
            }
            ForEach(settings.d3dmetal, id: \.id) { pack in
                if settings.isAccepted(pack, paths: model.paths) {
                    CheckRow(state: .ok, title: "D3DMetal \(pack.manifest.version)",
                             detail: "Ready. Pick it in a game's settings.")
                } else {
                    CheckRow(state: .missing, title: "D3DMetal \(pack.manifest.version)",
                             detail: "Imported. Accept Apple's licence to use it.") {
                        Button("Review Licence…") { settings.licencePackID = pack.id }
                    }
                }
            }
            HStack {
                Button("Import Game Porting Toolkit…") { choosingToolkit = true }
                    .disabled(settings.importing)
                if settings.importing {
                    ProgressView().controlSize(.small)
                    Text("Importing and checking Apple's signatures").foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("D3DMetal")
        } footer: {
            Text("Ossover copies the files from your disk image without changes and checks Apple's signatures. It never shares them.").multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Defaults for new bottles

    private var defaultsSection: some View {
        Section {
            Picker("Windows version", selection: defaultsBinding(\.windowsVersion)) {
                ForEach(WindowsVersion.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            Picker("Graphics", selection: defaultsBinding(\.renderer)) {
                ForEach(RendererChoice.allCases, id: \.self) { choice in
                    Text(choice.kind?.displayName ?? "Automatic").tag(choice)
                }
            }
            Toggle(isOn: Binding(get: { settings.defaults.sync == .msync },
                                 set: { update(\.sync, $0 ? .msync : SyncMode.none) })) {
                Text("MSync")
                Text("On by default when the engine has it. \(BottleSettings.msyncWarning)")
            }
            Toggle(isOn: Binding(get: { settings.defaults.dpi == Prefix.highResolutionDPI },
                                 set: { update(\.dpi, $0 ? Prefix.highResolutionDPI : 96) })) {
                Text("High resolution")
                Text("Sets Windows to \(Prefix.highResolutionDPI) dpi for sharper text on Retina screens.")
            }
            Toggle("Metal performance HUD", isOn: defaultsBinding(\.metalHUD))
        } header: {
            Text("New bottles")
        } footer: {
            Text("New bottles start with these settings. Existing bottles keep their own.").multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func defaultsBinding<Value>(_ keyPath: WritableKeyPath<BottleSettings, Value>) -> Binding<Value> {
        Binding(get: { settings.defaults[keyPath: keyPath] }, set: { update(keyPath, $0) })
    }

    private func update<Value>(_ keyPath: WritableKeyPath<BottleSettings, Value>, _ value: Value) {
        settings.defaults[keyPath: keyPath] = value
        settings.saveDefaults(paths: model.paths)
    }

    // MARK: This Mac

    private var macSection: some View {
        Section("This Mac") {
            if let mac = settings.mac {
                CheckRow(state: mac.isAppleSilicon ? .ok : .failed, title: "Apple silicon", detail: mac.chip)
                CheckRow(state: mac.macOSSupported ? .ok : .failed, title: "macOS \(MacCheck.minimumMacOS) or later",
                         detail: "This Mac has macOS \(mac.macOS).")
                if mac.rosettaInstalled {
                    CheckRow(state: .ok, title: "Rosetta 2", detail: "Installed.")
                } else {
                    CheckRow(state: settings.installingRosetta ? .working : .missing, title: "Rosetta 2",
                             detail: "Needed for Windows games. macOS asks for an administrator password. Ossover does not see it.") {
                        Button("Install Rosetta") { Task { await settings.installRosetta() } }
                            .disabled(settings.installingRosetta)
                    }
                }
            } else {
                CheckRow(state: .working, title: "Checking this Mac")
            }
        }
    }
}

private struct EngineTitle: View {
    let manifest: EngineManifest

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(manifest.displayName)
            Text(EngineFacts.line(manifest)).font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// Asks the user to accept Apple's licence for an imported D3DMetal pack.
private struct LicenceSheet: View {
    let accept: () -> Void
    let decline: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Apple's Licence for D3DMetal").font(.title2.bold())
            Text("D3DMetal is part of Apple's Game Porting Toolkit. Apple licenses it for personal, non-commercial use. Apple does not allow redistribution.")
            Text("Ossover does not download or share D3DMetal. You imported it from your own copy of the toolkit.")
            Text("Apple's licence agreement comes with the toolkit download. Read it before you accept.")
            Text("When you accept, Ossover writes a record in its licences folder. Then games can use D3DMetal.")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Not Now", action: decline).keyboardShortcut(.cancelAction)
                Button("Accept", action: accept).keyboardShortcut(.defaultAction)
            }
            .padding(.top, 8)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 480)
    }
}
