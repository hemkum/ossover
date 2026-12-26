// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: app shell. Shared by every page that shows a long task.

import SwiftUI

/// One long task: a title, a bar and a short status line.
/// A nil `fraction` shows a bar that moves without a known end.
struct ProgressRow: View {
    let title: String
    var detail: String?
    var fraction: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            if let fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
