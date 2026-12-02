// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later
// Visual system aligned with unslop (Damir Sokolovsky, @heydamir, CC BY 4.0)

import SwiftUI

enum SFTheme {
    // Graphite neutral ramp (matches SignForge Desktop)
    static let deepest = Color(red: 0.059, green: 0.059, blue: 0.063)       // #0F0F10
    static let bg = Color(red: 0.078, green: 0.078, blue: 0.082)            // #141415
    static let surface = Color(red: 0.098, green: 0.098, blue: 0.106)       // #19191B
    static let surfaceRaised = Color(red: 0.137, green: 0.137, blue: 0.145) // #232325

    // Three text roles from one neutral ramp
    static let textPrimary = Color(red: 0.929, green: 0.929, blue: 0.929)   // #EDEDED
    static let textSecondary = Color(red: 0.631, green: 0.631, blue: 0.651) // #A1A1A6
    static let textMuted = Color(red: 0.522, green: 0.522, blue: 0.545)     // #85858B

    // Hairline border (#EDEDED at 8% opacity)
    static let border = Color(red: 0.929, green: 0.929, blue: 0.929).opacity(0.08)
    static let borderStrong = Color(red: 0.929, green: 0.929, blue: 0.929).opacity(0.14)

    // Toned semantic colors (only for meaning, never decoration)
    static let positive = Color(red: 0.298, green: 0.765, blue: 0.541)      // #4CC38A
    static let warning = Color(red: 0.898, green: 0.659, blue: 0.294)       // #E5A84B
    static let negative = Color(red: 0.898, green: 0.282, blue: 0.302)      // #E5484D

    // Radius scale (strict nested math)
    static let radiusCard: CGFloat = 14
    static let radiusControl: CGFloat = 10
    static let radiusKeycap: CGFloat = 6

    static func statusColor(for status: String) -> Color {
        switch status {
        case "healthy": return positive
        case "due_soon": return warning
        case "critical", "expired": return negative
        default: return textMuted
        }
    }
}

struct SFCardModifier: ViewModifier {
    var padding: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(SFTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: SFTheme.radiusCard, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SFTheme.radiusCard, style: .continuous)
                    .stroke(SFTheme.border, lineWidth: 1)
            )
    }
}

struct SFPrimaryButtonStyle: ButtonStyle {
    var isDisabled: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundColor(isDisabled ? SFTheme.textMuted : SFTheme.bg)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(isDisabled ? SFTheme.surfaceRaised : SFTheme.textPrimary)
            .clipShape(RoundedRectangle(cornerRadius: SFTheme.radiusControl, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct SFSecondaryButtonStyle: ButtonStyle {
    var height: CGFloat = 40

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(SFTheme.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(SFTheme.surfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: SFTheme.radiusControl, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SFTheme.radiusControl, style: .continuous)
                    .stroke(SFTheme.borderStrong, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct SFKeycap: View {
    let text: String
    var color: Color = SFTheme.textSecondary

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .regular, design: .monospaced))
            .foregroundColor(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(SFTheme.surfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: SFTheme.radiusKeycap, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SFTheme.radiusKeycap, style: .continuous)
                    .stroke(SFTheme.border, lineWidth: 1)
            )
    }
}

struct SFStatusDot: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
    }
}

extension View {
    func sfCard(padding: CGFloat = 16) -> some View {
        modifier(SFCardModifier(padding: padding))
    }
}
