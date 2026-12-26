// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: add game (T2).

import OssoverKit
import SwiftUI

/// The sheet for one file, disc image or folder: name, program, bottle, then Add or Install.
struct AddLocalGameSheet: View {
    @Bindable var flow: AddLocalGame
    /// Called once with the library id of the new game, or nil when the user cancels.
    let finish: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(flow.source.lastPathComponent, systemImage: symbol)
                .font(.title2.bold())
                .lineLimit(1)
            content
        }
        .padding(24)
        .frame(width: 520)
        .interactiveDismissDisabled(isWorking)
        .task { await flow.prepare() }
        .onChange(of: flow.phase) { _, phase in
            if case .done(let id) = phase { finish(id) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch flow.phase {
        case .loading(let text):
            ProgressRow(title: text)
            buttons { cancelButton }
        case .ready:
            form
            buttons {
                cancelButton
                Button(flow.runInstaller ? "Install" : "Add Game") { Task { await flow.confirm() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(flow.chosen == nil || flow.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        case .working(let text, let canStop):
            ProgressRow(title: canStop ? "Installing" : "Working", detail: nil)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            buttons {
                if canStop {
                    Button("Stop Installer", role: .destructive) { Task { await flow.stop() } }
                }
            }
        case .chooseInstalled:
            Text("The installer made no shortcut. Choose the program that starts \(flow.title).")
                .fixedSize(horizontal: false, vertical: true)
            programPicker("Program")
            buttons {
                Button("Not Now") { finish(nil) }.keyboardShortcut(.cancelAction)
                Button("Add Game") { Task { await flow.confirm() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(flow.chosen == nil)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            buttons { Button("Close") { finish(nil) }.keyboardShortcut(.defaultAction) }
        case .done:
            ProgressRow(title: "Done")
        }
    }

    private var form: some View {
        Form {
            TextField("Name", text: $flow.title)
            if flow.candidates.count > 1 {
                programPicker(flow.kind == .diskImage ? "Installer" : "Program")
            }
            if flow.kind != .diskImage {
                Toggle("Run it as an installer first", isOn: $flow.runInstaller)
            }
            DisclosureGroup("Advanced") {
                Picker("Bottle", selection: $flow.bottleChoice) {
                    Text("New bottle “\(flow.newBottleName)”").tag(String?.none)
                    ForEach(flow.bottles, id: \.self) { Text($0).tag(Optional($0)) }
                }
                Text("A bottle is a separate Windows setup. A new bottle keeps this game's settings apart from your other games.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(minHeight: 220)
    }

    private func programPicker(_ label: String) -> some View {
        Picker(label, selection: $flow.chosen) {
            ForEach(flow.candidates, id: \.self) { url in
                Text(flow.label(for: url)).tag(Optional(url))
            }
        }
    }

    private var cancelButton: some View {
        Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction)
    }

    private func buttons<B: View>(@ViewBuilder _ content: () -> B) -> some View {
        HStack {
            Spacer()
            content()
        }
    }

    private var isWorking: Bool {
        if case .working = flow.phase { return true }
        return false
    }

    private var symbol: String {
        switch flow.kind {
        case .program: "app"
        case .installer: "shippingbox"
        case .diskImage: "opticaldisc"
        case .folder: "folder"
        }
    }
}
