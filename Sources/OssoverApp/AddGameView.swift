// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: add game (T2).

import OssoverKit
import SwiftUI
import UniformTypeIdentifiers

/// Add a game: Steam, Epic, or a Windows program, installer, disc image or folder on this Mac.
struct AddGameView: View {
    @Environment(AppModel.self) private var model
    @State private var choosingFile = false
    @State private var flow: AddLocalGame?
    @State private var dropTargeted = false

    /// What the file panel and a drop accept.
    static let fileTypes: [UTType] = [.exe, .folder, .diskImage]
        + ["msi", "iso", "cdr"].compactMap { UTType(filenameExtension: $0) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 16) {
                    AddGameCard(title: "Steam", symbol: "cloud",
                                text: "Install a game you own on Steam. You sign in in Steam's own window.",
                                action: "Open Steam") { model.selection = .steam }
                    AddGameCard(title: "Epic Games", symbol: "bag",
                                text: "Install a game you own on the Epic Games Store. You sign in on Epic's own page.",
                                action: "Open Epic Games") { model.selection = .epic }
                    AddGameCard(title: "On This Mac", symbol: "folder",
                                text: "A Windows program or installer (.exe, .msi), a disc image (.iso, .dmg) or a game folder.",
                                action: "Choose…") { choosingFile = true }
                }
                dropZone
            }
            .padding(24)
        }
        .navigationTitle("Add Game")
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: Self.fileTypes) { result in
            if case .success(let url) = result { open(url) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            open(url)
            return true
        } isTargeted: { dropTargeted = $0 }
        .sheet(item: $flow) { flow in
            AddLocalGameSheet(flow: flow) { id in finish(flow, addedID: id) }
        }
        .onChange(of: model.addGameRequest, initial: true) { _, url in
            guard let url else { return }
            model.addGameRequest = nil
            open(url, autoConfirm: UserDefaults.standard.bool(forKey: AppModel.addGameConfirmArgument))
        }
    }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: 12)
            .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            .foregroundStyle(dropTargeted ? Color.accentColor : Color.secondary.opacity(0.5))
            .frame(height: 120)
            .overlay {
                Label("Drop a .exe, .msi, .iso or .dmg file, or a game folder, here.", systemImage: "arrow.down.doc")
                    .foregroundStyle(.secondary)
            }
    }

    private func open(_ url: URL, autoConfirm: Bool = false) {
        guard flow == nil else { return }
        guard let next = AddLocalGame(url, paths: model.paths) else {
            model.errorMessage = "Ossover cannot add \(url.lastPathComponent). Choose a .exe, .msi, .iso or .dmg file, or a folder."
            return
        }
        next.autoConfirm = autoConfirm
        flow = next
    }

    private func finish(_ done: AddLocalGame, addedID: String?) {
        flow = nil
        Task {
            await done.close()
            guard addedID != nil else { return }
            // The new game shows after the reload's first pass. The Epic pass can take a minute.
            model.selection = .library
            await model.reload()
        }
    }
}

/// One way to add a game.
private struct AddGameCard: View {
    let title: String
    let symbol: String
    let text: String
    let action: String
    let perform: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol).font(.title).foregroundStyle(.tint).frame(height: 32)
            Text(title).font(.headline)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action, action: perform)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 180, alignment: .topLeading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}
