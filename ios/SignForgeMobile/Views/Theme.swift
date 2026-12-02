// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

enum SFTheme {
    static let bg = Color(red: 0.043, green: 0.047, blue: 0.055)
    static let surface = Color(red: 0.082, green: 0.090, blue: 0.106)
    static let surfaceRaised = Color(red: 0.114, green: 0.125, blue: 0.145)
    static let border = Color.white.opacity(0.085)
    static let textPrimary = Color(red: 0.945, green: 0.953, blue: 0.965)
    static let textSecondary = Color(red: 0.620, green: 0.643, blue: 0.686)
    static let cyan = Color(red: 0.133, green: 0.827, blue: 0.933)
    static let emerald = Color(red: 0.204, green: 0.827, blue: 0.600)
    static let amber = Color(red: 0.961, green: 0.620, blue: 0.043)
    static let crimson = Color(red: 0.937, green: 0.267, blue: 0.267)
    static let violet = Color(red: 0.655, green: 0.545, blue: 0.980)

    static func statusColor(for status: String) -> Color {
        switch status {
        case "healthy": return emerald
        case "due_soon": return amber
        case "critical", "expired": return crimson
        default: return textSecondary
        }
    }
}

struct SFCardModifier: ViewModifier {
    var padding: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(SFTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(SFTheme.border, lineWidth: 1)
            )
    }
}

extension View {
    func sfCard(padding: CGFloat = 16) -> some View {
        modifier(SFCardModifier(padding: padding))
    }
}
