// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: app shell. Shared by GameTile and GameDetailView.

import SwiftUI

/// Game art in a 2:3 frame. Without art, or while art loads, it shows the first letter of the title.
struct CoverImage: View {
    let title: String
    let url: URL?

    var body: some View {
        // The overlay keeps a filled image from growing the 2:3 frame.
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel(title)
    }

    private var placeholder: some View {
        ZStack {
            Rectangle().fill(color.gradient)
            Text(title.first.map { String($0).uppercased() } ?? "?")
                .font(.system(size: 48, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
        }
    }

    /// The same title always gets the same color.
    private var color: Color {
        let hue = Double(title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 360) / 360
        return Color(hue: hue, saturation: 0.45, brightness: 0.55)
    }
}
