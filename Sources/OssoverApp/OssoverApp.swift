// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: app shell.

import AppKit
import SwiftUI

@main
struct OssoverApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel()

    var body: some Scene {
        // Read here, not in a Binding closure, so a game that starts or stops updates the menu bar icon.
        let anyRunning = !model.running.isEmpty
        Window("Ossover", id: "main") {
            ContentView()
                .environment(model)
                .onAppear { delegate.model = model }
                .frame(minWidth: 820, minHeight: 520)
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            CommandGroup(replacing: .help) {
                Button("Report a Problem…") { model.showReport = true }
            }
        }
        // A game's window can cover Ossover. The menu bar icon stops it from anywhere.
        MenuBarExtra("Ossover", systemImage: "gamecontroller", isInserted: .constant(anyRunning)) {
            RunningGamesMenu().environment(model)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set when the window opens. The quit prompt reads it (Library/RunningGames.swift).
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `swift run OssoverApp` starts a bare executable with no Info.plist. Make it a normal app with a Dock icon.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        scheduleSnapshot()
    }

    /// `-OssoverSnapshot <file.png>` saves the main window as a PNG after `-OssoverSnapshotDelay` seconds (default 5),
    /// for automated screenshots. The views draw offscreen, so this works while Stage Manager keeps the window small
    /// in its side strip. Sheets are separate windows and are not in the picture.
    private func scheduleSnapshot() {
        guard let path = UserDefaults.standard.string(forKey: "OssoverSnapshot") else { return }
        let delay = UserDefaults.standard.double(forKey: "OssoverSnapshotDelay")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay > 0 ? delay : 5))
            guard let view = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })?.contentView?.superview,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }
}

/// The main window: sidebar, page, first-run sheet and report sheet.
struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $model.selection) { item in
                Label(item.title, systemImage: item.symbol).tag(item)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            VStack(spacing: 0) {
                if let message = model.errorMessage {
                    ErrorBanner(message: message) { model.errorMessage = nil }
                }
                page(model.selection ?? .library)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                ActivityStrip()
            }
        }
        .sheet(isPresented: $model.showSetup) { SetupAssistantView() }
        .sheet(isPresented: $model.showReport) { ReportProblemView() }
        .confirmationDialog("Remove \(model.removeRequest?.title ?? "the game") from the library?",
                            isPresented: Binding(get: { model.removeRequest != nil }, set: { if !$0 { model.removeRequest = nil } }),
                            titleVisibility: .visible, presenting: model.removeRequest) { entry in
            Button("Remove") { Task { await model.remove(entry, deleteBottle: false) } }
            if model.ownsBottle(entry) {
                Button("Remove and Delete Bottle", role: .destructive) { Task { await model.remove(entry, deleteBottle: true) } }
            }
            Button("Cancel", role: .cancel) { LiveBridge.log("remove \(entry.id): cancelled") }
        } message: { entry in
            let bottle = entry.bottle ?? ""
            Text(model.ownsBottle(entry)
                 ? "Remove keeps the bottle \"\(bottle)\" with the game's saves and settings. Delete Bottle also deletes them, and any game files installed inside the bottle. Files outside the bottle stay."
                 : "The bottle \"\(bottle)\" and the game's files stay.")
        }
        .task { await model.start() }
    }

    @ViewBuilder
    private func page(_ item: SidebarItem) -> some View {
        switch item {
        case .library: LibraryView()
        case .steam: SteamView()
        case .epic: EpicView()
        case .addGame: AddGameView()
        case .settings: SettingsView()
        }
    }
}
