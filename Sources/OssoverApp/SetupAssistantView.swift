// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: setup assistant (first run).

import SwiftUI
import OssoverKit

/// The first-run sheet. It shows while no engine is installed.
/// Steps: check the Mac and Rosetta, download the engine, show the graphics translators, next actions.
struct SetupAssistantView: View {
    @Environment(AppModel.self) private var model
    @State private var setup = SetupModel()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                switch setup.step {
                case .mac: MacStep(setup: setup)
                case .engine: EngineStep(setup: setup)
                case .graphics: GraphicsStep(setup: setup)
                case .ready: ReadyStep(open: finish)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            footer
        }
        .frame(width: 620, height: 480)
        .task {
            await setup.checkMac()
            setup.loadEngine(paths: model.paths)
        }
        .task(id: setup.step) {
            // Screenshots and the acceptance run: press Continue for the user once it is enabled.
            let delay = UserDefaults.standard.double(forKey: SetupModel.autoContinueArgument)
            guard delay > 0 else { return }
            while setup.step != .ready {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }   // the step changed
                if canContinue { next(); return }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "wineglass").font(.system(size: 28)).foregroundStyle(.tint)
            Text("Set Up Ossover").font(.title2.bold())
            Spacer()
            HStack(spacing: 6) {
                ForEach(SetupModel.Step.allCases) { step in
                    Text(step.title)
                        .font(.callout.weight(step == setup.step ? .semibold : .regular))
                        .foregroundStyle(step.rawValue <= setup.step.rawValue ? .primary : .secondary)
                    if step != .ready {
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(setup.step.rawValue + 1) of \(SetupModel.Step.allCases.count): \(setup.step.title)")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private var footer: some View {
        HStack {
            if setup.step != .ready {
                Button("Not Now") { model.showSetup = false }
                    .keyboardShortcut(.cancelAction)
                    .help("Close the assistant. Settings has an Open Setup Assistant button.")
            }
            Spacer()
            if setup.step == .graphics {
                Button("Back") { setup.step = .engine }
            }
            if setup.step == .ready {
                Button("Go to Library") { finish(.library) }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Continue", action: next)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canContinue)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    private var canContinue: Bool {
        switch setup.step {
        case .mac: setup.macReady
        case .engine: setup.engine != nil
        case .graphics: true
        case .ready: false
        }
    }

    private func next() {
        if canContinue, let step = SetupModel.Step(rawValue: setup.step.rawValue + 1) { setup.step = step }
    }

    private func finish(_ page: SidebarItem) {
        model.selection = page
        model.showSetup = false
        Task { await model.reload() }
    }
}

// MARK: Steps

private struct StepTitle: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.title3.bold())
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 8)
    }
}

private struct MacStep: View {
    let setup: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StepTitle(title: "Your Mac", text: "Ossover checks that this Mac can run Windows games.")
            if let mac = setup.mac {
                CheckRow(state: mac.isAppleSilicon ? .ok : .failed, title: "Apple silicon", detail: mac.chip)
                CheckRow(state: mac.macOSSupported ? .ok : .failed, title: "macOS \(MacCheck.minimumMacOS) or later",
                         detail: "This Mac has macOS \(mac.macOS).")
                rosettaRow(mac)
                if let blocker = mac.blocker {
                    Text(blocker).foregroundStyle(.red)
                }
            } else {
                CheckRow(state: .working, title: "Checking this Mac")
            }
        }
    }

    @ViewBuilder private func rosettaRow(_ mac: MacCheck) -> some View {
        if mac.rosettaInstalled {
            CheckRow(state: .ok, title: "Rosetta 2", detail: "Installed. It runs the Intel code in Windows games.")
        } else {
            CheckRow(state: setup.installingRosetta ? .working : .missing, title: "Rosetta 2",
                     detail: setup.rosettaMessage
                        ?? "Needed. Windows games use Intel code, and Rosetta runs it. macOS asks for an administrator password. Ossover does not see the password.") {
                Button("Install Rosetta") { Task { await setup.installRosetta() } }
                    .disabled(setup.installingRosetta || mac.blocker != nil)
            }
        }
    }
}

private struct EngineStep: View {
    @Environment(AppModel.self) private var model
    let setup: SetupModel
    private var installer: EngineInstaller { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StepTitle(title: "Windows engine",
                      text: "Ossover runs Windows games with Wine. Setup downloads the engine once and checks it.")
            if let manifest = setup.manifest {
                GroupBox {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(manifest.displayName).font(.body.weight(.medium))
                        Text(EngineFacts.line(manifest)).font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(4)
                }
            }
            if let engine = setup.engine {
                CheckRow(state: .ok, title: "Installed", detail: engine.manifest.displayName)
            } else if installer.isRunning {
                HStack(alignment: .bottom, spacing: 12) {
                    ProgressRow(title: installer.status, detail: "You can close this window. The download continues.",
                                fraction: installer.fraction)
                    Button("Stop") { installer.cancel() }
                }
            } else if let message = installer.errorMessage ?? setup.engineMessage {
                CheckRow(state: .missing, title: "Not installed", detail: message) {
                    Button("Try Again") { Task { await setup.installEngine(paths: model.paths) } }
                        .disabled(setup.manifest == nil)
                }
            }
        }
        .task {
            // Start at once: the user already said Continue.
            if setup.engine == nil, !installer.isRunning, installer.errorMessage == nil {
                await setup.installEngine(paths: model.paths)
            }
        }
    }
}

private struct GraphicsStep: View {
    @Environment(AppModel.self) private var model
    let setup: SetupModel

    var body: some View {
        let renderers = setup.renderers(paths: model.paths)
        VStack(alignment: .leading, spacing: 14) {
            StepTitle(title: "Graphics",
                      text: "Windows games draw with Direct3D. These translators turn Direct3D into Metal. They come with the engine.")
            ForEach(renderers.packs, id: \.id) { pack in
                CheckRow(state: .ok, title: "\(pack.kind.displayName) \(pack.manifest.version)",
                         detail: pack.kind == renderers.automatic
                            ? "Games use this one unless you pick another."
                            : "You can pick it in a game's settings.")
            }
            CheckRow(state: .ok, title: "WineD3D", detail: "Wine's own Direct3D. Always there. Slowest.")
            CheckRow(state: .optional, title: "D3DMetal (optional)",
                     detail: "Apple's translator from the Game Porting Toolkit. Ossover cannot download it. To use it, import the toolkit in Settings.")
        }
    }
}

private struct ReadyStep: View {
    let open: (SidebarItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StepTitle(title: "Ossover is ready", text: "Add your games. You can do this later from the sidebar.")
            action("Set Up Steam", symbol: "cloud",
                   detail: "Install the Windows Steam app. Sign in in Steam's own window.") { open(.steam) }
            action("Sign In to Epic", symbol: "bag",
                   detail: "Sign in on Epic's own web page. Your Epic games show in the library.") { open(.epic) }
            action("Add a Game", symbol: "plus.circle",
                   detail: "A Windows program, installer or disc image that you have.") { open(.addGame) }
        }
    }

    private func action(_ title: String, symbol: String, detail: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title2).frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Short facts about an engine for one line of UI.
enum EngineFacts {
    static func line(_ manifest: EngineManifest) -> String {
        var parts = ["Version \(manifest.version)", "Wine \(manifest.wineVersion)"]
        if let size = manifest.source.size { parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
        if let license = manifest.source.license { parts.append(license) }
        return parts.joined(separator: " · ")
    }
}
