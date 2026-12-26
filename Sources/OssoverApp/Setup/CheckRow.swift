// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: setup assistant and settings.

import SwiftUI

enum CheckStatus { case ok, missing, failed, optional, working }

/// One check: a status icon, a title, a detail line and an optional control on the right.
struct CheckRow<Trailing: View>: View {
    let state: CheckStatus
    let title: String
    var detail: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            icon.frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var icon: some View {
        switch state {
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Ready")
        case .missing: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).accessibilityLabel("Needed")
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Not supported")
        case .optional: Image(systemName: "circle.dashed").foregroundStyle(.secondary).accessibilityLabel("Optional")
        case .working: ProgressView().controlSize(.small).accessibilityLabel("Working")
        }
    }
}

extension CheckRow where Trailing == EmptyView {
    init(state: CheckStatus, title: String, detail: String? = nil) {
        self.init(state: state, title: title, detail: detail) { EmptyView() }
    }
}
