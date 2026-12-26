// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: app shell. Shared by every page.

import SwiftUI

/// A strip at the top of a page that shows one problem in plain words.
struct ErrorBanner: View {
    let message: String
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            if let dismiss {
                Button("Close", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
        .padding(10)
        .background(.orange.opacity(0.12))
    }
}
